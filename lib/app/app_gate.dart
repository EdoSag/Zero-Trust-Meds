import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_keyboard_pick/zt_keyboard_pick.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import '../data/family_circle.dart';
import '../data/meds_data.dart';
import '../logic/dose_logic.dart';
import '../platform/medical_id_request.dart';
import '../reminders/reminders.dart';
import '../ui/child_page.dart';
import '../ui/common.dart';
import '../ui/dose_actions.dart';
import '../ui/disclaimer.dart';
import '../ui/home_page.dart';
import '../ui/pick_for_keyboard_page.dart';
import '../ui/share_medical_id_page.dart';
import '../ui/sharing_pages.dart';
import 'meds_config.dart';

/// The shared account gate ([ZtAccountGate]) around Meds.
///
/// With an account: sign in, unlock with the password or biometrics,
/// recovery key first. Without one ("Use without an account"): the
/// children's records stay on this device under a key made on the device,
/// and unlock with the phone's screen lock or the app passcode. Signing in
/// later offers to move them into the account.
class AppGate extends ConsumerWidget {
  const AppGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ZtAccountGate(
      // The links in account emails (the core's ZtEmailLinks, started by
      // ztRunApp): https://zerotrust.bz/auth/confirmed/ and
      // https://zerotrust.bz/auth/meds/, as before.
      emailRedirectTo: ZtEmailLinks.confirmed,
      passwordResetRedirectTo: ZtEmailLinks.passwordResetFor(
        medsAppConfig.appId,
      ),
      // Reminders name the children: none stay after signing out.
      onSignedOut: () =>
          ref.read(reminderSchedulerProvider).cancelAll().ignore(),
      home: (_) => const MedsHome(),
    );
  }
}

/// Meds once unlocked: runs sync for the account's own vault and every
/// child's shared space, asks once to read the "not medical advice" notice,
/// and opens invite links the app was started with.
class MedsHome extends ConsumerStatefulWidget {
  const MedsHome({super.key});

  @override
  ConsumerState<MedsHome> createState() => _MedsHomeState();
}

class _MedsHomeState extends ConsumerState<MedsHome> {
  StreamSubscription<void>? _links;
  StreamSubscription<void>? _taps;
  Timer? _resyncSoon;
  Timer? _circleSoon;
  Timer? _hourly;
  bool _handlingTaps = false;

  @override
  void initState() {
    super.initState();
    _links = ZtJoinLinks.instance.arrived.listen((_) => _takeLinks());
    _taps = ref.read(reminderSchedulerProvider).tapped.listen((_) {
      _takeTaps();
    });
    // Reminders are set 14 days ahead; this keeps the window moving, and
    // drops follow-ups for doses given while the app stayed open.
    _hourly = Timer.periodic(const Duration(hours: 1), (_) {
      _resync();
      _syncCircles();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _takeLinks();
      _takeTaps();
      _takeKeyboardPick();
      _takeMedicalIdRequest();
    });
  }

  /// ZT Phone asked for a Medical ID to show on the lock screen: the user
  /// picks whose and taps Share. Only reached once the vault is unlocked,
  /// and after the notice, like the keyboard pick.
  Future<void> _takeMedicalIdRequest() async {
    if (_shareOpen) return;
    if (!_shareWaiting) {
      if (!await MedicalIdRequest.requested() || !mounted) return;
      _shareWaiting = true;
    }
    final me = await ref.read(meProvider.future);
    if (!mounted || !me.disclaimerAccepted || _shareOpen) return;
    _shareWaiting = false;
    _shareOpen = true;
    try {
      final card = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const ShareMedicalIdPage()),
      );
      await MedicalIdRequest.finish(card);
    } finally {
      _shareOpen = false;
    }
  }

  /// A ZT Phone request waiting for the notice to be accepted.
  bool _shareWaiting = false;
  bool _shareOpen = false;

  /// ZT Keyboard's "Insert from ZT apps" key: pick a medicine, its dose,
  /// times or when it was last given, for the keyboard to type. Only
  /// reached once the vault is unlocked. The Android side
  /// (`ZtKeyboardPick.onCreate` in MainActivity) has already checked that
  /// the asking app is signed with this app's own key; anyone else gets no
  /// request here.
  ///
  /// Waits for the notice: a first-time user reads and accepts it before
  /// the picker opens, as with reminder taps.
  Future<void> _takeKeyboardPick() async {
    if (_pickOpen) return;
    if (!_pickWaiting) {
      if (await ZtKeyboardPick.instance.request() == null || !mounted) return;
      _pickWaiting = true;
    }
    final me = await ref.read(meProvider.future);
    // Tried again when the notice is accepted (meProvider changes).
    if (!mounted || !me.disclaimerAccepted || _pickOpen) return;
    _pickWaiting = false;
    _pickOpen = true;
    try {
      await takeMedsKeyboardPick(context);
    } finally {
      _pickOpen = false;
    }
  }

  /// A keyboard request waiting for the notice to be accepted.
  bool _pickWaiting = false;
  bool _pickOpen = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The language or the 24-hour setting changed the reminders' text.
    _resync();
  }

  @override
  void dispose() {
    _links?.cancel();
    _taps?.cancel();
    _resyncSoon?.cancel();
    _circleSoon?.cancel();
    _hourly?.cancel();
    super.dispose();
  }

  /// Sets the phone's reminders from what this phone knows now. Runs
  /// after every change (local or synced), so a dose logged anywhere
  /// cancels its follow-up and missed alert here.
  void _resync() {
    _resyncSoon?.cancel();
    _resyncSoon = Timer(const Duration(milliseconds: 400), () async {
      if (!mounted) return;
      try {
        final family = await ref.read(familyProvider.future);
        final prefs = await ref.read(reminderPrefsProvider.future);
        if (!mounted) return;
        final texts = L10nReminderTexts(context);
        final plan = ReminderPlan.plan(
          family.children,
          prefs,
          texts,
          DateTime.now().toUtc(),
          limit: ref.read(reminderSchedulerProvider).limit,
        );
        await ref.read(reminderSchedulerProvider).sync(plan, texts.channel);
      } on Object {
        // Retried on the next change or within the hour.
      }
    });
  }

  /// Keeps the doses of people shown in a ZT Family circle up to date there
  /// (see [FamilyCircleDoses]), through the shared publisher: nothing while
  /// locked, one run at a time, and the circles read again after it writes.
  void _syncCircles() {
    _circleSoon?.cancel();
    _circleSoon = Timer(const Duration(seconds: 2), () async {
      if (!mounted) return;
      try {
        final state = ref.read(ztFamilySpacesProvider);
        if (!state.ready || state.entries.isEmpty) return;
        final family = await ref.read(familyProvider.future);
        // Only with every person loaded: a person still loading would look
        // gone, and their doses would be removed.
        if (!mounted || family.loading) return;
        await ref
            .read(ztFamilyPublisherProvider)
            .publish(
              FamilyCircleDoses.publication(family, DateTime.now().toUtc()),
            );
      } on Object {
        // Tried again on the next change or within the hour.
      }
    });
  }

  Future<void> _takeLinks() async {
    // Invite links the app was opened with, kept by the core (ZtJoinLinks)
    // until now.
    final links = await ZtJoinLinks.instance.take();
    for (final link in links) {
      if (!mounted) return;
      // Caregivers join through the account: not for children kept on
      // this device only.
      if (ref.read(ztLocalVaultOpenProvider)) {
        showSnack(context, ZtL10n.of(context).errNeedsAccount);
        continue;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => JoinPage(initialLink: link)),
      );
    }
  }

  /// A reminder tapped, or "Mark as given" pressed, now that the app is
  /// unlocked: opens the dose, or logs it (warning first about a double
  /// dose, as everywhere else).
  Future<void> _takeTaps() async {
    if (_handlingTaps) return;
    _handlingTaps = true;
    final scheduler = ref.read(reminderSchedulerProvider);
    try {
      while (mounted) {
        final taps = scheduler.takeTaps();
        if (taps.isEmpty) break;
        for (var i = 0; i < taps.length; i++) {
          if (!mounted || !await _open(taps[i])) {
            // Not ready yet (children still loading, notice not read):
            // kept, and tried again when the family data changes.
            scheduler.putBack(taps.sublist(i));
            return;
          }
        }
      }
    } finally {
      _handlingTaps = false;
    }
  }

  /// False when the tap can't be handled yet and should be kept.
  Future<bool> _open(ReminderTarget tap) async {
    final me = await ref.read(meProvider.future);
    if (!me.disclaimerAccepted || !mounted) return false;
    final family = await ref.read(familyProvider.future);
    if (!mounted) return false;
    final c = family.child(tap.spaceId);
    if (c == null) {
      // The child's space may still be loading or syncing here. Once
      // everything has loaded, a child that isn't there is gone: dropped.
      final waiting =
          family.loading ||
          !family.ready ||
          family.pending.any((p) => p.spaceId == tap.spaceId);
      return !waiting;
    }
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst);
    nav.push(
      MaterialPageRoute<void>(builder: (_) => ChildPage(spaceId: c.spaceId)),
    );
    final dose = ReminderPlan.doseFor(c, tap);
    if (dose == null) {
      if (tap.date != null) showSnack(context, context.l.reminderDoseGone);
      return true;
    }
    // Let the child's page open first.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!mounted) return true;
    if (tap.markGiven) {
      await giveDose(context, ref, c, dose.treatment, slot: dose);
    } else {
      final status = DoseRules.statusOf(
        dose,
        c.logsOf(dose.treatment.id),
        DateTime.now().toUtc(),
        missedAfter: c.missedAfter,
      );
      await showDoseSheet(context, ref, c, status);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // Sync for the account's own vault (name, notice) and the children.
    ref.watch(ztSyncControllerProvider);
    ref.watch(ztSpacesProvider);
    // The ZT Family circles (S-10), for people shown in one.
    ref.listen(ztFamilySpacesProvider, (_, _) => _syncCircles());
    ref.listen(familyProvider, (_, _) {
      _resync();
      _takeTaps();
      _syncCircles();
    });
    ref.listen(meProvider, (_, _) {
      _takeTaps();
      if (_pickWaiting) _takeKeyboardPick();
      if (_shareWaiting) _takeMedicalIdRequest();
    });
    ref.listen(reminderPrefsProvider, (_, _) => _resync());
    final me = ref.watch(meProvider);
    final accepted = me.value?.disclaimerAccepted;
    if (accepted == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!accepted) {
      return DisclaimerPage(
        onAccept: () => ref
            .read(medsActionsProvider)
            .saveMe(MeProfile(name: me.value!.name, disclaimerAccepted: true)),
      );
    }
    return const HomePage();
  }
}
