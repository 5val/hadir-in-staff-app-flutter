import '../../models/attendance_policy.dart';
import '../../models/models.dart';
import '../api_client.dart';
import '../attendance_provider.dart' show AttendanceProviderStatus;
import '../attendance_service.dart';
import '../calendar_service.dart';
import 'offline_checks.dart';
import 'offline_queue.dart';
import 'offline_recorder.dart';

/// Hasil mengirim aksi absen: terkirim langsung ke server, atau tersimpan di
/// antrean offline (dikirim nanti).
enum AttendanceSubmitResult { sent, queued }

/// Perekat antara alur absen (AttendanceProvider) dan antrean offline.
class OfflineAttendance {
  const OfflineAttendance._();

  /// Dipanggil bila server TIDAK terjangkau saat mengirim [jenis]. Mengembalikan
  /// null bila absen offline tidak berlaku (kebijakan mati / platform tidak
  /// didukung) -- pemanggil lalu memakai galat jaringan aslinya. Melempar
  /// [ApiException] berisi pesan bila pengecekan lokal menolak atau antrean
  /// tidak bisa dipakai. Mengembalikan kejadian yang tersimpan bila berhasil.
  static Future<QueuedEvent?> tryQueue({
    required String jenis,
    required AttendanceProviderStatus status,
    AttendancePolicy? policy,
    String? fotoPath,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool lokasiPalsu = false,
    Map<String, dynamic>? liveness,
    String? idKejadian,
  }) async {
    final p = policy ?? await AttendanceService.policy();
    if (!p.izinkanOffline) return null;

    final staffId = await AttendanceService.currentStaffIdOrNull();
    if (staffId == null) return null;

    final staff = AppSession.staff;
    final today = WorkCalendar.dateKey(DateTime.now());
    final hariIni = AppCalendar.loadedForDate == today
        ? AppCalendar.instance.hariIni
        : null;

    final pesan = OfflineChecks.validate(
      jenis: jenis,
      policy: p,
      status: status,
      latitude: latitude,
      longitude: longitude,
      accuracy: accuracy,
      lokasiPalsu: lokasiPalsu,
      livenessStatus: liveness?['status']?.toString(),
      fotoPath: fotoPath,
      lokasiLatitude: staff?.lokasiLatitude,
      lokasiLongitude: staff?.lokasiLongitude,
      lokasiRadius: staff?.lokasiRadius ?? 100,
      hariIni: hariIni,
    );
    if (pesan != null) throw ApiException(pesan);

    try {
      return await OfflineRecorder.record(
        staffId: staffId,
        jenis: jenis,
        latitude: latitude,
        longitude: longitude,
        accuracy: accuracy,
        lokasiPalsu: lokasiPalsu,
        liveness: liveness,
        fotoPath: fotoPath,
        idKejadian: idKejadian,
      );
    } on OfflineRecordException catch (e) {
      throw ApiException(e.message);
    }
  }
}
