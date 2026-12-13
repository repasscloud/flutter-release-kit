import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../config.dart';
import '../links.dart';
import '../shell.dart';

/// The Gradle snippet for Kotlin build files, also shipped as
/// templates/android-signing.gradle.kts (a test keeps the two identical).
const gradleSnippet = r'''// ---------------------------------------------------------------------------
// frk release signing – paste into android/app/build.gradle.kts.
// Guide: https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md (part 3)
//
// Release signing is opt-in: only `frk release` sets FRK_RELEASE_SIGNING=1 and
// the FRK_ANDROID_* variables (read from ~/.config/flutter-release/<app>/
// android-signing.env, which is never inside the repository). Every other build
// – flutter run, flutter build, frk build, Android Studio – uses the debug key.
// If FRK_RELEASE_SIGNING=1 is set but a value is missing, the build FAILS
// instead of quietly signing with the debug key.
// ---------------------------------------------------------------------------

// (1) Put this ABOVE the `android {` block:
val frkReleaseSigning = providers.environmentVariable("FRK_RELEASE_SIGNING").orNull == "1"
fun frkSigningValue(name: String): String =
    providers.environmentVariable(name).orNull?.takeIf { it.isNotBlank() }
        ?: throw GradleException("FRK_RELEASE_SIGNING=1 but $name is not set. Release with `frk release`.")

// (2) Put this INSIDE the existing `android { ... }` block (do not add a second
//     android block), replacing any signingConfigs/buildTypes signing lines:
//
//    signingConfigs {
//        if (frkReleaseSigning) {
//            create("release") {
//                storeFile = file(frkSigningValue("FRK_ANDROID_KEYSTORE"))
//                storePassword = frkSigningValue("FRK_ANDROID_STORE_PASSWORD")
//                keyAlias = frkSigningValue("FRK_ANDROID_KEY_ALIAS")
//                keyPassword = frkSigningValue("FRK_ANDROID_KEY_PASSWORD")
//            }
//        }
//    }
//
//    buildTypes {
//        release {
//            signingConfig = signingConfigs.getByName(if (frkReleaseSigning) "release" else "debug")
//        }
//    }
//
// (3) Apps with product flavors: set the signing config on the flavor that ships
//     instead of on buildTypes.release, e.g.
//
//    productFlavors {
//        create("production") {
//            dimension = "environment"
//            signingConfig = signingConfigs.getByName(if (frkReleaseSigning) "release" else "debug")
//        }
//    }
''';

/// The same snippet for Groovy build files (`android/app/build.gradle`), also
/// shipped as templates/android-signing.gradle.
const gradleSnippetGroovy = r'''// ---------------------------------------------------------------------------
// frk release signing – paste into android/app/build.gradle (Groovy).
// Guide: https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md (part 3)
//
// Release signing is opt-in: only `frk release` sets FRK_RELEASE_SIGNING=1 and
// the FRK_ANDROID_* variables (read from ~/.config/flutter-release/<app>/
// android-signing.env, which is never inside the repository). Every other build
// – flutter run, flutter build, frk build, Android Studio – uses the debug key.
// If FRK_RELEASE_SIGNING=1 is set but a value is missing, the build FAILS
// instead of quietly signing with the debug key.
// ---------------------------------------------------------------------------

// (1) Put this ABOVE the `android {` block:
def frkReleaseSigning = System.getenv("FRK_RELEASE_SIGNING") == "1"
def frkSigningValue = { String name ->
    def value = System.getenv(name)
    if (value == null || value.trim().isEmpty()) {
        throw new GradleException("FRK_RELEASE_SIGNING=1 but " + name + " is not set. Release with `frk release`.")
    }
    return value
}

// (2) Put this INSIDE the existing `android { ... }` block (do not add a second
//     android block), replacing any signingConfigs/buildTypes signing lines:
//
//    signingConfigs {
//        if (frkReleaseSigning) {
//            release {
//                storeFile file(frkSigningValue("FRK_ANDROID_KEYSTORE"))
//                storePassword frkSigningValue("FRK_ANDROID_STORE_PASSWORD")
//                keyAlias frkSigningValue("FRK_ANDROID_KEY_ALIAS")
//                keyPassword frkSigningValue("FRK_ANDROID_KEY_PASSWORD")
//            }
//        }
//    }
//
//    buildTypes {
//        release {
//            signingConfig frkReleaseSigning ? signingConfigs.release : signingConfigs.debug
//        }
//    }
//
// (3) Apps with product flavors: set the signing config on the flavor that ships
//     instead of on buildTypes.release, e.g.
//
//    productFlavors {
//        production {
//            dimension "environment"
//            signingConfig frkReleaseSigning ? signingConfigs.release : signingConfigs.debug
//        }
//    }
''';

/// URL of the JSON Schema for release.yaml, for editors (yaml-language-server).
const schemaUrl = 'https://raw.githubusercontent.com/repasscloud/flutter-release-kit/main/schema/release.schema.json';

/// Builds a release.yaml for the app in [root] from what is on disk.
String releaseYamlFor({
  required String app,
  required List<Target> targets,
  required String? applicationId,
  required bool changelogSections,
}) {
  final buf = StringBuffer()
    ..writeln('# yaml-language-server: \$schema=$schemaUrl')
    ..writeln('# release.yaml – read by frk (flutter_release_kit). Commit this file; it holds no secrets.')
    ..writeln('# Guide: $guideUrl')
    ..writeln()
    ..writeln('# Short lower-case name: used for artifact names and ~/.config/flutter-release/<app>/.')
    ..writeln('app: $app')
    ..writeln()
    ..writeln('# Releases are only made from this branch.')
    ..writeln('branch: main')
    ..writeln()
    ..writeln('# required: `frk release vX.Y.Z` needs "## [X.Y.Z] - YYYY-MM-DD" in CHANGELOG.md.')
    ..writeln('changelog: ${changelogSections ? 'required' : 'optional'}')
    ..writeln()
    ..writeln('# Run before every release build ([] for none).')
    ..writeln('checks: [analyze, test]')
    ..writeln()
    ..writeln('# Every target this app ships. `--all` means all of these.')
    ..writeln('targets: [${targets.map((t) => t.name).join(', ')}]');
  if (targets.contains(Target.android)) {
    buf
      ..writeln()
      ..writeln('android:')
      ..writeln('  application_id: ${applicationId ?? 'com.example.CHANGE_ME'}'
          '${applicationId == null ? '   # must match android/app/build.gradle.kts' : ''}')
      ..writeln('  release_artifacts: [aab]        # aab = Google Play; add apk for sideloading')
      ..writeln('  # upload_cert_sha256: AB:CD:...  # `frk doctor` prints it; pin it to catch a wrong keystore')
      ..writeln('  # flavor: production            # only if the app has Android product flavors')
      ..writeln('  # entrypoint: lib/main.dart')
      ..writeln('  # build_args: []');
  }
  if (targets.contains(Target.web)) {
    buf
      ..writeln()
      ..writeln('# web:')
      ..writeln('#   pre: [scripts/web-setup.sh]   # command run before building/running for web')
      ..writeln('#   build_args: [--wasm]');
  }
  buf
    ..writeln()
    ..writeln('# Optional: settings for quick builds, deploys and `frk run` (default: the release settings).')
    ..writeln('# dev:')
    ..writeln('#   android:')
    ..writeln('#     flavor: dev')
    ..writeln('#     entrypoint: lib/main_dev.dart')
    ..writeln('#     guard_component: .DevEntry    # never replace an installed app without this activity');
  return buf.toString();
}

/// The Gradle snippet for the app in the current folder: Groovy when the app
/// only has `android/app/build.gradle`, otherwise Kotlin. [groovy] forces one.
String gradleSnippetFor({bool? groovy}) {
  final useGroovy = groovy ??
      (!File(p.join('android', 'app', 'build.gradle.kts')).existsSync() &&
          File(p.join('android', 'app', 'build.gradle')).existsSync());
  return useGroovy ? gradleSnippetGroovy : gradleSnippet;
}

/// `frk init`: writes release.yaml, adds /dist/ to .gitignore, prints next steps.
/// With [dryRun] it prints the release.yaml it would write and changes nothing.
void init({required bool gradleOnly, bool? groovy, bool dryRun = false}) {
  if (gradleOnly) {
    stdout.write(gradleSnippetFor(groovy: groovy));
    return;
  }
  final root = Directory.current.path;
  final pubspec = File(p.join(root, 'pubspec.yaml'));
  if (!pubspec.existsSync()) {
    throw FrkException('run `frk init` in the root of a Flutter app (no pubspec.yaml here).');
  }
  final target = File(p.join(root, configFileName));
  if (!dryRun && target.existsSync()) throw FrkException('$configFileName already exists; edit it instead.');

  final name = '${(loadYaml(pubspec.readAsStringSync()) as YamlMap)['name']}';
  final app = name.replaceAll('_', '-').toLowerCase();
  final targets = [
    for (final t in Target.values)
      if (Directory(p.join(root, t.name)).existsSync()) t,
  ];
  if (targets.isEmpty) throw FrkException('no platform folders (android/, ios/, web/, ...) found.');

  String? applicationId;
  for (final gradle in ['android/app/build.gradle.kts', 'android/app/build.gradle']) {
    final f = File(p.join(root, gradle));
    if (!f.existsSync()) continue;
    applicationId = RegExp(r'''applicationId\s*=?\s*["']([\w.]+)["']''').firstMatch(f.readAsStringSync())?[1];
    if (applicationId != null) break;
  }
  final changelog = File(p.join(root, 'CHANGELOG.md'));
  final sections = changelog.existsSync() &&
      RegExp(r'^## \[\d+\.\d+\.\d+\]', multiLine: true).hasMatch(changelog.readAsStringSync());

  final text = releaseYamlFor(app: app, targets: targets, applicationId: applicationId, changelogSections: sections);
  parseConfig(text, root: root); // never write a file frk itself would reject
  if (dryRun) {
    stdout.write(text);
    return;
  }
  target.writeAsStringSync(text);
  info('Created $configFileName (app: $app, targets: ${targets.map((t) => t.name).join(', ')}).');

  final gitignore = File(p.join(root, '.gitignore'));
  final ignoreText = gitignore.existsSync() ? gitignore.readAsStringSync() : '';
  if (!RegExp(r'^/?dist/?$', multiLine: true).hasMatch(ignoreText)) {
    gitignore.writeAsStringSync(
        '${ignoreText.isEmpty || ignoreText.endsWith('\n') ? '' : '\n'}# frk release output\n/dist/\n',
        mode: FileMode.append);
    info('Added /dist/ to .gitignore.');
  }

  info('''

Next steps (details: ${guidePart(3)}):
  1. Check $configFileName${applicationId == null && targets.contains(Target.android) ? ' and set android.application_id' : ''}.''');
  if (targets.contains(Target.android)) {
    info('''  2. Add release signing to android/app/build.gradle.kts. Print the snippet with:
       frk init --gradle
  3. Create this app's upload key (or register an existing one, see the guide):
       frk keys init android
  4. Check everything:
       frk doctor''');
  } else {
    info('  2. Check everything:\n       frk doctor');
  }
}
