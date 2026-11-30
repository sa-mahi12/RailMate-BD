/// P43 — block/unblock on a profile, the block list, and the direction of a
/// block in both directions.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';
import 'package:railmate_bd/features/moderation/safety/blocked_users_screen.dart';
import 'package:railmate_bd/features/moderation/safety/profile_safety_bar.dart';
import 'package:railmate_bd/features/moderation/visibility.dart';

import 'moderation_test_helpers.dart';

const String _me = 'me-1111-4111-8111-111111111111';
const String _them = 'them-2222-4222-8222-222222222222';

void main() {
  testWidgets('a signed-out reader and your own profile get no control', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();

    await pumpLoaded(
      tester,
      testApp(
        Column(
          children: <Widget>[
            ProfileSafetyBar(
              service: fake,
              targetUserId: _them,
              currentUserId: null,
            ),
            ProfileSafetyBar(
              service: fake,
              targetUserId: _me,
              currentUserId: _me,
            ),
          ],
        ),
      ),
    );

    expect(find.text('Block'), findsNothing);
    expect(fake.calls, isEmpty);
  });

  testWidgets('Block confirms, calls the service and flips to Unblock', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();

    await pumpLoaded(
      tester,
      testApp(
        ProfileSafetyBar(
          service: fake,
          targetUserId: _them,
          currentUserId: _me,
          targetLabel: 'Amina',
        ),
      ),
    );

    expect(find.text('Block'), findsOneWidget);
    await tester.tap(find.text('Block'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Block this traveller?'), findsOneWidget);
    expect(find.textContaining('You are blocking Amina.'), findsOneWidget);
    await tester.tap(find.text('Block this traveller'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(fake.calls, contains('blockUser'));
    expect(fake.blocks.single.userId, _them);
    expect(find.text('Unblock'), findsOneWidget);
    expect(find.text('Block'), findsNothing);
  });

  testWidgets('cancelling the confirmation never writes a block', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();

    await pumpLoaded(
      tester,
      testApp(
        ProfileSafetyBar(
          service: fake,
          targetUserId: _them,
          currentUserId: _me,
        ),
      ),
    );

    await tester.tap(find.text('Block'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(fake.calls, isNot(contains('blockUser')));
    expect(find.text('Block'), findsOneWidget);
  });

  testWidgets('Unblock calls the service and restores the Block control', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      blocks: <BlockedUser>[
        BlockedUser(userId: _them, blockedAt: DateTime.utc(2026, 11, 24)),
      ],
    );

    await pumpLoaded(
      tester,
      testApp(
        ProfileSafetyBar(
          service: fake,
          targetUserId: _them,
          currentUserId: _me,
        ),
      ),
    );

    expect(find.text('Unblock'), findsOneWidget);
    await tester.tap(find.text('Unblock'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.widgetWithText(FilledButton, 'Unblock'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(fake.calls, contains('unblockUser'));
    expect(fake.blocks, isEmpty);
    expect(find.text('Block'), findsOneWidget);
  });

  testWidgets(
    'a service failure is reported inline and the state is unchanged',
    (WidgetTester tester) async {
      final InMemoryModerationService fake = InMemoryModerationService();
      fake.failures['blockUser'] = const ModerationException(
        'INVALID_BLOCK_TARGET',
      );

      await pumpLoaded(
        tester,
        testApp(
          ProfileSafetyBar(
            service: fake,
            targetUserId: _them,
            currentUserId: _me,
          ),
        ),
      );

      await tester.tap(find.text('Block'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Block this traveller'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('You cannot block that account.'), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);
    },
  );

  testWidgets('the block list unblocks one account and keeps the rest', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      blocks: <BlockedUser>[
        BlockedUser(
          userId: _them,
          blockedAt: DateTime.utc(2026, 11, 24),
          displayName: 'Amina',
        ),
        BlockedUser(
          userId: 'third-3333-4333-8333-333333333333',
          blockedAt: DateTime.utc(2026, 11, 23),
          username: 'third_user',
        ),
      ],
    );

    await pumpLoaded(tester, testApp(BlockedUsersScreen(service: fake)));

    expect(find.text('Amina'), findsOneWidget);
    expect(find.text('@third_user'), findsOneWidget);
    expect(find.text('Unblock'), findsNWidgets(2));

    await tester.tap(find.text('Unblock').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.widgetWithText(FilledButton, 'Unblock'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(fake.blocks, hasLength(1));
    expect(find.text('Amina'), findsNothing);
    expect(find.text('@third_user'), findsOneWidget);
  });

  testWidgets('an empty block list explains what blocking does', (
    WidgetTester tester,
  ) async {
    await pumpLoaded(
      tester,
      testApp(BlockedUsersScreen(service: InMemoryModerationService())),
    );

    expect(find.text('No blocked accounts'), findsOneWidget);
    expect(
      find.textContaining('stops them commenting on your posts'),
      findsOneWidget,
    );
  });

  group('block direction', () {
    test('my block hides me from them, not them from me', () {
      const BlockRelations relations = BlockRelations(
        selfId: 'a',
        blockedByMe: <String>{'b'},
      );

      expect(relations.isBlocked(blockerId: 'a', blockedId: 'b'), isTrue);
      expect(relations.isBlocked(blockerId: 'b', blockedId: 'a'), isFalse);

      // I still see their content; their view of mine is what the server
      // withholds (never disclosed to me as a set).
      expect(relations.canSeeContentOf('b'), isTrue);
      expect(relations.canCommentOn('b'), isTrue);
    });

    test('their block hides their content from me and stops my comments', () {
      const BlockRelations relations = BlockRelations(
        selfId: 'a',
        blockedMe: <String>{'b'},
      );

      expect(relations.isBlocked(blockerId: 'b', blockedId: 'a'), isTrue);
      expect(relations.isBlocked(blockerId: 'a', blockedId: 'b'), isFalse);
      expect(relations.canSeeContentOf('b'), isFalse);
      expect(relations.canCommentOn('b'), isFalse);
    });

    test('withBlock / withoutBlock keep the two directions separate', () {
      const BlockRelations start = BlockRelations(
        selfId: 'a',
        blockedMe: <String>{'c'},
      );
      final BlockRelations blocked = start.withBlock('b');
      expect(blocked.blockedByMe, <String>{'b'});
      expect(blocked.blockedMe, <String>{'c'});
      expect(blocked.withoutBlock('b').blockedByMe, isEmpty);
      expect(blocked.withoutBlock('b').blockedMe, <String>{'c'});
    });

    test('nobody is blocked from themselves', () {
      const BlockRelations relations = BlockRelations(selfId: 'a');
      expect(relations.isBlocked(blockerId: 'a', blockedId: 'a'), isFalse);
    });
  });
}
