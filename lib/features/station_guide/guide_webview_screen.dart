import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../../design/design.dart';
import 'map_provider_config.dart';
import 'station_guide.dart';

/// F15: interactive station guide rendered through a Flutter WebView.
///
/// Loads the bundled parameterized page at [guideAssetPath] (requires the
/// coordinator-owned `flutter/assets` pubspec entry for `web-guide/`).
/// After load, the initial station is selected via the page's
/// `window.RailMateGuide.showStation(code)` hook so one asset file serves
/// all demo stations.
///
/// Offline/no-network behavior is genuine degradation, never faked content:
/// - If the bundled asset itself cannot load (e.g. assets not wired yet),
///   a real offline message with a retry button is shown.
/// - If the asset loads but CDN libraries (Leaflet/GSAP) are unreachable,
///   the page renders its own static fallback content and offline notes (see
///   `web-guide/guide.js`).
class GuideWebViewScreen extends StatefulWidget {
  final StationGuide guide;

  const GuideWebViewScreen({super.key, required this.guide});

  @override
  State<GuideWebViewScreen> createState() => _GuideWebViewScreenState();
}

class _GuideWebViewScreenState extends State<GuideWebViewScreen> {
  late final WebViewController _controller;
  bool _loadFailed = false;

  /// True once the page reports it finished loading; drives the 220 ms fade
  /// (motion matrix: "WebView | loaded | opacity | 220 ms | reduced: instant").
  bool _pageLoaded = false;

  /// Turns on a "still loading" hint when the page takes noticeably long, so
  /// the screen is never an unexplained blank rectangle.
  bool _slow = false;
  Timer? _slowTimer;

  @override
  void initState() {
    super.initState();
    final String code = normalizeGuideStationCode(widget.guide.stationCode);
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFFF4F7F9))
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            // Select the requested station on the parameterized page.
            // Guarded in-page; a no-op if the hook is missing.
            // P41: optional Google Maps key from --dart-define. Empty by
            // default, so the proven OSM map is untouched.
            final String mapConfig = GuideMapConfig.configScript();
            if (mapConfig.isNotEmpty) {
              unawaited(_controller.runJavaScript(mapConfig));
            }
            _controller.runJavaScript(
              "if (window.RailMateGuide) { window.RailMateGuide.showStation('$code'); }",
            );
            // The Flutter wrapper and the page must stay visually consistent,
            // so the WebView is only revealed once the page has painted.
            _slowTimer?.cancel();
            if (mounted) {
              setState(() {
                _pageLoaded = true;
                _slow = false;
              });
            }
          },
          onWebResourceError: (WebResourceError error) {
            // Main-frame failures (e.g. asset missing) degrade to the
            // offline message. Sub-resource CDN failures are handled by
            // the page itself; only surface main-frame errors here.
            if (error.isForMainFrame ?? false) {
              // Consumer gate: the platform error description never reaches
              // the UI — the offline message below is the whole story.
              if (mounted) setState(() => _loadFailed = true);
            }
          },
          // The guide is a bundled document. A link inside it (the OSM
          // attribution, the Wikimedia credit) must not navigate the whole
          // WebView away: that would replace the station picker with a web
          // page and lose the selected station.
          onNavigationRequest: (NavigationRequest request) {
            final Uri? uri = Uri.tryParse(request.url);
            final bool bundled =
                request.url.startsWith('file:') ||
                request.url.startsWith('about:') ||
                (uri != null && uri.scheme == 'data');
            if (bundled) return NavigationDecision.navigate;
            if (uri != null &&
                (uri.scheme == 'https' || uri.scheme == 'http')) {
              unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
            }
            return NavigationDecision.prevent;
          },
        ),
      );
    // Android WebView defaults to "media needs a user gesture", and in-app
    // taps on the platform view do not reliably count for the HTML5 player, so
    // the Station Guide video stayed at 0:00 on the emulator. Allowing muted
    // playback lets the page's own player start; audio still needs an explicit
    // unmute from the user (the page ships the clip muted).
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform.setMediaPlaybackRequiresUserGesture(false));
    }
    _loadGuide();
    // A hung/slow page must not look like a blank screen forever.
    _slowTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && !_pageLoaded) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadGuide() async {
    try {
      await _controller.loadFlutterAsset(guideAssetPath);
    } catch (_) {
      // e.g. web-guide/ assets not yet registered in pubspec.yaml.
      // Consumer gate: the raw error never reaches the UI.
      if (mounted) {
        setState(() => _loadFailed = true);
      }
    }
  }

  void _retry() {
    setState(() {
      _loadFailed = false;
      _pageLoaded = false;
    });
    _loadGuide();
  }

  @override
  Widget build(BuildContext context) {
    final bool reduced = ReducedMotion.isReduced(context);
    final Widget webView = WebViewWidget(controller: _controller);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0E5A66),
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.chevron_left),
          onPressed: () => Navigator.maybePop(context),
        ),
        title: Text('${widget.guide.stationName} guide'),
      ),
      body: _loadFailed
          ? _buildOffline(context)
          : Stack(
              children: <Widget>[
                AnimatedOpacity(
                  // Held at zero opacity until the page reports it finished,
                  // so the reader never sees a half-painted page; instant when
                  // reduced motion is on.
                  opacity: _pageLoaded ? 1.0 : 0.0,
                  duration: reduced ? Duration.zero : AppMotion.standard,
                  curve: AppMotion.enter,
                  child: webView,
                ),
                if (!_pageLoaded)
                  Positioned.fill(
                    child: ColoredBox(
                      color: const Color(0xFFF4F7F9),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const SizedBox(
                              width: 28,
                              height: 28,
                              child: CircularProgressIndicator(
                                strokeWidth: 3,
                                color: Color(0xFF0E5A66),
                              ),
                            ),
                            const SizedBox(height: 14),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 32,
                              ),
                              child: Text(
                                _slow
                                    ? 'Still loading the guide…\nThis can take '
                                          'a moment on a slow connection.'
                                    : 'Loading the interactive guide…',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: Color(0xFF5B6B73),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildOffline(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.wifi_off, size: 48, color: Color(0xFF0E5A66)),
            const SizedBox(height: 12),
            const Text(
              'Guide unavailable offline',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'The interactive guide page could not be loaded. '
              'Your saved offline guide details are still available on the '
              'previous screen. DEMONSTRATION ONLY.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _retry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
