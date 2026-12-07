/// P43 — "My posts": the signed-in author's own Journey Board posts.
///
/// One place to open, edit, delete and copy the link of a published post.
/// Every backend effect is injected ([fetchMyPosts], [deletePost],
/// [copyText]); the screen itself never touches Supabase. Honest states:
/// loading, load error with Retry, empty, and a pending-media banner that is
/// shown instead of claiming the deleted files were removed.
library;

import 'package:flutter/material.dart';

import '../../../design/state/state.dart';
import '../share/post_links.dart';
import 'my_posts_state.dart';
import 'post.dart';
import 'post_actions.dart';
import 'relative_time.dart';

class MyPostsScreen extends StatefulWidget {
  /// Loader for the author's own posts (hosted Supabase in production).
  final FetchMyPosts fetchMyPosts;

  /// Cleanup-aware author delete (hosted Supabase in production).
  final DeleteMyPost deletePost;

  /// Pending cleanup retry. Null hides the Retry action on the banner.
  final RetryMyMediaCleanup? retryMediaCleanup;

  /// Signed-in author. Used to filter rows and gate author actions; the
  /// database still enforces ownership.
  final String? currentUserId;

  /// Loader window size.
  final int limit;

  /// Opens the post permalink. Null hides the action.
  final void Function(Post post)? onOpenPost;

  /// Opens the edit composer prefilled with [Post]. Null hides the action.
  /// Opens the editor for [post]; awaited so the list can refresh afterwards.
  final Future<void> Function(Post post)? onEditPost;

  /// Clipboard write. Null hides "Copy link" (no silent no-op).
  final Future<bool> Function(String text)? copyText;

  const MyPostsScreen({
    super.key,
    required this.fetchMyPosts,
    required this.deletePost,
    this.retryMediaCleanup,
    this.currentUserId,
    this.limit = MyPostsState.defaultLimit,
    this.onOpenPost,
    this.onEditPost,
    this.copyText,
  });

  @override
  State<MyPostsScreen> createState() => _MyPostsScreenState();
}

class _MyPostsScreenState extends State<MyPostsScreen> {
  late final MyPostsState _state;

  @override
  void initState() {
    super.initState();
    _state = MyPostsState(
      fetchMyPosts: widget.fetchMyPosts,
      deletePost: widget.deletePost,
      retryMediaCleanup: widget.retryMediaCleanup,
      currentUserId: widget.currentUserId,
      limit: widget.limit,
    );
    _state.load();
  }

  @override
  void dispose() {
    _state.dispose();
    super.dispose();
  }

  /// Confirms, then deletes through the state (author-only).
  Future<void> _delete(Post post) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Delete post?'),
        content: const Text(
          'This removes the post and its attachments. This cannot be undone.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final bool ok = await _state.delete(post);
    if (!mounted) return;
    final String message = ok
        ? (_state.cleanupMessage ?? 'Post deleted.')
        : (_state.actionError ?? "Couldn't delete the post. Please try again.");
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  /// Copies the canonical permalink (same URL the website and share sheet use).
  Future<void> _copy(Post post) async {
    final String? id = post.id;
    final Future<bool> Function(String text)? copy = widget.copyText;
    if (id == null || id.isEmpty || copy == null) return;
    final bool ok = await copy(postPermalink(id));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'Link copied' : "Couldn't copy the link.")),
    );
  }

  /// Retries the queued object deletes and reports the honest outcome.
  Future<void> _retryCleanup() async {
    final bool ok = await _state.retryCleanup();
    if (!mounted) return;
    final String message = ok
        ? 'Media cleanup finished.'
        : (_state.actionError ?? 'Media cleanup is still pending.');
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _state,
      builder: (BuildContext context, Widget? _) {
        return Scaffold(
          backgroundColor: const Color(0xFFF4F7F9),
          appBar: AppBar(
            backgroundColor: const Color(0xFF0E5A66),
            foregroundColor: Colors.white,
            title: const Text('My posts'),
            actions: <Widget>[
              IconButton(
                tooltip: 'Refresh',
                onPressed: _state.isLoading ? null : _state.refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: _body(),
        );
      },
    );
  }

  Widget _body() {
    if (_state.isLoading && _state.posts.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? error = _state.errorMessage;
    if (error != null && _state.posts.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ErrorState(
            title: 'Could not load your posts',
            message: error,
            retryLabel: 'Retry',
            onRetry: _state.load,
          ),
        ),
      );
    }
    if (_state.isEmpty && _state.cleanupMessage == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: EmptyState(
            icon: Icons.forum_outlined,
            title: 'No posts yet',
            message: 'Posts you publish on the Journey Board appear here.',
            actionLabel: 'Refresh',
            onAction: _state.load,
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _state.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (_state.cleanupMessage != null) _cleanupBanner(),
          if (_state.posts.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'No posts yet.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Color(0xFF5B6B73)),
              ),
            ),
          for (final Post post in _state.posts) _postTile(post),
        ],
      ),
    );
  }

  /// Pending-media banner: the objects are NOT confirmed removed, so the copy
  /// says so and offers a retry. Never a success claim.
  Widget _cleanupBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4E5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE8C27A)),
      ),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.cloud_off_outlined,
            size: 18,
            color: Color(0xFF8A5A00),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _state.cleanupMessage!,
              style: const TextStyle(fontSize: 12, color: Color(0xFF6B4700)),
            ),
          ),
          if (_state.canRetryCleanup)
            TextButton(
              onPressed: _state.retryingCleanup ? null : _retryCleanup,
              child: const Text('Retry'),
            ),
        ],
      ),
    );
  }

  Widget _postTile(Post post) {
    final bool own = canEditPost(post, widget.currentUserId);
    final int attachments =
        post.attachments.length +
        (post.imagePath != null && post.attachments.isEmpty ? 1 : 0);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 8,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            post.body,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              if (post.isEdited) ...<Widget>[
                const Text(
                  Post.editedLabel,
                  style: TextStyle(
                    fontSize: 11,
                    color: Color(0xFF0E5A66),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  '·',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                formatRelativeTime(post.createdAt),
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
              if (attachments > 0) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  attachments == 1
                      ? '1 attachment'
                      : '$attachments attachments',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
              const Spacer(),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              if (widget.onOpenPost != null)
                TextButton.icon(
                  onPressed: () => widget.onOpenPost!(post),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: const Text('Open', style: TextStyle(fontSize: 12)),
                ),
              if (own && widget.onEditPost != null)
                IconButton(
                  tooltip: 'Edit post',
                  visualDensity: VisualDensity.compact,
                  onPressed: () async {
                    await widget.onEditPost!(post);
                    // The editor pops after saving; reconcile from the server
                    // so the row does not keep showing the old body.
                    if (mounted) await _state.refresh();
                  },
                  icon: const Icon(Icons.edit_outlined, size: 18),
                ),
              if (widget.copyText != null)
                IconButton(
                  tooltip: 'Copy link',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _copy(post),
                  icon: const Icon(Icons.link, size: 18),
                ),
              const Spacer(),
              if (own)
                IconButton(
                  tooltip: 'Delete post',
                  visualDensity: VisualDensity.compact,
                  onPressed: _state.deleting ? null : () => _delete(post),
                  icon: const Icon(
                    Icons.delete_outline,
                    size: 18,
                    color: Color(0xFFE5484D),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
