import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zt_reminders/zt_reminders.dart';

import 'reminder_plan.dart';

/// The button on a dose reminder.
const markGivenAction = 'given';

/// Labels the OS shows outside the app, in the reader's language.
class ReminderChannelTexts {
  const ReminderChannelTexts({
    required this.channelName,
    required this.channelDescription,
    required this.markGiven,
  });
  final String channelName;
  final String channelDescription;
  final String markGiven;
}

/// Hands dose reminders to the OS so they fire while Meds is closed or
/// locked, through the core's reminders package ([ZtReminders]). Nothing
/// leaves the phone: no push service is involved.
///
/// What stays Meds' own is only what makes them Meds' reminders: the
/// `dose_reminders` channel and its settings, the ids and payloads
/// [ReminderPlan] builds, the "Mark as given" button, and reading a tap
/// back as a [ReminderTarget]. All of it is as Meds set it before the
/// move: same channel id, name, importance and lock-screen privacy, same
/// notification ids, exact alarms where the phone allows them, silent in
/// quiet hours.
class MedsReminders {
  MedsReminders(this.reminders, {int? limit})
    : limit =
          limit ??
          (defaultTargetPlatform == TargetPlatform.iOS
              ? ReminderPlan.maxIos
              : ReminderPlan.max);

  /// Notifications on phones; kept in memory elsewhere (tests, desktop).
  factory MedsReminders.forThisPlatform() =>
      MedsReminders(ZtReminders.forThisPlatform());

  final ZtReminders reminders;

  /// How many reminders the platform keeps (iOS: 64, Android: 500).
  final int limit;

  /// The channel's id. It never changes: a new id is a new channel on
  /// Android, and the person's settings for this one (sound, importance,
  /// off) would be lost.
  static const channelId = 'dose_reminders';

  static ZtReminderChannel channelFor(ReminderChannelTexts texts) =>
      ZtReminderChannel(
        id: channelId,
        name: texts.channelName,
        description: texts.channelDescription,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
        // The lock screen shows "ZT Meds", not the child or the medicine.
        visibility: NotificationVisibility.private,
      );

  /// Taps put back with [putBack], handed out first.
  final _back = <ReminderTarget>[];

  /// Starts listening for taps, including the one that launched the app,
  /// and loads the time zone database. Called at launch, before the app is
  /// unlocked.
  Future<void> initialize() => reminders.initialize();

  /// Makes the OS's pending reminders exactly [plan]. One sync at a time;
  /// a sign-out ([cancelAll]) stops a running one.
  Future<void> sync(List<MedsReminder> plan, ReminderChannelTexts texts) {
    final channel = channelFor(texts);
    final given = [
      ZtReminderAction(
        markGivenAction,
        texts.markGiven,
        // Logging needs the unlocked app: the keys never sit in the
        // background. The app opens, asks to unlock, then logs it (warning
        // first if someone already did).
        opensApp: true,
      ),
    ];
    return reminders.sync([
      for (final r in plan)
        ZtReminder.at(
          id: r.notificationId,
          at: r.at,
          title: r.title,
          body: r.body,
          payload: r.payload,
          channel: channel,
          actions: r.offersGiven ? given : const [],
          // Quiet hours.
          silent: r.silent,
          // On time where the phone allows exact alarms; a few minutes late
          // otherwise.
          exact: true,
        ),
    ]);
  }

  /// Drops every reminder (sign-out). A [sync] still running stops before
  /// scheduling anything more.
  Future<void> cancelAll() => reminders.cancelAll();

  /// Asks for notification (and exact alarm) permission. False when off.
  Future<bool> requestPermission() =>
      reminders.requestPermission(exactAlarms: true);

  /// Reminder taps and "Mark as given" presses, including the one that
  /// launched the app, kept until the unlocked app takes them. A tap whose
  /// payload isn't a dose is dropped, as before. Reminders set before the
  /// move read the same (their payload has no sync mark).
  List<ReminderTarget> takeTaps() {
    final out = [..._back];
    _back.clear();
    for (final tap in reminders.takeTaps()) {
      // As the app set it, whichever way the tap came in.
      final target = ReminderTarget.parse(ztReminderPayload(tap.payload));
      if (target == null) continue;
      out.add(tap.action == markGivenAction ? target.withMarkGiven() : target);
    }
    return out;
  }

  /// Puts targets taken with [takeTaps] back, to try again later.
  void putBack(List<ReminderTarget> targets) => _back.insertAll(0, targets);

  /// Fires when [takeTaps] has something new.
  Stream<void> get tapped => reminders.tapped;
}

final reminderSchedulerProvider = Provider<MedsReminders>(
  (ref) => MedsReminders.forThisPlatform(),
);
