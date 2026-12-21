import 'dart:async';
import 'slip_deep_link.dart';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'notification_menu_hints.dart';
import 'notification_service.dart';
import 'session_service.dart';

/// Notifikasi NYATA di HP (status bar / notification tray), bukan sekadar
/// daftar di dalam app.
///
/// Sebelum ini seluruh "fitur notifikasi" app hanya berupa layar daftar yang
/// menarik `GET /notifications` — staff baru tahu dokumennya ditolak kalau ia
/// kebetulan membuka menu Notifikasi. Sekarang setiap notifikasi (dari
/// backend maupun yang dibangkitkan app sendiri, mis. batas lembur terlewat)
/// dimunculkan sebagai notifikasi sistem yang berbunyi & terlihat di layar
/// kunci.
///
/// TRANSPORT: paket ini menampilkan notifikasi LOKAL. Backend Hadir-In belum
/// punya infrastruktur FCM (tidak ada kolom device token maupun pengirim
/// server-side — lihat `src/routes/mobile/notifications.ts`), jadi
/// pengirimannya dipicu app: [NotificationCenter] menarik daftar notifikasi
/// secara berkala/saat app dibuka lalu memunculkan yang belum pernah
/// ditampilkan. Begitu backend punya FCM, cukup panggil [show] dari handler
/// pesan FCM — sisa app tidak perlu berubah.
class PushNotificationService {
  const PushNotificationService._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;
  static bool _permissionGranted = false;

  /// Dipanggil saat notifikasi diketuk — diisi [MainScreen] supaya ketukan
  /// membuka layar Notifikasi, bukan sekadar membuka app di tab terakhir.
  static void Function(String? payload)? onNotificationTap;

  /// Saluran notifikasi umum (persetujuan cuti, dokumen, gaji, dst).
  /// Android 8+ menyimpan suara/getar di SALURAN, bukan per notifikasi, jadi
  /// tiap mode "Notifikasi Suara" (Sound/Vibration/Silent) punya saluran
  /// sendiri -- id berakhiran mode ([NotificationDelivery.channelSuffix]).
  static AndroidNotificationChannel _generalChannel(NotificationDelivery d) =>
      AndroidNotificationChannel(
        'hadirin_umum${d.channelSuffix}',
        'Notifikasi Hadir-In (${d.modeLabel})',
        description:
            'Pemberitahuan persetujuan cuti, status dokumen, gaji, dan info lain.',
        importance: Importance.high,
        playSound: d.playSound,
        enableVibration: d.vibrate,
      );

  /// Saluran absensi — peringatan yang harus segera dilihat staff (batas
  /// lembur terlewat, lupa check-out). Dipisah supaya staff bisa mematikan
  /// notifikasi umum tanpa ikut mematikan peringatan absensi.
  static AndroidNotificationChannel _attendanceChannel(
          NotificationDelivery d) =>
      AndroidNotificationChannel(
        'hadirin_absensi${d.channelSuffix}',
        'Pengingat Absensi (${d.modeLabel})',
        description:
            'Pengingat absen pulang, batas maksimal lembur, dan istirahat yang belum '
            'ditutup.',
        importance: Importance.max,
        playSound: d.playSound,
        enableVibration: d.vibrate,
      );

  static bool get isInitialized => _initialized;
  static bool get permissionGranted => _permissionGranted;

  /// Siapkan plugin + minta izin notifikasi. Aman dipanggil berkali-kali.
  ///
  /// Kegagalan di sini TIDAK PERNAH dilempar keluar: app harus tetap jalan di
  /// perangkat yang notifikasinya dimatikan pengguna.
  static Future<void> init() async {
    if (_initialized) return;
    try {
      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      const ios = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );

      await _plugin.initialize(
        const InitializationSettings(android: android, iOS: ios),
        onDidReceiveNotificationResponse: (response) =>
            onNotificationTap?.call(response.payload),
      );

      final androidImpl = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        for (final mode in NotificationDelivery.modes) {
          final d = NotificationDelivery.decide(
              enabled: true, soundMode: mode, attendanceAlert: false);
          await androidImpl.createNotificationChannel(_generalChannel(d));
          await androidImpl.createNotificationChannel(_attendanceChannel(d));
        }
      }

      _initialized = true;
      await requestPermission();
    } catch (e) {
      debugPrint('[push] init gagal: $e');
    }
  }

  /// Minta izin notifikasi (Android 13+ & iOS). Di Android ≤12 izinnya
  /// otomatis ada, jadi langsung dianggap diberikan.
  static Future<bool> requestPermission() async {
    try {
      if (Platform.isAndroid) {
        final impl = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final granted = await impl?.requestNotificationsPermission();
        _permissionGranted = granted ?? true;
      } else if (Platform.isIOS) {
        final impl = _plugin.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>();
        final granted = await impl?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        _permissionGranted = granted ?? false;
      } else {
        _permissionGranted = false;
      }
    } catch (e) {
      debugPrint('[push] minta izin gagal: $e');
      _permissionGranted = false;
    }
    return _permissionGranted;
  }

  /// Munculkan satu notifikasi di HP.
  ///
  /// [attendanceAlert] memilih saluran prioritas tinggi (batas lembur, lupa
  /// check-out) yang tetap lolos walau staff mematikan notifikasi umum.
  static Future<void> show({
    required int id,
    required String title,
    required String body,
    String? payload,
    bool attendanceAlert = false,
  }) async {
    if (!_initialized) await init();
    if (!_initialized) return;

    // Pengaturan staff di tab Akun (F7): sakelar "Notifikasi" dan mode
    // "Notifikasi Suara". Berlaku juga untuk push FCM karena semuanya lewat
    // sini. Peringatan absensi tetap tampil walau sakelar mati (lihat
    // [NotificationDelivery.decide]).
    NotificationDelivery delivery;
    try {
      delivery = NotificationDelivery.decide(
        enabled: await SessionService.getNotifEnabled(),
        soundMode: await SessionService.getSoundNotifMode(),
        attendanceAlert: attendanceAlert,
      );
    } catch (_) {
      delivery = NotificationDelivery.decide(
          enabled: true, soundMode: 'Sound', attendanceAlert: attendanceAlert);
    }
    if (!delivery.show) return;

    final channel = attendanceAlert
        ? _attendanceChannel(delivery)
        : _generalChannel(delivery);
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        channel.id,
        channel.name,
        channelDescription: channel.description,
        importance: channel.importance,
        priority: attendanceAlert ? Priority.max : Priority.high,
        // Teks notifikasi Hadir-In panjang (isinya menyebut alasan penolakan
        // + menu tujuan). Tanpa BigTextStyle, Android memotongnya di satu
        // baris dan justru bagian "buka menu ..." yang hilang.
        styleInformation: BigTextStyleInformation(body),
        ticker: title,
        playSound: delivery.playSound,
        enableVibration: delivery.vibrate,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: delivery.playSound,
      ),
    );

    try {
      await _plugin.show(id, title, body, details, payload: payload);
    } catch (e) {
      debugPrint('[push] show gagal: $e');
    }
  }

  /// Id notifikasi yang stabil untuk sebuah kunci (mis. id notifikasi
  /// backend). Android memakai int 32-bit, jadi hash-nya dipangkas.
  static int idFor(String key) => key.hashCode & 0x7fffffff;

  /// Bersihkan semua notifikasi app ini — dipakai saat logout supaya
  /// notifikasi staff sebelumnya tidak tertinggal di HP.
  static Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }
}

/// Keputusan murni: tampilkan atau tidak, dan bersuara/getar atau tidak,
/// dari pengaturan staff. Dipisah supaya bisa dites tanpa plugin.
class NotificationDelivery {
  final bool show;
  final bool playSound;
  final bool vibrate;
  final String mode;

  const NotificationDelivery(
      {required this.show,
      required this.playSound,
      required this.vibrate,
      required this.mode});

  static const modes = ['Sound', 'Vibration', 'Silent'];

  String get channelSuffix => '_${mode.toLowerCase()}';
  String get modeLabel => mode;

  /// - `enabled == false` menyembunyikan notifikasi UMUM; peringatan absensi
  ///   ([attendanceAlert]: batas lembur, lupa check-out) tetap tampil karena
  ///   salurannya memang dipisah agar tidak ikut mati.
  /// - Mode: Sound = suara + getar, Vibration = getar saja, Silent = hening.
  ///   Nilai tak dikenal diperlakukan sebagai Sound.
  static NotificationDelivery decide({
    required bool enabled,
    required String soundMode,
    required bool attendanceAlert,
  }) {
    final mode = modes.contains(soundMode) ? soundMode : 'Sound';
    return NotificationDelivery(
      show: enabled || attendanceAlert,
      playSound: mode == 'Sound',
      vibrate: mode != 'Silent',
      mode: mode,
    );
  }
}

/// Satu pintu untuk MEMUNCULKAN notifikasi ke HP staff.
///
/// Dua sumber:
///   1. Notifikasi backend — ditarik [syncFromServer] lalu ditampilkan sekali
///      saja per id (penanda "sudah pernah ditampilkan" disimpan lokal).
///   2. Peringatan yang dibangkitkan app sendiri ([alertOnce]) — batas
///      maksimal lembur terlewat, istirahat belum ditutup, belum check-out.
///      Ini tidak ada di backend, jadi tidak mungkin datang dari
///      `GET /notifications`.
///
/// Semua teks yang keluar dari sini lewat [NotificationMenuHints.withHint],
/// jadi staff selalu diberi tahu MENU MANA yang harus dibuka.
class NotificationCenter {
  const NotificationCenter._();

  /// Jumlah notifikasi server yang belum dibaca staff -- sumber titik merah
  /// lonceng di Home. Diperbarui tiap penarikan ([syncFromServer]) dan oleh
  /// layar Notifikasi saat memuat/menandai dibaca. 0 = tidak ada titik.
  static final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  static const _seenKey = 'notif_shown_ids';
  static const _localAlertPrefix = 'notif_local_alert_';

  /// Batas jumlah id yang diingat. Cukup besar untuk menampung 50 notifikasi
  /// yang dikembalikan backend beberapa kali, cukup kecil supaya
  /// SharedPreferences tidak tumbuh tanpa batas.
  static const _maxSeen = 200;

  /// Batas notifikasi yang dimunculkan pada sinkronisasi PERTAMA setelah
  /// login/instal.
  static const _firstRunLimit = 5;

  /// Notifikasi backend yang belum pernah dimunculkan → tampilkan di HP.
  ///
  /// Mengembalikan `unreadCount` terbaru supaya pemanggil bisa sekalian
  /// memperbarui badge, atau null bila gagal (mis. jaringan mati).
  /// Best-effort: tidak pernah melempar.
  /// [prefetched] menghindari penarikan HTTP kedua: `MainScreen` sudah
  /// menarik daftar notifikasi tiap 45 detik untuk banner in-app, dan hasil
  /// yang sama itu diserahkan ke sini alih-alih memukul endpoint yang sama
  /// dua kali dengan jadwal berbeda.
  static Future<int?> syncFromServer({NotificationResult? prefetched}) async {
    try {
      final result = prefetched ?? await NotificationService.myNotifications();
      unreadCount.value = result.unreadCount;

      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getStringList(_seenKey) ?? const <String>[];
      final seenSet = seen.toSet();

      // Pertama kali dipasang/login, `seen` kosong sementara backend bisa
      // punya puluhan notifikasi lama. Memunculkan semuanya sekaligus akan
      // membanjiri status bar HP dengan kabar berbulan-bulan lalu, jadi
      // angkatan pertama dibatasi: hanya yang BELUM DIBACA dan masih baru
      // (24 jam terakhir), maksimal [_firstRunLimit] buah. Sisanya cukup
      // didaftarkan sebagai "sudah dilihat" — semuanya tetap ada di layar
      // Notifikasi di dalam app.
      final firstRun = seen.isEmpty;

      // Dari yang paling lama ke paling baru, supaya urutan di tray HP sama
      // dengan urutan kejadiannya.
      final fresh = result.items
          .where((n) => n.id.isNotEmpty && !seenSet.contains(n.id))
          .toList()
          .reversed
          .toList();

      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      var shownOnFirstRun = 0;

      for (final n in fresh) {
        // Yang sudah dibaca staff (mis. lewat web admin) tidak perlu
        // dimunculkan lagi sebagai notifikasi baru.
        if (n.isRead) continue;
        if (firstRun) {
          if (n.createdAt.isBefore(cutoff)) continue;
          if (shownOnFirstRun >= _firstRunLimit) continue;
          shownOnFirstRun++;
        }
        await PushNotificationService.show(
          id: PushNotificationService.idFor(n.id),
          title: n.title,
          body: NotificationMenuHints.withHint(
            n.message,
            n.rawType,
            title: n.title,
          ),
          // rawType ikut dibawa: saat notifikasi ini diketuk (bisa
          // berjam-jam kemudian, setelah app ditutup) objek AppNotification-
          // nya sudah tidak ada, sementara tujuan deep-link-nya diturunkan
          // dari rawType — lihat `MainScreen._handleNotificationTap`.
          payload: SlipDeepLink.buildPayload(n.rawType, n.id,
              slipId: SlipDeepLink.slipIdFrom(metadata: n.metadata)),
          attendanceAlert: n.rawType.startsWith('attendance'),
        );
      }

      final updated = <String>[...fresh.map((n) => n.id), ...seen];
      await prefs.setStringList(
        _seenKey,
        updated.length > _maxSeen ? updated.sublist(0, _maxSeen) : updated,
      );

      return result.unreadCount;
    } catch (e) {
      debugPrint('[notif-center] sync gagal: $e');
      return null;
    }
  }

  /// Peringatan lokal yang hanya boleh muncul SEKALI per [key] per hari.
  ///
  /// Kenapa dikunci per hari: pemanggilnya adalah pemeriksa yang berjalan
  /// tiap detik/menit (timer home, resume app). Tanpa kunci ini, "batas
  /// maksimal lembur sudah lewat" akan muncul berulang-ulang sampai staff
  /// check-out.
  static Future<void> alertOnce({
    required String key,
    required String title,
    required String body,
    String type = 'attendance_reminder',
    DateTime? day,
  }) async {
    try {
      final d = day ?? DateTime.now();
      final stamp = '${d.year}-${d.month}-${d.day}';
      final prefs = await SharedPreferences.getInstance();
      final prefsKey = '$_localAlertPrefix$key';
      if (prefs.getString(prefsKey) == stamp) return;
      await prefs.setString(prefsKey, stamp);

      await PushNotificationService.show(
        id: PushNotificationService.idFor('local:$key'),
        title: title,
        body: NotificationMenuHints.withHint(body, type, title: title),
        payload: 'local:$key',
        attendanceAlert: true,
      );
    } catch (e) {
      debugPrint('[notif-center] alertOnce gagal: $e');
    }
  }

  /// Tandai satu notifikasi backend sebagai SUDAH dimunculkan di HP ini,
  /// tanpa memunculkannya.
  ///
  /// Dipakai jalur push FCM: saat app di-background/ditutup, notifikasinya
  /// ditampilkan Android sendiri dari payload push — [syncFromServer] tidak
  /// terlibat sama sekali dan karenanya tidak tahu apa-apa. Tanpa penanda ini
  /// polling berikutnya akan memunculkan ULANG notifikasi yang barusan sudah
  /// dilihat staff di tray.
  static Future<void> markShown(String id) async {
    if (id.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getStringList(_seenKey) ?? const <String>[];
      if (seen.contains(id)) return;
      final updated = <String>[id, ...seen];
      await prefs.setStringList(
        _seenKey,
        updated.length > _maxSeen ? updated.sublist(0, _maxSeen) : updated,
      );
    } catch (e) {
      debugPrint('[notif-center] markShown gagal: $e');
    }
  }

  /// Sudah pernah ditampilkan sebagai notifikasi HP? (lewat [syncFromServer]
  /// ATAU [markShown]).
  ///
  /// 2026-09-08 (Fase 1.1) — dipakai `MainScreen`'s banner in-app (SnackBar)
  /// SEBELUM ia memunculkan banner untuk notifikasi hasil polling: banner
  /// dan push FCM tadinya punya penanda "sudah dilihat" masing-masing yang
  /// tidak saling kenal (banner punya `_seenNotifIds` in-memory sendiri di
  /// `MainScreen`), jadi satu kejadian bisa tampil DUA kali sekaligus saat
  /// app dibuka — sekali notifikasi tray dari FCM (foreground listener
  /// `FcmService.onMessage` sudah memanggil [markShown]), sekali lagi
  /// banner dari polling. Sekarang banner ikut mengecek penanda yang SAMA.
  static Future<bool> isShown(String id) async {
    if (id.isEmpty) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getStringList(_seenKey) ?? const <String>[];
      return seen.contains(id);
    } catch (e) {
      debugPrint('[notif-center] isShown gagal: $e');
      return false;
    }
  }

  /// Lupakan semua penanda — dipakai saat logout supaya staff berikutnya di
  /// HP yang sama tidak kehilangan notifikasinya (id staff lain).
  static Future<void> reset() async {
    unreadCount.value = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_seenKey);
      for (final k in prefs.getKeys().toList()) {
        if (k.startsWith(_localAlertPrefix)) await prefs.remove(k);
      }
      await PushNotificationService.cancelAll();
    } catch (_) {}
  }

}
