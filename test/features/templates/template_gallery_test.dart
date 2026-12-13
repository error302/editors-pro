import 'package:editors_pro/features/templates/presentation/template_browser.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  testWidgets('templates fill shots in order and keep them on cancellation',
      (tester) async {
    tester.view.physicalSize = const Size(430, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final calls = <(bool, int)>[];
    await tester.pumpWidget(ProviderScope(overrides: [
      templateGalleryProvider.overrideWithValue(({
        bool photosOnly = false,
        bool multiple = true,
        int limit = 20,
        Future<List<XFile>> Function()? gallery,
        Future<List<XFile>> Function()? documents,
      }) async {
        calls.add((multiple, limit));
        return multiple ? [XFile('/one.jpg'), XFile('/two.mp4')] : <XFile>[];
      }),
    ], child: const MaterialApp(home: TemplateBrowserScreen())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Social Intro').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Choose from Gallery'));
    await tester.tap(find.text('Choose from Gallery'));
    await tester.pumpAndSettle();
    expect(find.text('one.jpg'), findsOneWidget);
    expect(find.text('two.mp4'), findsOneWidget);
    await tester.ensureVisible(find.text('one.jpg'));
    await tester.tap(find.text('one.jpg'));
    await tester.pumpAndSettle();
    expect(find.text('one.jpg'), findsOneWidget);
    expect(calls, [(true, 3), (false, 1)]);
  });
}
