import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/studio_motion.dart';

/// Phase F: Color Scopes panel.
///
/// Renders four broadcast-grade scopes from the current frame:
/// - Waveform (Y luma distribution per column)
/// - Vectorscope (Cb-Cr chroma plane)
/// - RGB Parade (three waveforms for R, G, B)
/// - Histogram (luma distribution)
///
/// Plus a "legal range" overlay showing the 16–235 luma band.
///
/// The amateur move is to grade by eye on an uncalibrated screen. The pro
/// move is to grade to the scopes. See persona/skills/color-scopes/SKILL.md.
class ColorScopesPanel extends StatefulWidget {
  const ColorScopesPanel({
    required this.onRequestRefresh,
    super.key,
    this.scopes,
    this.autoRefresh = false,
  });

  /// Called when the user wants to refresh the scopes from the current frame.
  /// The parent should call `compute_scopes` via the bridge and pass the
  /// resulting `Scopes` data to this widget via `scopes`.
  final VoidCallback onRequestRefresh;

  /// Pre-computed scopes data (from `compute_scopes` bridge method).
  /// If null, the widget shows a placeholder prompting the user to refresh.
  final ScopesData? scopes;

  /// Compute scopes once when the panel opens instead of waiting for a tap.
  final bool autoRefresh;

  @override
  State<ColorScopesPanel> createState() => _ColorScopesPanelState();
}

class _ColorScopesPanelState extends State<ColorScopesPanel> {
  ScopeType _selected = ScopeType.waveform;

  @override
  void initState() {
    super.initState();
    if (widget.autoRefresh && widget.scopes == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _loading = true);
        widget.onRequestRefresh();
      });
    }
  }

  bool _loading = false;
  int _scopesVersion = 0;

  @override
  void didUpdateWidget(ColorScopesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scopes != null && widget.scopes != oldWidget.scopes) {
      _scopesVersion++;
      if (_loading) _loading = false;
    }
  }

  void _requestRefresh() {
    setState(() => _loading = true);
    widget.onRequestRefresh();
  }

  /// One-line, numbers-first caption for the selected scope. Replaces
  /// the old boxed hint with the actual measured values.
  String _captionFor(ScopesData data) {
    switch (_selected) {
      case ScopeType.waveform:
        return _legalRangeCaption(data.waveform.columns);
      case ScopeType.rgbParade:
        return _legalRangeCaption(data.rgbParade.red);
      case ScopeType.vectorscope:
        final vs = data.vectorscope;
        final center = vs.size / 2;
        var peakRadius = 0.0;
        for (var y = 0; y < vs.size; y++) {
          for (var x = 0; x < vs.size; x++) {
            if (vs.grid[y * vs.size + x] == 0) continue;
            final dx = x - center;
            final dy = y - center;
            final r = math.sqrt(dx * dx + dy * dy);
            if (r > peakRadius) peakRadius = r;
          }
        }
        final pct = (peakRadius / center * 100).round();
        return 'Chroma peak $pct% of full saturation · skin tones ride the I-line';
      case ScopeType.histogram:
        var shadows = 0, mids = 0, highlights = 0, total = 0;
        for (var i = 0; i < data.histogram.bins.length; i++) {
          final count = data.histogram.bins[i];
          total += count;
          if (i < 64) {
            shadows += count;
          } else if (i < 192) {
            mids += count;
          } else {
            highlights += count;
          }
        }
        if (total == 0) return 'No frame data yet';
        String pct(int v) => '${(v * 100 / total).round()}%';
        return 'Shadows ${pct(shadows)} · midtones ${pct(mids)} · highlights ${pct(highlights)}';
    }
  }

  String _legalRangeCaption(List<List<int>> columns) {
    var total = 0, below = 0, above = 0;
    for (final column in columns) {
      for (var y = 0; y < column.length && y < 256; y++) {
        total += column[y];
        if (y < 16) below += column[y];
        if (y > 235) above += column[y];
      }
    }
    if (total == 0) return 'No frame data yet';
    String pct(int v) => '${(v * 100 / total).toStringAsFixed(1)}%';
    return 'Legal range 16–235 · ${pct(below)} below · ${pct(above)} above';
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.scopes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The scope itself is the feature: it gets every spare pixel.
        // Selector and actions sit underneath it, grouped by spacing
        // only — no duplicate dock/panel headings, no filler boxes.
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black,
              border: Border.all(
                color: AppTheme.textSecondary.withValues(alpha: 0.3),
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (data == null && !_loading)
                    const Center(
                      child: Text(
                        'No frame measured yet',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    )
                  else if (data != null)
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      reverseDuration: const Duration(milliseconds: 140),
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeIn,
                      child: CustomPaint(
                        key: ValueKey(_selected),
                        painter: _ScopePainter(
                          scopeType: _selected,
                          data: data,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  if (_loading)
                    const Positioned(
                      right: 10,
                      bottom: 10,
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.primary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: AppTheme.spacing8),
        StudioSegmented(
          items: const ['Waveform', 'Vectorscope', 'RGB Parade', 'Histogram'],
          index: _selected.index,
          semanticLabel: 'Scope type',
          onChanged: (i) => setState(() => _selected = ScopeType.values[i]),
        ),
        const SizedBox(height: AppTheme.spacing8),
        Row(
          children: [
            Expanded(
              child: Text(
                _loading
                    ? 'Reading frame…'
                    : (data == null
                        ? 'Refresh reads the frame under the playhead'
                        : _captionFor(data)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.textSecondary,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: AppTheme.spacing8),
            TweenAnimationBuilder<double>(
              key: ValueKey(_scopesVersion),
              tween: Tween(begin: 1.18, end: 1.0),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              builder: (context, scale, child) =>
                  Transform.scale(scale: scale, child: child),
              child: FilledButton.tonalIcon(
                onPressed: _loading ? null : _requestRefresh,
                icon: const Icon(Icons.refresh, size: 17),
                label: const Text('Refresh'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

enum ScopeType { waveform, vectorscope, rgbParade, histogram }

/// Plain-Dart representation of the scopes data (mirrors the Rust struct).
/// The bridge call returns JSON; the parent widget parses it into this.
class ScopesData {
  ScopesData({
    required this.waveform,
    required this.vectorscope,
    required this.rgbParade,
    required this.histogram,
  });
  final WaveformData waveform;
  final VectorscopeData vectorscope;
  final RgbParadeData rgbParade;
  final HistogramData histogram;
}

class WaveformData {
  // width × 256
  WaveformData({required this.width, required this.columns});
  final int width;
  final List<List<int>> columns;
}

class VectorscopeData {
  // size × size
  VectorscopeData({required this.size, required this.grid});
  final int size;
  final List<int> grid;
}

class RgbParadeData {
  RgbParadeData({
    required this.width,
    required this.red,
    required this.green,
    required this.blue,
  });
  final int width;
  final List<List<int>> red, green, blue;
}

class HistogramData {
  // 256
  HistogramData({required this.bins});
  final List<int> bins;
}

/// Paints the selected scope on a black canvas.
class _ScopePainter extends CustomPainter {
  _ScopePainter({required this.scopeType, required this.data});
  final ScopeType scopeType;
  final ScopesData data;

  @override
  void paint(Canvas canvas, Size size) {
    switch (scopeType) {
      case ScopeType.waveform:
        _paintWaveform(canvas, size, data.waveform);
        _paintLegalRangeOverlay(canvas, size);
        break;
      case ScopeType.vectorscope:
        _paintVectorscope(canvas, size, data.vectorscope);
        _paintVectorscopeOverlay(canvas, size);
        break;
      case ScopeType.rgbParade:
        _paintRgbParade(canvas, size, data.rgbParade);
        _paintLegalRangeOverlay(canvas, size);
        break;
      case ScopeType.histogram:
        _paintHistogram(canvas, size, data.histogram);
        break;
    }
  }

  void _paintWaveform(Canvas canvas, Size size, WaveformData wf) {
    _paintColumns(canvas, Rect.fromLTWH(0, 0, size.width, size.height),
        wf.columns, AppTheme.primary);
  }

  /// Bucketed waveform paint: source columns/luma rows are aggregated
  /// (max) into canvas pixel cells instead of drawing one rect per
  /// source cell (1920×256 ≈ 500k rects before, jank on every refresh).
  void _paintColumns(
    Canvas canvas,
    Rect rect,
    List<List<int>> columns,
    Color color,
  ) {
    if (columns.isEmpty || rect.width <= 0 || rect.height <= 0) return;
    final maxCount = columns
        .expand((c) => c)
        .fold(0, (a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1.0, double.infinity);
    final pxW = rect.width.floor().clamp(1, columns.length);
    final pxH = rect.height.floor().clamp(1, 256);
    final paint = Paint()..style = PaintingStyle.fill;
    for (var px = 0; px < pxW; px++) {
      final x0 = (px * columns.length / pxW).floor();
      final x1 = ((px + 1) * columns.length / pxW)
          .ceil()
          .clamp(x0 + 1, columns.length);
      for (var py = 0; py < pxH; py++) {
        final hi = 255 - (py * 256 / pxH).floor();
        final lo = 255 - ((py + 1) * 256 / pxH).floor();
        var count = 0;
        for (var x = x0; x < x1; x++) {
          final column = columns[x];
          for (var y = lo; y <= hi && y < column.length; y++) {
            if (column[y] > count) count = column[y];
          }
        }
        if (count == 0) continue;
        final alpha = math.sqrt(count / maxCount).clamp(0.0, 1.0);
        paint.color = color.withValues(alpha: alpha);
        canvas.drawRect(
          Rect.fromLTWH(
            rect.left + px * rect.width / pxW,
            rect.top + py * rect.height / pxH,
            rect.width / pxW + 1,
            rect.height / pxH + 1,
          ),
          paint,
        );
      }
    }
  }

  /// The square plot rect the vectorscope grid is drawn into.
  Rect _vectorscopePlotRect(Size size) {
    final side = size.shortestSide;
    return Rect.fromLTWH(
      (size.width - side) / 2,
      (size.height - side) / 2,
      side,
      side,
    );
  }

  void _paintVectorscope(Canvas canvas, Size size, VectorscopeData vs) {
    final paint = Paint()..style = PaintingStyle.fill;
    final maxCount = vs.grid
        .fold(0, (a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1.0, double.infinity);
    final plot = _vectorscopePlotRect(size);
    // Bucket source cells into canvas pixel cells (max), like waveforms.
    final px = plot.width.floor().clamp(1, vs.size);
    for (var py = 0; py < px; py++) {
      final y0 = (py * vs.size / px).floor();
      final y1 = ((py + 1) * vs.size / px).ceil().clamp(y0 + 1, vs.size);
      for (var px2 = 0; px2 < px; px2++) {
        final x0 = (px2 * vs.size / px).floor();
        final x1 = ((px2 + 1) * vs.size / px).ceil().clamp(x0 + 1, vs.size);
        var count = 0;
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            final v = vs.grid[y * vs.size + x];
            if (v > count) count = v;
          }
        }
        if (count == 0) continue;
        final alpha = math.sqrt(count / maxCount).clamp(0.0, 1.0);
        paint.color = AppTheme.primary.withValues(alpha: alpha);
        canvas.drawRect(
          Rect.fromLTWH(
            plot.left + px2 * plot.width / px,
            plot.top + py * plot.height / px,
            plot.width / px + 1,
            plot.height / px + 1,
          ),
          paint,
        );
      }
    }
  }

  void _paintVectorscopeOverlay(Canvas canvas, Size size) {
    // Anchored to the actual plot rect (the painted grid is centred
    // there, not at the canvas centre when the canvas is wide).
    final plot = _vectorscopePlotRect(size);
    final center = plot.center;
    final radius = plot.shortestSide / 2;
    const angle =
        (123.0 + 90.0) * math.pi / 180.0; // adjust for canvas orientation
    final paint = Paint()
      ..color = Colors.yellow.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(
      center,
      Offset(
        center.dx + radius * math.cos(angle),
        center.dy + radius * math.sin(angle),
      ),
      paint,
    );
    // Center cross
    final crossPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(center.dx - 10, center.dy),
      Offset(center.dx + 10, center.dy),
      crossPaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - 10),
      Offset(center.dx, center.dy + 10),
      crossPaint,
    );
  }

  void _paintRgbParade(Canvas canvas, Size size, RgbParadeData parade) {
    final third = size.width / 3;
    _paintSingleParade(
      canvas,
      Rect.fromLTWH(0, 0, third, size.height),
      parade.red,
      Colors.red,
    );
    _paintSingleParade(
      canvas,
      Rect.fromLTWH(third, 0, third, size.height),
      parade.green,
      Colors.green,
    );
    _paintSingleParade(
      canvas,
      Rect.fromLTWH(third * 2, 0, third, size.height),
      parade.blue,
      Colors.blue,
    );
  }

  void _paintSingleParade(
    Canvas canvas,
    Rect rect,
    List<List<int>> data,
    Color color,
  ) {
    _paintColumns(canvas, rect, data, color);
  }

  void _paintHistogram(Canvas canvas, Size size, HistogramData hist) {
    final maxCount = hist.bins
        .fold(0, (a, b) => a > b ? a : b)
        .toDouble()
        .clamp(1.0, double.infinity);
    final paint = Paint()
      ..color = AppTheme.primary.withValues(alpha: 0.85)
      ..style = PaintingStyle.fill;
    final barWidth = size.width / 256.0;
    for (var i = 0; i < 256; i++) {
      final h = (hist.bins[i] / maxCount) * size.height;
      canvas.drawRect(
        Rect.fromLTWH(i * barWidth, size.height - h, barWidth + 1, h),
        paint,
      );
    }
    // Legal-range bounds are verticals here: the histogram x-axis IS
    // luma, so 16 and 235 mark where legal black/white begin.
    final legalPaint = Paint()
      ..color = AppTheme.primary.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    for (final legalX in [16 / 255.0, 235 / 255.0]) {
      final x = legalX * size.width;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), legalPaint);
    }
  }

  void _paintLegalRangeOverlay(Canvas canvas, Size size) {
    // 16/255 and 235/255 of height
    final top = size.height * (1.0 - 235 / 255.0);
    final bottom = size.height * (1.0 - 16 / 255.0);
    final paint = Paint()
      ..color = AppTheme.primary.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(0, top), Offset(size.width, top), paint);
    canvas.drawLine(Offset(0, bottom), Offset(size.width, bottom), paint);
  }

  @override
  bool shouldRepaint(covariant _ScopePainter oldDelegate) =>
      scopeType != oldDelegate.scopeType || data != oldDelegate.data;
}
