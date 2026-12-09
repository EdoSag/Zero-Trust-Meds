import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/meds_data.dart';
import '../model/models.dart';
import 'child_page.dart' show scheduleText;
import 'common.dart';
import 'medical_id_page.dart' show medicalIdSummary;
import 'pick_for_keyboard_page.dart' show medicineWithDose, running;

/// The medicines [c] takes these days, one line each ("Metformin 1 tablet,
/// every day at 08:00"); paused ones left out.
List<String> currentMedicineLines(
  BuildContext context,
  ChildData c,
  DateTime nowUtc,
) => [
  for (final t in running(c, nowUtc))
    if (!t.isPaused)
      context.l.insertMedScheduleText(
        medicineWithDose(context, t.medication),
        scheduleText(context, t),
      ),
];

/// One person's Medical ID as ZT Phone keeps it: plain JSON, version 1.
/// Words (the medicine lines) are in the language Meds is shown in. Newer
/// versions may add keys; readers ignore the ones they don't know.
Map<String, Object?> medicalIdCard(
  BuildContext context,
  ChildData c,
  DateTime nowUtc,
) {
  final id = c.medicalId;
  return {
    'v': 1,
    'person': c.child.name.trim(),
    if (c.child.birthDate != null) 'born': c.child.birthDate!.toString(),
    'bloodType': id.bloodType,
    'allergies': id.allergies,
    'conditions': id.conditions,
    'medicines': currentMedicineLines(context, c, nowUtc),
    'notes': id.notes.trim(),
    'contacts': [
      for (final x in id.contacts)
        if (x.phone.trim().isNotEmpty)
          {'name': x.name.trim(), 'phone': x.phone.trim()},
    ],
    'at': nowUtc.toIso8601String(),
  };
}

/// Opened by ZT Phone, once the vault is unlocked: the user picks whose
/// Medical ID ZT Phone may show on this phone's lock screen and taps
/// Share. Pops with that card as JSON, or with nothing when the user goes
/// back. Only that one card leaves the app.
class ShareMedicalIdPage extends ConsumerStatefulWidget {
  const ShareMedicalIdPage({super.key, this.now});

  /// For tests; the current time otherwise.
  final DateTime? now;

  @override
  ConsumerState<ShareMedicalIdPage> createState() => _ShareMedicalIdPageState();
}

class _ShareMedicalIdPageState extends ConsumerState<ShareMedicalIdPage> {
  String? _picked;

  /// "Me" first: the lock screen is about whoever carries this phone.
  ChildData? _suggested(List<ChildData> people) {
    for (final c in people) {
      if (c.child.role == PersonRole.self) return c;
    }
    return people.length == 1 ? people.single : null;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final theme = Theme.of(context);
    final nowUtc = (widget.now ?? DateTime.now()).toUtc();
    final family = ref.watch(familyProvider);
    final people = family.value?.children ?? const <ChildData>[];
    ChildData? picked;
    for (final c in people) {
      if (c.spaceId == _picked) picked = c;
    }
    picked ??= _suggested(people);
    return Scaffold(
      appBar: AppBar(title: Text(l.sharePhoneTitle)),
      body: family.isLoading && people.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsetsDirectional.only(bottom: 24),
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 8),
                  child: Text(l.sharePhoneBody),
                ),
                if (people.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: Text(
                        l.sharePhoneNobody,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                if (people.length > 1)
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
                    child: Text(
                      l.sharePhoneWho,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                RadioGroup<String>(
                  groupValue: picked?.spaceId,
                  onChanged: (v) => setState(() => _picked = v),
                  child: Column(
                    children: [
                      for (final c in people)
                        RadioListTile<String>(
                          key: ValueKey('person-${c.spaceId}'),
                          value: c.spaceId,
                          secondary: ChildAvatar(c.child),
                          title: Text(c.child.name),
                          subtitle: Text(
                            medicalIdSummary(context, c.medicalId),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
                if (picked != null && picked.medicalId.isEmpty)
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
                    child: Text(
                      l.sharePhoneEmptyHint,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                if (people.isNotEmpty)
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      16,
                      16,
                      16,
                      0,
                    ),
                    child: FilledButton.icon(
                      key: const ValueKey('share-with-phone'),
                      icon: const Icon(Icons.phone_locked_outlined),
                      label: Text(l.sharePhoneButton),
                      onPressed: picked == null
                          ? null
                          : () => Navigator.of(context).pop(
                              jsonEncode(
                                medicalIdCard(context, picked!, nowUtc),
                              ),
                            ),
                    ),
                  ),
              ],
            ),
    );
  }
}
