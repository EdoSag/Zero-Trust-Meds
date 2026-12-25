import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zt_keyboard_pick/zt_keyboard_pick.dart';

import '../data/meds_data.dart';
import '../model/models.dart';
import 'child_page.dart' show scheduleText;
import 'common.dart';

/// One thing ZT Keyboard can type: what it is and the text.
typedef PickValue = ({IconData icon, String label, String text});

/// The medicine with its dose: "Amoxicillin 5 ml".
String medicineWithDose(BuildContext context, Medication m) {
  final dose = doseText(context, m);
  return dose.isEmpty ? m.name.trim() : '${m.name.trim()} $dose';
}

/// The last dose of [t]'s medicine that was given, if any: from the
/// treatment, or a one-time dose of the same medicine (as the dose checks
/// count them).
DoseLog? lastGiven(ChildData c, Treatment t) {
  DoseLog? last;
  for (final l in c.guardLogsOf(t)) {
    if (l.action != DoseAction.given) continue;
    if (last == null || l.at.isAfter(last.at)) last = l;
  }
  return last;
}

/// What one treatment can hand to the keyboard.
List<PickValue> treatmentValues(
  BuildContext context,
  ChildData c,
  Treatment t,
) {
  final l = context.l;
  final m = t.medication;
  final withDose = medicineWithDose(context, m);
  final last = lastGiven(c, t);
  return [
    if (m.name.trim().isNotEmpty)
      (
        icon: Icons.medication_outlined,
        label: l.insertMedName,
        text: m.name.trim(),
      ),
    if (withDose != m.name.trim())
      (
        icon: Icons.medication_liquid_outlined,
        label: l.insertMedDose,
        text: withDose,
      ),
    (
      icon: Icons.schedule,
      label: l.insertMedSchedule,
      text: l.insertMedScheduleText(withDose, scheduleText(context, t)),
    ),
    if (last != null)
      (
        icon: Icons.check_circle_outline,
        label: l.insertMedLastGiven,
        // As it was logged: a one-time dose's own amount, or the
        // treatment's amount at the time, even if the dose was edited since.
        text: l.insertMedLastGivenText(
          medicineWithDose(context, c.givenAs(last) ?? m),
          formatWhen(context, last.at),
        ),
      ),
    if (m.notes.trim().isNotEmpty)
      (icon: Icons.notes, label: l.insertMedNotes, text: m.notes.trim()),
  ];
}

/// The treatments of [c] running today: started, not finished (paused
/// ones included).
List<Treatment> running(ChildData c, DateTime nowUtc) {
  final today = c.today(nowUtc);
  return [
    for (final t in c.active(nowUtc))
      if (t.startDate.compareTo(today) <= 0) t,
  ];
}

/// Every running medicine of [c], one per line with its dose and times,
/// for a form or a message to the doctor.
String medicineList(BuildContext context, ChildData c, DateTime nowUtc) => [
  for (final t in running(c, nowUtc))
    context.l.insertMedScheduleText(
      medicineWithDose(context, t.medication),
      scheduleText(context, t),
    ),
].join('\n');

/// ZT Keyboard's "Insert from ZT apps" key opened Meds. Called once the
/// vault is unlocked and the notice accepted: when this screen was opened
/// for a pick (the Android side, `ZtKeyboardPick.onCreate` in MainActivity,
/// already checked that the asking app is signed with this app's own key),
/// opens [MedsPickPage] and hands back the one text the user tapped, or
/// nothing when they go back. Returns whether there was a pick.
Future<bool> takeMedsKeyboardPick(BuildContext context, {DateTime? now}) =>
    ztTakeKeyboardPick(context, (_) => MedsPickPage(now: now));

/// The rows of the pick page: a section per person with medicines running
/// today (their name as its title), with the whole medicine list first and
/// then each running medicine, whose tap opens a sheet of what to type of
/// it ([treatmentValues]; one value is typed at once).
List<ZtPickSection> medsPickSections(
  BuildContext context,
  List<ChildData> children,
  DateTime nowUtc,
) {
  final l = context.l;
  return [
    for (final c in children)
      if (running(c, nowUtc) case final treatments when treatments.isNotEmpty)
        ZtPickSection(
          title: c.child.name,
          entries: [
            ZtPickEntry(
              title: l.insertMedList,
              leading: const Icon(Icons.list_alt),
              subtitle: medicineList(context, c, nowUtc),
              text: medicineList(context, c, nowUtc),
            ),
            for (final t in treatments)
              ZtPickEntry(
                title: medicineWithDose(context, t.medication),
                leading: const Icon(Icons.medication_outlined),
                subtitle: scheduleText(context, t),
                choices: [
                  for (final v in treatmentValues(context, c, t))
                    ZtPickEntry.value(v.text, label: v.label, icon: v.icon),
                ],
              ),
          ],
        ),
  ];
}

/// Opened by ZT Keyboard's "Insert from ZT apps" key, once the vault is
/// unlocked: the user taps a medicine and then what to type of it, or a
/// person's whole medicine list. The shared pick page (`ZtPickPage`) with
/// Meds' own medicines and words; pops with that text, or with nothing when
/// the user goes back. Only the tapped text leaves the app.
class MedsPickPage extends ConsumerWidget {
  const MedsPickPage({super.key, this.now});

  /// For tests; the current time otherwise.
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final nowUtc = (now ?? DateTime.now()).toUtc();
    final family = ref.watch(familyProvider);
    final children = family.value?.children ?? const <ChildData>[];
    return ZtPickPage(
      title: l.insertIntoKeyboard,
      hint: l.insertPickMedHint,
      loading: family.isLoading && children.isEmpty,
      emptyText: (_) => l.insertNoMedicines,
      sections: (_) => medsPickSections(context, children, nowUtc),
    );
  }
}
