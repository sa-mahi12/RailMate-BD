import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/app/dependencies.dart';
import 'package:railmate_bd/app/home_shell.dart';
import 'package:railmate_bd/features/auth/auth_repository.dart';
import 'package:railmate_bd/features/auth/auth_state.dart';
import 'package:railmate_bd/features/board/post/post.dart';
import 'package:railmate_bd/features/board/post/post_feed_state.dart';
import 'package:railmate_bd/features/search/models/station.dart';
import 'package:railmate_bd/features/search/models/trip.dart';
import 'package:railmate_bd/features/search/search_repository.dart';

/// Board freshness regression (2026-12-07 two-account test).
///
/// Realtime only delivers changes while its socket is connected; Supabase
/// never replays the events that happened while the app was backgrounded or
/// offline. The feed therefore has to re-read the newest page on resume and
/// when the reader returns to the Board tab. Before the fix the feed kept the
/// rows it had loaded at startup, so posts created from another account (or
/// on the public site) only appeared after a manual pull-to-refresh — exactly
/// what the phone test reported.
class _LoggedOutClient implements AuthClient {
  @override
  Future<AuthUser?> signUp({
    required String email,
    required String password,
    String? fullName,
    String? phone,
    String? username,
  }) => throw UnimplementedError();

  @override
  Future<AuthUser?> signIn({required String email, required String password}) =>
      throw UnimplementedError();

  @override
  Future<void> signOut() async {}

  @override
  AuthUser? get currentUser => null;

  @override
  Stream<AuthUser?> authStateChanges() => const Stream.empty();

  @override
  Future<AuthUser?> refreshSession() async => null;

  @override
  Future<void> resendConfirmation(String email) async {}

  @override
  Future<AuthUser?> verifyEmailOtp({
    required String email,
    required String token,
  }) => throw UnimplementedError();

  @override
  Future<void> requestPasswordReset(String email) async {}

  @override
  Future<void> updatePassword({required String newPassword}) async {}
}

class _ThrowingSearchApi implements SearchApi {
  @override
  Future<List<Station>> fetchStations() =>
      throw const NetworkError('test: no backend');

  @override
  Future<List<Trip>> searchTrips({
    required String originId,
    required String destinationId,
    required DateTime date,
  }) => throw const NetworkError('test: no backend');
}

AppDependencies _deps() => AppDependencies.test(
  auth: AuthState(repository: AuthRepository(client: _LoggedOutClient())),
  searchApi: _ThrowingSearchApi(),
);

/// Counts how many times the shell asks the feed for rows.
PostFeedState _countingFeed(List<int> reads) => PostFeedState(
  fetchPosts: ({int limit = PostFeedState.defaultLimit}) async {
    reads[0]++;
    return const <Post>[];
  },
);

Future<void> _pump(
  WidgetTester tester,
  PostFeedState feed,
  DateTime Function() clock,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: HomeShell(dependencies: _deps(), boardFeed: feed, clock: clock),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('resuming the app re-reads a stale board feed', (
    WidgetTester tester,
  ) async {
    final List<int> reads = <int>[0];
    DateTime now = DateTime(2026, 12, 7, 22);
    await _pump(tester, _countingFeed(reads), () => now);

    expect(reads[0], 1, reason: 'one initial load at shell startup');

    // Older than the freshness window, so the resume must re-read.
    now = now.add(const Duration(seconds: 30));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(reads[0], 2, reason: 'resume re-reads missed posts');
  });

  testWidgets('opening the Board tab re-reads a stale feed', (
    WidgetTester tester,
  ) async {
    final List<int> reads = <int>[0];
    DateTime now = DateTime(2026, 12, 7, 22);
    await _pump(tester, _countingFeed(reads), () => now);

    expect(reads[0], 1);

    now = now.add(const Duration(seconds: 30));
    await tester.tap(find.text('Board'));
    await tester.pumpAndSettle();

    expect(reads[0], 2, reason: 'tab entry re-reads missed posts');
  });
}
