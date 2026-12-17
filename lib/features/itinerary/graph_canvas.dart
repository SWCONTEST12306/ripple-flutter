import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';
import 'itinerary_graph.dart';

/// Layout and paint share the same coordinates, including the outer lanes
/// used by dependencies that skip a level.
class _Layout {
  _Layout(this.graph, double scale) {
    final rows = graph.rows;
    final columns = rows.fold<int>(1, (n, row) => math.max(n, row.length));
    final width = (columns == 1 ? 218.0 : 168.0) * scale;
    final height = 78.0 * scale;
    final gap = 52.0 * scale;
    final content = columns * (width + 18) - 18;
    final levels = <String, int>{};
    for (final (i, row) in rows.indexed) {
      for (final item in row) {
        levels[item.id] = i;
      }
    }
    final skips = graph.edges.where(
      (edge) => levels[edge.to]! - levels[edge.from]! > 1,
    );
    for (final (i, edge) in skips.indexed) {
      lanes[edge] = 12 + (i % 8) * 8.0;
    }
    final left = lanes.isEmpty ? 18.0 : lanes.values.reduce(math.max) + 20;
    for (final (i, row) in rows.indexed) {
      final x = left + (columns - row.length) * (width + 18) / 2;
      for (final (j, task) in row.indexed) {
        nodes[task.id] = Rect.fromLTWH(
          x + j * (width + 18),
          16 + i * (height + gap),
          width,
          height,
        );
      }
    }
    size = Size(
      content + left + 18,
      32 + rows.length * height + (rows.length - 1) * gap,
    );
  }
  final ItineraryGraph graph;
  final nodes = <String, Rect>{};
  final lanes = <Dependency, double>{};
  late final Size size;
}

class GraphCanvas extends StatefulWidget {
  const GraphCanvas({
    super.key,
    required this.graph,
    required this.selected,
    required this.onSelect,
  });
  final ItineraryGraph graph;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  State<GraphCanvas> createState() => _GraphCanvasState();
}

class _GraphCanvasState extends State<GraphCanvas> {
  final _view = TransformationController();
  Size? _lastViewport, _lastContent;
  bool _center = false;

  @override
  void didUpdateWidget(GraphCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected ||
        widget.graph != oldWidget.graph) {
      _center = true;
    }
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _place(Offset point, Size viewport, double scale) {
    _view.value = Matrix4.identity()
      ..translateByDouble(
        viewport.width / 2 - point.dx * scale,
        viewport.height / 2 - point.dy * scale,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final viewport = constraints.biggest;
      final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
      final layout = _Layout(widget.graph, scale.clamp(1.0, 2.0));
      final size = layout.size;
      final fit = math
          .min(viewport.width / size.width, viewport.height / size.height)
          .clamp(0.05, 1.15);
      final focus = layout.nodes[widget.selected]!.center;
      void reset() => _place(size.center(Offset.zero), viewport, fit);
      void center() => _place(focus, viewport, math.max(1.0, fit));
      if (_lastViewport != viewport || _lastContent != size) {
        _lastViewport = viewport;
        _lastContent = size;
        if (fit < .62) {
          center();
        } else {
          reset();
        }
      } else if (_center) {
        final point = MatrixUtils.transformPoint(_view.value, focus);
        if (!(Offset.zero & viewport).deflate(30).contains(point)) center();
      }
      _center = false;
      final selected = widget.selected;
      final path = {
        selected,
        ...widget.graph.reachable(selected),
        ...widget.graph.reachable(selected, upstream: true),
      };
      return ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: ColoredBox(
          color: scheme.surfaceContainerLow,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: _Dots(scheme.outlineVariant)),
              InteractiveViewer(
                transformationController: _view,
                constrained: false,
                alignment: Alignment.topLeft,
                boundaryMargin: const EdgeInsets.all(double.infinity),
                minScale: math.min(.3, fit),
                maxScale: 2.8,
                child: SizedBox.fromSize(
                  size: size,
                  child: CustomPaint(
                    painter: _Connections(
                      layout,
                      scheme,
                      path,
                      theme.textTheme.labelMedium!,
                    ),
                    child: Stack(
                      children: [
                        for (final task in widget.graph.ordered)
                          Positioned.fromRect(
                            rect: layout.nodes[task.id]!,
                            child: _Node(
                              key: ValueKey('graph-node-${task.id}'),
                              task: task,
                              selected: task.id == selected,
                              connected: path.contains(task.id),
                              conflict: widget.graph.conflicts.contains(
                                task.id,
                              ),
                              onTap: () => widget.onSelect(task.id),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 6,
                bottom: 6,
                child: Material(
                  color: scheme.surface.withValues(alpha: .92),
                  borderRadius: BorderRadius.circular(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '定位选中行程',
                        onPressed: center,
                        icon: const Icon(Icons.my_location_outlined, size: 19),
                      ),
                      IconButton(
                        tooltip: '查看全图',
                        onPressed: reset,
                        icon: const Icon(Icons.fit_screen_outlined, size: 21),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _Node extends StatelessWidget {
  const _Node({
    super.key,
    required this.task,
    required this.selected,
    required this.connected,
    required this.conflict,
    required this.onTap,
  });
  final ItineraryTask task;
  final bool selected, connected, conflict;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = conflict ? colors.error : colors.primary;
    final ink = selected
        ? (conflict ? colors.onError : colors.onPrimary)
        : colors.onSurface;
    final hint = selected
        ? ink
        : (connected || conflict ? accent : colors.onSurfaceVariant);
    final span = task.duration > 0
        ? '${clockTime(task.start)}-${clockTime(task.end)}'
        : clockTime(task.start);
    return Semantics(
      selected: selected,
      button: true,
      label:
          '$span ${task.title}，${task.timing.label}${conflict ? '，时间冲突' : ''}',
      child: Material(
        color: selected ? accent : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(17),
          side: BorderSide(
            color: connected || conflict ? accent : colors.outlineVariant,
            width: conflict ? 2 : 1.2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          span,
                          maxLines: 1,
                          style: theme.textTheme.labelMedium!.copyWith(
                            color: hint,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      conflict
                          ? Icons.warning_amber_rounded
                          : switch (task.timing) {
                              Timing.fixed => Icons.lock_outline,
                              Timing.reservation =>
                                Icons.confirmation_number_outlined,
                              Timing.flexible => Icons.schedule,
                            },
                      size: 16,
                      color: hint,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          conflict ? '冲突' : task.timing.label,
                          maxLines: 1,
                          style: theme.textTheme.labelSmall!.copyWith(
                            color: hint,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  task.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium!.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Dots extends CustomPainter {
  _Dots(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..color = color.withValues(alpha: .6);
    for (double x = 9; x < size.width; x += 18) {
      for (double y = 9; y < size.height; y += 18) {
        canvas.drawCircle(Offset(x, y), .8, pen);
      }
    }
  }

  @override
  bool shouldRepaint(_Dots oldDelegate) => color != oldDelegate.color;
}

class _Connections extends CustomPainter {
  _Connections(this.layout, this.colors, this.path, this.label);
  final _Layout layout;
  final ColorScheme colors;
  final Set<String> path;
  final TextStyle label;

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in layout.graph.edges) {
      final active = path.contains(edge.from) && path.contains(edge.to);
      final color = edge.slack < 0
          ? colors.error
          : active
          ? colors.primary
          : colors.outline;
      final from = layout.nodes[edge.from]!.bottomCenter;
      final to = layout.nodes[edge.to]!.topCenter;
      final line = Path()..moveTo(from.dx, from.dy);
      final lane = layout.lanes[edge];
      if (lane != null) {
        line
          ..lineTo(from.dx, from.dy + 13)
          ..lineTo(lane, from.dy + 13)
          ..lineTo(lane, to.dy - 16)
          ..lineTo(to.dx, to.dy - 16);
      } else {
        final mid = (from.dy + to.dy) / 2;
        line.cubicTo(from.dx, mid + 6, to.dx, mid - 6, to.dx, to.dy - 8);
      }
      line.lineTo(to.dx, to.dy - 5);
      canvas.drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = color
          ..strokeWidth = active ? 2.2 : 1.4
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        Path()
          ..moveTo(to.dx - 5, to.dy - 8)
          ..lineTo(to.dx, to.dy)
          ..lineTo(to.dx + 5, to.dy - 8)
          ..close(),
        Paint()..color = color,
      );
      // Labels sit in the gap only when there is a single unbranched link.
      if (lane == null &&
          from.dx == to.dx &&
          layout.lanes.isEmpty &&
          layout.graph.children[edge.from]!.length == 1 &&
          layout.graph.byId[edge.to]!.after.length == 1) {
        final transfer = layout.graph.byId[edge.to]!.transfer;
        final slack = edge.slack;
        final center = (from.dy + to.dy) / 2;
        void note(String text, bool left) {
          final painter = TextPainter(
            text: TextSpan(
              text: text,
              style: label.copyWith(color: color),
            ),
            textDirection: TextDirection.ltr,
            maxLines: 1,
            ellipsis: '…',
          )..layout(maxWidth: layout.nodes[edge.to]!.width / 2 - 10);
          painter.paint(
            canvas,
            Offset(
              from.dx + (left ? -painter.width - 10 : 10),
              center - painter.height / 2,
            ),
          );
          painter.dispose();
        }

        note(transfer > 0 ? '转场 $transfer 分钟' : '顺序衔接', true);
        note(slack < 0 ? '晚 ${-slack} 分钟' : '余 $slack 分钟', false);
      }
    }
  }

  @override
  bool shouldRepaint(_Connections oldDelegate) => true;
}
