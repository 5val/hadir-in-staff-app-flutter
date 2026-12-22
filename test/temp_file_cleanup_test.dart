import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hadirin_staff_app/services/temp_file_cleanup.dart';

void main() {
  test('TempFiles deletes existing files and ignores null/missing', () async {
    final d = await Directory.systemTemp.createTemp('tf');
    final f = File('${d.path}/a.jpg')..writeAsBytesSync([1]);
    await TempFiles.delete(f.path);
    expect(f.existsSync(), isFalse);
    await TempFiles.delete(null);
    await TempFiles.delete('${d.path}/none.jpg');
    final g = File('${d.path}/b.jpg')..writeAsBytesSync([1]);
    TempFiles.deleteSync(g.path);
    expect(g.existsSync(), isFalse);
    await d.delete(recursive: true);
  });
}
