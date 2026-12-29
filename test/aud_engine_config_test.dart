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

    test('streamConfigFor() hands the buses, maps and devices on', () {
      const config = AudEngineConfig(
        outputBuses: [2, 1],
        inputBuses: [1, 1],
        outputDeviceId: 'out',
        inputDeviceId: 'in',
      );
      expect(config.outputWidths, [2, 1]);
      expect(config.inputWidths, [1, 1]);
      final output = config.streamConfig;
      expect(output.outputDeviceId, 'out');
      expect(output.outputBuses, [2, 1]);
      expect(output.outputMap, AudChannelMap.stacked(const [2, 1]));
      expect(output.inputDeviceId, isNull);
      expect(output.inputBuses, isNull);
      expect(output.inputMap, isNull);

      final moved = AudChannelMap.consecutive(const [2, 1]);
      final duplex = config.streamConfigFor(
        input: true,
        inputDeviceId: 'other',
        outputMap: moved,
      );
      expect(duplex.outputDeviceId, isNull);
      expect(duplex.inputDeviceId, 'other');
      expect(duplex.outputMap, moved);
      expect(duplex.inputBuses, [1, 1]);
      expect(duplex.inputMap, AudChannelMap.consecutive(const [1, 1]));
    });

    test('without buses the stream has no map', () {
      const config = AudEngineConfig(inputChannels: 1);
      expect(config.outputWidths, [2]);
      expect(config.inputWidths, [1]);
      expect(const AudEngineConfig().inputWidths, isEmpty);
      final stream = config.streamConfigFor(
        input: true,
        outputMap: AudChannelMap.stacked(const [2]),
        inputMap: AudChannelMap.stacked(const [1]),
      );
      expect(stream.outputBuses, isNull);
      expect(stream.outputMap, isNull);
      expect(stream.inputBuses, isNull);
      expect(stream.inputMap, isNull);
    });

    test('refuses a map without buses', () {
      final map = AudChannelMap.stacked(const [2]);
      expect(
        () => AudEngineConfig(outputMap: map),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => AudEngineConfig(inputMap: map),
        throwsA(isA<AssertionError>()),
      );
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
      expect(config.outputBuses, isNull);
      expect(config.inputBuses, isNull);
      expect(config.outputDeviceId, isNull);
      expect(config.inputDeviceId, isNull);
    });
  });
}
