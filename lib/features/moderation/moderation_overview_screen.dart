/// P43 — console overview: what is waiting, and what happened recently.
///
/// Honest states only:
/// * the gate hides the whole page from a non-staff account;
/// * a staff role without `reports_review` is told so, with no dead controls;
/// * a role without `audit_read` sees a disabled audit button and the exact
///   capability it needs, never an empty log presented as "no decisions";
/// * a load failure is a retryable error, not a zero count.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import 'moderation_format.dart';
import 'moderation_notices.dart';
import 'moderation_service.dart';
import 'staff_gate.dart';

/// Staff landing screen for the moderation console.
class ModerationOverviewScreen extends StatelessWidget {
  /// Injected service (hosted in production, in-memory in tests).
  final ModerationService service;

  /// Opens the case queue.
  final VoidCallback? onOpenQueue;

  /// Opens the audit viewer.
  final VoidCallback? onOpenAudit;

  /// Opens one case (recent-decision rows).
  final void Function(String caseId)? onOpenCase;

  const ModerationOverviewScreen({
    super.key,
    required this.service,
    this.onOpenQueue,
    this.onOpenAudit,
    this.onOpenCase,
  });

  @override
  Widget build(BuildContext context) {
    return StaffGate(
      service: service,
      title: 'Review',
      builder:
          (BuildContext context, StaffIdentity identity, ModerationService s) {
            return _OverviewBody(
              service: s,
              identity: identity,
              onOpenQueue: onOpenQueue,
              onOpenAudit: onOpenAudit,
              onOpenCase: onOpenCase,
            );
          },
    );
  }
}

class _OverviewBody extends StatefulWidget {
  final ModerationService service;
  final StaffIdentity identity;
  final VoidCallback? onOpenQueue;
  final VoidCallback? onOpenAudit;
  final void Function(String caseId)? onOpenCase;

  const _OverviewBody({
    required this.service,
    required this.identity,
    this.onOpenQueue,
    this.onOpenAudit,
    this.onOpenCase,
  });

  @override
  State<_OverviewBody> createState() => _OverviewBodyState();
}

class _OverviewBodyState extends State<_OverviewBody> {
  ModerationOverview? _overview;
  String? _error;
  bool _loading = true;

  bool get _canReview => widget.identity.can(StaffCapability.reportsReview);

  @override
  void initState() {
    super.initState();
    if (_canReview) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ModerationOverview overview = await widget.service.loadOverview(
        identity: widget.identity,
      );
      if (!mounted) return;
      setState(() {
        _overview = overview;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't load the review summary. Try again.";
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_canReview) {
      return const RoleUnavailableState(
        title: 'Review is not part of your role',
        capabilityLabel: 'Review reports',
        actionLabel: 'review reports',
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 4,
          semanticsLabel: 'Loading review summary',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null) {
      return ErrorState(
        title: "Couldn't load the review summary",
        message: error,
        onRetry: _load,
      );
    }
    final ModerationOverview overview =
        _overview ?? const ModerationOverview(openTotal: 0);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          const QueueBackfillNotice(),
          const SizedBox(height: AppSpacing.s12),
          _openCard(overview),
          const SizedBox(height: AppSpacing.s12),
          _actions(overview),
          const SizedBox(height: AppSpacing.s20),
          _recentHeader(overview),
          const SizedBox(height: AppSpacing.s8),
          ..._recent(overview),
        ],
      ),
    );
  }

  Widget _openCard(ModerationOverview overview) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.card),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadii.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${overview.openTotal}',
            style: const TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w700,
              color: AppColors.primaryText,
            ),
          ),
          Text(
            overview.openTotal == 1 ? 'open case' : 'open cases',
            style: const TextStyle(
              fontSize: 13,
              color: AppColors.secondaryText,
            ),
          ),
          const Divider(height: AppSpacing.s24),
          for (final ModerationTargetType type in ModerationTargetType.values)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s4),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      type.groupLabel,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  Text(
                    '${overview.countFor(type)}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.primaryText,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _actions(ModerationOverview overview) {
    final bool auditAvailable = overview.auditAvailable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FilledButton(
          onPressed: widget.onOpenQueue,
          child: const Text('Open the queue'),
        ),
        const SizedBox(height: AppSpacing.s8),
        OutlinedButton(
          onPressed: auditAvailable ? widget.onOpenAudit : null,
          child: const Text('Audit log'),
        ),
        if (!auditAvailable) ...<Widget>[
          const SizedBox(height: AppSpacing.s4),
          const CapabilityNote(
            capabilityLabel: 'Read the audit log',
            actionLabel: 'read the audit log',
          ),
        ],
      ],
    );
  }

  Widget _recentHeader(ModerationOverview overview) {
    return Row(
      children: <Widget>[
        const Expanded(
          child: Text(
            'Recent decisions',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ),
        if (overview.auditAvailable)
          TextButton(
            onPressed: widget.onOpenAudit,
            child: const Text('See all'),
          ),
      ],
    );
  }

  List<Widget> _recent(ModerationOverview overview) {
    if (!overview.auditAvailable) {
      return const <Widget>[
        CapabilityNote(
          capabilityLabel: 'Read the audit log',
          actionLabel: 'show recent decisions',
        ),
      ];
    }
    if (overview.recentActions.isEmpty) {
      return const <Widget>[
        Text(
          'No decisions recorded yet.',
          style: TextStyle(fontSize: 13, color: AppColors.secondaryText),
        ),
      ];
    }
    return <Widget>[
      for (final ModerationAuditEntry entry in overview.recentActions)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            _iconFor(entry.action),
            size: 20,
            color: AppColors.primary,
          ),
          title: Text(
            '${entry.action.label} · ${entry.targetType.singular}',
            style: const TextStyle(fontSize: 13),
          ),
          subtitle: Text(
            '${entry.reasonCode.label} · ${moderationAge(entry.createdAt)}',
            style: const TextStyle(fontSize: 11),
          ),
          onTap: widget.onOpenCase == null
              ? null
              : () => widget.onOpenCase!(entry.caseId),
        ),
    ];
  }

  static IconData _iconFor(ModerationActionType action) {
    switch (action) {
      case ModerationActionType.dismiss:
        return Icons.close_outlined;
      case ModerationActionType.hide:
        return Icons.visibility_off_outlined;
      case ModerationActionType.restore:
        return Icons.visibility_outlined;
      case ModerationActionType.remove:
        return Icons.delete_outline;
      case ModerationActionType.warn:
        return Icons.warning_amber_outlined;
      case ModerationActionType.suspend:
        return Icons.pause_circle_outline;
    }
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
