import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Stock preset for the Film Grain picker.
///
/// `intensity`/`grainSize` mirror the engine's `FilmStock::grain_params()`
/// values in `engine/src/effects/grain.rs`. The render path applies them
/// through the `Film Grain` filter (`FilterType::FilmGrain`), whose
/// parameters are `grain` (amount) and `grain_size`.
@immutable
class FilmGrainStock {
  const FilmGrainStock({
    required this.id,
    required this.label,
    required this.intensity,
    required this.grainSize,
  });

  final String id;
  final String label;
  final double intensity;
  final double grainSize;
}

/// Film stocks a user can pick in one tap. Values come from
/// `engine/src/effects/grain.rs` (`FilmStock::grain_params`); the filter
/// path only consumes intensity and size, so per-stock color weights and
/// softness from that module are not claimed here.
const filmGrainStocks = <FilmGrainStock>[
  FilmGrainStock(
      id: 'kodak_portra_400',
      label: 'Kodak Portra 400',
      intensity: 0.12,
      grainSize: 1.2),
  FilmGrainStock(
      id: 'kodak_tri_x_400',
      label: 'Kodak Tri-X 400 (B&W)',
      intensity: 0.30,
      grainSize: 1.8),
  FilmGrainStock(
      id: 'ilford_hp5',
      label: 'Ilford HP5 (B&W)',
      intensity: 0.28,
      grainSize: 1.7),
  FilmGrainStock(
      id: 'ilford_delta_3200',
      label: 'Ilford Delta 3200 (B&W push)',
      intensity: 0.40,
      grainSize: 2.2),
  FilmGrainStock(
      id: 'kodak_vision3_500t',
      label: 'Kodak Vision3 500T',
      intensity: 0.15,
      grainSize: 1.3),
  FilmGrainStock(
      id: 'kodak_vision3_250d',
      label: 'Kodak Vision3 250D (daylight)',
      intensity: 0.10,
      grainSize: 1.1),
  FilmGrainStock(
      id: 'cinestill_800t',
      label: 'CineStill 800T',
      intensity: 0.22,
      grainSize: 1.6),
];

/// Film Grain controls for the inspector.
///
/// Wired to the applied `Film Grain` filter effect: a stock pick sets the
/// filter's `grain`/`grain_size` parameters, and the sliders hydrate from
/// the effect's saved parameters. Halation and VHS remain separate
/// effects in the library; this picker does not fake them inline.
class FilmGrainPicker extends StatefulWidget {
  const FilmGrainPicker({
    required this.onChanged,
    super.key,
    this.initialValues = FilmGrainValues.neutral,
  });
  final void Function(FilmGrainValues values) onChanged;
  final FilmGrainValues initialValues;

  @override
  State<FilmGrainPicker> createState() => _FilmGrainPickerState();
}

class _FilmGrainPickerState extends State<FilmGrainPicker> {
  late FilmGrainValues _v;

  @override
  void initState() {
    super.initState();
    _v = widget.initialValues;
  }

  @override
  void didUpdateWidget(covariant FilmGrainPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Adopt freshly hydrated values (e.g. after loading a saved project)
    // only when the user has not diverged locally from the old values.
    if (widget.initialValues != oldWidget.initialValues &&
        _v == oldWidget.initialValues) {
      _v = widget.initialValues;
    }
  }

  void _update(FilmGrainValues newV) {
    final detected = newV.copyWith(
      stockPreset: FilmGrainValues.stockFor(newV.intensity, newV.grainSize),
    );
    setState(() => _v = detected);
    widget.onChanged(detected);
  }

  void _pickStock(String id) {
    FilmGrainStock? stock;
    for (final candidate in filmGrainStocks) {
      if (candidate.id == id) stock = candidate;
    }
    if (stock == null) {
      _update(_v.copyWith(stockPreset: 'custom'));
      return;
    }
    _update(_v.copyWith(
      stockPreset: stock.id,
      intensity: stock.intensity,
      grainSize: stock.grainSize,
    ));
  }

  FilmGrainStock? get _selectedStock {
    for (final stock in filmGrainStocks) {
      if (stock.id == _v.stockPreset) return stock;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Film Grain', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppTheme.spacing4),
        Text(
          'Pick a film stock, then fine-tune. 15–30% intensity is enough '
          'for most footage. Add Halation or VHS as separate effects.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textSecondary,
              ),
        ),
        const SizedBox(height: AppTheme.spacing16),
        DropdownButton<String>(
          key: const ValueKey('film-grain-stock'),
          value: _v.stockPreset,
          isExpanded: true,
          items: [
            const DropdownMenuItem(value: 'custom', child: Text('Custom')),
            for (final stock in filmGrainStocks)
              DropdownMenuItem(value: stock.id, child: Text(stock.label)),
          ],
          onChanged: (v) {
            if (v != null) _pickStock(v);
          },
        ),
        if (_selectedStock != null)
          Text(
            'Stock sets intensity ${(_selectedStock!.intensity * 100).round()}% '
            'and grain size ${_selectedStock!.grainSize.toStringAsFixed(1)}.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
        const SizedBox(height: AppTheme.spacing16),
        Text('Intensity', style: Theme.of(context).textTheme.bodyMedium),
        Slider(
          key: const ValueKey('film-grain-intensity'),
          value: _v.intensity.clamp(0.0, 1.0).toDouble(),
          min: 0.0,
          max: 1.0,
          divisions: 100,
          label: '${(_v.intensity * 100).round()}%',
          onChanged: (v) => _update(_v.copyWith(intensity: v)),
        ),
        const SizedBox(height: AppTheme.spacing16),
        Text('Grain Size', style: Theme.of(context).textTheme.bodyMedium),
        Slider(
          key: const ValueKey('film-grain-size'),
          value: _v.grainSize.clamp(1.0, 6.0).toDouble(),
          min: 1.0,
          max: 6.0,
          divisions: 50,
          label: _v.grainSize.toStringAsFixed(1),
          onChanged: (v) => _update(_v.copyWith(grainSize: v)),
        ),
      ],
    );
  }
}

@immutable
class FilmGrainValues {
  const FilmGrainValues({
    this.stockPreset = 'custom',
    this.intensity = 0.35,
    this.grainSize = 1.5,
  });

  /// Stock id (`'custom'` when the saved intensity/size match no stock).
  final String stockPreset;
  final double intensity;
  final double grainSize;

  /// Engine defaults for `FilterType::FilmGrain` (`grain` 0.35,
  /// `grain_size` 1.5 in `engine/src/effects/filters.rs`).
  static const neutral = FilmGrainValues();

  /// The stock whose intensity/size match [intensity]/[size], or
  /// `'custom'` when the values were dialed in manually.
  static String stockFor(double intensity, double size) {
    for (final stock in filmGrainStocks) {
      if ((stock.intensity - intensity).abs() < 1e-3 &&
          (stock.grainSize - size).abs() < 1e-3) {
        return stock.id;
      }
    }
    return 'custom';
  }

  /// Hydrate from a saved effect's parameters (`grain`, `grain_size`).
  factory FilmGrainValues.fromParameters(Map<String, double> parameters) {
    final intensity =
        (parameters['grain'] ?? neutral.intensity).clamp(0.0, 1.0).toDouble();
    final grainSize = (parameters['grain_size'] ?? neutral.grainSize)
        .clamp(1.0, 6.0)
        .toDouble();
    return FilmGrainValues(
      stockPreset: stockFor(intensity, grainSize),
      intensity: intensity,
      grainSize: grainSize,
    );
  }

  /// Parameters to persist on the effect, keyed by engine parameter name.
  Map<String, double> toParameters() => {
        'grain': intensity,
        'grain_size': grainSize,
      };

  FilmGrainValues copyWith({
    String? stockPreset,
    double? intensity,
    double? grainSize,
  }) {
    return FilmGrainValues(
      stockPreset: stockPreset ?? this.stockPreset,
      intensity: intensity ?? this.intensity,
      grainSize: grainSize ?? this.grainSize,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FilmGrainValues &&
      other.stockPreset == stockPreset &&
      other.intensity == intensity &&
      other.grainSize == grainSize;

  @override
  int get hashCode => Object.hash(stockPreset, intensity, grainSize);
}
