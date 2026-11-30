/// P43 — report a post, a comment or a public profile.
///
/// This is the upgraded P42 dialog. It keeps every P42 reason code and the
/// existing `showBoardReportDialog(context, target:, targetLabel:)` call shape,
/// and it adds two things:
///
/// * `ReportTarget.comment`, so a comment can be reported through the same
///   sheet (P42 only knew posts and profiles).
/// * an optional `submitter` — pass `ModerationService.submitReport` and the
///   sheet files the report into the unified queue itself, showing a real
///   error instead of a silent failure. Without it the sheet only returns a
///   [ReportDraft], exactly as P42 callers already expect.
///
/// Reporting is NOT rating: no stars, no public score, no personal
/// reputation, and nothing is hidden by the act of reporting.
///
/// The queue notice is shown while `queueBackfilled` is false because reports
/// filed before the unified queue (the P42 tables) are still reviewed by the
/// project owner and do not appear in the reporter's receipt list yet.
library;

import 'package:flutter/material.dart';

import '../../moderation/moderation_models.dart';

/// What is being reported.
///
/// [user] means a public profile; the name is kept so existing call sites keep
/// compiling.
enum ReportTarget { post, user, comment }

/// Allowed reasons (kept in sync with the SQL check constraints).
enum ReportReason {
  spam('spam', 'Spam or advertising'),
  harassment('harassment', 'Harassment or hate'),
  misinformation('misinformation', 'Misleading travel information'),
  unsafeMedia('unsafe_media', 'Unsafe or private media'),
  impersonation('impersonation', 'Impersonation'),
  other('other', 'Something else');

  const ReportReason(this.dbValue, this.label);

  final String dbValue;
  final String label;

  /// The matching unified-queue reason code.
  ModerationReasonCode get moderationReason =>
      ModerationReasonCode.fromDb(dbValue, field: 'report reason');
}

/// Reasons offered for [target]; a post/comment report cannot claim
/// impersonation and a profile report cannot claim unsafe media or misleading
/// travel information.
List<ReportReason> reportReasonsFor(ReportTarget target) {
  switch (target) {
    case ReportTarget.post:
    case ReportTarget.comment:
      return const <ReportReason>[
        ReportReason.spam,
        ReportReason.harassment,
        ReportReason.misinformation,
        ReportReason.unsafeMedia,
        ReportReason.other,
      ];
    case ReportTarget.user:
      return const <ReportReason>[
        ReportReason.spam,
        ReportReason.harassment,
        ReportReason.impersonation,
        ReportReason.other,
      ];
  }
}

/// The unified-queue target for [target].
ModerationTargetType moderationTargetFor(ReportTarget target) {
  switch (target) {
    case ReportTarget.post:
      return ModerationTargetType.post;
    case ReportTarget.comment:
      return ModerationTargetType.comment;
    case ReportTarget.user:
      return ModerationTargetType.profile;
  }
}

/// The submitted report (reason + optional note).
class ReportDraft {
  final ReportReason reason;
  final String? details;

  const ReportDraft({required this.reason, this.details});
}

/// Shows the report sheet. Returns null when the reader cancels.
///
/// [submitter] is normally `ModerationService.submitReport`; when supplied the
/// sheet submits before closing and reports a genuine failure inline.
/// [queueBackfilled] is false until the pre-queue reports are backfilled.
Future<ReportDraft?> showBoardReportDialog(
  BuildContext context, {
  required ReportTarget target,
  required String targetLabel,
  String? targetId,
  ReportSubmission? submitter,
  bool queueBackfilled = false,
}) {
  return showDialog<ReportDraft>(
    context: context,
    builder: (BuildContext ctx) => _ReportDialog(
      target: target,
      targetLabel: targetLabel,
      targetId: targetId,
      submitter: submitter,
      queueBackfilled: queueBackfilled,
    ),
  );
}

class _ReportDialog extends StatefulWidget {
  final ReportTarget target;
  final String targetLabel;
  final String? targetId;
  final ReportSubmission? submitter;
  final bool queueBackfilled;

  const _ReportDialog({
    required this.target,
    required this.targetLabel,
    required this.queueBackfilled,
    this.targetId,
    this.submitter,
  });

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  /// No default: the reader must pick a reason before anything is sent.
  ReportReason? _reason;
  final TextEditingController _details = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  String get _title {
    switch (widget.target) {
      case ReportTarget.post:
        return 'Report post';
      case ReportTarget.comment:
        return 'Report comment';
      case ReportTarget.user:
        return 'Report profile';
    }
  }

  bool get _canSend => _reason != null && !_submitting;

  Future<void> _send() async {
    final ReportReason? reason = _reason;
    if (reason == null) return;
    final String trimmed = _details.text.trim();
    final ReportDraft draft = ReportDraft(
      reason: reason,
      details: trimmed.isEmpty ? null : trimmed,
    );

    final ReportSubmission? submitter = widget.submitter;
    final String? targetId = widget.targetId;
    if (submitter == null || targetId == null) {
      Navigator.of(context).pop(draft);
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await submitter(
        targetType: moderationTargetFor(widget.target),
        targetId: targetId,
        reason: reason.moderationReason,
        details: draft.details,
      );
      if (!mounted) return;
      Navigator.of(context).pop(draft);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = error is ModerationException
            ? error.message
            : "Couldn't send the report. Try again later.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<ReportReason> reasons = reportReasonsFor(widget.target);
    return AlertDialog(
      title: Text(_title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              widget.targetLabel,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Color(0xFF5B6B73)),
            ),
            const SizedBox(height: 12),
            for (final ReportReason reason in reasons)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                onTap: _submitting
                    ? null
                    : () => setState(() => _reason = reason),
                leading: Icon(
                  _reason == reason
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 20,
                  color: const Color(0xFF0E5A66),
                ),
                title: Text(reason.label, style: const TextStyle(fontSize: 13)),
              ),
            TextField(
              controller: _details,
              enabled: !_submitting,
              maxLength: 500,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Details (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            if (!widget.queueBackfilled) ...<Widget>[
              const SizedBox(height: 4),
              const Text(
                'Reports filed before the review queue existed are reviewed '
                'by the project owner and may not appear in your receipt '
                'list yet.',
                style: TextStyle(fontSize: 11, color: Color(0xFF6F8088)),
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: Color(0xFFE5484D)),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _canSend ? _send : null,
          child: Text(_submitting ? 'Sending…' : 'Send report'),
        ),
      ],
    );
  }
}
