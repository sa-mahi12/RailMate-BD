import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/post_attachment.dart';
import 'package:railmate_bd/features/board/post/my_posts_screen.dart';
import 'package:railmate_bd/features/board/post/my_posts_state.dart';
import 'package:railmate_bd/features/board/post/post.dart';
import 'package:railmate_bd/features/board/post/post_delete.dart';
import 'package:railmate_bd/features/board/post/post_media_cleanup.dart';

/// P43 delete: the cleanup row is written BEFORE the post row disappears,
/// pending objects are retried and reported honestly, and a second delete is a
/// no-op. Fakes only, no network.
void main() {
  PostAttachment imageRow(String id) => PostAttachment(
    id: id,
    postId: 'p1',
    ownerId: 'u1',
    kind: PostAttachmentKind.image,
    storagePath: 'u1/p1/$id.jpg',
    mimeType: 'image/jpeg',
    originalFilename: '$id.jpg',
  );

  Post post({
    List<PostAttachment> attachments = const <PostAttachment>[],
    String? imagePath,
    String userId = 'u1',
  }) => Post(
    id: 'p1',
    userId: userId,
    body: 'Trip tip',
    imagePath: imagePath,
    createdAt: DateTime(2026, 11, 20, 9),
    attachments: attachments,
  );

  group('delete with cleanup queue', () {
    test('writes every cleanup row before deleting the post row', () async {
      final List<String> log = <String>[];
      var seq = 0;
      final PostDeleteOutcome outcome = await deleteOwnPost(
        post: post(
          attachments: <PostAttachment>[imageRow('a1'), imageRow('a2')],
        ),
        ownerId: 'u1',
        enqueueCleanup: (PostMediaCleanup row) async {
          log.add('enqueue:${row.storagePath}');
          seq++;
          return PostMediaCleanup(
            id: 'c$seq',
            ownerId: row.ownerId,
            postId: row.postId,
            storagePath: row.storagePath,
          );
        },
        deletePost: (String postId) async => log.add('post:$postId'),
        deleteAttachment: (String id) async => log.add('row:$id'),
        deleteObject: (String path) async => log.add('object:$path'),
        updateCleanup: ({
          required String cleanupId,
          required MediaCleanupStatus status,
          int attemptsDelta = 0,
          String? lastError,
        }) async => log.add('${status.dbValue}:$cleanupId'),
      );

      expect(outcome.deleted, isTrue);
      expect(outcome.mediaCleanupPending, isFalse);
      expect(outcome.pendingMedia, 0);
      expect(log, <String>[
        'enqueue:u1/p1/a1.jpg',
        'enqueue:u1/p1/a2.jpg',
        'post:p1',
        'row:a1',
        'row:a2',
        'object:u1/p1/a1.jpg',
        'done:c1',
        'object:u1/p1/a2.jpg',
        'done:c2',
      ]);
    });

    test('a queue failure aborts before the post is touched', () async {
      var deleteCalls = 0;
      final PostDeleteOutcome outcome = await deleteOwnPost(
        post: post(attachments: <PostAttachment>[imageRow('a1')]),
        ownerId: 'u1',
        enqueueCleanup: (PostMediaCleanup row) async =>
            throw Exception('offline'),
        deletePost: (String postId) async => deleteCalls++,
        updateCleanup: ({
          required String cleanupId,
          required MediaCleanupStatus status,
          int attemptsDelta = 0,
          String? lastError,
        }) async {},
      );
      expect(outcome.deleted, isFalse);
      expect(deleteCalls, 0);
      expect(outcome.errorMessage, isNotNull);
      expect(outcome.errorMessage, isNot(contains('offline')));
    });

    test(
      'a post-delete failure keeps the media and reports honestly',
      () async {
        var objectCalls = 0;
        final PostDeleteOutcome outcome = await deleteOwnPost(
          post: post(attachments: <PostAttachment>[imageRow('a1')]),
          ownerId: 'u1',
          enqueueCleanup: (PostMediaCleanup row) async => PostMediaCleanup(
            id: 'c1',
            ownerId: row.ownerId,
            postId: row.postId,
            storagePath: row.storagePath,
          ),
          deletePost: (String postId) async => throw Exception('down'),
          deleteObject: (String path) async => objectCalls++,
          updateCleanup: ({
            required String cleanupId,
            required MediaCleanupStatus status,
            int attemptsDelta = 0,
            String? lastError,
          }) async {},
        );
        expect(outcome.deleted, isFalse);
        expect(outcome.pendingMedia, 0);
        expect(objectCalls, 0);
        expect(outcome.errorMessage, isNotNull);
      },
    );

    test('a failed bucket delete is reported pending, never removed', () async {
      final List<String> updates = <String>[];
      final PostDeleteOutcome outcome = await deleteOwnPost(
        post: post(attachments: <PostAttachment>[imageRow('a1')]),
        ownerId: 'u1',
        enqueueCleanup: (PostMediaCleanup row) async => PostMediaCleanup(
          id: 'c1',
          ownerId: row.ownerId,
          postId: row.postId,
          storagePath: row.storagePath,
        ),
        deletePost: (String postId) async {},
        deleteObject: (String path) async => throw Exception('bucket down'),
        updateCleanup: ({
          required String cleanupId,
          required MediaCleanupStatus status,
          int attemptsDelta = 0,
          String? lastError,
        }) async => updates.add('${status.dbValue}:$cleanupId:$attemptsDelta'),
      );
      expect(outcome.deleted, isTrue);
      expect(outcome.mediaCleanupPending, isTrue);
      expect(outcome.pendingMedia, 1);
      expect(updates, <String>['pending:c1:1']);
    });

    test('a non-owner delete never reaches the server seams', () async {
      var calls = 0;
      final PostDeleteOutcome outcome = await deleteOwnPost(
        post: post(userId: 'u1'),
        ownerId: 'u2',
        enqueueCleanup: (PostMediaCleanup row) async {
          calls++;
          return row;
        },
        deletePost: (String postId) async => calls++,
        updateCleanup: ({
          required String cleanupId,
          required MediaCleanupStatus status,
          int attemptsDelta = 0,
          String? lastError,
        }) async => calls++,
      );
      expect(outcome.deleted, isFalse);
      expect(calls, 0);
      expect(outcome.errorMessage, contains('own post'));
    });
  });

  group('pending cleanup retry', () {
    PostMediaCleanup pending(String id, String postId, String path) =>
        PostMediaCleanup(
          id: id,
          ownerId: 'u1',
          postId: postId,
          storagePath: path,
          status: MediaCleanupStatus.pending,
        );

    test('deletes every confirmed-orphan object and marks it done', () async {
      final List<String> objects = <String>[];
      final List<String> updates = <String>[];
      final MediaCleanupRetryResult result = await retryPendingMediaCleanup(
        fetchPending: () async => <PostMediaCleanup>[
          pending('c1', 'p1', 'u1/p1/a.jpg'),
          pending('c2', 'p2', 'u1/p2/b.jpg'),
        ],
        deleteObject: (String path) async => objects.add(path),
        postStillExists: (String postId) async => false,
        updateCleanup: ({
          required String cleanupId,
          required MediaCleanupStatus status,
          int attemptsDelta = 0,
          String? lastError,
        }) async => updates.add('${status.dbValue}:$cleanupId'),
      );
      expect(result.isClean, isTrue);
      expect(result.done, 2);
      expect(objects, <String>['u1/p1/a.jpg', 'u1/p2/b.jpg']);
      expect(updates, <String>['done:c1', 'done:c2']);
    });

    test(
      'a still-existing post keeps its media (stale queue dropped)',
      () async {
        var objectCalls = 0;
        final List<String> notes = <String>[];
        final MediaCleanupRetryResult result = await retryPendingMediaCleanup(
          fetchPending: () async => <PostMediaCleanup>[
            pending('c1', 'p1', 'u1/p1/a.jpg'),
          ],
          deleteObject: (String path) async => objectCalls++,
          postStillExists: (String postId) async => true,
          updateCleanup: ({
            required String cleanupId,
            required MediaCleanupStatus status,
            int attemptsDelta = 0,
            String? lastError,
          }) async => notes.add('${status.dbValue}:${lastError ?? ''}'),
        );
        expect(result.isClean, isTrue);
        expect(objectCalls, 0);
        expect(notes.single, contains('post still exists'));
      },
    );

    test('a failed object delete stays pending with attempts + 1', () async {
      final List<String> updates = <String>[];
      final MediaCleanupRetryResult result = await retryPendingMediaCleanup(
        fetchPending: () async => <PostMediaCleanup>[
          pending('c1', 'p1', 'u1/p1/a.jpg'),
        ],
        deleteObject: (String path) async => throw Exception('down'),
        postStillExists: (String postId) async => false,
        updateCleanup: ({
          required String cleanupId,
          required MediaCleanupStatus status,
          int attemptsDelta = 0,
          String? lastError,
        }) async => updates.add('${status.dbValue}:$cleanupId:$attemptsDelta'),
      );
      expect(result.isClean, isFalse);
      expect(result.pending, 1);
      expect(updates, <String>['pending:c1:1']);
    });

    test(
      'an unreadable queue is an honest failure, not a clean pass',
      () async {
        final MediaCleanupRetryResult result = await retryPendingMediaCleanup(
          fetchPending: () async => throw Exception('offline'),
          deleteObject: (String path) async {},
          postStillExists: (String postId) async => false,
          updateCleanup: ({
            required String cleanupId,
            required MediaCleanupStatus status,
            int attemptsDelta = 0,
            String? lastError,
          }) async {},
        );
        expect(result.isClean, isFalse);
        expect(result.errorMessage, isNotNull);
      },
    );
  });

  group('My posts delete', () {
    Future<void> pumpMyPosts(
      WidgetTester tester, {
      required List<Post> rows,
      DeleteMyPost? delete,
      RetryMyMediaCleanup? retry,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MyPostsScreen(
            fetchMyPosts: ({int limit = 50}) async => rows,
            deletePost:
                delete ??
                (Post post) async => const PostDeleteOutcome(deleted: true),
            retryMediaCleanup: retry,
            currentUserId: 'u1',
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('delete is behind a confirmation and removes the row', (
      WidgetTester tester,
    ) async {
      var deletes = 0;
      await pumpMyPosts(
        tester,
        rows: <Post>[post()],
        delete: (Post post) async {
          deletes++;
          return const PostDeleteOutcome(deleted: true);
        },
      );
      expect(find.text('Trip tip'), findsOneWidget);

      await tester.tap(find.byTooltip('Delete post'));
      await tester.pumpAndSettle();
      expect(find.text('Delete post?'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(deletes, 0);
      expect(find.text('Trip tip'), findsOneWidget);

      await tester.tap(find.byTooltip('Delete post'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(deletes, 1);
      expect(find.text('Trip tip'), findsNothing);
    });

    testWidgets('pending media is shown as pending with a retry', (
      WidgetTester tester,
    ) async {
      var retries = 0;
      await pumpMyPosts(
        tester,
        rows: <Post>[post()],
        delete: (Post post) async => const PostDeleteOutcome(
          deleted: true,
          queuedMedia: 1,
          pendingMedia: 1,
        ),
        retry: () async {
          retries++;
          return const MediaCleanupRetryResult(done: 1);
        },
      );
      await tester.tap(find.byTooltip('Delete post'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();

      expect(find.textContaining('Media cleanup pending'), findsWidgets);
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(retries, 1);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('a second delete of the same post is a no-op', (
      WidgetTester tester,
    ) async {
      var deletes = 0;
      final MyPostsState state = MyPostsState(
        fetchMyPosts: ({int limit = 50}) async => <Post>[post()],
        deletePost: (Post post) async {
          deletes++;
          return const PostDeleteOutcome(deleted: true);
        },
        currentUserId: 'u1',
      );
      await state.load();
      final Post row = state.posts.single;
      expect(await state.delete(row), isTrue);
      expect(await state.delete(row), isFalse);
      expect(deletes, 1);
      expect(state.posts, isEmpty);
      state.dispose();
    });
  });
}
