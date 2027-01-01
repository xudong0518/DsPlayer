import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('源码契约：VPM内嵌Exo保留media3原名+版本 1.3.67', () {
    final proguard =
        File('android/app/proguard-rules.pro').readAsStringSync();
    expect(proguard, contains('-keep class androidx.media3.** { *; }'));
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: 1.3.67+195'));
  });
}
