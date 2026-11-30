/// P43 — the decision sheet.
///
/// A decision always needs two things the database also enforces: a reason
/// code and (for anything that changes content or a member) an explicit
/// confirmation. The sheet never submits by itself — it returns a
/// [ModerationActionRequest] and the case screen performs the call, so a
/// cancelled dialog can never write an audit row.
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import 'moderation_models.dart';

/// What the reviewer chose in the sheet.
class ModerationActionRequest {
  /// Reason code recorded on the audit row and the sanction.
  final ModerationReasonCode reasonCode;

  /// Optional note, <= 500 chars after trim.
  final String? note;

  const ModerationActionRequest({required this.reasonCode, this.note});
}

/// Shows the decision sheet. Returns null when the reviewer cancels.
Future<ModerationActionRequest?> showModerationActionSheet(
  BuildContext context, {
  required ModerationActionType action,
  required ModerationTargetType targetType,
  String? targetLabel,
}) {
  return showDialog<ModerationActionRequest>(
    context: context,
    builder: (BuildContext ctx) => _ModerationActionSheet(
      action: action,
      targetType: targetType,
      targetLabel: targetLabel,
    ),
  );
}

class _ModerationActionSheet extends StatefulWidget {
  final ModerationActionType action;
  final ModerationTargetType targetType;
  final String? targetLabel;

  const _ModerationActionSheet({
    required this.action,
    required this.targetType,
    this.targetLabel,
  });

  @override
  State<_ModerationActionSheet> createState() => _ModerationActionSheetState();
}

class _ModerationActionSheetState extends State<_ModerationActionSheet> {
  ModerationReasonCode? _reason;
  bool _confirmed = false;
  final TextEditingController _note = TextEditingController();

  /// True for actions that change what readers can see or sanction a member,
  /// so the confirmation cannot be skipped by muscle memory.
  bool get _needsConfirmation => widget.action != ModerationActionType.dismiss;

  bool get _canSubmit => _reason != null && (!_needsConfirmation || _confirmed);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('${widget.action.label}?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              widget.action.description,
              style: const TextStyle(
                fontSize: 13,
                height: 1.35,
                color: AppColors.primaryText,
              ),
            ),
            if (widget.targetLabel != null) ...<Widget>[
              const SizedBox(height: AppSpacing.s8),
              Text(
                '${widget.targetType.groupLabel} · ${widget.targetLabel}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.secondaryText,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.s12),
            DropdownButtonFormField<ModerationReasonCode>(
              initialValue: _reason,
              isDense: true,
              decoration: const InputDecoration(
                labelText: 'Reason (required)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              hint: const Text('Pick a reason'),
              items: <DropdownMenuItem<ModerationReasonCode>>[
                for (final ModerationReasonCode code
                    in ModerationReasonCode.values)
                  DropdownMenuItem<ModerationReasonCode>(
                    value: code,
                    child: Text(
                      code.label,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
              ],
              onChanged: (ModerationReasonCode? next) {
                setState(() => _reason = next);
              },
            ),
            const SizedBox(height: AppSpacing.s12),
            TextField(
              controller: _note,
              maxLength: 500,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Internal note (optional)',
                helperText: 'Visible to staff only, never to the reporter.',
                border: OutlineInputBorder(),
              ),
            ),
            if (_needsConfirmation)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: _confirmed,
                onChanged: (bool? next) {
                  setState(() => _confirmed = next ?? false);
                },
                title: const Text(
                  'I understand this takes effect immediately.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _canSubmit
              ? () {
                  final String trimmed = _note.text.trim();
                  Navigator.of(context).pop(
                    ModerationActionRequest(
                      reasonCode: _reason!,
                      note: trimmed.isEmpty ? null : trimmed,
                    ),
                  );
                }
              : null,
          child: Text('Confirm ${widget.action.label.toLowerCase()}'),
        ),
      ],
    );
  }
}
