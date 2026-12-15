import 'package:flutter/material.dart';
import '../screens/now_playing_screen.dart';
import '../services/theme_color_service.dart';
import '../state/music_player_state.dart';
import 'cached_artwork_image.dart';

class MiniPlayerBar extends StatelessWidget {
  final MusicPlayerState state;

  const MiniPlayerBar({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: Listenable.merge([state, ThemeColorService()]),
        builder: (context, _) {
          final song = state.currentSong;
          if (song == null) return const SizedBox.shrink();

          final p = ThemeColorService().palette;

          final duration = state.durationSeconds > 0
              ? state.durationSeconds
              : (song.durationSeconds > 0 ? song.durationSeconds : 180);

          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: GestureDetector(
              onHorizontalDragEnd: (details) {
                if (details.primaryVelocity == null) return;
                if (details.primaryVelocity! < -250) {
                  state.next();
                } else if (details.primaryVelocity! > 250) {
                  state.previous();
                }
              },
              onTap: () {
                Navigator.of(context).push(
                  PageRouteBuilder(
                    pageBuilder: (_, animation, __) => NowPlayingScreen(state: state),
                    transitionsBuilder: (_, animation, __, child) {
                      return SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 1),
                          end: Offset.zero,
                        ).animate(
                          CurvedAnimation(
                            parent: animation,
                            curve: Curves.easeOutCubic,
                          ),
                        ),
                        child: child,
                      );
                    },
                    transitionDuration: const Duration(milliseconds: 240),
                  ),
                );
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Stack(
                  children: [
                    Container(
                      height: 62,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Colors.white.withOpacity(p.isDark ? 0.09 : 0.14),
                          width: 1.0,
                        ),
                      ),
                      child: Row(
                        children: [
                          // Concentric square artwork (outer 16, pad ~8 -> inner 8)
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: Colors.white.withOpacity(0.10),
                                width: 1.0,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: CachedArtworkImage(
                                url: song.coverUrl,
                                width: 42,
                                height: 42,
                                cacheWidth: 120,
                                cacheHeight: 120,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(color: Colors.white12),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          // Title & Up Next / Artist
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  song.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: p.textPrimary,
                                    letterSpacing: -0.1,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  state.upNextSong != null
                                      ? 'Up next: ${state.upNextSong!.title}'
                                      : song.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: p.textSecondary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          // Tactile Cyan Play/Pause circle
                          GestureDetector(
                            onTap: state.togglePlayPause,
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: p.primary,
                              ),
                              child: Icon(
                                state.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                            ),
                          ),
                          // Next button (40x40 hit area)
                          IconButton(
                            icon: Icon(Icons.skip_next_rounded, color: p.textPrimary, size: 22),
                            onPressed: state.next,
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 2.5,
                      child: Container(
                        color: Colors.white.withOpacity(0.08),
                        alignment: Alignment.centerLeft,
                        child: ValueListenableBuilder<int>(
                          valueListenable: state.positionNotifier,
                          builder: (context, posSec, _) {
                            final progress = (posSec / duration).clamp(0.0, 1.0);
                            return FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: progress,
                              child: Container(color: p.primary),
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
