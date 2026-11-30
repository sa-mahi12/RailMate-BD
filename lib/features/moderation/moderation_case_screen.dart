/// P43 — one case: bounded evidence, the decision controls, and history.
///
/// Every control is honest about itself:
/// * a missing capability disables the action and names the capability;
/// * an action that does not fit the target type says so;
/// * a stale transition (restoring visible content, dismissing a closed case)
///   says so instead of letting the server reject a tap;
/// * the history block is read-only and says so.
///
/// Nothing on this screen writes content directly; the decision sheet returns
/// a request and `moderation_decide` performs the change plus the audit row.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import 'moderation_action_sheet.dart';
import 'moderation_format.dart';
import 'moderation_notices.dart';
import 'moderation_service.dart';
import 'staff_gate.dart';

/// Staff case detail screen.
class ModerationCaseScreen extends StatelessWidget {
  /// Injected service.
  final ModerationService service;

  /// Case id from the queue.
  final String caseId;

  const ModerationCaseScreen({
    super.key,
    required this.service,
    required this.caseId,
  });

  @override
  Widget build(BuildContext context) {
    return StaffGate(
      service: service,
      title: 'Case #${shortRef(caseId)}',
      builder:
          (BuildContext context, StaffIdentity identity, ModerationService s) {
            return _CaseBody(service: s, identity: identity, caseId: caseId);
          },
    );
  }
}

class _CaseBody extends StatefulWidget {
  final ModerationService service;
  final StaffIdentity identity;
  final String caseId;

  const _CaseBody({
    required this.service,
    required this.identity,
    required this.caseId,
  });

  @override
  State<_CaseBody> createState() => _CaseBodyState();
}

class _CaseBodyState extends State<_CaseBody> {
  ModerationCaseDetail? _detail;
  String? _error;
  bool _loading = true;
  ModerationActionType? _busy;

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
      final ModerationCaseDetail detail = await widget.service.caseDetail(
        widget.caseId,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't load this case. Check your connection and retry.";
        _loading = false;
      });
    }
  }

  void _notice(String message) {
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _decide(ModerationActionType action) async {
    final ModerationCaseDetail? detail = _detail;
    if (detail == null || _busy != null) return;
    final ModerationActionRequest? request = await showModerationActionSheet(
      context,
      action: action,
      targetType: detail.moderationCase.targetType,
      targetLabel: detail.target.authorLabel,
    );
    if (request == null || !mounted) return;

    setState(() => _busy = action);
    try {
      final ModerationDecision decision = await widget.service.decide(
        caseId: widget.caseId,
        action: action,
        reasonCode: request.reasonCode,
        note: request.note,
      );
      if (!mounted) return;
      _notice(_confirmation(decision));
      await _load();
    } on ModerationException catch (error) {
      if (!mounted) return;
      _notice(error.message);
    } catch (_) {
      if (!mounted) return;
      _notice("Couldn't record that decision. Try again.");
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  String _confirmation(ModerationDecision decision) {
    switch (decision.action) {
      case ModerationActionType.dismiss:
        return 'Case dismissed. History recorded.';
      case ModerationActionType.hide:
        return 'Content hidden. History recorded.';
      case ModerationActionType.restore:
        return 'Content restored. History recorded.';
      case ModerationActionType.remove:
        return 'Content removed. History recorded.';
      case ModerationActionType.warn:
        return 'Warning recorded. History recorded.';
      case ModerationActionType.suspend:
        return 'Member suspended '
            '${moderationFuture(decision.expiresAt)}.';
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
          itemCount: 3,
          semanticsLabel: 'Loading the case',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null) {
      return ErrorState(
        title: "Couldn't load this case",
        message: error,
        onRetry: _load,
      );
    }
    final ModerationCaseDetail detail = _detail!;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          _targetCard(detail),
          const SizedBox(height: AppSpacing.s12),
          if (detail.sanctions.isNotEmpty) ...<Widget>[
            _sanctionsCard(detail),
            const SizedBox(height: AppSpacing.s12),
          ],
          _decisionCard(detail),
          const SizedBox(height: AppSpacing.s12),
          _reportsCard(detail),
          const SizedBox(height: AppSpacing.s12),
          _historyCard(detail),
        ],
      ),
    );
  }

  Widget _targetCard(ModerationCaseDetail detail) {
    final ModerationTargetSnapshot target = detail.target;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${target.targetType.groupLabel} · '
                  '#${shortRef(target.targetId)}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ModerationChip(
                label: target.visibility.label,
                emphasise: target.visibility != ContentVisibility.visible,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s4),
          Text(
            <String>[
              target.authorLabel ?? 'Unknown author',
              if (target.authorId != null) '#${shortRef(target.authorId!)}',
              if (target.createdAt != null) moderationAge(target.createdAt),
            ].join(' · '),
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.secondaryText,
            ),
          ),
          if (target.body != null && target.body!.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.s12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.s12),
              decoration: BoxDecoration(
                color: AppColors.pageBackground,
                borderRadius: AppRadii.chipRadius,
                border: Border.all(color: AppColors.border),
              ),
              child: Text(
                target.body!,
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
            ),
            if (target.truncated)
              const Padding(
                padding: EdgeInsets.only(top: AppSpacing.s4),
                child: Text(
                  'Evidence excerpt stops at 280 characters.',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.secondaryText,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _sanctionsCard(ModerationCaseDetail detail) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Sanctions on this member',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s4),
          for (final ModerationSanction sanction in detail.sanctions)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s4),
              child: Text(
                <String>[
                  sanction.isSuspension ? 'Suspension' : 'Warning',
                  sanction.reasonCode.label,
                  if (sanction.expiresAt != null)
                    moderationFuture(sanction.expiresAt)
                  else
                    'no expiry',
                ].join(' · '),
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget _decisionCard(ModerationCaseDetail detail) {
    final ModerationTargetType targetType = detail.moderationCase.targetType;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Decide',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.s4),
          for (final ModerationActionType action in ModerationActionType.values)
            _actionRow(action, targetType, detail),
        ],
      ),
    );
  }

  Widget _actionRow(
    ModerationActionType action,
    ModerationTargetType targetType,
    ModerationCaseDetail detail,
  ) {
    final bool capable = widget.identity.can(action.requiredCapability);
    final bool applicable = action.appliesTo(targetType);
    final String? stateReason = _stateReason(action, detail);
    final bool enabled =
        capable && applicable && stateReason == null && _busy == null;

    final Widget reason;
    if (!capable) {
      reason = CapabilityNote(
        capabilityLabel: action.requiredCapability.label,
        actionLabel: action.requiredCapability.verbPhrase,
      );
    } else if (!applicable) {
      reason = Text(
        'Not available for a ${targetType.singular}.',
        style: const TextStyle(fontSize: 12, color: AppColors.secondaryText),
      );
    } else {
      reason = Text(
        stateReason ?? action.description,
        style: const TextStyle(
          fontSize: 12,
          height: 1.3,
          color: AppColors.secondaryText,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  action.label,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                reason,
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.s8),
          OutlinedButton(
            onPressed: enabled ? () => _decide(action) : null,
            child: Text(
              _busy == action ? 'Working…' : action.label,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  String? _stateReason(
    ModerationActionType action,
    ModerationCaseDetail detail,
  ) {
    final ModerationCase current = detail.moderationCase;
    if (action == ModerationActionType.dismiss &&
        current.status == ModerationCaseStatus.dismissed) {
      return 'This case is already closed.';
    }
    if (action == ModerationActionType.restore &&
        detail.target.visibility == ContentVisibility.visible) {
      return 'This content is already visible.';
    }
    return null;
  }

  Widget _reportsCard(ModerationCaseDetail detail) {
    final List<ModerationReport> reports = detail.reports;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Reports (${reports.length})',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          if (reports.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: AppSpacing.s4),
              child: Text(
                'No report rows are attached to this case.',
                style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
              ),
            ),
          for (final ModerationReport report in reports)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '${report.reason.label} · ${report.state.label} · '
                    '#${shortRef(report.reporterId)} · '
                    '${moderationAge(report.createdAt)}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  if (report.details != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        report.details!,
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.3,
                          color: AppColors.secondaryText,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (reports.isNotEmpty)
            const Padding(
              padding: EdgeInsets.only(top: AppSpacing.s8),
              child: Text(
                'Reporter ids are opaque references. Contact details are '
                'never loaded here.',
                style: TextStyle(fontSize: 11, color: AppColors.secondaryText),
              ),
            ),
        ],
      ),
    );
  }

  Widget _historyCard(ModerationCaseDetail detail) {
    final List<ModerationAuditEntry> actions = detail.actions;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Decision history',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          const Text(
            'Read-only. Entries cannot be edited or deleted.',
            style: TextStyle(fontSize: 11, color: AppColors.secondaryText),
          ),
          if (actions.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: AppSpacing.s4),
              child: Text(
                'Nothing has been decided yet.',
                style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
              ),
            ),
          for (final ModerationAuditEntry entry in actions)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '${entry.action.label} · ${entry.reasonCode.label} · '
                    '${moderationAge(entry.createdAt)}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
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
                    Text(
                      entry.note!,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: AppColors.secondaryText,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.card),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadii.cardRadius,
      ),
      child: child,
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
