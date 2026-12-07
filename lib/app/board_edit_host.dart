/// P43 - host helpers that wire one post's edit/delete flows to the hosted
/// closures in [AppDependencies].
///
/// The widgets themselves never import Supabase: they receive seams. This file
/// is the single place that closes those seams over the real backend, so the
/// composer, My posts and the retry path all behave the same way.
library;

import 'package:flutter/material.dart';

import '../features/board/media/board_attachment_picker.dart';
import '../features/board/post/compose_screen.dart';
import '../features/board/post/my_posts_screen.dart';
import '../features/board/post/my_posts_state.dart';
import '../features/board/post/post.dart';
import '../features/board/post/post_compose_state.dart';
import '../features/board/post/post_delete.dart';
import '../features/board/share/post_links.dart';
import 'dependencies.dart';

/// Opens the existing composer pre-loaded with [post], in edit mode.
///
/// Ownership is checked by the database (RLS + the reorder RPC); the UI also
/// refuses to offer the action for another author's post.
Future<bool> openBoardEditor(
  BuildContext context, {
  required Post post,
  required String userId,
  required AppDependencies dependencies,
  String Function()? newUuid,
}) async {
  final PostComposeState compose = PostComposeState.editing(post);
  final bool? saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      builder: (BuildContext routeContext) => BoardComposeScreen(
        compose: compose,
        userId: userId,
        newUuid:
            newUuid ?? () => DateTime.now().microsecondsSinceEpoch.toString(),
        createPost: dependencies.createBoardPost,
        uploadBytes: dependencies.uploadBoardImage,
        deletePost: dependencies.deleteBoardPost,
        deleteObject: dependencies.deleteBoardObject,
        updatePostImage: dependencies.updateBoardPostImage,
        pickImageBytes: null,
        pickAttachment: pickBoardAttachment,
        uploadAttachment: dependencies.uploadBoardAttachment,
        insertAttachment: dependencies.insertBoardAttachment,
        updatePost: dependencies.updateBoardPost,
        deleteAttachment: dependencies.deleteBoardAttachment,
        insertPositionedAttachment: dependencies.insertBoardAttachmentAt,
        reorderAttachments: dependencies.reorderBoardAttachments,
        enqueueMediaCleanup: dependencies.enqueueBoardMediaCleanup,
        // pop (not maybePop): a saved edit must not trigger the unsaved-
        // changes guard, and `true` tells the caller to refresh its list.
        onDone: () => Navigator.of(routeContext).pop(true),
      ),
    ),
  );
  return saved == true;
}

/// Author delete with retryable Storage cleanup, closed over the backend.
Future<PostDeleteOutcome> deleteOwnBoardPost({
  required Post post,
  required String ownerId,
  required AppDependencies dependencies,
}) {
  return deleteOwnPost(
    post: post,
    ownerId: ownerId,
    deletePost: dependencies.deleteBoardPost,
    enqueueCleanup: dependencies.enqueueBoardMediaCleanup,
    updateCleanup: dependencies.updateBoardMediaCleanup,
    deleteObject: dependencies.deleteBoardObject,
    deleteAttachment: dependencies.deleteBoardAttachment,
  );
}

/// Retries this author's pending Storage deletes (called on launch and after a
/// delete/refresh).
Future<MediaCleanupRetryResult> retryOwnMediaCleanup(
  AppDependencies dependencies,
) {
  return retryPendingMediaCleanup(
    fetchPending: dependencies.fetchPendingBoardMediaCleanup,
    deleteObject: dependencies.deleteBoardObject,
    postStillExists: dependencies.boardPostExists,
    updateCleanup: dependencies.updateBoardMediaCleanup,
  );
}

/// Builds the My-posts screen for the signed-in author.
MyPostsScreen buildMyPostsScreen({
  required AppDependencies dependencies,
  required String userId,
  required void Function(Post post) onOpenPost,
  required Future<void> Function(Post post) onEditPost,
  required Future<bool> Function(String text) copyText,
}) {
  return MyPostsScreen(
    fetchMyPosts: ({int limit = MyPostsState.defaultLimit}) =>
        dependencies.fetchBoardPostsByAuthor(userId, limit: limit),
    deletePost: (Post post) => deleteOwnBoardPost(
      post: post,
      ownerId: userId,
      dependencies: dependencies,
    ),
    retryMediaCleanup: () => retryOwnMediaCleanup(dependencies),
    currentUserId: userId,
    onOpenPost: onOpenPost,
    onEditPost: onEditPost,
    copyText: copyText,
  );
}

/// Convenience: permanent link for a post, used by the copy action.
String boardPostPermalink(Post post) {
  final String? id = post.id;
  return id == null ? '' : postPermalink(id);
}
