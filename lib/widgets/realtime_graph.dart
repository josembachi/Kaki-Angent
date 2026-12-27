import 'package:flutter/material.dart';

/// Gráfico sparkline de tempo real desenhado com CustomPainter.
///
/// Estilo neon: linha verde/ciano com brilho, gradiente preenchido e
/// reticula de fundo. Usa um buffer circular de até [maxSamples] pontos.
class RealtimeGraph extends StatefulWidget {
  const RealtimeGraph({
    super.key,
    required this.values,
    this.color,
    this.height = 32,
    this.minValue = 0,
    this.maxValue = 100,
    this.showGrid = true,
    this.thickness = 1.6,
  });

  final List<double> values;
  final Color? color;
  final double height;
  final double minValue;
  final double maxValue;
  final bool showGrid;
  final double thickness;

  @override
  State<RealtimeGraph> createState() => _RealtimeGraphState();
}

class _RealtimeGraphState extends State<RealtimeGraph>
    with SingleTickerProviderStateMixin {
  late final AnimationController _cursor;

  @override
  void initState() {
    super.initState();
    _cursor = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
  }

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? _accent(context);
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: AnimatedBuilder(
        animation: _cursor,
        builder: (_, __) => CustomPaint(
          painter: _RealtimeGraphPainter(
            values: widget.values,
            color: color,
            minValue: widget.minValue,
            maxValue: widget.maxValue,
            showGrid: widget.showGrid,
            thickness: widget.thickness,
            cursorT: _cursor.value,
          ),
        ),
      ),
    );
  }

  Color _accent(BuildContext context) {
    return Theme.of(context).colorScheme.primary;
  }
}

class _RealtimeGraphPainter extends CustomPainter {
  _RealtimeGraphPainter({
    required this.values,
    required this.color,
    required this.minValue,
    required this.maxValue,
    required this.showGrid,
    required this.thickness,
    required this.cursorT,
  });

  final List<double> values;
  final Color color;
  final double minValue;
  final double maxValue;
  final bool showGrid;
  final double thickness;
  final double cursorT;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    final range = (maxValue - minValue).abs().clamp(0.001, double.infinity);

    // Reticula de fundo
    if (showGrid) {
      final grid = Paint()
        ..color = color.withValues(alpha: 0.12)
        ..strokeWidth = 1;
      for (var i = 1; i <= 3; i++) {
        final y = h * i / 4;
        canvas.drawLine(Offset(0, y), Offset(w, y), grid);
      }
    }

    if (values.length < 2) return;

    final pts = <Offset>[];
    final n = values.length;
    for (var i = 0; i < n; i++) {
      final x = w * i / (n - 1);
      final norm = ((values[i] - minValue) / range).clamp(0.0, 1.0);
      final y = h - norm * h;
      pts.add(Offset(x, y));
    }

    // Preenchimento com gradiente
    final fillRect = Rect.fromLTWH(0, 0, w, h);
    final fillPath = Path()..moveTo(pts.first.dx, h);
    for (final p in pts) {
      fillPath.lineTo(p.dx, p.dy);
    }
    fillPath.lineTo(pts.last.dx, h);
    fillPath.close();
    final fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          color.withValues(alpha: 0.28),
          color.withValues(alpha: 0.0),
        ],
      ).createShader(fillRect);
    canvas.drawPath(fillPath, fill);

    // Linha com brilho (glow)
    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness + 3.5
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: 0.20);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    final path = Path()
      ..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].dx, pts[i].dy);
    }
    canvas.drawPath(path, glow);
    canvas.drawPath(path, line);

    // Cursor/pontuação animada (varredura)
    final x = cursorT * w;
    final vLine = Paint()
      ..color = color.withValues(alpha: 0.15)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(x, 0), Offset(x, h), vLine);
  }

  @override
  bool shouldRepaint(covariant _RealtimeGraphPainter old) =>
      old.values != values ||
      old.color != color ||
      old.cursorT != cursorT ||
      old.showGrid != showGrid ||
      old.minValue != minValue ||
      old.maxValue != maxValue ||
      old.thickness != thickness;
}

/// Constrói um buffer circular de tamanho fixo para a sparkline.
class CircularBuffer {
  CircularBuffer(this.capacity) : _data = <double>[];

  final int capacity;
  final List<double> _data;

  void add(double v) {
    _data.add(v);
    if (_data.length > capacity) _data.removeAt(0);
  }

  List<double> get values => List.unmodifiable(_data);
  int get length => _data.length;
  bool get isFull => _data.length == capacity;

  /// Média simples — útil para o valor "atual" quando o refresh é lento.
  double get average => _data.isEmpty
      ? 0
      : _data.reduce((a, b) => a + b) / _data.length;
}
