/// What Google Play's official API lets frk do, and what stays in Play
/// Console. Keep in step with doc/play-capabilities.md.
///
/// Bump [playMatrixVersion] when the console-only tasks change (Google adds
/// a declaration, or an API appears for one): every attestation made against
/// an older version then has to be confirmed again.
const playMatrixVersion = 1;

/// The date the matrix was last checked against Google's API reference.
const playMatrixChecked = '2026-12-19';

/// A Play Console task the official API cannot do or confirm. frk never
/// answers these; the developer does them in Play Console and may record
/// that in store/google/answers.yaml.
class PlayManualTask {
  const PlayManualTask(this.id, this.title, this.consolePath, this.why);

  /// The key in store/google/answers.yaml.
  final String id;
  final String title;

  /// Where it is in Play Console.
  final String consolePath;

  /// Why the API cannot do it.
  final String why;
}

const _noApi = 'no documented Android Publisher API method';

const playManualTasks = [
  PlayManualTask('privacy_policy', 'Privacy policy URL', 'App content → Privacy policy',
      '$_noApi (not a field of AppDetails or Listing)'),
  PlayManualTask('app_access', 'App access (review sign-in details)', 'App content → App access', _noApi),
  PlayManualTask('ads', 'Ads declaration', 'App content → Ads', _noApi),
  PlayManualTask('content_rating', 'Content rating (IARC questionnaire)', 'App content → Content rating', _noApi),
  PlayManualTask('target_audience', 'Target audience and content', 'App content → Target audience and content', _noApi),
  PlayManualTask('data_safety', 'Data safety', 'App content → Data safety',
      'applications.dataSafety can write the form as CSV but cannot read it back; frk does not send it yet'),
  PlayManualTask('news_app', 'News apps declaration', 'App content → News apps', _noApi),
  PlayManualTask('health_apps', 'Health apps declaration', 'App content → Health apps', _noApi),
  PlayManualTask('financial_features', 'Financial features declaration', 'App content → Financial features', _noApi),
  PlayManualTask('government_apps', 'Government apps declaration', 'App content → Government apps', _noApi),
  PlayManualTask('permissions', 'Sensitive permission declarations (when the app uses them)',
      'App content → Sensitive permissions', _noApi),
  PlayManualTask('category', 'App category and tags', 'Store settings', _noApi),
  PlayManualTask(
      'pricing_distribution',
      'Price (free or paid) and countries',
      "App pricing; the production track's countries/regions",
      '$_noApi for the price; countries are read-only (edits.countryavailability.get)'),
];
