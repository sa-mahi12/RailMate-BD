/// P43 — the report sheet: per-target reasons, a required reason, the unified
/// submitter seam and the honest queue notice.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/moderation/report_dialog.dart';
import 'package:railmate_bd/features/moderation/moderation_fakes.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';

import 'moderation_test_helpers.dart';

/// Hosts the dialog behind a button, capturing whatever it returns.
class _DialogHost extends StatefulWidget {
  final ReportTarget target;
  final String? targetId;
  final ReportSubmission? submitter;
  final bool queueBackfilled;
  final void Function(ReportDraft? draft) onResult;

  const _DialogHost({
    required this.target,
    required this.onResult,
    this.targetId,
    this.submitter,
    this.queueBackfilled = false,
  });

  @override
  State<_DialogHost> createState() => _DialogHostState();
}

class _DialogHostState extends State<_DialogHost> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () async {
            final ReportDraft? draft = await showBoardReportDialog(
              context,
              target: widget.target,
              targetLabel: 'Reported content label',
              targetId: widget.targetId,
              submitter: widget.submitter,
              queueBackfilled: widget.queueBackfilled,
            );
            widget.onResult(draft);
          },
          child: const Text('open sheet'),
        ),
      ),
    );
  }
}

Future<void> _open(
  WidgetTester tester,
  ReportTarget target, {
  String? targetId,
  ReportSubmission? submitter,
  bool queueBackfilled = false,
  void Function(ReportDraft? draft)? onResult,
}) async {
  await pumpLoaded(
    tester,
    testApp(
      _DialogHost(
        target: target,
        targetId: targetId,
        submitter: submitter,
        queueBackfilled: queueBackfilled,
        onResult: onResult ?? (ReportDraft? _) {},
      ),
    ),
  );
  await tester.tap(find.text('open sheet'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  testWidgets('a post sheet offers the P42 post reasons', (
    WidgetTester tester,
  ) async {
    await _open(tester, ReportTarget.post);

    expect(find.text('Report post'), findsOneWidget);
    expect(find.text('Unsafe or private media'), findsOneWidget);
    expect(find.text('Misleading travel information'), findsOneWidget);
    expect(find.text('Impersonation'), findsNothing);
    expect(find.text('Spam or advertising'), findsOneWidget);
  });

  testWidgets('a comment sheet offers comment reasons, not impersonation', (
    WidgetTester tester,
  ) async {
    await _open(tester, ReportTarget.comment);

    expect(find.text('Report comment'), findsOneWidget);
    expect(find.text('Misleading travel information'), findsOneWidget);
    expect(find.text('Unsafe or private media'), findsOneWidget);
    expect(find.text('Impersonation'), findsNothing);
  });

  testWidgets('a profile sheet offers impersonation, not unsafe media', (
    WidgetTester tester,
  ) async {
    await _open(tester, ReportTarget.user);

    expect(find.text('Report profile'), findsOneWidget);
    expect(find.text('Impersonation'), findsOneWidget);
    expect(find.text('Unsafe or private media'), findsNothing);
    expect(find.text('Misleading travel information'), findsNothing);
  });

  testWidgets('no reason is preselected, so Send starts disabled', (
    WidgetTester tester,
  ) async {
    await _open(tester, ReportTarget.post);

    final Finder send = find.widgetWithText(FilledButton, 'Send report');
    expect(tester.widget<FilledButton>(send).onPressed, isNull);

    await tester.tap(find.text('Harassment or hate'));
    await tester.pump();
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
  });

  testWidgets('a legacy caller still receives the draft', (
    WidgetTester tester,
  ) async {
    ReportDraft? result;
    await _open(
      tester,
      ReportTarget.post,
      onResult: (ReportDraft? draft) => result = draft,
    );

    await tester.tap(find.text('Spam or advertising'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '  repeated posting  ');
    await tester.tap(find.widgetWithText(FilledButton, 'Send report'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Report post'), findsNothing);
    expect(result, isNotNull);
    expect(result!.reason, ReportReason.spam);
    expect(result!.details, 'repeated posting');
    expect(result!.reason.moderationReason, ModerationReasonCode.spam);
  });

  testWidgets('a submitter files the report through the unified queue', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();
    ReportDraft? result;

    await _open(
      tester,
      ReportTarget.comment,
      targetId: 'comment-1111-4111-8111-111111111111',
      submitter: fake.submitReport,
      onResult: (ReportDraft? draft) => result = draft,
    );

    await tester.tap(find.text('Harassment or hate'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send report'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(fake.calls, contains('submitReport'));
    expect(fake.receipts, hasLength(1));
    expect(fake.receipts.single.targetType, ModerationTargetType.comment);
    expect(
      fake.receipts.single.targetId,
      'comment-1111-4111-8111-111111111111',
    );
    expect(fake.receipts.single.reason, ModerationReasonCode.harassment);
    expect(find.text('Report comment'), findsNothing);
    expect(result?.reason, ReportReason.harassment);
  });

  testWidgets('a failed submission stays open with the mapped sentence', (
    WidgetTester tester,
  ) async {
    final InMemoryModerationService fake = InMemoryModerationService();
    fake.failures['submitReport'] = const ModerationException('RATE_LIMITED');

    await _open(
      tester,
      ReportTarget.post,
      targetId: 'post-1111-4111-8111-111111111111',
      submitter: fake.submitReport,
    );

    await tester.tap(find.text('Spam or advertising'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send report'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Report post'), findsOneWidget);
    expect(
      find.text('Too many reports just now. Try again later.'),
      findsOneWidget,
    );
    expect(fake.receipts, isEmpty);
  });

  testWidgets('the sheet admits pre-queue reports are missing', (
    WidgetTester tester,
  ) async {
    await _open(tester, ReportTarget.post);

    expect(
      find.textContaining('before the review queue existed'),
      findsOneWidget,
    );
  });

  testWidgets('the notice disappears once the queue is backfilled', (
    WidgetTester tester,
  ) async {
    await _open(tester, ReportTarget.post, queueBackfilled: true);

    expect(
      find.textContaining('before the review queue existed'),
      findsNothing,
    );
  });
}
