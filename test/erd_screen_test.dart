import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/project/erd_screen.dart';

/// R-01: the ERD deliverable.
///
/// The screen draws whatever `scripts/generate_erd.py` wrote, so these tests
/// check the generated asset against the schema it claims to draw, and check
/// that the screen renders both of its views. They do NOT prove that the PDF
/// prints correctly or that the diagram is legible on a phone - that is a
/// device check.
String? _repoRoot() {
  Directory dir = Directory.current;
  for (int i = 0; i < 6; i++) {
    if (File('${dir.path}/docs/architecture/schema.json').existsSync()) {
      return dir.path;
    }
    dir = dir.parent;
  }
  return null;
}

ErdLayout _smallLayout() {
  return const ErdLayout(
    capturedOn: '2026-12-07',
    source: 'hosted Supabase project x, schema public',
    width: 600,
    height: 400,
    tableCount: 2,
    viewCount: 0,
    foreignKeyCount: 1,
    groups: <String, String>{
      'identity': 'Accounts and staff roles',
      'rail': 'Stations, trips, seats and bookings',
    },
    boxes: <ErdBox>[
      ErdBox(
        name: 'profiles',
        kind: 'table',
        group: 'identity',
        x: 10,
        y: 10,
        w: 200,
        h: 60,
        titleBar: 17,
        rows: <ErdRow>[
          ErdRow(
            name: 'id',
            type: 'uuid',
            pk: true,
            uq: false,
            isNote: false,
            y: 33.8,
          ),
          ErdRow(
            name: 'display_name',
            type: 'text',
            pk: false,
            uq: false,
            isNote: false,
            y: 43.5,
          ),
        ],
      ),
      ErdBox(
        name: 'bookings',
        kind: 'table',
        group: 'rail',
        x: 10,
        y: 120,
        w: 200,
        h: 60,
        titleBar: 17,
        rows: <ErdRow>[
          ErdRow(
            name: 'id',
            type: 'uuid',
            pk: true,
            uq: false,
            isNote: false,
            y: 143.8,
          ),
          ErdRow(
            name: 'user_id',
            type: 'uuid',
            pk: false,
            uq: false,
            isNote: false,
            y: 153.5,
          ),
        ],
      ),
    ],
    edges: <ErdEdge>[
      ErdEdge(
        child: 'bookings.user_id',
        parent: 'profiles.id',
        x1: 210,
        y1: 153.5,
        x2: 210,
        y2: 33.8,
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('generated ERD asset', () {
    late String root;

    setUpAll(() {
      final String? found = _repoRoot();
      expect(found, isNotNull, reason: 'run the test from the project root');
      root = found!;
    });

    test('draws every relation declared in the schema', () {
      final Map<String, Object?> schema = jsonDecode(
        File('$root/docs/architecture/schema.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final Map<String, Object?> layout = jsonDecode(
        File('$root/assets/data/erd-layout.json').readAsStringSync(),
      ) as Map<String, Object?>;

      final ErdLayout parsed = ErdLayout.fromJson(layout);
      final List<Object?> relations = schema['relations']! as List<Object?>;
      final List<Object?> foreignKeys = schema['foreignKeys']! as List<Object?>;

      expect(parsed.boxes, hasLength(relations.length));
      expect(parsed.edges, hasLength(foreignKeys.length));

      final Set<String> drawn = parsed.boxes.map((ErdBox b) => b.name).toSet();
      for (final Object? relation in relations) {
        final Map<String, Object?> row = relation! as Map<String, Object?>;
        expect(drawn, contains(row['name']), reason: '${row['name']} is drawn');
      }

      // The counts on the summary card must match what is actually drawn.
      final int tables = relations
          .cast<Map<String, Object?>>()
          .where((Map<String, Object?> r) => r['kind'] == 'table')
          .length;
      final int views = relations
          .cast<Map<String, Object?>>()
          .where((Map<String, Object?> r) => r['kind'] == 'view')
          .length;
      expect(parsed.tableCount, tables);
      expect(parsed.viewCount, views);
      expect(parsed.foreignKeyCount, parsed.edges.length);
    });

    test('every foreign key points at a box that exists', () {
      final Map<String, Object?> layout = jsonDecode(
        File('$root/assets/data/erd-layout.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final ErdLayout parsed = ErdLayout.fromJson(layout);

      for (final ErdEdge edge in parsed.edges) {
        // `auth.users` is a dotted box name, so match the longest box name that
        // prefixes the reference rather than splitting on the first dot.
        bool anchored(String reference) => parsed.boxes.any(
          (ErdBox box) => reference.startsWith('${box.name}.'),
        );
        expect(anchored(edge.child), isTrue, reason: edge.child);
        expect(anchored(edge.parent), isTrue, reason: edge.parent);
      }
    });

    test('boxes stay inside the page and carry their columns', () {
      final Map<String, Object?> layout = jsonDecode(
        File('$root/assets/data/erd-layout.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final ErdLayout parsed = ErdLayout.fromJson(layout);

      for (final ErdBox box in parsed.boxes) {
        expect(box.x, greaterThanOrEqualTo(0), reason: box.name);
        expect(box.y, greaterThanOrEqualTo(0), reason: box.name);
        expect(
          box.x + box.w,
          lessThanOrEqualTo(parsed.width),
          reason: box.name,
        );
        expect(
          box.y + box.h,
          lessThanOrEqualTo(parsed.height),
          reason: box.name,
        );
        expect(box.rows, isNotEmpty, reason: box.name);
        // Views and the external auth table are read-only: no key claim there.
        if (!box.isView && !box.isExternal) {
          expect(
            box.rows.any((ErdRow r) => r.pk),
            isTrue,
            reason: '${box.name} should mark a primary key',
          );
        }
      }
    });

    test('the bundled asset is the one the screen loads', () {
      expect(ErdScreen.assetPath, 'assets/data/erd-layout.json');
      final String pubspec = File('$root/pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('- ${ErdScreen.assetPath}'));
    });
  });

  group('ErdScreen', () {
    testWidgets('renders the summary and the diagram', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: ErdScreen(loader: () async => _smallLayout())),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 tables, 0 views, 1 foreign keys'), findsOneWidget);
      expect(find.textContaining('captured 2026-12-07'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.textContaining('Pinch or use + to zoom'), findsOneWidget);
    });

    testWidgets('Tables view lists the boxes and the relationships', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: ErdScreen(loader: () async => _smallLayout())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Tables'));
      await tester.pumpAndSettle();

      expect(find.text('Accounts and staff roles'), findsOneWidget);
      expect(find.text('profiles'), findsOneWidget);
      expect(find.text('display_name'), findsOneWidget);
      expect(find.text('Relationships (1)'), findsOneWidget);
      expect(find.text('bookings.user_id  →  profiles.id'), findsOneWidget);
    });

    testWidgets('a broken asset shows a retry instead of a blank page', (
      WidgetTester tester,
    ) async {
      int attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: ErdScreen(
            loader: () async {
              attempts++;
              throw const ErdLayoutException('missing asset');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('The diagram data could not be read.'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
    });
  });
}
