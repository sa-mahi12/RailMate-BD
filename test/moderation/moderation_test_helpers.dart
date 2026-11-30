/// P43 test fixtures: small, explicit builders plus a pump helper.
///
/// Nothing here invents server behaviour; the fixtures are the same shapes the
/// RPCs document, so a test failure points at the feature rather than at a
/// mock drift.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';

/// Full-access administrator (ADMIN implies every capability server-side).
const StaffIdentity adminIdentity = StaffIdentity(role: StaffRole.admin);

/// Moderator with review only.
const StaffIdentity reviewOnlyIdentity = StaffIdentity(
  role: StaffRole.moderator,
  capabilities: <StaffCapability>{StaffCapability.reportsReview},
);

/// Moderator who can act on members but not read the audit log.
const StaffIdentity memberModeratorIdentity = StaffIdentity(
  role: StaffRole.moderator,
  capabilities: <StaffCapability>{
    StaffCapability.reportsReview,
    StaffCapability.membersWarn,
    StaffCapability.membersSuspend,
  },
);

const StaffIdentity auditorIdentity = StaffIdentity(
  role: StaffRole.moderator,
  capabilities: <StaffCapability>{StaffCapability.auditRead},
);

/// A case row with deterministic ids and timestamps.
ModerationCase sampleCase({
  String id = 'aaaaaaaa-1111-4111-8111-111111111111',
  ModerationTargetType targetType = ModerationTargetType.post,
  ModerationCaseStatus status = ModerationCaseStatus.open,
  String targetId = 'p0000000-1111-4111-8111-111111111111',
  int reportCount = 1,
  List<ModerationReasonCode> reasons = const <ModerationReasonCode>[
    ModerationReasonCode.spam,
  ],
  DateTime? lastReportAt,
}) {
  final DateTime stamp = DateTime.utc(2026, 11, 25, 10);
  return ModerationCase(
    id: id,
    targetType: targetType,
    targetId: targetId,
    status: status,
    createdAt: stamp,
    updatedAt: stamp,
    lastReportAt: lastReportAt ?? stamp,
    reportCount: reportCount,
    reasons: reasons,
  );
}

/// One case with bounded evidence, a report and no decisions yet.
ModerationCaseDetail sampleDetail({
  ModerationCase? moderationCase,
  ContentVisibility visibility = ContentVisibility.visible,
  String? body = 'Selling fake tickets outside Dhaka station.',
  List<ModerationReport>? reports,
  List<ModerationAuditEntry>? actions,
  List<ModerationSanction>? sanctions,
}) {
  final ModerationCase row = moderationCase ?? sampleCase();
  return ModerationCaseDetail(
    moderationCase: row,
    target: ModerationTargetSnapshot(
      targetType: row.targetType,
      targetId: row.targetId,
      visibility: visibility,
      authorId: 'author00-1111-4111-8111-111111111111',
      authorLabel: 'Amina',
      body: row.targetType == ModerationTargetType.profile ? null : body,
      createdAt: DateTime.utc(2026, 11, 24, 9),
    ),
    reports:
        reports ??
        <ModerationReport>[
          ModerationReport(
            id: 'report-1',
            reporterId: 'reporter-1111-4111-8111-111111111111',
            reason: ModerationReasonCode.spam,
            details: 'Three identical posts in five minutes.',
            state: ReportState.open,
            createdAt: DateTime.utc(2026, 11, 25, 9),
          ),
        ],
    actions: actions ?? const <ModerationAuditEntry>[],
    sanctions: sanctions ?? const <ModerationSanction>[],
  );
}

/// One audit row.
ModerationAuditEntry sampleAudit({
  String id = 'audit-1',
  String caseId = 'aaaaaaaa-1111-4111-8111-111111111111',
  ModerationActionType action = ModerationActionType.hide,
  ModerationReasonCode reason = ModerationReasonCode.spam,
  String? note = 'Repeated spam.',
  ContentVisibility before = ContentVisibility.visible,
  ContentVisibility after = ContentVisibility.hidden,
  DateTime? createdAt,
}) {
  return ModerationAuditEntry(
    id: id,
    caseId: caseId,
    actorId: 'staff-1111-4111-8111-111111111111',
    action: action,
    targetType: ModerationTargetType.post,
    targetId: 'p0000000-1111-4111-8111-111111111111',
    reasonCode: reason,
    note: note,
    beforeState: <String, dynamic>{'visibility': before.dbValue},
    afterState: <String, dynamic>{'visibility': after.dbValue},
    createdAt: createdAt ?? DateTime.utc(2026, 11, 25, 9, 30),
  );
}

/// Pumps [app] and lets the first async load settle without waiting on
/// shimmer animations (which never settle while a skeleton is visible).
Future<void> pumpLoaded(WidgetTester tester, Widget app) async {
  await tester.pumpWidget(app);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Wraps [child] in a minimal app shell.
Widget testApp(Widget child) => MaterialApp(home: child);

/// Gives the test a tall viewport so long case/receipt pages build all rows.
///
/// `ListView` is lazy, so a row below the 600 px test viewport is simply not
/// in the tree; this keeps grouping and history assertions deterministic
/// without scroll choreography.
void useTallScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
