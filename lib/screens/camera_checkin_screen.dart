import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import '../config/testing_config.dart';
import '../services/work_clock.dart';
import '../models/attendance_policy.dart';
import '../models/models.dart';
import '../theme/app_theme.dart';
import '../services/liveness_challenge.dart';
import '../services/location_service.dart';
import '../services/temp_file_cleanup.dart';
import '../widgets/location_off_dialog.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

// ---------------------------------------------------------------------------
// Pastikan di pubspec.yaml:
//   dependencies:
//     camera: ^0.11.0
//     google_mlkit_face_detection: ^0.11.0
//
// Android  → android/app/src/main/AndroidManifest.xml:
//   <uses-permission android:name="android.permission.CAMERA"/>
//
// iOS      → ios/Runner/Info.plist:
//   <key>NSCameraUsageDescription</key>
//   <string>Diperlukan untuk verifikasi kehadiran</string>
// ---------------------------------------------------------------------------

/// Tipe aksi yang dibuka dari kamera
enum CameraActionType { checkIn, checkOut }

/// Hasil dari halaman kamera — dikembalikan ke pemanggil
class CameraResult {
  final bool confirmed;
  final CameraActionType actionType;

  /// Path foto yang diambil (null jika kamera tidak tersedia/gagal)
  final String? imagePath;

  /// Alamat lokasi saat check-in/out
  final String? address;

  /// Hasil tantangan liveness; null bila kebijakan tidak mewajibkannya.
  final LivenessReport? liveness;

  CameraResult({
    required this.confirmed,
    required this.actionType,
    this.imagePath,
    this.address,
    this.liveness,
  });
}

class CameraCheckinScreen extends StatefulWidget {
  final CameraActionType actionType;

  /// Kebijakan Absensi efektif. Menentukan: liveness (kedip + toleh), apakah
  /// layar memblokir di luar radius, dan apakah lokasi palsu diblokir.
  final AttendancePolicy policy;
  const CameraCheckinScreen({
    super.key,
    required this.actionType,
    this.policy = AttendancePolicy.strictDefault,
  });

  @override
  State<CameraCheckinScreen> createState() => _CameraCheckinScreenState();
}

class _CameraCheckinScreenState extends State<CameraCheckinScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // ── Kamera ──────────────────────────────────────────────────
  CameraController? _cameraCtrl;
  List<CameraDescription> _cameras = [];
  bool _cameraReady = false;
  /// True while [_initCamera] runs, so a resume during the first init (e.g. the
  /// camera permission dialog) does not start a second controller.
  bool _cameraInitInFlight = false;
  bool _cameraError = false;
  String _cameraErrMsg = '';
  XFile? _capturedFile;

  // ── Face Detection ───────────────────────────────────────────
  FaceDetector? _faceDetector;
  bool _faceDetected = false;
  bool _faceInCenter = false;
  bool _processingFrame = false;
  // ── Liveness (hanya bila kebijakan mewajibkan) ──────────────
  // Jalur: kedip -> toleh -> lurus -> foto otomatis. Gagal 3x atau detektor
  // tidak tersedia TIDAK memblokir staff (fallback + dicatat di server).
  static const int _kMaxConsecutiveDetectorErrors = 8;

  LivenessChallenge? _challenge;

  /// null = tantangan berjalan; `dilewati` / `tidak_didukung` = shutter manual.
  String? _livenessOutcome;
  LivenessReport? _livenessReport;
  String? _livenessNotice;
  int _detectorErrors = 0;
  bool _autoCapturePending = false;
  final Stopwatch _sw = Stopwatch()..start();

  bool get _livenessOn => widget.policy.livenessActive;
  bool get _livenessRunning => _challenge != null && _livenessOutcome == null;

  // Warna oval: putih = idle/tidak ada wajah, hijau = wajah OK, kuning = wajah tapi tidak center
  Color get _ovalColor {
    if (_processingCapture || _showConfirmOverlay)
      return Colors.white.withOpacity(0.5);
    if (!_faceDetected) return Colors.white.withOpacity(0.5);
    if (_faceInCenter) return Colors.greenAccent;
    return Colors.orangeAccent;
  }

  // ── Checkout guard ──────────────────────────────────────────
  //
  // Fase 8: gerbang berbasis JAM di layar ini dihapus. Dulu:
  //   _checkoutAllowed = AttendanceRules.canCheckout   → "setelah pukul 24"
  //   _checkinAllowed  = !AttendanceRules.canCheckout  → "sebelum pukul 24"
  // Karena `checkoutCutoffHour` bernilai 24, check-out tidak pernah boleh
  // dan layar ini selalu menampilkan "Check-out terkunci hingga pukul 24:00".
  //
  // Yang menentukan boleh/tidaknya sekarang adalah STATUS ABSENSI hari ini
  // (sudah check-in atau belum), yang dipegang AttendanceProvider di layar
  // pemanggil, plus validasi server. Layar kamera tidak lagi punya aturan
  // jam sendiri — satu aturan, satu tempat.
  bool get _checkoutAllowed => true;
  bool get _checkinAllowed => true;

  // ── Lokasi ──────────────────────────────────────────────────
  //
  // Sebelumnya blok ini bertuliskan "(simulasi)" dan `_fetchLocation()`
  // mengundi hasilnya dengan `Random().nextBool()` plus tiga alamat karangan.
  // Sekarang koordinat dibaca lewat LocationService (GPS asli, atau koordinat
  // hardcode saat MODE TESTING — lihat lib/config/testing_config.dart) lalu
  // dibandingkan dengan titik & radius Lokasi staff dari database.
  bool _checkingLocation = false;
  bool _locationChecked = false;
  bool _locationInRange = false;
  bool _gpsFailed = false;
  GpsFailure? _gpsFailure;

  /// Pembacaan lokasi berkala (tanpa spinner) tiap [_kLocationRecheck] supaya
  /// shutter ikut aktif/mati saat staff masuk/keluar radius.
  static const Duration _kLocationRecheck = Duration(seconds: 10);
  Timer? _locationTimer;
  bool _silentBusy = false;
  bool _gpsDialogShown = false;
  String _currentAddress = '';
  double _distanceMeters = 0;

  /// Radius geofence lokasi kerja staff (meter), dari master Lokasi di DB —
  /// bukan lagi konstanta 200 m yang tidak pernah ada di data mana pun.
  double get _officeRadiusMeters =>
      (AppSession.staff?.lokasiRadius ?? 100).toDouble();

  /// Alarm lokasi (merah + blokir konfirmasi) hanya sejauh kebijakan
  /// mewajibkannya: GPS gagal saat GPS wajib, atau di luar radius saat radius
  /// ditegakkan. Selain itu lokasi hanya informasi (server yang memutuskan).
  bool get _locationAlarm {
    if (!_locationChecked) return false;
    if (_gpsFailed) return widget.policy.wajibGps;
    return widget.policy.radiusEnforced && !_locationInRange;
  }

  bool get _canConfirm => !_locationAlarm;

  /// Lokasi ikut menentukan shutter hanya bila kebijakan menegakkannya (GPS
  /// wajib atau radius). WFH/Dinas tanpa radius tetap bebas.
  bool get _locationGate => widget.policy.wajibGps || widget.policy.radiusEnforced;

  /// Shutter terkunci: lokasi belum terbaca, GPS gagal, atau di luar radius.
  bool get _locationBlocksShutter =>
      _locationGate && (!_locationChecked || _locationAlarm);

  /// Pesan di atas shutter saat lokasi memblokir (null bila tidak).
  String? get _locationBlockMessage {
    if (!_locationGate || !_locationChecked || !_locationAlarm) return null;
    if (_gpsFailed) {
      return _gpsFailure == GpsFailure.serviceDisabled
          ? 'Nyalakan GPS dulu untuk absen'
          : (_gpsFailure?.message ?? 'GPS tidak terbaca');
    }
    return 'Anda di luar radius kantor (± ${_distanceMeters.round()} m)';
  }

  // ── Clock ───────────────────────────────────────────────────
  // WorkClock.now() = jam server di mode normal, jam hardcode di mode
  // testing — supaya jam yang TERLIHAT di layar sama dengan jam yang DIKIRIM
  // ke server saat check-in/check-out.
  DateTime _now = WorkClock.now();
  Timer? _clockTimer;

  // ── Overlay ─────────────────────────────────────────────────
  bool _showConfirmOverlay = false;
  bool _processingCapture = false;

  late AnimationController _shutterCtrl;
  late AnimationController _resultCtrl;
  late Animation<double> _resultScale;

  // ── Lifecycle ───────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

    _shutterCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 120));
    _resultCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 400));
    _resultScale = Tween<double>(begin: 0.7, end: 1.0).animate(
        CurvedAnimation(parent: _resultCtrl, curve: Curves.elasticOut));

    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_livenessRunning && !_processingCapture && !_showConfirmOverlay) {
        _onLivenessEvent(_challenge!.tick(_sw.elapsedMilliseconds));
      }
      setState(() => _now = WorkClock.now());
    });

    // Liveness hanya di Android/iOS; platform lain = tidak_didukung.
    if (_livenessOn) {
      if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) {
        _markUnsupported();
      } else {
        _challenge = LivenessChallenge();
      }
    }

    // Inisialisasi face detector. Klasifikasi mata + tracking hanya bila
    // liveness aktif (lebih berat). headEulerAngleY hanya dijamin di mode
    // accurate, jadi liveness memakai accurate.
    if (!kIsWeb) {
      final live = _challenge != null;
      _faceDetector = FaceDetector(
        options: FaceDetectorOptions(
          enableClassification: live,
          enableLandmarks: false,
          enableContours: false,
          enableTracking: live,
          minFaceSize: 0.15,
          performanceMode:
              live ? FaceDetectorMode.accurate : FaceDetectorMode.fast,
        ),
      );
    }

    _initCamera();
    _fetchLocation();
    _locationTimer =
        Timer.periodic(_kLocationRecheck, (_) => _silentLocationRecheck());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Kembali dari pengaturan / dialog sistem: baca ulang lokasi, dan boleh
      // mengingatkan lagi bila GPS masih mati.
      _gpsDialogShown = false;
      _silentLocationRecheck();
      // Kamera dilepas saat inactive (lihat di bawah): nyalakan lagi.
      if (_cameraCtrl == null && !_cameraError) _initCamera();
      return;
    }
    final ctrl = _cameraCtrl;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _stopImageStream();
      // Detach before disposing: a system dialog (e.g. Google's location
      // prompt) makes the app inactive while this screen keeps rebuilding, and
      // CameraPreview on a disposed controller throws.
      setState(() {
        _cameraReady = false;
        _cameraCtrl = null;
      });
      ctrl.dispose();
    }
  }

  @override
  void dispose() {
    // Dibatalkan / keluar tanpa konfirmasi: jangan tinggalkan selfie di cache.
    if (!_handedOver && !kIsWeb) TempFiles.deleteSync(_capturedFile?.path);
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _locationTimer?.cancel();
    _shutterCtrl.dispose();
    _resultCtrl.dispose();
    _stopImageStream();
    _cameraCtrl?.dispose();
    _faceDetector?.close();
    super.dispose();
  }

  void _stopImageStream() {
    if (_cameraCtrl?.value.isStreamingImages == true) {
      _cameraCtrl?.stopImageStream();
    }
  }

  // ── Inisialisasi kamera depan ───────────────────────────────
  Future<void> _initCamera() async {
    if (_cameraInitInFlight) return;
    _cameraInitInFlight = true;
    setState(() {
      _cameraReady = false;
      _cameraError = false;
    });
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        setState(() {
          _cameraError = true;
          _cameraErrMsg = 'Tidak ada kamera yang tersedia.';
        });
        return;
      }

      // Pilih kamera depan; fallback ke kamera pertama
      final front = _cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => _cameras.first,
      );

      final ctrl = CameraController(
        front,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.nv21,
      );

      await ctrl.initialize();
      if (!mounted) return;

      setState(() {
        _cameraCtrl = ctrl;
        _cameraReady = true;
      });

      // Mulai stream deteksi wajah (hanya di mobile, bukan web)
      if (!kIsWeb && _faceDetector != null) {
        _startFaceDetectionStream(ctrl, front);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cameraError = true;
        _cameraErrMsg = e.toString();
      });
    } finally {
      _cameraInitInFlight = false;
    }
  }

  // ── Face Detection Stream ────────────────────────────────────
  void _startFaceDetectionStream(
      CameraController ctrl, CameraDescription camDesc) {
    ctrl.startImageStream((CameraImage image) async {
      if (_processingFrame || _showConfirmOverlay || _processingCapture) return;
      _processingFrame = true;

      try {
        final inputImage = _buildInputImage(image, camDesc);
        if (inputImage == null) {
          _noteDetectorError();
          _processingFrame = false;
          return;
        }

        final faces = await _faceDetector!.processImage(inputImage);
        if (!mounted) return;
        _detectorErrors = 0;

        if (faces.isEmpty) {
          setState(() {
            _faceDetected = false;
            _faceInCenter = false;
          });
        } else {
          // Cek apakah wajah terbesar berada di tengah frame
          final largestFace = faces.reduce((a, b) =>
              (a.boundingBox.width * a.boundingBox.height >
                      b.boundingBox.width * b.boundingBox.height)
                  ? a
                  : b);

          final bool centered = _isFaceCentered(largestFace, image);
          setState(() {
            _faceDetected = true;
            _faceInCenter = centered;
          });
        }

        if (_livenessRunning) {
          _feedLiveness(faces);
          // Tantangan lolos: foto otomatis begitu wajah di tengah.
          if (_autoCapturePending &&
              !_locationBlocksShutter &&
              _faceInCenter &&
              !_processingCapture &&
              !_showConfirmOverlay) {
            _autoCapturePending = false;
            _capturePhoto();
          }
        }
      } catch (_) {
        // tidak hentikan stream; bila terus gagal, liveness -> tidak_didukung
        _noteDetectorError();
      } finally {
        _processingFrame = false;
      }
    });
  }

  // ── Liveness helpers ─────────────────────────────────────────
  void _noteDetectorError() {
    if (!_livenessRunning) return;
    _detectorErrors++;
    if (_detectorErrors >= _kMaxConsecutiveDetectorErrors && mounted) {
      setState(_markUnsupported);
    }
  }

  void _markUnsupported() {
    _livenessOutcome = LivenessReport.statusTidakDidukung;
    _livenessReport = const LivenessReport.unsupported();
    _challenge = null;
    _autoCapturePending = false;
    _livenessNotice = null;
  }

  void _feedLiveness(List<Face> faces) {
    final now = _sw.elapsedMilliseconds;
    final LivenessSample sample;
    if (faces.isEmpty) {
      sample = LivenessSample.noFace(now);
    } else {
      final f = faces.reduce((a, b) =>
          (a.boundingBox.width * a.boundingBox.height >
                  b.boundingBox.width * b.boundingBox.height)
              ? a
              : b);
      sample = LivenessSample(
        trackingId: f.trackingId,
        leftEyeOpen: f.leftEyeOpenProbability,
        rightEyeOpen: f.rightEyeOpenProbability,
        yaw: f.headEulerAngleY,
        faceCount: faces.length,
        timestampMs: now,
      );
    }
    _onLivenessEvent(_challenge!.feed(sample));
  }

  void _onLivenessEvent(LivenessEvent ev) {
    final c = _challenge;
    if (c == null) return;
    switch (ev) {
      case LivenessEvent.none:
      case LivenessEvent.stepDone:
        break;
      case LivenessEvent.reset:
        _livenessNotice = 'Wajah hilang atau lebih dari satu. Ulangi dari awal.';
        break;
      case LivenessEvent.attemptTimedOut:
        _livenessNotice =
            'Waktu habis. Coba lagi (percobaan ${c.currentAttempt}/${c.config.maxAttempts}).';
        break;
      case LivenessEvent.fallbackAllowed:
        _livenessNotice = null;
        break;
      case LivenessEvent.passed:
        _livenessNotice = null;
        _livenessReport = c.buildReport(LivenessReport.statusLolos,
            nowMs: _sw.elapsedMilliseconds);
        _autoCapturePending = true;
        break;
    }
    if (ev != LivenessEvent.none && mounted) setState(() {});
  }

  /// Staff memilih lanjut tanpa verifikasi gerak setelah gagal 3x.
  void _skipLiveness() {
    final c = _challenge;
    if (c == null) return;
    setState(() {
      _livenessOutcome = LivenessReport.statusDilewati;
      _livenessReport = c.buildReport(LivenessReport.statusDilewati,
          nowMs: _sw.elapsedMilliseconds);
      _livenessNotice = null;
    });
  }

  void _restartLiveness() {
    if (!_livenessOn ||
        _livenessOutcome == LivenessReport.statusTidakDidukung) {
      return;
    }
    _challenge = LivenessChallenge();
    _livenessOutcome = null;
    _livenessReport = null;
    _livenessNotice = null;
    _autoCapturePending = false;
  }

  /// Buat InputImage dari CameraImage untuk MLKit
  InputImage? _buildInputImage(CameraImage image, CameraDescription camDesc) {
    // Hanya support format NV21 & BGRA8888
    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null) return null;

    final plane = image.planes.first;
    // Satu plane (NV21 Android / BGRA iOS) dipakai langsung tanpa salinan;
    // multi-plane digabung sekali lewat WriteBuffer (bukan spread berulang).
    final Uint8List bytes;
    if (image.planes.length == 1) {
      bytes = plane.bytes;
    } else {
      final wb = WriteBuffer();
      for (final p in image.planes) {
        wb.putUint8List(p.bytes);
      }
      bytes = wb.done().buffer.asUint8List();
    }

    // Rotasi kamera ke device
    final sensorOrientation = camDesc.sensorOrientation;
    InputImageRotation? rotation;
    if (Platform.isIOS) {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    } else {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation == 90
          ? 90
          : sensorOrientation == 270
              ? 270
              : 0);
    }
    if (rotation == null) return null;

    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  /// Cek apakah center wajah berada dalam 25% tengah dari frame
  bool _isFaceCentered(Face face, CameraImage image) {
    final faceCenter = Offset(
      face.boundingBox.left + face.boundingBox.width / 2,
      face.boundingBox.top + face.boundingBox.height / 2,
    );

    final frameWidth = image.width.toDouble();
    final frameHeight = image.height.toDouble();
    final frameCenterX = frameWidth / 2;
    final frameCenterY = frameHeight / 2;

    // Toleransi: wajah dianggap center jika dalam 28% dari center frame
    final toleranceX = frameWidth * 0.28;
    final toleranceY = frameHeight * 0.28;

    return (faceCenter.dx - frameCenterX).abs() < toleranceX &&
        (faceCenter.dy - frameCenterY).abs() < toleranceY;
  }

  // ── Lokasi (simulasi acak) ──────────────────────────────────
  /// Membaca posisi sekarang lalu menghitung jaraknya ke titik kantor.
  ///
  /// Hasilnya hanya untuk TAMPILAN di layar kamera; keputusan yang mengikat
  /// tetap dibuat server saat check-in/check-out (lib/geo.ts).
  Future<void> _fetchLocation({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _checkingLocation = true;
        _locationChecked = false;
      });
    }

    final result = await LocationService.current(
        blockMocked: widget.policy.blocksMockedGps,
        timeLimit: LocationService.timeLimitFor(
            wajibGps: widget.policy.wajibGps));
    if (!mounted) return;

    if (!result.ok) {
      // Pembacaan berkala yang gagal sesaat (timeout/error) tidak boleh
      // mengunci shutter bila sebelumnya lokasi sudah terbaca baik.
      final transient = result.failure == GpsFailure.timeout ||
          result.failure == GpsFailure.unknown;
      if (silent && _locationChecked && !_gpsFailed && transient) return;
      setState(() {
        _checkingLocation = false;
        _locationChecked = true;
        _gpsFailed = true;
        _gpsFailure = result.failure;
        _locationInRange = false;
        _distanceMeters = 0;
        _currentAddress = result.failure!.message;
      });
      _maybePromptGpsOff(result.failure!);
      return;
    }

    _gpsFailed = false;
    _gpsFailure = null;
    _gpsDialogShown = false;
    final pos = result.position!;
    final lat = AppSession.staff?.lokasiLatitude;
    final lng = AppSession.staff?.lokasiLongitude;
    final alamat = AppSession.staff?.lokasiAlamat ?? '';

    // Staff tanpa lokasi kerja: tidak ada geofence untuk dilanggar — server
    // pun melewati pengecekannya, jadi di sini dianggap "dalam area".
    if (lat == null || lng == null) {
      setState(() {
        _checkingLocation = false;
        _locationChecked = true;
        _distanceMeters = 0;
        _locationInRange = true;
        _currentAddress = TestingConfig.locationOverrideActive
            ? TestingConfig.fakeAddressLabel
            : (alamat.isNotEmpty ? alamat : 'Lokasi kerja belum ditetapkan');
      });
      return;
    }

    final distance = LocationService.distanceMeters(
      lat1: pos.latitude,
      lon1: pos.longitude,
      lat2: lat,
      lon2: lng,
    );

    setState(() {
      _checkingLocation = false;
      _locationChecked = true;
      _distanceMeters = distance;
      _locationInRange =
          distance <= _officeRadiusMeters + pos.accuracy.clamp(0, 50);
      _currentAddress = TestingConfig.locationOverrideActive
          ? TestingConfig.fakeAddressLabel
          : (alamat.isNotEmpty
              ? alamat
              : AppSession.staff?.lokasiNama ?? 'Lokasi kerja');
    });
  }

  /// Pembacaan ulang diam-diam (periodik / saat resume). Tidak menyentuh
  /// indikator "Mendeteksi..." supaya shutter tidak berkedip.
  Future<void> _silentLocationRecheck() async {
    if (!mounted ||
        !_locationGate ||
        _silentBusy ||
        _checkingLocation ||
        _processingCapture ||
        _showConfirmOverlay) {
      return;
    }
    _silentBusy = true;
    try {
      await _fetchLocation(silent: true);
    } finally {
      _silentBusy = false;
    }
  }

  /// GPS (layanan lokasi) mati saat kebijakan mewajibkan GPS: dialog blokir
  /// "Nyalakan GPS dulu untuk absen". Sekali per episode mati; OK menyalakan
  /// lewat dialog sistem (Android+Play Services) atau membuka Pengaturan.
  Future<void> _maybePromptGpsOff(GpsFailure failure) async {
    if (failure != GpsFailure.serviceDisabled ||
        !widget.policy.wajibGps ||
        _gpsDialogShown ||
        LocationOffDialog.isShowing ||
        !mounted) {
      return;
    }
    _gpsDialogShown = true;
    final enabled = await LocationOffDialog.show(
      context,
      title: 'GPS mati',
      message: 'Nyalakan GPS dulu untuk absen',
      okLabel: 'Nyalakan GPS',
      cancelLabel: 'Batal',
    );
    if (enabled && mounted) _fetchLocation();
  }

  // ── Ambil foto ──────────────────────────────────────────────
  Future<void> _capturePhoto() async {
    if (_processingCapture) return;
    // Pagar lokasi sebelum jepret (server tetap sumber kebenaran).
    if (_locationBlocksShutter) return;

    // Guard: checkout hanya setelah jam 12
    if (widget.actionType == CameraActionType.checkOut && !_checkoutAllowed) {
      _showCheckoutBlockedDialog();
      return;
    }

    // Guard: check-in hanya sebelum jam 12
    if (widget.actionType == CameraActionType.checkIn && !_checkinAllowed) {
      _showCheckinBlockedDialog();
      return;
    }

    if (_cameraCtrl == null || !_cameraCtrl!.value.isInitialized) return;

    setState(() => _processingCapture = true);

    // Stop stream sebelum takePicture
    _stopImageStream();

    // Shutter flash
    await _shutterCtrl.forward();
    await _shutterCtrl.reverse();

    try {
      _capturedFile = await _cameraCtrl!.takePicture();
    } catch (_) {
      // F3: foto wajah adalah bukti absensi di sisi app -- gagal ambil foto
      // TIDAK boleh lanjut ke konfirmasi tanpa foto. Beri tahu staff dan
      // izinkan mengulang (deteksi wajah dinyalakan lagi).
      _capturedFile = null;
      if (!mounted) return;
      setState(() {
        _processingCapture = false;
        // Tantangan yang sudah lolos diulang supaya tidak memicu foto
        // otomatis berulang-ulang.
        if (_livenessReport?.status == LivenessReport.statusLolos) {
          _restartLiveness();
        }
      });
      _restartFaceStream();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Gagal mengambil foto. Silakan coba lagi.'),
        backgroundColor: AppColors.danger,
      ));
      return;
    }

    if (!_locationChecked) await _fetchLocation();
    if (!mounted) return;

    setState(() {
      _processingCapture = false;
      _showConfirmOverlay = true;
    });
    _resultCtrl.forward();
  }

  // ── Dialog checkout terlalu awal ────────────────────────────
  void _showCheckoutBlockedDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(children: [
          const Text('🕐', style: TextStyle(fontSize: 22)),
          const SizedBox(width: 10),
          Text('Belum Waktunya',
              style:
                  GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.w800)),
        ]),
        content: Text(
          'Anda belum absen masuk hari ini, jadi belum bisa absen pulang.',
          style: GoogleFonts.inter(fontSize: 13, color: AppColors.slate600),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.brandNavy,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => Navigator.pop(context),
            child: Text('Mengerti',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w700, color: Colors.white)),
          ),
        ],
      ),
    );
  }

  // ── Dialog check-in setelah jam 12 ──────────────────────────
  void _showCheckinBlockedDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(children: [
          const Text('🚫', style: TextStyle(fontSize: 22)),
          const SizedBox(width: 10),
          Text('Absen masuk ditutup',
              style:
                  GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.w800)),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Anda sudah absen masuk hari ini.',
              style: GoogleFonts.inter(fontSize: 13, color: AppColors.slate600),
            ),
            const SizedBox(height: 10),
            Text(
              'Ingin langsung melakukan absen pulang?',
              style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.slate800),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Tutup',
                style: GoogleFonts.inter(color: AppColors.slate700)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.brandNavy,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            icon:
                const Icon(Icons.logout_rounded, size: 16, color: Colors.white),
            onPressed: () {
              Navigator.pop(context);
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(
                  fullscreenDialog: true,
                  builder: (_) => const CameraCheckinScreen(
                      actionType: CameraActionType.checkOut),
                ),
              );
            },
            label: Text('Lakukan absen pulang',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w700, color: Colors.white)),
          ),
        ],
      ),
    );
  }

  // ── Konfirmasi → kirim hasil ────────────────────────────────
  //
  // 2026-09-09: peringatan "Belum Jam Pulang!" PINDAH ke sebelum kamera ini
  // dibuka sama sekali -- lihat main_screen.dart's `_onFabTap` +
  // widgets/early_checkout_dialog.dart. Dulu dicek di sini, SETELAH foto
  // sudah diambil, jadi staff yang batal sudah kehilangan usaha foto+GPS
  // untuk apa-apa. Kalau eksekusi sampai ke sini untuk sebuah check-out,
  // peringatan itu sudah pernah ditampilkan (atau memang tidak perlu),
  // jadi tidak diulang lagi di sini.
  bool _handedOver = false;

  void _confirm() {
    // F3: tanpa foto tidak ada konfirmasi (lihat juga runAttendanceEntry).
    if (_capturedFile == null) {
      _retake();
      return;
    }
    _handedOver = true; // pemanggil yang menghapus berkas setelah dipakai
    Navigator.pop(
        context,
        CameraResult(
          confirmed: true,
          actionType: widget.actionType,
          imagePath: _capturedFile?.path,
          address: _currentAddress.isNotEmpty ? _currentAddress : null,
          liveness: _livenessReport,
        ));
  }

  void _retake() {
    TempFiles.deleteSync(_capturedFile?.path);
    _resultCtrl.reset();
    setState(() {
      _capturedFile = null;
      _showConfirmOverlay = false;
      _faceDetected = false;
      _faceInCenter = false;
      _restartLiveness();
    });
    _fetchLocation();
    _restartFaceStream();
  }

  /// Nyalakan lagi deteksi wajah setelah foto diulang atau gagal diambil.
  void _restartFaceStream() {
    if (!kIsWeb &&
        _faceDetector != null &&
        _cameraCtrl != null &&
        _cameraReady) {
      final front = _cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => _cameras.first,
      );
      _startFaceDetectionStream(_cameraCtrl!, front);
    }
  }

  // ── Styling helpers ─────────────────────────────────────────
  Color get _locationColor {
    if (!_locationChecked) return Colors.white54;
    if (_locationAlarm) return Colors.redAccent;
    return widget.policy.radiusEnforced && !_gpsFailed
        ? Colors.greenAccent
        : Colors.white70;
  }

  String get _locationLabel {
    if (!_locationChecked) return 'GPS...';
    if (_locationAlarm) return '✗ Di luar area';
    if (_gpsFailed) return 'GPS tidak terbaca';
    return widget.policy.radiusEnforced ? '✓ Dalam area' : 'Lokasi terbaca';
  }

  Color get _actionColor => widget.actionType == CameraActionType.checkIn
      ? AppColors.brandNavy
      : const Color(0xFFB01E1E);

  String get _actionLabel =>
      widget.actionType == CameraActionType.checkIn ? 'Absen masuk' : 'Absen pulang';

  String _fmtTime(DateTime dt) => '${dt.hour.toString().padLeft(2, '0')}:'
      '${dt.minute.toString().padLeft(2, '0')}:'
      '${dt.second.toString().padLeft(2, '0')}';

  String _fmtDate(DateTime dt) {
    const days = ['', 'Sen', 'Sel', 'Rab', 'Kam', 'Jum', 'Sab', 'Min'];
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'Mei',
      'Jun',
      'Jul',
      'Ags',
      'Sep',
      'Okt',
      'Nov',
      'Des'
    ];
    return '${days[dt.weekday]}, ${dt.day} ${months[dt.month]} ${dt.year}';
  }

  // ── Build ───────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          _buildViewfinder(),
          _buildOverlay(),
          // Shutter flash
          AnimatedBuilder(
            animation: _shutterCtrl,
            builder: (_, __) => _shutterCtrl.value > 0
                ? Positioned.fill(
                    child: Container(
                        color: Colors.white
                            .withOpacity(_shutterCtrl.value * 0.85)))
                : const SizedBox.shrink(),
          ),
          if (_showConfirmOverlay) _buildConfirmOverlay(),
        ],
      ),
    );
  }

  // ── Viewfinder ──────────────────────────────────────────────
  Widget _buildViewfinder() {
    if (_cameraError) {
      return Positioned.fill(
        child: Container(
          color: const Color(0xFF0D0D1A),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.no_photography_rounded,
                    color: Colors.white38, size: 56),
                const SizedBox(height: 14),
                Text('Kamera tidak dapat dibuka',
                    style: GoogleFonts.inter(
                        color: Colors.white60, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 40),
                  child: Text(_cameraErrMsg,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.inter(
                          color: Colors.white30, fontSize: 11)),
                ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: _initCamera,
                  icon:
                      const Icon(Icons.refresh_rounded, color: Colors.white60),
                  label: Text('Coba Lagi',
                      style: GoogleFonts.inter(color: Colors.white60)),
                  style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.white24)),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!_cameraReady || _cameraCtrl == null) {
      return Positioned.fill(
        child: Container(
          color: const Color(0xFF0D0D1A),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(color: Colors.white38),
                const SizedBox(height: 16),
                Text('Membuka kamera depan...',
                    style: GoogleFonts.inter(color: Colors.white38)),
              ],
            ),
          ),
        ),
      );
    }

    return Positioned.fill(
      child: _capturedFile != null
          ? (kIsWeb
              ? Image.network(_capturedFile!.path, fit: BoxFit.cover)
              : Image.file(File(_capturedFile!.path), fit: BoxFit.cover))
          : OverflowBox(
              alignment: Alignment.center,
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: _cameraCtrl!.value.previewSize!.height,
                  height: _cameraCtrl!.value.previewSize!.width,
                  child: CameraPreview(_cameraCtrl!),
                ),
              ),
            ),
    );
  }

  // ── Camera UI Overlay ───────────────────────────────────────
  Widget _buildOverlay() {
    final bool checkoutBlocked =
        widget.actionType == CameraActionType.checkOut && !_checkoutAllowed;
    final bool checkinBlocked =
        widget.actionType == CameraActionType.checkIn && !_checkinAllowed;

    // Shutter hanya aktif jika:
    // 1. Kamera siap
    // 2. Wajah terdeteksi dan berada di tengah (atau di Web yg tidak ada face detect)
    // 3. Tidak sedang processing / blocking
    final bool shutterActive = _cameraReady &&
        !_processingCapture &&
        !_showConfirmOverlay &&
        !checkoutBlocked &&
        !checkinBlocked &&
        !_livenessRunning &&
        !_locationBlocksShutter &&
        (kIsWeb ||
            _livenessOutcome == LivenessReport.statusTidakDidukung ||
            (_faceDetected && _faceInCenter));

    return SafeArea(
      child: Column(
        children: [
          // ── Top bar ────────────────────────────────────────
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black.withOpacity(0.72), Colors.transparent],
              ),
            ),
            child: Row(
              children: [
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.arrow_back_rounded,
                        color: Colors.white, size: 20),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_actionLabel,
                          style: GoogleFonts.inter(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: Colors.white)),
                      Text('Selfie untuk verifikasi kehadiran',
                          style: GoogleFonts.inter(
                              fontSize: 11,
                              color: Colors.white.withOpacity(0.65))),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: checkoutBlocked
                        ? Colors.orange.withOpacity(0.85)
                        : _actionColor.withOpacity(0.85),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    checkoutBlocked
                        ? 'TERLALU AWAL'
                        : checkinBlocked
                            ? 'DITUTUP'
                            : _actionLabel.toUpperCase(),
                    style: GoogleFonts.inter(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        letterSpacing: 0.8),
                  ),
                ),
              ],
            ),
          ),

          // ── Face guide oval ─────────────────────────────────
          Expanded(
            child: Center(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // Oval border dengan warna dinamis
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    width: 210,
                    height: 255,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: checkoutBlocked || checkinBlocked
                            ? Colors.orange.withOpacity(0.7)
                            : _ovalColor,
                        width:
                            _faceInCenter && !checkoutBlocked && !checkinBlocked
                                ? 3.5
                                : 2.5,
                      ),
                      borderRadius: BorderRadius.circular(130),
                      // Glow effect saat wajah terdeteksi di tengah
                      boxShadow:
                          (_faceInCenter && !checkoutBlocked && !checkinBlocked)
                              ? [
                                  BoxShadow(
                                    color: Colors.greenAccent.withOpacity(0.3),
                                    blurRadius: 20,
                                    spreadRadius: 4,
                                  )
                                ]
                              : [],
                    ),
                    child: _buildOvalContent(checkoutBlocked, checkinBlocked),
                  ),
                ],
              ),
            ),
          ),

          // ── Bottom bar ──────────────────────────────────────
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Colors.black.withOpacity(0.82), Colors.transparent],
              ),
            ),
            child: Column(
              children: [
                // Info: waktu + lokasi
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.42),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withOpacity(0.1)),
                  ),
                  child: Row(
                    children: [
                      // Clock
                      Expanded(
                        child: Row(
                          children: [
                            const Icon(Icons.access_time_rounded,
                                color: Colors.white54, size: 14),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(_fmtTime(_now),
                                      style: GoogleFonts.jetBrainsMono(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white)),
                                  Text(_fmtDate(_now),
                                      style: GoogleFonts.inter(
                                          fontSize: 9, color: Colors.white54)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                          width: 1,
                          height: 34,
                          color: Colors.white.withOpacity(0.15)),
                      const SizedBox(width: 12),
                      // Location
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _checkingLocation
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 1.5,
                                        color: Colors.white54))
                                : Icon(
                                    _locationAlarm
                                        ? Icons.location_off_rounded
                                        : Icons.location_on_rounded,
                                    size: 14,
                                    color: _locationColor,
                                  ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _checkingLocation
                                        ? 'Mendeteksi...'
                                        : _locationLabel,
                                    style: GoogleFonts.inter(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: _locationColor),
                                  ),
                                  if (_locationChecked &&
                                      _currentAddress.isNotEmpty)
                                    Text(_currentAddress,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.inter(
                                            fontSize: 9,
                                            color: Colors.white38)),
                                  if (_locationChecked && !_gpsFailed)
                                    Text(
                                      '${_distanceMeters.toStringAsFixed(0)} m dari kantor',
                                      style: GoogleFonts.inter(
                                          fontSize: 9, color: Colors.white38),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Lokasi memblokir shutter: GPS mati / di luar radius + jarak.
                if (_locationBlockMessage != null &&
                    !checkoutBlocked &&
                    !checkinBlocked)
                  GestureDetector(
                    key: const Key('camera-location-block'),
                    onTap: _gpsFailure == GpsFailure.serviceDisabled
                        ? () {
                            _gpsDialogShown = false;
                            _maybePromptGpsOff(GpsFailure.serviceDisabled);
                          }
                        : null,
                    child: Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 9),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withOpacity(0.18),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: Colors.redAccent.withOpacity(0.6)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.location_off_rounded,
                              size: 16, color: Colors.redAccent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(_locationBlockMessage!,
                                style: GoogleFonts.inter(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white)),
                          ),
                        ],
                      ),
                    ),
                  ),

                // Liveness: instruksi + progres (menggantikan indikator wajah)
                if (_livenessRunning && !checkoutBlocked && !checkinBlocked)
                  _buildLivenessPanel(),
                if (_livenessOutcome != null) _buildLivenessOutcomeNote(),

                // Face detection status indicator
                if (!kIsWeb &&
                    !_livenessRunning &&
                    !checkoutBlocked &&
                    !checkinBlocked &&
                    _cameraReady)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    margin: const EdgeInsets.only(bottom: 12),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      color: _faceInCenter
                          ? Colors.greenAccent.withOpacity(0.15)
                          : _faceDetected
                              ? Colors.orangeAccent.withOpacity(0.15)
                              : Colors.white.withOpacity(0.07),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: _faceInCenter
                            ? Colors.greenAccent.withOpacity(0.5)
                            : _faceDetected
                                ? Colors.orangeAccent.withOpacity(0.5)
                                : Colors.white.withOpacity(0.15),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _faceInCenter
                              ? Icons.face_retouching_natural_rounded
                              : _faceDetected
                                  ? Icons.face_rounded
                                  : Icons.face_retouching_off_rounded,
                          size: 14,
                          color: _faceInCenter
                              ? Colors.greenAccent
                              : _faceDetected
                                  ? Colors.orangeAccent
                                  : Colors.white54,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _faceInCenter
                              ? 'Wajah terdeteksi — siap foto!'
                              : _faceDetected
                                  ? 'Wajah terdeteksi — pindahkan ke tengah'
                                  : 'Arahkan wajah ke kamera',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: _faceInCenter
                                ? Colors.greenAccent
                                : _faceDetected
                                    ? Colors.orangeAccent
                                    : Colors.white54,
                          ),
                        ),
                      ],
                    ),
                  ),

                // ── Shutter row ─────────────────────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // Refresh lokasi
                    GestureDetector(
                      onTap: (!_checkingLocation && !_processingCapture)
                          ? _fetchLocation
                          : null,
                      child: AnimatedOpacity(
                        opacity: (!_checkingLocation && !_processingCapture)
                            ? 1.0
                            : 0.4,
                        duration: const Duration(milliseconds: 200),
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.15),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.my_location_rounded,
                              color: Colors.white70, size: 22),
                        ),
                      ),
                    ),
                    const SizedBox(width: 32),

                    // Shutter button
                    GestureDetector(
                      onTap: checkinBlocked
                          ? _showCheckinBlockedDialog
                          : shutterActive
                              ? _capturePhoto
                              : null,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: _processingCapture
                              ? Colors.white.withOpacity(0.45)
                              : checkoutBlocked
                                  ? Colors.orange.withOpacity(0.6)
                                  : shutterActive
                                      ? Colors.white
                                      : Colors.white.withOpacity(0.35),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: shutterActive
                                  ? Colors.greenAccent.withOpacity(0.6)
                                  : Colors.white.withOpacity(0.35),
                              width: shutterActive ? 4.5 : 4),
                          boxShadow: shutterActive
                              ? [
                                  BoxShadow(
                                    color: Colors.greenAccent.withOpacity(0.3),
                                    blurRadius: 18,
                                    spreadRadius: 3,
                                  ),
                                ]
                              : [
                                  BoxShadow(
                                    color: Colors.white.withOpacity(0.2),
                                    blurRadius: 16,
                                    spreadRadius: 2,
                                  ),
                                ],
                        ),
                        child: _processingCapture
                            ? const Center(
                                child: SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2.5, color: Colors.black54),
                              ))
                            : Icon(
                                (checkoutBlocked || checkinBlocked)
                                    ? Icons.lock_rounded
                                    : Icons.camera_alt_rounded,
                                color: (checkoutBlocked || checkinBlocked)
                                    ? Colors.orange
                                    : shutterActive
                                        ? _actionColor
                                        : Colors.white54,
                                size: 30,
                              ),
                      ),
                    ),
                    const SizedBox(width: 32),

                    const SizedBox(width: 48),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  checkoutBlocked
                      ? 'Anda belum absen masuk hari ini'
                      : checkinBlocked
                          ? 'Anda sudah absen masuk — tap oval untuk absen pulang'
                          : !_cameraReady
                              ? 'Menginisialisasi kamera depan...'
                              : _livenessRunning
                                  ? 'Ikuti petunjuk di atas — foto diambil otomatis'
                                  : (kIsWeb ||
                                          _livenessOutcome ==
                                              LivenessReport.statusTidakDidukung)
                                  ? 'Posisikan wajah di dalam oval, lalu tap tombol kamera'
                                  : _faceInCenter
                                      ? 'Sempurna! Tap tombol kamera untuk foto'
                                      : _faceDetected
                                          ? 'Geser wajah ke tengah oval'
                                          : 'Posisikan wajah di dalam oval',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(
                      fontSize: 11,
                      color: checkoutBlocked
                          ? Colors.orange.withOpacity(0.8)
                          : _faceInCenter && !kIsWeb
                              ? Colors.greenAccent.withOpacity(0.9)
                              : Colors.white54),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Panel liveness: 3 langkah + instruksi + fallback ────────
  Widget _buildLivenessPanel() {
    final c = _challenge!;
    final fallback = c.fallbackAllowed;
    const labels = ['Kedip', 'Toleh', 'Lurus'];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.15)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < labels.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                _livenessStepChip(labels[i], i + 1,
                    done: c.stepsDone > i, active: !fallback && c.stepsDone == i),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(c.instruction,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: fallback ? Colors.orangeAccent : Colors.white)),
          const SizedBox(height: 2),
          Text(
              fallback
                  ? 'Gagal ${c.config.maxAttempts}x. Anda tetap bisa melanjutkan.'
                  : 'Percobaan ${c.currentAttempt}/${c.config.maxAttempts}',
              style: GoogleFonts.inter(fontSize: 10, color: Colors.white60)),
          if (_livenessNotice != null && !fallback) ...[
            const SizedBox(height: 4),
            Text(_livenessNotice!,
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                    fontSize: 10, color: Colors.orangeAccent)),
          ],
          if (fallback) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _skipLiveness,
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.white54),
                foregroundColor: Colors.white,
              ),
              child: Text('Lanjut tanpa verifikasi gerak',
                  style: GoogleFonts.inter(
                      fontSize: 12, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 4),
            Text('Admin akan melihat absensi ini ditandai tanpa verifikasi gerak.',
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(fontSize: 9, color: Colors.white54)),
          ],
        ],
      ),
    );
  }

  Widget _livenessStepChip(String label, int n,
      {required bool done, required bool active}) {
    final color = done
        ? Colors.greenAccent
        : active
            ? Colors.white
            : Colors.white38;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(done ? Icons.check_circle_rounded : Icons.circle_outlined,
            size: 14, color: color),
        const SizedBox(width: 4),
        Text('$n. $label',
            style: GoogleFonts.inter(
                fontSize: 11,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                color: color)),
      ],
    );
  }

  /// Catatan singkat setelah fallback / perangkat tidak didukung.
  Widget _buildLivenessOutcomeNote() {
    final unsupported = _livenessOutcome == LivenessReport.statusTidakDidukung;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        unsupported
            ? 'Verifikasi gerak tidak tersedia di perangkat ini. Ambil foto biasa; admin akan melihat absensi ini ditandai.'
            : 'Tanpa verifikasi gerak. Ambil foto biasa; admin akan melihat absensi ini ditandai.',
        textAlign: TextAlign.center,
        style: GoogleFonts.inter(fontSize: 10, color: Colors.orangeAccent),
      ),
    );
  }

  // 1. Change return type from Widget to Widget?
  Widget? _buildOvalContent(bool checkoutBlocked, bool checkinBlocked) {
    if (checkoutBlocked) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_clock_rounded,
                color: Colors.orange, size: 32),
            const SizedBox(height: 8),
            Text(
              'Anda belum absen masuk\nhari ini',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                  fontSize: 12,
                  color: Colors.orange,
                  fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    if (checkinBlocked) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.block_rounded, color: Colors.orange, size: 28),
            const SizedBox(height: 6),
            Text(
              'Absen masuk ditutup\nsetelah pukul 12:00',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                  fontSize: 11,
                  color: Colors.orange,
                  fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            GestureDetector(
              onTap: () => Navigator.pushReplacement(
                context,
                MaterialPageRoute(
                  fullscreenDialog: true,
                  builder: (_) => const CameraCheckinScreen(
                      actionType: CameraActionType.checkOut),
                ),
              ),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withOpacity(0.4)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.logout_rounded,
                        color: Colors.white, size: 13),
                    const SizedBox(width: 5),
                    Text('Absen pulang',
                        style: GoogleFonts.inter(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Normal state — tampilkan indikator kecil deteksi wajah di tengah oval
    if (!kIsWeb && _faceInCenter) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded,
                color: Colors.greenAccent.withOpacity(0.8), size: 28),
            const SizedBox(height: 4),
            Text('Siap',
                style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.greenAccent.withOpacity(0.8))),
          ],
        ),
      );
    }

    // 2. Safely return regular null without the bang operator
    return null;
  }

  Widget _errorContainer() {
    return Container(
      height: 160,
      decoration: BoxDecoration(
        color: AppColors.slate100,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.camera_alt_rounded,
                color: AppColors.slate300, size: 36),
            const SizedBox(height: 6),
            Text('Foto tersimpan',
                style:
                    GoogleFonts.inter(fontSize: 11, color: AppColors.slate400)),
          ],
        ),
      ),
    );
  }

  // ── Confirm / Retake overlay ────────────────────────────────────
  // Widget _buildConfirmOverlay() {
  //   final inRange = _locationInRange;

  //   return Positioned.fill(
  //     child: Container(
  //       color: Colors.black.withOpacity(0.74),
  //       child: Center(
  //         child: ScaleTransition(
  //           scale: _resultScale,
  //           child: Container(
  //             margin: const EdgeInsets.symmetric(horizontal: 24),
  //             padding: const EdgeInsets.all(24),
  //             decoration: BoxDecoration(
  //               color: Colors.white,
  //               borderRadius: BorderRadius.circular(24),
  //             ),
  //             child: Column(
  //               mainAxisSize: MainAxisSize.min,
  //               children: [
  //                 // ── Preview foto yang diambil ─────────────
  //                 if (_capturedFile != null) ...[
  //                   ClipRRect(
  //                     borderRadius: BorderRadius.circular(12),
  //                     child: kIsWeb
  //                         ? Image.network(
  //                             _capturedFile!.path,
  //                             width: double.infinity,
  //                             height: 160,
  //                             fit: BoxFit.cover,
  //                             errorBuilder: (_, __, ___) => _errorContainer(),
  //                           )
  //                         : Image.file(
  //                             File(_capturedFile!.path),
  //                             width: double.infinity,
  //                             height: 160,
  //                             fit: BoxFit.cover,
  //                             errorBuilder: (_, __, ___) => _errorContainer(),
  //                           ),
  //                   ),
  //                   const SizedBox(height: 14),
  //                 ],

  //                 // Icon hasil
  //                 Container(
  //                   width: 64,
  //                   height: 64,
  //                   decoration: BoxDecoration(
  //                     color: inRange
  //                         ? AppColors.brandLime.withOpacity(0.15)
  //                         : AppColors.danger.withOpacity(0.1),
  //                     shape: BoxShape.circle,
  //                   ),
  //                   child: Icon(
  //                     inRange
  //                         ? Icons.check_circle_rounded
  //                         : Icons.location_off_rounded,
  //                     color:
  //                         inRange ? AppColors.brandLimeDark : AppColors.danger,
  //                     size: 36,
  //                   ),
  //                 ),
  //                 const SizedBox(height: 14),

  //                 Text(
  //                   inRange
  //                       ? 'Foto & Lokasi Terverifikasi'
  //                       : 'Di Luar Area Kantor',
  //                   style: GoogleFonts.inter(
  //                       fontSize: 16,
  //                       fontWeight: FontWeight.w800,
  //                       color: AppColors.slate900),
  //                   textAlign: TextAlign.center,
  //                 ),
  //                 const SizedBox(height: 10),

  //                 // Detail box
  //                 Container(
  //                   padding: const EdgeInsets.all(12),
  //                   decoration: BoxDecoration(
  //                     color: AppColors.slate50,
  //                     borderRadius: BorderRadius.circular(12),
  //                   ),
  //                   child: Column(
  //                     crossAxisAlignment: CrossAxisAlignment.start,
  //                     children: [
  //                       _InfoRow(
  //                         icon: Icons.access_time_rounded,
  //                         color: AppColors.brandNavy,
  //                         label: 'Waktu',
  //                         value: _fmtTime(_now),
  //                       ),
  //                       const SizedBox(height: 6),
  //                       _InfoRow(
  //                         icon: Icons.location_on_rounded,
  //                         color: inRange
  //                             ? AppColors.brandLimeDark
  //                             : AppColors.danger,
  //                         label: 'Jarak ke kantor',
  //                         value: '${_distanceMeters.toStringAsFixed(0)} m  '
  //                             '(radius ${_officeRadiusMeters.toInt()} m)',
  //                       ),
  //                       const SizedBox(height: 6),
  //                       _InfoRow(
  //                         icon: Icons.place_rounded,
  //                         color: AppColors.slate700,
  //                         label: 'Lokasi saat ini',
  //                         value: _currentAddress,
  //                       ),
  //                     ],
  //                   ),
  //                 ),

  //                 if (!inRange) ...[
  //                   const SizedBox(height: 10),
  //                   Container(
  //                     padding: const EdgeInsets.all(10),
  //                     decoration: BoxDecoration(
  //                       color: AppColors.danger.withOpacity(0.07),
  //                       borderRadius: BorderRadius.circular(10),
  //                       border: Border.all(
  //                           color: AppColors.danger.withOpacity(0.2)),
  //                     ),
  //                     child: Text(
  //                       'Kamu berada di luar radius kantor. Foto ulang dari '
  //                       'lokasi yang benar, atau hubungi HRD jika ini kesalahan.',
  //                       style: GoogleFonts.inter(
  //                           fontSize: 11,
  //                           color: AppColors.danger,
  //                           fontWeight: FontWeight.w500),
  //                       textAlign: TextAlign.center,
  //                     ),
  //                   ),
  //                 ],

  //                 const SizedBox(height: 18),
  //                 Row(
  //                   children: [
  //                     Expanded(
  //                       child: OutlinedButton.icon(
  //                         onPressed: _retake,
  //                         icon: const Icon(Icons.replay_rounded, size: 16),
  //                         label: const Text('Foto Ulang'),
  //                         style: OutlinedButton.styleFrom(
  //                           padding: const EdgeInsets.symmetric(vertical: 12),
  //                           side: BorderSide(color: AppColors.slate300),
  //                           foregroundColor: AppColors.slate700,
  //                           shape: RoundedRectangleBorder(
  //                               borderRadius: BorderRadius.circular(12)),
  //                         ),
  //                       ),
  //                     ),
  //                     const SizedBox(width: 10),
  //                     Expanded(
  //                       child: ElevatedButton.icon(
  //                         onPressed: inRange ? _confirm : null,
  //                         icon: const Icon(Icons.check_rounded, size: 16),
  //                         label: Text(
  //                           inRange ? 'Konfirmasi' : 'Di Luar Area',
  //                           style: const TextStyle(fontSize: 13),
  //                         ),
  //                         style: ElevatedButton.styleFrom(
  //                           backgroundColor:
  //                               inRange ? _actionColor : AppColors.slate300,
  //                           foregroundColor: Colors.white,
  //                           padding: const EdgeInsets.symmetric(vertical: 12),
  //                           shape: RoundedRectangleBorder(
  //                               borderRadius: BorderRadius.circular(12)),
  //                           elevation: 0,
  //                         ),
  //                       ),
  //                     ),
  //                   ],
  //                 ),
  //               ],
  //             ),
  //           ),
  //         ),
  //       ),
  //     ),
  //   );
  // }
  Widget _buildConfirmOverlay() {
  final inRange = !_locationAlarm;

  return Positioned.fill(
    child: Container(
      color: Colors.black.withOpacity(0.74),
      child: Center(
        child: ScaleTransition(
          scale: _resultScale,
          child: Container(
            // Menggunakan constraints maksimum agar dialog tidak terlalu melar di layar tablet/lebar
            constraints: const BoxConstraints(maxWidth: 550),
            margin: const EdgeInsets.symmetric(horizontal: 20),
            padding: const EdgeInsets.all(20), // Sedikit diperkecil dari 24 agar hemat ruang
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
            ),
            child: IntrinsicHeight( // SINKRONISASI TINGGI: Memaksa tinggi kiri dan kanan sama besar
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch, // Mengisi ruang vertikal secara seimbang
                children: [
                  // ── BAGIAN KIRI: Preview foto yang diambil ──
                  if (_capturedFile != null) ...[
                    Expanded(
                      flex: 4,
                      child: Center( // <── KUNCINYA: Menahan agar AspectRatio tidak dipaksa stretch vertikal
                        child: AspectRatio(
                          aspectRatio: 3 / 5, // Mengunci rasio foto HP portrait biar tidak kemolo/panjang
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: kIsWeb
                                ? Image.network(
                                    _capturedFile!.path,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => _errorContainer(),
                                  )
                                : Image.file(
                                    File(_capturedFile!.path),
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => _errorContainer(),
                                  ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                  ],

                  // ── BAGIAN KANAN: Keterangan & Action Buttons ──
                  Expanded(
                    flex: 5,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      // Menggunakan MainAxisAlignment.spaceBetween jika ingin tombol selalu presisi di bawah sejajar foto
                      mainAxisAlignment: MainAxisAlignment.spaceBetween, 
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Kelompok Informasi Atas
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Icon hasil
                            Container(
                              width: 48, // Diperkecil dari 56 agar lebih hemat space vertikal
                              height: 48,
                              decoration: BoxDecoration(
                                color: inRange
                                    ? AppColors.brandLime.withOpacity(0.15)
                                    : AppColors.danger.withOpacity(0.1),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                inRange
                                    ? Icons.check_circle_rounded
                                    : Icons.location_off_rounded,
                                color: inRange
                                    ? AppColors.brandLimeDark
                                    : AppColors.danger,
                                size: 28,
                              ),
                            ),
                            const SizedBox(height: 8),

                            Text(
                              inRange
                                  ? (_gpsFailed
                                      ? 'Foto Siap Dikirim'
                                      : 'Foto & Lokasi Terverifikasi')
                                  : 'Di Luar Area Kantor',
                              style: GoogleFonts.inter(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.slate900),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),

                            // Detail box
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: AppColors.slate50,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _InfoRow(
                                    icon: Icons.access_time_rounded,
                                    color: AppColors.brandNavy,
                                    label: 'Waktu',
                                    value: _fmtTime(_now),
                                  ),
                                  const SizedBox(height: 6),
                                  _InfoRow(
                                    icon: Icons.location_on_rounded,
                                    color: inRange
                                        ? AppColors.brandLimeDark
                                        : AppColors.danger,
                                    label: 'Jarak',
                                    value: '${_distanceMeters.toStringAsFixed(0)}m (r:${_officeRadiusMeters.toInt()}m)',
                                  ),
                                  const SizedBox(height: 6),
                                  _InfoRow(
                                    icon: Icons.place_rounded,
                                    color: AppColors.slate700,
                                    label: 'Lokasi',
                                    value: _currentAddress,
                                  ),
                                ],
                              ),
                            ),

                            if (!inRange) ...[
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: AppColors.danger.withOpacity(0.07),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: AppColors.danger.withOpacity(0.2)),
                                ),
                                child: Text(
                                  'Anda di luar radius kantor. Silakan foto ulang.',
                                  style: GoogleFonts.inter(
                                      fontSize: 10,
                                      color: AppColors.danger,
                                      fontWeight: FontWeight.w500),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ],
                          ],
                        ),
                        
                        const SizedBox(height: 12),
                        
                        // Tombol Action (Dibuat Row berdampingan agar hemat space vertikal)
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: _retake,
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                  side: BorderSide(color: AppColors.slate300),
                                  foregroundColor: AppColors.slate700,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                ),
                                child: const Icon(Icons.replay_rounded, size: 16),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2, // Tombol konfirmasi dibuat lebih lebar
                              child: ElevatedButton.icon(
                                onPressed: _canConfirm ? _confirm : null,
                                icon: const Icon(Icons.check_rounded, size: 16),
                                label: Text(
                                  _canConfirm ? 'Konfirmasi' : 'Di Luar Area',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: inRange
                                      ? _actionColor
                                      : AppColors.slate300,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                  elevation: 0,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
}

// ── Info Row ────────────────────────────────────────────────────────
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label, value;

  const _InfoRow({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 14),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: GoogleFonts.inter(
                      fontSize: 9,
                      fontWeight: FontWeight.w600,
                      color: AppColors.slate400,
                      letterSpacing: 0.5)),
              Text(value,
                  style: GoogleFonts.inter(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.slate800)),
            ],
          ),
        ),
      ],
    );
  }
}
