import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'offline_storage.dart';

/// Verifikator passcode lokal (Sprint 7): passcode hanya di-hash di server, jadi
/// tanpa sinyal app tidak bisa membukanya. Setelah login/set passcode online
/// yang berhasil, simpan PBKDF2-HMAC-SHA256 (salt acak, >= 100k iterasi) di
/// penyimpanan aman. Offline: buka kunci terhadap verifikator ini. 5 kali
/// salah -> verifikator dihapus, wajib online lagi.
class OfflinePasscode {
  const OfflinePasscode._();

  static const int iterations = 100000;
  static const int maxAttempts = 5;
  static const _key = 'offline_passcode_verifier';

  /// PBKDF2-HMAC-SHA256, [dkLen] byte (<= 32 untuk satu blok).
  static Uint8List pbkdf2(
      List<int> password, List<int> salt, int iterations, int dkLen) {
    assert(dkLen <= 32);
    final hmac = Hmac(sha256, password);
    // U1 = HMAC(P, S || INT(1))
    final first = Uint8List(salt.length + 4)
      ..setRange(0, salt.length, salt)
      ..[salt.length + 3] = 1;
    var u = hmac.convert(first).bytes;
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    return Uint8List.sublistView(t, 0, dkLen);
  }

  static Future<Uint8List> _derive(
      String passcode, List<int> salt, int iter) async {
    final pw = utf8.encode(passcode);
    // Berat di HP murah (puluhan ribu HMAC): jangan di isolate UI.
    return Isolate.run(() => pbkdf2(pw, salt, iter, 32));
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// Simpan verifikator untuk [staffId]. Best-effort (tidak melempar).
  /// [iter] hanya untuk test.
  static Future<void> store(String staffId, String passcode,
      {int iter = iterations, Random? rng}) async {
    try {
      final r = rng ?? Random.secure();
      final salt = Uint8List.fromList(List.generate(16, (_) => r.nextInt(256)));
      final hash = await _derive(passcode, salt, iter);
      await OfflineStorage.instance.write(
        _key,
        jsonEncode({
          'v': 1,
          'staffId': staffId,
          'salt': base64Encode(salt),
          'iter': iter,
          'hash': base64Encode(hash),
          'failures': 0,
        }),
      );
    } catch (_) {}
  }

  static Future<bool> hasVerifier(String staffId) async {
    final m = await _load();
    return m != null && m['staffId'] == staffId;
  }

  static Future<Map<String, dynamic>?> _load() async {
    final raw = await OfflineStorage.instance.read(_key);
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw);
      return m is Map<String, dynamic> ? m : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() => OfflineStorage.instance.delete(_key);

  /// Periksa [passcode] terhadap verifikator lokal.
  static Future<OfflineUnlockResult> verify(
      String staffId, String passcode) async {
    final m = await _load();
    if (m == null || m['staffId'] != staffId) {
      return const OfflineUnlockResult(OfflineUnlockStatus.noVerifier);
    }
    final failures = (m['failures'] as num?)?.toInt() ?? 0;
    if (failures >= maxAttempts) {
      await clear();
      return const OfflineUnlockResult(OfflineUnlockStatus.mustGoOnline);
    }
    final salt = base64Decode(m['salt'] as String);
    final iter = (m['iter'] as num).toInt();
    final expected = base64Decode(m['hash'] as String);
    final got = await _derive(passcode, salt, iter);
    if (_constantTimeEquals(expected, got)) {
      if (failures != 0) {
        m['failures'] = 0;
        await OfflineStorage.instance.write(_key, jsonEncode(m));
      }
      return const OfflineUnlockResult(OfflineUnlockStatus.ok);
    }
    final next = failures + 1;
    if (next >= maxAttempts) {
      await clear();
      return const OfflineUnlockResult(OfflineUnlockStatus.mustGoOnline);
    }
    m['failures'] = next;
    await OfflineStorage.instance.write(_key, jsonEncode(m));
    return OfflineUnlockResult(OfflineUnlockStatus.wrong,
        attemptsLeft: maxAttempts - next);
  }
}

enum OfflineUnlockStatus { ok, wrong, mustGoOnline, noVerifier }

class OfflineUnlockResult {
  final OfflineUnlockStatus status;
  final int attemptsLeft;
  const OfflineUnlockResult(this.status, {this.attemptsLeft = 0});

  bool get ok => status == OfflineUnlockStatus.ok;
}
