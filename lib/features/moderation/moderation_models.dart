/// P43 — typed, strict moderation models.
///
/// Pure Dart: no Flutter, no Supabase, no I/O. Every parser rejects a missing
/// required field or an unknown enum value with [FormatException] instead of
/// inventing a default, so a client can never silently render a queue, a case
/// or an audit row it does not understand.
///
/// The server is the authority for every capability (see
/// `20261126000003_p43_moderation_console.sql`). The client mirror in
/// [StaffIdentity] only decides whether a control is *enabled*; a stale or
/// forged client still gets `FORBIDDEN` from the RPC.
library;

/// One RPC-style report submission, so UI can take `submitReport` as a seam
/// without importing the service implementation.
///
/// The signature is exactly `ModerationService.submitReport`, which means a
/// caller can pass `service.submitReport` directly.
typedef ReportSubmission = Future<void> Function({
  required ModerationTargetType targetType,
  required String targetId,
  required ModerationReasonCode reason,
  String? details,
});

/// Anything staff can review or act on.
enum ModerationTargetType {
  post('post'),
  comment('comment'),
  profile('profile');

  const ModerationTargetType(this.dbValue);

  /// Value stored in `moderation_reports.target_type`.
  final String dbValue;

  /// Heading used by the queue grouping.
  String get groupLabel => switch (this) {
    ModerationTargetType.post => 'Posts',
    ModerationTargetType.comment => 'Comments',
    ModerationTargetType.profile => 'Profiles',
  };

  /// Singular label used in sentences ("Report post").
  String get singular => switch (this) {
    ModerationTargetType.post => 'post',
    ModerationTargetType.comment => 'comment',
    ModerationTargetType.profile => 'profile',
  };

  static ModerationTargetType fromDb(Object? raw, {String field = 'target'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// Visibility of a board row after moderation.
enum ContentVisibility {
  visible('visible'),
  hidden('hidden'),
  removed('removed');

  const ContentVisibility(this.dbValue);

  final String dbValue;

  /// Human label for the case screen.
  String get label => switch (this) {
    ContentVisibility.visible => 'Visible',
    ContentVisibility.hidden => 'Hidden from readers',
    ContentVisibility.removed => 'Removed (staff evidence only)',
  };

  static ContentVisibility fromDb(Object? raw, {String field = 'visibility'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// Lifecycle of a moderation case.
enum ModerationCaseStatus {
  open('open', 'Open'),
  underReview('under_review', 'Under review'),
  actioned('actioned', 'Actioned'),
  dismissed('dismissed', 'Dismissed');

  const ModerationCaseStatus(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static ModerationCaseStatus fromDb(Object? raw, {String field = 'status'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// Lifecycle of one reporter's row inside a case.
enum ReportState {
  open('open', 'Open'),
  resolved('resolved', 'Reviewed'),
  dismissed('dismissed', 'Dismissed');

  const ReportState(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static ReportState fromDb(Object? raw, {String field = 'state'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// Report vocabulary shared by the board dialog and the console.
///
/// The first six values are exactly the P42 database check constraints, so an
/// upgraded client keeps every reason an older one offered. `offTopic`,
/// `duplicate` and `noViolation` are decision reasons only: they never appear
/// in the public report dialog because a reporter is not the arbiter.
enum ModerationReasonCode {
  spam('spam', 'Spam or advertising', reporterFacing: true),
  harassment('harassment', 'Harassment or hate', reporterFacing: true),
  misinformation(
    'misinformation',
    'Misleading information',
    reporterFacing: true,
  ),
  unsafeMedia('unsafe_media', 'Unsafe or private media', reporterFacing: true),
  impersonation('impersonation', 'Impersonation', reporterFacing: true),
  other('other', 'Something else', reporterFacing: true),
  offTopic('off_topic', 'Off topic', reporterFacing: false),
  duplicate('duplicate', 'Duplicate report', reporterFacing: false),
  noViolation('no_violation', 'No violation found', reporterFacing: false);

  const ModerationReasonCode(
    this.dbValue,
    this.label, {
    required this.reporterFacing,
  });

  final String dbValue;
  final String label;

  /// True when the public report dialog may offer this reason.
  final bool reporterFacing;

  /// Reasons the dialog offers for [target], mirroring the P42 rules: a
  /// profile cannot carry `unsafe_media`, and content cannot claim
  /// `impersonation`.
  static List<ModerationReasonCode> forTarget(ModerationTargetType target) {
    return <ModerationReasonCode>[
      for (final ModerationReasonCode code in values)
        if (code.reporterFacing && code.appliesTo(target)) code,
    ];
  }

  /// Whether a reporter may pick this reason for [target].
  bool appliesTo(ModerationTargetType target) {
    if (!reporterFacing) return false;
    if (target == ModerationTargetType.profile) {
      return this != unsafeMedia && this != misinformation;
    }
    return this != impersonation;
  }

  static ModerationReasonCode fromDb(Object? raw, {String field = 'reason'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// The one state-changing action a moderator can take.
enum ModerationActionType {
  dismiss(
    'dismiss',
    'Dismiss',
    'No action; close the reports.',
    StaffCapability.reportsReview,
  ),
  hide(
    'hide',
    'Hide',
    'Withhold the content from every reader.',
    StaffCapability.contentHide,
  ),
  restore(
    'restore',
    'Restore',
    'Publish the content again.',
    StaffCapability.contentHide,
  ),
  remove(
    'remove',
    'Remove',
    'Withhold the content and mark it removed.',
    StaffCapability.contentRemove,
  ),
  warn(
    'warn',
    'Warn',
    'Record a warning on the member.',
    StaffCapability.membersWarn,
  ),
  suspend(
    'suspend',
    'Suspend',
    'Block new posts/comments for 7 days.',
    StaffCapability.membersSuspend,
  );

  const ModerationActionType(
    this.dbValue,
    this.label,
    this.description,
    this.requiredCapability,
  );

  final String dbValue;
  final String label;
  final String description;

  /// Capability the database re-checks for this action.
  final StaffCapability requiredCapability;

  /// True when the action changes a post/comment visibility column.
  bool get actsOnContent => switch (this) {
    ModerationActionType.hide ||
    ModerationActionType.restore ||
    ModerationActionType.remove => true,
    _ => false,
  };

  /// True when the action records a member sanction.
  bool get actsOnMember => switch (this) {
    ModerationActionType.warn || ModerationActionType.suspend => true,
    _ => false,
  };

  /// Whether the server accepts this action for [target].
  bool appliesTo(ModerationTargetType target) {
    if (actsOnContent) return target != ModerationTargetType.profile;
    return true;
  }

  static ModerationActionType fromDb(Object? raw, {String field = 'action'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// Staff role. `ADMIN` implies every capability; `MODERATOR` needs explicit
/// rows in `public.staff_capabilities`.
enum StaffRole {
  admin('ADMIN', 'Administrator'),
  moderator('MODERATOR', 'Moderator');

  const StaffRole(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static StaffRole? fromDb(Object? raw, {String field = 'role'}) {
    if (raw == null) return null;
    return _parseEnum<StaffRole>(
      raw,
      values,
      (StaffRole v) => v.dbValue,
      field,
    );
  }
}

/// One named permission checked by the database on every RPC.
enum StaffCapability {
  reportsReview('reports_review', 'Review reports', 'review reports'),
  contentHide(
    'content_hide',
    'Hide or restore content',
    'hide or restore content',
  ),
  contentRemove('content_remove', 'Remove content', 'remove content'),
  membersWarn('members_warn', 'Warn members', 'warn members'),
  membersSuspend('members_suspend', 'Suspend members', 'suspend members'),
  auditRead('audit_read', 'Read the audit log', 'read the audit log'),
  rolesManage('roles_manage', 'Manage staff roles', 'manage staff roles'),
  settingsManage('settings_manage', 'Manage settings', 'manage settings');

  const StaffCapability(this.dbValue, this.label, this.verbPhrase);

  final String dbValue;

  /// Human capability name, e.g. `Review reports`.
  final String label;

  /// Sentence fragment, e.g. `review reports`.
  final String verbPhrase;

  static StaffCapability fromDb(Object? raw, {String field = 'capability'}) {
    return _parseEnum(raw, values, (v) => v.dbValue, field);
  }
}

/// The calling account's role and effective capabilities.
///
/// [role] is null for a normal account, which is what lets the console gate
/// show a neutral "not available" card without hinting that a panel exists.
class StaffIdentity {
  /// Null when the caller is not staff.
  final StaffRole? role;

  /// Capabilities reported by `my_staff_identity()`. ADMIN may legitimately
  /// arrive with an empty list: [can] still says yes for an administrator.
  final Set<StaffCapability> capabilities;

  const StaffIdentity({
    this.role,
    this.capabilities = const <StaffCapability>{},
  });

  /// A never-signed-in or ordinary account.
  static const StaffIdentity none = StaffIdentity();

  bool get isStaff => role != null;
  bool get isAdmin => role == StaffRole.admin;

  /// Mirrors `public.is_staff(text)`: ADMIN always passes.
  bool can(StaffCapability capability) =>
      isAdmin || capabilities.contains(capability);

  /// True when any action for [target] is available.
  bool canActOn(ModerationTargetType target) {
    for (final ModerationActionType action in ModerationActionType.values) {
      if (action.appliesTo(target) && can(action.requiredCapability)) {
        return true;
      }
    }
    return false;
  }

  factory StaffIdentity.fromJson(Map<String, dynamic> json) {
    final Object? rawRole = json['role'];
    final Object? rawCaps = json['capabilities'] ?? const <Object?>[];
    if (rawCaps is! List) {
      throw const FormatException('capabilities must be a list');
    }
    return StaffIdentity(
      role: StaffRole.fromDb(rawRole),
      capabilities: <StaffCapability>{
        for (final Object? raw in rawCaps)
          StaffCapability.fromDb(raw, field: 'capability'),
      },
    );
  }
}

/// One queue row: a case plus the facts the list needs, never evidence text.
class ModerationCase {
  final String id;
  final ModerationTargetType targetType;
  final String targetId;
  final ModerationCaseStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime lastReportAt;
  final int reportCount;
  final List<ModerationReasonCode> reasons;

  const ModerationCase({
    required this.id,
    required this.targetType,
    required this.targetId,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    required this.lastReportAt,
    required this.reportCount,
    this.reasons = const <ModerationReasonCode>[],
  });

  /// Short case reference for lists (`#a1b2c3d4`).
  String get shortId => id.length > 8 ? id.substring(0, 8) : id;

  /// Same case with a different lifecycle state (fake/service bookkeeping).
  ModerationCase copyWith({ModerationCaseStatus? status}) => ModerationCase(
    id: id,
    targetType: targetType,
    targetId: targetId,
    status: status ?? this.status,
    createdAt: createdAt,
    updatedAt: updatedAt,
    lastReportAt: lastReportAt,
    reportCount: reportCount,
    reasons: reasons,
  );

  factory ModerationCase.fromJson(Map<String, dynamic> json) {
    final Object? rawReasons = json['reasons'] ?? const <Object?>[];
    if (rawReasons is! List) {
      throw const FormatException('reasons must be a list');
    }
    return ModerationCase(
      id: _requireString(json, 'id'),
      targetType: ModerationTargetType.fromDb(json['target_type']),
      targetId: _requireString(json, 'target_id'),
      status: ModerationCaseStatus.fromDb(json['status']),
      createdAt: _requireDate(json, 'created_at'),
      updatedAt: _requireDate(json, 'updated_at'),
      lastReportAt: _requireDate(json, 'last_report_at'),
      reportCount: _requireInt(json, 'report_count'),
      reasons: <ModerationReasonCode>[
        for (final Object? raw in rawReasons) ModerationReasonCode.fromDb(raw),
      ],
    );
  }
}

/// One reporter's row inside a case detail.
class ModerationReport {
  final String id;

  /// Opaque reporter uuid. The console never loads contact data.
  final String reporterId;
  final ModerationReasonCode reason;
  final String? details;
  final ReportState state;
  final DateTime createdAt;

  const ModerationReport({
    required this.id,
    required this.reporterId,
    required this.reason,
    required this.state,
    required this.createdAt,
    this.details,
  });

  factory ModerationReport.fromJson(Map<String, dynamic> json) {
    return ModerationReport(
      id: _requireString(json, 'id'),
      reporterId: _requireString(json, 'reporter_id'),
      reason: ModerationReasonCode.fromDb(json['reason']),
      details: _optionalString(json['details']),
      state: ReportState.fromDb(json['state']),
      createdAt: _requireDate(json, 'created_at'),
    );
  }
}

/// One historical decision (read-only everywhere).
class ModerationAuditEntry {
  final String id;
  final String caseId;
  final String actorId;
  final ModerationActionType action;
  final ModerationTargetType targetType;
  final String targetId;
  final ModerationReasonCode reasonCode;
  final String? note;
  final Map<String, dynamic> beforeState;
  final Map<String, dynamic> afterState;
  final DateTime createdAt;

  const ModerationAuditEntry({
    required this.id,
    required this.caseId,
    required this.actorId,
    required this.action,
    required this.targetType,
    required this.targetId,
    required this.reasonCode,
    required this.beforeState,
    required this.afterState,
    required this.createdAt,
    this.note,
  });

  /// Visibility before the decision, when the entry recorded one.
  ContentVisibility? get beforeVisibility =>
      _optionalVisibility(beforeState['visibility']);

  /// Visibility after the decision, when the entry recorded one.
  ContentVisibility? get afterVisibility =>
      _optionalVisibility(afterState['visibility']);

  factory ModerationAuditEntry.fromJson(Map<String, dynamic> json) {
    return ModerationAuditEntry(
      id: _requireString(json, 'id'),
      caseId: _requireString(json, 'case_id'),
      actorId: _requireString(json, 'actor_id'),
      action: ModerationActionType.fromDb(json['action']),
      targetType: ModerationTargetType.fromDb(json['target_type']),
      targetId: _requireString(json, 'target_id'),
      reasonCode: ModerationReasonCode.fromDb(json['reason_code']),
      note: _optionalString(json['note']),
      beforeState: _requireMap(json, 'before_state'),
      afterState: _requireMap(json, 'after_state'),
      createdAt: _requireDate(json, 'created_at'),
    );
  }
}

/// Bounded evidence for the case target.
class ModerationTargetSnapshot {
  final ModerationTargetType targetType;
  final String targetId;

  /// Author/member uuid, null when the row vanished.
  final String? authorId;

  /// Public display name or handle; never email/phone/Telegram.
  final String? authorLabel;

  /// Server-truncated excerpt (<= 280 chars) or null for a profile.
  final String? body;

  /// True when the server truncated [body].
  final bool truncated;
  final ContentVisibility visibility;
  final DateTime? createdAt;

  const ModerationTargetSnapshot({
    required this.targetType,
    required this.targetId,
    required this.visibility,
    this.authorId,
    this.authorLabel,
    this.body,
    this.truncated = false,
    this.createdAt,
  });

  factory ModerationTargetSnapshot.fromJson(Map<String, dynamic> json) {
    return ModerationTargetSnapshot(
      targetType: ModerationTargetType.fromDb(json['target_type']),
      targetId: _requireString(json, 'target_id'),
      authorId: _optionalString(json['author_id']),
      authorLabel: _optionalString(json['author_label']),
      body: _optionalString(json['body']),
      truncated: json['truncated'] == true,
      visibility: ContentVisibility.fromDb(json['visibility']),
      createdAt: _optionalDate(json['created_at']),
    );
  }

  /// Same snapshot with a different visibility (fake bookkeeping).
  ModerationTargetSnapshot copyWith({ContentVisibility? visibility}) {
    return ModerationTargetSnapshot(
      targetType: targetType,
      targetId: targetId,
      visibility: visibility ?? this.visibility,
      authorId: authorId,
      authorLabel: authorLabel,
      body: body,
      truncated: truncated,
      createdAt: createdAt,
    );
  }
}

/// One sanction still in effect (or historical) on the target member.
class ModerationSanction {
  final String id;
  final String kind;
  final ModerationReasonCode reasonCode;
  final String? note;
  final DateTime createdAt;
  final DateTime? expiresAt;

  const ModerationSanction({
    required this.id,
    required this.kind,
    required this.reasonCode,
    required this.createdAt,
    this.note,
    this.expiresAt,
  });

  bool get isSuspension => kind == 'suspension';

  factory ModerationSanction.fromJson(Map<String, dynamic> json) {
    return ModerationSanction(
      id: _requireString(json, 'id'),
      kind: _requireString(json, 'kind'),
      reasonCode: ModerationReasonCode.fromDb(json['reason_code']),
      note: _optionalString(json['note']),
      createdAt: _requireDate(json, 'created_at'),
      expiresAt: _optionalDate(json['expires_at']),
    );
  }
}

/// Everything the case screen renders, already bounded by the server.
class ModerationCaseDetail {
  final ModerationCase moderationCase;
  final ModerationTargetSnapshot target;
  final List<ModerationReport> reports;
  final List<ModerationAuditEntry> actions;
  final List<ModerationSanction> sanctions;

  const ModerationCaseDetail({
    required this.moderationCase,
    required this.target,
    this.reports = const <ModerationReport>[],
    this.actions = const <ModerationAuditEntry>[],
    this.sanctions = const <ModerationSanction>[],
  });

  factory ModerationCaseDetail.fromJson(Map<String, dynamic> json) {
    return ModerationCaseDetail(
      moderationCase: ModerationCase.fromJson(_requireMap(json, 'case')),
      target: ModerationTargetSnapshot.fromJson(_requireMap(json, 'target')),
      reports: _parseList(json['reports'], ModerationReport.fromJson),
      actions: _parseList(json['actions'], ModerationAuditEntry.fromJson),
      sanctions: _parseList(json['sanctions'], ModerationSanction.fromJson),
    );
  }
}

/// One keyset page of the queue.
class ModerationQueuePage {
  final List<ModerationCase> items;

  /// Cases matching the status filter, ignoring the target-type filter.
  final int total;

  /// Counts per target type for the status filter (the overview split).
  final Map<ModerationTargetType, int> byType;

  /// Opaque cursor for the next page; null on the last page.
  final String? nextCursor;

  const ModerationQueuePage({
    required this.items,
    required this.total,
    this.byType = const <ModerationTargetType, int>{},
    this.nextCursor,
  });

  static const ModerationQueuePage empty = ModerationQueuePage(
    items: <ModerationCase>[],
    total: 0,
  );

  factory ModerationQueuePage.fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic> rawByType = (json['by_type'] is Map)
        ? Map<String, dynamic>.from(json['by_type'] as Map)
        : <String, dynamic>{};
    return ModerationQueuePage(
      items: _parseList(json['items'], ModerationCase.fromJson),
      total: _requireInt(json, 'total'),
      byType: <ModerationTargetType, int>{
        for (final ModerationTargetType type in ModerationTargetType.values)
          if (rawByType[type.dbValue] != null)
            type: _asInt(rawByType[type.dbValue], type.dbValue),
      },
      nextCursor: _optionalString(json['next_cursor']),
    );
  }
}

/// One keyset page of the audit log.
class ModerationAuditPage {
  final List<ModerationAuditEntry> items;
  final int total;
  final String? nextCursor;

  const ModerationAuditPage({
    required this.items,
    required this.total,
    this.nextCursor,
  });

  factory ModerationAuditPage.fromJson(Map<String, dynamic> json) {
    return ModerationAuditPage(
      items: _parseList(json['items'], ModerationAuditEntry.fromJson),
      total: _requireInt(json, 'total'),
      nextCursor: _optionalString(json['next_cursor']),
    );
  }
}

/// Result of one decision, as returned by `moderation_decide`.
class ModerationDecision {
  final String caseId;
  final ModerationActionType action;
  final ModerationCaseStatus status;
  final ContentVisibility visibility;
  final DateTime? expiresAt;

  const ModerationDecision({
    required this.caseId,
    required this.action,
    required this.status,
    required this.visibility,
    this.expiresAt,
  });

  factory ModerationDecision.fromJson(Map<String, dynamic> json) {
    return ModerationDecision(
      caseId: _requireString(json, 'case_id'),
      action: ModerationActionType.fromDb(json['action']),
      status: ModerationCaseStatus.fromDb(json['status']),
      visibility: ContentVisibility.fromDb(json['visibility']),
      expiresAt: _optionalDate(json['expires_at']),
    );
  }
}

/// A reporter's own receipt. Deliberately has no reviewer, note or case field:
/// the server never returns one, and this model cannot be talked into holding
/// one by an extra payload key.
class ReportReceipt {
  final ModerationTargetType targetType;
  final String targetId;
  final ModerationReasonCode reason;
  final DateTime createdAt;
  final ReportState state;

  /// Null only when the case row was removed by owner maintenance
  /// (`moderation_reports.case_id` is nullable for exactly that reason).
  final ModerationCaseStatus? caseStatus;

  const ReportReceipt({
    required this.targetType,
    required this.targetId,
    required this.reason,
    required this.createdAt,
    required this.state,
    required this.caseStatus,
  });

  /// What the reporter is told, in one sentence.
  String get statusLine => switch (caseStatus) {
    ModerationCaseStatus.open => 'Waiting for review',
    ModerationCaseStatus.underReview => 'Being reviewed',
    ModerationCaseStatus.actioned => 'Reviewed and actioned',
    ModerationCaseStatus.dismissed => 'Reviewed, no action needed',
    null => 'Status unavailable',
  };

  factory ReportReceipt.fromJson(Map<String, dynamic> json) {
    final Object? rawStatus = json['case_status'];
    return ReportReceipt(
      targetType: ModerationTargetType.fromDb(json['target_type']),
      targetId: _requireString(json, 'target_id'),
      reason: ModerationReasonCode.fromDb(json['reason']),
      createdAt: _requireDate(json, 'created_at'),
      state: ReportState.fromDb(json['state']),
      caseStatus: rawStatus == null
          ? null
          : ModerationCaseStatus.fromDb(rawStatus, field: 'case_status'),
    );
  }
}

/// One account the caller has blocked.
class BlockedUser {
  final String userId;
  final String? displayName;
  final String? username;
  final DateTime blockedAt;

  const BlockedUser({
    required this.userId,
    required this.blockedAt,
    this.displayName,
    this.username,
  });

  /// Public label, never contact data.
  String get label {
    final String? name = displayName;
    if (name != null && name.trim().isNotEmpty) return name.trim();
    final String? handle = username;
    if (handle != null && handle.trim().isNotEmpty) return '@$handle';
    return 'Traveller';
  }

  factory BlockedUser.fromJson(Map<String, dynamic> json) {
    return BlockedUser(
      userId: _requireString(json, 'user_id'),
      displayName: _optionalString(json['display_name']),
      username: _optionalString(json['username']),
      blockedAt: _requireDate(json, 'blocked_at'),
    );
  }
}

/// Console overview: what is waiting and what happened recently.
class ModerationOverview {
  final int openTotal;
  final Map<ModerationTargetType, int> openByType;
  final List<ModerationAuditEntry> recentActions;

  /// False when the signed-in staff account cannot read the audit log, so the
  /// screen says so instead of rendering an empty log as "no actions".
  final bool auditAvailable;

  const ModerationOverview({
    required this.openTotal,
    this.openByType = const <ModerationTargetType, int>{},
    this.recentActions = const <ModerationAuditEntry>[],
    this.auditAvailable = true,
  });

  int countFor(ModerationTargetType type) => openByType[type] ?? 0;
}

/// Optional queue filters (null means "any").
class ModerationQueueFilter {
  final ModerationCaseStatus? status;
  final ModerationTargetType? targetType;

  const ModerationQueueFilter({this.status, this.targetType});

  static const ModerationQueueFilter openOnly = ModerationQueueFilter(
    status: ModerationCaseStatus.open,
  );

  ModerationQueueFilter withStatus(ModerationCaseStatus? next) =>
      ModerationQueueFilter(status: next, targetType: targetType);

  ModerationQueueFilter withTargetType(ModerationTargetType? next) =>
      ModerationQueueFilter(status: status, targetType: next);
}

/// A genuine, already-mapped moderation failure.
///
/// [code] is the server's public code; [message] is the sentence a screen may
/// show. Unknown codes keep a neutral sentence and the code stays on
/// [toString] for logs — a raw SQL message never reaches the UI.
class ModerationException implements Exception {
  final String code;

  const ModerationException(this.code);

  String get message {
    switch (code) {
      case 'FORBIDDEN':
        return 'Your role does not allow this action.';
      case 'UNAUTHENTICATED':
        return 'Sign in again to continue.';
      case 'LAST_ADMIN_PROTECTED':
        return 'The last administrator cannot be removed or demoted.';
      case 'SELF_MODERATION':
        return 'You cannot moderate your own content.';
      case 'SELF_REPORT':
        return 'You cannot report your own content.';
      case 'TARGET_NOT_SUPPORTED':
        return 'That action does not apply to this kind of target.';
      case 'NOTHING_TO_RESTORE':
        return 'This content is already visible.';
      case 'CASE_CLOSED':
        return 'This case is already closed.';
      case 'CASE_NOT_FOUND':
      case 'TARGET_NOT_FOUND':
        return 'That record is no longer available.';
      case 'USER_NOT_FOUND':
        return 'That account is not available.';
      case 'RATE_LIMITED':
        return 'Too many reports just now. Try again later.';
      case 'NOTE_TOO_LONG':
      case 'DETAILS_TOO_LONG':
        return 'Keep the note under 500 characters.';
      case 'INVALID_REASON':
        return 'Pick a reason for this report.';
      case 'INVALID_ACTION':
      case 'INVALID_STATUS':
      case 'INVALID_TARGET_TYPE':
      case 'INVALID_TARGET':
      case 'INVALID_CURSOR':
      case 'INVALID_FILTER':
        return 'That request was not valid.';
      case 'INVALID_BLOCK_TARGET':
        return 'You cannot block that account.';
      case 'BLOCK_LIMIT_REACHED':
        return 'You have reached the block limit.';
      case 'VISIBILITY_STAFF_ONLY':
        return 'Only staff can change visibility.';
      default:
        return 'That action could not be completed.';
    }
  }

  @override
  String toString() => 'ModerationException($code)';
}

// ---------------------------------------------------------------------------
// Parsing helpers
// ---------------------------------------------------------------------------

T _parseEnum<T>(
  Object? raw,
  List<T> values,
  String Function(T) dbValue,
  String field,
) {
  if (raw is! String || raw.isEmpty) {
    throw FormatException('Missing $field');
  }
  for (final T value in values) {
    if (dbValue(value) == raw) return value;
  }
  throw FormatException('Unknown $field "$raw"');
}

String _requireString(Map<String, dynamic> json, String key) {
  final Object? raw = json[key];
  if (raw is! String || raw.isEmpty) {
    throw FormatException('Missing $key');
  }
  return raw;
}

String? _optionalString(Object? raw) {
  if (raw == null) return null;
  if (raw is! String) throw const FormatException('Expected text');
  return raw;
}

int _requireInt(Map<String, dynamic> json, String key) =>
    _asInt(json[key], key);

int _asInt(Object? raw, String field) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  throw FormatException('Missing $field');
}

DateTime _requireDate(Map<String, dynamic> json, String key) {
  final DateTime? parsed = _optionalDate(json[key]);
  if (parsed == null) throw FormatException('Missing $key');
  return parsed;
}

DateTime? _optionalDate(Object? raw) {
  if (raw == null) return null;
  if (raw is! String || raw.isEmpty) {
    throw const FormatException('Expected an ISO-8601 timestamp');
  }
  final DateTime? parsed = DateTime.tryParse(raw);
  if (parsed == null) {
    throw const FormatException('Expected an ISO-8601 timestamp');
  }
  return parsed;
}

Map<String, dynamic> _requireMap(Map<String, dynamic> json, String key) {
  final Object? raw = json[key];
  if (raw is! Map) throw FormatException('Missing $key');
  return Map<String, dynamic>.from(raw);
}

List<T> _parseList<T>(Object? raw, T Function(Map<String, dynamic>) parse) {
  if (raw == null) return <T>[];
  if (raw is! List) throw const FormatException('Expected a list');
  return <T>[
    for (final Object? item in raw)
      if (item is Map)
        parse(Map<String, dynamic>.from(item))
      else
        throw const FormatException('Expected an object'),
  ];
}

ContentVisibility? _optionalVisibility(Object? raw) {
  if (raw == null) return null;
  if (raw is! String) return null;
  for (final ContentVisibility value in ContentVisibility.values) {
    if (value.dbValue == raw) return value;
  }
  return null;
}
