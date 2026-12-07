import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/post_attachment.dart';
import 'package:railmate_bd/features/board/post/my_posts_screen.dart';
import 'package:railmate_bd/features/board/post/my_posts_state.dart';
import 'package:railmate_bd/features/board/post/post.dart';
import 'package:railmate_bd/features/board/post/post_delete.dart';

/// P43 "My posts": own-post listing, loading/empty/error states, the edited
/// marker, edit/open actions, copy-link format and delete. Fakes only.
void main() {
  Post post({
    String id = 'p1',
    String userId = 'u1',
    String body = 'Trip tip',
    DateTime? editedAt,
    List<PostAttachment> attachments = const <PostAttachment>[],
  }) => Post(
    id: id,
    userId: userId,
    body: body,
    createdAt: DateTime(2026, 11, 20, 9),
    editedAt: editedAt,
    attachments: attachments,
  );

  Future<void> pumpMyPosts(
    WidgetTester tester, {
    required Future<List<Post>> Function({int limit}) fetch,
    Future<void> Function(Post post)? onEdit,
    void Function(Post post)? onOpen,
    Future<bool> Function(String text)? copyText,
    DeleteMyPost? delete,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MyPostsScreen(
          fetchMyPosts: fetch,
          deletePost:
              delete ??
              (Post post) async => const PostDeleteOutcome(deleted: true),
          currentUserId: 'u1',
          onEditPost: onEdit,
          onOpenPost: onOpen,
          copyText: copyText,
        ),
      ),
    );
  }

  group('list states', () {
    testWidgets('shows a spinner while the loader is pending', (
      WidgetTester tester,
    ) async {
      final Completer<List<Post>> pending = Completer<List<Post>>();
      await pumpMyPosts(tester, fetch: ({int limit = 50}) => pending.future);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      pending.complete(<Post>[post()]);
      await tester.pumpAndSettle();
      expect(find.text('Trip tip'), findsOneWidget);
    });

    testWidgets('lists only own posts and offers the author actions', (
      WidgetTester tester,
    ) async {
      Post? edited;
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => <Post>[
          post(),
          post(id: 'p2', userId: 'u2', body: 'Not mine'),
        ],
        onEdit: (Post row) async => edited = row,
        onOpen: (Post row) {},
      );
      await tester.pumpAndSettle();
      expect(find.text('Trip tip'), findsOneWidget);
      expect(find.text('Not mine'), findsNothing);
      expect(find.byTooltip('Edit post'), findsOneWidget);
      expect(find.byTooltip('Delete post'), findsOneWidget);
      expect(find.text('Open'), findsOneWidget);

      await tester.tap(find.byTooltip('Edit post'));
      await tester.pumpAndSettle();
      expect(edited?.id, 'p1');
    });

    testWidgets('an edited post shows the Edited marker', (
      WidgetTester tester,
    ) async {
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => <Post>[
          post(editedAt: DateTime(2026, 11, 25, 12)),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.text('Edited'), findsOneWidget);
    });

    testWidgets('an unedited post shows no marker', (
      WidgetTester tester,
    ) async {
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => <Post>[post()],
      );
      await tester.pumpAndSettle();
      expect(find.text('Edited'), findsNothing);
    });

    testWidgets('zero own posts is an honest empty state', (
      WidgetTester tester,
    ) async {
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => const <Post>[],
      );
      await tester.pumpAndSettle();
      expect(find.text('No posts yet'), findsOneWidget);
      expect(
        find.text('Posts you publish on the Journey Board appear here.'),
        findsOneWidget,
      );
    });

    testWidgets('a load failure offers Retry and recovers', (
      WidgetTester tester,
    ) async {
      var calls = 0;
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async {
          calls++;
          if (calls == 1) throw Exception('offline');
          return <Post>[post()];
        },
      );
      await tester.pumpAndSettle();
      expect(find.text('Could not load your posts'), findsOneWidget);
      expect(find.textContaining('offline'), findsNothing);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Trip tip'), findsOneWidget);
    });
  });

  group('actions', () {
    testWidgets('copy link uses the canonical permalink', (
      WidgetTester tester,
    ) async {
      String? copied;
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => <Post>[post()],
        copyText: (String text) async {
          copied = text;
          return true;
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Copy link'));
      await tester.pumpAndSettle();
      expect(copied, 'https://sa-mahi12.github.io/RailMate-BD/post.html?id=p1');
      expect(find.text('Link copied'), findsOneWidget);
    });

    testWidgets('a refused clipboard write says so', (
      WidgetTester tester,
    ) async {
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => <Post>[post()],
        copyText: (String text) async => false,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Copy link'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't copy the link."), findsOneWidget);
    });

    testWidgets('deleting removes the row from the list', (
      WidgetTester tester,
    ) async {
      var deletes = 0;
      await pumpMyPosts(
        tester,
        fetch: ({int limit = 50}) async => <Post>[post()],
        delete: (Post row) async {
          deletes++;
          return const PostDeleteOutcome(deleted: true);
        },
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete post'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(deletes, 1);
      expect(find.text('Trip tip'), findsNothing);
      expect(find.text('No posts yet'), findsOneWidget);
    });
  });
}
