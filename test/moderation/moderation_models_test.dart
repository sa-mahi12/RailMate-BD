/// P43 — model parsing, capability matrix and reason vocabulary.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/board/moderation/report_dialog.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';

void main() {
  group('strict parsing', () {
    test('a queue row keeps its reasons, count and timestamps', () {
      final ModerationCase row = ModerationCase.fromJson(<String, dynamic>{
        'id': 'case-1',
        'target_type': 'comment',
        'target_id': 'comment-1',
        'status': 'under_review',
        'created_at': '2026-11-25T09:00:00Z',
        'updated_at': '2026-11-25T10:00:00Z',
        'last_report_at': '2026-11-25T10:00:00Z',
        'report_count': 3,
        'reasons': <String>['spam', 'harassment'],
      });
      expect(row.targetType, ModerationTargetType.comment);
      expect(row.status, ModerationCaseStatus.underReview);
      expect(row.reportCount, 3);
      expect(row.reasons, <ModerationReasonCode>[
        ModerationReasonCode.spam,
        ModerationReasonCode.harassment,
      ]);
      expect(row.lastReportAt, DateTime.utc(2026, 11, 25, 10));
    });

    test('an unknown status is rejected instead of guessed', () {
      expect(
        () => ModerationCase.fromJson(<String, dynamic>{
          'id': 'case-1',
          'target_type': 'post',
          'target_id': 'post-1',
          'status': 'escalated',
          'created_at': '2026-11-25T09:00:00Z',
          'updated_at': '2026-11-25T09:00:00Z',
          'last_report_at': '2026-11-25T09:00:00Z',
          'report_count': 1,
          'reasons': <String>['spam'],
        }),
        throwsFormatException,
      );
    });

    test('a missing id is rejected', () {
      expect(
        () => ModerationCase.fromJson(<String, dynamic>{
          'target_type': 'post',
          'target_id': 'post-1',
          'status': 'open',
          'created_at': '2026-11-25T09:00:00Z',
          'updated_at': '2026-11-25T09:00:00Z',
          'last_report_at': '2026-11-25T09:00:00Z',
          'report_count': 1,
          'reasons': <String>['spam'],
        }),
        throwsFormatException,
      );
    });

    test('an unknown reason code is rejected', () {
      expect(
        () => ModerationCase.fromJson(<String, dynamic>{
          'id': 'case-1',
          'target_type': 'post',
          'target_id': 'post-1',
          'status': 'open',
          'created_at': '2026-11-25T09:00:00Z',
          'updated_at': '2026-11-25T09:00:00Z',
          'last_report_at': '2026-11-25T09:00:00Z',
          'report_count': 1,
          'reasons': <String>['copyright'],
        }),
        throwsFormatException,
      );
    });

    test('the queue envelope carries total, per-type counts and a cursor', () {
      final ModerationQueuePage page = ModerationQueuePage.fromJson(
        <String, dynamic>{
          'items': <Map<String, dynamic>>[],
          'total': 4,
          'by_type': <String, dynamic>{'post': 3, 'comment': 1, 'profile': 0},
          'next_cursor': '2026-11-25T10:00:00Z|case-2',
        },
      );
      expect(page.items, isEmpty);
      expect(page.total, 4);
      expect(page.byType[ModerationTargetType.post], 3);
      expect(page.byType[ModerationTargetType.comment], 1);
      expect(page.nextCursor, '2026-11-25T10:00:00Z|case-2');
    });

    test('a case detail parses bounded evidence and history', () {
      final ModerationCaseDetail detail = ModerationCaseDetail.fromJson(
        <String, dynamic>{
          'case': <String, dynamic>{
            'id': 'case-1',
            'target_type': 'post',
            'target_id': 'post-1',
            'status': 'open',
            'created_at': '2026-11-25T09:00:00Z',
            'updated_at': '2026-11-25T09:00:00Z',
            'last_report_at': '2026-11-25T09:00:00Z',
            'report_count': 1,
            'reasons': <String>['spam'],
          },
          'target': <String, dynamic>{
            'target_type': 'post',
            'target_id': 'post-1',
            'author_id': 'author-1',
            'author_label': 'Amina',
            'body': 'Excerpt text',
            'truncated': true,
            'visibility': 'hidden',
            'created_at': '2026-11-24T09:00:00Z',
          },
          'reports': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'report-1',
              'reporter_id': 'reporter-1',
              'reason': 'spam',
              'details': null,
              'state': 'open',
              'created_at': '2026-11-25T09:30:00Z',
            },
          ],
          'actions': <Map<String, dynamic>>[],
          'sanctions': <Map<String, dynamic>>[],
        },
      );
      expect(detail.target.truncated, isTrue);
      expect(detail.target.visibility, ContentVisibility.hidden);
      expect(detail.reports.single.reporterId, 'reporter-1');
      expect(detail.reports.single.details, isNull);
      expect(detail.actions, isEmpty);
      expect(detail.sanctions, isEmpty);
    });

    test('a rejection result parses the resulting status and visibility', () {
      final ModerationDecision decision = ModerationDecision.fromJson(
        <String, dynamic>{
          'case_id': 'case-1',
          'action': 'suspend',
          'status': 'actioned',
          'visibility': 'visible',
          'expires_at': '2026-12-02T10:00:00Z',
        },
      );
      expect(decision.action, ModerationActionType.suspend);
      expect(decision.status, ModerationCaseStatus.actioned);
      expect(decision.visibility, ContentVisibility.visible);
      expect(decision.expiresAt, isNotNull);
    });
  });

  group('capability matrix', () {
    test('ADMIN implies every capability, even with no rows', () {
      const StaffIdentity admin = StaffIdentity(role: StaffRole.admin);
      for (final StaffCapability capability in StaffCapability.values) {
        expect(admin.can(capability), isTrue, reason: capability.dbValue);
      }
      expect(admin.canActOn(ModerationTargetType.profile), isTrue);
    });

    test('a moderator only gets the capabilities the server listed', () {
      const StaffIdentity moderator = StaffIdentity(
        role: StaffRole.moderator,
        capabilities: <StaffCapability>{StaffCapability.reportsReview},
      );
      expect(moderator.can(StaffCapability.reportsReview), isTrue);
      expect(moderator.can(StaffCapability.contentHide), isFalse);
      expect(moderator.can(StaffCapability.membersSuspend), isFalse);
      expect(moderator.isStaff, isTrue);
      // Dismiss is possible, so the type is "actionable", but nothing that
      // changes content or a member is.
      expect(moderator.canActOn(ModerationTargetType.profile), isTrue);
      final bool canModerateContent = ModerationActionType.values
          .where((ModerationActionType a) => a.actsOnContent)
          .every(
            (ModerationActionType a) => !moderator.can(a.requiredCapability),
          );
      expect(canModerateContent, isTrue);
    });

    test('a normal account is not staff and cannot act', () {
      expect(StaffIdentity.none.isStaff, isFalse);
      for (final StaffCapability capability in StaffCapability.values) {
        expect(StaffIdentity.none.can(capability), isFalse);
      }
      expect(StaffIdentity.none.canActOn(ModerationTargetType.post), isFalse);
    });

    test('every action names the documented capability', () {
      expect(
        ModerationActionType.dismiss.requiredCapability,
        StaffCapability.reportsReview,
      );
      expect(
        ModerationActionType.hide.requiredCapability,
        StaffCapability.contentHide,
      );
      expect(
        ModerationActionType.restore.requiredCapability,
        StaffCapability.contentHide,
      );
      expect(
        ModerationActionType.remove.requiredCapability,
        StaffCapability.contentRemove,
      );
      expect(
        ModerationActionType.warn.requiredCapability,
        StaffCapability.membersWarn,
      );
      expect(
        ModerationActionType.suspend.requiredCapability,
        StaffCapability.membersSuspend,
      );
    });

    test('content actions do not apply to profiles', () {
      for (final ModerationActionType action in ModerationActionType.values) {
        if (action.actsOnContent) {
          expect(
            action.appliesTo(ModerationTargetType.profile),
            isFalse,
            reason: action.dbValue,
          );
          expect(action.appliesTo(ModerationTargetType.comment), isTrue);
        } else {
          expect(action.appliesTo(ModerationTargetType.profile), isTrue);
        }
      }
    });
  });

  group('reason vocabulary', () {
    test('the dialog and the queue offer identical codes per target', () {
      for (final ReportTarget target in ReportTarget.values) {
        final Set<String> dialogCodes = <String>{
          for (final ReportReason reason in reportReasonsFor(target))
            reason.dbValue,
        };
        final Set<String> queueCodes = <String>{
          for (final ModerationReasonCode code
              in ModerationReasonCode.forTarget(moderationTargetFor(target)))
            code.dbValue,
        };
        expect(queueCodes, dialogCodes, reason: target.name);
      }
    });

    test('P42 reasons all still exist in the unified vocabulary', () {
      for (final ReportTarget target in ReportTarget.values) {
        for (final ReportReason reason in reportReasonsFor(target)) {
          expect(reason.moderationReason.dbValue, reason.dbValue);
        }
      }
    });

    test('decision-only reasons are never offered to a reporter', () {
      for (final ModerationTargetType target in ModerationTargetType.values) {
        final Set<ModerationReasonCode> offered =
            ModerationReasonCode.forTarget(target).toSet();
        expect(offered.contains(ModerationReasonCode.offTopic), isFalse);
        expect(offered.contains(ModerationReasonCode.duplicate), isFalse);
        expect(offered.contains(ModerationReasonCode.noViolation), isFalse);
      }
    });

    test('profile reports cannot claim unsafe media or misinformation', () {
      final Set<ModerationReasonCode> profile = ModerationReasonCode.forTarget(
        ModerationTargetType.profile,
      ).toSet();
      expect(profile.contains(ModerationReasonCode.unsafeMedia), isFalse);
      expect(profile.contains(ModerationReasonCode.misinformation), isFalse);
      expect(profile.contains(ModerationReasonCode.impersonation), isTrue);
    });
  });

  group('failure mapping', () {
    test('the last-ADMIN refusal has its own sentence', () {
      const ModerationException failure = ModerationException(
        'LAST_ADMIN_PROTECTED',
      );
      expect(
        failure.message,
        'The last administrator cannot be removed or demoted.',
      );
      expect(failure.toString(), contains('LAST_ADMIN_PROTECTED'));
    });

    test('an unknown code keeps a neutral sentence', () {
      expect(
        const ModerationException('SOMETHING_NEW').message,
        'That action could not be completed.',
      );
    });

    test('a forbidden call never names the missing capability in the raw', () {
      expect(
        const ModerationException('FORBIDDEN').message,
        'Your role does not allow this action.',
      );
    });
  });
}
