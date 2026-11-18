import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/platform_caps.dart';
import '../platform/app_lock.dart';

@immutable
class PrivacySettings {
  const PrivacySettings({
    this.backgroundMask = true,
    this.hideSessionTitles = false,
    this.appLock = false,
    this.loaded = false,
  });

  final bool backgroundMask;
  final bool hideSessionTitles;
  final bool appLock;
  final bool loaded;

  PrivacySettings copyWith({bool? backgroundMask, bool? hideSessionTitles, bool? appLock, bool? loaded}) =>
      PrivacySettings(
        backgroundMask: backgroundMask ?? this.backgroundMask,
        hideSessionTitles: hideSessionTitles ?? this.hideSessionTitles,
        appLock: appLock ?? this.appLock,
        loaded: loaded ?? this.loaded,
      );
}

class PrivacyController extends Notifier<PrivacySettings> {
  static const _backgroundKey = 'privacy_background_mask_v1';
  static const _titlesKey = 'privacy_hide_session_titles_v1';
  static const _lockKey = 'privacy_app_lock_v1';

  @override
  PrivacySettings build() {
    unawaited(_load());
    return const PrivacySettings();
  }

  Future<void> _load() async {
    var backgroundMask = true;
    var hideSessionTitles = false;
    var appLock = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      backgroundMask = prefs.getBool(_backgroundKey) ?? true;
      hideSessionTitles = prefs.getBool(_titlesKey) ?? false;
      appLock = prefs.getBool(_lockKey) ?? false;
    } catch (_) {
      // Defaults remain available when preferences cannot be read.
    }
    if (!ref.mounted) return;
    state = PrivacySettings(
      backgroundMask: backgroundMask,
      hideSessionTitles: hideSessionTitles,
      appLock: appLock,
      loaded: true,
    );
    if (isIosApp) await AppLockPlatform.setBackgroundMask(backgroundMask);
  }

  Future<void> setBackgroundMask(bool value) async {
    state = state.copyWith(backgroundMask: value);
    await _persist(_backgroundKey, value);
    if (isIosApp) await AppLockPlatform.setBackgroundMask(value);
  }

  Future<void> setHideSessionTitles(bool value) async {
    state = state.copyWith(hideSessionTitles: value);
    await _persist(_titlesKey, value);
  }

  Future<bool> setAppLock(bool value) async {
    if (!isIosApp) return false;
    if (value) {
      final canAuthenticate = await AppLockPlatform.canAuthenticate();
      if (!canAuthenticate) return false;
      final authenticated = await AppLockPlatform.authenticate();
      if (!authenticated) return false;
    }
    state = state.copyWith(appLock: value);
    await _persist(_lockKey, value);
    await AppLockPlatform.setAppLock(value);
    return true;
  }

  Future<void> _persist(String key, bool value) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(key, value);
    } catch (_) {
      // The setting applies for this run even if storage is unavailable.
    }
  }
}

final privacyProvider = NotifierProvider<PrivacyController, PrivacySettings>(PrivacyController.new);

/// A small semantic helper kept pure for unit tests.
String privacyMaskedTitle(bool hidden, String title) => hidden ? '•••' : title;
