import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/app/dependencies.dart';

/// The `book-trip` Edge Function returns a real reason with every non-2xx.
/// The client used to collapse every status into the generic
/// "The booking could not be completed" sentence, which hid the difference
/// between "seats taken", "train already left" and "sign in again".
void main() {
  test('the Edge body code wins over the HTTP status', () {
    expect(
      bookingErrorCode(409, <String, dynamic>{'code': 'TRIP_UNAVAILABLE'}),
      'TRIP_UNAVAILABLE',
    );
    expect(
      bookingErrorCode(409, <String, dynamic>{'code': 'SEAT_UNAVAILABLE'}),
      'SEAT_UNAVAILABLE',
    );
    expect(
      bookingErrorCode(400, <String, dynamic>{'code': 'INVALID_REQUEST'}),
      'INVALID_REQUEST',
    );
    expect(
      bookingErrorCode(409, <String, dynamic>{'code': 'IDEMPOTENCY_CONFLICT'}),
      'IDEMPOTENCY_CONFLICT',
    );
  });

  test('auth failures always map to UNAUTHORIZED', () {
    expect(bookingErrorCode(401, null), 'UNAUTHORIZED');
    expect(bookingErrorCode(403, null), 'UNAUTHORIZED');
    // Even a misleading body never turns an auth failure into a booking code.
    expect(
      bookingErrorCode(401, <String, dynamic>{'code': 'SEAT_UNAVAILABLE'}),
      'UNAUTHORIZED',
    );
  });

  test('missing or malformed bodies fall back honestly', () {
    expect(bookingErrorCode(409, null), 'BOOKING_FAILED');
    expect(bookingErrorCode(409, 'plain text'), 'BOOKING_FAILED');
    expect(
      bookingErrorCode(409, <String, dynamic>{'code': ''}),
      'BOOKING_FAILED',
    );
    expect(bookingErrorCode(429, null), 'RATE_LIMITED');
  });

  test('each mapped code has a distinct honest sentence', () {
    final Set<String> messages = <String>{
      for (final String code in <String>[
        'TRIP_UNAVAILABLE',
        'SEAT_UNAVAILABLE',
        'IDEMPOTENCY_CONFLICT',
        'RATE_LIMITED',
        'UNAUTHORIZED',
        'BOOKING_FAILED',
      ])
        BookingSubmitException(code).message,
    };
    expect(messages.length, 6);
  });
}
