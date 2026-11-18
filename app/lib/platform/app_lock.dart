import 'package:flutter/services.dart';

/// iOS-only bridge for LocalAuthentication and the scene privacy cover.
class AppLockPlatform {
  AppLockPlatform._();

  static const MethodChannel _channel = MethodChannel('dsh/privacy');

  static Future<void> setBackgroundMask(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setBackgroundMask', {'enabled': enabled});
    } on MissingPluginException {
      // Non-iOS builds do not register the channel.
    }
  }

  static Future<bool> canAuthenticate() async {
    try {
      return await _channel.invokeMethod<bool>('canAuthenticate') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> setAppLock(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setAppLock', {'enabled': enabled});
    } on MissingPluginException {
      // Non-iOS builds do not register the channel.
    }
  }

  static Future<bool> authenticate() async {
    try {
      return await _channel.invokeMethod<bool>('authenticate') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
