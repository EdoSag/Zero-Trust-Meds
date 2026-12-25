import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_qr_scan/zt_qr_scan.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import '../data/meds_data.dart';
import '../l10n/generated/app_localizations.dart';
import 'common.dart';

// Inviting a caregiver and joining a person: the suite's shared screens
// (zt_sharing_ui) with Meds' own words, its name in the "Me" profile and
// its QR scan check. The steps are the shared ones: an invite works once
// for 7 days, nobody is let in before the codes are compared, "Codes
// differ" withdraws the invite, "Later" changes nothing, and links for
// another app are refused.

/// Meds' words on the shared sharing screens: "Admin" and "Caregiver" for
/// owner and member, and a person's name where the shared words name what
/// is shared. [child] is the person a screen is about, for the shared
/// lines that have no place for a name (a join request on the invite
/// page).
class MedsSharingStrings extends ZtSharingStrings {
  MedsSharingStrings(super.base, this._l, {this.child}) : super.from();

  final AppL10n _l;
  final String? child;

  @override
  String get needsInternet => _l.needsInternet;
  @override
  String get later => _l.later;
  @override
  String get done => _l.done;
  @override
  String get owner => _l.roleAdmin;
  @override
  String get member => _l.roleCaregiver;
  @override
  String inviteTo(String title) => _l.inviteTo(title);
  @override
  String inviteIntro(String app) => _l.inviteIntro;
  @override
  String get inviteAsOwner => _l.inviteAsAdmin;
  // What Meds said under its Caregiver / Admin choice, both lines.
  @override
  String get inviteAsOwnerHint =>
      '${_l.roleAdminHint} ${_l.roleCaregiverHint}';
  @override
  String get createInvite => _l.createInvite;
  @override
  String inviteReady(String app) => _l.inviteReady;
  @override
  String get inviteQr => _l.inviteQr;
  @override
  String get copyLink => _l.copyLink;
  @override
  String get linkCopied => _l.linkCopied;
  @override
  String get sendLink => _l.shareLink;
  @override
  String inviteMessage(String title, String app, String link) =>
      _l.inviteMessage(title, link);
  @override
  String get inviteNextSteps => _l.inviteNextSteps;
  @override
  String get checkForAnswers => _l.checkForAnswers;
  @override
  String joinRequest(String name) {
    final c = child;
    return c == null ? super.joinRequest(name) : _l.joinRequest(name, c);
  }

  @override
  String joinRequestFor(String name, String title) =>
      _l.joinRequest(name, title);
  @override
  String get joinRequestHint => _l.joinRequestHint;
  @override
  String confirmJoinTitle(String name, String title) =>
      _l.confirmJoinTitle(name, title);
  @override
  String get confirmJoinBody => _l.confirmJoinBody;
  @override
  String get codesMatch => _l.codesMatch;
  @override
  String get codesDiffer => _l.codesDiffer;
  @override
  String joined(String name) => _l.joined(name);
  @override
  String get joinTitle => _l.joinWithInvite;
  @override
  String get joinIntro => _l.joinIntro;
  @override
  String get inviteLink => _l.inviteLink;
  @override
  String get scanQr => _l.scanQr;
  @override
  String get yourName => _l.yourName;
  @override
  String get yourNameHint => _l.yourNameHint;
  @override
  String get nameRequired => _l.required;
  @override
  String get join => _l.join;
  @override
  String get joinCodeTitle => _l.joinCodeTitle;
  @override
  String get joinCodeBody => _l.joinCodeBody;
  @override
  String get inviteOtherApp => _l.inviteOtherApp;
  @override
  String inviteInvalid(String app) => _l.inviteInvalid;
  @override
  String get inviteUsed => _l.inviteUsed;
}

/// Meds' words for the shared sharing screens below [child]: put above the
/// app's routes (the app frame's builder), so pushed pages and dialogs
/// have them too.
Widget medsSharingScope(Widget child) =>
    ZtSharingStringsScope(strings: _medsStrings, child: child);

ZtSharingStrings _medsStrings(BuildContext context, ZtSharingStrings base) =>
    MedsSharingStrings(base, context.l);

/// Bumps Meds' revision, so its screens read the people again at once
/// (after someone is let in or turned down).
void _changed(WidgetRef ref) => ref.read(medsRevisionProvider.notifier).bump();

/// Invites a caregiver to one person: a link to send, or a QR code to scan
/// in person, as an admin or a caregiver. Then shows who answered, to
/// confirm with the code (the shared [ZtInvitePage]).
class InvitePage extends ConsumerWidget {
  const InvitePage({super.key, required this.spaceId});
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name =
        ref.watch(familyProvider).value?.child(spaceId)?.child.name ?? '';
    return ZtSharingStringsScope(
      strings: (ctx, base) => MedsSharingStrings(base, ctx.l, child: name),
      child: ZtInvitePage(
        spaceId: spaceId,
        title: name,
        onChanged: () => _changed(ref),
      ),
    );
  }
}

/// People waiting to join a person this account is an admin of, as cards
/// for the home screen; a tap compares the codes (the shared
/// [ZtJoinRequestCards]). Nothing when nobody is waiting.
class JoinRequestCards extends ConsumerWidget {
  const JoinRequestCards({super.key, required this.family});
  final FamilyData family;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final joins = ref.watch(ztPendingJoinsProvider).value ?? const [];
    if (joins.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 12),
      child: ZtJoinRequestCards(
        titleOf: (spaceId) => family.child(spaceId)?.child.name ?? '',
        onChanged: () => _changed(ref),
      ),
    );
  }
}

/// Joins a person from an invite link (pasted, scanned, or opened from a
/// message), then shows the code to compare with the admin (the shared
/// [ZtJoinSpacePage]). The name the others see is the one in the "Me"
/// profile, and is kept there.
class JoinPage extends StatelessWidget {
  const JoinPage({super.key, this.initialLink, this.scanView});
  final String? initialLink;

  /// The camera view of the scan page; the phone's camera when not given.
  /// For tests.
  final ZtScanViewBuilder? scanView;

  @override
  Widget build(BuildContext context) => ZtJoinSpacePage(
    initialLink: initialLink,
    scan: (context) => scanInvite(context, scanView: scanView),
    readName: _readName,
    saveName: _saveName,
  );
}

Future<String> _readName(WidgetRef ref) async =>
    (await ref.read(meProvider.future)).name;

Future<void> _saveName(WidgetRef ref, String name) async {
  final me = await ref.read(meProvider.future);
  if (me.name == name) return;
  await ref
      .read(medsActionsProvider)
      .saveMe(MeProfile(name: name, disclaimerAccepted: me.disclaimerAccepted));
}

/// The invite link a scanned code holds, or a [FormatException] for any
/// other code: the scan page then keeps scanning and says so. Which app the
/// invite is for is checked on the join page, which says so too.
String? readInviteCode(ZtScannedCode code) {
  SpaceInviteLink.parse(code.text);
  return code.text;
}

/// Scans a caregiver invite with the suite's QR scan page; the link, or
/// null when the person went back.
Future<String?> scanInvite(
  BuildContext context, {
  ZtScanViewBuilder? scanView,
}) {
  final l = context.l;
  return Navigator.of(context).push<String>(
    MaterialPageRoute<String>(
      builder: (_) => ZtQrScanPage<String>(
        accept: readInviteCode,
        title: l.scanQr,
        wrongCode: l.inviteInvalid,
        scanView: scanView,
      ),
    ),
  );
}
