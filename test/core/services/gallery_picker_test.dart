import 'package:editors_pro/core/services/gallery_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  // No plugins are loaded: every case uses the injected camera callback.
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  group('captureMedia', () {
    test('returns the captured video from the injected camera', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final captured = XFile('camera-capture.mp4');
      bool? receivedVideo;

      final result = await captureMedia(
        video: true,
        camera: (video) async {
          receivedVideo = video;
          return captured;
        },
      );

      expect(receivedVideo, isTrue);
      expect(result, same(captured));
    });

    test('returns null when the camera is cancelled', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      final result = await captureMedia(camera: (_) async => null);

      expect(result, isNull);
    });

    test('returns null without calling the camera on unsupported platforms',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var called = false;

      final result = await captureMedia(
        camera: (_) async {
          called = true;
          throw UnimplementedError('camera must not be called');
        },
      );

      expect(result, isNull);
      expect(called, isFalse);
    });

    test('surfaces a readable failure when the camera throws', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      await expectLater(
        captureMedia(
          camera: (_) async => throw PlatformException(
            code: 'camera_access_denied',
            message: 'permission denied',
          ),
        ),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('The camera could not be opened'),
              contains('permission denied'),
            ),
          ),
        ),
      );
    });
  });
}
