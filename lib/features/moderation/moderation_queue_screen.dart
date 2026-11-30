/// P43 — the report queue: filters, grouping, keyset pagination.
///
/// A queue row is a *case*, not a single report: several reporters on the same
/// target are one row with a count and the distinct reasons. Rows are grouped
/// by target type so a reviewer can work one kind of content at a time, and
/// "Load more" walks the server's opaque cursor instead of guessing an offset.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import 'moderation_format.dart';
import 'moderation_notices.dart';
import 'moderation_service.dart';
import 'staff_gate.dart';

/// Staff queue screen.
class ModerationQueueScreen extends StatelessWidget {
  /// Injected service.
  final ModerationService service;

  /// Opens one case.
  final void Function(String caseId)? onOpenCase;

  /// Rows requested per page (the RPC clamps to 50).
  final int pageSize;

  const ModerationQueueScreen({
    super.key,
    required this.service,
    this.onOpenCase,
    this.pageSize = 25,
  });

  @override
  Widget build(BuildContext context) {
    return StaffGate(
      service: service,
      title: 'Queue',
      builder:
          (BuildContext context, StaffIdentity identity, ModerationService s) {
            return _QueueBody(
              service: s,
              identity: identity,
              onOpenCase: onOpenCase,
              pageSize: pageSize,
            );
          },
    );
  }
}

class _QueueBody extends StatefulWidget {
  final ModerationService service;
  final StaffIdentity identity;
  final void Function(String caseId)? onOpenCase;
  final int pageSize;

  const _QueueBody({
    required this.service,
    required this.identity,
    required this.pageSize,
    this.onOpenCase,
  });

  @override
  State<_QueueBody> createState() => _QueueBodyState();
}

class _QueueBodyState extends State<_QueueBody> {
  ModerationQueueFilter _filter = ModerationQueueFilter.openOnly;
  List<ModerationCase> _items = const <ModerationCase>[];
  int _total = 0;
  String? _nextCursor;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String? _moreError;

  bool get _canReview => widget.identity.can(StaffCapability.reportsReview);

  @override
  void initState() {
    super.initState();
    if (_canReview) _load(reset: true);
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      setState(() {
        _loading = true;
        _error = null;
        _moreError = null;
      });
    } else {
      if (_loadingMore || _nextCursor == null) return;
      setState(() {
        _loadingMore = true;
        _moreError = null;
      });
    }
    try {
      final ModerationQueuePage page = await widget.service.queue(
        filter: _filter,
        cursor: reset ? null : _nextCursor,
        limit: widget.pageSize,
      );
      if (!mounted) return;
      setState(() {
        _items = reset
            ? page.items
            : <ModerationCase>[..._items, ...page.items];
        _total = page.total;
        _nextCursor = page.nextCursor;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      final String message = error is ModerationException
          ? error.message
          : "Couldn't load the queue. Check your connection and retry.";
      setState(() {
        if (reset) {
          _error = message;
          _loading = false;
        } else {
          _moreError = message;
          _loadingMore = false;
        }
      });
    }
  }

  void _applyFilter(ModerationQueueFilter next) {
    setState(() {
      _filter = next;
      _items = const <ModerationCase>[];
      _nextCursor = null;
    });
    _load(reset: true);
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
          semanticsLabel: 'Loading the queue',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null) {
      return ErrorState(
        title: "Couldn't load the queue",
        message: error,
        onRetry: () => _load(reset: true),
      );
    }
    return Column(
      children: <Widget>[
        _filters(),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(reset: true),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(AppSpacing.page),
              children: <Widget>[
                const QueueBackfillNotice(compact: true),
                const SizedBox(height: AppSpacing.s12),
                Text(
                  _summaryLine(),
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
                      title: 'No cases here',
                      message:
                          'Nothing matches this filter. Try another '
                          'status or target type.',
                      icon: Icons.inbox_outlined,
                      centered: false,
                    ),
                  )
                else
                  ..._groupedSections(),
                if (_moreError != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.s12),
                  Text(
                    _moreError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.danger,
                    ),
                  ),
                ],
                if (_nextCursor != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.s12),
                  OutlinedButton(
                    onPressed: _loadingMore ? null : () => _load(reset: false),
                    child: Text(_loadingMore ? 'Loading…' : 'Load more'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _summaryLine() {
    if (_filter.targetType == null) {
      return '$_total ${_total == 1 ? 'case' : 'cases'} for this status';
    }
    return '${_items.length} shown for '
        '${_filter.targetType!.groupLabel.toLowerCase()}';
  }

  Widget _filters() {
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.s12,
        AppSpacing.page,
        AppSpacing.s8,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          DropdownButtonFormField<ModerationCaseStatus?>(
            initialValue: _filter.status,
            isDense: true,
            hint: const Text('Any status'),
            decoration: const InputDecoration(
              labelText: 'Status',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: <DropdownMenuItem<ModerationCaseStatus?>>[
              const DropdownMenuItem<ModerationCaseStatus?>(
                value: null,
                child: Text('Any status'),
              ),
              for (final ModerationCaseStatus status
                  in ModerationCaseStatus.values)
                DropdownMenuItem<ModerationCaseStatus?>(
                  value: status,
                  child: Text(status.label),
                ),
            ],
            onChanged: (ModerationCaseStatus? next) {
              _applyFilter(_filter.withStatus(next));
            },
          ),
          const SizedBox(height: AppSpacing.s8),
          Wrap(
            spacing: AppSpacing.s8,
            runSpacing: AppSpacing.s4,
            children: <Widget>[
              _targetChip(null, 'All'),
              for (final ModerationTargetType type
                  in ModerationTargetType.values)
                _targetChip(type, type.groupLabel),
            ],
          ),
        ],
      ),
    );
  }

  Widget _targetChip(ModerationTargetType? type, String label) {
    final bool selected = _filter.targetType == type;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: selected,
      onSelected: (_) => _applyFilter(_filter.withTargetType(type)),
    );
  }

  List<Widget> _groupedSections() {
    final List<Widget> sections = <Widget>[];
    for (final ModerationTargetType type in ModerationTargetType.values) {
      final List<ModerationCase> rows = <ModerationCase>[
        for (final ModerationCase row in _items)
          if (row.targetType == type) row,
      ];
      if (rows.isEmpty) continue;
      sections.add(
        Padding(
          padding: const EdgeInsets.only(
            top: AppSpacing.s8,
            bottom: AppSpacing.s4,
          ),
          child: Text(
            '${type.groupLabel} (${rows.length})',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ),
      );
      for (final ModerationCase row in rows) {
        sections.add(_caseTile(row));
      }
    }
    return sections;
  }

  Widget _caseTile(ModerationCase row) {
    final String reasons = row.reasons.isEmpty
        ? 'No reason recorded'
        : row.reasons.map((ModerationReasonCode r) => r.label).join(', ');
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.s8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadii.cardRadius,
      ),
      child: InkWell(
        borderRadius: AppRadii.cardRadius,
        onTap: widget.onOpenCase == null
            ? null
            : () => widget.onOpenCase!(row.id),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.s12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ModerationChip(
                    label: row.status.label,
                    emphasise: row.status != ModerationCaseStatus.open,
                  ),
                  const Spacer(),
                  Text(
                    moderationAge(row.lastReportAt),
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.secondaryText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.s8),
              Text(
                '#${row.shortId} · ${row.reportCount} '
                '${row.reportCount == 1 ? 'report' : 'reports'}',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primaryText,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                reasons,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
