import '../config/testing_config.dart';
import 'offline/time_anchor.dart';

/// Jam yang dipakai layar absensi (Beranda, kamera, hitungan shift): jam
/// server, sama dengan yang dipakai server untuk menilai absen, bukan jam HP
/// yang bisa diubah orang.
///
/// Dasarnya jangkar waktu ([TimeAnchorStore]). Di antara dua [refresh], jamnya
/// dilanjutkan [Stopwatch] supaya tetap benar walau jam HP diubah selagi app
/// terbuka. Tanpa jangkar (iOS, HP restart saat offline) jatuh ke jam HP.
class WorkClock {
  const WorkClock._();

  /// Server menilai jam shift dalam WIB untuk semua kantor.
  static const Duration _wib = Duration(hours: 7);

  /// Selisih jam HP yang masih dianggap wajar.
  static const Duration batasSelisih = Duration(minutes: 5);

  static DateTime? _serverUtc;
  static final Stopwatch _sejak = Stopwatch();

  /// Ambil ulang dari jangkar. Dipanggil berkala dan saat app dibuka lagi,
  /// karena [Stopwatch] berhenti selama HP tidur.
  static Future<void> refresh() async {
    DateTime? t;
    try {
      t = await TimeAnchorStore.trustedNow();
    } catch (_) {}
    _serverUtc = t;
    _sejak
      ..reset()
      ..start();
  }

  static DateTime? get _tepercayaUtc => _serverUtc?.add(_sejak.elapsed);

  /// Jam dinding WIB sekarang (tanpa zona, seperti jam shift).
  static DateTime now() {
    if (TestingConfig.timeOverrideActive) return TestingConfig.now();
    return jamDindingWib(_tepercayaUtc ?? DateTime.now());
  }

  static DateTime jamDindingWib(DateTime t) {
    final w = t.toUtc().add(_wib);
    return DateTime(w.year, w.month, w.day, w.hour, w.minute, w.second,
        w.millisecond);
  }

  /// True bila jam HP melenceng lebih dari [batasSelisih] dari jam server.
  /// Yang dibandingkan titik waktunya, jadi HP di WITA/WIT dengan jam otomatis
  /// tidak dianggap salah.
  static bool jamHpSalah([DateTime? jamHp]) {
    if (TestingConfig.timeOverrideActive) return false;
    final server = _tepercayaUtc;
    if (server == null) return false;
    return (jamHp ?? DateTime.now()).difference(server).abs() > batasSelisih;
  }

  /// Hanya untuk test.
  static void resetForTest() => _serverUtc = null;
}
