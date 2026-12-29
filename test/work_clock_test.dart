import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hadirin_staff_app/services/offline/time_anchor.dart';
import 'package:hadirin_staff_app/services/work_clock.dart';
import 'package:hadirin_staff_app/widgets/phone_clock_warning.dart';

import 'offline/offline_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  final env = OfflineEnv();
  setUp(() async {
    await env.setUp();
    WorkClock.resetForTest();
  });
  tearDown(env.tearDown);

  // Kasus Val, 29 Des: jam asli 13.14 WIB, jam HP dimajukan ke 17.14.
  final server = DateTime.utc(2026, 12, 29, 6, 4);

  Future<void> jangkar() async {
    await TimeAnchorStore.record(server.toIso8601String(), 'tok');
    env.clock.elapsed += const Duration(minutes: 10).inMilliseconds;
    await WorkClock.refresh();
  }

  test('jam mengikuti server, bukan jam HP', () async {
    await jangkar();
    final t = WorkClock.now();
    expect([t.year, t.month, t.day, t.hour, t.minute], [2026, 12, 29, 13, 14]);
  });

  test('jam HP dimajukan atau dimundurkan terdeteksi, selisih kecil tidak',
      () async {
    await jangkar();
    final asli = server.add(const Duration(minutes: 10));
    expect(WorkClock.jamHpSalah(asli.add(const Duration(hours: 4))), isTrue);
    expect(WorkClock.jamHpSalah(asli.subtract(const Duration(hours: 1))), isTrue);
    expect(WorkClock.jamHpSalah(asli.add(const Duration(minutes: 4))), isFalse);
  });

  test('tanpa jangkar atau setelah restart: jam HP, tanpa peringatan', () async {
    await WorkClock.refresh();
    expect(WorkClock.jamHpSalah(DateTime(2020)), isFalse);
    await jangkar();
    env.clock.boot++;
    await WorkClock.refresh();
    expect(WorkClock.jamHpSalah(DateTime(2020)), isFalse);
    final beda = WorkClock.now()
        .difference(WorkClock.jamDindingWib(DateTime.now()))
        .abs();
    expect(beda, lessThan(const Duration(seconds: 2)));
  });

  testWidgets('peringatan menyebut jam server', (tester) async {
    await tester.runAsync(jangkar);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: PhoneClockWarning())));
    expect(find.textContaining('13.14 WIB'), findsOneWidget);
  });
}
