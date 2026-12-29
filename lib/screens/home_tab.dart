import 'dart:async';
import 'dart:math';
import 'package:hadirin_staff_app/screens/account_tab.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../services/admin_contact.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../config/testing_config.dart';
import '../services/work_clock.dart';
import '../widgets/phone_clock_warning.dart';
import '../widgets/uploaded_file_image.dart';
import '../widgets/attendance_entry_flow.dart';
import '../widgets/error_snackbar.dart';
import '../theme/app_theme.dart';
import '../widgets/common_widgets.dart';
import '../models/attendance_policy.dart';
import '../models/models.dart';
import '../services/attendance_provider.dart';
import '../services/api_client.dart';
import '../services/fake_location_recheck.dart';
import '../services/location_service.dart';
import '../services/attendance_service.dart';
import '../services/calendar_service.dart';
import '../services/profile_service.dart';
import '../services/subscription_gate.dart';
import '../widgets/pilot_banner.dart';
import '../widgets/read_only_banner.dart';
import '../services/push_notification_service.dart';
import 'package:geolocator/geolocator.dart' show Position;
import '../screens/camera_checkin_screen.dart';
import 'break_screen.dart';
import 'notification_screen.dart';
import 'history_screen.dart';
import 'main_screen.dart';
import '../widgets/offline_sync_overlay.dart';
import 'all_attendance_history_screen.dart';
import 'rekening_screen.dart';

class HomeTab extends StatefulWidget {
  final VoidCallback onNavigateToAccount;
  final AttendanceProvider attendance;

  /// Sprint 3 Fase 6 (2026-09-07) -- generalizes `onNavigateToAccount`
  /// (which only ever switches to tab index 4) so notification
  /// deep-linking (see `NotificationScreen.onNavigate`) can jump to
  /// whichever tab a notification's [NotificationTarget] resolves to.
  /// Optional: null in the (currently nonexistent) case HomeTab isn't
  /// hosted inside MainScreen's tabbed layout.
  final void Function(int tabIndex)? onNavigateToTab;

  const HomeTab({
    super.key,
    required this.onNavigateToAccount,
    required this.attendance,
    this.onNavigateToTab,
  });

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  final user = SampleData.currentUser;

  /// Jam yang ditampilkan. WorkClock.now() = jam server di mode normal,
  /// jam hardcode saat MODE TESTING aktif (lib/config/testing_config.dart).
  DateTime _now = WorkClock.now();
  bool _showMascot = false;
  String _mascotMsg = '';

  /// Hari ini boleh absen atau tidak.
  ///
  /// Dulu di-hardcode `true`: master `hari_libur` sudah dipakai payroll dan
  /// date picker pengajuan cuti/izin/lembur, tapi layar Home tidak pernah
  /// membacanya, jadi tombol Check-In tetap muncul di tanggal merah.
  /// Sekarang jawabannya datang dari SERVER lewat blok `hariIni` pada
  /// `GET /mobile/staff/:id/hari-libur` — logika yang sama persis dengan
  /// gerbang di endpoint check-in, termasuk pengecualian untuk staff yang
  /// punya lembur disetujui pada tanggal itu.
  ///
  /// Fail-open: bila kalender gagal dimuat, [WorkCalendar.empty] menjawab
  /// "boleh", dan server tetap menolak sendiri kalau memang libur. App tidak
  /// pernah memblokir staff hanya karena jaringannya bermasalah.
  bool get _isWorkDay => AppCalendar.instance.canCheckInToday;

  /// Nama hari libur hari ini (mis. "Hari Raya Idul Fitri"), untuk kartu
  /// "Hari Libur" di bawah. Null bila hari ini bukan hari libur.
  String? get _holidayName => AppCalendar.instance.hariIni.namaLibur;

  /// Penjelasan dari server kenapa absensi tidak tersedia hari ini.
  String? get _holidayReason => AppCalendar.instance.hariIni.alasan;

  AttendanceProvider get _att => widget.attendance;
  AttendanceProviderStatus get _status => _att.status;

  /// Durasi kerja & istirahat kini dihitung provider dari data DB
  /// (`Attendance.breakDurasi` + jam check-in server), bukan dari timer lokal
  /// yang dulu hanya menghitung `now - checkInTime` tanpa memotong istirahat.
  Duration get _workDur => _att.workDuration;
  Duration get _breakDur => _att.currentBreakDuration;

  /// Fase 8: istirahat tidak lagi dibatasi jendela jam karangan (dulu hanya
  /// aktif 12:00–13:00). Staff boleh istirahat kapan pun selama sudah
  /// check-in dan belum check-out — yang dicatat hanya DURASI-nya.
  bool get _canStartBreak =>
      _status == AttendanceProviderStatus.checkedIn ||
      _status == AttendanceProviderStatus.breakEnded;

  /// Check-out boleh dilakukan kapan pun setelah check-in -- tombolnya
  /// sendiri tidak digerbangi toleransi jam pulang (2026-09-09: itu jadi
  /// tanggung jawab peringatan "Belum Jam Pulang!" yang tampil sebelum
  /// kamera dibuka, lihat `main_screen.dart#_onFabTap` +
  /// `AttendanceRules.cekPulangTerlaluAwal`; server tetap jadi validasi
  /// akhir di `check-out`).
  ///
  /// Dulu digerbangi `AttendanceRules.canCheckout` yang berpatokan
  /// `checkoutCutoffHour = 24` — artinya "setelah pukul 24", yang tidak
  /// pernah tercapai dalam satu hari kerja, sehingga tombol check-out
  /// praktis selalu mati dan teksnya berbunyi "Tersedia setelah pukul 24:00".
  bool get _canCheckout =>
      _status != AttendanceProviderStatus.notCheckedIn &&
      _status != AttendanceProviderStatus.checkedOut;

  // Location (GPS nyata — lihat _checkLocation)
  bool _locationChecked = false;
  bool _locationOn = false;
  /// Fase 8: kini benar-benar terisi, dari `Position.isMocked` milik
  /// geolocator (Android). Sebelumnya kartu peringatan "fake location
  /// terdeteksi" ada di UI tapi flag-nya tidak pernah di-set oleh siapa pun,
  /// jadi peringatan itu mustahil muncul.
  bool _fakeLocation = false;
  bool _checkingLoc = false;
  bool _locationInRange = false;
  String _locationMessage = '';
  Position? _lastPosition;

  /// Kebijakan Absensi efektif (GPS wajib? radius? deteksi mock?). Diambil
  /// ulang tiap `_checkLocation`; gagal -> cache -> strict default.
  AttendancePolicy _policy = AttendancePolicy.strictDefault;

  /// Tombol check-in/out aktif dari sisi GPS. Bila kebijakan tidak
  /// mewajibkan GPS, status lokasi tidak menggerbangi tombol sama sekali.
  ///
  /// Mode baca saja (langganan office read_only) mematikan semua aksi tulis
  /// absensi tanpa memandang GPS — server menolaknya dengan 403.
  bool get _canGpsAction =>
      !SubscriptionGate.isReadOnly &&
      (!_policy.wajibGps || (_locationOn && _locationChecked && _locationInRange));

  /// Ketuk pada tombol absen yang nonaktif: saat mode baca saja, jelaskan
  /// alasannya (bukan diam saja).
  VoidCallback? _tapOrExplain(bool active, VoidCallback action) {
    if (active) return action;
    if (SubscriptionGate.isReadOnly) return () => showReadOnlyActionNotice(context);
    return null;
  }

  /// true = aksi tulis diblok (mode baca saja), pemberitahuan sudah tampil.
  bool _blockedByReadOnly() {
    if (!SubscriptionGate.isReadOnly) return false;
    showReadOnlyActionNotice(context);
    return true;
  }

  /// Lokasi kerja staff dari database (nama + alamat), bukan teks hardcode.
  String get _officeName => AppSession.staff?.lokasiNama ?? 'Lokasi Kerja';
  String get _officeAddress => AppSession.staff?.lokasiAlamat ?? '-';

  Timer? _clockTimer, _workTimer;

  @override
  void initState() {
    super.initState();
    _clockTimer = Timer.periodic(const Duration(seconds: 1),
        (_) => setState(() => _now = WorkClock.now()));
    // Timer hanya memicu repaint; angkanya dihitung provider dari data DB.
    _workTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_status != AttendanceProviderStatus.notCheckedIn &&
          _status != AttendanceProviderStatus.checkedOut) {
        setState(() {});
      }
    });
    _att.addListener(_onAttChanged);
    SubscriptionGate.readOnly.addListener(_onAttChanged);
    Future.delayed(const Duration(milliseconds: 800), _checkLocation);
    LocationService.serviceTurnedOn.addListener(_onLocationTurnedOn);
  }

  void _onAttChanged() => setState(() {});

  late final FakeLocationRecheck _fakeRecheck =
      FakeLocationRecheck(() => _checkLocation(diam: true));

  /// Device location just went from off to on (system dialog, quick
  /// settings): the GPS card would otherwise keep showing "GPS tidak aktif".
  void _onLocationTurnedOn() {
    if (mounted && !_checkingLoc) _checkLocation();
  }

  /// Tarik-untuk-refresh: profil (lokasi kerja, rekening), absensi hari ini,
  /// lalu cek ulang lokasi. Best-effort: gagal memuat tidak menampilkan error.
  Future<void> _refresh() async {
    try {
      await ProfileService.loadAndCache();
    } catch (_) {}
    try {
      await _att.refreshToday();
    } catch (_) {}
    if (!mounted) return;
    setState(() {});
    await _checkLocation();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _workTimer?.cancel();
    _att.removeListener(_onAttChanged);
    SubscriptionGate.readOnly.removeListener(_onAttChanged);
    LocationService.serviceTurnedOn.removeListener(_onLocationTurnedOn);
    _fakeRecheck.dispose();
    super.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────
  /// Format rupiah sederhana (tanpa paket intl currency) — dipakai kartu
  /// uang makan yang angkanya datang dari `Attendance.uangMakan`.
  static String _rupiah(int value) {
    final s = value.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write('.');
      buf.write(s[i]);
    }
    return 'Rp$buf';
  }

  String _fmtDur(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:'
      '${(d.inMinutes % 60).toString().padLeft(2, '0')}:'
      '${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  // ── Countdown jam kerja ────────────────────────────────────────
  //
  // Kartu "Aktivitas Saat Ini" dulu memperlihatkan jam kerja yang MENAIK
  // sejak check-in. Angka itu tidak menjawab pertanyaan yang sebenarnya
  // dipunyai staff sepanjang hari ("berapa lama lagi sampai pulang?"), dan
  // untuk yang datang lebih awal ia bahkan menyesatkan: check-in 07:55 pada
  // shift 08:00 langsung menampilkan waktu kerja yang belum dikerjakan.
  //
  // Sekarang: hitung MUNDUR ke jam pulang (patokan awalnya jam masuk, bukan
  // jam check-in — lihat AttendanceRules.remainingWorkTime), lalu begitu jam
  // pulang terlewati berganti jadi timer lembur yang menaik dari 00:00:00.

  /// Sisa waktu sampai jam pulang; null bila jam shift belum diketahui.
  Duration? get _remainingWork => AttendanceRules.remainingWorkTime;

  /// Lama lembur berjalan; null bila jam shift belum diketahui.
  Duration? get _overtimeElapsed => AttendanceRules.overtimeElapsed;

  bool get _isOvertimeNow => AttendanceRules.isOvertimeRunning;

  /// Sudah lewat batas maksimal lembur (jam pulang + maks lembur) DAN masih
  /// belum check-out — inilah kondisi yang memicu peringatan
  /// "saatnya check-out dan istirahat".
  bool get _isPastOvertimeLimit =>
      AttendanceRules.isPastOvertimeLimit &&
      _status != AttendanceProviderStatus.notCheckedIn &&
      _status != AttendanceProviderStatus.checkedOut;

  /// Format countdown "MM:SS" (positif) atau "+MM:SS" (overtime, `s` negatif)
  /// — sama persis dengan konvensi `BreakScreen._fmtTime`/`_remainingLabel`,
  /// supaya tampilan tetap konsisten di seluruh app.
  String _fmtBreakCountdown(int s) {
    final abs = s.abs();
    final mm = (abs ~/ 60).toString().padLeft(2, '0');
    final ss = (abs % 60).toString().padLeft(2, '0');
    return s < 0 ? '+$mm:$ss' : '$mm:$ss';
  }

  String _fmtHM(DateTime dt) {
    final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
    return '$h:${dt.minute.toString().padLeft(2, '0')}';
  }

  String _fmtHM24(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  bool get _isCheckedIn =>
      _status == AttendanceProviderStatus.checkedIn ||
      _status == AttendanceProviderStatus.onBreak ||
      _status == AttendanceProviderStatus.breakEnded ||
      _status == AttendanceProviderStatus.checkedOut;

  // ── Greeting ──────────────────────────────────────────────────
  String get _greetingMsg {
    final h = _now.hour;
    if (_status == AttendanceProviderStatus.checkedOut)
      return 'Kerja hari ini selesai. Sampai besok! 🌙';
    if (_status == AttendanceProviderStatus.checkedIn ||
        _status == AttendanceProviderStatus.breakEnded)
      return 'Anda sudah absen masuk. Semangat terus! 💪';
    if (_status == AttendanceProviderStatus.onBreak)
      return 'Selamat beristirahat! Kembali segar ya ☕';
    final shiftStart = DateTime(_now.year, _now.month, _now.day,
        user.currentShift.startTime.hour, user.currentShift.startTime.minute);
    if (_now.isAfter(shiftStart.add(const Duration(minutes: 15))))
      return 'Anda sudah terlambat! Segera absen masuk sekarang 🏃';
    if (h < 9) return 'Selamat pagi! Sudah siap memulai hari? 🌅';
    if (h < 12) return 'Selamat pagi! Waktunya absen masuk sekarang ⏰';
    if (h < 15) return 'Selamat siang! Jangan lupa absen masuk ya 🌤️';
    return 'Selamat sore! Segera absen masuk sebelum terlambat 🕐';
  }

  // ── Location check ─────────────────────────────────────────────
  //
  // Fase 8 — dulu baris ini berbunyi:
  //     _locationInRange = Random().nextBool(); // Simulasi random lokasi
  // yang secara harfiah MENGUNDI apakah staff dianggap berada di kantor.
  // Sekarang koordinat asli dibaca dari GPS HP, lalu dibandingkan dengan
  // titik & radius Lokasi staff dari database.
  //
  // Perlu ditegaskan: hasil di sini hanya untuk TAMPILAN (mengaktifkan
  // tombol & memberi tahu staff kalau ia di luar area). Keputusan yang
  // mengikat dibuat SERVER saat check-in/check-out — app yang memutuskan
  // sendiri selalu bisa dilewati dengan memanggil API secara langsung.
  //
  // [diam]: pembacaan ulang otomatis saat lokasi palsu; tanpa indikator muat.
  Future<void> _checkLocation({bool diam = false}) async {
    if (!mounted) return;
    await _bacaLokasi(diam);
    if (mounted) _fakeRecheck.update(_fakeLocation);
  }

  Future<void> _bacaLokasi(bool diam) async {
    if (!diam) setState(() => _checkingLoc = true);

    _policy = await AttendanceService.policy();
    if (!mounted) return;
    final result = await LocationService.current(
        blockMocked: _policy.blocksMockedGps,
        timeLimit: LocationService.timeLimitFor(wajibGps: _policy.wajibGps));
    if (!mounted) return;

    // GPS asli bisa butuh waktu setelah lokasi palsu dimatikan: jangan ganti
    // kartunya dengan "gagal membaca GPS", biarkan dicoba lagi otomatis.
    if (diam &&
        (result.failure == GpsFailure.timeout ||
            result.failure == GpsFailure.unknown)) {
      return;
    }

    if (!result.ok) {
      setState(() {
        _checkingLoc = false;
        _locationChecked = true;
        // GPS-nya menyala bila yang gagal hanya karena lokasi palsu.
        _locationOn = result.failure == GpsFailure.mockLocation;
        // Lokasi palsu ditolak di LocationService.current(); kartu
        // peringatan "fake location" tetap tampil lewat flag ini.
        _fakeLocation = result.failure == GpsFailure.mockLocation;
        _locationInRange = false;
        _lastPosition = null;
        _locationMessage = result.failure!.message;
      });
      return;
    }

    final pos = result.position!;
    final lat = AppSession.staff?.lokasiLatitude;
    final lng = AppSession.staff?.lokasiLongitude;
    final radius = AppSession.staff?.lokasiRadius ?? 100;

    // Staff tanpa lokasi kerja (mis. staff lapangan yang belum ditempatkan):
    // tidak ada geofence untuk dilanggar — server pun melewati pengecekannya.
    if (lat == null || lng == null) {
      setState(() {
        _checkingLoc = false;
        _locationChecked = true;
        _locationOn = true;
        _fakeLocation = pos.isMocked && _policy.blocksMockedGps;
        _locationInRange = !_fakeLocation;
        _lastPosition = pos;
        _locationMessage = 'Lokasi kerja belum ditetapkan admin.';
      });
      return;
    }

    final distance = LocationService.distanceMeters(
      lat1: pos.latitude,
      lon1: pos.longitude,
      lat2: lat,
      lon2: lng,
    ).round();
    // Kebijakan cekRadius=false: radius tidak ditegakkan (server yang
    // memutuskan) -> jangan alarm/blokir di sini.
    final inRange = !_policy.radiusEnforced ||
        distance <= radius + pos.accuracy.round().clamp(0, 50);
    final outsideMsg = distance > radius + pos.accuracy.round().clamp(0, 50);

    setState(() {
      _checkingLoc = false;
      _locationChecked = true;
      _locationOn = true;
      _fakeLocation = pos.isMocked && _policy.blocksMockedGps;
      _lastPosition = pos;
      _locationInRange = inRange && !_fakeLocation;
      _locationMessage = !_policy.radiusEnforced
          ? 'Jarak ~$distance m dari titik $_officeName (radius tidak diperiksa).'
          : !outsideMsg
              ? 'Berada di area $_officeName (~$distance m dari titik kantor).'
              : 'Anda $distance m dari $_officeName, di luar radius $radius m.';
    });
  }

  // ── Camera navigation ─────────────────────────────────────────
  // ── Detail kehadiran state ─────────────────────────────────────
  // Diisi begitu absen berhasil, dibaca oleh `_buildKehadiranDetailCard()`.
  // Path foto di sini adalah file LOKAL hasil kamera, dipakai semata untuk
  // pratinjau selama sesi ini; salinan permanennya ada di server (Google
  // Drive) lewat AttendanceService.
  String? _checkInPhotoPath;
  String? _checkInLocation;
  DateTime? _checkInDisplayTime;
  String? _checkOutPhotoPath;
  String? _checkOutLocation;
  DateTime? _checkOutDisplayTime;

  // ── Nilai efektif kartu detail kehadiran ─────────────────────────────
  //
  // State di atas hanya terisi pada sesi tempat absennya dilakukan. Begitu HP
  // terkunci dan staff masuk lagi lewat passcode, layar ini dibangun dari nol
  // sehingga semuanya null — dan kartu detail kehadiran ikut hilang padahal
  // absensinya jelas ada. Karena itu setiap nilai jatuh ke record hari ini
  // dari server (`AttendanceProvider.today`, sumber kebenaran yang sama yang
  // dipakai menentukan status check-in/check-out).
  DateTime? get _effCheckInTime => _checkInDisplayTime ?? _att.checkInTime;
  DateTime? get _effCheckOutTime => _checkOutDisplayTime ?? _att.checkOutTime;
  String? get _effCheckInLocation =>
      _checkInLocation ?? _att.today?.locationLabel;
  String? get _effCheckOutLocation =>
      _checkOutLocation ?? _att.today?.locationLabel;
  String get _effCheckInPhotoUrl => _att.today?.fotoMasuk ?? '';
  String get _effCheckOutPhotoUrl => _att.today?.fotoKeluar ?? '';

  AttendanceEntryHooks get _entryHooks => AttendanceEntryHooks.live(_att);

  Future<void> _openCameraForCheckIn() async {
    if (_blockedByReadOnly()) return;
    // Gerbang yang SAMA dengan FAB MainScreen (widgets/attendance_entry_flow.dart):
    // absensi menggantung, konfirmasi hari libur, kamera, GPS segar (+ tolak
    // lokasi palsu).
    final entry = await runAttendanceEntry(
      context: context,
      actionType: CameraActionType.checkIn,
      hooks: _entryHooks,
      onMessage: (msg, {bool error = false}) =>
          error ? showErrorSnackbar(context, msg) : _showSnackbar(msg),
    );
    if (!mounted || entry == null) return;
    final pos = entry.position;

    AttendanceSubmitResult r;
    try {
      r = await _att.checkInRemote(
        fotoPath: entry.fotoPath,
        latitude: pos?.latitude,
        longitude: pos?.longitude,
        accuracy: pos?.accuracy,
        lokasiPalsu: entry.lokasiPalsu,
        liveness: entry.liveness,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      // Termasuk penolakan geofence dari server (HTTP 403) — pesannya sudah
      // menyebutkan jarak & radius, jadi ditampilkan apa adanya.
      showErrorSnackbar(context, e.message);
      return;
    }
    if (!mounted) return;
    setState(() {
      // Selfie lokal sudah dihapus setelah dikirim; kartu memakai URL server.
      _checkInPhotoPath = null;
      _checkInLocation = _att.today?.locationLabel ?? _officeAddress;
      _checkInDisplayTime = _att.checkInTime ?? DateTime.now();
    });
    _showSnackbar(r == AttendanceSubmitResult.queued
        ? 'Absen masuk tersimpan (offline). Akan terkirim saat ada sinyal.'
        : 'Absen masuk berhasil! Selamat bekerja 💪');
    _checkLocation();
  }

  Future<void> _openCameraForCheckOut() async {
    if (_blockedByReadOnly()) return;
    // Check-out juga wajib membawa koordinat (geofence server, lib/geo.ts)
    // dan lewat gerbang "Belum Jam Pulang!" yang sama dengan FAB.
    final entry = await runAttendanceEntry(
      context: context,
      actionType: CameraActionType.checkOut,
      hooks: _entryHooks,
      onMessage: (msg, {bool error = false}) =>
          error ? showErrorSnackbar(context, msg) : _showSnackbar(msg),
    );
    if (!mounted || entry == null) return;
    final pos = entry.position;

    try {
      await _att.checkOutRemote(
        fotoPath: entry.fotoPath,
        latitude: pos?.latitude,
        longitude: pos?.longitude,
        accuracy: pos?.accuracy,
        lokasiPalsu: entry.lokasiPalsu,
        liveness: entry.liveness,
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      showErrorSnackbar(context, e.message);
      return;
    }
    if (!mounted) return;
    setState(() {
      _checkOutPhotoPath = null;
      _checkOutLocation = _att.today?.locationLabel ?? _officeAddress;
      _checkOutDisplayTime = _att.checkOutTime ?? DateTime.now();
      _showMascot = true;
      _mascotMsg = 'Kerja hari ini selesai!\nGood job! 🎉';
    });
  }

  // ── Break ──────────────────────────────────────────────────────
  // Fase 8: istirahat tercatat di DB lewat endpoint break-in/break-out.
  // Sebelumnya hanya state di memori app: hilang begitu app ditutup, tidak
  // pernah sampai ke database, dan durasinya tidak masuk laporan mana pun.
  Future<void> _startBreak() async {
    if (_blockedByReadOnly()) return;
    if (!_canStartBreak) {
      _showBreakNotAllowedSnackbar();
      return;
    }
    try {
      final r = await _att.startBreakRemote();
      if (!mounted) return;
      _showSnackbar(r == AttendanceSubmitResult.queued
          ? 'Mulai istirahat tersimpan (offline). Akan terkirim saat ada sinyal.'
          : 'Istirahat dimulai, jangan lupa kembali!');
    } on ApiException catch (e) {
      if (!mounted) return;
      showErrorSnackbar(context, e.message);
    }
  }

  Future<void> _returnFromBreak() async {
    if (_blockedByReadOnly()) return;
    try {
      await _att.endBreakRemote();
      if (!mounted) return;
      setState(() {
        _showMascot = true;
        _mascotMsg = 'Selamat bekerja kembali! 💪\nTotal istirahat: '
            '${_att.breakMinutes} menit';
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      showErrorSnackbar(context, e.message);
    }
  }

  // ── Snackbars ──────────────────────────────────────────────────
  void _showSnackbar(String msg, {Color? color}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg,
          style: GoogleFonts.inter(
              fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
      backgroundColor: color ?? AppColors.brandNavy,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      duration: const Duration(seconds: 3),
    ));
  }

  void _showBreakNotAllowedSnackbar() {
    if (_blockedByReadOnly()) return;
    _showSnackbar(
      _status == AttendanceProviderStatus.notCheckedIn
          ? '⏰ Anda belum absen masuk hari ini.'
          : '✅ Anda sudah absen pulang hari ini.',
      color: AppColors.warning,
    );
  }

  void _showCheckoutBlockedSnackbar() {
    _showSnackbar('🕐 Anda belum absen masuk hari ini.',
        color: AppColors.slate700);
  }

  // ── SOS Call ──────────────────────────────────────────────────
  /// Nomor admin kantor dari profil (sama dengan kartu di tab Akun). Kosong
  /// = belum diatur admin: tombol hubungi dinonaktifkan, bukan nomor palsu.
  String get _adminPhone => (AppSession.staff?.kontakAdminPhone ?? '').trim();

  Future<void> _callAdminWhatsApp(String phone) async {
    final ok = await launchUrl(AdminContact.waUri(phone),
        mode: LaunchMode.externalApplication);
    if (ok) return;
    await Clipboard.setData(ClipboardData(text: phone));
    if (!mounted) return;
    _showSnackbar('Tidak bisa membuka WhatsApp, nomor ($phone) disalin.');
  }

  void _showSosDialog() {
    final phone = _adminPhone;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppColors.brandLimeDark.withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.sos_rounded,
                  color: AppColors.brandLimeDark, size: 20),
            ),
            const SizedBox(width: 10),
            Text('Hubungi Admin/HR',
                style: GoogleFonts.inter(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: AppColors.slate900)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                phone.isEmpty
                    ? 'Nomor admin kantor belum diatur. Hubungi admin lewat jalur lain atau minta admin mengisi kontaknya di pengaturan kantor.'
                    : 'Anda akan menghubungi admin/HRD langsung untuk situasi darurat atau mendesak.',
                key: const Key('sos-info'),
                style: GoogleFonts.inter(
                    fontSize: 13, color: AppColors.slate600, height: 1.4)),
            if (phone.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.slate50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.slate200),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: AppColors.brandNavy.withOpacity(0.08),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.person_rounded,
                          color: AppColors.brandNavy, size: 20),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Admin Kantor',
                              style: GoogleFonts.inter(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.slate900)),
                          Text(phone,
                              style: GoogleFonts.inter(
                                  fontSize: 11, color: AppColors.slate700)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(phone.isEmpty ? 'Tutup' : 'Batal',
                style: GoogleFonts.inter(color: AppColors.slate700)),
          ),
          if (phone.isNotEmpty)
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF25D366),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              icon: const Icon(Icons.call_rounded, size: 16),
              label: Text('Hubungi WhatsApp',
                  style: GoogleFonts.inter(fontWeight: FontWeight.w700)),
              onPressed: () {
                Navigator.pop(context);
                _callAdminWhatsApp(phone);
              },
            ),
        ],
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final bool isCheckedOut = _status == AttendanceProviderStatus.checkedOut;
    return Stack(
      children: [
        Scaffold(
          backgroundColor: AppColors.slate50,
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _showSosDialog,
            backgroundColor: AppColors.brandLimeDark,
            foregroundColor: Colors.white,
            icon: const Icon(Icons.phone, size: 22),
            label: Text('SOS',
                style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5)),
            elevation: 4,
          ),
          body: SafeArea(
            child: Column(
              children: [
                _buildAppBar(),
                Expanded(
                  child: RefreshIndicator(
                    color: AppColors.brandNavy,
                    onRefresh: _refresh,
                    child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildHeaderInfo(),
                        const SizedBox(height: 8),
                        // Langganan office read_only: absensi & pengajuan mati.
                        // Training/pilot Fase 4b: akun uji coba bersama.
                        const PilotBanner(),
                        OfflineStatusBanner(attendance: _att),
                        ReadOnlyBanner(onRefresh: _refresh),
                        // Kerja di hari libur dengan lembur yang sudah disetujui:
                        // jelaskan bahwa seluruh jam dihitung lembur.
                        if (AppCalendar.instance.hariIni.kerjaHariLibur) ...[
                          _buildHolidayWorkBanner(),
                          const SizedBox(height: 8),
                        ],
                        // Pengingat isi rekening gaji (meeting klien 2026-09-20):
                        // hilang sendiri begitu ketiga isiannya terisi.
                        if (AppSession.staff != null &&
                            !AppSession.staff!.rekeningLengkap) ...[
                          _buildRekeningBanner(),
                          const SizedBox(height: 8),
                        ],
                        // Penanda MODE TESTING — hilang sendiri begitu
                        // TestingConfig.enabled dikembalikan ke false.
                        if (TestingConfig.enabled) ...[
                          _buildTestingBanner(),
                          const SizedBox(height: 8),
                        ],
                        _buildLocationStatus(),
                        const SizedBox(height: 8),
                        if (_status == AttendanceProviderStatus.checkedIn ||
                            _status == AttendanceProviderStatus.onBreak ||
                            _status == AttendanceProviderStatus.breakEnded) ...[
                          _buildCurrentActivityCard(),
                          const SizedBox(height: 8),
                        ],
                        _buildAttendanceSection(),
                        // Tidak lagi bergantung pada state sesi ini — kartu
                        // tampil selama server bilang hari ini sudah ada
                        // absensinya, termasuk setelah login ulang passcode.
                        if (_status !=
                            AttendanceProviderStatus.notCheckedIn) ...[
                          const SizedBox(height: 14),
                          _buildKehadiranDetailCard(),
                        ],
                        // Timeline hanya tampil jika belum checkout
                        if (_isWorkDay && !isCheckedOut) ...[
                          const SizedBox(height: 14),
                          _buildTimeline(),
                        ],
                        // const SizedBox(height: 14),
                        // _buildAttendanceHistoryPreview(),
                      ],
                    ),
                  ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_showMascot)
          Positioned.fill(
            child: MascotOverlay(
              wave: true,
              message: _mascotMsg,
              onDismiss: () => setState(() => _showMascot = false),
            ),
          ),
      ],
    );
  }

  // ── Kartu Detail Kehadiran ────────────────────────────
  //
  // Sebelum check-out: berjudul "DETAIL CHECK-IN", satu entri.
  // Setelah check-out: berubah jadi "DETAIL KEHADIRAN" dan entri check-out
  // ikut tampil di bawahnya — jam, lokasi, dan foto absen pulang sebelumnya
  // tidak pernah muncul di kartu ini sama sekali.
  Widget _buildKehadiranDetailCard() {
    final inTime = _effCheckInTime;
    if (inTime == null) return const SizedBox.shrink();

    final outTime = _effCheckOutTime;
    final sudahCheckOut = outTime != null;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.brandLime.withOpacity(0.5)),
        boxShadow: [
          BoxShadow(
            color: AppColors.brandLime.withOpacity(0.15),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: AppColors.brandLime.withOpacity(0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.check_circle_rounded,
                    color: AppColors.brandLimeDark, size: 16),
              ),
              const SizedBox(width: 8),
              Text(sudahCheckOut ? 'DETAIL KEHADIRAN' : 'DETAIL ABSEN MASUK',
                  style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: AppColors.brandLimeDark,
                      letterSpacing: 1.0)),
            ],
          ),
          const SizedBox(height: 12),
          _buildKehadiranEntry(
            label: 'ABSEN MASUK',
            accent: AppColors.brandLimeDark,
            accentBg: AppColors.brandLime.withOpacity(0.18),
            photoPath: _checkInPhotoPath,
            photoUrl: _effCheckInPhotoUrl,
            time: inTime,
            location: _effCheckInLocation,
          ),
          if (sudahCheckOut) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: AppColors.slate200.withOpacity(0.8)),
            const SizedBox(height: 12),
            _buildKehadiranEntry(
              label: 'ABSEN PULANG',
              accent: AppColors.warning,
              accentBg: AppColors.warning.withOpacity(0.15),
              photoPath: _checkOutPhotoPath,
              photoUrl: _effCheckOutPhotoUrl,
              time: outTime,
              location: _effCheckOutLocation,
            ),
          ],
        ],
      ),
    );
  }

  /// Satu entri absen (foto + jam + lokasi) di dalam kartu detail kehadiran.
  Widget _buildKehadiranEntry({
    required String label,
    required Color accent,
    required Color accentBg,
    required String? photoPath,
    required String photoUrl,
    required DateTime time,
    required String? location,
  }) {
    final timeStr =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    final dateStr = DateFormat('EEEE, d MMMM yyyy', 'id_ID').format(time);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── FOTO PREVIEW (rasio dikunci 3/4 = potret kamera HP) ──
        Container(
          width: 72,
          decoration: BoxDecoration(
            color: AppColors.slate100,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.slate200),
          ),
          child: AspectRatio(
            aspectRatio: 3 / 4,
            child: UploadedFileImage(localPath: photoPath, remoteUrl: photoUrl),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Waktu
              Row(
                children: [
                  const Icon(Icons.access_time_rounded,
                      size: 13, color: AppColors.slate400),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text('$timeStr · $dateStr',
                        style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.slate700)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Lokasi
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.location_on_rounded,
                      size: 13, color: AppColors.slate400),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_officeName,
                            style: GoogleFonts.inter(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.slate800)),
                        Text(location ?? _officeAddress,
                            style: GoogleFonts.inter(
                                fontSize: 10, color: AppColors.slate700),
                            overflow: TextOverflow.ellipsis),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Badge menyebut jenis absennya, karena setelah check-out kartu
              // ini memuat dua entri sekaligus.
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: accentBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text('✓  $label TERVERIFIKASI',
                    style: GoogleFonts.inter(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: accent,
                        letterSpacing: 0.5)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── AppBar ─────────────────────────────────────────────────────
  Widget _buildAppBar() {
    return Container(
      color: AppColors.brandNavy,
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(
        children: [
          Image.asset(
            AppAssets.logoIcon,
            height: 28,
            // color: Colors.white,
          ),
          const SizedBox(width: 8),
          Text('Hadir-In',
              style: GoogleFonts.inter(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppColors.white)),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.history_outlined,
                color: AppColors.white, size: 22),
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const AllAttendanceHistoryScreen())),
          ),
          Stack(
            children: [
              IconButton(
                icon: const Icon(Icons.notifications_outlined,
                    color: AppColors.white, size: 22),
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => NotificationScreen(
                              // Sprint 3 Fase 6 (2026-09-07): deep-link.
                              onNavigate: (target) {
                                final tabIndex = target.staffTabIndex;
                                if (tabIndex != null) {
                                  widget.onNavigateToTab?.call(tabIndex);
                                }
                              },
                            ))),
              ),
              // Titik merah HANYA bila ada notifikasi belum dibaca.
              Positioned(
                right: 8,
                top: 8,
                child: ValueListenableBuilder<int>(
                  valueListenable: NotificationCenter.unreadCount,
                  builder: (_, unread, __) => unread <= 0
                      ? const SizedBox.shrink()
                      : Container(
                          key: const Key('home-bell-dot'),
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                              color: AppColors.danger, shape: BoxShape.circle),
                        ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Header Info ───────────────────────────────────────────────
  Widget _buildHolidayWorkBanner() {
    final hariIni = AppCalendar.instance.hariIni;
    final window = (hariIni.lemburJamMulai != null && hariIni.lemburJamSelesai != null)
        ? ' Rencana ${hariIni.lemburJamMulai} - ${hariIni.lemburJamSelesai}.'
        : '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF93C5FD)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.event_available_rounded,
              size: 22, color: Color(0xFF1D4ED8)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    'Lembur hari libur${hariIni.namaLibur != null ? ' - ${hariIni.namaLibur}' : ''}',
                    style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFF1E3A8A))),
                const SizedBox(height: 2),
                Text(
                    'Lembur Anda sudah disetujui.$window Seluruh jam kerja hari '
                    'ini dihitung lembur, mulai absen masuk sampai absen pulang.',
                    style: GoogleFonts.inter(
                        fontSize: 11.5,
                        height: 1.35,
                        color: const Color(0xFF1E3A8A))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRekeningBanner() {
    return Material(
      color: const Color(0xFFFFF7ED),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          final saved = await Navigator.push<bool>(
            context,
            MaterialPageRoute(builder: (_) => const RekeningScreen()),
          );
          if (saved == true && mounted) setState(() {});
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFFDBA74)),
          ),
          child: Row(
            children: [
              const Icon(Icons.account_balance_wallet_outlined,
                  size: 22, color: Color(0xFFC2410C)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Rekening gaji belum diisi',
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: const Color(0xFF9A3412))),
                    const SizedBox(height: 2),
                    Text(
                        'Isi sekarang agar gaji Anda bisa ditransfer tepat waktu.',
                        style: GoogleFonts.inter(
                            fontSize: 11.5,
                            height: 1.35,
                            color: const Color(0xFF9A3412))),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded,
                  color: Color(0xFFC2410C)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderInfo() {
    final isLateAndNotCheckedIn =
        _status == AttendanceProviderStatus.notCheckedIn &&
            _now.isAfter(DateTime(
                _now.year,
                _now.month,
                _now.day,
                user.currentShift.startTime.hour,
                user.currentShift.startTime.minute + 15));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('SELAMAT DATANG KEMBALI',
            style: GoogleFonts.inter(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.brandNavy,
                letterSpacing: 1.2)),
        const SizedBox(height: 2),
        Text(user.name,
            style: GoogleFonts.inter(
                fontSize: 26,
                fontWeight: FontWeight.w800,
                color: AppColors.slate900)),
        Text(user.position.name, style: AppText.body2),
        const SizedBox(height: 10),
        if (_isWorkDay)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _status == AttendanceProviderStatus.checkedOut
                  ? AppColors.brandNavy.withOpacity(0.06)
                  : (isLateAndNotCheckedIn
                      ? AppColors.danger.withOpacity(0.07)
                      : AppColors.brandLime.withOpacity(0.12)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Text(
                  _status == AttendanceProviderStatus.checkedOut
                      ? '🌙'
                      : (isLateAndNotCheckedIn ? '🚨' : '👋'),
                  style: const TextStyle(fontSize: 18),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(_greetingMsg,
                      style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.slate800)),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // ── Banner MODE TESTING ───────────────────────────────────────
  //
  // Sengaja mencolok: selama banner ini terlihat, angka absensi yang tercatat
  // BUKAN data sungguhan (lokasi dan/atau jam di-hardcode). Matikan lewat
  // `TestingConfig.enabled = false` di lib/config/testing_config.dart.
  Widget _buildTestingBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.warning.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.warning.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.science_rounded, color: AppColors.warning, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(TestingConfig.bannerLabel,
                    style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: AppColors.warning)),
                Text(
                  'Absen masuk ${TestingConfig.checkInTime} · '
                  'Absen pulang ${TestingConfig.checkOutTime} · '
                  'Koordinat titik kantor',
                  style: GoogleFonts.inter(
                      fontSize: 10, color: AppColors.slate700),
                ),
                const SizedBox(height: 2),
                // Hasil yang seharusnya tercatat setelah skenario dijalankan
                // penuh — supaya penguji tidak perlu menghitung sendiri, dan
                // langsung sadar kalau data yang tersimpan ternyata berbeda.
                Text(
                  TestingConfig.scenarioExpectation,
                  style: GoogleFonts.inter(
                      fontSize: 10,
                      fontStyle: FontStyle.italic,
                      color: AppColors.slate600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Location Status ───────────────────────────────────────────
  Widget _buildLocationStatus() {
    if (_checkingLoc) {
      return SectionCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: AppColors.brandNavy),
            ),
            const SizedBox(width: 12),
            Text('Memeriksa lokasi...', style: AppText.body2),
          ],
        ),
      );
    }
    if (!_locationChecked) {
      return SectionCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            const Icon(Icons.gps_not_fixed_rounded,
                color: AppColors.slate400, size: 20),
            const SizedBox(width: 12),
            Expanded(
                child: Text('Lokasi belum diperiksa', style: AppText.body2)),
            TextButton(onPressed: _checkLocation, child: const Text('Periksa')),
          ],
        ),
      );
    }
    if (!_locationOn && !_policy.wajibGps) {
      return SectionCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            const Icon(Icons.gps_off_rounded,
                color: AppColors.slate400, size: 20),
            const SizedBox(width: 12),
            Expanded(
                child: Text(
                    'GPS tidak wajib untuk absensi Anda, tetapi tidak terbaca.',
                    style: AppText.body2)),
            TextButton(onPressed: _checkLocation, child: const Text('Coba')),
          ],
        ),
      );
    }
    if (!_locationOn) {
      return SectionCard(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            const Icon(Icons.gps_off_rounded,
                color: AppColors.danger, size: 20),
            const SizedBox(width: 12),
            Expanded(
                child: Text('GPS tidak aktif. Aktifkan GPS untuk absen masuk.',
                    style: AppText.body2)),
            TextButton(
                onPressed: _checkLocation, child: const Text('Aktifkan')),
          ],
        ),
      );
    }
    if (_fakeLocation) {
      return SectionCard(
        color: AppColors.danger.withOpacity(0.06),
        borderColor: AppColors.danger.withOpacity(0.3),
        padding: const EdgeInsets.all(14),
        child: const Row(
          children: [
            Icon(Icons.gps_off_rounded, color: AppColors.danger, size: 20),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Lokasi palsu terdeteksi!',
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppColors.danger,
                          fontSize: 13)),
                  Text('Matikan aplikasi lokasi palsu untuk melanjutkan.',
                      style:
                          TextStyle(fontSize: 12, color: AppColors.slate600)),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return SectionCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.brandNavy.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.location_on_rounded,
                color: AppColors.brandNavy, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_officeName,
                    style: AppText.label.copyWith(color: AppColors.slate900)),
                Text(_officeAddress, style: AppText.body2),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                          color: (_locationInRange || !_policy.radiusEnforced)
                              ? AppColors.brandLimeDark
                              : AppColors.danger,
                          shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 5),
                    Text(
                        !_policy.radiusEnforced
                            ? 'LOKASI TERBACA'
                            : _locationInRange
                                ? 'TERVERIFIKASI · DALAM AREA'
                                : 'DI LUAR JANGKAUAN AREA',
                        style: GoogleFonts.inter(
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            color: (_locationInRange || !_policy.radiusEnforced)
                                ? AppColors.brandLimeDark
                                : AppColors.danger,
                            letterSpacing: 0.5)),
                  ],
                ),
                // Jarak nyata ke titik kantor (dari GPS + master Lokasi),
                // supaya staff tahu seberapa jauh ia harus mendekat.
                if (_locationMessage.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(_locationMessage, style: AppText.caption),
                ],
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded,
                color: AppColors.slate400, size: 18),
            onPressed: () {
              setState(() => _locationChecked = false);
              _checkLocation();
            },
          ),
        ],
      ),
    );
  }

  // ── Current Activity Card ─────────────────────────────────────
  Widget _buildCurrentActivityCard() {
    final isBreak = _status == AttendanceProviderStatus.onBreak;
    final isBreakEnded = _status == AttendanceProviderStatus.breakEnded;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: isBreak
            ? AppColors.warning.withOpacity(0.08)
            : AppColors.brandNavy.withOpacity(0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isBreak
              ? AppColors.warning.withOpacity(0.3)
              : AppColors.brandNavy.withOpacity(0.12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(isBreak ? '☕' : (isBreakEnded ? '💪' : '⏱️'),
                  style: const TextStyle(fontSize: 18)),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  isBreak
                      ? 'ISTIRAHAT AKTIF'
                      : (isBreakEnded
                          ? 'SELESAI ISTIRAHAT'
                          : 'AKTIVITAS SAAT INI'),
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isBreak ? AppColors.warning : AppColors.brandNavy,
                      letterSpacing: 1.0),
                ),
              ),
              const SizedBox(width: 8),
              if (!isBreakEnded)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: isBreak
                        ? AppColors.warning.withOpacity(0.15)
                        : AppColors.brandLime.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text('BERJALAN',
                      style: GoogleFonts.inter(
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          color: isBreak
                              ? AppColors.warning
                              : AppColors.brandLimeDark)),
                ),
            ],
          ),
          const SizedBox(height: 12),
          // Dua kolom ini dibungkus Flexible: angka durasi 28px monospace di
          // kiri plus label "Sedang Istirahat" di kanan sudah mepet pada layar
          // sempit, dan tinggal meluber begitu skala teks sistem dinaikkan.
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_activityTimerLabel, style: AppText.caption),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(_activityTimerValue,
                          style: GoogleFonts.jetBrainsMono(
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                              color: _isOvertimeNow
                                  ? AppColors.danger
                                  : AppColors.slate900)),
                    ),
                    const SizedBox(height: 2),
                    Text(_activityTimerCaption,
                        style: AppText.caption
                            .copyWith(color: AppColors.slate400),
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              if (isBreak || isBreakEnded) ...[
                const SizedBox(width: 12),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('Status Istirahat',
                          style: AppText.caption,
                          overflow: TextOverflow.ellipsis),
                      Text(isBreak ? 'Sedang Istirahat' : 'Selesai',
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppColors.warning)),
                    ],
                  ),
                ),
              ],
            ],
          ),
          // Batas maksimal lembur terlewat — bukan lagi "sedang lembur",
          // tapi kondisi yang harus dihentikan. Angka batasnya milik server
          // (Jabatan.maxExtraHour / 4 jam PP 35-2021), bukan konstanta layar.
          if (_isPastOvertimeLimit) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.danger.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.danger.withOpacity(0.35)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.report_rounded,
                      color: AppColors.danger, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Batas maksimal lembur sudah lewat, ini saatnya '
                      'absen pulang dan istirahat.',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.danger,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Judul angka besar di kartu aktivitas.
  String get _activityTimerLabel {
    if (_status == AttendanceProviderStatus.checkedOut) {
      return 'Total Waktu Kerja';
    }
    if (_remainingWork == null) return 'Waktu Kerja';
    return _isOvertimeNow ? 'Lembur Berjalan' : 'Sisa Waktu Kerja';
  }

  /// Angka besar di kartu aktivitas: countdown ke jam pulang, atau timer
  /// lembur yang menaik setelah jam pulang terlewati.
  String get _activityTimerValue {
    if (_status == AttendanceProviderStatus.checkedOut) {
      return _fmtDur(_workDur);
    }
    // Jam shift belum termuat (kalender gagal dimuat) — jangan mengarang
    // countdown ke jam yang tidak diketahui, tampilkan durasi kerja apa
    // adanya seperti sebelumnya.
    final remaining = _remainingWork;
    if (remaining == null) return _fmtDur(_workDur);

    final over = _overtimeElapsed;
    if (_isOvertimeNow && over != null) return '+${_fmtDur(over)}';
    return _fmtDur(remaining);
  }

  /// Keterangan kecil di bawah angka — menjelaskan angka itu menuju/ sejak
  /// jam berapa, supaya countdown tidak tampil sebagai angka tanpa acuan.
  String get _activityTimerCaption {
    if (_status == AttendanceProviderStatus.checkedOut) {
      return 'Sudah absen pulang';
    }
    if (_remainingWork == null) return 'Jam shift belum termuat';
    if (_isPastOvertimeLimit) {
      return 'Lewat batas maks. lembur ${AttendanceRules.maxLemburJam} jam';
    }
    if (_isOvertimeNow) {
      return 'Sejak jam pulang ${AttendanceRules.jamPulangLabel}';
    }
    final now = WorkClock.now();
    final masuk = AttendanceRules.jamMasukTarget;
    if (masuk != null && now.isBefore(masuk)) {
      return 'Jam kerja mulai ${AttendanceRules.jamMasukLabel}';
    }
    return 'Menuju jam pulang ${AttendanceRules.jamPulangLabel}';
  }

  // ── Attendance Section ────────────────────────────────────────
  Widget _buildAttendanceSection() {
    // Pengingat check-out dibandingkan dengan jam pulang SHIFT staff dari
    // database (AttendanceRules dihidrasi dari kalender kerja), bukan lagi
    // konstanta `normalCheckoutHour = 24` yang tidak pernah tercapai.
    final showCheckoutReminder =
        _status != AttendanceProviderStatus.checkedOut &&
            _status != AttendanceProviderStatus.notCheckedIn &&
            AttendanceRules.isAfterNormalCheckout;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (WorkClock.jamHpSalah()) const PhoneClockWarning(),
        if (showCheckoutReminder)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.danger.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.danger.withOpacity(0.3)),
            ),
            child: Row(
              children: [
                const Icon(Icons.warning_rounded,
                    color: AppColors.danger, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Waktunya absen pulang! Jangan lupa absen sebelum meninggalkan kantor.',
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.danger,
                    ),
                  ),
                ),
              ],
            ),
          ),
        _buildAttendanceContent(),
      ],
    );
  }

  /// Kartu pengganti CTA check-in selama staff belum mulai bekerja (hari ini
  /// sebelum `joinDate`).
  Widget _buildBelumMulaiBekerjaCard() {
    final mulai = AppCalendar.instance.hariIni.mulaiBekerja ??
        AppCalendar.instance.joinDate;
    final tanggal = mulai == null ? 'nanti' : WorkCalendar.formatTanggal(mulai);
    return SectionCard(
      color: AppColors.brandNavy.withOpacity(0.06),
      borderColor: AppColors.brandNavy.withOpacity(0.2),
      child: Column(
        children: [
          const Icon(Icons.event_rounded, color: AppColors.brandNavy, size: 36),
          const SizedBox(height: 8),
          Text('Belum Mulai Bekerja',
              style: AppText.headline3.copyWith(color: AppColors.brandNavy),
              textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(
              'Anda mulai bekerja $tanggal. Absensi dibuka mulai tanggal itu.',
              style: AppText.body2,
              textAlign: TextAlign.center),
        ],
      ),
    );
  }

  Widget _buildAttendanceContent() {
    final canGpsAction = _canGpsAction;

    switch (_status) {
      // ── Belum check-in ────────────────────────────────────────
      case AttendanceProviderStatus.notCheckedIn:
        if (AppCalendar.instance.hariIni.belumMulaiBekerja) {
          return _buildBelumMulaiBekerjaCard();
        }
        if (!_isWorkDay) {
          final nama = _holidayName;
          return SectionCard(
            color: AppColors.warning.withOpacity(0.07),
            borderColor: AppColors.warning.withOpacity(0.3),
            child: Column(
              children: [
                const Icon(Icons.beach_access_rounded,
                    color: AppColors.warning, size: 36),
                const SizedBox(height: 8),
                Text(nama == null || nama.isEmpty ? 'Hari Libur' : nama,
                    style:
                        AppText.headline3.copyWith(color: AppColors.warning),
                    textAlign: TextAlign.center),
                const SizedBox(height: 4),
                Text(
                    _holidayReason ??
                        'Hari ini hari libur — absensi tidak tersedia.',
                    style: AppText.body2,
                    textAlign: TextAlign.center),
              ],
            ),
          );
        }
        // Setelah jam 12: check-in tidak diizinkan, tampilkan pesan
        if (_canCheckout) {
          return _buildCheckinBlockedAfterNoon();
        }
        return _buildCheckinCard(canGpsAction);

      // ── Sudah check-in ────────────────────────────────────────
      case AttendanceProviderStatus.checkedIn:
        final checkoutActive = _canCheckout && canGpsAction;
        // final checkoutActive = true;
        final breakActive = _canStartBreak && !SubscriptionGate.isReadOnly;

        // Sprint 3 Fase 6 (2026-09-07): countdown ke jam pulang shift, lalu
        // otomatis berganti jadi hitung-naik (lembur berjalan) begitu
        // lewat -- `_workTimer` (initState) sudah nge-tick tiap detik buat
        // status ini, tinggal dibaca di sini. Overnight-wrap-aware lewat
        // `AttendanceRules._pulangTarget`, sama pola `elapsed = target -
        // now; wrap kalau negatif` yang backend pakai buat shift malam.
        // `remainingWorkTime`, bukan `timeUntilCheckout`: keduanya
        // menghitung mundur ke jam pulang yang sama, tapi yang dipakai di
        // sini dijepit ke jam masuk shift — jadi angkanya identik dengan
        // countdown besar di kartu Aktivitas Saat Ini. Memakai dua getter
        // berbeda membuat kedua angka di layar yang sama berselisih bagi
        // staff yang check-in lebih awal (07:55 pada shift 08:00–17:00:
        // 09:05 di sini vs 09:00 di kartu).
        final overtimeElapsed = AttendanceRules.overtimeElapsedSinceCheckout;
        final isOvertimeRunning = overtimeElapsed != null;
        final remaining = AttendanceRules.remainingWorkTime;
        final workTimerLabel = isOvertimeRunning
            ? 'Lembur berjalan: +${_fmtDur(overtimeElapsed)}'
            : (remaining != null ? 'Sisa jam kerja: ${_fmtDur(remaining)}' : null);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Check-Out button
            GestureDetector(
              onTap: _tapOrExplain(checkoutActive, _openCameraForCheckOut),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 20),
                decoration: BoxDecoration(
                  color:
                      checkoutActive ? AppColors.brandNavy : AppColors.slate200,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  children: [
                    Icon(Icons.camera_alt_outlined,
                        color:
                            checkoutActive ? Colors.white : AppColors.slate400,
                        size: 28),
                    const SizedBox(height: 8),
                    Text('Absen pulang',
                        style: GoogleFonts.inter(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: checkoutActive
                                ? Colors.white
                                : AppColors.slate700)),
                    const SizedBox(height: 4),
                    Text(
                      'Jam pulang shift: ${AttendanceRules.jamPulangLabel}',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: checkoutActive
                            ? Colors.white.withOpacity(0.75)
                            : AppColors.slate400,
                      ),
                    ),
                    if (workTimerLabel != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        workTimerLabel,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: isOvertimeRunning
                              ? AppColors.danger
                              : (checkoutActive
                                  ? Colors.white
                                  : AppColors.slate600),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Istirahat / Break button
            _buildBreakButton(breakActive),
          ],
        );

      // ── Sedang istirahat ──────────────────────────────────────
      case AttendanceProviderStatus.onBreak:
        // Countdown ke jam istirahat selesai TETAP shift (bukan durasi
        // hitung-mundur dari saat break dimulai) — null bila Shift tidak
        // punya jam istirahat terkonfigurasi, di kasus itu kartu tetap
        // hitung-naik seperti sebelumnya, tanpa countdown.
        final breakSecondsLeft = AttendanceRules.secondsUntilBreakEnd;
        final hasBreakTarget = breakSecondsLeft != null;
        final isBreakOvertime = hasBreakTarget && breakSecondsLeft < 0;
        return SectionCard(
          color: isBreakOvertime
              ? AppColors.danger.withOpacity(0.06)
              : AppColors.warning.withOpacity(0.06),
          borderColor: isBreakOvertime
              ? AppColors.danger.withOpacity(0.3)
              : AppColors.warning.withOpacity(0.3),
          child: Column(
            children: [
              Row(
                children: [
                  Text(isBreakOvertime ? '⏰' : '☕',
                      style: const TextStyle(fontSize: 28)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Sedang Istirahat',
                            style:
                                AppText.label.copyWith(color: AppColors.slate900),
                            overflow: TextOverflow.ellipsis),
                        // Fase 8: yang ditampilkan DURASI, bukan jam istirahat —
                        // di database memang hanya durasi yang disimpan.
                        Text('Sudah istirahat: ${_fmtDur(_breakDur)}',
                            style: AppText.body2),
                        if (hasBreakTarget) ...[
                          const SizedBox(height: 4),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (isBreakOvertime) ...[
                                const Icon(Icons.warning_rounded,
                                    color: AppColors.danger, size: 14),
                                const SizedBox(width: 4),
                              ],
                              // WAJIB Expanded: kalimatnya panjang ("Sisa: 12:34
                              // (sampai 13:00)" / "01:20 lewat jam istirahat
                              // selesai") sementara ruang yang tersisa sudah
                              // dipotong emoji di kiri. Tanpa pembatas lebar, Row ini
                              // meluber dan kartunya tampil bergaris kuning-hitam.
                              Expanded(
                                child: Text(
                                  isBreakOvertime
                                      ? '${_fmtBreakCountdown(breakSecondsLeft)} lewat jam istirahat selesai'
                                      : 'Sisa: ${_fmtBreakCountdown(breakSecondsLeft)} (sampai ${AttendanceRules.jamIstirahatSelesaiLabel})',
                                  style: GoogleFonts.jetBrainsMono(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: isBreakOvertime
                                        ? AppColors.danger
                                        : AppColors.brandNavy,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        // Skenario "lupa break-out": istirahat masih terbuka
                        // padahal jam pulang sudah lewat. Aturan penutupannya
                        // disebutkan di muka supaya jam pulang yang nanti
                        // tercatat pukul shift tidak terasa seperti kesalahan
                        // sistem.
                        if (AttendanceRules.isAfterNormalCheckout) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Jam pulang ${AttendanceRules.jamPulangLabel} sudah '
                            'lewat. Tekan selesai istirahat lalu absen pulang — kalau lupa, '
                            'istirahat dan absen pulang otomatis dicatat pukul '
                            '${AttendanceRules.jamPulangLabel} tanpa lembur.',
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.danger,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Tombol di baris sendiri: berdampingan dengan teks, keduanya
              // terpotong di layar HP biasa.
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                      padding: EdgeInsets.zero,
                      backgroundColor: isBreakOvertime
                          ? AppColors.danger
                          : AppColors.warning),
                  onPressed: _returnFromBreak,
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text('Selesai istirahat',
                      style: GoogleFonts.inter(
                          fontSize: 13, fontWeight: FontWeight.w700)),
                ),
              ),
            ],
          ),
        );

      // ── Istirahat selesai ─────────────────────────────────────
      case AttendanceProviderStatus.breakEnded:
        final checkoutActive = _canCheckout && canGpsAction;
        return Column(
          children: [
            GradientButton(
              label: '▶  Kembali Bekerja',
              color: AppColors.brandLimeDark,
              height: 52,
              onTap: _returnFromBreak,
            ),
            const SizedBox(height: 12),
            GestureDetector(
              onTap: _tapOrExplain(checkoutActive, _openCameraForCheckOut),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 14),
                decoration: BoxDecoration(
                  color: checkoutActive
                      ? const Color(0xFFB01E1E)
                      : AppColors.slate200,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Center(
                  child: Text('Absen pulang sekarang',
                      style: GoogleFonts.inter(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: checkoutActive
                              ? Colors.white
                              : AppColors.slate700)),
                ),
              ),
            ),
          ],
        );

      // ── Sudah check-out ───────────────────────────────────────
      case AttendanceProviderStatus.checkedOut:
        return SectionCard(
          color: AppColors.brandNavy.withOpacity(0.04),
          borderColor: AppColors.brandNavy.withOpacity(0.15),
          child: Row(
            children: [
              const Text('🌙', style: TextStyle(fontSize: 30)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Sudah absen pulang', style: AppText.label),
                    Text('Kerja hari ini selesai. Sampai besok!',
                        style: AppText.body2),
                  ],
                ),
              ),
            ],
          ),
        );
    }
  }

  // ── Tombol Break In ───────────────────────────────────────────
  //
  // Fase 8: tidak ada lagi jendela jam. Tombolnya aktif selama staff sudah
  // check-in & belum check-out; yang tercatat hanya durasinya.
  Widget _buildBreakButton(bool breakActive) {
    final hint = breakActive
        ? 'Tekan untuk mulai istirahat'
        : (SubscriptionGate.isReadOnly
            ? 'Mode baca saja — langganan perusahaan berakhir'
            : 'Anda belum absen masuk / sudah absen pulang');

    return Tooltip(
      message: !breakActive ? hint : '',
      child: GestureDetector(
        onTap: breakActive ? _startBreak : () => _showBreakNotAllowedSnackbar(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            color: breakActive ? AppColors.brandLimeDark : AppColors.slate50,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: breakActive ? AppColors.slate200 : AppColors.slate100,
            ),
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.free_breakfast_rounded,
                    color: breakActive ? AppColors.slate50 : AppColors.slate700,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Istirahat',
                    style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: breakActive
                            ? AppColors.slate50
                            : AppColors.slate700),
                  ),
                  if (!breakActive) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.lock_rounded,
                        size: 12, color: AppColors.slate50),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                hint,
                style: GoogleFonts.inter(
                    fontSize: 10,
                    color:
                        breakActive ? AppColors.slate50 : AppColors.slate400),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Check-in Blocked (setelah jam 12) ─────────────────────────
  Widget _buildCheckinBlockedAfterNoon() {
    final canGpsAction = _canGpsAction;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.slate200,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.slate300),
      ),
      child: Column(
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: const BoxDecoration(
              color: Color(0xFFE8E8E8),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.block_rounded,
                color: AppColors.slate400, size: 20),
          ),
          const SizedBox(height: 6),
          Text('Absen masuk tidak tersedia',
              style: GoogleFonts.inter(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppColors.slate700)),
          const SizedBox(height: 6),
          Text(
            'Sudah lewat pukul 12:00 siang',
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
                fontSize: 13, color: AppColors.slate700, height: 1.5),
          ),
          const SizedBox(height: 12),
          GestureDetector(
            onTap: _tapOrExplain(canGpsAction, _openCameraForCheckOut),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 13),
              decoration: BoxDecoration(
                color: canGpsAction ? AppColors.brandNavy : AppColors.slate300,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Icon(Icons.logout_rounded,
                  //     color: canGpsAction
                  //         ? Colors.white
                  //         : AppColors.slate700,
                  //     size: 18),
                  // const SizedBox(width: 8),
                  Text(
                    'Absen pulang',
                    style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color:
                            canGpsAction ? Colors.white : AppColors.slate700),
                  ),
                ],
              ),
            ),
          ),
          // const SizedBox(height: 6),
          // ── Arahkan ke checkout jika belum checkin tapi sudah lewat jam 12 ──
          // Tunjukkan info bahwa seharusnya mereka melakukan checkout
          // Container(
          //   width: double.infinity,
          //   padding: const EdgeInsets.all(14),
          //   decoration: BoxDecoration(
          //     color: AppColors.brandNavy.withOpacity(0.07),
          //     borderRadius: BorderRadius.circular(14),
          //     border: Border.all(color: AppColors.brandNavy.withOpacity(0.2)),
          //   ),
          //   child: Column(
          //     children: [
          //       Row(
          //         mainAxisAlignment: MainAxisAlignment.center,
          //         children: [
          //           const Icon(Icons.info_outline_rounded,
          //               size: 16, color: AppColors.brandNavy),
          //           const SizedBox(width: 6),
          //           Text(
          //             'Sudah ada di kantor?',
          //             style: GoogleFonts.inter(
          //                 fontSize: 13, fontWeight: FontWeight.w700,
          //                 color: AppColors.brandNavy),
          //           ),
          //         ],
          //       ),
          //       const SizedBox(height: 6),
          //       Text(
          //         'Jika kamu sudah hadir sebelumnya, langsung lakukan check-out untuk merekam kepulangan.',
          //         textAlign: TextAlign.center,
          //         style: GoogleFonts.inter(
          //             fontSize: 11, color: AppColors.slate600, height: 1.4),
          //       ),

          //     ],
          //   ),
          // ),
          // const SizedBox(height: 12),
          // Container(
          //   padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          //   decoration: BoxDecoration(
          //     color: AppColors.textSecondary.withOpacity(0.12),
          //     borderRadius: BorderRadius.circular(20),
          //     border: Border.all(color: AppColors.textSecondary.withOpacity(0.3)),
          //   ),
          //   child: Text(
          //     'Hubungi HRD jika ada kendala',
          //     style: GoogleFonts.inter(
          //         fontSize: 12, fontWeight: FontWeight.w600,
          //         color: AppColors.textSecondary),
          //   ),
          // ),
        ],
      ),
    );
  }

  // ── Check-in Card ─────────────────────────────────────────────
  Widget _buildCheckinCard(bool canAction) {
    return GestureDetector(
      onTap: _tapOrExplain(canAction, _openCameraForCheckIn),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 18),
        decoration: BoxDecoration(
          color: canAction ? AppColors.brandNavy : AppColors.slate300,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: canAction ? AppColors.brandLime : AppColors.slate200,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.camera_alt_outlined,
                  color:
                      canAction ? AppColors.brandNavyDark : AppColors.slate700,
                  size: 40),
            ),
            const SizedBox(height: 14),
            Text('Absen masuk',
                style: GoogleFonts.inter(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: Colors.white)),
            // const SizedBox(height: 4),
            // Text(
            //   canAction
            //       ? 'Sudah di sini? Tap untuk check-in 👇'
            //       : 'Aktifkan GPS untuk mulai check-in',
            //   style: GoogleFonts.inter(
            //       fontSize: 13, color: Colors.white.withOpacity(0.75)),
            // ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '${user.currentShift.name} · '
                '${user.currentShift.startTimeStr} – ${user.currentShift.endTimeStr}',
                style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withOpacity(0.9)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Today's Timeline (2×2 Grid) ──────────────────────────────
  Widget _buildTimeline() {
    final hasBreak = _att.breakMinutes > 0 || _att.isOnBreak;
    final isOnBreak = _status == AttendanceProviderStatus.onBreak;

    // Sudah check-in hari ini? Dipakai untuk status kartu "Jam Kerja".
    final isWorking = _att.checkInTime != null;

    // Jam kerja tampilan: _workDur dihitung dari MOMEN check-in (bukan jam
    // masuk yang tercatat) dan sudah dikurangi istirahat, jadi mulai dari
    // 0j 0m tepat saat check-in lalu naik dari situ.
    final workHours = _workDur.inHours;
    final workMins = _workDur.inMinutes % 60;
    final workLabel = _att.checkInTime == null
        ? '--'
        : '${workHours}j ${workMins}m';

    // Durasi istirahat
    final breakLabel =
        hasBreak ? (isOnBreak ? _fmtDur(_breakDur) : '${_breakDur.inMinutes}m') : '--';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Timeline Hari Ini',
            style: AppText.headline3.copyWith(color: AppColors.slate900)),
        const SizedBox(height: 10),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          childAspectRatio: 1.35,
          children: [
            // ── Check-In ──────────────────────────────────
            _TimelineGridCard(
              icon: Icons.login_rounded,
              iconColor:
                  _isCheckedIn ? AppColors.brandLimeDark : AppColors.slate400,
              iconBg: _isCheckedIn
                  ? AppColors.brandLime.withOpacity(0.18)
                  : AppColors.slate100,
              label: 'Absen masuk',
              value: (_isCheckedIn && _att.checkInTime != null)
                  ? _fmtHM24(_att.checkInTime!)
                  : '--:--',
              sub: _isCheckedIn ? 'Kehadiran tercatat' : 'Belum absen masuk',
              badge: _isCheckedIn ? 'HADIR' : 'MENUNGGU',
              badgeColor:
                  _isCheckedIn ? AppColors.brandLimeDark : AppColors.slate400,
              badgeBg: _isCheckedIn
                  ? AppColors.brandLime.withOpacity(0.15)
                  : AppColors.slate100,
            ),
            // ── Check-Out ─────────────────────────────────
            // _TimelineGridCard(
            //   icon: Icons.logout_rounded,
            //   iconColor: _status == AttendanceProviderStatus.checkedOut
            //       ? AppColors.brandNavy : AppColors.slate400,
            //   iconBg: _status == AttendanceProviderStatus.checkedOut
            //       ? AppColors.brandNavy.withOpacity(0.1) : AppColors.slate100,
            //   label: 'Check-Out',
            //   value: _att.checkOutTime != null
            //       ? _fmtHM24(_att.checkOutTime!) : '--:--',
            //   sub: _status == AttendanceProviderStatus.checkedOut
            //       ? 'Selesai hari ini' : 'Terjadwal: ${user.currentShift.endTimeStr}',
            //   badge: _status == AttendanceProviderStatus.checkedOut
            //       ? 'SELESAI' : 'TERJADWAL',
            //   badgeColor: _status == AttendanceProviderStatus.checkedOut
            //       ? AppColors.brandNavy : AppColors.slate400,
            //   badgeBg: _status == AttendanceProviderStatus.checkedOut
            //       ? AppColors.brandNavy.withOpacity(0.1) : AppColors.slate100,
            // ),
            // ── Istirahat ─────────────────────────────────
            // _TimelineGridCard(
            //   icon: Icons.free_breakfast_rounded,
            //   iconColor: isOnBreak
            //       ? AppColors.warning
            //       : (breakDone ? AppColors.brandLimeDark : AppColors.slate400),
            //   iconBg: isOnBreak
            //       ? AppColors.warning.withOpacity(0.15)
            //       : (breakDone
            //           ? AppColors.brandLime.withOpacity(0.15)
            //           : AppColors.slate100),
            //   label: 'Istirahat',
            //   value: _att.breakStartTime != null
            //       ? _fmtHM24(_att.breakStartTime!)
            //       : '--:--',
            //   sub: isOnBreak
            //       ? 'Sedang istirahat'
            //       : (breakDone
            //           ? 'Durasi: $breakLabel'
            //           : AttendanceRules.breakWindowLabel),
            //   badge: isOnBreak
            //       ? 'BERJALAN'
            //       : (breakDone
            //           ? 'SELESAI'
            //           : 'JAM ${AttendanceRules.breakWindowLabel.split(' ').first}'),
            //   badgeColor: isOnBreak
            //       ? AppColors.warning
            //       : (breakDone ? AppColors.brandLimeDark : AppColors.slate400),
            //   badgeBg: isOnBreak
            //       ? AppColors.warning.withOpacity(0.12)
            //       : (breakDone
            //           ? AppColors.brandLime.withOpacity(0.12)
            //           : AppColors.slate100),
            // ),
            // ── Istirahat ─────────────────────────────────
            //
            // Fase 8: kartu ini dulu dikomentari seluruhnya karena satu-
            // satunya data yang bisa ditampilkan adalah "jam istirahat"
            // dari state lokal yang tak pernah terisi. Sekarang yang
            // ditampilkan DURASI dari `Attendance.breakDurasi` — sesuai
            // keputusan bahwa di database memang hanya durasi yang ada.
            _TimelineGridCard(
              icon: Icons.free_breakfast_rounded,
              iconColor: isOnBreak
                  ? AppColors.warning
                  : (hasBreak ? AppColors.brandLimeDark : AppColors.slate400),
              iconBg: isOnBreak
                  ? AppColors.warning.withOpacity(0.15)
                  : (hasBreak
                      ? AppColors.brandLime.withOpacity(0.15)
                      : AppColors.slate100),
              label: 'Istirahat',
              value: breakLabel,
              sub: isOnBreak
                  ? 'Sedang istirahat'
                  : (hasBreak ? 'Total hari ini' : 'Belum istirahat'),
              badge: isOnBreak ? 'BERJALAN' : (hasBreak ? 'SELESAI' : '-'),
              badgeColor: isOnBreak
                  ? AppColors.warning
                  : (hasBreak ? AppColors.brandLimeDark : AppColors.slate400),
              badgeBg: isOnBreak
                  ? AppColors.warning.withOpacity(0.12)
                  : (hasBreak
                      ? AppColors.brandLime.withOpacity(0.12)
                      : AppColors.slate100),
            ),
            // ── Jam Kerja ─────────────────────────────────
            //
            // Status kartu ini bergantung pada SUDAH CHECK-IN atau belum,
            // bukan pada `_workDur > 0`. Sejak timer dihitung dari detik 0,
            // menit pertama setelah check-in bernilai 0 menit — dengan syarat
            // lama kartunya akan tetap berbunyi "Belum mulai bekerja" padahal
            // staff sudah masuk.
            _TimelineGridCard(
              icon: Icons.timer_rounded,
              iconColor: isWorking
                  ? AppColors.brandCyanDark
                  : AppColors.slate400,
              iconBg: isWorking
                  ? AppColors.brandCyan.withOpacity(0.15)
                  : AppColors.slate100,
              label: 'Jam Kerja',
              value: workLabel,
              sub: isWorking ? 'Waktu kerja aktif' : 'Belum mulai bekerja',
              badge: isWorking ? 'BERJALAN' : '-',
              badgeColor:
                  isWorking ? AppColors.brandCyanDark : AppColors.slate400,
              badgeBg: isWorking
                  ? AppColors.brandCyan.withOpacity(0.12)
                  : AppColors.slate100,
            ),
            // ── Uang Makan ────────────────────────────────
            //
            // Fase 8: diisi server saat check-out (Attendance.uangMakan) bila
            // check-in tepat waktu DAN pulang tidak lebih awal.
            _TimelineGridCard(
              icon: Icons.restaurant_rounded,
              iconColor: _att.uangMakan > 0
                  ? AppColors.brandLimeDark
                  : AppColors.slate400,
              iconBg: _att.uangMakan > 0
                  ? AppColors.brandLime.withOpacity(0.15)
                  : AppColors.slate100,
              label: 'Uang Makan',
              value: _att.uangMakan > 0 ? _rupiah(_att.uangMakan) : '--',
              sub: _att.uangMakan > 0
                  ? 'Didapat hari ini'
                  : (_status == AttendanceProviderStatus.checkedOut
                      ? 'Tidak memenuhi syarat'
                      : 'Dihitung saat absen pulang'),
              badge: _att.uangMakan > 0 ? 'DIDAPAT' : '-',
              badgeColor: _att.uangMakan > 0
                  ? AppColors.brandLimeDark
                  : AppColors.slate400,
              badgeBg: _att.uangMakan > 0
                  ? AppColors.brandLime.withOpacity(0.12)
                  : AppColors.slate100,
            ),
          ],
        ),
      ],
    );
  }
}

/// Kartu kecil di grid "Timeline Hari Ini" (Check-In, Istirahat, Jam Kerja,
/// Uang Makan).
class _TimelineGridCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String label;
  final String value;
  final String sub;
  final String badge;
  final Color badgeColor;
  final Color badgeBg;

  const _TimelineGridCard({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.label,
    required this.value,
    required this.sub,
    required this.badge,
    required this.badgeColor,
    required this.badgeBg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.slate100),
        boxShadow: [
          BoxShadow(
            color: AppColors.slate200.withOpacity(0.4),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration:
                    BoxDecoration(color: iconBg, shape: BoxShape.circle),
                child: Icon(icon, color: iconColor, size: 15),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(badge,
                    style: GoogleFonts.inter(
                        fontSize: 7,
                        fontWeight: FontWeight.w800,
                        color: badgeColor,
                        letterSpacing: 0.3)),
              ),
            ],
          ),
          const Spacer(),
          Text(value,
              style: GoogleFonts.inter(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.slate900,
                  height: 1.1)),
          const SizedBox(height: 2),
          Text(label,
              style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.slate700)),
          Text(sub,
              style: GoogleFonts.inter(fontSize: 9, color: AppColors.slate400),
              overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

// ── History Time Column ───────────────────────────────────────────
class _HistoryTimeCol extends StatelessWidget {
  final String label, value;
  final bool highlight;
  const _HistoryTimeCol({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: GoogleFonts.inter(
                fontSize: 9,
                fontWeight: FontWeight.w600,
                color: AppColors.slate400,
                letterSpacing: 0.3)),
        Text(value,
            style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: highlight ? AppColors.brandNavy : AppColors.slate800)),
      ],
    );
  }
}

// ── Full Attendance History Screen ────────────────────────────────
class AttendanceHistoryFullScreen extends StatefulWidget {
  const AttendanceHistoryFullScreen({super.key});
  @override
  State<AttendanceHistoryFullScreen> createState() =>
      _AttendanceHistoryFullScreenState();
}

class _AttendanceHistoryFullScreenState
    extends State<AttendanceHistoryFullScreen> {
  final _user = SampleData.currentUser;

  // Batas 3 bulan terakhir
  late final DateTime _cutoff;
  List<_HistoryDay> _days = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _cutoff = DateTime(now.year, now.month - 2, 1); // 3 bulan terakhir
    _load();
  }

  /// Fase 8: riwayat kehadiran dibaca dari DATABASE.
  ///
  /// Sebelumnya layar ini mencocokkan tiap tanggal dengan
  /// `SampleData.recentAttendance` — daftar absensi karangan — sehingga
  /// "Riwayat Kehadiran" 3 bulan yang dilihat staff tidak ada hubungannya
  /// dengan absensinya yang sebenarnya.
  ///
  /// Hari non-kerja juga tidak lagi ditebak dari akhir pekan saja: hari
  /// kerja mengikuti `Shift.hariKerja` dan tanggal merah mengikuti master
  /// `hari_libur` (keduanya dari [AppCalendar]).
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final now = DateTime.now();
      // Ambil per bulan agar mencakup seluruh rentang 3 bulan.
      final months = <String>{
        for (var i = 0; i < 3; i++)
          '${DateTime(now.year, now.month - i).year.toString().padLeft(4, '0')}-'
              '${DateTime(now.year, now.month - i).month.toString().padLeft(2, '0')}',
      };

      final records = <AttendanceRecord>[];
      for (final month in months) {
        records.addAll(await AttendanceService.history(month: month, limit: 100));
      }

      if (!mounted) return;
      setState(() {
        _days = _buildDayList(now, records);
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  List<_HistoryDay> _buildDayList(DateTime now, List<AttendanceRecord> records) {
    final byDate = <String, AttendanceRecord>{
      for (final r in records) WorkCalendar.dateKey(r.date): r,
    };
    final calendar = AppCalendar.instance;

    final List<_HistoryDay> result = [];
    DateTime cursor = DateTime(now.year, now.month, now.day);
    while (!cursor.isBefore(_cutoff)) {
      final rec = byDate[WorkCalendar.dateKey(cursor)];
      // "isWeekend" di sini berarti "bukan hari kerja" — termasuk tanggal
      // merah. Tetap tampilkan record bila ternyata staff memang absen di
      // hari itu (mis. lembur di hari libur).
      final bukanHariKerja = !calendar.isSelectable(cursor);
      result.add(_HistoryDay(
        date: cursor,
        isWeekend: bukanHariKerja && rec == null,
        bukanHariKerja: bukanHariKerja,
        record: rec,
      ));
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return result;
  }

  String _fmtHM24(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    // Group by month for section headers
    final Map<String, List<_HistoryDay>> grouped = {};
    for (final day in _days) {
      final key = DateFormat('MMMM yyyy', 'id_ID').format(day.date);
      grouped.putIfAbsent(key, () => []).add(day);
    }

    return Scaffold(
      backgroundColor: AppColors.slate50,
      appBar: AppBar(
        backgroundColor: AppColors.brandNavy,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        elevation: 0,
        title: Text('Riwayat Kehadiran',
            style: GoogleFonts.inter(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: Colors.white)),
        // bottom: PreferredSize(
        //   preferredSize: const Size.fromHeight(36),
        //   child: Container(
        //     color: AppColors.brandNavy,
        //     padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        //     child: Row(
        //       children: [
        //         const Icon(Icons.history_rounded,
        //             size: 13, color: Colors.white54),
        //         const SizedBox(width: 5),
        //         Text(
        //           '3 bulan terakhir · ${DateFormat('d MMM', 'id_ID').format(_cutoff)} – sekarang',
        //           style: GoogleFonts.inter(
        //               fontSize: 11, color: Colors.white60),
        //         ),
        //       ],
        //     ),
        //   ),
        // ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? PullToRefresh(
                onRefresh: _load,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.cloud_off_rounded,
                            size: 44, color: AppColors.slate400),
                        const SizedBox(height: 10),
                        Text(_error!,
                            textAlign: TextAlign.center,
                            style: AppText.body2),
                        const SizedBox(height: 14),
                        ElevatedButton(
                            onPressed: _load, child: const Text('Coba Lagi')),
                      ],
                    ),
                  ),
                ),
              )
              : RefreshIndicator(
                color: AppColors.brandNavy,
                onRefresh: _load,
                child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: grouped.entries.map((entry) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Month header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: Text(
                  entry.key.toUpperCase(),
                  style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: AppColors.brandNavy,
                      letterSpacing: 1.2),
                ),
              ),
              ...entry.value.map((day) => _buildDayTile(day)),
            ],
          );
        }).toList(),
      ),
              ),
    );
  }

  Widget _buildDayTile(_HistoryDay day) {
    final rec = day.record;

    // Absensi yang benar-benar ada SELALU menang atas label "LIBUR": kalau
    // staff tercatat masuk di hari Sabtu/tanggal merah, yang ingin dilihat
    // adalah jam masuk & pulangnya, bukan baris kosong "Tidak ada aktivitas".
    final hasAttendance =
        rec != null && (rec.checkIn != null || rec.checkOut != null);
    final isWeekend = day.isWeekend && !hasAttendance;
    final isHoliday =
        rec?.status == AttendanceStatus.holiday && !hasAttendance;
    final isLibur = isWeekend || isHoliday;
    final absent = !isLibur && rec == null;
    // Absensi di hari yang memang bukan hari kerja — ditandai agar tidak
    // terbaca seolah hari kerja biasa.
    final liburTapiMasuk = day.bukanHariKerja && hasAttendance;
    final isLate = !isLibur &&
        !absent &&
        rec!.checkIn != null &&
        rec.checkIn!.hour > _user.currentShift.startTime.hour;

    // Status
    final String statusLabel;
    final Color statusColor, statusBg;
    if (isWeekend) {
      statusLabel = 'LIBUR';
      statusColor = AppColors.brandNavy;
      statusBg = AppColors.brandNavy.withOpacity(0.08);
    } else if (isHoliday) {
      statusLabel = 'LIBUR';
      statusColor = AppColors.brandNavy;
      statusBg = AppColors.brandNavy.withOpacity(0.08);
    } else if (absent) {
      statusLabel = 'ABSEN';
      statusColor = AppColors.danger;
      statusBg = AppColors.danger.withOpacity(0.08);
    } else if (isLate) {
      statusLabel = 'TERLAMBAT';
      statusColor = AppColors.warning;
      statusBg = AppColors.warning.withOpacity(0.08);
    } else {
      statusLabel = 'TEPAT WAKTU';
      statusColor = AppColors.brandLimeDark;
      statusBg = AppColors.brandLime.withOpacity(0.15);
    }

    final dayName = DateFormat('EEE', 'id_ID').format(day.date).toUpperCase();
    final dayNum = DateFormat('d', 'id_ID').format(day.date);
    final monthStr = DateFormat('MMM', 'id_ID').format(day.date);

    final checkInStr = rec?.checkIn != null ? _fmtHM24(rec!.checkIn!) : '--:--';
    final checkOutStr =
        rec?.checkOut != null ? _fmtHM24(rec!.checkOut!) : '--:--';
    String totalWork = '--:--';
    if (rec?.checkIn != null && rec?.checkOut != null) {
      final dur = rec!.checkOut!.difference(rec.checkIn!);
      totalWork =
          '${dur.inHours.toString().padLeft(2, '0')}:${(dur.inMinutes % 60).toString().padLeft(2, '0')}';
    }

    final dateBoxColor = isLibur
        ? AppColors.brandNavy.withOpacity(0.08)
        : (absent ? AppColors.danger.withOpacity(0.08) : AppColors.brandNavy);
    final dateTextColor = isLibur
        ? AppColors.brandNavy
        : (absent ? AppColors.danger : Colors.white);
    final dateSubColor = isLibur
        ? AppColors.brandNavy.withOpacity(0.5)
        : (absent
            ? AppColors.danger.withOpacity(0.5)
            : Colors.white.withOpacity(0.55));

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.slate100),
        boxShadow: [
          BoxShadow(
            color: AppColors.slate200.withOpacity(0.5),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            // Date box
            Container(
              width: 48,
              height: 52,
              decoration: BoxDecoration(
                color: dateBoxColor,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(dayName,
                      style: GoogleFonts.inter(
                          fontSize: 8,
                          fontWeight: FontWeight.w700,
                          color: dateSubColor.withOpacity(0.8),
                          letterSpacing: 0.5)),
                  Text(dayNum,
                      style: GoogleFonts.inter(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: dateTextColor,
                          height: 1.0)),
                  Text(monthStr,
                      style:
                          GoogleFonts.inter(fontSize: 8, color: dateSubColor)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            // Info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isLibur) ...[
                    Text(
                      isWeekend
                          ? (day.date.weekday == DateTime.saturday
                              ? 'Sabtu'
                              : 'Minggu')
                          : 'Hari Libur',
                      style: GoogleFonts.inter(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.brandNavy),
                    ),
                  ] else if (absent) ...[
                    Text('Tidak Hadir',
                        style: GoogleFonts.inter(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.danger)),
                  ] else ...[
                    Row(
                      children: [
                        _HistoryTimeCol(label: 'Absen masuk', value: checkInStr),
                        const SizedBox(width: 14),
                        _HistoryTimeCol(label: 'Absen pulang', value: checkOutStr),
                        const SizedBox(width: 14),
                        _HistoryTimeCol(
                            label: 'Total Jam',
                            value: totalWork,
                            highlight: true),
                      ],
                    ),
                    if (liburTapiMasuk) ...[
                      const SizedBox(height: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.warning.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'Absen di hari libur',
                          style: GoogleFonts.inter(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: AppColors.warning),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      const Icon(Icons.location_on_rounded,
                          size: 11, color: AppColors.slate400),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          isLibur
                              ? 'Tidak ada aktivitas'
                              : (absent
                                  ? '-'
                                  : 'Kantor Pusat Hadir-In, Jakarta'),
                          style: GoogleFonts.inter(
                              fontSize: 10, color: AppColors.slate400),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // Status badge
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: statusBg,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(statusLabel,
                  style: GoogleFonts.inter(
                      fontSize: 8,
                      fontWeight: FontWeight.w800,
                      color: statusColor,
                      letterSpacing: 0.3)),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryDay {
  final DateTime date;

  /// Tampilkan baris ini sebagai hari libur kosong. False begitu hari itu
  /// ternyata punya absensi — lihat [bukanHariKerja] untuk fakta kalendernya.
  final bool isWeekend;

  /// Hari ini memang di luar hari kerja shift / tanggal merah, TERLEPAS dari
  /// ada tidaknya absensi. Dipisah dari [isWeekend] supaya absensi yang
  /// terjadi di hari libur (mis. lembur akhir pekan) tetap bisa ditandai
  /// "hari libur" sambil tetap menampilkan jam-jamnya.
  final bool bukanHariKerja;

  final AttendanceRecord? record;
  const _HistoryDay(
      {required this.date,
      required this.isWeekend,
      required this.bukanHariKerja,
      required this.record});
}
