import 'dart:io';

import 'package:flutter_release_kit/src/cli.dart';

Future<void> main(List<String> argv) async {
  exitCode = await runFrk(argv);
}
