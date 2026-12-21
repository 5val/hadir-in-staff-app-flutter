import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/api_client.dart';
import 'package:hadirin_staff_app/services/attendance_provider.dart';
import 'package:hadirin_staff_app/services/attendance_service.dart';
import 'package:hadirin_staff_app/services/offline/offline_queue.dart';
import 'package:hadirin_staff_app/services/offline/offline_sync.dart';

void main() {
  group('idempotency', () {
    test('key is a UUID v4', () {
      final k = AttendanceProvider.newIdempotencyKey();
      expect(
          RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
              .hasMatch(k),
          isTrue);
      expect(AttendanceProvider.newIdempotencyKey(), isNot(k));
    });

    test('idempotency 400/409 map to a generic message, others pass', () {
      final bad = AttendanceService.mapIdempotencyError(ApiException(
          'Idempotency-Key harus berupa UUID v4',
          statusCode: 400));
      expect(bad, isNotNull);
      expect(bad!.message, isNot(contains('Idempotency')));
      expect(
          AttendanceService.mapIdempotencyError(ApiException(
              'Idempotency-Key sudah dipakai untuk kejadian lain',
              statusCode: 409)),
          isNotNull);
      expect(
          AttendanceService.mapIdempotencyError(
              ApiException('Masih ada absensi menggantung', statusCode: 409)),
          isNull);
    });

    test('sync duplikat:true diterima produces no notice', () {
      final e = QueuedEvent(
        idKejadian: 'id',
        staffId: 's',
        deviceId: 'd',
        jenis: QueuedEvent.jenisMasuk,
        urutan: 1,
        jamHp: '2026-12-21T08:00:00.000+07:00',
        anchorServerTime: 'x',
        anchorToken: 't',
        anchorBootCount: 1,
        bootCount: 1,
        elapsedSinceAnchorMs: 0,
        lokasiPalsu: false,
        signature: 'sig',
        waktuTampilMs: 0,
      );
      expect(
          OfflineSyncService.noticeFor(e, {
            'status': 'diterima',
            'duplikat': true,
            'tanda': []
          }),
          isNull);
    });
  });
}
