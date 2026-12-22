import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'document_draft_service.dart';
import 'fcm_service.dart';
import 'push_notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import 'subscription_gate.dart';
import 'offline/offline_cache.dart';
import 'offline/offline_device.dart';
import 'offline/offline_passcode.dart';
import 'offline/offline_queue.dart';
import 'offline/photo_crypto.dart';
import 'offline/time_anchor.dart';

class SessionService {
  static const _keyLoggedIn      = 'hadir_in_logged_in';
  static const _keyEmployeeId    = 'hadir_in_employee_id';
  static const _keyPhone         = 'hadir_in_phone';
  static const _keySessionActive = 'hadir_in_session_active';
  /// Training/pilot Fase 4b: akun uji coba bersama (banner + Ubah Passcode disembunyikan; server tetap menolak).
  static const _keyPilot         = 'hadir_in_is_pilot';
  // Kredensial backend (diisi setelah login API berhasil di Tahap 1).
  //
  // Sprint 3 EPIC 5a: token JWT & staffId dipindah ke `flutter_secure_storage`
  // (keystore/keychain OS terenkripsi) — sebelumnya SharedPreferences
  // plaintext, extractable di HP root/kompromais atau lewat ADB backup tanpa
  // perlu passcode/OTP. Key-key lain (login flag, phone, dst) TETAP di
  // SharedPreferences — bukan kredensial, cuma preferensi UX lokal.
  static const _keyToken   = 'hadir_in_token';
  static const _keyStaffId = 'hadir_in_staff_id';

  static const _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  /// Key kredensial lama di SharedPreferences (plaintext) yang tersisa dari
  /// sebelum migrasi ke secure storage (2026-08-04) atau dari fitur yang
  /// sudah dihapus (passcode lokal, username). Tidak pernah dibaca lagi;
  /// dihapus idempoten saat init dan saat logout.
  static const legacyCredentialKeys = <String>[
    'hadir_in_token',
    'hadir_in_staff_id',
    'hadir_in_passcode',
    'hadir_in_username',
  ];

  /// Hapus key kredensial lama dari SharedPreferences. Aman dipanggil
  /// berulang; TIDAK menyentuh secure storage. Best-effort.
  static Future<void> purgeLegacyCredentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in legacyCredentialKeys) {
        if (prefs.containsKey(k)) await prefs.remove(k);
      }
    } catch (_) {}
  }

  // ── Kredensial backend (JWT staff + id staff asli dari database) ──────
  static Future<void> saveToken(String token) async {
    await _secureStorage.write(key: _keyToken, value: token);
  }

  static Future<String?> getToken() async {
    return _secureStorage.read(key: _keyToken);
  }

  static Future<void> savePilot(bool pilot) async {
    final prefs = await SharedPreferences.getInstance();
    if (pilot) {
      await prefs.setBool(_keyPilot, true);
    } else {
      await prefs.remove(_keyPilot);
    }
  }

  static Future<bool> isPilot() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyPilot) ?? false;
  }

  static Future<void> saveStaffId(String staffId) async {
    await _secureStorage.write(key: _keyStaffId, value: staffId);
  }

  static Future<String?> getStaffId() async {
    return _secureStorage.read(key: _keyStaffId);
  }

  static Future<bool> isLoggedIn() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyLoggedIn) ?? false;
  }

  static Future<Map<String, dynamic>> getAuthState() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      'isLoggedIn': prefs.getBool(_keyLoggedIn) ?? false,
      'isSessionActive': prefs.getBool(_keySessionActive) ?? false,
    };
  }

  static Future<void> saveSessionWithPhone({
    required String phone,
    required String employeeId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyLoggedIn, true);
    await prefs.setString(_keyPhone, phone);
    await prefs.setString(_keyEmployeeId, employeeId);
    await prefs.setBool(_keySessionActive, true);
  }

  static Future<void> savePhone(String phone) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPhone, phone);
  }

  static Future<void> setSessionActive(bool active) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keySessionActive, active);
  }

  static Future<void> lockSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keySessionActive, false);
  }

  /// Keluar dari akun.
  ///
  /// CATATAN (Fase 8): tidak ada lagi passcode tersimpan di HP untuk dihapus.
  /// Passcode sekarang tinggal di database (`Staff.passcodeHash`) — lihat
  /// `PasscodeService`. Itulah yang membuat staff yang logout lalu login lagi
  /// cukup memasukkan passcode LAMANYA, bukan disuruh OTP + bikin passcode
  /// baru: dulu `clearSession()` menghapus passcode lokal, sehingga app
  /// kehilangan satu-satunya bukti bahwa staff itu pernah punya passcode.
  ///
  /// Nomor HP sengaja TIDAK dihapus — murni kenyamanan (kolom nomor terisi
  /// otomatis di layar login). Ia bukan kredensial: tanpa passcode/OTP nomor
  /// itu tidak memberi akses apa pun.
  ///
  /// SATU-SATUNYA rutin logout (F2): semua pintu keluar (tab Akun, layar
  /// Passcode, layar Onboarding, MainScreen) memanggil ini, jadi tidak ada
  /// jalur yang lupa membersihkan data staff sebelumnya.
  ///
  /// [keepOffline] (sesi berakhir 401, BUKAN logout sengaja): antrean absen
  /// offline, kunci perangkat, dan jangkar waktu DIPERTAHANKAN supaya absen
  /// yang belum terkirim tidak hilang -- terkirim setelah staff masuk lagi.
  /// Logout sengaja menghapus semuanya.
  static Future<void> clearSession({bool keepOffline = false}) async {
    // WAJIB duluan, selagi JWT masih ada: endpoint pencabutannya ber-auth.
    // Kalau dilewatkan, notifikasi pribadi staff ini tetap mendarat di HP
    // sampai ada staff lain yang login dan mengambil alih tokennya.
    await FcmService.unregisterFromBackend();

    // Data lokal milik staff: draft dokumen (+ berkasnya) dan penanda/tray
    // notifikasi. Best-effort -- kegagalan membersihkan tidak boleh
    // menggagalkan logout.
    try {
      await DocumentDraftService.clear();
    } catch (_) {}
    try {
      await NotificationCenter.reset();
    } catch (_) {}

    // Data offline (Sprint 7). Verifikator passcode lokal SELALU dihapus.
    try {
      final staffId = await getStaffId();
      await OfflinePasscode.clear();
      if (!keepOffline) {
        if (staffId != null) {
          await OfflineQueue.instance.clearFor(staffId);
          await OfflineCache.clearFor(staffId);
        }
        // Kunci foto dihapus bersama antrean (hanya bila antrean sudah kosong,
        // supaya foto karyawan lain di HP yang sama tidak jadi tak terbaca).
        if (OfflineQueue.instance.eventsCountAll == 0) {
          await PhotoCrypto.wipeKey();
        }
        await OfflineDevice.clearKey();
        await TimeAnchorStore.clear();
      }
    } catch (_) {}

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyLoggedIn);
    await prefs.remove(_keyEmployeeId);
    await prefs.remove(_keySessionActive);
    await prefs.remove(_keyPilot);
    await purgeLegacyCredentials();
    await _secureStorage.delete(key: _keyToken);
    await _secureStorage.delete(key: _keyStaffId);
    AppSession.clearUser();
    SubscriptionGate.reset();
  }

  static const _keySoundNotifMode = 'hadir_in_sound_notif_mode';
  static const _keyNotifEnabled = 'hadir_in_notif_enabled';

  /// Sakelar "Notifikasi" di tab Akun. Preferensi perangkat: TIDAK dihapus
  /// saat logout (sama seperti mode bunyi). Default aktif.
  static Future<bool> getNotifEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyNotifEnabled) ?? true;
  }

  static Future<void> saveNotifEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyNotifEnabled, enabled);
  }

  static Future<String> getSavedPhone() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyPhone) ?? '';
  }

  static Future<void> saveSoundNotifMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keySoundNotifMode, mode);
  }

  static Future<String> getSoundNotifMode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keySoundNotifMode) ?? 'Sound';
  }
}
