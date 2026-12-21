import 'dart:math';

import '../../models/attendance_policy.dart';
import '../attendance_provider.dart' show AttendanceProviderStatus;
import '../calendar_service.dart' show TodayHolidayStatus;
import 'offline_queue.dart';

/// Pengecekan di HP SEBELUM sebuah absen dimasukkan ke antrean offline: aturan
/// yang sama dengan yang akan diterapkan server, memakai data tersimpan
/// (kebijakan, lokasi+radius, kalender hari ini, status hari ini). Yang lolos
/// = sisa ketidakpastian yang ditandai server. Mengembalikan pesan Indonesia
/// siap tampil bila ditolak, atau null bila boleh.
class OfflineChecks {
  const OfflineChecks._();

  /// Jarak haversine (meter).
  static double distanceMeters(
      double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    double rad(double d) => d * pi / 180;
    final dLat = rad(lat2 - lat1);
    final dLon = rad(lon2 - lon1);
    final a = pow(sin(dLat / 2), 2) +
        cos(rad(lat1)) * cos(rad(lat2)) * pow(sin(dLon / 2), 2);
    return 2 * r * asin(min(1.0, sqrt(a)));
  }

  static bool _needsGpsAndPhoto(String jenis) =>
      jenis == QueuedEvent.jenisMasuk || jenis == QueuedEvent.jenisPulang;

  static String? validate({
    required String jenis,
    required AttendancePolicy policy,
    required AttendanceProviderStatus status,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool lokasiPalsu = false,
    String? livenessStatus,
    String? fotoPath,
    double? lokasiLatitude,
    double? lokasiLongitude,
    int lokasiRadius = 100,

    /// Status hari ini dari kalender tersimpan; null = tidak diketahui /
    /// kedaluwarsa (tidak memblokir, server yang menilai).
    TodayHolidayStatus? hariIni,
  }) {
    if (!policy.izinkanOffline) {
      return 'Absen offline belum diizinkan untuk Anda. Hubungkan HP ke internet.';
    }

    // Urutan kejadian yang masuk akal.
    switch (jenis) {
      case QueuedEvent.jenisMasuk:
        if (status != AttendanceProviderStatus.notCheckedIn) {
          return status == AttendanceProviderStatus.checkedOut
              ? 'Anda sudah absen pulang hari ini.'
              : 'Anda sudah absen masuk hari ini.';
        }
      case QueuedEvent.jenisMulaiIstirahat:
        if (status != AttendanceProviderStatus.checkedIn &&
            status != AttendanceProviderStatus.breakEnded) {
          return 'Anda belum bisa mulai istirahat sekarang.';
        }
      case QueuedEvent.jenisSelesaiIstirahat:
        if (status != AttendanceProviderStatus.onBreak) {
          return 'Anda tidak sedang istirahat.';
        }
      case QueuedEvent.jenisPulang:
        if (status == AttendanceProviderStatus.notCheckedIn) {
          return 'Anda belum absen masuk hari ini, jadi belum bisa absen pulang.';
        }
        if (status == AttendanceProviderStatus.checkedOut) {
          return 'Anda sudah absen pulang hari ini.';
        }
        if (status == AttendanceProviderStatus.onBreak) {
          return 'Selesaikan istirahat dulu sebelum absen pulang.';
        }
      default:
        return 'Jenis absen tidak dikenal.';
    }

    if (jenis == QueuedEvent.jenisMasuk &&
        hariIni != null &&
        !hariIni.bolehAbsen) {
      return hariIni.alasan ?? 'Hari ini Anda tidak bisa absen masuk.';
    }

    if (!_needsGpsAndPhoto(jenis)) return null;

    if (policy.wajibFoto && (fotoPath == null || fotoPath.isEmpty)) {
      return 'Foto wajah tidak tersimpan. Silakan ambil foto ulang.';
    }
    if (policy.livenessActive && livenessStatus == null) {
      return 'Kantor Anda mewajibkan verifikasi gerak (kedip lalu toleh). '
          'Silakan ulangi absen.';
    }
    if (policy.wajibGps) {
      if (latitude == null || longitude == null) {
        return 'Lokasi belum terbaca. Aktifkan GPS lalu coba lagi.';
      }
      if (policy.blocksMockedGps && lokasiPalsu) {
        return 'Lokasi palsu (fake GPS) terdeteksi. Matikan aplikasi lokasi palsu lalu coba lagi.';
      }
      if (policy.radiusEnforced &&
          lokasiLatitude != null &&
          lokasiLongitude != null) {
        final d = distanceMeters(
            latitude, longitude, lokasiLatitude, lokasiLongitude);
        // Akurasi GPS jadi toleransi tambahan (sama seperti server) supaya
        // sinyal lemah tidak menolak karyawan yang memang di kantor.
        final slack = (accuracy ?? 0) < 0 ? 0.0 : (accuracy ?? 0);
        if (d - slack > lokasiRadius) {
          return 'Anda berada di luar area kantor '
              '(sekitar ${d.round()} m dari lokasi, batas $lokasiRadius m).';
        }
      }
    }
    return null;
  }
}
