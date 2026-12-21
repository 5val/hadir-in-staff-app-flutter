import 'dart:convert';

import 'device_clock.dart';
import 'time_anchor.dart';

/// Pemeriksaan sesi untuk buka kunci tanpa sinyal: token staff yang sudah
/// kedaluwarsa TIDAK boleh diperpanjang oleh buka kunci offline (request
/// online berikutnya pasti 401) -- wajib login online.
class OfflineSession {
  const OfflineSession._();

  /// `exp` JWT (epoch detik) atau null bila tidak terbaca.
  static int? jwtExp(String token) {
    final parts = token.split('.');
    if (parts.length < 2) return null;
    try {
      final payload = utf8
          .decode(base64Url.decode(base64Url.normalize(parts[1])));
      final m = jsonDecode(payload);
      final exp = m is Map ? m['exp'] : null;
      return exp is num ? exp.toInt() : null;
    } catch (_) {
      return null;
    }
  }

  /// Token masih berlaku menurut jam tepercaya (jangkar) bila ada, kalau tidak
  /// jam HP. Tanpa `exp` dianggap berlaku (server tetap yang memutuskan).
  static Future<bool> tokenStillValid(String? token, {DateTime? now}) async {
    if (token == null || token.isEmpty) return false;
    final exp = jwtExp(token);
    if (exp == null) return true;
    DateTime current = now ?? DateTime.now();
    if (now == null) {
      final anchor = await TimeAnchorStore.load();
      final clock = DeviceClock.instance;
      final el = await clock.elapsedRealtimeMs();
      final boot = await clock.bootCount();
      if (anchor != null && el != null) {
        current = anchor.trustedNow(el, boot) ?? current;
      }
    }
    return current.millisecondsSinceEpoch ~/ 1000 < exp;
  }
}
