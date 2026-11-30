/// Board comment model (packet B08/P43, requirement R-02).
///
/// Mirrors `public.post_comments(id, post_id, user_id, body, created_at)` plus
/// the P43 threading columns `parent_comment_id` (nullable; one reply level
/// only, `on delete cascade`) and `edited_at` (nullable; stamped by the server
/// trigger on UPDATE, never guessed from `created_at`).
///
/// Pure Dart: no Flutter, no Supabase, no I/O. All server access is injected
/// by the state layers; this file only shapes data and validates the body.
library;

import '../profile/public_profile.dart';

class Comment {
  /// Body length bounds, measured on the trimmed body.
  static const int minBodyLength = 1;

  /// Body length bounds, measured on the trimmed body.
  static const int maxBodyLength = 500;

  /// Row id (`post_comments.id`). Null for a not-yet-inserted draft.
  final String? id;

  /// Parent post (`post_comments.post_id`, FK `posts` cascade).
  final String postId;

  /// Author (`post_comments.user_id`).
  final String userId;

  /// Comment text (`post_comments.body`, 1..500 chars after trim).
  final String body;

  /// Row timestamp (`post_comments.created_at`). Null for a draft.
  final DateTime? createdAt;

  /// Top-level comment this row replies to, or null for a top-level comment
  /// (`post_comments.parent_comment_id`, FK self, `on delete cascade`).
  ///
  /// Only one reply level exists: a row whose [parentCommentId] is set can
  /// never itself be a reply target. Defaults to null so every pre-P43
  /// constructor call keeps meaning "top-level comment".
  final String? parentCommentId;

  /// Last edit time (`post_comments.edited_at`), null while never edited.
  ///
  /// Set by the server on UPDATE, so an edited row always renders the
  /// "Edited" marker from real data rather than a client guess.
  final DateTime? editedAt;

  /// Safe public identity of the author, when the reader attached one.
  ///
  /// The row itself only stores `user_id`; the repository resolves the
  /// `public_profile_cards` row and attaches it, exactly like [Post.author].
  /// Null means "not loaded" and the UI falls back to the injected resolver or
  /// the neutral "Traveller" label - never a raw uid.
  final PublicProfile? author;

  const Comment({
    this.id,
    required this.postId,
    required this.userId,
    required this.body,
    this.createdAt,
    this.parentCommentId,
    this.editedAt,
    this.author,
  });

  /// Same row with the safe public author card attached.
  Comment withAuthor(PublicProfile? card) => Comment(
    id: id,
    postId: postId,
    userId: userId,
    body: body,
    createdAt: createdAt,
    parentCommentId: parentCommentId,
    editedAt: editedAt,
    author: card,
  );

  /// True when this row replies to a top-level comment.
  bool get isReply => parentCommentId != null;

  /// True when the server stamped an edit on this row.
  bool get isEdited => editedAt != null;

  /// True when [target] may receive a reply (one level of threading only).
  ///
  /// A reply can never be answered, so the UI hides its Reply action and the
  /// thread state refuses the request before any network call.
  static bool acceptsReplies(Comment target) => target.parentCommentId == null;

  /// Returns an error message when [body] is invalid, else null.
  ///
  /// Rules: trimmed length must be within 1..500 chars. The same rule applies
  /// to new comments, replies and edits of your own comment.
  static String? validateBody(String? body) {
    final trimmed = (body ?? '').trim();
    if (trimmed.length < minBodyLength) {
      return 'Write something first (min $minBodyLength character).';
    }
    if (trimmed.length > maxBodyLength) {
      return 'Keep it under $maxBodyLength characters '
          '(currently ${trimmed.length}).';
    }
    return null;
  }

  /// Builds an unpersisted comment, throwing [ArgumentError] on invalid body.
  ///
  /// [parentCommentId] makes it a reply; the caller (state layer) must have
  /// already checked that the target is a top-level comment of the same post.
  factory Comment.draft({
    required String postId,
    required String userId,
    required String body,
    String? parentCommentId,
  }) {
    if (postId.trim().isEmpty) {
      throw ArgumentError('postId must be non-empty.');
    }
    if (userId.trim().isEmpty) {
      throw ArgumentError('userId must be non-empty.');
    }
    if (parentCommentId != null && parentCommentId.trim().isEmpty) {
      throw ArgumentError('parentCommentId must be non-empty when set.');
    }
    final error = validateBody(body);
    if (error != null) throw ArgumentError(error);
    return Comment(
      postId: postId,
      userId: userId,
      body: body.trim(),
      parentCommentId: parentCommentId,
    );
  }

  /// Parses one `public.post_comments` row (Supabase REST/Realtime map).
  factory Comment.fromMap(Map<String, dynamic> map) {
    final String? parent = (map['parent_comment_id'] as String?)?.trim();
    return Comment(
      id: map['id'] as String?,
      postId: (map['post_id'] ?? '') as String,
      userId: (map['user_id'] ?? '') as String,
      body: (map['body'] ?? '') as String,
      createdAt: map['created_at'] == null
          ? null
          : DateTime.tryParse(map['created_at'] as String),
      parentCommentId: (parent == null || parent.isEmpty) ? null : parent,
      editedAt: map['edited_at'] == null
          ? null
          : DateTime.tryParse(map['edited_at'] as String),
    );
  }

  /// Copy with a few fields replaced. Null arguments keep the current value,
  /// so this can add an id/timestamp to a draft and rewrite an edited body.
  Comment copyWith({
    String? id,
    String? postId,
    String? userId,
    String? body,
    DateTime? createdAt,
    String? parentCommentId,
    DateTime? editedAt,
    PublicProfile? author,
  }) => Comment(
    id: id ?? this.id,
    postId: postId ?? this.postId,
    userId: userId ?? this.userId,
    body: body ?? this.body,
    createdAt: createdAt ?? this.createdAt,
    parentCommentId: parentCommentId ?? this.parentCommentId,
    editedAt: editedAt ?? this.editedAt,
    author: author ?? this.author,
  );

  /// Insert payload for `public.post_comments` (server sets id/created_at and
  /// stamps `edited_at`).
  /// RLS: authenticated users may insert only their own rows; a reply is
  /// rejected by the database trigger if its parent is missing, belongs to
  /// another post, or is itself a reply.
  Map<String, dynamic> toInsertMap() => <String, dynamic>{
    'post_id': postId,
    'user_id': userId,
    'body': body,
    if (parentCommentId != null) 'parent_comment_id': parentCommentId,
  };

  /// Update payload for editing this row's own body.
  ///
  /// `edited_at` is deliberately absent: the server trigger stamps it, so the
  /// client can never backdate or forge an edit marker.
  Map<String, dynamic> toEditMap(String newBody) => <String, dynamic>{
    'body': newBody.trim(),
  };
}
