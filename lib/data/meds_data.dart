import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import '../logic/dose_logic.dart';
import '../logic/stock.dart';
import '../model/models.dart';
import 'family_circle.dart';

/// Bumped after every local write, so screens update at once even offline
/// (the sync status, which also refreshes them, changes only on sync).
final medsRevisionProvider = NotifierProvider<MedsRevision, int>(
  MedsRevision.new,
);

class MedsRevision extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

/// The id a child kept on this device only gets in place of a space id
/// (see [DeviceChildren]).
const deviceChildPrefix = 'device-';

/// Whether [spaceId] names a child kept on this device only (in the app's
/// own vault) rather than in a shared space.
bool isDeviceChild(String spaceId) => spaceId.startsWith(deviceChildPrefix);

/// One child: their shared space, profile, treatments and dose records.
///
/// Without an account (or before a caregiver is invited) a child has no
/// shared space: their records are kept in the app's own vault, on this
/// device only, and [entry] is null.
class ChildData {
  ChildData({
    this.entry,
    String? spaceId,
    this.ownerName = '',
    required this.child,
    required this.medications,
    required this.treatments,
    required this.logs,
    required this.zone,
    this.stocks = const [],
    this.medicalId = const MedicalId(),
  }) : _spaceId = spaceId ?? entry!.info.id;

  /// The child's shared space; null for a child kept on this device only.
  final SpaceEntry? entry;

  /// The name of this account (or of the person using the app without
  /// one), for a child kept on this device only, where every record is
  /// theirs.
  final String ownerName;
  final Child child;

  /// Medicines saved in this child's space.
  final List<Medication> medications;
  final List<Treatment> treatments;
  final List<DoseLog> logs;
  final tz.Location zone;

  /// Supply counts (see [MedStock]); possibly several per medicine, when
  /// two caregivers counted at once. The newest one counts.
  final List<MedStock> stocks;

  /// Allergies, conditions, blood type and emergency contacts.
  final MedicalId medicalId;

  final String _spaceId;
  String get spaceId => _spaceId;

  /// Kept in the app's own vault, not in a shared space.
  bool get onDevice => entry == null;
  SharedSpace get space => entry!.space!;
  bool get isAdmin => onDevice || space.isAdmin;
  List<SpaceMember> get caregivers => onDevice ? const [] : space.members;
  Duration get missedAfter => Duration(minutes: child.missedAfterMinutes);

  /// Who logged a dose, by the name they gave when joining.
  String nameOf(String userId) {
    if (onDevice) return ownerName.isEmpty ? '?' : ownerName;
    final m = space.roster[userId];
    return m == null || m.name.isEmpty ? '?' : m.name;
  }

  LocalDate today(DateTime nowUtc) => ChildClock.today(zone, nowUtc);

  /// Treatments still running today (paused ones included).
  List<Treatment> active(DateTime nowUtc) {
    final day = today(nowUtc);
    return [
      for (final t in treatments)
        if (!t.isFinishedBy(day)) t,
    ];
  }

  /// Finished or ended treatments, newest first.
  List<Treatment> history(DateTime nowUtc) {
    final day = today(nowUtc);
    return [
      for (final t in treatments)
        if (t.isFinishedBy(day)) t,
    ]..sort((a, b) => b.lastDay!.compareTo(a.lastDay!));
  }

  List<DoseLog> logsOf(String treatmentId) => [
    for (final l in logs)
      if (l.treatmentId == treatmentId) l,
  ];

  /// The planned doses of [day] with their status, by time.
  List<DoseStatus> doses(LocalDate day, DateTime nowUtc) {
    final out = <DoseStatus>[];
    for (final t in treatments) {
      for (final d in ChildClock.planned(t, zone, day, day)) {
        out.add(
          DoseRules.statusOf(d, logsOf(t.id), nowUtc, missedAfter: missedAfter),
        );
      }
    }
    out.sort((a, b) => a.dose.at.compareTo(b.dose.at));
    return out;
  }

  /// Every planned dose of [t] up to today, with its status.
  List<DoseStatus> dosesOf(
    Treatment t,
    DateTime nowUtc, {
    LocalDate? from,
    LocalDate? to,
  }) {
    final end = to ?? today(nowUtc);
    final logs = logsOf(t.id);
    return [
      for (final d in ChildClock.planned(t, zone, from ?? t.startDate, end))
        DoseRules.statusOf(d, logs, nowUtc, missedAfter: missedAfter),
    ];
  }

  /// What [DoseGuard] weighs before giving [t]: its own records and
  /// one-time doses of the same medicine.
  List<DoseLog> guardLogsOf(Treatment t) => [
    for (final l in logs)
      if (l.treatmentId == t.id ||
          (l.isOneTime && l.medication!.sameNameAs(t.medication)))
        l,
  ];

  /// One-time doses (given outside any treatment), newest first.
  List<DoseLog> get oneTimeLogs => [
    for (final l in logs)
      if (l.isOneTime) l,
  ]..sort((a, b) => b.at.compareTo(a.at));

  /// One-time doses given on [day] in the child's calendar, by time.
  List<DoseLog> oneTimeOn(LocalDate day) => [
    for (final l in oneTimeLogs.reversed)
      if (today(l.at) == day) l,
  ];

  /// The medicine a record is about: its own for a one-time dose, else its
  /// treatment's. Null when the treatment was deleted.
  Medication? medicineOf(DoseLog log) =>
      log.medication ??
      treatments.where((t) => t.id == log.treatmentId).firstOrNull?.medication;

  /// The newest dose of a medicine called [name] given in the 24 hours
  /// before [atUtc], one-time or from a treatment. Shown before logging a
  /// one-time dose so nobody doubles up by accident.
  DoseLog? lastGivenNamed(String name, DateTime atUtc) {
    final key = name.trim().toLowerCase();
    if (key.isEmpty) return null;
    DoseLog? best;
    for (final l in logs) {
      if (!l.given) continue;
      if (medicineOf(l)?.name.trim().toLowerCase() != key) continue;
      if (l.at.isAfter(atUtc.add(const Duration(minutes: 1))) ||
          atUtc.difference(l.at) > const Duration(hours: 24)) {
        continue;
      }
      if (best == null || l.at.isAfter(best.at)) best = l;
    }
    return best;
  }

  /// The medicine as a record says it was given: a one-time dose's own,
  /// or the treatment's with the amount and unit logged at the time.
  Medication? givenAs(DoseLog log) {
    final m = medicineOf(log);
    if (m == null || log.isOneTime || log.amount == null) return m;
    return Medication(
      id: m.id,
      name: m.name,
      form: m.form,
      amount: log.amount,
      unit: log.unit ?? m.unit,
      notes: m.notes,
    );
  }

  /// The newest count of [m] (same name and unit), if anyone counted it.
  MedStock? stockFor(Medication m) {
    MedStock? best;
    for (final s in stocks) {
      if (!s.isFor(m)) continue;
      if (best == null || s.countedAt.isAfter(best.countedAt)) best = s;
    }
    return best;
  }

  /// How much of [m] is left and when it runs out; null when nobody
  /// counted it. Only doses in the count's unit are taken off, each with
  /// the amount given at the time. A medicine counted in doses (no unit)
  /// loses one per dose, whatever amount it has.
  StockStatus? stockOf(Medication m, DateTime nowUtc) {
    final stock = stockFor(m);
    if (stock == null) return null;
    bool same(Medication x) =>
        x.name.trim().toLowerCase() == m.name.trim().toLowerCase() &&
        (stock.unit == null || x.stockUnit == stock.unit);
    final day = today(nowUtc);
    var planned = 0.0;
    for (final t in active(nowUtc)) {
      if (!same(t.medication)) continue;
      if (t.isPaused || !t.runsOn(day)) continue;
      final s = t.schedule;
      if (s is FixedTimes) {
        planned += s.times.length * _perDose(t.medication);
      }
    }
    return StockMath.of(
      stock: stock,
      given: [
        for (final l in logs)
          if (l.given)
            if (givenAs(l) case final g? when same(g))
              (at: l.at, amount: _perDose(g)),
      ],
      plannedPerDay: planned,
      nowUtc: nowUtc,
      today: day,
    );
  }

  /// What one dose of [m] takes off its count: the amount when the count
  /// is in a unit (5 ml), else one dose.
  static double _perDose(Medication m) =>
      m.stockUnit.isEmpty ? 1 : (m.amount ?? 1);

  /// As-needed treatments running today.
  List<Treatment> asNeeded(DateTime nowUtc) => [
    for (final t in active(nowUtc))
      if (t.schedule is AsNeeded && !t.isPaused && t.runsOn(today(nowUtc))) t,
  ];
}

/// A child's space this account joined but an admin hasn't confirmed yet
/// (or this device can't vouch for it yet).
class PendingChild {
  const PendingChild(this.entry);
  final SpaceEntry entry;
  String get spaceId => entry.info.id;
  String? get code => entry.joinCode;
}

class FamilyData {
  const FamilyData({
    this.children = const [],
    this.pending = const [],
    this.ready = false,
    this.loading = true,
    this.error,
  });

  final List<ChildData> children;
  final List<PendingChild> pending;

  /// Spaces can be created and joined (the vault is open).
  final bool ready;
  final bool loading;
  final Object? error;

  ChildData? child(String spaceId) {
    for (final c in children) {
      if (c.spaceId == spaceId) return c;
    }
    return null;
  }

  /// The family's medicine list: every medicine in the children this
  /// account manages, once each.
  List<Medication> get medications {
    final seen = <String, Medication>{};
    for (final c in children) {
      if (!c.isAdmin) continue;
      for (final m in c.medications) {
        seen.putIfAbsent(m.sameKey, () => m);
      }
    }
    return seen.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
}

tz.Location zoneOf(String name) {
  try {
    return tz.getLocation(name);
  } on Object {
    return tz.UTC;
  }
}

/// Reads one space's items into a [ChildData]; null when the space has no
/// child profile yet (just created, or not yet synced here).
Future<ChildData?> readChild(SpaceEntry e) async {
  final space = e.space;
  if (space == null) return null;
  return childFromItems(await space.store.all(), entry: e);
}

/// Reads one child's records into a [ChildData]; null when there is no
/// child profile among them. [entry] is the child's shared space, or null
/// for a child kept on this device only (then [spaceId] names them).
ChildData? childFromItems(
  Iterable<LocalItem> items, {
  SpaceEntry? entry,
  String? spaceId,
  String ownerName = '',
}) {
  Child? child;
  final meds = <Medication>[];
  final treatments = <Treatment>[];
  final logs = <DoseLog>[];
  final stocks = <MedStock>[];
  var medicalId = const MedicalId();
  for (final item in items) {
    final j = item.json;
    if (item.deleted || j == null) continue;
    try {
      switch (j['kind']) {
        case Child.kind:
          child = Child.fromJson(j);
        case Medication.kind:
          meds.add(Medication.fromJson(item.itemId, j));
        case Treatment.kind:
          treatments.add(Treatment.fromJson(item.itemId, j));
        case DoseLog.kind:
          logs.add(DoseLog.fromJson(item.itemId, j));
        case MedStock.kind:
          stocks.add(MedStock.fromJson(item.itemId, j));
        case MedicalId.kind:
          medicalId = MedicalId.fromJson(j);
      }
    } on Object {
      // A record from a newer version of the app: skipped, not fatal.
    }
  }
  if (child == null) return null;
  return ChildData(
    entry: entry,
    spaceId: spaceId,
    ownerName: ownerName,
    child: child,
    medications: meds,
    treatments: treatments,
    logs: logs,
    zone: zoneOf(child.timeZone),
    stocks: stocks,
    medicalId: medicalId,
  );
}

final familyProvider = FutureProvider<FamilyData>((ref) async {
  ref.watch(medsRevisionProvider);
  final spaces = ref.watch(ztSpacesProvider);
  final local = ref.watch(ztLocalVaultOpenProvider);
  final children = <ChildData>[];
  final pending = <PendingChild>[];
  // Children kept on this device only, in the app's own vault: every
  // child without an account, and those brought into an account until a
  // caregiver is invited.
  if (ref.watch(vaultControllerProvider) is VaultUnlocked) {
    ref.watch(ztSyncControllerProvider);
    final store = await ref.watch(ztLocalStoreProvider.future);
    final me = MeProfile.fromJson((await store.get(MeProfile.itemId))?.json);
    children.addAll(
      DeviceChildren.read(await store.all(), ownerName: me.name),
    );
  }
  for (final e in spaces.entries) {
    if (e.space == null) {
      pending.add(PendingChild(e));
      continue;
    }
    final c = await readChild(e);
    if (c != null) {
      children.add(c);
    } else if (!e.space!.isAdmin) {
      // Confirmed, but the profile hasn't arrived yet.
      pending.add(PendingChild(e));
    }
  }
  children.sort(
    (a, b) => a.child.name.toLowerCase().compareTo(b.child.name.toLowerCase()),
  );
  return FamilyData(
    children: children,
    pending: pending,
    // Without an account children are added on this device, no spaces
    // needed.
    ready: spaces.ready || local,
    loading: !local && spaces.loading,
    error: local ? null : spaces.error,
  );
});

/// Children kept in the app's own vault rather than a shared space: each
/// record of such a child is an item `child/<id>/<record id>`, where `<id>`
/// starts with [deviceChildPrefix].
abstract final class DeviceChildren {
  static const _prefix = 'child/';

  /// The item id of [recordId] of device child [spaceId].
  static String itemId(String spaceId, String recordId) =>
      '$_prefix$spaceId/$recordId';

  /// The device child an item belongs to, and its record id; null for any
  /// other item.
  static (String, String)? parse(String itemId) {
    if (!itemId.startsWith('$_prefix$deviceChildPrefix')) return null;
    final rest = itemId.substring(_prefix.length);
    final slash = rest.indexOf('/');
    if (slash < 1 || slash == rest.length - 1) return null;
    return (rest.substring(0, slash), rest.substring(slash + 1));
  }

  /// Every device child among the app's own [items].
  static List<ChildData> read(
    Iterable<LocalItem> items, {
    String ownerName = '',
  }) {
    final bySpace = <String, List<LocalItem>>{};
    for (final item in items) {
      final parsed = parse(item.itemId);
      if (parsed == null) continue;
      final (spaceId, recordId) = parsed;
      // Read back under the record's own id, as in a shared space.
      bySpace
          .putIfAbsent(spaceId, () => [])
          .add(
            LocalItem(
              itemId: recordId,
              updatedAt: item.updatedAt,
              json: item.json,
              deleted: item.deleted,
            ),
          );
    }
    return [
      for (final e in bySpace.entries)
        ?childFromItems(e.value, spaceId: e.key, ownerName: ownerName),
    ];
  }
}

/// What this account says about itself: the name other caregivers see, and
/// that it read the "not medical advice" notice. Kept encrypted in the
/// app's own vault, so all the account's phones share it.
class MeProfile {
  const MeProfile({this.name = '', this.disclaimerAccepted = false});

  factory MeProfile.fromJson(Map<String, Object?>? j) => MeProfile(
    name: j?['name'] as String? ?? '',
    disclaimerAccepted: j?['disclaimerAccepted'] as bool? ?? false,
  );

  static const itemId = 'meds.me';

  final String name;
  final bool disclaimerAccepted;

  Map<String, Object?> toJson() => {
    'kind': 'meds.me',
    'name': name,
    'disclaimerAccepted': disclaimerAccepted,
  };
}

final meProvider = FutureProvider<MeProfile>((ref) async {
  ref.watch(medsRevisionProvider);
  ref.watch(ztSyncControllerProvider);
  final store = await ref.watch(ztLocalStoreProvider.future);
  final item = await store.get(MeProfile.itemId);
  return MeProfile.fromJson(item == null || item.deleted ? null : item.json);
});

/// Every change Meds makes, as one place to read the rules from.
class MedsActions {
  MedsActions(this.ref);
  final Ref ref;

  SpacesController get _spaces => ref.read(ztSpacesProvider.notifier);

  /// The account, or this device's own vault without one.
  String get myUserId => ref.read(ztVaultOwnerProvider) ?? '';

  SyncController get _own => ref.read(ztSyncControllerProvider.notifier);

  /// Saves a record of a child: in their shared space, or in the app's own
  /// vault for a child kept on this device only.
  Future<void> _save(String spaceId, String id, Map<String, Object?> json) =>
      isDeviceChild(spaceId)
      ? _own.save(DeviceChildren.itemId(spaceId, id), json)
      : _spaces.save(spaceId, id, json);

  Future<void> _delete(String spaceId, String id) => isDeviceChild(spaceId)
      ? _own.delete(DeviceChildren.itemId(spaceId, id))
      : _spaces.delete(spaceId, id);

  /// Sends a caregiver's record at once (nothing to send for a child kept
  /// on this device only; the app's own sync takes those).
  void _syncNow(String spaceId) {
    if (isDeviceChild(spaceId)) return;
    unawaited(_spaces.syncNow(spaceId).catchError((Object _) {}));
  }

  void _changed() => ref.read(medsRevisionProvider.notifier).bump();

  Future<void> saveMe(MeProfile me) async {
    await ref
        .read(ztSyncControllerProvider.notifier)
        .save(MeProfile.itemId, me.toJson());
    _changed();
  }

  /// A new child gets a new space, with this account as its admin.
  ///
  /// Without an account the child is kept on this device only, in the
  /// app's own vault; inviting a caregiver later gives them a space
  /// ([shareChild]).
  Future<String> addChild(Child child, {required String myName}) async {
    final String spaceId;
    if (ref.read(ztLocalVaultOpenProvider)) {
      spaceId = '$deviceChildPrefix${newUuid()}';
    } else {
      spaceId = (await _spaces.create(myName: myName)).id;
    }
    await _save(spaceId, Child.itemId, child.toJson());
    _changed();
    return spaceId;
  }

  /// Moves a child kept on this device only (from before an account) into
  /// a new shared space, so caregivers can be invited. Returns the space's
  /// id. Every record keeps its id; the copies in the app's own vault go
  /// once all are in the space.
  Future<String> shareChild(ChildData c, {required String myName}) async {
    if (!c.onDevice) return c.spaceId;
    final store = await ref.read(ztLocalStoreProvider.future);
    final records = <(String, String, Map<String, Object?>)>[];
    for (final item in await store.all()) {
      final parsed = DeviceChildren.parse(item.itemId);
      final json = item.json;
      if (parsed == null || parsed.$1 != c.spaceId) continue;
      if (item.deleted || json == null) continue;
      records.add((item.itemId, parsed.$2, json));
    }
    final space = await _spaces.create(myName: myName);
    // Doses logged without an account name the device as their author:
    // in the space they are this account's.
    final me = myUserId;
    for (final (_, id, json) in records) {
      final by = json['by'];
      await _spaces.save(space.id, id, {
        ...json,
        if (by == ztLocalOwnerId && me.isNotEmpty) 'by': me,
      });
    }
    // Shown in a ZT Family circle under the old id: those doses leave the
    // hub, and the next sync shows them under the new one.
    await _leaveCircle(c.spaceId);
    for (final (itemId, _, _) in records) {
      await _own.delete(itemId);
    }
    _changed();
    return space.id;
  }

  Future<void> saveChild(String spaceId, Child child) async {
    await _save(spaceId, Child.itemId, child.toJson());
    _changed();
  }

  Future<void> saveMedicalId(String spaceId, MedicalId id) async {
    await _save(spaceId, MedicalId.itemId, id.toJson());
    _changed();
  }

  /// Deletes the child and every record about them, for every caregiver.
  Future<void> deleteChild(String spaceId) async {
    // Shown in a ZT Family circle: its doses leave the hub first.
    await _leaveCircle(spaceId);
    if (isDeviceChild(spaceId)) {
      final store = await ref.read(ztLocalStoreProvider.future);
      for (final item in await store.all()) {
        if (item.deleted) continue;
        if (DeviceChildren.parse(item.itemId)?.$1 == spaceId) {
          await _own.delete(item.itemId);
        }
      }
    } else {
      await _spaces.deleteSpace(spaceId);
    }
    _changed();
  }

  /// Removes the child's dose summaries from the ZT Family circle they
  /// are shown in, if any.
  Future<void> _leaveCircle(String spaceId) async {
    final family = ref.read(familyProvider).value;
    final circle = family?.child(spaceId)?.child.familyCircle;
    if (circle == null) return;
    try {
      await FamilyCircleDoses.removePerson(
        ref.read(ztFamilyPublisherProvider),
        circle,
        spaceId,
      );
    } on Object {
      // Offline or not in the circle any more: the copies go once they
      // are past (FamilyCircleDoses.stale).
    }
  }

  Future<void> leaveChild(String spaceId) async {
    await _spaces.leave(spaceId);
    _changed();
  }

  /// Saves [m] in the child's space, reusing the same medicine there when
  /// it already exists. Returns the saved medicine.
  Future<Medication> saveMedication(ChildData c, Medication m) async {
    var id = m.id;
    if (id.isEmpty || !c.medications.any((x) => x.id == id)) {
      final same = c.medications.where((x) => x.sameKey == m.sameKey);
      id = same.isNotEmpty ? same.first.id : newUuid();
    }
    final saved = Medication(
      id: id,
      name: m.name.trim(),
      form: m.form,
      amount: m.amount,
      unit: m.unit,
      notes: m.notes,
    );
    await _save(c.spaceId, id, saved.toJson());
    _changed();
    return saved;
  }

  /// Changes a medicine in every child this account manages, so the
  /// family list stays one list. Running treatments keep their copy.
  Future<void> updateMedicationEverywhere(
    FamilyData family,
    Medication old,
    Medication updated,
  ) async {
    for (final c in family.children) {
      if (!c.isAdmin) continue;
      for (final m in c.medications) {
        if (m.sameKey != old.sameKey) continue;
        await _save(
          c.spaceId,
          m.id,
          Medication(
            id: m.id,
            name: updated.name.trim(),
            form: updated.form,
            amount: updated.amount,
            unit: updated.unit,
            notes: updated.notes,
          ).toJson(),
        );
      }
    }
    _changed();
  }

  Future<void> deleteMedicationEverywhere(
    FamilyData family,
    Medication med,
  ) async {
    for (final c in family.children) {
      if (!c.isAdmin) continue;
      for (final m in c.medications) {
        if (m.sameKey == med.sameKey) await _delete(c.spaceId, m.id);
      }
    }
    _changed();
  }

  /// Saves a new or edited treatment, and says what became of new times
  /// (see [TreatmentEdit.plan]).
  Future<TimesEdit> saveTreatment(
    ChildData c,
    Treatment t,
    LocalDate today,
  ) async {
    final old = c.treatments.where((x) => x.id == t.id).firstOrNull;
    final plan = TreatmentEdit.plan(
      old: old,
      edited: t,
      today: today,
      hasLogs: old != null && c.logsOf(old.id).isNotEmpty,
    );
    for (final x in plan) {
      await _saveOne(c, x);
    }
    if (plan.length > 1) return TimesEdit.fromTomorrow;
    return identical(plan.single, t) ? TimesEdit.saved : TimesEdit.kept;
  }

  Future<String> _saveOne(ChildData c, Treatment t) async {
    final id = t.id.isEmpty ? newUuid() : t.id;
    final med = await saveMedication(c, t.medication);
    final saved = Treatment(
      id: id,
      medication: med,
      schedule: t.schedule,
      startDate: t.startDate,
      days: t.days,
      pauses: t.pauses,
      endedOn: t.endedOn,
    );
    await _save(c.spaceId, id, saved.toJson());
    _changed();
    return id;
  }

  Future<void> pauseTreatment(ChildData c, Treatment t, DateTime nowUtc) =>
      _put(c, t.copyWith(pauses: [...t.pauses, Pause(nowUtc)]));

  Future<void> resumeTreatment(ChildData c, Treatment t, DateTime nowUtc) {
    if (!t.isPaused) return Future.value();
    final pauses = [...t.pauses];
    pauses[pauses.length - 1] = Pause(pauses.last.from, nowUtc);
    return _put(c, t.copyWith(pauses: pauses));
  }

  /// Ends the treatment after today's doses (it moves to history tomorrow).
  Future<void> endTreatment(ChildData c, Treatment t, LocalDate lastDay) =>
      _put(c, t.copyWith(endedOn: lastDay));

  Future<void> deleteTreatment(ChildData c, Treatment t) async {
    await _delete(c.spaceId, t.id);
    for (final l in c.logsOf(t.id)) {
      await _delete(c.spaceId, l.id);
    }
    _changed();
  }

  Future<void> _put(ChildData c, Treatment t) async {
    await _save(c.spaceId, t.id, t.toJson());
    _changed();
  }

  /// Records a dose as given (or skipped). Each record is a new item, so a
  /// second caregiver's record never overwrites the first.
  Future<DoseLog> logDose(
    ChildData c, {
    required Treatment treatment,
    required DateTime at,
    PlannedDose? slot,
    DoseAction action = DoseAction.given,
    String reason = '',
  }) async {
    final log = DoseLog(
      id: 'dose/${newUuid()}',
      treatmentId: treatment.id,
      action: action,
      at: at.toUtc(),
      byUserId: myUserId,
      slotDate: slot?.date,
      slotTime: slot?.time,
      reason: reason,
      loggedAt: DateTime.now().toUtc(),
      // The dose as it is now; a later edit of the treatment doesn't
      // change what was given.
      amount: action == DoseAction.given ? treatment.medication.amount : null,
      unit: action == DoseAction.given && treatment.medication.amount != null
          ? treatment.medication.unit.trim()
          : null,
    );
    await _save(c.spaceId, log.id, log.toJson());
    _changed();
    _syncNow(c.spaceId);
    return log;
  }

  /// Records a one-time dose: a medicine given once, outside any
  /// treatment. Any caregiver may log one.
  Future<DoseLog> logOneTimeDose(
    ChildData c, {
    required Medication medication,
    required DateTime at,
    String reason = '',
  }) async {
    final log = DoseLog(
      id: 'dose/${newUuid()}',
      treatmentId: '',
      action: DoseAction.given,
      at: at.toUtc(),
      byUserId: myUserId,
      reason: reason.trim(),
      loggedAt: DateTime.now().toUtc(),
      medication: Medication(
        id: medication.id,
        name: medication.name.trim(),
        form: medication.form,
        amount: medication.amount,
        unit: medication.unit.trim(),
        notes: medication.notes,
      ),
    );
    await _save(c.spaceId, log.id, log.toJson());
    _changed();
    _syncNow(c.spaceId);
    return log;
  }

  Future<void> updateLog(ChildData c, DoseLog log) async {
    await _save(c.spaceId, log.id, log.toJson());
    _changed();
  }

  /// Records how much of a medicine is left now. Updates the newest count
  /// of it when there is one, so the space keeps one record per medicine.
  Future<void> countStock(
    ChildData c, {
    required Medication medicine,
    required double count,
    required int warnDays,
  }) async {
    final old = c.stockFor(medicine);
    final stock = MedStock(
      // A count from before units were kept is updated in place, and
      // gets its unit now.
      id: old?.id ?? '${MedStock.prefix}${newUuid()}',
      medicine: medicine.name.trim(),
      count: count,
      countedAt: DateTime.now().toUtc(),
      warnDays: warnDays,
      byUserId: myUserId,
      unit: medicine.stockUnit,
    );
    await _save(c.spaceId, stock.id, stock.toJson());
    _changed();
    _syncNow(c.spaceId);
  }

  /// Stops counting a medicine: every count of it is deleted.
  Future<void> stopCounting(ChildData c, Medication medicine) async {
    for (final s in c.stocks) {
      if (s.isFor(medicine)) await _delete(c.spaceId, s.id);
    }
    _changed();
  }

  /// Undo: the record is deleted for everyone.
  Future<void> deleteLog(ChildData c, DoseLog log) async {
    await _delete(c.spaceId, log.id);
    _changed();
  }
}

final medsActionsProvider = Provider<MedsActions>(MedsActions.new);
