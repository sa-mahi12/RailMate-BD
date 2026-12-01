/// P43 - `post-media` becomes a private bucket with visibility-checked
/// signatures.
///
/// Structural assertions only: no test here can prove a hosted Storage state.
/// They exist so the privacy-critical parts cannot silently disappear from the
/// migration - the private bucket switch, the visibility helper, the SELECT
/// policy, the rollback - and so nobody re-adds a world-readable policy by
/// accident. Applied to the hosted project on 2026-12-01
/// (`docs/P43_DATABASE_GATE.md` §9).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final File file = File(
    'supabase/migrations/20261126000004_p43_post_media_visibility.sql',
  );
  final String sql = file.readAsStringSync();
  final List<String> lines = sql.split('\n');

  test('the file exists and records that it was applied', () {
    expect(file.existsSync(), isTrue);
    expect(lines.first.toUpperCase(), contains('APPLIED 2026-12-01'));
  });

  test('it makes the bucket private', () {
    expect(sql, contains('update storage.buckets'));
    expect(sql, contains('set public = false'));
    expect(sql, contains("where id = 'post-media'"));
    // Never the other direction in the forward section.
    final int forward = sql.indexOf('-- ROLLBACK');
    expect(forward, greaterThan(0));
    expect(sql.substring(0, forward), isNot(contains('set public = true')));
  });

  test(
    'the visibility helper is a definer function with an empty search path',
    () {
      expect(
        sql,
        contains(
          'create or replace function public.post_media_visible(p_name text)',
        ),
      );
      expect(sql, contains('security definer'));
      expect(sql, contains("set search_path to ''"));
      expect(
        sql,
        contains(
          'grant execute on function public.post_media_visible(text) to anon, authenticated',
        ),
      );
      expect(
        sql,
        contains(
          'revoke all on function public.post_media_visible(text) from public',
        ),
      );
    },
  );

  test('it reads both the attachment rows and the legacy image column', () {
    expect(sql, contains('from public.post_attachments a'));
    expect(sql, contains('where a.storage_path = p_name'));
    expect(sql, contains('where p.image_path = p_name'));
    expect(sql, contains("p.visibility = 'visible'"));
    expect(sql, contains('p.user_id = (select auth.uid())'));
  });

  test('the read policy is gated on that helper, not just the bucket', () {
    expect(
      sql,
      contains('drop policy if exists post_media_read on storage.objects'),
    );
    expect(sql, contains('create policy post_media_read on storage.objects'));
    expect(sql, contains('and public.post_media_visible(name)'));
  });

  test('upload and delete stay owner-prefix only (unchanged)', () {
    // Exactly one policy is created here - the SELECT one - and it is not an
    // upload or delete grant.
    final String forward = sql.substring(0, sql.indexOf('-- ROLLBACK'));
    expect('create policy'.allMatches(forward).length, 1);
    expect(forward, isNot(contains('for insert')));
    expect(forward, isNot(contains('for delete')));
  });

  test('the lookup is indexed for the policy', () {
    expect(
      sql,
      contains(
        'create index if not exists post_attachments_storage_path_visible_idx',
      ),
    );
  });

  test('it ships a manual rollback restoring the public bucket', () {
    final int rollback = sql.indexOf('-- ROLLBACK');
    expect(rollback, greaterThan(0));
    final String tail = sql.substring(rollback);
    expect(tail, contains('set public = true'));
    expect(
      tail,
      contains('drop function if exists public.post_media_visible(text)'),
    );
    expect(
      tail,
      contains('drop policy if exists post_media_read on storage.objects'),
    );
  });

  test('it warns that the client must deploy first', () {
    expect(sql, contains('AFTER the app + site that sign URLs are'));
  });
}
