import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hadirin_staff_app/models/models.dart';
import 'package:hadirin_staff_app/screens/home_tab.dart';
import 'package:hadirin_staff_app/services/attendance_provider.dart';

import 'package:intl/date_symbol_data_local.dart';

import 'offline/offline_test_support.dart';

/// Temuan Val 29 Des: setelah "Selesai istirahat" muncul "Kembali Bekerja"
/// yang mengirim selesai istirahat sekali lagi dan selalu gagal.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  final env = OfflineEnv();
  setUp(() async {
    await initializeDateFormatting('id_ID');
    await env.setUp();
  });
  tearDown(env.tearDown);

  testWidgets('selesai istirahat: bisa pulang atau istirahat lagi',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 4800);
    addTearDown(tester.view.resetPhysicalSize);
    final now = DateTime.now();
    final att = AttendanceProvider()
      ..hydrateFromToday(AttendanceRecord(
        id: 'a1',
        date: DateTime(now.year, now.month, now.day),
        checkIn: now.subtract(const Duration(hours: 2)),
        status: AttendanceStatus.values.first,
        breakMinutes: 5,
      ));
    expect(att.status, AttendanceProviderStatus.breakEnded);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: HomeTab(onNavigateToAccount: () {}, attendance: att)),
    ));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.textContaining('Kembali Bekerja'), findsNothing);
    expect(find.text('Absen pulang'), findsOneWidget);
    expect(find.widgetWithIcon(Tooltip, Icons.free_breakfast_rounded),
        findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
