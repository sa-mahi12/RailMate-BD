/// P43 follow-up — the signed-in reader's own "hidden posts" list.
///
/// Hiding is private: the author is never told and there is no counter. This
/// screen is the undo surface, so it is the only place a hidden post's body is
/// still readable. The list is server-side (`my_hidden_posts()`), so a hide
/// made on one device is undoable on another.
library;

import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../../../design/state/state.dart';
import 'relative_time.dart';

/// One row from `my_hidden_posts()`.
class HiddenPost {
  const HiddenPost({
    required this.id,
    required this.body,
    required this.author,
    required this.hiddenAt,
  });

  final String id;
  final String body;
  final String author;
  final DateTime hiddenAt;

  factory HiddenPost.fromMap(Map<String, dynamic> map) {
    final Object? hiddenAt = map['hidden_at'];
    return HiddenPost(
      id: (map['id'] ?? '').toString(),
      body: (map['body'] ?? '').toString(),
      author: (map['author'] ?? 'Traveller').toString(),
      hiddenAt: hiddenAt is String
          ? DateTime.tryParse(hiddenAt)?.toLocal() ?? DateTime.now()
          : DateTime.now(),
    );
  }
}

/// List of posts this account hid for itself, newest hide first.
class HiddenPostsScreen extends StatefulWidget {
  /// Loads the caller's hidden posts (production: `my_hidden_posts()`).
  final Future<List<HiddenPost>> Function() fetch;

  /// Deletes one hide row (production: delete from `post_hides`).
  final Future<void> Function(String postId) unhide;

  const HiddenPostsScreen({
    super.key,
    required this.fetch,
    required this.unhide,
  });

  @override
  State<HiddenPostsScreen> createState() => _HiddenPostsScreenState();
}

class _HiddenPostsScreenState extends State<HiddenPostsScreen> {
  List<HiddenPost>? _rows;
  String? _error;
  bool _loading = true;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<HiddenPost> rows = await widget.fetch();
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = "Couldn't load your hidden posts. Try again.";
        _loading = false;
      });
    }
  }

  Future<void> _unhide(HiddenPost post) async {
    setState(() => _busyId = post.id);
    try {
      await widget.unhide(post.id);
      if (!mounted) return;
      setState(() {
        _rows = <HiddenPost>[
          for (final HiddenPost row in _rows ?? const <HiddenPost>[])
            if (row.id != post.id) row,
        ];
        _busyId = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = "Couldn't unhide that post. Try again.";
        _busyId = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.pageBackground,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.onPrimary,
        title: const Text('Hidden posts'),
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 3,
          semanticsLabel: 'Loading hidden posts',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    final List<HiddenPost> rows = _rows ?? const <HiddenPost>[];
    if (error != null && rows.isEmpty) {
      return ErrorState(
        title: "Couldn't load hidden posts",
        message: error,
        onRetry: _load,
      );
    }
    if (rows.isEmpty) {
      return const EmptyState(
        title: 'No hidden posts',
        message:
            'Hiding a post removes it from your board only. The author is '
            'never told, and you can unhide it here at any time.',
        icon: Icons.visibility_off_outlined,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s8),
              child: Text(
                error,
                style: const TextStyle(fontSize: 12, color: AppColors.danger),
              ),
            ),
          for (final HiddenPost post in rows)
            Container(
              margin: const EdgeInsets.only(bottom: AppSpacing.s8),
              padding: const EdgeInsets.all(AppSpacing.s12),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: AppRadii.cardRadius,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    post.author,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    post.body,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.body,
                  ),
                  const SizedBox(height: AppSpacing.s4),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          'Hidden ${formatRelativeTime(post.hiddenAt)}',
                          style: AppTypography.caption,
                        ),
                      ),
                      TextButton(
                        onPressed: _busyId == post.id
                            ? null
                            : () => _unhide(post),
                        child: Text(_busyId == post.id ? 'Working…' : 'Unhide'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
