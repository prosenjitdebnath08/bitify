import 'dart:io';
import 'package:flutter/material.dart';
import '../services/download_service.dart';

/// Performance-tuned artwork widget that prefers locally saved offline cover
/// images when present, decodes images at bounded pixel dimensions, prevents
/// rebuild flicker with [gaplessPlayback], and softly fades in on first load.
class CachedArtworkImage extends StatelessWidget {
  final String url;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final int? cacheHeight;
  final BoxFit fit;
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;

  const CachedArtworkImage({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.cacheWidth,
    this.cacheHeight,
    this.fit = BoxFit.cover,
    this.errorBuilder,
  });

  Widget _fallback(BuildContext context, Object err, StackTrace? st) {
    return errorBuilder?.call(context, err, st) ??
        Container(
          width: width,
          height: height,
          color: Colors.white12,
          child: const Icon(Icons.music_note_rounded, color: Colors.white38),
        );
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return _fallback(context, 'Empty image URL', null);
    }

    // 1. Direct local file path or file:// URI
    if (trimmed.startsWith('/') || trimmed.startsWith('file://')) {
      final filePath = trimmed.startsWith('file://') ? trimmed.substring(7) : trimmed;
      final file = File(filePath);
      if (file.existsSync()) {
        return Image.file(
          file,
          width: width,
          height: height,
          fit: fit,
          cacheWidth: cacheWidth,
          cacheHeight: cacheHeight,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: _fallback,
        );
      }
    }

    // 2. Offline Vault locally cached artwork for this URL
    final localCover = DownloadService().getLocalCoverPathForUrl(trimmed);
    if (localCover != null) {
      return Image.file(
        File(localCover),
        width: width,
        height: height,
        fit: fit,
        cacheWidth: cacheWidth,
        cacheHeight: cacheHeight,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: _fallback,
      );
    }

    return Image.network(
      trimmed,
      width: width,
      height: height,
      fit: fit,
      cacheWidth: cacheWidth,
      cacheHeight: cacheHeight,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return AnimatedOpacity(
          opacity: frame == null ? 0.0 : 1.0,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          child: child,
        );
      },
      errorBuilder: _fallback,
    );
  }
}
