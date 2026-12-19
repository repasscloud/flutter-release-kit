/// Removes credentials from text before frk prints, logs or stores it: bearer
/// tokens, JWTs, Google access tokens, PEM private keys and the values of
/// JSON or form fields that hold secrets.
String redact(String text) {
  var out = text;
  out = out.replaceAll(RegExp(r'-----BEGIN ([A-Z ]*)PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----'),
      '<redacted private key>');
  // Escaped newlines, as inside a JSON string.
  out = out.replaceAll(RegExp(r'-----BEGIN ([A-Z ]*)PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----(\\n)?'),
      '<redacted private key>');
  // A key cut short: everything after its header.
  out = out.replaceAll(RegExp(r'-----BEGIN ([A-Z ]*)PRIVATE KEY-----[\s\S]*$'), '<redacted private key>');
  out = out.replaceAllMapped(
      RegExp(r'"(access_token|refresh_token|id_token|private_key|private_key_id|client_secret|assertion|password)"'
          // The closing quote is optional: a value cut short is still secret.
          r'\s*:\s*"(?:[^"\\]|\\.)*(?:"|$)'),
      (m) => '"${m[1]}": "<redacted>"');
  out = out.replaceAllMapped(
      RegExp(r'\b(access_token|refresh_token|id_token|assertion|client_secret|password)=[^&\s]+'),
      (m) => '${m[1]}=<redacted>');
  out = out.replaceAll(RegExp(r'eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]+'), '<redacted token>');
  out = out.replaceAll(RegExp(r'\bya29\.[A-Za-z0-9._-]+'), '<redacted token>');
  out = out.replaceAllMapped(
      RegExp(r'\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false), (m) => '${m[1]} <redacted>');
  return out;
}
