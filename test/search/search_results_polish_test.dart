import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/design/design.dart';
import 'package:railmate_bd/features/search/ml/trip_ranker.dart'
    show mlRankingAppliedNote, smartRankingUnavailableNote;
import 'package:railmate_bd/features/search/models/station.dart';
import 'package:railmate_bd/features/search/models/trip.dart';
import 'package:railmate_bd/features/search/search_repository.dart';
import 'package:railmate_bd/features/search/search_results_screen.dart';
import 'package:railmate_bd/features/search/search_state.dart';

/// V4 P13 widget pins: results loading skeleton, timeout-vs-generic error
/// copy with retry, empty copy, and trip-card tap selection.
void main() {
  const origin = Station(id: 'o', code: 'DAC', name: 'Dhaka');
  const destination = Station(id: 'd', code: 'CGP', name: 'Chattogram');

  Trip trip(String id, String name) => Trip(
    id: id,
    trainName: name,
    originStationId: 'o',
    destinationStationId: 'd',
    departureAt: DateTime(2026, 10, 6, 7, 0),
    arrivalAt: DateTime(2026, 10, 6, 12, 30),
    fareBdt: 625,
    active: true,
  );

  SearchState stateWith({
    SearchStatus status = SearchStatus.loaded,
    SearchErrorKind errorKind = SearchErrorKind.none,
    List<Trip> results = const <Trip>[],
  }) {
    final state = SearchState(api: _NeverApi());
    state
      ..stations = const [origin, destination]
      ..origin = origin
      ..destination = destination
      ..results = results
      ..status = status
      ..errorKind = errorKind;
    return state;
  }

  Future<void> pumpResults(
    WidgetTester tester,
    SearchState state, {
    void Function(Trip)? onSelect,
    DateTime Function()? clock,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SearchResultsScreen(
          state: state,
          // The fixture trains depart 07:00 on 2026-10-06; pin "now" just
          // before that so a card is bookable unless a test says otherwise.
          clock: clock ?? () => DateTime(2026, 10, 6, 6, 0),
          onSelectTrip: onSelect ?? (_) {},
        ),
      ),
    );
    // Let one-shot entrance delays (e.g. the date strip's 40 ms stagger)
    // elapse so no fake timer outlives the test.
    await tester.pump(const Duration(milliseconds: 100));
  }

  group('P25 ranking caption honesty', () {
    test('ml note and fallback note never both claim ranking', () {
      // Exactly one of the two captions claims an ML order, so the UI can
      // never show a confident "ML ordered this" beside an unranked list.
      expect(mlRankingAppliedNote, isNot(contains('unavailable')));
      expect(mlRankingAppliedNote, contains('on-device'));
      expect(mlRankingAppliedNote, contains('demonstration data'));
      expect(smartRankingUnavailableNote, contains('unranked'));
      expect(
        mlRankingAppliedNote.contains('demonstration data'),
        smartRankingUnavailableNote.contains('demonstration data'),
      );
    });

    testWidgets('null note shows the applied-ML caption', (
      WidgetTester tester,
    ) async {
      final state = stateWith(results: [trip('t1', 'Padma Express (Demo)')])
        ..rankingNote = null;
      addTearDown(state.dispose);
      await pumpResults(tester, state);
      expect(find.text(mlRankingAppliedNote), findsOneWidget);
    });

    testWidgets('fallback note keeps the F17 caption verbatim', (
      WidgetTester tester,
    ) async {
      final state = stateWith(results: [trip('t1', 'Padma Express (Demo)')])
        ..rankingNote = smartRankingUnavailableNote;
      addTearDown(state.dispose);
      await pumpResults(tester, state);
      expect(find.text(smartRankingUnavailableNote), findsOneWidget);
      expect(find.text(mlRankingAppliedNote), findsNothing);
    });
  });

  group('P13 search results presentation', () {
    testWidgets('loading shows skeletons', (WidgetTester tester) async {
      final state = stateWith(status: SearchStatus.loading);
      addTearDown(state.dispose);
      await pumpResults(tester, state);
      expect(find.byType(SkeletonBlock), findsWidgets);
    });

    testWidgets('timeout error keeps its distinct copy', (
      WidgetTester tester,
    ) async {
      final state = stateWith(
        status: SearchStatus.error,
        errorKind: SearchErrorKind.timeout,
      );
      addTearDown(state.dispose);
      await pumpResults(tester, state);
      expect(find.text('Search failed'), findsOneWidget);
      expect(
        find.text(
          'The request timed out. Please check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('generic error keeps its distinct copy', (
      WidgetTester tester,
    ) async {
      final state = stateWith(
        status: SearchStatus.error,
        errorKind: SearchErrorKind.network,
      );
      addTearDown(state.dispose);
      await pumpResults(tester, state);
      expect(
        find.text('Something went wrong while searching. Please try again.'),
        findsOneWidget,
      );
    });

    testWidgets('empty keeps the no-trains copy', (WidgetTester tester) async {
      final state = stateWith();
      addTearDown(state.dispose);
      await pumpResults(tester, state);
      expect(find.text('No trains on this route/date'), findsOneWidget);
      expect(find.text('Try another date or route.'), findsOneWidget);
    });

    testWidgets('trip card tap selects with press feedback', (
      WidgetTester tester,
    ) async {
      final state = stateWith(results: [trip('t1', 'Padma Express (Demo)')]);
      addTearDown(state.dispose);
      Trip? selected;
      await pumpResults(tester, state, onSelect: (t) => selected = t);
      await tester.pumpAndSettle();
      expect(find.byType(PressScale), findsWidgets);
      await tester.tap(find.text('Padma Express (Demo)'));
      await tester.pumpAndSettle();
      expect(selected?.id, 't1');
    });

    testWidgets('a departed train is labelled and cannot open booking', (
      WidgetTester tester,
    ) async {
      final state = stateWith(results: [trip('t1', 'Padma Express (Demo)')]);
      addTearDown(state.dispose);
      Trip? selected;
      // 07:20 is after the fixture's 07:00 departure: the server would
      // refuse with TRIP_UNAVAILABLE, so the UI must say so up front.
      await pumpResults(
        tester,
        state,
        onSelect: (t) => selected = t,
        clock: () => DateTime(2026, 10, 6, 7, 20),
      );
      await tester.pumpAndSettle();

      expect(find.text('Departed'), findsOneWidget);

      await tester.tap(find.text('Padma Express (Demo)'));
      await tester.pumpAndSettle();

      expect(selected, isNull, reason: 'no seat/payment walk for a gone train');
      expect(
        find.textContaining('Pick a later departure or another date.'),
        findsOneWidget,
      );
    });
  });
}

class _NeverApi implements SearchApi {
  @override
  Future<List<Station>> fetchStations() => Future.value(const <Station>[]);

  @override
  Future<List<Trip>> searchTrips({
    required String originId,
    required String destinationId,
    required DateTime date,
  }) => Future.value(const <Trip>[]);
}
