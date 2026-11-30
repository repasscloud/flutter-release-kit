/// Library side of `frk`, the command-line tool in this package.
///
/// Most people only need the command:
///
/// ```sh
/// dart pub global activate flutter_release_kit
/// frk --help
/// ```
///
/// These exports let other tools read the same `release.yaml` and apply the
/// same version rules. The guide is at
/// https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md
library;

export 'src/config.dart'
    show
        AndroidConfig,
        AppConfig,
        BuildOptions,
        ChangelogPolicy,
        DevOptions,
        Target,
        loadConfig,
        parseConfig,
        parseTarget;
export 'src/shell.dart' show FrkException;
export 'src/version.dart'
    show
        PubspecVersion,
        highestReleaseTag,
        parseReleaseTag,
        readPubspecVersion,
        releaseVersionProblem,
        writePubspecVersion;
