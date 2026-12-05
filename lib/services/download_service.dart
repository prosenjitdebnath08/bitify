import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/music_models.dart';
import 'youtube_service.dart';

enum DownloadStatus { idle, downloading, done, failed }

class DownloadEntry {
  final Song song;
  DownloadStatus status;
  double progress; // 0.0 – 1.0
  int receivedBytes;
  int totalBytes;
  String? localAudioPath;
  String? localVideoPath;
  String? localCoverPath;
  String? errorMessage;

  DownloadEntry({
    required this.song,
    this.status = DownloadStatus.downloading,
    this.progress = 0.0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.localAudioPath,
    this.localVideoPath,
    this.localCoverPath,
    this.errorMessage,
  });

  bool get isOfflineReady {
    if (status != DownloadStatus.done || localAudioPath == null || localAudioPath!.isEmpty) {
      return false;
    }
    try {
      final f = File(localAudioPath!);
      return f.existsSync() && f.lengthSync() > 0;
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'song': song.toJson(),
      'status': status.name,
      'receivedBytes': receivedBytes,
      'totalBytes': totalBytes,
      'localAudioPath': localAudioPath,
      'localVideoPath': localVideoPath,
      'localCoverPath': localCoverPath,
    };
  }

  factory DownloadEntry.fromJson(Map<String, dynamic> json) {
    final songMap = json['song'] as Map<String, dynamic>? ?? json;
    final song = Song.fromJson(Map<String, dynamic>.from(songMap));
    return DownloadEntry(
      song: song,
      status: DownloadStatus.done,
      progress: 1.0,
      receivedBytes: (json['receivedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      localAudioPath: json['localAudioPath']?.toString(),
      localVideoPath: json['localVideoPath']?.toString(),
      localCoverPath: json['localCoverPath']?.toString(),
    );
  }
}

/// Persistent real-file download manager for Bitify offline audio & artwork vault.
class DownloadService extends ChangeNotifier {
  static final DownloadService _instance = DownloadService._internal();
  factory DownloadService() => _instance;

  static const String _prefKeyV3 = 'bitify_downloaded_songs_v3';
  static const int _maxConcurrentDownloads = 2;

  /// Optional test hook to override storage directory in unit tests.
  @visibleForTesting
  static Future<Directory> Function()? directoryOverride;

  /// Optional test hook to override HTTP client in unit tests.
  @visibleForTesting
  static http.Client Function()? httpClientFactory;

  DownloadService._internal() {
    _loadFuture = _loadFromPrefs();
  }

  /// songId -> DownloadEntry
  final Map<String, DownloadEntry> _entries = {};

  /// coverUrl -> localCoverPath index for offline image rendering across screens
  final Map<String, String> _coverPathByUrl = {};

  /// Queued download jobs to keep concurrency bounded
  final Queue<({Song song, VoidCallback? onComplete})> _pendingQueue = Queue();
  int _activeDownloads = 0;
  Future<void>? _loadFuture;
  bool _clearedByUser = false;

  List<DownloadEntry> get all => _entries.values.toList();

  List<DownloadEntry> get downloaded =>
      _entries.values.where((e) => e.status == DownloadStatus.done).toList();

  List<Song> get downloadedSongs => downloaded.map((e) => e.song).toList();

  List<DownloadEntry> get downloading =>
      _entries.values.where((e) => e.status == DownloadStatus.downloading).toList();

  List<DownloadEntry> get failed =>
      _entries.values.where((e) => e.status == DownloadStatus.failed).toList();

  bool isDownloaded(String songId) =>
      _entries[songId]?.status == DownloadStatus.done &&
      getLocalAudioPath(songId) != null;

  bool isDownloading(String songId) =>
      _entries[songId]?.status == DownloadStatus.downloading;

  bool isFailed(String songId) =>
      _entries[songId]?.status == DownloadStatus.failed;

  double progress(String songId) => _entries[songId]?.progress ?? 0.0;

  DownloadEntry? entryFor(String songId) => _entries[songId];

  int get totalStorageBytes {
    int sum = 0;
    for (final e in downloaded) {
      if (e.totalBytes > 0) {
        sum += e.totalBytes;
      } else if (e.localAudioPath != null) {
        try {
          final f = File(e.localAudioPath!);
          if (f.existsSync()) sum += f.lengthSync();
        } catch (_) {}
      }
    }
    return sum;
  }

  String? getLocalAudioPath(String songId) {
    final p = _entries[songId]?.localAudioPath;
    if (p == null || p.isEmpty) return null;
    try {
      final f = File(p);
      if (f.existsSync() && f.lengthSync() > 0) return p;
    } catch (_) {}
    return null;
  }

  String? getLocalVideoPath(String songId) {
    final p = _entries[songId]?.localVideoPath;
    if (p == null || p.isEmpty) return null;
    try {
      final f = File(p);
      if (f.existsSync() && f.lengthSync() > 0) return p;
    } catch (_) {}
    return null;
  }

  String? getLocalCoverPath(String songId) {
    final p = _entries[songId]?.localCoverPath;
    if (p == null || p.isEmpty) return null;
    try {
      final f = File(p);
      if (f.existsSync() && f.lengthSync() > 0) return p;
    } catch (_) {}
    return null;
  }

  String? getLocalCoverPathForUrl(String url) {
    final p = _coverPathByUrl[url.trim()];
    if (p == null || p.isEmpty) return null;
    try {
      final f = File(p);
      if (f.existsSync() && f.lengthSync() > 0) return p;
    } catch (_) {}
    return null;
  }

  Song? getDownloadedSongById(String songId) {
    final e = _entries[songId];
    if (e != null && e.status == DownloadStatus.done) return e.song;
    return null;
  }

  String _sanitizeId(String id) {
    final clean = id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return clean.isEmpty ? 'track_${DateTime.now().millisecondsSinceEpoch}' : clean;
  }

  Future<Directory> _getDownloadsRoot() async {
    final baseDir = directoryOverride != null
        ? await directoryOverride!()
        : await getApplicationDocumentsDirectory();
    final root = Directory('${baseDir.path}/bitify_downloads');
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  Future<void> ensureLoaded() => _loadFuture ??= _loadFromPrefs();

  Future<void> reloadForTest() {
    _clearedByUser = false;
    _entries.clear();
    _coverPathByUrl.clear();
    _loadFuture = _loadFromPrefs();
    return _loadFuture!;
  }

  Future<void> _loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_clearedByUser) return;
      final savedJson = prefs.getString(_prefKeyV3);
      if (savedJson != null && savedJson.isNotEmpty) {
        final List<dynamic> list = jsonDecode(savedJson);
        for (final item in list) {
          final entry = DownloadEntry.fromJson(Map<String, dynamic>.from(item as Map));
          // Preserve any active/new in-memory entries started before prefs load finished
          if (!_entries.containsKey(entry.song.id) && entry.isOfflineReady) {
            _entries[entry.song.id] = entry;
            if (entry.localCoverPath != null &&
                entry.song.coverUrl.trim().isNotEmpty &&
                File(entry.localCoverPath!).existsSync()) {
              _coverPathByUrl[entry.song.coverUrl.trim()] = entry.localCoverPath!;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('DownloadService._loadFromPrefs error: $e');
    }
    notifyListeners();
  }

  Future<void> _saveToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = downloaded.map((e) => e.toJson()).toList();
      await prefs.setString(_prefKeyV3, jsonEncode(list));
    } catch (e) {
      debugPrint('DownloadService._saveToPrefs error: $e');
    }
  }

  /// Start real download (audio stream + local cover + optional compact YouTube video).
  void startDownload(Song song, {VoidCallback? onComplete}) {
    if (isDownloaded(song.id) || isDownloading(song.id)) return;

    final entry = DownloadEntry(
      song: song,
      status: DownloadStatus.downloading,
      progress: 0.02,
      errorMessage: null,
    );
    _entries[song.id] = entry;
    notifyListeners();

    _pendingQueue.add((song: song, onComplete: onComplete));
    _pumpQueue();
  }

  void retryDownload(Song song, {VoidCallback? onComplete}) {
    _entries.remove(song.id);
    startDownload(song, onComplete: onComplete);
  }

  void _pumpQueue() {
    while (_activeDownloads < _maxConcurrentDownloads && _pendingQueue.isNotEmpty) {
      final job = _pendingQueue.removeFirst();
      final entry = _entries[job.song.id];
      if (entry == null || entry.status != DownloadStatus.downloading) continue;
      _activeDownloads++;
      unawaited(
        _executeDownload(entry, onComplete: job.onComplete).whenComplete(() {
          _activeDownloads--;
          _pumpQueue();
        }),
      );
    }
  }

  String _inferAudioExtension(String url, String? mimeType) {
    final mime = (mimeType ?? '').toLowerCase();
    final lowerUrl = url.toLowerCase();
    if (mime.contains('webm') || lowerUrl.contains('.webm')) return 'webm';
    if (mime.contains('ogg') || lowerUrl.contains('.ogg')) return 'ogg';
    if (mime.contains('mp3') || mime.contains('mpeg') || lowerUrl.contains('.mp3')) return 'mp3';
    if (mime.contains('mp4') ||
        mime.contains('aac') ||
        lowerUrl.contains('.m4a') ||
        lowerUrl.contains('.mp4')) {
      return 'm4a';
    }
    return 'm4a';
  }

  Future<void> _executeDownload(DownloadEntry entry, {VoidCallback? onComplete}) async {
    final song = entry.song;
    final safeId = _sanitizeId(song.id);
    int lastNotifyMs = 0;

    void throttledNotify([bool force = false]) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (force || now - lastNotifyMs >= 180) {
        lastNotifyMs = now;
        notifyListeners();
      }
    }

    try {
      final root = await _getDownloadsRoot();
      final audioDir = Directory('${root.path}/audio');
      final videoDir = Directory('${root.path}/video');
      final coverDir = Directory('${root.path}/covers');
      await Future.wait([
        audioDir.create(recursive: true),
        videoDir.create(recursive: true),
        coverDir.create(recursive: true),
      ]);

      // 1. Check if song already points to a local file
      final ytId = YouTubeService.extractVideoId(song);
      String? audioLocalPath;
      String? videoLocalPath;
      int audioSize = 0;
      int videoSize = 0;

      if (ytId != null) {
        final info = await YouTubeService.resolveDirectStreamInfo(ytId);
        if (info == null) {
          throw Exception('Could not resolve YouTube stream (check internet connection).');
        }
        final ext = _inferAudioExtension(info.audioUrl, info.audioMime);
        final audioFile = File('${audioDir.path}/$safeId.$ext');
        final hasCompactVideo = info.compactVideoUrl != null && info.compactVideoUrl!.isNotEmpty;

        final okAudio = await YouTubeService.downloadChunkedStreamToFile(
          info.audioUrl,
          info.userAgent,
          audioFile,
          onProgress: (received, total) {
            entry.receivedBytes = received;
            if (total != null && total > 0) {
              entry.totalBytes = total;
              final audioWeight = hasCompactVideo ? 0.55 : 0.92;
              entry.progress = (0.05 + (received / total) * audioWeight).clamp(0.05, 0.95);
            } else {
              entry.progress = (entry.progress + 0.03).clamp(0.05, 0.80);
            }
            throttledNotify();
          },
        );
        if (!okAudio || !await audioFile.exists()) {
          throw Exception('YouTube audio download failed.');
        }
        audioLocalPath = audioFile.path;
        audioSize = await audioFile.length();

        // Also cache compact MP4 video so inline 16:9 YouTube player works offline too
        if (hasCompactVideo) {
          final videoFile = File('${videoDir.path}/$safeId.mp4');
          final okVideo = await YouTubeService.downloadChunkedStreamToFile(
            info.compactVideoUrl!,
            info.userAgent,
            videoFile,
            onProgress: (received, total) {
              entry.receivedBytes = audioSize + received;
              if (total != null && total > 0) {
                entry.totalBytes = audioSize + total;
                entry.progress = (0.60 + (received / total) * 0.35).clamp(0.60, 0.95);
              }
              throttledNotify();
            },
          );
          if (okVideo && await videoFile.exists()) {
            videoLocalPath = videoFile.path;
            videoSize = await videoFile.length();
          }
        }
      } else {
        final rawUrl = song.audioUrl?.trim() ?? '';
        if (rawUrl.isEmpty || rawUrl.startsWith('yt://')) {
          throw Exception('No downloadable audio URL available.');
        }
        if (!rawUrl.startsWith('http://') && !rawUrl.startsWith('https://')) {
          final existing = File(rawUrl.startsWith('file://') ? rawUrl.substring(7) : rawUrl);
          if (await existing.exists()) {
            audioLocalPath = existing.path;
            audioSize = await existing.length();
          } else {
            throw Exception('Local audio source file not found.');
          }
        } else {
          final ext = _inferAudioExtension(rawUrl, null);
          final audioFile = File('${audioDir.path}/$safeId.$ext');
          final downloadedSize = await _downloadHttpFile(
            rawUrl,
            audioFile,
            onProgress: (received, total) {
              entry.receivedBytes = received;
              if (total != null && total > 0) {
                entry.totalBytes = total;
                entry.progress = (0.05 + (received / total) * 0.88).clamp(0.05, 0.93);
              } else {
                entry.progress = (entry.progress + 0.04).clamp(0.05, 0.85);
              }
              throttledNotify();
            },
          );
          if (downloadedSize <= 1024 || !await audioFile.exists()) {
            throw Exception('Audio download failed or returned empty file.');
          }
          audioLocalPath = audioFile.path;
          audioSize = downloadedSize;
        }
      }

      // Guard in case user deleted while download was in flight
      if (!_entries.containsKey(song.id)) {
        _deleteFileQuietly(audioLocalPath);
        _deleteFileQuietly(videoLocalPath);
        return;
      }

      // 2. Download artwork cover locally for offline display
      String? coverLocalPath;
      final coverUrl = song.coverUrl.trim();
      if (coverUrl.startsWith('http://') || coverUrl.startsWith('https://')) {
        final coverFile = File('${coverDir.path}/$safeId.jpg');
        final bytes = await _downloadHttpFile(coverUrl, coverFile, minBytes: 128);
        if (bytes > 128 && await coverFile.exists()) {
          coverLocalPath = coverFile.path;
          _coverPathByUrl[coverUrl] = coverLocalPath;
        }
      } else if (coverUrl.isNotEmpty) {
        final f = File(coverUrl.startsWith('file://') ? coverUrl.substring(7) : coverUrl);
        if (await f.exists()) {
          coverLocalPath = f.path;
        }
      }

      entry.localAudioPath = audioLocalPath;
      entry.localVideoPath = videoLocalPath;
      entry.localCoverPath = coverLocalPath;
      entry.totalBytes = audioSize + videoSize;
      entry.receivedBytes = entry.totalBytes;
      entry.progress = 1.0;
      entry.status = DownloadStatus.done;
      entry.errorMessage = null;

      await _saveToPrefs();
      throttledNotify(true);
      try {
        onComplete?.call();
      } catch (_) {}
    } catch (e) {
      debugPrint('DownloadService error for ${song.title}: $e');
      if (_entries.containsKey(song.id)) {
        entry.status = DownloadStatus.failed;
        entry.errorMessage = e.toString();
        throttledNotify(true);
      }
    }
  }

  Future<int> _downloadHttpFile(
    String url,
    File destFile, {
    int minBytes = 1024,
    void Function(int received, int? total)? onProgress,
  }) async {
    final client = httpClientFactory != null ? httpClientFactory!() : http.Client();
    final tempFile = File('${destFile.path}.part');
    IOSink? sink;
    try {
      await destFile.parent.create(recursive: true);
      if (await tempFile.exists()) await tempFile.delete();

      final req = http.Request('GET', Uri.parse(url));
      req.headers['User-Agent'] =
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Bitify/1.0';
      final res = await client.send(req).timeout(const Duration(seconds: 20));
      if (res.statusCode >= 400) {
        throw HttpException('HTTP ${res.statusCode} downloading $url');
      }

      final total = res.contentLength;
      int received = 0;
      sink = tempFile.openWrite();

      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (received <= minBytes) {
        if (await tempFile.exists()) await tempFile.delete();
        return 0;
      }

      if (await destFile.exists()) await destFile.delete();
      await tempFile.rename(destFile.path);
      return received;
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
      return 0;
    } finally {
      client.close();
    }
  }

  void _deleteFileQuietly(String? path) {
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// Remove a song and its local files from downloaded offline vault.
  void deleteSong(String songId) {
    final removed = _entries.remove(songId);
    if (removed != null) {
      _deleteFileQuietly(removed.localAudioPath);
      _deleteFileQuietly(removed.localVideoPath);
      _deleteFileQuietly(removed.localCoverPath);
      _coverPathByUrl.remove(removed.song.coverUrl.trim());
    }
    _saveToPrefs();
    notifyListeners();
  }

  /// Clear all offline downloads and local cached media files.
  void clearAll() {
    _clearedByUser = true;
    for (final entry in _entries.values) {
      _deleteFileQuietly(entry.localAudioPath);
      _deleteFileQuietly(entry.localVideoPath);
      _deleteFileQuietly(entry.localCoverPath);
    }
    _entries.clear();
    _coverPathByUrl.clear();
    _pendingQueue.clear();
    _saveToPrefs();
    notifyListeners();
  }
}
