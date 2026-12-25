import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:zero_trust_core/zero_trust_core.dart';

import 'app/app_gate.dart';
import 'app/meds_config.dart';
import 'l10n/generated/app_localizations.dart';
import 'reminders/reminder_scheduler.dart';
import 'ui/sharing_pages.dart';

/// The core's start (ztRunApp): the language picked in Settings, the
/// account server and the links in account emails (ZtEmailLinks), all
/// before the first frame, then the app.
Future<void> main() => ztRunApp(
  config: medsAppConfig,
  beforeStart: () => dotenv.load(fileName: '.env'),
  server: () => ZtServer.fromEnv(dotenv.env),
  overrides: [ztSpacePolicyProvider.overrideWithValue(medsSpacePolicy)],
  prepare: () {
    // Catches the reminder (or "Mark as given") that started the app,
    // before it's unlocked. Also loads the time zone database
    // (zt_reminders), which the children's own zones are read from.
    final reminders = MedsReminders.forThisPlatform();
    reminders.initialize().ignore();
    return [reminderSchedulerProvider.overrideWithValue(reminders)];
  },
  app: const ZeroTrustMedsApp(),
);

class ZeroTrustMedsApp extends StatelessWidget {
  const ZeroTrustMedsApp({super.key, this.home = const AppGate()});

  final Widget home;

  @override
  Widget build(BuildContext context) => ZtAppFrame(
    // On-device task switcher label; the store name is Zero-Trust Meds.
    title: 'ZT Meds',
    localizationsDelegates: const [AppL10n.delegate],
    // Meds' words ("Admin", "Caregiver") on the shared sharing screens.
    builder: (context, child) => medsSharingScope(child!),
    home: home,
  );
}
