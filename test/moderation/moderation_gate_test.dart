/// P43 — the console gate: a normal account learns nothing, a staff account
/// reaches the summary, and a missing capability disables rather than hides.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';
import 'package:railmate_bd/features/moderation/moderation_overview_screen.dart';
import 'package:railmate_bd/features/moderation/staff_gate.dart';

import 'moderation_test_helpers.dart';

void main() {
  testWidgets('a normal account gets a neutral card and no console content', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      cases: <ModerationCase>[sampleCase()],
    );

    await pumpLoaded(tester, testApp(ModerationOverviewScreen(service: fake)));

    expect(find.text(StaffGate.unavailableTitle), findsOneWidget);
    expect(find.text(StaffGate.unavailableMessage), findsOneWidget);
    expect(find.textContaining('moderation'), findsNothing);
    expect(find.textContaining('staff'), findsNothing);
    expect(find.text('Open the queue'), findsNothing);
    expect(find.textContaining('case'), findsNothing);
    // Nothing was loaded for a non-staff account.
    expect(fake.calls, isNot(contains('loadOverview')));
    expect(fake.calls, isNot(contains('queue')));
  });

  testWidgets('a signed-out gate shows the same neutral card', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();
    await pumpLoaded(tester, testApp(ModerationOverviewScreen(service: fake)));

    expect(find.text(StaffGate.unavailableTitle), findsOneWidget);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
  });

  testWidgets('an identity failure is retryable and still says nothing', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();
    fake.failures['myIdentity'] = const ModerationException('UNKNOWN');

    await pumpLoaded(tester, testApp(ModerationOverviewScreen(service: fake)));

    expect(find.text('Not available right now'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('moderation'), findsNothing);
    expect(find.text('Open the queue'), findsNothing);

    fake.failures.remove('myIdentity');
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(StaffGate.unavailableTitle), findsOneWidget);
  });

  testWidgets('staff see the open counts split by target type', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: adminIdentity,
      cases: <ModerationCase>[
        sampleCase(id: 'case-a', targetId: 'post-a'),
        sampleCase(id: 'case-b', targetId: 'post-b'),
        sampleCase(
          id: 'case-c',
          targetType: ModerationTargetType.comment,
          targetId: 'comment-a',
        ),
      ],
      auditEntries: <ModerationAuditEntry>[sampleAudit()],
    );

    await pumpLoaded(tester, testApp(ModerationOverviewScreen(service: fake)));

    expect(find.text(StaffGate.unavailableTitle), findsNothing);
    expect(find.text('Open the queue'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('Posts'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Hide · post'), findsOneWidget);
    expect(find.text('Audit log'), findsOneWidget);
  });

  testWidgets('a role without audit_read gets a disabled audit button', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: memberModeratorIdentity,
      cases: <ModerationCase>[sampleCase()],
    );

    await pumpLoaded(tester, testApp(ModerationOverviewScreen(service: fake)));

    final OutlinedButton audit = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Audit log'),
    );
    expect(audit.onPressed, isNull);
    expect(
      find.textContaining('Your role cannot read the audit log'),
      findsWidgets,
    );
    expect(find.text('No decisions recorded yet.'), findsNothing);
  });

  testWidgets(
    'a staff role without reports_review is told so, not shown data',
    (WidgetTester tester) async {
      final InMemoryModerationService fake = InMemoryModerationService(
        identity: auditorIdentity,
        cases: <ModerationCase>[sampleCase()],
      );

      await pumpLoaded(
        tester,
        testApp(ModerationOverviewScreen(service: fake)),
      );

      expect(find.text('Review is not part of your role'), findsOneWidget);
      expect(find.text('Open the queue'), findsNothing);
      expect(find.text('1'), findsNothing);
      expect(fake.calls, isNot(contains('loadOverview')));
    },
  );

  testWidgets('the overview says the queue is not backfilled', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: adminIdentity,
    );

    await pumpLoaded(tester, testApp(ModerationOverviewScreen(service: fake)));

    expect(
      find.textContaining('before the review queue existed'),
      findsOneWidget,
    );
  });
}
