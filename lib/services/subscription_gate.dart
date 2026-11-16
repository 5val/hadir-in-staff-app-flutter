import 'package:flutter/material.dart';

import '../models/subscription_info.dart';
import '../screens/subscription_blocked_screen.dart';
import 'api_client.dart';
import 'session_expiry.dart';

/// Penanganan global gerbang langganan/akun (Sprint 4 Fase 1, 2026-11-16).
///
/// Status office dari backend: active | read_only (H+1..H+3) | locked
/// (H+4..H+33) | archived (>= H+34). Pola mengikuti [SessionExpiry]:
/// [ApiClient] memanggil [handle] sekali per 403 ber-`code`.
///
///  * LOCKED / ARCHIVED / STAFF_SUSPENDED -> layar penuh
///    [SubscriptionBlockedScreen] (satu navigasi walau banyak request
///    bersamaan; kejadian berikutnya hanya menyegarkan isinya).
///  * READ_ONLY -> TIDAK menavigasi. Mode baca saja: [readOnly] menyala (Home,
///    Cuti & Izin, FAB ikut menonaktifkan aksi tulis) dan satu pemberitahuan
///    jelas ditampilkan (dedup).
///
/// [readOnly] juga diisi proaktif dari profil (`office.subscriptionStatus`),
/// sehingga request tulis TIDAK dikirim sama sekali saat read_only — lihat
/// [blocksWrite] yang dipakai [ApiClient].
class SubscriptionGate {
  SubscriptionGate._();

  static const readOnlyTitle = 'Langganan perusahaan berakhir — mode baca saja';
  static const readOnlyDetail =
      'Absensi dan pengajuan dinonaktifkan sampai langganan diperpanjang. '
      'Anda masih bisa melihat data dan slip gaji. Hubungi admin perusahaan Anda.';

  /// Pesan tunggal yang muncul saat aksi tulis ditolak/diblok.
  static const readOnlyMessage =
      'Langganan perusahaan berakhir — mode baca saja. '
      'Aksi ini dinonaktifkan sampai langganan diperpanjang.';

  /// true = office berstatus read_only (dari profil atau 403 gerbang).
  static final ValueNotifier<bool> readOnly = ValueNotifier<bool>(false);
  static bool get isReadOnly => readOnly.value;

  /// Kontak agent dari profil (untuk banner / info tambahan).
  static SubscriptionKontak? kontak;

  /// Isi layar terkunci yang terbaru; layar mendengarkannya.
  static final ValueNotifier<SubscriptionBlock?> blocked =
      ValueNotifier<SubscriptionBlock?>(null);

  /// Dapat diganti di test.
  static void Function(SubscriptionBlock block) navigateToBlocked =
      _defaultNavigateToBlocked;
  static void Function(String message) showReadOnlyNotice =
      _defaultShowReadOnlyNotice;

  static bool _blockedShown = false;
  static bool _suppressed = false;
  static DateTime? _lastNotice;

  /// Jeda minimum antar-pemberitahuan read_only (dedup).
  static const noticeCooldown = Duration(seconds: 5);

  /// Pemanggil: [ApiClient] untuk 403 ber-`code`.
  static void handle(ApiException e) {
    if (_suppressed) return;
    final code = e.code;
    if (code == SubscriptionCodes.readOnly) {
      readOnly.value = true;
      final now = DateTime.now();
      final last = _lastNotice;
      if (last == null || now.difference(last) >= noticeCooldown) {
        _lastNotice = now;
        showReadOnlyNotice(readOnlyMessage);
      }
      return;
    }
    if (!SubscriptionCodes.isBlocking(code)) return;

    final block = SubscriptionBlock(
      code: code!,
      serverMessage: e.message,
      kontak: e.kontak,
      subscriptionEnd: e.subscriptionEnd,
    );
    blocked.value = block;
    if (_blockedShown) return; // dedup: satu navigasi saja
    _blockedShown = true;
    navigateToBlocked(block);
  }

  /// Dipanggil layar terkunci saat ditutup (dispose) — gerbang boleh
  /// menavigasi lagi untuk kejadian berikutnya.
  static void blockedScreenClosed() {
    _blockedShown = false;
  }

  /// Jalankan [action] (mis. logout) sambil mengabaikan 403 gerbang susulan:
  /// logout memanggil DELETE fcm-token yang ikut 403 saat office terkunci.
  static Future<T> runSuppressed<T>(Future<T> Function() action) async {
    _suppressed = true;
    try {
      return await action();
    } finally {
      _suppressed = false;
    }
  }

  /// Sinkronkan dari profil (`office.subscriptionStatus`). Status tak dikenal
  /// / hilang (server lama) dianggap active (fail-open; server tetap menolak).
  static void syncFromProfile({String? status, SubscriptionKontak? kontak}) {
    SubscriptionGate.kontak = kontak;
    readOnly.value = status == 'read_only';
    if (!readOnly.value) _lastNotice = null;
  }

  /// Bersihkan saat logout.
  static void reset() {
    readOnly.value = false;
    kontak = null;
    blocked.value = null;
    _lastNotice = null;
  }

  /// Hanya untuk test.
  static void resetForTest() {
    reset();
    _blockedShown = false;
    _suppressed = false;
    navigateToBlocked = _defaultNavigateToBlocked;
    showReadOnlyNotice = _defaultShowReadOnlyNotice;
  }

  /// Tulis yang tetap diizinkan server saat read_only: fcm-token (agar logout
  /// jalan), tandai-dibaca notifikasi, tandai-dibaca popup log, dan
  /// auto-checkout (menutup sesi absen yang menggantung; keputusan 2026-11-16).
  static final RegExp _allowedWhileReadOnly = RegExp(
      r'/(fcm-token|attendance/auto-checkout|notifications/(read-all|[^/]+/read)|logs/(read-all|[^/]+/read))/?$');

  static bool isWriteAllowedWhileReadOnly(String path) =>
      _allowedWhileReadOnly.hasMatch(path);

  /// true bila request tulis ke [path] tidak boleh dikirim sekarang.
  static bool blocksWrite(String path) =>
      isReadOnly && !isWriteAllowedWhileReadOnly(path);

  /// Exception untuk aksi tulis yang diblok di sisi app (tanpa ke server).
  static ApiException readOnlyException() => ApiException(
        readOnlyMessage,
        statusCode: 403,
        code: SubscriptionCodes.readOnly,
        subscriptionStatus: 'read_only',
      );

  // ── default UI ─────────────────────────────────────────────────

  static void _defaultNavigateToBlocked(SubscriptionBlock block) {
    final nav = SessionExpiry.navigatorKey.currentState;
    if (nav == null) {
      _blockedShown = false;
      return;
    }
    nav.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const SubscriptionBlockedScreen()),
      (r) => false,
    );
  }

  static void _defaultShowReadOnlyNotice(String message) {
    SessionExpiry.messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 5),
      ));
  }
}
