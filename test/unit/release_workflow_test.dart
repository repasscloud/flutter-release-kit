import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// Guards for `.github/workflows/release.yml`, which signs, releases and
/// publishes frk when a tag is pushed. A mistake there reaches users (or
/// another repository) before anyone can review it, so the rules that matter
/// are pinned here.
void main() {
  final text = File('.github/workflows/release.yml').readAsStringSync();
  final workflow = loadYaml(text) as YamlMap;
  final jobs = workflow['jobs'] as YamlMap;
  String steps(String job) => ((jobs[job] as YamlMap)['steps'] as YamlList? ?? YamlList())
      .map((s) => '${(s as YamlMap)['run'] ?? ''}')
      .join('\n');

  test('runs only for vX.Y.Z tags, or by hand as a rehearsal; never on pull requests', () {
    final on = workflow['on'] as YamlMap;
    expect(on.keys.toSet(), {'push', 'workflow_dispatch'});
    final push = on['push'] as YamlMap;
    expect(push.keys.toSet(), {'tags'}, reason: 'no branch pushes');
    expect(push['tags'], ['v[0-9]+.[0-9]+.[0-9]+']);
  });

  test('a tag releases only from main, matching pubspec.yaml and a dated CHANGELOG heading', () {
    final verify = steps('verify');
    expect(verify, contains('git merge-base --is-ancestor "\$GITHUB_SHA" origin/main'));
    expect(verify, contains(r'[ "$tag" = "v$version" ]'));
    expect(verify, contains(r'^## \[$version\] - [0-9]{4}-[0-9]{2}-[0-9]{2}$'));
    expect(verify, contains('dart test'));
  });

  test('nothing is released or published unless every build passed and it is a tag', () {
    Set<String> needs(String job) {
      final n = (jobs[job] as YamlMap)['needs'];
      return n is String ? {n} : {...(n as YamlList).cast<String>()};
    }

    expect(needs('release'), {'verify', 'macos', 'linux'});
    expect(needs('pubdev'), containsAll(['release']));
    expect(needs('homebrew'), containsAll(['release']));
    for (final job in ['release', 'pubdev', 'homebrew']) {
      expect((jobs[job] as YamlMap)['if'], "needs.verify.outputs.release == 'true'", reason: job);
    }
  });

  test('the Homebrew tap is changed on its dev branch only, with one "update frk vX.Y.Z" commit', () {
    expect((workflow['env'] as YamlMap)['TAP_BRANCH'], 'dev');
    final brew = steps('homebrew');
    expect(RegExp(r'git push').allMatches(brew), hasLength(1));
    expect(brew, contains(r'git push origin "HEAD:refs/heads/$TAP_BRANCH"'));
    expect(brew, contains(r'git commit -q -am "update frk $TAG"'));
    expect(text, isNot(contains('refs/heads/main')));
    expect(text, isNot(contains('--force')), reason: 'no force-push anywhere');
  });

  // Regression: the v0.3.0 tag failed because the artefacts were downloaded
  // into assets/, which the repository already has (assets/branding), and
  // `sha256sum -- *` stopped at that folder.
  test('the release collects the built archives outside the checkout', () {
    final download = ((jobs['release'] as YamlMap)['steps'] as YamlList)
        .cast<YamlMap>()
        .singleWhere((s) => '${s['uses']}'.startsWith('actions/download-artifact@'));
    const folder = r'${{ runner.temp }}/release-assets';
    expect((download['with'] as YamlMap)['path'], folder);
    final release = steps('release');
    expect(release, contains(r'cd "$RUNNER_TEMP/release-assets"'));
    expect(RegExp(r'"\$RUNNER_TEMP"/release-assets/\*').allMatches(release), hasLength(2),
        reason: 'both gh release create and upload send that folder');
    expect(release, isNot(contains(RegExp(r'(^|\s)assets/'))));
  });

  test('secrets reach steps through the environment, never a command line', () {
    for (final line in text.split('\n').where((l) => l.contains(r'${{ secrets.'))) {
      expect(line.trimLeft(), matches(RegExp(r'^[A-Z0-9_]+: \$\{\{ secrets\.[A-Z0-9_]+ \}\}$|^ssh-key: ')),
          reason: 'only as an env: value or the checkout ssh-key: $line');
    }
    // Passwords go to `security -i` on stdin, so no process lists them.
    final macos = steps('macos');
    final heredoc = RegExp(r'security -i [^\n]*<<COMMANDS[^\n]*\n([\s\S]*?)\n\s*COMMANDS').firstMatch(macos);
    expect(heredoc, isNotNull);
    expect(heredoc![1], contains(r'-P "$p12_pass"'));
    final outside = macos.replaceFirst(heredoc[0]!, '');
    expect(outside, isNot(contains(RegExp(r'(security|openssl|codesign|xcrun)[^\n]*\$(P12_PASSWORD|p12_pass)'))));
    expect(outside, isNot(contains(r'$keychain_pass')), reason: 'the keychain password is used only on stdin');
    expect(outside, isNot(contains(RegExp(r'security (import|create-keychain|unlock-keychain)'))));
    expect(macos, contains('security delete-keychain'));
  });
}
