import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/music_models.dart';

class YoutubeStreamPair {
  final String audioUrl;
  final String? videoUrl;
  final String? userAgent;

  const YoutubeStreamPair({
    required this.audioUrl,
    this.videoUrl,
    this.userAgent,
  });
}

class YoutubeDirectStreamInfo {
  final String audioUrl;
  final String audioMime;
  final String? videoUrl;
  final String? compactVideoUrl;
  final String userAgent;

  const YoutubeDirectStreamInfo({
    required this.audioUrl,
    required this.audioMime,
    this.videoUrl,
    this.compactVideoUrl,
    required this.userAgent,
  });
}

/// Service for fetching real YouTube videos, playlists, and playable streams
/// directly via YouTube's InnerTube API (www.youtube.com, not YouTube Music),
/// with a local loopback Range-proxy so Android MediaPlayer & VideoPlayer
/// can stream YouTube adaptive formats without 403 errors.
class YouTubeService {
  static const String _searchEndpoint =
      'https://www.youtube.com/youtubei/v1/search?prettyPrint=false';
  static const String _visitorEndpoint =
      'https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false';
  static const String _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player?prettyPrint=false';

  static const String _visionOsUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15';
  static const String _iosUa =
      'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
  static const String _androidVrUa =
      'com.google.android.apps.youtube.vr.oculus/1.65.10 '
      '(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';

  static const Duration _streamCacheTtl = Duration(minutes: 45);
  static const Duration _visitorDataTtl = Duration(minutes: 30);
  static const int _maxProxyTargets = 120;

  static final Map<String, ({YoutubeStreamPair pair, DateTime cachedAt, List<String> tokens})>
      _streamCache = {};
  static final Map<String, Future<YoutubeStreamPair?>> _inFlightResolves = {};
  static final Map<String, ({String url, String mimeType, String ua, String videoId})>
      _proxyTargets = {};
  static HttpServer? _proxyServer;
  static int? _proxyPort;
  static int _tokenCounter = 0;
  static String? _cachedVisitorData;
  static DateTime? _visitorDataFetchedAt;

  /// Returns a cached stream pair only when it has not expired and all its
  /// local proxy tokens are still registered.
  static YoutubeStreamPair? _getValidCachedPair(String videoId) {
    final entry = _streamCache[videoId];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.cachedAt) > _streamCacheTtl ||
        entry.tokens.any((t) => !_proxyTargets.containsKey(t))) {
      _streamCache.remove(videoId);
      return null;
    }
    return entry.pair;
  }

  /// Evict any cached proxy stream URLs for [videoId] so the next attempt re-resolves cleanly.
  static void invalidateCache(String videoId) {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) return;
    final removed = _streamCache.remove(cleanId);
    if (removed != null) {
      for (final token in removed.tokens) {
        _proxyTargets.remove(token);
      }
    }
  }

  /// Ensure the local loopback HTTP proxy is running and return its port.
  static Future<int> _ensureProxyServer() async {
    if (_proxyServer != null && _proxyPort != null) {
      return _proxyPort!;
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _proxyServer = server;
    _proxyPort = server.port;
    server.listen(_handleProxyRequest, onError: (e) {
      debugPrint('YouTube proxy server error: $e');
    });
    return server.port;
  }

  static Future<void> _handleProxyRequest(HttpRequest req) async {
    final token = req.uri.queryParameters['token'];
    final target = token != null ? _proxyTargets[token] : null;
    if (target == null) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final bool isHead = req.method.toUpperCase() == 'HEAD';

    // Parse incoming Range header (e.g. "bytes=0-" or "bytes=1024-2047")
    final incomingRange = req.headers.value(HttpHeaders.rangeHeader);
    final bool hasIncomingRange = incomingRange != null && incomingRange.isNotEmpty;
    int start = 0;
    int? requestedEnd;
    if (hasIncomingRange && incomingRange.startsWith('bytes=')) {
      final rangePart = incomingRange.substring(6).split(',').first.trim();
      final parts = rangePart.split('-');
      if (parts.isNotEmpty && parts[0].isNotEmpty) {
        start = int.tryParse(parts[0]) ?? 0;
      }
      if (parts.length > 1 && parts[1].isNotEmpty) {
        requestedEnd = int.tryParse(parts[1]);
      }
    }

    const int chunkSize = 512 * 1024; // 512 KB bounded chunks (YouTube 403s open-ended bytes=0-)
    final client = http.Client();
    bool headersSent = false;

    try {
      int offset = start;
      int? totalSize;

      while (true) {
        final int upperBound = isHead
            ? start
            : (requestedEnd != null
                ? ((offset + chunkSize - 1) < requestedEnd
                    ? (offset + chunkSize - 1)
                    : requestedEnd)
                : (totalSize != null && (offset + chunkSize - 1) >= totalSize
                    ? totalSize - 1
                    : offset + chunkSize - 1));

        if (upperBound < offset) break;

        final upstreamReq = http.Request('GET', Uri.parse(target.url));
        upstreamReq.headers['User-Agent'] = target.ua;
        upstreamReq.headers['Range'] = 'bytes=$offset-$upperBound';

        final upstreamRes = await client.send(upstreamReq).timeout(const Duration(seconds: 12));

        if (upstreamRes.statusCode >= 400) {
          debugPrint(
            'YouTube proxy upstream ${upstreamRes.statusCode} for ${target.mimeType} (bytes=$offset-$upperBound)',
          );
          if (upstreamRes.statusCode == HttpStatus.forbidden ||
              upstreamRes.statusCode == HttpStatus.gone) {
            invalidateCache(target.videoId);
          }
          if (!headersSent) {
            req.response.statusCode = upstreamRes.statusCode;
          }
          break;
        }

        // Parse total size from Content-Range: bytes 0-524287/3456789
        final cr = upstreamRes.headers['content-range'];
        if (cr != null && cr.contains('/')) {
          final totalStr = cr.split('/').last.trim();
          totalSize ??= int.tryParse(totalStr);
        }

        if (!headersSent) {
          headersSent = true;
          final effectiveEnd = requestedEnd ?? (totalSize != null ? totalSize - 1 : null);
          req.response.statusCode =
              (!isHead && hasIncomingRange) ? HttpStatus.partialContent : HttpStatus.ok;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(
            HttpHeaders.contentTypeHeader,
            upstreamRes.headers['content-type'] ?? target.mimeType,
          );
          if (totalSize != null && (isHead || effectiveEnd != null)) {
            final totalToSend = isHead ? totalSize : (effectiveEnd! - start + 1);
            req.response.headers.set(HttpHeaders.contentLengthHeader, '$totalToSend');
            if (!isHead && hasIncomingRange && effectiveEnd != null) {
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-$effectiveEnd/$totalSize',
              );
            }
          }
        }

        if (isHead) {
          await upstreamRes.stream.drain<void>();
          break;
        }

        int bytesInChunk = 0;
        await for (final data in upstreamRes.stream) {
          req.response.add(data);
          bytesInChunk += data.length;
        }

        if (bytesInChunk == 0) break;
        offset += bytesInChunk;

        if (requestedEnd != null && offset > requestedEnd) break;
        if (totalSize != null && offset >= totalSize) break;
      }

      await req.response.flush();
      await req.response.close();
    } catch (e) {
      debugPrint('YouTube proxy stream error: $e');
      try {
        if (!headersSent) {
          req.response.statusCode = HttpStatus.badGateway;
        }
        await req.response.close();
      } catch (_) {}
    } finally {
      client.close();
    }
  }

  static Future<({String proxyUrl, String token})> _registerProxyUrl(
    String remoteUrl,
    String mimeType,
    String ua,
    String videoId,
  ) async {
    final port = await _ensureProxyServer();
    final token = 'yt_${++_tokenCounter}_${DateTime.now().millisecondsSinceEpoch}';
    _proxyTargets[token] = (url: remoteUrl, mimeType: mimeType, ua: ua, videoId: videoId);
    while (_proxyTargets.length > _maxProxyTargets) {
      _proxyTargets.remove(_proxyTargets.keys.first);
    }
    return (
      proxyUrl: 'http://127.0.0.1:$port/yt?token=$token',
      token: token,
    );
  }

  /// Extract raw YouTube video ID from a song ID (`yt_<id>`) or `yt://<id>` URL.
  static String? extractVideoId(Song song) {
    if (song.audioUrl != null && song.audioUrl!.startsWith('yt://')) {
      return song.audioUrl!.substring(5).trim();
    }
    if (song.id.startsWith('yt_')) {
      final raw = song.id.substring(3).trim();
      if (raw.isNotEmpty &&
          !raw.startsWith('mix_') &&
          !raw.startsWith('hits_') &&
          !raw.startsWith('mock_')) {
        return raw;
      }
    }
    return null;
  }

  /// Parse duration text like "3:45" or "1:02:10" into seconds.
  static int _parseDurationText(String? text) {
    if (text == null || text.trim().isEmpty) return 210;
    final parts = text.trim().split(':').map((p) => int.tryParse(p.trim()) ?? 0).toList();
    if (parts.length == 2) {
      return parts[0] * 60 + parts[1];
    } else if (parts.length == 3) {
      return parts[0] * 3600 + parts[1] * 60 + parts[2];
    }
    return 210;
  }

  /// Recursively collect `videoRenderer` maps from YouTube InnerTube search JSON.
  static void _collectVideoRenderers(dynamic node, List<Map<String, dynamic>> out) {
    if (node is Map<String, dynamic>) {
      if (node.containsKey('videoRenderer') && node['videoRenderer'] is Map<String, dynamic>) {
        out.add(node['videoRenderer'] as Map<String, dynamic>);
      } else {
        for (final val in node.values) {
          _collectVideoRenderers(val, out);
        }
      }
    } else if (node is List) {
      for (final item in node) {
        _collectVideoRenderers(item, out);
      }
    }
  }

  /// Parse YouTube InnerTube search JSON body into `Song` objects.
  @visibleForTesting
  static List<Song> parseSearchResponse(String body, {String query = '', int limit = 15}) {
    final List<Song> results = [];
    final Set<String> seen = {};
    final data = jsonDecode(body) as Map<String, dynamic>;
    final renderers = <Map<String, dynamic>>[];
    _collectVideoRenderers(data, renderers);

    for (final v in renderers) {
      if (results.length >= limit) break;
      final vid = v['videoId']?.toString() ?? '';
      if (vid.isEmpty || seen.contains(vid)) continue;

      final titleRuns = v['title']?['runs'] as List?;
      final title = (titleRuns != null && titleRuns.isNotEmpty)
          ? titleRuns.map((r) => r['text']?.toString() ?? '').join().trim()
          : (v['title']?['simpleText']?.toString() ?? '').trim();
      if (title.isEmpty) continue;

      final ownerRuns = (v['ownerText']?['runs'] ?? v['longBylineText']?['runs']) as List?;
      final author = (ownerRuns != null && ownerRuns.isNotEmpty)
          ? ownerRuns.first['text']?.toString().trim() ?? 'YouTube'
          : 'YouTube';

      final lengthText = v['lengthText']?['simpleText']?.toString();
      if (lengthText == null || lengthText.isEmpty) continue;
      final durationSec = _parseDurationText(lengthText);
      if (durationSec < 30 || durationSec > 1800) continue;

      seen.add(vid);
      final coverUrl = 'https://i.ytimg.com/vi/$vid/hqdefault.jpg';

      final checkLower = '$title $author $query'.toLowerCase();
      String lang = 'English';
      String genre = 'Pop / Dance';
      if (checkLower.contains('hindi') ||
          checkLower.contains('bollywood') ||
          checkLower.contains('arijit') ||
          checkLower.contains('pritam') ||
          checkLower.contains('shreya')) {
        lang = 'Hindi';
        genre = 'Bollywood / Romantic';
      } else if (checkLower.contains('bengali') || checkLower.contains('bangla')) {
        lang = 'Bengali';
        genre = 'Bengali / Melodies';
      }

      results.add(
        Song(
          id: 'yt_$vid',
          title: title,
          artist: author,
          album: 'YouTube',
          durationSeconds: durationSec,
          coverUrl: coverUrl,
          audioUrl: 'yt://$vid',
          source: MusicSource.youtube,
          isLossless: false,
          isDolbyAtmos: false,
          language: lang,
          genre: genre,
          lyrics: [
            LyricLine(second: 2, text: '♪ $title ♪'),
            LyricLine(second: 6, text: 'Channel: $author'),
            const LyricLine(second: 12, text: 'Streaming from YouTube'),
          ],
        ),
      );
    }

    return results;
  }

  /// Search real YouTube videos/songs for the given query.
  static Future<List<Song>> searchSongs(String query, {int limit = 15}) async {
    if (query.trim().isEmpty) return [];
    try {
      final res = await http
          .post(
            Uri.parse(_searchEndpoint),
            headers: {
              'Content-Type': 'application/json',
              'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            },
            body: jsonEncode({
              'context': {
                'client': {
                  'clientName': 'WEB',
                  'clientVersion': '2.20241120.01.00',
                  'hl': 'en',
                  'gl': 'IN',
                },
              },
              'query': query.trim(),
            }),
          )
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        return parseSearchResponse(res.body, query: query, limit: limit);
      }
    } catch (e) {
      debugPrint('YouTubeService.searchSongs error: $e');
    }
    return [];
  }

  /// Build real YouTube playlists from YouTube search results.
  static Future<List<Playlist>> searchPlaylists(String query, {int limit = 3}) async {
    final List<Playlist> playlists = [];
    try {
      final songs = await searchSongs('$query songs', limit: 15);
      if (songs.isNotEmpty) {
        playlists.add(
          Playlist(
            id: 'yt_real_${query.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '_')}',
            title: '$query • YouTube Mix',
            description: '${songs.length} Tracks • Live from YouTube',
            coverUrl: songs.first.coverUrl,
            songs: songs,
            source: MusicSource.youtube,
          ),
        );
      }
    } catch (e) {
      debugPrint('YouTubeService.searchPlaylists error: $e');
    }
    return playlists.take(limit).toList();
  }

  static Future<String?> _getVisitorData({bool forceRefresh = false}) async {
    final fetchedAt = _visitorDataFetchedAt;
    final bool stale = fetchedAt == null || DateTime.now().difference(fetchedAt) > _visitorDataTtl;
    if (!forceRefresh && _cachedVisitorData != null && !stale) {
      return _cachedVisitorData;
    }
    try {
      final res = await http
          .post(
            Uri.parse(_visitorEndpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'context': {
                'client': {
                  'clientName': 'VISIONOS',
                  'clientVersion': '0.1',
                  'deviceMake': 'Apple',
                  'deviceModel': 'RealityDevice14,1',
                  'osName': 'visionOS',
                  'osVersion': '1.3.21O771',
                },
              },
            }),
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final fresh = data['responseContext']?['visitorData']?.toString();
        if (fresh != null && fresh.isNotEmpty) {
          _cachedVisitorData = fresh;
          _visitorDataFetchedAt = DateTime.now();
        }
      }
    } catch (e) {
      debugPrint('YouTubeService._getVisitorData error: $e');
    }
    return _cachedVisitorData;
  }

  static Future<Map<String, dynamic>?> _fetchPlayerData({
    required String videoId,
    required String? visitorData,
    required ({
      String ua,
      String headerId,
      String headerVersion,
      Map<String, dynamic> clientFields,
    }) clientConfig,
  }) async {
    final clientPayload = {
      ...clientConfig.clientFields,
      'visitorData': ?visitorData,
    };

    final res = await http
        .post(
          Uri.parse(_playerEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': clientConfig.ua,
            'X-YouTube-Client-Name': clientConfig.headerId,
            'X-YouTube-Client-Version': clientConfig.headerVersion,
            'X-Goog-Visitor-Id': ?visitorData,
          },
          body: jsonEncode({
            'context': {'client': clientPayload},
            'videoId': videoId,
            'contentCheckOk': true,
            'racyCheckOk': true,
          }),
        )
        .timeout(const Duration(seconds: 10));

    if (res.statusCode == 200) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    return null;
  }

  /// Pre-warm stream URLs for an upcoming YouTube track in the background.
  static void prewarmStream(String videoId) {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty ||
        _getValidCachedPair(cleanId) != null ||
        _inFlightResolves.containsKey(cleanId)) {
      return;
    }
    unawaited(resolveStreamUrls(cleanId));
  }

  /// Resolve direct playable audio & video stream URLs (proxied via localhost Range proxy)
  /// using VISIONOS client (unthrottled full-song & video streams) with IOS and ANDROID_VR fallbacks.
  static Future<YoutubeStreamPair?> resolveStreamUrls(String videoId) {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) return Future.value(null);
    final cached = _getValidCachedPair(cleanId);
    if (cached != null) return Future.value(cached);

    final inFlight = _inFlightResolves[cleanId];
    if (inFlight != null) return inFlight;

    final future = _resolveStreamUrlsInternal(cleanId).whenComplete(() {
      _inFlightResolves.remove(cleanId);
    });
    _inFlightResolves[cleanId] = future;
    return future;
  }

  static const _visionOsClient = (
    ua: _visionOsUa,
    headerId: '101',
    headerVersion: '0.1',
    clientFields: {
      'clientName': 'VISIONOS',
      'clientVersion': '0.1',
      'deviceMake': 'Apple',
      'deviceModel': 'RealityDevice14,1',
      'osName': 'visionOS',
      'osVersion': '1.3.21O771',
    },
  );

  static const _iosClient = (
    ua: _iosUa,
    headerId: '5',
    headerVersion: '20.10.4',
    clientFields: {
      'clientName': 'IOS',
      'clientVersion': '20.10.4',
      'deviceMake': 'Apple',
      'deviceModel': 'iPhone16,2',
      'osName': 'iPhone',
      'osVersion': '18.3.2.22D82',
    },
  );

  static const _androidVrClient = (
    ua: _androidVrUa,
    headerId: '28',
    headerVersion: '1.65.10',
    clientFields: {
      'clientName': 'ANDROID_VR',
      'clientVersion': '1.65.10',
      'deviceMake': 'Oculus',
      'deviceModel': 'Quest 3',
      'osName': 'Android',
      'osVersion': '12L',
      'androidSdkVersion': '32',
    },
  );

  /// Resolve direct remote YouTube audio & video URLs + User-Agent for offline downloads or proxy.
  static Future<YoutubeDirectStreamInfo?> resolveDirectStreamInfo(String videoId) async {
    final cleanId = videoId.trim();
    if (cleanId.isEmpty) return null;

    try {
      String? visitorData = await _getVisitorData();
      String usedUa = _visionOsUa;
      Map<String, dynamic>? data = await _fetchPlayerData(
        videoId: cleanId,
        visitorData: visitorData,
        clientConfig: _visionOsClient,
      );

      var streamingData = data?['streamingData'] as Map<String, dynamic>?;
      if (streamingData == null) {
        // Re-fetch a fresh visitorData token and retry VISIONOS once in case the cached token tripped bot checks
        visitorData = await _getVisitorData(forceRefresh: true);
        data = await _fetchPlayerData(
          videoId: cleanId,
          visitorData: visitorData,
          clientConfig: _visionOsClient,
        );
        streamingData = data?['streamingData'] as Map<String, dynamic>?;
      }

      if (streamingData == null) {
        for (final fallback in [_iosClient, _androidVrClient]) {
          usedUa = fallback.ua;
          data = await _fetchPlayerData(
            videoId: cleanId,
            visitorData: visitorData,
            clientConfig: fallback,
          );
          streamingData = data?['streamingData'] as Map<String, dynamic>?;
          if (streamingData != null) break;
        }
      }
      if (streamingData == null) return null;

      final adaptive = (streamingData['adaptiveFormats'] as List?) ?? [];
      final progressive = (streamingData['formats'] as List?) ?? [];

      // Pick best audio/mp4 (AAC) stream from adaptiveFormats, falling back to muxed formats
      String? bestAudioUrl;
      String audioMime = 'audio/mp4';
      int bestAudioBitrate = -1;
      for (final f in [...adaptive, ...progressive]) {
        final mime = (f['mimeType']?.toString() ?? '').toLowerCase();
        final url = f['url']?.toString();
        if (url == null || url.isEmpty) continue;
        if (mime.startsWith('audio/')) {
          final bitrate = int.tryParse(f['bitrate']?.toString() ?? '0') ?? 0;
          final bonus = mime.startsWith('audio/mp4') ? 1000000 : 0;
          if (bitrate + bonus > bestAudioBitrate) {
            bestAudioBitrate = bitrate + bonus;
            bestAudioUrl = url;
            audioMime = mime.split(';').first.trim();
          }
        }
      }
      if (bestAudioUrl == null && progressive.isNotEmpty) {
        for (final f in progressive) {
          final mime = (f['mimeType']?.toString() ?? '').toLowerCase();
          final url = f['url']?.toString();
          if (url != null && url.isNotEmpty) {
            bestAudioUrl = url;
            audioMime = mime.split(';').first.trim();
            if (audioMime.isEmpty) audioMime = 'video/mp4';
            break;
          }
        }
      }

      // Pick H.264 (avc1) video/mp4 <= 720p for streaming & <= 480p compact for offline storage
      String? bestVideoUrl;
      int bestVideoScore = -1;
      String? compactVideoUrl;
      int bestCompactScore = -1;
      for (final f in adaptive) {
        final mime = (f['mimeType']?.toString() ?? '').toLowerCase();
        final url = f['url']?.toString();
        final height = int.tryParse(f['height']?.toString() ?? '0') ?? 0;
        if (url != null && url.isNotEmpty && mime.startsWith('video/mp4') && height <= 720) {
          final isAvc1 = mime.contains('avc1') ? 1000 : 0;
          if (height + isAvc1 > bestVideoScore) {
            bestVideoScore = height + isAvc1;
            bestVideoUrl = url;
          }
          if (height <= 480 && (height + isAvc1 > bestCompactScore)) {
            bestCompactScore = height + isAvc1;
            compactVideoUrl = url;
          }
        }
      }

      if (bestAudioUrl != null && bestAudioUrl.isNotEmpty) {
        return YoutubeDirectStreamInfo(
          audioUrl: bestAudioUrl,
          audioMime: audioMime,
          videoUrl: bestVideoUrl,
          compactVideoUrl: compactVideoUrl ?? bestVideoUrl,
          userAgent: usedUa,
        );
      }
    } catch (e) {
      debugPrint('YouTubeService.resolveDirectStreamInfo error ($cleanId): $e');
    }
    return null;
  }

  /// Download a YouTube `googlevideo.com` URL to [destFile] in bounded 512 KB Range chunks.
  static Future<bool> downloadChunkedStreamToFile(
    String remoteUrl,
    String userAgent,
    File destFile, {
    void Function(int received, int? total)? onProgress,
  }) async {
    const int chunkSize = 512 * 1024;
    final tempFile = File('${destFile.path}.part');
    final client = http.Client();
    IOSink? sink;

    try {
      await destFile.parent.create(recursive: true);
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      sink = tempFile.openWrite();

      int offset = 0;
      int? totalSize;

      while (true) {
        final int upperBound = (totalSize != null && (offset + chunkSize - 1) >= totalSize)
            ? totalSize - 1
            : offset + chunkSize - 1;
        if (upperBound < offset) break;

        final req = http.Request('GET', Uri.parse(remoteUrl));
        req.headers['User-Agent'] = userAgent;
        req.headers['Range'] = 'bytes=$offset-$upperBound';

        final res = await client.send(req).timeout(const Duration(seconds: 15));
        if (res.statusCode >= 400) {
          throw HttpException('YouTube chunk download HTTP ${res.statusCode}');
        }

        final cr = res.headers['content-range'];
        if (cr != null && cr.contains('/')) {
          final totalStr = cr.split('/').last.trim();
          totalSize ??= int.tryParse(totalStr);
        }

        int bytesInChunk = 0;
        await for (final chunk in res.stream) {
          sink.add(chunk);
          bytesInChunk += chunk.length;
          offset += chunk.length;
          onProgress?.call(offset, totalSize);
        }

        if (bytesInChunk == 0) break;
        if (totalSize != null && offset >= totalSize) break;
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (offset <= 1024) {
        if (await tempFile.exists()) await tempFile.delete();
        return false;
      }

      if (await destFile.exists()) {
        await destFile.delete();
      }
      await tempFile.rename(destFile.path);
      return true;
    } catch (e) {
      debugPrint('YouTubeService.downloadChunkedStreamToFile error: $e');
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
      return false;
    } finally {
      client.close();
    }
  }

  static Future<YoutubeStreamPair?> _resolveStreamUrlsInternal(String videoId) async {
    if (videoId.isEmpty) return null;
    final existing = _getValidCachedPair(videoId);
    if (existing != null) return existing;

    try {
      final info = await resolveDirectStreamInfo(videoId);
      if (info == null) return null;

      final tokens = <String>[];
      final audioReg = await _registerProxyUrl(
        info.audioUrl,
        info.audioMime,
        info.userAgent,
        videoId,
      );
      tokens.add(audioReg.token);

      String? proxiedVideo;
      if (info.videoUrl != null && info.videoUrl!.isNotEmpty) {
        final videoReg = await _registerProxyUrl(
          info.videoUrl!,
          'video/mp4',
          info.userAgent,
          videoId,
        );
        proxiedVideo = videoReg.proxyUrl;
        tokens.add(videoReg.token);
      }

      final pair = YoutubeStreamPair(
        audioUrl: audioReg.proxyUrl,
        videoUrl: proxiedVideo,
        userAgent: info.userAgent,
      );
      _streamCache[videoId] = (
        pair: pair,
        cachedAt: DateTime.now(),
        tokens: tokens,
      );
      return pair;
    } catch (e) {
      debugPrint('YouTubeService.resolveStreamUrls error ($videoId): $e');
    }
    return null;
  }
}
