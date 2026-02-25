import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/add_success_sound_service.dart';

class _FakeBackend implements AddSuccessSoundBackend {
  int playCount = 0;
  bool throwOnPlay = false;
  bool disposed = false;

  @override
  Future<void> playAsset(String assetPath) async {
    if (throwOnPlay) {
      throw Exception('play failed');
    }
    playCount++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  test('plays configured asset every time', () async {
    final backend = _FakeBackend();
    final service = AddSuccessSoundService(
      backend: backend,
      assetPath: 'assets/audio/add_success.mp3',
    );

    await service.play();
    await service.play();

    expect(backend.playCount, 2);
  });

  test('swallows playback errors and remains usable', () async {
    final backend = _FakeBackend()..throwOnPlay = true;
    final service = AddSuccessSoundService(
      backend: backend,
      assetPath: 'assets/audio/add_success.mp3',
    );

    await expectLater(service.play(), completes);
  });

  test('disposes backend', () async {
    final backend = _FakeBackend();
    final service = AddSuccessSoundService(
      backend: backend,
      assetPath: 'assets/audio/add_success.mp3',
    );

    await service.dispose();

    expect(backend.disposed, isTrue);
  });
}
