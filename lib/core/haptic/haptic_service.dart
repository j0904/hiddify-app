import 'package:flutter/services.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'haptic_service.g.dart';

@Riverpod(keepAlive: true)
class HapticService extends _$HapticService {
  @override
  bool build() {
    return _preferences.getBool(hapticFeedbackPrefKey) ?? true;
  }

  static const String hapticFeedbackPrefKey = "haptic_feedback";
  SharedPreferences get _preferences => ref.read(sharedPreferencesProvider).requireValue;

  Future<void> updatePreference(bool value) async {
    state = value;
    await _preferences.setBool(hapticFeedbackPrefKey, value);
  }

  // Haptics are decoration: a platform without a vibrator (HarmonyOS's engine has no handler for
  // HapticFeedback.vibrate, it answers PlatformException 201) must not abort the action that asked
  // for the tap — connect() did exactly that before this guard.
  Future<void> lightImpact() => _impact(HapticFeedback.lightImpact);

  Future<void> mediumImpact() => _impact(HapticFeedback.mediumImpact);

  Future<void> heavyImpact() => _impact(HapticFeedback.heavyImpact);

  Future<void> _impact(Future<void> Function() feedback) async {
    if (!state) return;
    try {
      await feedback();
    } on PlatformException {
      // no vibrator on this platform
    } on MissingPluginException {
      // same, for engines that do not wire the channel at all
    }
  }
}
