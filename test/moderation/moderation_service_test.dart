/// P43 — service surface: only the documented RPCs, no table writes, no
/// service-role material, and honest error mapping.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

void main() {
  group('RPC surface', () {
    test(
      'every call is one of the documented RPCs, never a table write',
      () async {
        final List<String> called = <String>[];
        final Map<String, Map<String, Object?>> params =
            <String, Map<String, Object?>>{};

        final SupabaseModerationService service =
            SupabaseModerationService.withRpc((
              String function,
              Map<String, Object?> arguments,
            ) async {
              called.add(function);
              params[function] = arguments;
              switch (function) {
                case 'my_staff_identity':
                  return <String, dynamic>{
                    'role': 'MODERATOR',
                    'capabilities': <String>[
                      'reports_review',
                      'audit_read',
                      'members_warn',
                    ],
                  };
                case 'moderation_queue':
                  return <String, dynamic>{
                    'items': <Map<String, dynamic>>[],
                    'total': 0,
                    'by_type': <String, dynamic>{
                      'post': 0,
                      'comment': 0,
                      'profile': 0,
                    },
                    'next_cursor': null,
                  };
                case 'moderation_case':
                  return <String, dynamic>{
                    'case': <String, dynamic>{
                      'id': 'case-1',
                      'target_type': 'post',
                      'target_id': 'post-1',
                      'status': 'open',
                      'created_at': '2026-11-25T09:00:00Z',
                      'updated_at': '2026-11-25T09:00:00Z',
                      'last_report_at': '2026-11-25T09:00:00Z',
                      'report_count': 0,
                      'reasons': <String>[],
                    },
                    'target': <String, dynamic>{
                      'target_type': 'post',
                      'target_id': 'post-1',
                      'visibility': 'visible',
                    },
                    'reports': <Map<String, dynamic>>[],
                    'actions': <Map<String, dynamic>>[],
                    'sanctions': <Map<String, dynamic>>[],
                  };
                case 'moderation_decide':
                  return <String, dynamic>{
                    'case_id': 'case-1',
                    'action': 'warn',
                    'status': 'actioned',
                    'visibility': 'visible',
                    'expires_at': null,
                  };
                case 'moderation_audit':
                  return <String, dynamic>{
                    'items': <Map<String, dynamic>>[],
                    'total': 0,
                    'next_cursor': null,
                  };
                case 'my_report_receipts':
                  return <Map<String, dynamic>>[];
                case 'submit_report':
                  return <String, dynamic>{
                    'case_id': 'case-1',
                    'report_id': 'report-1',
                    'state': 'open',
                  };
                case 'block_user':
                case 'unblock_user':
                  return <String, dynamic>{'blocked': true};
                case 'my_blocks':
                  return <Map<String, dynamic>>[];
                default:
                  throw StateError('unexpected RPC $function');
              }
            });

        final StaffIdentity identity = await service.myIdentity();
        expect(identity.role, StaffRole.moderator);
        expect(identity.can(StaffCapability.membersWarn), isTrue);
        expect(identity.can(StaffCapability.contentHide), isFalse);

        await service.loadOverview(identity: identity);
        await service.queue(
          filter: const ModerationQueueFilter(
            status: ModerationCaseStatus.underReview,
            targetType: ModerationTargetType.comment,
          ),
          cursor: 'cursor-1',
          limit: 10,
        );
        await service.caseDetail('case-1');
        await service.decide(
          caseId: 'case-1',
          action: ModerationActionType.warn,
          reasonCode: ModerationReasonCode.harassment,
          note: '  noted  ',
        );
        await service.audit(cursor: 'audit-cursor', limit: 5);
        await service.myReportReceipts();
        await service.submitReport(
          targetType: ModerationTargetType.comment,
          targetId: 'comment-1',
          reason: ModerationReasonCode.spam,
          details: '  repeated  ',
        );
        await service.blockUser('user-1');
        await service.unblockUser('user-1');
        await service.myBlocks();

        const Set<String> allowed = <String>{
          'my_staff_identity',
          'moderation_queue',
          'moderation_case',
          'moderation_decide',
          'moderation_audit',
          'my_report_receipts',
          'submit_report',
          'block_user',
          'unblock_user',
          'my_blocks',
        };
        expect(called.toSet().difference(allowed), isEmpty);
        expect(called, isNot(contains('moderation_actions')));
        expect(called, isNot(contains('posts')));

        // Parameters are the documented ones, with clipped values.
        expect(params['moderation_queue']!['p_status'], 'under_review');
        expect(params['moderation_queue']!['p_target_type'], 'comment');
        expect(params['moderation_queue']!['p_cursor'], 'cursor-1');
        expect(params['moderation_decide']!['p_action'], 'warn');
        expect(params['moderation_decide']!['p_note'], 'noted');
        expect(params['submit_report']!['p_details'], 'repeated');
        expect(params['submit_report']!['p_target_type'], 'comment');
      },
    );

    test(
      'the overview uses the queue total and skips an unreadable audit',
      () async {
        final List<String> called = <String>[];
        final SupabaseModerationService service =
            SupabaseModerationService.withRpc((
              String function,
              Map<String, Object?> arguments,
            ) async {
              called.add(function);
              if (function == 'moderation_queue') {
                return <String, dynamic>{
                  'items': <Map<String, dynamic>>[],
                  'total': 7,
                  'by_type': <String, dynamic>{
                    'post': 4,
                    'comment': 2,
                    'profile': 1,
                  },
                  'next_cursor': null,
                };
              }
              throw StateError('audit must not be called');
            });

        const StaffIdentity identity = StaffIdentity(
          role: StaffRole.moderator,
          capabilities: <StaffCapability>{StaffCapability.reportsReview},
        );
        final ModerationOverview overview = await service.loadOverview(
          identity: identity,
        );
        expect(overview.openTotal, 7);
        expect(overview.countFor(ModerationTargetType.profile), 1);
        expect(overview.auditAvailable, isFalse);
        expect(overview.recentActions, isEmpty);
        expect(called, <String>['moderation_queue']);
      },
    );
  });

  group('errors', () {
    test('a server code becomes a mapped, human sentence', () async {
      final SupabaseModerationService service =
          SupabaseModerationService.withRpc((
            String function,
            Map<String, Object?> arguments,
          ) async {
            throw const PostgrestException(message: 'LAST_ADMIN_PROTECTED');
          });

      await expectLater(
        service.decide(
          caseId: 'case-1',
          action: ModerationActionType.warn,
          reasonCode: ModerationReasonCode.spam,
        ),
        throwsA(
          isA<ModerationException>()
              .having(
                (ModerationException e) => e.code,
                'code',
                'LAST_ADMIN_PROTECTED',
              )
              .having(
                (ModerationException e) => e.message,
                'message',
                'The last administrator cannot be removed or demoted.',
              ),
        ),
      );
    });

    test('a raw SQL message never reaches the screen', () async {
      final SupabaseModerationService service =
          SupabaseModerationService.withRpc((
            String function,
            Map<String, Object?> arguments,
          ) async {
            throw const PostgrestException(
              message: 'duplicate key value violates unique constraint',
              code: '23505',
            );
          });

      await expectLater(
        service.myReportReceipts(),
        throwsA(
          isA<ModerationException>().having(
            (ModerationException e) => e.code,
            'code',
            'UNKNOWN',
          ),
        ),
      );
    });
  });

  group('secret hygiene', () {
    test('no moderation source mentions a service-role key', () {
      final List<File> files = <File>[
        for (final FileSystemEntity entity in Directory(
          'lib/features/moderation',
        ).listSync(recursive: true))
          if (entity is File && entity.path.endsWith('.dart')) entity,
        File('lib/features/board/moderation/report_dialog.dart'),
      ];
      expect(files.length, greaterThan(10));
      for (final File file in files) {
        final String source = file.readAsStringSync().toLowerCase();
        // Key-material shapes, not the words "service role" in a comment.
        expect(source, isNot(contains('sb_secret_')), reason: file.path);
        expect(
          source,
          isNot(contains('supabase_service_role')),
          reason: file.path,
        );
        expect(source, isNot(contains('eyjhbgncioi')), reason: file.path);
        expect(source, isNot(contains('sk-or-v1')), reason: file.path);
        expect(source, isNot(contains('agentrouter')), reason: file.path);
      }
    });

    test('the client surface has no audit mutation call', () {
      final String source = File(
        'lib/features/moderation/moderation_service.dart',
      ).readAsStringSync();
      // Only RPC calls: no table access and no write builder at all.
      expect(source, isNot(contains('client.from(')));
      expect(source, isNot(contains('.update(')));
      expect(source, isNot(contains('.delete(')));
      expect(source, isNot(contains('.insert(')));
      expect(source, isNot(contains('.upsert(')));
    });
  });
}
