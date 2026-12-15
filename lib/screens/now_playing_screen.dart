import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import '../models/music_models.dart';
import '../services/download_service.dart';
import '../services/spotify_algorithm_service.dart';
import '../services/theme_color_service.dart';
import '../state/music_player_state.dart';
import '../widgets/cached_artwork_image.dart';
import '../widgets/neumorphic_box.dart';
import 'equalizer_screen.dart';

class NowPlayingScreen extends StatefulWidget {
  final MusicPlayerState state;

  const NowPlayingScreen({super.key, required this.state});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _rotationController;
  bool _isDraggingSeek = false;
  double _dragSeekValue = 0.0;
  bool _showPlaylist = false;
  bool _preferVinylForYoutube = false;
  final ValueNotifier<VideoPlayerController?> _videoControllerNotifier =
      ValueNotifier<VideoPlayerController?>(null);
  VideoPlayerController? get _videoController => _videoControllerNotifier.value;
  String? _activeVideoUrl;
  int _videoSyncGeneration = 0;
  bool _isSyncSeekingVideo = false;
  int _lastVideoSeekAtMs = 0;

  @override
  void initState() {
    super.initState();
    _rotationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 22),
    );
    if (widget.state.isPlaying) {
      _rotationController.repeat();
    }
    widget.state.addListener(_onPlayerStateChanged);
    widget.state.positionMsNotifier.addListener(_onAudioPositionChanged);
    _syncVideoController();
  }

  void _onPlayerStateChanged() {
    if (!mounted) return;
    if (widget.state.isPlaying) {
      if (!_rotationController.isAnimating) {
        _rotationController.repeat();
      }
    } else {
      if (_rotationController.isAnimating) {
        _rotationController.stop();
      }
    }
    _syncVideoController();
  }

  void _onAudioPositionChanged() {
    if (!mounted) return;
    _alignVideoWithAudio();
  }

  void _alignVideoWithAudio() {
    final vc = _videoController;
    if (vc == null || !vc.value.isInitialized) return;

    final audioMs = widget.state.positionMsNotifier.value;
    final shouldBePlaying =
        widget.state.isPlaying && (widget.state.isAudioReadyForVideo || audioMs > 0);
    final videoMs = vc.value.position.inMilliseconds;
    final driftMs = (audioMs - videoMs).abs();

    if (shouldBePlaying && !vc.value.isPlaying) {
      if (driftMs > 300) {
        _seekVideoTo(vc, audioMs);
      }
      vc.play();
    } else if (!shouldBePlaying && vc.value.isPlaying) {
      vc.pause();
    }

    if (driftMs > 600) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final bool isLargeJump = driftMs > 1500;
      if (!_isSyncSeekingVideo && (isLargeJump || nowMs - _lastVideoSeekAtMs > 1200)) {
        _seekVideoTo(vc, audioMs);
      }
    }
  }

  void _seekVideoTo(VideoPlayerController vc, int targetMs) {
    _isSyncSeekingVideo = true;
    _lastVideoSeekAtMs = DateTime.now().millisecondsSinceEpoch;
    vc.seekTo(Duration(milliseconds: targetMs.clamp(0, 1 << 30))).whenComplete(() {
      _isSyncSeekingVideo = false;
    });
  }

  Future<void> _syncVideoController() async {
    final song = widget.state.currentSong;
    final videoUrl = (song != null && song.source == MusicSource.youtube)
        ? widget.state.currentYoutubeVideoUrl
        : null;

    if (videoUrl == null || videoUrl.isEmpty) {
      if (_videoController != null || _activeVideoUrl != null) {
        _videoSyncGeneration++;
        final old = _videoController;
        _videoControllerNotifier.value = null;
        _activeVideoUrl = null;
        await old?.dispose();
        if (mounted) setState(() {});
      }
      return;
    }

    if (_activeVideoUrl != videoUrl) {
      final syncGen = ++_videoSyncGeneration;
      _activeVideoUrl = videoUrl;
      final old = _videoController;
      _videoControllerNotifier.value = null;
      await old?.dispose();

      try {
        final controller = videoUrl.startsWith('file://')
            ? VideoPlayerController.file(
                File(videoUrl.substring(7)),
                videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
              )
            : VideoPlayerController.networkUrl(
                Uri.parse(videoUrl),
                videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
              );
        await controller.initialize();
        if (!mounted || _activeVideoUrl != videoUrl || syncGen != _videoSyncGeneration) {
          await controller.dispose();
          return;
        }
        await controller.setVolume(0.0);
        final initialTargetMs = widget.state.positionMsNotifier.value;
        if (initialTargetMs > 150) {
          await controller.seekTo(Duration(milliseconds: initialTargetMs));
          final afterSeekMs = widget.state.positionMsNotifier.value;
          if ((afterSeekMs - initialTargetMs).abs() > 400) {
            await controller.seekTo(Duration(milliseconds: afterSeekMs));
          }
        }
        if (widget.state.isPlaying &&
            (widget.state.isAudioReadyForVideo || widget.state.positionMsNotifier.value > 0)) {
          await controller.play();
        }
        if (!mounted || syncGen != _videoSyncGeneration) {
          await controller.dispose();
          return;
        }
        _videoControllerNotifier.value = controller;
        if (mounted) setState(() {});
      } catch (e) {
        debugPrint('YouTube VideoPlayer init error: $e');
      }
    } else {
      _alignVideoWithAudio();
    }
  }

  @override
  void didUpdateWidget(covariant NowPlayingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onPlayerStateChanged);
      oldWidget.state.positionMsNotifier.removeListener(_onAudioPositionChanged);
      widget.state.addListener(_onPlayerStateChanged);
      widget.state.positionMsNotifier.addListener(_onAudioPositionChanged);
    }
    _onPlayerStateChanged();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onPlayerStateChanged);
    widget.state.positionMsNotifier.removeListener(_onAudioPositionChanged);
    _rotationController.dispose();
    final old = _videoController;
    _videoControllerNotifier.value = null;
    _videoControllerNotifier.dispose();
    old?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.state,
        ThemeColorService(),
        DownloadService(),
        _videoControllerNotifier,
      ]),
      builder: (context, _) {
        final song = widget.state.currentSong;
        if (song == null) {
          return const Scaffold(body: Center(child: Text('No track playing')));
        }

        final p = ThemeColorService().palette;
        final size = MediaQuery.of(context).size;

        final duration = widget.state.durationSeconds > 0
            ? widget.state.durationSeconds
            : (song.durationSeconds > 0 ? song.durationSeconds : 200);

        return Scaffold(
          backgroundColor: p.background,
          body: AnimatedContainer(
            duration: const Duration(milliseconds: 500),
            curve: Curves.easeInOut,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.55],
                colors: [
                  Color.lerp(p.background, p.accent, p.isDark ? 0.16 : 0.12) ?? p.background,
                  p.background,
                ],
              ),
            ),
            child: SafeArea(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragEnd: (details) {
                  if (details.primaryVelocity == null) return;
                  if (details.primaryVelocity! < -120 && !_showPlaylist) {
                    setState(() => _showPlaylist = true);
                  } else if (details.primaryVelocity! > 120 && _showPlaylist) {
                    setState(() => _showPlaylist = false);
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      // 1. Top Studio Header Bar
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _studioCircleButton(
                            icon: Icons.keyboard_arrow_down_rounded,
                            iconSize: 24,
                            p: p,
                            onTap: () => Navigator.pop(context),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: p.surface,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: Colors.white.withOpacity(p.isDark ? 0.09 : 0.14),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: p.primary,
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  song.source == MusicSource.youtube && !_preferVinylForYoutube
                                      ? 'YOUTUBE • SYNCED'
                                      : '${song.source.displayName.toUpperCase()} • STUDIO',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.7,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Row(
                            children: [
                              _studioCircleButton(
                                icon: _showPlaylist
                                    ? Icons.play_circle_outline_rounded
                                    : Icons.queue_music_rounded,
                                iconSize: 20,
                                iconColor: _showPlaylist ? p.primary : p.textPrimary,
                                p: p,
                                onTap: () => setState(() => _showPlaylist = !_showPlaylist),
                              ),
                              const SizedBox(width: 8),
                              _studioCircleButton(
                                icon: Icons.tune_rounded,
                                iconSize: 19,
                                p: p,
                                onTap: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => EqualizerScreen(state: widget.state),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ],
                      ),

                      // 2. Centered Full-Width Studio Stage (Video, Vinyl, or Queue)
                      Expanded(
                        child: _showPlaylist
                            ? Padding(
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                child: _buildPlaylistQueue(song, p),
                              )
                            : LayoutBuilder(
                                builder: (context, constraints) {
                                  final hasToggle = song.source == MusicSource.youtube;
                                  final maxMediaH =
                                      (constraints.maxHeight - (hasToggle ? 46 : 8))
                                          .clamp(120.0, double.infinity);
                                  final videoBoxW = math.min(
                                    constraints.maxWidth,
                                    (maxMediaH - 14) * (16 / 9),
                                  );
                                  final diskSize = math
                                      .min(constraints.maxWidth * 0.65, maxMediaH)
                                      .clamp(120.0, 265.0);

                                  return Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      if (hasToggle && !_preferVinylForYoutube) ...[
                                        SizedBox(
                                          width: videoBoxW,
                                          child: _buildYoutubeRectangleBox(song, p, size),
                                        ),
                                        const SizedBox(height: 12),
                                        _buildStageTogglePill(
                                          label: 'Switch to Audio Vinyl View',
                                          p: p,
                                          onTap: () => setState(() => _preferVinylForYoutube = true),
                                        ),
                                      ] else ...[
                                        _buildVinylTurntable(song, p, size, diskSizeOverride: diskSize),
                                        if (hasToggle) ...[
                                          const SizedBox(height: 12),
                                          _buildStageTogglePill(
                                            label: 'Switch to Video Stage',
                                            p: p,
                                            onTap: () => setState(() => _preferVinylForYoutube = false),
                                          ),
                                        ],
                                      ],
                                    ],
                                  );
                                },
                              ),
                      ),

                      // 3. Editorial Track Metadata + 40x40 Action Buttons
                      _buildTrackMetadataAndActions(song, p),
                      const SizedBox(height: 12),

                      // 4. Tactile Seekbar + Tabular Timers + Up-Next Badge
                      _buildBottomSeekBar(song, p, duration),
                      const SizedBox(height: 10),

                      // 5. Ergonomic Transport Controls Row
                      _buildBottomTransportRow(p),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// YouTube 16:9 Rectangle Box replacing the rotary disc when playing YouTube songs
  /// YouTube 16:9 Stage Box (Concentric Radius: outer 20, pad 6 -> inner 14)
  Widget _buildYoutubeRectangleBox(Song song, SongColorPalette p, Size size) {
    final hasVideo = _videoController != null && _videoController!.value.isInitialized;

    return RepaintBoundary(
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: p.surface,
          border: Border.all(
            color: Colors.white.withOpacity(p.isDark ? 0.09 : 0.14),
            width: 1.0,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (hasVideo)
                  FittedBox(
                    fit: BoxFit.cover,
                    child: SizedBox(
                      width: _videoController!.value.size.width,
                      height: _videoController!.value.size.height,
                      child: VideoPlayer(_videoController!),
                    ),
                  )
                else
                  CachedArtworkImage(
                    url: song.coverUrl,
                    cacheWidth: 720,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      color: Colors.black87,
                      child: const Center(
                        child: Icon(Icons.play_circle_fill_rounded, color: Color(0xFFFF0000), size: 54),
                      ),
                    ),
                  ),

                // Subtle vignette
                Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withOpacity(0.28),
                        Colors.transparent,
                        Colors.black.withOpacity(0.45),
                      ],
                    ),
                  ),
                ),

                // Top-left HD VIDEO pill badge
                Positioned(
                  top: 10,
                  left: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDC2626),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Text(
                      'HD VIDEO',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.7,
                      ),
                    ),
                  ),
                ),

                // Bottom-left Sync status + Bottom-right Fullscreen pill
                Positioned(
                  bottom: 10,
                  left: 10,
                  child: Text(
                    hasVideo ? 'A/V Sync Locked' : 'Buffering Video...',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Positioned(
                  bottom: 8,
                  right: 8,
                  child: GestureDetector(
                    onTap: () => _openFullscreenYoutubePlayer(context),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.62),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white.withOpacity(0.22), width: 1),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fullscreen_rounded, color: Colors.white, size: 16),
                          SizedBox(width: 4),
                          Text(
                            'FULLSCREEN',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _studioCircleButton({
    required IconData icon,
    required SongColorPalette p,
    required VoidCallback onTap,
    double size = 40,
    double iconSize = 20,
    Color? iconColor,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: p.surface,
          border: Border.all(
            color: Colors.white.withOpacity(p.isDark ? 0.09 : 0.14),
          ),
        ),
        child: Icon(icon, size: iconSize, color: iconColor ?? p.textPrimary),
      ),
    );
  }

  Widget _buildStageTogglePill({
    required String label,
    required SongColorPalette p,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withOpacity(p.isDark ? 0.09 : 0.14)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: p.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildTrackMetadataAndActions(Song song, SongColorPalette p) {
    final isLiked = widget.state.isSongLiked(song.id);
    final ds = DownloadService();
    final isDownloaded = ds.isDownloaded(song.id);
    final isDownloading = ds.isDownloading(song.id);
    final isFailed = ds.isFailed(song.id);

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                song.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: p.textPrimary,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '${song.artist} • ${song.album}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: p.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        _studioCircleButton(
          icon: isDownloaded
              ? Icons.download_done_rounded
              : (isDownloading
                  ? Icons.downloading_rounded
                  : (isFailed ? Icons.error_outline_rounded : Icons.download_rounded)),
          iconColor: isDownloaded
              ? const Color(0xFF10B981)
              : (isFailed ? Colors.redAccent : (isDownloading ? p.primary : p.textPrimary)),
          p: p,
          onTap: () {
            if (isDownloaded) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('${song.title} is saved offline'),
                  action: SnackBarAction(
                    label: 'Delete',
                    textColor: const Color(0xFFEF4444),
                    onPressed: () => DownloadService().deleteSong(song.id),
                  ),
                ),
              );
            } else if (isDownloading) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Downloading audio for offline playback...')),
              );
            } else {
              if (isFailed) {
                DownloadService().retryDownload(song);
              } else {
                DownloadService().startDownload(song);
              }
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Downloading ${song.title}...'),
                  duration: const Duration(seconds: 2),
                ),
              );
            }
          },
        ),
        const SizedBox(width: 8),
        _studioCircleButton(
          icon: Icons.playlist_add_rounded,
          p: p,
          onTap: () => _showAddToPlaylistBottomSheet(context, song, p),
        ),
        const SizedBox(width: 8),
        _studioCircleButton(
          icon: isLiked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          iconColor: isLiked ? const Color(0xFFF43F5E) : p.textPrimary,
          p: p,
          onTap: () => widget.state.toggleLike(song.id),
        ),
      ],
    );
  }

  Widget _buildBottomTransportRow(SongColorPalette p) {
    final isPlaying = widget.state.isPlaying;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton(
          icon: Icon(
            Icons.shuffle_rounded,
            size: 20,
            color: widget.state.isShuffle ? p.primary : p.textSecondary,
          ),
          tooltip: 'Shuffle Mode',
          onPressed: widget.state.toggleShuffle,
        ),
        _studioCircleButton(
          icon: Icons.skip_previous_rounded,
          size: 48,
          iconSize: 26,
          p: p,
          onTap: widget.state.previous,
        ),
        GestureDetector(
          onTap: widget.state.togglePlayPause,
          child: Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.primary,
              boxShadow: [
                BoxShadow(
                  color: p.primary.withOpacity(0.35),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Center(
              child: Padding(
                padding: EdgeInsets.only(left: isPlaying ? 0 : 2),
                child: Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 32,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
        _studioCircleButton(
          icon: Icons.skip_next_rounded,
          size: 48,
          iconSize: 26,
          p: p,
          onTap: widget.state.next,
        ),
        IconButton(
          icon: Icon(
            widget.state.repeatMode == BitifyRepeatMode.one
                ? Icons.repeat_one_rounded
                : Icons.repeat_rounded,
            size: 20,
            color: widget.state.repeatMode != BitifyRepeatMode.off ? p.primary : p.textSecondary,
          ),
          tooltip: 'Repeat Mode',
          onPressed: widget.state.toggleRepeat,
        ),
      ],
    );
  }

  void _openFullscreenYoutubePlayer(BuildContext context) {
    HapticFeedback.lightImpact();
    Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => _FullscreenYoutubeScreen(
          state: widget.state,
          videoControllerListenable: _videoControllerNotifier,
        ),
        transitionsBuilder: (_, animation, __, child) {
          return FadeTransition(opacity: animation, child: child);
        },
        transitionDuration: const Duration(milliseconds: 220),
      ),
    );
  }

  /// Centered Vinyl Turntable for Audio Mode
  Widget _buildVinylTurntable(
    Song song,
    SongColorPalette p,
    Size size, {
    double? diskSizeOverride,
  }) {
    final diskSize = diskSizeOverride ?? (size.width * 0.62).clamp(200.0, 265.0);

    return RepaintBoundary(
      child: Container(
        width: diskSize,
        height: diskSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: p.surface,
          border: Border.all(
            color: Colors.white.withOpacity(p.isDark ? 0.12 : 0.25),
            width: 1.5,
          ),
          boxShadow: [
            BoxShadow(
              color: p.primary.withOpacity(0.18),
              blurRadius: 32,
              spreadRadius: 2,
            ),
          ],
        ),
        padding: const EdgeInsets.all(12),
        child: Container(
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0xFF0A0B0F),
          ),
          padding: const EdgeInsets.all(6),
        child: AnimatedBuilder(
          animation: _rotationController,
          builder: (context, child) {
            return Transform.rotate(
              angle: _rotationController.value * 2 * math.pi,
              child: child,
            );
          },
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Vinyl grooves pattern
              ClipOval(
                child: CachedArtworkImage(
                  url: song.coverUrl,
                  width: double.infinity,
                  height: double.infinity,
                  cacheWidth: 640,
                  cacheHeight: 640,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(color: Colors.black87),
                ),
              ),
              // Center Vinyl Spindle Ring
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: p.surface,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: const [
                    BoxShadow(color: Colors.black54, blurRadius: 6),
                  ],
                ),
                child: Center(
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.black,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  /// Interactive Modal Bottom Sheet to create or add current track to playlist
  void _showAddToPlaylistBottomSheet(BuildContext context, Song song, SongColorPalette p) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (bottomSheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final allPls = widget.state.allPlaylists;
            return Container(
              height: MediaQuery.of(context).size.height * 0.62,
              decoration: BoxDecoration(
                color: p.background,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.5),
                    blurRadius: 30,
                    offset: const Offset(0, -6),
                  ),
                ],
              ),
              child: Column(
                children: [
                  // Drag Handle
                  Container(
                    margin: const EdgeInsets.only(top: 12, bottom: 8),
                    width: 44,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.textSecondary.withOpacity(0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),

                  // Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Add to Playlist',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: p.textPrimary,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${song.title} • ${song.artist}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: p.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        NeumorphicBox(
                          width: 36,
                          height: 36,
                          borderRadius: 18,
                          onTap: () => Navigator.pop(bottomSheetCtx),
                          child: Icon(Icons.close_rounded, size: 18, color: p.textPrimary),
                        ),
                      ],
                    ),
                  ),

                  // "+ Create New Playlist" Action Card
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                    child: GestureDetector(
                      onTap: () => _showCreatePlaylistInlineDialog(context, song, p, () {
                        setModalState(() {});
                      }),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [p.primary.withOpacity(0.22), p.primary.withOpacity(0.08)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: p.primary.withOpacity(0.4), width: 1.2),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: p.primary,
                                boxShadow: [
                                  BoxShadow(
                                    color: p.glow.withOpacity(0.5),
                                    blurRadius: 10,
                                  ),
                                ],
                              ),
                              child: const Icon(Icons.add_rounded, color: Colors.white, size: 22),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Create New Playlist',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Save "${song.title}" to a new collection',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: p.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(Icons.arrow_forward_ios_rounded, size: 14, color: p.primary),
                          ],
                        ),
                      ),
                    ),
                  ),

                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                    child: Row(
                      children: [
                        Text(
                          'YOUR PLAYLISTS',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.0,
                            color: p.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Playlists List
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
                      itemCount: allPls.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, idx) {
                        final pl = allPls[idx];
                        final inPlaylist = widget.state.isSongInPlaylist(pl.id, song.id);

                        return GestureDetector(
                          onTap: () {
                            if (inPlaylist) {
                              widget.state.removeSongFromPlaylist(pl.id, song.id);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Removed "${song.title}" from ${pl.title}'),
                                  duration: const Duration(seconds: 1),
                                ),
                              );
                            } else {
                              widget.state.addSongToPlaylist(pl.id, song);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Added "${song.title}" to ${pl.title}'),
                                  duration: const Duration(seconds: 1),
                                ),
                              );
                            }
                            setModalState(() {});
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: inPlaylist ? p.primary.withOpacity(0.12) : p.surface.withOpacity(0.6),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: inPlaylist ? p.primary.withOpacity(0.4) : Colors.white.withOpacity(0.04),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.network(
                                    pl.coverUrl,
                                    width: 44,
                                    height: 44,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Container(
                                      width: 44,
                                      height: 44,
                                      color: p.surface,
                                      child: Icon(Icons.music_note_rounded, color: p.primary, size: 20),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        pl.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: inPlaylist ? FontWeight.w800 : FontWeight.w600,
                                          color: inPlaylist ? p.primary : p.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${pl.songs.length} Tracks • ${pl.source.displayName}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: p.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  inPlaylist ? Icons.check_circle_rounded : Icons.add_circle_outline_rounded,
                                  color: inPlaylist ? p.primary : p.textSecondary,
                                  size: 22,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Create new playlist prompt
  void _showCreatePlaylistInlineDialog(
    BuildContext context,
    Song song,
    SongColorPalette p,
    VoidCallback onCreated,
  ) {
    final titleCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (dlgCtx) => AlertDialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'New Playlist',
          style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w800, fontSize: 18),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter a title for your playlist. "${song.title}" will be added as the first track.',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: titleCtrl,
              autofocus: true,
              style: TextStyle(color: p.textPrimary),
              decoration: InputDecoration(
                hintText: 'e.g. Late Night Vibes',
                hintStyle: TextStyle(color: p.textSecondary.withOpacity(0.5)),
                filled: true,
                fillColor: p.background,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: p.primary.withOpacity(0.4)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: p.primary, width: 1.5),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlgCtx),
            child: Text('Cancel', style: TextStyle(color: p.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: p.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () {
              final title = titleCtrl.text.trim();
              Navigator.pop(dlgCtx);
              if (title.isNotEmpty) {
                widget.state.createPlaylist(title, initialSong: song);
                onCreated();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Created "$title" & added "${song.title}"!'),
                    duration: const Duration(seconds: 2),
                  ),
                );
              }
            },
            child: const Text('Create', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  /// Compact Full-Width Seekbar with Tabular Numerals & Up-Next Pill
  Widget _buildBottomSeekBar(
    Song song,
    SongColorPalette p,
    int duration,
  ) {
    final upNext = widget.state.upNextSong;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ValueListenableBuilder<int>(
          valueListenable: widget.state.positionNotifier,
          builder: (context, rawPos, _) {
            final currentSeconds = rawPos.clamp(0, duration);
            final progress = (currentSeconds / duration).clamp(0.0, 1.0);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    activeTrackColor: p.primary,
                    inactiveTrackColor: Colors.white.withOpacity(p.isDark ? 0.12 : 0.25),
                    thumbColor: p.primary,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                  ),
                  child: Slider(
                    value: _isDraggingSeek ? _dragSeekValue : progress,
                    onChangeStart: (val) {
                      setState(() {
                        _isDraggingSeek = true;
                        _dragSeekValue = val;
                      });
                    },
                    onChanged: (val) {
                      setState(() {
                        _dragSeekValue = val;
                      });
                    },
                    onChangeEnd: (val) {
                      setState(() {
                        _isDraggingSeek = false;
                      });
                      widget.state.seekTo((val * duration).toInt());
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatTime(currentSeconds),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: p.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Flexible(
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.white.withOpacity(p.isDark ? 0.08 : 0.14),
                            ),
                          ),
                          child: Text(
                            upNext != null
                                ? 'Up Next: ${upNext.title}'
                                : 'Continuous Auto-Queue Active',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      Text(
                        _formatTime(duration),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: p.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  String _formatTime(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Scrollable Playlist Queue shown when user swipes UP on the player
  Widget _buildPlaylistQueue(Song currentSong, SongColorPalette p) {
    final queue = widget.state.queue;
    final cluster = SpotifyAlgorithmService.getPrimaryGenreCluster(currentSong);
    final lang = SpotifyAlgorithmService.normalizeLanguage(currentSong);
    final genreLabel = cluster.replaceAll('_', ' ').toUpperCase();
    final langLabel = lang.toUpperCase();

    return NeumorphicBox(
      borderRadius: 24,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.queue_music_rounded, color: p.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Playlist Queue',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: p.textPrimary,
                      ),
                    ),
                    Text(
                      '${queue.length} Tracks • $langLabel • $genreLabel',
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                        color: Color(0xFF1DB954),
                      ),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                onTap: () => setState(() => _showPlaylist = false),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: p.surface,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.keyboard_arrow_down_rounded, size: 22, color: p.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(color: p.textSecondary.withOpacity(0.15), height: 1),
          const SizedBox(height: 6),
          Expanded(
            child: ListView.builder(
              padding: EdgeInsets.zero,
              itemCount: queue.length,
              itemBuilder: (context, i) {
                final s = queue[i];
                final isCurrent = s.id == currentSong.id;

                return GestureDetector(
                  onTap: () {
                    widget.state.playSong(
                      s,
                      preserveQueueOrder: widget.state.isPlaylistQueue,
                    );
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: isCurrent ? p.primary.withOpacity(0.18) : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      border: isCurrent
                          ? Border.all(color: p.primary.withOpacity(0.4), width: 1)
                          : null,
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: CachedArtworkImage(
                            url: s.coverUrl,
                            width: 38,
                            height: 38,
                            cacheWidth: 100,
                            cacheHeight: 100,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                              width: 38,
                              height: 38,
                              color: Colors.white12,
                              child: const Icon(Icons.music_note, size: 18),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                s.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                                  color: isCurrent ? p.primary : p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                s.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: p.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (isCurrent && widget.state.isPlaying) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 16,
                            color: p.primary,
                          ),
                        ] else ...[
                          Text(
                            s.formattedDuration,
                            style: TextStyle(
                              fontSize: 10,
                              color: p.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Immersive Fullscreen YouTube Player Screen
class _FullscreenYoutubeScreen extends StatefulWidget {
  final MusicPlayerState state;
  final ValueListenable<VideoPlayerController?> videoControllerListenable;

  const _FullscreenYoutubeScreen({
    required this.state,
    required this.videoControllerListenable,
  });

  @override
  State<_FullscreenYoutubeScreen> createState() => _FullscreenYoutubeScreenState();
}

class _FullscreenYoutubeScreenState extends State<_FullscreenYoutubeScreen> {
  bool _showControls = true;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
    super.dispose();
  }

  String _fmt(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: AnimatedBuilder(
        animation: Listenable.merge([
          widget.state,
          ThemeColorService(),
          widget.videoControllerListenable,
        ]),
        builder: (context, _) {
          final song = widget.state.currentSong;
          if (song == null) return const SizedBox.shrink();

          final p = ThemeColorService().palette;
          final vc = widget.videoControllerListenable.value;
          final hasVideo = vc != null && vc.value.isInitialized;
          final duration = widget.state.durationSeconds > 0
              ? widget.state.durationSeconds
              : (song.durationSeconds > 0 ? song.durationSeconds : 200);

          return GestureDetector(
            onTap: () => setState(() => _showControls = !_showControls),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Fullscreen 16:9 Rectangle Video or Artwork
                Center(
                  child: AspectRatio(
                    aspectRatio: hasVideo ? vc.value.aspectRatio : 16 / 9,
                    child: hasVideo
                        ? VideoPlayer(vc)
                        : Image.network(
                            song.coverUrl,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Icon(
                              Icons.play_circle_fill_rounded,
                              color: Color(0xFFFF0000),
                              size: 80,
                            ),
                          ),
                  ),
                ),

                // Controls Overlay
                if (_showControls)
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withOpacity(0.75),
                          Colors.transparent,
                          Colors.black.withOpacity(0.85),
                        ],
                      ),
                    ),
                    child: SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // Top Bar: Title + Exit Fullscreen
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        song.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        song.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.fullscreen_exit_rounded,
                                    color: Colors.white,
                                    size: 28,
                                  ),
                                  tooltip: 'Exit Fullscreen',
                                  onPressed: () => Navigator.pop(context),
                                ),
                              ],
                            ),

                            // Center Transport Controls
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.skip_previous_rounded, color: Colors.white, size: 38),
                                  onPressed: widget.state.previous,
                                ),
                                const SizedBox(width: 24),
                                GestureDetector(
                                  onTap: widget.state.togglePlayPause,
                                  child: Container(
                                    width: 64,
                                    height: 64,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: p.primary.withOpacity(0.9),
                                      boxShadow: [
                                        BoxShadow(color: p.glow, blurRadius: 16),
                                      ],
                                    ),
                                    child: Icon(
                                      widget.state.isPlaying
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      color: Colors.white,
                                      size: 38,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 24),
                                IconButton(
                                  icon: const Icon(Icons.skip_next_rounded, color: Colors.white, size: 38),
                                  onPressed: widget.state.next,
                                ),
                              ],
                            ),

                            // Bottom Seekbar
                            ValueListenableBuilder<int>(
                              valueListenable: widget.state.positionNotifier,
                              builder: (context, rawPos, _) {
                                final pos = rawPos.clamp(0, duration);
                                return Column(
                                  children: [
                                    SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        activeTrackColor: const Color(0xFFFF0000),
                                        inactiveTrackColor: Colors.white24,
                                        thumbColor: Colors.white,
                                        trackHeight: 3.5,
                                      ),
                                      child: Slider(
                                        value: pos.toDouble(),
                                        min: 0,
                                        max: duration.toDouble(),
                                        onChanged: (v) {
                                          widget.state.seekTo(v.round());
                                        },
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 12),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(_fmt(pos), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                          Text(_fmt(duration), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                        ],
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
