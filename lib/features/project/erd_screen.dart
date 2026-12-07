import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

/// R-01: the entity-relationship diagram, drawn inside the app.
///
/// `assets/data/erd-layout.json` is written by `scripts/generate_erd.py` from
/// `docs/architecture/schema.json` (the live `public` schema) in the same pass
/// that writes `docs/architecture/erd.pdf`. The app replays exactly the drawing
/// operations the PDF was built from, so the screen cannot drift from the
/// submitted artifact: there is no second layout to keep in step.
class ErdScreen extends StatefulWidget {
  /// Test hook: replace the asset read. Defaults to the bundled layout.
  final Future<ErdLayout> Function()? loader;

  const ErdScreen({super.key, this.loader});

  static const String assetPath = 'assets/data/erd-layout.json';

  /// Reads the bundled layout. Throws [ErdLayoutException] on bad data.
  static Future<ErdLayout> loadAsset() async {
    final String raw = await rootBundle.loadString(assetPath);
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      throw const ErdLayoutException('ERD layout is not a JSON object');
    }
    return ErdLayout.fromJson(decoded);
  }

  @override
  State<ErdScreen> createState() => _ErdScreenState();
}

class ErdLayoutException implements Exception {
  const ErdLayoutException(this.message);
  final String message;

  @override
  String toString() => 'ErdLayoutException: $message';
}

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

/// One column of one relation, as listed in the Tables view.
class ErdColumn {
  const ErdColumn({
    required this.name,
    required this.type,
    required this.pk,
    required this.uq,
    required this.isNote,
  });

  final String name;
  final String type;
  final bool pk;
  final bool uq;

  /// Free text (for example "owned by Supabase Auth"), not a column.
  final bool isNote;
}

/// One relation: a table, a view, or the external `auth.users`.
class ErdRelation {
  const ErdRelation({
    required this.name,
    required this.kind,
    required this.group,
    required this.columns,
  });

  final String name;

  /// `table`, `view` or `external`.
  final String kind;
  final String group;
  final List<ErdColumn> columns;

  bool get isTable => kind == 'table';
  bool get isView => kind == 'view';
  bool get isExternal => kind == 'external';
}

/// A page of drawing operations. Each page is exactly what one PDF page shows.
class ErdPage {
  const ErdPage({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.ops,
  });

  final String id;
  final String title;
  final String subtitle;
  final List<ErdOp> ops;
}

/// A single drawing instruction, replayed on a canvas the size of an A2 page.
sealed class ErdOp {
  const ErdOp();
}

class ErdRectOp extends ErdOp {
  const ErdRectOp({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.fill,
    this.stroke,
    this.strokeWidth = 0.7,
    this.dash,
    this.radius = 0,
  });

  final double x;
  final double y;
  final double w;
  final double h;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final List<double>? dash;
  final double radius;
}

class ErdLineOp extends ErdOp {
  const ErdLineOp({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.color,
    this.strokeWidth = 0.5,
    this.dash,
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final Color color;
  final double strokeWidth;
  final List<double>? dash;
}

class ErdTextOp extends ErdOp {
  const ErdTextOp({
    required this.x,
    required this.y,
    required this.text,
    required this.size,
    required this.bold,
    required this.color,
  });

  final double x;

  /// PDF baseline position; the painter shifts it up by the font ascent.
  final double y;
  final String text;
  final double size;
  final bool bold;
  final Color color;
}

class ErdLayout {
  const ErdLayout({
    required this.capturedOn,
    required this.source,
    required this.width,
    required this.height,
    required this.groups,
    required this.tableCount,
    required this.viewCount,
    required this.foreignKeyCount,
    required this.relations,
    required this.relationships,
    required this.pages,
  });

  final String capturedOn;
  final String source;
  final double width;
  final double height;

  /// Area key -> human label, in drawing order.
  final Map<String, String> groups;
  final int tableCount;
  final int viewCount;
  final int foreignKeyCount;
  final List<ErdRelation> relations;

  /// `child.column -> parent.column`, in catalog order.
  final List<String> relationships;
  final List<ErdPage> pages;

  Iterable<ErdRelation> relationsIn(String group) =>
      relations.where((ErdRelation r) => r.group == group);

  factory ErdLayout.fromJson(Map<String, Object?> json) {
    try {
      final List<ErdRelation> relations = <ErdRelation>[
        for (final Object? raw in json['relations']! as List<Object?>)
          _relationFromJson(raw! as Map<String, Object?>),
      ];
      final Map<String, String> groups = <String, String>{
        for (final MapEntry<String, Object?> entry
            in (json['groups']! as Map<String, Object?>).entries)
          entry.key: entry.value! as String,
      };
      final List<ErdPage> pages = <ErdPage>[
        for (final Object? raw in json['pages']! as List<Object?>)
          _pageFromJson(raw! as Map<String, Object?>),
      ];
      if (pages.isEmpty) {
        throw const ErdLayoutException('the layout has no pages');
      }
      return ErdLayout(
        capturedOn: json['capturedOn']! as String,
        source: json['source']! as String,
        width: (json['width']! as num).toDouble(),
        height: (json['height']! as num).toDouble(),
        groups: groups,
        tableCount: json['tableCount']! as int,
        viewCount: json['viewCount']! as int,
        foreignKeyCount: json['foreignKeyCount']! as int,
        relations: relations,
        relationships: <String>[
          for (final Object? raw in json['relationships']! as List<Object?>)
            raw! as String,
        ],
        pages: pages,
      );
    } on ErdLayoutException {
      rethrow;
    } on Object catch (error) {
      throw ErdLayoutException('the layout is malformed ($error)');
    }
  }

  static ErdRelation _relationFromJson(Map<String, Object?> json) {
    return ErdRelation(
      name: json['name']! as String,
      kind: json['kind']! as String,
      group: json['group']! as String,
      columns: <ErdColumn>[
        for (final Object? raw in json['columns']! as List<Object?>)
          _columnFromJson(raw! as Map<String, Object?>),
      ],
    );
  }

  static ErdColumn _columnFromJson(Map<String, Object?> json) {
    return ErdColumn(
      name: json['name']! as String,
      type: json['type'] as String? ?? '',
      pk: json['pk'] == true,
      uq: json['uq'] == true,
      isNote: json['note'] == true,
    );
  }

  static ErdPage _pageFromJson(Map<String, Object?> json) {
    final List<ErdOp> ops = <ErdOp>[
      for (final Object? raw in json['ops']! as List<Object?>)
        _opFromJson(raw! as List<Object?>),
    ];
    return ErdPage(
      id: json['id']! as String,
      title: json['title']! as String,
      subtitle: json['subtitle'] as String? ?? '',
      ops: ops,
    );
  }

  static ErdOp _opFromJson(List<Object?> op) {
    switch (op[0]) {
      case 'r':
        return ErdRectOp(
          x: (op[1]! as num).toDouble(),
          y: (op[2]! as num).toDouble(),
          w: (op[3]! as num).toDouble(),
          h: (op[4]! as num).toDouble(),
          fill: _color(op[5]),
          stroke: _color(op[6]),
          strokeWidth: (op[7]! as num).toDouble(),
          dash: _dash(op[8]),
          radius: (op[9]! as num).toDouble(),
        );
      case 'l':
        return ErdLineOp(
          x1: (op[1]! as num).toDouble(),
          y1: (op[2]! as num).toDouble(),
          x2: (op[3]! as num).toDouble(),
          y2: (op[4]! as num).toDouble(),
          color: _color(op[5]) ?? const Color(0xFF61727A),
          strokeWidth: (op[6]! as num).toDouble(),
          dash: _dash(op[7]),
        );
      case 't':
        return ErdTextOp(
          x: (op[1]! as num).toDouble(),
          y: (op[2]! as num).toDouble(),
          text: op[3]! as String,
          size: (op[4]! as num).toDouble(),
          bold: op[5] == true,
          color: _color(op[6]) ?? const Color(0xFF1B2A32),
        );
      default:
        throw ErdLayoutException('unknown drawing op ${op.first}');
    }
  }

  static List<double>? _dash(Object? raw) {
    if (raw is! List<Object?>) return null;
    return <double>[for (final Object? v in raw) (v! as num).toDouble()];
  }

  static Color? _color(Object? raw) {
    if (raw is! String || raw.length != 7 || !raw.startsWith('#')) return null;
    final int value = int.parse(raw.substring(1), radix: 16);
    return Color(0xFF000000 | value);
  }
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

class _ErdScreenState extends State<ErdScreen> {
  Future<ErdLayout>? _layout;
  bool _tablesMode = false;
  int _pageIndex = 0;

  @override
  void initState() {
    super.initState();
    _layout = _load();
  }

  Future<ErdLayout> _load() => (widget.loader ?? ErdScreen.loadAsset)();

  /// Starts a fresh read. The error is claimed here so it can never surface as
  /// an unhandled asynchronous error before [FutureBuilder] subscribes; the
  /// snapshot still carries it into [_failure].
  void _reload() {
    final Future<ErdLayout> next = _load();
    next.then<void>((ErdLayout _) {}, onError: (Object _) {});
    setState(() {
      _layout = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Database diagram')),
      body: FutureBuilder<ErdLayout>(
        future: _layout,
        builder: (BuildContext context, AsyncSnapshot<ErdLayout> snapshot) {
          if (snapshot.hasError) return _failure();
          final ErdLayout? layout = snapshot.data;
          if (layout == null) return _loading();
          return _loaded(layout);
        },
      ),
    );
  }

  Widget _loading() => const Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        CircularProgressIndicator(),
        SizedBox(height: 12),
        Text('Loading the diagram.'),
      ],
    ),
  );

  Widget _failure() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.schema_outlined, size: 40),
            const SizedBox(height: 12),
            const Text(
              'The diagram data could not be read.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'The submitted PDF in docs/architecture still has the full diagram.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _reload, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }

  Widget _loaded(ErdLayout layout) {
    final ErdPage page =
        layout.pages[_pageIndex.clamp(0, layout.pages.length - 1)];
    return Column(
      children: <Widget>[
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.42,
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  _summary(layout),
                  const SizedBox(height: 10),
                  _pageChips(layout),
                  const SizedBox(height: 8),
                  _modeSwitch(),
                ],
              ),
            ),
          ),
        ),
        Expanded(child: _tablesMode ? _tables(layout) : _diagram(layout, page)),
      ],
    );
  }

  Widget _summary(ErdLayout layout) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '${_plural(layout.tableCount, 'table')}, '
          '${_plural(layout.viewCount, 'view')}, '
          '${_plural(layout.foreignKeyCount, 'foreign key')}',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 2),
        Text(
          'Live schema, captured ${layout.capturedOn}. '
          'This is the same drawing as docs/architecture/erd.pdf.',
          style: const TextStyle(fontSize: 12),
        ),
      ],
    );
  }

  Widget _pageChips(ErdLayout layout) {
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: layout.pages.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (BuildContext context, int index) {
          final ErdPage page = layout.pages[index];
          return ChoiceChip(
            label: Text(_chipLabel(page), style: const TextStyle(fontSize: 12)),
            selected: index == _pageIndex,
            onSelected: (_) => setState(() => _pageIndex = index),
          );
        },
      ),
    );
  }

  String _chipLabel(ErdPage page) {
    switch (page.id) {
      case 'map':
        return 'Map';
      case 'identity':
        return 'Accounts';
      case 'rail':
        return 'Rail';
      case 'board':
        return 'Journey Board';
      case 'moderation':
        return 'Moderation';
      case 'verification-views':
        return 'Verification';
      case 'keys':
        return 'All keys';
      default:
        return page.title;
    }
  }

  Widget _modeSwitch() {
    return Row(
      children: <Widget>[
        Flexible(
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              padding: WidgetStatePropertyAll<EdgeInsets>(
                EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
            segments: const <ButtonSegment<bool>>[
              ButtonSegment<bool>(
                value: false,
                label: Text('Diagram', style: TextStyle(fontSize: 12)),
                icon: Icon(Icons.account_tree_outlined, size: 16),
              ),
              ButtonSegment<bool>(
                value: true,
                label: Text('Tables', style: TextStyle(fontSize: 12)),
                icon: Icon(Icons.list_alt, size: 16),
              ),
            ],
            selected: <bool>{_tablesMode},
            onSelectionChanged: (Set<bool> value) =>
                setState(() => _tablesMode = value.first),
          ),
        ),
      ],
    );
  }

  Widget _diagram(ErdLayout layout, ErdPage page) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return _ErdCanvas(
          layout: layout,
          page: page,
          size: Size(
            math.max(1, constraints.maxWidth),
            math.max(1, constraints.maxHeight),
          ),
          onTables: () => setState(() => _tablesMode = true),
        );
      },
    );
  }

  Widget _tables(ErdLayout layout) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: <Widget>[
        for (final MapEntry<String, String> group in layout.groups.entries)
          if (layout.relationsIn(group.key).isNotEmpty) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 6),
              child: Text(
                group.value,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),
            for (final ErdRelation relation in layout.relationsIn(group.key))
              _RelationCard(relation: relation),
          ],
        const Padding(
          padding: EdgeInsets.only(top: 22, bottom: 6),
          child: Text(
            'Relationships',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
        ),
        Text(
          '${layout.relationships.length} foreign keys, child column first.',
          style: const TextStyle(fontSize: 12),
        ),
        const SizedBox(height: 6),
        for (final String line in layout.relationships)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              line.replaceFirst(' -> ', '  →  '),
              style: const TextStyle(fontSize: 12),
            ),
          ),
      ],
    );
  }
}

String _plural(int count, String noun) =>
    count == 1 ? '1 $noun' : '$count ${noun}s';

class _RelationCard extends StatelessWidget {
  const _RelationCard({required this.relation});

  final ErdRelation relation;

  @override
  Widget build(BuildContext context) {
    final String suffix = relation.isView
        ? 'view'
        : relation.isExternal
        ? 'external'
        : 'table';
    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(horizontal: 4),
      childrenPadding: const EdgeInsets.only(left: 8, right: 8, bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text(
        relation.name,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        '$suffix, ${_plural(relation.columns.where((ErdColumn c) => !c.isNote).length, 'column')}',
        style: const TextStyle(fontSize: 11),
      ),
      children: <Widget>[
        for (final ErdColumn column in relation.columns)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 1.5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  flex: 3,
                  child: Text(
                    column.name,
                    style: TextStyle(
                      fontSize: 12,
                      fontStyle: column.isNote
                          ? FontStyle.italic
                          : FontStyle.normal,
                      fontWeight: column.pk
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                ),
                if (!column.isNote)
                  Expanded(
                    flex: 2,
                    child: Text(
                      column.type,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF61727A),
                      ),
                      textAlign: TextAlign.right,
                    ),
                  ),
                if (column.pk || column.uq)
                  SizedBox(
                    width: 28,
                    child: Text(
                      column.pk ? 'PK' : 'UQ',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0B6A66),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Canvas that replays the generated drawing ops
// ---------------------------------------------------------------------------

class _ErdCanvas extends StatefulWidget {
  const _ErdCanvas({
    required this.layout,
    required this.page,
    required this.size,
    required this.onTables,
  });

  final ErdLayout layout;
  final ErdPage page;
  final Size size;
  final VoidCallback onTables;

  @override
  State<_ErdCanvas> createState() => _ErdCanvasState();
}

class _ErdCanvasState extends State<_ErdCanvas> {
  final TransformationController _controller = TransformationController();
  Size _viewport = Size.zero;
  String _fittedPage = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _scheduleFit() {
    final Size size = widget.size;
    final String key = '${widget.page.id}:${size.width}x${size.height}';
    if (key == _fittedPage || size.width < 2 || size.height < 2) return;
    _fittedPage = key;
    _viewport = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _fit();
    });
  }

  void _fit() {
    final double sx = _viewport.width / widget.layout.width;
    final double sy = _viewport.height / widget.layout.height;
    final double scale = math.min(sx, sy).clamp(0.02, 2.0);
    final double dx = (_viewport.width - widget.layout.width * scale) / 2;
    final double dy = (_viewport.height - widget.layout.height * scale) / 2;
    _controller.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  void _zoom(double factor) {
    final Matrix4 current = _controller.value;
    final double from = current.getMaxScaleOnAxis();
    final double to = (from * factor).clamp(0.05, 6.0);
    final double adjust = to / from;
    final Offset centre = Offset(_viewport.width / 2, _viewport.height / 2);
    final Matrix4 aroundCentre = Matrix4.identity()
      ..translateByDouble(centre.dx, centre.dy, 0, 1)
      ..scaleByDouble(adjust, adjust, 1, 1)
      ..translateByDouble(-centre.dx, -centre.dy, 0, 1);
    _controller.value = aroundCentre * current;
  }

  @override
  Widget build(BuildContext context) {
    _scheduleFit();
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: Semantics(
            image: true,
            label:
                'Schema diagram: ${widget.page.title}. '
                '${_plural(widget.layout.foreignKeyCount, 'foreign key')} in total. '
                'Switch to Tables for a readable list.',
            child: InteractiveViewer(
              transformationController: _controller,
              constrained: false,
              boundaryMargin: const EdgeInsets.all(80),
              minScale: 0.05,
              maxScale: 6,
              child: RepaintBoundary(
                child: SizedBox(
                  width: widget.layout.width,
                  height: widget.layout.height,
                  child: CustomPaint(
                    painter: _ErdPainter(widget.page.ops),
                    isComplex: true,
                    willChange: false,
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 12,
          bottom: 12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _DiagramButton(
                icon: Icons.add,
                tooltip: 'Zoom in',
                onPressed: () => _zoom(1.25),
              ),
              const SizedBox(height: 6),
              _DiagramButton(
                icon: Icons.remove,
                tooltip: 'Zoom out',
                onPressed: () => _zoom(0.8),
              ),
              const SizedBox(height: 6),
              _DiagramButton(
                icon: Icons.fit_screen_outlined,
                tooltip: 'Fit to screen',
                onPressed: _fit,
              ),
            ],
          ),
        ),
        Positioned(
          left: 12,
          bottom: 12,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF1B2A32).withValues(alpha: 0.78),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Text(
                'Pinch or use + to zoom, drag to pan',
                style: TextStyle(color: Colors.white, fontSize: 11),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DiagramButton extends StatelessWidget {
  const _DiagramButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      elevation: 2,
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(icon, size: 20),
        onPressed: onPressed,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Painter
// ---------------------------------------------------------------------------

class _ErdPainter extends CustomPainter {
  _ErdPainter(this.ops);

  final List<ErdOp> ops;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    for (final ErdOp op in ops) {
      switch (op) {
        case ErdRectOp():
          final Rect rect = Rect.fromLTWH(op.x, op.y, op.w, op.h);
          final RRect rrect = RRect.fromRectAndRadius(
            rect,
            Radius.circular(op.radius),
          );
          // Fill and stroke are separate operations, exactly as the PDF writes
          // them. A dashed box must still be filled, and its outline must stay
          // dashed; drawing them in one paint made read-only views look like
          // tables.
          if (op.fill != null) {
            canvas.drawRRect(
              rrect,
              Paint()
                ..style = PaintingStyle.fill
                ..color = op.fill!,
            );
          }
          if (op.stroke != null) {
            final Paint outline = Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = op.strokeWidth
              ..color = op.stroke!;
            if (op.dash == null) {
              canvas.drawRRect(rrect, outline);
            } else {
              canvas.drawPath(
                _dashed(Path()..addRRect(rrect), op.dash!),
                outline,
              );
            }
          }
        case ErdLineOp():
          final Paint paint = Paint()
            ..color = op.color
            ..strokeWidth = op.strokeWidth
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke;
          if (op.dash == null) {
            canvas.drawLine(Offset(op.x1, op.y1), Offset(op.x2, op.y2), paint);
          } else {
            canvas.drawPath(
              _dashed(
                Path()
                  ..moveTo(op.x1, op.y1)
                  ..lineTo(op.x2, op.y2),
                op.dash!,
              ),
              paint,
            );
          }
        case ErdTextOp():
          final TextPainter painter = TextPainter(
            text: TextSpan(
              text: op.text,
              style: TextStyle(
                fontSize: op.size,
                fontWeight: op.bold ? FontWeight.bold : FontWeight.normal,
                color: op.color,
                height: 1,
              ),
            ),
            textDirection: TextDirection.ltr,
            maxLines: 1,
          )..layout();
          final double baseline = painter.computeDistanceToActualBaseline(
            TextBaseline.alphabetic,
          );
          painter.paint(canvas, Offset(op.x, op.y - baseline));
      }
    }
  }

  /// Approximates a PDF dash pattern along a path.
  Path _dashed(Path source, List<double> pattern) {
    final Path out = Path();
    for (final PathMetric metric in source.computeMetrics()) {
      double distance = 0;
      int index = 0;
      while (distance < metric.length) {
        final double length = math.max(0.1, pattern[index % pattern.length]);
        final bool draw = index.isEven;
        final double next = math.min(distance + length, metric.length);
        if (draw) {
          out.addPath(metric.extractPath(distance, next), Offset.zero);
        }
        distance = next;
        index++;
      }
    }
    return out;
  }

  @override
  bool shouldRepaint(_ErdPainter oldDelegate) => oldDelegate.ops != ops;
}
