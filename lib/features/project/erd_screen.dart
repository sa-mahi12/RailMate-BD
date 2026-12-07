import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

/// R-01: the entity-relationship diagram, drawn inside the app.
///
/// The geometry comes from `assets/data/erd-layout.json`, which
/// `scripts/generate_erd.py` writes from `docs/architecture/schema.json` (the
/// live `public` schema) in the same pass that writes the submitted PDF. No
/// diagram is typed by hand here, so the screen cannot drift from the artifact.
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

/// One relation box on the diagram.
class ErdBox {
  const ErdBox({
    required this.name,
    required this.kind,
    required this.group,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.titleBar,
    required this.rows,
  });

  final String name;

  /// `table`, `view` or `external` (the Supabase auth table).
  final String kind;
  final String group;
  final double x;
  final double y;
  final double w;
  final double h;
  final double titleBar;
  final List<ErdRow> rows;

  bool get isView => kind == 'view';
  bool get isExternal => kind == 'external';
}

/// One column line inside a box.
class ErdRow {
  const ErdRow({
    required this.name,
    required this.type,
    required this.pk,
    required this.uq,
    required this.isNote,
    required this.y,
  });

  final String name;
  final String type;
  final bool pk;
  final bool uq;

  /// Free text (for example "owned by Supabase Auth"), drawn without a type.
  final bool isNote;
  final double y;
}

/// One foreign key, already reduced to the two anchor points on the page.
class ErdEdge {
  const ErdEdge({
    required this.child,
    required this.parent,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
  });

  final String child;
  final String parent;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
}

class ErdLayout {
  const ErdLayout({
    required this.capturedOn,
    required this.source,
    required this.width,
    required this.height,
    required this.tableCount,
    required this.viewCount,
    required this.foreignKeyCount,
    required this.groups,
    required this.boxes,
    required this.edges,
  });

  final String capturedOn;
  final String source;
  final double width;
  final double height;
  final int tableCount;
  final int viewCount;
  final int foreignKeyCount;

  /// Group id -> one-line description, in drawing order.
  final Map<String, String> groups;
  final List<ErdBox> boxes;
  final List<ErdEdge> edges;

  factory ErdLayout.fromJson(Map<String, Object?> json) {
    double number(Object? value, String field) {
      if (value is num) return value.toDouble();
      throw ErdLayoutException('$field is not a number');
    }

    int whole(Object? value, String field) {
      if (value is num) return value.toInt();
      throw ErdLayoutException('$field is not a number');
    }

    List<Object?> list(Object? value, String field) {
      if (value is List<Object?>) return value;
      throw ErdLayoutException('$field is not a list');
    }

    String text(Object? value, String field) {
      if (value is String) return value;
      throw ErdLayoutException('$field is not a string');
    }

    final Object? rawGroups = json['groups'];
    if (rawGroups is! Map<String, Object?>) {
      throw const ErdLayoutException('groups is not an object');
    }
    final Map<String, String> groups = <String, String>{};
    for (final MapEntry<String, Object?> entry in rawGroups.entries) {
      groups[entry.key] = text(entry.value, 'groups.${entry.key}');
    }

    final List<ErdBox> boxes = <ErdBox>[];
    for (final Object? item in list(json['boxes'], 'boxes')) {
      if (item is! Map<String, Object?>) {
        throw const ErdLayoutException('boxes entry is not an object');
      }
      final List<ErdRow> rows = <ErdRow>[];
      for (final Object? rawRow in list(item['rows'], 'rows')) {
        if (rawRow is! Map<String, Object?>) {
          throw const ErdLayoutException('rows entry is not an object');
        }
        rows.add(
          ErdRow(
            name: text(rawRow['name'], 'row.name'),
            type: text(rawRow['type'], 'row.type'),
            pk: rawRow['pk'] == true,
            uq: rawRow['uq'] == true,
            isNote: rawRow['note'] == true,
            y: number(rawRow['y'], 'row.y'),
          ),
        );
      }
      boxes.add(
        ErdBox(
          name: text(item['name'], 'box.name'),
          kind: text(item['kind'], 'box.kind'),
          group: text(item['group'], 'box.group'),
          x: number(item['x'], 'box.x'),
          y: number(item['y'], 'box.y'),
          w: number(item['w'], 'box.w'),
          h: number(item['h'], 'box.h'),
          titleBar: number(item['titleBar'], 'box.titleBar'),
          rows: rows,
        ),
      );
    }

    final List<ErdEdge> edges = <ErdEdge>[];
    for (final Object? item in list(json['edges'], 'edges')) {
      if (item is! Map<String, Object?>) {
        throw const ErdLayoutException('edges entry is not an object');
      }
      edges.add(
        ErdEdge(
          child: text(item['child'], 'edge.child'),
          parent: text(item['parent'], 'edge.parent'),
          x1: number(item['x1'], 'edge.x1'),
          y1: number(item['y1'], 'edge.y1'),
          x2: number(item['x2'], 'edge.x2'),
          y2: number(item['y2'], 'edge.y2'),
        ),
      );
    }

    return ErdLayout(
      capturedOn: text(json['capturedOn'], 'capturedOn'),
      source: text(json['source'], 'source'),
      width: number(json['width'], 'width'),
      height: number(json['height'], 'height'),
      tableCount: whole(json['tableCount'], 'tableCount'),
      viewCount: whole(json['viewCount'], 'viewCount'),
      foreignKeyCount: whole(json['foreignKeyCount'], 'foreignKeyCount'),
      groups: groups,
      boxes: boxes,
      edges: edges,
    );
  }
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------

const Color _teal = Color(0xFF0E5A66);
const Color _page = Color(0xFFF4F7F9);
const Color _ink = Color(0xFF1B2A32);
const Color _muted = Color(0xFF6F8088);

/// Mirrors the palette used by `scripts/generate_erd.py` so the screen and the
/// PDF show the same areas in the same colours.
const Map<String, Color> erdGroupColors = <String, Color>{
  'external': Color(0xFF9E2626),
  'identity': Color(0xFF0D5966),
  'rail': Color(0xFF1A8C5C),
  'board': Color(0xFF2961B8),
  'moderation': Color(0xFFCC6B1A),
  'verification': Color(0xFF7A47A8),
  'views': Color(0xFF6B7075),
};

Color _groupColor(String group) => erdGroupColors[group] ?? _muted;

class _ErdScreenState extends State<ErdScreen> {
  late Future<ErdLayout> _layout = _load();
  bool _diagram = true;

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
      backgroundColor: _page,
      appBar: AppBar(
        backgroundColor: _teal,
        foregroundColor: Colors.white,
        title: const Text('Database diagram'),
      ),
      body: FutureBuilder<ErdLayout>(
        future: _layout,
        builder: (BuildContext context, AsyncSnapshot<ErdLayout> snapshot) {
          if (snapshot.hasError) {
            return _failure(snapshot.error);
          }
          final ErdLayout? layout = snapshot.data;
          if (layout == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return Column(
            children: <Widget>[
              _header(layout),
              _modeSwitch(),
              Expanded(
                child: _diagram
                    ? _ErdDiagram(layout: layout)
                    : _ErdTables(layout: layout),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _failure(Object? error) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          const Icon(Icons.error_outline, size: 40, color: Color(0xFFE5484D)),
          const SizedBox(height: 12),
          const Text(
            'The diagram data could not be read.',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            '$error',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: _muted),
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _reload, child: const Text('Try again')),
        ],
      ),
    );
  }

  Widget _header(ErdLayout layout) {
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${layout.tableCount} tables, ${layout.viewCount} views, '
            '${layout.foreignKeyCount} foreign keys',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: _teal,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Live ${layout.source}; captured ${layout.capturedOn}. The same '
            'diagram is handed in as a vector PDF.',
            style: const TextStyle(fontSize: 12, height: 1.35, color: _ink),
          ),
        ],
      ),
    );
  }

  Widget _modeSwitch() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: <Widget>[
          SegmentedButton<bool>(
            segments: const <ButtonSegment<bool>>[
              ButtonSegment<bool>(
                value: true,
                label: Text('Diagram'),
                icon: Icon(Icons.account_tree_outlined, size: 18),
              ),
              ButtonSegment<bool>(
                value: false,
                label: Text('Tables'),
                icon: Icon(Icons.table_rows_outlined, size: 18),
              ),
            ],
            selected: <bool>{_diagram},
            onSelectionChanged: (Set<bool> value) =>
                setState(() => _diagram = value.first),
            showSelectedIcon: false,
            style: ButtonStyle(
              visualDensity: VisualDensity.compact,
              textStyle: WidgetStateProperty.all(
                const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Diagram
// ---------------------------------------------------------------------------

class _ErdDiagram extends StatefulWidget {
  const _ErdDiagram({required this.layout});

  final ErdLayout layout;

  @override
  State<_ErdDiagram> createState() => _ErdDiagramState();
}

class _ErdDiagramState extends State<_ErdDiagram> {
  final TransformationController _controller = TransformationController();
  Size? _viewport;
  bool _fitted = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _fit(Size viewport) {
    final double scale = (viewport.width / widget.layout.width).clamp(
      0.05,
      1.0,
    );
    final double dy = (viewport.height - widget.layout.height * scale) / 2;
    _controller.value = Matrix4.identity()
      ..translateByDouble(0.0, dy > 0 ? dy : 0.0, 0.0, 1.0)
      ..scaleByDouble(scale, scale, 1.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final ErdLayout layout = widget.layout;
    return Stack(
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size viewport = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );
            if (!_fitted && viewport.width > 0) {
              _fitted = true;
              _viewport = viewport;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _fit(viewport);
              });
            }
            return InteractiveViewer(
              transformationController: _controller,
              constrained: false,
              minScale: 0.05,
              maxScale: 8,
              boundaryMargin: const EdgeInsets.all(120),
              child: RepaintBoundary(
                child: CustomPaint(
                  size: Size(layout.width, layout.height),
                  painter: _ErdPainter(layout),
                ),
              ),
            );
          },
        ),
        Positioned(
          right: 12,
          bottom: 12,
          child: Column(
            children: <Widget>[
              _DiagramButton(
                icon: Icons.add,
                tooltip: 'Zoom in',
                onPressed: () => _zoom(1.6),
              ),
              const SizedBox(height: 8),
              _DiagramButton(
                icon: Icons.remove,
                tooltip: 'Zoom out',
                onPressed: () => _zoom(1 / 1.6),
              ),
              const SizedBox(height: 8),
              _DiagramButton(
                icon: Icons.fit_screen_outlined,
                tooltip: 'Fit to screen',
                onPressed: () {
                  final Size? viewport = _viewport;
                  if (viewport != null) _fit(viewport);
                },
              ),
            ],
          ),
        ),
        Positioned(
          left: 12,
          bottom: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Text(
              'Pinch or use + to zoom, drag to pan',
              style: TextStyle(fontSize: 11, color: _muted),
            ),
          ),
        ),
      ],
    );
  }

  void _zoom(double factor) {
    final Matrix4 current = _controller.value;
    final double scale = current.getMaxScaleOnAxis() * factor;
    final double clamped = scale.clamp(0.05, 8.0);
    final double adjust = clamped / current.getMaxScaleOnAxis();
    _controller.value = current.clone()
      ..scaleByDouble(adjust, adjust, 1.0, 1.0);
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
      shape: const CircleBorder(),
      elevation: 2,
      child: IconButton(
        icon: Icon(icon, size: 20),
        tooltip: tooltip,
        color: _teal,
        onPressed: onPressed,
      ),
    );
  }
}

class _ErdPainter extends CustomPainter {
  _ErdPainter(this.layout);

  final ErdLayout layout;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & Size(layout.width, layout.height),
      Paint()..color = Colors.white,
    );

    final Paint edgePaint = Paint()
      ..color = const Color(0xFF8C9AA1)
      ..strokeWidth = 0.55
      ..style = PaintingStyle.stroke;
    for (final ErdEdge edge in layout.edges) {
      canvas.drawLine(
        Offset(edge.x1, edge.y1),
        Offset(edge.x2, edge.y2),
        edgePaint,
      );
      _arrowHead(canvas, edgePaint, edge.x1, edge.y1, edge.x2, edge.y2);
    }

    for (final ErdBox box in layout.boxes) {
      final Color color = _groupColor(box.group);
      final Paint border = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;
      final Rect rect = Rect.fromLTWH(box.x, box.y, box.w, box.h);
      canvas.drawRect(rect, Paint()..color = Colors.white);
      canvas.drawRect(rect, border);
      canvas.drawRect(
        Rect.fromLTWH(box.x, box.y, box.w, box.titleBar),
        Paint()
          ..color = Color.alphaBlend(
            color.withValues(alpha: 0.16),
            Colors.white,
          ),
      );
      canvas.drawRect(Rect.fromLTWH(box.x, box.y, box.w, box.titleBar), border);

      final String suffix = box.isView
          ? '  (view)'
          : box.isExternal
          ? '  (external)'
          : '';
      _text(
        canvas,
        box.name + suffix,
        box.x + 5,
        box.y + 11.6,
        8,
        color,
        bold: true,
      );

      for (final ErdRow row in box.rows) {
        if (row.isNote) {
          _text(canvas, row.name, box.x + 5, row.y, 6.4, _muted);
          continue;
        }
        _text(canvas, row.name, box.x + 5, row.y, 6.8, _ink, bold: row.pk);
        _text(canvas, row.type, box.x + 118, row.y, 6.8, _muted);
        if (row.pk) {
          _text(canvas, 'PK', box.x + box.w - 26, row.y, 6, color);
        } else if (row.uq) {
          _text(canvas, 'UQ', box.x + box.w - 26, row.y, 6, _muted);
        }
      }
    }
  }

  void _arrowHead(
    Canvas canvas,
    Paint paint,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    const double size = 4.2;
    final double angle = math.atan2(y2 - y1, x2 - x1);
    for (final double delta in <double>[2.618, -2.618]) {
      canvas.drawLine(
        Offset(x2, y2),
        Offset(
          x2 + size * math.cos(angle + delta),
          y2 + size * math.sin(angle + delta),
        ),
        paint,
      );
    }
  }

  void _text(
    Canvas canvas,
    String text,
    double x,
    double y,
    double size,
    Color color, {
    bool bold = false,
  }) {
    if (text.isEmpty) return;
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: size,
          color: color,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    painter.paint(canvas, Offset(x, y - size * 0.82));
  }

  @override
  bool shouldRepaint(_ErdPainter oldDelegate) => oldDelegate.layout != layout;
}

// ---------------------------------------------------------------------------
// Tables
// ---------------------------------------------------------------------------

class _ErdTables extends StatelessWidget {
  const _ErdTables({required this.layout});

  final ErdLayout layout;

  @override
  Widget build(BuildContext context) {
    final List<Widget> children = <Widget>[];
    for (final MapEntry<String, String> group in layout.groups.entries) {
      final List<ErdBox> boxes = layout.boxes
          .where((ErdBox box) => box.group == group.key)
          .toList(growable: false);
      if (boxes.isEmpty) continue;
      children.add(_groupHeader(group.key, group.value, boxes.length));
      for (final ErdBox box in boxes) {
        children.add(_boxCard(box));
      }
      children.add(const SizedBox(height: 6));
    }

    children.add(
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
        child: Text(
          'Relationships (${layout.edges.length})',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            color: _teal,
          ),
        ),
      ),
    );
    for (final ErdEdge edge in layout.edges) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
          child: Text(
            '${edge.child}  →  ${edge.parent}',
            style: const TextStyle(fontSize: 12, color: _ink),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
      children: children,
    );
  }

  Widget _groupHeader(String id, String description, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
      child: Row(
        children: <Widget>[
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: _groupColor(id),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              description,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Text('$count', style: const TextStyle(fontSize: 12, color: _muted)),
        ],
      ),
    );
  }

  Widget _boxCard(ErdBox box) {
    final Color color = _groupColor(box.group);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE1E8EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                color.withValues(alpha: 0.10),
                Colors.white,
              ),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    box.name,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                ),
                if (box.isView)
                  const _Badge(text: 'view')
                else if (box.isExternal)
                  const _Badge(text: 'auth'),
              ],
            ),
          ),
          for (final ErdRow row in box.rows)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
              child: row.isNote
                  ? Text(
                      row.name,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontStyle: FontStyle.italic,
                        color: _muted,
                      ),
                    )
                  : Row(
                      children: <Widget>[
                        SizedBox(
                          width: 150,
                          child: Text(
                            row.name,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: row.pk
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                              color: _ink,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            row.type,
                            style: const TextStyle(fontSize: 12, color: _muted),
                          ),
                        ),
                        if (row.pk)
                          const _Badge(text: 'PK')
                        else if (row.uq)
                          const _Badge(text: 'UQ'),
                      ],
                    ),
            ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFEDF3F5),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: _teal,
        ),
      ),
    );
  }
}
