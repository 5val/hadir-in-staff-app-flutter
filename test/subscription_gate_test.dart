import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/models/models.dart';
import 'package:hadirin_staff_app/models/subscription_info.dart';
import 'package:hadirin_staff_app/screens/subscription_blocked_screen.dart';
import 'package:hadirin_staff_app/services/api_client.dart';
import 'package:hadirin_staff_app/services/auth_service.dart';
import 'package:hadirin_staff_app/services/session_expiry.dart';
import 'package:hadirin_staff_app/services/session_service.dart';
import 'package:hadirin_staff_app/services/subscription_gate.dart';
import 'package:hadirin_staff_app/widgets/read_only_banner.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sprint 4 Fase 1: gerbang langganan di /api/mobile/* (read_only / locked /
/// archived / STAFF_SUSPENDED).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<SubscriptionBlock> navs;
  late List<String> notices;
  late int sessionNavs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await SessionService.saveToken('jwt-aktif');
    SubscriptionGate.resetForTest();
    navs = [];
    notices = [];
    sessionNavs = 0;
    SubscriptionGate.navigateToBlocked = navs.add;
    SubscriptionGate.showReadOnlyNotice = notices.add;
    SessionExpiry.navigateToLogin = () => sessionNavs++;
  });

  tearDown(() {
    SubscriptionGate.resetForTest();
    SessionExpiry.navigateToLogin = () {};
  });

  String body(String code, {Map<String, dynamic>? kontak}) {
    final k = kontak == null
        ? ''
        : ',"kontak":{${kontak.entries.map((e) => '"${e.key}":"${e.value}"').join(',')}}';
    return '{"success":false,"error":"pesan server","code":"$code",'
        '"subscriptionStatus":"x","subscriptionEnd":"2026-11-01T00:00:00.000Z"$k}';
  }

  Future<ApiException?> call(http.Response res,
      {Future<ApiResponse> Function()? fn, bool auth = true}) {
    final client = MockClient((_) async => res);
    return http.runWithClient(() async {
      try {
        await (fn ?? () => ApiClient.instance.get('/mobile/x', auth: auth))();
        return null;
      } on ApiException catch (e) {
        return e;
      }
    }, () => client);
  }

  group('parsing 403 ber-code', () {
    test('LOCKED: code, kontak, status, end terbaca', () async {
      final e = await call(http.Response(
          body('SUBSCRIPTION_LOCKED',
              kontak: {'nama': 'Budi', 'wa': '0812', 'email': 'a@b.id'}),
          403));
      expect(e!.code, 'SUBSCRIPTION_LOCKED');
      expect(e.isSubscriptionBlocking, isTrue);
      expect(e.kontak!.nama, 'Budi');
      expect(e.kontak!.wa, '0812');
      expect(e.kontak!.email, 'a@b.id');
      expect(e.subscriptionEnd, startsWith('2026-11-01'));
      expect(e.message, 'pesan server');
    });

    test('kontak kosong / tanpa kontak -> isEmpty / null', () async {
      final e = await call(http.Response(body('STAFF_SUSPENDED'), 403));
      expect(e!.code, 'STAFF_SUSPENDED');
      expect(e.kontak, isNull);
      final e2 = await call(
          http.Response(body('SUBSCRIPTION_ARCHIVED', kontak: {}), 403));
      expect(e2!.kontak!.isEmpty, isTrue);
    });

    test('403 tanpa code (tidak berwenang) tetap error biasa', () async {
      final e = await call(
          http.Response('{"success":false,"error":"Tidak berwenang"}', 403));
      expect(e!.code, isNull);
      expect(e.isSubscriptionGate, isFalse);
      expect(navs, isEmpty);
      expect(notices, isEmpty);
      expect(SubscriptionGate.isReadOnly, isFalse);
    });

    test('code tak dikenal diabaikan', () async {
      final e = await call(http.Response(body('LAINNYA'), 403));
      expect(e!.code, isNull);
      expect(navs, isEmpty);
    });

    test('code pada status non-403 diabaikan', () async {
      final e = await call(http.Response(body('SUBSCRIPTION_LOCKED'), 400));
      expect(e!.code, isNull);
      expect(navs, isEmpty);
    });
  });

  group('handler global', () {
    test('LOCKED / ARCHIVED / SUSPENDED -> navigasi ke layar terkunci',
        () async {
      for (final code in [
        'SUBSCRIPTION_LOCKED',
        'SUBSCRIPTION_ARCHIVED',
        'STAFF_SUSPENDED'
      ]) {
        SubscriptionGate.resetForTest();
        navs = [];
        SubscriptionGate.navigateToBlocked = navs.add;
        await call(http.Response(body(code), 403));
        expect(navs.length, 1, reason: code);
        expect(navs.single.code, code);
      }
      expect(sessionNavs, 0); // bukan logout 401
      expect(await SessionService.getToken(), 'jwt-aktif'); // sesi dipertahankan
    });

    test('banyak request bersamaan -> satu navigasi', () async {
      final client = MockClient(
          (_) async => http.Response(body('SUBSCRIPTION_LOCKED'), 403));
      await http.runWithClient(() async {
        await Future.wait([
          for (var i = 0; i < 5; i++)
            ApiClient.instance.get('/mobile/x').then((_) {}, onError: (_) {}),
        ]);
      }, () => client);
      expect(navs.length, 1);
    });

    test('login ditolak (auth:false) juga menavigasi', () async {
      await call(http.Response(body('SUBSCRIPTION_ARCHIVED'), 403),
          fn: () => ApiClient.instance
              .post('/mobile/auth/staff/login-passcode', auth: false));
      expect(navs.length, 1);
    });

    test('READ_ONLY: tidak menavigasi, notice sekali (dedup), flag menyala',
        () async {
      final res = http.Response(body('SUBSCRIPTION_READ_ONLY'), 403);
      await call(res);
      await call(res);
      expect(navs, isEmpty);
      expect(notices.length, 1);
      expect(notices.single, contains('mode baca saja'));
      expect(SubscriptionGate.isReadOnly, isTrue);
    });

    test('runSuppressed mengabaikan 403 susulan (mis. saat logout)', () async {
      await SubscriptionGate.runSuppressed(() async {
        await call(http.Response(body('SUBSCRIPTION_LOCKED'), 403));
      });
      expect(navs, isEmpty);
    });
  });

  group('read_only proaktif', () {
    test('tulis tidak dikirim ke server saat read_only', () async {
      SubscriptionGate.syncFromProfile(status: 'read_only');
      var hits = 0;
      final client = MockClient((_) async {
        hits++;
        return http.Response('{"success":true,"data":{}}', 200);
      });
      final e = await http.runWithClient(() async {
        try {
          await ApiClient.instance
              .post('/mobile/staff/s1/attendance/check-in');
          return null;
        } on ApiException catch (e) {
          return e;
        }
      }, () => client);
      expect(e!.code, SubscriptionCodes.readOnly);
      expect(hits, 0);
    });

    test('GET dan allowlist (fcm-token, tandai-dibaca, auto-checkout) tetap jalan',
        () async {
      SubscriptionGate.syncFromProfile(status: 'read_only');
      var hits = 0;
      final client = MockClient((_) async {
        hits++;
        return http.Response('{"success":true,"data":{}}', 200);
      });
      await http.runWithClient(() async {
        await ApiClient.instance.get('/mobile/staff/s1/profile');
        await ApiClient.instance.delete('/mobile/staff/s1/fcm-token');
        await ApiClient.instance.post('/mobile/staff/s1/fcm-token');
        await ApiClient.instance.patch('/mobile/staff/s1/notifications/read-all');
        await ApiClient.instance.patch('/mobile/staff/s1/notifications/n1/read');
        await ApiClient.instance.patch('/mobile/staff/s1/logs/l1/read');
        await ApiClient.instance.post('/mobile/staff/s1/attendance/auto-checkout');
      }, () => client);
      expect(hits, 7);
    });

    test('tulis lain diblok: cuti, lembur, rekening, slip, break, check-out',
        () {
      SubscriptionGate.syncFromProfile(status: 'read_only');
      for (final p in [
        '/mobile/staff/s1/leave',
        '/mobile/staff/s1/lembur',
        '/mobile/staff/s1/rekening',
        '/mobile/staff/s1/gaji/slip/x/konfirmasi',
        '/mobile/staff/s1/attendance/break-in',
        '/mobile/staff/s1/attendance/check-out',
      ]) {
        expect(SubscriptionGate.blocksWrite(p), isTrue, reason: p);
      }
    });

    test('status active -> tidak ada blokir', () {
      SubscriptionGate.syncFromProfile(status: 'active');
      expect(SubscriptionGate.blocksWrite('/mobile/staff/s1/leave'), isFalse);
    });

    test('login (auth:false) tidak ikut diblok', () async {
      SubscriptionGate.syncFromProfile(status: 'read_only');
      final client = MockClient(
          (_) async => http.Response('{"success":true,"data":{}}', 200));
      await http.runWithClient(() async {
        await ApiClient.instance
            .post('/mobile/auth/staff/request-otp', auth: false);
      }, () => client);
    });

    test('profil membawa status + kontak; logout mereset', () {
      final p = StaffProfile.fromJson({
        'id': 's1',
        'office': {
          'subscriptionStatus': 'read_only',
          'daysRemaining': -2,
          'subscriptionEnd': '2026-11-14T00:00:00.000Z',
          'kontak': {'wa': '0812'},
        },
      });
      expect(p.isReadOnlyMode, isTrue);
      expect(p.daysRemaining, -2);
      expect(p.subscriptionKontak!.wa, '0812');
      SubscriptionGate.syncFromProfile(
          status: p.subscriptionStatus, kontak: p.subscriptionKontak);
      expect(SubscriptionGate.isReadOnly, isTrue);
      SubscriptionGate.reset();
      expect(SubscriptionGate.isReadOnly, isFalse);
    });

    test('profil tanpa field langganan = active (fail-open)', () {
      final p = StaffProfile.fromJson({'id': 's1', 'office': {}});
      expect(p.subscriptionStatus, isNull);
      expect(p.isReadOnlyMode, isFalse);
    });
  });

  group('beritahu-admin (B5)', () {
    test('POST /mobile/auth/beritahu-admin tanpa auth, body phone', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
            '{"success":true,"message":"Jika data cocok, admin perusahaan Anda akan menerima email."}',
            200);
      });
      final msg = await http.runWithClient(
          () => AuthService.beritahuAdmin('0812'), () => client);
      expect(seen.method, 'POST');
      expect(seen.url.path, endsWith('/mobile/auth/beritahu-admin'));
      expect(seen.body, contains('"phone":"0812"'));
      expect(seen.headers.containsKey('Authorization'), isFalse);
      expect(msg, startsWith('Jika data cocok'));
    });
  });

  group('widget', () {
    Future<void> pumpBlocked(WidgetTester t, SubscriptionBlock b) async {
      SubscriptionGate.blocked.value = b;
      await t.pumpWidget(MaterialApp(home: SubscriptionBlockedScreen(initial: b)));
    }

    testWidgets('layar terkunci: kontak WA + email tampil', (t) async {
      await pumpBlocked(
          t,
          const SubscriptionBlock(
              code: SubscriptionCodes.locked,
              kontak: SubscriptionKontak(
                  nama: 'Budi', wa: '0812-3456', email: 'a@b.id')));
      expect(find.text('Langganan perusahaan Anda telah berakhir. Hubungi admin perusahaan Anda.'),
          findsOneWidget);
      expect(find.byKey(const Key('blocked-wa')), findsOneWidget);
      expect(find.byKey(const Key('blocked-email')), findsOneWidget);
      expect(find.byKey(const Key('blocked-retry')), findsOneWidget);
      expect(find.byKey(const Key('blocked-logout')), findsOneWidget);

      final opened = <Uri>[];
      SubscriptionBlockedScreen.launcher = (u) async {
        opened.add(u);
        return true;
      };
      await t.tap(find.byKey(const Key('blocked-wa')));
      expect(opened.single.toString(), 'https://wa.me/628123456');
      // Tombol email tidak lagi membuka mailto: (B5).
      expect(find.text('Kirim email ke admin'), findsOneWidget);
    });

    testWidgets('layar terkunci: kontak kosong -> teks hubungi admin',
        (t) async {
      await pumpBlocked(
          t,
          const SubscriptionBlock(
              code: SubscriptionCodes.archived, kontak: SubscriptionKontak()));
      expect(find.byKey(const Key('blocked-wa')), findsNothing);
      expect(find.byKey(const Key('blocked-email')), findsOneWidget);
      expect(find.byKey(const Key('blocked-no-kontak')), findsOneWidget);
      expect(find.text('Hubungi admin perusahaan Anda.'), findsOneWidget);
    });

    testWidgets('suspended: teks akun ditangguhkan + tombol WA ke admin perusahaan',
        (t) async {
      await pumpBlocked(
          t,
          const SubscriptionBlock(
              code: SubscriptionCodes.suspended,
              kontak: SubscriptionKontak(nama: 'admin PT Maju', wa: '0812')));
      expect(find.text('Akun Anda ditangguhkan.'), findsOneWidget);
      expect(find.text('Hubungi admin PT Maju:'), findsOneWidget);
      expect(find.byKey(const Key('blocked-wa')), findsOneWidget);
    });

    testWidgets('suspended tanpa nomor admin: tetap teks hubungi admin',
        (t) async {
      await pumpBlocked(
          t, const SubscriptionBlock(code: SubscriptionCodes.suspended));
      expect(find.byKey(const Key('blocked-wa')), findsNothing);
      expect(find.byKey(const Key('blocked-no-kontak')), findsOneWidget);
    });

    testWidgets('archived: judul "Akun dikunci" + pesan server apa adanya',
        (t) async {
      const msg =
          'Akun dikunci karena langganan perusahaan sudah berakhir lebih dari 30 hari. Hubungi admin perusahaan Anda.';
      await pumpBlocked(
          t,
          const SubscriptionBlock(
              code: SubscriptionCodes.archived, serverMessage: msg));
      expect(find.text('Akun dikunci'), findsOneWidget);
      expect(find.text(msg), findsOneWidget);
    });

    testWidgets('locked tetap judul Langganan Berakhir (teks baku)', (t) async {
      await pumpBlocked(
          t,
          const SubscriptionBlock(
              code: SubscriptionCodes.locked, serverMessage: 'abaikan'));
      expect(find.text('Langganan Berakhir'), findsOneWidget);
      expect(find.text('abaikan'), findsNothing);
    });

    testWidgets('kirim email ke admin: kirim nomor tersimpan, tampil pesan, '
        'tombol nonaktif setelah sukses', (t) async {
      SharedPreferences.setMockInitialValues({'hadir_in_phone': '0812999'});
      final sent = <String>[];
      SubscriptionBlockedScreen.notifyAdmin = (phone) async {
        sent.add(phone);
        return 'Jika data cocok, admin perusahaan Anda akan menerima email.';
      };
      addTearDown(() =>
          SubscriptionBlockedScreen.notifyAdmin = AuthService.beritahuAdmin);
      await pumpBlocked(
          t, const SubscriptionBlock(code: SubscriptionCodes.locked));

      await t.tap(find.byKey(const Key('blocked-email')));
      await t.pumpAndSettle();
      expect(sent, ['0812999']);
      expect(
          find.text('Jika data cocok, admin perusahaan Anda akan menerima email.'),
          findsOneWidget);
      expect(find.text('Email terkirim ke admin'), findsOneWidget);

      await t.tap(find.byKey(const Key('blocked-email')),
          warnIfMissed: false);
      await t.pumpAndSettle();
      expect(sent.length, 1);
    });

    testWidgets('kirim email ke admin: gagal jaringan -> pesan, tombol aktif',
        (t) async {
      SharedPreferences.setMockInitialValues({'hadir_in_phone': '0812999'});
      SubscriptionBlockedScreen.notifyAdmin =
          (_) async => throw ApiException('Gangguan jaringan: x');
      addTearDown(() =>
          SubscriptionBlockedScreen.notifyAdmin = AuthService.beritahuAdmin);
      await pumpBlocked(
          t, const SubscriptionBlock(code: SubscriptionCodes.locked));
      await t.tap(find.byKey(const Key('blocked-email')));
      await t.pumpAndSettle();
      expect(find.text('Gangguan jaringan: x'), findsOneWidget);
      expect(find.text('Kirim email ke admin'), findsOneWidget);
    });

    testWidgets('kirim email ke admin: tanpa nomor tersimpan -> tidak memanggil',
        (t) async {
      SharedPreferences.setMockInitialValues({});
      var called = 0;
      SubscriptionBlockedScreen.notifyAdmin = (_) async {
        called++;
        return 'x';
      };
      addTearDown(() =>
          SubscriptionBlockedScreen.notifyAdmin = AuthService.beritahuAdmin);
      await pumpBlocked(
          t, const SubscriptionBlock(code: SubscriptionCodes.locked));
      await t.tap(find.byKey(const Key('blocked-email')));
      await t.pumpAndSettle();
      expect(called, 0);
      expect(find.textContaining('Nomor HP tidak diketahui'), findsOneWidget);
    });

    testWidgets('banner read_only muncul/hilang mengikuti gate', (t) async {
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: ReadOnlyBanner())));
      expect(find.byKey(const Key('read-only-banner')), findsNothing);
      SubscriptionGate.syncFromProfile(status: 'read_only');
      await t.pump();
      expect(find.text('Langganan perusahaan berakhir — mode baca saja'),
          findsOneWidget);
      SubscriptionGate.syncFromProfile(status: 'active');
      await t.pump();
      expect(find.byKey(const Key('read-only-banner')), findsNothing);
    });

    testWidgets('ketuk aksi nonaktif menampilkan penjelasan', (t) async {
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Builder(
                  builder: (c) => TextButton(
                      onPressed: () => showReadOnlyActionNotice(c),
                      child: const Text('absen'))))));
      await t.tap(find.text('absen'));
      await t.pump();
      expect(find.textContaining('mode baca saja'), findsOneWidget);
    });
  });
}
