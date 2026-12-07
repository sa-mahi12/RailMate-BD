import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../../../design/state/state.dart';
import '../comments/comment_subscription.dart';
import '../comments/comment_thread.dart';
import '../media/attachment_view.dart';
import '../media/post_media.dart';
import '../ratings/rating_realtime.dart';
import '../ratings/rating_state.dart';
import '../reactions/reaction_realtime.dart';
import '../reactions/reaction_state.dart';
import 'post.dart';
import 'post_card.dart';
import 'post_feed_state.dart';

/// Fixed-size shimmer cards shown while the feed loads. Static under reduced
/// motion; the layout does not jump when real cards arrive.
class _FeedLoadingSkeleton extends StatelessWidget {
  const _FeedLoadingSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: const [
        SkeletonBlock(height: 120, borderRadius: 16),
        SizedBox(height: 12),
        SkeletonBlock(height: 120, borderRadius: 16),
        SizedBox(height: 12),
        SkeletonBlock(height: 120, borderRadius: 16),
      ],
    );
  }
}

/// Journey Board feed screen (packet A07, R-13; image display in F11).
///
/// Visual tokens per `design/UI_VISUAL_SPEC.md`: page bg `#F4F7F9`, teal
/// header block (`#0E5A66`) with rounded bottom corners, white post cards
/// (radius 16, 16 padding). Covers loading/error/empty states.
///
/// Images render ONLY from a confirmed remote `imagePath` resolved through
/// [imageUrlFor] into a display URL (public `post-media` URL — the bucket
/// is world-readable per migration `20260927000004`, so no signed URL is
/// needed). Local previews are never rendered here. When [imageUrlFor] is
/// null (URL resolution not wired yet) or resolves to null, posts with an
/// `imagePath` fall back to the 'Photo attached' badge instead of a broken
/// image.
///
/// Per-post engagement (F13b): each card hosts a [PostEngagement] section
/// (own `ReactionState`/`RatingState`, authoritative aggregates, optimistic
/// toggles reconciled by refresh) when all six reaction/rating seams are
/// provided — production passes the coordinator-wired `AppDependencies`
/// closures plus [currentUserId]; null seams (default) hide the section so
/// existing callers render exactly the old card. Signed-out readers
/// ([currentUserId] null) see aggregates read-only with a sign-in hint.
///
/// Cursor pagination (F13b): a paged [PostFeedState] ([fetchPage] wired)
/// shows an honest trailer row — spinner while paging, the genuine error
/// with Retry on page failure (rows kept), else Load more. Window-mode
/// feeds show no trailer.
///
/// V4 P20 polish (behavior unchanged): header entrance with `PressScale` on
/// compose, a fixed-size skeleton while loading, the P26 ErrorState/EmptyState
/// with the same copy ('Could not load posts.' / 'No posts yet'), a
/// staggered per-card entrance, and a readable relative timestamp via
/// [formatRelativeTime] (replacing the raw `toString()` dump).
class BoardFeedScreen extends StatelessWidget {
  /// Feed state (owned by the caller; call [PostFeedState.load] first).
  final PostFeedState feed;

  /// Opens the composer. Null hides the action button.
  final VoidCallback? onCompose;

  /// P43: opens the signed-in author's own posts (edit/delete/manage).
  final VoidCallback? onOpenMyPosts;

  /// Resolves a stored `posts.image_path` into a display URL.
  /// Production wiring closes over the hosted Supabase URL
  /// (`(path) => signedMediaUrls.urlFor(path)`; P43 signs `post-media`).
  /// Null keeps the badge fallback (never a broken image).
  final ResolveBoardImageUrl? imageUrlFor;

  /// Reaction seams for the per-post engagement section. All six
  /// reaction/rating seams must be non-null for the section to render.
  final FetchReactions? fetchReactions;
  final UpsertReactionRow? upsertReaction;
  final DeleteReactionRow? deleteReaction;

  /// Rating seams for the per-post engagement section (see above).
  final FetchRatings? fetchRatings;
  final UpsertRatingRow? upsertRating;
  final DeleteRatingRow? deleteRating;

  /// Comment seams for the per-post comments section. All three must be
  /// non-null for the section to render (same rule as engagement).
  final FetchComments? fetchComments;
  final AddCommentRow? addComment;
  final DeleteCommentRow? deleteComment;

  /// P43 comment seams (replies, own-row edit, report).
  final AddCommentReplyRow? addReply;
  final UpdateCommentRow? updateComment;
  final Future<void> Function(String commentId)? onReportComment;

  /// Current author uid for the engagement section. Null (default) renders
  /// aggregates read-only with a sign-in hint.
  final String? currentUserId;

  /// Optional cross-client streams (one shared channel each, mapped by the
  /// composition root). Null keeps every card non-live, exactly as before.
  final Stream<CommentRealtimeEvent>? commentEvents;
  final Stream<ReactionRealtimeEvent>? reactionEvents;

  /// Shared signal fired when the app resumes. Forwarded to every card so
  /// reactions, ratings and an already-open comment thread re-read the rows
  /// realtime could not replay while the socket was down.
  final Listenable? refreshSignal;

  /// Cross-client stream for `public.post_ratings` (1-5 star ratings), the
  /// same shared-channel pattern as comments/reactions.
  final Stream<RatingRealtimeEvent>? ratingEvents;

  /// P42: Storage → public URL resolver for uploaded attachments.
  final ResolveAttachmentUrl? resolveAttachmentUrl;

  /// P42: external link opener (url_launcher in production).
  final OpenExternalUrl? openExternal;

  /// P42: native share sheet for one post (canonical URL included).
  final void Function(Post post)? onShare;

  /// P42: copy the canonical post URL.
  final void Function(Post post)? onCopyLink;

  /// P42: report one post.
  final void Function(Post post)? onReportPost;

  /// P43: author actions offered from the card menu.
  final void Function(Post post)? onEditPost;
  final void Function(Post post)? onDeletePost;

  /// P43: reader actions offered from the card menu (hide is reversible).
  final void Function(Post post)? onHidePost;
  final void Function(Post post)? onBlockAuthor;

  /// P42: open the author's public profile.
  final void Function(Post post)? onOpenProfile;

  const BoardFeedScreen({
    super.key,
    required this.feed,
    this.onCompose,
    this.onOpenMyPosts,
    this.imageUrlFor,
    this.fetchReactions,
    this.upsertReaction,
    this.deleteReaction,
    this.fetchRatings,
    this.upsertRating,
    this.deleteRating,
    this.fetchComments,
    this.addComment,
    this.deleteComment,
    this.addReply,
    this.updateComment,
    this.onReportComment,
    this.currentUserId,
    this.commentEvents,
    this.reactionEvents,
    this.refreshSignal,
    this.ratingEvents,
    this.resolveAttachmentUrl,
    this.openExternal,
    this.onShare,
    this.onCopyLink,
    this.onReportPost,
    this.onEditPost,
    this.onDeletePost,
    this.onHidePost,
    this.onBlockAuthor,
    this.onOpenProfile,
  });

  /// True when the pagination trailer row applies: a page is loading, the
  /// last page load failed (Retry), or more pages exist (Load more).
  /// Window-mode feeds never show it ([PostFeedState.hasMore] false,
  /// [PostFeedState.pageError] null, [PostFeedState.isLoadingMore] false).
  bool get _showTrailer =>
      feed.isLoadingMore || feed.pageError != null || feed.hasMore;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: feed,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFFF4F7F9),
          body: Column(
            children: [
              FadeSlideIn(
                child: Container(
                  width: double.infinity,
                  padding: EdgeInsets.fromLTRB(
                    16,
                    MediaQuery.paddingOf(context).top + 12,
                    16,
                    20,
                  ),
                  decoration: const BoxDecoration(
                    color: Color(0xFF0E5A66),
                    borderRadius: BorderRadius.vertical(
                      bottom: Radius.circular(24),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Journey Board',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (onOpenMyPosts != null)
                        IconButton(
                          tooltip: 'My posts',
                          onPressed: onOpenMyPosts,
                          icon: const Icon(
                            Icons.manage_accounts_outlined,
                            color: Colors.white,
                          ),
                        ),
                      if (onCompose != null)
                        PressScale(
                          onTap: onCompose,
                          semanticsLabel: 'New post',
                          child: IconButton(
                            tooltip: 'New post',
                            onPressed: onCompose,
                            icon: const Icon(
                              Icons.add_circle_outline,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(child: _body(context)),
            ],
          ),
        );
      },
    );
  }

  Widget _body(BuildContext context) {
    if (feed.isLoading && feed.posts.isEmpty) {
      return const _FeedLoadingSkeleton();
    }
    if (feed.status == PostFeedStatus.error && feed.posts.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ErrorState(
            message: 'Could not load posts.',
            retryLabel: 'Retry',
            onRetry: feed.load,
          ),
        ),
      );
    }
    if (feed.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: EmptyState(
            icon: Icons.forum_outlined,
            title: 'No posts yet',
            message: 'Be the first to share a journey tip.',
            actionLabel: onCompose == null ? null : 'Write the first post',
            onAction: onCompose,
          ),
        ),
      );
    }
    // A failed refresh keeps the rows it already has; say so instead of
    // silently showing stale content.
    final bool showErrorBanner =
        feed.status == PostFeedStatus.error && feed.posts.isNotEmpty;
    return RefreshIndicator(
      onRefresh: feed.refresh,
      child: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount:
            feed.posts.length +
            (_showTrailer ? 1 : 0) +
            (showErrorBanner ? 1 : 0),
        itemBuilder: (context, i) {
          if (showErrorBanner && i == 0) return _staleBanner();
          final int index = showErrorBanner ? i - 1 : i;
          if (index >= feed.posts.length) return _trailer();
          final post = feed.posts[index];
          return FadeSlideIn(
            // Staggered entrance, 40 ms step, per the V4 motion matrix.
            delay: Duration(milliseconds: 40 * i.clamp(0, 6)),
            child: BoardPostCard(
              post: post,
              imageUrlFor: imageUrlFor,
              resolveAttachmentUrl: resolveAttachmentUrl,
              openExternal: openExternal,
              currentUserId: currentUserId,
              fetchReactions: fetchReactions,
              upsertReaction: upsertReaction,
              deleteReaction: deleteReaction,
              fetchRatings: fetchRatings,
              upsertRating: upsertRating,
              deleteRating: deleteRating,
              fetchComments: fetchComments,
              addComment: addComment,
              deleteComment: deleteComment,
              addReply: addReply,
              updateComment: updateComment,
              onReportComment: onReportComment,
              commentEvents: commentEvents,
              reactionEvents: reactionEvents,
              ratingEvents: ratingEvents,
              refreshSignal: refreshSignal,
              onShare: onShare == null ? null : () => onShare!(post),
              onCopyLink: onCopyLink == null ? null : () => onCopyLink!(post),
              onReportPost: onReportPost == null
                  ? null
                  : () => onReportPost!(post),
              onEditPost: onEditPost == null ? null : () => onEditPost!(post),
              onDeletePost: onDeletePost == null
                  ? null
                  : () => onDeletePost!(post),
              onHidePost: onHidePost == null ? null : () => onHidePost!(post),
              onBlockAuthor: onBlockAuthor == null
                  ? null
                  : () => onBlockAuthor!(post),
              onOpenProfile: onOpenProfile == null
                  ? null
                  : () => onOpenProfile!(post),
            ),
          );
        },
      ),
    );
  }

  /// Honest pagination trailer: a spinner while a page is in flight, the
  /// genuine page error with Retry on failure (loaded rows are kept), else
  /// the Load more action. Only built when [_showTrailer] is true.
  Widget _staleBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4E5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          const Expanded(
            child: Text(
              "Couldn't refresh. Showing the last loaded posts.",
              style: TextStyle(fontSize: 12),
            ),
          ),
          TextButton(onPressed: feed.refresh, child: const Text('Retry')),
        ],
      ),
    );
  }

  Widget _trailer() {
    if (feed.isLoadingMore) {
      // P32: slim skeleton bar instead of a bare spinner; matches the card
      // rhythm and does not shift the list.
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: SkeletonBlock(height: 24, borderRadius: 12),
      );
    }
    if (feed.pageError != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text(
              "Couldn't load more.",
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(width: 8),
            TextButton(onPressed: feed.loadMore, child: const Text('Retry')),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Center(
        child: OutlinedButton(
          onPressed: feed.loadMore,
          child: const Text('Load more'),
        ),
      ),
    );
  }
}
