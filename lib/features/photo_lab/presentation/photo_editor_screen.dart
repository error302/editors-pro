import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../ai/providers/ai_providers.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_motion.dart';
import '../data/openai_photo_suggestions.dart';
import '../data/photo_auto_tone.dart';
import '../data/photo_edit_plan.dart';
import '../data/photo_histogram.dart';
import '../data/photo_look_store.dart';
import '../data/photo_project_repository.dart';
import '../data/photo_recipe.dart';
import '../data/photo_render_service.dart';
import 'photo_curve_editor.dart';

class PhotoEditorScreen extends ConsumerStatefulWidget {
  const PhotoEditorScreen({required this.id, super.key});

  final String id;

  @override
  ConsumerState<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

class _PhotoEditorScreenState extends ConsumerState<PhotoEditorScreen> {
  late Future<PhotoProject> _project =
      ref.read(photoProjectsProvider).open(widget.id);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PhotoProject>(
      future: _project,
      builder: (context, snapshot) {
        final project = snapshot.data;
        if (project != null) return _PhotoWorkspace(project: project);
        return Scaffold(
          appBar: AppBar(title: const Text('PhotoLab')),
          body: Center(
            child: snapshot.hasError
                ? TextButton(
                    child: const Text('Retry opening photo project'),
                    onPressed: () => setState(() => _project =
                        ref.read(photoProjectsProvider).open(widget.id)),
                  )
                : const CircularProgressIndicator(),
          ),
        );
      },
    );
  }
}

enum _PhotoPanel { adjust, presets, masks, crop, retouch, suggest }

/// Tools inside the Adjust panel. Only the active tool's controls are
/// built, so the panel shows one focused card instead of a slider wall.
enum _AdjustTool { tone, color, curves, hsl, detail, mono, grade }

class _PhotoWorkspace extends ConsumerStatefulWidget {
  const _PhotoWorkspace({required this.project});

  final PhotoProject project;

  @override
  ConsumerState<_PhotoWorkspace> createState() => _PhotoWorkspaceState();
}

class _PhotoWorkspaceState extends ConsumerState<_PhotoWorkspace> {
  late PhotoRecipe _recipe = widget.project.recipe;
  late PhotoRecipe _saved = widget.project.recipe;
  final _undo = <PhotoRecipe>[];
  final _redo = <PhotoRecipe>[];
  _PhotoPanel _panel = _PhotoPanel.adjust;
  _AdjustTool _adjustTool = _AdjustTool.tone;
  int _maskSelection = 0;
  Offset? _cloneSource;
  double _cloneRadius = 0.025;
  bool _brushErase = false;
  List<Offset> _activeBrushStroke = const [];
  PhotoCurveChannel _curveChannel = PhotoCurveChannel.master;
  int _curvePointIndex = 1;
  int _hslBand = 0;

  /// The look applied most recently in this session, ringed in the
  /// Presets panel. Any other edit (including undo) clears it, so the
  /// ring never claims a preset the recipe does not represent.
  String? _appliedLookId;

  /// Preset preview thumbnails keyed by `projectId:lookId`: rendered once
  /// from the saved photo, so dragging sliders never re-renders them.
  final _lookPreviews = <String, Future<Uint8List?>>{};

  int get _activeMaskIndex => _recipe.masks.isEmpty
      ? 0
      : _maskSelection.clamp(0, _recipe.masks.length - 1);
  PhotoMask? get _activeMask =>
      _recipe.masks.isEmpty ? null : _recipe.masks[_activeMaskIndex];
  PhotoRecipe? _sliderStart;
  Timer? _previewTimer;
  int _revision = 0;
  bool _rendering = false;
  bool _compare = false;
  bool _busy = false;
  Uint8List? _preview;
  Uint8List? _original;
  PhotoHistogram? _histogram;
  Timer? _histogramTimer;
  int _histogramRequest = 0;
  String? _previewError;
  String? _status;
  final _request = TextEditingController();
  PhotoEditPlan? _proposal;
  Uint8List? _proposalPreview;
  String? _suggestionError;

  @override
  void initState() {
    super.initState();
    _requestPreview();
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _histogramTimer?.cancel();
    _histogramRequest++;
    _request.dispose();
    super.dispose();
  }

  void _requestPreview() {
    _revision++;
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 100), _renderPreview);
  }

  Future<void> _renderPreview() async {
    if (_rendering || !mounted) return;
    final revision = _revision;
    final original = _compare;
    final proposal = original ? null : _proposal;
    final recipe =
        original ? const PhotoRecipe() : proposal?.apply(_recipe) ?? _recipe;
    if (original && _original != null) return;
    _rendering = true;
    try {
      final pixels =
          await ref.read(photoRendererProvider).preview(widget.project, recipe);
      if (!mounted) return;
      if (original) _original = pixels;
      if (revision == _revision) {
        setState(() {
          if (proposal != null) {
            _proposalPreview = pixels;
          } else if (!original) {
            _preview = pixels;
          }
          _previewError = null;
        });
        _scheduleHistogram(pixels);
      }
    } catch (_) {
      if (mounted && revision == _revision) {
        setState(() => _previewError = 'Could not render the photo preview');
      }
    } finally {
      _rendering = false;
      if (mounted && revision != _revision) unawaited(_renderPreview());
    }
  }

  /// Debounced histogram recomputation for freshly rendered preview
  /// bytes: slider drags render previews continuously, so only the
  /// latest bytes (after a short quiet period) are decoded. A decode
  /// failure clears the histogram instead of showing stale or fake
  /// data.
  void _scheduleHistogram(Uint8List bytes) {
    final request = ++_histogramRequest;
    _histogramTimer?.cancel();
    _histogramTimer = Timer(const Duration(milliseconds: 60), () {
      unawaited(_computeHistogram(bytes, request));
    });
  }

  Future<void> _computeHistogram(Uint8List bytes, int request) async {
    final histogram = await _decodeHistogram(bytes);
    if (!mounted || request != _histogramRequest) return;
    setState(() => _histogram = histogram);
  }

  /// Decodes preview bytes to a histogram, or null when the bytes cannot
  /// be decoded (the UI then shows no histogram rather than a stale one).
  Future<PhotoHistogram?> _decodeHistogram(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        final image = frame.image;
        try {
          final data =
              await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (data == null) return null;
          return computePhotoHistogram(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            width: image.width,
            height: image.height,
          );
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  /// Measures the *original* photo (not the current edit) and applies the
  /// smallest tone correction that uses its range. One undoable step; the
  /// photo's geometry, masks, retouching, colour grade and detail stay
  /// untouched (see [PhotoAutoTone.applyTo]).
  Future<void> _autoTone() async {
    if (_busy) return;
    setState(() => _busy = true);
    PhotoHistogram? histogram;
    try {
      final pixels = _original ??
          await ref
              .read(photoRendererProvider)
              .preview(widget.project, const PhotoRecipe());
      _original = pixels;
      histogram = await _decodeHistogram(pixels);
    } catch (_) {
      histogram = null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (histogram == null) {
      _message('Could not measure this photo for auto tone.');
      return;
    }
    final tone = computePhotoAutoTone(histogram);
    if (tone.isNeutral) {
      _message('Auto tone found nothing to correct.');
      return;
    }
    _edit(tone.applyTo(_recipe));
    _message('Auto tone applied Â· ${tone.exposure >= 0 ? '+' : ''}'
        '${tone.exposure.toStringAsFixed(2)} EV');
  }

  void _remember(PhotoRecipe recipe) {
    _undo.add(recipe);
    if (_undo.length > 50) _undo.removeAt(0);
    _redo.clear();
  }

  void _edit(PhotoRecipe recipe, {bool remember = true}) {
    if (_busy || !recipe.isValid) return;
    setState(() {
      if (remember) _remember(_recipe);
      _recipe = recipe;
      _compare = false;
      _previewError = null;
      _status = null;
      _proposal = null;
      _proposalPreview = null;
      _appliedLookId = null;
    });
    _requestPreview();
  }

  /// Applies [look] as one undoable edit and rings it in the Presets
  /// panel until the next edit.
  void _applyLook(PhotoLook look) {
    _edit(look.applyTo(_recipe));
    if (_recipe.isValid && !_busy) setState(() => _appliedLookId = look.id);
  }

  void _history({required bool undo}) {
    final from = undo ? _undo : _redo;
    final to = undo ? _redo : _undo;
    if (_busy || from.isEmpty) return;
    to.add(_recipe);
    _edit(from.removeLast(), remember: false);
  }

  Future<bool> _save({bool notify = true}) async {
    if (_busy) return false;
    if (_recipe == _saved) return true;
    setState(() => _busy = true);
    try {
      await ref.read(photoProjectsProvider).save(widget.project.id, _recipe);
      _saved = _recipe;
      if (notify && mounted) _message('Photo project saved');
      return true;
    } catch (_) {
      if (mounted)
        _message(
            'Could not save the photo project. Your edits are still open.');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leave() async {
    if (!await _save(notify: false) || !mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/photo-lab');
    }
  }

  Future<void> _export(PhotoExportFormat format) async {
    if (!await _save(notify: false) || !mounted) return;
    setState(() => _busy = true);
    try {
      final (width, height) = await ref.read(photoRendererProvider).export(
            widget.project,
            _recipe,
            format,
          );
      if (mounted)
        _message('Saved ${format.label} to Gallery Â· $width Ã— $height');
    } catch (_) {
      if (mounted) _message('Could not save the image to Gallery.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) => setState(() => _status = message);

  Future<void> _suggest({bool cloud = false}) async {
    final request = _request.text.trim();
    if (request.isEmpty || _busy) return;
    final mode = ref.read(aiExecutionModeProvider);
    if (cloud ? !mode.allowsConnected : !mode.offersLocal) return;
    FocusScope.of(context).unfocus();
    if (cloud) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Request an OpenAI photo suggestion?'),
          content: const Text(
            'OpenAI receives your request and current adjustment values. '
            'Your photo stays on this device. Your OpenAI account may be charged.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Send request'),
            ),
          ],
        ),
      );
      if (!mounted ||
          approved != true ||
          _busy ||
          !ref.read(aiExecutionModeProvider).allowsConnected) return;
    }
    setState(() {
      _busy = cloud;
      _proposal = null;
      _proposalPreview = null;
      _compare = false;
      _previewError = null;
      _suggestionError = null;
    });
    try {
      final plan = cloud
          ? await ref
              .read(openAiPhotoSuggestionsProvider)
              .propose(request, _recipe)
          : PhotoEditPlan.local(request, _recipe);
      if (!mounted) return;
      setState(() {
        _proposal = plan;
        _suggestionError = plan == null
            ? 'Try brighter, warmer, cooler, or less saturation.'
            : null;
      });
    } on PhotoSuggestionException catch (error) {
      if (mounted) setState(() => _suggestionError = error.message);
    } catch (_) {
      if (mounted)
        setState(() => _suggestionError = 'Could not get photo suggestions.');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _requestPreview();
      }
    }
  }

  Future<void> _openAiSettings() async {
    await context.push('/photo-ai-settings');
    if (mounted) ref.invalidate(openAiPhotoModelProvider);
  }

  void _cancelSuggestion() {
    setState(() {
      _proposal = null;
      _proposalPreview = null;
      _previewError = null;
    });
    _requestPreview();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leave());
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leading: IconButton(
            tooltip: 'Back to PhotoLab',
            onPressed: _busy ? null : _leave,
            icon: const Icon(Icons.arrow_back),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(widget.project.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              if (widget.project.isRawPreview) ...[
                const SizedBox(width: 8),
                Tooltip(
                  message: 'Editing the camera embedded JPEG preview, '
                      'not a full RAW demosaic',
                  child: Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      widget.project.rawFormat == null
                          ? 'RAW preview'
                          : '${widget.project.rawFormat} preview',
                      style: const TextStyle(fontSize: 10),
                    ),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Save photo project',
              onPressed: _busy || _recipe == _saved ? null : _save,
              icon: const Icon(Icons.save_outlined),
            ),
            PopupMenuButton<PhotoExportFormat>(
              tooltip: 'Export photo',
              enabled: !_busy && _proposal == null,
              icon: const Icon(Icons.ios_share_outlined),
              onSelected: _export,
              itemBuilder: (_) => [
                for (final format in PhotoExportFormat.values)
                  PopupMenuItem(
                      value: format,
                      child: Text('Save ${format.label} to Gallery')),
              ],
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(builder: (context, constraints) {
            final sideBySide = constraints.maxWidth >= 650 &&
                (constraints.maxHeight < 540 || constraints.maxWidth > 900);
            final preview = _buildPreview(context);
            final controls = _buildControls(context);
            if (sideBySide) {
              return Row(children: [
                Expanded(flex: 3, child: preview),
                const VerticalDivider(width: 1, color: StudioColors.hairline),
                Expanded(flex: 2, child: controls),
              ]);
            }
            return Column(children: [
              Expanded(flex: 5, child: preview),
              const Divider(height: 1, color: StudioColors.hairline),
              Expanded(flex: 3, child: controls),
            ]);
          }),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final pixels = _compare ? _original : _proposalPreview ?? _preview;
    final activeMask =
        _panel == _PhotoPanel.masks && !_compare ? _activeMask : null;
    final retouch = _panel == _PhotoPanel.retouch && !_compare;
    return ColoredBox(
      color: StudioColors.canvas,
      child: Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(StudioRadius.card),
                  border: Border.all(color: StudioColors.hairline),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(StudioRadius.card - 1),
                  child: Center(
                    child: pixels != null
                        ? retouch
                            ? _positionedPreview(
                                pixels, _cloneSource, _placeCloneSpot,
                                radius: _cloneRadius)
                            : activeMask != null &&
                                    activeMask.shape == PhotoMaskShape.brush
                                ? _positionedPreview(
                                    pixels,
                                    null,
                                    (_) {},
                                    radius: activeMask.size,
                                    onStrokePoint: _brushStrokePoint,
                                    onStrokeEnd: _finishBrushStroke,
                                    brushOverlays: [
                                      for (final stroke in activeMask.strokes)
                                        (
                                          points: stroke.points
                                              .map((point) => _displayPoint(
                                                  Offset(point.x, point.y)))
                                              .toList(),
                                          erase: stroke.erase,
                                        ),
                                      if (_activeBrushStroke.isNotEmpty)
                                        (
                                          points: _activeBrushStroke
                                              .map(_displayPoint)
                                              .toList(),
                                          erase: _brushErase,
                                        ),
                                    ],
                                  )
                                : activeMask != null
                                    ? _positionedPreview(
                                        pixels,
                                        Offset(activeMask.centerX,
                                            activeMask.centerY),
                                        (point) => _edit(_replaceActiveMask(
                                            activeMask.copyWith(
                                                centerX: point.dx,
                                                centerY: point.dy))))
                                    : InteractiveViewer(
                                        child: Image.memory(
                                          pixels,
                                          fit: BoxFit.contain,
                                          gaplessPlayback: true,
                                          semanticLabel: _compare
                                              ? 'Original photo'
                                              : _proposalPreview != null
                                                  ? 'Proposed photo edit'
                                                  : 'Edited photo',
                                        ),
                                      )
                        : _previewError != null
                            ? TextButton(
                                onPressed: _requestPreview,
                                child: Text(_previewError!))
                            : const CircularProgressIndicator(),
                  ),
                ),
              ),
            ),
          ),
          if (pixels != null)
            // Histogram of the displayed preview, reserved at a fixed
            // height so its arrival never shifts the photo or the
            // bottom bar; empty (never fabricated) until a decode
            // succeeds.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: StudioColors.surface,
                  borderRadius: BorderRadius.circular(StudioRadius.control),
                  border: Border.all(color: StudioColors.hairline),
                ),
                child: SizedBox(
                  height: 56,
                  width: double.infinity,
                  child: _histogram == null
                      ? const SizedBox.shrink()
                      : Semantics(
                          label: 'Photo histogram',
                          child: ExcludeSemantics(
                            child: CustomPaint(
                              painter: _PhotoHistogramPainter(_histogram!),
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                ),
              ),
            ),
          if (_busy ||
              (_proposal != null &&
                  _proposalPreview == null &&
                  _previewError == null))
            const LinearProgressIndicator(),
          if (_proposal != null && _previewError != null)
            TextButton(onPressed: _requestPreview, child: Text(_previewError!)),
          if (_status case final message?)
            Material(
              color: StudioColors.elevated,
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                ),
              ),
            ),
          Material(
            color: StudioColors.surface,
            child: Container(
              decoration: const BoxDecoration(
                border: Border(
                  top: BorderSide(color: StudioColors.hairline),
                ),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Undo photo edit',
                    color: StudioColors.textSecondary,
                    onPressed: _undo.isEmpty || _busy
                        ? null
                        : () => _history(undo: true),
                    icon: const Icon(Icons.undo),
                  ),
                  IconButton(
                    tooltip: 'Redo photo edit',
                    color: StudioColors.textSecondary,
                    onPressed: _redo.isEmpty || _busy
                        ? null
                        : () => _history(undo: false),
                    icon: const Icon(Icons.redo),
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: StudioColors.control,
                          textStyle: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: () {
                          setState(() {
                            _compare = !_compare;
                            _previewError = null;
                          });
                          _requestPreview();
                        },
                        child: Text(
                          _compare ? 'Edited' : 'Original',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _positionedPreview(
      Uint8List pixels, Offset? sourcePin, ValueChanged<Offset> onPoint,
      {double? radius,
      ValueChanged<Offset>? onStrokePoint,
      VoidCallback? onStrokeEnd,
      List<({List<Offset> points, bool erase})>? brushOverlays}) {
    final crop = _recipe.crop;
    final cropped = Size(
        widget.project.width * crop.width, widget.project.height * crop.height);
    final turned = _recipe.quarterTurns.isOdd
        ? Size(cropped.height, cropped.width)
        : cropped;
    final u = ((sourcePin?.dx ?? 0) - crop.left) / crop.width;
    final v = ((sourcePin?.dy ?? 0) - crop.top) / crop.height;
    final (x, y) = switch (_recipe.quarterTurns) {
      1 => (1 - v, u),
      2 => (1 - u, 1 - v),
      3 => (v, 1 - u),
      _ => (u, v),
    };
    final pin = Offset(
      _recipe.flipHorizontal ? 1 - x : x,
      _recipe.flipVertical ? 1 - y : y,
    );

    return LayoutBuilder(builder: (context, constraints) {
      final size =
          applyBoxFit(BoxFit.contain, turned, constraints.biggest).destination;
      if (size.isEmpty) return const SizedBox.shrink();
      final photoShortEdge = widget.project.width < widget.project.height
          ? widget.project.width
          : widget.project.height;
      final markerRadius = radius == null
          ? 10.0
          : radius * photoShortEdge * size.width / turned.width;
      // Display-local point -> original normalized point (inverse of
      // `_displayPoint`), used by both taps and brush strokes.
      Offset toOriginal(Offset local) {
        final x = (local.dx / size.width).clamp(0.0, 1.0);
        final y = (local.dy / size.height).clamp(0.0, 1.0);
        final u = _recipe.flipHorizontal ? 1 - x : x;
        final v = _recipe.flipVertical ? 1 - y : y;
        final (sourceX, sourceY) = switch (_recipe.quarterTurns) {
          1 => (v, 1 - u),
          2 => (1 - u, 1 - v),
          3 => (1 - v, u),
          _ => (u, v),
        };
        return Offset(
          (crop.left + sourceX * crop.width).clamp(0.0, 1.0),
          (crop.top + sourceY * crop.height).clamp(0.0, 1.0),
        );
      }

      return InteractiveViewer(
        panEnabled: onStrokePoint == null,
        scaleEnabled: onStrokePoint == null,
        child: Center(
          child: GestureDetector(
            onTapUp: _busy || onStrokePoint != null
                ? null
                : (details) => onPoint(toOriginal(details.localPosition)),
            child: SizedBox.fromSize(
              size: size,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: onStrokePoint == null
                    ? null
                    : (event) => onStrokePoint(toOriginal(event.localPosition)),
                onPointerMove: onStrokePoint == null
                    ? null
                    : (event) => onStrokePoint(toOriginal(event.localPosition)),
                onPointerUp: onStrokeEnd == null ? null : (_) => onStrokeEnd(),
                onPointerCancel:
                    onStrokeEnd == null ? null : (_) => onStrokeEnd(),
                child: Stack(fit: StackFit.expand, children: [
                  Image.memory(pixels,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      semanticLabel: 'Edited photo'),
                  if (brushOverlays != null && brushOverlays.isNotEmpty)
                    IgnorePointer(
                      child: CustomPaint(
                        painter:
                            _BrushStrokePainter(brushOverlays, markerRadius),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  if (sourcePin != null &&
                      pin.dx >= 0 &&
                      pin.dx <= 1 &&
                      pin.dy >= 0 &&
                      pin.dy <= 1)
                    Positioned(
                      left: size.width * pin.dx - markerRadius,
                      top: size.height * pin.dy - markerRadius,
                      child: IgnorePointer(
                        child: radius == null
                            ? const Icon(Icons.adjust,
                                color: Colors.white,
                                size: 20,
                                shadows: [
                                    Shadow(color: Colors.black, blurRadius: 4),
                                  ])
                            : Container(
                                width: markerRadius * 2,
                                height: markerRadius * 2,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white),
                                ),
                              ),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildControls(BuildContext context) => Material(
        color: StudioColors.canvas,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              decoration: const BoxDecoration(
                color: StudioColors.surface,
                border: Border(
                  bottom: BorderSide(color: StudioColors.hairline),
                ),
              ),
              child: SizedBox(
                height: 54,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (panel, icon, label) in [
                      (_PhotoPanel.adjust, Icons.tune, 'Adjust'),
                      (_PhotoPanel.presets, Icons.palette_outlined, 'Presets'),
                      (_PhotoPanel.masks, Icons.gradient, 'Masks'),
                      (_PhotoPanel.crop, Icons.crop, 'Crop'),
                      (_PhotoPanel.retouch, Icons.healing_outlined, 'Retouch'),
                      (_PhotoPanel.suggest, Icons.auto_awesome, 'Suggest'),
                    ])
                      _railItem(panel, icon, label),
                  ],
                ),
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                reverseDuration: const Duration(milliseconds: 140),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                child: ListView(
                  key: ValueKey(_panel),
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
                  children: switch (_panel) {
                    _PhotoPanel.adjust => [
                        _adjustToolCarousel(),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.tone)
                          _sectionCard(
                            icon: Icons.tune_rounded,
                            title: 'Tone',
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: OutlinedButton.icon(
                                  onPressed: _busy ? null : _autoTone,
                                  icon:
                                      const Icon(Icons.auto_fix_high, size: 18),
                                  label: const Text('Auto tone'),
                                ),
                              ),
                              const SizedBox(height: StudioSpace.x2),
                              _slider('Exposure', _recipe.exposure, -3, 3,
                                  (value) => _recipe.copyWith(exposure: value)),
                              _slider('Contrast', _recipe.contrast, -1, 1,
                                  (value) => _recipe.copyWith(contrast: value)),
                              // --- Tone controls (highlights..grain) ---
                              _slider(
                                  'Highlights',
                                  _recipe.highlights,
                                  -1,
                                  1,
                                  (value) =>
                                      _recipe.copyWith(highlights: value)),
                              _slider('Shadows', _recipe.shadows, -1, 1,
                                  (value) => _recipe.copyWith(shadows: value)),
                              _slider('Whites', _recipe.whites, -1, 1,
                                  (value) => _recipe.copyWith(whites: value)),
                              _slider('Blacks', _recipe.blacks, -1, 1,
                                  (value) => _recipe.copyWith(blacks: value)),
                              _slider('Vignette', _recipe.vignette, -1, 1,
                                  (value) => _recipe.copyWith(vignette: value)),
                              _slider('Grain', _recipe.grain, 0, 1,
                                  (value) => _recipe.copyWith(grain: value)),
                              // --- End tone controls ---
                            ],
                          ),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.color)
                          _sectionCard(
                            icon: Icons.palette_outlined,
                            title: 'Color',
                            children: [
                              _slider(
                                  'Saturation',
                                  _recipe.saturation,
                                  -1,
                                  1,
                                  (value) =>
                                      _recipe.copyWith(saturation: value)),
                              _slider('Vibrance', _recipe.vibrance, -1, 1,
                                  (value) => _recipe.copyWith(vibrance: value)),
                              _slider('Warmth', _recipe.warmth, -1, 1,
                                  (value) => _recipe.copyWith(warmth: value)),
                              _slider(
                                  'Temp',
                                  _recipe.temp * 100,
                                  -100,
                                  100,
                                  (value) =>
                                      _recipe.copyWith(temp: value / 100)),
                              _slider(
                                  'Tint',
                                  _recipe.tint * 100,
                                  -100,
                                  100,
                                  (value) =>
                                      _recipe.copyWith(tint: value / 100)),
                            ],
                          ),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.curves)
                          _sectionCard(
                            icon: Icons.show_chart_rounded,
                            title: 'Curves',
                            children: _curveTools(),
                          ),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.hsl)
                          _sectionCard(
                            icon: Icons.palette_outlined,
                            title: 'HSL mixer',
                            children: _hslTools(),
                          ),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.detail)
                          _sectionCard(
                            icon: Icons.details_outlined,
                            title: 'Detail',
                            children: [
                              _slider('Clarity', _recipe.clarity, -1, 1,
                                  (value) => _recipe.copyWith(clarity: value)),
                              _slider('Texture', _recipe.texture, -1, 1,
                                  (value) => _recipe.copyWith(texture: value)),
                              _slider(
                                  'Sharpen',
                                  _recipe.sharpenAmount,
                                  0,
                                  2,
                                  (value) =>
                                      _recipe.copyWith(sharpenAmount: value)),
                              _slider(
                                  'Sharpen radius',
                                  _recipe.sharpenRadius,
                                  0,
                                  1,
                                  (value) =>
                                      _recipe.copyWith(sharpenRadius: value)),
                              _slider(
                                  'Sharpen threshold',
                                  _recipe.sharpenThreshold,
                                  0,
                                  1,
                                  (value) => _recipe.copyWith(
                                      sharpenThreshold: value)),
                              _slider(
                                  'Luminance NR',
                                  _recipe.luminanceNr,
                                  0,
                                  1,
                                  (value) =>
                                      _recipe.copyWith(luminanceNr: value)),
                              _slider('Color NR', _recipe.colorNr, 0, 1,
                                  (value) => _recipe.copyWith(colorNr: value)),
                            ],
                          ),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.mono)
                          _sectionCard(
                            icon: Icons.contrast_outlined,
                            title: 'Black & white',
                            children: _monoTools(),
                          ),
                        const SizedBox(height: StudioSpace.x3),
                        if (_adjustTool == _AdjustTool.grade)
                          _sectionCard(
                            icon: Icons.color_lens_outlined,
                            title: 'Color grading',
                            children: _gradingTools(),
                          ),
                      ],
                    _PhotoPanel.presets => _presetTools(),
                    _PhotoPanel.masks => _maskTools(),
                    _PhotoPanel.retouch => _retouchTools(),
                    _PhotoPanel.suggest => _suggestionTools(),
                    _PhotoPanel.crop => _cropTools(),
                  },
                ),
              ),
            ),
            if (_panel == _PhotoPanel.suggest)
              if (_proposal case final proposal?) _proposalActions(proposal),
          ],
        ),
      );

  void _placeCloneSpot(Offset point) {
    if (_recipe.cloneSpots.length >= PhotoRecipe.maxCloneSpots) return;
    final source = _cloneSource;
    if (source == null) {
      setState(() => _cloneSource = point);
      return;
    }
    if ((source - point).distanceSquared < 0.000001) return;
    _cloneSource = null;
    _edit(_recipe.copyWith(cloneSpots: [
      ..._recipe.cloneSpots,
      PhotoCloneSpot(
        sourceX: source.dx,
        sourceY: source.dy,
        targetX: point.dx,
        targetY: point.dy,
        radius: _cloneRadius,
      ),
    ]));
  }

  /// Original-image normalized point -> displayed normalized point
  /// (the inverse of the tap conversion in `_positionedPreview`).
  Offset _displayPoint(Offset original) {
    final crop = _recipe.crop;
    final u = (original.dx - crop.left) / crop.width;
    final v = (original.dy - crop.top) / crop.height;
    final (x, y) = switch (_recipe.quarterTurns) {
      1 => (1 - v, u),
      2 => (1 - u, 1 - v),
      3 => (v, 1 - u),
      _ => (u, v),
    };
    return Offset(
      _recipe.flipHorizontal ? 1 - x : x,
      _recipe.flipVertical ? 1 - y : y,
    );
  }

  /// Live brush input, in original normalized coordinates. Points
  /// are decimated to at most a quarter brush radius apart and the
  /// per-mask point cap is enforced here as well as natively.
  void _brushStrokePoint(Offset point) {
    final mask = _activeMask;
    if (mask == null || mask.shape != PhotoMaskShape.brush || _busy) return;
    if (_activeBrushStroke.isNotEmpty) {
      final minDistance = math.max(0.004, mask.size * 0.25);
      if ((point - _activeBrushStroke.last).distance < minDistance) return;
      final committed = mask.strokes
          .fold<int>(0, (sum, stroke) => sum + stroke.points.length);
      if (committed + _activeBrushStroke.length >= PhotoMask.maxBrushPoints) {
        return;
      }
    }
    setState(() => _activeBrushStroke = [..._activeBrushStroke, point]);
  }

  void _finishBrushStroke() {
    final points = _activeBrushStroke;
    if (points.isEmpty) return;
    setState(() => _activeBrushStroke = const []);
    final mask = _activeMask;
    if (mask == null || mask.shape != PhotoMaskShape.brush) return;
    _edit(_replaceActiveMask(mask.copyWith(strokes: [
      ...mask.strokes,
      PhotoBrushStroke(
        erase: _brushErase,
        points:
            points.map((point) => PhotoBrushPoint(point.dx, point.dy)).toList(),
      ),
    ])));
  }

  List<Widget> _retouchTools() {
    final spots = _recipe.cloneSpots;
    final full = spots.length >= PhotoRecipe.maxCloneSpots;
    return [
      Semantics(
        liveRegion: true,
        child: Text(full
            ? 'Remove a clone spot to add another.'
            : _cloneSource == null
                ? 'Tap a clean area to sample from the original.'
                : 'Tap the spot you want to cover.'),
      ),
      Row(
        children: [
          const Text('Radius'),
          Expanded(
            child: Slider(
              value: _cloneRadius,
              min: 0.005,
              max: 0.06,
              divisions: 22,
              label: '${(_cloneRadius * 100).toStringAsFixed(1)}%',
              semanticFormatterCallback: (value) =>
                  '${(value * 100).toStringAsFixed(1)} percent of short edge',
              onChanged: _busy || full
                  ? null
                  : (value) => setState(() => _cloneRadius = value),
            ),
          ),
          if (_cloneSource != null)
            IconButton(
              onPressed:
                  _busy ? null : () => setState(() => _cloneSource = null),
              tooltip: 'Clear sample point',
              icon: const Icon(Icons.close),
            ),
        ],
      ),
      for (var index = 0; index < spots.length; index++)
        ListTile(
          dense: true,
          title: Text('Clone spot ${index + 1}'),
          trailing: IconButton(
            tooltip: 'Remove clone spot ${index + 1}',
            onPressed: _busy
                ? null
                : () => _edit(_recipe.copyWith(
                      cloneSpots: [...spots]..removeAt(index),
                    )),
            icon: const Icon(Icons.delete_outline),
          ),
        ),
    ];
  }

  PhotoRecipe _withCurvePoints(List<PhotoCurvePoint> points) => _recipe
      .copyWith(curves: _recipe.curves.withChannel(_curveChannel, points));

  void _finishSliderGesture() {
    final before = _sliderStart;
    _sliderStart = null;
    if (before != null && _recipe != before) {
      setState(() => _remember(before));
    }
  }

  Color _curveColor(PhotoCurveChannel channel) => switch (channel) {
        PhotoCurveChannel.master => StudioColors.textPrimary,
        PhotoCurveChannel.red => const Color(0xFFFF5B52),
        PhotoCurveChannel.green => StudioColors.success,
        PhotoCurveChannel.blue => const Color(0xFF5EB1EF),
      };

  static const _hslBandColors = [
    Color(0xFFFF453A),
    Color(0xFFFF9500),
    Color(0xFFFFD60A),
    Color(0xFF30D158),
    Color(0xFF64D2FF),
    Color(0xFF0A84FF),
    Color(0xFFBF5AF2),
    Color(0xFFFF375F),
  ];

  /// Small colour dot used as a chip avatar (curve channel / HSL band).
  static Widget _chipDot(Color color) => Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x40000000), width: 0.5),
        ),
      );

  /// Studio chip styling for the Adjust panel's chip rows: soft-blue
  /// selection, hairline borders, capsule shape, no checkmarks.
  Widget _styledChips(Widget child) => Theme(
        data: Theme.of(context).copyWith(
          chipTheme: ChipThemeData(
            backgroundColor: StudioColors.elevated,
            selectedColor: StudioColors.controlSoft,
            labelStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: StudioColors.textSecondary,
            ),
            secondaryLabelStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: StudioColors.textPrimary,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(StudioRadius.capsule),
            ),
            side: const BorderSide(color: StudioColors.hairline),
          ),
        ),
        child: child,
      );

  /// Grouped Adjust section: icon + title header over a hairline card.
  Widget _sectionCard({
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) =>
      Container(
        decoration: BoxDecoration(
          color: StudioColors.surface,
          borderRadius: BorderRadius.circular(StudioRadius.card),
          border: Border.all(color: StudioColors.hairline),
        ),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 17, color: StudioColors.control),
                const SizedBox(width: StudioSpace.x2),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: StudioColors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: StudioSpace.x2),
            ...children,
          ],
        ),
      );

  /// One panel-rail destination: pill-highlighted icon over its label.
  Widget _railItem(_PhotoPanel panel, IconData icon, String label) {
    final selected = _panel == panel;
    final reduce = StudioMotion.reduced(context);
    return Expanded(
      child: Semantics(
        selected: selected,
        child: StudioPressable(
          semanticLabel: label,
          onTap: () {
            final resumeEdit = panel == _PhotoPanel.retouch && _compare;
            setState(() {
              _panel = panel;
              _cloneSource = null;
              if (resumeEdit) _compare = false;
            });
            if (resumeEdit) _requestPreview();
          },
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: reduce ? Duration.zero : StudioMotion.fast,
                curve: StudioMotion.snappy,
                width: 36,
                height: 28,
                decoration: BoxDecoration(
                  color:
                      selected ? StudioColors.controlSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: selected
                        ? StudioColors.controlBorder
                        : Colors.transparent,
                  ),
                ),
                child: Icon(
                  icon,
                  size: 19,
                  color: selected
                      ? StudioColors.control
                      : StudioColors.textSecondary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.1,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? StudioColors.textPrimary
                      : StudioColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The Adjust panel's tool rail: every tool as an icon+label item with
  /// exactly one highlighted, matching the reference designs' "one active
  /// tool" pattern. Only the selected tool's card is built below.
  Widget _adjustToolCarousel() {
    const tools = <(_AdjustTool, IconData, String)>[
      (_AdjustTool.tone, Icons.tune_rounded, 'Tone'),
      (_AdjustTool.color, Icons.palette_outlined, 'Color'),
      (_AdjustTool.curves, Icons.show_chart_rounded, 'Curves'),
      (_AdjustTool.hsl, Icons.colorize, 'HSL'),
      (_AdjustTool.detail, Icons.details_outlined, 'Detail'),
      (_AdjustTool.mono, Icons.contrast_outlined, 'B&W'),
      (_AdjustTool.grade, Icons.color_lens_outlined, 'Grade'),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (index, (tool, icon, label)) in tools.indexed) ...[
            if (index > 0) const SizedBox(width: 6),
            _adjustToolItem(tool, icon, label),
          ],
        ],
      ),
    );
  }

  Widget _adjustToolItem(_AdjustTool tool, IconData icon, String label) {
    final selected = _adjustTool == tool;
    final reduce = StudioMotion.reduced(context);
    return Semantics(
      selected: selected,
      button: true,
      label: '$label tool',
      child: StudioPressable(
        onTap: () => setState(() => _adjustTool = tool),
        child: SizedBox(
          width: 60,
          child: Column(
            children: [
              AnimatedContainer(
                duration: reduce ? Duration.zero : StudioMotion.fast,
                curve: StudioMotion.snappy,
                width: 40,
                height: 30,
                decoration: BoxDecoration(
                  color:
                      selected ? StudioColors.controlSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: selected
                        ? StudioColors.controlBorder
                        : Colors.transparent,
                  ),
                ),
                child: Icon(
                  icon,
                  size: 18,
                  color: selected
                      ? StudioColors.control
                      : StudioColors.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? StudioColors.textPrimary
                      : StudioColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _curveTools() {
    final points = _recipe.curves.pointsFor(_curveChannel);
    final index = _curvePointIndex.clamp(0, points.length - 1);
    final point = points[index];
    final isEndpoint = index == 0 || index == points.length - 1;
    final inputMin = isEndpoint ? point.x : points[index - 1].x + 0.02;
    final inputMax = isEndpoint ? point.x : points[index + 1].x - 0.02;
    return [
      _styledChips(
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final channel in PhotoCurveChannel.values)
              ChoiceChip(
                avatar: _chipDot(_curveColor(channel)),
                showCheckmark: false,
                label: Text(switch (channel) {
                  PhotoCurveChannel.master => 'Master',
                  PhotoCurveChannel.red => 'Red',
                  PhotoCurveChannel.green => 'Green',
                  PhotoCurveChannel.blue => 'Blue',
                }),
                selected: channel == _curveChannel,
                onSelected: _busy
                    ? null
                    : (selected) {
                        if (!selected) return;
                        setState(() {
                          _curveChannel = channel;
                          // Keep the selection valid for the channel
                          // being switched to (it may have fewer points).
                          final target = _recipe.curves.pointsFor(channel);
                          _curvePointIndex = index.clamp(0, target.length - 1);
                        });
                      },
              ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      PhotoCurveEditor(
        points: points,
        curveColor: _curveColor(_curveChannel),
        selectedIndex: index,
        enabled: !_busy,
        onPointSelected: (selected) =>
            setState(() => _curvePointIndex = selected),
        onDragStart: () => _sliderStart = _recipe,
        onChanged: (changed) =>
            _edit(_withCurvePoints(changed), remember: false),
        onDragEnd: _finishSliderGesture,
      ),
      if (!isEndpoint && inputMax - inputMin >= 0.01)
        _slider(
          'Point input',
          point.x,
          inputMin,
          inputMax,
          (value) =>
              _withCurvePoints([...points]..[index] = point.copyWith(x: value)),
        ),
      _slider(
        'Point output',
        point.y,
        0,
        1,
        (value) =>
            _withCurvePoints([...points]..[index] = point.copyWith(y: value)),
      ),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton(
            onPressed: _busy || points.length >= PhotoCurves.maxPoints
                ? null
                : _addCurvePoint,
            child: const Text('Add point'),
          ),
          OutlinedButton(
            onPressed: _busy || isEndpoint || points.length <= 2
                ? null
                : () {
                    setState(() => _curvePointIndex = index - 1);
                    _edit(_withCurvePoints([...points]..removeAt(index)));
                  },
            child: const Text('Remove point'),
          ),
          TextButton(
            onPressed: _busy || _recipe.curves.isIdentity
                ? null
                : () {
                    setState(() => _curvePointIndex = 1);
                    _edit(_recipe.copyWith(curves: const PhotoCurves()));
                  },
            child: const Text('Reset curves'),
          ),
        ],
      ),
    ];
  }

  void _addCurvePoint() {
    final points = _recipe.curves.pointsFor(_curveChannel);
    var segment = 0;
    var widest = -1.0;
    for (var i = 0; i < points.length - 1; i++) {
      final width = points[i + 1].x - points[i].x;
      if (width > widest) {
        widest = width;
        segment = i;
      }
    }
    final x = (points[segment].x + points[segment + 1].x) / 2;
    final inserted = [...points]
      ..insert(segment + 1, PhotoCurvePoint(x, evaluatePhotoCurve(points, x)));
    setState(() => _curvePointIndex = segment + 1);
    _edit(_withCurvePoints(inserted));
  }

  List<Widget> _hslTools() {
    final band = _hslBand.clamp(0, PhotoHsl.bandCount - 1);
    final name = PhotoHsl.bandNames[band];
    final hsl = _recipe.hsl;
    return [
      _styledChips(
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (var bandIndex = 0; bandIndex < PhotoHsl.bandCount; bandIndex++)
              ChoiceChip(
                avatar: _chipDot(_hslBandColors[bandIndex]),
                showCheckmark: false,
                label: Text(PhotoHsl.bandNames[bandIndex]),
                selected: bandIndex == band,
                onSelected: _busy
                    ? null
                    : (selected) {
                        if (selected) setState(() => _hslBand = bandIndex);
                      },
              ),
          ],
        ),
      ),
      const SizedBox(height: StudioSpace.x2),
      _slider('$name hue', hsl.hue[band], -180, 180,
          (value) => _recipe.copyWith(hsl: hsl.copyWithBand(band, hue: value))),
      _slider(
          '$name saturation',
          hsl.saturation[band],
          -1,
          1,
          (value) =>
              _recipe.copyWith(hsl: hsl.copyWithBand(band, saturation: value))),
      _slider(
          '$name luminance',
          hsl.luminance[band],
          -1,
          1,
          (value) =>
              _recipe.copyWith(hsl: hsl.copyWithBand(band, luminance: value))),
      if (!hsl.isNeutral)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _busy
                ? null
                : () => _edit(_recipe.copyWith(hsl: const PhotoHsl())),
            child: const Text('Reset HSL mixer'),
          ),
        ),
    ];
  }

  /// B&W mixer controls. Weights are presented as -100..100 while
  /// the recipe stores -1..1; each slider scales that channel's
  /// share of the weighted luma (see native `mono_luma`).
  List<Widget> _monoTools() {
    final recipes = _recipe;
    List<double> withWeight(int index, double value) =>
        [...recipes.monoWeights]..[index] = value / 100;
    return [
      Row(
        children: [
          const Expanded(child: Text('Black & white mix')),
          Semantics(
            label: 'Black & white mix',
            toggled: recipes.monoEnabled,
            child: Switch(
              value: recipes.monoEnabled,
              onChanged: _busy
                  ? null
                  : (value) => _edit(recipes.copyWith(monoEnabled: value)),
            ),
          ),
        ],
      ),
      if (recipes.monoEnabled)
        for (var i = 0; i < PhotoRecipe.monoWeightNames.length; i++)
          _slider(
            'Mono ${PhotoRecipe.monoWeightNames[i]}',
            recipes.monoWeights[i] * 100,
            -100,
            100,
            (value) => recipes.copyWith(monoWeights: withWeight(i, value)),
          ),
    ];
  }

  /// Colour-grading zone tints as grouped sliders (v1 in place of
  /// 2D wheels): three zones Ã— R/G/B, presented as -100..100 and
  /// stored as -1..1 offsets applied by tonal zone weight.
  List<Widget> _gradingTools() {
    final recipes = _recipe;
    List<double> withZone(List<double> zone, int channel, double value) =>
        [...zone]..[channel] = value / 100;
    const channelNames = ['red', 'green', 'blue'];
    final zones = [
      (PhotoRecipe.gradingZoneNames[0], recipes.gradingShadows),
      (PhotoRecipe.gradingZoneNames[1], recipes.gradingMidtones),
      (PhotoRecipe.gradingZoneNames[2], recipes.gradingHighlights),
    ];
    return [
      for (final (zoneName, values) in zones)
        for (var c = 0; c < 3; c++)
          _slider(
            '$zoneName ${channelNames[c]}',
            values[c] * 100,
            -100,
            100,
            (value) {
              final updated = withZone(values, c, value);
              return switch (zoneName) {
                'Shadows' => recipes.copyWith(gradingShadows: updated),
                'Midtones' => recipes.copyWith(gradingMidtones: updated),
                'Highlights' => recipes.copyWith(gradingHighlights: updated),
                _ => recipes,
              };
            },
          ),
    ];
  }

  List<Widget> _maskTools() {
    final mask = _activeMask;
    final canAdd = !_busy && _recipe.masks.length < PhotoRecipe.maxMasks;
    return [
      Row(
        children: [
          for (final (index, shape) in PhotoMaskShape.values.indexed) ...[
            if (index > 0) const SizedBox(width: 6),
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 36),
                  textStyle: const TextStyle(fontSize: 12),
                ),
                onPressed: canAdd ? () => _addMask(shape) : null,
                child: Text(switch (shape) {
                  PhotoMaskShape.radial => 'Add radial',
                  PhotoMaskShape.linear => 'Add linear',
                  PhotoMaskShape.brush => 'Add brush',
                }),
              ),
            ),
          ],
        ],
      ),
      if (mask != null) ...[
        Wrap(
          spacing: 8,
          children: [
            for (final (index, layer) in _recipe.masks.indexed)
              ChoiceChip(
                label: Text('${switch (layer.shape) {
                  PhotoMaskShape.radial => 'Radial',
                  PhotoMaskShape.linear => 'Linear',
                  PhotoMaskShape.brush => 'Brush'
                }} ${index + 1}'),
                selected: index == _activeMaskIndex,
                onSelected: _busy
                    ? null
                    : (selected) {
                        if (selected) setState(() => _maskSelection = index);
                      },
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(mask.shape == PhotoMaskShape.brush
              ? 'Paint on the photo to adjust the brushed area.'
              : 'Tap the photo to move the selected mask.'),
        ),
        _slider('Mask exposure', mask.exposure, -3, 3,
            (value) => _replaceActiveMask(mask.copyWith(exposure: value))),
        _slider('Mask opacity', mask.opacity, 0, 1,
            (value) => _replaceActiveMask(mask.copyWith(opacity: value))),
        _slider('Mask contrast', mask.contrast, -1, 1,
            (value) => _replaceActiveMask(mask.copyWith(contrast: value))),
        _slider('Mask saturation', mask.saturation, -1, 1,
            (value) => _replaceActiveMask(mask.copyWith(saturation: value))),
        _slider('Mask warmth', mask.warmth, -1, 1,
            (value) => _replaceActiveMask(mask.copyWith(warmth: value))),
        if (mask.shape == PhotoMaskShape.brush) ...[
          _slider('Brush radius', mask.size, 0.005, 0.5,
              (value) => _replaceActiveMask(mask.copyWith(size: value))),
          _slider('Brush feather', mask.feather, 0, 1,
              (value) => _replaceActiveMask(mask.copyWith(feather: value))),
          Row(
            children: [
              const Expanded(
                child: Text('Erase brush\n'
                    'Erase strokes subtract painted area'),
              ),
              Semantics(
                label: 'Erase brush',
                toggled: _brushErase,
                child: Switch(
                  value: _brushErase,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _brushErase = value),
                ),
              ),
            ],
          ),
          Text(
            '${mask.strokes.length} brush '
            '${mask.strokes.length == 1 ? 'stroke' : 'strokes'} Â· '
            '${mask.strokes.fold<int>(0, (sum, stroke) => sum + stroke.points.length)} points',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Wrap(spacing: 8, children: [
            OutlinedButton(
              onPressed: _busy || mask.strokes.isEmpty
                  ? null
                  : () => _edit(_replaceActiveMask(
                      mask.copyWith(strokes: [...mask.strokes]..removeLast()))),
              child: const Text('Undo brush stroke'),
            ),
            OutlinedButton(
              onPressed: _busy || mask.strokes.isEmpty
                  ? null
                  : () => _edit(
                      _replaceActiveMask(mask.copyWith(strokes: const []))),
              child: const Text('Clear brush'),
            ),
          ]),
        ] else ...[
          if (mask.shape == PhotoMaskShape.radial) ...[
            _slider('Radius', mask.size, 0.05, 1,
                (value) => _replaceActiveMask(mask.copyWith(size: value))),
            _slider('Feather', mask.feather, 0, 1,
                (value) => _replaceActiveMask(mask.copyWith(feather: value))),
          ] else ...[
            _slider('Gradient width', mask.size, 0.05, 1,
                (value) => _replaceActiveMask(mask.copyWith(size: value))),
            _slider('Gradient angle', mask.angle, -180, 180,
                (value) => _replaceActiveMask(mask.copyWith(angle: value))),
          ],
          _slider('Original horizontal position', mask.centerX, 0, 1,
              (value) => _replaceActiveMask(mask.copyWith(centerX: value))),
          _slider('Original vertical position', mask.centerY, 0, 1,
              (value) => _replaceActiveMask(mask.copyWith(centerY: value))),
        ],
        TextButton(
          onPressed: _busy
              ? null
              : () => _edit(_recipe.copyWith(
                    masks: [..._recipe.masks]..removeAt(_activeMaskIndex),
                  )),
          child: const Text('Remove selected mask'),
        ),
      ],
    ];
  }

  void _addMask(PhotoMaskShape shape) {
    final crop = _recipe.crop;
    _maskSelection = _recipe.masks.length;
    _edit(_recipe.copyWith(masks: [
      ..._recipe.masks,
      PhotoMask(
        shape: shape,
        centerX: crop.left + crop.width / 2,
        centerY: crop.top + crop.height / 2,
        // Brush size is a radius (fraction of the short edge), far
        // smaller than a radial mask's default extent.
        size: shape == PhotoMaskShape.brush ? 0.06 : 0.35,
      ),
    ]));
  }

  PhotoRecipe _replaceActiveMask(PhotoMask mask) {
    final masks = [..._recipe.masks];
    masks[_activeMaskIndex] = mask;
    return _recipe.copyWith(masks: masks);
  }

  List<Widget> _presetTools() => [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Presets replace the current color adjustments.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        SizedBox(
          height: 108,
          child: ListView.separated(
            key: const ValueKey('photo-look-strip'),
            scrollDirection: Axis.horizontal,
            itemCount: PhotoLook.builtIn.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, index) {
              final look = PhotoLook.builtIn[index];
              return _LookCard(
                name: look.name,
                preview: _lookPreview(look),
                selected: _appliedLookId == look.id,
                onTap: _busy ? null : () => _applyLook(look),
              );
            },
          ),
        ),
        const Divider(),
        ..._savedPresetTools(),
      ];

  /// Renders (once) a small preview of [look] applied to this project's
  /// saved photo. Failures keep an honest placeholder tile.
  Future<Uint8List?> _lookPreview(PhotoLook look) {
    final key = '${widget.project.id}:${look.id}';
    return _lookPreviews.putIfAbsent(key, () async {
      try {
        return await ref.read(photoRendererProvider).thumbnail(
              widget.project,
              look.applyTo(widget.project.recipe),
              size: 192,
            );
      } catch (_) {
        return null;
      }
    });
  }

  List<Widget> _savedPresetTools() => [
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              onPressed: _busy ? null : () => _addSavedPreset(importing: false),
              child: const Text('Save current color'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : () => _addSavedPreset(importing: true),
              child: const Text('Import preset'),
            ),
          ],
        ),
        ...ref.watch(savedPhotoLooksProvider).when(
              loading: () => [const LinearProgressIndicator()],
              error: (_, __) => [
                TextButton(
                  onPressed: () => ref.invalidate(savedPhotoLooksProvider),
                  child: const Text('Retry saved presets'),
                )
              ],
              data: (looks) => [
                for (final look in looks)
                  Material(
                    color: Colors.transparent,
                    child: ListTile(
                      title: Text(look.name),
                      onTap: _busy ? null : () => _applyLook(look),
                      trailing: PopupMenuButton<String>(
                        tooltip: 'Options for ${look.name}',
                        enabled: !_busy,
                        onSelected: (action) =>
                            _manageSavedPreset(action, look),
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                              value: 'export',
                              child: Text('Copy preset recipe')),
                          PopupMenuItem(
                              value: 'delete', child: Text('Delete preset')),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
      ];

  Future<void> _addSavedPreset({required bool importing}) async {
    var draft = '';
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title:
            Text(importing ? 'Import PhotoLab preset' : 'Save PhotoLab preset'),
        content: SingleChildScrollView(
          child: TextField(
            autofocus: true,
            minLines: importing ? 3 : 1,
            maxLines: importing ? 6 : 1,
            maxLength: importing ? 4096 : 64,
            decoration: InputDecoration(
                labelText: importing ? 'Paste preset recipe' : 'Preset name'),
            onChanged: (value) => draft = value,
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, draft.trim()),
            child: Text(importing ? 'Import' : 'Save'),
          ),
        ],
      ),
    );
    if (!mounted || value == null || _busy) return;
    setState(() => _busy = true);
    try {
      final store = ref.read(photoLookStoreProvider);
      if (importing) {
        await store.importPreset(value);
      } else {
        await store.save(value, _recipe);
      }
      if (!mounted) return;
      ref.invalidate(savedPhotoLooksProvider);
      _message(importing ? 'Preset imported' : 'Preset saved');
    } on FormatException catch (error) {
      if (mounted) _message(error.message);
    } catch (_) {
      if (mounted) _message('Could not store the preset');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _manageSavedPreset(String action, PhotoLook look) async {
    try {
      final store = ref.read(photoLookStoreProvider);
      if (action == 'delete') {
        await store.delete(look.id);
        if (mounted) ref.invalidate(savedPhotoLooksProvider);
      } else {
        await Clipboard.setData(ClipboardData(text: store.exportPreset(look)));
        if (mounted) _message('Preset recipe copied');
      }
    } catch (_) {
      if (mounted)
        _message(
            'Could not ${action == 'delete' ? 'delete' : 'copy'} the preset');
    }
  }

  List<Widget> _suggestionTools() {
    final proposal = _proposal;
    final mode = ref.watch(aiExecutionModeProvider);
    final model = ref.watch(openAiPhotoModelProvider).valueOrNull;
    return [
      TextField(
        controller: _request,
        maxLength: 200,
        enabled: !_busy,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _suggest(cloud: !mode.offersLocal),
        decoration: const InputDecoration(
          labelText: 'Describe the photo change',
          hintText: 'Make it brighter and warmer',
        ),
      ),
      if (_suggestionError != null)
        Text(_suggestionError!, style: Theme.of(context).textTheme.bodySmall),
      if (proposal != null)
        for (final change in proposal.values.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(change.key.label),
            subtitle: Text(
              '${change.key.read(_recipe).toStringAsFixed(2)} to ${change.value.toStringAsFixed(2)}',
            ),
          ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (mode.offersLocal)
            OutlinedButton(
              onPressed: _busy ? null : _suggest,
              child: const Text('Preview changes'),
            ),
          if (mode.allowsConnected && model != null)
            OutlinedButton(
              onPressed: _busy ? null : () => _suggest(cloud: true),
              child: const Text('Preview with OpenAI'),
            ),
          TextButton(
            onPressed: _busy ? null : _openAiSettings,
            child: const Text('AI settings'),
          ),
        ],
      ),
    ];
  }

  Widget _proposalActions(PhotoEditPlan proposal) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: _cancelSuggestion,
                child: const Text('Cancel',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Tooltip(
                message: 'Apply changes',
                child: FilledButton(
                  onPressed: _busy || _proposalPreview == null
                      ? null
                      : () => _edit(proposal.apply(_recipe)),
                  child: const Text('Apply',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
          ],
        ),
      );

  List<Widget> _cropTools() {
    final crop = _recipe.crop;
    return [
      Wrap(spacing: 6, children: [
        for (final (label, ratio) in [
          ('Original', null),
          ('1:1', 1.0),
          ('4:5', 0.8),
          ('5:4', 5 / 4),
          ('3:2', 3 / 2),
          ('2:3', 2 / 3),
          ('4:3', 4 / 3),
          ('3:4', 3 / 4),
          ('16:9', 16 / 9),
          ('9:16', 9 / 16),
        ])
          OutlinedButton(
            onPressed: _busy ? null : () => _chooseCrop(ratio),
            child: Text(label),
          ),
      ]),
      Row(children: [
        IconButton(
          icon: const Icon(Icons.rotate_right),
          tooltip: 'Rotate 90Â° clockwise',
          onPressed: _busy
              ? null
              : () => _edit(_recipe.copyWith(
                    quarterTurns: (_recipe.quarterTurns + 1) % 4,
                  )),
        ),
        IconButton(
          icon: const Icon(Icons.flip),
          tooltip: 'Flip horizontally',
          isSelected: _recipe.flipHorizontal,
          onPressed: _busy
              ? null
              : () => _edit(_recipe.copyWith(
                    flipHorizontal: !_recipe.flipHorizontal,
                  )),
        ),
        IconButton(
          icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.flip)),
          tooltip: 'Flip vertically',
          isSelected: _recipe.flipVertical,
          onPressed: _busy
              ? null
              : () => _edit(_recipe.copyWith(
                    flipVertical: !_recipe.flipVertical,
                  )),
        ),
      ]),
      const Divider(height: 32),
      _slider('Straighten', _recipe.fineRotate, -45, 45,
          (value) => _recipe.copyWith(fineRotate: value)),
      _slider('Perspective vertical', _recipe.perspectiveVertical * 100, -100,
          100, (value) => _recipe.copyWith(perspectiveVertical: value / 100)),
      _slider(
          'Perspective horizontal',
          _recipe.perspectiveHorizontal * 100,
          -100,
          100,
          (value) => _recipe.copyWith(perspectiveHorizontal: value / 100)),
      const Divider(height: 32),
      const Text('Lens correction'),
      _slider('Lens distortion', _recipe.lensDistortion * 100, -100, 100,
          (value) => _recipe.copyWith(lensDistortion: value / 100)),
      _slider('Chromatic aberration', _recipe.lensCa * 100, 0, 100,
          (value) => _recipe.copyWith(lensCa: value / 100)),
      const Divider(height: 32),
      const Text('Freeform size'),
      _slider(
          'Crop width',
          crop.width,
          0.1,
          1,
          (value) => _recipe.copyWith(
                  crop: PhotoCrop(
                left: crop.left.clamp(0.0, 1 - value),
                top: crop.top,
                width: value,
                height: crop.height,
              ))),
      _slider(
          'Crop height',
          crop.height,
          0.1,
          1,
          (value) => _recipe.copyWith(
                  crop: PhotoCrop(
                left: crop.left,
                top: crop.top.clamp(0.0, 1 - value),
                width: crop.width,
                height: value,
              ))),
      if (crop.width < 0.9999)
        _slider(
            'Horizontal position',
            crop.left,
            0,
            1 - crop.width,
            (value) => _recipe.copyWith(
                    crop: PhotoCrop(
                  left: value,
                  top: crop.top,
                  width: crop.width,
                  height: crop.height,
                ))),
      if (crop.height < 0.9999)
        _slider(
            'Vertical position',
            crop.top,
            0,
            1 - crop.height,
            (value) => _recipe.copyWith(
                    crop: PhotoCrop(
                  left: crop.left,
                  top: value,
                  width: crop.width,
                  height: crop.height,
                ))),
    ];
  }

  void _chooseCrop(double? ratio) {
    if (ratio == null) {
      _edit(_recipe.copyWith(crop: const PhotoCrop()));
      return;
    }
    // The crop is stored in original orientation and the engine rotates
    // after cropping, so centeredCropForAspectRatio inverts the ratio for
    // odd quarter turns and the preview/export match the tapped chip.
    _edit(_recipe.copyWith(
        crop: centeredCropForAspectRatio(
      sourceWidth: widget.project.width,
      sourceHeight: widget.project.height,
      ratio: ratio,
      quarterTurns: _recipe.quarterTurns,
    )));
  }

  Widget _slider(
    String name,
    double value,
    double min,
    double max,
    PhotoRecipe Function(double) recipe,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: Text(
              name,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: StudioColors.textSecondary,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: StudioSpace.x2, vertical: 3),
            decoration: BoxDecoration(
              color: StudioColors.elevated,
              borderRadius: BorderRadius.circular(StudioRadius.capsule),
            ),
            child: Text(
              value.toStringAsFixed(2),
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: StudioColors.textPrimary,
                fontFeatures: StudioText.tabular,
              ),
            ),
          ),
        ]),
        Semantics(
          label: name,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: StudioColors.control,
              inactiveTrackColor: StudioColors.hairline,
              thumbColor: Colors.white,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            ),
            child: SizedBox(
              height: 40,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _TickMarksPainter(
                          bipolar: min < 0 && max > 0,
                        ),
                      ),
                    ),
                  ),
                  Slider(
                    value: value.clamp(min, max),
                    min: min,
                    max: max,
                    divisions: 120,
                    label: value.toStringAsFixed(2),
                    onChangeStart: _busy ? null : (_) => _sliderStart = _recipe,
                    onChanged: _busy
                        ? null
                        : (value) => _edit(recipe(value), remember: false),
                    onChangeEnd: _busy ? null : (_) => _finishSliderGesture(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Painted brush strokes in display-normalized coordinates: paint
/// strokes as translucent white swept discs, erase strokes in red so
/// the subtraction is visible before the next preview render lands.
class _BrushStrokePainter extends CustomPainter {
  const _BrushStrokePainter(this.strokes, this.radiusPx);

  final List<({List<Offset> points, bool erase})> strokes;
  final double radiusPx;

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      final color = stroke.erase
          ? const Color(0xFFFF453A).withValues(alpha: 0.55)
          : Colors.white.withValues(alpha: 0.45);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = radiusPx * 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color;
      final path = Path();
      for (var i = 0; i < stroke.points.length; i++) {
        final point = Offset(stroke.points[i].dx * size.width,
            stroke.points[i].dy * size.height);
        if (i == 0) {
          path.moveTo(point.dx, point.dy);
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(path, paint);
      if (stroke.points.length == 1) {
        final point = Offset(stroke.points[0].dx * size.width,
            stroke.points[0].dy * size.height);
        canvas.drawCircle(point, radiusPx, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(_BrushStrokePainter oldDelegate) =>
      oldDelegate.strokes != strokes || oldDelegate.radiusPx != radiusPx;
}

/// Lightroom-style histogram: translucent red/green/blue fills on a
/// shared scale with the luma series stroked on top. Heights use a
/// square-root scale so both the clipped-end spikes and midtone
/// structure stay visible in the small display height.
class _PhotoHistogramPainter extends CustomPainter {
  const _PhotoHistogramPainter(this.histogram);

  final PhotoHistogram histogram;

  Path _area(Int32List bins, int peak, Size size) {
    final binWidth = size.width / photoHistogramBins;
    final path = Path()..moveTo(0, size.height);
    for (var i = 0; i < photoHistogramBins; i++) {
      final height = math.sqrt(bins[i] / peak) * size.height;
      path.lineTo((i + 0.5) * binWidth, size.height - height);
    }
    return path
      ..lineTo(size.width, size.height)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final peak = histogram.peak;
    if (peak == 0 || size.width <= 0 || size.height <= 0) return;
    void fill(Int32List bins, Color color) {
      canvas.drawPath(
        _area(bins, peak, size),
        Paint()
          ..style = PaintingStyle.fill
          ..color = color,
      );
    }

    fill(histogram.red, StudioColors.error.withValues(alpha: 0.45));
    fill(histogram.green, StudioColors.success.withValues(alpha: 0.45));
    fill(histogram.blue, StudioColors.blue.withValues(alpha: 0.45));
    canvas.drawPath(
      _area(histogram.luma, peak, size),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = StudioColors.textPrimary.withValues(alpha: 0.85),
    );
  }

  @override
  bool shouldRepaint(_PhotoHistogramPainter oldDelegate) =>
      oldDelegate.histogram != histogram;
}

/// A preset preview card: the look rendered on this photo, its name
/// below, and a blue ring when the look is fully applied. The preview
/// future is owned (and cached) by the editor, so rebuilds never
/// re-render.
class _LookCard extends StatelessWidget {
  const _LookCard({
    required this.name,
    required this.preview,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final Future<Uint8List?> preview;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 84,
        child: Semantics(
          selected: selected,
          button: true,
          label: name,
          child: StudioPressable(
            onTap: onTap,
            enabled: onTap != null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(StudioRadius.control),
                      border: Border.all(
                        color: selected
                            ? StudioColors.control
                            : StudioColors.hairline,
                        width: selected ? 2 : 1,
                      ),
                    ),
                    child: FutureBuilder<Uint8List?>(
                      future: preview,
                      builder: (_, snapshot) {
                        final bytes = snapshot.data;
                        if (bytes == null) {
                          return const ColoredBox(
                            color: StudioColors.elevated,
                            child: Center(
                              child: Icon(Icons.palette_outlined,
                                  size: 20, color: StudioColors.textTertiary),
                            ),
                          );
                        }
                        return Image.memory(bytes,
                            fit: BoxFit.cover, gaplessPlayback: true);
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? StudioColors.textPrimary
                        : StudioColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

/// Faint ruler ticks behind a slider track (the ruler motif from the
/// reference design): a minor tick every 1/20, taller every fifth, and a
/// full-height centre tick on bipolar controls. Purely decorative; the
/// Slider above stays the accessible, testable control.
class _TickMarksPainter extends CustomPainter {
  const _TickMarksPainter({required this.bipolar});

  final bool bipolar;

  @override
  void paint(Canvas canvas, Size size) {
    const count = 20;
    const inset = 24.0;
    final span = size.width - inset * 2;
    if (span <= 0) return;
    final centerY = size.height / 2;
    final minor = Paint()
      ..color = StudioColors.hairline
      ..strokeWidth = 1;
    final major = Paint()
      ..color = StudioColors.textTertiary.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (var i = 0; i <= count; i++) {
      final x = inset + span * i / count;
      final isCenter = bipolar && i == count ~/ 2;
      final height = isCenter ? 7.0 : (i % 5 == 0 ? 5.0 : 3.0);
      canvas.drawLine(
        Offset(x, centerY - height),
        Offset(x, centerY + height),
        isCenter || i % 5 == 0 ? major : minor,
      );
    }
  }

  @override
  bool shouldRepaint(_TickMarksPainter oldDelegate) =>
      oldDelegate.bipolar != bipolar;
}
