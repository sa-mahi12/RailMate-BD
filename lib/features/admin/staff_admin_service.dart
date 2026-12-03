/// P44 - transport for the staff administration RPCs.
///
/// Every method is a thin wrapper over one SECURITY DEFINER function that
/// re-checks `is_staff('roles_manage')` on the server. The client never writes
/// `staff_roles` / `staff_capabilities` directly: those tables have no client
/// grants.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../moderation/moderation_models.dart';
import 'staff_admin_models.dart';

/// A transport failure reduced to an honest public code.
class StaffAdminException implements Exception {
  final String code;

  const StaffAdminException(this.code);

  @override
  String toString() => 'StaffAdminException($code)';
}

/// Seam used by tests and by the hosted implementation.
typedef StaffAdminRpc = Future<Object?> Function(
  String function,
  Map<String, Object?> params,
);

abstract class StaffAdminService {
  /// Every account with a staff role, plus effective capabilities.
  Future<List<StaffMember>> members();

  /// Up to ten accounts matching a username or display name (no emails).
  Future<List<StaffCandidate>> search(String query);

  /// Grants or changes a role. A change resets capabilities server-side.
  Future<void> grantRole({required String userId, required StaffRole role});

  /// Removes a role. The last ADMIN cannot be removed (server trigger).
  Future<void> revokeRole(String userId);

  /// Grants or removes one capability on a MODERATOR.
  Future<void> setCapability({
    required String userId,
    required StaffCapability capability,
    required bool enabled,
  });

  /// Newest-first append-only role history.
  Future<List<StaffRoleAuditEntry>> audit({int limit = 50});
}

class SupabaseStaffAdminService implements StaffAdminService {
  SupabaseStaffAdminService(SupabaseClient client)
    : _rpc = ((String function, Map<String, Object?> params) async {
        return client.rpc(function, params: params);
      });

  SupabaseStaffAdminService.withRpc(this._rpc);

  final StaffAdminRpc _rpc;

  @override
  Future<List<StaffMember>> members() async {
    return _parseArray(
      await _call('staff_admin_list', const <String, Object?>{}),
      StaffMember.fromJson,
    );
  }

  @override
  Future<List<StaffCandidate>> search(String query) async {
    final String trimmed = query.trim();
    if (trimmed.length < 2) return const <StaffCandidate>[];
    return _parseArray(
      await _call('staff_admin_search', <String, Object?>{'p_query': trimmed}),
      StaffCandidate.fromJson,
    );
  }

  @override
  Future<void> grantRole({
    required String userId,
    required StaffRole role,
  }) async {
    await _call('staff_grant_role', <String, Object?>{
      'p_user_id': userId,
      'p_role': role.dbValue,
    });
  }

  @override
  Future<void> revokeRole(String userId) async {
    await _call('staff_revoke_role', <String, Object?>{'p_user_id': userId});
  }

  @override
  Future<void> setCapability({
    required String userId,
    required StaffCapability capability,
    required bool enabled,
  }) async {
    await _call('staff_set_capability', <String, Object?>{
      'p_user_id': userId,
      'p_capability': capability.dbValue,
      'p_enabled': enabled,
    });
  }

  @override
  Future<List<StaffRoleAuditEntry>> audit({int limit = 50}) async {
    return _parseArray(
      await _call('staff_admin_audit', <String, Object?>{'p_limit': limit}),
      StaffRoleAuditEntry.fromJson,
    );
  }

  Future<Object?> _call(String function, Map<String, Object?> params) async {
    try {
      return await _rpc(function, params);
    } on StaffAdminException {
      rethrow;
    } catch (error) {
      throw _mapError(error);
    }
  }

  StaffAdminException _mapError(Object error) {
    if (error is PostgrestException) {
      final String raw = error.message.trim();
      if (RegExp(r'^[A-Z][A-Z_]{2,}$').hasMatch(raw)) {
        return StaffAdminException(raw);
      }
      if (error.code == '401') {
        return const StaffAdminException('UNAUTHENTICATED');
      }
      if (error.code == '403') {
        return const StaffAdminException('FORBIDDEN');
      }
    }
    return const StaffAdminException('UNKNOWN');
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
