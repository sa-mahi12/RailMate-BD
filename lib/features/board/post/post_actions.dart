/// P43 — author-only edit/delete affordances for Journey Board posts.
///
/// Pure Dart helpers shared by the post card, the My posts screen and the
/// composer. Ownership is decided on the client only to decide what to *show*;
/// the database remains the enforcer (`posts_edit_own` RLS plus the
/// `stamp_post_edited_at` trigger and the delete/attachment policies).
library;

import 'post.dart';

/// True when [currentUserId] authored [post] (identity only).
///
/// Signed-out readers (`null`/empty id) never own a post.
bool isOwnPost(Post post, String? currentUserId) {
  final String uid = (currentUserId ?? '').trim();
  if (uid.isEmpty) return false;
  return post.userId == uid;
}

/// True when [post] is persisted and authored by [currentUserId].
///
/// A not-yet-inserted draft (null/empty [Post.id]) cannot be edited or
/// deleted through the server seams, so it never offers those actions.
bool canEditPost(Post post, String? currentUserId) {
  final String? id = post.id;
  if (id == null || id.isEmpty) return false;
  return isOwnPost(post, currentUserId);
}

/// True when [currentUserId] may delete [post]. Same contract as
/// [canEditPost]; kept as a named intent so the UI reads honestly.
bool canDeletePost(Post post, String? currentUserId) =>
    canEditPost(post, currentUserId);

/// Update payload for an author edit: the trimmed body, nothing else.
///
/// `edited_at` is deliberately absent — the server trigger stamps it when the
/// content actually changes, so a retry with identical text never moves the
/// marker and a forged timestamp can never enter the row.
///
/// Throws [ArgumentError] when [body] is not a valid post body (trimmed
/// length 1..[Post.maxBodyLength]).
Map<String, dynamic> buildPostEditPayload({required String body}) {
  final String trimmed = body.trim();
  final String? error = Post.validateBody(trimmed);
  if (error != null) throw ArgumentError(error);
  return <String, dynamic>{'body': trimmed};
}
