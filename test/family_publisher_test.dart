import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_meds/app/meds_config.dart';
import 'package:zerotrust_meds/data/family_circle.dart';
import 'package:zerotrust_meds/data/meds_data.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import 'family_circle_test.dart' show savta;
import 'support/phone.dart';

/// One account's ZT Family circles, kept outside the provider container so
/// they outlive a lock.
Future<SharedSpaces> _circlesOf(
  InMemorySpaceServer server,
  String user,
  int seed,
) async {
  final stores = <String, InMemoryItemStore>{};
  return SharedSpaces(
    app: ZtFamilySpace.app,
    myUserId: user,
    identity: await ZtIdentity.fromDek(dek(seed)),
    backend: server.backendFor(user),
    privateStore: InMemorySpacePrivateStore(),
    openStore: (id) async => stores.putIfAbsent(id, InMemoryItemStore.new),
    deleteStore: (id) async => stores.remove(id),
    deviceId: 'phone-$user',
    policy: ZtFamilySpace.policy,
  );
}

/// Meds on Mum's phone with the core's real vault, the shared circle
/// reader and publisher over her circles [circles].
Future<ProviderContainer> _meds(SharedSpaces circles) async {
  final stores = <String, InMemoryItemStore>{};
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      ztAppConfigProvider.overrideWithValue(medsAppConfig),
      ztPreferencesStoreProvider.overrideWithValue(InMemoryPreferencesStore()),
      ztDeviceIdStoreProvider.overrideWithValue(
        InMemoryDeviceIdStore()..id = 'phone',
      ),
      // Nothing is sent anywhere but to the circles' in-memory server.
      ztSyncBackendProvider.overrideWithValue(LocalOnlySyncBackend()),
      ztVaultOwnerProvider.overrideWith(
        (ref) => ref.watch(vaultControllerProvider) is VaultUnlocked
            ? mum
            : null,
      ),
      ztLocalStoreProvider.overrideWith((ref) async {
        final owner = ref.watch(ztVaultOwnerProvider);
        if (owner == null) throw const VaultIsLocked();
        return stores.putIfAbsent(owner, InMemoryItemStore.new);
      }),
      // The circles, open only while unlocked (as the core's own provider).
      ztFamilySharedSpacesProvider.overrideWith((ref) async {
        if (ref.watch(vaultControllerProvider) is! VaultUnlocked) {
          throw const VaultIsLocked();
        }
        return circles;
      }),
    ],
  );
  container.listen(ztFamilySpacesProvider, (_, _) {});
  await _unlock(container);
  return container;
}

Future<void> _unlock(ProviderContainer c) async {
  await c
      .read(vaultControllerProvider.notifier)
      .unlock(Uint8List.fromList(dek(1)));
  for (var i = 0; i < 400; i++) {
    final s = c.read(ztFamilySpacesProvider);
    if (s.ready &&
        !s.loading &&
        s.entries.isNotEmpty &&
        s.entries.every((e) => e.space != null)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('circles never opened: ${c.read(ztFamilySpacesProvider).entries}');
}

/// Mum's circle "Cohens" with Dad in it.
Future<(SharedSpaces, SharedSpaces, String)> _cohens() async {
  final server = InMemorySpaceServer();
  final mums = await _circlesOf(server, mum, 1);
  final dads = await _circlesOf(server, dad, 2);
  final circle = await mums.create(myName: 'Mum');
  await circle.save(ztFamilyCircleItemId, {
    'kind': 'family.circle',
    'name': 'Cohens',
  });
  await mums.sync(circle);
  final link = await mums.invite(circle.id);
  await dads.answer(SpaceInviteLink.parse('$link'), myName: 'Dad');
  await mums.confirm((await mums.pendingJoins(circle.id)).single);
  return (mums, dads, circle.id);
}

/// What another phone in the circle reads after a sync: the Meds doses,
/// as the hub and Meds on an older version read them.
Future<Map<String, Map<String, Object?>?>> _readOn(
  SharedSpaces other,
  String circleId,
) async {
  final space = await other.open(circleId);
  await other.sync(space);
  return {
    for (final i in await space.store.all())
      if (!i.deleted && FamilyCircleDoses.spaceOf(i.itemId) != null)
        i.itemId: i.json,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(tzdata.initializeTimeZones);
  final now = DateTime.utc(2026, 1, 10, 12);

  test('the shared publisher writes the same doses, under the same ids, as '
      'Meds did; the circle shows them at once; nothing changed writes '
      'nothing', () async {
    final (mums, dads, circleId) = await _cohens();
    final c = await savta(circle: circleId);
    final family = FamilyData(children: [c], ready: true, loading: false);
    final container = await _meds(mums);
    addTearDown(container.dispose);
    final circles = await container.read(ztFamilyCirclesProvider.future);
    expect(circles.single.name, 'Cohens');
    expect(circles.single.itemsOf('meds'), isEmpty);
    final publisher = container.read(ztFamilyPublisherProvider);

    expect(
      await publisher.publish(FamilyCircleDoses.publication(family, now)),
      isTrue,
    );
    // Read again at once, without a sync.
    final mine = (await container.read(
      ztFamilyCirclesProvider.future,
    )).single.itemsOf('meds');
    final want = FamilyCircleDoses.itemsFor(c, now);
    expect({for (final i in mine) i.itemId: i.json}, want);

    // Mum's phone sends them; Dad's phone reads exactly those items.
    await mums.sync(await mums.open(circleId));
    expect(await _readOn(dads, circleId), want);

    expect(
      await publisher.publish(FamilyCircleDoses.publication(family, now)),
      isFalse,
    );
  });

  test('switched off, her doses go; another caregiver\'s recent dose '
      'stays; removing a person removes only theirs', () async {
    final (mums, dads, circleId) = await _cohens();
    final c = await savta(circle: circleId);
    final other = FamilyCircleDoses.idFor('dads-person', 't.2026-01-10.0900');
    final dadsSpace = await dads.open(circleId);
    await dadsSpace.save(
      other,
      ZtFamilySummary(
        title: 'x',
        kind: FamilyCircleDoses.fullKind,
        at: DateTime.utc(2026, 1, 10, 9),
      ).addTo({'kind': FamilyCircleDoses.fullKind}),
    );
    await dads.sync(dadsSpace);
    await mums.sync(await mums.open(circleId));
    final container = await _meds(mums);
    addTearDown(container.dispose);
    final publisher = container.read(ztFamilyPublisherProvider);

    await publisher.publish(
      FamilyCircleDoses.publication(
        FamilyData(children: [c], ready: true, loading: false),
        now,
      ),
    );
    final off = FamilyData(
      children: [
        ChildData(
          entry: c.entry,
          spaceId: c.spaceId,
          child: c.child.copyWith(clearFamilyCircle: true),
          medications: c.medications,
          treatments: c.treatments,
          logs: c.logs,
          zone: c.zone,
        ),
      ],
      ready: true,
      loading: false,
    );
    await publisher.publish(FamilyCircleDoses.publication(off, now));
    var ids = [
      for (final i in (await container.read(
        ztFamilyCirclesProvider.future,
      )).single.itemsOf('meds'))
        i.itemId,
    ];
    expect(ids, [other]);

    // On again, then the person is removed (before being deleted).
    await publisher.publish(
      FamilyCircleDoses.publication(
        FamilyData(children: [c], ready: true, loading: false),
        now,
      ),
    );
    await FamilyCircleDoses.removePerson(publisher, circleId, c.spaceId);
    ids = [
      for (final i in (await container.read(
        ztFamilyCirclesProvider.future,
      )).single.itemsOf('meds'))
        i.itemId,
    ];
    expect(ids, [other]);
  });

  test('while locked: no circles, and nothing is written', () async {
    final (mums, _, circleId) = await _cohens();
    final c = await savta(circle: circleId);
    final container = await _meds(mums);
    addTearDown(container.dispose);
    final publisher = container.read(ztFamilyPublisherProvider);

    container.read(vaultControllerProvider.notifier).lock();
    expect(await container.read(ztFamilyCirclesProvider.future), isEmpty);
    expect(
      await publisher.publish(
        FamilyCircleDoses.publication(
          FamilyData(children: [c], ready: true, loading: false),
          now,
        ),
      ),
      isFalse,
    );
    await FamilyCircleDoses.removePerson(publisher, circleId, c.spaceId);
    final space = await mums.open(circleId);
    expect(
      [
        for (final i in await space.store.all())
          if (ZtFamilySpace.belongsTo(i.itemId, 'meds')) i,
      ],
      isEmpty,
    );
  });
}
