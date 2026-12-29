import 'package:flutter/material.dart';

import '../config/testing_config.dart';
import '../models/attendance_policy.dart';
import '../models/models.dart';
import 'api_client.dart';
import 'attendance_service.dart';
import 'liveness_challenge.dart';
import 'offline/offline_attendance.dart';
import 'offline/offline_overlay.dart';
import 'offline/offline_queue.dart';
import 'offline/offline_recorder.dart';
import 'temp_file_cleanup.dart';
import 'offline/offline_sync.dart';
import 'session_service.dart';
import 'calendar_service.dart';

export 'offline/offline_attendance.dart' show AttendanceSubmitResult;

/// Status kehadiran karyawan hari ini
enum AttendanceProviderStatus {
  notCheckedIn, // Belum check-in sama sekali
  checkedIn, // Sudah check-in, sedang bekerja
  onBreak, // Sedang istirahat
  breakEnded, // Selesai istirahat, kembali bekerja
  checkedOut, // Sudah check-out, selesai hari ini
}

/// Aturan jam kerja — Fase 8: seluruhnya berasal dari SHIFT staff di database.
///
/// Sebelumnya kelas ini berisi konstanta hardcode yang salah dan saling
/// bertentangan dengan data nyata:
///   - `breakStartHour = 12` / `breakEndHour = 13` — jendela istirahat
///     karangan yang tidak ada di database mana pun. Tombol istirahat hanya
///     aktif pukul 12:00–13:00, padahal shift staff bisa berbeda-beda.
///   - `checkoutCutoffHour = 24` dan `normalCheckoutHour = 24` — inilah
///     sumber bug "jam kerja mulai dari 24.00.00" yang dilaporkan: jam pulang
///     dianggap pukul 24, sehingga check-out praktis tidak pernah "boleh"
///     dan seluruh perhitungan sisa jam kerja meleset sehari penuh.
///
/// Sekarang jam masuk/pulang dibaca dari `Shift.jamMasuk`/`Shift.jamPulang`
/// (endpoint hari-libur mengembalikannya bersama kalender kerja), dan
/// istirahat tidak lagi dibatasi jendela jam apa pun — staff menekan
/// break-in/break-out kapan pun ia istirahat, yang dicatat hanyalah DURASI.
class AttendanceRules {
  AttendanceRules._();

  static TimeOfDay? _jamMasuk;
  static TimeOfDay? _jamPulang;

  // Sprint 3: jam istirahat TETAP shift (`Shift.jamIstirahatMulai`/
  // `jamIstirahatSelesai`). Null bila Shift tidak punya jam istirahat
  // terkonfigurasi — pemanggil (mis. `BreakScreen`) harus fallback ke durasi
  // hardcode, BUKAN memakai angka karangan.
  static TimeOfDay? _jamIstirahatMulai;
  static TimeOfDay? _jamIstirahatSelesai;

  // 2026-09-09 -- toleransi pulang awal (`Shift.toleransiPulang`, menit).
  // Default 0 (bukan null) supaya sebelum kalender termuat, "boleh
  // check-out paling awal" jatuh balik ke jamPulang persis -- konservatif,
  // sama seperti perilaku sebelum field ini ada.
  static int _toleransiPulangMenit = 0;

  // 2026-09-11 -- `Shift.jamPulangHariBerikutnya`. true = jam pulang shift
  // jatuh di hari BERIKUTNYA. Sebelumnya "lintas hari" hanya DITEBAK di
  // [computePulangTarget] dari `jamPulang <= jamMasuk`; sekarang penyetelan
  // admin di web yang menentukan, dan tebakan itu cuma cadangan.
  static bool? _jamPulangHariBerikutnya;

  /// Diisi dari [WorkCalendar] setelah kalender kerja termuat.
  static void hydrateFromShift({
    required String jamMasuk,
    required String jamPulang,
    String? jamIstirahatMulai,
    String? jamIstirahatSelesai,
    int toleransiPulangMenit = 0,
    bool? jamPulangHariBerikutnya,
  }) {
    _jamPulangHariBerikutnya = jamPulangHariBerikutnya;
    _jamMasuk = _parse(jamMasuk) ?? _jamMasuk;
    _jamPulang = _parse(jamPulang) ?? _jamPulang;
    // Beda dari jamMasuk/jamPulang: null di sini artinya Shift MEMANG tidak
    // punya jam istirahat (bukan "kalender belum termuat"), jadi tidak
    // dijaga oleh `?? _jamIstirahatMulai` — nilai terbaru dari server selalu
    // menang, termasuk saat itu null.
    _jamIstirahatMulai = jamIstirahatMulai == null ? null : _parse(jamIstirahatMulai);
    _jamIstirahatSelesai =
        jamIstirahatSelesai == null ? null : _parse(jamIstirahatSelesai);
    _toleransiPulangMenit = toleransiPulangMenit;
  }

  // ── 2026-09-10: snapshot shift-terms PER-INSTANCE hari ini ──────────────
  //
  // Mirror sisi client dari bugfix backend `resolveShiftTerms`
  // (`src/routes/mobile/attendance.ts`, lihat entri "Attendance shift-terms
  // snapshot" di `docs/api-contracts/sprint3.md`): kalau office admin
  // mengedit Shift SELAGI staff sedang clock-in (antara check-in dan
  // check-out), gerbang peringatan "Belum Jam Pulang!" di client dulu diam-
  // diam ikut memakai nilai Shift BARU yang di-edit -- padahal backend
  // sendiri sekarang menilai checkout terhadap snapshot yang direkam SEKALI
  // saat check-in. Field di bawah ini adalah snapshot itu (dari
  // `GET .../attendance/today`, field `jamPulangShiftSnapshot`/
  // `toleransiPulangSnapshot`/`jamMasukShiftSnapshot`) -- non-null berarti
  // "menang" atas nilai Shift LIVE ([_jamMasuk]/[_jamPulang]/
  // [_toleransiPulangMenit] di atas) HANYA untuk keputusan early-checkout
  // hari ini; null (belum ada sesi terbuka hari ini lewat jalur ini, atau
  // baris pra-migrasi) berarti jatuh balik ke nilai live seperti sebelum fix
  // ini -- pola "snapshot menang kalau ada, kalau tidak pakai live" persis
  // sama seperti `resolveShiftTerms` backend.
  static TimeOfDay? _snapshotJamMasuk;
  static TimeOfDay? _snapshotJamPulang;
  static int? _snapshotToleransiPulang;

  /// Diisi dari record `AttendanceRecord` hari ini (`.../attendance/today`).
  /// Panggil ini sesegar mungkin persis sebelum keputusan early-checkout
  /// diambil (`main_screen.dart#_onFabTap`) -- bukan cuma sekali di awal
  /// sesi -- karena celah bug yang di-fix ini persis "check-in lalu Shift
  /// diedit lalu (jauh) kemudian staff tap check-out", dan hidrasi sekali di
  /// awal sesi bisa ketinggalan edit yang terjadi setelahnya.
  static void hydrateTodaySnapshot({
    String? jamMasukShiftSnapshot,
    String? jamPulangShiftSnapshot,
    int? toleransiPulangSnapshot,
  }) {
    _snapshotJamMasuk =
        jamMasukShiftSnapshot == null ? null : _parse(jamMasukShiftSnapshot);
    _snapshotJamPulang =
        jamPulangShiftSnapshot == null ? null : _parse(jamPulangShiftSnapshot);
    _snapshotToleransiPulang = toleransiPulangSnapshot;
  }

  static TimeOfDay? get _effectiveJamMasukForCheckout =>
      _snapshotJamMasuk ?? _jamMasuk;
  static TimeOfDay? get _effectiveJamPulangForCheckout =>
      _snapshotJamPulang ?? _jamPulang;
  static int get _effectiveToleransiPulangForCheckout =>
      _snapshotToleransiPulang ?? _toleransiPulangMenit;

  /// Label jam pulang yang dipakai dialog "Belum Jam Pulang!" -- snapshot
  /// kalau ada (record absensi hari ini), kalau tidak jam pulang Shift live.
  /// Beda dari [jamPulangLabel] (SELALU live) supaya pesan dialog tidak
  /// pernah menyebut jam yang berbeda dari yang benar-benar dipakai
  /// [earliestCheckoutTarget] di bawah.
  static String get todayJamPulangLabel => _fmt(_effectiveJamPulangForCheckout);

  static TimeOfDay? _parse(String hhmm) {
    final parts = hhmm.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h > 23 || m > 59) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  /// Jam pulang shift. Null bila kalender belum termuat — pemanggil harus
  /// memperlakukan itu sebagai "belum tahu", BUKAN memakai angka karangan.
  static TimeOfDay? get jamPulang => _jamPulang;
  static TimeOfDay? get jamMasuk => _jamMasuk;

  /// Jam istirahat TETAP shift. Null bila Shift tidak punya jam istirahat
  /// terkonfigurasi.
  static TimeOfDay? get jamIstirahatMulai => _jamIstirahatMulai;
  static TimeOfDay? get jamIstirahatSelesai => _jamIstirahatSelesai;

  static String get jamPulangLabel => _fmt(_jamPulang);
  static String get jamMasukLabel => _fmt(_jamMasuk);
  static String get jamIstirahatSelesaiLabel => _fmt(_jamIstirahatSelesai);

  /// Target countdown istirahat hari ini (tanggal SEKARANG + jam
  /// `jamIstirahatSelesai` shift) — SELALU mengarah ke jam selesai TETAP,
  /// berapa pun jam staff menekan "Mulai Istirahat". Null bila Shift tidak
  /// punya jam istirahat terkonfigurasi, pemanggil harus fallback ke durasi
  /// hardcode di kasus itu.
  static DateTime? get breakEndTargetToday {
    final t = _jamIstirahatSelesai;
    if (t == null) return null;
    final now = TestingConfig.now();
    return DateTime(now.year, now.month, now.day, t.hour, t.minute);
  }

  /// Detik tersisa sampai [breakEndTargetToday] — NEGATIF berarti sudah lewat
  /// jam selesai istirahat (overtime), bukan berhenti di 0. Null bila Shift
  /// tidak punya jam istirahat terkonfigurasi; pemanggil harus fallback ke
  /// durasi hardcode di kasus itu (mis. `BreakScreen`).
  static int? get secondsUntilBreakEnd {
    final target = breakEndTargetToday;
    if (target == null) return null;
    return target.difference(TestingConfig.now()).inSeconds;
  }

  static String _fmt(TimeOfDay? t) => t == null
      ? '--:--'
      : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  /// Target `DateTime` jam pulang shift yang BENAR relatif terhadap `now`,
  /// overnight-wrap-aware.
  ///
  /// Sprint 3 Fase 6 (2026-09-07): shift NORMAL (jam pulang > jam masuk,
  /// mis. 08:00–17:00) selalu diarahkan ke jam pulang HARI INI, berapa pun
  /// jam sekarang -- sama seperti sebelumnya, dan itu sudah benar untuk
  /// kasus ini (before/during/after shift semua dibandingkan terhadap satu
  /// titik yang sama).
  ///
  /// Shift OVERNIGHT (jam pulang <= jam masuk, mis. 21:00–06:00) butuh
  /// pemilihan tanggal: dulu kode ini SELALU memakai jam pulang hari ini,
  /// jadi begitu jam sekarang < jam pulang tapi shift belum lagi mulai
  /// malam itu (mis. jam 15:00 siang), `target` yang dihasilkan (hari ini
  /// jam 06:00) sudah LEWAT -- `isAfterNormalCheckout` salah bilang "sudah
  /// waktunya checkout" padahal shift malam itu bahkan belum dimulai.
  /// Sebaliknya begitu shift beneran jalan lewat tengah malam (mis. jam
  /// 23:00), `target` hari ini jam 06:00 juga SALAH arah (di masa lalu),
  /// bikin `timeUntilCheckout` jadi null padahal seharusnya masih
  /// menghitung mundur ke besok jam 06:00.
  ///
  /// Aturan yang benar (dipisah HANYA untuk kasus overnight): jam sekarang
  /// < jam masuk berarti kita masih di "ekor" shift semalam ATAU di jeda
  /// siang sebelum shift malam ini mulai -- keduanya memakai jam pulang
  /// HARI INI (yang di kasus jeda siang otomatis sudah lewat, memicu
  /// `isAfterNormalCheckout = true` dengan benar). Begitu jam sekarang >=
  /// jam masuk, shift malam ini sudah berjalan -- jam pulang jadi BESOK.
  ///
  /// Catatan jujur soal batasnya: jeda siang [jamPulang, jamMasuk) itu
  /// sendiri ambigu kalau HANYA dilihat dari jam-di-hari saja -- tidak bisa
  /// dibedakan antara "lupa checkout berjam-jam" vs "check-in lebih awal
  /// dari biasanya buat shift malam nanti", karena kelas ini cuma menyimpan
  /// TimeOfDay statis shift, bukan jam check-in AKTUAL hari itu. Pilihan di
  /// atas (anggap sudah lewat) konservatif dan sama seperti perilaku SEBELUM
  /// fix ini untuk seluruh rentang jam -- bukan klaim sempurna buat kasus
  /// tepi itu, cuma tidak lebih buruk dari sebelumnya di situ. Fix ini
  /// secara spesifik menyasar bug yang benar-benar dilaporkan: shift lagi
  /// berjalan melewati tengah malam (jam sekarang >= jam masuk).
  ///
  /// Pure (no static state, no `TestingConfig` dependency) version of the
  /// calculation above -- pulled out purely so it's actually unit-testable.
  /// `TestingConfig.now()` is compile-time gated behind
  /// `bool.fromEnvironment('TESTING_MODE', ...)`, and `flutter test` never
  /// receives `--dart-define` (see `test/testing_config_test.dart`'s own
  /// comment on this), so a test can never make `TestingConfig.now()`
  /// return anything but the real wall clock -- there would be no way to
  /// exercise the overnight-midnight-crossing branches deterministically
  /// without this split. `_pulangTarget` below is the only caller in real
  /// app code.
  static DateTime? computePulangTarget({
    required DateTime now,
    required TimeOfDay? jamMasuk,
    required TimeOfDay? jamPulang,
    /// `Shift.jamPulangHariBerikutnya`. null = tidak tersedia, jatuh ke
    /// tebakan lama `jamPulang <= jamMasuk` (perilaku sebelum 2026-09-11).
    bool? jamPulangHariBerikutnya,
  }) {
    if (jamPulang == null) return null;
    final today = DateTime(now.year, now.month, now.day);
    final todayPulang = today
        .add(Duration(hours: jamPulang.hour, minutes: jamPulang.minute));

    if (jamMasuk == null) return todayPulang; // kalender belum lengkap termuat

    final pulangMin = jamPulang.hour * 60 + jamPulang.minute;
    final masukMin = jamMasuk.hour * 60 + jamMasuk.minute;
    final isOvernight = jamPulangHariBerikutnya ?? (pulangMin <= masukMin);
    if (!isOvernight) return todayPulang;

    final nowMin = now.hour * 60 + now.minute;
    if (nowMin < masukMin) return todayPulang;
    return todayPulang.add(const Duration(days: 1));
  }

  static DateTime? get _pulangTarget => computePulangTarget(
        now: TestingConfig.now(),
        jamMasuk: _jamMasuk,
        jamPulang: _jamPulang,
        jamPulangHariBerikutnya: _jamPulangHariBerikutnya,
      );

  /// Sudah melewati jam pulang shift?
  ///
  /// TESTING — `TestingConfig.now()` mengembalikan jam asli HP di mode normal,
  /// dan `TestingConfig.clockTime` saat mode testing aktif. Dipakai supaya
  /// dialog "Belum Jam Pulang!" tidak menghalangi pengujian check-out.
  static bool get isAfterNormalCheckout {
    final target = _pulangTarget;
    if (target == null) return false;
    return !TestingConfig.now().isBefore(target);
  }

  /// 2026-09-09 -- jam PALING AWAL staff boleh check-out tanpa peringatan
  /// "Belum Jam Pulang!" (jam pulang dikurangi toleransi pulang). HANYA
  /// dipakai untuk keputusan "tampilkan peringatan atau tidak" -- setiap
  /// pemakaian [jamPulang]/[isAfterNormalCheckout] LAIN (kartu Aktivitas,
  /// hitung lembur, dst) tetap ke jam pulang SHIFT live, bukan target yang
  /// sudah dilonggarkan ini.
  ///
  /// 2026-09-10 -- dihitung dari [_effectiveJamPulangForCheckout]/
  /// [_effectiveToleransiPulangForCheckout] (snapshot hari ini kalau ada,
  /// kalau tidak live), BUKAN [_pulangTarget]/[_toleransiPulangMenit] yang
  /// selalu live -- lihat komentar [hydrateTodaySnapshot] di atas untuk bug
  /// yang ini fix.
  static DateTime? get earliestCheckoutTarget {
    final target = computePulangTarget(
      now: TestingConfig.now(),
      jamMasuk: _effectiveJamMasukForCheckout,
      jamPulang: _effectiveJamPulangForCheckout,
      // SENGAJA tanpa penanda lintas hari: jam yang dipakai di sini bisa
      // berasal dari SNAPSHOT baris absensi hari ini (yang tidak menyimpan
      // penanda itu). Memadukan jam snapshot dengan penanda Shift LIVE bisa
      // saling bertentangan, jadi di jalur ini "lintas hari" tetap
      // diturunkan dari pasangan jam yang sama — konsisten dengan
      // `resolveShiftTerms` di backend.
    );
    if (target == null) return null;
    return target.subtract(Duration(minutes: _effectiveToleransiPulangForCheckout));
  }

  /// Sudah melewati jam paling awal boleh check-out (jam pulang shift
  /// dikurangi toleransi)? Beda dari [isAfterNormalCheckout] -- ini yang
  /// dipakai FAB check-out (main_screen.dart) buat keputusan "tampilkan
  /// peringatan sebelum kamera dibuka atau tidak".
  static bool get isAfterEarliestCheckout {
    final target = earliestCheckoutTarget;
    if (target == null) return false;
    return !TestingConfig.now().isBefore(target);
  }

  /// Berapa lama lagi sampai jam pulang (null bila sudah lewat/belum diketahui).
  static Duration? get timeUntilCheckout {
    final target = _pulangTarget;
    if (target == null) return null;
    final now = TestingConfig.now();
    return now.isBefore(target) ? target.difference(now) : null;
  }

  /// Sudah berapa lama LEWAT jam pulang (lembur berjalan) -- null bila
  /// belum lewat jam pulang atau kalender belum termuat. Pasangan
  /// [timeUntilCheckout]: tepat satu dari keduanya non-null pada satu
  /// waktu (persis titik jam pulang, keduanya null sesaat).
  static Duration? get overtimeElapsedSinceCheckout {
    final target = _pulangTarget;
    if (target == null) return null;
    final now = TestingConfig.now();
    return now.isBefore(target) ? null : now.difference(target);
  }

  // ── Countdown jam kerja & batas lembur ──────────────────────────────
  //
  // Semuanya berpatokan pada [_pulangTarget], BUKAN "jam pulang hari ini"
  // yang dirakit sendiri. Itu penting untuk shift overnight (21:00–06:00):
  // jam pulang shift yang sedang berjalan bisa jatuh BESOK, dan versi awal
  // getter-getter ini (yang selalu memakai tanggal hari ini) akan mengira
  // jam pulangnya sudah lewat berjam-jam padahal shift-nya baru mulai.
  // Lihat [computePulangTarget] di atas.

  /// Jam MASUK dari shift yang jam pulangnya [pulangTarget] — yaitu
  /// [pulangTarget] dikurangi panjang shift.
  ///
  /// Dihitung MUNDUR dari jam pulang, bukan dirakit dari tanggal hari ini,
  /// supaya pasangan masuk–pulang selalu berasal dari SATU shift yang sama;
  /// pada shift overnight yang sedang berjalan, jam masuknya ada di hari
  /// kemarin sementara jam pulangnya besok, dan merakit keduanya dari
  /// tanggal hari ini akan menghasilkan rentang kerja 22 jam atau negatif.
  ///
  /// Pure (tanpa static state / [TestingConfig]) dengan alasan yang sama
  /// seperti [computePulangTarget] — lihat komentarnya: `flutter test` tidak
  /// pernah menerima `--dart-define`, jadi cabang overnight-nya mustahil
  /// diuji lewat getter yang membaca jam sistem.
  static DateTime? computeMasukTarget({
    required DateTime? pulangTarget,
    required TimeOfDay? jamMasuk,
    required TimeOfDay? jamPulang,
  }) {
    if (pulangTarget == null || jamMasuk == null || jamPulang == null) {
      return null;
    }
    final pulangMin = jamPulang.hour * 60 + jamPulang.minute;
    final masukMin = jamMasuk.hour * 60 + jamMasuk.minute;
    // Panjang shift dalam menit; overnight (pulang <= masuk) melewati
    // tengah malam sehingga perlu ditambah 24 jam.
    final span = pulangMin > masukMin
        ? pulangMin - masukMin
        : pulangMin - masukMin + 24 * 60;
    return pulangTarget.subtract(Duration(minutes: span));
  }

  static DateTime? get jamMasukTarget => computeMasukTarget(
        pulangTarget: _pulangTarget,
        jamMasuk: _jamMasuk,
        jamPulang: _jamPulang,
      );

  // ── Sprint 3 Fase 4 (2026-09-08): pengingat time-driven sebelum check-in ──
  //
  // Sama pola pasangan null-di-satu-sisi seperti [timeUntilCheckout]/
  // [overtimeElapsedSinceCheckout]: tepat satu dari [timeUntilMasuk]/
  // [lateSinceMasuk] non-null pada satu waktu (persis di titik jam masuk,
  // keduanya null sesaat).

  /// Fix (2026-09-08, post-ship review) -- [jamMasukTarget] di atas SENGAJA
  /// resolve ke masuk KEMARIN selagi masih di ekor shift overnight yang
  /// belum sampai jam pulangnya sendiri (benar buat [remainingWorkTime]/
  /// [overtimeElapsed] pasca check-in). Tapi resolusi "kemarin" yang sama
  /// itu SALAH buat pengingat pra-check-in (T-15/T-5/telat) di
  /// `main_screen.dart`: pas JEDA SIANG biasa sebelum shift overnight
  /// dimulai (pulangMin <= nowMin < masukMin, mis. jam 14:00 buat shift
  /// 21:00-06:00), [jamMasukTarget] tetap balikin kemarin jam 21:00 --
  /// sudah lewat berjam-jam -- jadi staff yang memang belum mulai shift
  /// HARI INI malah dapat alert "sudah telat" palsu, bukan pengingat T-15/
  /// T-5 buat masuk NANTI MALAM. Persis kenapa komentar [computeMasukTarget]
  /// sendiri nyebut kasus jeda siang ini "ambigu ... konservatif, bukan
  /// klaim sempurna" -- konservatif itu benar buat [isAfterNormalCheckout],
  /// salah buat "kapan masuk BERIKUTNYA".
  ///
  /// Split overnight/non-overnight sama kayak [computeMasukTarget], HANYA
  /// sub-kasus jeda siang yang beda: resolve ke masuk HARI INI (yang akan
  /// datang) bukan kemarin (yang sudah lewat). 2 cabang lain (masih di
  /// dalam shift overnight yang belum sampai pulangnya sendiri; shift
  /// sudah berjalan lewat jam masuknya sendiri) identik dengan
  /// [computeMasukTarget] -- staff di salah satu dari itu memang benar
  /// "telat sejak" shift yang SEDANG berjalan, bukan "shift berikutnya
  /// nanti malam".
  static DateTime? computeNextMasukTarget({
    required DateTime now,
    required TimeOfDay? jamMasuk,
    required TimeOfDay? jamPulang,
  }) {
    if (jamMasuk == null || jamPulang == null) return null;
    final today = DateTime(now.year, now.month, now.day);
    final todayMasuk =
        today.add(Duration(hours: jamMasuk.hour, minutes: jamMasuk.minute));

    final masukMin = jamMasuk.hour * 60 + jamMasuk.minute;
    final pulangMin = jamPulang.hour * 60 + jamPulang.minute;
    final isOvernight = pulangMin <= masukMin;
    if (!isOvernight) return todayMasuk;

    final nowMin = now.hour * 60 + now.minute;
    if (nowMin >= masukMin) return todayMasuk; // shift overnight sudah jalan malam ini
    if (nowMin < pulangMin) {
      // Masih di ekor shift overnight yang mulai KEMARIN.
      return todayMasuk.subtract(const Duration(days: 1));
    }
    // Jeda siang (pulangMin <= nowMin < masukMin): masuk berikutnya NANTI MALAM.
    return todayMasuk;
  }

  static DateTime? get _nextMasukTarget => computeNextMasukTarget(
        now: TestingConfig.now(),
        jamMasuk: _jamMasuk,
        jamPulang: _jamPulang,
      );

  /// Berapa lama lagi sampai jam masuk shift (null bila sudah lewat/belum
  /// diketahui).
  static Duration? get timeUntilMasuk {
    final target = _nextMasukTarget;
    if (target == null) return null;
    final now = TestingConfig.now();
    return now.isBefore(target) ? target.difference(now) : null;
  }

  /// Sudah berapa lama LEWAT jam masuk (null bila belum lewat/belum
  /// diketahui) — dipakai buat pengingat "sudah telat", BUKAN buat mengarang
  /// angka toleransi keterlambatan (tidak ada field itu di client).
  static Duration? get lateSinceMasuk {
    final target = _nextMasukTarget;
    if (target == null) return null;
    final now = TestingConfig.now();
    return now.isBefore(target) ? null : now.difference(target);
  }

  /// Titik tengah shift (jam masuk + separuh durasi shift) — dipakai buat
  /// pengingat "belum istirahat" di Fase 4. Null bila jam shift belum
  /// diketahui.
  static DateTime? get halfShiftTarget {
    final masuk = jamMasukTarget;
    final pulang = _pulangTarget;
    if (masuk == null || pulang == null) return null;
    return masuk.add(pulang.difference(masuk) ~/ 2);
  }

  /// Sudah melewati titik tengah shift?
  static bool get isPastHalfShift {
    final target = halfShiftTarget;
    if (target == null) return false;
    return !TestingConfig.now().isBefore(target);
  }

  /// SISA waktu kerja sampai jam pulang — inti dari perubahan "timer ke atas
  /// jadi countdown ke bawah" di kartu Aktivitas Hari Ini.
  ///
  /// Titik awalnya BUKAN jam check-in, melainkan `max(sekarang, jam masuk)`.
  /// Contoh yang menentukan aturan ini: shift 08:00–17:00 dan staff check-in
  /// pukul 07:55. Countdown-nya tetap 09:00:00 (rentang penuh jam masuk →
  /// jam pulang) dan diam di situ sampai pukul 08:00, baru kemudian
  /// berkurang. Datang lebih awal tidak menambah sisa jam kerja, karena jam
  /// kerjanya memang belum dimulai.
  ///
  /// Bedanya dengan [timeUntilCheckout]: yang itu jarak MENTAH ke jam pulang
  /// (dan null begitu lewat), yang ini sudah dijepit ke jam masuk dan
  /// mengembalikan [Duration.zero] setelah jam pulang — sejak titik itu yang
  /// berjalan adalah [overtimeElapsed], hitung NAIK dari 00:00:00. Null bila
  /// jam shift belum diketahui.
  static Duration? computeRemainingWorkTime({
    required DateTime now,
    required DateTime? pulangTarget,
    required DateTime? masukTarget,
  }) {
    if (pulangTarget == null) return null;
    final start = (masukTarget != null && now.isBefore(masukTarget))
        ? masukTarget
        : now;
    final left = pulangTarget.difference(start);
    return left.isNegative ? Duration.zero : left;
  }

  static Duration? get remainingWorkTime => computeRemainingWorkTime(
        now: TestingConfig.now(),
        pulangTarget: _pulangTarget,
        masukTarget: jamMasukTarget,
      );

  /// Lama LEMBUR yang sedang berjalan: waktu sejak jam pulang terlewati,
  /// dimulai dari 00:00:00 tepat di jam pulang. Null bila jam shift belum
  /// diketahui, [Duration.zero] bila belum lewat jam pulang.
  ///
  /// Sama sumbernya dengan [overtimeElapsedSinceCheckout]; yang membedakan
  /// hanya perlakuan "belum lembur" — null di sana (dipakai untuk memilih
  /// label mana yang tampil), nol di sini (dipakai untuk aritmetika batas
  /// lembur).
  static Duration? get overtimeElapsed {
    if (_pulangTarget == null) return null;
    return overtimeElapsedSinceCheckout ?? Duration.zero;
  }

  /// Sudah masuk fase lembur (jam pulang terlewati)?
  static bool get isOvertimeRunning => overtimeElapsedSinceCheckout != null;

  // ── Batas maksimal lembur ───────────────────────────────────────────
  //
  // Angka default 4 jam mengikuti `LEMBUR_MAX_JAM_PER_HARI` di backend
  // (routes/mobile/lembur.ts, PP 35/2021) — sengaja SAMA supaya app tidak
  // memperingatkan di ambang yang berbeda dari yang divalidasi server.
  // Jabatan yang punya `maxExtraHour` sendiri memakai angkanya.
  static const int _defaultMaxLemburJam = 4;
  static int _maxLemburJam = _defaultMaxLemburJam;

  /// Dipanggil setelah profil staff termuat (`maxExtraHour` jabatan).
  static void hydrateMaxLembur(int? maxExtraHour) {
    _maxLemburJam = (maxExtraHour != null && maxExtraHour > 0)
        ? (maxExtraHour < _defaultMaxLemburJam
            ? maxExtraHour
            : _defaultMaxLemburJam)
        : _defaultMaxLemburJam;
  }

  static Duration get maxLembur => Duration(hours: _maxLemburJam);
  static int get maxLemburJam => _maxLemburJam;

  /// Batas akhir yang wajar untuk check-out shift ini: jam pulang + batas
  /// maksimal lembur. Lewat titik ini, staff yang masih "bekerja" hampir
  /// pasti lupa check-out, bukan sedang lembur.
  static DateTime? get overtimeDeadline {
    final pulang = _pulangTarget;
    if (pulang == null) return null;
    return pulang.add(maxLembur);
  }

  /// Sudah melewati batas maksimal lembur?
  static bool get isPastOvertimeLimit {
    final over = overtimeElapsedSinceCheckout;
    return over != null && over > maxLembur;
  }
}

/// Shared state untuk status absensi — dipakai HomeTab dan FAB di MainScreen.
///
/// Fase 8: state ini bukan lagi "kebenaran" — ia CERMIN dari baris
/// `attendance` hari ini di database. Setiap aksi (check-in/out, break)
/// memanggil backend dulu, lalu men-hidrasi ulang dari record yang dikembalikan.
/// Sebelumnya break murni hidup di memori app: hilang saat app ditutup, tidak
/// pernah sampai ke DB, dan durasinya tidak masuk laporan mana pun.
class AttendanceProvider extends ChangeNotifier {
  AttendanceProviderStatus _status = AttendanceProviderStatus.notCheckedIn;
  DateTime? _checkInTime;
  DateTime? _checkOutTime;

  /// Record hari ini yang DITAMPILKAN: dari server + absen offline yang masih
  /// di antrean (null bila belum absen).
  AttendanceRecord? _today;

  /// Record hari ini apa adanya dari server (tanpa antrean offline).
  AttendanceRecord? _serverToday;

  // ── Absen offline (Sprint 7): kejadian di antrean milik staff ini ──
  String? _offlineStaffId;
  List<QueuedEvent> _pending = const [];

  /// Absen offline yang belum terkirim, terurut.
  List<QueuedEvent> get pendingEvents => _pending;

  AttendanceProviderStatus get status => _status;
  DateTime? get checkInTime => _checkInTime;
  DateTime? get checkOutTime => _checkOutTime;
  AttendanceRecord? get today => _today;

  bool get isNotCheckedIn => _status == AttendanceProviderStatus.notCheckedIn;
  bool get isCheckedIn => _status == AttendanceProviderStatus.checkedIn;
  bool get isOnBreak => _status == AttendanceProviderStatus.onBreak;
  bool get isBreakEnded => _status == AttendanceProviderStatus.breakEnded;
  bool get isCheckedOut => _status == AttendanceProviderStatus.checkedOut;

  /// Total menit istirahat hari ini yang sudah TERCATAT di DB
  /// (`Attendance.breakDurasi`) — belum termasuk istirahat yang sedang
  /// berjalan; untuk itu pakai [currentBreakDuration].
  int get breakMinutes => _today?.breakMinutes ?? 0;

  /// Uang makan hari ini (rupiah), 0 bila belum check-out / tidak memenuhi syarat.
  int get uangMakan => _today?.uangMakan ?? 0;

  /// Durasi istirahat yang harus DITAMPILKAN sekarang:
  /// akumulasi tersimpan + istirahat yang sedang berjalan (kalau ada).
  Duration get currentBreakDuration {
    var total = Duration(minutes: breakMinutes);
    final startedAt = _today?.breakStartedAt;
    if (startedAt != null) total += DateTime.now().difference(startedAt);
    return total;
  }

  /// Durasi kerja bersih yang berjalan (sudah dikurangi istirahat).
  ///
  /// Titik nolnya adalah MOMEN NYATA check-in (`Attendance.createdAt`, jam
  /// server) — BUKAN jam masuk yang tercatat (`checkIn` = "08:05").
  ///
  /// Kenapa: dua angka itu tidak selalu sama. Jam tercatat bisa berupa jam
  /// yang di-hardcode saat pengujian, entri manual admin, atau jam server yang
  /// berbeda beberapa menit dari jam HP. Dulu timer dihitung
  /// `now - jamMasukTercatat`, sehingga begitu selesai check-in angkanya
  /// langsung meloncat ke selisih jam itu (mis. "06:32:10") alih-alih mulai
  /// dari 00:00:00. Sekarang hitungannya benar-benar dari detik 0 saat tombol
  /// check-in ditekan, dan tetap benar walau app ditutup lalu dibuka lagi
  /// karena patokannya tersimpan di database, bukan di memori app.
  ///
  /// Setelah check-out timer dibekukan memakai `updatedAt` (momen baris ini
  /// terakhir diubah = momen check-out). Ini angka TAMPILAN; jam kerja resmi
  /// untuk penggajian tetap dihitung backend dari `checkIn`/`checkOut`.
  Duration get workDuration {
    final rec = _today;
    if (rec == null || rec.checkIn == null) return Duration.zero;

    // Fallback ke jam masuk tercatat hanya bila `createdAt` tidak terkirim
    // (mis. record lama / entri manual admin).
    final start = rec.recordedAt ?? _checkInTime;
    if (start == null) return Duration.zero;

    final end = _checkOutTime != null
        ? (rec.lastUpdatedAt ?? DateTime.now())
        : DateTime.now();

    final gross = end.difference(start);
    final net = gross - currentBreakDuration;
    return net.isNegative ? Duration.zero : net;
  }

  String get fabActionLabel {
    switch (_status) {
      case AttendanceProviderStatus.notCheckedIn:
        return 'Absen masuk';
      case AttendanceProviderStatus.checkedIn:
        return 'Absen pulang / istirahat';
      case AttendanceProviderStatus.onBreak:
        return 'Selesai Istirahat';
      case AttendanceProviderStatus.breakEnded:
        return 'Absen pulang';
      case AttendanceProviderStatus.checkedOut:
        return 'Sudah Selesai';
    }
  }

  void reset() {
    _status = AttendanceProviderStatus.notCheckedIn;
    _checkInTime = null;
    _checkOutTime = null;
    _today = null;
    _serverToday = null;
    notifyListeners();
  }

  // ── Antrean offline ──────────────────────────────────────────────

  /// Mulai mengikuti antrean offline milik [staffId]: status hari ini
  /// mencerminkan absen yang belum terkirim, dan dimuat ulang dari server
  /// setelah sinkron.
  Future<void> attachOffline(String staffId) async {
    _offlineStaffId = staffId;
    await OfflineQueue.instance.load();
    OfflineQueue.instance.addListener(_onQueueChanged);
    OfflineSyncService.instance.syncedTick.addListener(_onSynced);
    _reloadPending();
  }

  void detachOffline() {
    OfflineQueue.instance.removeListener(_onQueueChanged);
    OfflineSyncService.instance.syncedTick.removeListener(_onSynced);
    _offlineStaffId = null;
  }

  void _reloadPending() {
    final id = _offlineStaffId;
    _pending = id == null ? const [] : OfflineQueue.instance.eventsFor(id);
    _applyToday(applyPendingEvents(_serverToday, _pending));
  }

  void _onQueueChanged() {
    // Saat sinkron berjalan, antrean mengecil satu per satu sementara record
    // server belum dimuat ulang: tunggu [_onSynced] supaya status tidak
    // sempat mundur.
    if (OfflineSyncService.instance.syncing) return;
    _reloadPending();
  }

  Future<void> _onSynced() async {
    try {
      await refreshToday();
    } catch (_) {
      _reloadPending();
    }
    // Antrean bisa berubah tanpa refreshToday (gagal jaringan): pastikan daftar
    // pending terbaru dipakai.
    _reloadPending();
  }

  @override
  void dispose() {
    detachOffline();
    super.dispose();
  }

  // ── Integrasi backend ─────────────────────────────────────────────

  /// Sinkronkan seluruh state dari record absensi hari ini (backend).
  /// Satu-satunya tempat status diturunkan — tidak ada jalur lain yang
  /// menetapkan status "dari tebakan app".
  void hydrateFromToday(AttendanceRecord? serverRec) {
    _serverToday = serverRec;
    _applyToday(applyPendingEvents(serverRec, _pending));
  }

  void _applyToday(AttendanceRecord? rec) {
    _today = rec;
    if (rec == null) {
      _status = AttendanceProviderStatus.notCheckedIn;
      _checkInTime = null;
      _checkOutTime = null;
    } else {
      _checkInTime = rec.checkIn;
      _checkOutTime = rec.checkOut;
      if (rec.checkOut != null) {
        _status = AttendanceProviderStatus.checkedOut;
      } else if (rec.isOnBreak) {
        _status = AttendanceProviderStatus.onBreak;
      } else if (rec.checkIn != null) {
        _status = rec.breakMinutes > 0
            ? AttendanceProviderStatus.breakEnded
            : AttendanceProviderStatus.checkedIn;
      } else {
        _status = AttendanceProviderStatus.notCheckedIn;
      }
    }
    notifyListeners();
  }

  /// Muat ulang record hari ini dari server.
  Future<void> refreshToday() async {
    hydrateFromToday(await AttendanceService.today());
  }

  /// Server menolak karena liveness diwajibkan (kebijakan berubah / cache
  /// basi): ambil ulang kebijakan lalu minta staff mengulang -- kali ini alur
  /// kamera menjalankan liveness -- bukan jalan buntu.
  Future<ApiException> _explainPolicyError(ApiException e) async {
    if (!AttendancePolicyCache.isLivenessRequiredError(e.message)) return e;
    final p = await AttendanceService.policy();
    if (p.wajibFoto && !p.wajibLiveness) {
      // Gagal mengambil ulang: paksa cache memakai liveness supaya percobaan
      // berikutnya tidak buntu di error yang sama.
      final id = await SessionService.getStaffId();
      if (id != null && id.isNotEmpty) {
        AttendancePolicyCache.put(
            id,
            AttendancePolicy(
                sumber: p.sumber,
                kebijakanId: p.kebijakanId,
                nama: p.nama,
                wajibFoto: p.wajibFoto,
                wajibGps: p.wajibGps,
                cekRadius: p.cekRadius,
                deteksiMockGps: p.deteksiMockGps,
                wajibLiveness: true,
                izinkanOffline: p.izinkanOffline,
                batasOfflineHari: p.batasOfflineHari));
      }
    }
    return ApiException(
        'Kebijakan absensi kantor berubah: sekarang perlu verifikasi gerak '
        '(kedip lalu toleh). Silakan tekan absen lagi.');
  }

  /// UUID v4 baru untuk satu aksi absen (header `Idempotency-Key` = `idKejadian`).
  @visibleForTesting
  static String newIdempotencyKey() => OfflineRecorder.uuidV4();

  /// Saat server tidak terjangkau dan kebijakan mengizinkan absen offline,
  /// kejadian masuk antrean dan state langsung mencerminkannya
  /// ([AttendanceSubmitResult.queued]). Pengecekan lokal yang gagal melempar
  /// [ApiException] berisi alasannya (sama seperti penolakan server).
  Future<AttendanceSubmitResult> _queueOrThrow(
    ApiException cause, {
    required String jenis,
    String? fotoPath,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool? lokasiPalsu,
    LivenessReport? liveness,
    String? idKejadian,
  }) async {
    if (!cause.isNetworkError) throw await _explainPolicyError(cause);
    final queued = await OfflineAttendance.tryQueue(
      jenis: jenis,
      status: _status,
      fotoPath: fotoPath,
      latitude: latitude,
      longitude: longitude,
      accuracy: accuracy,
      lokasiPalsu: lokasiPalsu ?? false,
      liveness: liveness?.toJson(),
      idKejadian: idKejadian,
    );
    if (queued == null) throw cause;
    _offlineStaffId ??= queued.staffId;
    _reloadPending();
    return AttendanceSubmitResult.queued;
  }

  /// Check-in ke backend lalu update state. Melempar [ApiException] bila gagal
  /// — termasuk saat koordinat GPS berada di luar radius lokasi kerja.
  Future<AttendanceSubmitResult> checkInRemote({
    String? fotoPath,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool? lokasiPalsu,
    LivenessReport? liveness,
  }) async {
    // Dibuat SEBELUM percobaan online dan dipakai ulang sebagai idKejadian
    // bila jatuh ke antrean offline (kontrak sprint7 A.5b).
        try {
      final idKey = newIdempotencyKey();
      final AttendanceRecord rec;
      try {
        rec = await AttendanceService.checkIn(
          idempotencyKey: idKey,
          fotoMasuk: fotoPath,
          latitude: latitude,
          longitude: longitude,
          accuracy: accuracy,
          lokasiPalsu: lokasiPalsu,
          liveness: liveness,
        );
      } on ApiException catch (e) {
        // `await` is required: without it `finally` deletes the selfie while the
        // offline queue is still copying it, so no offline attendance is saved.
        return await _queueOrThrow(e,
            jenis: QueuedEvent.jenisMasuk,
            idKejadian: idKey,
            fotoPath: fotoPath,
            latitude: latitude,
            longitude: longitude,
            accuracy: accuracy,
            lokasiPalsu: lokasiPalsu,
            liveness: liveness);
      }
      hydrateFromToday(rec);
      return AttendanceSubmitResult.sent;
    } finally {
      // Selfie kamera tidak dipakai lagi: online sukses, masuk antrean (salinan
      // terenkripsi), atau ditolak -- ambil ulang foto bila diulang.
      await TempFiles.delete(fotoPath);
    }
  }

  /// Check-out ke backend lalu update state.
  Future<AttendanceSubmitResult> checkOutRemote({
    String? fotoPath,
    double? latitude,
    double? longitude,
    double? accuracy,
    bool? lokasiPalsu,
    LivenessReport? liveness,
  }) async {
        try {
      final idKey = newIdempotencyKey();
      final AttendanceRecord rec;
      try {
        rec = await AttendanceService.checkOut(
          idempotencyKey: idKey,
          fotoKeluar: fotoPath,
          latitude: latitude,
          longitude: longitude,
          accuracy: accuracy,
          lokasiPalsu: lokasiPalsu,
          liveness: liveness,
        );
      } on ApiException catch (e) {
        // `await` is required: without it `finally` deletes the selfie while the
        // offline queue is still copying it, so no offline attendance is saved.
        return await _queueOrThrow(e,
            jenis: QueuedEvent.jenisPulang,
            idKejadian: idKey,
            fotoPath: fotoPath,
            latitude: latitude,
            longitude: longitude,
            accuracy: accuracy,
            lokasiPalsu: lokasiPalsu,
            liveness: liveness);
      }
      hydrateFromToday(rec);
      return AttendanceSubmitResult.sent;
    } finally {
      // Selfie kamera tidak dipakai lagi: online sukses, masuk antrean (salinan
      // terenkripsi), atau ditolak -- ambil ulang foto bila diulang.
      await TempFiles.delete(fotoPath);
    }
  }

  /// Mulai istirahat (tercatat di DB, bukan hanya di memori app).
  Future<AttendanceSubmitResult> startBreakRemote() async {
    final idKey = newIdempotencyKey();
    try {
      hydrateFromToday(
          await AttendanceService.breakIn(idempotencyKey: idKey));
      return AttendanceSubmitResult.sent;
    } on ApiException catch (e) {
      return _queueOrThrow(e,
          jenis: QueuedEvent.jenisMulaiIstirahat, idKejadian: idKey);
    }
  }

  /// Selesai istirahat — server menghitung & menambah `breakDurasi`.
  Future<AttendanceSubmitResult> endBreakRemote() async {
    final idKey = newIdempotencyKey();
    try {
      hydrateFromToday(
          await AttendanceService.breakOut(idempotencyKey: idKey));
      return AttendanceSubmitResult.sent;
    } on ApiException catch (e) {
      return _queueOrThrow(e,
          jenis: QueuedEvent.jenisSelesaiIstirahat, idKejadian: idKey);
    }
  }

  // ── Sesi yang belum ditutup (lupa break-out / lupa check-out) ────────

  OpenAttendanceSession? _openSession;

  /// Absensi yang menggantung, atau null bila tidak ada. Diisi
  /// [refreshOpenSession]; dibaca HomeTab & MainScreen untuk memblokir
  /// check-in dan menampilkan peringatan.
  OpenAttendanceSession? get openSession => _openSession;

  /// Ada absensi hari SEBELUMNYA yang belum di-checkout — staff tidak boleh
  /// check-in lagi sebelum itu ditutup.
  bool get hasBlockingOpenSession => _openSession?.isPreviousDay == true;

  /// Muat ulang status sesi menggantung. Best-effort: kegagalan jaringan
  /// tidak boleh mengubah state jadi "tidak ada masalah", jadi nilainya
  /// hanya diperbarui saat panggilannya berhasil.
  Future<void> refreshOpenSession() async {
    try {
      _openSession = await AttendanceService.openSession();
      notifyListeners();
    } catch (_) {}
  }

  /// Tutup sesi yang menggantung (jam pulang shift, tanpa lembur) lalu
  /// segarkan state hari ini.
  Future<void> autoCheckoutRemote() async {
    final rec = await AttendanceService.autoCheckout();
    _openSession = null;
    // Baris yang ditutup bisa jadi milik HARI KEMARIN; dalam kasus itu
    // record hari ini tetap null, jadi state hari ini dibaca ulang dari
    // server alih-alih diisi dari respons auto-checkout.
    if (_isToday(rec.date)) {
      hydrateFromToday(rec);
    } else {
      await refreshToday();
    }
  }

  static bool _isToday(DateTime? d) {
    if (d == null) return false;
    final now = DateTime.now();
    return d.year == now.year && d.month == now.month && d.day == now.day;
  }
}
