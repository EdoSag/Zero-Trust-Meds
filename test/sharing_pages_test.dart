import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_meds/app/meds_config.dart';
import 'package:zerotrust_meds/data/meds_data.dart';
import 'package:zerotrust_meds/l10n/generated/app_localizations.dart';
import 'package:zerotrust_meds/model/models.dart';
import 'package:zerotrust_meds/ui/sharing_pages.dart';
import 'package:zt_qr_scan/zt_qr_scan.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import 'support/phone.dart';

/// The spaces as the shared screens use them, recording what they ask for
/// instead of reaching a server.
class _Spaces extends SpacesController {
  SpaceInviteLink? link;
  JoinStarted? started;
  final roles = <SpaceRole>[];
  final confirmed = <String>[];
  final revoked = <String>[];
  final answeredAs = <String>[];

  @override
  SpacesState build() => const SpacesState(ready: true, loading: false);

  @override
  Future<SpaceInviteLink> invite(
    String spaceId, {
    SpaceRole role = SpaceRole.member,
    Duration validFor = const Duration(days: 7),
  }) async {
    roles.add(role);
    return link!;
  }

  @override
  Future<void> confirm(PendingJoin join) async => confirmed.add(join.inviteId);

  @override
  Future<void> revokeInvite(String inviteId) async => revoked.add(inviteId);

  @override
  Future<JoinStarted> answer(
    SpaceInviteLink link, {
    required String myName,
  }) async {
    answeredAs.add(myName);
    return started!;
  }
}

/// A camera view with no camera: the test reads the codes itself.
class _Camera implements ZtScanCamera {
  ZtScanViewRequest? request;

  Widget build(BuildContext context, ZtScanViewRequest r) {
    request = r;
    return const ColoredBox(key: Key('fake-camera'), color: Colors.black);
  }

  void read(String text) => request!.onCode(ZtScannedCode(text));

  @override
  Future<void> pause() async {}

  @override
  Future<bool> hasLight() async => false;

  @override
  Future<void> toggleLight() async {}
}

Widget _app(
  Widget page, {
  required List<Override> overrides,
  Locale? locale,
}) => ProviderScope(
  overrides: [
    ztAppConfigProvider.overrideWithValue(medsAppConfig),
    ...overrides,
  ],
  child: MaterialApp(
    locale: locale,
    localizationsDelegates: const [
      AppL10n.delegate,
      ZtL10n.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppL10n.supportedLocales,
    // As the app frame does (main.dart).
    builder: (context, child) => medsSharingScope(child!),
    home: page,
  ),
);

/// Noa, Mum's, with Dad waiting to join: the invite and Dad's answer.
Future<(ChildData, SpaceInviteLink, PendingJoin)> _noaWithDadWaiting() async {
  final server = InMemorySpaceServer();
  final a = await Phone(server, mum, 1).start();
  final b = await Phone(server, dad, 2).start();
  final space = await a.spaces.create(myName: 'Mum');
  await space.save(
    Child.itemId,
    const Child(name: 'Noa', timeZone: 'UTC').toJson(),
  );
  await a.spaces.sync(space);
  final link = await a.spaces.invite(space.id);
  await b.spaces.answer(SpaceInviteLink.parse('$link'), myName: 'Dad');
  final join = (await a.spaces.pendingJoins(space.id)).single;
  return ((await a.child(space.id))!, link, join);
}

void main() {
  setUpAll(tzdata.initializeTimeZones);

  testWidgets('inviting keeps Meds\' words and every step: Later changes '
      'nothing, Codes differ withdraws the invite, Codes match lets them '
      'in', (tester) async {
    late ChildData noa;
    late SpaceInviteLink link;
    late PendingJoin join;
    await tester.runAsync(() async {
      final r = await _noaWithDadWaiting();
      noa = r.$1;
      link = r.$2;
      join = r.$3;
    });
    final spaces = _Spaces()..link = link;
    await tester.pumpWidget(
      _app(
        InvitePage(spaceId: noa.spaceId),
        overrides: [
          ztSpacesProvider.overrideWith(() => spaces),
          ztPendingJoinsProvider.overrideWith((ref) async => [join]),
          familyProvider.overrideWith(
            (ref) async =>
                FamilyData(children: [noa], ready: true, loading: false),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(InvitePage)),
    );
    int revision() => container.read(medsRevisionProvider);

    expect(find.text('Invite to Noa'), findsOneWidget);
    expect(find.textContaining('Invite family, a babysitter'), findsOneWidget);
    expect(find.text('Invite as an admin'), findsOneWidget);
    expect(
      find.textContaining('Caregivers see everything and log doses.'),
      findsOneWidget,
    );
    expect(find.text('Dad wants to help with Noa'), findsOneWidget);

    // As an admin: the switch, then the invite.
    await tester.tap(find.text('Invite as an admin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create invite'));
    await tester.pumpAndSettle();
    expect(spaces.roles, [SpaceRole.admin]);
    expect(
      find.text('Let them scan this code, or send them the link.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('zt-invite-qr')), findsOneWidget);
    expect(find.text('Send link'), findsOneWidget);

    Future<void> answer(String button) async {
      await tester.tap(find.text('Dad wants to help with Noa'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      Finder inDialog(String text) =>
          find.descendant(of: dialog, matching: find.text(text));
      expect(inDialog('Let Dad help with Noa?'), findsOneWidget);
      expect(inDialog(join.verificationCode), findsOneWidget);
      expect(inDialog('Caregiver'), findsOneWidget);
      await tester.tap(inDialog(button));
      await tester.pumpAndSettle();
    }

    final before = revision();
    await answer('Later');
    expect(spaces.confirmed, isEmpty);
    expect(spaces.revoked, isEmpty);
    expect(revision(), before);

    await answer('Codes differ');
    expect(spaces.revoked, [join.inviteId]);
    expect(spaces.confirmed, isEmpty);
    expect(revision(), before + 1);

    await answer('Codes match');
    expect(spaces.confirmed, [join.inviteId]);
    expect(find.text('Dad can now see and log doses'), findsOneWidget);
    expect(revision(), before + 2);
  });

  testWidgets('in Hebrew, the invite keeps Meds\' Hebrew words', (
    tester,
  ) async {
    late ChildData noa;
    late PendingJoin join;
    await tester.runAsync(() async {
      final r = await _noaWithDadWaiting();
      noa = r.$1;
      join = r.$3;
    });
    await tester.pumpWidget(
      _app(
        InvitePage(spaceId: noa.spaceId),
        locale: const Locale('he'),
        overrides: [
          ztSpacesProvider.overrideWith(_Spaces.new),
          ztPendingJoinsProvider.overrideWith((ref) async => [join]),
          familyProvider.overrideWith(
            (ref) async =>
                FamilyData(children: [noa], ready: true, loading: false),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('הזמנה לטיפול בNoa'), findsOneWidget);
    expect(find.text('הזמנה כמנהל'), findsOneWidget);
    expect(find.text('Dad רוצה לעזור עם Noa'), findsOneWidget);
  });

  testWidgets('joining: the name from "Me", Meds\' link checks, the shared '
      'scan page with Meds\' code check, then the code to compare', (
    tester,
  ) async {
    late SpaceInviteLink link;
    await tester.runAsync(() async {
      link = (await _noaWithDadWaiting()).$2;
    });
    final spaces = _Spaces()
      ..started = const JoinStarted(
        spaceId: 'space-1',
        inviterUserId: mum,
        verificationCode: '1234 5678',
      );
    final camera = _Camera();
    await tester.pumpWidget(
      _app(
        JoinPage(scanView: camera.build),
        overrides: [
          ztSpacesProvider.overrideWith(() => spaces),
          meProvider.overrideWith(
            (ref) async =>
                const MeProfile(name: 'Dad', disclaimerAccepted: true),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Join with an invite'), findsOneWidget);
    final name = find.descendant(
      of: find.byKey(const Key('zt-join-name')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(name).controller.text, 'Dad');
    expect(find.text('Shown to the other caregivers'), findsOneWidget);

    final linkField = find.byKey(const Key('zt-join-link'));
    final submit = find.byKey(const Key('zt-join-submit'));
    await tester.enterText(linkField, 'hello');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text("This isn't a ZT Meds invite link"), findsOneWidget);

    // A Zero-Trust invite, for another app.
    final other = '$link'.replaceAll('/meds#zt1.meds.', '/tasks#zt1.tasks.');
    expect(SpaceInviteLink.parse(other).app, 'tasks');
    await tester.enterText(linkField, other);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(
      find.text('This invite is for another Zero-Trust app'),
      findsOneWidget,
    );
    expect(spaces.answeredAs, isEmpty);

    // Scanned: a code that isn't an invite keeps the camera going and
    // says so; an invite fills in the link.
    await tester.tap(find.byTooltip('Scan QR code'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fake-camera')), findsOneWidget);
    camera.read('https://example.com');
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const Key('zt-qr-scan-hint'))).data,
      "This isn't a ZT Meds invite link",
    );
    expect(find.byKey(const Key('fake-camera')), findsOneWidget);
    camera.read('$link');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fake-camera')), findsNothing);
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: linkField, matching: find.byType(EditableText)),
          )
          .controller
          .text,
      '$link',
    );

    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(spaces.answeredAs, ['Dad']);
    expect(find.text('Show this code to the admin'), findsOneWidget);
    expect(find.text('1234 5678'), findsOneWidget);
  });

  test('the scan check takes Zero-Trust invites only', () async {
    final link = (await _noaWithDadWaiting()).$2;
    expect(readInviteCode(ZtScannedCode('$link')), '$link');
    expect(
      () => readInviteCode(const ZtScannedCode('https://example.com')),
      throwsFormatException,
    );
  });
}
