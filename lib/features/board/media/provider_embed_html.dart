/// HTML wrapper for the in-app YouTube/Vimeo player (R-09).
///
/// Why a wrapper instead of loading the embed URL directly: YouTube rejects an
/// embedded player ("Error 153") when the player document has no HTTP referer.
/// Loading the embed URL as the top-level document does exactly that, and a
/// bundled page under `file:///android_asset` sends none either. A WebView
/// loaded with [providerEmbedRefererOrigin] gets a real `https` document
/// origin, so the iframe request carries a `Referer` and the player is allowed
/// to start.
///
/// The URL itself is never trusted here: callers pass the value produced by
/// `externalVideoEmbedUrl()`, which rebuilds it from an allowlisted provider and
/// a validated video id.
library;

/// Stand-in origin for the wrapper document: the project's public web page.
/// It gives the WebView a real `https` document origin so the provider iframe
/// receives a Referer. The wrapper page itself never requests this URL; it is
/// the document identity only.
const String providerEmbedRefererOrigin =
    'https://sa-mahi12.github.io/RailMate-BD/';

/// Escapes the five characters that matter inside a double-quoted attribute.
String escapeHtmlAttribute(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// Permissions the player iframe needs, and nothing else.
///
/// `allow-top-navigation` is deliberately absent: the wrapper must never hand
/// the whole WebView to a provider page. The same policy is used by the web
/// build (`site/assets/app.js`).
const String providerEmbedSandbox =
    'allow-scripts allow-same-origin allow-presentation allow-popups';

/// Builds the black, full-bleed page that hosts the provider iframe.
///
/// `allow="autoplay; encrypted-media; picture-in-picture"` is what lets the
/// player start once the reader taps it; without an explicit gesture the
/// provider still shows its own play control, which is the honest behaviour.
/// The iframe is sandboxed without top-navigation, so a link inside the player
/// ("Watch on YouTube", an error card) cannot replace the app's WebView.
String buildProviderEmbedHtml(String embedUrl) {
  final String src = escapeHtmlAttribute(embedUrl);
  return '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<style>
html, body { margin: 0; padding: 0; height: 100%; background: #000; overflow: hidden; }
iframe { position: absolute; inset: 0; width: 100%; height: 100%; border: 0; }
</style>
</head>
<body>
<iframe
  src="$src"
  title="Video player"
  sandbox="$providerEmbedSandbox"
  allow="autoplay; encrypted-media; picture-in-picture; fullscreen"
  referrerpolicy="strict-origin"
  allowfullscreen></iframe>
</body>
</html>
''';
}
