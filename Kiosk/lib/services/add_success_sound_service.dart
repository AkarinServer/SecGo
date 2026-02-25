import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

abstract class AddSuccessSoundBackend {
  Future<void> playAsset(String assetPath);
  Future<void> dispose();
}

class AudioplayersAddSuccessSoundBackend implements AddSuccessSoundBackend {
  final AudioPlayer _player = AudioPlayer();

  @override
  Future<void> playAsset(String assetPath) async {
    await _player.stop();
    await _player.play(AssetSource(assetPath));
  }

  @override
  Future<void> dispose() => _player.dispose();
}

class AddSuccessSoundService {
  final AddSuccessSoundBackend _backend;
  final String _assetPath;

  AddSuccessSoundService({
    required AddSuccessSoundBackend backend,
    required String assetPath,
  }) : _backend = backend,
       _assetPath = assetPath;

  factory AddSuccessSoundService.withDefaultBackend() {
    return AddSuccessSoundService(
      backend: AudioplayersAddSuccessSoundBackend(),
      assetPath: 'audio/add_success.mp3',
    );
  }

  Future<void> play() async {
    try {
      await _backend.playAsset(_assetPath);
    } catch (e) {
      debugPrint('Add success sound playback failed: $e');
    }
  }

  Future<void> dispose() => _backend.dispose();
}
