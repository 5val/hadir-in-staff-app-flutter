import '../models/models.dart';
import 'api_client.dart';
import 'offline/offline_cache.dart';
import 'offline/offline_storage.dart';
import 'attendance_service.dart';
import 'session_service.dart';
import 'subscription_gate.dart';

/// Mengambil profil staff yang sedang login dari backend.
class ProfileService {
  const ProfileService._();

  /// GET /api/mobile/staff/:id/profile — mengembalikan [StaffProfile].
  /// Melempar [ApiException] bila gagal (mis. token invalid, jaringan mati).
  static Future<StaffProfile> fetchMyProfile() async {
    final staffId = await SessionService.getStaffId();
    if (staffId == null || staffId.isEmpty) {
      throw ApiException('Sesi tidak ditemukan. Silakan masuk kembali.');
    }
    final res = await ApiClient.instance.get('/mobile/staff/$staffId/profile');
    final raw = res.asMap;
    fireAndForget(() => OfflineCache.saveProfile(staffId, raw));
    final profile = StaffProfile.fromJson(raw);
    // Status langganan -> gerbang mode baca (read_only) seluruh app.
    SubscriptionGate.syncFromProfile(
        status: profile.subscriptionStatus, kontak: profile.subscriptionKontak);
    return profile;
  }

  /// Ambil profil lalu simpan ke [AppSession] (hidrasi currentUser).
  static Future<StaffProfile> loadAndCache() async {
    final profile = await fetchMyProfile();
    AppSession.setStaff(profile);
    return profile;
  }

  /// Tanpa sinyal: pakai profil tersimpan BILA absen offline diizinkan (kebijakan
  /// tersimpan) dan persetujuan foto wajah sudah pernah disetujui. true bila
  /// [AppSession] terisi dari salinan.
  static Future<bool> loadCachedForOffline() async {
    try {
      final staffId = await SessionService.getStaffId();
      if (staffId == null || staffId.isEmpty) return false;
      final policy = await AttendanceService.policy();
      if (!policy.izinkanOffline) return false;
      if (!await OfflineCache.persetujuanOk(staffId)) return false;
      final raw = await OfflineCache.loadProfile(staffId);
      if (raw == null) return false;
      AppSession.setStaff(StaffProfile.fromJson(raw));
      return true;
    } catch (_) {
      return false;
    }
  }
}
