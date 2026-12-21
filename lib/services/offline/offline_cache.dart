import 'dart:convert';

import 'offline_storage.dart';

/// Salinan data terakhir dari server untuk dipakai saat tanpa sinyal: kebijakan,
/// profil (lokasi + radius), kalender/shift, absensi hari ini, penanda
/// persetujuan foto wajah, dan waktu sinkron terakhir. Disimpan terenkripsi
/// (profil memuat data pribadi), per karyawan.
///
/// Semua method best-effort: gagal baca/tulis = data dianggap tidak ada.
class OfflineCache {
  const OfflineCache._();

  static String _k(String kind, String staffId) => 'offline_cache_${kind}_$staffId';

  static String dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static Future<void> _put(String kind, String staffId, Object? value) async {
    try {
      await OfflineStorage.instance.write(_k(kind, staffId), jsonEncode(value));
    } catch (_) {}
  }

  static Future<Object?> _get(String kind, String staffId) async {
    try {
      final raw = await OfflineStorage.instance.read(_k(kind, staffId));
      return raw == null ? null : jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> _getMap(String kind, String staffId) async {
    final v = await _get(kind, staffId);
    return v is Map ? Map<String, dynamic>.from(v) : null;
  }

  // ── Kebijakan absensi ────────────────────────────────────────
  static Future<void> savePolicy(String staffId, Map<String, dynamic> raw) =>
      _put('policy', staffId, raw);
  static Future<Map<String, dynamic>?> loadPolicy(String staffId) =>
      _getMap('policy', staffId);

  // ── Profil (lokasi, radius, shift, jabatan) ──────────────────
  static Future<void> saveProfile(String staffId, Map<String, dynamic> raw) =>
      _put('profile', staffId, raw);
  static Future<Map<String, dynamic>?> loadProfile(String staffId) =>
      _getMap('profile', staffId);

  // ── Kalender kerja + shift + status hari ini ─────────────────
  static Future<void> saveCalendar(String staffId, Map<String, dynamic> raw,
          {DateTime? now}) =>
      _put('calendar', staffId,
          {'date': dateKey(now ?? DateTime.now()), 'data': raw});

  /// `data` = respons mentah; `date` = tanggal saat disimpan ("YYYY-MM-DD").
  static Future<({Map<String, dynamic> data, String date})?> loadCalendar(
      String staffId) async {
    final m = await _getMap('calendar', staffId);
    if (m == null || m['data'] is! Map) return null;
    return (
      data: Map<String, dynamic>.from(m['data'] as Map),
      date: (m['date'] ?? '').toString()
    );
  }

  // ── Absensi hari ini ─────────────────────────────────────────
  /// [raw] null = server menjawab "belum absen hari ini".
  static Future<void> saveToday(String staffId, Map<String, dynamic>? raw,
          {DateTime? now}) =>
      _put('today', staffId, {'date': dateKey(now ?? DateTime.now()), 'data': raw});

  /// Absensi hari ini yang tersimpan; hanya dikembalikan bila disimpan HARI
  /// INI. Hasil `(found: false)` = tidak ada salinan yang berlaku.
  static Future<({bool found, Map<String, dynamic>? data})> loadToday(
      String staffId,
      {DateTime? now}) async {
    final m = await _getMap('today', staffId);
    if (m == null || m['date'] != dateKey(now ?? DateTime.now())) {
      return (found: false, data: null);
    }
    final d = m['data'];
    return (found: true, data: d is Map ? Map<String, dynamic>.from(d) : null);
  }

  // ── Persetujuan foto wajah (hanya penanda "sudah setuju") ────
  static Future<void> savePersetujuanOk(String staffId, bool ok) =>
      _put('persetujuan', staffId, ok);
  static Future<bool> persetujuanOk(String staffId) async =>
      (await _get('persetujuan', staffId)) == true;

  // ── Sinkron terakhir ─────────────────────────────────────────
  static Future<void> saveLastSync(String staffId, DateTime t) =>
      _put('lastsync', staffId, t.toUtc().millisecondsSinceEpoch);
  static Future<DateTime?> loadLastSync(String staffId) async {
    final v = await _get('lastsync', staffId);
    return v is num
        ? DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true).toLocal()
        : null;
  }

  static Future<void> clearFor(String staffId) async {
    for (final k in const [
      'policy',
      'profile',
      'calendar',
      'today',
      'persetujuan',
      'lastsync'
    ]) {
      await OfflineStorage.instance.delete(_k(k, staffId));
    }
  }
}
