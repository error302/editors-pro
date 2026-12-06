import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/models/project_model.dart';

int? slipSourceLimit(ClipModel clip, MediaAssetModel asset) {
  final duration = asset.durationMs;
  if (asset.mediaType == MediaType.image ||
      duration == null ||
      !clip.speed.isFinite ||
      clip.speed <= 0 ||
      clip.durationMs <= 0) {
    return null;
  }
  final span = clip.durationMs * clip.speed;
  if (!span.isFinite || span.floor() >= duration) return null;
  final sourceLength = span.floor().clamp(1, duration).toInt();
  return sourceLength < duration ? duration - sourceLength : null;
}

class SlipSourcePanel extends StatefulWidget {
  const SlipSourcePanel({
    required this.sourceStartMs,
    required this.limitMs,
    required this.apply,
    super.key,
  });

  final int sourceStartMs;
  final int limitMs;
  final Future<void> Function(int sourceStartMs) apply;

  @override
  State<SlipSourcePanel> createState() => _SlipSourcePanelState();
}

class _SlipSourcePanelState extends State<SlipSourcePanel> {
  late final _position =
      TextEditingController(text: widget.sourceStartMs.toString());
  bool _applying = false;

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  Future<void> _commit(int position) async {
    setState(() => _applying = true);
    try {
      await widget.apply(position);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final position = int.tryParse(_position.text);
    final canApply = !_applying &&
        position != null &&
        position <= widget.limitMs &&
        position >= 0 &&
        position != widget.sourceStartMs;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      children: [
        TextField(
          controller: _position,
          enabled: !_applying,
          onChanged: (_) => setState(() {}),
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: 'Start in source (ms)',
            helperText: '0 to ${widget.limitMs} ms',
          ),
        ),
        Slider(
          value: (position ?? 0).clamp(0, widget.limitMs).toDouble(),
          max: widget.limitMs.toDouble(),
          semanticFormatterCallback: (value) =>
              '${value.round()} milliseconds into the source',
          onChanged: _applying
              ? null
              : (value) {
                  setState(() => _position.text = value.round().toString());
                },
        ),
        FilledButton(
          onPressed: canApply ? () => _commit(position) : null,
          child: const Text('Apply slip'),
        ),
      ],
    );
  }
}
