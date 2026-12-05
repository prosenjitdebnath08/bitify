import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bitify/models/music_models.dart';
import 'package:bitify/services/download_service.dart';
import 'package:bitify/state/music_player_state.dart';

class _MockAudioHttpClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final isCover = request.url.path.endsWith('.jpg');
    final bytes = isCover
        ? List<int>.filled(512, 0xAB)
        : List<int>.filled(4096, 0x5A);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([bytes]),
      200,
      contentLength: bytes.length,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<MethodCall> recordedAudioCalls = [];
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('bitify_offline_test_');
    DownloadService.directoryOverride = () async => tempDir;
    DownloadService.httpClientFactory = () => _MockAudioHttpClient();

    final Map<String, MockStreamHandlerEventSink?> playerSinks = {};
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('xyz.luan/audioplayers.global/events'),
      MockStreamHandler.inline(onListen: (_, __) {}),
    );
    messenger.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers'), (call) async {
      recordedAudioCalls.add(call);
      final args = call.arguments;
      if (args is Map && args['playerId'] != null) {
        final pid = args['playerId'].toString();
        if (!playerSinks.containsKey(pid)) {
          playerSinks[pid] = null;
          messenger.setMockStreamHandler(
            EventChannel('xyz.luan/audioplayers/events/$pid'),
            MockStreamHandler.inline(onListen: (_, sink) {
              playerSinks[pid] = sink;
            }),
          );
        }
        if (call.method == 'setSourceUrl') {
          scheduleMicrotask(() {
            playerSinks[pid]?.success({'event': 'audio.onPrepared', 'value': true});
          });
        }
      }
      return null;
    });
    for (final channelName in [
      'xyz.luan/audioplayers.global',
      'com.bitify.bitify/audio_dsp',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(channelName), (call) async {
        return null;
      });
    }
  });

  tearDownAll(() async {
    DownloadService.directoryOverride = null;
    DownloadService.httpClientFactory = null;
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('Real Offline Vault & Offline Playback Tests', () {
    test('Downloads audio and cover to disk, reloads cleanly, and deletes files', () async {
      SharedPreferences.setMockInitialValues({});
      final ds = DownloadService();
      await ds.ensureLoaded();
      ds.clearAll();

      const song = Song(
        id: 'offline_dl_1',
        title: 'Offline Anthem',
        artist: 'Bitify Artist',
        album: 'Offline Album',
        durationSeconds: 185,
        coverUrl: 'https://cdn.example.com/cover.jpg',
        audioUrl: 'https://cdn.example.com/track.m4a',
        source: MusicSource.spotify,
      );

      final completer = Completer<void>();
      ds.startDownload(song, onComplete: () {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          final e = ds.entryFor(song.id);
          fail('Download timed out: status=${e?.status}, rec=${e?.receivedBytes}, err=${e?.errorMessage}');
        },
      );

      expect(ds.isDownloaded(song.id), isTrue);
      final audioPath = ds.getLocalAudioPath(song.id);
      final coverPath = ds.getLocalCoverPath(song.id);
      expect(audioPath, isNotNull);
      expect(coverPath, isNotNull);
      expect(File(audioPath!).existsSync(), isTrue);
      expect(File(coverPath!).existsSync(), isTrue);
      expect(ds.getLocalCoverPathForUrl(song.coverUrl), coverPath);

      // Reload from SharedPreferences and verify disk backing survives
      await ds.reloadForTest();
      expect(ds.isDownloaded(song.id), isTrue);
      expect(ds.getLocalAudioPath(song.id), audioPath);

      // Delete removes both index entry and physical files
      ds.deleteSong(song.id);
      expect(ds.isDownloaded(song.id), isFalse);
      expect(File(audioPath).existsSync(), isFalse);
      expect(File(coverPath).existsSync(), isFalse);
    });

    test('Offline playback uses local DeviceFileSource and blocks uncached streams cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final ds = DownloadService();
      await ds.ensureLoaded();
      ds.clearAll();
      recordedAudioCalls.clear();

      const savedSong = Song(
        id: 'offline_play_1',
        title: 'Saved Song',
        artist: 'Offline Band',
        album: 'Vault',
        durationSeconds: 180,
        coverUrl: '',
        audioUrl: 'https://cdn.example.com/saved.m4a',
        source: MusicSource.jiosaavn,
      );
      const uncachedSong = Song(
        id: 'online_only_2',
        title: 'Online Only Song',
        artist: 'Remote Band',
        album: 'Cloud',
        durationSeconds: 200,
        coverUrl: '',
        audioUrl: 'https://cdn.example.com/remote.m4a',
        source: MusicSource.spotify,
      );
      const savedSong2 = Song(
        id: 'offline_play_3',
        title: 'Second Saved Song',
        artist: 'Offline Band',
        album: 'Vault',
        durationSeconds: 190,
        coverUrl: '',
        audioUrl: 'https://cdn.example.com/saved2.m4a',
        source: MusicSource.jiosaavn,
      );

      final c1 = Completer<void>();
      final c2 = Completer<void>();
      ds.startDownload(savedSong, onComplete: () {
        if (!c1.isCompleted) c1.complete();
      });
      ds.startDownload(savedSong2, onComplete: () {
        if (!c2.isCompleted) c2.complete();
      });
      await Future.wait([c1.future, c2.future]).timeout(const Duration(seconds: 5));

      final state = MusicPlayerState();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      MusicPlayerState.connectivityOverride = () async => false;
      state.isOfflineNotifier.value = true;

      // 1. Playing downloaded song offline invokes setSourceUrl with local path (isLocal: true)
      await state.playSong(
        savedSong,
        newQueue: [savedSong, uncachedSong, savedSong2],
      );

      final localSourceCall = recordedAudioCalls.lastWhere(
        (c) => c.method == 'setSourceUrl',
      );
      final args = Map<String, dynamic>.from(localSourceCall.arguments as Map);
      expect(args['url'], ds.getLocalAudioPath(savedSong.id));
      expect(args['isLocal'], isTrue);
      expect(state.playbackErrorNotifier.value, isNull);

      // 2. Advancing next() while offline skips online_only_2 and jumps to offline_play_3
      state.next();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(state.currentSong?.id, savedSong2.id);

      // 3. Explicitly tapping an uncached remote track while offline shows friendly error cleanly
      await state.playSong(uncachedSong);
      expect(state.isPlaying, isFalse);
      expect(state.playbackErrorNotifier.value, contains('Offline'));

      MusicPlayerState.connectivityOverride = null;
      ds.clearAll();
      state.dispose();
    });
  });
}
