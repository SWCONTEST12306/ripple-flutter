import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';

// Reserve more height for the usual waking range, while keeping zero and
// overnight values visible. Both curves and the state labels use one scale.
double energyHeight(int score) {
  const stops = [0.0, .14, .33, .60, .85, 1.0];
  final i = (score ~/ 20).clamp(0, 4);
  return stops[i] + (stops[i + 1] - stops[i]) * (score - i * 20) / 20;
}

class EnergyPlot extends StatelessWidget {
  const EnergyPlot({
    super.key,
    required this.forecast,
    required this.axis,
    this.original,
    this.start = 0,
    this.at,
    this.onSelect,
    this.active = false,
  });
  final EnergyForecast forecast;
  final EnergyForecast? original;
  final EnergyAxis? axis;
  final int start;
  final int? at;
  final ValueChanged<int>? onSelect;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
      letterSpacing: 0,
    );
    final scale = MediaQuery.textScalerOf(context).scale(11);
    final height = math.max(original == null ? 132.0 : 112.0, scale * 10);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - scale * 2.4 - 6;
        final span = minutesPerDay - start;
        final badgeWidth = math.min(
          scale * (active ? 5.9 : 3.8) + 12,
          box.maxWidth,
        );
        final labels = ['很累', '偏累', '平稳', '良好', '充沛'];
        final ticks = span >= 360 && width >= 14 * scale ? 4 : 2;
        String tick(int i) {
          final minute = start + (span * i / ticks).round();
          return minute % 60 == 0 ? '${minute ~/ 60}时' : clockTime(minute);
        }

        final chart = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (at case final minute?)
              Padding(
                padding: EdgeInsets.only(
                  left: (width * (minute - start) / span - badgeWidth / 2)
                      .clamp(0.0, box.maxWidth - badgeWidth),
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: badgeWidth,
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${active ? "现在 " : ""}${clockTime(minute)}',
                      textAlign: TextAlign.center,
                      style: style?.copyWith(color: colors.onPrimaryContainer),
                    ),
                  ),
                ),
              ),
            Row(
              children: [
                RepaintBoundary(
                  child: CustomPaint(
                    size: Size(width, height),
                    painter: _PlotPainter(
                      forecast,
                      original,
                      axis,
                      start,
                      at,
                      colors,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SizedBox(
                    height: height,
                    child: Stack(
                      children: [
                        for (var i = 0; i < labels.length; i++)
                          Positioned(
                            right: 0,
                            top:
                                height -
                                5 -
                                (height - 10) * energyHeight(i * 20 + 10) -
                                scale / 2,
                            child: Text(
                              labels[i],
                              style: style?.copyWith(height: 1),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(
              width: width,
              child: Padding(
                padding: EdgeInsets.only(right: box.maxWidth - width),
                child: Row(
                  children: [
                    for (var i = 0; i <= ticks; i++)
                      Expanded(
                        flex: i == 0 || i == ticks ? 1 : 2,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: i == 0
                              ? Alignment.centerLeft
                              : i == ticks
                              ? Alignment.centerRight
                              : Alignment.center,
                          child: Text(tick(i), style: style),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
        if (onSelect == null) return chart;
        void inspect(Offset p) {
          final slot = (p.dx / width * 96).round().clamp(0, 95);
          onSelect!(slot * 15);
        }

        return ExcludeSemantics(
          child: GestureDetector(
            key: const ValueKey('energy-tide-chart'),
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => inspect(d.localPosition),
            onHorizontalDragUpdate: (d) => inspect(d.localPosition),
            child: chart,
          ),
        );
      },
    );
  }
}

class _PlotPainter extends CustomPainter {
  _PlotPainter(
    this.forecast,
    this.original,
    this.axis,
    this.start,
    this.at,
    this.colors,
  );
  final EnergyForecast forecast;
  final EnergyForecast? original;
  final EnergyAxis? axis;
  final int start;
  final int? at;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final span = minutesPerDay - start;
    double x(int t) => 4 + (w - 8) * (t - start) / span;
    double y(int score) => h - 5 - (h - 10) * energyHeight(score);
    final grid = Paint()..color = colors.outlineVariant.withValues(alpha: .65);
    for (var score = 0; score <= 100; score += 20) {
      canvas.drawLine(Offset(0, y(score)), Offset(w, y(score)), grid);
    }
    // Each bar integrates actual per-minute load over the displayed interval.
    final bar = Paint()..color = colors.primary.withValues(alpha: .22);
    final bin = (span * 5 / w).ceil().clamp(1, 60);
    for (var t = start; t < minutesPerDay; t += bin) {
      final end = math.min(minutesPerDay, t + bin);
      var sum = 0.0;
      for (var m = t; m < end; m++) {
        sum += forecast.loadAt(m, axis);
      }
      final load = sum / ((end - t) * EnergyLevel.high.cost);
      if (load <= 0) continue;
      canvas.drawRect(
        Rect.fromLTWH(
          x(t),
          h - 5 - h * .39 * load,
          math.max(1.0, x(end) - x(t) - 1.5),
          h * .39 * load,
        ),
        bar,
      );
    }
    Offset point(EnergyForecast curve, int t) =>
        Offset(x(t), y(curve.at(t, axis)));
    final dotStep = math.max(1, (span * 11 / w).ceil());
    Path line(EnergyForecast curve) {
      final path = Path()..moveTo(x(start), y(curve.at(start, axis)));
      final step = math.min(15, (span / w).ceil());
      for (var t = start + 1; t < minutesPerDay; t++) {
        final score = curve.at(t, axis);
        final jump = (score - curve.at(t - 1, axis)).abs() > 2;
        if (jump) path.lineTo(x(t - 1), y(curve.at(t - 1, axis)));
        if (jump || t % step == 0 || t == at || (t - start) % dotStep == 0) {
          path.lineTo(x(t), y(score));
        }
      }
      return path..lineTo(x(minutesPerDay), y(curve.at(1439, axis)));
    }

    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.9
      ..color = colors.primary;
    canvas.drawPath(line(forecast), pen);
    if (original case final baseline?) {
      pen
        ..color = colors.onSurfaceVariant
        ..strokeWidth = 1.3;
      for (final PathMetric metric in line(baseline).computeMetrics()) {
        for (double d = 0; d < metric.length; d += 8) {
          canvas.drawPath(metric.extractPath(d, d + 4.5), pen);
        }
      }
    }
    final fill = Paint()..color = colors.primary;

    for (var t = start; t < minutesPerDay; t += dotStep) {
      canvas.drawCircle(point(forecast, t), 2.0, fill);
    }
    if (at case final minute?) {
      final p = point(forecast, minute);
      canvas.drawLine(
        Offset(p.dx, 0),
        Offset(p.dx, h),
        Paint()..color = colors.primary.withValues(alpha: .55),
      );
      canvas.drawCircle(p, 6, Paint()..color = colors.surface);
      canvas.drawCircle(p, 4, fill);
    }
  }

  @override
  bool shouldRepaint(_PlotPainter old) =>
      old.forecast != forecast ||
      old.original != original ||
      old.axis != axis ||
      old.at != at ||
      old.start != start ||
      old.colors != colors;
}
