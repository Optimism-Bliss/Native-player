import 'dart:io';

import 'app_channel.dart';

/// Media volume and window brightness for the player's swipe gestures.
/// Android (MainActivity.kt) and iOS (AppDelegate.swift); elsewhere the calls do nothing.
class DeviceControls {
  static bool get supported => Platform.isAndroid || Platform.isIOS;

  static Future<double> volume() async => await appChannel.invokeMethod<double>('getVolume') ?? 0.5;

  static Future<void> setVolume(double value) => appChannel.invokeMethod('setVolume', {'value': value});

  static Future<double> brightness() async => await appChannel.invokeMethod<double>('getBrightness') ?? 0.5;

  /// null returns control to the system brightness setting.
  static Future<void> setBrightness(double? value) => appChannel.invokeMethod('setBrightness', {'value': value});
}
