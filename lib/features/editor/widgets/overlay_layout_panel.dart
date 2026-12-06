import 'package:flutter/material.dart';

class OverlayLayoutPanel extends StatefulWidget {
  const OverlayLayoutPanel({
    required this.timeMs,
    required this.revision,
    required this.enabled,
    required this.playing,
    required this.load,
    required this.apply,
    super.key,
  });

  final int timeMs;
  final int revision;
  final bool enabled;
  final bool playing;
  final Future<Map<String, double>> Function(int timeMs) load;
  final Future<void> Function(int timeMs, String property, double value) apply;

  @override
  State<OverlayLayoutPanel> createState() => _OverlayLayoutPanelState();
}

class _OverlayLayoutPanelState extends State<OverlayLayoutPanel> {
  late Future<Map<String, double>> _values = widget.load(widget.timeMs);
  final _draft = <String, double>{};
  bool _saving = false;
  bool _saveFailed = false;

  @override
  void didUpdateWidget(OverlayLayoutPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.playing &&
        (oldWidget.playing ||
            oldWidget.timeMs != widget.timeMs ||
            oldWidget.revision != widget.revision)) {
      _reload();
    }
  }

  void _reload() {
    _draft.clear();
    _values = widget.load(widget.timeMs);
  }

  Future<void> _commit(String property, double value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await widget.apply(widget.timeMs, property, value);
    } catch (_) {
      if (mounted) _saveFailed = true;
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _reload();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, double>>(
        future: _values,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed: () => setState(_reload),
                child: const Text('Retry loading overlay layout'),
              ),
            );
          }
          final values = snapshot.data;
          if (values == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final editable = widget.enabled &&
              !widget.playing &&
              !_saving &&
              snapshot.connectionState == ConnectionState.done;
          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            children: [
              if (_saveFailed) const Text('Could not update the overlay.'),
              for (final (property, label, min, max, steps) in const [
                ('position_x', 'Horizontal', -1.0, 1.0, 200),
                ('position_y', 'Vertical', -1.0, 1.0, 200),
                ('scale', 'Scale', .05, 3.0, 295),
                ('rotation', 'Rotation', -180.0, 180.0, 360),
                ('opacity', 'Opacity', 0.0, 1.0, 100),
              ])
                _control(property, label, min, max, steps,
                    _draft[property] ?? values[property]!, editable),
            ],
          );
        },
      );

  Widget _control(String property, String label, double min, double max,
      int steps, double value, bool editable) {
    String display(double value) => property == 'rotation'
        ? '${value.round()}°'
        : '${(value * 100).round()}%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [Expanded(child: Text(label)), Text(display(value))]),
        Slider(
          key: ValueKey('overlay-$property'),
          value: value.clamp(min, max).toDouble(),
          min: min,
          max: max,
          divisions: steps,
          label: display(value),
          semanticFormatterCallback: (value) => '$label ${display(value)}',
          onChanged: editable
              ? (value) => setState(() => _draft[property] = value)
              : null,
          onChangeEnd: editable ? (value) => _commit(property, value) : null,
        ),
      ],
    );
  }
}
