/// P43 — the client visibility guard keeps hidden/removed rows off the screen.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/moderation/moderation_models.dart';
import 'package:railmate_bd/features/moderation/visibility.dart';

void main() {
  group('row visibility', () {
    test('a visible row is readable by anyone, signed in or not', () {
      final Map<String, dynamic> row = <String, dynamic>{
        'user_id': 'author',
        'visibility': 'visible',
      };
      expect(canReadRow(row, viewerId: null), isTrue);
      expect(canReadRow(row, viewerId: 'reader'), isTrue);
      expect(canReadRow(row, viewerId: 'author'), isTrue);
    });

    test('hidden and removed rows are readable only by their author', () {
      for (final String state in <String>['hidden', 'removed']) {
        final Map<String, dynamic> row = <String, dynamic>{
          'user_id': 'author',
          'visibility': state,
        };
        expect(canReadRow(row, viewerId: 'author'), isTrue, reason: state);
        expect(canReadRow(row, viewerId: 'reader'), isFalse, reason: state);
        expect(canReadRow(row, viewerId: null), isFalse, reason: state);
      }
    });

    test('a legacy row without the column still reads as visible', () {
      expect(
        canReadRow(<String, dynamic>{'user_id': 'author'}, viewerId: 'reader'),
        isTrue,
      );
      expect(visibilityOf(<String, dynamic>{}), ContentVisibility.visible);
    });

    test('an unknown future value is not silently treated as withheld', () {
      // The server's read policy is what keeps an unknown state away; locally
      // the safest non-destructive reading is "not ours to hide".
      expect(
        visibilityOf(<String, dynamic>{'visibility': 'quarantined'}),
        ContentVisibility.visible,
      );
    });

    test('visibleRows drops withheld rows and keeps order', () {
      final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[
        <String, dynamic>{'id': 'a', 'user_id': 'u1', 'visibility': 'visible'},
        <String, dynamic>{'id': 'b', 'user_id': 'u2', 'visibility': 'hidden'},
        <String, dynamic>{'id': 'c', 'user_id': 'u1', 'visibility': 'removed'},
        <String, dynamic>{'id': 'd', 'user_id': 'u3'},
      ];

      expect(
        visibleRows(
          rows,
          viewerId: 'u1',
        ).map((Map<String, dynamic> r) => r['id']),
        <String>['a', 'c', 'd'],
      );
      expect(
        visibleRows(
          rows,
          viewerId: 'u2',
        ).map((Map<String, dynamic> r) => r['id']),
        <String>['a', 'b', 'd'],
      );
      expect(
        visibleRows(
          rows,
          viewerId: null,
        ).map((Map<String, dynamic> r) => r['id']),
        <String>['a', 'd'],
      );
    });

    test('the author column is configurable for a different table', () {
      final Map<String, dynamic> row = <String, dynamic>{
        'owner_id': 'author',
        'moderated_visibility': 'hidden',
      };
      expect(
        canReadRow(
          row,
          viewerId: 'author',
          authorKey: 'owner_id',
          visibilityKey: 'moderated_visibility',
        ),
        isTrue,
      );
      expect(
        canReadRow(
          row,
          viewerId: 'reader',
          authorKey: 'owner_id',
          visibilityKey: 'moderated_visibility',
        ),
        isFalse,
      );
    });
  });
}
