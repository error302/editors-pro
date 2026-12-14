import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/gallery_picker.dart';
import '../../../core/constants/app_icons.dart';
import '../../../core/constants/frame_rates.dart';
import '../../../core/extensions/context_extensions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_action_sheet.dart';
import '../../../core/widgets/app_brand.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../data/models/project_model.dart';
import '../../../core/services/engine_service.dart';
import '../../../core/services/export_job_journal.dart';
import '../../../core/services/project_preview_service.dart';
import '../../ai/presentation/ai_connections_screen.dart';
import '../../export/providers/export_provider.dart';
import '../../templates/presentation/template_browser.dart';
import '../providers/project_provider.dart';
import '../../settings/providers/settings_provider.dart';
import 'project_preview_dialog.dart';
import 'snapshot_browser_dialog.dart';

/// Home screen showing project list, templates, and create button.
class ProjectHomeScreen extends ConsumerStatefulWidget {
  const ProjectHomeScreen({super.key});

  @override
  ConsumerState<ProjectHomeScreen> createState() => _ProjectHomeScreenState();
}

enum _ProjectSort { recent, name, duration }

class _ProjectHomeScreenState extends ConsumerState<ProjectHomeScreen> {
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  bool _searchVisible = false;
  String _query = '';
  bool _projectDialogOpen = false;
  bool _startingVideo = false;
  bool _importing = false;

  /// Studio, Projects, Templates and AI are destinations in this shell.
  int _section = 0;

  /// Guards so repeated taps cannot stack duplicate routes or sheets.
  bool _settingsOpen = false;
  bool _exportsSheetOpen = false;
  bool _photoLabOpen = false;
  bool _openingProject = false;
  bool _projectActionsOpen = false;

  static const _sortPrefKey = 'home_project_sort';
  static const _gridPrefKey = 'home_project_grid_view';

  /// Overrides the screen-width default after the user toggles the view.
  bool? _gridViewOverride;

  /// Sort order for the project library.
  _ProjectSort _sort = _ProjectSort.recent;

  /// Restore the persisted sort/grid preference (session defaults
  /// apply when nothing was saved or preferences are unavailable).
  Future<void> _restoreHomeViewPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final sortName = prefs.getString(_sortPrefKey);
      final grid = prefs.getBool(_gridPrefKey);
      if (sortName == null && grid == null) return;
      setState(() {
        _sort = _ProjectSort.values
                .where((sort) => sort.name == sortName)
                .firstOrNull ??
            _sort;
        if (grid != null) _gridViewOverride = grid;
      });
    } catch (_) {
      // Preferences unavailable (e.g. headless tests): keep defaults.
    }
  }

  Future<void> _persistHomeViewPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sortPrefKey, _sort.name);
      final grid = _gridViewOverride;
      if (grid == null) {
        await prefs.remove(_gridPrefKey);
      } else {
        await prefs.setBool(_gridPrefKey, grid);
      }
    } catch (_) {
      // A failed write only loses persistence across launches.
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_restoreHomeViewPrefs());
    // Load persisted projects on startup
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(projectProvider.notifier).loadProjects().then((_) {
        if (!mounted || !EngineService.instance.isInitialized) return;
        // Prefetch playable previews for the most recent projects so
        // tapping one plays instantly instead of rendering on demand.
        final service = ref.read(projectPreviewServiceProvider);
        final recents = ref
            .read(projectProvider)
            .recentProjects
            .where((p) => p.durationMs > 0)
            .take(3);
        for (final project in recents) {
          unawaited(service
              .ensure(project, playable: true)
              .then((_) {}, onError: (Object _) {}));
        }
      }));
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_section >= 2) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _selectHomeSection(0);
        },
        child: Scaffold(
          body: _section == 2
              ? TemplateBrowserScreen(
                  onBack: () => _selectHomeSection(0),
                )
              : const AiConnectionsScreen(),
          bottomNavigationBar: _buildBottomNav(context),
        ),
      );
    }
    final projectState = ref.watch(projectProvider);
    final interrupted = ref.watch(interruptedExportProvider).valueOrNull;
    final interruptedProject = projectState.recentProjects
        .where((project) => project.id == interrupted?.projectId)
        .firstOrNull;

    return Scaffold(
      backgroundColor: AppTheme.background,
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1440),
            child: CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverToBoxAdapter(child: _buildHeader(context)),
                if (_searchVisible || _section == 1)
                  SliverToBoxAdapter(child: _buildSearchField()),
                if (_section == 0) ...[
                  SliverToBoxAdapter(child: _buildNewVideoTile(context)),
                  SliverToBoxAdapter(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 16),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 0,
                          alignment: WrapAlignment.start,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton(
                              onPressed: () =>
                                  _showCreateProjectDialog(context),
                              child: const Text('Blank project'),
                            ),
                            TextButton.icon(
                              onPressed: _importing
                                  ? null
                                  : () => unawaited(_importProjectArchive()),
                              icon: _importing
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.archive_outlined,
                                      size: 18,
                                    ),
                              label: Text(
                                _importing
                                    ? 'Importing…'
                                    : 'Import project archive',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (interrupted != null && interruptedProject != null)
                    SliverToBoxAdapter(
                      child: _buildInterruptedCard(
                          interrupted, interruptedProject),
                    ),
                ],
                ..._buildRecentProjects(context, projectState),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: _buildBottomNav(context),
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SizedBox(
        height: 42,
        child: TextField(
          controller: _searchController,
          autofocus: _section == 0,
          onChanged: (value) => setState(() => _query = value.trim()),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Search projects',
            prefixIcon: const Icon(Icons.search, size: 18),
            filled: true,
            fillColor: StudioColors.elevated,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none,
            ),
            suffixIcon: IconButton(
              tooltip: 'Clear search',
              icon: const Icon(Icons.close, size: 16),
              onPressed: () {
                _searchController.clear();
                setState(() {
                  _query = '';
                  _searchVisible = false;
                });
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInterruptedCard(
    InterruptedExport interrupted,
    ProjectModel project,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: StudioColors.elevated,
        borderRadius: BorderRadius.circular(StudioRadius.control),
      ),
      child: Row(
        children: [
          const Icon(Icons.refresh_rounded, size: 18, color: StudioColors.control),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Interrupted export · ${project.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: () => _openProject(project, reviewExport: true),
            child: const Text('Review'),
          ),
          IconButton(
            tooltip: 'Dismiss interrupted export',
            icon: const Icon(Icons.close, size: 16),
            onPressed: () => _dismissInterruptedExport(interrupted.outputName),
          ),
        ],
      ),
    );
  }

  Widget _buildNewVideoTile(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: _creationAction(
                label: 'New video',
                icon: Icons.add_rounded,
                onTap: _startVideo,
                primary: true,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: _creationAction(
                label: 'Edit photo',
                icon: Icons.photo_outlined,
                onTap: _openPhotoLab,
              ),
            ),
          ],
        ),
      );

  Widget _creationAction({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    bool primary = false,
  }) =>
      Material(
        color: primary ? StudioColors.controlSoft : StudioColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: primary ? StudioColors.controlBorder : StudioColors.hairline,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: primary ? StudioColors.control : StudioColors.elevated,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: SizedBox.square(
                    dimension: 34,
                    child: Icon(icon,
                        size: 21,
                        color:
                            primary ? StudioColors.canvas : StudioColors.control),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      );

  // ─── Header ───────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Row(
        children: [
          const AppBrandMark(size: 32),
          const SizedBox(width: 10),
          // Let the brand name yield space to the action buttons on narrow
          // phones instead of forcing the header row wider than the screen.
          const Expanded(
            child: AppBrandWordmark(fontSize: 20),
          ),
          if (_section == 0)
            _buildHeaderIconButton(
              icon: AppIcons.search,
              tooltip: 'Search projects',
              onTap: () {
                FocusScope.of(context).unfocus();
                setState(() {
                  _searchVisible = !_searchVisible;
                  if (!_searchVisible) {
                    _searchController.clear();
                    _query = '';
                  }
                });
              },
            ),
        ],
      ),
    ).animate().fadeIn(duration: 400.ms).slideY(begin: -0.05, end: 0);
  }

  Widget _buildHeaderIconButton({
    required String icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      icon: AppIcon(icon, size: 20, color: AppTheme.textSecondary),
    );
  }

  // ─── Clean Underline Tab Bar ─────────────────────────────────
  // ─── Recent Projects ──────────────────────────────────────────
  List<Widget> _buildRecentProjects(BuildContext context, ProjectState state) {
    if (state.isLoading) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }

    if (state.error != null) {
      return [
        SliverToBoxAdapter(
            child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.folder_off_outlined,
                  size: 40,
                  color: AppTheme.textSecondary,
                ),
                const SizedBox(height: 16),
                const Text('Projects could not be loaded'),
                const SizedBox(height: 8),
                const Text(
                  'Your saved edits have not been removed.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () =>
                      ref.read(projectProvider.notifier).loadProjects(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ],
            ),
          ),
        ))
      ];
    }

    if (state.recentProjects.isEmpty) {
      return [
        SliverToBoxAdapter(child: _buildProjectsHeading(context, 0)),
        SliverToBoxAdapter(child: _buildEmptyState(context)),
      ];
    }

    final projects = state.recentProjects
        .where(
          (project) =>
              project.name.toLowerCase().contains(_query.toLowerCase()),
        )
        .toList();
    switch (_sort) {
      case _ProjectSort.recent:
        projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      case _ProjectSort.name:
        projects.sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case _ProjectSort.duration:
        projects.sort((a, b) => b.durationMs.compareTo(a.durationMs));
    }

    return [
      SliverToBoxAdapter(
          child: _buildProjectsHeading(context, projects.length)),
      if (projects.isEmpty)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('No projects match your search')),
          ),
        )
      else if (_usesProjectGrid(context))
        _buildProjectGrid(projects)
      else
        _buildProjectList(projects),
    ];
  }

  bool _usesProjectGrid(BuildContext context) =>
      _gridViewOverride ?? (MediaQuery.sizeOf(context).width >= 600);

  Widget _buildProjectsHeading(BuildContext context, int count) {
    final gridView = _usesProjectGrid(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          const Text(
            'Your Projects',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.35,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$count',
            style: const TextStyle(
              fontSize: 12,
              color: StudioColors.textSecondary,
            ),
          ),
          const Spacer(),
          PopupMenuButton<_ProjectSort>(
            tooltip: 'Sort projects',
            initialValue: _sort,
            onSelected: (value) {
              setState(() => _sort = value);
              unawaited(_persistHomeViewPrefs());
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                  value: _ProjectSort.recent, child: Text('Recently edited')),
              PopupMenuItem(value: _ProjectSort.name, child: Text('Name')),
              PopupMenuItem(
                  value: _ProjectSort.duration, child: Text('Duration')),
            ],
            icon: const Icon(Icons.swap_vert_rounded, size: 20),
          ),
          IconButton(
            tooltip: gridView ? 'Show as list' : 'Show as grid',
            onPressed: () {
              setState(() => _gridViewOverride = !gridView);
              unawaited(_persistHomeViewPrefs());
            },
            icon: Icon(
              gridView ? Icons.view_list_rounded : Icons.grid_view_rounded,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProjectGrid(List<ProjectModel> projects) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        // Two columns on ordinary phones keeps more projects above the fold;
        // very narrow screens (320) stay single-column so names never clip.
        final crossAxisCount = constraints.crossAxisExtent >= 1200
            ? 4
            : constraints.crossAxisExtent >= 600
                ? 3
                : constraints.crossAxisExtent >= 360
                    ? 2
                    : 1;
        return SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                mainAxisExtent: ((constraints.crossAxisExtent -
                                32 -
                                (crossAxisCount - 1) * 12) /
                            crossAxisCount) *
                        0.75 +
                    62,
              ),
              itemCount: projects.length,
              itemBuilder: (context, index) {
                final project = projects[index];
                return _ProjectCard(
                  project: project,
                  onTap: () => _openProject(project),
                  onPreview: () => showProjectPreview(context, project),
                  onMore: () => _showProjectActions(context, project),
                )
                    .animate(delay: (index * 60).ms)
                    .fadeIn(duration: 300.ms)
                    .slideY(begin: 0.1, end: 0, duration: 300.ms);
              },
            ));
      },
    );
  }

  Widget _buildProjectList(List<ProjectModel> projects) {
    return SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        sliver: SliverList.separated(
          itemCount: projects.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final project = projects[index];
            return _ProjectListTile(
              project: project,
              onTap: () => _openProject(project),
              onPreview: () => showProjectPreview(context, project),
              onMore: () => _showProjectActions(context, project),
            );
          },
        ));
  }

  /// iOS-inspired floating capsule: translucent, blurred only behind the
  /// capsule itself, active destination in Editors Blue.
  Widget _buildBottomNav(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              height: 64,
              decoration: BoxDecoration(
                color: StudioColors.surface.withValues(alpha: 0.82),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: StudioColors.hairline),
              ),
              child: Row(
                children: [
                  _navItem(Icons.movie_creation_rounded, 'Studio', _section == 0,
                      () => _selectHomeSection(0)),
                  _navItem(Icons.folder_copy_rounded, 'Projects', _section == 1,
                      () => _selectHomeSection(1)),
                  _navItem(Icons.grid_view_rounded, 'Templates', _section == 2,
                      () => _selectHomeSection(2)),
                  _navItem(Icons.auto_awesome_rounded, 'AI', _section == 3,
                      () => _selectHomeSection(3)),
                  _navItem(Icons.ios_share_rounded, 'Exports', false,
                      () => _showExports(context)),
                  _navItem(Icons.settings_rounded, 'Settings', false,
                      _openSettings),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _selectHomeSection(int section) {
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      _searchVisible = false;
      _searchController.clear();
      _query = '';
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  Widget _navItem(
    IconData icon,
    String label,
    bool active,
    VoidCallback onTap,
  ) {
    final color = active ? StudioColors.textPrimary : StudioColors.textSecondary;
    return Expanded(
      child: InkResponse(
        onTap: onTap,
        radius: 28,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 44, height: 30,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: active ? StudioColors.elevatedHigh : Colors.transparent,
              ),
              child: Icon(icon, size: 22, color: color),
            ),
            const SizedBox(height: 3),
            FittedBox(fit: BoxFit.scaleDown, child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 11.5,
                letterSpacing: -0.1,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                color: active ? StudioColors.textPrimary : color,
              ),
            )),
          ],
        ),
      ),
    );
  }

  /// Opens PhotoLab once; repeated Edit-photo taps must not stack
  /// duplicate PhotoLab routes.
  Future<void> _openPhotoLab() async {
    if (_photoLabOpen) return;
    _photoLabOpen = true;
    try {
      await context.push('/photo-lab');
    } finally {
      _photoLabOpen = false;
    }
  }

  /// Opens Settings once. Repeated taps while the route is on top are ignored,
  /// so the back stack cannot fill with duplicate Settings screens.
  Future<void> _openSettings() async {
    if (_settingsOpen) return;
    _settingsOpen = true;
    try {
      await context.push('/settings');
    } finally {
      _settingsOpen = false;
    }
  }

  /// Real export entry point: offers the interrupted export when present and
  /// otherwise asks which project to export. No fabricated history.
  void _showExports(BuildContext context) {
    if (_exportsSheetOpen) return;
    final interrupted = ref.read(interruptedExportProvider).valueOrNull;
    final projects = ref.read(projectProvider).recentProjects;
    // A journal entry whose project was deleted cannot be reviewed;
    // offering it would be a dead choice that silently does nothing.
    final interruptedProject = interrupted == null
        ? null
        : projects.where((p) => p.id == interrupted.projectId).firstOrNull;
    final choices = <StudioAction>[
      if (interrupted != null && interruptedProject != null)
        const StudioAction(
          value: 'interrupted',
          label: 'Review interrupted export',
          icon: Icons.refresh_rounded,
          primary: true,
        ),
      for (final project in projects.take(6))
        StudioAction(
          value: 'export:${project.id}',
          label: 'Export ${project.name}',
          icon: Icons.ios_share_rounded,
        ),
    ];
    if (choices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Create a project before exporting.')),
      );
      return;
    }
    _exportsSheetOpen = true;
    unawaited(() async {
      try {
        final choice = await showStudioActions(
          context,
          title: 'Exports',
          subtitle: 'Start or resume an export',
          actions: choices,
        );
        if (!context.mounted || choice == null) return;
        if (choice == 'interrupted' && interrupted != null) {
          final project =
              projects.where((p) => p.id == interrupted.projectId).firstOrNull;
          if (project != null) {
            await _openProject(project, reviewExport: true);
          }
        } else if (choice.startsWith('export:')) {
          final id = choice.substring('export:'.length);
          final project = projects.where((p) => p.id == id).firstOrNull;
          if (project != null) await _openProject(project, reviewExport: true);
        }
      } finally {
        _exportsSheetOpen = false;
      }
    }());
  }

  Future<void> _dismissInterruptedExport(String outputName) async {
    try {
      await ref.read(exportJobJournalProvider)?.clear(outputName);
      if (mounted) ref.invalidate(interruptedExportProvider);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Could not dismiss the interrupted export.')),
      );
    }
  }

  Future<void> _openProject(ProjectModel project,
      {bool reviewExport = false}) async {
    // Rapid double-taps must not queue a second open/navigation.
    if (_openingProject) return;
    _openingProject = true;
    try {
      final opened =
          await ref.read(projectProvider.notifier).openProject(project);
      if (!mounted) return;
      if (opened) {
        context.go(reviewExport
            ? '/export/${project.id}'
            : '/editor/${project.id}');
        return;
      }

      final message =
          ref.read(projectProvider).error ?? 'Could not open project.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      _openingProject = false;
    }
  }

  Widget _buildEmptyState(BuildContext context) {
    // Scrolls so large text sizes and short windows never clip the CTA.
    return SingleChildScrollView(
      child: Center(
        child: Padding(
          // Bottom room keeps the CTA clear of the floating navigation
          // capsule on short screens.
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 88),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Rounded icon container — clean and minimal
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceVariant,
                  borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
                ),
                alignment: Alignment.center,
                child: const AppIcon(
                  AppIcons.film,
                  size: 30,
                  color: AppTheme.textSecondary,
                ),
              ).animate().scaleXY(
                    duration: 600.ms,
                    curve: Curves.elasticOut,
                    begin: 0.5,
                    end: 1.0,
                  ),
              const SizedBox(height: 16),
              Text(
                'A new story starts here',
                textAlign: TextAlign.center,
                style: context.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Create a project, then bring in your videos, photos and audio. Your edits stay on this device.',
                textAlign: TextAlign.center,
                style: context.textTheme.bodySmall?.copyWith(
                  color: AppTheme.textSecondary,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
                  ),
                ),
                onPressed: () => _showCreateProjectDialog(context),
                child: const Text(
                  'New Project',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ─── Templates Tab ────────────────────────────────────────────
  // ─── Dialogs & Project Ops ────────────────────────────────────
  /// Choose where a new video comes from, then open the editor with it.
  ///
  /// A camera capture and a gallery selection both end up in the same
  /// project-creation path, so the editor imports either source identically.
  Future<void> _startVideo() async {
    if (_startingVideo || _projectDialogOpen) return;
    _startingVideo = true;
    var recording = false;
    try {
      final sources = await _pickVideoSources(
        onRecording: () => recording = true,
      );
      if (!mounted || sources.isEmpty) return;
      await ref.read(settingsProvider.notifier).ensureLoaded();
      if (!mounted) return;
      final defaults = ref.read(settingsProvider);
      final resolution = _projectResolutions.firstWhere(
        (option) => option.label == defaults.defaultResolution,
        orElse: () => const _ResolutionOption('1080p', 1920, 1080),
      );
      final project = await _createProject(
        '',
        width: resolution.width,
        height: resolution.height,
        navigate: false,
      );
      if (!mounted) return;
      if (project != null) {
        context.go('/editor/${project.id}', extra: sources);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ref.read(projectProvider).error ??
                  'Could not create the project.',
            ),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      final detail = error is PlatformException && error.message != null
          ? error.message!
          : '$error';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            recording
                ? 'Could not record video: $detail'
                : 'Could not open the selected media.',
          ),
        ),
      );
    } finally {
      _startingVideo = false;
    }
  }

  /// Ask where a new video comes from and return the selected media.
  ///
  /// "Record video" is offered only where the system camera exists
  /// ([mediaCaptureSupported]); the gallery choice keeps the existing
  /// [pickGallery] flow untouched. A dismissed sheet, a cancelled camera or
  /// a cancelled gallery all return an empty list.
  Future<List<XFile>> _pickVideoSources({VoidCallback? onRecording}) async {
    final canRecord = mediaCaptureSupported;
    final choice = await showStudioActions(
      context,
      title: 'New video',
      subtitle:
          canRecord ? 'Record or choose existing media' : 'Choose existing media',
      actions: [
        if (canRecord)
          const StudioAction(
            value: 'record',
            label: 'Record video',
            icon: Icons.videocam_outlined,
            primary: true,
          ),
        const StudioAction(
          value: 'gallery',
          label: 'Choose from gallery',
          icon: Icons.photo_library_outlined,
        ),
      ],
    );
    if (!mounted) return const [];
    if (choice == 'record') {
      onRecording?.call();
      final captured = await captureMedia(video: true);
      return [if (captured != null) captured];
    }
    if (choice == 'gallery') return pickGallery();
    return const [];
  }

  Future<void> _showCreateProjectDialog(BuildContext _) async {
    if (_projectDialogOpen || _startingVideo) return;
    _projectDialogOpen = true;
    try {
      await _openCreateProjectDialog();
    } finally {
      _projectDialogOpen = false;
    }
  }

  Future<void> _openCreateProjectDialog() async {
    try {
      await ref.read(settingsProvider.notifier).ensureLoaded();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load project defaults: $error')),
        );
      }
      return;
    }
    if (!mounted) return;
    final defaults = ref.read(settingsProvider);
    // A rounded bottom sheet reads as a native creation flow on phones and
    // keeps the project form above the keyboard.
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (dialogContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(dialogContext).bottom,
        ),
        child: _CreateProjectDialog(
          initialResolution: defaults.defaultResolution,
          initialFrameRate: defaults.defaultFps,
          onCreate: (name, width, height, fps) async {
            final project = await _createProject(
              name,
              width: width,
              height: height,
              fps: fps,
              navigate: false,
            );
            if (project == null) {
              return ref.read(projectProvider).error ??
                  'Could not create the project. Please try again.';
            }
            if (!mounted || !dialogContext.mounted) return null;
            Navigator.pop(dialogContext);
            context.go('/editor/${project.id}');
            return null;
          },
        ),
      ),
    );
  }

  Future<ProjectModel?> _createProject(
    String name, {
    int width = 1920,
    int height = 1080,
    double? fps,
    bool navigate = true,
  }) async {
    try {
      await ref.read(settingsProvider.notifier).ensureLoaded();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load project defaults: $error')),
        );
      }
      return null;
    }
    if (!mounted) return null;
    final effectiveFps = fps ?? ref.read(settingsProvider).defaultFps;
    final effectiveName =
        name.trim().isEmpty ? 'Untitled Project' : name.trim();
    final project = await ref.read(projectProvider.notifier).createProject(
        effectiveName,
        width: width,
        height: height,
        fps: effectiveFps);
    if (!mounted) return null;
    if (project == null) {
      if (navigate) {
        final message = ref.read(projectProvider).error ??
            'Could not create the project. Please try again.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
      return null;
    }
    if (navigate) {
      context.go('/editor/${project.id}');
    }
    return project;
  }

  void _showDeleteConfirmation(BuildContext context, ProjectModel project) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${project.name}"?'),
        content: const Text(
          'This will permanently delete the project and all its media. '
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(
                ref.read(projectProvider.notifier).deleteProject(project.id),
              );
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  /// Project actions (Open, Preview, Duplicate, Share, Delete) through the
  /// shared studio action sheet used by every overflow menu.
  void _showProjectActions(BuildContext context, ProjectModel project) {
    if (_projectActionsOpen) return;
    _projectActionsOpen = true;
    unawaited(_showProjectActionsAsync(context, project).whenComplete(
        () => _projectActionsOpen = false));
  }

  Future<void> _showProjectActionsAsync(
    BuildContext context,
    ProjectModel project,
  ) async {
    final choice = await showStudioActions(
      context,
      title: project.name,
      subtitle: '${project.width} × ${project.height}  ·  '
          '${project.fps.toStringAsFixed(project.fps % 1 == 0 ? 0 : 2)} fps',
      actions: const [
        StudioAction(
          value: 'open',
          label: 'Open project',
          icon: Icons.edit_outlined,
          primary: true,
        ),
        StudioAction(
          value: 'preview',
          label: 'Play preview',
          icon: Icons.play_circle_outline_rounded,
        ),
        StudioAction(
          value: 'duplicate',
          label: 'Duplicate',
          icon: Icons.content_copy_rounded,
        ),
        StudioAction(
          value: 'share',
          label: 'Share project backup',
          icon: Icons.ios_share_rounded,
        ),
        StudioAction(
          value: 'otio',
          label: 'Export OTIO interchange',
          icon: Icons.swap_horiz_rounded,
        ),
        StudioAction(
          value: 'archive',
          label: 'Archive project + media',
          icon: Icons.archive_outlined,
        ),
        StudioAction(
          value: 'history',
          label: 'Version history',
          icon: Icons.history_rounded,
        ),
        StudioAction(
          value: 'delete',
          label: 'Delete project',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (!mounted || !context.mounted) return;
    if (choice == 'open') {
      unawaited(_openProject(project));
    } else if (choice == 'preview') {
      unawaited(showProjectPreview(context, project));
    } else if (choice == 'duplicate') {
      try {
        await ref.read(projectProvider.notifier).duplicateProject(project.id);
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('"${project.name}" duplicated.')),
        );
      } catch (error) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Duplicate failed: $error')),
        );
      }
    } else if (choice == 'history') {
      // Snapshots belong to the currently open project; open this one
      // in the engine (without navigating away) then show history.
      try {
        final opened =
            await ref.read(projectProvider.notifier).openProject(project);
        if (!context.mounted) return;
        if (!opened) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(ref.read(projectProvider).error ??
                  'Could not open project for version history.'),
            ),
          );
          return;
        }
        await showDialog<bool>(
          context: context,
          builder: (_) => const SnapshotBrowserDialog(),
        );
      } catch (error) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open version history: $error')),
        );
      }
    } else if (choice == 'share') {
      unawaited(_shareProjectBackup(context, project));
    } else if (choice == 'otio') {
      unawaited(_shareProjectOtio(context, project));
    } else if (choice == 'archive') {
      unawaited(_shareProjectArchive(context, project));
    } else if (choice == 'delete') {
      _showDeleteConfirmation(context, project);
    }
  }

  Future<void> _shareProjectBackup(
    BuildContext context,
    ProjectModel project,
  ) async {
    try {
      final path = await ref
          .read(projectProvider.notifier)
          .prepareProjectExport(project);
      if (path == null || path.isEmpty) {
        throw StateError('Could not save the project backup.');
      }

      await Share.shareXFiles(
        [XFile(path, name: '${project.name}.epp')],
        text: 'EDITORS-PRO timeline backup. Source media is not included.',
        subject: '${project.name} project backup',
      );
    } catch (error) {
      if (!mounted || !context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not share project backup: $error')),
      );
    }
  }

  Future<void> _shareProjectOtio(
    BuildContext context,
    ProjectModel project,
  ) async {
    try {
      final path = await ref
          .read(projectProvider.notifier)
          .prepareProjectOtioExport(project);
      if (path == null || path.isEmpty) {
        throw StateError('Could not write the OTIO interchange file.');
      }

      await Share.shareXFiles(
        [XFile(path, name: '${project.name}.otio')],
        text: 'EDITORS-PRO timeline as OpenTimelineIO for '
            'Premiere/Resolve. Media is referenced by its original '
            'paths — relink it in the target tool.',
        subject: '${project.name} OTIO interchange',
      );
    } catch (error) {
      if (!mounted || !context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not export OTIO interchange: $error')),
      );
    }
  }

  Future<void> _shareProjectArchive(
    BuildContext context,
    ProjectModel project,
  ) async {
    try {
      final prepared = await ref
          .read(projectProvider.notifier)
          .prepareProjectArchiveExport(project);
      if (prepared == null || prepared.path.isEmpty) {
        throw StateError('Could not write the project archive.');
      }

      final missingNote = prepared.missingAssets > 0
          ? ' Note: ${prepared.missingAssets} referenced media '
              'file(s) were missing and are not in this archive.'
          : '';
      await Share.shareXFiles(
        [XFile(prepared.path, name: '${project.name}.ep-archive.zip')],
        text: 'EDITORS-PRO project archive with media.$missingNote '
            'Import this zip in EDITORS-PRO to restore the project.',
        subject: '${project.name} project archive',
      );
    } catch (error) {
      if (!mounted || !context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not share project archive: $error')),
      );
    }
  }

  /// Pick a portable project archive zip and register it in the library.
  Future<void> _importProjectArchive() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip'],
      );
      final path = selection == null || selection.files.isEmpty
          ? null
          : selection.files.first.path;
      if (path == null || path.isEmpty) return;
      if (!mounted) return;
      final imported =
          await ref.read(projectProvider.notifier).importProjectArchive(path);
      if (!mounted) return;
      final message = imported == null
          ? (ref.read(projectProvider).error ??
              'Could not import the project archive.')
          : '"${imported.project.name}" imported.'
              '${imported.missingAssets > 0 ? ' ${imported.missingAssets} media file(s) were missing — relink them when you open the project.' : ''}';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not import the project archive: $error')),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }
}

// ─── Project Card ────────────────────────────────────────────────
class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.project,
    required this.onTap,
    required this.onPreview,
    required this.onMore,
  });
  final ProjectModel project;
  final VoidCallback onTap;
  final VoidCallback onPreview;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: StudioColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(StudioRadius.card),
        side: const BorderSide(color: StudioColors.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(
                    color: StudioColors.canvas,
                    child: ProjectCover(
                      project: project,
                      fit: project.height > project.width
                          ? BoxFit.contain
                          : BoxFit.cover,
                    ),
                  ),
                  if (project.durationMs > 0) ...[
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: IconButton(
                        tooltip: 'Play preview',
                        onPressed: onPreview,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black54,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.play_arrow_rounded, size: 22),
                      ),
                    ),
                    Positioned(
                      right: 8,
                      bottom: 10,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 4),
                          child: Text(_formatDuration(project.durationMs),
                              style: StudioText.timecode),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(
              height: 62,
              child: Padding(
                padding: const EdgeInsets.only(left: 12, right: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(project.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: StudioColors.textPrimary)),
                          const SizedBox(height: 3),
                          Text(
                            'Edited ${_formatDate(project.updatedAt)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11,
                                color: StudioColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Project actions',
                      onPressed: onMore,
                      icon: const Icon(Icons.more_horiz,
                          size: 21, color: StudioColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Compact list row ───────────────────────────────────────────
class _ProjectListTile extends StatelessWidget {
  const _ProjectListTile({
    required this.project,
    required this.onTap,
    required this.onPreview,
    required this.onMore,
  });
  final ProjectModel project;
  final VoidCallback onTap;
  final VoidCallback onPreview;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: StudioColors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox.square(
                  dimension: 70,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: StudioColors.canvas,
                        child: ProjectCover(
                          project: project,
                          fit: project.height > project.width
                              ? BoxFit.contain
                              : BoxFit.cover,
                        ),
                      ),
                      if (project.durationMs > 0)
                        Positioned(
                          left: 1,
                          bottom: 1,
                          child: IconButton(
                            tooltip: 'Play preview',
                            onPressed: onPreview,
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.black54,
                              foregroundColor: Colors.white,
                            ),
                            icon:
                                const Icon(Icons.play_arrow_rounded, size: 19),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Edited ${_formatDate(project.updatedAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: StudioColors.textSecondary,
                      ),
                    ),
                    if (project.durationMs > 0) ...[
                      const SizedBox(height: 2),
                      Text(
                        _formatDuration(project.durationMs),
                        style: StudioText.timecode.copyWith(
                          color: StudioColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Project actions',
                onPressed: onMore,
                icon: const Icon(Icons.more_horiz, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatDuration(int durationMs) {
  if (durationMs <= 0) return '0:00';
  final duration = Duration(milliseconds: durationMs);
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60);
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

String _formatDate(int timestamp) {
  final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
  return '${date.day}/${date.month}/${date.year}';
}

// ─── Reusable Gradient Button ────────────────────────────────────
class _GradientButton extends StatelessWidget {
  const _GradientButton({
    required this.icon,
    required this.label,
    required this.gradient,
    required this.onPressed,
    this.padding = const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
    this.isLoading = false,
    this.enabled = true,
  }) : shadow = null;
  final String icon;
  final String label;
  final Gradient gradient;
  final List<BoxShadow>? shadow;
  final VoidCallback onPressed;
  final EdgeInsets padding;
  final bool isLoading;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: shadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          child: Padding(
            padding: padding,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isLoading)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                else
                  AppIcon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    letterSpacing: 0.3,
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

// ─── Create Project Dialog ───────────────────────────────────────
class _CreateProjectDialog extends StatefulWidget {
  const _CreateProjectDialog({
    required this.onCreate,
    required this.initialResolution,
    required this.initialFrameRate,
  });
  final String initialResolution;
  final double initialFrameRate;
  final Future<String?> Function(
    String name,
    int width,
    int height,
    double fps,
  ) onCreate;

  @override
  State<_CreateProjectDialog> createState() => _CreateProjectDialogState();
}

class _CreateProjectDialogState extends State<_CreateProjectDialog> {
  final _nameController = TextEditingController(text: 'Untitled Project');
  late String _selectedResolution;
  CanvasPreset _selectedCanvas = CanvasPreset.landscape;
  late double _selectedFrameRate;
  bool _isCreating = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _selectedResolution = widget.initialResolution;
    _selectedFrameRate = widget.initialFrameRate;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppTheme.primary.withValues(alpha: 0.16),
                            borderRadius:
                                BorderRadius.circular(AppTheme.radiusMedium),
                          ),
                          child: const SizedBox(
                            width: 40,
                            height: 40,
                            child: Icon(
                              Icons.movie_creation_outlined,
                              color: AppTheme.primaryLight,
                              size: 21,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'New Project',
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _sectionLabel(context, 'Project name'),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _nameController,
                      decoration: const InputDecoration(
                        hintText: 'Enter project name',
                        counterText: '',
                      ),
                      autofocus: false,
                      maxLength: 60,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.done,
                      onChanged: (_) {
                        if (_errorMessage != null) {
                          setState(() => _errorMessage = null);
                        }
                      },
                    ),
                    const SizedBox(height: 18),
                    _sectionLabel(context, 'Canvas'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final preset in CanvasPreset.values)
                          ChoiceChip(
                            label: Text(preset.label),
                            selected: _selectedCanvas == preset,
                            onSelected: (_) =>
                                setState(() => _selectedCanvas = preset),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    _sectionLabel(context, 'Resolution'),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      segments: _projectResolutions
                          .map(
                            (option) => ButtonSegment<String>(
                              value: option.label,
                              label: Text(option.label),
                            ),
                          )
                          .toList(),
                      selected: {_selectedResolution},
                      onSelectionChanged: (selection) => setState(
                        () => _selectedResolution = selection.first,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _sectionLabel(context, 'Frame rate'),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<double>(
                      key: const ValueKey('new-project-fps'),
                      initialValue: _selectedFrameRate,
                      isExpanded: true,
                      items: [
                        for (final fps in supportedProjectFrameRates)
                          DropdownMenuItem(
                              value: fps, child: Text('${fps.toInt()} fps')),
                      ],
                      onChanged: (fps) {
                        if (fps != null)
                          setState(() => _selectedFrameRate = fps);
                      },
                    ),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceVariant,
                        borderRadius:
                            BorderRadius.circular(AppTheme.radiusSmall),
                      ),
                      child: Text(
                        '${_dimensions.width} x ${_dimensions.height}  ·  ${_selectedFrameRate.toInt()} fps',
                        textAlign: TextAlign.center,
                        style: context.textTheme.labelLarge?.copyWith(
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _errorMessage!,
                        style: context.textTheme.bodySmall?.copyWith(
                          color: AppTheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _isCreating ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                _GradientButton(
                  icon: AppIcons.plus,
                  label: _isCreating ? 'Creating...' : 'Create',
                  gradient: AppTheme.primaryGradient,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  onPressed: _submit,
                  isLoading: _isCreating,
                  enabled: !_isCreating,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  _ResolutionOption get _selectedResolutionOption => _projectResolutions
      .firstWhere((option) => option.label == _selectedResolution);

  ({int width, int height}) get _dimensions {
    final resolution = _selectedResolutionOption;
    return projectCanvasDimensions(
      preset: _selectedCanvas,
      tierWidth: resolution.width,
      tierHeight: resolution.height,
    );
  }

  Widget _sectionLabel(BuildContext context, String label) => Padding(
        padding: const EdgeInsets.only(left: 2),
        child: Text(
          label,
          style: context.textTheme.labelLarge?.copyWith(
            color: AppTheme.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

  Future<void> _submit() async {
    if (_isCreating) return;
    setState(() {
      _isCreating = true;
      _errorMessage = null;
    });
    final dimensions = _dimensions;
    final error = await widget.onCreate(
      _nameController.text,
      dimensions.width,
      dimensions.height,
      _selectedFrameRate,
    );
    if (!mounted) return;
    setState(() {
      _isCreating = false;
      _errorMessage = error;
    });
  }
}

/// Canvas aspect presets offered when creating a project.
///
/// [label] is the short ratio shown on the picker chip; [aspectRatio] is
/// width / height. Order groups video-first ratios (16:9, 9:16, ultrawide,
/// cinematic) before the classic/photo ratios.
enum CanvasPreset {
  landscape('16:9', 16 / 9),
  portrait('9:16', 9 / 16),
  ultrawide('21:9', 21 / 9),
  cinematic('2.39:1', 2.39),
  classic43('4:3', 4 / 3),
  portrait34('3:4', 3 / 4),
  portrait45('4:5', 4 / 5),
  square('1:1', 1);

  const CanvasPreset(this.label, this.aspectRatio);
  final String label;
  final double aspectRatio;
}

/// Pixel dimensions for [preset] derived from a resolution tier's
/// [tierWidth] x [tierHeight] (1280x720, 1920x1080 or 3840x2160).
///
/// Landscape presets keep the tier's long edge as width and portrait
/// presets keep it as height; [CanvasPreset.square] keeps the short edge
/// on both sides (2160x2160 at the 4K tier, not 3840x3840), matching the
/// original presets. The derived edge is rounded to an even number
/// (H.264 requires even dimensions) and stays within 0.5% of the preset's
/// exact ratio for every preset x tier combination. No preset exceeds
/// the tier's long edge, so 4K ultrawide/cinematic canvases stay at most
/// 3840px wide — the same bound as 4K 16:9 — and need no extra cap.
({int width, int height}) projectCanvasDimensions({
  required CanvasPreset preset,
  required int tierWidth,
  required int tierHeight,
}) {
  final longEdge = tierWidth > tierHeight ? tierWidth : tierHeight;
  final shortEdge = tierWidth > tierHeight ? tierHeight : tierWidth;
  final ratio = preset.aspectRatio;
  if (ratio == 1) return (width: shortEdge, height: shortEdge);
  if (ratio > 1) {
    return (width: longEdge, height: _evenDimension(longEdge / ratio));
  }
  return (width: _evenDimension(longEdge * ratio), height: longEdge);
}

int _evenDimension(double value) {
  final even = (value / 2).round() * 2;
  return even < 2 ? 2 : even;
}

const _projectResolutions = [
  _ResolutionOption('720p', 1280, 720),
  _ResolutionOption('1080p', 1920, 1080),
  _ResolutionOption('4K', 3840, 2160),
];

class _ResolutionOption {
  const _ResolutionOption(this.label, this.width, this.height);
  final String label;
  final int width;
  final int height;
}
