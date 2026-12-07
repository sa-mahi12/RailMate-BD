import 'package:flutter/foundation.dart';

import 'comment.dart';

/// Injected comment fetcher: returns the newest-first [Comment] rows for one
/// post. Production wiring queries hosted Supabase (`public.post_comments`
/// where `post_id`, ordered by `created_at` desc, `id` desc); tests inject
/// a fake. Never called implicitly — only via [CommentThread.load].
///
/// This is the original B08 seam and stays unbounded on purpose: the live
/// composition root also feeds [CommentSection]'s realtime channel from the
/// same read. P43 adds [FetchCommentPage] for callers that want the first
/// page of parents only and then fetch more on demand.
typedef FetchComments = Future<List<Comment>> Function({
  required String postId,
});

/// Injected comment-row insert: creates one `public.post_comments` row and
/// returns the stored [Comment]. Production wiring calls hosted Supabase
/// (authenticated insert, own `user_id` only); tests inject a fake.
typedef AddCommentRow = Future<Comment> Function({
  required String postId,
  required String userId,
  required String body,
});

/// Injected reply insert: same as [AddCommentRow] plus the parent comment.
///
/// Kept separate so the existing single-argument closures in the B08 tests and
/// the production `dependencies.addCommentRow` keep compiling; the database
/// trigger still enforces one reply level.
typedef AddCommentReplyRow = Future<Comment> Function({
  required String postId,
  required String userId,
  required String body,
  required String parentCommentId,
});

/// Injected own-row edit: rewrites the body of [commentId] and returns the
/// stored row (with the server-stamped `edited_at`). RLS allows own rows only.
typedef UpdateCommentRow = Future<Comment> Function({
  required String commentId,
  required String body,
});

/// Injected comment-row delete: removes the `public.post_comments` row with
/// [commentId]. Production wiring calls hosted Supabase (RLS: delete own
/// only; the database cascades the row's replies); tests inject a fake.
typedef DeleteCommentRow = Future<void> Function(String commentId);

/// Bounded reader for the parents of one post's thread.
///
/// Called with `before: null` for the first page and with the oldest loaded
/// parent as [before] for each further page. Returns that page's parents plus
/// their replies, and whether another parent page exists.
typedef FetchCommentPage = Future<CommentPage> Function({
  required String postId,
  required int limit,
  CommentPageCursor? before,
});

/// Default number of parents loaded (and rendered) per page.
const int kCommentParentPageSize = 50;

/// Keyset cursor for [FetchCommentPage]: the oldest parent already loaded.
class CommentPageCursor {
  /// `post_comments.created_at` of that parent.
  final DateTime createdAt;

  /// `post_comments.id` of that parent (tie-breaker).
  final String id;

  const CommentPageCursor({required this.createdAt, required this.id});
}

/// One page of a post's comment thread: parents and their replies.
class CommentPage {
  /// Rows of this page, any order (the thread orders them for display).
  final List<Comment> rows;

  /// True when at least one more parent page exists on the server.
  final bool hasMore;

  const CommentPage({required this.rows, this.hasMore = false});
}

/// Lifecycle of a comment thread load/mutation.
enum CommentThreadStatus { idle, loading, loaded, error }

/// Display + mutation state for the comments of one board post
/// (packet B08/P43, R-02).
///
/// Presentation order is explicit and never guessed:
/// * top-level comments newest-first (matches the `(post_id, created_at, id)`
///   read path and ref-7 "Comments(5) newest-first");
/// * each parent's replies oldest-first (a conversation reads downwards);
/// * [displayRows] is exactly that interleaving and is what the UI renders.
///
/// Threading is one level: [add] refuses a reply whose target is itself a
/// reply, and the database trigger rejects the same shape from any client.
///
/// Loading is bounded to [kCommentParentPageSize] parents: [load] reads the
/// first page (or one unbounded read through [fetchComments] when no pager is
/// injected) and [loadMore] either widens the local window or asks
/// [fetchCommentPage] for the next keyset page. A realtime root insert grows
/// the window by one, so a live comment never pushes an already-visible row
/// out of view.
///
/// Realtime rows arrive via [applyRealtimeInsert]/[applyRealtimeUpdate]/
/// [applyRealtimeDelete] (wired to [CommentRealtimeSubscription] by the
/// composition root). Duplicates by id are ignored, so a realtime echo of a
/// locally inserted or edited row never appears twice.
///
/// Staleness: every [load] takes a request token, and a response that lands
/// after a newer load (or after [dispose]) is discarded instead of
/// overwriting the newer state.
///
/// Nothing here calls Supabase directly — every side effect is injected.
class CommentThread extends ChangeNotifier {
  /// Parent post id. All rows in [comments] belong to this post.
  final String postId;

  /// Injected reader used by [load] when [fetchCommentPage] is null.
  final FetchComments fetchComments;

  /// Optional bounded pager. When set, [load] and [loadMore] use it instead of
  /// the unbounded [fetchComments].
  final FetchCommentPage? fetchCommentPage;

  /// Parents per page (and the initial rendered window).
  final int pageSize;

  CommentThreadStatus status = CommentThreadStatus.idle;
  String? errorMessage;

  /// Last add/edit/delete error (validation, rejection or injected throw).
  String? mutationError;

  bool adding = false;

  /// Ids with a delete currently in flight (for per-row spinners).
  final Set<String> deletingIds = <String>{};

  /// Ids with an edit currently in flight (for per-row spinners).
  final Set<String> savingIds = <String>{};

  /// Every loaded row (parents and replies) in arrival order.
  ///
  /// Use [parents], [repliesOf] or [displayRows] for presentation order.
  List<Comment> comments = const <Comment>[];

  /// True when the server has another parent page beyond the loaded ones.
  bool hasMorePages = false;

  bool loadingMore = false;

  /// Last [loadMore] failure (never merged into [errorMessage]).
  String? loadMoreError;

  /// How many parents are currently rendered.
  int visibleParentLimit;

  final List<Comment> _bufferedInserts = <Comment>[];
  int _requestToken = 0;
  bool _disposed = false;

  CommentThread({
    required this.postId,
    required this.fetchComments,
    this.fetchCommentPage,
    this.pageSize = kCommentParentPageSize,
  }) : visibleParentLimit = pageSize;

  bool get isLoading => status == CommentThreadStatus.loading;

  /// True when the last load succeeded with zero rows.
  bool get isEmpty => status == CommentThreadStatus.loaded && comments.isEmpty;

  /// True after [dispose]; late async completions check this.
  bool get isDisposed => _disposed;

  /// Loaded row count (parents + replies), never a guess.
  int get count => comments.length;

  /// Top-level comments, newest-first.
  List<Comment> get parents {
    final List<Comment> roots = <Comment>[
      for (final Comment c in comments)
        if (c.parentCommentId == null) c,
    ];
    return roots..sort(_newestFirst);
  }

  /// Replies to [parentId], oldest-first (a reply to a reply cannot exist).
  List<Comment> repliesOf(String parentId) {
    if (parentId.isEmpty) return const <Comment>[];
    final List<Comment> replies = <Comment>[
      for (final Comment c in comments)
        if (c.parentCommentId == parentId) c,
    ];
    return replies..sort(_oldestFirst);
  }

  /// The parents inside the current window, newest-first.
  List<Comment> get visibleParents {
    final List<Comment> roots = parents;
    if (roots.length <= visibleParentLimit) return roots;
    return roots.sublist(0, visibleParentLimit);
  }

  /// Exactly what the UI renders: each visible parent then its replies.
  List<Comment> get displayRows {
    final List<Comment> rows = <Comment>[];
    for (final Comment root in visibleParents) {
      rows.add(root);
      rows.addAll(repliesOf(root.id ?? ''));
    }
    return rows;
  }

  /// True when [loadMore] has something to reveal.
  bool get canLoadMore => hasHiddenRows || hasMorePages;

  /// True when loaded parents exist beyond the rendered window.
  bool get hasHiddenRows => parents.length > visibleParentLimit;

  /// Finds a loaded row by id (null-safe).
  Comment? byId(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final Comment c in comments) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Loads the first parent page for [postId].
  ///
  /// A response that arrives after a newer [load] started, or after
  /// [dispose], is dropped so it can never resurrect stale rows. Realtime
  /// inserts that arrive while the read is in flight are buffered and merged
  /// once the page lands, so a live comment is never lost to the read.
  /// Reads the first page. [silent] keeps the current rows and status while
  /// the read is in flight — used when re-reading an already-open thread on
  /// app resume or when the reader re-opens it, so a live thread never
  /// flashes a spinner over rows it already has.
  Future<void> load({bool silent = false}) async {
    final int token = ++_requestToken;
    final bool keepRows = silent && comments.isNotEmpty;
    if (!keepRows) {
      status = CommentThreadStatus.loading;
      errorMessage = null;
      loadMoreError = null;
      _notify();
    }
    try {
      final CommentPage page = await _readFirstPage();
      if (_disposed || token != _requestToken) return;
      comments = List<Comment>.unmodifiable(
        _pruneOrphans(
          _dedupe(page.rows.where((Comment c) => c.postId == postId)),
        ),
      );
      hasMorePages = page.hasMore;
      visibleParentLimit = pageSize;
      _mergeBuffered();
      status = CommentThreadStatus.loaded;
    } catch (e) {
      if (_disposed || token != _requestToken) return;
      if (keepRows) {
        // The rows already on screen stay; the failed refresh is not turned
        // into an error screen over good data.
        loadMoreError = e.toString();
      } else {
        status = CommentThreadStatus.error;
        errorMessage = e.toString();
      }
    }
    _notify();
  }

  /// Reveals the next window of parents, fetching a page when needed.
  ///
  /// Already-loaded parents are revealed without a network call; only when
  /// the window reaches the end of the loaded parents does this call
  /// [fetchCommentPage]. Failures set [loadMoreError] and keep the rows.
  Future<void> loadMore() async {
    if (_disposed || loadingMore) return;
    if (hasHiddenRows) {
      visibleParentLimit += pageSize;
      _notify();
      return;
    }
    final FetchCommentPage? pager = fetchCommentPage;
    final CommentPageCursor? cursor = _oldestParentCursor;
    if (!hasMorePages || pager == null || cursor == null) return;

    final int token = _requestToken;
    loadingMore = true;
    loadMoreError = null;
    _notify();
    try {
      final CommentPage page = await pager(
        postId: postId,
        limit: pageSize,
        before: cursor,
      );
      if (_disposed || token != _requestToken) return;
      _append(page.rows);
      hasMorePages = page.hasMore;
      visibleParentLimit += pageSize;
    } catch (e) {
      if (_disposed || token != _requestToken) return;
      loadMoreError = e.toString();
    } finally {
      if (!_disposed) {
        loadingMore = false;
        _notify();
      }
    }
  }

  /// Why a reply to [parentCommentId] is not allowed, or null when it is.
  ///
  /// Rejects an unknown target, a target on another post and a target that is
  /// itself a reply (one level of threading only).
  String? replyTargetError(String? parentCommentId) {
    if (parentCommentId == null) return null;
    final Comment? target = byId(parentCommentId);
    if (target == null) return "That comment isn't available any more.";
    if (target.postId != postId) return 'That comment belongs to another post.';
    if (!Comment.acceptsReplies(target)) {
      return 'Replies go one level deep — answer the original comment.';
    }
    return null;
  }

  /// Validates [body] (1..500 chars) then inserts it via [addRow], or via
  /// [addReplyRow] when [parentCommentId] is set.
  ///
  /// On success the stored row is merged with [applyRealtimeInsert] semantics
  /// (dedupe by id) so a later realtime echo is a no-op.
  /// Returns true on success, false on validation/rejection/injected failure
  /// with [mutationError] set and no row added.
  Future<bool> add({
    required String userId,
    required String body,
    required AddCommentRow addRow,
    String? parentCommentId,
    AddCommentReplyRow? addReplyRow,
  }) async {
    final String? formError = Comment.validateBody(body);
    if (formError != null) {
      mutationError = formError;
      _notify();
      return false;
    }
    final String? replyError = replyTargetError(parentCommentId);
    if (replyError != null) {
      mutationError = replyError;
      _notify();
      return false;
    }
    if (parentCommentId != null && addReplyRow == null) {
      mutationError = 'Replies are not available right now.';
      _notify();
      return false;
    }
    if (adding) return false;
    adding = true;
    mutationError = null;
    _notify();
    try {
      final String trimmed = body.trim();
      final Comment stored = parentCommentId == null
          ? await addRow(postId: postId, userId: userId, body: trimmed)
          : await addReplyRow!(
              postId: postId,
              userId: userId,
              body: trimmed,
              parentCommentId: parentCommentId,
            );
      if (stored.postId != postId) {
        throw StateError('addRow returned a comment for another post.');
      }
      // The server may echo the parent back; keep it authoritative when the
      // fake/transport omitted it.
      final Comment row = stored.parentCommentId == null
          ? stored.copyWith(parentCommentId: parentCommentId)
          : stored;
      applyRealtimeInsert(row);
      return true;
    } catch (e) {
      mutationError = e.toString();
      return false;
    } finally {
      adding = false;
      _notify();
    }
  }

  /// Rewrites the body of one own comment, optimistically.
  ///
  /// * [body] must be 1..500 chars after trim.
  /// * A non-author ([actingUserId] set and different from the row) is
  ///   rejected before any injected call.
  /// * The new body and an optimistic `editedAt` are shown immediately; if
  ///   [updateRow] throws, the previous row is restored and [mutationError] is
  ///   set, so the UI never keeps a body the server did not accept.
  Future<bool> edit({
    required String commentId,
    required String body,
    required UpdateCommentRow updateRow,
    String? actingUserId,
  }) async {
    final Comment? current = byId(commentId);
    if (current == null) {
      mutationError = "That comment isn't available any more.";
      _notify();
      return false;
    }
    if (actingUserId != null && current.userId != actingUserId) {
      mutationError = 'You can only edit your own comment.';
      _notify();
      return false;
    }
    final String? formError = Comment.validateBody(body);
    if (formError != null) {
      mutationError = formError;
      _notify();
      return false;
    }
    if (savingIds.contains(commentId)) return false;

    savingIds.add(commentId);
    mutationError = null;
    final String trimmed = body.trim();
    final Comment optimistic = current.copyWith(
      body: trimmed,
      editedAt: current.editedAt ?? DateTime.now(),
    );
    _replace(optimistic);
    try {
      final Comment stored = await updateRow(
        commentId: commentId,
        body: trimmed,
      );
      _replace(
        Comment(
          id: current.id,
          postId: current.postId,
          userId: current.userId,
          body: stored.body.trim().isEmpty ? trimmed : stored.body,
          createdAt: current.createdAt,
          parentCommentId: current.parentCommentId,
          editedAt: stored.editedAt ?? optimistic.editedAt,
        ),
      );
      return true;
    } catch (e) {
      _replace(current); // rollback: the server rejected the new body
      mutationError = e.toString();
      return false;
    } finally {
      savingIds.remove(commentId);
      _notify();
    }
  }

  /// Deletes [commentId] via [deleteRow] and drops the local row.
  ///
  /// A non-author ([actingUserId] set and different from the row) is rejected
  /// before any injected call. The database cascades the row's replies
  /// (`on delete cascade`), and [applyRealtimeDelete] removes them locally too,
  /// so the thread never shows an orphaned reply.
  /// Returns true on success, false when rejected or when the injected call
  /// throws (rows are kept, [mutationError] set).
  Future<bool> remove(
    String commentId,
    DeleteCommentRow deleteRow, {
    String? actingUserId,
  }) async {
    if (commentId.isEmpty || deletingIds.contains(commentId)) return false;
    final Comment? target = byId(commentId);
    if (target != null &&
        actingUserId != null &&
        target.userId != actingUserId) {
      mutationError = 'You can only delete your own comment.';
      _notify();
      return false;
    }
    deletingIds.add(commentId);
    mutationError = null;
    _notify();
    try {
      await deleteRow(commentId);
      applyRealtimeDelete(commentId);
      return true;
    } catch (e) {
      mutationError = e.toString();
      return false;
    } finally {
      deletingIds.remove(commentId);
      _notify();
    }
  }

  /// Merges a realtime/other-client insert. Returns true when the row was
  /// added, false when it was a duplicate id (echo), belongs to another post,
  /// is a reply whose parent is not loaded, or arrived during a load (it is
  /// then buffered and merged when the page lands).
  bool applyRealtimeInsert(Comment row) {
    if (_disposed || row.postId != postId) return false;
    final String? id = row.id;
    if (id != null && comments.any((Comment c) => c.id == id)) return false;
    if (status == CommentThreadStatus.loading) {
      if (_bufferedInserts.any((Comment c) => c.id == id)) return false;
      _bufferedInserts.add(row);
      return false;
    }
    if (!_hasParentIn(row, comments)) return false;
    comments = List<Comment>.unmodifiable(<Comment>[...comments, row]);
    // Grow the window with the live row so nothing visible is pushed out.
    if (row.parentCommentId == null) visibleParentLimit++;
    _notify();
    return true;
  }

  /// Merges a realtime UPDATE: the loaded row is replaced in place.
  ///
  /// Identity is immutable (id, author, post, parent, created_at); only the
  /// body and `edited_at` are taken from [row]. An update for a row that is not
  /// loaded is treated as an insert (it exists server-side now).
  bool applyRealtimeUpdate(Comment row) {
    if (_disposed || row.postId != postId) return false;
    final String? id = row.id;
    if (id == null) return false;
    final int index = comments.indexWhere((Comment c) => c.id == id);
    if (index < 0) return applyRealtimeInsert(row);
    final Comment current = comments[index];
    final List<Comment> next = List<Comment>.of(comments);
    next[index] = Comment(
      id: current.id,
      postId: current.postId,
      userId: current.userId,
      body: row.body,
      createdAt: current.createdAt,
      parentCommentId: current.parentCommentId,
      editedAt: row.editedAt ?? current.editedAt,
      // The realtime row carries only columns; keep the safe author card the
      // reader already resolved rather than degrading the name to "Traveller".
      author: row.author ?? current.author,
    );
    comments = List<Comment>.unmodifiable(next);
    _notify();
    return true;
  }

  /// Drops the local row with [commentId] and, when it is a parent, its
  /// replies (the database cascade). Returns true when anything was removed,
  /// false when absent (stale/duplicate delete event).
  bool applyRealtimeDelete(String commentId) {
    if (_disposed || commentId.isEmpty) return false;
    final int before = comments.length;
    comments = List<Comment>.unmodifiable(<Comment>[
      for (final Comment c in comments)
        if (c.id != commentId && c.parentCommentId != commentId) c,
    ]);
    if (comments.length == before) return false;
    _notify();
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _bufferedInserts.clear();
    super.dispose();
  }

  Future<CommentPage> _readFirstPage() async {
    final FetchCommentPage? pager = fetchCommentPage;
    if (pager == null) {
      final List<Comment> rows = await fetchComments(postId: postId);
      return CommentPage(rows: rows);
    }
    return pager(postId: postId, limit: pageSize, before: null);
  }

  CommentPageCursor? get _oldestParentCursor {
    final List<Comment> roots = parents;
    if (roots.isEmpty) return null;
    final Comment last = roots.last;
    final DateTime? at = last.createdAt;
    final String? id = last.id;
    if (at == null || id == null) return null;
    return CommentPageCursor(createdAt: at, id: id);
  }

  void _append(List<Comment> rows) {
    final List<Comment> next = List<Comment>.of(comments);
    for (final Comment row in rows) {
      if (row.postId != postId) continue;
      final String? id = row.id;
      if (id != null && next.any((Comment c) => c.id == id)) continue;
      next.add(row);
    }
    comments = List<Comment>.unmodifiable(_pruneOrphans(next));
    _notify();
  }

  void _mergeBuffered() {
    if (_bufferedInserts.isEmpty) return;
    final List<Comment> merged = List<Comment>.of(comments);
    for (final Comment row in _bufferedInserts) {
      final String? id = row.id;
      if (id != null && merged.any((Comment c) => c.id == id)) continue;
      if (!_hasParentIn(row, merged)) continue;
      merged.add(row);
    }
    _bufferedInserts.clear();
    comments = List<Comment>.unmodifiable(merged);
  }

  void _replace(Comment row) {
    final String? id = row.id;
    if (id == null) return;
    final int index = comments.indexWhere((Comment c) => c.id == id);
    if (index < 0) return;
    final List<Comment> next = List<Comment>.of(comments);
    // A realtime UPDATE carries only the row, not the safe author card. Keep
    // the card already resolved for that row so an edit does not degrade the
    // author name back to "Traveller".
    next[index] = row.author == null && next[index].author != null
        ? row.withAuthor(next[index].author)
        : row;
    comments = List<Comment>.unmodifiable(next);
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  static bool _hasParentIn(Comment row, List<Comment> rows) {
    final String? parent = row.parentCommentId;
    if (parent == null) return true;
    return rows.any((Comment c) => c.id == parent && c.parentCommentId == null);
  }

  static List<Comment> _dedupe(Iterable<Comment> rows) {
    final List<Comment> unique = <Comment>[];
    for (final Comment row in rows) {
      final String? id = row.id;
      if (id != null && unique.any((Comment c) => c.id == id)) continue;
      unique.add(row);
    }
    return unique;
  }

  /// Keeps a reply only when its top-level parent is in the same set.
  ///
  /// A reply whose parent is outside the loaded window can never be placed in
  /// the tree, so it is neither counted nor rendered rather than shown as a
  /// floating row with a guessed attribution.
  static List<Comment> _pruneOrphans(List<Comment> rows) => <Comment>[
    for (final Comment row in rows)
      if (row.parentCommentId == null ||
          rows.any(
            (Comment c) =>
                c.id == row.parentCommentId && c.parentCommentId == null,
          ))
        row,
  ];

  /// Newest-first comparator on (`created_at`, `id`).
  /// Null timestamps sort last (a draft without a timestamp never jumps above
  /// a persisted row).
  static int _newestFirst(Comment a, Comment b) {
    final DateTime? ac = a.createdAt;
    final DateTime? bc = b.createdAt;
    if (ac != null && bc != null) {
      final int byTime = bc.compareTo(ac);
      if (byTime != 0) return byTime;
    } else if (ac != null) {
      return -1;
    } else if (bc != null) {
      return 1;
    }
    return (b.id ?? '').compareTo(a.id ?? '');
  }

  /// Oldest-first comparator on (`created_at`, `id`), used for replies.
  static int _oldestFirst(Comment a, Comment b) {
    final DateTime? ac = a.createdAt;
    final DateTime? bc = b.createdAt;
    if (ac != null && bc != null) {
      final int byTime = ac.compareTo(bc);
      if (byTime != 0) return byTime;
    } else if (ac != null) {
      return -1;
    } else if (bc != null) {
      return 1;
    }
    return (a.id ?? '').compareTo(b.id ?? '');
  }
}
