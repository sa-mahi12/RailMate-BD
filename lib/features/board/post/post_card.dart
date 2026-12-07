/// One Journey Board post card (P42): safe author identity, body, typed
/// attachments, engagement, comments, share/copy/report actions and time.
///
/// Shared by the feed and the single-post permalink screen so a post looks the
/// same in both places. Every backend effect arrives through injected seams;
/// the card itself performs no I/O beyond rendering the resolved media URLs.
library;

import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../comments/comment_section.dart';
import '../comments/comment_subscription.dart';
import '../comments/comment_thread.dart';
import '../media/attachment_view.dart';
import '../media/post_attachment.dart';
import '../media/post_media.dart';
import '../ratings/rating_realtime.dart';
import '../ratings/rating_state.dart';
import '../reactions/reaction_realtime.dart';
import '../reactions/reaction_state.dart';
import 'post.dart';
import 'post_engagement.dart';
import 'relative_time.dart';

class BoardPostCard extends StatelessWidget {
  final Post post;

  /// Legacy single-image resolver (`posts.image_path`).
  final ResolveBoardImageUrl? imageUrlFor;

  /// P42 attachment Storage resolver.
  final ResolveAttachmentUrl? resolveAttachmentUrl;

  /// External link opener.
  final OpenExternalUrl? openExternal;

  final String? currentUserId;
  final FetchReactions? fetchReactions;
  final UpsertReactionRow? upsertReaction;
  final DeleteReactionRow? deleteReaction;
  final FetchRatings? fetchRatings;
  final UpsertRatingRow? upsertRating;
  final DeleteRatingRow? deleteRating;
  final FetchComments? fetchComments;
  final AddCommentRow? addComment;
  final DeleteCommentRow? deleteComment;

  /// P43 comment seams: one-level replies, own-row edits and reporting.
  final AddCommentReplyRow? addReply;
  final UpdateCommentRow? updateComment;
  final Future<void> Function(String commentId)? onReportComment;
  final Stream<CommentRealtimeEvent>? commentEvents;
  final Stream<ReactionRealtimeEvent>? reactionEvents;
  final Stream<RatingRealtimeEvent>? ratingEvents;

  /// Shared resume signal forwarded to the engagement section (reaction and
  /// rating re-reads) and to the comment thread.
  final Listenable? refreshSignal;

  /// Native share sheet for this post (canonical URL included).
  final VoidCallback? onShare;

  /// Copy the canonical URL to the clipboard.
  final VoidCallback? onCopyLink;

  /// Report this post (opens the report dialog).
  final VoidCallback? onReportPost;

  /// Open the author's public profile page.
  final VoidCallback? onOpenProfile;

  /// Author-only: open the prefilled editor.
  final VoidCallback? onEditPost;

  /// Author-only: confirm and delete this post.
  final VoidCallback? onDeletePost;

  /// Reader-only: hide this post for the current account (reversible).
  final VoidCallback? onHidePost;

  /// Reader-only: block the author from this card.
  final VoidCallback? onBlockAuthor;

  /// Test seam: provider embeds are skipped when false.
  final bool allowEmbeds;

  const BoardPostCard({
    super.key,
    required this.post,
    this.imageUrlFor,
    this.resolveAttachmentUrl,
    this.openExternal,
    this.currentUserId,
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
    this.commentEvents,
    this.reactionEvents,
    this.ratingEvents,
    this.refreshSignal,
    this.onShare,
    this.onCopyLink,
    this.onReportPost,
    this.onOpenProfile,
    this.onEditPost,
    this.onDeletePost,
    this.onHidePost,
    this.onBlockAuthor,
    this.allowEmbeds = true,
  });

  bool get _engagementWired =>
      fetchReactions != null &&
      upsertReaction != null &&
      deleteReaction != null &&
      fetchRatings != null &&
      upsertRating != null &&
      deleteRating != null &&
      post.id != null &&
      post.id!.isNotEmpty;

  bool get _commentsWired =>
      fetchComments != null &&
      addComment != null &&
      deleteComment != null &&
      post.id != null &&
      post.id!.isNotEmpty;

  bool get _hasActions => onShare != null || onCopyLink != null;

  /// True when the signed-in reader wrote this post, so the menu offers the
  /// author actions (edit/delete) instead of the reader actions (hide/report/
  /// block). Unknown viewer (null uid) counts as a reader.
  bool get _isAuthor {
    final String? uid = currentUserId;
    return uid != null && uid.isNotEmpty && uid == post.userId;
  }

  bool get _hasMenu => _isAuthor
      ? (onEditPost != null || onDeletePost != null)
      : (onHidePost != null || onReportPost != null || onBlockAuthor != null);

  @override
  Widget build(BuildContext context) {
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
          // Controls never depend on the author card being loaded: a row with
          // no public profile still offers its menu, just without a header.
          if (post.author != null || _hasMenu) ...<Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: post.author != null
                      ? _authorHeader(context)
                      : const SizedBox.shrink(),
                ),
                if (_hasMenu) _postMenu(context),
              ],
            ),
            const SizedBox(height: 10),
          ],
          _ExpandableBody(text: post.body),
          if (post.attachments.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            _attachments(context),
          ],
          // Legacy single-image rows stay visible even before the backfill
          // runs (and for any row inserted by an older client).
          if (post.imagePath != null && post.attachments.isEmpty) ...<Widget>[
            const SizedBox(height: 8),
            _legacyImage(),
          ],
          if (_engagementWired) ...<Widget>[
            const SizedBox(height: 8),
            PostEngagement(
              key: ValueKey<String>('engagement-${post.id}'),
              post: post,
              currentUserId: currentUserId,
              fetchReactions: fetchReactions!,
              upsertReaction: upsertReaction!,
              deleteReaction: deleteReaction!,
              fetchRatings: fetchRatings!,
              upsertRating: upsertRating!,
              deleteRating: deleteRating!,
              realtime: reactionEvents,
              ratingRealtime: ratingEvents,
              refreshSignal: refreshSignal,
            ),
          ],
          if (_commentsWired) ...<Widget>[
            const SizedBox(height: 8),
            CommentSection(
              key: ValueKey<String>('comments-${post.id}'),
              postId: post.id!,
              currentUserId: currentUserId,
              fetchComments: fetchComments!,
              addComment: addComment!,
              deleteComment: deleteComment!,
              addReply: addReply,
              updateComment: updateComment,
              onReport: onReportComment,
              realtime: commentEvents,
              refreshSignal: refreshSignal,
            ),
          ],
          if (_hasActions) ...<Widget>[
            const SizedBox(height: 4),
            _actionRow(context),
          ],
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              const Spacer(),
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
            ],
          ),
        ],
      ),
    );
  }

  Widget _authorHeader(BuildContext context) {
    final profile = post.author;
    final String label = profile?.identityLine ?? 'Traveller';
    final String initials = profile?.initials ?? '?';
    final Widget avatar = CircleAvatar(
      radius: 16,
      backgroundColor: const Color(0xFF0E5A66),
      child: Text(
        initials,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final Widget text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
        if (profile?.username != null && profile!.displayName.isNotEmpty)
          Text(
            profile.handle!,
            style: const TextStyle(fontSize: 11, color: Color(0xFF5B6B73)),
          ),
      ],
    );
    final Widget row = Row(
      children: <Widget>[
        avatar,
        const SizedBox(width: 8),
        Expanded(child: text),
      ],
    );
    if (profile == null || onOpenProfile == null) return row;
    return InkWell(
      onTap: onOpenProfile,
      borderRadius: BorderRadius.circular(8),
      child: row,
    );
  }

  Widget _attachments(BuildContext context) {
    final List<PostAttachment> items = post.attachments;
    final List<PostAttachment> images = items
        .where((PostAttachment a) => a.kind == PostAttachmentKind.image)
        .toList();
    final List<PostAttachment> others = items
        .where((PostAttachment a) => a.kind != PostAttachmentKind.image)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (images.isNotEmpty)
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (images.length == 1) {
                return BoardAttachmentView(
                  attachment: images.first,
                  resolveUrl: resolveAttachmentUrl,
                  openUrl: openExternal,
                  allowEmbeds: allowEmbeds,
                );
              }
              final bool two = images.length == 2;
              final double tileWidth = two
                  ? (constraints.maxWidth - 8) / 2
                  : (constraints.maxWidth - 16) / 3;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final PostAttachment image in images)
                    SizedBox(
                      width: tileWidth,
                      child: BoardAttachmentView(
                        attachment: image,
                        resolveUrl: resolveAttachmentUrl,
                        openUrl: openExternal,
                        allowEmbeds: allowEmbeds,
                      ),
                    ),
                ],
              );
            },
          ),
        for (final PostAttachment other in others) ...<Widget>[
          const SizedBox(height: 8),
          BoardAttachmentView(
            attachment: other,
            resolveUrl: resolveAttachmentUrl,
            openUrl: openExternal,
            allowEmbeds: allowEmbeds,
          ),
        ],
      ],
    );
  }

  Widget _legacyImage() {
    final String? url = _resolveLegacy();
    if (url == null) {
      return const Row(
        children: <Widget>[
          Icon(Icons.image_outlined, size: 14, color: Color(0xFF0E5A66)),
          SizedBox(width: 4),
          Text(
            'Photo attached',
            style: TextStyle(fontSize: 12, color: Color(0xFF0E5A66)),
          ),
        ],
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.network(
        url,
        width: double.infinity,
        fit: BoxFit.cover,
        semanticLabel: 'Attached photo',
        errorBuilder: (_, _, _) => const Row(
          children: <Widget>[
            Icon(Icons.image_outlined, size: 14, color: Color(0xFF0E5A66)),
            SizedBox(width: 4),
            Text(
              'Photo attached',
              style: TextStyle(fontSize: 12, color: Color(0xFF0E5A66)),
            ),
          ],
        ),
      ),
    );
  }

  String? _resolveLegacy() {
    final resolve = imageUrlFor;
    final String? path = post.imagePath;
    if (resolve == null || path == null || path.isEmpty) return null;
    try {
      final String? url = resolve(path);
      return (url == null || url.isEmpty) ? null : url;
    } catch (_) {
      return null;
    }
  }

  Widget _actionRow(BuildContext context) {
    return Row(
      children: <Widget>[
        if (onShare != null)
          PressScale(
            onTap: onShare,
            semanticsLabel: 'Share post',
            child: TextButton.icon(
              onPressed: onShare,
              icon: const Icon(Icons.ios_share, size: 16),
              label: const Text('Share', style: TextStyle(fontSize: 12)),
            ),
          ),
        if (onCopyLink != null)
          TextButton.icon(
            onPressed: onCopyLink,
            icon: const Icon(Icons.link, size: 16),
            label: const Text('Copy link', style: TextStyle(fontSize: 12)),
          ),
        const Spacer(),
      ],
    );
  }

  /// One overflow menu instead of scattered icons: the author sees edit/delete,
  /// every other reader sees hide/report/block. Items are built only when the
  /// host wired the seam, so a read-only card shows no menu at all.
  Widget _postMenu(BuildContext context) {
    return PopupMenuButton<_PostMenuAction>(
      key: ValueKey<String>('post-menu-${post.id}'),
      tooltip: 'Post actions',
      icon: const Icon(Icons.more_horiz, size: 20),
      // Keep the compact glyph but restore a real tap target (>=48dp) around
      // it; a zero-padded 20px icon is hard to hit on a feed card.
      padding: const EdgeInsets.all(8),
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      onSelected: (_PostMenuAction action) {
        switch (action) {
          case _PostMenuAction.edit:
            onEditPost?.call();
          case _PostMenuAction.delete:
            onDeletePost?.call();
          case _PostMenuAction.hide:
            onHidePost?.call();
          case _PostMenuAction.report:
            onReportPost?.call();
          case _PostMenuAction.block:
            onBlockAuthor?.call();
        }
      },
      itemBuilder: (BuildContext context) => <PopupMenuEntry<_PostMenuAction>>[
        if (_isAuthor && onEditPost != null)
          const PopupMenuItem<_PostMenuAction>(
            value: _PostMenuAction.edit,
            child: _MenuItem(icon: Icons.edit_outlined, label: 'Edit post'),
          ),
        if (_isAuthor && onDeletePost != null)
          const PopupMenuItem<_PostMenuAction>(
            value: _PostMenuAction.delete,
            child: _MenuItem(icon: Icons.delete_outline, label: 'Delete post'),
          ),
        if (!_isAuthor && onHidePost != null)
          const PopupMenuItem<_PostMenuAction>(
            value: _PostMenuAction.hide,
            child: _MenuItem(
              icon: Icons.visibility_off_outlined,
              label: 'Hide post',
            ),
          ),
        if (!_isAuthor && onReportPost != null)
          const PopupMenuItem<_PostMenuAction>(
            value: _PostMenuAction.report,
            child: _MenuItem(icon: Icons.flag_outlined, label: 'Report post'),
          ),
        if (!_isAuthor && onBlockAuthor != null)
          const PopupMenuItem<_PostMenuAction>(
            value: _PostMenuAction.block,
            child: _MenuItem(icon: Icons.block, label: 'Block author'),
          ),
      ],
    );
  }
}

/// Collapses long post bodies so one wall of text cannot push every other
/// card off the feed. Short posts render unchanged.
class _ExpandableBody extends StatefulWidget {
  final String text;

  const _ExpandableBody({required this.text});

  @override
  State<_ExpandableBody> createState() => _ExpandableBodyState();
}

class _ExpandableBodyState extends State<_ExpandableBody> {
  static const int _collapsedLines = 5;
  static const TextStyle _style = TextStyle(fontSize: 14, height: 1.35);

  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: widget.text, style: _style),
          maxLines: _collapsedLines,
          textDirection: Directionality.of(context),
        )..layout(maxWidth: constraints.maxWidth);
        final bool overflows = painter.didExceedMaxLines;
        painter.dispose();
        if (!overflows) {
          return Text(widget.text, style: _style);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              widget.text,
              style: _style,
              maxLines: _expanded ? null : _collapsedLines,
              overflow: _expanded ? TextOverflow.clip : TextOverflow.ellipsis,
            ),
            TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
                minimumSize: const Size(0, 40),
                alignment: Alignment.centerLeft,
                tapTargetSize: MaterialTapTargetSize.padded,
                foregroundColor: const Color(0xFF0E5A66),
              ),
              child: Text(
                _expanded ? 'Show less' : 'Read more',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MenuItem extends StatelessWidget {
  const _MenuItem({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 20, color: AppColors.secondaryText),
        const SizedBox(width: 12),
        Text(label),
      ],
    );
  }
}

enum _PostMenuAction { edit, delete, hide, report, block }
