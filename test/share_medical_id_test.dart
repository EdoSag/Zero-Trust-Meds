import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_meds/data/meds_data.dart';
import 'package:zerotrust_meds/l10n/generated/app_localizations.dart';
import 'package:zerotrust_meds/model/models.dart';
import 'package:zerotrust_meds/ui/share_medical_id_page.dart';

import 'medical_id_test.dart' show metformin, savtaId;
import 'support/phone.dart';

Future<ChildData> person(
  Phone phone,
  Child child, {
  MedicalId? id,
  List<Treatment> treatments = const [],
}) async {
  final space = await phone.spaces.create(myName: 'Mum');
  await space.save(Child.itemId, child.toJson());
  if (id != null) await space.save(MedicalId.itemId, id.toJson());
  for (final t in treatments) {
    await space.save(t.id, t.toJson());
  }
  return (await phone.child(space.id))!;
}

Widget app(List<ChildData> people, DateTime now, void Function(String?) done) =>
    ProviderScope(
      overrides: [
        familyProvider.overrideWith(
          (ref) async =>
              FamilyData(children: people, ready: true, loading: false),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: const [
          AppL10n.delegate,
          ZtL10n.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppL10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async => done(
                  await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => ShareMedicalIdPage(now: now),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  setUpAll(tzdata.initializeTimeZones);
  final now = DateTime.utc(2026, 1, 10, 12);

  testWidgets('"Me" is picked first; Share hands over that one card with '
      'the running medicines, paused and other people left out', (
    tester,
  ) async {
    late List<ChildData> people;
    await tester.runAsync(() async {
      final phone = await Phone(InMemorySpaceServer(), mum, 1).start();
      people = [
        await person(
          phone,
          const Child(name: 'Noa', timeZone: 'UTC'),
          id: const MedicalId(allergies: ['Eggs']),
        ),
        await person(
          phone,
          Child(
            name: 'Dana',
            timeZone: 'UTC',
            role: PersonRole.self,
            birthDate: LocalDate.parse('1990-05-04'),
          ),
          id: savtaId,
          treatments: [
            Treatment(
              id: 't1',
              medication: metformin,
              schedule: const FixedTimes([TimeOfDose(8, 0)]),
              startDate: LocalDate.parse('2026-01-01'),
            ),
            Treatment(
              id: 't2',
              medication: const Medication(
                id: 'm2',
                name: 'Ibuprofen',
                form: MedForm.tablet,
                amount: 1,
                unit: 'tablet',
              ),
              schedule: const FixedTimes([TimeOfDose(9, 0)]),
              startDate: LocalDate.parse('2026-01-01'),
              pauses: [Pause(DateTime.utc(2026, 1, 5))],
            ),
          ],
        ),
      ];
    });
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    String? answer = 'unset';
    await tester.pumpWidget(app(people, now, (v) => answer = v));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Whose Medical ID?'), findsOneWidget);
    final group = tester.widget<RadioGroup<String>>(
      find.byType(RadioGroup<String>),
    );
    expect(group.groupValue, people[1].spaceId);
    // The button is on the screen, under the people, full width.
    final button = tester.getRect(
      find.byKey(const ValueKey('share-with-phone')),
    );
    expect(button.top, greaterThan(tester.getRect(find.text('Dana')).bottom));
    expect(button.bottom, lessThan(900));
    expect(button.width, greaterThan(300));

    await tester.tap(find.byKey(const ValueKey('share-with-phone')));
    await tester.pumpAndSettle();
    final card = jsonDecode(answer!) as Map<String, Object?>;
    expect(card['v'], 1);
    expect(card['person'], 'Dana');
    expect(card['born'], '1990-05-04');
    expect(card['bloodType'], 'A+');
    expect(card['allergies'], ['Penicillin', 'Peanuts']);
    expect(card['conditions'], ['Type 2 diabetes']);
    expect(card['notes'], 'Has a pacemaker');
    expect(card['contacts'], [
      {'name': 'Dana', 'phone': '050-1234567'},
    ]);
    final medicines = (card['medicines'] as List).cast<String>();
    expect(medicines, hasLength(1));
    expect(medicines.single, contains('Metformin'));
    expect(card['at'], now.toIso8601String());
    expect(jsonEncode(card), isNot(contains('Eggs')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('with several people and no "Me", nothing is shared until one '
      'is picked; going back shares nothing', (tester) async {
    late List<ChildData> people;
    await tester.runAsync(() async {
      final phone = await Phone(InMemorySpaceServer(), mum, 1).start();
      people = [
        await person(phone, const Child(name: 'Noa', timeZone: 'UTC')),
        await person(phone, const Child(name: 'Omer', timeZone: 'UTC')),
      ];
    });
    String? answer = 'unset';
    await tester.pumpWidget(app(people, now, (v) => answer = v));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('share-with-phone'));
    expect(tester.widget<FilledButton>(button).onPressed, isNull);

    await tester.tap(find.text('Omer'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(find.textContaining('still empty'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(answer, isNull);
  });
}
