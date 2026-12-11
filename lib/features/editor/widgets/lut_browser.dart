import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../src/rust/api/bridge_api.dart';

/// Phase F: LUT Browser panel.
///
/// Lets the user browse, import, and apply .cube LUTs to the current clip.
/// Calls `lut_load_cube_content` to parse a .cube file (returned as a
/// serializable struct) and `apply_lut_to_frame` (a future method) to
/// preview the LUT on the current frame.
///
/// The amateur move is to stack 3 creative LUTs hoping one looks right.
/// The pro move is: technical LUT first (Log→Rec.709), then grade, then
/// creative LUT last. See persona/skills/lut-management/SKILL.md.
class LutBrowser extends StatefulWidget {
  const LutBrowser({
    required this.onLutSelected,
    required this.onIntensityChanged,
    super.key,
    this.initialIntensity = 1.0,
    this.initialLutName,
    this.onClear,
  });

  /// Called with the parsed LUT data when the user picks one.
  final void Function(Map<String, dynamic> lutData) onLutSelected;

  /// Called when the user adjusts the LUT intensity (0.0–1.0).
  final void Function(double intensity) onIntensityChanged;

  /// Called when the user removes the loaded LUT.
  final VoidCallback? onClear;

  /// Initial intensity. Defaults to 1.0 (full LUT).
  final double initialIntensity;

  /// Name shown as already loaded (restored from saved project state).
  /// Null means no LUT is loaded and the intensity slider stays disabled.
  final String? initialLutName;

  @override
  State<LutBrowser> createState() => _LutBrowserState();
}

class _LutBrowserState extends State<LutBrowser> {
  late double _intensity;
  String? _loadedLutName;
  bool _isLoading = false;
  bool _intensityTouched = false;

  @override
  void initState() {
    super.initState();
    _intensity = widget.initialIntensity;
    _loadedLutName = widget.initialLutName;
  }

  @override
  void didUpdateWidget(LutBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A restored LUT can arrive after initState (async engine read-back):
    // adopt it only while nothing was imported in this panel instance and
    // the user has not dragged the slider yet.
    if (_loadedLutName == null && widget.initialLutName != null) {
      _loadedLutName = widget.initialLutName;
    }
    if (!_intensityTouched &&
        widget.initialIntensity != oldWidget.initialIntensity) {
      _intensity = widget.initialIntensity;
    }
  }

  Future<void> _importLut() async {
    setState(() => _isLoading = true);
    try {
      // Stream-based pick: SAF/content-URI selections often have no plain
      // path, and the previous path-only read silently did nothing for them.
      // FileType.any (not custom ['cube']): file_picker's Android side has
      // no MIME mapping for 'cube' and throws "Unsupported filter" before
      // the picker even opens (device-verified on S22). The .cube check
      // below enforces the format instead.
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withReadStream: true,
      );
      if (result == null || result.files.isEmpty) return;

      final file = result.files.single;
      if (!file.name.toLowerCase().endsWith('.cube')) {
        throw const FormatException('Please choose an Adobe .cube LUT file.');
      }
      final String content;
      if (file.readStream != null) {
        final bytes = await file.readStream!
            .fold<List<int>>(<int>[], (a, b) => a..addAll(b));
        content = utf8.decode(bytes);
      } else if (file.path != null) {
        content = await File(file.path!).readAsString();
      } else {
        throw const FormatException('The selected LUT file could not be read.');
      }

      final lutData = await lutLoadCubeContent(content: content);
      if (!mounted) return;
      widget.onLutSelected(lutData);
      setState(() => _loadedLutName = file.name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('LUT import failed: $e'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Scrollable: content exceeds the phone dock height (device-verified
    // 58px debug overflow; legal-range hint was clipped).
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('LUT Browser', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppTheme.spacing4),
          Text(
            'Technical LUT first (Log→Rec.709), then grade, then creative LUT last.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          const SizedBox(height: AppTheme.spacing16),
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: _isLoading ? null : _importLut,
                icon: _isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_upload_outlined),
                label: const Text('Import .cube file'),
              ),
              const SizedBox(width: AppTheme.spacing8),
              if (_loadedLutName != null)
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Loaded: $_loadedLutName',
                          style: Theme.of(context).textTheme.bodySmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          setState(() => _loadedLutName = null);
                          widget.onClear?.call();
                        },
                        child: const Text('Remove'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppTheme.spacing16),
          Text(
            'Intensity',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          Slider(
            value: _intensity,
            min: 0.0,
            max: 1.0,
            divisions: 100,
            label: '${(_intensity * 100).round()}%',
            onChanged: _loadedLutName == null
                ? null
                : (v) {
                    _intensityTouched = true;
                    setState(() => _intensity = v);
                    widget.onIntensityChanged(v);
                  },
          ),
          const SizedBox(height: AppTheme.spacing8),
          Text(
            'Lower intensity = blend with original. 100% = full LUT.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                ),
          ),
          const SizedBox(height: AppTheme.spacing16),
          // Safety reminder — the persona pins "legal range" verification after LUT
          Container(
            padding: const EdgeInsets.all(AppTheme.spacing8),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.1),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                const Icon(Icons.warning_amber, color: Colors.amber, size: 20),
                const SizedBox(width: AppTheme.spacing8),
                Expanded(
                  child: Text(
                    'Verify legal range after LUT in full/ultra mode. '
                    'Open color scopes to check.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
