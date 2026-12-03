/// P44 - in-app staff administration.
///
/// One screen, three jobs: see who is staff, change roles and capabilities,
/// and read the append-only role history. The screen is reachable only through
/// [StaffGate] and additionally requires `roles_manage`; every call is
/// re-authorised by the server, so a stale client cannot escalate.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import '../moderation/moderation_format.dart';
import '../moderation/moderation_notices.dart';
import '../moderation/moderation_service.dart';
import '../moderation/staff_gate.dart';
import 'staff_admin_models.dart';
import 'staff_admin_service.dart';

class StaffAdminScreen extends StatelessWidget {
  /// Identity source (the same service the moderation console uses).
  final ModerationService identityService;

  /// Role/capability transport.
  final StaffAdminService service;

  const StaffAdminScreen({
    super.key,
    required this.identityService,
    required this.service,
  });

  @override
  Widget build(BuildContext context) {
    return StaffGate(
      service: identityService,
      title: 'Staff & roles',
      builder: (BuildContext context, StaffIdentity identity, _) {
        if (!identity.can(StaffCapability.rolesManage)) {
          return const RoleUnavailableState(
            title: 'Staff roles are not part of your role',
            capabilityLabel: 'Manage staff roles',
            actionLabel: 'manage staff roles',
            icon: Icons.admin_panel_settings_outlined,
          );
        }
        return _StaffAdminBody(service: service);
      },
    );
  }
}

class _StaffAdminBody extends StatefulWidget {
  final StaffAdminService service;

  const _StaffAdminBody({required this.service});

  @override
  State<_StaffAdminBody> createState() => _StaffAdminBodyState();
}

class _StaffAdminBodyState extends State<_StaffAdminBody> {
  final TextEditingController _search = TextEditingController();
  List<StaffMember> _members = const <StaffMember>[];
  List<StaffRoleAuditEntry> _audit = const <StaffRoleAuditEntry>[];
  List<StaffCandidate> _candidates = const <StaffCandidate>[];
  bool _loading = true;
  bool _searching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _fetch();
  }

  /// Reloads without flashing the skeleton (used after a mutation).
  Future<void> _refresh() => _fetch();

  Future<void> _fetch() async {
    try {
      final List<StaffMember> members = await widget.service.members();
      final List<StaffRoleAuditEntry> audit = await widget.service.audit();
      if (!mounted) return;
      setState(() {
        _members = members;
        _audit = audit;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = _message(error);
        _loading = false;
      });
    }
  }

  /// Runs one mutation, then reloads. Returns false when the server refused,
  /// so a caller can avoid acting on a change that never happened.
  Future<bool> _run(
    Future<void> Function() action, {
    bool refresh = true,
  }) async {
    try {
      await action();
      if (!mounted) return true;
      if (refresh) await _refresh();
      return true;
    } catch (error) {
      if (!mounted) return false;
      final String message = _message(error);

      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
      return false;
    }
  }

  String _message(Object error) {
    final String code = error is StaffAdminException
        ? error.code
        : error is FormatException
        ? 'UNEXPECTED'
        : 'UNKNOWN';
    return switch (code) {
      'FORBIDDEN' => "Your role can't change staff roles.",
      'UNAUTHENTICATED' => 'Your session ended. Sign in again.',
      'LAST_ADMIN_PROTECTED' =>
        'At least one administrator must stay. Grant ADMIN to another '
            'account first.',
      'INVALID_ROLE' => 'That role is not recognised.',
      'INVALID_CAPABILITY' => "That capability can't be granted.",
      'ADMIN_HAS_ALL_CAPABILITIES' =>
        'Administrators already have every capability.',
      'NOT_STAFF' => 'That account is not staff.',
      'UNKNOWN_USER' => 'That account no longer exists.',
      'UNEXPECTED' => 'The server returned something unexpected.',
      _ => "That change didn't go through. Try again.",
    };
  }

  Future<void> _searchChanged(String raw) async {
    final String query = raw.trim();
    if (query.length < 2) {
      setState(() {
        _candidates = const <StaffCandidate>[];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    try {
      final List<StaffCandidate> found = await widget.service.search(query);
      if (!mounted || _search.text.trim() != query) return;
      setState(() {
        _candidates = found;
        _searching = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _candidates = const <StaffCandidate>[];
        _searching = false;
      });
    }
  }

  Future<void> _pickRole(StaffCandidate candidate) async {
    final StaffRole? role = await showDialog<StaffRole>(
      context: context,
      builder: (BuildContext dialog) => SimpleDialog(
        title: Text('Role for ${candidate.label}'),
        children: <Widget>[
          for (final StaffRole value in StaffRole.values)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialog).pop(value),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(value.label),
                subtitle: Text(
                  value == StaffRole.admin
                      ? 'Every capability, including staff roles.'
                      : 'Only the capabilities you grant below.',
                ),
              ),
            ),
        ],
      ),
    );
    if (role == null || !mounted) return;
    final bool granted = await _run(
      () => widget.service.grantRole(userId: candidate.userId, role: role),
    );
    if (!granted || !mounted) return;
    _search.clear();
    setState(() => _candidates = const <StaffCandidate>[]);
  }

  Future<void> _confirmRevoke(StaffMember member) async {
    final bool ok = await _confirm(
      title: 'Remove ${member.label}?',
      message: member.isSelf
          ? 'You will lose access to staff tools immediately.'
          : 'They lose every staff capability immediately.',
      confirmLabel: 'Remove role',
    );
    if (!ok || !mounted) return;
    final bool revoked = await _run(
      () => widget.service.revokeRole(member.userId),
      refresh: !member.isSelf,
    );
    if (!revoked || !mounted || !member.isSelf) return;
    // The account just lost `roles_manage`: leave the screen instead of
    // showing a permission error for a page it can no longer read.
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Your staff role was removed.')),
      );
    Navigator.of(context).maybePop();
  }

  Future<void> _changeRole(StaffMember member) async {
    final StaffRole? role = await showDialog<StaffRole>(
      context: context,
      builder: (BuildContext dialog) => SimpleDialog(
        title: Text('Change ${member.label}’s role'),
        children: <Widget>[
          for (final StaffRole value in StaffRole.values)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialog).pop(value),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(value.label),
                subtitle: Text(
                  value == StaffRole.admin
                      ? 'Every capability. Capabilities reset.'
                      : 'Capabilities reset; grant them again below.',
                ),
              ),
            ),
        ],
      ),
    );
    if (role == null || role == member.role || !mounted) return;
    await _run(
      () => widget.service.grantRole(userId: member.userId, role: role),
    );
  }

  Future<void> _openCapabilities(StaffMember member) async {
    if (member.role == StaffRole.admin) return;
    final Set<StaffCapability> current = <StaffCapability>{
      ...member.capabilities,
    };
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheet) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheet) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.page,
                  0,
                  AppSpacing.page,
                  AppSpacing.page,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Capabilities for ${member.label}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.s8),
                    for (final StaffCapability capability
                        in kGrantableStaffCapabilities)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(capability.label),
                        value: current.contains(capability),
                        onChanged: (bool enabled) async {
                          setSheet(() {
                            if (enabled) {
                              current.add(capability);
                            } else {
                              current.remove(capability);
                            }
                          });
                          await _run(
                            () => widget.service.setCapability(
                              userId: member.userId,
                              capability: capability,
                              enabled: enabled,
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final bool? result = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialog) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return result == true;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 3,
          semanticsLabel: 'Loading staff roles',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null) {
      return ErrorState(
        title: "Couldn't load staff roles",
        message: error,
        onRetry: _load,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          Text(
            '${_members.length} ${_members.length == 1 ? 'staff account' : 'staff accounts'}',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.secondaryText,
            ),
          ),
          const SizedBox(height: AppSpacing.s8),
          for (final StaffMember member in _members) _memberCard(member),
          const SizedBox(height: AppSpacing.s16),
          const Text(
            'Add a staff member',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s4),
          const Text(
            'Search by username or display name. Account emails are never '
            'shown.',
            style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
          ),
          const SizedBox(height: AppSpacing.s8),
          TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'At least two characters',
              suffixIcon: _searching
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : null,
            ),
            onChanged: _searchChanged,
          ),
          const SizedBox(height: AppSpacing.s8),
          for (final StaffCandidate candidate in _candidates)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(candidate.label),
              subtitle: Text(
                candidate.role == null
                    ? 'Not staff'
                    : 'Currently ${candidate.role!.label}',
              ),
              trailing: TextButton(
                onPressed: () => _pickRole(candidate),
                child: Text(candidate.role == null ? 'Add' : 'Change'),
              ),
            ),
          if (_candidates.isEmpty &&
              _search.text.trim().length >= 2 &&
              !_searching)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.s8),
              child: Text(
                'No matching account.',
                style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
              ),
            ),
          const SizedBox(height: AppSpacing.s16),
          const Text(
            'Recent role changes',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s4),
          if (_audit.isEmpty)
            const Text(
              'No role changes recorded yet.',
              style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
            )
          else
            for (final StaffRoleAuditEntry entry in _audit.take(10))
              _auditRow(entry),
        ],
      ),
    );
  }

  Widget _memberCard(StaffMember member) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.s8),
      padding: const EdgeInsets.all(AppSpacing.s12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadii.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            member.label,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (member.isSelf) ...<Widget>[
                          const SizedBox(width: AppSpacing.s4),
                          const ModerationChip(label: 'You'),
                        ],
                      ],
                    ),
                    if (member.username != null)
                      Text(
                        '@${member.username}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.secondaryText,
                        ),
                      ),
                  ],
                ),
              ),
              ModerationChip(label: member.role.label, emphasise: false),
              PopupMenuButton<String>(
                tooltip: 'Staff actions for ${member.label}',
                onSelected: (String value) {
                  switch (value) {
                    case 'role':
                      _changeRole(member);
                    case 'capabilities':
                      _openCapabilities(member);
                    case 'revoke':
                      _confirmRevoke(member);
                  }
                },
                itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                  const PopupMenuItem<String>(
                    value: 'role',
                    child: Text('Change role'),
                  ),
                  if (member.role == StaffRole.moderator)
                    const PopupMenuItem<String>(
                      value: 'capabilities',
                      child: Text('Capabilities'),
                    ),
                  const PopupMenuItem<String>(
                    value: 'revoke',
                    child: Text('Remove role'),
                  ),
                ],
              ),
            ],
          ),
          if (member.role == StaffRole.moderator) ...<Widget>[
            const SizedBox(height: AppSpacing.s8),
            if (member.capabilities.isEmpty)
              const Text(
                'No capabilities yet.',
                style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
              )
            else
              Wrap(
                spacing: AppSpacing.s4,
                runSpacing: AppSpacing.s4,
                children: <Widget>[
                  for (final StaffCapability capability in member.capabilities)
                    ModerationChip(label: capability.label),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _auditRow(StaffRoleAuditEntry entry) {
    final String? capability = entry.capability?.label;
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.s8),
      padding: const EdgeInsets.all(AppSpacing.s12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadii.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              ModerationChip(label: entry.action.label),
              const SizedBox(width: AppSpacing.s8),
              Text(
                moderationAge(entry.createdAt),
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.secondaryText,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s4),
          Text(
            '${entry.actor} → ${entry.target}'
            '${capability == null ? '' : ' · $capability'}',
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
