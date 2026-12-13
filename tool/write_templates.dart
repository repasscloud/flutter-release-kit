// Regenerates the Gradle snippet templates from the copies embedded in the CLI
// (`frk init --gradle`). Run: dart run tool/write_templates.dart
import 'dart:io';

import 'package:flutter_release_kit/src/commands/init.dart';

void main() {
  File('templates/android-signing.gradle.kts').writeAsStringSync(gradleSnippet);
  File('templates/android-signing.gradle').writeAsStringSync(gradleSnippetGroovy);
}
