/// P43 — retryable Storage cleanup for deleted board media.
///
/// A post delete must never lose the record of a Storage object that still
/// exists. The app writes one `public.post_media_cleanup` row per object
/// *before* deleting the post row, then retries the object delete on the next
/// launch/refresh. A row stays `pending` until the bucket confirms the object
/// is gone; the UI therefore says "media cleanup pending" instead of claiming
/// the files were removed.
///
/// Pure Dart: no Flutter, no Supabase, no I/O. Every effect is injected.
library;

/// Lifecycle of one queued media cleanup.
enum MediaCleanupStatus {
  /// The object may still exist; retry the bucket delete.
  pending,

  /// The bucket confirmed the object is gone.
  done;

  /// Parses the database value; unknown values stay [pending] so a future
  /// status never hides a file that might still exist.
  static MediaCleanupStatus fromDb(String? raw) =>
      raw == 'done' ? MediaCleanupStatus.done : MediaCleanupStatus.pending;

  String get dbValue => name;
}

/// Default bucket for board media (matches the Storage policy migration).
const String postMediaCleanupBucket = 'post-media';

/// One row of `public.post_media_cleanup`.
class PostMediaCleanup {
  /// Row id (`post_media_cleanup.id`). Null before the insert.
  final String? id;

  /// Owner (`owner_id`); RLS only lets this user read/update the row.
  final String ownerId;

  /// Deleted post id. Deliberately not a foreign key: the post row is removed
  /// before the object cleanup completes.
  final String postId;

  /// Storage object path that must be removed from [bucket].
  final String storagePath;

  /// Storage bucket holding the object.
  final String bucket;

  /// Current lifecycle state.
  final MediaCleanupStatus status;

  /// Failed delete attempts recorded by the server.
  final int attempts;

  /// Last failure, stored server-side for diagnostics. Never rendered raw.
  final String? lastError;

  final DateTime? createdAt;
  final DateTime? updatedAt;

  const PostMediaCleanup({
    this.id,
    required this.ownerId,
    required this.postId,
    required this.storagePath,
    this.bucket = postMediaCleanupBucket,
    this.status = MediaCleanupStatus.pending,
    this.attempts = 0,
    this.lastError,
    this.createdAt,
    this.updatedAt,
  });

  /// True when the bucket delete still has to run.
  bool get isPending => status == MediaCleanupStatus.pending;

  /// Parses one `post_media_cleanup` row. Invalid/unknown values degrade to a
  /// pending row (never silently "done").
  factory PostMediaCleanup.fromMap(Map<String, dynamic> map) {
    final Object? attempts = map['attempts'];
    return PostMediaCleanup(
      id: map['id'] as String?,
      ownerId: (map['owner_id'] ?? '') as String,
      postId: (map['post_id'] ?? '') as String,
      storagePath: (map['storage_path'] ?? '') as String,
      bucket: (map['bucket'] ?? postMediaCleanupBucket) as String,
      status: MediaCleanupStatus.fromDb(map['status'] as String?),
      attempts: attempts is int
          ? attempts
          : (attempts is num ? attempts.toInt() : 0),
      lastError: map['last_error'] as String?,
      createdAt: map['created_at'] == null
          ? null
          : DateTime.tryParse(map['created_at'] as String),
      updatedAt: map['updated_at'] == null
          ? null
          : DateTime.tryParse(map['updated_at'] as String),
    );
  }

  /// Insert payload (server sets id/attempts/timestamps).
  Map<String, dynamic> toInsertMap() => <String, dynamic>{
    'owner_id': ownerId,
    'post_id': postId,
    'storage_path': storagePath,
    'bucket': bucket,
    'status': MediaCleanupStatus.pending.dbValue,
  };
}

/// Injected cleanup-row upsert (`public.post_media_cleanup`).
///
/// Returns the stored row so the caller can later mark it `done`. Production
/// wiring upserts on `(owner_id, post_id, storage_path)` and selects the row,
/// so a retried delete never queues the same object twice. Tests inject a fake.
typedef InsertMediaCleanupRow = Future<PostMediaCleanup> Function(
  PostMediaCleanup row,
);

/// Injected read of this user's pending cleanup rows (RLS: owner-only).
typedef FetchMediaCleanupRows = Future<List<PostMediaCleanup>> Function();

/// Injected row resolution: sets `status`, bumps `attempts` by
/// [attemptsDelta] and stores [lastError] (server-side diagnostics only).
typedef UpdateMediaCleanupRow = Future<void> Function({
  required String cleanupId,
  required MediaCleanupStatus status,
  int attemptsDelta,
  String? lastError,
});

/// Injected existence check used by the retry: a cleanup row whose post row
/// still exists is stale (the row delete was rolled back), so its media must
/// NOT be removed.
typedef PostStillExists = Future<bool> Function(String postId);
