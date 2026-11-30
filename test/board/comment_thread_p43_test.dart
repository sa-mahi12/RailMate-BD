import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/comments/comment.dart';
import 'package:railmate_bd/features/board/comments/comment_author.dart';
import 'package:railmate_bd/features/board/comments/comment_section.dart';
import 'package:railmate_bd/features/board/comments/comment_subscription.dart';
import 'package:railmate_bd/features/board/comments/comment_thread.dart';
import 'package:railmate_bd/features/board/profile/public_profile.dart';

/// P43 comment threading: one reply level, own-row edit/delete, report by id,
/// bounded loading and realtime INSERT/UPDATE/DELETE over replies.
///
/// Every test here is a **mocked/hermetic** test: the thread and the section
/// are driven through injected fakes, no Supabase client, no device. The two
/// older files (`comment_section_test.dart`, `comment_section_realtime_test.dart`)
/// keep pinning the B08 contract and must stay green.
void main() {
  /// One row builder. `minute` fixes a deterministic ordering key.
  Comment row(
    String id, {
    String postId = 'p1',
    String userId = 'u2',
    String body = 'Body',
    int minute = 0,
    String? parent,
    DateTime? editedAt,
  }) => Comment(
    id: id,
    postId: postId,
    userId: userId,
    body: body,
    createdAt: DateTime(2026, 11, 26, 10, minute),
    parentCommentId: parent,
    editedAt: editedAt,
  );

  Future<CommentThread> loaded(
    List<Comment> rows, {
    int pageSize = kCommentParentPageSize,
    FetchCommentPage? pager,
  }) async {
    final thread = CommentThread(
      postId: 'p1',
      fetchComments: ({required String postId}) async =>
          rows.where((Comment c) => c.postId == postId).toList(),
      fetchCommentPage: pager,
      pageSize: pageSize,
    );
    await thread.load();
    return thread;
  }

  /// A reply insert that always succeeds and records its parent id.
  AddCommentReplyRow replyWriter(List<String> parents, {bool fail = false}) =>
      ({
        required String postId,
        required String userId,
        required String body,
        required String parentCommentId,
      }) async {
        parents.add(parentCommentId);
        if (fail) throw StateError('write failed');
        return Comment(
          id: 'new-reply',
          postId: postId,
          userId: userId,
          body: body,
          createdAt: DateTime(2026, 11, 26, 11),
          parentCommentId: parentCommentId,
        );
      };

  group('model', () {
    test('threading fields default to null so B08 calls still compile', () {
      const Comment plain = Comment(postId: 'p1', userId: 'u1', body: 'hi');
      expect(plain.parentCommentId, isNull);
      expect(plain.editedAt, isNull);
      expect(plain.isReply, isFalse);
      expect(plain.isEdited, isFalse);
      expect(plain.toInsertMap().containsKey('parent_comment_id'), isFalse);
    });

    test('fromMap reads parent_comment_id and edited_at', () {
      final Comment parsed = Comment.fromMap(<String, dynamic>{
        'id': 'c1',
        'post_id': 'p1',
        'user_id': 'u1',
        'body': 'reply',
        'created_at': '2026-11-26T10:00:00Z',
        'parent_comment_id': 'c0',
        'edited_at': '2026-11-26T10:05:00Z',
      });
      expect(parsed.parentCommentId, 'c0');
      expect(parsed.isReply, isTrue);
      expect(parsed.isEdited, isTrue);
      expect(parsed.toInsertMap()['parent_comment_id'], 'c0');
    });

    test('body validation stays 1..500 for comments, replies and edits', () {
      expect(Comment.validateBody('   '), isNotNull);
      expect(Comment.validateBody('x' * 501), isNotNull);
      expect(Comment.validateBody('x'), isNull);
      expect(Comment.validateBody('x' * 500), isNull);
      expect(
        () => Comment.draft(
          postId: 'p1',
          userId: 'u1',
          body: 'hi',
          parentCommentId: '  ',
        ),
        throwsArgumentError,
      );
    });
  });

  group('one-level threading', () {
    test('parents read newest-first and replies oldest-first', () async {
      final thread = await loaded(<Comment>[
        row('p1', body: 'Older parent', minute: 0),
        row('p2', body: 'Newer parent', minute: 5),
        row('r2', body: 'Second reply', minute: 7, parent: 'p1'),
        row('r1', body: 'First reply', minute: 6, parent: 'p1'),
      ]);

      expect(thread.parents.map((Comment c) => c.id), <String>['p2', 'p1']);
      expect(thread.repliesOf('p1').map((Comment c) => c.id), <String>[
        'r1',
        'r2',
      ]);
      // Exactly what the UI renders: parent then its replies.
      expect(thread.displayRows.map((Comment c) => c.id), <String>[
        'p2',
        'p1',
        'r1',
        'r2',
      ]);
      expect(thread.count, 4);
    });

    test(
      'a reply attaches to its parent and is written with the parent id',
      () async {
        final thread = await loaded(<Comment>[row('p1', minute: 0)]);
        final parents = <String>[];

        final bool ok = await thread.add(
          userId: 'u1',
          body: 'Answer',
          addRow: ({
            required String postId,
            required String userId,
            required String body,
          }) async => throw StateError('top-level writer must not run'),
          parentCommentId: 'p1',
          addReplyRow: replyWriter(parents),
        );

        expect(ok, isTrue);
        expect(parents, <String>['p1']);
        expect(thread.repliesOf('p1').single.body, 'Answer');
        expect(thread.repliesOf('p1').single.parentCommentId, 'p1');
        expect(thread.displayRows.map((Comment c) => c.body), <String>[
          'Body',
          'Answer',
        ]);
      },
    );

    test('reply-to-reply is rejected before any write', () async {
      final thread = await loaded(<Comment>[
        row('p1', minute: 0),
        row('r1', minute: 1, parent: 'p1'),
      ]);
      final parents = <String>[];

      final bool ok = await thread.add(
        userId: 'u1',
        body: 'Too deep',
        addRow: ({
          required String postId,
          required String userId,
          required String body,
        }) async => throw StateError('must not run'),
        parentCommentId: 'r1',
        addReplyRow: replyWriter(parents),
      );

      expect(ok, isFalse);
      expect(parents, isEmpty);
      expect(thread.comments.length, 2);
      expect(thread.mutationError, contains('one level'));
    });

    test('a reply to an unloaded comment is refused, not guessed', () async {
      final thread = await loaded(<Comment>[row('p1', minute: 0)]);
      final bool ok = await thread.add(
        userId: 'u1',
        body: 'Ghost',
        addRow: ({
          required String postId,
          required String userId,
          required String body,
        }) async => throw StateError('must not run'),
        parentCommentId: 'missing',
        addReplyRow: replyWriter(<String>[]),
      );
      expect(ok, isFalse);
      expect(thread.mutationError, isNotNull);
      expect(thread.comments.length, 1);
    });

    test('a realtime reply is attached once and deduped by id', () async {
      final thread = await loaded(<Comment>[row('p1', minute: 0)]);
      final Comment reply = row('r1', minute: 3, parent: 'p1');

      expect(thread.applyRealtimeInsert(reply), isTrue);
      expect(thread.applyRealtimeInsert(reply), isFalse);
      expect(thread.repliesOf('p1').length, 1);
      expect(thread.displayRows.length, 2);
    });

    test('a realtime reply whose parent is not loaded is ignored', () async {
      final thread = await loaded(<Comment>[row('p1', minute: 0)]);
      expect(
        thread.applyRealtimeInsert(row('r9', minute: 3, parent: 'absent')),
        isFalse,
      );
      expect(thread.count, 1);
    });

    test(
      'a loaded reply without its parent is neither counted nor shown',
      () async {
        final thread = await loaded(<Comment>[
          row('p1', minute: 0),
          row('r9', minute: 1, parent: 'missing'),
        ]);
        expect(thread.count, 1);
        expect(thread.displayRows.map((Comment c) => c.id), <String>['p1']);
      },
    );
  });

  group('editing own comment', () {
    test('edit replaces the body in place and keeps the row count', () async {
      final thread = await loaded(<Comment>[
        row('p1', userId: 'u1', body: 'Original', minute: 0),
        row('p2', body: 'Other', minute: 5),
      ]);
      final calls = <String>[];

      final bool ok = await thread.edit(
        commentId: 'p1',
        body: '  Corrected  ',
        actingUserId: 'u1',
        updateRow: ({required String commentId, required String body}) async {
          calls.add('$commentId:$body');
          return row(
            commentId,
            userId: 'u1',
            body: body,
            minute: 0,
            editedAt: DateTime(2026, 11, 26, 11),
          );
        },
      );

      expect(ok, isTrue);
      expect(calls.single, 'p1:Corrected');
      expect(thread.count, 2);
      expect(thread.byId('p1')!.body, 'Corrected');
      expect(thread.byId('p1')!.isEdited, isTrue);
      // Order is unchanged: the edit never re-sorts the thread.
      expect(thread.parents.map((Comment c) => c.id), <String>['p2', 'p1']);
    });

    test('a non-author edit is rejected without calling the writer', () async {
      final thread = await loaded(<Comment>[
        row('p1', userId: 'u1', body: 'Mine', minute: 0),
      ]);
      var calls = 0;

      final bool ok = await thread.edit(
        commentId: 'p1',
        body: 'Hijacked',
        actingUserId: 'u2',
        updateRow: ({required String commentId, required String body}) async {
          calls++;
          return row(commentId, userId: 'u1', body: body);
        },
      );

      expect(ok, isFalse);
      expect(calls, 0);
      expect(thread.byId('p1')!.body, 'Mine');
      expect(thread.mutationError, contains('own comment'));
    });

    test('edit validates 1..500 before writing', () async {
      final thread = await loaded(<Comment>[
        row('p1', userId: 'u1', minute: 0),
      ]);
      var calls = 0;
      Future<Comment> writer({
        required String commentId,
        required String body,
      }) async {
        calls++;
        return row(commentId, userId: 'u1', body: body);
      }

      expect(
        await thread.edit(
          commentId: 'p1',
          body: '   ',
          actingUserId: 'u1',
          updateRow: writer,
        ),
        isFalse,
      );
      expect(
        await thread.edit(
          commentId: 'p1',
          body: 'x' * 501,
          actingUserId: 'u1',
          updateRow: writer,
        ),
        isFalse,
      );
      expect(calls, 0);
      expect(thread.byId('p1')!.body, 'Body');
    });

    test('an optimistic edit rolls back when the write fails', () async {
      final thread = await loaded(<Comment>[
        row('p1', userId: 'u1', body: 'Original', minute: 0),
      ]);

      final bool ok = await thread.edit(
        commentId: 'p1',
        body: 'Not saved',
        actingUserId: 'u1',
        updateRow: ({required String commentId, required String body}) async =>
            throw StateError('server rejected'),
      );

      expect(ok, isFalse);
      expect(thread.byId('p1')!.body, 'Original');
      expect(thread.byId('p1')!.isEdited, isFalse);
      expect(thread.mutationError, isNotNull);
      expect(thread.savingIds, isEmpty);
    });
  });

  group('deleting own comment', () {
    test(
      'a non-author delete is rejected without calling the writer',
      () async {
        final thread = await loaded(<Comment>[
          row('p1', userId: 'u1', body: 'Mine', minute: 0),
        ]);
        var calls = 0;

        final bool ok = await thread.remove(
          'p1',
          (String id) async => calls++,
          actingUserId: 'u2',
        );

        expect(ok, isFalse);
        expect(calls, 0);
        expect(thread.byId('p1'), isNotNull);
        expect(thread.mutationError, contains('own comment'));
      },
    );

    test('deleting a parent drops its replies locally (DB cascade)', () async {
      final thread = await loaded(<Comment>[
        row('p1', userId: 'u1', minute: 0),
        row('r1', minute: 1, parent: 'p1'),
        row('r2', minute: 2, parent: 'p1'),
        row('p2', body: 'Keep', minute: 3),
      ]);
      expect(thread.count, 4);

      final bool ok = await thread.remove(
        'p1',
        (String id) async {},
        actingUserId: 'u1',
      );

      expect(ok, isTrue);
      expect(thread.count, 1);
      expect(thread.repliesOf('p1'), isEmpty);
      expect(thread.byId('p2'), isNotNull);
    });

    test('realtime delete of a parent also removes its replies', () async {
      final thread = await loaded(<Comment>[
        row('p1', minute: 0),
        row('r1', minute: 1, parent: 'p1'),
      ]);
      expect(thread.applyRealtimeDelete('p1'), isTrue);
      expect(thread.count, 0);
      // A duplicate delete event changes nothing.
      expect(thread.applyRealtimeDelete('p1'), isFalse);
    });
  });

  group('realtime updates', () {
    test('an update replaces the row in place with no duplicate', () async {
      final thread = await loaded(<Comment>[
        row('p1', body: 'Before', minute: 0),
        row('p2', body: 'Other', minute: 5),
      ]);

      expect(
        thread.applyRealtimeUpdate(
          row(
            'p1',
            body: 'After',
            minute: 0,
            editedAt: DateTime(2026, 11, 26, 11),
          ),
        ),
        isTrue,
      );

      expect(thread.count, 2);
      expect(thread.byId('p1')!.body, 'After');
      expect(thread.byId('p1')!.isEdited, isTrue);
      expect(thread.parents.map((Comment c) => c.id), <String>['p2', 'p1']);
      // An echo of the same update is idempotent.
      expect(
        thread.applyRealtimeUpdate(row('p1', body: 'After', minute: 0)),
        isTrue,
      );
      expect(thread.count, 2);
    });

    test('an update for another post is ignored', () async {
      final thread = await loaded(<Comment>[row('p1', minute: 0)]);
      expect(
        thread.applyRealtimeUpdate(row('p1', postId: 'p2', body: 'Nope')),
        isFalse,
      );
      expect(thread.byId('p1')!.body, 'Body');
    });
  });

  group('bounded loading', () {
    test(
      'the first page is capped and load-more appends without duplicates',
      () async {
        final pages = <CommentPage>[
          CommentPage(
            rows: <Comment>[row('p3', minute: 3), row('p2', minute: 2)],
            hasMore: true,
          ),
          CommentPage(
            // p2 is echoed by the transport and must not appear twice.
            rows: <Comment>[row('p1', minute: 1), row('p2', minute: 2)],
          ),
        ];
        var page = 0;
        final cursors = <String?>[];

        final thread = await loaded(
          const <Comment>[],
          pageSize: 2,
          pager:
              ({
                required String postId,
                required int limit,
                CommentPageCursor? before,
              }) async {
                cursors.add(before?.id);
                return pages[page++];
              },
        );

        expect(thread.parents.length, 2);
        expect(thread.visibleParents.length, 2);
        expect(thread.canLoadMore, isTrue);
        expect(cursors, <String?>[null]);

        await thread.loadMore();

        expect(thread.parents.map((Comment c) => c.id), <String>[
          'p3',
          'p2',
          'p1',
        ]);
        expect(thread.visibleParents.length, 3);
        expect(thread.canLoadMore, isFalse);
        expect(cursors, <String?>[null, 'p2']);
        expect(thread.loadingMore, isFalse);
      },
    );

    test(
      'a realtime root insert keeps every visible parent in the window',
      () async {
        final thread = await loaded(<Comment>[
          row('p4', minute: 4),
          row('p3', minute: 3),
          row('p2', minute: 2),
        ], pageSize: 2);
        expect(thread.visibleParents.map((Comment c) => c.id), <String>[
          'p4',
          'p3',
        ]);

        expect(thread.applyRealtimeInsert(row('p5', minute: 5)), isTrue);

        // The window grows by one: p3 is not pushed out by the live comment.
        expect(thread.visibleParents.map((Comment c) => c.id), <String>[
          'p5',
          'p4',
          'p3',
        ]);
        expect(thread.count, 4);
      },
    );

    test('a stale load response cannot overwrite a newer one', () async {
      final first = Completer<List<Comment>>();
      final second = Completer<List<Comment>>();
      var call = 0;
      final thread = CommentThread(
        postId: 'p1',
        fetchComments: ({required String postId}) {
          call++;
          return call == 1 ? first.future : second.future;
        },
      );

      final Future<void> stale = thread.load();
      final Future<void> fresh = thread.load();
      second.complete(<Comment>[row('new', body: 'Newest', minute: 5)]);
      await fresh;
      first.complete(<Comment>[row('old', body: 'Stale', minute: 0)]);
      await stale;

      expect(thread.status, CommentThreadStatus.loaded);
      expect(thread.comments.map((Comment c) => c.id), <String>['new']);
      expect(thread.byId('old'), isNull);
    });

    test('an insert that lands during a load is merged, not lost', () async {
      final pending = Completer<List<Comment>>();
      final thread = CommentThread(
        postId: 'p1',
        fetchComments: ({required String postId}) => pending.future,
      );
      final Future<void> loading = thread.load();
      expect(thread.status, CommentThreadStatus.loading);

      // Not merged yet (the count is never guessed mid-load) and not lost.
      expect(thread.applyRealtimeInsert(row('live', minute: 9)), isFalse);
      pending.complete(<Comment>[row('p1', minute: 0)]);
      await loading;

      expect(thread.count, 2);
      expect(thread.byId('live'), isNotNull);
    });
  });

  // ---------------------------------------------------------------------
  // Widget-level contract
  // ---------------------------------------------------------------------

  Future<void> pumpSection(
    WidgetTester tester, {
    List<Comment> rows = const <Comment>[],
    String postId = 'p1',
    String? currentUserId = 'u1',
    Stream<CommentRealtimeEvent>? realtime,
    AddCommentReplyRow? addReply,
    UpdateCommentRow? updateComment,
    CommentAuthorProfiles? authorProfiles,
    Future<void> Function(String commentId)? onReport,
    FetchCommentPage? fetchCommentPage,
    DeleteCommentRow? delete,
    int pageSize = kCommentParentPageSize,
    Future<List<Comment>> Function({required String postId})? fetch,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentSection(
            postId: postId,
            currentUserId: currentUserId,
            realtime: realtime,
            addReply: addReply,
            updateComment: updateComment,
            authorProfiles: authorProfiles,
            onReport: onReport,
            fetchCommentPage: fetchCommentPage,
            pageSize: pageSize,
            fetchComments:
                fetch ??
                ({required String postId}) async =>
                    rows.where((Comment c) => c.postId == postId).toList(),
            addComment:
                ({
                  required String postId,
                  required String userId,
                  required String body,
                }) async => Comment(
                  id: 'own',
                  postId: postId,
                  userId: userId,
                  body: body,
                  createdAt: DateTime(2026, 11, 26, 12),
                ),
            deleteComment: delete ?? (String id) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> expand(WidgetTester tester) async {
    await tester.tap(find.text('Comments'));
    await tester.pumpAndSettle();
  }

  group('section: threading', () {
    testWidgets('a reply renders under its parent with a safe name', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        rows: <Comment>[
          row('p1', body: 'Parent note', minute: 0),
          row('r1', userId: 'u3', body: 'Reply note', minute: 1, parent: 'p1'),
        ],
        authorProfiles: (String uid) => uid == 'u2'
            ? const PublicProfile(id: 'u2', displayName: 'Amina')
            : null,
      );
      await expand(tester);

      expect(find.text('Parent note'), findsOneWidget);
      expect(find.text('Reply note'), findsOneWidget);
      expect(find.text('Amina'), findsOneWidget);
      expect(find.text('Replying to Amina'), findsOneWidget);
      expect(find.text('Comments (2)'), findsOneWidget);
      // Never a raw id on screen.
      expect(find.text('u3'), findsNothing);
      expect(find.textContaining('u2'), findsNothing);
    });

    testWidgets('an unknown author falls back to Traveller', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        rows: <Comment>[row('p1', minute: 0)],
        authorProfiles: (String uid) => null,
      );
      await expand(tester);
      expect(find.text('Traveller'), findsOneWidget);
    });

    testWidgets('only a parent offers Reply (one level)', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        rows: <Comment>[
          row('p1', minute: 0),
          row('r1', minute: 1, parent: 'p1'),
        ],
        addReply: replyWriter(<String>[]),
      );
      await expand(tester);

      expect(find.byTooltip('Reply to comment'), findsOneWidget);
    });

    testWidgets('replying sends the parent id and clears the banner', (
      WidgetTester tester,
    ) async {
      final parents = <String>[];
      await pumpSection(
        tester,
        rows: <Comment>[row('p1', body: 'Original', minute: 0)],
        addReply: replyWriter(parents),
      );
      await expand(tester);

      await tester.tap(find.byTooltip('Reply to comment'));
      await tester.pumpAndSettle();
      expect(find.text('Replying to Traveller'), findsOneWidget);
      expect(find.byTooltip('Cancel reply'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey<String>('comment-composer')),
        'My answer',
      );
      await tester.tap(find.byTooltip('Post comment'));
      await tester.pumpAndSettle();

      expect(parents, <String>['p1']);
      expect(find.text('My answer'), findsOneWidget);
      expect(find.byTooltip('Cancel reply'), findsNothing);
    });
  });

  group('section: edit', () {
    testWidgets('editing your own row is inline and marks it Edited', (
      WidgetTester tester,
    ) async {
      final bodies = <String>[];
      await pumpSection(
        tester,
        rows: <Comment>[row('p1', userId: 'u1', body: 'Original', minute: 0)],
        updateComment:
            ({required String commentId, required String body}) async {
              bodies.add(body);
              return row(
                commentId,
                userId: 'u1',
                body: body,
                minute: 0,
                editedAt: DateTime(2026, 11, 26, 11),
              );
            },
      );
      await expand(tester);

      await tester.tap(find.byTooltip('Edit comment'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('comment-editor')),
        'Corrected',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(bodies, <String>['Corrected']);
      expect(find.text('Corrected'), findsOneWidget);
      expect(find.text('Original'), findsNothing);
      expect(find.text('Edited'), findsOneWidget);
      expect(find.text('Comments (1)'), findsOneWidget);
    });

    testWidgets('an empty edit is refused inline, never sent', (
      WidgetTester tester,
    ) async {
      var calls = 0;
      await pumpSection(
        tester,
        rows: <Comment>[row('p1', userId: 'u1', body: 'Original', minute: 0)],
        updateComment:
            ({required String commentId, required String body}) async {
              calls++;
              return row(commentId, userId: 'u1', body: body);
            },
      );
      await expand(tester);

      await tester.tap(find.byTooltip('Edit comment'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('comment-editor')),
        '   ',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(calls, 0);
      expect(
        find.text('Write something first (min 1 character).'),
        findsOneWidget,
      );
      // The row still holds the saved body; cancelling restores it on screen.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Original'), findsOneWidget);
    });

    testWidgets('other people’s rows offer no Edit, Delete or Report', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        rows: <Comment>[row('p1', userId: 'u2', minute: 0)],
        updateComment: ({
          required String commentId,
          required String body,
        }) async => row(commentId, userId: 'u2', body: body),
      );
      await expand(tester);

      expect(find.byTooltip('Edit comment'), findsNothing);
      expect(find.byTooltip('Delete comment'), findsNothing);
      // No onReport wired here: the affordance stays absent.
      expect(find.byTooltip('Report comment'), findsNothing);
    });
  });

  group('section: delete and report', () {
    testWidgets('the confirmation counts replies and removes them too', (
      WidgetTester tester,
    ) async {
      final deleted = <String>[];
      await pumpSection(
        tester,
        rows: <Comment>[
          row('p1', userId: 'u1', body: 'Parent', minute: 0),
          row('r1', body: 'First reply', minute: 1, parent: 'p1'),
          row('r2', body: 'Second reply', minute: 2, parent: 'p1'),
        ],
        delete: (String id) async => deleted.add(id),
      );
      await expand(tester);

      await tester.tap(find.byTooltip('Delete comment'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This also removes 2 replies with it. This cannot be undone.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(deleted, <String>['p1']);
      expect(find.text('Parent'), findsNothing);
      expect(find.text('First reply'), findsNothing);
      expect(find.text('Second reply'), findsNothing);
      expect(find.text('No comments yet'), findsOneWidget);
    });

    testWidgets('a parent with no replies gets the plain confirmation', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        rows: <Comment>[row('p1', userId: 'u1', minute: 0)],
        delete: (String id) async {},
      );
      await expand(tester);
      await tester.tap(find.byTooltip('Delete comment'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This removes your comment for everyone. This cannot be undone.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('report calls the injected callback with the id only', (
      WidgetTester tester,
    ) async {
      final reported = <String>[];
      await pumpSection(
        tester,
        rows: <Comment>[row('c9', userId: 'u2', minute: 0)],
        onReport: (String commentId) async => reported.add(commentId),
      );
      await expand(tester);

      await tester.tap(find.byTooltip('Report comment'));
      await tester.pumpAndSettle();

      expect(reported, <String>['c9']);
      expect(find.text('Comments (1)'), findsOneWidget);
    });

    testWidgets('a failing report shows one human sentence', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        rows: <Comment>[row('c9', userId: 'u2', minute: 0)],
        onReport: (String commentId) async => throw StateError('insert failed'),
      );
      await expand(tester);
      await tester.tap(find.byTooltip('Report comment'));
      await tester.pumpAndSettle();

      expect(
        find.text("Couldn't send that report — please try again."),
        findsOneWidget,
      );
      expect(find.textContaining('StateError'), findsNothing);
    });
  });

  group('section: realtime beyond B08', () {
    late StreamController<CommentRealtimeEvent> events;

    setUp(() {
      events = StreamController<CommentRealtimeEvent>.broadcast();
    });

    tearDown(() async {
      await events.close();
    });

    testWidgets('insert, update, duplicate, delete and reply need no reload', (
      WidgetTester tester,
    ) async {
      var fetches = 0;
      await pumpSection(
        tester,
        realtime: events.stream,
        fetch: ({required String postId}) async {
          fetches++;
          return <Comment>[row('p1', body: 'First', minute: 0)];
        },
      );
      await expand(tester);
      expect(find.text('Comments (1)'), findsOneWidget);

      // Reply insert from another client.
      final Comment reply = row(
        'r1',
        userId: 'u3',
        body: 'Live reply',
        minute: 2,
        parent: 'p1',
      );
      events.add(
        CommentRealtimeEvent(
          eventId: 'e1',
          kind: CommentEventKind.insert,
          comment: reply,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Live reply'), findsOneWidget);
      expect(find.text('Replying to Traveller'), findsOneWidget);
      expect(find.text('Comments (2)'), findsOneWidget);

      // The transport echoes the same insert: no duplicate row.
      events.add(
        CommentRealtimeEvent(
          eventId: 'e2',
          kind: CommentEventKind.insert,
          comment: reply,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Live reply'), findsOneWidget);
      expect(find.text('Comments (2)'), findsOneWidget);

      // Update replaces the row in place and marks it Edited.
      events.add(
        CommentRealtimeEvent(
          eventId: 'e3',
          kind: CommentEventKind.update,
          comment: row(
            'r1',
            userId: 'u3',
            body: 'Corrected reply',
            minute: 2,
            parent: 'p1',
            editedAt: DateTime(2026, 11, 26, 11),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Corrected reply'), findsOneWidget);
      expect(find.text('Live reply'), findsNothing);
      expect(find.text('Edited'), findsOneWidget);
      expect(find.text('Comments (2)'), findsOneWidget);

      // Delete removes it again.
      events.add(
        const CommentRealtimeEvent(
          eventId: 'e4',
          kind: CommentEventKind.delete,
          commentId: 'r1',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Corrected reply'), findsNothing);
      expect(find.text('Comments (1)'), findsOneWidget);
      expect(fetches, 1, reason: 'realtime must never trigger a re-read');
    });

    testWidgets('a deleted parent takes its replies with it', (
      WidgetTester tester,
    ) async {
      await pumpSection(
        tester,
        realtime: events.stream,
        rows: <Comment>[
          row('p1', body: 'Parent', minute: 0),
          row('r1', body: 'Reply', minute: 1, parent: 'p1'),
        ],
      );
      await expand(tester);
      expect(find.text('Comments (2)'), findsOneWidget);

      events.add(
        const CommentRealtimeEvent(
          eventId: 'e5',
          kind: CommentEventKind.delete,
          commentId: 'p1',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Parent'), findsNothing);
      expect(find.text('Reply'), findsNothing);
      expect(find.text('No comments yet'), findsOneWidget);
    });
  });

  group('section: stale responses and pagination', () {
    testWidgets('switching posts discards the previous post’s response', (
      WidgetTester tester,
    ) async {
      final pending = Completer<List<Comment>>();
      Future<List<Comment>> fetch({required String postId}) => postId == 'p1'
          ? pending.future
          : Future<List<Comment>>.value(const <Comment>[]);

      await pumpSection(tester, postId: 'p1', fetch: fetch);
      // `pump` (not pumpAndSettle): the skeleton shimmer repeats on purpose
      // while the read is in flight, so the tree never "settles".
      await tester.tap(find.text('Comments'));
      await tester.pump();
      expect(find.text('Comments'), findsOneWidget); // still loading
      expect(find.textContaining('('), findsNothing);

      // Same screen, other post: a fresh thread replaces the old one.
      await pumpSection(tester, postId: 'p2', fetch: fetch);
      await tester.pump();
      expect(find.text('No comments yet'), findsOneWidget);

      // The abandoned read for p1 lands late: it must not appear here.
      pending.complete(<Comment>[row('p1', body: 'Stale p1 row', minute: 0)]);
      await tester.pumpAndSettle();

      expect(find.text('Stale p1 row'), findsNothing);
      expect(find.text('No comments yet'), findsOneWidget);
      expect(find.text('Comment'), findsOneWidget);
    });

    testWidgets('Load more reveals the next page and stops at the end', (
      WidgetTester tester,
    ) async {
      var page = 0;
      await pumpSection(
        tester,
        pageSize: 2,
        fetch: ({required String postId}) async =>
            throw StateError('the pager must be used'),
        fetchCommentPage:
            ({
              required String postId,
              required int limit,
              CommentPageCursor? before,
            }) async {
              page++;
              if (page == 1) {
                return CommentPage(
                  rows: <Comment>[
                    row('p3', body: 'Parent three', minute: 3),
                    row('p2', body: 'Parent two', minute: 2),
                  ],
                  hasMore: true,
                );
              }
              return CommentPage(
                rows: <Comment>[row('p1', body: 'Parent one', minute: 1)],
              );
            },
      );
      await expand(tester);

      expect(find.text('Parent three'), findsOneWidget);
      expect(find.text('Parent two'), findsOneWidget);
      expect(find.text('Parent one'), findsNothing);
      expect(find.text('Load more comments'), findsOneWidget);

      await tester.tap(find.text('Load more comments'));
      await tester.pumpAndSettle();

      expect(find.text('Parent one'), findsOneWidget);
      expect(find.text('Comments (3)'), findsOneWidget);
      expect(find.text('Load more comments'), findsNothing);
    });
  });
  group('author cards', () {
    testWidgets('a hydrated card names the author without a resolver', (
      WidgetTester tester,
    ) async {
      final Comment withAuthor = row(
        'p1',
        minute: 0,
      ).withAuthor(const PublicProfile(id: 'u2', displayName: 'Amina'));
      await pumpSection(
        tester,
        rows: <Comment>[withAuthor],
        authorProfiles: (String uid) => null,
      );
      await expand(tester);

      expect(find.text('Amina'), findsOneWidget);
      expect(find.text('Traveller'), findsNothing);
    });

    testWidgets('a realtime UPDATE keeps the already-resolved card', (
      WidgetTester tester,
    ) async {
      final StreamController<CommentRealtimeEvent> events =
          StreamController<CommentRealtimeEvent>.broadcast();
      addTearDown(events.close);
      await pumpSection(
        tester,
        rows: <Comment>[
          row(
            'p1',
            minute: 0,
            body: 'Before',
          ).withAuthor(const PublicProfile(id: 'u2', displayName: 'Amina')),
        ],
        realtime: events.stream,
      );
      await expand(tester);

      events.add(
        CommentRealtimeEvent(
          eventId: 'edit-1',
          kind: CommentEventKind.update,
          comment: row('p1', minute: 0, body: 'After edit'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('After edit'), findsOneWidget);
      expect(find.text('Amina'), findsOneWidget);
      expect(find.text('Traveller'), findsNothing);
    });
  });
}
