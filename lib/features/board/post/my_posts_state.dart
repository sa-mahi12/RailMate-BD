/// P43 — state for the "My posts" screen.
///
/// Owns one loader, one author delete (with retryable media cleanup) and one
/// cleanup retry. The screen is read-only until the author acts: no row is
/// ever synthesised, deleted rows disappear only after the server accepted the
/// delete, and pending media is reported honestly.
library;

import 'package:flutter/foundation.dart';

import 'post.dart';
import 'post_actions.dart';
import 'post_delete.dart';

/// Lifecycle of one My-posts load.
enum MyPostsStatus { idle, loading, loaded, error }

/// Injected loader for the signed-in author's own posts (newest-first).
///
/// Production wiring queries hosted Supabase with `user_id = auth.uid()`;
/// tests inject a fake.
typedef FetchMyPosts = Future<List<Post>> Function({int limit});

/// Injected author delete (cleanup-aware). Production wiring closes over
/// [deleteOwnPost] with the real seams; tests inject a fake.
typedef DeleteMyPost = Future<PostDeleteOutcome> Function(Post post);

/// Injected retry of this author's pending media cleanup rows.
typedef RetryMyMediaCleanup = Future<MediaCleanupRetryResult> Function();

/// Honest pending copy shared by the state and the screen.
///
/// Never says the files were removed: the objects may still exist in the
/// bucket until a retry confirms the delete.
String mediaCleanupPendingMessage(int pending) {
  final String label = pending == 1 ? 'file' : 'files';
  return 'Media cleanup pending: $pending $label could not be removed yet.';
}

/// Display state for [MyPostsScreen].
///
/// [currentUserId] is used only to filter the loader result and to gate the
/// author actions; the database still enforces ownership (RLS) and the delete
/// seam checks it again.
class MyPostsState extends ChangeNotifier {
  /// Window size for one load (the screen is a personal list, not a feed).
  static const int defaultLimit = 50;

  final FetchMyPosts fetchMyPosts;
  final DeleteMyPost deletePost;
  final RetryMyMediaCleanup? retryMediaCleanup;
  final String? currentUserId;
  final int limit;

  MyPostsStatus status = MyPostsStatus.idle;
  String? errorMessage;

  /// Honest failure from a delete/copy action (already mapped).
  String? actionError;

  /// True while a delete is in flight.
  bool deleting = false;

  /// Objects still awaiting a confirmed bucket delete (this session).
  int pendingMediaCleanup = 0;

  /// True while the cleanup retry is in flight.
  bool retryingCleanup = false;

  /// Pending/success copy for the cleanup banner. Null hides the banner.
  String? cleanupMessage;

  List<Post> _posts = const <Post>[];
  final Set<String> _deletedIds = <String>{};

  MyPostsState({
    required this.fetchMyPosts,
    required this.deletePost,
    this.retryMediaCleanup,
    required this.currentUserId,
    this.limit = defaultLimit,
  });

  /// Visible own posts (newest-first as returned by the loader).
  List<Post> get posts => _posts;

  bool get isLoading => status == MyPostsStatus.loading;

  /// True when the last load succeeded with zero own posts.
  bool get isEmpty => status == MyPostsStatus.loaded && _posts.isEmpty;

  /// True when a cleanup retry can be offered.
  bool get canRetryCleanup =>
      retryMediaCleanup != null && pendingMediaCleanup > 0;

  /// Loads (or reloads) the author's posts. Failures keep no stale list.
  Future<void> load() async {
    status = MyPostsStatus.loading;
    errorMessage = null;
    actionError = null;
    notifyListeners();
    try {
      final List<Post> rows = await fetchMyPosts(limit: limit);
      final String uid = (currentUserId ?? '').trim();
      _posts = List<Post>.unmodifiable(
        rows.where((Post post) => uid.isEmpty || post.userId == uid),
      );
      status = MyPostsStatus.loaded;
    } catch (_) {
      // Consumer gate: no raw backend text reaches the UI.
      _posts = const <Post>[];
      status = MyPostsStatus.error;
      errorMessage = "Couldn't load your posts. Check your connection.";
    }
    notifyListeners();
  }

  /// Reloads from the start (pull-to-refresh / retry).
  Future<void> refresh() => load();

  /// Deletes [post] through the injected seam.
  ///
  /// Returns true only when the server confirmed the row is gone. A repeat
  /// call for an already-deleted id is a no-op returning false (no seam runs).
  /// Media that could not be removed stays counted in [pendingMediaCleanup]
  /// and drives [cleanupMessage]; the list never claims the files were
  /// deleted.
  Future<bool> delete(Post post) async {
    final String? id = post.id;
    if (id == null || id.isEmpty) return false;
    if (_deletedIds.contains(id)) return false;
    if (!canDeletePost(post, currentUserId)) {
      actionError = 'You can only delete your own post.';
      notifyListeners();
      return false;
    }
    if (deleting) return false;
    deleting = true;
    actionError = null;
    notifyListeners();
    try {
      final PostDeleteOutcome outcome = await deletePost(post);
      if (!outcome.deleted) {
        actionError =
            outcome.errorMessage ??
            "Couldn't delete the post. Please try again.";
        pendingMediaCleanup += outcome.pendingMedia;
        if (pendingMediaCleanup > 0) {
          cleanupMessage = mediaCleanupPendingMessage(pendingMediaCleanup);
        }
        return false;
      }
      _deletedIds.add(id);
      _posts = List<Post>.unmodifiable(
        _posts.where((Post row) => row.id != id),
      );
      pendingMediaCleanup += outcome.pendingMedia;
      cleanupMessage = pendingMediaCleanup > 0
          ? mediaCleanupPendingMessage(pendingMediaCleanup)
          : null;
      return true;
    } catch (_) {
      actionError = "Couldn't delete the post. Please try again.";
      return false;
    } finally {
      deleting = false;
      notifyListeners();
    }
  }

  /// Retries every pending media cleanup row.
  ///
  /// No-op with an honest message when the seam is not wired. Returns true
  /// only when every queued object is confirmed gone.
  Future<bool> retryCleanup() async {
    final RetryMyMediaCleanup? retry = retryMediaCleanup;
    if (retry == null) {
      actionError = 'Media cleanup retry is not available right now.';
      notifyListeners();
      return false;
    }
    if (retryingCleanup) return false;
    retryingCleanup = true;
    actionError = null;
    notifyListeners();
    try {
      final MediaCleanupRetryResult result = await retry();
      if (result.errorMessage != null) {
        actionError = result.errorMessage;
        return false;
      }
      pendingMediaCleanup = result.pending;
      if (pendingMediaCleanup == 0) {
        cleanupMessage = null;
        return true;
      }
      cleanupMessage = mediaCleanupPendingMessage(pendingMediaCleanup);
      return false;
    } catch (_) {
      actionError = "Couldn't retry the media cleanup. Please try again.";
      return false;
    } finally {
      retryingCleanup = false;
      notifyListeners();
    }
  }
}
