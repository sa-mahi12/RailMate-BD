/// P43 fix-ups — the two migrations written during the hosted apply on
/// 2026-12-01 (`docs/P43_DATABASE_GATE.md` §9).
///
/// Each encodes a defect that the post-apply checks caught, so they are pinned
/// structurally: block visibility must stay symmetric in both directions, and
/// anon must not quietly regain `EXECUTE` on the member and staff RPCs (the
/// project's default privileges grant it to every new function in `public`).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final File blocks = File(
    'supabase/migrations/20261126000005_p43_block_visibility_symmetry.sql',
  );
  final File grants = File(
    'supabase/migrations/20261126000006_p43_function_grants.sql',
  );

  test('both fix-up files exist and say so', () {
    for (final File file in <File>[blocks, grants]) {
      expect(file.existsSync(), isTrue, reason: file.path);
      expect(
        file.readAsLinesSync().first.toUpperCase(),
        contains('P43 FIX-UP'),
        reason: file.path,
      );
    }
  });

  test('block visibility matches the pair in both column orders', () {
    final String sql = blocks.readAsStringSync();
    expect(
      sql,
      contains('b.blocker_id = p_blocker and b.blocked_id = p_blocked'),
    );
    expect(
      sql,
      contains('b.blocker_id = p_blocked and b.blocked_id = p_blocker'),
    );
    // Still answers only for the caller, so it cannot probe someone else's list.
    expect(sql, contains('and (select auth.uid()) in (p_blocker, p_blocked)'));
    expect(sql, contains('security definer'));
    expect(sql, contains("set search_path to ''"));
    // anon needs it: `posts_read` is evaluated for signed-out readers too.
    expect(
      sql,
      contains(
        'grant execute on function public.is_blocked(uuid, uuid) to anon, authenticated',
      ),
    );
  });

  test('anon loses EXECUTE on every member and staff RPC', () {
    final String sql = grants.readAsStringSync();
    for (final String signature in <String>[
      'submit_report(text, uuid, text, text)',
      'moderation_queue(text, text, text, integer)',
      'moderation_case(uuid)',
      'moderation_decide(uuid, text, text, text)',
      'moderation_audit(text, integer)',
      'my_report_receipts()',
      'block_user(uuid)',
      'unblock_user(uuid)',
      'my_blocks()',
      'staff_role()',
      'is_suspended()',
      'reorder_post_attachments(uuid, uuid[])',
    ]) {
      expect(
        sql,
        contains('revoke execute on function public.$signature from anon;'),
        reason: signature,
      );
    }
  });

  test('anon keeps the four helpers the gate and Storage policy need', () {
    final String sql = grants.readAsStringSync();
    for (final String keep in <String>[
      'is_staff',
      'is_blocked',
      'my_staff_identity',
      'post_media_visible',
    ]) {
      expect(sql, contains(keep));
      expect(
        sql,
        isNot(contains('revoke execute on function public.$keep(')),
        reason: keep,
      );
    }
  });
}
