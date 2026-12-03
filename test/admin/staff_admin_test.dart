/// P44 staff administration: models, transport mapping and screen behaviour.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/admin/staff_admin_models.dart';
import 'package:railmate_bd/features/admin/staff_admin_screen.dart';
import 'package:railmate_bd/features/admin/staff_admin_service.dart';
import 'package:railmate_bd/features/moderation/moderation_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const String _adminId = '6a9f953e-03a6-40f6-a949-d88f2f148e82';
const String _modId = 'a18de39f-9e29-437b-9a82-b9d3388f8368';
const String _bobId = '2b99d7c2-ec99-46ca-9bec-a77efad3683a';

Map<String, dynamic> _memberJson({
  String id = _modId,
  String role = 'MODERATOR',
  bool isSelf = false,
  List<String> capabilities = const <String>['reports_review'],
}) => <String, dynamic>{
  'user_id': id,
  'role': role,
  'username': 'mod_p44',
  'display_name': 'Nusrat Jahan',
  'granted_at': '2026-12-03T15:52:09.013238+00:00',
  'is_self': isSelf,
  'capabilities': capabilities,
};

Map<String, dynamic> _auditJson() => <String, dynamic>{
  'id': 'audit-1',
  'action': 'capability_on',
  'role_before': null,
  'role_after': 'MODERATOR',
  'capability': 'reports_review',
  'created_at': '2026-12-03T15:52:15.406551+00:00',
  'actor': 'Nusrat Jahan',
  'target': 'Rakib Hasan',
};

StaffIdentity _adminIdentity() => StaffIdentity.fromJson(<String, dynamic>{
  'role': 'ADMIN',
  'capabilities': <String>['reports_review', 'roles_manage'],
});

/// Minimal moderation transport: only `my_staff_identity` is answered.
ModerationService _identityService(StaffIdentity identity) {
  return SupabaseModerationService.withRpc((String function, params) async {
    if (function == 'my_staff_identity') {
      return <String, dynamic>{
        'role': identity.role?.dbValue,
        'capabilities': <String>[
          for (final StaffCapability capability in identity.capabilities)
            capability.dbValue,
        ],
      };
    }
    throw const StaffAdminException('UNEXPECTED');
  });
}

class _FakeStaffAdmin implements StaffAdminService {
  _FakeStaffAdmin({
    List<StaffMember>? members,
    List<StaffRoleAuditEntry>? audit,
    this.failWith,
  }) : membersList = members ?? <StaffMember>[],
       auditList = audit ?? <StaffRoleAuditEntry>[];

  List<StaffMember> membersList;
  List<StaffRoleAuditEntry> auditList;
  String? failWith;

  final List<String> calls = <String>[];

  @override
  Future<List<StaffMember>> members() async => membersList;

  @override
  Future<List<StaffCandidate>> search(String query) async {
    calls.add('search:$query');
    return <StaffCandidate>[
      const StaffCandidate(
        userId: _bobId,
        username: 'bob_p44',
        displayName: 'Rakib Hasan',
      ),
    ];
  }

  @override
  Future<void> grantRole({
    required String userId,
    required StaffRole role,
  }) async {
    calls.add('grant:$userId:${role.dbValue}');
    if (failWith != null) throw StaffAdminException(failWith!);
  }

  @override
  Future<void> revokeRole(String userId) async {
    calls.add('revoke:$userId');
    if (failWith != null) throw StaffAdminException(failWith!);
  }

  @override
  Future<void> setCapability({
    required String userId,
    required StaffCapability capability,
    required bool enabled,
  }) async {
    calls.add('cap:$userId:${capability.dbValue}:$enabled');
    if (failWith != null) throw StaffAdminException(failWith!);
  }

  @override
  Future<List<StaffRoleAuditEntry>> audit({int limit = 50}) async => auditList;
}

void main() {
  group('models', () {
    test('member parses role, capabilities and self flag', () {
      final StaffMember member = StaffMember.fromJson(
        _memberJson(isSelf: true),
      );
      expect(member.userId, _modId);
      expect(member.role, StaffRole.moderator);
      expect(member.label, 'Nusrat Jahan');
      expect(member.isSelf, isTrue);
      expect(member.capabilities, <StaffCapability>{
        StaffCapability.reportsReview,
      });
    });

    test('member rejects an unknown role instead of guessing', () {
      expect(
        () => StaffMember.fromJson(_memberJson(role: 'OWNER')),
        throwsFormatException,
      );
    });

    test('candidate with no role is a normal account', () {
      final StaffCandidate candidate = StaffCandidate.fromJson(
        <String, dynamic>{
          'user_id': _bobId,
          'username': 'bob_p44',
          'display_name': '',
          'role': null,
        },
      );
      expect(candidate.role, isNull);
      expect(candidate.label, 'bob_p44');
    });

    test('audit row parses action and capability', () {
      final StaffRoleAuditEntry entry = StaffRoleAuditEntry.fromJson(
        _auditJson(),
      );
      expect(entry.action, StaffRoleAction.capabilityOn);
      expect(entry.capability, StaffCapability.reportsReview);
      expect(entry.roleAfter, StaffRole.moderator);
      expect(entry.actor, 'Nusrat Jahan');
    });

    test('audit row rejects an unknown action', () {
      final Map<String, dynamic> json = _auditJson()..['action'] = 'promote';
      expect(() => StaffRoleAuditEntry.fromJson(json), throwsFormatException);
    });

    test('role management capabilities are never offered to moderators', () {
      expect(
        kGrantableStaffCapabilities,
        isNot(contains(StaffCapability.rolesManage)),
      );
      expect(
        kGrantableStaffCapabilities,
        isNot(contains(StaffCapability.settingsManage)),
      );
    });
  });

  group('transport', () {
    test('search below two characters never calls the server', () async {
      final List<String> calls = <String>[];
      final SupabaseStaffAdminService service =
          SupabaseStaffAdminService.withRpc((String function, params) async {
            calls.add(function);
            return <Object?>[];
          });
      expect(await service.search(' a '), isEmpty);
      expect(calls, isEmpty);
    });

    test('grant sends the database role value', () async {
      Map<String, Object?>? seen;
      final SupabaseStaffAdminService service =
          SupabaseStaffAdminService.withRpc((String function, params) async {
            seen = params;
            return <String, dynamic>{'changed': true};
          });
      await service.grantRole(userId: _bobId, role: StaffRole.moderator);
      expect(seen, <String, Object?>{
        'p_user_id': _bobId,
        'p_role': 'MODERATOR',
      });
    });

    test('a Postgres error code becomes an honest public code', () async {
      final SupabaseStaffAdminService service =
          SupabaseStaffAdminService.withRpc((String function, params) async {
            throw const PostgrestException(message: 'LAST_ADMIN_PROTECTED');
          });
      await expectLater(
        service.revokeRole(_adminId),
        throwsA(
          isA<StaffAdminException>().having(
            (StaffAdminException e) => e.code,
            'code',
            'LAST_ADMIN_PROTECTED',
          ),
        ),
      );
    });
  });

  group('screen', () {
    testWidgets('a moderator without roles_manage sees a neutral notice', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StaffAdminScreen(
            identityService: _identityService(
              const StaffIdentity(
                role: StaffRole.moderator,
                capabilities: <StaffCapability>{StaffCapability.reportsReview},
              ),
            ),
            service: _FakeStaffAdmin(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text('Staff roles are not part of your role'),
        findsOneWidget,
      );
      expect(find.text('Add a staff member'), findsNothing);
    });

    testWidgets('an admin sees members and the audit trail', (
      WidgetTester tester,
    ) async {
      final _FakeStaffAdmin fake = _FakeStaffAdmin(
        members: <StaffMember>[
          StaffMember.fromJson(_memberJson(isSelf: true)),
          StaffMember.fromJson(
            _memberJson(id: _adminId, role: 'ADMIN', capabilities: <String>[]),
          ),
        ],
        audit: <StaffRoleAuditEntry>[
          StaffRoleAuditEntry.fromJson(_auditJson()),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: StaffAdminScreen(
            identityService: _identityService(_adminIdentity()),
            service: fake,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('2 staff accounts'), findsOneWidget);
      expect(find.text('Nusrat Jahan'), findsWidgets);
      expect(find.text('Administrator'), findsWidgets);
      expect(find.text('Capability granted'), findsOneWidget);
    });

    testWidgets('granting a role calls the server with the picked role', (
      WidgetTester tester,
    ) async {
      final _FakeStaffAdmin fake = _FakeStaffAdmin(
        members: <StaffMember>[StaffMember.fromJson(_memberJson())],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: StaffAdminScreen(
            identityService: _identityService(_adminIdentity()),
            service: fake,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.enterText(find.byType(TextField), 'bob');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Rakib Hasan'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Moderator').last);
      await tester.pumpAndSettle();

      expect(fake.calls, contains('grant:$_bobId:MODERATOR'));
    });

    testWidgets('last-admin refusal is shown to the operator', (
      WidgetTester tester,
    ) async {
      final _FakeStaffAdmin fake = _FakeStaffAdmin(
        members: <StaffMember>[
          StaffMember.fromJson(_memberJson(role: 'ADMIN', isSelf: true)),
        ],
        failWith: 'LAST_ADMIN_PROTECTED',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: StaffAdminScreen(
            identityService: _identityService(_adminIdentity()),
            service: fake,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byTooltip('Staff actions for Nusrat Jahan'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove role'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove role'));
      await tester.pumpAndSettle();

      expect(find.textContaining('At least one administrator'), findsOneWidget);
    });
  });
}
