/// P43 — the case screen: capability matrix, required reason, honest state
/// refusals, and the surfaced last-ADMIN protection.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_case_screen.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';

import 'moderation_test_helpers.dart';

const String _caseId = 'aaaaaaaa-1111-4111-8111-111111111111';

InMemoryModerationService _caseFake({
  StaffIdentity identity = adminIdentity,
  ModerationCase? moderationCase,
  ContentVisibility visibility = ContentVisibility.visible,
  List<ModerationSanction> sanctions = const <ModerationSanction>[],
}) {
  final ModerationCase row = moderationCase ?? sampleCase();
  return InMemoryModerationService(
    identity: identity,
    cases: <ModerationCase>[row],
    details: <String, ModerationCaseDetail>{
      row.id: sampleDetail(
        moderationCase: row,
        visibility: visibility,
        sanctions: sanctions,
      ),
    },
  );
}

Future<void> _openDecision(
  WidgetTester tester, {
  required String actionLabel,
  required String reasonLabel,
  required String confirmLabel,
  bool confirmCheckbox = false,
}) async {
  await tester.tap(find.widgetWithText(OutlinedButton, actionLabel));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));

  if (confirmCheckbox) {
    await tester.tap(find.text('I understand this takes effect immediately.'));
    await tester.pump();
  }

  await tester.tap(find.text('Pick a reason'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text(reasonLabel).last);
  await tester.pump();

  await tester.tap(find.widgetWithText(FilledButton, confirmLabel));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  testWidgets('a missing capability disables the action and names it', (
    WidgetTester tester,
  ) async {
    await pumpLoaded(
      tester,
      testApp(
        ModerationCaseScreen(
          service: _caseFake(identity: memberModeratorIdentity),
          caseId: _caseId,
        ),
      ),
    );

    final OutlinedButton hide = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Hide'),
    );
    expect(hide.onPressed, isNull);
    expect(
      find.textContaining('Your role cannot hide or restore content'),
      findsWidgets,
    );

    final OutlinedButton warn = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Warn'),
    );
    expect(warn.onPressed, isNotNull);
  });

  testWidgets('a decision requires a reason before it can be confirmed', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = _caseFake(
      identity: memberModeratorIdentity,
    );
    await pumpLoaded(
      tester,
      testApp(ModerationCaseScreen(service: fake, caseId: _caseId)),
    );

    await tester.tap(find.widgetWithText(OutlinedButton, 'Warn'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final Finder confirm = find.widgetWithText(FilledButton, 'Confirm warn');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.tap(find.text('I understand this takes effect immediately.'));
    await tester.pump();
    expect(
      tester.widget<FilledButton>(confirm).onPressed,
      isNull,
      reason: 'the checkbox alone is not a reason',
    );

    await tester.tap(find.text('Pick a reason'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Harassment or hate').last);
    await tester.pump();

    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
  });

  testWidgets('confirming a decision calls decide with the chosen reason', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = _caseFake(
      identity: memberModeratorIdentity,
    );
    await pumpLoaded(
      tester,
      testApp(ModerationCaseScreen(service: fake, caseId: _caseId)),
    );

    await _openDecision(
      tester,
      actionLabel: 'Warn',
      reasonLabel: 'Harassment or hate',
      confirmLabel: 'Confirm warn',
      confirmCheckbox: true,
    );

    expect(fake.calls, contains('decide'));
    expect(fake.auditEntries, hasLength(1));
    expect(
      fake.auditEntries.single.reasonCode,
      ModerationReasonCode.harassment,
    );
    expect(find.text('Warning recorded. History recorded.'), findsOneWidget);
  });

  testWidgets('the last-ADMIN refusal is surfaced instead of swallowed', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = _caseFake();
    fake.failures['decide'] = const ModerationException('LAST_ADMIN_PROTECTED');

    await pumpLoaded(
      tester,
      testApp(ModerationCaseScreen(service: fake, caseId: _caseId)),
    );

    await _openDecision(
      tester,
      actionLabel: 'Dismiss',
      reasonLabel: 'No violation found',
      confirmLabel: 'Confirm dismiss',
    );

    expect(
      find.text('The last administrator cannot be removed or demoted.'),
      findsOneWidget,
    );
    // The case did not change status on a refused decision.
    expect(
      fake.details[_caseId]!.moderationCase.status,
      ModerationCaseStatus.open,
    );
  });

  testWidgets('a closed case refuses a second dismissal, with a reason', (
    WidgetTester tester,
  ) async {
    await pumpLoaded(
      tester,
      testApp(
        ModerationCaseScreen(
          service: _caseFake(
            moderationCase: sampleCase(status: ModerationCaseStatus.dismissed),
          ),
          caseId: _caseId,
        ),
      ),
    );

    final OutlinedButton dismiss = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Dismiss'),
    );
    expect(dismiss.onPressed, isNull);
    expect(find.text('This case is already closed.'), findsOneWidget);
  });

  testWidgets('restoring visible content is refused with an explanation', (
    WidgetTester tester,
  ) async {
    await pumpLoaded(
      tester,
      testApp(ModerationCaseScreen(service: _caseFake(), caseId: _caseId)),
    );

    final OutlinedButton restore = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Restore'),
    );
    expect(restore.onPressed, isNull);
    expect(find.text('This content is already visible.'), findsOneWidget);
  });

  testWidgets('content actions are refused for a profile target', (
    WidgetTester tester,
  ) async {
    final ModerationCase profileCase = sampleCase(
      id: _caseId,
      targetType: ModerationTargetType.profile,
      targetId: 'user-1111-4111-8111-111111111111',
    );
    await pumpLoaded(
      tester,
      testApp(
        ModerationCaseScreen(
          service: _caseFake(moderationCase: profileCase),
          caseId: _caseId,
        ),
      ),
    );

    final OutlinedButton remove = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Remove'),
    );
    expect(remove.onPressed, isNull);
    expect(find.text('Not available for a profile.'), findsWidgets);
    final OutlinedButton suspend = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Suspend'),
    );
    expect(suspend.onPressed, isNotNull);
  });

  testWidgets('the history block is read-only and says so', (
    WidgetTester tester,
  ) async {
    useTallScreen(tester);
    await pumpLoaded(
      tester,
      testApp(ModerationCaseScreen(service: _caseFake(), caseId: _caseId)),
    );

    expect(find.text('Decision history'), findsOneWidget);
    expect(
      find.text('Read-only. Entries cannot be edited or deleted.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Delete'), findsNothing);
    expect(find.byTooltip('Edit'), findsNothing);
  });

  testWidgets('an active suspension is shown with its expiry', (
    WidgetTester tester,
  ) async {
    useTallScreen(tester);
    await pumpLoaded(
      tester,
      testApp(
        ModerationCaseScreen(
          service: _caseFake(
            sanctions: <ModerationSanction>[
              ModerationSanction(
                id: 'sanction-1',
                kind: 'suspension',
                reasonCode: ModerationReasonCode.harassment,
                createdAt: DateTime.now().toUtc(),
                expiresAt: DateTime.now().toUtc().add(const Duration(days: 7)),
              ),
            ],
          ),
          caseId: _caseId,
        ),
      ),
    );

    expect(find.text('Sanctions on this member'), findsOneWidget);
    expect(
      find.textContaining('Suspension · Harassment or hate'),
      findsOneWidget,
    );
  });

  testWidgets('evidence is marked as an excerpt when truncated', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = _caseFake();
    fake.details[_caseId] = ModerationCaseDetail(
      moderationCase: fake.details[_caseId]!.moderationCase,
      target: ModerationTargetSnapshot(
        targetType: ModerationTargetType.post,
        targetId: 'post-1',
        visibility: ContentVisibility.visible,
        authorLabel: 'Amina',
        body: 'Excerpt only',
        truncated: true,
      ),
    );

    await pumpLoaded(
      tester,
      testApp(ModerationCaseScreen(service: fake, caseId: _caseId)),
    );

    expect(
      find.text('Evidence excerpt stops at 280 characters.'),
      findsOneWidget,
    );
  });
}
