/// Settings screen for EDITORS-PRO.
///
/// Provides user-configurable preferences for the editor including
/// default project settings, storage management, performance tuning,
/// export defaults, and privacy options.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_constants.dart';
import '../../core/constants/cloud_config.dart';
import '../../core/constants/frame_rates.dart';
import '../../core/extensions/context_extensions.dart';
import '../../core/theme/app_theme.dart';
import '../cloud/providers/cloud_provider.dart';
import '../editor/providers/proxy_provider.dart';
import '../projects/providers/project_provider.dart';
import 'providers/settings_provider.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _isDeletingAllProjects = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadSettings());
    });
  }

  Future<void> _loadSettings() async {
    try {
      await ref.read(settingsProvider.notifier).ensureLoaded();
    } catch (_) {
      // The provider exposes the error and keeps initialization retryable.
    }
    try {
      await ref.read(proxyProvider.notifier).loadSettings();
    } catch (_) {
      // Proxy controls stay usable with their defaults if the engine is off.
    }
  }

  Future<void> _change(Future<void> Function() save) async {
    try {
      await save();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save this setting. Please try again.'),
          ),
        );
      }
    }
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1073741824) {
      return '${(bytes / 1073741824).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }

  Future<void> _deleteAllProjects() async {
    if (_isDeletingAllProjects) return;
    setState(() => _isDeletingAllProjects = true);
    try {
      final count =
          await ref.read(projectProvider.notifier).deleteAllProjects();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              count == 0
                  ? 'There are no projects to delete'
                  : '$count projects deleted; original media files were left untouched',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete all projects: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isDeletingAllProjects = false);
    }
  }

  Future<void> _signOut(CloudSyncNotifier notifier) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign Out?'),
        content: Text(
          'This will disconnect your ${notifier.currentState.providerName} account. '
          'Your local projects will not be affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );
    if (confirmed == true) await notifier.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final settingsNotifier = ref.read(settingsProvider.notifier);
    final proxyState = ref.watch(proxyProvider);
    final cloudProvider = ref.watch(cloudSyncProvider).providerName;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
      ),
      body: !settings.isLoaded
          ? Center(
              child: settings.lastError == null
                  ? const CircularProgressIndicator()
                  : Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(settings.lastError!),
                          TextButton(
                            onPressed: () => unawaited(_loadSettings()),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                // ─── Project Defaults ──────────────────────────────
                const _SectionHeader(title: 'Project Defaults'),
                const Padding(
                  padding: EdgeInsets.only(left: 4, bottom: 12),
                  child: Text(
                    'Used when creating a new project. Existing projects keep their canvas and frame rate.',
                  ),
                ),
                _SettingsCard(
                  children: [
                    _SettingsDropdown(
                      label: 'Default Resolution',
                      value: settings.defaultResolution,
                      options: const ['720p', '1080p', '4K'],
                      onChanged: (v) =>
                          _change(() => settingsNotifier.setResolution(v)),
                    ),
                    const Divider(height: 1),
                    _SettingsDropdown(
                      label: 'Default Frame Rate',
                      value: '${settings.defaultFps.toInt()} fps',
                      options: supportedProjectFrameRates
                          .map((fps) => '${fps.toInt()} fps')
                          .toList(),
                      onChanged: (v) => _change(
                        () => settingsNotifier.setDefaultFps(
                          double.parse(v.replaceAll(' fps', '')),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                // ─── Appearance (Phase E.5/E.6) ─────────────────────
                const _SectionHeader(title: 'Appearance'),
                _SettingsCard(
                  children: [
                    _SettingsDropdown(
                      label: 'Theme',
                      value: settings.themeMode == 'light'
                          ? 'Light'
                          : settings.themeMode == 'dark'
                              ? 'Dark'
                              : 'System',
                      options: const ['System', 'Light', 'Dark'],
                      onChanged: (v) {
                        final mode = switch (v) {
                          'Light' => 'light',
                          'Dark' => 'dark',
                          _ => 'system',
                        };
                        unawaited(
                          _change(() => settingsNotifier.setThemeMode(mode)),
                        );
                      },
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                // ─── Editor Behavior ───────────────────────────────
                const _SectionHeader(title: 'Editor Behavior'),
                _SettingsCard(
                  children: [
                    _SettingsSwitch(
                      label: 'Auto-Save',
                      subtitle:
                          'Automatically save project every ${settings.autoSaveIntervalMinutes} min',
                      value: settings.autoSaveEnabled,
                      onChanged: (v) =>
                          _change(() => settingsNotifier.setAutoSaveEnabled(v)),
                    ),
                    if (settings.autoSaveEnabled) ...[
                      const Divider(height: 1),
                      _SettingsSlider(
                        label: 'Auto-Save Interval',
                        value: settings.autoSaveIntervalMinutes.toDouble(),
                        min: 1,
                        max: 10,
                        divisions: 9,
                        unit: 'min',
                        onChanged: (v) => _change(
                          () => settingsNotifier.setAutoSaveInterval(v.round()),
                        ),
                      ),
                    ],
                  ],
                ),

                const SizedBox(height: 24),

                // ─── Export ────────────────────────────────────────
                const _SectionHeader(title: 'Export'),
                _SettingsCard(
                  children: [
                    _SettingsDropdown(
                      label: 'Default Export Codec',
                      value: settings.defaultCodec,
                      options: const ['H.264', 'H.265'],
                      onChanged: (v) =>
                          _change(() => settingsNotifier.setCodec(v)),
                    ),
                    const Divider(height: 1),
                    const ListTile(
                      title: Text('Automatic encoder selection'),
                      subtitle: Text(
                        'The app chooses the encoder. Device support is checked before export.',
                      ),
                      enabled: false,
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                // ─── Storage ───────────────────────────────────────
                const _SectionHeader(title: 'Storage'),
                _SettingsCard(
                  children: [
                    ListTile(
                      leading: const Icon(
                        Icons.delete_sweep_outlined,
                        color: AppTheme.error,
                      ),
                      title: Text(
                        'Delete All Projects',
                        style: context.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        'Remove saved projects; keep original media files',
                        style: context.textTheme.bodySmall,
                      ),
                      trailing: _isDeletingAllProjects
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(
                              Icons.chevron_right,
                              color: AppTheme.textDisabled,
                            ),
                      onTap: _isDeletingAllProjects
                          ? null
                          : () => _showDeleteAllDialog(context),
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                const _SectionHeader(title: 'SmartEdit'),
                _SettingsCard(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: const Text('OpenAI connection'),
                      subtitle:
                          const Text('Manage your optional OpenAI connection'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push('/photo-ai-settings'),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // Cloud Sync stays opt-in. Sign-in is unavailable until OAuth is
                // configured for this package and signing certificate.
                if (settings.experimentalCloudSync) ...[
                  const _SectionHeader(title: 'Cloud Sync'),
                  _SettingsCard(
                    children: [
                      _SettingsDropdown(
                        label: 'Cloud Provider',
                        value: cloudProvider,
                        options: const ['None', 'Google Drive'],
                        onChanged: (v) {
                          ref.read(cloudSyncProvider.notifier).setProvider(
                                v == 'None' ? 'None' : v,
                              );
                        },
                      ),
                      if (cloudProvider != 'None') ...[
                        const Divider(height: 1),
                        Consumer(
                          builder: (context, ref, _) {
                            final syncState = ref.watch(cloudSyncProvider);
                            return ListTile(
                              leading: Icon(
                                syncState.isAuthenticated
                                    ? Icons.cloud_done
                                    : Icons.cloud_outlined,
                                color: syncState.isAuthenticated
                                    ? AppTheme.success
                                    : AppTheme.textSecondary,
                              ),
                              title: Text(
                                syncState.isAuthenticated
                                    ? 'Signed In'
                                    : 'Sign In',
                                style: context.textTheme.bodyMedium,
                              ),
                              subtitle: syncState.isAuthenticated &&
                                      syncState.accountName != null
                                  ? Text(
                                      syncState.accountName!,
                                      style: context.textTheme.bodySmall,
                                    )
                                  : null,
                              trailing: syncState.isAuthenticated
                                  ? TextButton(
                                      onPressed: () => unawaited(
                                        _signOut(
                                          ref.read(
                                            cloudSyncProvider.notifier,
                                          ),
                                        ),
                                      ),
                                      child: const Text('Sign Out'),
                                    )
                                  : ElevatedButton(
                                      onPressed: () => context.push('/cloud'),
                                      child: const Text('Sign In'),
                                    ),
                            );
                          },
                        ),
                      ],
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(
                          Icons.cloud_sync_outlined,
                          color: AppTheme.primary,
                        ),
                        title: Text(
                          'Manage Cloud Sync',
                          style: context.textTheme.bodyMedium,
                        ),
                        subtitle: Text(
                          'View synced projects',
                          style: context.textTheme.bodySmall,
                        ),
                        trailing: const Icon(
                          Icons.chevron_right,
                          color: AppTheme.textDisabled,
                        ),
                        onTap: () => context.push('/cloud'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                ],

                // ─── Proxies & Cache ───────────────────────────────
                const _SectionHeader(title: 'Proxies & Cache'),
                _SettingsCard(
                  children: [
                    SwitchListTile(
                      secondary: const Icon(
                        Icons.video_settings_outlined,
                        color: AppTheme.primary,
                      ),
                      title: Text(
                        'Auto-generate proxies',
                        style: context.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        'High-resolution imports get a preview proxy in the background. Exports always use originals.',
                        style: context.textTheme.bodySmall,
                      ),
                      value: proxyState.autoProxyEnabled,
                      onChanged: (v) async {
                        final ok = await ref
                            .read(proxyProvider.notifier)
                            .setAutoProxy(v);
                        if (!ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Could not update auto-generate proxies. '
                                'The previous setting is unchanged.',
                              ),
                            ),
                          );
                        }
                      },
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.high_quality_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title: Text(
                        'Proxy quality',
                        style: context.textTheme.bodyMedium,
                      ),
                      trailing: DropdownButton<String>(
                        value: proxyState.quality,
                        underline: const SizedBox.shrink(),
                        items: const [
                          DropdownMenuItem(value: 'Off', child: Text('Off')),
                          DropdownMenuItem(value: '360p', child: Text('360p')),
                          DropdownMenuItem(value: '480p', child: Text('480p')),
                          DropdownMenuItem(value: '720p', child: Text('720p')),
                        ],
                        onChanged: (v) async {
                          if (v == null) return;
                          final ok = await ref
                              .read(proxyProvider.notifier)
                              .setQuality(v);
                          if (!ok && context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Could not set proxy quality to $v. '
                                  'The previous quality is still selected.',
                                ),
                              ),
                            );
                          }
                        },
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.storage_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title: Text(
                        'Proxy cache',
                        style: context.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        '${proxyState.activeProxyCount} proxies · ${_formatBytes(proxyState.cacheSizeBytes)}'
                        '${proxyState.pendingProxyCount > 0 ? ' · ${proxyState.pendingProxyCount} pending' : ''}',
                        style: context.textTheme.bodySmall,
                      ),
                      trailing: TextButton(
                        onPressed: proxyState.cacheSizeBytes > 0
                            ? () async {
                                final cleared = await ref
                                    .read(proxyProvider.notifier)
                                    .clearProxyCache();
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      cleared
                                          ? 'Proxy cache cleared.'
                                          : 'Could not clear the proxy cache.',
                                    ),
                                  ),
                                );
                              }
                            : null,
                        child: const Text('Clear'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // ─── Privacy & Data ────────────────────────────────
                const _SectionHeader(title: 'Privacy & Data'),
                _SettingsCard(
                  children: [
                    ListTile(
                      leading: const Icon(
                        Icons.bug_report_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title: Text(
                        'Crash diagnostics',
                        style: context.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        'Kept in memory on this device. No external crash-reporting service is configured.',
                        style: context.textTheme.bodySmall,
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.insights_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title: Text(
                        'Usage analytics',
                        style: context.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        'This build does not collect or send usage analytics.',
                        style: context.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 32),

                // ─── Experimental (Phase B.7) ──────────────────────
                // Features whose UI ships but whose Rust-side implementation
                // is a placeholder. Defaults to OFF so regular users never
                // see broken behavior. See AUDIT_REPORT.md §1.4-1.5.
                const _SectionHeader(title: 'Experimental'),
                _SettingsCard(
                  children: [
                    const ListTile(
                      title: Text('Auto transcription unavailable'),
                      subtitle: Text(
                        'Speech recognition is not built into this app. '
                        'Import SRT/VTT captions in the editor instead.',
                      ),
                      enabled: false,
                    ),
                    const Divider(height: 1),
                    _SettingsSwitch(
                      label: 'Cloud Sync',
                      subtitle: CloudConfig.isGoogleDriveConfigured
                          ? 'Show the optional Google Drive sync screen'
                          : 'Google Drive sync is unavailable until OAuth is configured',
                      value: settings.experimentalCloudSync,
                      onChanged: (v) => _change(
                        () => settingsNotifier.setExperimentalCloudSync(v),
                      ),
                    ),
                    const Divider(height: 1),
                    const ListTile(
                      title: Text('AI Background Removal unavailable'),
                      subtitle: Text(
                        'This build does not provide an AI background removal engine.',
                      ),
                      enabled: false,
                    ),
                  ],
                ),

                const SizedBox(height: 32),

                // ─── About ─────────────────────────────────────────
                const _SectionHeader(title: 'About'),
                _SettingsCard(
                  children: [
                    ListTile(
                      leading: const Icon(
                        Icons.info_outline,
                        color: AppTheme.textSecondary,
                      ),
                      title:
                          Text('Version', style: context.textTheme.bodyMedium),
                      trailing: Text(
                        AppConstants.appVersion,
                        style: context.textTheme.bodySmall
                            ?.copyWith(color: AppTheme.textSecondary),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading:
                          const Icon(Icons.code, color: AppTheme.textSecondary),
                      title: Text(
                        'Architecture',
                        style: context.textTheme.bodyMedium,
                      ),
                      trailing: Text(
                        'Flutter + Rust',
                        style: context.textTheme.bodySmall
                            ?.copyWith(color: AppTheme.textSecondary),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.privacy_tip_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title: Text(
                        'Privacy & Data',
                        style: context.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        'How this build handles your information',
                        style: context.textTheme.bodySmall,
                      ),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: AppTheme.textDisabled,
                      ),
                      onTap: _showPrivacyAndData,
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.description_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title:
                          Text('Licenses', style: context.textTheme.bodyMedium),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: AppTheme.textDisabled,
                      ),
                      onTap: () {
                        showLicensePage(
                          context: context,
                          applicationName: AppConstants.appName,
                          applicationVersion: AppConstants.appVersion,
                        );
                      },
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.source_outlined,
                        color: AppTheme.textSecondary,
                      ),
                      title: Text(
                        'Open Source Notices',
                        style: context.textTheme.bodyMedium,
                      ),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: AppTheme.textDisabled,
                      ),
                      onTap: () {
                        showLicensePage(
                          context: context,
                          applicationName: AppConstants.appName,
                          applicationVersion: AppConstants.appVersion,
                        );
                      },
                    ),
                  ],
                ),

                const SizedBox(height: 48),
              ],
            ),
    );
  }

  void _showPrivacyAndData() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Privacy & Data'),
        content: const SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'On-device data',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 6),
                Text(
                  'Project records, editing choices, and preferences are stored on this device. The app reads media from the locations you select; exports are saved to the destination you choose.',
                ),
                SizedBox(height: 16),
                Text(
                  'Diagnostics and analytics',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 6),
                Text(
                  'This build keeps crash diagnostics in memory while the app is running. It does not send crash reports or usage analytics to EDITORS-PRO.',
                ),
                SizedBox(height: 16),
                Text(
                  'Google Drive',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 6),
                Text(
                  'Cloud transfer is optional. If enabled and configured, signing in and syncing sends project data to Google Drive under your Google account. Signing out disconnects this app but does not remove copies already stored in Drive.',
                ),
                SizedBox(height: 16),
                Text(
                  'Store-release status',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 6),
                Text(
                  'A public privacy-policy URL and support contact have not been configured for this build. This in-app notice does not replace the policy and disclosures required for store release.',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _showDeleteAllDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete All Projects?'),
        content: const Text(
          'This permanently deletes all saved project timelines and snapshots. '
          'Original media files will remain untouched. This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.error),
            onPressed: _isDeletingAllProjects
                ? null
                : () {
                    Navigator.pop(ctx);
                    unawaited(_deleteAllProjects());
                  },
            child: const Text('Delete All'),
          ),
        ],
      ),
    );
  }
}

// ─── Reusable Settings Widgets ────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        title.toUpperCase(),
        style: context.textTheme.labelMedium?.copyWith(
          color: AppTheme.primaryLight,
          letterSpacing: 1.2,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _SettingsSwitch extends StatelessWidget {
  const _SettingsSwitch({
    required this.label,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });
  final String label;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      title: Text(label, style: context.textTheme.bodyMedium),
      subtitle: subtitle != null
          ? Text(subtitle!, style: context.textTheme.bodySmall)
          : null,
      value: value,
      onChanged: onChanged,
      activeThumbColor: AppTheme.primary,
    );
  }
}

class _SettingsDropdown extends StatelessWidget {
  const _SettingsDropdown({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    // The dropdown sits full-width under its label instead of trailing
    // it: DropdownButton sizes itself to its widest item, which at phone
    // width with enlarged text consumed the entire tile width and
    // overflowed. Stacked, the label keeps its own line and the value
    // gets the whole tile width (items ellipsize only in extremis).
    return ListTile(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: context.textTheme.bodyMedium),
          DropdownButton<String>(
            value: value,
            isDense: true,
            isExpanded: true,
            underline: const SizedBox.shrink(),
            items: options
                .map(
                  (o) => DropdownMenuItem(
                    value: o,
                    child: Text(
                      o,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(),
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ],
      ),
    );
  }
}

class _SettingsSlider extends StatelessWidget {
  const _SettingsSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.unit,
    required this.onChanged,
  });
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String unit;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Flexible so the label wraps/ellipsizes instead of
              // overflowing the row at enlarged text scales.
              Expanded(
                child: Text(
                  label,
                  style: context.textTheme.bodyMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                '${value.round()} $unit',
                style: context.textTheme.bodySmall?.copyWith(
                  color: AppTheme.primaryLight,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            activeColor: AppTheme.primary,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
