import 'dart:io';

import 'config.dart';
import 'links.dart';

/// Flutter cannot cross-compile desktop or Apple targets.
String? hostProblem(Target t) {
  switch (t) {
    case Target.ios:
    case Target.macos:
      return Platform.isMacOS ? null : '${t.name} can only be built on a Mac';
    case Target.windows:
      return Platform.isWindows ? null : 'windows can only be built on Windows';
    case Target.linux:
      return Platform.isLinux ? null : 'linux can only be built on Linux';
    case Target.android:
    case Target.web:
      return null;
  }
}

/// Targets whose release signing frk does not handle yet.
String? releaseSupportProblem(Target t) {
  switch (t) {
    case Target.ios:
    case Target.macos:
    case Target.windows:
      return 'release signing for ${t.name} is not set up in frk yet (quick builds work; '
          'see ${guidePart(9)})';
    case Target.android:
    case Target.web:
    case Target.linux:
      return null;
  }
}

String hostName() => Platform.isMacOS
    ? 'macOS'
    : Platform.isWindows
        ? 'Windows'
        : Platform.isLinux
            ? 'Linux'
            : Platform.operatingSystem;
