import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../../core/theme/studio_tokens.dart';
import '../../../data/models/project_model.dart';

/// Adaptive, media-first project library. Real decoded thumbnails are used
/// whenever available; a generic icon is only a fallback, never a fake render.
class MediaAssetGrid extends StatelessWidget {
  const MediaAssetGrid({
    required this.assets,
    required this.onAddToTimeline,
    super.key,
  });

  final List<MediaAssetModel> assets;
  final ValueChanged<MediaAssetModel> onAddToTimeline;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 560
            ? 3
            : constraints.maxWidth < 250
                ? 1
                : 2;
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 10,
            mainAxisSpacing: 12,
            childAspectRatio: 0.88,
          ),
          itemCount: assets.length,
          itemBuilder: (context, index) {
            final asset = assets[index];
            return _MediaAssetTile(
              key: ValueKey('media-asset-${asset.id}'),
              asset: asset,
              onTap: () => onAddToTimeline(asset),
            );
          },
        );
      },
    );
  }
}

class _MediaAssetTile extends StatelessWidget {
  const _MediaAssetTile({required this.asset, required this.onTap, super.key});

  final MediaAssetModel asset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final extension = p.extension(asset.fileName).replaceFirst('.', '');
    final missing = !File(asset.filePath).existsSync();
    final details = <String>[
      if (asset.width != null && asset.height != null)
        '${asset.width}×${asset.height}',
      if (extension.isNotEmpty) extension.toUpperCase(),
      if (missing) 'Missing — tap to relink',
    ].join(' · ');

    return Semantics(
      button: true,
      label: missing
          ? 'Relink missing media ${asset.fileName}'
          : 'Add ${asset.fileName} to timeline',
      child: Material(
        color: StudioColors.surface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _AssetThumbnail(asset: asset),
                    if (asset.durationMs != null)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 2,
                            ),
                            child: Text(
                              _durationLabel(asset.durationMs!),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                fontFeatures: StudioText.tabular,
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: missing
                              ? StudioColors.error.withValues(alpha: 0.9)
                              : StudioColors.control.withValues(alpha: 0.9),
                          shape: BoxShape.circle,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            missing ? Icons.link_off : Icons.add,
                            size: 14,
                            color: missing ? Colors.white : StudioColors.canvas,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      asset.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: StudioColors.textPrimary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: StudioColors.textSecondary,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AssetThumbnail extends StatelessWidget {
  const _AssetThumbnail({required this.asset});

  final MediaAssetModel asset;

  @override
  Widget build(BuildContext context) {
    final path = asset.mediaType == MediaType.image
        ? asset.filePath
        : asset.thumbnailPath;
    if (path != null && path.isNotEmpty) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        cacheWidth: 480,
        cacheHeight: 360,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, __, ___) => _FallbackIcon(asset: asset),
      );
    }
    return _FallbackIcon(asset: asset);
  }
}

class _FallbackIcon extends StatelessWidget {
  const _FallbackIcon({required this.asset});

  final MediaAssetModel asset;

  @override
  Widget build(BuildContext context) {
    final icon = switch (asset.mediaType) {
      MediaType.video => Icons.movie_outlined,
      MediaType.audio => Icons.audio_file_outlined,
      MediaType.image => Icons.image_outlined,
    };
    return ColoredBox(
      color: StudioColors.elevated,
      child: Center(
        child: Icon(icon, size: 30, color: StudioColors.textSecondary),
      ),
    );
  }
}

String _durationLabel(int milliseconds) {
  final seconds = (milliseconds / 1000).round();
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final remainder = seconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}';
  }
  return '$minutes:${remainder.toString().padLeft(2, '0')}';
}
