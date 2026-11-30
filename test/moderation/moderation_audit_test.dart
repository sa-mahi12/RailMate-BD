/// P43 — the audit viewer is read-only and gated on audit_read.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_audit_screen.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';

import 'moderation_test_helpers.dart';

void main() {
  testWidgets(
    'a role without audit_read gets an honest card, not an empty log',
    (WidgetTester tester) async {
      final InMemoryModerationService fake = InMemoryModerationService(
        identity: reviewOnlyIdentity,
        auditEntries: <ModerationAuditEntry>[sampleAudit()],
      );

      await pumpLoaded(tester, testApp(ModerationAuditScreen(service: fake)));

      expect(
        find.text('The audit log is not part of your role'),
        findsOneWidget,
      );
      expect(find.textContaining('Read the audit log'), findsWidgets);
      expect(find.text('Hide'), findsNothing);
      expect(fake.calls, isNot(contains('audit')));
    },
  );

  testWidgets('the log renders decisions and offers no mutation control', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: auditorIdentity,
      auditEntries: <ModerationAuditEntry>[
        sampleAudit(id: 'audit-1'),
        sampleAudit(
          id: 'audit-2',
          action: ModerationActionType.dismiss,
          reason: ModerationReasonCode.noViolation,
          note: null,
        ),
      ],
    );

    await pumpLoaded(tester, testApp(ModerationAuditScreen(service: fake)));

    expect(find.text('2 entries · read-only'), findsOneWidget);
    expect(find.text('Hide'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    expect(find.textContaining('Repeated spam.'), findsOneWidget);

    // Read-only means read-only: no text field, no icon buttons, no
    // filled/destructive control, only the paging button.
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byTooltip('Delete'), findsNothing);
    expect(find.byTooltip('Edit'), findsNothing);
  });

  testWidgets('Load more pages the audit log with the server cursor', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: auditorIdentity,
      auditEntries: <ModerationAuditEntry>[
        sampleAudit(id: 'audit-1'),
        sampleAudit(id: 'audit-2', action: ModerationActionType.dismiss),
      ],
    );
    fake.pageSize = 1;

    await pumpLoaded(
      tester,
      testApp(ModerationAuditScreen(service: fake, pageSize: 1)),
    );

    expect(find.text('2 entries · read-only'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    await tester.tap(find.text('Load more'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Load more'), findsNothing);
    expect(find.text('Dismiss'), findsOneWidget);
  });

  testWidgets('an empty log says every decision will appear there', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: auditorIdentity,
    );
    await pumpLoaded(tester, testApp(ModerationAuditScreen(service: fake)));

    expect(find.text('No decisions yet'), findsOneWidget);
    expect(find.textContaining('cannot be edited afterwards'), findsOneWidget);
  });

  testWidgets('a failed page is retryable', (WidgetTester tester) async {
    final InMemoryModerationService fake = InMemoryModerationService(
      identity: auditorIdentity,
      auditEntries: <ModerationAuditEntry>[sampleAudit()],
    );
    fake.failures['audit'] = const ModerationException('UNKNOWN');

    await pumpLoaded(tester, testApp(ModerationAuditScreen(service: fake)));
    expect(find.text("Couldn't load the audit log"), findsOneWidget);

    fake.failures.remove('audit');
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Hide'), findsOneWidget);
  });
}
