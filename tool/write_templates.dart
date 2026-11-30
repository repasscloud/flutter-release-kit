// Regenerates templates/android-signing.gradle.kts from the copy embedded in
// the CLI (`frk init --gradle`). Run: dart run tool/write_templates.dart
import 'dart:io';

import 'package:flutter_release_kit/src/commands/init.dart';

void main() => File('templates/android-signing.gradle.kts').writeAsStringSync(gradleSnippet);
