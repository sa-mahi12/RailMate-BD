/// P43 — the narrow moderation API used by the console and safety surfaces.
///
/// One interface, one hosted implementation and one in-memory fake. The
/// implementation talks only to the ten SECURITY DEFINER RPCs documented in
/// `20261126000003_p43_moderation_console.sql`; it never selects, inserts,
/// updates or deletes a moderation table directly, and it never holds a
/// service-role key (the app only ever has the publishable key that
/// `Supabase.initialize` already installed).
///
/// There is deliberately no `updateAudit` / `deleteAudit` method: the audit
/// trail is append-only in the database, and the client surface must make an
/// accidental edit impossible to write rather than merely discouraged.
library;

import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestException, SupabaseClient;

import 'moderation_models.dart';

export 'moderation_models.dart';

/// One RPC call, so the hosted implementation is testable without a socket.
typedef ModerationRpc = Future<Object?> Function(
  String function,
  Map<String, Object?> params,
);

/// Everything the console, the safety widgets and the report dialog need.
abstract class ModerationService {
  /// Role and effective capabilities of the signed-in account.
  Future<StaffIdentity> myIdentity();

  /// Open-case counts plus a bounded slice of recent decisions.
  Future<ModerationOverview> loadOverview({required StaffIdentity identity});

  /// One keyset page of cases.
  Future<ModerationQueuePage> queue({
    ModerationQueueFilter filter = const ModerationQueueFilter(),
    String? cursor,
    int limit = 25,
  });

  /// Bounded evidence for one case.
  Future<ModerationCaseDetail> caseDetail(String caseId);

  /// The only state-changing call. Writes one audit row server-side.
  Future<ModerationDecision> decide({
    required String caseId,
    required ModerationActionType action,
    required ModerationReasonCode reasonCode,
    String? note,
  });

  /// Read-only audit page.
  Future<ModerationAuditPage> audit({String? cursor, int limit = 25});

  /// The signed-in reporter's own receipts (status only).
  Future<List<ReportReceipt>> myReportReceipts();

  /// Files one report through the unified queue.
  Future<void> submitReport({
    required ModerationTargetType targetType,
    required String targetId,
    required ModerationReasonCode reason,
    String? details,
  });

  /// Blocks one account (one-way, never announced).
  Future<void> blockUser(String userId);

  /// Removes one of this account's blocks.
  Future<void> unblockUser(String userId);

  /// This account's own block list.
  Future<List<BlockedUser>> myBlocks();
}

/// Hosted implementation over the P43 RPCs.
class SupabaseModerationService implements ModerationService {
  /// Builds the default transport from the app's publishable client.
  SupabaseModerationService(SupabaseClient client)
    : _rpc = ((String function, Map<String, Object?> params) async {
        return client.rpc(function, params: params);
      });

  /// Test seam: inject a recording transport instead of a socket.
  SupabaseModerationService.withRpc(this._rpc);

  final ModerationRpc _rpc;

  // ---------------------------------------------------------------- identity

  @override
  Future<StaffIdentity> myIdentity() async {
    final Map<String, dynamic> json = _asMap(
      await _call('my_staff_identity', const <String, Object?>{}),
    );
    return StaffIdentity.fromJson(json);
  }

  @override
  Future<ModerationOverview> loadOverview({
    required StaffIdentity identity,
  }) async {
    final ModerationQueuePage open = await queue(
      filter: const ModerationQueueFilter(status: ModerationCaseStatus.open),
      limit: 1,
    );
    final bool auditAvailable = identity.can(StaffCapability.auditRead);
    ModerationAuditPage? recent;
    if (auditAvailable) {
      recent = await audit(limit: 5);
    }
    return ModerationOverview(
      openTotal: open.total,
      openByType: open.byType,
      recentActions: recent?.items ?? const <ModerationAuditEntry>[],
      auditAvailable: auditAvailable,
    );
  }

  // ------------------------------------------------------------------- queue

  @override
  Future<ModerationQueuePage> queue({
    ModerationQueueFilter filter = const ModerationQueueFilter(),
    String? cursor,
    int limit = 25,
  }) async {
    final Map<String, dynamic> json = _asMap(
      await _call('moderation_queue', <String, Object?>{
        'p_status': filter.status?.dbValue,
        'p_target_type': filter.targetType?.dbValue,
        'p_cursor': cursor,
        'p_limit': limit,
      }),
    );
    return ModerationQueuePage.fromJson(json);
  }

  @override
  Future<ModerationCaseDetail> caseDetail(String caseId) async {
    final Map<String, dynamic> json = _asMap(
      await _call('moderation_case', <String, Object?>{'p_case_id': caseId}),
    );
    return ModerationCaseDetail.fromJson(json);
  }

  @override
  Future<ModerationDecision> decide({
    required String caseId,
    required ModerationActionType action,
    required ModerationReasonCode reasonCode,
    String? note,
  }) async {
    final String? trimmed = note?.trim();
    final Map<String, dynamic> json = _asMap(
      await _call('moderation_decide', <String, Object?>{
        'p_case_id': caseId,
        'p_action': action.dbValue,
        'p_reason_code': reasonCode.dbValue,
        'p_note': (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      }),
    );
    return ModerationDecision.fromJson(json);
  }

  @override
  Future<ModerationAuditPage> audit({String? cursor, int limit = 25}) async {
    final Map<String, dynamic> json = _asMap(
      await _call('moderation_audit', <String, Object?>{
        'p_cursor': cursor,
        'p_limit': limit,
      }),
    );
    return ModerationAuditPage.fromJson(json);
  }

  // ---------------------------------------------------------------- reporting

  @override
  Future<List<ReportReceipt>> myReportReceipts() async {
    final Object? raw = await _call(
      'my_report_receipts',
      const <String, Object?>{},
    );
    return _parseArray(raw, ReportReceipt.fromJson);
  }

  @override
  Future<void> submitReport({
    required ModerationTargetType targetType,
    required String targetId,
    required ModerationReasonCode reason,
    String? details,
  }) async {
    final String? trimmed = details?.trim();
    await _call('submit_report', <String, Object?>{
      'p_target_type': targetType.dbValue,
      'p_target_id': targetId,
      'p_reason': reason.dbValue,
      'p_details': (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    });
  }

  // ------------------------------------------------------------------- blocks

  @override
  Future<void> blockUser(String userId) async {
    await _call('block_user', <String, Object?>{'p_user_id': userId});
  }

  @override
  Future<void> unblockUser(String userId) async {
    await _call('unblock_user', <String, Object?>{'p_user_id': userId});
  }

  @override
  Future<List<BlockedUser>> myBlocks() async {
    final Object? raw = await _call('my_blocks', const <String, Object?>{});
    return _parseArray(raw, BlockedUser.fromJson);
  }

  // ---------------------------------------------------------------- transport

  Future<Object?> _call(String function, Map<String, Object?> params) async {
    try {
      return await _rpc(function, params);
    } on ModerationException {
      rethrow;
    } catch (error) {
      throw _mapError(error);
    }
  }

  /// Maps a transport failure to an honest public code. A raw Postgres or
  /// network message never reaches a screen.
  ModerationException _mapError(Object error) {
    if (error is PostgrestException) {
      final String raw = error.message.trim();
      if (RegExp(r'^[A-Z][A-Z_]{2,}$').hasMatch(raw)) {
        return ModerationException(raw);
      }
      if (error.code == '401') {
        return const ModerationException('UNAUTHENTICATED');
      }
      if (error.code == '403') {
        return const ModerationException('FORBIDDEN');
      }
    }
    return const ModerationException('UNKNOWN');
  }

  Map<String, dynamic> _asMap(Object? raw) {
    if (raw is Map) return Map<String, dynamic>.from(raw);
    throw const FormatException('Expected one object from the server');
  }

  List<T> _parseArray<T>(Object? raw, T Function(Map<String, dynamic>) parse) {
    if (raw is! List) {
      throw const FormatException('Expected a list from the server');
    }
    return <T>[
      for (final Object? item in raw)
        if (item is Map)
          parse(Map<String, dynamic>.from(item))
        else
          throw const FormatException('Expected an object'),
    ];
  }
}
