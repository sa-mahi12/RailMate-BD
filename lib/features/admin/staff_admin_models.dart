/// P44 - strict models for staff administration.
///
/// Pure Dart. Every parser rejects a missing or unknown value instead of
/// inventing a default, so a client can never render a role it does not
/// understand. The server remains the authority: these models only describe
/// what `staff_admin_*` returned.
library;

import '../moderation/moderation_models.dart';

/// One account with a staff role, as returned by `staff_admin_list()`.
class StaffMember {
  final String userId;
  final StaffRole role;
  final String? username;
  final String? displayName;
  final DateTime? grantedAt;

  /// True when this row is the signed-in caller (server-computed).
  final bool isSelf;

  final Set<StaffCapability> capabilities;

  const StaffMember({
    required this.userId,
    required this.role,
    this.username,
    this.displayName,
    this.grantedAt,
    this.isSelf = false,
    this.capabilities = const <StaffCapability>{},
  });

  /// Display label: display name, then username, then a short id.
  String get label {
    final String? name = displayName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final String? handle = username?.trim();
    if (handle != null && handle.isNotEmpty) return handle;
    return userId.length <= 8 ? userId : userId.substring(0, 8);
  }

  factory StaffMember.fromJson(Map<String, dynamic> json) {
    final Object? rawCaps = json['capabilities'] ?? const <Object?>[];
    if (rawCaps is! List) {
      throw const FormatException('capabilities must be a list');
    }
    return StaffMember(
      userId: _requireString(json, 'user_id'),
      role: _requireRole(json['role']),
      username: _optionalString(json['username']),
      displayName: _optionalString(json['display_name']),
      grantedAt: _optionalDate(json['granted_at']),
      isSelf: json['is_self'] == true,
      capabilities: <StaffCapability>{
        for (final Object? raw in rawCaps)
          StaffCapability.fromDb(raw, field: 'capability'),
      },
    );
  }
}

/// One account returned by `staff_admin_search(text)`.
class StaffCandidate {
  final String userId;
  final String? username;
  final String? displayName;

  /// Existing role, or null for a normal account.
  final StaffRole? role;

  const StaffCandidate({
    required this.userId,
    this.username,
    this.displayName,
    this.role,
  });

  String get label {
    final String? name = displayName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final String? handle = username?.trim();
    if (handle != null && handle.isNotEmpty) return handle;
    return userId.length <= 8 ? userId : userId.substring(0, 8);
  }

  factory StaffCandidate.fromJson(Map<String, dynamic> json) {
    return StaffCandidate(
      userId: _requireString(json, 'user_id'),
      username: _optionalString(json['username']),
      displayName: _optionalString(json['display_name']),
      role: StaffRole.fromDb(json['role']),
    );
  }
}

/// What a `staff_role_audit` row records.
enum StaffRoleAction {
  grant('grant', 'Role granted'),
  revoke('revoke', 'Role revoked'),
  capabilityOn('capability_on', 'Capability granted'),
  capabilityOff('capability_off', 'Capability removed');

  const StaffRoleAction(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static StaffRoleAction fromDb(Object? raw) {
    for (final StaffRoleAction value in values) {
      if (value.dbValue == raw) return value;
    }
    throw const FormatException('Unknown staff role action');
  }
}

/// One append-only staff role history row.
class StaffRoleAuditEntry {
  final String id;
  final StaffRoleAction action;
  final StaffRole? roleBefore;
  final StaffRole? roleAfter;
  final StaffCapability? capability;
  final DateTime? createdAt;
  final String actor;
  final String target;

  const StaffRoleAuditEntry({
    required this.id,
    required this.action,
    this.roleBefore,
    this.roleAfter,
    this.capability,
    this.createdAt,
    required this.actor,
    required this.target,
  });

  factory StaffRoleAuditEntry.fromJson(Map<String, dynamic> json) {
    final Object? rawCapability = json['capability'];
    return StaffRoleAuditEntry(
      id: _requireString(json, 'id'),
      action: StaffRoleAction.fromDb(json['action']),
      roleBefore: StaffRole.fromDb(json['role_before']),
      roleAfter: StaffRole.fromDb(json['role_after']),
      capability: rawCapability == null
          ? null
          : StaffCapability.fromDb(rawCapability, field: 'capability'),
      createdAt: _optionalDate(json['created_at']),
      actor: _optionalString(json['actor']) ?? 'unknown',
      target: _optionalString(json['target']) ?? 'unknown',
    );
  }
}

/// Capabilities an ADMIN may hand to a MODERATOR.
///
/// `roles_manage` and `settings_manage` are deliberately absent: the server
/// rejects them with `INVALID_CAPABILITY`, so the UI never offers them.
const List<StaffCapability> kGrantableStaffCapabilities = <StaffCapability>[
  StaffCapability.reportsReview,
  StaffCapability.contentHide,
  StaffCapability.contentRemove,
  StaffCapability.membersWarn,
  StaffCapability.membersSuspend,
  StaffCapability.auditRead,
];

String _requireString(Map<String, dynamic> json, String key) {
  final Object? raw = json[key];
  if (raw is String && raw.isNotEmpty) return raw;
  throw FormatException('Missing $key');
}

String? _optionalString(Object? raw) {
  if (raw == null) return null;
  if (raw is! String) throw FormatException('Expected text');
  final String trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

DateTime? _optionalDate(Object? raw) {
  if (raw == null) return null;
  if (raw is! String) throw const FormatException('Expected a timestamp');
  return DateTime.tryParse(raw);
}

StaffRole _requireRole(Object? raw) {
  final StaffRole? role = StaffRole.fromDb(raw);
  if (role == null) throw const FormatException('Missing role');
  return role;
}
