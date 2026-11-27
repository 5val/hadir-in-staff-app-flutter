import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/location_service.dart';
import 'package:hadirin_staff_app/widgets/location_off_dialog.dart';

/// B6/B6b: cek + nyalakan layanan lokasi HP.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.hadirin.staff/location');
  late int settingsOpened;

  setUp(() {
    settingsOpened = 0;
    LocationService.openSettings = () async {
      settingsOpened++;
      return true;
    };
    LocationOffDialog.resetForTest();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  void mockChannel(Future<Object?> Function(MethodCall) h) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, h);
  }

  group('requestEnableService', () {
    test('Android + Play Services menyala: true, pengaturan tidak dibuka',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannel((c) async => 'enabled');
      expect(await LocationService.requestEnableService(), isTrue);
      expect(settingsOpened, 0);
    });

    test('Android: user menolak dialog sistem -> false, tidak buka pengaturan',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannel((c) async => 'denied');
      expect(await LocationService.requestEnableService(), isFalse);
      expect(settingsOpened, 0);
    });

    test('Android tanpa Play Services (unavailable): buka pengaturan',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannel((c) async => 'unavailable');
      expect(await LocationService.requestEnableService(), isFalse);
      expect(settingsOpened, 1);
    });

    test('Android: channel tidak ada/error -> buka pengaturan', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(await LocationService.requestEnableService(), isFalse);
      expect(settingsOpened, 1);
    });

    test('iOS: langsung buka pengaturan, channel tidak dipanggil', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      var channelCalls = 0;
      mockChannel((c) async {
        channelCalls++;
        return 'enabled';
      });
      expect(await LocationService.requestEnableService(), isFalse);
      expect(settingsOpened, 1);
      expect(channelCalls, 0);
    });
  });

  group('isServiceEnabled', () {
    test('membaca status layanan; gagal baca = dianggap menyala', () async {
      LocationService.serviceEnabledReader = () async => false;
      expect(await LocationService.isServiceEnabled(), isFalse);
      LocationService.serviceEnabledReader = () async => true;
      expect(await LocationService.isServiceEnabled(), isTrue);
      LocationService.serviceEnabledReader = () async => throw Exception('x');
      expect(await LocationService.isServiceEnabled(), isTrue);
    });
  });

  group('LocationOffDialog', () {
    testWidgets('OK memanggil requestEnable; Nanti tidak', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var enableCalls = 0;
      mockChannel((c) async {
        enableCalls++;
        return 'enabled';
      });
      late BuildContext ctx;
      await t.pumpWidget(MaterialApp(
          home: Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      })));

      var f = LocationOffDialog.show(ctx);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('location-off-dialog')), findsOneWidget);
      await t.tap(find.byKey(const Key('location-off-cancel')));
      await t.pumpAndSettle();
      expect(await f, isFalse);
      expect(enableCalls, 0);

      f = LocationOffDialog.show(ctx);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('location-off-ok')));
      await t.pumpAndSettle();
      expect(await f, isTrue);
      expect(enableCalls, 1);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('tidak menumpuk dialog ganda', (t) async {
      late BuildContext ctx;
      await t.pumpWidget(MaterialApp(
          home: Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      })));
      final f1 = LocationOffDialog.show(ctx);
      await t.pumpAndSettle();
      expect(await LocationOffDialog.show(ctx), isFalse);
      await t.tap(find.byKey(const Key('location-off-cancel')));
      await t.pumpAndSettle();
      await f1;
      expect(find.byKey(const Key('location-off-dialog')), findsNothing);
    });
  });
}
