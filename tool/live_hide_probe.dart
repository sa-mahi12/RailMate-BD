// ignore_for_file: depend_on_referenced_packages
// (supabase is a direct transitive of supabase_flutter; this CLI probe runs
// with `dart run`, so it cannot import the Flutter wrapper.)
//
// P44 live probe: private hide-sync Broadcast isolation.
//
// Proves against the hosted project:
//   1. a second client of the SAME account receives a hide/unhide hint on
//      `hide-sync:<uid>` (cross-device sync);
//   2. a DIFFERENT account cannot receive those hints, even when it subscribes
//      to the same topic name;
//   3. a DIFFERENT account cannot write to that topic (RLS on
//      `realtime.messages`), so it cannot spoof a hint.
//
// Credentials come from the environment, never from this file:
//   P44_ALICE_EMAIL / P44_ALICE_PASSWORD
//   P44_BOB_EMAIL   / P44_BOB_PASSWORD
//
// Reads SUPABASE_URL and SUPABASE_ANON_KEY from app.env.json (git-ignored).
// Run: dart run tool/live_hide_probe.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:supabase/supabase.dart';

Future<void> main() async {
  final File configFile = File('app.env.json');
  if (!configFile.existsSync()) {
    stderr.writeln('app.env.json missing');
    exit(2);
  }
  final Map<String, dynamic> config =
      jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
  final String url = (config['SUPABASE_URL'] as String).trim();
  final String anon = (config['SUPABASE_ANON_KEY'] as String).trim();

  final String? aliceEmail = Platform.environment['P44_ALICE_EMAIL'];
  final String? alicePassword = Platform.environment['P44_ALICE_PASSWORD'];
  final String? bobEmail = Platform.environment['P44_BOB_EMAIL'];
  final String? bobPassword = Platform.environment['P44_BOB_PASSWORD'];
  if (aliceEmail == null ||
      alicePassword == null ||
      bobEmail == null ||
      bobPassword == null) {
    stderr.writeln('Missing P44_* environment variables');
    exit(2);
  }

  final SupabaseClient aliceA = SupabaseClient(url, anon);
  final SupabaseClient aliceB = SupabaseClient(url, anon);
  final SupabaseClient bob = SupabaseClient(url, anon);

  final List<String> aliceEvents = <String>[];
  final List<String> bobEvents = <String>[];

  try {
    await aliceA.auth.signInWithPassword(
      email: aliceEmail,
      password: alicePassword,
    );
    await aliceB.auth.signInWithPassword(
      email: aliceEmail,
      password: alicePassword,
    );
    await bob.auth.signInWithPassword(email: bobEmail, password: bobPassword);

    final String aliceId = aliceA.auth.currentUser!.id;
    final String topic = 'hide-sync:$aliceId';

    final RealtimeChannel aliceChannel = aliceA.channel(
      topic,
      opts: const RealtimeChannelConfig(private: true),
    );
    final RealtimeChannel bobChannel = bob.channel(
      topic,
      opts: const RealtimeChannelConfig(private: true),
    );

    aliceChannel.onBroadcast(
      event: 'hide',
      callback: (Map<String, dynamic> payload) {
        aliceEvents.add('hide:${payload['post_id']}');
      },
    );
    aliceChannel.onBroadcast(
      event: 'unhide',
      callback: (Map<String, dynamic> payload) {
        aliceEvents.add('unhide:${payload['post_id']}');
      },
    );
    bobChannel.onBroadcast(
      event: 'hide',
      callback: (Map<String, dynamic> payload) {
        bobEvents.add('hide:${payload['post_id']}');
      },
    );

    aliceChannel.subscribe();
    bobChannel.subscribe();
    await Future<void>.delayed(const Duration(seconds: 2));
    stdout.writeln('alice subscribed');
    stdout.writeln('bob subscribed');

    // 1: alice's second client sends the same hints the app sends.
    final RealtimeChannel sender = aliceB.channel(
      topic,
      opts: const RealtimeChannelConfig(private: true),
    );
    sender.subscribe();
    await Future<void>.delayed(const Duration(seconds: 2));
    await sender.sendBroadcastMessage(
      event: 'hide',
      payload: <String, dynamic>{'post_id': 'p44-probe-post'},
    );
    await _waitFor(() => aliceEvents.contains('hide:p44-probe-post'));
    _expect(
      aliceEvents.contains('hide:p44-probe-post'),
      'same account got hide',
    );
    await sender.sendBroadcastMessage(
      event: 'unhide',
      payload: <String, dynamic>{'post_id': 'p44-probe-post'},
    );
    await _waitFor(() => aliceEvents.contains('unhide:p44-probe-post'));
    _expect(
      aliceEvents.contains('unhide:p44-probe-post'),
      'same account got unhide',
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    _expect(bobEvents.isEmpty, 'other account received nothing');

    // 3: bob cannot write to alice's topic.
    bool bobWriteRejected = false;
    try {
      final RealtimeChannel bobSender = bob.channel(
        topic,
        opts: const RealtimeChannelConfig(private: true),
      );
      bobSender.subscribe();
      await bobSender.sendBroadcastMessage(
        event: 'hide',
        payload: <String, dynamic>{'post_id': 'spoof'},
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      bobWriteRejected = !aliceEvents.contains('hide:spoof');
    } catch (_) {
      bobWriteRejected = true;
    }
    _expect(bobWriteRejected, 'other account cannot spoof a hint');

    stdout.writeln('aliceEvents=$aliceEvents');
    stdout.writeln('bobEvents=$bobEvents');
    stdout.writeln('PASS p44 hide sync broadcast');
  } finally {
    await aliceA.dispose();
    await aliceB.dispose();
    await bob.dispose();
  }
}

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('Timed out waiting for a realtime event');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void _expect(bool condition, String label) {
  if (!condition) throw StateError('FAILED: $label');
  stdout.writeln('ok: $label');
}
