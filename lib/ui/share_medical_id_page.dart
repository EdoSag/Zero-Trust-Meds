import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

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
/// back. Only that one card leaves the app, and only on that press (the
/// shared [ZtShareOutPage]).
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
    final chosen = picked;
    return ZtShareOutPage(
      title: l.sharePhoneTitle,
      intro: l.sharePhoneBody,
      loading: family.isLoading && people.isEmpty,
      empty: people.isEmpty ? l.sharePhoneNobody : null,
      actionLabel: l.sharePhoneButton,
      actionIcon: Icons.phone_locked_outlined,
      actionKey: const ValueKey('share-with-phone'),
      // Off until someone is picked.
      onShare: chosen == null
          ? null
          : (ctx) async {
              final card = jsonEncode(medicalIdCard(ctx, chosen, nowUtc));
              Navigator.of(ctx).pop(card);
            },
      children: [
        ZtPickOne<String>(
          heading: l.sharePhoneWho,
          value: chosen?.spaceId,
          onChanged: (v) => setState(() => _picked = v),
          options: [
            for (final c in people)
              ZtPickOption(
                key: ValueKey('person-${c.spaceId}'),
                value: c.spaceId,
                leading: ChildAvatar(c.child),
                title: c.child.name,
                subtitle: medicalIdSummary(context, c.medicalId),
              ),
          ],
        ),
        if (chosen != null && chosen.medicalId.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 8),
            child: Text(
              l.sharePhoneEmptyHint,
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}
