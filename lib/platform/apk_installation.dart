import 'package:flutter/services.dart';

class ApkInstallation {
  static const channel = MethodChannel('neighbor_send/install');

  /// Opening Settings never implies consent or an automatic install on return.
  static Future<bool> ensureAllowed(Future<bool> Function() confirm) async {
    if (await channel.invokeMethod<bool>('canInstall') == true) return true;
    if (!await confirm()) return false;
    await channel.invokeMethod<void>('openSettings');
    return false;
  }
}
