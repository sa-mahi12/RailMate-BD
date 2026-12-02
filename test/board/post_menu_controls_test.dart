import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/post/hidden_posts_screen.dart';
import 'package:railmate_bd/features/board/post/post.dart';
import 'package:railmate_bd/features/board/post/post_card.dart';
import 'package:railmate_bd/features/board/post/post_feed_state.dart';
import 'package:railmate_bd/features/board/profile/public_profile.dart';

/// P43 interaction controls: one card menu whose items depend on who is
/// looking, the per-reader hide list, and the feed's local row removal.
/// Fakes only — no backend is touched.
void main() {
  Post post({String id = 'p1', String userId = 'author-1'}) => Post(
    id: id,
    userId: userId,
    body: 'Platform change at Kamalapur',
    createdAt: DateTime(2026, 12, 1, 9),
    author: PublicProfile(id: userId, username: 'rafi', displayName: 'Rafi'),
  );

  Future<void> pumpCard(
    WidgetTester tester, {
    required Post row,
    String? currentUserId,
    VoidCallback? onEdit,
    VoidCallback? onDelete,
    VoidCallback? onHide,
    VoidCallback? onReport,
    VoidCallback? onBlock,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BoardPostCard(
            post: row,
            currentUserId: currentUserId,
            onEditPost: onEdit,
            onDeletePost: onDelete,
            onHidePost: onHide,
            onReportPost: onReport,
            onBlockAuthor: onBlock,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Post actions'));
    await tester.pumpAndSettle();
  }

  group('card menu', () {
    testWidgets('the author sees edit and delete only', (
      WidgetTester tester,
    ) async {
      await pumpCard(
        tester,
        row: post(),
        currentUserId: 'author-1',
        onEdit: () {},
        onDelete: () {},
        onHide: () {},
        onReport: () {},
        onBlock: () {},
      );
      await openMenu(tester);

      expect(find.text('Edit post'), findsOneWidget);
      expect(find.text('Delete post'), findsOneWidget);
      expect(find.text('Hide post'), findsNothing);
      expect(find.text('Report post'), findsNothing);
      expect(find.text('Block author'), findsNothing);
    });

    testWidgets('every other reader sees hide, report and block', (
      WidgetTester tester,
    ) async {
      await pumpCard(
        tester,
        row: post(),
        currentUserId: 'reader-2',
        onEdit: () {},
        onDelete: () {},
        onHide: () {},
        onReport: () {},
        onBlock: () {},
      );
      await openMenu(tester);

      expect(find.text('Hide post'), findsOneWidget);
      expect(find.text('Report post'), findsOneWidget);
      expect(find.text('Block author'), findsOneWidget);
      expect(find.text('Edit post'), findsNothing);
      expect(find.text('Delete post'), findsNothing);
    });

    testWidgets('a signed-out reader gets the reader actions', (
      WidgetTester tester,
    ) async {
      await pumpCard(
        tester,
        row: post(),
        onEdit: () {},
        onDelete: () {},
        onHide: () {},
      );
      await openMenu(tester);

      expect(find.text('Hide post'), findsOneWidget);
      expect(find.text('Edit post'), findsNothing);
      expect(find.text('Delete post'), findsNothing);
    });

    testWidgets('an unwired card shows no menu at all', (
      WidgetTester tester,
    ) async {
      await pumpCard(tester, row: post(), currentUserId: 'author-1');
      expect(find.byTooltip('Post actions'), findsNothing);
    });

    testWidgets('controls survive a missing author card', (
      WidgetTester tester,
    ) async {
      final Post noAuthor = Post(
        id: 'p9',
        userId: 'author-9',
        body: 'No public profile loaded',
        createdAt: DateTime(2026, 12, 1, 9),
      );
      await pumpCard(
        tester,
        row: noAuthor,
        currentUserId: 'reader-2',
        onReport: () {},
      );
      expect(find.byTooltip('Post actions'), findsOneWidget);
    });

    testWidgets('hide fires the reader callback', (WidgetTester tester) async {
      bool hidden = false;
      await pumpCard(
        tester,
        row: post(),
        currentUserId: 'reader-2',
        onHide: () => hidden = true,
      );
      await openMenu(tester);
      await tester.tap(find.text('Hide post'));
      await tester.pumpAndSettle();
      expect(hidden, isTrue);
    });
  });

  group('hidden posts screen', () {
    testWidgets('lists hidden rows and unhides one', (
      WidgetTester tester,
    ) async {
      final List<String> unhidden = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: HiddenPostsScreen(
            fetch: () async => <HiddenPost>[
              HiddenPost(
                id: 'p1',
                body: 'Hidden tip',
                author: 'Rafi',
                hiddenAt: DateTime(2026, 12, 2, 8),
              ),
              HiddenPost(
                id: 'p2',
                body: 'Other hidden tip',
                author: 'Nadia',
                hiddenAt: DateTime(2026, 12, 1, 8),
              ),
            ],
            unhide: (String id) async => unhidden.add(id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Hidden tip'), findsOneWidget);
      expect(find.text('Other hidden tip'), findsOneWidget);

      await tester.tap(find.text('Unhide').first);
      await tester.pumpAndSettle();

      expect(unhidden, <String>['p1']);
      expect(find.text('Hidden tip'), findsNothing);
      expect(find.text('Other hidden tip'), findsOneWidget);
    });

    testWidgets('empty state explains the private, reversible rule', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: HiddenPostsScreen(
            fetch: () async => const <HiddenPost>[],
            unhide: (String id) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No hidden posts'), findsOneWidget);
      expect(find.textContaining('author is'), findsOneWidget);
    });

    testWidgets('a load failure offers Retry', (WidgetTester tester) async {
      int calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: HiddenPostsScreen(
            fetch: () async {
              calls++;
              if (calls == 1) throw StateError('offline');
              return const <HiddenPost>[];
            },
            unhide: (String id) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load hidden posts"), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('No hidden posts'), findsOneWidget);
    });
  });

  group('feed row removal', () {
    test('removePost drops one row and keeps the rest', () async {
      final PostFeedState feed = PostFeedState(
        fetchPosts: ({int limit = 20}) async => <Post>[
          post(id: 'p1'),
          post(id: 'p2'),
        ],
      );
      await feed.load();
      expect(feed.posts.length, 2);

      feed.removePost('p1');
      expect(feed.posts.map((Post row) => row.id), <String>['p2']);

      // An unknown id is a no-op, not an error.
      feed.removePost('missing');
      expect(feed.posts.length, 1);
    });
  });
}
