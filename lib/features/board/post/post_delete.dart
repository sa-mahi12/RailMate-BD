import '../media/post_media.dart';
import 'post.dart';
import 'post_compose_state.dart';
import 'post_media_cleanup.dart';

/// Injected attachment-row delete (`public.post_attachments`, own rows only).
typedef DeleteAttachmentRow = Future<void> Function(String attachmentId);

/// Deletes one published board post row plus its image object (F13b orphan
/// follow-up).
///
/// Flow: delete the `public.posts` row via [deletePost], then best-effort
/// delete the Storage object at [post.imagePath] via [deleteObject] when
/// both are provided. Object failures are swallowed silently (the object
/// may not exist; the row delete already succeeded) — same convention as
/// [PostComposeState.cleanupOrphan] and `deleteBoardObjectBestEffort`: no
/// throw, no user-facing error, no log output. Nothing here calls Supabase
/// directly — every side effect is injected.
///
/// Returns true when the row was deleted, false when [post.id] is null
/// (nothing to delete — no injected call runs). Throws when [deletePost]
/// itself throws (row delete is NOT best-effort: the caller must surface
/// that failure honestly).
Future<bool> deletePostAndImage({
  required Post post,
  required DeletePostRow deletePost,
  DeleteObject? deleteObject,
}) async {
  final id = post.id;
  if (id == null || id.isEmpty) return false;
  await deletePost(id);
  final path = post.imagePath;
  final remove = deleteObject;
  if (path != null && path.isNotEmpty && remove != null) {
    try {
      await remove(path);
    } catch (_) {
      // Best-effort: the object may not exist. Row is already gone.
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// P43 — author delete with retryable media cleanup
// ---------------------------------------------------------------------------

/// Outcome of [deleteOwnPost].
///
/// [pendingMedia] counts queued objects that the bucket has not confirmed as
/// removed. While it is non-zero the UI must say "media cleanup pending" and
/// offer a retry — never that the files were deleted.
class PostDeleteOutcome {
  /// True when the `public.posts` row is gone.
  final bool deleted;

  /// Cleanup rows written before the delete (0 for text-only posts).
  final int queuedMedia;

  /// Objects still awaiting a confirmed bucket delete.
  final int pendingMedia;

  /// Honest, already-mapped failure message. Null on success/no-op.
  final String? errorMessage;

  const PostDeleteOutcome({
    required this.deleted,
    this.queuedMedia = 0,
    this.pendingMedia = 0,
    this.errorMessage,
  });

  /// Nothing ran: unknown/empty post id or a repeat delete.
  const PostDeleteOutcome.noop()
    : deleted = false,
      queuedMedia = 0,
      pendingMedia = 0,
      errorMessage = null;

  /// True when the row is gone but at least one object may still exist.
  bool get mediaCleanupPending => deleted && pendingMedia > 0;
}

/// Deletes one of the caller's own posts with a retryable media cleanup.
///
/// Order (each step is deliberate):
/// 1. collect every Storage path (typed attachments + legacy `image_path`);
/// 2. write one `post_media_cleanup` row per path **before** touching the
///    post, so a crash mid-delete can never lose the object's address;
/// 3. delete the `public.posts` row (the `post_attachments` FK cascades);
///    attachment rows are also deleted explicitly, defensively;
/// 4. delete each Storage object; success marks the row `done`, failure leaves
///    it `pending` with `attempts + 1` and the server-side error;
/// 5. report the honest pending count.
///
/// If step 2 fails the post is NOT deleted (no unrecorded orphan). If step 3
/// fails the post remains and the queued rows are stale; a later retry sees
/// the post still exists via [PostStillExists] and drops the queue without
/// deleting its media.
///
/// Ownership is enforced server-side (RLS); [ownerId] is checked here only so
/// the UI cannot even attempt somebody else's post.
Future<PostDeleteOutcome> deleteOwnPost({
  required Post post,
  required String ownerId,
  required DeletePostRow deletePost,
  required InsertMediaCleanupRow enqueueCleanup,
  required UpdateMediaCleanupRow updateCleanup,
  DeleteObject? deleteObject,
  DeleteAttachmentRow? deleteAttachment,
}) async {
  final String? postId = post.id;
  if (postId == null || postId.isEmpty) return const PostDeleteOutcome.noop();
  final String owner = ownerId.trim();
  if (owner.isEmpty || post.userId != owner) {
    return const PostDeleteOutcome(
      deleted: false,
      errorMessage: 'You can only delete your own post.',
    );
  }

  final List<String> paths = _storagePathsFor(post);
  final List<PostMediaCleanup> queued = <PostMediaCleanup>[];
  try {
    for (final String path in paths) {
      final PostMediaCleanup row = PostMediaCleanup(
        ownerId: owner,
        postId: postId,
        storagePath: path,
      );
      queued.add(await enqueueCleanup(row));
    }
  } catch (_) {
    // Consumer gate: no raw backend text. The post is untouched; queued rows
    // (if any) are resolved by the retry's post-exists guard.
    return PostDeleteOutcome(
      deleted: false,
      queuedMedia: queued.length,
      errorMessage:
          "Couldn't prepare the media cleanup, so the post was not "
          'deleted. Please try again.',
    );
  }

  try {
    await deletePost(postId);
  } catch (_) {
    // Consumer gate: the post still exists, so its media is not orphaned.
    return PostDeleteOutcome(
      deleted: false,
      queuedMedia: queued.length,
      errorMessage: "Couldn't delete the post. Please try again.",
    );
  }

  // The FK cascade already removed these rows; this pass is defensive for a
  // deployment where the constraint is missing, so failures are ignored.
  final DeleteAttachmentRow? removeRow = deleteAttachment;
  if (removeRow != null) {
    for (final attachment in post.attachments) {
      final String? id = attachment.id;
      if (id == null || id.isEmpty) continue;
      try {
        await removeRow(id);
      } catch (_) {
        // Cascade already handled it; nothing user-facing to report.
      }
    }
  }

  int pending = 0;
  final DeleteObject? removeObject = deleteObject;
  for (int i = 0; i < queued.length; i++) {
    final PostMediaCleanup row = queued[i];
    if (removeObject == null) {
      pending++;
      continue;
    }
    try {
      await removeObject(row.storagePath);
    } catch (error) {
      pending++;
      await _recordFailure(
        updateCleanup: updateCleanup,
        row: row,
        path: row.storagePath,
        error: error,
      );
      continue;
    }
    // The object is gone but the row is only resolved once the server says so.
    // Without a row id the honest answer stays "pending" (retry is a no-op).
    final String? rowId = row.id;
    if (rowId == null || rowId.isEmpty) {
      pending++;
      continue;
    }
    try {
      await updateCleanup(cleanupId: rowId, status: MediaCleanupStatus.done);
    } catch (_) {
      pending++;
    }
  }

  return PostDeleteOutcome(
    deleted: true,
    queuedMedia: queued.length,
    pendingMedia: pending,
  );
}

/// Result of one [retryPendingMediaCleanup] pass.
class MediaCleanupRetryResult {
  /// Rows resolved (object deleted, or a stale queue dropped).
  final int done;

  /// Rows that failed and remain pending.
  final int failed;

  /// Rows still pending at the end of the pass (failed + skipped).
  final int pending;

  /// Honest message when the pass could not even read the queue.
  final String? errorMessage;

  const MediaCleanupRetryResult({
    this.done = 0,
    this.failed = 0,
    this.pending = 0,
    this.errorMessage,
  });

  /// True when every queued object is confirmed gone.
  bool get isClean => pending == 0 && errorMessage == null;
}

/// Retries every pending cleanup row for the signed-in owner.
///
/// Safety rule: a row whose post still exists is stale (the post delete was
/// rolled back). Its media is kept and the row is resolved as `done` with a
/// diagnostic, so the retry can never strip media from a live post.
///
/// A failure (bucket or row update) leaves the row pending with
/// `attempts + 1`; the next launch/refresh tries again. The returned
/// [MediaCleanupRetryResult] is the only success signal — nothing here claims
/// an object was removed without a confirmed bucket delete.
Future<MediaCleanupRetryResult> retryPendingMediaCleanup({
  required FetchMediaCleanupRows fetchPending,
  required DeleteObject deleteObject,
  required PostStillExists postStillExists,
  required UpdateMediaCleanupRow updateCleanup,
}) async {
  late final List<PostMediaCleanup> rows;
  try {
    rows = await fetchPending();
  } catch (_) {
    return const MediaCleanupRetryResult(
      errorMessage: "Couldn't check pending media cleanup. Try again later.",
    );
  }
  int done = 0;
  int failed = 0;
  for (final PostMediaCleanup row in rows) {
    if (!row.isPending) continue;
    final String? rowId = row.id;
    if (rowId == null || rowId.isEmpty) {
      failed++;
      continue;
    }
    bool stillExists;
    try {
      stillExists = await postStillExists(row.postId);
    } catch (_) {
      // Unknown is treated as "still exists": never delete media on a guess.
      failed++;
      await _recordFailure(
        updateCleanup: updateCleanup,
        row: row,
        path: row.storagePath,
        error: 'post existence check failed',
      );
      continue;
    }
    if (stillExists) {
      try {
        await updateCleanup(
          cleanupId: rowId,
          status: MediaCleanupStatus.done,
          lastError: 'post still exists; media kept',
        );
        done++;
      } catch (_) {
        failed++;
      }
      continue;
    }
    try {
      await deleteObject(row.storagePath);
    } catch (error) {
      failed++;
      await _recordFailure(
        updateCleanup: updateCleanup,
        row: row,
        path: row.storagePath,
        error: error,
      );
      continue;
    }
    try {
      await updateCleanup(cleanupId: rowId, status: MediaCleanupStatus.done);
      done++;
    } catch (_) {
      failed++;
    }
  }
  return MediaCleanupRetryResult(done: done, failed: failed, pending: failed);
}

/// Every Storage path a post references, deduped and order-stable.
///
/// Includes typed attachment objects and the legacy `image_path`, so a
/// pre-P42 row is cleaned by the same queue.
List<String> _storagePathsFor(Post post) {
  final Set<String> paths = <String>{};
  for (final attachment in post.attachments) {
    final String path = (attachment.storagePath ?? '').trim();
    if (path.isNotEmpty) paths.add(path);
  }
  final String legacy = (post.imagePath ?? '').trim();
  if (legacy.isNotEmpty) paths.add(legacy);
  return paths.toList(growable: false);
}

Future<void> _recordFailure({
  required UpdateMediaCleanupRow updateCleanup,
  required PostMediaCleanup row,
  required String path,
  required Object error,
}) async {
  final String? rowId = row.id;
  if (rowId == null || rowId.isEmpty) return;
  try {
    await updateCleanup(
      cleanupId: rowId,
      status: MediaCleanupStatus.pending,
      attemptsDelta: 1,
      // Stored server-side only; the UI shows the pending count, not this.
      lastError: error.toString(),
    );
  } catch (_) {
    // The row stays pending either way; the next pass retries.
  }
}
