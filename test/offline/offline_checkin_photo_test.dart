import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/models/attendance_policy.dart';
import 'package:hadirin_staff_app/models/models.dart';
import 'package:hadirin_staff_app/services/attendance_provider.dart';
import 'package:hadirin_staff_app/services/offline/offline_device.dart';
import 'package:hadirin_staff_app/services/offline/photo_crypto.dart';

import 'offline_test_support.dart';

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('no network');
}

/// Regression (29 Dec 2026): `return _queueOrThrow(...)` without `await` let
/// the `finally` block delete the selfie before the offline queue copied it, so
/// every offline check-in/check-out failed. Runs the real provider flow with a
/// real photo file; the unit tests of the recorder alone could not catch it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = OfflineEnv();
  late File selfie;

  setUp(() async {
    await env.setUp();
    HttpOverrides.global = _NoNetwork();
    AttendancePolicyCache.put(
        'staff1',
        AttendancePolicy.fromApi(
            {'izinkanOffline': true, 'batasOfflineHari': 3, 'wajibFoto': true}));
    await OfflineDevice.recordLogin({
      'deviceKey': {
        'deviceId': await OfflineDevice.deviceId(),
        'secret': 'AQEB',
        'issuedAt': 'x',
      },
      'serverTime': '2026-12-21T01:00:00.000Z',
      'anchorToken': 'tok',
    });
    selfie = File('${env.dir.path}/CAP1.jpg');
    await selfie.writeAsBytes(List<int>.generate(4000, (i) => i % 251));
  });
  tearDown(env.tearDown);

  Future<void> expectQueued(
      Future<AttendanceSubmitResult> Function(AttendanceProvider) submit,
      AttendanceProvider p,
      String jenis) async {
    final bytes = await selfie.readAsBytes();
    expect(await submit(p), AttendanceSubmitResult.queued);
    final ev = env.queue.eventsFor('staff1').single;
    expect(ev.jenis, jenis);
    expect(await PhotoCrypto.decryptFile(ev.fotoPath!), bytes);
    expect(await selfie.exists(), isFalse, reason: 'plain selfie is removed');
  }

  test('offline check-in keeps the selfie until it is queued', () async {
    final p = AttendanceProvider();
    await expectQueued(
        (p) => p.checkInRemote(
            fotoPath: selfie.path,
            latitude: -6.2,
            longitude: 106.8,
            accuracy: 5),
        p,
        'masuk');
  });

  test('offline check-out keeps the selfie until it is queued', () async {
    final p = AttendanceProvider()
      ..hydrateFromToday(AttendanceRecord.fromApi({
        'id': 'a1',
        'tanggalMasuk': '2026-12-21',
        'checkIn': '08:00',
      }));
    await expectQueued(
        (p) => p.checkOutRemote(
            fotoPath: selfie.path,
            latitude: -6.2,
            longitude: 106.8,
            accuracy: 5),
        p,
        'pulang');
  });
}
