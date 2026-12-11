import 'dart:convert';
import 'dart:io';

import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/widgets/media_asset_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// 1x1 transparent PNG.
const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

void main() {
  late Directory directory;
  late File imageFile;

  setUp(() async {
    directory =
        await Directory.systemTemp.createTemp('editors-pro-media-grid-');
    imageFile = File('${directory.path}/frame.png');
    await imageFile.writeAsBytes(base64Decode(_pngBase64));
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Widget app(
    List<MediaAssetModel> assets,
    ValueChanged<MediaAssetModel> onTap, {
    double width = 393,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: width,
          height: 500,
          child: MediaAssetGrid(assets: assets, onAddToTimeline: onTap),
        ),
      ),
    );
  }

  testWidgets('shows real thumbnails, duration and resolution on phone width',
      (tester) async {
    MediaAssetModel? tapped;
    final assets = [
      MediaAssetModel(
        id: 'video-1',
        filePath: '${directory.path}/clip.mp4',
        fileName: 'Beach shoot.mp4',
        mediaType: MediaType.video,
        durationMs: 754000,
        width: 3840,
        height: 2160,
        thumbnailPath: imageFile.path,
      ),
      MediaAssetModel(
        id: 'image-1',
        filePath: imageFile.path,
        fileName: 'Cover.png',
        mediaType: MediaType.image,
        width: 1200,
        height: 900,
      ),
    ];

    await tester.pumpWidget(app(assets, (asset) => tapped = asset));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Beach shoot.mp4'), findsOneWidget);
    expect(find.text('12:34'), findsOneWidget);
    expect(find.textContaining('3840×2160'), findsOneWidget);
    expect(find.text('Cover.png'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);

    await tester.tap(find.text('Beach shoot.mp4'));
    expect(tapped?.id, 'video-1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('uses an honest icon fallback when a video has no thumbnail',
      (tester) async {
    const assets = [
      MediaAssetModel(
        id: 'video-2',
        filePath: '/tmp/not-decoded-yet.mp4',
        fileName: 'Pending.mp4',
        mediaType: MediaType.video,
        durationMs: 42000,
      ),
    ];

    await tester.pumpWidget(app(assets, (_) {}));
    await tester.pump();

    expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
    expect(find.byIcon(Icons.link_off), findsOneWidget);
    expect(find.textContaining('Missing — tap to relink'), findsOneWidget);
    expect(find.text('0:42'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('audio tiles identify the file instead of faking a picture',
      (tester) async {
    const assets = [
      MediaAssetModel(
        id: 'audio-1',
        filePath: '/tmp/voice.mp3',
        fileName: 'Voice note.mp3',
        mediaType: MediaType.audio,
        durationMs: 65000,
      ),
    ];

    await tester.pumpWidget(app(assets, (_) {}, width: 320));
    await tester.pump();

    expect(find.byIcon(Icons.audio_file_outlined), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.textContaining('MP3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
