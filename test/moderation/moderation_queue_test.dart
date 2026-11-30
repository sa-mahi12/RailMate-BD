/// P43 — queue grouping, filters and keyset pagination.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';
import 'package:railmate_bd/features/moderation/moderation_queue_screen.dart';

import 'moderation_test_helpers.dart';

InMemoryModerationService _queueFake() {
  final InMemoryModerationService fake = InMemoryModerationService(
    identity: adminIdentity,
    cases: <ModerationCase>[
      sampleCase(
        id: 'a1111111-1111-4111-8111-111111111111',
        targetId: 'post-1',
        lastReportAt: DateTime.utc(2026, 11, 25, 10),
      ),
      sampleCase(
        id: 'b2222222-2222-4222-8222-222222222222',
        targetId: 'post-2',
        reportCount: 3,
        reasons: <ModerationReasonCode>[
          ModerationReasonCode.spam,
          ModerationReasonCode.harassment,
        ],
        lastReportAt: DateTime.utc(2026, 11, 25, 9),
      ),
      sampleCase(
        id: 'c3333333-3333-4333-8333-333333333333',
        targetType: ModerationTargetType.comment,
        targetId: 'comment-1',
        lastReportAt: DateTime.utc(2026, 11, 25, 8),
      ),
      sampleCase(
        id: 'd4444444-4444-4444-8444-444444444444',
        targetType: ModerationTargetType.profile,
        targetId: 'user-1',
        lastReportAt: DateTime.utc(2026, 11, 25, 7),
      ),
    ],
  );
  return fake;
}

void main() {
  testWidgets('the first page groups rows by target type', (
    WidgetTester tester,
  ) async {
    useTallScreen(tester);
    final InMemoryModerationService fake = _queueFake();
    await pumpLoaded(
      tester,
      testApp(ModerationQueueScreen(service: fake, pageSize: 4)),
    );

    expect(find.text('Posts (2)'), findsOneWidget);
    expect(find.text('Comments (1)'), findsOneWidget);
    expect(find.text('Profiles (1)'), findsOneWidget);
    expect(find.text('4 cases for this status'), findsOneWidget);
    expect(find.text('#a1111111 · 1 report'), findsOneWidget);
    expect(find.text('#b2222222 · 3 reports'), findsOneWidget);
    expect(find.textContaining('Spam or advertising'), findsWidgets);
  });

  testWidgets('Load more appends the next page with a cursor', (
    WidgetTester tester,
  ) async {
    useTallScreen(tester);
    final InMemoryModerationService fake = _queueFake();
    fake.pageSize = 2;
    await pumpLoaded(
      tester,
      testApp(ModerationQueueScreen(service: fake, pageSize: 2)),
    );

    expect(find.text('Posts (2)'), findsOneWidget);
    expect(find.text('Load more'), findsOneWidget);
    expect(find.text('Comments (1)'), findsNothing);

    await tester.tap(find.text('Load more'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Comments (1)'), findsOneWidget);
    expect(find.text('Profiles (1)'), findsOneWidget);
    expect(find.text('Load more'), findsNothing);
  });

  testWidgets('a target filter reloads with that type only', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = _queueFake();
    await pumpLoaded(
      tester,
      testApp(ModerationQueueScreen(service: fake, pageSize: 25)),
    );

    await tester.tap(find.widgetWithText(ChoiceChip, 'Comments'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Comments (1)'), findsOneWidget);
    expect(find.text('Posts (2)'), findsNothing);
    expect(find.text('1 shown for comments'), findsOneWidget);
    expect(
      fake.calls.where((String c) => c == 'queue').length,
      greaterThanOrEqualTo(2),
    );
  });

  testWidgets('an empty queue says so instead of rendering a blank page', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: adminIdentity,
    );
    await pumpLoaded(tester, testApp(ModerationQueueScreen(service: fake)));

    expect(find.text('No cases here'), findsOneWidget);
    expect(find.text('Load more'), findsNothing);
  });

  testWidgets('a failed load is a retryable error, not an empty queue', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = _queueFake();
    fake.failures['queue'] = const ModerationException('UNKNOWN');

    await pumpLoaded(tester, testApp(ModerationQueueScreen(service: fake)));

    expect(find.text("Couldn't load the queue"), findsOneWidget);
    expect(find.text('No cases here'), findsNothing);

    fake.failures.remove('queue');
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Posts (2)'), findsOneWidget);
  });

  testWidgets('a row opens its case', (WidgetTester tester) async {
    final InMemoryModerationService fake = _queueFake();
    String? opened;
    await pumpLoaded(
      tester,
      testApp(
        ModerationQueueScreen(
          service: fake,
          pageSize: 4,
          onOpenCase: (String id) => opened = id,
        ),
      ),
    );

    await tester.tap(find.textContaining('#a1111111').first);
    await tester.pump();

    expect(opened, 'a1111111-1111-4111-8111-111111111111');
  });
}
