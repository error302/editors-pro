import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/constants/app_icons.dart';
import '../../../core/constants/frame_rates.dart';
import '../../../core/extensions/context_extensions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/studio_tokens.dart';
import '../../../core/widgets/studio_motion.dart';
import '../../../core/widgets/app_brand.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../data/models/project_model.dart';
import '../../export/providers/export_provider.dart';
import '../providers/project_provider.dart';
import '../../settings/providers/settings_provider.dart';
import 'project_preview_dialog.dart';

/// Home screen showing project list, templates, and create button.
class ProjectHomeScreen extends ConsumerStatefulWidget {
  const ProjectHomeScreen({super.key});

  @override
  ConsumerState<ProjectHomeScreen> createState() => _ProjectHomeScreenState();
}

class _ProjectHomeScreenState extends ConsumerState<ProjectHomeScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _searchController = TextEditingController();
  bool _searchVisible = false;
  String _query = '';
  bool _projectDialogOpen = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    // Load persisted projects on startup
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(projectProvider.notifier).loadProjects();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final projectState = ref.watch(projectProvider);
    final interrupted = ref.watch(interruptedExportProvider).valueOrNull;
    final interruptedProject = projectState.recentProjects
        .where((project) => project.id == interrupted?.projectId)
        .firstOrNull;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(context),
            _buildNewVideoTile(context),
            _buildQuickTools(context),
            if (interrupted != null && interruptedProject != null)
              Card(
                margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: ListTile(
                  leading: const Icon(Icons.refresh),
                  title: const Text('Export interrupted'),
                  subtitle: Text(
                    'Review export for ${interruptedProject.name}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () =>
                      _openProject(interruptedProject, reviewExport: true),
                  trailing: IconButton(
                    tooltip: 'Dismiss interrupted export',
                    icon: const Icon(Icons.close),
                    onPressed: () =>
                        _dismissInterruptedExport(interrupted.outputName),
                  ),
                ),
              ),
            if (_searchVisible)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: TextField(
                  controller: _searchController,
                  autofocus: true,
                  onChanged: (value) => setState(() => _query = value.trim()),
                  decoration: InputDecoration(
                    hintText: 'Search projects by name',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close),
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
            _buildTabBar(context),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildRecentProjects(context, projectState),
                  _buildTemplates(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Primary creation action. A full-width tile replaces the old floating
  /// button, which covered project cards on the last row.
  Widget _buildNewVideoTile(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Material(
        color: StudioColors.blue,
        borderRadius: BorderRadius.circular(StudioRadius.card),
        child: InkWell(
          onTap: () => _showCreateProjectDialog(context),
          borderRadius: BorderRadius.circular(StudioRadius.card),
          child: SizedBox(
            height: 78,
            child: Row(
              children: [
                const SizedBox(width: 14),
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Icon(Icons.add_rounded,
                      size: 22, color: Colors.white),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'New video',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Start creating',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xCCFFFFFF),
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded,
                    color: Colors.white, size: 24),
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Evenly spaced quick tools (master plan §4.4.B). Only implemented
  /// destinations appear, so nothing here is decorative.
  Widget _buildQuickTools(BuildContext context) {
    final tools = <(IconData, String, VoidCallback)>[
      (
        Icons.photo_outlined,
        'PhotoLab',
        () => context.push('/photo-lab'),
      ),
      (
        Icons.search_rounded,
        'Search',
        () => setState(() => _searchVisible = !_searchVisible),
      ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Row(
        children: [
          for (final (icon, label, onTap) in tools)
            Expanded(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(StudioRadius.card),
                  child: SizedBox(
                    height: 66,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 34,
                          height: 30,
                          decoration: BoxDecoration(
                            color: StudioColors.elevated,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(icon, size: 17, color: StudioColors.blue),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: StudioColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ─── Header ───────────────────────────────────────────────────
  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Row(
        children: [
          const AppBrandMark(size: 34),
          const SizedBox(width: 12),
          // Let the brand name yield space to the action buttons on narrow
          // phones instead of forcing the header row wider than the screen.
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppBrandWordmark(fontSize: 17),
                  const SizedBox(height: 1),
                  Text(
                    'Your editing studio',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.textTheme.bodySmall?.copyWith(
                      color: AppTheme.textSecondary,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Search
          _buildHeaderIconButton(
            icon: AppIcons.search,
            tooltip: 'Search projects',
            onTap: () => setState(() => _searchVisible = !_searchVisible),
          ),
          const SizedBox(width: 8),
          // Settings
          _buildHeaderIconButton(
            icon: AppIcons.settings,
            tooltip: 'Settings',
            onTap: () => context.push('/settings'),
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
  Widget _buildTabBar(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        border: Border(
          bottom: BorderSide(color: AppTheme.border, width: 1),
        ),
      ),
      child: TabBar(
        controller: _tabController,
        indicator: const UnderlineTabIndicator(
          borderSide: BorderSide(color: AppTheme.primary, width: 2),
          insets: EdgeInsets.zero,
        ),
        indicatorSize: TabBarIndicatorSize.label,
        dividerColor: Colors.transparent,
        labelColor: AppTheme.textPrimary,
        unselectedLabelColor: AppTheme.textSecondary,
        labelPadding: const EdgeInsets.symmetric(vertical: 12),
        labelStyle: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 12,
          letterSpacing: 0.5,
        ),
        unselectedLabelStyle: const TextStyle(
          fontWeight: FontWeight.w500,
          fontSize: 12,
          letterSpacing: 0.5,
        ),
        tabs: const [
          Tab(text: 'Projects'),
          Tab(text: 'Canvas presets'),
        ],
      ),
    );
  }

  // ─── Recent Projects Tab ──────────────────────────────────────
  Widget _buildRecentProjects(BuildContext context, ProjectState state) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (state.error != null) {
      return Center(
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
      );
    }

    if (state.recentProjects.isEmpty) {
      return _buildEmptyState(context);
    }

    final projects = state.recentProjects
        .where(
          (project) =>
              project.name.toLowerCase().contains(_query.toLowerCase()),
        )
        .toList();
    if (projects.isEmpty) {
      return const Center(child: Text('No projects match your search'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // Two columns on ordinary phones keeps more projects above the fold;
        // very narrow screens (320) stay single-column so names never clip.
        final crossAxisCount = constraints.maxWidth >= 1200
            ? 4
            : constraints.maxWidth >= 600
                ? 3
                : constraints.maxWidth >= 360
                    ? 2
                    : 1;
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            // The 16:9 preview plus a compact metadata block. Tapping the card
            // opens the editor, so no extra action row is needed.
            mainAxisExtent:
                ((constraints.maxWidth - 32 - (crossAxisCount - 1) * 12) /
                            crossAxisCount) *
                        9 /
                        16 +
                    64,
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
                .animate(delay: (index * 80).ms)
                .fadeIn(duration: 400.ms)
                .slideY(begin: 0.15, end: 0, duration: 400.ms);
          },
        );
      },
    );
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
    final opened =
        await ref.read(projectProvider.notifier).openProject(project);
    if (!mounted) return;
    if (opened) {
      context
          .go(reviewExport ? '/export/${project.id}' : '/editor/${project.id}');
      return;
    }

    final message =
        ref.read(projectProvider).error ?? 'Could not open project.';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    // Scrolls so large text sizes and short windows never clip the CTA.
    return SingleChildScrollView(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 80x80 rounded icon container — clean and minimal
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceVariant,
                  borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
                ),
                alignment: Alignment.center,
                child: const AppIcon(
                  AppIcons.film,
                  size: 36,
                  color: AppTheme.textSecondary,
                ),
              ).animate().scaleXY(
                    duration: 600.ms,
                    curve: Curves.elasticOut,
                    begin: 0.5,
                    end: 1.0,
                  ),
              const SizedBox(height: 24),
              Text(
                'A new story starts here',
                style: context.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Create a project, then bring in your videos, photos and audio. Your edits stay on this device.',
                textAlign: TextAlign.center,
                style: context.textTheme.bodyMedium?.copyWith(
                  color: AppTheme.textSecondary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 28),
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
  Widget _buildTemplates(BuildContext context) {
    final templates = <_TemplateData>[
      const _TemplateData(
        name: 'Social Vertical',
        icon: AppIcons.phone,
        aspectRatio: '9:16',
        dimensions: '1080 × 1920',
        width: 1080,
        height: 1920,
        gradient: AppTheme.accentGradient,
        color: AppTheme.accent,
      ),
      const _TemplateData(
        name: 'Social Square',
        icon: AppIcons.crop,
        aspectRatio: '1:1',
        dimensions: '1080 × 1080',
        width: 1080,
        height: 1080,
        gradient: AppTheme.secondaryGradient,
        color: AppTheme.secondary,
      ),
      const _TemplateData(
        name: 'YouTube',
        icon: AppIcons.monitor,
        aspectRatio: '16:9',
        dimensions: '1920 × 1080',
        width: 1920,
        height: 1080,
        gradient: AppTheme.primaryGradient,
        color: AppTheme.primary,
      ),
      const _TemplateData(
        name: 'Cinematic',
        icon: AppIcons.film,
        aspectRatio: '21:9',
        dimensions: '2560 × 1080',
        width: 2560,
        height: 1080,
        gradient: LinearGradient(
          colors: [Color(0xFFFFB84D), Color(0xFFFF7E5F)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        color: AppTheme.warning,
      ),
    ];

    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 16,
        mainAxisSpacing: 16,
        childAspectRatio: 1.0,
      ),
      itemCount: templates.length,
      itemBuilder: (context, index) {
        final t = templates[index];
        return _TemplateCard(
          data: t,
          onTap: () => _createProjectFromTemplate(
            context,
            t.name,
            width: t.width,
            height: t.height,
          ),
        ).animate(delay: (index * 80).ms).fadeIn(duration: 400.ms).scaleXY(
              begin: 0.9,
              end: 1.0,
              duration: 400.ms,
              curve: Curves.easeOutBack,
            );
      },
    );
  }

  // ─── Dialogs & Project Ops ────────────────────────────────────
  Future<void> _showCreateProjectDialog(BuildContext _) async {
    if (_projectDialogOpen) return;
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

  void _createProjectFromTemplate(
    BuildContext context,
    String templateName, {
    int width = 1920,
    int height = 1080,
  }) {
    unawaited(_createProject(templateName, width: width, height: height));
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

  /// Phase F.2: Show a bottom sheet with project actions (Open, Duplicate,
  /// Delete). Replaces the old "more" button that only offered delete.
  /// This is the pro workflow pattern — duplicate to fork a delivery
  /// variant, delete to remove, open to edit.
  void _showProjectActions(BuildContext context, ProjectModel project) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      barrierColor: Colors.black54,
      builder: (ctx) {
        void close() => Navigator.pop(ctx);

        Widget action({
          required IconData icon,
          required String label,
          required VoidCallback onTap,
          bool destructive = false,
          bool primary = false,
        }) {
          final tint = destructive ? StudioColors.error : StudioColors.blue;
          return StudioPressable(
            semanticLabel: label,
            borderRadius: StudioRadius.control,
            onTap: onTap,
            child: SizedBox(
              height: 52,
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: destructive
                          ? StudioColors.error.withValues(alpha: 0.12)
                          : primary
                              ? StudioColors.blueSoft
                              : StudioColors.elevated,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(icon, size: 17, color: tint),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: destructive
                            ? StudioColors.error
                            : StudioColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
            ),
          );
        }

        return SafeArea(
          top: false,
          child: ConstrainedBox(
            // Short phones, split-screen and landscape tablets all fit: the
            // sheet scrolls instead of overflowing (no overlap stripe banner).
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.92,
            ),
            child: Container(
              decoration: const BoxDecoration(
                color: StudioColors.surface,
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(StudioRadius.sheet),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const StudioSheetHandle(
                    margin: EdgeInsets.only(top: 10, bottom: 2),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 6, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                project.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: StudioColors.textPrimary,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${project.width} × ${project.height}  ·  '
                                '${project.fps.toStringAsFixed(project.fps % 1 == 0 ? 0 : 2)} fps',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: StudioColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: close,
                          icon: const Icon(Icons.close_rounded, size: 20),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: StudioColors.hairline),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      children: [
                        action(
                          icon: Icons.edit_outlined,
                          label: 'Open project',
                          primary: true,
                          onTap: () {
                            close();
                            unawaited(_openProject(project));
                          },
                        ),
                        action(
                          icon: Icons.play_circle_outline_rounded,
                          label: 'Play preview',
                          onTap: () {
                            close();
                            unawaited(showProjectPreview(context, project));
                          },
                        ),
                        action(
                          icon: Icons.content_copy_rounded,
                          label: 'Duplicate project',
                          onTap: () {
                            close();
                            unawaited(
                              ref
                                  .read(projectProvider.notifier)
                                  .duplicateProject(project.id)
                                  .then((_) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content:
                                        Text('"${project.name}" duplicated.'),
                                  ),
                                );
                              }).catchError((Object e) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                      content: Text('Duplicate failed: $e')),
                                );
                              }),
                            );
                          },
                        ),
                        action(
                          icon: Icons.ios_share_rounded,
                          label: 'Share project backup',
                          onTap: () {
                            close();
                            unawaited(_shareProjectBackup(context, project));
                          },
                        ),
                        const Divider(height: 10, color: StudioColors.hairline),
                        action(
                          icon: Icons.delete_outline_rounded,
                          label: 'Delete project',
                          destructive: true,
                          onTap: () {
                            close();
                            _showDeleteConfirmation(context, project);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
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
    // Gallery tile, not a boxed card: the artwork fills its slot and the
    // metadata sits directly on the canvas.
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(StudioRadius.card),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ─ Thumbnail (16:9), cropped to fill ─
            Stack(
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(StudioRadius.card),
                    child: ColoredBox(
                      color: StudioColors.elevated,
                      child: ProjectCover(
                        project: project,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
                // More options button (top-right)
                Positioned(
                  top: 2,
                  right: 2,
                  child: IconButton(
                    tooltip: 'Project actions',
                    onPressed: onMore,
                    constraints:
                        const BoxConstraints.tightFor(width: 44, height: 44),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.58),
                      foregroundColor: Colors.white,
                    ),
                    icon: const AppIcon(
                      AppIcons.moreHorizontal,
                      size: 18,
                      color: Colors.white,
                    ),
                  ),
                ),
                // Quick preview (bottom-left) stays available without a
                // full-width action row under every card.
                Positioned(
                  bottom: 4,
                  left: 4,
                  child: IconButton(
                    tooltip: 'Play preview',
                    onPressed: onPreview,
                    constraints:
                        const BoxConstraints.tightFor(width: 36, height: 36),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.58),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.play_arrow, size: 20),
                  ),
                ),
                // Duration badge (bottom-right)
                Positioned(
                  bottom: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                    ),
                    child: Text(
                      _formatDuration(project.durationMs),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // ─ Info section — name + last modified ─
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    project.name,
                    style: context.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Edited ${_formatDate(project.updatedAt)}',
                    style: context.textTheme.labelSmall?.copyWith(
                      color: AppTheme.textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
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
}

// ─── Template Data + Card ────────────────────────────────────────
class _TemplateData {
  const _TemplateData({
    required this.name,
    required this.icon,
    required this.aspectRatio,
    required this.dimensions,
    required this.width,
    required this.height,
    required this.gradient,
    required this.color,
  });
  final String name;
  final String icon;
  final String aspectRatio;
  final String dimensions;
  final int width;
  final int height;
  final Gradient gradient;
  final Color color;
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({required this.data, required this.onTap});
  final _TemplateData data;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.cardColor,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: AppTheme.border, width: 1),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Solid tinted icon container — no gradient
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: data.color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
                  ),
                  alignment: Alignment.center,
                  child: AppIcon(data.icon, size: 22, color: data.color),
                ),
                const SizedBox(height: 12),
                Text(
                  data.name,
                  style: context.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Text(
                  data.aspectRatio,
                  style: context.textTheme.labelSmall?.copyWith(
                    color: AppTheme.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  data.dimensions,
                  style: context.textTheme.labelSmall?.copyWith(
                    color: AppTheme.textDisabled,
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
  _CanvasPreset _selectedCanvas = _CanvasPreset.landscape;
  late double _selectedFrameRate;
  bool _isCreating = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _selectedResolution = widget.initialResolution;
    _selectedFrameRate = widget.initialFrameRate;
  }

  static const _resolutions = <_ResolutionOption>[
    _ResolutionOption('720p', 1280, 720),
    _ResolutionOption('1080p', 1920, 1080),
    _ResolutionOption('4K', 3840, 2160),
  ];

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      backgroundColor: AppTheme.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
      ),
      title: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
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
          const Expanded(child: Text('New Project')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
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
          SegmentedButton<_CanvasPreset>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: _CanvasPreset.landscape,
                label: Text('16:9'),
              ),
              ButtonSegment(value: _CanvasPreset.portrait, label: Text('9:16')),
              ButtonSegment(value: _CanvasPreset.square, label: Text('1:1')),
            ],
            selected: {_selectedCanvas},
            onSelectionChanged: (selection) => setState(
              () => _selectedCanvas = selection.first,
            ),
          ),
          const SizedBox(height: 18),
          _sectionLabel(context, 'Resolution'),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: _resolutions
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
                DropdownMenuItem(value: fps, child: Text('${fps.toInt()} fps')),
            ],
            onChanged: (fps) {
              if (fps != null) setState(() => _selectedFrameRate = fps);
            },
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.surfaceVariant,
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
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
      actions: [
        TextButton(
          onPressed: _isCreating ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        _GradientButton(
          icon: AppIcons.plus,
          label: _isCreating ? 'Creating...' : 'Create',
          gradient: AppTheme.primaryGradient,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          onPressed: _submit,
          isLoading: _isCreating,
          enabled: !_isCreating,
        ),
      ],
    );
  }

  _ResolutionOption get _selectedResolutionOption =>
      _resolutions.firstWhere((option) => option.label == _selectedResolution);

  ({int width, int height}) get _dimensions {
    final resolution = _selectedResolutionOption;
    return switch (_selectedCanvas) {
      _CanvasPreset.landscape => (
          width: resolution.width,
          height: resolution.height
        ),
      _CanvasPreset.portrait => (
          width: resolution.height,
          height: resolution.width
        ),
      _CanvasPreset.square => (
          width: resolution.height,
          height: resolution.height
        ),
    };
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

enum _CanvasPreset { landscape, portrait, square }

class _ResolutionOption {
  const _ResolutionOption(this.label, this.width, this.height);
  final String label;
  final int width;
  final int height;
}
