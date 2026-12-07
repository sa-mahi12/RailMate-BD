import 'package:flutter/material.dart';

import '../../design/design.dart';
import '../../design/state/state.dart';
import 'ml/trip_ranker.dart' show mlRankingAppliedNote;
import 'models/trip.dart';
import 'search_date_utils.dart';
import 'search_state.dart';

const Color _primaryTeal = Color(0xFF0E5A66);
const Color _pageBackground = Color(0xFFF4F7F9);

/// Ref-1 search-results screen: route header card (station codes plus
/// date/passengers/class), a horizontal date strip, and train cards
/// (name, BDT fare, times, duration, coach info).
///
/// Tapping a train card calls [onSelectTrip] so the host can push seat
/// selection. [onRetry] defaults to re-running the last search;
/// [onDateSelected] defaults to selecting the date and re-searching.
/// Empty results render "No trains on this route/date"; network and
/// timeout failures render an error state with a retry button — a timeout
/// is never shown as "no trains".
///
/// V4 P13 polish (behavior unchanged): fixed-size skeletons while loading,
/// the P26 [ErrorState]/[EmptyState] for error/empty (timeout vs generic
/// copy preserved verbatim), a [StaggeredList] entrance over the trip
/// cards, and [PressScale] on trip cards and date-strip cells.
class SearchResultsScreen extends StatelessWidget {
  final SearchState state;
  final ValueChanged<Trip> onSelectTrip;
  final VoidCallback? onRetry;
  final ValueChanged<DateTime>? onDateSelected;

  /// Test seam for "has this train already left?" — production leaves this
  /// null and the screen uses [DateTime.now].
  final DateTime Function()? clock;

  const SearchResultsScreen({
    super.key,
    required this.state,
    required this.onSelectTrip,
    this.onRetry,
    this.onDateSelected,
    this.clock,
  });

  Future<void> _changeDate(DateTime date) async {
    if (onDateSelected != null) {
      onDateSelected!(date);
    } else {
      state.selectDate(date);
      await state.search();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBackground,
      appBar: AppBar(
        backgroundColor: _primaryTeal,
        foregroundColor: Colors.white,
        title: const Text('Search Results'),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.only(
            bottomLeft: Radius.circular(24),
            bottomRight: Radius.circular(24),
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          return Column(
            children: [
              FadeSlideIn(child: _buildRouteHeader()),
              FadeSlideIn(
                delay: const Duration(milliseconds: 40),
                child: _buildDateStrip(),
              ),
              Expanded(child: _buildBody(context)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildRouteHeader() {
    final originId =
        state.origin?.id ?? state.results.firstOrNull?.originStationId ?? '';
    final destinationId =
        state.destination?.id ??
        state.results.firstOrNull?.destinationStationId ??
        '';
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state.stationCode(originId),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      state.stationName(originId),
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.train, color: _primaryTeal),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      state.stationCode(destinationId),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      state.stationName(destinationId),
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Date',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  Text(
                    formatJourneyDate(state.selectedDate),
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
              // Passengers and class are not search inputs, and the result
              // rows carry no class field, so this summary shows only the
              // real criterion: the date.
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Fares',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  Text('Demo only', style: TextStyle(fontSize: 12)),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDateStrip() {
    final days = dateStrip(state.selectedDate);
    return SizedBox(
      height: 64,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: days.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final day = days[index];
          final selected = dayStartOf(day) == dayStartOf(state.selectedDate);
          return PressScale(
            onTap: () => _changeDate(day),
            child: Container(
              width: 56,
              decoration: BoxDecoration(
                color: selected ? _primaryTeal : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: selected ? _primaryTeal : Colors.grey.shade300,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    day.day.toString().padLeft(2, '0'),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: selected ? Colors.white : Colors.black87,
                    ),
                  ),
                  Text(
                    formatJourneyDate(day).split(',').first,
                    style: TextStyle(
                      fontSize: 11,
                      color: selected ? Colors.white70 : Colors.grey,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (state.isLoading && state.results.isEmpty) {
      return const _ResultsLoadingSkeleton();
    }
    if (state.status == SearchStatus.error) {
      final isTimeout = state.errorKind == SearchErrorKind.timeout;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ErrorState(
            icon: Icons.cloud_off_outlined,
            title: 'Search failed',
            message: isTimeout
                ? 'The request timed out. Please check your connection and try again.'
                : 'Something went wrong while searching. Please try again.',
            retryLabel: 'Retry',
            onRetry: onRetry ?? state.retry,
          ),
        ),
      );
    }
    if (state.isEmpty ||
        (state.status == SearchStatus.loaded && state.results.isEmpty)) {
      return const Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(24),
          child: EmptyState(
            icon: Icons.train_outlined,
            title: 'No trains on this route/date',
            message: 'Try another date or route.',
          ),
        ),
      );
    }
    final String? rankingNote = state.rankingNote;
    final DateTime now = (clock ?? DateTime.now)();
    return Column(
      children: [
        // P25: always say WHICH ranking produced this list. When smart
        // ranking ran the user gets a positive, honest confirmation; when it
        // could not, the F17 honesty caption stays. Nothing here claims a
        // capability the device did not actually use.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: _RankingCaption(note: rankingNote),
        ),
        Expanded(
          child: StaggeredList(
            padding: const EdgeInsets.all(16),
            itemCount: state.results.length,
            itemBuilder: (context, index) {
              final trip = state.results[index];
              final bool departed = trip.departureAt.isBefore(now);
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _TripCard(
                  trip: trip,
                  departed: departed,
                  originCode: state.stationCode(trip.originStationId),
                  originName: state.stationName(trip.originStationId),
                  destinationCode: state.stationCode(trip.destinationStationId),
                  destinationName: state.stationName(trip.destinationStationId),
                  onTap: () {
                    if (departed) {
                      // The server refuses to book a departed trip
                      // (TRIP_UNAVAILABLE). Say that here instead of letting
                      // the passenger walk through seat selection and
                      // payment only to fail at the end.
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          SnackBar(
                            content: Text(
                              'This train departed at '
                              '${formatTime12(trip.departureAt)}. '
                              'Pick a later departure or another date.',
                            ),
                          ),
                        );
                      return;
                    }
                    onSelectTrip(trip);
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TripCard extends StatelessWidget {
  final Trip trip;
  final bool departed;
  final String originCode;
  final String originName;
  final String destinationCode;
  final String destinationName;
  final VoidCallback onTap;

  const _TripCard({
    required this.trip,
    this.departed = false,
    required this.originCode,
    required this.originName,
    required this.destinationCode,
    required this.destinationName,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: departed ? 0.55 : 1,
      child: PressScale(
        onTap: onTap,
        child: Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        trip.trainName,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    if (departed) ...<Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE7ECEF),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Departed',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF5A6B73),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      'BDT ${trip.fareBdt}',
                      style: const TextStyle(
                        color: _primaryTeal,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            originCode,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            originName,
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.east,
                      size: 16,
                      color: Colors.grey,
                      semanticLabel: 'to',
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            destinationCode,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            destinationName,
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatTime12(trip.departureAt),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Text(
                          formatShortDate(trip.departureAt),
                          style: const TextStyle(
                            color: Colors.grey,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    Column(
                      children: [
                        const Icon(Icons.train, color: _primaryTeal, size: 20),
                        Text(
                          formatDuration(trip.departureAt, trip.arrivalAt),
                          style: const TextStyle(
                            color: Colors.grey,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          formatTime12(trip.arrivalAt),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Text(
                          formatShortDate(trip.arrivalAt),
                          style: const TextStyle(
                            color: Colors.grey,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// P25 ranking caption: names the ranking that produced the visible list.
///
/// Two honest cases, both rendered from real state (never a fixed string):
/// * [note] non-null -> on-device TFLite smart ranking did not run, so the
///   list is the unranked fetch order. Shows [smartRankingUnavailableNote]
///   verbatim (the F17 contract that its test pins).
/// * [note] null -> the list WAS ordered by the bundled on-device model.
///   This states only what a reader can check — that an on-device model
///   re-ordered the live departures — and the `ML` tag distinguishes it at a
///   glance from the unranked fallback.
class _RankingCaption extends StatelessWidget {
  final String? note;

  const _RankingCaption({required this.note});

  @override
  Widget build(BuildContext context) {
    final bool ranked = note == null;
    final Color tint = ranked
        ? const Color(0xFF1E9E6A)
        : const Color(0xFF8A9BA3);
    return FadeSlideIn(
      child: Row(
        children: <Widget>[
          Icon(
            ranked ? Icons.auto_awesome : Icons.info_outline,
            size: 14,
            color: tint,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              ranked ? mlRankingAppliedNote : note!,
              style: TextStyle(fontSize: 12, color: tint),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fixed-size shimmer cards shown while results load. Static under reduced
/// motion; the layout does not jump when the real trip cards arrive.
class _ResultsLoadingSkeleton extends StatelessWidget {
  const _ResultsLoadingSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: const [
        SkeletonBlock(height: 170, borderRadius: 16),
        SizedBox(height: 12),
        SkeletonBlock(height: 170, borderRadius: 16),
        SizedBox(height: 12),
        SkeletonBlock(height: 170, borderRadius: 16),
      ],
    );
  }
}
