import 'dart:convert';

import 'device_clock.dart';
import 'offline_storage.dart';

/// Jangkar waktu (kontrak `sprint7.md` A.2): jam server terakhir yang diterima
/// + jam monotonik HP + boot count saat jangkar diterima. Waktu kejadian
/// offline = `serverTime + (elapsedRealtime sekarang - elapsedMs)`, tahan
/// ubah jam HP. Bila HP restart sejak jangkar (boot count berubah) jam tidak
/// bisa diverifikasi ([elapsedSince] null) dan server memakai `jamHp`.
class TimeAnchor {
  /// ISO-8601 UTC persis seperti diterima dari server (dikirim balik apa adanya).
  final String serverTime;
  final String anchorToken;

  /// `elapsedRealtime` HP saat jangkar diterima.
  final int elapsedMs;

  /// Boot count HP saat jangkar diterima.
  final int bootCount;

  const TimeAnchor({
    required this.serverTime,
    required this.anchorToken,
    required this.elapsedMs,
    required this.bootCount,
  });

  DateTime? get serverDateTime => DateTime.tryParse(serverTime)?.toUtc();

  /// Milidetik sejak jangkar, atau null bila HP restart (boot count beda) /
  /// elapsed negatif (tidak mungkin pada HP yang sama).
  int? elapsedSince(int nowElapsedMs, int? nowBootCount) {
    if (nowBootCount == null || nowBootCount != bootCount) return null;
    final d = nowElapsedMs - elapsedMs;
    if (d < 0) return null;
    return d;
  }

  /// Perkiraan waktu sekarang menurut server, atau null bila tidak terverifikasi.
  DateTime? trustedNow(int nowElapsedMs, int? nowBootCount) {
    final base = serverDateTime;
    final d = elapsedSince(nowElapsedMs, nowBootCount);
    if (base == null || d == null) return null;
    return base.add(Duration(milliseconds: d));
  }

  Map<String, dynamic> toJson() => {
        'serverTime': serverTime,
        'anchorToken': anchorToken,
        'elapsedMs': elapsedMs,
        'bootCount': bootCount,
      };

  static TimeAnchor? tryFromJson(Object? j) {
    if (j is! Map) return null;
    final st = j['serverTime'];
    final tok = j['anchorToken'];
    final el = j['elapsedMs'];
    final boot = j['bootCount'];
    if (st is! String || tok is! String || el is! num || boot is! num) {
      return null;
    }
    return TimeAnchor(
      serverTime: st,
      anchorToken: tok,
      elapsedMs: el.toInt(),
      bootCount: boot.toInt(),
    );
  }
}

/// Simpan/ambil jangkar terbaru di penyimpanan aman.
class TimeAnchorStore {
  const TimeAnchorStore._();

  static const _key = 'offline_time_anchor';

  static TimeAnchor? _cache;

  static Future<TimeAnchor?> load() async {
    if (_cache != null) return _cache;
    final raw = await OfflineStorage.instance.read(_key);
    if (raw == null) return null;
    try {
      return _cache = TimeAnchor.tryFromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  /// Jam server sekarang (UTC) menurut jangkar tersimpan; null bila belum ada
  /// jangkar, HP restart sejak jangkar, atau platform tidak mendukung.
  static Future<DateTime?> trustedNow() async {
    final anchor = await load();
    final elapsed = await DeviceClock.instance.elapsedRealtimeMs();
    if (anchor == null || elapsed == null) return null;
    return anchor.trustedNow(elapsed, await DeviceClock.instance.bootCount());
  }

  /// Catat jangkar baru dari respons server SEKARANG (elapsed + boot count
  /// diambil saat penerimaan). Tidak melakukan apa-apa bila platform tidak
  /// mendukung jam native atau bidang jangkar tidak ada.
  static Future<void> record(Object? serverTime, Object? anchorToken) async {
    if (serverTime is! String || anchorToken is! String) return;
    if (serverTime.isEmpty || anchorToken.isEmpty) return;
    final clock = DeviceClock.instance;
    if (!clock.supported) return;
    final elapsed = await clock.elapsedRealtimeMs();
    final boot = await clock.bootCount();
    if (elapsed == null || boot == null) return;
    final anchor = TimeAnchor(
      serverTime: serverTime,
      anchorToken: anchorToken,
      elapsedMs: elapsed,
      bootCount: boot,
    );
    _cache = anchor;
    await OfflineStorage.instance.write(_key, jsonEncode(anchor.toJson()));
  }

  /// Dari peta respons `data` yang memuat `serverTime` + `anchorToken`.
  static Future<void> recordFromResponse(Map<String, dynamic> data) =>
      record(data['serverTime'], data['anchorToken']);

  static Future<void> clear() async {
    _cache = null;
    await OfflineStorage.instance.delete(_key);
  }

  /// Hanya untuk test: kosongkan cache memori.
  static void resetMemoryForTest() => _cache = null;
}
