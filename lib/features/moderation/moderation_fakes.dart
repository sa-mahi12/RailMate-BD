/// P43 — in-memory [ModerationService] for tests and client-less demos.
///
/// It mirrors the documented server behaviour rather than inventing a
/// friendlier one: capability checks per action, the per-target action matrix,
/// nothing-to-restore, cursor pagination, grouping counts, append-only audit
/// rows and one-way blocks. It never fabricates a row that was not supplied.
///
/// Not for production: `AppDependencies.create()` must use
/// [SupabaseModerationService]. The fake exists so widget tests and
/// package-level demos never touch the hosted project.
library;

import 'moderation_service.dart';

/// A scripted service backed by plain Dart collections.
class InMemoryModerationService implements ModerationService {
  InMemoryModerationService({
    this.identity = StaffIdentity.none,
    List<ModerationCase> cases = const <ModerationCase>[],
    Map<String, ModerationCaseDetail> details =
        const <String, ModerationCaseDetail>{},
    List<ModerationAuditEntry> auditEntries = const <ModerationAuditEntry>[],
    List<ReportReceipt> receipts = const <ReportReceipt>[],
    List<BlockedUser> blocks = const <BlockedUser>[],
  }) : cases = List<ModerationCase>.of(cases),
       details = Map<String, ModerationCaseDetail>.of(details),
       auditEntries = List<ModerationAuditEntry>.of(auditEntries),
       receipts = List<ReportReceipt>.of(receipts),
       blocks = List<BlockedUser>.of(blocks);

  /// The role/capabilities this fake answers with (mutable for tests).
  StaffIdentity identity;

  /// Queue rows in insertion order; pages slice this list.
  List<ModerationCase> cases;

  /// Case id -> detail.
  Map<String, ModerationCaseDetail> details;

  /// Append-only audit rows, newest last (the service returns newest first).
  List<ModerationAuditEntry> auditEntries;

  /// Receipts for the signed-in reporter.
  List<ReportReceipt> receipts;

  /// Outbound blocks for the signed-in account.
  List<BlockedUser> blocks;

  /// Every RPC-ish method this fake was asked to run, in order.
  final List<String> calls = <String>[];

  /// Method name -> failure thrown instead of the normal result.
  final Map<String, ModerationException> failures =
      <String, ModerationException>{};

  /// Optional per-page override; null uses the caller's `limit`.
  int? pageSize;

  int _counter = 0;

  void _record(String method) {
    calls.add(method);
    final ModerationException? failure = failures[method];
    if (failure != null) throw failure;
  }

  String _nextId(String prefix) {
    _counter += 1;
    return '$prefix-$_counter';
  }

  @override
  Future<StaffIdentity> myIdentity() async {
    _record('myIdentity');
    return identity;
  }

  @override
  Future<ModerationOverview> loadOverview({
    required StaffIdentity identity,
  }) async {
    _record('loadOverview');
    final int open = cases
        .where((ModerationCase c) => c.status == ModerationCaseStatus.open)
        .length;
    final Map<ModerationTargetType, int> byType = <ModerationTargetType, int>{
      for (final ModerationTargetType type in ModerationTargetType.values)
        type: cases
            .where(
              (ModerationCase c) =>
                  c.status == ModerationCaseStatus.open && c.targetType == type,
            )
            .length,
    };
    final bool auditAvailable = identity.can(StaffCapability.auditRead);
    return ModerationOverview(
      openTotal: open,
      openByType: byType,
      recentActions: auditAvailable
          ? auditEntries.reversed.take(5).toList()
          : const <ModerationAuditEntry>[],
      auditAvailable: auditAvailable,
    );
  }

  @override
  Future<ModerationQueuePage> queue({
    ModerationQueueFilter filter = const ModerationQueueFilter(),
    String? cursor,
    int limit = 25,
  }) async {
    _record('queue');
    final List<ModerationCase> byStatus = <ModerationCase>[
      for (final ModerationCase c in cases)
        if (filter.status == null || c.status == filter.status) c,
    ];
    final int total = byStatus.length;
    final Map<ModerationTargetType, int> byType = <ModerationTargetType, int>{
      for (final ModerationTargetType type in ModerationTargetType.values)
        type: byStatus.where((ModerationCase c) => c.targetType == type).length,
    };
    final List<ModerationCase> filtered = <ModerationCase>[
      for (final ModerationCase c in byStatus)
        if (filter.targetType == null || c.targetType == filter.targetType) c,
    ];
    final int start = _cursorIndex(cursor);
    final int size = pageSize ?? limit;
    final int end = (start + size).clamp(0, filtered.length);
    final List<ModerationCase> page = filtered.sublist(start, end);
    return ModerationQueuePage(
      items: page,
      total: total,
      byType: byType,
      nextCursor: end < filtered.length ? '$end' : null,
    );
  }

  @override
  Future<ModerationCaseDetail> caseDetail(String caseId) async {
    _record('caseDetail');
    final ModerationCaseDetail? detail = details[caseId];
    if (detail == null) {
      throw const ModerationException('CASE_NOT_FOUND');
    }
    return detail;
  }

  @override
  Future<ModerationDecision> decide({
    required String caseId,
    required ModerationActionType action,
    required ModerationReasonCode reasonCode,
    String? note,
  }) async {
    _record('decide');
    final String? trimmed = note?.trim();
    if (trimmed != null && trimmed.length > 500) {
      throw const ModerationException('NOTE_TOO_LONG');
    }
    if (!identity.can(action.requiredCapability)) {
      throw const ModerationException('FORBIDDEN');
    }
    final ModerationCaseDetail? detail = details[caseId];
    if (detail == null) {
      throw const ModerationException('CASE_NOT_FOUND');
    }
    if (!action.appliesTo(detail.moderationCase.targetType)) {
      throw const ModerationException('TARGET_NOT_SUPPORTED');
    }
    if (action == ModerationActionType.restore &&
        detail.target.visibility == ContentVisibility.visible) {
      throw const ModerationException('NOTHING_TO_RESTORE');
    }

    final ContentVisibility after = switch (action) {
      ModerationActionType.hide => ContentVisibility.hidden,
      ModerationActionType.remove => ContentVisibility.removed,
      ModerationActionType.restore => ContentVisibility.visible,
      _ => detail.target.visibility,
    };
    final ModerationCaseStatus status = action == ModerationActionType.dismiss
        ? ModerationCaseStatus.dismissed
        : ModerationCaseStatus.actioned;

    final ModerationCaseDetail updated = ModerationCaseDetail(
      moderationCase: detail.moderationCase.copyWith(status: status),
      target: detail.target.copyWith(visibility: after),
      reports: detail.reports,
      actions: detail.actions,
      sanctions: detail.sanctions,
    );
    details[caseId] = updated;
    cases = <ModerationCase>[
      for (final ModerationCase row in cases)
        if (row.id == caseId) updated.moderationCase else row,
    ];

    final DateTime now = DateTime.now().toUtc();
    auditEntries.add(
      ModerationAuditEntry(
        id: _nextId('action'),
        caseId: caseId,
        actorId: 'fake-staff',
        action: action,
        targetType: detail.moderationCase.targetType,
        targetId: detail.moderationCase.targetId,
        reasonCode: reasonCode,
        note: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
        beforeState: <String, dynamic>{
          'visibility': detail.target.visibility.dbValue,
          'status': detail.moderationCase.status.dbValue,
        },
        afterState: <String, dynamic>{
          'visibility': after.dbValue,
          'status': status.dbValue,
        },
        createdAt: now,
      ),
    );

    receipts = <ReportReceipt>[
      for (final ReportReceipt receipt in receipts)
        if (receipt.targetType == detail.moderationCase.targetType &&
            receipt.targetId == detail.moderationCase.targetId)
          ReportReceipt(
            targetType: receipt.targetType,
            targetId: receipt.targetId,
            reason: receipt.reason,
            createdAt: receipt.createdAt,
            state: action == ModerationActionType.dismiss
                ? ReportState.dismissed
                : ReportState.resolved,
            caseStatus: status,
          )
        else
          receipt,
    ];

    return ModerationDecision(
      caseId: caseId,
      action: action,
      status: status,
      visibility: after,
      expiresAt: action == ModerationActionType.suspend
          ? now.add(const Duration(days: 7))
          : null,
    );
  }

  @override
  Future<ModerationAuditPage> audit({String? cursor, int limit = 25}) async {
    _record('audit');
    final List<ModerationAuditEntry> newestFirst = auditEntries.reversed
        .toList();
    final int start = _cursorIndex(cursor);
    final int size = pageSize ?? limit;
    final int end = (start + size).clamp(0, newestFirst.length);
    return ModerationAuditPage(
      items: newestFirst.sublist(start, end),
      total: newestFirst.length,
      nextCursor: end < newestFirst.length ? '$end' : null,
    );
  }

  @override
  Future<List<ReportReceipt>> myReportReceipts() async {
    _record('myReportReceipts');
    return List<ReportReceipt>.unmodifiable(receipts);
  }

  @override
  Future<void> submitReport({
    required ModerationTargetType targetType,
    required String targetId,
    required ModerationReasonCode reason,
    String? details,
  }) async {
    _record('submitReport');
    if (!reason.appliesTo(targetType)) {
      throw const ModerationException('INVALID_REASON');
    }
    final String? trimmed = details?.trim();
    if (trimmed != null && trimmed.length > 500) {
      throw const ModerationException('DETAILS_TOO_LONG');
    }
    final int existing = receipts.indexWhere(
      (ReportReceipt r) => r.targetType == targetType && r.targetId == targetId,
    );
    final ReportReceipt receipt = ReportReceipt(
      targetType: targetType,
      targetId: targetId,
      reason: reason,
      createdAt: DateTime.now().toUtc(),
      state: ReportState.open,
      caseStatus: ModerationCaseStatus.open,
    );
    if (existing >= 0) {
      receipts[existing] = receipt;
    } else {
      receipts.insert(0, receipt);
    }
  }

  @override
  Future<void> blockUser(String userId) async {
    _record('blockUser');
    if (blocks.any((BlockedUser b) => b.userId == userId)) return;
    blocks.insert(
      0,
      BlockedUser(userId: userId, blockedAt: DateTime.now().toUtc()),
    );
  }

  @override
  Future<void> unblockUser(String userId) async {
    _record('unblockUser');
    blocks.removeWhere((BlockedUser b) => b.userId == userId);
  }

  @override
  Future<List<BlockedUser>> myBlocks() async {
    _record('myBlocks');
    return List<BlockedUser>.unmodifiable(blocks);
  }

  int _cursorIndex(String? cursor) {
    if (cursor == null || cursor.isEmpty) return 0;
    final int? parsed = int.tryParse(cursor);
    if (parsed == null || parsed < 0) return 0;
    return parsed;
  }
}
