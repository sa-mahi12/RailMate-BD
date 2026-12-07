import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/provider_embed_html.dart';

/// R-09: the provider player is hosted in a generated HTML page, not loaded
/// straight from the embed URL.
///
/// What these tests prove: the wrapper document is well formed, the embed URL
/// is attribute-escaped, and the document asks for the permissions the player
/// needs. They do NOT prove that YouTube plays on a phone - that needs a device
/// check (see docs/qa/physical-device-checklist.md).
void main() {
  group('buildProviderEmbedHtml', () {
    test('hosts the embed URL in an iframe with the demo origin', () {
      const String url =
          'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?rel=0';
      final String html = buildProviderEmbedHtml(url);

      expect(html, contains('<!DOCTYPE html>'));
      expect(html, contains('src="$url"'));
      expect(html, contains('allow="autoplay; encrypted-media'));
      expect(html, contains('allowfullscreen'));
      expect(html, contains('referrerpolicy="strict-origin"'));
      // The iframe may not take the whole WebView with it.
      expect(html, contains('sandbox="$providerEmbedSandbox"'));
      expect(providerEmbedSandbox, contains('allow-scripts'));
      expect(providerEmbedSandbox, isNot(contains('allow-top-navigation')));
      // The page must not silently navigate the top frame anywhere.
      expect(html, isNot(contains('<script')));
      expect(
        providerEmbedRefererOrigin,
        allOf(startsWith('https://'), endsWith('/')),
      );
    });

    test('escapes characters that would break out of the attribute', () {
      final String html = buildProviderEmbedHtml(
        'https://example.test/embed?a=1&b="2"&c=<3>',
      );
      expect(html, contains('a=1&amp;b=&quot;2&quot;&amp;c=&lt;3&gt;'));
      expect(html, isNot(contains('"2"')));
    });

    test('one iframe only, and nothing that navigates the wrapper away', () {
      final String html = buildProviderEmbedHtml('https://example.test/e');
      expect(RegExp('<iframe').allMatches(html).length, 1);
      expect(RegExp('</iframe>').allMatches(html).length, 1);
      expect(html, isNot(contains('target="_top"')));
      expect(html, isNot(contains('location.')));
    });
  });
}
