import 'package:flutter/foundation.dart';

/// iOS-specific switches of the iOS fork.
///
/// Since the upstream merge (2026-11) iOS runs the on-device engine too
/// (NodeMobile, `runtime/ios/`), and the native layer implements many of the
/// `dsh/*` channels. What iOS lacks is asked the upstream way:
/// `androidSystemFeaturesProvider` / `operatingSystemProvider`
/// (lib/state/android_features.dart) or whether a channel has a handler
/// (`LocalRuntimeState.available`). [isIosApp] is only for what this fork
/// adds or words differently on iOS (Files wording, privacy, push, Live
/// Activity entry points, …).
///
/// Follows [defaultTargetPlatform], which `flutter test` reports as Android;
/// a test switches with `debugDefaultTargetPlatformOverride =
/// TargetPlatform.iOS` or [debugIosOverride].
bool get isIosApp => debugIosOverride ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

@visibleForTesting
bool? debugIosOverride;
