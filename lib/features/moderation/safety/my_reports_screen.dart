/// P43 — a reporter's own receipts.
///
/// A receipt carries the target, the reason, when it was filed and the case
/// status. It never carries the reviewer, an internal note, another reporter or
/// any evidence: the server does not return those fields, and the model in
/// `moderation_models.dart` has nowhere to put them.
///
/// Reports filed before the unified queue existed are not here yet, and the
/// screen says so.
library;

import 'package:flutter/material.dart';

import '../../../design/design.dart';
import '../../../design/state/state.dart';
import '../moderation_format.dart';
import '../moderation_notices.dart';
import '../moderation_service.dart';

/// "My reports" screen (status only).
class MyReportsScreen extends StatefulWidget {
  /// Injected service.
  final ModerationService service;

  const MyReportsScreen({super.key, required this.service});

  @override
  State<MyReportsScreen> createState() => _MyReportsScreenState();
}

class _MyReportsScreenState extends State<MyReportsScreen> {
  List<ReportReceipt>? _receipts;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final List<ReportReceipt> receipts = await widget.service
          .myReportReceipts();
      if (!mounted) return;
      setState(() {
        _receipts = receipts;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is ModerationException
            ? error.message
            : "Couldn't load your reports. Try again.";
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.pageBackground,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.onPrimary,
        title: const Text('My reports'),
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.page),
        child: SkeletonList(
          itemCount: 3,
          semanticsLabel: 'Loading your reports',
          itemBuilder: _skeletonRow,
        ),
      );
    }
    final String? error = _error;
    if (error != null && (_receipts == null || _receipts!.isEmpty)) {
      return ErrorState(
        title: "Couldn't load your reports",
        message: error,
        onRetry: _load,
      );
    }
    final List<ReportReceipt> receipts = _receipts ?? const <ReportReceipt>[];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.page),
        children: <Widget>[
          const QueueBackfillNotice(),
          const SizedBox(height: AppSpacing.s8),
          const Text(
            'You will not see who reviewed a report or any internal notes.',
            style: TextStyle(fontSize: 12, color: AppColors.secondaryText),
          ),
          const SizedBox(height: AppSpacing.s12),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s8),
              child: Text(
                error,
                style: const TextStyle(fontSize: 12, color: AppColors.danger),
              ),
            ),
          if (receipts.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.s24),
              child: EmptyState(
                title: 'No reports yet',
                message:
                    'Reports you send from a post, comment or profile '
                    'appear here with their review status.',
                icon: Icons.flag_outlined,
                centered: false,
              ),
            ),
          for (final ReportReceipt receipt in receipts) _receipt(receipt),
        ],
      ),
    );
  }

  Widget _receipt(ReportReceipt receipt) {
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
                child: Text(
                  '${receipt.targetType.groupLabel} · '
                  '#${shortRef(receipt.targetId)}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ModerationChip(
                label: receipt.caseStatus?.label ?? 'Unknown',
                emphasise: receipt.caseStatus == ModerationCaseStatus.actioned,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s4),
          Text(
            '${receipt.reason.label} · '
            '${moderationAge(receipt.createdAt)}',
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.secondaryText,
            ),
          ),
          const SizedBox(height: 2),
          Text(receipt.statusLine, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  static Widget _skeletonRow(BuildContext context, int index) =>
      const SkeletonRow();
}
