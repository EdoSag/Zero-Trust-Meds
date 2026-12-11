import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// ZT Phone opened Meds to ask for one person's Medical ID, which it then
/// shows on the lock screen in an emergency. The Android side has already
/// checked that the asking app is signed with this app's own key (see
/// `MedicalIdShare.kt`).
class MedicalIdRequest {
  const MedicalIdRequest._();
  static const _channel = MethodChannel('zt_meds/medical_id_share');

  static bool get _android => !kIsWeb && Platform.isAndroid;

  /// Whether this screen was opened by ZT Phone for a Medical ID.
  static Future<bool> requested() async {
    if (!_android) return false;
    try {
      return await _channel.invokeMethod<bool>('isRequest') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Answers ZT Phone with the [card] the user agreed to share (null:
  /// nothing) and closes the screen.
  static Future<void> finish(String? card) async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<void>('finish', {'card': card});
    } on MissingPluginException {
      // Not running on the Android app (tests).
    } on PlatformException {
      // Nothing to answer.
    }
  }
}
