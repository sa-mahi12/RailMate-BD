/// P43 — shared, honest notices used by the moderation surfaces.
///
/// Every string here describes a real limitation of this release. None of
/// them is decoration: if the queue is not backfilled, or a role cannot read
/// the audit log, the screen says so instead of rendering an empty list that
/// reads like "nothing happened".
library;

import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';

/// Explains that pre-queue (P42) reports are reviewed by hand and are not
/// listed in the queue or the receipt list.
///
/// Shown on the console overview, the queue and My Reports until a reviewed
/// backfill has run; `docs/moderation/p42-moderation.md` is the owner
/// procedure that still applies to those rows.
class QueueBackfillNotice extends StatelessWidget {
  /// Drops the card padding for use inside a list tile.
  final bool compact;

  const QueueBackfillNotice({super.key, this.compact = false});

  static const String text =
      'Reports sent before the review queue existed are not listed here yet. '
      'They are still reviewed by the project owner.';

  @override
  Widget build(BuildContext context) {
    final Widget row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const Icon(
          Icons.history_toggle_off,
          size: 18,
          color: AppColors.secondaryText,
        ),
        const SizedBox(width: AppSpacing.s8),
        const Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: AppColors.secondaryText,
            ),
          ),
        ),
      ],
    );
    if (compact) return row;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.s12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadii.cardRadius,
        border: Border.all(color: AppColors.border),
      ),
      child: row,
    );
  }
}

/// Explains why a control is unavailable for the signed-in staff role.
///
/// The label is the capability's own name, so the reader can tell an
/// administrator exactly what to grant.
class CapabilityNote extends StatelessWidget {
  /// Capability the action needs.
  final String capabilityLabel;

  /// Action being refused, in lower case ("hide content").
  final String actionLabel;

  const CapabilityNote({
    super.key,
    required this.capabilityLabel,
    required this.actionLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Text(
      'Your role cannot $actionLabel. Ask an administrator for '
      '"$capabilityLabel".',
      style: const TextStyle(
        fontSize: 12,
        height: 1.3,
        color: AppColors.secondaryText,
      ),
    );
  }
}

/// Honest stand-in for a staff screen whose capability the role lacks.
///
/// No dead buttons: the card names the missing capability and stops there.
class RoleUnavailableState extends StatelessWidget {
  /// Short headline, e.g. `Review is not part of your role`.
  final String title;

  /// Human capability name, e.g. `Review reports`.
  final String capabilityLabel;

  /// Action in lower case, e.g. `review reports`.
  final String actionLabel;

  final IconData icon;

  const RoleUnavailableState({
    super.key,
    required this.title,
    required this.capabilityLabel,
    required this.actionLabel,
    this.icon = Icons.verified_user_outlined,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.page),
      child: EmptyState(
        title: title,
        message:
            'Your account is signed in, but this permission is not part '
            'of its role.',
        icon: icon,
        centered: false,
        detail: CapabilityNote(
          capabilityLabel: capabilityLabel,
          actionLabel: actionLabel,
        ),
      ),
    );
  }
}

/// Small teal-on-white chip used for a case status or a visibility state.
class ModerationChip extends StatelessWidget {
  final String label;

  /// Uses the danger color for a destructive/withheld state.
  final bool emphasise;

  const ModerationChip({
    super.key,
    required this.label,
    this.emphasise = false,
  });

  @override
  Widget build(BuildContext context) {
    final Color foreground = emphasise ? AppColors.danger : AppColors.primary;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s8,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: foreground,
        ),
      ),
    );
  }
}
