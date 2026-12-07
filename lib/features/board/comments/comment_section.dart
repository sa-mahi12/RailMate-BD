import 'dart:async';

import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../../../design/state/state.dart';
import '../post/relative_time.dart';
import 'comment.dart';
import '../profile/public_profile.dart';
import 'comment_author.dart';
import 'comment_subscription.dart';
import 'comment_thread.dart';

/// Per-post comments section for one Journey Board feed card (B08 + P43).
///
/// Owns one [CommentThread] for [postId] (created in [initState], rebuilt when
/// the post or the signed-in account changes, disposed with this widget), so
/// threads on one card can never leak into another. Nothing here calls
/// Supabase directly — every side effect arrives through the injected seams
/// (coordinator-wired production closures, fakes in tests).
///
/// Consumer contract:
/// * Collapsed, the section is a single "Comments" row. The count is shown
///   only after a load (it is never guessed), so the first render reads
///   "Comments" with no number. Once loaded it counts parents **and** replies.
/// * Expanding loads the thread: skeleton while loading, Retry on error,
///   an honest empty state. Parents render newest-first and each parent is
///   followed by its replies oldest-first (a conversation reads downwards).
/// * Threading is one level. Only a parent offers Reply; a reply-to-reply is
///   refused here and by the `post_comments` trigger, so the client cannot
///   create a shape the database rejects.
/// * Authors are never identified by id: the reader's own rows read "You",
///   everyone else reads the [CommentAuthorProfiles] name — the same safe
///   rule the post cards use (display name, else `@username`, else
///   "Traveller"). A reply shows `Replying to <safe name>`; raw user ids and
///   raw comment ids never reach the screen.
/// * Signed-out readers see the rows read-only with a sign-in hint; the
///   composer, Reply, Edit, Delete and Report appear only for a signed-in
///   [currentUserId].
/// * Editing your own comment happens inline (1..500 chars), optimistically,
///   and rolls back if the injected update fails. The row then shows the
///   "Edited" marker, which comes from the server's `edited_at`.
/// * Deleting your own comment asks for confirmation first, and the
///   confirmation states how many replies go with it (the database cascades).
/// * Reporting is a callback only: [onReport] receives the comment id and the
///   composition root owns the dialog + insert. This file imports no
///   moderation type.
/// * Backend failures surface as one plain sentence. Raw exception text
///   (`mutationError`) is never printed.
/// * Loading is bounded to [kCommentParentPageSize] parents; "Load more"
///   reveals the next window (or fetches the next page through
///   [fetchCommentPage]). A realtime root insert does not push an
///   already-visible row out of the window.
/// * With [realtime] wired (production: one shared `public.post_comments`
///   channel mapped by the composition root), another traveller's INSERT,
///   UPDATE or DELETE — including a reply — is merged into an ALREADY LOADED
///   thread without a manual refresh. Events for other posts are ignored; an
///   update replaces the row in place; a delete removes the row and, when it
///   was a parent, its replies; a duplicate id never appears twice. Before the
///   first load nothing is merged (the count is never guessed); [load] remains
///   the only initial reader.
class CommentSection extends StatefulWidget {
  /// Parent post id. All rows belong to this post.
  final String postId;

  /// Current author uid. Null/empty means signed out (read-only).
  final String? currentUserId;

  /// Injected comment seams (production: coordinator-wired closures).
  final FetchComments fetchComments;
  final AddCommentRow addComment;
  final DeleteCommentRow deleteComment;

  /// Injected reply insert. Null hides Reply (the feature is simply absent
  /// rather than silently posting a top-level comment instead).
  final AddCommentReplyRow? addReply;

  /// Injected own-row edit. Null hides Edit.
  final UpdateCommentRow? updateComment;

  /// Optional bounded pager. Null keeps the B08 behaviour: one read through
  /// [fetchComments], with the same 50-parent render window.
  final FetchCommentPage? fetchCommentPage;

  /// Safe public identity lookup for authors. Null renders "Traveller".
  final CommentAuthorProfiles? authorProfiles;

  /// Optional cross-client change stream for `public.post_comments`.
  /// Null keeps the non-live behaviour (load/refresh only).
  final Stream<CommentRealtimeEvent>? realtime;

  /// Optional shared freshness signal (the shell fires it when the app
  /// resumes). Realtime cannot replay rows added while the socket was down,
  /// so an already-open thread re-reads its first page when this fires.
  final Listenable? refreshSignal;

  /// Report action. Receives the comment id only — the composition root owns
  /// the report dialog and the write, so no moderation type is imported here.
  final Future<void> Function(String commentId)? onReport;

  /// Parents per page (and the initial rendered window). Defaults to
  /// [kCommentParentPageSize]; tests inject a smaller window.
  final int pageSize;

  const CommentSection({
    super.key,
    required this.postId,
    required this.currentUserId,
    required this.fetchComments,
    required this.addComment,
    required this.deleteComment,
    this.addReply,
    this.updateComment,
    this.fetchCommentPage,
    this.authorProfiles,
    this.realtime,
    this.refreshSignal,
    this.onReport,
    this.pageSize = kCommentParentPageSize,
  });

  @override
  State<CommentSection> createState() => _CommentSectionState();
}

class _CommentSectionState extends State<CommentSection> {
  late CommentThread _thread = _buildThread();
  final TextEditingController _composer = TextEditingController();
  final TextEditingController _editor = TextEditingController();
  StreamSubscription<CommentRealtimeEvent>? _realtimeSub;
  bool _expanded = false;

  /// Row currently being edited, and the plain error shown under its editor.
  String? _editingId;
  String? _editError;

  /// Parent row the composer is answering (null = top-level comment).
  String? _replyToId;

  /// Row with a report in flight, and the plain failure sentence.
  String? _reportingId;
  bool _reportFailed = false;

  bool get _signedIn =>
      widget.currentUserId != null && widget.currentUserId!.isNotEmpty;

  CommentThread _buildThread() => CommentThread(
    postId: widget.postId,
    fetchComments: widget.fetchComments,
    fetchCommentPage: widget.fetchCommentPage,
    pageSize: widget.pageSize,
  );

  @override
  void initState() {
    super.initState();
    _thread.addListener(_onThreadChanged);
    widget.refreshSignal?.addListener(_onRefreshSignal);
    _listenRealtime();
  }

  /// Re-reads an open thread after a resume-style refresh signal. A collapsed
  /// thread (idle) is left alone: its first read is already the real query.
  void _onRefreshSignal() {
    if (!mounted || !_expanded) return;
    if (_thread.status == CommentThreadStatus.idle) return;
    unawaited(_thread.load(silent: true));
  }

  @override
  void didUpdateWidget(CommentSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Switching post or account must never keep the old rows: a late response
    // for the previous thread is dropped by the disposed thread's guards.
    if (oldWidget.postId != widget.postId ||
        oldWidget.currentUserId != widget.currentUserId) {
      _thread.removeListener(_onThreadChanged);
      _thread.dispose();
      _thread = _buildThread()..addListener(_onThreadChanged);
      _composer.clear();
      _editor.clear();
      _replyToId = null;
      _editingId = null;
      _editError = null;
      _reportingId = null;
      _reportFailed = false;
      if (_expanded) _thread.load();
    }
    if (oldWidget.realtime != widget.realtime) {
      unawaited(_realtimeSub?.cancel());
      _realtimeSub = null;
      _listenRealtime();
    }
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      oldWidget.refreshSignal?.removeListener(_onRefreshSignal);
      widget.refreshSignal?.addListener(_onRefreshSignal);
    }
  }

  /// Drops editor/reply state whose row disappeared (deleted locally or by
  /// another client) so the UI never edits an orphaned row.
  void _onThreadChanged() {
    final String? editing = _editingId;
    if (editing != null && _thread.byId(editing) == null) {
      _editingId = null;
      _editError = null;
    }
    final String? replyTo = _replyToId;
    if (replyTo != null && _thread.byId(replyTo) == null) _replyToId = null;
  }

  /// Attaches to the injected cross-client change stream (if any). Every
  /// event is filtered to this post: inserts/updates carry `post_id`; deletes
  /// carry only the row id (Postgres replica identity keeps the primary key),
  /// so a delete applies only when this thread currently shows that id.
  void _listenRealtime() {
    final Stream<CommentRealtimeEvent>? stream = widget.realtime;
    if (stream == null) return;
    _realtimeSub = stream.listen((CommentRealtimeEvent event) {
      if (!mounted) return;
      // Never merge into a thread that was never loaded: the first read is
      // always the real query, so the count is never guessed from events.
      if (_thread.status == CommentThreadStatus.idle) return;
      switch (event.kind) {
        case CommentEventKind.insert:
          final Comment? row = event.comment;
          if (row == null || row.postId != widget.postId) return;
          _thread.applyRealtimeInsert(row);
        case CommentEventKind.update:
          final Comment? row = event.comment;
          if (row == null || row.postId != widget.postId) return;
          _thread.applyRealtimeUpdate(row);
        case CommentEventKind.delete:
          final String? id = event.commentId ?? event.rowId;
          if (id == null || id.isEmpty) return;
          _thread.applyRealtimeDelete(id);
      }
    });
  }

  @override
  void dispose() {
    widget.refreshSignal?.removeListener(_onRefreshSignal);
    unawaited(_realtimeSub?.cancel());
    _realtimeSub = null;
    _thread.removeListener(_onThreadChanged);
    _thread.dispose();
    _composer.dispose();
    _editor.dispose();
    super.dispose();
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
    if (_expanded) {
      // Re-opening an already loaded thread re-reads it: comments written
      // while it was collapsed (or while the app was backgrounded) would
      // otherwise never appear. `silent` keeps the existing rows visible.
      unawaited(
        _thread.load(silent: _thread.status != CommentThreadStatus.idle),
      );
    }
  }

  Future<void> _send() async {
    final String? uid = widget.currentUserId;
    if (uid == null || uid.isEmpty || _thread.adding) return;
    final String? replyTo = _replyToId;
    if (replyTo != null && _thread.byId(replyTo) == null) {
      // Never silently re-parent an answer as a new top-level comment.
      _replyToId = null;
      setState(() {});
      return;
    }
    final bool ok = await _thread.add(
      userId: uid,
      body: _composer.text,
      addRow: widget.addComment,
      parentCommentId: replyTo,
      addReplyRow: widget.addReply,
    );
    if (ok && mounted) {
      _composer.clear();
      _replyToId = null;
      setState(() {});
    }
  }

  void _startEdit(Comment comment) {
    final String? id = comment.id;
    if (id == null || id.isEmpty) return;
    _editor.text = comment.body;
    _editError = null;
    setState(() => _editingId = id);
  }

  void _cancelEdit() {
    _editor.clear();
    _editError = null;
    setState(() => _editingId = null);
  }

  Future<void> _saveEdit(Comment comment) async {
    final String? id = comment.id;
    final UpdateCommentRow? updateRow = widget.updateComment;
    if (id == null || id.isEmpty || updateRow == null) return;
    final String text = _editor.text;
    final String? invalid = Comment.validateBody(text);
    if (invalid != null) {
      setState(() => _editError = invalid);
      return;
    }
    _editError = null;
    final bool ok = await _thread.edit(
      commentId: id,
      body: text,
      updateRow: updateRow,
      actingUserId: widget.currentUserId,
    );
    if (!mounted) return;
    if (ok) {
      _editor.clear();
      setState(() => _editingId = null);
    } else {
      setState(
        () => _editError = "Couldn't save that edit — please try again.",
      );
    }
  }

  Future<void> _confirmDelete(Comment comment) async {
    final String? id = comment.id;
    if (id == null || id.isEmpty) return;
    final int replies = _thread.repliesOf(id).length;
    final String detail = replies == 0
        ? 'This removes your comment for everyone. This cannot be undone.'
        : 'This also removes ${replies == 1 ? '1 reply' : '$replies replies'} '
              'with it. This cannot be undone.';
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete comment?'),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE5484D),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _thread.remove(
        id,
        widget.deleteComment,
        actingUserId: widget.currentUserId,
      );
    }
  }

  Future<void> _report(Comment comment) async {
    final Future<void> Function(String commentId)? report = widget.onReport;
    final String? id = comment.id;
    if (report == null || id == null || id.isEmpty) return;
    setState(() {
      _reportingId = id;
      _reportFailed = false;
    });
    try {
      await report(id);
    } catch (_) {
      // The composition root owns the message; one plain sentence here.
      if (mounted) setState(() => _reportFailed = true);
    } finally {
      if (mounted) setState(() => _reportingId = null);
    }
  }

  /// Safe author label for [userId]: 'You' for the reader, else the injected
  /// public name, else 'Traveller'. Never the raw uid.
  String _nameOf(String userId, {PublicProfile? author}) => _isMine(userId)
      ? 'You'
      : commentAuthorName(author ?? widget.authorProfiles?.call(userId));

  bool _isMine(String userId) => _signedIn && userId == widget.currentUserId;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _thread,
      builder: (BuildContext context, Widget? _) {
        final int count = _thread.count;
        final bool loaded = _thread.status == CommentThreadStatus.loaded;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            PressScale(
              onTap: _toggle,
              semanticsLabel: _expanded ? 'Hide comments' : 'Show comments',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.chat_bubble_outline,
                    size: 16,
                    color: Color(0xFF0E5A66),
                  ),
                  const SizedBox(width: 6),
                  // The count appears only after a load; before that the
                  // row reads "Comments" with no invented number.
                  AnimatedSwap(
                    child: Text(
                      loaded
                          ? (count == 0 ? 'Comment' : 'Comments ($count)')
                          : 'Comments',
                      key: ValueKey<String>(loaded ? 'c$count' : 'c?'),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0E5A66),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: const Icon(
                      Icons.expand_more,
                      size: 18,
                      color: Color(0xFF0E5A66),
                    ),
                  ),
                ],
              ),
            ),
            if (_expanded) ...[
              const SizedBox(height: 8),
              FadeSlideIn(child: _expandedBody(context)),
            ],
          ],
        );
      },
    );
  }

  Widget _expandedBody(BuildContext context) {
    if (_thread.isLoading && _thread.comments.isEmpty) {
      return const Column(
        children: [
          SkeletonBlock(height: 44, borderRadius: 10),
          SizedBox(height: 6),
          SkeletonBlock(height: 44, borderRadius: 10),
        ],
      );
    }
    if (_thread.status == CommentThreadStatus.error &&
        _thread.comments.isEmpty) {
      return ErrorState(
        message: "Couldn't load the comments.",
        retryLabel: 'Retry',
        onRetry: _thread.load,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_thread.isEmpty)
          const EmptyState(
            icon: Icons.chat_bubble_outline,
            title: 'No comments yet',
            message: 'Start the conversation below.',
          )
        else
          StaggeredColumn(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: _rowWidgets(),
          ),
        if (_thread.loadMoreError != null)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              "Couldn't load more comments — please try again.",
              style: TextStyle(fontSize: 12, color: Color(0xFFE5484D)),
            ),
          ),
        if (_thread.canLoadMore)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: TextButton(
              onPressed: _thread.loadingMore ? null : _thread.loadMore,
              child: _thread.loadingMore
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text(
                      'Load more comments',
                      style: TextStyle(fontSize: 12),
                    ),
            ),
          ),
        if (_reportFailed)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              "Couldn't send that report — please try again.",
              style: TextStyle(fontSize: 12, color: Color(0xFFE5484D)),
            ),
          ),
        const SizedBox(height: 8),
        if (_signedIn)
          _Composer(
            controller: _composer,
            busy: _thread.adding,
            // A failed edit reports under its own inline editor, so the
            // composer never doubles the same sentence.
            mutationFailed: _thread.mutationError != null && _editingId == null,
            replyToName: _replyToName(),
            onCancelReply: _replyToId == null
                ? null
                : () => setState(() => _replyToId = null),
            onSend: _send,
          )
        else
          const Text(
            'Sign in to join the conversation.',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
      ],
    );
  }

  /// Safe name of the parent being answered, or null when not replying.
  String? _replyToName() {
    final String? id = _replyToId;
    if (id == null) return null;
    final Comment? parent = _thread.byId(id);
    if (parent == null) return null;
    return _nameOf(parent.userId, author: parent.author);
  }

  /// Rows in presentation order: parents newest-first, each followed by its
  /// replies oldest-first. A reply whose parent is outside the window is not
  /// rendered (its attribution line would be a guess).
  List<Widget> _rowWidgets() {
    final List<Widget> rows = <Widget>[];
    for (final Comment parent in _thread.visibleParents) {
      final String? parentId = parent.id;
      rows.add(_buildRow(comment: parent, isReply: false, replyToName: null));
      if (parentId == null) continue;
      for (final Comment reply in _thread.repliesOf(parentId)) {
        rows.add(
          _buildRow(
            comment: reply,
            isReply: true,
            replyToName: _nameOf(parent.userId, author: parent.author),
          ),
        );
      }
    }
    return rows;
  }

  Widget _buildRow({
    required Comment comment,
    required bool isReply,
    required String? replyToName,
  }) {
    final String? id = comment.id;
    final bool mine = _isMine(comment.userId);
    final bool editing = id != null && id == _editingId;
    return _CommentRow(
      comment: comment,
      name: _nameOf(comment.userId, author: comment.author),
      mine: mine,
      isReply: isReply,
      replyToName: isReply ? replyToName : null,
      deleting: id != null && _thread.deletingIds.contains(id),
      saving: id != null && _thread.savingIds.contains(id),
      editing: editing,
      editController: _editor,
      editError: editing ? _editError : null,
      onEdit: mine && !isReply && widget.updateComment != null && id != null
          ? () => _startEdit(comment)
          : null,
      onSaveEdit: () => _saveEdit(comment),
      onCancelEdit: _cancelEdit,
      onReply: _signedIn && !isReply && widget.addReply != null && id != null
          ? () => setState(() => _replyToId = id)
          : null,
      onReport: !mine && widget.onReport != null && id != null
          ? () => _report(comment)
          : null,
      reporting: id != null && id == _reportingId,
      onDelete: mine && id != null ? () => _confirmDelete(comment) : null,
    );
  }
}

class _CommentRow extends StatelessWidget {
  final Comment comment;
  final String name;
  final bool mine;
  final bool isReply;
  final String? replyToName;
  final bool deleting;
  final bool saving;
  final bool editing;
  final TextEditingController editController;
  final String? editError;
  final VoidCallback? onEdit;
  final VoidCallback onSaveEdit;
  final VoidCallback onCancelEdit;
  final VoidCallback? onReply;
  final VoidCallback? onReport;
  final bool reporting;
  final VoidCallback? onDelete;

  const _CommentRow({
    required this.comment,
    required this.name,
    required this.mine,
    required this.isReply,
    required this.replyToName,
    required this.deleting,
    required this.saving,
    required this.editing,
    required this.editController,
    required this.editError,
    required this.onEdit,
    required this.onSaveEdit,
    required this.onCancelEdit,
    required this.onReply,
    required this.onReport,
    required this.reporting,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final double avatarRadius = isReply ? 11 : 14;
    return Padding(
      padding: EdgeInsets.only(top: 6, bottom: 6, left: isReply ? 26 : 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: avatarRadius,
            backgroundColor: const Color(0xFF0E5A66).withValues(alpha: 0.12),
            child: Text(
              // Real author initial instead of a placeholder letter.
              _avatarInitial(name),
              style: TextStyle(
                fontSize: isReply ? 9 : 11,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF0E5A66),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      formatRelativeTime(comment.createdAt),
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                    if (comment.isEdited) ...[
                      const SizedBox(width: 6),
                      // Server-stamped: shown only when edited_at exists.
                      const Text(
                        'Edited',
                        style: TextStyle(
                          fontSize: 11,
                          fontStyle: FontStyle.italic,
                          color: Colors.grey,
                        ),
                      ),
                    ],
                  ],
                ),
                if (replyToName != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      'Replying to $replyToName',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF0E5A66),
                      ),
                    ),
                  ),
                const SizedBox(height: 2),
                if (editing)
                  _InlineEditor(
                    controller: editController,
                    saving: saving,
                    error: editError,
                    onSave: onSaveEdit,
                    onCancel: onCancelEdit,
                  )
                else
                  Text(comment.body, style: const TextStyle(fontSize: 13)),
                if (!editing) _actions(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _actions() {
    final List<Widget> actions = <Widget>[];
    if (deleting) {
      actions.add(_spinner(key: const ValueKey<String>('deleting')));
    }
    if (saving) {
      actions.add(_spinner(key: const ValueKey<String>('saving')));
    }
    if (reporting) {
      actions.add(_spinner(key: const ValueKey<String>('reporting')));
    }
    if (onReply != null) {
      actions.add(
        _action(
          icon: Icons.reply_outlined,
          tooltip: 'Reply to comment',
          onPressed: onReply,
        ),
      );
    }
    if (onReport != null) {
      actions.add(
        _action(
          icon: Icons.flag_outlined,
          tooltip: 'Report comment',
          onPressed: onReport,
        ),
      );
    }
    if (onEdit != null) {
      actions.add(
        _action(
          icon: Icons.edit_outlined,
          tooltip: 'Edit comment',
          onPressed: onEdit,
        ),
      );
    }
    if (onDelete != null && !deleting) {
      actions.add(
        _action(
          icon: Icons.delete_outline,
          tooltip: 'Delete comment',
          onPressed: onDelete,
        ),
      );
    }
    if (actions.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(mainAxisSize: MainAxisSize.min, children: actions),
    );
  }

  Widget _action({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) => IconButton(
    tooltip: tooltip,
    padding: EdgeInsets.zero,
    // 44dp keeps the row readable while giving a real tap target; the old
    // 30x30 box was below the accessibility minimum.
    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
    iconSize: 18,
    color: Colors.grey,
    onPressed: onPressed,
    icon: Icon(icon),
  );

  Widget _spinner({required Key key}) => Padding(
    key: key,
    padding: const EdgeInsets.all(4),
    child: const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(strokeWidth: 2),
    ),
  );
}

/// Inline editor for one own comment: 1..500 chars, Save/Cancel.
///
/// Validation is local and explicit (the exact reason, not a generic
/// failure), and Save is disabled while the text is invalid so an empty or
/// 501-character body is never sent.
class _InlineEditor extends StatelessWidget {
  final TextEditingController controller;
  final bool saving;
  final String? error;
  final VoidCallback onSave;
  final VoidCallback onCancel;

  const _InlineEditor({
    required this.controller,
    required this.saving,
    required this.error,
    required this.onSave,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey<String>('comment-editor'),
          controller: controller,
          enabled: !saving,
          autofocus: true,
          maxLength: Comment.maxBodyLength,
          minLines: 1,
          maxLines: 4,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            counterText: '',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 8,
            ),
          ),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              error!,
              style: const TextStyle(fontSize: 11, color: Color(0xFFE5484D)),
            ),
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(
              onPressed: saving ? null : onSave,
              child: const Text('Save', style: TextStyle(fontSize: 12)),
            ),
            TextButton(
              onPressed: saving ? null : onCancel,
              child: const Text('Cancel', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ],
    );
  }
}

class _Composer extends StatelessWidget {
  final TextEditingController controller;
  final bool busy;
  final bool mutationFailed;
  final String? replyToName;
  final VoidCallback? onCancelReply;
  final VoidCallback onSend;

  const _Composer({
    required this.controller,
    required this.busy,
    required this.mutationFailed,
    required this.replyToName,
    required this.onCancelReply,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (replyToName != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    'Replying to $replyToName',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF0E5A66),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Cancel reply',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  iconSize: 15,
                  onPressed: onCancelReply,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey<String>('comment-composer'),
                controller: controller,
                enabled: !busy,
                maxLength: Comment.maxBodyLength,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: replyToName == null
                      ? 'Write a comment…'
                      : 'Write a reply…',
                  counterText: '',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
                onSubmitted: (_) => onSend(),
              ),
            ),
            const SizedBox(width: 8),
            AnimatedSwap(
              child: IconButton.filled(
                key: ValueKey<bool>(busy),
                tooltip: 'Post comment',
                onPressed: busy ? null : onSend,
                icon: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.send_outlined, size: 18),
              ),
            ),
          ],
        ),
        if (mutationFailed)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            // Raw backend text is never printed; one plain sentence plus
            // the composer's own retry (the send button above).
            child: Text(
              "Couldn't save that — please try again.",
              style: TextStyle(fontSize: 12, color: Color(0xFFE5484D)),
            ),
          ),
      ],
    );
  }
}

/// First character of the author name, upper-cased, for the avatar initial.
String _avatarInitial(String name) {
  final String trimmed = name.trim();
  if (trimmed.isEmpty) return '?';
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}
