// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.
import 'package:aud_audio/aud_audio.dart';
import 'package:test/test.dart';

void main() {
  group('AudEngineConfig', () {
    test('streamConfig is an output that holds a new format', () {
      const config = AudEngineConfig(
        outputChannels: 1,
        sampleRate: 44100,
        bufferFrames: 192,
        maxFrames: 256,
        performanceMode: AudIoPerformanceMode.powerSaving,
      );
      final stream = config.streamConfig;
      expect(stream.direction, AudIoDirection.output);
      expect(stream.outputChannels, 1);
      expect(stream.sampleRate, 44100);
      expect(stream.bufferFrames, 192);
      expect(stream.maxFrames, 256);
      expect(stream.performanceMode, AudIoPerformanceMode.powerSaving);
      expect(stream.followFormat, isFalse);
    });

    test('streamConfigFor(input: true) is a duplex that goes on', () {
      const config = AudEngineConfig(
        outputChannels: 2,
        inputChannels: 1,
        sampleRate: 48000,
        bufferFrames: 192,
        maxFrames: 256,
      );
      expect(config.streamConfig.inputChannels, 0);
      expect(config.streamConfig.startPosition, 0);
      final stream = config.streamConfigFor(input: true, startPosition: 96000);
      expect(stream.direction, AudIoDirection.duplex);
      expect(stream.outputChannels, 2);
      expect(stream.inputChannels, 1);
      expect(stream.sampleRate, 48000);
      expect(stream.bufferFrames, 192);
      expect(stream.maxFrames, 256);
      expect(stream.startPosition, 96000);
      expect(stream.followFormat, isFalse);
    });

    test('defaults to the platform, stereo and the device rate', () {
      const config = AudEngineConfig();
      expect(config.backend, AudIoBackend.platform);
      expect(config.outputChannels, 2);
      expect(config.inputChannels, 0);
      expect(config.measurement, isFalse);
      expect(config.sampleRate, 0);
      expect(config.listen, isTrue);
      expect(config.recoveryTimeout, Duration.zero);
      expect(config.cacheBudget, isNull);
    });
  });
}
