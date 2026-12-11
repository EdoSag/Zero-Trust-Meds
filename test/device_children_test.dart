import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_meds/app/meds_config.dart';
import 'package:zerotrust_meds/data/meds_data.dart';
import 'package:zerotrust_meds/model/models.dart';

import 'support/phone.dart';

const _amox = Medication(
  id: 'med-1',
  name: 'Amoxicillin',
  form: MedForm.liquid,
  amount: 5,
  unit: 'ml',
);

/// Meds with the core's real vault and sync, kept in memory: without an
/// account ([local]), or signed in as Mum with spaces on [server].
Future<ProviderContainer> _meds({
  required bool local,
  required Map<String, InMemoryItemStore> stores,
  InMemorySpaceServer? server,
}) async {
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      ztAppConfigProvider.overrideWithValue(medsAppConfig),
      ztPreferencesStoreProvider.overrideWithValue(InMemoryPreferencesStore()),
      ztDeviceIdStoreProvider.overrideWithValue(
        InMemoryDeviceIdStore()..id = 'phone',
      ),
      // Nothing is sent anywhere in these tests.
      ztSyncBackendProvider.overrideWithValue(LocalOnlySyncBackend()),
      // Without an account the owner is the device; with one, Mum.
      ztVaultOwnerProvider.overrideWith((ref) {
        final vault = ref.watch(vaultControllerProvider);
        if (vault is! VaultUnlocked) return null;
        return vault.local ? ztLocalOwnerId : mum;
      }),
      ztLocalStoreProvider.overrideWith((ref) async {
        final owner = ref.watch(ztVaultOwnerProvider);
        if (owner == null) throw const VaultIsLocked();
        return stores.putIfAbsent(owner, InMemoryItemStore.new);
      }),
      if (server != null)
        ztSharedSpacesProvider.overrideWith(
          (ref) async => (await Phone(server, mum, 1).start()).spaces,
        ),
    ],
  );
  await container
      .read(vaultControllerProvider.notifier)
      .unlock(Uint8List.fromList(dek(1)), local: local);
  // The app keeps sync running while open; saves wait for its engine.
  container.listen(ztSyncControllerProvider, (_, _) {});
  await container.read(ztSyncEngineProvider.future);
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(tzdata.initializeTimeZones);

  test('a record id of a device child reads back, other ids do not', () {
    final id = DeviceChildren.itemId('device-1', 'dose/abc');
    expect(id, 'child/device-1/dose/abc');
    expect(DeviceChildren.parse(id), ('device-1', 'dose/abc'));
    expect(DeviceChildren.parse('child/s1/dose/abc'), isNull);
    expect(DeviceChildren.parse('meds.me'), isNull);
    expect(DeviceChildren.parse('child/device-1/'), isNull);
  });

  test('without an account a child is kept on this device, with every '
      'record', () async {
    final stores = <String, InMemoryItemStore>{};
    final container = await _meds(local: true, stores: stores);
    addTearDown(container.dispose);
    final actions = container.read(medsActionsProvider);

    await actions.saveMe(const MeProfile(name: 'Mum'));
    final spaceId = await actions.addChild(
      const Child(name: 'Noa', timeZone: 'Asia/Jerusalem'),
      myName: 'Mum',
    );
    expect(isDeviceChild(spaceId), isTrue);

    var family = await container.read(familyProvider.future);
    expect(family.loading, isFalse);
    expect(family.ready, isTrue);
    var noa = family.child(spaceId)!;
    expect(noa.onDevice, isTrue);
    expect(noa.isAdmin, isTrue);
    expect(noa.caregivers, isEmpty);

    await actions.saveMedication(noa, _amox);
    family = await container.read(familyProvider.future);
    noa = family.child(spaceId)!;
    final log = await actions.logOneTimeDose(
      noa,
      medication: noa.medications.single,
      at: DateTime.utc(2026, 12, 8, 9),
    );

    family = await container.read(familyProvider.future);
    noa = family.child(spaceId)!;
    expect(noa.medications.single.name, 'Amoxicillin');
    expect(noa.logs.single.id, log.id);
    expect(noa.nameOf(log.byUserId), 'Mum');
    // All of it in the app's own vault, nothing in any space.
    final own = await stores[ztLocalOwnerId]!.all();
    expect(
      own.where((i) => i.itemId.startsWith('child/$spaceId/')),
      hasLength(3),
    );

    await actions.deleteChild(spaceId);
    family = await container.read(familyProvider.future);
    expect(family.children, isEmpty);
  });

  test('inviting a caregiver for a child brought into the account gives '
      'them a space, records and all', () async {
    final server = InMemorySpaceServer();
    final stores = <String, InMemoryItemStore>{};
    final container = await _meds(
      local: false,
      stores: stores,
      server: server,
    );
    addTearDown(container.dispose);
    final actions = container.read(medsActionsProvider);

    // A child moved in from the device: their records, under the same
    // ids, among the account's own items.
    final childId = '${deviceChildPrefix}noa';
    await actions.saveMe(const MeProfile(name: 'Mum'));
    final sync = container.read(ztSyncControllerProvider.notifier);
    await sync.save(
      DeviceChildren.itemId(childId, Child.itemId),
      const Child(name: 'Noa', timeZone: 'Asia/Jerusalem').toJson(),
    );
    await sync.save(DeviceChildren.itemId(childId, _amox.id), _amox.toJson());
    // A dose given before there was an account.
    await sync.save(
      DeviceChildren.itemId(childId, 'log-1'),
      DoseLog(
        id: 'log-1',
        treatmentId: 't-1',
        action: DoseAction.given,
        at: DateTime.utc(2026, 12, 1, 8),
        byUserId: ztLocalOwnerId,
      ).toJson(),
    );

    // On screen, as in the app.
    container.listen(familyProvider, (_, _) {});
    var family = await container.read(familyProvider.future);
    final noa = family.child(childId)!;
    expect(noa.onDevice, isTrue);

    // The spaces are open, as in the app.
    container.listen(ztSpacesProvider, (_, _) {});
    await container.read(ztSharedSpacesProvider.future);
    final spaceId = await actions.shareChild(noa, myName: 'Mum');
    expect(isDeviceChild(spaceId), isFalse);
    expect(server.hasSpace(spaceId), isTrue);

    // Now read from the space, and no longer from the app's own vault.
    for (var i = 0; i < 20; i++) {
      family = await container.read(familyProvider.future);
      if (family.child(spaceId) != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final shared = family.child(spaceId)!;
    expect(shared.onDevice, isFalse);
    expect(shared.child.name, 'Noa');
    expect(shared.medications.single.name, 'Amoxicillin');
    // Given by this account now, not by "the device".
    expect(shared.logs.single.byUserId, mum);
    expect(family.child(childId), isNull);
  });
}
