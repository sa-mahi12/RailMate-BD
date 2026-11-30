import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/board_attachment_picker.dart';
import 'package:railmate_bd/features/board/media/post_attachment.dart';
import 'package:railmate_bd/features/board/post/compose_screen.dart';
import 'package:railmate_bd/features/board/post/post.dart';
import 'package:railmate_bd/features/board/post/post_actions.dart';
import 'package:railmate_bd/features/board/post/post_card.dart';
import 'package:railmate_bd/features/board/post/post_compose_state.dart';
import 'package:railmate_bd/features/board/post/post_feed_realtime.dart';
import 'package:railmate_bd/features/board/post/post_feed_state.dart';

/// P43 author editing: server-stamped edit marker, prefilled composer,
/// attachment add/remove/reorder with an explicit position, ownership
/// rejection, and realtime propagation. Fakes only, no network.
void main() {
  PostAttachment imageRow(String id, {int order = 0, String path = ''}) =>
      PostAttachment(
        id: id,
        postId: 'p1',
        ownerId: 'u1',
        kind: PostAttachmentKind.image,
        storagePath: path.isEmpty ? 'u1/p1/$id.jpg' : path,
        mimeType: 'image/jpeg',
        originalFilename: '$id.jpg',
        displayOrder: order,
      );

  Post post({
    String body = 'Original tip',
    DateTime? editedAt,
    List<PostAttachment> attachments = const <PostAttachment>[],
  }) => Post(
    id: 'p1',
    userId: 'u1',
    body: body,
    createdAt: DateTime(2026, 11, 20, 9),
    editedAt: editedAt,
    attachments: attachments,
  );

  PickedBoardFile picked() => const PickedBoardFile(
    filename: 'new.png',
    mimeType: 'image/png',
    bytes: <int>[1, 2, 3],
  );

  Future<Post> unusedUpdate({
    required String postId,
    required String body,
  }) async => post(body: body);

  Future<PostAttachment> unusedInsert({
    required PostAttachment row,
    required int position,
  }) async => row;

  group('Post model (P43)', () {
    test('parses the server-stamped edited_at and exposes the marker', () {
      final Post edited = Post.fromMap(<String, dynamic>{
        'id': 'p1',
        'user_id': 'u1',
        'body': 'Edited tip',
        'created_at': '2026-11-20T09:00:00Z',
        'edited_at': '2026-11-25T12:30:00Z',
      });
      expect(edited.isEdited, isTrue);
      expect(edited.editedAt, DateTime.utc(2026, 11, 25, 12, 30));
      expect(Post.editedLabel, 'Edited');

      final Post fresh = Post.fromMap(<String, dynamic>{
        'id': 'p2',
        'user_id': 'u1',
        'body': 'Fresh',
      });
      expect(fresh.isEdited, isFalse);
      expect(fresh.editedAt, isNull);
    });

    test('insert/update payloads never carry edited_at', () {
      final Post draft = Post.draft(userId: 'u1', body: 'Hello');
      expect(draft.toInsertMap().containsKey('edited_at'), isFalse);
      expect(draft.toEditMap(), <String, dynamic>{'body': 'Hello'});
      expect(buildPostEditPayload(body: '  Hello  '), <String, dynamic>{
        'body': 'Hello',
      });
      expect(
        () => buildPostEditPayload(body: '   '),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('edit affordances require a persisted own post', () {
      final Post published = post();
      expect(canEditPost(published, 'u1'), isTrue);
      expect(canEditPost(published, 'u2'), isFalse);
      expect(canEditPost(published, null), isFalse);
      expect(canDeletePost(published, 'u1'), isTrue);
      expect(
        canEditPost(const Post(userId: 'u1', body: 'draft'), 'u1'),
        isFalse,
      );
    });
  });

  group('edit composer state', () {
    test('prefills body and published attachment order', () {
      final PostComposeState state = PostComposeState.editing(
        post(
          attachments: <PostAttachment>[
            imageRow('a1'),
            imageRow('a2', order: 1),
          ],
        ),
      );
      expect(state.isEditing, isTrue);
      expect(state.body, 'Original tip');
      expect(state.editSlots.map((slot) => slot.label).toList(), <String>[
        'a1.jpg',
        'a2.jpg',
      ]);
      expect(state.editSlots.every((slot) => slot.isPublished), isTrue);
      state.dispose();
    });

    test('adds picks and links, and rejects duplicate links', () {
      final PostComposeState state = PostComposeState.editing(
        post(
          attachments: <PostAttachment>[
            PostAttachment(
              id: 'l1',
              postId: 'p1',
              ownerId: 'u1',
              kind: PostAttachmentKind.link,
              externalUrl: 'https://example.com/a',
            ),
          ],
        ),
      );
      expect(state.addEditLinkAttachment('https://example.com/a'), isNotNull);
      expect(state.addEditLinkAttachment('https://example.com/b'), isNull);
      expect(state.addEditPickedAttachment(picked()), isNull);
      expect(state.editSlots.length, 3);
      expect(state.editSlots.last.isDraft, isTrue);
      state.dispose();
    });

    test('moving a slot changes the persisted order input', () async {
      final PostComposeState state = PostComposeState.editing(
        post(
          attachments: <PostAttachment>[
            imageRow('a1'),
            imageRow('a2', order: 1),
            imageRow('a3', order: 2),
          ],
        ),
      );
      state.moveEditAttachment(0, 2);
      expect(
        state.editSlots.map((slot) => slot.attachmentId).toList(),
        <String>['a2', 'a3', 'a1'],
      );
      final List<List<String>> reorders = <List<String>>[];
      final bool ok = await state.saveEdit(
        updatePost: unusedUpdate,
        deleteAttachment: (_) async {},
        uploadAttachment: (
          String path,
          List<int> bytes,
          String contentType,
        ) async {},
        insertAttachment: unusedInsert,
        reorderAttachments:
            ({
              required String postId,
              required List<String> attachmentIds,
            }) async {
              reorders.add(attachmentIds);
            },
        newUuid: () => 'uuid',
      );
      expect(ok, isTrue);
      expect(reorders, <List<String>>[
        <String>['a2', 'a3', 'a1'],
      ]);
      state.dispose();
    });
  });

  group('save edit', () {
    test('updates the body and keeps the server-stamped marker', () async {
      final List<String> updates = <String>[];
      final PostComposeState state = PostComposeState.editing(post());
      state.setBody('  Updated tip  ');
      final DateTime stamped = DateTime.utc(2026, 11, 25, 12);
      final bool ok = await state.saveEdit(
        updatePost: ({required String postId, required String body}) async {
          updates.add('$postId|$body');
          return post(body: body, editedAt: stamped);
        },
        deleteAttachment: (_) async {},
        uploadAttachment: (
          String path,
          List<int> bytes,
          String contentType,
        ) async {},
        insertAttachment: unusedInsert,
        reorderAttachments: ({
          required String postId,
          required List<String> attachmentIds,
        }) async {},
        newUuid: () => 'uuid',
      );
      expect(ok, isTrue);
      expect(updates, <String>['p1|Updated tip']);
      expect(state.editSaved, isTrue);
      expect(state.editError, isNull);
      expect(state.editingPost!.body, 'Updated tip');
      expect(state.editingPost!.isEdited, isTrue);
      state.dispose();
    });

    test('an unchanged body sends no update (marker never moves)', () async {
      var updates = 0;
      final PostComposeState state = PostComposeState.editing(post());
      final bool ok = await state.saveEdit(
        updatePost: ({required String postId, required String body}) async {
          updates++;
          return post(body: body);
        },
        deleteAttachment: (_) async {},
        uploadAttachment: (
          String path,
          List<int> bytes,
          String contentType,
        ) async {},
        insertAttachment: unusedInsert,
        reorderAttachments: ({
          required String postId,
          required List<String> attachmentIds,
        }) async {},
        newUuid: () => 'uuid',
      );
      expect(ok, isTrue);
      expect(updates, 0);
      state.dispose();
    });

    test('removing a published attachment deletes row + object', () async {
      final List<String> deletedRows = <String>[];
      final List<String> deletedObjects = <String>[];
      final PostComposeState state = PostComposeState.editing(
        post(
          attachments: <PostAttachment>[
            imageRow('a1'),
            imageRow('a2', order: 1),
          ],
        ),
      );
      state.removeEditAttachmentAt(1);
      expect(state.editSlots.length, 1);
      expect(state.removedEditAttachments.map((row) => row.id), <String>['a2']);
      final bool ok = await state.saveEdit(
        updatePost: unusedUpdate,
        deleteAttachment: (String id) async => deletedRows.add(id),
        uploadAttachment: (
          String path,
          List<int> bytes,
          String contentType,
        ) async {},
        insertAttachment: unusedInsert,
        reorderAttachments: ({
          required String postId,
          required List<String> attachmentIds,
        }) async {},
        newUuid: () => 'uuid',
        deleteObject: (String path) async => deletedObjects.add(path),
      );
      expect(ok, isTrue);
      expect(deletedRows, <String>['a2']);
      expect(deletedObjects, <String>['u1/p1/a2.jpg']);
      expect(state.pendingEditMediaCleanup, 0);
      state.dispose();
    });

    test(
      'a new pick is uploaded and inserted at its explicit position',
      () async {
        final List<String> uploads = <String>[];
        final List<int> positions = <int>[];
        final PostComposeState state = PostComposeState.editing(
          post(attachments: <PostAttachment>[imageRow('a1')]),
        );
        expect(state.addEditPickedAttachment(picked()), isNull);
        state.moveEditAttachment(1, 0);
        final bool ok = await state.saveEdit(
          updatePost: unusedUpdate,
          deleteAttachment: (_) async {},
          uploadAttachment:
              (String path, List<int> bytes, String contentType) async {
                uploads.add('$path|${bytes.length}');
              },
          insertAttachment:
              ({required PostAttachment row, required int position}) async {
                positions.add(position);
                return PostAttachment(
                  id: 'new',
                  postId: row.postId,
                  ownerId: row.ownerId,
                  kind: row.kind,
                  storagePath: row.storagePath,
                  mimeType: row.mimeType,
                  originalFilename: row.originalFilename,
                  fileSizeBytes: row.fileSizeBytes,
                  displayOrder: row.displayOrder,
                );
              },
          reorderAttachments: ({
            required String postId,
            required List<String> attachmentIds,
          }) async {},
          newUuid: () => 'fixed-uuid',
        );
        expect(ok, isTrue);
        expect(uploads, <String>['u1/p1/fixed-uuid.png|3']);
        expect(positions, <int>[0]);
        expect(
          state.editSlots.map((slot) => slot.attachmentId).toList(),
          <String>['new', 'a1'],
        );
        expect(
          state.editingPost!.attachments.map((row) => row.id).toList(),
          <String>['new', 'a1'],
        );
        expect(
          state.editingPost!.attachments
              .map((row) => row.displayOrder)
              .toList(),
          <int>[0, 1],
        );
        state.dispose();
      },
    );

    test('a retried save never inserts the same pick twice', () async {
      var inserts = 0;
      var firstAttempt = true;
      final PostComposeState state = PostComposeState.editing(post());
      expect(state.addEditPickedAttachment(picked()), isNull);

      Future<bool> attempt() => state.saveEdit(
        updatePost: unusedUpdate,
        deleteAttachment: (_) async {},
        uploadAttachment: (
          String path,
          List<int> bytes,
          String contentType,
        ) async {},
        insertAttachment:
            ({required PostAttachment row, required int position}) async {
              inserts++;
              return PostAttachment(
                id: 'new',
                postId: row.postId,
                ownerId: row.ownerId,
                kind: row.kind,
                storagePath: row.storagePath,
                mimeType: row.mimeType,
                originalFilename: row.originalFilename,
                fileSizeBytes: row.fileSizeBytes,
                displayOrder: row.displayOrder,
              );
            },
        reorderAttachments:
            ({
              required String postId,
              required List<String> attachmentIds,
            }) async {
              if (firstAttempt) {
                firstAttempt = false;
                throw Exception('down');
              }
            },
        newUuid: () => 'uuid',
      );

      expect(await attempt(), isTrue);
      expect(state.editWarning, contains('order'));
      expect(await attempt(), isTrue);
      expect(inserts, 1);
      state.dispose();
    });

    test('a rejected update never reports success', () async {
      final PostComposeState state = PostComposeState.editing(post());
      state.setBody('Changed');
      final bool ok = await state.saveEdit(
        updatePost: ({required String postId, required String body}) async {
          throw Exception('NOT_POST_AUTHOR');
        },
        deleteAttachment: (_) async {},
        uploadAttachment: (
          String path,
          List<int> bytes,
          String contentType,
        ) async {},
        insertAttachment: unusedInsert,
        reorderAttachments: ({
          required String postId,
          required List<String> attachmentIds,
        }) async {},
        newUuid: () => 'uuid',
      );
      expect(ok, isFalse);
      expect(state.editSaved, isFalse);
      expect(state.editError, isNotNull);
      expect(state.editError, isNot(contains('NOT_POST_AUTHOR')));
      state.dispose();
    });

    test(
      'a failed object delete stays pending, never claimed removed',
      () async {
        final PostComposeState state = PostComposeState.editing(
          post(attachments: <PostAttachment>[imageRow('a1'), imageRow('a2')]),
        );
        state.removeEditAttachmentAt(0);
        final bool ok = await state.saveEdit(
          updatePost: unusedUpdate,
          deleteAttachment: (_) async {},
          uploadAttachment: (
            String path,
            List<int> bytes,
            String contentType,
          ) async {},
          insertAttachment: unusedInsert,
          reorderAttachments: ({
            required String postId,
            required List<String> attachmentIds,
          }) async {},
          newUuid: () => 'uuid',
          deleteObject: (String path) async => throw Exception('bucket down'),
        );
        expect(ok, isTrue);
        expect(state.pendingEditMediaCleanup, 1);
        expect(state.editWarning, contains('pending'));
        state.dispose();
      },
    );
  });

  group('edit composer screen', () {
    Future<void> pumpEdit(WidgetTester tester, PostComposeState state) {
      return tester.pumpWidget(
        MaterialApp(
          home: BoardComposeScreen(
            compose: state,
            userId: 'u1',
            newUuid: () => 'uuid',
            createPost: ({
              required String userId,
              required String body,
            }) async => post(body: body),
            uploadBytes: (String path, List<int> bytes) async {},
            deletePost: (_) async {},
            pickAttachment: (_) async => null,
            updatePost: unusedUpdate,
            deleteAttachment: (_) async {},
            uploadAttachment: (
              String path,
              List<int> bytes,
              String contentType,
            ) async {},
            insertPositionedAttachment: unusedInsert,
            reorderAttachments: ({
              required String postId,
              required List<String> attachmentIds,
            }) async {},
          ),
        ),
      );
    }

    testWidgets('preloads the post and confirms published removal', (
      WidgetTester tester,
    ) async {
      final PostComposeState state = PostComposeState.editing(
        post(attachments: <PostAttachment>[imageRow('a1'), imageRow('a2')]),
      );
      await pumpEdit(tester, state);
      expect(find.text('Edit post'), findsOneWidget);
      expect(find.text('Save changes'), findsOneWidget);
      expect(find.text('a1.jpg'), findsOneWidget);
      expect(find.text('Published'), findsNWidgets(2));

      await tester.tap(find.byTooltip('Remove attachment').first);
      await tester.pumpAndSettle();
      expect(find.text('Remove attachment?'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(state.editSlots.length, 2);

      await tester.tap(find.byTooltip('Remove attachment').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(state.editSlots.length, 1);
      expect(state.removedEditAttachments.single.id, 'a1');
    });
  });

  group('public readers see edits', () {
    testWidgets('the card shows the Edited marker', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BoardPostCard(
              post: post(editedAt: DateTime(2026, 11, 25, 12)),
            ),
          ),
        ),
      );
      expect(find.text('Edited'), findsOneWidget);
    });

    testWidgets('an unedited card shows no marker', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BoardPostCard(post: post())),
        ),
      );
      expect(find.text('Edited'), findsNothing);
    });

    test('a realtime update carries edited_at into the feed', () async {
      final PostFeedState feed = PostFeedState(
        fetchPosts: ({int limit = 20}) async => <Post>[post()],
      );
      await feed.load();
      applyPostEventToFeed(
        feed,
        BoardPostEvent(
          eventId: 'e1',
          kind: BoardPostEventKind.update,
          post: post(
            body: 'Edited tip',
            editedAt: DateTime.utc(2026, 11, 25, 12),
          ),
        ),
      );
      expect(feed.posts.single.body, 'Edited tip');
      expect(feed.posts.single.isEdited, isTrue);
    });
  });
}
