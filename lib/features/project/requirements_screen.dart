import 'package:flutter/material.dart';

import 'course_requirements.dart';
import 'demo_video_screen.dart';

/// Teacher-facing checklist for the course's 24 required features.
///
/// Everything shown here is reachable from the app itself, so nothing has to be
/// described from memory during a demo. A row that still needs an owner action,
/// or a requirement that has not been announced, says so in plain words instead
/// of pretending to be finished.
class RequirementsScreen extends StatefulWidget {
  /// Opens the feature behind a row. The shell maps the key onto a tab/route;
  /// `video` is handled inside this screen.
  final void Function(String demoKey)? onOpenDemo;

  const RequirementsScreen({super.key, this.onOpenDemo});

  @override
  State<RequirementsScreen> createState() => _RequirementsScreenState();
}

enum _Filter { all, inApp, repository, attention }

class _RequirementsScreenState extends State<RequirementsScreen> {
  static const Color _teal = Color(0xFF0E5A66);
  static const Color _page = Color(0xFFF4F7F9);

  _Filter _filter = _Filter.all;

  List<CourseRequirement> get _visible {
    switch (_filter) {
      case _Filter.all:
        return courseRequirements;
      case _Filter.inApp:
        return courseRequirements
            .where((CourseRequirement r) => r.status == RequirementStatus.inApp)
            .toList(growable: false);
      case _Filter.repository:
        return courseRequirements
            .where(
              (CourseRequirement r) => r.status == RequirementStatus.repository,
            )
            .toList(growable: false);
      case _Filter.attention:
        return courseRequirements
            .where(
              (CourseRequirement r) =>
                  r.status == RequirementStatus.substituted ||
                  r.status == RequirementStatus.outside,
            )
            .toList(growable: false);
    }
  }

  void _openDemo(CourseRequirement requirement) {
    final String? key = requirement.demoKey;
    if (key == null) return;
    if (key == 'video') {
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const DemoVideoScreen()));
      return;
    }
    widget.onOpenDemo?.call(key);
  }

  @override
  Widget build(BuildContext context) {
    final int inApp = inAppRequirementCount();
    final List<CourseRequirement> rows = _visible;
    return Scaffold(
      backgroundColor: _page,
      appBar: AppBar(
        backgroundColor: _teal,
        foregroundColor: Colors.white,
        title: const Text('Course requirements'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: <Widget>[
          _summary(inApp),
          const SizedBox(height: 12),
          _filters(),
          const SizedBox(height: 12),
          for (final CourseRequirement requirement in rows) ...<Widget>[
            _RequirementCard(
              // Filtering swaps which requirement sits at each index; without
              // a key the ExpansionTile would keep the previous row's open
              // state and show a card nobody tapped.
              key: ValueKey<String>(requirement.id),
              requirement: requirement,
              onOpenDemo: requirement.demoKey == null
                  ? null
                  : () => _openDemo(requirement),
            ),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 4),
          const Text(
            'DEMONSTRATION ONLY — sample data, simulated payment, tickets are '
            'not valid for travel.',
            style: TextStyle(fontSize: 11, color: Color(0xFF5B6B73)),
          ),
        ],
      ),
    );
  }

  Widget _summary(int inApp) {
    final int inRepo = requirementCount(RequirementStatus.repository);
    final int equivalent = requirementCount(RequirementStatus.substituted);
    final int outside = requirementCount(RequirementStatus.outside);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '$inApp of ${courseRequirements.length} are marked “In the app”',
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: _teal,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$inRepo in the repository, $equivalent equivalent, $outside outside '
            'the app.',
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF44525B)),
          ),
          const SizedBox(height: 6),
          const Text(
            'Each card says what the handout asked for, how this build answers '
            'it, and where to look. Nothing is dressed up: a row that needs your '
            'sign-off or your own API key says so.',
            style: TextStyle(fontSize: 12.5, height: 1.35),
          ),
        ],
      ),
    );
  }

  Widget _filters() {
    Widget chip(String label, _Filter value) {
      final bool selected = _filter == value;
      return ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => setState(() => _filter = value),
        selectedColor: _teal.withValues(alpha: 0.15),
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          color: selected ? _teal : const Color(0xFF1B2A32),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: <Widget>[
        chip('All ${courseRequirements.length}', _Filter.all),
        chip('In the app', _Filter.inApp),
        chip('In the repo', _Filter.repository),
        chip('Needs a look', _Filter.attention),
      ],
    );
  }
}

class _RequirementCard extends StatelessWidget {
  final CourseRequirement requirement;
  final VoidCallback? onOpenDemo;

  const _RequirementCard({
    super.key,
    required this.requirement,
    this.onOpenDemo,
  });

  static const Color _teal = Color(0xFF0E5A66);

  (String, Color, Color) get _badge {
    switch (requirement.status) {
      case RequirementStatus.inApp:
        return ('In the app', const Color(0xFFE6F4EC), const Color(0xFF1E7A4F));
      case RequirementStatus.repository:
        return (
          'In the repo',
          const Color(0xFFE8F0FB),
          const Color(0xFF2A5599),
        );
      case RequirementStatus.substituted:
        return ('Equivalent', const Color(0xFFFFF4E5), const Color(0xFF8A5A00));
      case RequirementStatus.outside:
        return (
          'Outside the app',
          const Color(0xFFEDF1F5),
          const Color(0xFF44525B),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final (String label, Color bg, Color fg) = _badge;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        // Remove the default divider lines inside the tile.
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          title: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 44,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _teal.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  requirement.id,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: _teal,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      requirement.title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          children: <Widget>[
            _label('What was asked'),
            Text(requirement.asked, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 10),
            _label('How this build answers it'),
            Text(
              requirement.howMet,
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
            const SizedBox(height: 10),
            _label('Where to look'),
            Text(
              requirement.whereToLook,
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
            if (requirement.note != null) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF4E5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  requirement.note!,
                  style: const TextStyle(fontSize: 12, height: 1.35),
                ),
              ),
            ],
            if (onOpenDemo != null) ...<Widget>[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: _teal),
                  onPressed: onOpenDemo,
                  icon: const Icon(Icons.arrow_forward, size: 18),
                  label: const Text('Show me'),
                ),
              ),
            ] else if (requirement.status ==
                RequirementStatus.repository) ...<Widget>[
              const SizedBox(height: 8),
              const Text(
                'Nothing to tap: this one lives in the repository. The '
                '"Where to look" line above names it.',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF5B6B73)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Text(
      text.toUpperCase(),
      style: const TextStyle(
        fontSize: 10,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.6,
        color: Color(0xFF5B6B73),
      ),
    ),
  );
}
