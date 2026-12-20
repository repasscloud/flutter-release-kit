/// What Google Play's official API lets frk do, and what stays in Play
/// Console. Keep in step with doc/play-capabilities.md.
///
/// Bump [playMatrixVersion] when the console-only tasks change (Google adds
/// a declaration, or an API appears for one): every attestation made against
/// an older version then has to be confirmed again. Adding detail to a task
/// without changing what the developer has to do is not a new version.
const playMatrixVersion = 1;

/// The date the matrix was last checked against Google's API reference.
const playMatrixChecked = '2026-12-19';

/// The Android Publisher API reference every method below links into.
const playApiReference = 'https://developers.google.com/android-publisher/api-ref/rest/v3';

/// How much of a task the official API supports.
enum PlayApiAccess {
  /// No documented method at all.
  none,

  /// A documented method can send the answer but not read it back, so frk
  /// can't show a diff or confirm it.
  writeOnly,

  /// A documented method can read it, but not change it.
  readOnly,
}

/// A Play Console task the official API cannot do or confirm. frk never
/// answers these; the developer does them in Play Console and may record
/// that in store/google/answers.yaml.
class PlayManualTask {
  const PlayManualTask(this.id, this.title, this.consolePath, this.why,
      {this.access = PlayApiAccess.none, this.api, this.scope = 'app', this.condition, this.value});

  /// The key in store/google/answers.yaml.
  final String id;
  final String title;

  /// Where it is in Play Console (menus move, so search for the last part).
  final String consolePath;

  /// Why the API cannot do it.
  final String why;

  final PlayApiAccess access;

  /// The official method, relative to [playApiReference], when there is one.
  final String? api;

  /// What the answer belongs to: the app, a track, or each country.
  final String scope;

  /// When the task applies at all; null when every app needs it. Otherwise
  /// record `not_applicable` once you have checked it doesn't.
  final String? condition;

  /// A value the developer may record that frk can check locally (for
  /// example, the privacy policy URL), or null.
  final String? value;

  Map<String, Object?> toJson() => {
        'api_access': switch (access) {
          PlayApiAccess.none => 'none',
          PlayApiAccess.writeOnly => 'write-only',
          PlayApiAccess.readOnly => 'read-only',
        },
        if (api != null) 'api_method': api,
        if (api != null) 'api_reference': '$playApiReference/$api',
        'scope': scope,
        if (condition != null) 'applies_when': condition,
        'console_path': consolePath,
        'why_manual': why,
      };
}

const _noApi = 'no documented Android Publisher API method';
const _content = 'Policy and programs → App content';

const playManualTasks = [
  PlayManualTask('privacy_policy', 'Privacy policy URL', '$_content → Privacy policy',
      '$_noApi (not a field of AppDetails or Listing)',
      value: 'url'),
  PlayManualTask('app_access', 'App access (review sign-in details)', '$_content → App access', _noApi,
      condition: 'every app answers it; give sign-in details if any part needs an account'),
  PlayManualTask('ads', 'Ads declaration', '$_content → Ads', _noApi),
  PlayManualTask('content_rating', 'Content rating (IARC questionnaire)', '$_content → Content rating',
      '$_noApi; the rating comes from the questionnaire, per country'),
  PlayManualTask('target_audience', 'Target audience and content', '$_content → Target audience and content', _noApi),
  PlayManualTask('data_safety', 'Data safety', '$_content → Data safety',
      'applications.dataSafety can write the form as CSV but cannot read it back; frk does not send it yet',
      access: PlayApiAccess.writeOnly, api: 'applications/dataSafety'),
  PlayManualTask('news_app', 'News apps declaration', '$_content → News apps', _noApi,
      condition: 'the app publishes news (otherwise answer "no" in Play Console, then record not_applicable)'),
  PlayManualTask('health_apps', 'Health apps declaration', '$_content → Health apps', _noApi,
      condition: 'the app has health features'),
  PlayManualTask('financial_features', 'Financial features declaration', '$_content → Financial features', _noApi,
      condition: 'every app answers it, even "no financial features"'),
  PlayManualTask('government_apps', 'Government apps declaration', '$_content → Government apps', _noApi,
      condition: 'the app is made by or for a government'),
  PlayManualTask('permissions', 'Sensitive permission declarations', '$_content → Sensitive permissions', _noApi,
      scope: 'each release that adds a sensitive permission',
      condition: 'the app bundle requests a sensitive permission (location in the background, SMS, call log, '
          'all files, and similar)'),
  PlayManualTask('category', 'App category and tags', 'Grow users → Store presence → Store settings', _noApi),
  PlayManualTask(
      'pricing_distribution',
      'Price (free or paid) and countries',
      'Monetise with Play → App pricing; each track\'s Countries/regions',
      '$_noApi for the price; countries are read-only',
      access: PlayApiAccess.readOnly,
      api: 'edits.countryavailability/get',
      scope: 'price: the app; countries: each track'),
];

/// Where a recorded answer's status comes from, weakest first.
///
/// - `attested`: you say you did it in Play Console; frk can't check.
/// - `validated`: you recorded a value and frk checked it locally (the
///   privacy policy URL is an https: address). Play Console may still differ.
/// - `api`: Google's API confirmed it. No task supports this today.
const playAnswerSources = ['attested', 'validated', 'api'];
