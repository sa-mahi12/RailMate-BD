/// P43 — the migration is a reviewed draft, and stays one until the
/// coordinator applies it.
///
/// These assertions are structural, not behavioural: no test here can prove a
/// hosted database state. They exist so the draft banner, the rollback and the
/// object list cannot silently disappear from the file, and so the historic
/// P42 backfill cannot be un-commented by accident.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final File file = File(
    'supabase/migrations/20261126000003_p43_moderation_console.sql',
  );
  final String sql = file.readAsStringSync();
  final List<String> lines = sql.split('\n');

  test('the file exists and is marked DRAFT / NOT APPLIED', () {
    expect(file.existsSync(), isTrue);
    expect(lines.first.toUpperCase(), contains('DRAFT / NOT APPLIED'));
    expect(
      sql.toLowerCase(),
      contains('nothing in this file has been applied'),
    );
  });

  test('it ships a manual rollback covering every new object', () {
    expect(sql, contains('ROLLBACK'));
    for (final String object in <String>[
      'staff_roles',
      'staff_capabilities',
      'moderation_cases',
      'moderation_reports',
      'moderation_actions',
      'user_sanctions',
      'user_blocks',
    ]) {
      expect(
        sql,
        contains('drop table if exists public.$object;'),
        reason: object,
      );
    }
    // The P42 read surface is restored by the rollback, unchanged.
    expect(sql, contains('create policy posts_read on public.posts'));
    expect(
      sql,
      contains('create policy attachments_read on public.post_attachments'),
    );
  });

  test('it declares the whole object list from the packet', () {
    for (final String object in <String>[
      'public.is_staff',
      'public.staff_role',
      'public.is_blocked',
      'public.moderation_queue',
      'public.moderation_case',
      'public.moderation_decide',
      'public.moderation_audit',
      'public.my_report_receipts',
      'public.block_user',
      'public.unblock_user',
      'public.my_blocks',
      'public.submit_report',
      'public.my_staff_identity',
    ]) {
      expect(sql, contains(object), reason: object);
    }
  });

  test('every new table has row level security enabled', () {
    final int enabled =
        <String>[
          'staff_roles',
          'staff_capabilities',
          'moderation_cases',
          'moderation_reports',
          'moderation_actions',
          'user_sanctions',
          'user_blocks',
        ].where((String table) {
          return sql.contains(
                'alter table public.$table enable row level security;',
              ) ||
              sql.contains(
                'alter table public.$table\n  enable row level security;',
              );
        }).length;
    expect(enabled, 7);
  });

  test('the audit table is append-only by trigger and by grant', () {
    expect(sql, contains('MODERATION_AUDIT_IMMUTABLE'));
    expect(sql, contains('moderation_actions_immutable'));
    expect(sql, contains('revoke update, delete on public.moderation_actions'));
  });

  test('suspensions cannot be permanent', () {
    expect(sql, contains("interval '30 days'"));
    expect(sql, contains('user_sanctions_expiry_chk'));
    expect(sql, contains("kind = 'suspension'"));
  });

  test('the P42 backfill stays commented out', () {
    final bool hasLiveBackfill = lines.any(
      (String line) =>
          !line.trimLeft().startsWith('--') &&
          line.contains(
            'insert into public.moderation_cases (target_type, target_id, '
            'status',
          ),
    );
    expect(
      hasLiveBackfill,
      isFalse,
      reason: 'the backfill must not run as part of this migration',
    );
    expect(sql, contains('Historic P42 reports are NOT in this queue'));
  });
}
