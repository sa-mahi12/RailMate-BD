import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/project/erd_screen.dart';

/// R-01: the ERD deliverable.
///
/// The screen replays the drawing operations that `scripts/generate_erd.py`
/// wrote, and the PDF is built from those same operations. These tests check
/// the generated asset against the schema it claims to draw, check that every
/// op stays on the page, and check that the screen renders both of its views.
///
/// They do NOT prove that the PDF prints correctly or that the diagram is
/// legible on a phone - that is a device check.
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

Map<String, Object?> _readJson(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

/// Every text string drawn on a page, in draw order.
List<String> _texts(ErdPage page) => <String>[
  for (final ErdOp op in page.ops)
    if (op is ErdTextOp) op.text,
];

/// The bounding box of everything a page draws, for on-page checks.
({double left, double top, double right, double bottom}) _bounds(ErdPage page) {
  double left = double.infinity;
  double top = double.infinity;
  double right = double.negativeInfinity;
  double bottom = double.negativeInfinity;
  void include(double x, double y) {
    left = x < left ? x : left;
    top = y < top ? y : top;
    right = x > right ? x : right;
    bottom = y > bottom ? y : bottom;
  }

  for (final ErdOp op in page.ops) {
    switch (op) {
      case ErdRectOp():
        include(op.x, op.y);
        include(op.x + op.w, op.y + op.h);
      case ErdLineOp():
        include(op.x1, op.y1);
        include(op.x2, op.y2);
      case ErdTextOp():
        include(op.x, op.y);
    }
  }
  return (left: left, top: top, right: right, bottom: bottom);
}

ErdLayout _smallLayout() {
  const List<ErdColumn> profiles = <ErdColumn>[
    ErdColumn(name: 'id', type: 'uuid', pk: true, uq: false, isNote: false),
    ErdColumn(
      name: 'display_name',
      type: 'text',
      pk: false,
      uq: false,
      isNote: false,
    ),
  ];
  const List<ErdColumn> bookings = <ErdColumn>[
    ErdColumn(name: 'id', type: 'uuid', pk: true, uq: false, isNote: false),
    ErdColumn(
      name: 'user_id',
      type: 'uuid',
      pk: false,
      uq: false,
      isNote: false,
    ),
  ];
  return const ErdLayout(
    capturedOn: '2026-12-07',
    source: 'hosted Supabase project x, schema public',
    width: 600,
    height: 400,
    groups: <String, String>{
      'identity': 'Accounts and staff roles',
      'rail': 'Stations, trips, seats and bookings',
    },
    tableCount: 2,
    viewCount: 0,
    foreignKeyCount: 1,
    relations: <ErdRelation>[
      ErdRelation(
        name: 'profiles',
        kind: 'table',
        group: 'identity',
        columns: profiles,
      ),
      ErdRelation(
        name: 'bookings',
        kind: 'table',
        group: 'rail',
        columns: bookings,
      ),
    ],
    relationships: <String>['bookings.user_id -> profiles.id'],
    pages: <ErdPage>[
      ErdPage(
        id: 'map',
        title: 'Schema map',
        subtitle: 'Two cards.',
        ops: <ErdOp>[
          ErdRectOp(x: 0, y: 0, w: 600, h: 400, fill: Color(0xFFFFFFFF)),
          ErdTextOp(
            x: 20,
            y: 40,
            text: 'ACCOUNTS AND AUTH',
            size: 11,
            bold: true,
            color: Color(0xFF0B6A66),
          ),
          ErdLineOp(x1: 20, y1: 60, x2: 200, y2: 60, color: Color(0xFF61727A)),
        ],
      ),
      ErdPage(
        id: 'identity',
        title: 'Accounts and staff roles',
        subtitle: 'One table.',
        ops: <ErdOp>[
          ErdTextOp(
            x: 20,
            y: 40,
            text: 'profiles',
            size: 11,
            bold: true,
            color: Color(0xFF0B6A66),
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('generated ERD asset', () {
    late String root;
    late Map<String, Object?> schema;
    late Map<String, Object?> layout;
    late ErdLayout parsed;

    setUpAll(() {
      final String? found = _repoRoot();
      expect(found, isNotNull, reason: 'run the test from the project root');
      root = found!;
      schema = _readJson('$root/docs/architecture/schema.json');
      layout = _readJson('$root/assets/data/erd-layout.json');
      parsed = ErdLayout.fromJson(layout);
    });

    test('draws every relation declared in the schema', () {
      final List<Object?> relations = schema['relations']! as List<Object?>;
      final List<Object?> foreignKeys = schema['foreignKeys']! as List<Object?>;

      expect(parsed.tableCount, 27);
      expect(parsed.viewCount, 2);
      expect(parsed.foreignKeyCount, foreignKeys.length);
      expect(parsed.relations, hasLength(relations.length));
      expect(parsed.relationships, hasLength(foreignKeys.length));

      final Set<String> declared = <String>{
        for (final Object? raw in relations)
          (raw! as Map<String, Object?>)['name']! as String,
      };
      final Set<String> drawn = parsed.relations
          .map((ErdRelation r) => r.name)
          .toSet();
      expect(drawn, declared);

      // The map page names every relation, so a relation missing from the
      // drawing - not just from the metadata - fails here.
      final List<String> mapText = _texts(parsed.pages.first);
      for (final String name in declared) {
        expect(
          mapText,
          contains(name),
          reason: '$name is drawn on the map page',
        );
      }
    });

    test('the facts strip counts what the file actually contains', () {
      final List<Object?> relations = schema['relations']! as List<Object?>;
      final List<Object?> foreignKeys = schema['foreignKeys']! as List<Object?>;
      final Map<String, String> facts = <String, String>{};
      for (final Object? raw in schema['facts']! as List<Object?>) {
        final List<Object?> pair = raw! as List<Object?>;
        facts[pair[0]! as String] = pair[1]! as String;
      }
      int count(String kind) => relations
          .where((Object? r) => (r! as Map<String, Object?>)['kind'] == kind)
          .length;

      // A facts block that drifts from the inventory is the easiest lie in a
      // generated diagram: the numbers look authoritative and nothing redraws.
      expect(facts['Tables'], '${count('table')}');
      expect(facts['Views'], '${count('view')}');
      expect(facts['Foreign keys'], '${foreignKeys.length}');
      expect(count('external'), 1, reason: 'the auth.users box');
      expect(schema['note'], startsWith('${relations.length} relations'));
    });

    test('every foreign key names a child and a parent that exist', () {
      final Set<String> known = parsed.relations
          .map((ErdRelation r) => r.name)
          .toSet();
      bool anchored(String reference) =>
          known.any((String name) => reference.startsWith('$name.'));
      for (final String line in parsed.relationships) {
        final List<String> parts = line.split(' -> ');
        expect(parts, hasLength(2), reason: line);
        // `auth.users` is a dotted name, so match the longest relation name
        // that prefixes the reference rather than splitting on the first dot.
        expect(anchored(parts[0]), isTrue, reason: line);
        expect(anchored(parts[1]), isTrue, reason: line);
      }
      for (final Object? raw in schema['foreignKeys']! as List<Object?>) {
        final List<Object?> key = raw! as List<Object?>;
        expect(known, contains(key[0]), reason: '$key');
        expect(known, contains(key[2]), reason: '$key');
      }
    });

    test('has one page per area plus the map and the key list', () {
      expect(parsed.pages.map((ErdPage p) => p.id), <String>[
        'map',
        'identity',
        'rail',
        'board',
        'moderation',
        'verification-views',
        'keys',
      ]);
      for (int i = 0; i < parsed.pages.length; i++) {
        final ErdPage page = parsed.pages[i];
        expect(page.ops, isNotEmpty, reason: page.id);
        expect(
          _texts(page),
          contains('Page ${i + 1} of ${parsed.pages.length}'),
          reason: '${page.id} is the page the PDF prints',
        );
      }
    });

    test('draws nothing outside the page', () {
      for (final ErdPage page in parsed.pages) {
        final ({double left, double top, double right, double bottom}) box =
            _bounds(page);
        expect(box.left, greaterThanOrEqualTo(0), reason: page.id);
        expect(box.top, greaterThanOrEqualTo(0), reason: page.id);
        expect(box.right, lessThanOrEqualTo(parsed.width), reason: page.id);
        expect(box.bottom, lessThanOrEqualTo(parsed.height), reason: page.id);
      }
    });

    test('the bundled asset is the one the screen loads', () {
      expect(ErdScreen.assetPath, 'assets/data/erd-layout.json');
      final String pubspec = File('$root/pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('- ${ErdScreen.assetPath}'));
    });
  });

  group('ErdScreen', () {
    testWidgets('renders the summary, the page chips and the diagram', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: ErdScreen(loader: () async => _smallLayout())),
      );
      await tester.pumpAndSettle();

      expect(find.text('2 tables, 0 views, 1 foreign key'), findsOneWidget);
      expect(find.textContaining('captured 2026-12-07'), findsOneWidget);
      expect(find.text('Map'), findsOneWidget);
      expect(find.text('Accounts'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.textContaining('Pinch or use + to zoom'), findsOneWidget);
    });

    testWidgets('Tables view lists the relations and the relationships', (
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
      expect(find.text('Stations, trips, seats and bookings'), findsOneWidget);
      expect(find.text('Relationships'), findsOneWidget);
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
