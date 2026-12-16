import 'package:flutter_test/flutter_test.dart';
import 'package:zt_reminders/zt_reminders.dart';
import 'package:zerotrust_meds/reminders/reminder_plan.dart';
import 'package:zerotrust_meds/reminders/reminder_scheduler.dart';

/// Meds' reminders on the core's zt_reminders: what reaches the phone must
/// stay exactly what Meds set before the move (channel, ids, exactness,
/// sound), and taps must read back as before.
void main() {
  const texts = ReminderChannelTexts(
    channelName: 'Dose reminders',
    channelDescription: 'When a dose is due',
    markGiven: 'Mark as given',
  );

  late ZtMemoryNotifications phone;
  late MedsReminders reminders;

  setUp(() {
    phone = ZtMemoryNotifications();
    reminders = MedsReminders(
      ZtReminders(platform: phone, deviceZone: () async => 'UTC'),
      limit: ReminderPlan.max,
    );
  });

  MedsReminder reminder(
    ReminderKind kind,
    Duration from, {
    bool silent = false,
  }) => MedsReminder(
    kind: kind,
    spaceId: 'space-1',
    treatmentId: 'treatment-1',
    at: DateTime.now().toUtc().add(from),
    title: 'Ada: Ibuprofen',
    body: '5 ml at 08:00',
    silent: silent,
  );

  test('same channel, ids, exact alarms, button and quiet hours', () async {
    final dose = reminder(ReminderKind.dose, const Duration(hours: 1));
    final quiet = reminder(
      ReminderKind.dose,
      const Duration(hours: 2),
      silent: true,
    );
    final refill = reminder(ReminderKind.refill, const Duration(hours: 3));
    await reminders.sync([dose, quiet, refill], texts);

    expect(phone.scheduled.keys, {
      dose.notificationId,
      quiet.notificationId,
      refill.notificationId,
    });
    final set = phone.scheduled[dose.notificationId]!;
    expect(set.title, dose.title);
    expect(set.body, dose.body);
    expect(set.when!.isAtSameMomentAs(dose.at), isTrue);
    expect(set.match, isNull);
    expect(set.exact, isTrue);
    expect(set.silent, isFalse);
    expect(ztReminderPayload(set.payload), dose.payload);

    final channel = set.channel;
    expect(channel.id, 'dose_reminders');
    expect(channel.name, texts.channelName);
    expect(channel.description, texts.channelDescription);
    expect(channel.importance, Importance.high);
    expect(channel.priority, Priority.high);
    expect(channel.category, AndroidNotificationCategory.reminder);
    expect(channel.visibility, NotificationVisibility.private);

    expect(set.actions, hasLength(1));
    expect(set.actions.single.id, markGivenAction);
    expect(set.actions.single.label, texts.markGiven);
    expect(set.actions.single.opensApp, isTrue);
    expect(set.actions.single.cancelsNotification, isTrue);

    expect(phone.scheduled[quiet.notificationId]!.silent, isTrue);
    // An "order more" notice has nothing to mark as given.
    expect(phone.scheduled[refill.notificationId]!.actions, isEmpty);
  });

  test('a few minutes late where exact alarms are off', () async {
    phone.exactAllowed = false;
    final dose = reminder(ReminderKind.dose, const Duration(hours: 1));
    await reminders.sync([dose], texts);
    expect(phone.scheduled[dose.notificationId]!.exact, isFalse);
  });

  test('sign-out drops every reminder', () async {
    await reminders.sync([
      reminder(ReminderKind.dose, const Duration(hours: 1)),
    ], texts);
    await reminders.cancelAll();
    expect(phone.scheduled, isEmpty);
  });

  test('permission asks for exact alarms too', () async {
    phone.exactAllowed = false;
    expect(await reminders.requestPermission(), isTrue);
    expect(phone.permissionAsks, 1);
    expect(phone.exactAlarmAsks, 1);
  });

  test('taps read back as doses; old payloads too', () async {
    await reminders.initialize();
    final dose = reminder(ReminderKind.dose, const Duration(hours: 1));
    await reminders.sync([dose], texts);
    final stored = phone.scheduled[dose.notificationId]!.payload;

    // A reminder set by this version, tapped.
    phone.tap(ZtReminderTap(id: dose.notificationId, payload: stored));
    // One set before the move (no sync mark), "Mark as given" pressed.
    phone.tap(
      ZtReminderTap(
        id: dose.notificationId,
        payload: dose.payload,
        action: markGivenAction,
      ),
    );
    // Not a dose: dropped, as before.
    phone.tap(const ZtReminderTap(id: 1, payload: 'nonsense'));

    final taps = reminders.takeTaps();
    expect(taps, hasLength(2));
    expect(taps[0].spaceId, 'space-1');
    expect(taps[0].treatmentId, 'treatment-1');
    expect(taps[0].markGiven, isFalse);
    expect(taps[1].markGiven, isTrue);
    expect(reminders.takeTaps(), isEmpty);

    reminders.putBack(taps.sublist(1));
    phone.tap(ZtReminderTap(id: dose.notificationId, payload: stored));
    final again = reminders.takeTaps();
    expect(again, hasLength(2));
    expect(again.first.markGiven, isTrue);
    expect(again.last.markGiven, isFalse);
  });

  test('the tap that launched the app is kept', () async {
    final dose = reminder(ReminderKind.dose, const Duration(hours: 1));
    phone.launchTap = ZtReminderTap(id: 1, payload: dose.payload);
    await reminders.initialize();
    expect(reminders.takeTaps().single.treatmentId, 'treatment-1');
  });
}
