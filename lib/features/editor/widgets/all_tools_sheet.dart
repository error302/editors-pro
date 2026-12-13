import 'package:flutter/material.dart';

import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_motion.dart';
import '../providers/editor_provider.dart';

/// One destination in the searchable All Tools drawer.
///
/// A destination is either an existing editor panel ([tab]) or a one-shot
/// action ([action]) that the editor screen already owns. Nothing here
/// invents a tool: every entry maps to code that exists.
class EditorToolEntry {
  const EditorToolEntry({
    required this.id,
    required this.label,
    required this.icon,
    required this.category,
    this.description = '',
    this.tab,
    this.action,
  });

  final String id;
  final String label;
  final IconData icon;
  final String category;
  final String description;
  final LeftPanelTab? tab;
  final String? action;
}

/// The complete tool map (master plan §6.2). Order inside a category is the
/// order an editor reaches for it, most frequent first.
const List<EditorToolEntry> kEditorTools = [
  // Edit
  EditorToolEntry(
    id: 'media',
    label: 'Media',
    icon: Icons.video_library_outlined,
    category: 'Edit',
    description: 'Media bin, replacement, imports',
    tab: LeftPanelTab.media,
  ),
  EditorToolEntry(
    id: 'inspector',
    label: 'Inspector',
    icon: Icons.tune,
    category: 'Edit',
    description: 'Clip properties and transforms',
    action: 'inspector',
  ),
  EditorToolEntry(
    id: 'transitions',
    label: 'Transitions',
    icon: Icons.compare_arrows,
    category: 'Edit',
    description: 'Dissolve, wipe, slide at cuts',
    action: 'transitions',
  ),
  EditorToolEntry(
    id: 'slip',
    label: 'Slip source',
    icon: Icons.swap_horiz,
    category: 'Edit',
    description: 'Move source window without moving the clip',
    action: 'slip',
  ),
  EditorToolEntry(
    id: 'overlay',
    label: 'Overlay layout',
    icon: Icons.open_with,
    category: 'Edit',
    description: 'Position, scale and opacity over time',
    action: 'overlay',
  ),
  EditorToolEntry(
    id: 'multicam',
    label: 'Multicam angles',
    icon: Icons.videocam_outlined,
    category: 'Edit',
    description: 'Switch which video track is visible and audible',
    tab: LeftPanelTab.multicam,
  ),
  // Look
  EditorToolEntry(
    id: 'effects',
    label: 'Effects',
    icon: Icons.auto_fix_high,
    category: 'Look',
    description: 'Looks, visual FX and the effect stack',
    tab: LeftPanelTab.effects,
  ),
  EditorToolEntry(
    id: 'luts',
    label: 'LUTs',
    icon: Icons.palette_outlined,
    category: 'Look',
    description: 'Technical and creative LUT import',
    tab: LeftPanelTab.luts,
  ),
  EditorToolEntry(
    id: 'scopes',
    label: 'Scopes',
    icon: Icons.analytics_outlined,
    category: 'Look',
    description: 'Waveform, parade, vectorscope',
    tab: LeftPanelTab.scopes,
  ),
  // Sound
  EditorToolEntry(
    id: 'add_audio',
    label: 'Add audio',
    icon: Icons.audio_file_outlined,
    category: 'Sound',
    description: 'Import an audio file',
    action: 'addAudio',
  ),
  EditorToolEntry(
    id: 'audio',
    label: 'Audio',
    icon: Icons.music_note_outlined,
    category: 'Sound',
    description: 'Audio library and editing',
    tab: LeftPanelTab.audio,
  ),
  EditorToolEntry(
    id: 'eq',
    label: 'Audio EQ',
    icon: Icons.equalizer,
    category: 'Sound',
    description: 'Per-track equaliser and filter bands',
    tab: LeftPanelTab.eq,
  ),
  EditorToolEntry(
    id: 'mixer',
    label: 'Mixer',
    icon: Icons.graphic_eq,
    category: 'Sound',
    description: 'Track faders, pan, mute and solo',
    tab: LeftPanelTab.mixer,
  ),
  EditorToolEntry(
    id: 'audio_meters',
    label: 'Audio meters',
    icon: Icons.multitrack_audio,
    category: 'Sound',
    description: 'Show or hide the meter bridge',
    action: 'audioMeters',
  ),
  // Time
  EditorToolEntry(
    id: 'speed',
    label: 'Speed',
    icon: Icons.speed,
    category: 'Time',
    description: 'Constant speed and speed ramps',
    tab: LeftPanelTab.speed,
  ),
  EditorToolEntry(
    id: 'keyframes',
    label: 'Keyframes',
    icon: Icons.timeline,
    category: 'Time',
    description: 'Animate properties over time',
    tab: LeftPanelTab.keyframes,
  ),
  EditorToolEntry(
    id: 'markers',
    label: 'Markers',
    icon: Icons.bookmark_border,
    category: 'Time',
    description: 'Flag moments on the ruler',
    tab: LeftPanelTab.markers,
  ),
  // Text / Smart
  EditorToolEntry(
    id: 'text',
    label: 'Text',
    icon: Icons.text_fields,
    category: 'Text & Smart',
    description: 'Titles, captions and styling',
    tab: LeftPanelTab.text,
  ),
  EditorToolEntry(
    id: 'captions',
    label: 'Captions (SRT/VTT)',
    icon: Icons.closed_caption_outlined,
    category: 'Text & Smart',
    description: 'Import SRT/VTT, edit cues, add them to the timeline',
    tab: LeftPanelTab.text,
  ),
  EditorToolEntry(
    id: 'smart_edit',
    label: 'SmartEdit',
    icon: Icons.auto_awesome_outlined,
    category: 'Text & Smart',
    description: 'Reviewable edit proposals',
    action: 'smartEdit',
  ),
  EditorToolEntry(
    id: 'save_project',
    label: 'Save project',
    icon: Icons.save_outlined,
    category: 'Project',
    action: 'saveProject',
  ),
];

/// Searchable All Tools drawer.
///
/// Returns the chosen entry through [Navigator.pop], or null when dismissed.
Future<EditorToolEntry?> showAllToolsSheet(
  BuildContext context, {
  Set<String> pinned = const {},
  Set<String> recent = const {},
}) {
  return showModalBottomSheet<EditorToolEntry>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (_) => AllToolsSheetView(pinned: pinned, recent: recent),
  );
}

/// The drawer body. Public so layout tests and screenshot harnesses can render
/// exactly the sheet users see without a Navigator overlay.
class AllToolsSheetView extends StatefulWidget {
  const AllToolsSheetView({
    this.pinned = const {},
    this.recent = const {},
    super.key,
  });

  final Set<String> pinned;
  final Set<String> recent;

  @override
  State<AllToolsSheetView> createState() => _AllToolsSheetState();
}

class _AllToolsSheetState extends State<AllToolsSheetView> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<EditorToolEntry> get _visible {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return kEditorTools;
    return kEditorTools
        .where((tool) =>
            tool.label.toLowerCase().contains(q) ||
            tool.category.toLowerCase().contains(q) ||
            tool.description.toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final categories = <String>[];
    for (final tool in visible) {
      if (!categories.contains(tool.category)) categories.add(tool.category);
    }
    final pinnedTools = kEditorTools
        .where((t) => widget.pinned.contains(t.id))
        .toList();
    final recentTools = [
      for (final id in widget.recent)
        ...kEditorTools.where((t) => t.id == id)
    ];

    return FractionallySizedBox(
      heightFactor: 0.86,
      alignment: Alignment.bottomCenter,
      child: StudioSheetFrame(
        title: 'All tools',
        onClose: () => Navigator.pop(context),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  StudioSpace.x4, 0, StudioSpace.x4, StudioSpace.x3),
              child: TextField(
                key: const ValueKey('all-tools-search'),
                controller: _search,
                autofocus: false,
                style: const TextStyle(
                    fontSize: 14, color: StudioColors.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Search tools',
                  hintStyle:
                      const TextStyle(color: StudioColors.textTertiary),
                  prefixIcon: const Icon(Icons.search,
                      size: 20, color: StudioColors.textSecondary),
                  filled: true,
                  fillColor: StudioColors.elevated,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(StudioRadius.control),
                    borderSide:
                        const BorderSide(color: StudioColors.hairline),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(StudioRadius.control),
                    borderSide:
                        const BorderSide(color: StudioColors.hairline),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(StudioRadius.control),
                    borderSide:
                        const BorderSide(color: StudioColors.control, width: 1.5),
                  ),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _search.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            Expanded(
              child: visible.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(StudioSpace.x6),
                      child: Text('No tool matches that search.',
                          style: TextStyle(color: StudioColors.textSecondary)),
                    )
                  : ListView(
                      key: const ValueKey('all-tools-list'),
                      padding: const EdgeInsets.fromLTRB(
                          StudioSpace.x3, 0, StudioSpace.x3, StudioSpace.x6),
                      children: [
                        if (_query.isEmpty && pinnedTools.isNotEmpty)
                          _section('Pinned', pinnedTools),
                        if (_query.isEmpty && recentTools.isNotEmpty)
                          _section('Recently used', recentTools),
                        for (final category in categories)
                          _section(
                            category,
                            visible
                                .where((t) => t.category == category)
                                .toList(),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title, List<EditorToolEntry> tools) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(StudioSpace.x1, StudioSpace.x4,
                StudioSpace.x1, StudioSpace.x2),
            child: Text(title.toUpperCase(), style: StudioText.sectionLabel),
          ),
          for (var i = 0; i < tools.length; i++) _toolTile(tools[i], i),
        ],
      );

  /// Catalog tile with the Effects-tile language: elevated rounded face,
  /// hairline border, icon chip, press scale 0.97, and a 30 ms-staggered
  /// ease-out entrance capped inside the 160–250 ms entrance budget.
  Widget _toolTile(EditorToolEntry tool, int staggerIndex) => Padding(
        padding: const EdgeInsets.only(bottom: StudioSpace.x2),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: Duration(
              milliseconds: 160 + (staggerIndex > 3 ? 3 : staggerIndex) * 30),
          curve: Curves.easeOut,
          builder: (context, t, child) => Opacity(
            opacity: 0.2 + 0.8 * t,
            child: Transform.translate(
              offset: Offset(0, 6 * (1 - t)),
              child: child,
            ),
          ),
          child: StudioPressable(
            scale: 0.97,
            semanticLabel: tool.label,
            onTap: () => Navigator.pop(context, tool),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: StudioColors.elevated,
                borderRadius: BorderRadius.circular(StudioRadius.control),
                border: Border.all(color: StudioColors.hairline, width: 1),
              ),
              child: SizedBox(
                height: 48,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: StudioSpace.x3),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: StudioColors.surface,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(tool.icon,
                            size: 18, color: StudioColors.control),
                      ),
                      const SizedBox(width: StudioSpace.x3),
                      Expanded(
                        child: Text(
                          tool.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: StudioColors.textPrimary,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right,
                          size: 18, color: StudioColors.textTertiary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
