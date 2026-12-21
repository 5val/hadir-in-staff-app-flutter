import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hadirin_staff_app/services/offline/device_clock.dart';
import 'package:hadirin_staff_app/services/offline/offline_queue.dart';
import 'package:hadirin_staff_app/services/offline/offline_storage.dart';
import 'package:hadirin_staff_app/services/offline/time_anchor.dart';

class FakeClock implements DeviceClock {
  @override
  bool supported = true;
  int elapsed;
  int boot;
  FakeClock({this.elapsed = 1000000, this.boot = 41});

  @override
  Future<int?> elapsedRealtimeMs() async => elapsed;
  @override
  Future<int?> bootCount() async => boot;
}

class OfflineEnv {
  late FakeClock clock;
  late OfflineQueue queue;
  late Directory dir;

  Future<void> setUp({String staffId = 'staff1'}) async {
    FlutterSecureStorage.setMockInitialValues({'hadir_in_staff_id': staffId});
    OfflineStorage.instance = MemoryOfflineStorage();
    clock = FakeClock();
    DeviceClock.instance = clock;
    TimeAnchorStore.resetMemoryForTest();
    dir = await Directory.systemTemp.createTemp('offline_test');
    queue = OfflineQueue(photoDirProvider: () async => dir);
    OfflineQueue.instance = queue;
  }

  Future<void> tearDown() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
