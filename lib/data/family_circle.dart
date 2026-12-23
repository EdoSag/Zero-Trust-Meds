import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import '../logic/dose_logic.dart';
import '../model/models.dart';
import 'meds_data.dart';

/// S-10 and L-2: a person's doses in the ZT Family circle, for its family
/// hub ("today's medicines"). Only for people whose admin chose a circle
/// ([Child.familyCircle]); everyone in that circle then sees the medicine
/// names and times, so it is off until asked for.
///
/// The circle gets a read-only copy: one item per dose of today and
/// tomorrow (in the person's zone) and per one-time dose given today, id
/// `meds/dose/<person space id>.<key>`, kind `meds.dose`, with the common
/// [ZtFamilySummary] (`at` the dose time, `done` given). Records stay in the
/// person's own space; any caregiver's phone in the circle refreshes the
/// copy, and past days, stopped people and deleted doses are removed.
abstract final class FamilyCircleDoses {
  static const app = 'meds';
  static const kind = 'dose';
  static const fullKind = 'meds.dose';
  static const _prefix = '$app/$kind/';

  static String idFor(String spaceId, String key) =>
      ZtFamilySpace.itemId(app, kind, '$spaceId.$key');

  /// The person (Meds space id) an item of the circle is about, or null
  /// when it isn't a Meds dose.
  static String? spaceOf(String itemId) {
    if (!itemId.startsWith(_prefix)) return null;
    final rest = itemId.substring(_prefix.length);
    final dot = rest.indexOf('.');
    return dot <= 0 ? null : rest.substring(0, dot);
  }

  static String _amount(Medication m) {
    final a = m.amount;
    if (a == null) return '';
    final n = a == a.roundToDouble() ? a.toInt().toString() : a.toString();
    return m.unit.trim().isEmpty ? n : '$n ${m.unit.trim()}';
  }

  static Map<String, Object?> _item(
    ChildData c,
    Medication m,
    DateTime at,
    bool done,
  ) {
    final amount = _amount(m);
    return ZtFamilySummary(
      title: [
        '${c.child.name}: ${m.name.trim()}',
        if (amount.isNotEmpty) amount,
      ].join(' '),
      kind: fullKind,
      at: at,
      done: done,
    ).addTo({
      'kind': fullKind,
      'person': c.child.name,
      'medicine': m.name.trim(),
      if (amount.isNotEmpty) 'amount': amount,
    });
  }

  /// What the circle should hold for [c] now; empty when [c] isn't shown
  /// in a circle.
  static Map<String, Map<String, Object?>> itemsFor(
    ChildData c,
    DateTime nowUtc,
  ) {
    if (c.child.familyCircle == null) return const {};
    final today = c.today(nowUtc);
    final out = <String, Map<String, Object?>>{};
    for (final day in [today, today.addDays(1)]) {
      for (final d in c.doses(day, nowUtc)) {
        if (d.state == DoseState.paused) continue;
        final p = d.dose;
        final t = p.time;
        final key =
            '${p.treatment.id}.${p.date}.'
            '${t.hour.toString().padLeft(2, '0')}${t.minute.toString().padLeft(2, '0')}';
        out[idFor(c.spaceId, key)] = _item(
          c,
          p.treatment.medication,
          p.at,
          d.state == DoseState.given,
        );
      }
    }
    // As-needed doses of a treatment given today: they have no planned
    // slot, so c.doses doesn't list them.
    for (final log in c.logs) {
      if (!log.given || log.isOneTime || c.today(log.at) != today) continue;
      final t = c.treatments.where((x) => x.id == log.treatmentId).firstOrNull;
      if (t == null || t.schedule is! AsNeeded) continue;
      final id = log.id.startsWith('dose/') ? log.id.substring(5) : log.id;
      out[idFor(c.spaceId, 'given.$id')] = _item(c, t.medication, log.at, true);
    }
    for (final log in c.oneTimeOn(today)) {
      final id = log.id.startsWith('dose/') ? log.id.substring(5) : log.id;
      out[idFor(c.spaceId, 'once.$id')] = _item(
        c,
        log.medication!,
        log.at,
        true,
      );
    }
    return out;
  }

  /// Doses older than this are past for everyone: any Meds phone in the
  /// circle removes them, so a person deleted elsewhere doesn't stay in
  /// the hub.
  static const stale = Duration(hours: 48);

  /// Whether this phone removes [item], a Meds item in a circle that isn't
  /// wanted any more: a dose of a person this phone knows ([mine], Meds
  /// space ids), or anyone's dose that is [stale] at [nowUtc]. Other
  /// people's doses are left to their own caregivers, and Meds items that
  /// aren't doses are never removed here.
  static bool mayDelete(
    LocalItem item, {
    required Set<String> mine,
    DateTime? nowUtc,
  }) {
    final person = spaceOf(item.itemId);
    if (person == null) return false;
    if (mine.contains(person)) return true;
    final at = ZtFamilySummary.of(item.json)?.at;
    return nowUtc != null && at != null && nowUtc.difference(at) > stale;
  }

  /// What to save and delete in a circle: [want] for the people of this
  /// phone shown there, compared with what the circle holds (the shared
  /// [ztFamilyDiff], with Meds' [mayDelete]).
  static ZtFamilyChanges diff({
    required Iterable<LocalItem> existing,
    required Map<String, Map<String, Object?>> want,
    required Set<String> mine,
    DateTime? nowUtc,
  }) => ztFamilyDiff(
    existing: existing,
    want: want,
    app: app,
    mayDelete: (i) => mayDelete(i, mine: mine, nowUtc: nowUtc),
  );

  /// What Meds keeps in every circle this phone is in, for the shared
  /// publisher (`ztFamilyPublisherProvider`): in each circle, the doses of
  /// the people of [family] shown in it ([itemsFor]), the same items and
  /// ids as before the publisher.
  static ZtFamilyPublication publication(FamilyData family, DateTime nowUtc) {
    final mine = {for (final c in family.children) c.spaceId};
    return ZtFamilyPublication(
      app: app,
      want: (circle) => {
        for (final c in family.children)
          if (c.child.familyCircle == circle.spaceId) ...itemsFor(c, nowUtc),
      },
      mayDelete: (item, _) => mayDelete(item, mine: mine, nowUtc: nowUtc),
    );
  }

  /// Removes [spaceId]'s doses from [circleId], before the person is
  /// deleted (afterwards nothing would say they were this phone's).
  /// Nothing while the vault is locked.
  static Future<void> removePerson(
    ZtFamilyPublisher circles,
    String circleId,
    String spaceId,
  ) async {
    for (final circle in await circles.read()) {
      if (circle.spaceId != circleId) continue;
      for (final i in circle.itemsOf(app)) {
        if (spaceOf(i.itemId) == spaceId) {
          await circles.delete(circleId, i.itemId);
        }
      }
    }
  }
}
