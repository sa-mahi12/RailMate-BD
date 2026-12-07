import 'package:flutter/material.dart';

import '../board/media/attachment_view.dart';
import '../board/media/post_attachment.dart';

/// R-09 demo: an embedded YouTube player, reachable in one tap from the
/// course requirements screen so the teacher does not have to build a post.
///
/// The player is the same widget the Journey Board uses for a YouTube link, so
/// what is demonstrated here is the real feature, not a mock. A second field
/// accepts any YouTube/Vimeo URL and runs it through the same allowlist.
class DemoVideoScreen extends StatefulWidget {
  const DemoVideoScreen({super.key});

  /// Verified embeddable railway video (oEmbed 200, player loads).
  static const String defaultWatchUrl =
      'https://www.youtube.com/watch?v=YqPXxnaEUeE';

  @override
  State<DemoVideoScreen> createState() => _DemoVideoScreenState();
}

class _DemoVideoScreenState extends State<DemoVideoScreen> {
  static const Color _teal = Color(0xFF0E5A66);
  static const Color _page = Color(0xFFF4F7F9);

  final TextEditingController _url = TextEditingController(
    text: DemoVideoScreen.defaultWatchUrl,
  );

  String _title = 'Subarna Express train review';
  String? _error;
  int _generation = 0;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _apply() {
    final String raw = _url.text.trim();
    final String? embed = externalVideoEmbedUrl(raw);
    if (embed == null) {
      setState(() {
        _error =
            'Paste a YouTube or Vimeo link, e.g. '
            'https://www.youtube.com/watch?v=…';
      });
      return;
    }
    setState(() {
      _error = null;
      _title = externalVideoProviderFor(raw) == ExternalVideoProvider.vimeo
          ? 'Vimeo video'
          : 'YouTube video';
      _generation++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final String raw = _url.text.trim();
    final String? embed = externalVideoEmbedUrl(raw);
    return Scaffold(
      backgroundColor: _page,
      appBar: AppBar(
        backgroundColor: _teal,
        foregroundColor: Colors.white,
        title: const Text('Embedded video'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: <Widget>[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Requirement R-09',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: _teal,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'A video hosted outside the app (YouTube) plays inside it. '
                  'The player is loaded only when you tap Play, and the '
                  'address is checked against an allowlist before it reaches '
                  'the player.',
                  style: TextStyle(fontSize: 13, height: 1.35),
                ),
                const SizedBox(height: 10),
                const Text(
                  'DEMONSTRATION ONLY — the clip is third-party content and '
                  'not part of the app.',
                  style: TextStyle(fontSize: 11, color: Color(0xFF5B6B73)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (embed != null)
            BoardProviderEmbed(
              key: ValueKey<int>(_generation),
              embedUrl: embed,
              originalUrl: raw,
              title: _title,
              onOpenExternally: () => openExternalHttps(raw),
            )
          else
            const SizedBox.shrink(),
          const SizedBox(height: 18),
          Text(
            'Try another link',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _url,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _apply(),
            decoration: InputDecoration(
              labelText: 'YouTube or Vimeo URL',
              hintText: 'https://www.youtube.com/watch?v=…',
              errorText: _error,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: 'Load this video',
                onPressed: _apply,
                icon: const Icon(Icons.play_circle_outline),
              ),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Only YouTube and Vimeo links are accepted; every other address is '
            'rejected instead of being embedded.',
            style: TextStyle(fontSize: 11, color: Color(0xFF5B6B73)),
          ),
        ],
      ),
    );
  }
}
