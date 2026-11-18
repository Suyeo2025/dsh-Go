// The fork's iOS switch. Since the upstream merge iOS runs the on-device
// engine and upstream's native channels, so what iOS lacks is asked the
// upstream way (androidSystemFeaturesProvider, LocalRuntimeState.available,
// a missing channel handler); [isIosApp] only turns on this fork's own iOS
// wording and features. `flutter test` reports Android, so each test resets
// what it flips.

import 'package:dsh_app/platform/platform_caps.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('flutter test reports Android: not the iOS app', () {
    expect(isIosApp, isFalse);
  });

  test('follows the target platform', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(isIosApp, isTrue);
  });

  test('a test can switch it either way', () {
    debugIosOverride = true;
    addTearDown(() => debugIosOverride = null);
    expect(isIosApp, isTrue);
    debugIosOverride = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(isIosApp, isFalse);
  });
}
