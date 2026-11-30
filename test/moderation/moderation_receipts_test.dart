/// P43 — reporter receipts expose status only, never the reviewer.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_service.dart';
import 'package:railmate_bd/features/moderation/safety/my_reports_screen.dart';

import 'moderation_test_helpers.dart';

void main() {
  test('a receipt payload cannot smuggle reviewer data into the model', () {
    final ReportReceipt receipt = ReportReceipt.fromJson(<String, dynamic>{
      'target_type': 'post',
      'target_id': 'p0000000-1111-4111-8111-111111111111',
      'reason': 'spam',
      'created_at': '2026-11-25T09:00:00Z',
      'state': 'resolved',
      'case_status': 'actioned',
      // Fields the server never returns; the model has nowhere to keep them.
      'reviewer_id': 'secret-staff-uuid',
      'reviewer_note': 'internal-only note',
      'case_id': 'secret-case-uuid',
    });

    expect(receipt.targetType, ModerationTargetType.post);
    expect(receipt.reason, ModerationReasonCode.spam);
    expect(receipt.state, ReportState.resolved);
    expect(receipt.caseStatus, ModerationCaseStatus.actioned);
    expect(receipt.statusLine, 'Reviewed and actioned');
  });

  test('Supabase receipts keep only the documented fields', () async {
    final SupabaseModerationService service = SupabaseModerationService.withRpc(
      (String function, Map<String, Object?> params) async {
        return <Map<String, dynamic>>[
          <String, dynamic>{
            'target_type': 'comment',
            'target_id': 'c0000000-1111-4111-8111-111111111111',
            'reason': 'harassment',
            'created_at': '2026-11-25T09:00:00Z',
            'state': 'open',
            'case_status': 'open',
            'reviewer_id': 'secret-staff-uuid',
          },
        ];
      },
    );

    final List<ReportReceipt> receipts = await service.myReportReceipts();
    expect(receipts, hasLength(1));
    expect(receipts.single.statusLine, 'Waiting for review');
    expect(receipts.single.targetType, ModerationTargetType.comment);
  });

  testWidgets('the receipt list shows a status and no reviewer identity', (
    WidgetTester tester,
  ) async {
    useTallScreen(tester);
    final ReportReceipt receipt = ReportReceipt(
      targetType: ModerationTargetType.post,
      targetId: 'p0000000-1111-4111-8111-111111111111',
      reason: ModerationReasonCode.spam,
      createdAt: DateTime.utc(2026, 11, 25, 9),
      state: ReportState.open,
      caseStatus: ModerationCaseStatus.underReview,
    );

    await pumpLoaded(
      tester,
      testApp(
        MyReportsScreen(
          service: InMemoryModerationService(
            receipts: <ReportReceipt>[receipt],
          ),
        ),
      ),
    );

    expect(find.text('Being reviewed'), findsOneWidget);
    expect(find.textContaining('Spam or advertising'), findsOneWidget);
    expect(find.textContaining('#p0000000'), findsOneWidget);
    expect(
      find.text(
        'You will not see who reviewed a report or any internal notes.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('reviewer'), findsNothing);
    expect(find.textContaining('secret'), findsNothing);
  });

  testWidgets('a receipt whose case row was removed says so honestly', (
    WidgetTester tester,
  ) async {
    final ReportReceipt receipt = ReportReceipt(
      targetType: ModerationTargetType.comment,
      targetId: 'c0000000-1111-4111-8111-111111111111',
      reason: ModerationReasonCode.other,
      createdAt: DateTime.utc(2026, 11, 20),
      state: ReportState.resolved,
      caseStatus: null,
    );

    expect(receipt.statusLine, 'Status unavailable');

    await pumpLoaded(
      tester,
      testApp(
        MyReportsScreen(
          service: InMemoryModerationService(
            receipts: <ReportReceipt>[receipt],
          ),
        ),
      ),
    );
    expect(find.text('Status unavailable'), findsOneWidget);
    expect(find.text('Unknown'), findsOneWidget);
  });

  testWidgets('the list states that pre-queue reports are missing', (
    WidgetTester tester,
  ) async {
    await pumpLoaded(
      tester,
      testApp(MyReportsScreen(service: InMemoryModerationService())),
    );

    expect(find.text('No reports yet'), findsOneWidget);
    expect(
      find.textContaining('before the review queue existed'),
      findsOneWidget,
    );
  });

  testWidgets('a failed load is retryable, not an empty receipt list', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();
    fake.failures['myReportReceipts'] = const ModerationException(
      'UNAUTHENTICATED',
    );

    await pumpLoaded(tester, testApp(MyReportsScreen(service: fake)));
    expect(find.text('Sign in again to continue.'), findsOneWidget);
    expect(find.text('No reports yet'), findsNothing);

    fake.failures.remove('myReportReceipts');
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('No reports yet'), findsOneWidget);
  });

  test('every case status maps to one honest receipt sentence', () {
    const Map<ModerationCaseStatus, String> expected =
        <ModerationCaseStatus, String>{
          ModerationCaseStatus.open: 'Waiting for review',
          ModerationCaseStatus.underReview: 'Being reviewed',
          ModerationCaseStatus.actioned: 'Reviewed and actioned',
          ModerationCaseStatus.dismissed: 'Reviewed, no action needed',
        };
    for (final MapEntry<ModerationCaseStatus, String> row in expected.entries) {
      final ReportReceipt receipt = ReportReceipt(
        targetType: ModerationTargetType.profile,
        targetId: 'user-1',
        reason: ModerationReasonCode.spam,
        createdAt: DateTime.utc(2026, 11, 25),
        state: ReportState.open,
        caseStatus: row.key,
      );
      expect(receipt.statusLine, row.value);
    }
  });
}
