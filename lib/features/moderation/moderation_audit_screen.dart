/// P43 — read-only audit viewer.
///
/// There is no edit, delete, retry-as-edit or bulk control on this screen, and
/// the service interface has no method that could write to
/// `moderation_actions` after the fact. That is deliberate: the audit trail is
/// append-only in the database (UPDATE/DELETE raise) and the client must not
/// even suggest otherwise.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import 'moderation_format.dart';
import 'moderation_notices.dart';
import 'moderation_service.dart';
import 'staff_gate.dart';

/// Staff audit screen (read-only).
class ModerationAuditScreen extends StatelessWidget {
  /// Injected service.
  final ModerationService service;

  /// Rows requested per page (the RPC clamps to 50).
  final int pageSize;

  const ModerationAuditScreen({
    super.key,
    required this.service,
    this.pageSize = 25,
  });

  @override
  Widget build(BuildContext context) {
    return StaffGate(
      service: service,
      title: 'Audit log',
      builder:
          (BuildContext context, StaffIdentity identity, ModerationService s) {
            return _AuditBody(
              service: s,
              identity: identity,
              pageSize: pageSize,
            );
          },
    );
  }
}

class _AuditBody extends StatefulWidget {
  final ModerationService service;
  final StaffIdentity identity;
  final int pageSize;

  const _AuditBody({
    required this.service,
    required this.identity,
    required this.pageSize,
  });

  @override
  State<_AuditBody> createState() => _AuditBodyState();
}

class _AuditBodyState extends State<_AuditBody> {
  List<ModerationAuditEntry> _items = const <ModerationAuditEntry>[];
  int _total = 0;
  String? _nextCursor;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  bool get _canRead => widget.identity.can(StaffCapability.auditRead);

  @override
  void initState() {
    super.initState();
    if (_canRead) _load(reset: true);
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (_loadingMore || _nextCursor == null)) return;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final ModerationAuditPage page = await widget.service.audit(
        cursor: reset ? null : _nextCursor,
        limit: widget.pageSize,
      );
      if (!mounted) return;
      setState(() {
        _items = reset
            ? page.items
            : <ModerationAuditEntry>[..._items, ...page.items];
        _total = page.total;
        _nextCursor = page.nextCursor;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't load the audit log. Try again.";
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_canRead) {
      return const RoleUnavailableState(
        title: 'The audit log is not part of your role',
        capabilityLabel: 'Read the audit log',
        actionLabel: 'read the audit log',
        icon: Icons.receipt_long_outlined,
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 4,
          semanticsLabel: 'Loading the audit log',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null) {
      return ErrorState(
        title: "Couldn't load the audit log",
        message: error,
        onRetry: () => _load(reset: true),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          Text(
            '$_total ${_total == 1 ? 'entry' : 'entries'} · read-only',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.secondaryText,
            ),
          ),
          const SizedBox(height: AppSpacing.s8),
          if (_items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.s24),
              child: EmptyState(
                title: 'No decisions yet',
                message:
                    'Every decision a reviewer records will appear here '
                    'and cannot be edited afterwards.',
                icon: Icons.receipt_long_outlined,
                centered: false,
              ),
            ),
          for (final ModerationAuditEntry entry in _items) _entry(entry),
          if (_nextCursor != null) ...<Widget>[
            const SizedBox(height: AppSpacing.s12),
            OutlinedButton(
              onPressed: _loadingMore ? null : () => _load(reset: false),
              child: Text(_loadingMore ? 'Loading…' : 'Load more'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _entry(ModerationAuditEntry entry) {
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
              ModerationChip(label: entry.action.label),
              const SizedBox(width: AppSpacing.s8),
              Text(
                '${entry.targetType.singular} '
                '#${shortRef(entry.targetId)}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.secondaryText,
                ),
              ),
              const Spacer(),
              Text(
                moderationAge(entry.createdAt),
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.secondaryText,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s4),
          Text(
            '${entry.reasonCode.label} · case #${shortRef(entry.caseId)} · '
            'actor #${shortRef(entry.actorId)}',
            style: const TextStyle(fontSize: 12),
          ),
          if (entry.beforeVisibility != null &&
              entry.afterVisibility != null &&
              entry.beforeVisibility != entry.afterVisibility)
            Text(
              '${entry.beforeVisibility!.label} → '
              '${entry.afterVisibility!.label}',
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.secondaryText,
              ),
            ),
          if (entry.note != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                entry.note!,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  color: AppColors.secondaryText,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
