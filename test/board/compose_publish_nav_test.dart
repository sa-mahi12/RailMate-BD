import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/media/post_attachment.dart';
import 'package:railmate_bd/features/board/post/compose_screen.dart';
import 'package:railmate_bd/features/board/post/post.dart';
import 'package:railmate_bd/features/board/post/post_compose_state.dart';

/// Regression: publishing used to pop one of two stacked editor routes, so the
/// user landed back in the still-filled "New post" host instead of the feed.
/// The composer is now a single route that resets itself and pops exactly once
/// with `true`, which is what tells the feed to refresh and confirm.
void main() {
  Post publishedPost({String body = 'Hello board'}) => Post(
    id: 'p1',
    userId: 'u1',
    body: body,
    createdAt: DateTime(2026, 12, 7, 9),
    attachments: const <PostAttachment>[],
  );

  Future<Post> unusedUpdate({
    required String postId,
    required String body,
  }) async => publishedPost(body: body);

  testWidgets('a successful post pops once to the feed and clears the draft', (
    WidgetTester tester,
  ) async {
    final PostComposeState compose = PostComposeState();
    final TextEditingController draft = TextEditingController();
    bool? result;
    int popCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (BuildContext routeContext) =>
                          BoardComposeScreen(
                            compose: compose,
                            userId: 'u1',
                            bodyController: draft,
                            newUuid: () => 'uuid',
                            createPost: ({
                              required String userId,
                              required String body,
                            }) async => publishedPost(body: body),
                            uploadBytes: (
                              String path,
                              List<int> bytes,
                            ) async {},
                            deletePost: (_) async {},
                            pickAttachment: (_) async => null,
                            onDone: () {
                              // Same contract as BoardComposeHost._onPosted.
                              compose.resetForNewPost();
                              draft.clear();
                              popCount++;
                              Navigator.of(routeContext).pop(true);
                            },
                          ),
                    ),
                  );
                },
                child: const Text('open composer'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open composer'));
    await tester.pumpAndSettle();
    expect(find.text('New post'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'Hello board');
    await tester.pump();

    await tester.tap(find.text('Post'));
    await tester.pumpAndSettle();

    // Back on the feed, exactly one pop, and the result says "published".
    expect(find.text('open composer'), findsOneWidget);
    expect(find.text('New post'), findsNothing);
    expect(popCount, 1);
    expect(result, isTrue);

    // The draft is gone, so reopening starts on a blank composer.
    expect(draft.text, isEmpty);
    expect(compose.body.trim(), isEmpty);
    expect(compose.createdPost, isNull);

    await tester.tap(find.text('open composer'));
    await tester.pumpAndSettle();
    expect(find.text('New post'), findsOneWidget);
    expect(find.text('Hello board'), findsNothing);
    expect(
      find.text('Write something or add a photo to post.'),
      findsOneWidget,
    );
  });

  testWidgets('back with an unsaved draft asks before discarding', (
    WidgetTester tester,
  ) async {
    final PostComposeState compose = PostComposeState();
    final TextEditingController draft = TextEditingController();
    bool? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => BoardComposeScreen(
                        compose: compose,
                        userId: 'u1',
                        bodyController: draft,
                        newUuid: () => 'uuid',
                        createPost: ({
                          required String userId,
                          required String body,
                        }) async => publishedPost(body: body),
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
                        insertPositionedAttachment: ({
                          required PostAttachment row,
                          required int position,
                        }) async => row,
                        reorderAttachments: ({
                          required String postId,
                          required List<String> attachmentIds,
                        }) async {},
                      ),
                    ),
                  );
                },
                child: const Text('open composer'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open composer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'unsaved tip');
    await tester.pump();

    // A system back press goes through the PopScope guard.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard this post?'), findsOneWidget);

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('New post'), findsOneWidget);
    expect(draft.text, 'unsaved tip');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();

    expect(find.text('open composer'), findsOneWidget);
    expect(result, isNull);
  });
}
