import 'package:wakelock_plus/wakelock_plus.dart';

/// Safe wrapper around `wakelock_plus` so Drive mode keeps the screen awake
/// without crashing in headless widget tests or unsupported platforms.
class ScreenWakelockService {
  final Future<void> Function(bool enable)? _overrideToggle;
  bool _enabled = false;

  // Dart 3.12 private named parameter: callers still pass `overrideToggle:`.
  ScreenWakelockService({this._overrideToggle});

  bool get isEnabled => _enabled;

  Future<void> setEnabled(bool enable) async {
    if (_enabled == enable) return;
    _enabled = enable;
    try {
      if (_overrideToggle != null) {
        await _overrideToggle(enable);
      } else {
        await WakelockPlus.toggle(enable: enable);
      }
    } catch (_) {
      // Ignore platform channel errors in headless test environments
    }
  }
}
