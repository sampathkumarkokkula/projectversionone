import 'package:flutter/services.dart';

import '../../domain/lock_service.dart';

/// Android `SystemClock.elapsedRealtime()` and the boot count, through
/// MainActivity. Moving the wall clock does not change either, so password
/// lockouts cannot be skipped by changing the date.
class PlatformUptimeClock implements UptimeClock {
  const PlatformUptimeClock();

  static const _channel = MethodChannel('bvm/uptime');

  @override
  Future<({int elapsedMs, String boot})?> now() async {
    try {
      final result = await _channel.invokeMapMethod<String, Object?>('now');
      final elapsed = result?['elapsed'];
      final boot = result?['boot'];
      if (elapsed is! int || boot == null) return null;
      return (elapsedMs: elapsed, boot: '$boot');
    } on Object {
      return null;
    }
  }
}
