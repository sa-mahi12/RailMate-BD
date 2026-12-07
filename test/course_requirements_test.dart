import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:railmate_bd/features/project/course_requirements.dart';
import 'package:railmate_bd/features/project/demo_video_screen.dart';
import 'package:railmate_bd/features/project/requirements_screen.dart';

/// The course checklist is the teacher-facing index of the 24 required
/// features. These tests keep it honest: every row is filled in, numbering is
/// stable, and the screen really opens a feature instead of only describing it.
void main() {
  group('course requirement data', () {
    test('covers the 24 handout rows in order', () {
      expect(courseRequirements, hasLength(24));
      for (int i = 0; i < courseRequirements.length; i++) {
        expect(courseRequirements[i].number, i + 1);
        expect(
          courseRequirements[i].id,
          'R-${(i + 1).toString().padLeft(2, '0')}',
        );
      }
    });

    test('every row says what was asked, how it is met and where to look', () {
      for (final CourseRequirement r in courseRequirements) {
        expect(r.title.trim(), isNotEmpty, reason: r.id);
        expect(r.asked.trim(), isNotEmpty, reason: r.id);
        expect(r.howMet.trim(), isNotEmpty, reason: r.id);
        expect(r.whereToLook.trim(), isNotEmpty, reason: r.id);
      }
    });

    test('demo keys are a closed set the shell knows how to open', () {
      const Set<String> known = <String>{
        'search',
        'board',
        'bookings',
        'guide',
        'video',
        'ai',
        'signup',
        'profile',
        'erd',
      };
      for (final CourseRequirement r in courseRequirements) {
        if (r.demoKey == null) continue;
        expect(known, contains(r.demoKey), reason: r.id);
        // A row that is not in the app must not pretend to be one tap away.
        expect(r.status, isNot(RequirementStatus.outside), reason: r.id);
      }
    });

    test('pending items stay marked, not dressed up', () {
      final CourseRequirement tbd = courseRequirements[23];
      expect(tbd.status, RequirementStatus.outside);
      expect(tbd.howMet.toLowerCase(), contains('not implemented'));
      // 16 rows are reachable in the app; 3 are satisfied by the repository
      // (Sass, git history, CI) and are labelled as such.
      expect(inAppRequirementCount(), 16);
      expect(requirementCount(RequirementStatus.repository), 3);
      // The ERD row is now backed by a real artifact and a screen.
      expect(courseRequirements[0].status, RequirementStatus.inApp);
      expect(courseRequirements[0].demoKey, 'erd');
    });
  });

  group('RequirementsScreen', () {
    testWidgets('summarises coverage and filters to the rows needing a look', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: RequirementsScreen(onOpenDemo: (_) {})),
      );

      expect(
        find.text('${inAppRequirementCount()} of 24 are marked “In the app”'),
        findsOneWidget,
      );

      await tester.tap(find.text('Needs a look'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Task-specific feature (TBD)'),
        300,
      );
      await tester.tap(find.text('Task-specific feature (TBD)'));
      await tester.pumpAndSettle();
      expect(
        find.text('Not announced yet, so it is not implemented.'),
        findsOneWidget,
      );
    });

    testWidgets('“Show me” on R-09 opens the real embedded player screen', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: RequirementsScreen(onOpenDemo: (_) {})),
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'In the app'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Embedded video from an external source'),
        300,
      );
      await tester.tap(find.text('Embedded video from an external source'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Show me'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show me'));
      await tester.pumpAndSettle();

      expect(find.byType(DemoVideoScreen), findsOneWidget);
      expect(find.text('Requirement R-09'), findsOneWidget);
      // The player itself is created only after a tap, so a widget test never
      // instantiates a platform WebView.
      expect(find.textContaining('Play Subarna Express'), findsOneWidget);
    });

    testWidgets('“Show me” hands supported keys back to the shell', (
      WidgetTester tester,
    ) async {
      final List<String> opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(home: RequirementsScreen(onOpenDemo: opened.add)),
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'In the app'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Pagination'), 300);
      await tester.tap(find.text('Pagination'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Show me'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show me'));
      await tester.pumpAndSettle();

      expect(opened, <String>['board']);
    });

    testWidgets('fits a 320 px phone and expands without overflow', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(home: RequirementsScreen(onOpenDemo: (_) {})),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('ERD deliverable'), 300);
      await tester.tap(find.text('ERD deliverable'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('What was asked'.toUpperCase()), findsOneWidget);
    });

    testWidgets('repository rows say so instead of offering a dead button', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(home: RequirementsScreen(onOpenDemo: (_) {})),
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'In the repo'));
      await tester.pumpAndSettle();

      final Finder sassRow = find.text('Sass or Tailwind');
      await tester.scrollUntilVisible(sassRow, 300);
      await tester.tap(sassRow);
      await tester.pumpAndSettle();

      expect(
        find.textContaining('this one lives in the repository'),
        findsOneWidget,
      );
      expect(find.text('Show me'), findsNothing);
    });
  });
}
