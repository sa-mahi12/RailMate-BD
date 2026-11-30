/// P43 — client-side visibility and block guards.
///
/// The database is the authority: `posts_read`, `comments_read` and
/// `attachments_read` already exclude hidden/removed rows and blocked
/// readers (see `20261126000003_p43_moderation_console.sql`). This file is the
/// second line of defence for rows a client already holds in memory — a
/// cached feed page, a realtime payload, a test fixture — so a hidden row is
/// never painted as if a moderator had not touched it.
///
/// Pure Dart: no Flutter, no Supabase, no I/O.
library;

import 'moderation_models.dart';

/// Column names used by the board tables.
const String defaultAuthorKey = 'user_id';
const String defaultVisibilityKey = 'visibility';

/// Reads the visibility of [row], treating a row with no column as visible.
///
/// A legacy row written before P43 has no `visibility` key at all and was
/// public for its whole life, so "absent means visible" is the only honest
/// reading. An *unknown* non-empty value is also treated as visible because
/// this client cannot know what a newer server meant; the read policy is what
/// actually keeps such a row away.
ContentVisibility visibilityOf(
  Map<String, dynamic> row, {
  String visibilityKey = defaultVisibilityKey,
}) {
  final Object? raw = row[visibilityKey];
  if (raw is! String || raw.isEmpty) return ContentVisibility.visible;
  for (final ContentVisibility value in ContentVisibility.values) {
    if (value.dbValue == raw) return value;
  }
  return ContentVisibility.visible;
}

/// Whether [row] may be rendered for [viewerId].
///
/// Rules, matching the SQL read policy:
/// * `visible` — anyone, signed in or not.
/// * `hidden` / `removed` — only the row's author still sees it.
bool canReadRow(
  Map<String, dynamic> row, {
  required String? viewerId,
  String authorKey = defaultAuthorKey,
  String visibilityKey = defaultVisibilityKey,
}) {
  if (visibilityOf(row, visibilityKey: visibilityKey) ==
      ContentVisibility.visible) {
    return true;
  }
  final Object? author = row[authorKey];
  return viewerId != null && author is String && author == viewerId;
}

/// [rows] filtered by [canReadRow], order preserved.
List<Map<String, dynamic>> visibleRows(
  List<Map<String, dynamic>> rows, {
  required String? viewerId,
  String authorKey = defaultAuthorKey,
  String visibilityKey = defaultVisibilityKey,
}) {
  return <Map<String, dynamic>>[
    for (final Map<String, dynamic> row in rows)
      if (canReadRow(
        row,
        viewerId: viewerId,
        authorKey: authorKey,
        visibilityKey: visibilityKey,
      ))
        row,
  ];
}

/// One-directional block facts for the signed-in account.
///
/// The app only ever receives its own outbound list (`my_blocks()`); the
/// inbound side is enforced entirely by the server and is deliberately never
/// disclosed, so a blocked account is not told it was blocked. The two sets
/// exist together here because the semantics are directional and get tested
/// in both directions:
///
/// * [blockedByMe] — accounts I blocked. Their public presence is unchanged
///   for me; what changes is what *they* can reach.
/// * [blockedMe] — accounts that blocked me. Their profile card, attribution,
///   posts, comments and attachments are unavailable to me, and I cannot
///   comment on their posts.
class BlockRelations {
  /// The signed-in account, null when signed out.
  final String? selfId;

  /// Accounts this account blocked.
  final Set<String> blockedByMe;

  /// Accounts that blocked this account (server-enforced; never shown).
  final Set<String> blockedMe;

  const BlockRelations({
    this.selfId,
    this.blockedByMe = const <String>{},
    this.blockedMe = const <String>{},
  });

  static const BlockRelations none = BlockRelations();

  /// True when [blockerId] has blocked [blockedId].
  bool isBlocked({required String blockerId, required String blockedId}) {
    if (blockerId == blockedId) return false;
    if (blockerId == selfId) return blockedByMe.contains(blockedId);
    if (blockedId == selfId) return blockedMe.contains(blockerId);
    return false;
  }

  /// Whether the signed-in account may see [authorId]'s public card/content.
  bool canSeeContentOf(String authorId) => !blockedMe.contains(authorId);

  /// Whether the signed-in account may comment on [authorId]'s post.
  bool canCommentOn(String authorId) => !blockedMe.contains(authorId);

  /// Copy with one outbound block added (optimistic UI after `block_user`).
  BlockRelations withBlock(String userId) => BlockRelations(
    selfId: selfId,
    blockedByMe: <String>{...blockedByMe, userId},
    blockedMe: blockedMe,
  );

  /// Copy with one outbound block removed (after `unblock_user`).
  BlockRelations withoutBlock(String userId) => BlockRelations(
    selfId: selfId,
    blockedByMe: <String>{...blockedByMe}..remove(userId),
    blockedMe: blockedMe,
  );
}
