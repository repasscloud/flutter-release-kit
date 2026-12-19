import 'dart:io';

/// Where the full guide lives. Messages point here because the guide is not on
/// disk when frk is installed from pub.dev.
const guideUrl = 'https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md';

String guidePart(int part) => '$guideUrl (part $part)';

const packageVersion = '0.2.0';

/// The setup guide for this computer's OS.
String setupGuideUrl() {
  final os = Platform.isMacOS
      ? 'macos'
      : Platform.isWindows
          ? 'windows'
          : 'linux';
  return 'https://github.com/repasscloud/flutter-release-kit/blob/main/doc/setup/$os.md';
}
