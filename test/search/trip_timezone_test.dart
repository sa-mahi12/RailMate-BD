import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/search/models/trip.dart';

/// PostgREST returns `timestamptz` values as `...+00:00`. The app renders the
/// device clock, so the model converts once at parse time; formatting a UTC
/// DateTime directly showed "12:40 AM" for an 06:40 Dhaka departure.
void main() {
  Map<String, dynamic> row({
    String departure = '2026-12-07T00:40:00+00:00',
    String arrival = '2026-12-07T06:00:00+00:00',
  }) => <String, dynamic>{
    'id': 't1',
    'train_name': 'Parabat Express (Demo)',
    'origin_station_id': 'o',
    'destination_station_id': 'd',
    'departure_at': departure,
    'arrival_at': arrival,
    'fare_bdt': 690,
    'active': true,
  };

  test('a UTC column is converted to local time once, at parse', () {
    final Trip trip = Trip.fromMap(row());

    expect(trip.departureAt.isUtc, isFalse);
    expect(trip.arrivalAt.isUtc, isFalse);
    // The absolute instant is unchanged; only the zone differs.
    expect(trip.departureAt.toUtc(), DateTime.utc(2026, 12, 7, 0, 40));
    expect(trip.arrivalAt.toUtc(), DateTime.utc(2026, 12, 7, 6, 0));
    // Duration is absolute, so local conversion never distorts it.
    expect(trip.arrivalAt.difference(trip.departureAt).inMinutes, 320);
  });

  test('a local (offset-less) string is left untouched', () {
    final Trip trip = Trip.fromMap(
      row(departure: '2026-12-07T06:40:00', arrival: '2026-12-07T12:00:00'),
    );

    expect(trip.departureAt.isUtc, isFalse);
    expect(trip.departureAt, DateTime(2026, 12, 7, 6, 40));
  });
}
