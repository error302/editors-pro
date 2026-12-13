import 'package:editors_pro/core/services/storage_service.dart';
import 'package:editors_pro/features/export/presentation/export_screen.dart';
import 'package:editors_pro/features/export/providers/export_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/settings/providers/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.editorspro/storage');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('maps supported video extensions to Gallery MIME types', () {
    expect(
      StorageService.videoMimeTypeForPath('/export/clip.MP4'),
      'video/mp4',
    );
    expect(
      StorageService.videoMimeTypeForPath('/export/clip.mov'),
      'video/quicktime',
    );
    expect(
      StorageService.videoMimeTypeForPath('/export/clip.webm'),
      'video/webm',
    );
    expect(
      StorageService.videoMimeTypeForPath('/export/clip.avi'),
      'video/x-msvideo',
    );
    expect(StorageService.videoMimeTypeForPath('/export/clip.gif'), isNull);
  });

  testWidgets('saves completed Android export to MediaStore', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    const filePath = '/tmp/editors-pro-test.mp4';
    MethodCall? saveCall;
    late _CompletedExportNotifier notifier;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      saveCall = call;
      return 'content://media/external/video/42';
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith((ref) => SettingsNotifier(preferences)),
          exportProvider.overrideWith(
              (ref) => notifier = _CompletedExportNotifier(filePath)),
          isAndroidPlatformProvider.overrideWithValue(true),
          currentProjectProvider.overrideWithValue(null),
        ],
        child: const MaterialApp(home: ExportScreen(projectId: 'test')),
      ),
    );

    final saveButton = find.text('Save to Gallery');
    expect(find.text('Remove local copy'), findsNothing);
    await tester.scrollUntilVisible(saveButton.hitTestable(), 100,
        scrollable: find.byType(Scrollable).first);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(saveButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(saveCall?.method, 'saveToMediaStore');
    expect(saveCall?.arguments, {
      'filePath': filePath,
      'displayName': 'editors-pro-test.mp4',
      'mimeType': 'video/mp4',
    });
    expect(find.text('Saved to Gallery'), findsOneWidget);
    expect(find.text('Video saved to Movies/EDITORS-PRO.'), findsOneWidget);
    final removeButton = find.text('Remove local copy');
    await tester.scrollUntilVisible(removeButton.hitTestable(), 160,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(removeButton.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(notifier.discarded, filePath);
    expect(find.text('Saved to Gallery. Local copy removed.'), findsOneWidget);
    expect(find.text('Save to Gallery'), findsNothing);
  });
}

class _CompletedExportNotifier extends ExportNotifier {
  String? discarded;

  _CompletedExportNotifier(String filePath) {
    state = ExportState(progress: 1, outputPath: filePath, managesOutput: true);
  }

  @override
  Future<bool> discardLocalCopy(String expectedPath) async {
    discarded = expectedPath;
    state = const ExportState(progress: 1, localCopyRemoved: true);
    return true;
  }
}
