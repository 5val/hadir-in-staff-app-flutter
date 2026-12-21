import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/api_client.dart';
import 'package:hadirin_staff_app/services/offline/offline_queue.dart';
import 'package:hadirin_staff_app/services/offline/offline_sync.dart';
import 'package:hadirin_staff_app/widgets/offline_sync_overlay.dart';

import 'offline_test_support.dart';

QueuedEvent ev(int n, {String jenis = 'masuk', String? foto}) => QueuedEvent(
      idKejadian: 'id$n',
      staffId: 'staff1',
      deviceId: 'dev',
      jenis: jenis,
      urutan: n,
      jamHp: 'j',
      anchorServerTime: 'a',
      anchorToken: 't',
      anchorBootCount: 1,
      bootCount: 1,
      elapsedSinceAnchorMs: 5,
      lokasiPalsu: false,
      signature: 's$n',
      waktuTampilMs: DateTime(2026, 12, 21, 7, 58).toUtc().millisecondsSinceEpoch,
      fotoPath: foto,
    );

Map<String, dynamic> hasil(String id, String status,
        {String? pesan, bool dup = false}) =>
    {
      'idKejadian': id,
      'status': status,
      'pesan': pesan,
      'tanda': <String>[],
      'duplikat': dup,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = OfflineEnv();
  setUp(() async {
    await env.setUp();
  });
  tearDown(() async {
    await env.tearDown();
  });

  test('sends in urutan order, removes every answered event, keeps notices',
      () async {
    await env.queue.add(ev(2, jenis: 'pulang'));
    await env.queue.add(ev(0));
    await env.queue.add(ev(1, jenis: 'mulai_istirahat'));
    late List<Map<String, dynamic>> sent;
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, events) async {
        sent = events;
        return {
          'hasil': [
            hasil('id0', 'diterima'),
            hasil('id1', 'perlu_tindakan', pesan: 'Slip periode ini sudah dikunci.'),
            hasil('id2', 'ditolak', pesan: 'Waktu tidak masuk akal.'),
          ],
        };
      },
    );
    final out = await svc.syncNow();
    expect(out, SyncOutcome.done);
    expect(sent.map((e) => e['idKejadian']), ['id0', 'id1', 'id2']);
    expect(sent.first['signature'], 's0');
    expect(env.queue.countFor('staff1'), 0);
    final n = svc.takeNotices();
    expect(n.map((e) => e.status), ['perlu_tindakan', 'ditolak']);
    expect(n[0].message, contains('Mulai istirahat 07.58'));
    expect(n[0].message, contains('perlu diperiksa admin'));
    expect(n[1].message, contains('ditolak'));
    expect(svc.lastSyncAt, isNotNull);
  });

  test('duplicate results are treated as answered (no notice)', () async {
    await env.queue.add(ev(0));
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async => {
        'hasil': [hasil('id0', 'diterima', dup: true)]
      },
    );
    expect(await svc.syncNow(), SyncOutcome.done);
    expect(env.queue.countFor('staff1'), 0);
    expect(svc.notices, isEmpty);
  });

  test('network failure keeps the queue untouched', () async {
    await env.queue.add(ev(0));
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async =>
          throw ApiException('offline', isNetworkError: true),
    );
    expect(await svc.syncNow(), SyncOutcome.networkFailure);
    expect(env.queue.countFor('staff1'), 1);
    expect(svc.lastErrorIsNetwork, isTrue);
  });

  test('5xx keeps the queue and reports failed', () async {
    await env.queue.add(ev(0));
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async => throw ApiException('boom', statusCode: 500),
    );
    expect(await svc.syncNow(), SyncOutcome.failed);
    expect(env.queue.countFor('staff1'), 1);
    expect(svc.lastError, 'boom');
  });

  test('400 on a batch falls back to one-by-one; bad event dropped with notice',
      () async {
    await env.queue.add(ev(0));
    await env.queue.add(ev(1));
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, events) async {
        if (events.length > 1) throw ApiException('bad', statusCode: 400);
        if (events.first['idKejadian'] == 'id0') {
          throw ApiException('payload rusak', statusCode: 400);
        }
        return {
          'hasil': [hasil('id1', 'diterima')]
        };
      },
    );
    expect(await svc.syncNow(), SyncOutcome.done);
    expect(env.queue.countFor('staff1'), 0);
    expect(svc.notices.single.message, contains('tidak bisa dikirim'));
  });

  test('unanswered events do not loop forever', () async {
    await env.queue.add(ev(0));
    final svc = OfflineSyncService(
        queue: env.queue, sender: (s, d, e) async => {'hasil': []});
    expect(await svc.syncNow(), SyncOutcome.failed);
    expect(env.queue.countFor('staff1'), 1);
  });

  test('photo is sent as data URL read from the private file', () async {
    final f = File('${env.dir.path}/p.jpg')..writeAsBytesSync([1, 2, 3]);
    await env.queue.add(ev(0, foto: f.path));
    Map<String, dynamic>? first;
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async {
        first = e.first;
        return {
          'hasil': [hasil('id0', 'diterima')]
        };
      },
    );
    await svc.syncNow();
    expect(first!['foto'], 'data:image/jpeg;base64,AQID');
    expect(f.existsSync(), isFalse, reason: 'photo deleted after server answer');
  });

  test('missing photo file drops the event with a notice', () async {
    await env.queue.add(ev(0, foto: '${env.dir.path}/gone.jpg'));
    final svc = OfflineSyncService(
        queue: env.queue, sender: (s, d, e) async => fail('must not send'));
    await svc.syncNow();
    expect(env.queue.countFor('staff1'), 0);
    expect(svc.notices.single.message, contains('foto'));
  });

  testWidgets('sync gate: shows Menyinkronkan… then hides when done',
      (tester) async {
    await tester.runAsync(() => env.queue.add(ev(0)));
    final gate = Completer<void>();
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async {
        await gate.future;
        return {
          'hasil': [hasil('id0', 'diterima')]
        };
      },
    );
    await tester.pumpWidget(MaterialApp(
      home: OfflineSyncGate(
        service: svc,
        queue: env.queue,
        staffIdReader: () async => 'staff1',
        child: const Scaffold(body: Text('isi app')),
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    expect(find.text('Menyinkronkan…'), findsOneWidget);
    gate.complete();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Menyinkronkan…'), findsNothing);
    expect(find.text('isi app'), findsOneWidget);
  });

  testWidgets('sync gate: server failure shows escape "Lanjut tanpa sinkron"',
      (tester) async {
    await tester.runAsync(() => env.queue.add(ev(0)));
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async => throw ApiException('Server error', statusCode: 500),
    );
    await tester.pumpWidget(MaterialApp(
      home: OfflineSyncGate(
        service: svc,
        queue: env.queue,
        staffIdReader: () async => 'staff1',
        child: const Scaffold(body: Text('isi app')),
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pump();
    expect(find.text('Belum bisa sinkron'), findsOneWidget);
    expect(find.text('Lanjut tanpa sinkron'), findsOneWidget);
    await tester.tap(find.text('Lanjut tanpa sinkron'));
    await tester.pump();
    expect(find.text('Belum bisa sinkron'), findsNothing);
  });

  testWidgets('sync gate: no signal hides itself, nothing blocks',
      (tester) async {
    await tester.runAsync(() => env.queue.add(ev(0)));
    final svc = OfflineSyncService(
      queue: env.queue,
      sender: (s, d, e) async =>
          throw ApiException('x', isNetworkError: true),
    );
    await tester.pumpWidget(MaterialApp(
      home: OfflineSyncGate(
        service: svc,
        queue: env.queue,
        staffIdReader: () async => 'staff1',
        child: const Scaffold(body: Text('isi app')),
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pump();
    expect(find.text('Menyinkronkan…'), findsNothing);
    expect(find.text('Belum bisa sinkron'), findsNothing);
  });
}
