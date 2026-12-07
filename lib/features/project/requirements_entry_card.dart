import 'package:flutter/material.dart';

import '../../design/design.dart';

/// Home/Profile entry card for the course-requirements checklist.
///
/// Deliberately plain and always visible: the checklist is the first thing the
/// instructor should be able to tap, not a debug screen hidden behind a long
/// press.
class CourseRequirementsEntryCard extends StatelessWidget {
  final VoidCallback onTap;

  /// Compact style for the Profile list; the Home card is the full version.
  final bool compact;

  const CourseRequirementsEntryCard({
    super.key,
    required this.onTap,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: AppRadii.cardRadius,
      elevation: 0,
      child: InkWell(
        borderRadius: AppRadii.cardRadius,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(compact ? AppSpacing.s12 : AppSpacing.s16),
          child: Row(
            children: <Widget>[
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.10),
                  borderRadius: AppRadii.chipRadius,
                ),
                child: const Icon(
                  Icons.checklist_rtl,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: AppSpacing.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('Course requirements', style: AppTypography.cardTitle),
                    const SizedBox(height: 2),
                    Text(
                      'All 24 required features, and where to tap for each one',
                      style: AppTypography.metadata,
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.secondaryText),
            ],
          ),
        ),
      ),
    );
  }
}
