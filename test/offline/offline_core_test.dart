import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/offline/photo_crypto.dart';
import 'package:hadirin_staff_app/models/attendance_policy.dart';
import 'package:hadirin_staff_app/services/attendance_provider.dart';
import 'package:hadirin_staff_app/services/calendar_service.dart';
import 'package:hadirin_staff_app/services/offline/offline_checks.dart';
import 'package:hadirin_staff_app/services/offline/offline_device.dart';
import 'package:hadirin_staff_app/services/offline/offline_overlay.dart';
import 'package:hadirin_staff_app/services/offline/offline_passcode.dart';
import 'package:hadirin_staff_app/services/offline/offline_queue.dart';
import 'package:hadirin_staff_app/services/offline/offline_recorder.dart';
import 'package:hadirin_staff_app/services/offline/offline_session.dart';
import 'package:hadirin_staff_app/services/offline/offline_signing.dart';
import 'package:hadirin_staff_app/services/offline/time_anchor.dart';

import 'offline_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TimeAnchor math', () {
    const a = TimeAnchor(
        serverTime: '2026-12-21T01:00:00.000Z',
        anchorToken: 't',
        elapsedMs: 5000,
        bootCount: 41);

    test('elapsed since anchor on same boot', () {
      expect(a.elapsedSince(65000, 41), 60000);
      expect(a.trustedNow(65000, 41),
          DateTime.utc(2026, 12, 21, 1, 1, 0));
    });
    test('boot count changed -> unverifiable (null)', () {
      expect(a.elapsedSince(65000, 42), isNull);
      expect(a.trustedNow(65000, 42), isNull);
      expect(a.elapsedSince(65000, null), isNull);
    });
    test('negative elapsed -> null', () {
      expect(a.elapsedSince(1000, 41), isNull);
    });
    test('json round trip', () {
      final b = TimeAnchor.tryFromJson(a.toJson())!;
      expect(b.serverTime, a.serverTime);
      expect(b.elapsedMs, 5000);
      expect(TimeAnchor.tryFromJson({'x': 1}), isNull);
    });
  });

  group('device id / session', () {
    final env = OfflineEnv();
    setUp(env.setUp);
    tearDown(env.tearDown);

    test('deviceId is stable and valid', () async {
      final a = await OfflineDevice.deviceId();
      final b = await OfflineDevice.deviceId();
      expect(a, b);
      expect(RegExp(r'^[A-Za-z0-9._:-]{8,100}$').hasMatch(a!), isTrue);
    });
    test('no deviceId on unsupported platform', () async {
      env.clock.supported = false;
      expect(await OfflineDevice.deviceId(), isNull);
    });
    test('recordLogin stores key and anchor', () async {
      await OfflineDevice.recordLogin({
        'deviceKey': {'deviceId': 'android-abcdef12', 'secret': 'AQEB', 'issuedAt': 'x'},
        'serverTime': '2026-12-21T01:00:00.000Z',
        'anchorToken': 'tok',
      });
      expect((await OfflineDevice.loadKey())!.secret, 'AQEB');
      final an = (await TimeAnchorStore.load())!;
      expect(an.bootCount, 41);
      expect(an.elapsedMs, env.clock.elapsed);
    });
    test('token expiry check', () async {
      String jwt(int exp) {
        String b(Object o) =>
            base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
        return '${b({'alg': 'HS256'})}.${b({'exp': exp})}.sig';
      }
      final now = DateTime.utc(2026, 12, 21);
      final t = now.millisecondsSinceEpoch ~/ 1000;
      expect(await OfflineSession.tokenStillValid(jwt(t + 100), now: now), isTrue);
      expect(await OfflineSession.tokenStillValid(jwt(t - 100), now: now), isFalse);
      expect(await OfflineSession.tokenStillValid(null), isFalse);
    });
  });

  group('offline passcode verifier', () {
    final env = OfflineEnv();
    setUp(env.setUp);
    tearDown(env.tearDown);

    test('pbkdf2 matches RFC 6070-style known vector (sha256, 1 iter)', () {
      // PBKDF2-HMAC-SHA256("password","salt",1,32)
      final dk = OfflinePasscode.pbkdf2(
          utf8.encode('password'), utf8.encode('salt'), 1, 32);
      expect(
          dk.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
          '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b');
    });

    test('correct passcode ok, wrong decrements, 5th wrong wipes', () async {
      await OfflinePasscode.store('staff1', '123456', iter: 50, rng: Random(1));
      expect((await OfflinePasscode.verify('staff1', '123456')).ok, isTrue);
      for (var i = 1; i <= 4; i++) {
        final r = await OfflinePasscode.verify('staff1', '000000');
        expect(r.status, OfflineUnlockStatus.wrong);
        expect(r.attemptsLeft, 5 - i);
      }
      final last = await OfflinePasscode.verify('staff1', '000000');
      expect(last.status, OfflineUnlockStatus.mustGoOnline);
      // Verifier gone: even the right passcode no longer unlocks offline.
      expect((await OfflinePasscode.verify('staff1', '123456')).status,
          OfflineUnlockStatus.noVerifier);
    });

    test('a correct entry resets the failure counter', () async {
      await OfflinePasscode.store('staff1', '123456', iter: 50);
      await OfflinePasscode.verify('staff1', '1');
      await OfflinePasscode.verify('staff1', '2');
      expect((await OfflinePasscode.verify('staff1', '123456')).ok, isTrue);
      final r = await OfflinePasscode.verify('staff1', '3');
      expect(r.attemptsLeft, 4);
    });

    test('other staff has no verifier', () async {
      await OfflinePasscode.store('staff1', '123456', iter: 50);
      expect((await OfflinePasscode.verify('staff2', '123456')).status,
          OfflineUnlockStatus.noVerifier);
    });

    test('production iteration count is at least 100k', () {
      expect(OfflinePasscode.iterations, greaterThanOrEqualTo(100000));
    });
  });

  group('queue persistence and cap', () {
    final env = OfflineEnv();
    setUp(env.setUp);
    tearDown(env.tearDown);

    QueuedEvent ev(int n, {String staff = 'staff1', String? foto}) => QueuedEvent(
          idKejadian: 'id$n',
          staffId: staff,
          deviceId: 'dev',
          jenis: 'masuk',
          urutan: n,
          jamHp: 'j',
          anchorServerTime: 'a',
          anchorToken: 't',
          anchorBootCount: 1,
          bootCount: 1,
          elapsedSinceAnchorMs: 5,
          lokasiPalsu: false,
          signature: 's',
          waktuTampilMs: 1000,
          fotoPath: foto,
        );

    test('persists across restart and keeps urutan counter', () async {
      await env.queue.add(ev(0));
      await env.queue.add(ev(1));
      env.queue.resetMemoryForTest();
      await env.queue.load();
      expect(env.queue.eventsFor('staff1').map((e) => e.idKejadian), ['id0', 'id1']);
      expect(env.queue.nextUrutan, 2);
      await env.queue.remove('id0');
      await env.queue.remove('id1');
      env.queue.resetMemoryForTest();
      await env.queue.load();
      expect(env.queue.countFor('staff1'), 0);
      expect(env.queue.nextUrutan, 2, reason: 'urutan never resets');
    });

    test('cap of 20 per staff, other staff unaffected', () async {
      for (var i = 0; i < OfflineQueue.maxEvents; i++) {
        await env.queue.add(ev(i));
      }
      expect(env.queue.isFull('staff1'), isTrue);
      expect(() => env.queue.add(ev(99)), throwsA(isA<QueueFullException>()));
      await env.queue.add(ev(100, staff: 'staff2'));
      expect(env.queue.countFor('staff2'), 1);
    });

    test('remove deletes the photo file', () async {
      final f = File('${env.dir.path}/x.jpg')..writeAsBytesSync([1, 2, 3]);
      await env.queue.add(ev(0, foto: f.path));
      expect(f.existsSync(), isTrue);
      await env.queue.remove('id0');
      expect(f.existsSync(), isFalse);
    });

    test('recorder: signs, stores photo privately, refuses when full', () async {
      await OfflineDevice.recordLogin({
        'deviceKey': {
          'deviceId': (await OfflineDevice.deviceId())!,
          'secret': 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=',
          'issuedAt': 'x'
        },
        'serverTime': '2026-12-21T01:00:00.000Z',
        'anchorToken': 'tok',
      });
      env.clock.elapsed += 60000;
      final photo = File('${env.dir.path}/src.jpg')..writeAsBytesSync([1, 2, 3, 4]);
      final e = await OfflineRecorder.record(
        staffId: 'staff1',
        jenis: 'masuk',
        latitude: -6.2088,
        longitude: 106.8456,
        accuracy: 12.4,
        liveness: {'status': 'lolos'},
        fotoPath: photo.path,
        // Idempotency-Key of the online attempt is reused as idKejadian.
        idKejadian: '11111111-2222-4333-8444-555555555555',
      );
      expect(e.idKejadian, '11111111-2222-4333-8444-555555555555');
      expect(e.elapsedSinceAnchorMs, 60000);
      expect(e.fotoPath, isNot(photo.path));
      expect(File(e.fotoPath!).existsSync(), isTrue);
      // Signature verifies against the canonical built from the stored event.
      expect(e.fotoPath!.endsWith('.enc'), isTrue);
      expect(File('${env.dir.path}/${e.idKejadian}.jpg').existsSync(), isFalse,
          reason: 'plaintext copy must not stay on disk');
      final foto = OfflineRecorder.dataUrl(await PhotoCrypto.decryptFile(e.fotoPath!));
      final canonical = OfflineSigning.canonical(
        idKejadian: e.idKejadian,
        staffId: 'staff1',
        deviceId: e.deviceId,
        jenis: e.jenis,
        urutan: e.urutan,
        jamHp: e.jamHp,
        anchorServerTime: e.anchorServerTime,
        anchorToken: e.anchorToken,
        anchorBootCount: e.anchorBootCount,
        bootCount: e.bootCount,
        elapsedSinceAnchorMs: e.elapsedSinceAnchorMs,
        latitude: e.latitude,
        longitude: e.longitude,
        accuracy: e.accuracy,
        livenessStatus: 'lolos',
        fotoString: foto,
      );
      expect(e.signature,
          OfflineSigning.sign('AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=', canonical));
      expect(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}[+-]\d\d:\d\d$')
          .hasMatch(e.jamHp), isTrue);

      // After a reboot: elapsedSince is null (flagged, never trusted).
      env.clock.boot = 42;
      final e2 = await OfflineRecorder.record(staffId: 'staff1', jenis: 'pulang');
      expect(e2.elapsedSinceAnchorMs, isNull);
      expect(e2.urutan, greaterThan(e.urutan));

      for (var i = 0; i < OfflineQueue.maxEvents - 2; i++) {
        await OfflineRecorder.record(staffId: 'staff1', jenis: 'mulai_istirahat');
      }
      expect(
          () => OfflineRecorder.record(staffId: 'staff1', jenis: 'masuk'),
          throwsA(isA<OfflineRecordException>()
              .having((x) => x.message, 'message', contains('penuh'))));
    });

    test('recorder refuses without device key', () async {
      expect(
          () => OfflineRecorder.record(staffId: 'staff1', jenis: 'masuk'),
          throwsA(isA<OfflineRecordException>()));
    });
  });

  group('local checks', () {
    const on = AttendancePolicy(
        wajibFoto: true,
        wajibGps: true,
        cekRadius: true,
        deteksiMockGps: true,
        wajibLiveness: false,
        izinkanOffline: true);

    String? run({
      String jenis = 'masuk',
      AttendancePolicy policy = on,
      AttendanceProviderStatus status = AttendanceProviderStatus.notCheckedIn,
      double? lat = -6.2088,
      double? lng = 106.8456,
      bool mock = false,
      String? foto = '/p.jpg',
      TodayHolidayStatus? hariIni,
    }) =>
        OfflineChecks.validate(
          jenis: jenis,
          policy: policy,
          status: status,
          latitude: lat,
          longitude: lng,
          accuracy: 10,
          lokasiPalsu: mock,
          fotoPath: foto,
          lokasiLatitude: -6.2088,
          lokasiLongitude: 106.8456,
          lokasiRadius: 100,
          hariIni: hariIni,
        );

    test('allows a valid check-in', () => expect(run(), isNull));
    test('blocked when policy forbids offline',
        () => expect(run(policy: AttendancePolicy.strictDefault), isNotNull));
    test('blocks outside radius', () {
      expect(run(lat: -6.2, lng: 106.9), contains('di luar area'));
    });
    test('blocks mock gps', () => expect(run(mock: true), contains('palsu')));
    test('blocks missing photo', () => expect(run(foto: null), contains('Foto')));
    test('blocks missing gps', () => expect(run(lat: null, lng: null), contains('Lokasi')));
    test('blocks double check-in',
        () => expect(run(status: AttendanceProviderStatus.checkedIn), isNotNull));
    test('check-out needs a check-in',
        () => expect(run(jenis: 'pulang'), contains('belum absen masuk')));
    test('break events need no photo/gps', () {
      expect(
          run(
              jenis: 'mulai_istirahat',
              status: AttendanceProviderStatus.checkedIn,
              foto: null,
              lat: null,
              lng: null),
          isNull);
    });
    test('liveness required but missing blocks', () {
      final p = AttendancePolicy.fromApi({
        'wajibFoto': true,
        'wajibGps': true,
        'wajibLiveness': true,
        'izinkanOffline': true
      });
      expect(run(policy: p), contains('verifikasi gerak'));
    });
    test('holiday blocks check-in', () {
      expect(run(hariIni: const TodayHolidayStatus(bolehAbsen: false, alasan: 'Libur')),
          'Libur');
    });
  });

  group('overlay of queued events on today', () {
    QueuedEvent q(int u, String jenis, DateTime t) => QueuedEvent(
          idKejadian: 'i$u',
          staffId: 's',
          deviceId: 'd',
          jenis: jenis,
          urutan: u,
          jamHp: 'j',
          anchorServerTime: 'a',
          anchorToken: 't',
          anchorBootCount: 1,
          bootCount: 1,
          elapsedSinceAnchorMs: 1,
          lokasiPalsu: false,
          signature: 's',
          waktuTampilMs: t.toUtc().millisecondsSinceEpoch,
        );

    test('queued check-in makes status checked in', () {
      final t = DateTime(2026, 12, 21, 7, 58);
      final r = applyPendingEvents(null, [q(0, 'masuk', t)])!;
      expect(r.checkIn, t);
      expect(r.checkOut, isNull);
    });
    test('masuk, istirahat 30 menit, pulang', () {
      final t = DateTime(2026, 12, 21, 8);
      final r = applyPendingEvents(null, [
        q(2, 'selesai_istirahat', t.add(const Duration(hours: 4, minutes: 30))),
        q(0, 'masuk', t),
        q(1, 'mulai_istirahat', t.add(const Duration(hours: 4))),
        q(3, 'pulang', t.add(const Duration(hours: 9))),
      ])!;
      expect(r.breakMinutes, 30);
      expect(r.isOnBreak, isFalse);
      expect(r.checkOut, t.add(const Duration(hours: 9)));
    });
    test('implausible events are ignored', () {
      final t = DateTime(2026, 12, 21, 8);
      expect(applyPendingEvents(null, [q(0, 'pulang', t)]), isNull);
    });
    test('no pending returns the server record untouched', () {
      expect(applyPendingEvents(null, const []), isNull);
    });
  });
}
