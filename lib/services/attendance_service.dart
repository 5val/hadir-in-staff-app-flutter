import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import '../config/testing_config.dart';
import '../models/attendance_policy.dart';
import '../models/models.dart';
import 'api_client.dart';
import 'liveness_challenge.dart';
import 'offline/offline_cache.dart';
import 'offline/offline_storage.dart';
import 'offline/offline_sync.dart';
import 'offline/photo_compressor.dart';
import 'temp_file_cleanup.dart';
import 'offline/time_anchor.dart';
import 'session_service.dart';

/// Panggilan backend untuk absensi staff yang sedang login.
/// Semua method melempar [ApiException] bila gagal.
class AttendanceService {
  const AttendanceService._();

  static Future<String> _staffId() async {
    final id = await SessionService.getStaffId();
    if (id == null || id.isEmpty) {
      throw ApiException('Sesi tidak ditemukan. Silakan masuk kembali.');
    }
    return id;
  }

  /// Id staff yang login, atau null (tidak melempar).
  static Future<String?> currentStaffIdOrNull() async {
    final id = await SessionService.getStaffId();
    return (id == null || id.isEmpty) ? null : id;
  }

  /// Kebijakan tersimpan dari sesi sebelumnya (tanpa jaringan), atau null.
  static Future<AttendancePolicy?> cachedPolicy(String staffId) async {
    final m = await OfflineCache.loadPolicy(staffId);
    return m == null ? null : AttendancePolicy.fromApi(m);
  }

  /// Batas tunggu mengirim absen: lebih lama dari ini dianggap tidak ada
  /// sinyal (Sprint 7: absen offline masuk antrean).
  static const Duration submitTimeout = Duration(seconds: 8);

  /// GET today — mengembalikan record hari ini, atau null bila belum absen.
  /// Jawaban server disalin untuk dipakai saat tanpa sinyal.
  static Future<AttendanceRecord?> today() async {
    final id = await _staffId();
    final res = await ApiClient.instance.get('/mobile/staff/$id/attendance/today');
    final raw = res.data is Map ? res.asMap : null;
    fireAndForget(() => OfflineCache.saveToday(id, raw));
    fireAndForget(() => OfflineSyncService.instance.markSyncedIfIdle());
    if (res.data == null) return null;
    return AttendanceRecord.fromApi(res.asMap);
  }

  /// Absensi hari ini dari salinan terakhir (tanpa sinyal). `found` false =
  /// tidak ada salinan yang berlaku untuk hari ini.
  static Future<({bool found, AttendanceRecord? record})> cachedToday() async {
    final id = await currentStaffIdOrNull();
    if (id == null) return (found: false, record: null);
    final c = await OfflineCache.loadToday(id);
    if (!c.found) return (found: false, record: null);
    return (
      found: true,
      record: c.data == null ? null : AttendanceRecord.fromApi(c.data!)
    );
  }

  /// Baca file foto lalu ubah ke base64 agar backend bisa mengunggahnya ke
  /// Google Drive.
  ///
  /// Fase 8 — sebelumnya app mengirim PATH FILE lokal HP sebagai `fotoMasuk`,
  /// dan backend menyimpan string itu apa adanya. Hasilnya kolom foto berisi
  /// sesuatu seperti "/data/user/0/.../IMG_123.jpg" yang tidak bisa dibuka
  /// admin mana pun, dan hilang total begitu app di-install ulang.
  static Future<String?> _encodePhoto(String? path) async {
    if (path == null || path.isEmpty) return null;
    final uploadPath = await PhotoCompressor.forUpload(path);
    try {
      final file = File(uploadPath);
      if (!await file.exists()) return null;
      return base64Encode(await file.readAsBytes());
    } finally {
      // Salinan terkompresi hanya perantara (sudah jadi base64 di memori);
      // jangan tinggalkan selfie polos di cache. File sumber dihapus pemanggil.
      if (uploadPath != path) TempFiles.deleteSync(uploadPath);
    }
  }

  static String _mimeFromPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.heic')) return 'image/heic';
    return 'image/jpeg';
  }

  /// GET kebijakan absensi efektif. Gagal jaringan/server -> cache terakhir
  /// yang berhasil -> [AttendancePolicy.strictDefault] (tidak pernah melempar).
  static Future<AttendancePolicy> policy() async {
    final String id;
    try {
      id = await _staffId();
    } catch (_) {
      return AttendancePolicy.strictDefault;
    }
    // Salinan tersimpan dari sesi sebelumnya (cache memori kosong setelah app
    // dimulai ulang) supaya kebijakan -- termasuk izin absen offline -- tetap
    // diketahui tanpa sinyal.
    if (AttendancePolicyCache.peek(id) == null) {
      final saved = await OfflineCache.loadPolicy(id);
      if (saved != null) {
        AttendancePolicyCache.put(id, AttendancePolicy.fromApi(saved));
      }
    }
    return AttendancePolicyCache.resolve(id, () async {
      final res = await ApiClient.instance.get(
          '/mobile/staff/$id/attendance/policy',
          timeout: submitTimeout);
      final raw = res.asMap;
      fireAndForget(() => OfflineCache.savePolicy(id, raw));
      fireAndForget(() => TimeAnchorStore.recordFromResponse(raw));
      return AttendancePolicy.fromApi(raw);
    });
  }

  /// Nama header idempotensi absen online (kontrak sprint7 A.5b).
  static const idempotencyHeader = 'Idempotency-Key';

  /// POST absen online dengan `Idempotency-Key` (UUID v4 yang sama dengan
  /// `idKejadian` bila absen ini jatuh ke antrean offline). Respons yang
  /// diputar ulang server (`Idempotency-Replayed: true`) berbentuk sukses
  /// biasa, jadi tidak perlu penanganan khusus.
  static Future<ApiResponse> _postIdempotent(String path, String? key,
      {Object? body}) async {
    try {
      return await ApiClient.instance.post(path,
          body: body,
          timeout: submitTimeout,
          headers: {if (key != null) idempotencyHeader: key});
    } on ApiException catch (e) {
      final mapped = mapIdempotencyError(e);
      if (mapped != null) {
        debugPrint('Idempotency-Key ditolak (${e.statusCode}): ${e.message}');
        throw mapped;
      }
      rethrow;
    }
  }

  /// 400 "Idempotency-Key harus berupa UUID v4" dan 409 "Idempotency-Key
  /// sudah dipakai ..." -> galat umum. Null bila bukan galat idempotensi
  /// (409 sesi menggantung dsb. tidak disentuh).
  @visibleForTesting
  static ApiException? mapIdempotencyError(ApiException e) {
    if ((e.statusCode == 400 || e.statusCode == 409) &&
        e.message.contains('Idempotency-Key')) {
      return ApiException(
          'Absen belum dapat diproses. Silakan coba lagi.',
          statusCode: e.statusCode);
    }
    return null;
  }

  /// Susun body check-in/check-out (murni, bisa diuji).
  ///
  /// - foto: hanya bila ada; `fotoMimeType` menyertainya.
  /// - `lokasiPalsu` SELALU dikirim bila koordinat dikirim (GPS terbaca),
  ///   dan tidak dikirim bila GPS tidak terbaca.
  /// - `liveness` hanya bila tantangan dijalankan (kebijakan mewajibkan).
  @visibleForTesting
  static Map<String, dynamic> buildCheckBody({
    required bool isCheckIn,
    String? fotoBase64,
    String? fotoPath,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool? lokasiPalsu,
    LivenessReport? liveness,
    String? jamTesting,
  }) {
    final fotoKey = isCheckIn ? 'fotoMasuk' : 'fotoKeluar';
    final gpsRead = latitude != null && longitude != null;
    return {
      if (fotoBase64 != null) fotoKey: fotoBase64,
      if (fotoBase64 != null && fotoPath != null)
        'fotoMimeType': _mimeFromPath(fotoPath),
      if (latitude != null) 'latitude': latitude,
      if (longitude != null) 'longitude': longitude,
      if (accuracy != null) 'accuracy': accuracy,
      if (gpsRead) 'lokasiPalsu': lokasiPalsu ?? false,
      if (liveness != null) 'liveness': liveness.toJson(),
      if (jamTesting != null) 'time': jamTesting,
    };
  }

  /// POST check-in.
  ///
  /// [latitude]/[longitude] WAJIB bila staff punya lokasi kerja: server
  /// memverifikasinya terhadap radius Lokasi (lib/geo.ts) dan menolak
  /// check-in di luar area. [accuracy] adalah akurasi horizontal dari GPS HP;
  /// server memakainya sebagai toleransi tambahan supaya sinyal lemah tidak
  /// membuat staff yang benar-benar di kantor ikut tertolak.
  static Future<AttendanceRecord> checkIn({
    String? fotoMasuk,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool? lokasiPalsu,
    LivenessReport? liveness,
    String? idempotencyKey,
  }) async {
    final id = await _staffId();
    final foto = await _encodePhoto(fotoMasuk);

    // TESTING — `time` hanya ikut terkirim saat TestingConfig.enabled &
    // fakeTime = true. Di mode normal nilainya null, field-nya tidak
    // dikirim, dan backend memakai jam SERVER seperti biasa.
    final jamTesting = TestingConfig.checkInTimeOverride;

    final res = await _postIdempotent(
      '/mobile/staff/$id/attendance/check-in',
      idempotencyKey,
      body: buildCheckBody(
        isCheckIn: true,
        fotoBase64: foto,
        fotoPath: fotoMasuk,
        latitude: latitude,
        longitude: longitude,
        accuracy: accuracy,
        lokasiPalsu: lokasiPalsu,
        liveness: liveness,
        jamTesting: jamTesting,
      ),
    );
    return AttendanceRecord.fromApi(res.asMap);
  }

  /// POST check-out. Lihat [checkIn] soal parameter lokasi.
  static Future<AttendanceRecord> checkOut({
    String? fotoKeluar,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool? lokasiPalsu,
    LivenessReport? liveness,
    String? idempotencyKey,
  }) async {
    final id = await _staffId();
    final foto = await _encodePhoto(fotoKeluar);

    // TESTING — lihat catatan `time` di [checkIn].
    final jamTesting = TestingConfig.checkOutTimeOverride;

    final res = await _postIdempotent(
      '/mobile/staff/$id/attendance/check-out',
      idempotencyKey,
      body: buildCheckBody(
        isCheckIn: false,
        fotoBase64: foto,
        fotoPath: fotoKeluar,
        latitude: latitude,
        longitude: longitude,
        accuracy: accuracy,
        lokasiPalsu: lokasiPalsu,
        liveness: liveness,
        jamTesting: jamTesting,
      ),
    );
    return AttendanceRecord.fromApi(res.asMap);
  }

  /// Mulai istirahat. Server yang mencatat waktunya.
  static Future<AttendanceRecord> breakIn({String? idempotencyKey}) async {
    final id = await _staffId();
    final res = await _postIdempotent(
        '/mobile/staff/$id/attendance/break-in', idempotencyKey);
    return AttendanceRecord.fromApi(res.asMap);
  }

  /// Selesai istirahat — server menghitung durasinya dan menambahkannya ke
  /// `Attendance.breakDurasi` (akumulatif bila istirahat lebih dari sekali).
  static Future<AttendanceRecord> breakOut({String? idempotencyKey}) async {
    final id = await _staffId();
    final res = await _postIdempotent(
        '/mobile/staff/$id/attendance/break-out', idempotencyKey);
    return AttendanceRecord.fromApi(res.asMap);
  }

  /// Sesi absensi yang belum ditutup dan sudah lewat batas wajarnya —
  /// null bila tidak ada.
  ///
  /// Dua skenario yang ditangkap endpoint ini (lihat komentar
  /// `findOpenSession` di backend): staff lupa break-out/check-out sampai
  /// melewati jam pulang + batas maksimal lembur, dan staff lupa check-out
  /// sampai HARI BERIKUTNYA — yang kedua tidak mungkin terlihat lewat
  /// `today()` karena baris yang menggantung ada di tanggal kemarin.
  static Future<OpenAttendanceSession?> openSession() async {
    final id = await _staffId();
    final res =
        await ApiClient.instance.get('/mobile/staff/$id/attendance/open-session');
    if (res.data == null) return null;
    return OpenAttendanceSession.fromApi(res.asMap);
  }

  /// Tutup sesi yang menggantung: istirahat & check-out dipatok ke jam
  /// pulang shift, lembur 0. Server yang menentukan angkanya — app tidak
  /// boleh mengarang jam check-out.
  static Future<AttendanceRecord> autoCheckout() async {
    final id = await _staffId();
    final res = await ApiClient.instance
        .post('/mobile/staff/$id/attendance/auto-checkout');
    return AttendanceRecord.fromApi(res.asMap);
  }

  /// GET riwayat. [month] format "YYYY-MM" (opsional), [limit] default server 60.
  static Future<List<AttendanceRecord>> history({String? month, int? limit}) async {
    final id = await _staffId();
    final res = await ApiClient.instance.get(
      '/mobile/staff/$id/attendance',
      query: {
        if (month != null) 'month': month,
        if (limit != null) 'limit': limit,
      },
    );
    return res.asList.map(AttendanceRecord.fromApi).toList();
  }
}

/// Absensi yang belum di-checkout dan sudah lewat batas wajarnya.
class OpenAttendanceSession {
  /// "YYYY-MM-DD" tanggal absensi yang menggantung.
  final String tanggal;

  /// Jam pulang shift hari itu ("HH:mm") — jam yang akan dipakai sebagai
  /// waktu selesai istirahat DAN waktu check-out saat ditutup otomatis.
  final String jamPulangShift;

  final int batasLemburJam;

  /// `hari_sebelumnya` = absensi kemarin (atau lebih lama) belum ditutup;
  /// `lewat_batas_lembur` = absensi HARI INI sudah lewat jam pulang + batas
  /// maksimal lembur.
  final String reason;

  /// Istirahatnya juga belum ditutup (break-in tanpa break-out).
  final bool lupaBreakOut;

  const OpenAttendanceSession({
    required this.tanggal,
    required this.jamPulangShift,
    required this.batasLemburJam,
    required this.reason,
    required this.lupaBreakOut,
  });

  bool get isPreviousDay => reason == 'hari_sebelumnya';

  factory OpenAttendanceSession.fromApi(Map<String, dynamic> j) =>
      OpenAttendanceSession(
        tanggal: (j['tanggal'] ?? '').toString(),
        jamPulangShift: (j['jamPulangShift'] ?? '').toString(),
        batasLemburJam: (j['batasLemburJam'] as num?)?.toInt() ?? 4,
        reason: (j['reason'] ?? '').toString(),
        lupaBreakOut: j['lupaBreakOut'] == true,
      );
}
