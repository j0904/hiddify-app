import 'dart:io';

import 'package:hiddify/hiddifycore/core_interface/core_interface.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_desktop.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_desktop_tun.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_macos.dart';
import 'package:hiddify/hiddifycore/core_interface/core_interface_mobile.dart';

CoreInterface getCoreInterface() {
  // HarmonyOS runs the same mobile shell: a MethodChannel to the ArkTS side that starts the core
  // and reports status, plus the gRPC ports. Without this it falls through to the desktop
  // implementation, which spawns a process that does not exist on the device.
  if (Platform.isAndroid || Platform.isIOS || Platform.operatingSystem == 'ohos') {
    return CoreInterfaceMobile();
  }
  if (Platform.isMacOS) return CoreInterfaceMacOS();
  if (Platform.isWindows || Platform.isLinux) return CoreInterfaceDesktopTun();
  return CoreInterfaceDesktop();
}
