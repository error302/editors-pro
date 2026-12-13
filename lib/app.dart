import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import 'core/theme/app_theme.dart';
import 'features/cloud/presentation/cloud_screen.dart';
import 'features/editor/presentation/editor_screen.dart';
import 'features/editor/providers/editor_provider.dart';
import 'features/export/presentation/export_screen.dart';
import 'features/ai/presentation/ai_connections_screen.dart';
import 'features/onboarding/presentation/onboarding_screen.dart';
import 'features/photo_lab/presentation/photo_ai_settings_screen.dart';
import 'features/photo_lab/presentation/photo_editor_screen.dart';
import 'features/photo_lab/presentation/photo_lab_screen.dart';
import 'features/projects/presentation/project_home_screen.dart';
import 'features/settings/providers/settings_provider.dart';
import 'features/settings/settings_screen.dart';
import 'features/splash/splash_screen.dart';
import 'features/templates/presentation/template_browser.dart';
import 'l10n/app_localizations.dart';

final routerProvider = Provider<GoRouter>((ref) {
  // Phase B.7: gate the /cloud route behind the experimental feature
  // flag so users don't see a non-functional cloud screen. The flag
  // can be toggled in Settings > Experimental.
  //
  // The router must NOT watch the flag: recreating a GoRouter on every
  // toggle reset navigation to /splash mid-session (the toggle lives
  // on the Settings route). Instead the route is always registered and
  // a redirect reads the flag at navigation time.
  return GoRouter(
    initialLocation: '/splash',
    debugLogDiagnostics: true,
    redirect: (context, state) {
      if (state.uri.path == '/cloud' &&
          !ref.read(settingsProvider).experimentalCloudSync) {
        return '/';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        name: 'splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/onboarding',
        name: 'onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/',
        name: 'home',
        builder: (context, state) => _studioSurface(const ProjectHomeScreen()),
      ),
      GoRoute(
        path: '/photo-ai-settings',
        name: 'photo-ai-settings',
        builder: (_, __) => const PhotoAiSettingsScreen(),
      ),
      GoRoute(
        path: '/photo-lab',
        name: 'photo-lab',
        builder: (_, __) => const PhotoLabScreen(),
        routes: [
          GoRoute(
            path: ':id',
            name: 'photo-editor',
            builder: (_, state) =>
                PhotoEditorScreen(id: state.pathParameters['id']!),
          ),
        ],
      ),
      GoRoute(
        path: '/editor/:projectId',
        name: 'editor',
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          final extra = state.extra;
          return _studioSurface(EditorScreen(
            projectId: projectId,
            initialMedia: extra is List<XFile> ? extra : const [],
          ));
        },
      ),
      GoRoute(
        path: '/export/:projectId',
        name: 'export',
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          return ExportScreen(projectId: projectId);
        },
      ),
      GoRoute(
        path: '/settings',
        name: 'settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/ai-connections',
        name: 'ai-connections',
        builder: (context, state) => const AiConnectionsScreen(),
      ),
      // The /cloud route is registered unconditionally (see the
      // redirect above): the Settings entry point stays hidden until
      // the experimental flag is enabled, and direct navigation with
      // the flag off redirects home.
      GoRoute(
        path: '/cloud',
        name: 'cloud',
        builder: (context, state) => const CloudScreen(),
      ),
      GoRoute(
        path: '/templates',
        name: 'templates',
        builder: (context, state) => const TemplateBrowserScreen(),
      ),
    ],
  );
});

Widget _studioSurface(Widget child) => AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Theme(data: AppTheme.darkTheme, child: child),
    );

class EditorsProApp extends ConsumerStatefulWidget {
  const EditorsProApp({super.key});

  @override
  ConsumerState<EditorsProApp> createState() => _EditorsProAppState();
}

class _EditorsProAppState extends ConsumerState<EditorsProApp> {
  final _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
  String? _lastShownError;

  @override
  void initState() {
    super.initState();
    // Phase E.2: surface `EditorState.lastError` as a global SnackBar.
    // The previous code set `lastError` on every error but never showed
    // it to the user. This listener watches the editor state and shows
    // a SnackBar whenever a new error appears.
    // The actual subscription happens in build() via ref.listen.
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    // Phase E.6: react to the user's theme mode preference.
    final themeMode = ref.watch(
      settingsProvider.select((s) => s.themeModeEnum),
    );

    // Phase E.2: listen for editor errors and show a SnackBar.
    // Using ref.listen so we only react to changes, not on every build.
    ref.listen<EditorState>(editorProvider, (previous, next) {
      if (next.lastError != null && next.lastError != _lastShownError) {
        _lastShownError = next.lastError;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final messenger = _scaffoldMessengerKey.currentState;
          if (messenger == null) return;
          messenger.showSnackBar(
            SnackBar(
              content: Text(next.lastError!),
              backgroundColor: Theme.of(context).colorScheme.error,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
              action: SnackBarAction(
                label: 'Dismiss',
                textColor: Colors.white,
                onPressed: messenger.hideCurrentSnackBar,
              ),
            ),
          );
        });
      } else if (next.lastError == null) {
        // Error was cleared — reset our dedup token.
        _lastShownError = null;
      }
    });

    return MaterialApp.router(
      scaffoldMessengerKey: _scaffoldMessengerKey,
      title: 'EDITORS-PRO',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      // Phase E.7: localization delegates + supported locales.
      // The AppLocalizations class is generated from lib/l10n/*.arb
      // by `flutter gen-l10n` (configured in l10n.yaml).
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('en'),
        Locale('es'),
        Locale('fr'),
        Locale('pt'),
        Locale('hi'),
        Locale('zh'),
      ],
      routerConfig: router,
    );
  }
}
