// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:aud_audio/aud_audio_ffi.dart';
import 'package:test/test.dart';

import 'aud_test_nodes.dart';

void main() {
  const timeout = Duration(seconds: 5);

  AudEngineFfi open({
    double sampleRate = 0,
    int inputChannels = 0,
    int bufferFrames = 0,
    bool manualClock = true,
    int fadeFrames = 0,
    List<AudNodePackage> packages = const [],
  }) {
    final engine = AudEngineFfi(
      config: AudEngineConfig(
        backend: AudIoBackend.nullDevice,
        outputChannels: 1,
        inputChannels: inputChannels,
        sampleRate: sampleRate,
        bufferFrames: bufferFrames,
        maxFrames: 256,
        manualClock: manualClock,
        graphOptions: AudGraphOptions(fadeFrames: fadeFrames),
      ),
      packages: packages,
    );
    addTearDown(engine.dispose);
    return engine;
  }

  /// Builds oscillator -> filter -> output.
  ({AudNode osc, AudNode filter}) build(AudGraph graph) {
    final osc = graph.createNode('aud.graph.oscillator');
    final filter = graph.createNode('aud.graph.filter');
    graph.transaction(
      (tx) => tx
        ..connect(osc, filter)
        ..connect(filter, graph.io),
    );
    graph.setParam(osc, 'frequency', 440);
    graph.setParam(filter, 'cutoff', 2000);
    return (osc: osc, filter: filter);
  }

  /// Plays [frames] in device callbacks of 480 frames on the manual clock.
  Float32List play(AudEngineFfi engine, int frames) {
    final rate = engine.format.sampleRate;
    final out = Float32List(frames);
    var host = AudClock.nowNs();
    for (var done = 0; done < frames; done += 480) {
      final n = min(480, frames - done);
      out.setAll(done, engine.stream.debugProcess(frames: n, hostTimeNs: host));
      host += (n * 1e9 / rate).round();
    }
    return out;
  }

  int risingCrossings(Float32List samples) {
    var count = 0;
    for (var i = 1; i < samples.length; i++) {
      if (samples[i - 1] < 0 && samples[i] >= 0) count++;
    }
    return count;
  }

  double peak(Float32List samples) =>
      samples.fold(0, (a, b) => max(a, b.abs()));

  Future<void> reach(AudEngine engine, AudEngineState state) async {
    if (engine.state == state) return;
    await engine.states.firstWhere((s) => s == state).timeout(timeout);
  }

  Future<AudIoNotification> next(
    AudEngineFfi engine,
    AudIoNotificationType type,
  ) => engine.stream.notifications
      .firstWhere((n) => n.type == type)
      .timeout(timeout);

  group('AudEngineFfi', () {
    group('renders oscillator -> filter -> output', () {
      for (final rate in [48000.0, 44100.0]) {
        test('at ${rate.round()} Hz like the offline renderer', () {
          final engine = open(sampleRate: rate);
          expect(engine.state, AudEngineState.created);
          build(engine.graph);
          engine.start();
          expect(engine.state, AudEngineState.running);
          expect(engine.format.sampleRate, rate);
          expect(engine.graph.sampleRate, rate);
          final live = play(engine, rate.round());
          expect(risingCrossings(live), inInclusiveRange(439, 441));

          // The same graph rendered offline in the same blocks.
          final reference = AudGraphFfi(
            maxFrames: 256,
            outputChannels: const [1],
            listen: false,
          );
          addTearDown(reference.dispose);
          build(reference);
          reference.prepare(sampleRate: rate, maxFrames: 256);
          reference.start();
          final offline = AudOfflineRenderer(reference)
              .render(frames: live.length, blockFrames: 240)
              .single
              .single;
          for (var i = 0; i < live.length; i += 97) {
            expect(live[i], closeTo(offline[i], 1e-4), reason: 'frame $i');
          }
          expect(engine.stats.blocksRendered, greaterThan(0));
          expect(engine.counters.renderErrors, 0);
        });
      }
    });

    group('runs one sequence for every change (lifecycle-001)', () {
      test(
        'a new sample rate: suspend, prepare, resume, acknowledge',
        () async {
          final engine = open();
          build(engine.graph);
          final states = <AudEngineState>[];
          engine.states.listen(states.add);
          engine.start();
          engine.graph.transport(const AudTransportRequest.start());
          play(engine, 4800);
          final beat = engine.graph.transportState.beat;
          expect(beat, greaterThan(0));

          final changed = next(engine, AudIoNotificationType.formatChanged);
          engine.session.inject(AudIoFault.sampleRate, 44100);
          await changed;
          await Future<void>.delayed(Duration.zero);
          expect(states, [
            AudEngineState.prepared,
            AudEngineState.running,
            AudEngineState.suspended,
            AudEngineState.running,
          ]);
          await _waitFor(() => engine.stream.state == AudIoState.running);
          final after = play(engine, 44100);
          expect(engine.graph.sampleRate, 44100);
          expect(risingCrossings(after), inInclusiveRange(439, 441));
          // The transport and the nodes survived.
          expect(engine.graph.transportState.beat, greaterThan(beat));
          expect(engine.graph.nodes, hasLength(2));
          expect(engine.counters.renderErrors, 0);
        },
      );

      for (final (fault, value) in [
        (AudIoFault.disconnect, 0),
        (AudIoFault.route, 0),
      ]) {
        test('${fault.name}: the graph plays on after it', () async {
          final engine = open();
          build(engine.graph);
          engine.start();
          play(engine, 4800);
          final suspended = <AudEngineState>[];
          engine.states.listen(suspended.add);
          engine.session.inject(fault, value);
          await _waitFor(
            () =>
                suspended.contains(AudEngineState.running) &&
                engine.stream.state == AudIoState.running,
          );
          expect(engine.state, AudEngineState.running);
          expect(peak(play(engine, 4800)), greaterThan(0.1));
        });
      }

      test('a failing start recovers once the device runs', () async {
        final engine = open();
        build(engine.graph);
        engine.start();
        play(engine, 480);
        engine.session.inject(AudIoFault.failStart, 1);
        engine.session.inject(AudIoFault.disconnect);
        await reach(engine, AudEngineState.suspended);
        await _waitFor(() => engine.stream.state == AudIoState.running);
        await reach(engine, AudEngineState.running);
        expect(peak(play(engine, 4800)), greaterThan(0.1));
        expect(engine.counters.recoveries, greaterThan(0));
      });

      test('an interruption suspends, its end resumes', () async {
        final engine = open();
        build(engine.graph);
        engine.start();
        engine.graph.transport(const AudTransportRequest.start());
        play(engine, 4800);
        final beat = engine.graph.transportState.beat;
        engine.session.interrupt();
        await reach(engine, AudEngineState.suspended);
        expect(engine.graph.state, AudGraphState.suspended);
        engine.session.resume();
        await reach(engine, AudEngineState.running);
        await _waitFor(() => engine.stream.state == AudIoState.running);
        expect(peak(play(engine, 4800)), greaterThan(0.1));
        expect(engine.graph.transportState.beat, greaterThan(beat));
      });

      test('a change while prepared prepares again', () async {
        final engine = open();
        engine.prepare();
        final changed = next(engine, AudIoNotificationType.formatChanged);
        engine.session.inject(AudIoFault.sampleRate, 44100);
        await changed;
        await Future<void>.delayed(Duration.zero);
        expect(engine.state, AudEngineState.prepared);
        expect(engine.graph.sampleRate, 44100);
      });

      test('a change while stopped waits for the next start', () async {
        final engine = open();
        engine.start();
        engine.stop();
        engine.session.inject(AudIoFault.sampleRate, 44100);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(engine.state, AudEngineState.stopped);
        engine.start();
        expect(engine.graph.sampleRate, 44100);
      });
    });

    group('after the code review', () {
      test('start() restarts a stream whose recovery failed', () async {
        final engine = AudEngineFfi(
          config: const AudEngineConfig(
            backend: AudIoBackend.nullDevice,
            outputChannels: 1,
            maxFrames: 256,
            manualClock: true,
            recoveryTimeout: Duration(milliseconds: 30),
          ),
        );
        addTearDown(engine.dispose);
        build(engine.graph);
        engine.start();
        engine.session.inject(AudIoFault.failOpen, 1000);
        engine.session.inject(AudIoFault.disconnect);
        await _waitFor(() => engine.stream.state == AudIoState.failed);
        expect(engine.state, AudEngineState.suspended);
        engine.session.inject(AudIoFault.failOpen, 0);
        engine.start();
        await _waitFor(() => engine.stream.state == AudIoState.running);
        expect(engine.state, AudEngineState.running);
        expect(peak(play(engine, 4800)), greaterThan(0.1));
      });

      test('a failing open releases the session and the graph', () {
        // The graph refuses 1000 channels; the stream refuses 64.
        for (final (channels, error) in [
          (1000, isA<AudGraphException>()),
          (64, isA<AudIoException>()),
        ]) {
          expect(
            () => AudEngineFfi(
              config: AudEngineConfig(
                backend: AudIoBackend.nullDevice,
                outputChannels: channels,
                manualClock: true,
              ),
            ),
            throwsA(error),
          );
        }
      });

      test('a budget the graph refuses releases the session and graph', () {
        final platform = _Platform();
        expect(
          () =>
              AudEngineFfi(config: const _NegativeBudget(), platform: platform),
          throwsA(
            isA<ArgumentError>()
                .having((e) => e.name, 'name', 'bytes')
                .having((e) => e.invalidValue, 'invalidValue', -1),
          ),
        );
        expect(platform.session?.isDisposed, isTrue);
      });

      test('pump() takes the notifications without listening', () async {
        final engine = AudEngineFfi(
          config: const AudEngineConfig(
            backend: AudIoBackend.nullDevice,
            outputChannels: 1,
            manualClock: true,
            listen: false,
          ),
        );
        addTearDown(engine.dispose);
        engine.start();
        engine.session.inject(AudIoFault.sampleRate, 44100);
        await _waitFor(() {
          engine.pump();
          return engine.graph.sampleRate == 44100;
        });
        expect(engine.state, AudEngineState.running);
      });

      test('the route is read once and again after a change', () async {
        final engine = open();
        expect(engine.route, AudIoRoute.virtual);
        expect(engine.route, AudIoRoute.virtual);
        engine.start();
        engine.session.inject(AudIoFault.route);
        await _waitFor(() => engine.stream.state == AudIoState.running);
        expect(engine.route, AudIoRoute.virtual);
      });

      test('presentationTimeNs() without a callback is its host time', () {
        final engine = open();
        expect(AudEngineFfi.presentationTimeNs(480, engine.counters), 0);
      });
    });

    group('shuts down in reverse', () {
      for (final from in [
        AudEngineState.created,
        AudEngineState.prepared,
        AudEngineState.running,
        AudEngineState.suspended,
        AudEngineState.stopped,
      ]) {
        test('from ${from.name}', () async {
          final engine = open();
          final states = <AudEngineState>[];
          if (from != AudEngineState.created) engine.prepare();
          if (from == AudEngineState.running ||
              from == AudEngineState.suspended ||
              from == AudEngineState.stopped) {
            engine.start();
          }
          if (from == AudEngineState.suspended) {
            engine.session.interrupt();
            await reach(engine, AudEngineState.suspended);
          }
          if (from == AudEngineState.stopped) engine.stop();
          expect(engine.state, from);
          engine.states.listen(states.add);
          engine.dispose();
          await Future<void>.delayed(Duration.zero);
          final wasRunning =
              from == AudEngineState.running ||
              from == AudEngineState.suspended;
          expect(states, [
            if (wasRunning) AudEngineState.stopped,
            AudEngineState.disposed,
          ]);
          expect(engine.stream.isClosed, isTrue);
          expect(engine.graph.isDisposed, isTrue);
          expect(engine.session.isDisposed, isTrue);
          engine.dispose();
          expect(engine.prepare, throwsStateError);
          expect(engine.start, throwsStateError);
          expect(engine.stop, throwsStateError);
          expect(engine.measureCommandToSound, throwsStateError);
        });
      }

      test('start and stop are idempotent; prepare twice is refused', () {
        final engine = open();
        engine.stop();
        expect(engine.state, AudEngineState.created);
        engine.start();
        engine.start();
        expect(engine.state, AudEngineState.running);
        expect(engine.prepare, throwsStateError);
        engine.stop();
        engine.stop();
        expect(engine.state, AudEngineState.stopped);
        engine.start();
        expect(engine.state, AudEngineState.running);
      });
    });

    group('registers node packages (abi-001)', () {
      test('a package of the same ABI registers its node types', () {
        final engine = open(packages: [AudTestNodes.current]);
        expect(engine.registrations, isEmpty);
        engine.prepare();
        expect(engine.registrations.single.isRegistered, isTrue);
        expect(engine.registrations.single.result, 'AUD_OK');
        expect(
          engine.nodeTypes.map((t) => t.typeId),
          containsAll(['aud.graph.oscillator', 'aud.test.invert']),
        );

        // The node of the package renders: the inverted oscillator.
        final osc = engine.graph.createNode('aud.graph.oscillator');
        final invert = engine.graph.createNode('aud.test.invert');
        engine.graph.transaction(
          (tx) => tx
            ..connect(osc, invert)
            ..connect(invert, engine.graph.io),
        );
        engine.start();
        final out = play(engine, 4800);
        expect(peak(out), greaterThan(0.1));
      });

      test('a package of another ABI major is refused', () {
        final engine = open(
          packages: [AudTestNodes.future, const _WebPackage()],
        );
        engine.start();
        expect(engine.registrations.first.isRegistered, isFalse);
        expect(engine.registrations.first.result, 'AUD_ERROR_ABI_MAJOR');
        expect(engine.registrations.last.result, 'AUD_ERROR_UNSUPPORTED');
        expect(
          engine.nodeTypes.map((t) => t.typeId),
          isNot(contains('aud.test.invert')),
        );
        expect(engine.report(), contains('aud_test_nodes_future'));
      });
    });

    group('numbers', () {
      test('measures command-to-sound to the presentation time', () async {
        final engine = open();
        build(engine.graph);
        engine.start();
        // A device callback of 480 frames every 10 ms, whose first frame
        // reaches the output 20 ms after the callback starts.
        final timer = Timer.periodic(const Duration(milliseconds: 2), (_) {
          engine.stream.debugProcess(
            frames: 480,
            hostTimeNs: AudClock.nowNs() + 20000000,
          );
        });
        addTearDown(timer.cancel);
        for (var i = 0; i < 3; i++) {
          final latency = await engine.measureCommandToSound();
          expect(latency, inInclusiveRange(10000000, 200000000));
        }
        timer.cancel();
        final numbers = engine.numbers;
        expect(numbers.commandToSoundNs, hasLength(3));
        expect(numbers.blocksRendered, greaterThan(0));
        expect(numbers.renderTimeMaxNs, greaterThan(0));
        expect(numbers.callbacks, greaterThan(0));
        expect(numbers.xruns, 0);
        final report = engine.report();
        expect(report, contains('state: running'));
        expect(report, contains('route: '));
        expect(report, contains('commandToSoundMeanNs'));
      });

      test('measures only while running', () {
        final engine = open();
        expect(engine.measureCommandToSound, throwsStateError);
      });

      test('presentationTimeNs() moves the last callback by the frames', () {
        final engine = open();
        engine.start();
        engine.stream.debugProcess(frames: 480, hostTimeNs: 1000000000);
        final time = engine.counters.lastTime;
        expect(
          AudEngineFfi.presentationTimeNs(
            time.samplePosition + 480,
            engine.counters,
          ),
          time.hostTimeNs + 10000000,
        );
      });

      test('numbers before any block', () {
        final engine = open();
        expect(engine.numbers.renderTimeMeanNs, 0);
        expect(engine.numbers.loadsRunning, 0);
        expect(engine.numbers.loadTimeMaxNs, 0);
        expect(engine.route, AudIoRoute.virtual);
      });

      test('sets the cache budget of the process and reports the cache', () {
        final before = AudGraphFfi(listen: false, maxFrames: 256);
        final budget = before.cacheBudget;
        before.dispose();
        final engine = AudEngineFfi(
          config: const AudEngineConfig(
            backend: AudIoBackend.nullDevice,
            outputChannels: 1,
            maxFrames: 256,
            manualClock: true,
            cacheBudget: 64 << 20,
          ),
        );
        addTearDown(() {
          engine.graph.cacheBudget = budget;
          engine.dispose();
        });
        expect(engine.graph.cacheBudget, 64 << 20);
        final numbers = engine.numbers;
        final usage = engine.graph.cacheUsage;
        expect(
          (numbers.cacheBytes, numbers.cacheBudget, numbers.cacheTrimmed),
          (usage.bytes, 64 << 20, usage.trimmed),
        );
        expect(engine.report(), contains('cacheBudget: ${64 << 20}'));
      });

      test('loadNumbers() counts the loads that run, failed and took long', () {
        AudLoad load(int result, {bool cancelled = false, int endNs = 0}) =>
            AudLoad(
              id: 1,
              node: 1,
              name: 'a.sfz',
              result: result,
              progress: 1,
              message: '',
              cancelled: cancelled,
              startNs: 1000,
              endNs: endNs,
            );
        expect(AudEngineFfi.loadNumbers(const []), (
          running: 0,
          failed: 0,
          timeMaxNs: 0,
        ));
        expect(
          AudEngineFfi.loadNumbers([
            load(AUD_PENDING),
            load(AUD_OK, endNs: 5000),
            load(AUD_ERROR_FAILED, endNs: 3000),
            // Asked to stop, but it failed before the node looked.
            load(AUD_ERROR_FAILED, cancelled: true, endNs: 4000),
            // Cancelled: asked to stop, or replaced by a newer load.
            load(AUD_ERROR_CANCELLED, cancelled: true, endNs: 9000),
            load(AUD_ERROR_CANCELLED, endNs: 2000),
          ]),
          (running: 1, failed: 2, timeMaxNs: 8000),
        );
      });
    });

    group('opens an input beside the output', () {
      /// Plays on the manual clock while [change] waits for the device;
      /// returns what the engine rendered meanwhile, block by block.
      Future<List<Float32List>> playDuring(
        AudEngineFfi engine,
        Future<void> change, {
        int frames = 64,
      }) async {
        final blocks = <Float32List>[];
        var done = false;
        final finished = change.whenComplete(() => done = true);
        final first = engine.stream;
        var host = AudClock.nowNs();
        while (!done) {
          final stream = engine.stream;
          if (identical(stream, first) && !stream.isClosed) {
            blocks.add(stream.debugProcess(frames: frames, hostTimeNs: host));
            host += (frames * 1e9 / engine.format.sampleRate).round();
          }
          await Future<void>.delayed(Duration.zero);
        }
        await finished;
        return blocks;
      }

      AudNode tapOfInput(AudGraph graph) {
        final tap = graph.createNode(
          'aud.graph.tap',
          inputChannels: const [1],
          outputChannels: const [1],
        );
        graph.transaction((tx) => tx.connect(graph.io, tap));
        return tap;
      }

      test('what it plays is back after roundTripFrames', () async {
        for (final buffer in [128, 480]) {
          final engine = open(inputChannels: 1, bufferFrames: buffer);
          final osc = build(engine.graph).osc;
          final tap = tapOfInput(engine.graph);
          engine.start();
          expect(engine.isInputOpen, isFalse);
          expect(engine.roundTripFrames, 0);
          await playDuring(engine, engine.openInput());
          expect(engine.isInputOpen, isTrue);
          expect(engine.stream.format.direction, AudIoDirection.duplex);
          // Blocks as long as the graph renders, so that the tap and the
          // output end together.
          final played = <double>[];
          var host = AudClock.nowNs();
          for (var i = 0; i < 40; i++) {
            played.addAll(
              engine.stream.debugProcess(frames: 240, hostTimeNs: host),
            );
            host += (240 * 1e9 / engine.format.sampleRate).round();
          }
          final trip = engine.roundTripFrames;
          expect(trip, 2 * buffer);
          final heard = engine.graph.readTap(tap, frames: 1024);
          final from = played.length - heard.length - trip;
          expect(heard, played.sublist(from, from + heard.length));
          expect(peak(heard), greaterThan(0.1));
          expect(engine.graph.nodes, contains(osc));
          await playDuring(engine, engine.closeInput());
          expect(engine.isInputOpen, isFalse);
          expect(engine.roundTripFrames, 0);
          expect(engine.stream.format.direction, AudIoDirection.output);
          play(engine, 1024);
          expect(peak(engine.graph.readTap(tap, frames: 1024)), 0);
        }
      });

      for (final (buffer, fade) in [(64, 0), (480, 0), (64, 960)]) {
        test('fades out before the stream closes, $buffer/$fade', () async {
          final engine = open(
            inputChannels: 1,
            bufferFrames: buffer,
            fadeFrames: fade,
          );
          build(engine.graph);
          engine.start();
          play(engine, 4800);
          for (final change in [engine.openInput, engine.closeInput]) {
            final blocks = await playDuring(engine, change(), frames: buffer);
            final out = [for (final block in blocks) ...block];
            expect(peak(blocks.first), greaterThan(0.01));
            // All that is still on its way to the output is silent.
            final latency = engine.stream.format.bufferFrames;
            expect(out.length, greaterThan((fade == 0 ? 240 : fade) + latency));
            expect(
              out.sublist(out.length - latency),
              everyElement(0),
              reason: '$out',
            );
            // The new stream starts at 0 and comes back to the full level.
            final after = play(engine, 4800);
            expect(after.first.abs(), lessThan(0.01));
            expect(peak(after), greaterThan(0.1));
          }
        });
      }

      test('the graph, its clock and the transport go on', () async {
        final engine = open(inputChannels: 1);
        final nodes = build(engine.graph);
        engine
          ..start()
          ..graph.transport(const AudTransportRequest.start());
        play(engine, 48000);
        final beat = engine.graph.transportState.beat;
        final start = engine.graph.samplePosition;
        for (final change in [engine.openInput, engine.closeInput]) {
          final position = engine.graph.samplePosition;
          await playDuring(engine, change());
          final at = engine.graph.samplePosition;
          expect(at, greaterThan(position));
          play(engine, 480);
          // The change is a gap of a frame, which a node can see.
          expect(engine.graph.samplePosition, at + 1 + 480);
        }
        // The transport goes on with the clock, two beats a second; it does
        // not play the second before the changes a second time.
        final now = engine.graph.transportState.beat;
        expect(now, greaterThan(beat));
        final seconds = (engine.graph.samplePosition - start) / 48000;
        expect(now - beat, closeTo(2 * seconds, 0.02));
        expect(engine.graph.nodes, [nodes.osc, nodes.filter]);
        // The parameters too: it still plays 440 Hz.
        expect(
          risingCrossings(play(engine, 48000)),
          inInclusiveRange(439, 441),
        );
        expect(engine.counters.renderErrors, 0);
      });

      test('before the start and while stopped', () async {
        final engine = open(inputChannels: 1);
        build(engine.graph);
        await engine.openInput();
        expect(engine.state, AudEngineState.created);
        expect(engine.isInputOpen, isTrue);
        engine.prepare();
        await engine.closeInput();
        expect(engine.state, AudEngineState.prepared);
        await engine.openInput();
        engine.start();
        expect(engine.state, AudEngineState.running);
        expect(peak(play(engine, 4800)), greaterThan(0.1));
        engine.stop();
        await engine.closeInput();
        expect(engine.state, AudEngineState.stopped);
        engine.start();
        expect(peak(play(engine, 4800)), greaterThan(0.1));
        await engine.closeInput();
        expect(engine.isInputOpen, isFalse);
      });

      test('an app that faded out stays silent', () async {
        final engine = open(inputChannels: 1);
        build(engine.graph);
        engine.start();
        play(engine, 480);
        engine.graph.fadeOutput(audible: false);
        await playDuring(engine, engine.openInput());
        expect(engine.graph.outputAudible, isFalse);
        expect(peak(play(engine, 4800)), 0);
      });

      test('refuses without a channel, twice and while suspended', () async {
        await expectLater(open().openInput(), throwsStateError);
        final engine = open(inputChannels: 1);
        engine.start();
        final opening = engine.openInput();
        await expectLater(engine.openInput(), throwsStateError);
        await expectLater(engine.closeInput(), throwsStateError);
        await playDuring(engine, opening);
        await expectLater(engine.openInput(), throwsStateError);
        engine.session.interrupt();
        await reach(engine, AudEngineState.suspended);
        await expectLater(engine.closeInput(), throwsStateError);
        engine.dispose();
        await expectLater(engine.openInput(), throwsStateError);
        await expectLater(engine.closeInput(), throwsStateError);
        expect(engine.roundTripFrames, 0);
      });

      test(
        'an interruption while it fades refuses, the output is back',
        () async {
          final engine = open(inputChannels: 1);
          build(engine.graph);
          engine.start();
          final opening = expectLater(engine.openInput(), throwsStateError);
          engine.session.interrupt();
          await opening;
          engine.session.resume();
          await reach(engine, AudEngineState.running);
          await _waitFor(() => engine.stream.state == AudIoState.running);
          expect(engine.isInputOpen, isFalse);
          expect(peak(play(engine, 4800)), greaterThan(0.1));
        },
      );

      test('without the permission the output plays on', () async {
        final engine = open(inputChannels: 1);
        build(engine.graph);
        engine.start();
        final told = engine.notifications
            .firstWhere((n) => n.type == AudIoNotificationType.permission)
            .timeout(timeout);
        engine.session.inject(
          AudIoFault.permission,
          AudIoPermission.denied.code,
        );
        expect((await told).permission, AudIoPermission.denied);
        final stream = engine.stream;
        await expectLater(
          engine.openInput(),
          throwsA(
            isA<AudIoException>().having(
              (e) => e.code,
              'code',
              AUD_IO_ERROR_PERMISSION,
            ),
          ),
        );
        expect(engine.stream, same(stream));
        expect(engine.isInputOpen, isFalse);
        expect(peak(play(engine, 4800)), greaterThan(0.1));
      });

      for (final fault in [AudIoFault.failOpen, AudIoFault.failStart]) {
        test('${fault.name}: the output is back', () async {
          final engine = open(inputChannels: 1);
          build(engine.graph);
          engine.start();
          engine.session.inject(fault, 1);
          await playDuring(
            engine,
            expectLater(engine.openInput(), throwsA(isA<AudIoException>())),
          );
          expect(engine.isInputOpen, isFalse);
          expect(engine.stream.format.direction, AudIoDirection.output);
          expect(engine.state, AudEngineState.running);
          expect(peak(play(engine, 4800)), greaterThan(0.1));
        });
      }

      test('no stream at all: the engine starts again on demand', () async {
        final engine = open(inputChannels: 1);
        build(engine.graph);
        engine.start();
        engine.session.inject(AudIoFault.failOpen, 2);
        await playDuring(
          engine,
          expectLater(engine.openInput(), throwsA(isA<AudIoException>())),
        );
        expect(engine.stream.isClosed, isTrue);
        expect(engine.state, AudEngineState.suspended);
        expect(engine.roundTripFrames, 0);
        engine.start();
        expect(engine.state, AudEngineState.running);
        expect(peak(play(engine, 4800)), greaterThan(0.1));
        // The same from a stop.
        engine.session.inject(AudIoFault.failOpen, 2);
        await playDuring(
          engine,
          expectLater(engine.openInput(), throwsA(isA<AudIoException>())),
        );
        engine
          ..stop()
          ..start();
        expect(peak(play(engine, 4800)), greaterThan(0.1));
      });

      test('notifications goes on across the streams', () async {
        final engine = open(inputChannels: 1);
        build(engine.graph);
        final log = <String>[];
        engine
          ..addExtension(_Extension('a', log))
          ..start();
        final routes = <int>[];
        engine.notifications
            .where(
              (n) =>
                  n.type == AudIoNotificationType.routeChanged ||
                  n.type == AudIoNotificationType.recovered,
            )
            .listen((n) => routes.add(n.streamId));
        for (final change in [null, engine.openInput, engine.closeInput]) {
          if (change != null) await playDuring(engine, change());
          final id = engine.stream.id;
          engine.session.inject(AudIoFault.route);
          await _waitFor(() => routes.contains(id));
          await _waitFor(
            () =>
                engine.stream.state == AudIoState.running &&
                engine.state == AudEngineState.running,
          );
        }
        expect(routes.toSet(), hasLength(3));
        expect(log.where((l) => l.startsWith('a timing')), isNotEmpty);
      });

      test('follows a rate that changed with the input', () async {
        final engine = open(inputChannels: 1);
        build(engine.graph);
        await engine.openInput();
        engine.start();
        final changed = next(engine, AudIoNotificationType.formatChanged);
        engine.session.inject(AudIoFault.sampleRate, 44100);
        await changed;
        await _waitFor(() => engine.graph.sampleRate == 44100);
        await _waitFor(() => engine.stream.state == AudIoState.running);
        expect(engine.isInputOpen, isTrue);
        await playDuring(engine, engine.closeInput());
        expect(engine.format.sampleRate, engine.graph.sampleRate);
        final out = play(engine, engine.format.sampleRate.round());
        expect(risingCrossings(out), inInclusiveRange(430, 441));
      });

      test('prepares the graph for the rate the input brought', () async {
        final engine = open(inputChannels: 1)..prepare();
        expect(engine.graph.sampleRate, 48000);
        engine.session.inject(AudIoFault.sampleRate, 44100);
        await engine.openInput();
        expect(engine.stream.format.sampleRate, 44100);
        expect(engine.graph.sampleRate, 44100);
        engine.start();
        expect(engine.state, AudEngineState.running);
      });

      test('on a device with a clock of its own', () async {
        final engine = open(inputChannels: 1, manualClock: false);
        build(engine.graph);
        engine.start();
        await engine.openInput();
        expect(engine.roundTripFrames, greaterThan(0));
        await engine.closeInput();
        expect(engine.state, AudEngineState.running);
      });

      test('disposed while it opens', () async {
        final engine = open(inputChannels: 1);
        engine.start();
        final opening = expectLater(engine.openInput(), throwsStateError);
        engine.dispose();
        await opening;
        expect(engine.isInputOpen, isFalse);
      });
    });

    group('devices and channels', () {
      const usb = 'null:usb:1';

      // The null devices call back on the manual clock; what the engine opens
      // finds an interface of [channels] channels.
      AudEngineFfi engineOn({
        int channels = 8,
        List<int>? outputBuses = const [2],
        List<int>? inputBuses,
        AudChannelMap? outputMap,
        AudChannelMap? inputMap,
        String? outputDeviceId,
        String? inputDeviceId,
        bool manualClock = true,
        Duration recoveryTimeout = Duration.zero,
        AudIoPlatform? platform,
      }) {
        final engine = AudEngineFfi(
          config: AudEngineConfig(
            backend: AudIoBackend.nullDevice,
            outputBuses: outputBuses,
            inputBuses: inputBuses,
            outputMap: outputMap,
            inputMap: inputMap,
            outputDeviceId: outputDeviceId,
            inputDeviceId: inputDeviceId,
            maxFrames: 256,
            manualClock: manualClock,
            recoveryTimeout: recoveryTimeout,
          ),
          platform: platform ?? _Plugged(channels),
        );
        addTearDown(engine.dispose);
        return engine;
      }

      // Plays on the manual clock while [change] waits for the device.
      Future<List<double>> during(
        AudEngineFfi engine,
        Future<void> change,
      ) async {
        final heard = <double>[];
        var done = false;
        final finished = change.whenComplete(() => done = true);
        finished.ignore();
        while (!done) {
          final stream = engine.stream;
          if (!stream.isClosed && stream.state == AudIoState.running) {
            try {
              heard.addAll(
                stream.debugProcess(frames: 64, hostTimeNs: AudClock.nowNs()),
              );
            } on AudIoException {
              // The worker closed the device just now.
            }
          }
          await Future<void>.delayed(Duration.zero);
        }
        await finished;
        return heard;
      }

      // The device channels that sound, after a fade has passed.
      Set<int> sounding(AudEngineFfi engine) {
        final channels = engine.format.deviceOutputChannels;
        late Float32List output;
        for (var i = 0; i < 4; i++) {
          output = engine.stream.debugProcess(
            frames: 480,
            hostTimeNs: AudClock.nowNs(),
          );
        }
        return {
          for (var i = 0; i < output.length; i++)
            if (output[i] != 0) i % channels,
        };
      }

      // An oscillator of [hz] on the output bus [bus].
      AudNode tone(AudEngineFfi engine, {int bus = 0, double hz = 440}) {
        final osc = engine.graph.createNode('aud.graph.oscillator');
        engine.graph.setParam(osc, 'frequency', hz);
        engine.graph.transaction(
          (tx) => tx.connect(osc, engine.graph.io, toBus: bus),
        );
        return osc;
      }

      Matcher noDevice() => throwsA(
        isA<AudIoException>().having(
          (e) => e.codeName,
          'codeName',
          'AUD_IO_ERROR_NO_DEVICE',
        ),
      );

      test('lists the devices and tells when one comes', () async {
        final engine = engineOn(channels: 0);
        expect(engine.devices.map((d) => d.id), ['null:out', 'null:in']);
        final changed = engine.deviceChanges.first.timeout(timeout);
        engine.session.inject(AudIoFault.hotPlug, 8);
        final devices = await changed;
        expect(devices.last.id, usb);
        expect(devices.last.maxOutputChannels, 8);
        expect(devices.last.maxInputChannels, 8);
      });

      test(
        'chooseOutput(id) keeps the graph, its clock and its transport',
        () async {
          final engine = engineOn();
          final osc = tone(engine);
          final log = <String>[];
          engine
            ..addExtension(_Extension('x', log))
            ..start()
            ..graph.transport(const AudTransportRequest.start());
          _playOn(engine, 4800);
          final position = engine.graph.samplePosition;
          final beat = engine.graph.transportState.beat;
          final stream = engine.stream;
          log.clear();
          final routings = <AudRouting>[];
          final subscription = engine.routingChanges.listen(routings.add);
          addTearDown(subscription.cancel);

          await during(engine, engine.chooseOutput(usb));
          expect(engine.stream, same(stream));
          expect(engine.state, AudEngineState.running);
          expect(engine.format.outputDeviceId, usb);
          expect(engine.format.deviceOutputChannels, 8);
          expect(engine.graph.nodes, [osc]);
          expect(engine.graph.outputAudible, isTrue);
          expect(sounding(engine), {0, 1});
          expect(engine.graph.samplePosition, greaterThan(position));
          expect(engine.graph.transportState.beat, greaterThan(beat));
          expect(log, contains('x timing 48000'));
          expect(engine.routing.chosenOutput, usb);
          expect(engine.routing.output!.maxOutputChannels, 8);
          expect(engine.routing.outputFellBack, isFalse);
          await pumpEventQueue();
          expect(routings.last, engine.routing);

          await during(engine, engine.chooseOutput(null));
          expect(engine.format.outputDeviceId, 'null:out');
          expect(engine.routing.chosenOutput, isNull);
        },
      );

      test('a choice fades out before the device changes', () async {
        final engine = engineOn();
        tone(engine);
        engine.start();
        _playOn(engine, 4800);
        final out = await during(engine, engine.chooseOutput('null:out'));
        expect(out.length, greaterThan(480));
        // Nothing steps further than the tone itself moves in a frame.
        var step = 0.0;
        for (var i = 2; i < out.length; i++) {
          step = max(step, (out[i] - out[i - 2]).abs());
        }
        expect(step, lessThan(0.07));
      });

      test('a device that is gone is refused, the engine plays on', () async {
        final engine = engineOn(inputBuses: const [1]);
        tone(engine);
        engine.start();
        await expectLater(engine.chooseOutput('nowhere'), noDevice());
        await expectLater(engine.chooseOutput('null:in'), noDevice());
        await expectLater(engine.chooseInput('null:out'), noDevice());
        await expectLater(engine.openInput(deviceId: 'nowhere'), noDevice());
        expect(engine.state, AudEngineState.running);
        expect(engine.isInputOpen, isFalse);
        expect(engine.routing.chosenOutput, isNull);
        expect(engine.routing.chosenInput, isNull);
        expect(sounding(engine), {0, 1});
      });

      test('a device that goes while the output fades is refused', () async {
        final engine = engineOn();
        tone(engine);
        engine.start();
        final choice = engine.chooseOutput(usb);
        engine.session.inject(AudIoFault.hotPlug);
        await expectLater(during(engine, choice), noDevice());
        expect(engine.state, AudEngineState.running);
        expect(engine.routing.chosenOutput, isNull);
        expect(engine.counters.recoveries, 0);
        expect(sounding(engine), {0, 1});
      });

      test('a device that goes gives way to the default one', () async {
        final engine = engineOn(
          outputDeviceId: usb,
          outputMap: const AudChannelMap([
            AudChannelRoute(bus: 0, busChannel: 0, deviceChannel: 0),
            AudChannelRoute(bus: 0, busChannel: 1, deviceChannel: 5),
          ]),
          inputBuses: const [1],
        );
        tone(engine);
        engine.start();
        expect(engine.routing.output!.id, usb);
        expect(engine.routing.missingOutputs, isEmpty);
        expect(sounding(engine), {0, 5});

        final told = engine.routingChanges
            .firstWhere((r) => r.outputFellBack)
            .timeout(timeout);
        // The list of devices may tell of it before the stream does.
        final recovered = next(engine, AudIoNotificationType.recovered);
        engine.session.inject(AudIoFault.hotPlug);
        final fallen = await told;
        expect(fallen.chosenOutput, usb);
        expect(fallen.output!.id, 'null:out');
        expect(fallen.missingOutputs, const [
          AudChannelRoute(bus: 0, busChannel: 1, deviceChannel: 5),
        ]);
        await recovered;
        await reach(engine, AudEngineState.running);
        expect(sounding(engine), {0});

        // Back, it is not taken by itself, by no stream that follows either.
        final back = engine.deviceChanges.first.timeout(timeout);
        engine.session.inject(AudIoFault.hotPlug, 8);
        await back;
        await during(engine, engine.openInput());
        expect(engine.format.outputDeviceId, 'null:out');
        expect(engine.routing.outputFellBack, isTrue);
        await during(engine, engine.closeInput());
        expect(engine.format.outputDeviceId, 'null:out');

        final id = engine.devices.last.id;
        await during(engine, engine.chooseOutput(id));
        expect(engine.format.outputDeviceId, id);
        expect(engine.routing.outputFellBack, isFalse);
      });

      test('only the direction whose device goes falls back', () async {
        final engine = engineOn(inputBuses: const [1], inputDeviceId: usb);
        engine.start();
        expect(engine.routing.input, isNull);
        await during(engine, engine.openInput());
        expect(engine.routing.input!.id, usb);
        final told = engine.routingChanges
            .firstWhere((r) => r.inputFellBack)
            .timeout(timeout);
        engine.session.inject(AudIoFault.hotPlug);
        final fallen = await told;
        expect(fallen.input!.id, 'null:in');
        expect(fallen.output!.id, 'null:out');
        expect(fallen.outputFellBack, isFalse);
        expect(fallen.chosenInput, usb);
      });

      test('an output that is not there at the start gives way', () {
        final engine = engineOn(channels: 0, outputDeviceId: 'yesterday');
        expect(engine.routing.chosenOutput, 'yesterday');
        expect(engine.routing.outputFellBack, isTrue);
        expect(engine.routing.output!.id, 'null:out');
      });

      test('an input that is not there does not open', () async {
        final engine = engineOn(
          inputBuses: const [1],
          inputDeviceId: 'yesterday',
        );
        tone(engine);
        engine.start();
        await expectLater(during(engine, engine.openInput()), noDevice());
        expect(engine.isInputOpen, isFalse);
        expect(engine.state, AudEngineState.running);
        expect(sounding(engine), {0, 1});
      });

      test('openInput(deviceId) and chooseInput(id) pick the input', () async {
        final engine = engineOn(inputBuses: const [1]);
        engine.start();
        await during(engine, engine.openInput(deviceId: usb));
        expect(engine.format.inputDeviceId, usb);
        expect(engine.routing.input!.id, usb);
        await during(engine, engine.chooseInput(null));
        expect(engine.format.inputDeviceId, 'null:in');
        await during(engine, engine.closeInput());
        // Closed, the choice waits.
        await engine.chooseInput(usb);
        expect(engine.routing.chosenInput, usb);
        expect(engine.routing.input, isNull);
        await during(engine, engine.openInput());
        expect(engine.format.inputDeviceId, usb);
      });

      test('a failing open of the input keeps the last choice', () async {
        final engine = engineOn(inputBuses: const [1]);
        engine.start();
        engine.session.inject(AudIoFault.failOpen, 1);
        await expectLater(
          during(engine, engine.openInput(deviceId: usb)),
          throwsA(isA<AudIoException>()),
        );
        expect(engine.routing.chosenInput, isNull);
        final opening = engine.openInput(deviceId: usb);
        await expectLater(engine.openInput(deviceId: usb), throwsStateError);
        await during(engine, opening);
        expect(engine.routing.chosenInput, usb);
      });

      test('two buses hear the inputs 1 and 5 in the same frame', () async {
        final engine = engineOn(
          inputBuses: const [1, 1],
          inputDeviceId: usb,
          inputMap: const AudChannelMap([
            AudChannelRoute(bus: 0, busChannel: 0, deviceChannel: 0),
            AudChannelRoute(bus: 1, busChannel: 0, deviceChannel: 4),
          ]),
        );
        final taps = [
          for (var bus = 0; bus < 2; bus++)
            engine.graph.createNode(
              'aud.graph.tap',
              inputChannels: const [1],
              outputChannels: const [1],
            ),
        ];
        engine.graph.transaction(
          (tx) => tx
            ..connect(engine.graph.io, taps[0])
            ..connect(engine.graph.io, taps[1], fromBus: 1),
        );
        engine.start();
        await during(engine, engine.openInput());
        // Every channel counts the frames, in a range of its own.
        double signal(int channel, int frame) =>
            (channel * 1000 + frame % 1000) / 8192;
        for (var block = 0; block < 10; block++) {
          final input = Float32List(256 * 8);
          for (var f = 0; f < 256; f++) {
            for (var c = 0; c < 8; c++) {
              input[f * 8 + c] = signal(c, block * 256 + f);
            }
          }
          engine.stream.debugProcess(
            frames: 256,
            hostTimeNs: AudClock.nowNs(),
            input: input,
          );
        }
        final first = engine.graph.readTap(taps[0], frames: 512);
        final second = engine.graph.readTap(taps[1], frames: 512);
        expect(first, [for (var f = 2048; f < 2560; f++) signal(0, f)]);
        expect(second, [for (var f = 2048; f < 2560; f++) signal(4, f)]);
      });

      test('setOutputMap(map) moves the buses of the graph', () async {
        final engine = engineOn(outputBuses: const [2, 2], outputDeviceId: usb);
        tone(engine);
        tone(engine, bus: 1, hz: 660);
        engine.start();
        expect(engine.graph.outputChannels, [2, 2]);
        // Stacked at the start.
        expect(sounding(engine), {0, 1});
        final stacked = AudChannelMap.stacked(const [2, 2]);
        engine.setOutputMap(stacked.withBus(1, channels: 2, first: 2));
        expect(sounding(engine), {0, 1, 2, 3});
        engine.setOutputMap(stacked.withBus(1, channels: 2, first: 7));
        expect(engine.routing.missingOutputs, const [
          AudChannelRoute(bus: 1, busChannel: 1, deviceChannel: 8),
        ]);
        expect(sounding(engine), {0, 1, 7});
        // It holds for the streams that follow.
        await during(engine, engine.chooseOutput(null));
        expect(engine.routing.missingOutputs, hasLength(2));
        await during(engine, engine.chooseOutput(usb));
        expect(sounding(engine), {0, 1, 7});
      });

      test('setInputMap(map) holds while the input is closed, too', () async {
        final engine = engineOn(inputBuses: const [1], inputDeviceId: usb);
        AudChannelMap input(int channel) =>
            AudChannelMap.consecutive(const [1])
                .withBus(0, channels: 1, first: channel);
        engine
          ..start()
          ..setInputMap(input(9));
        expect(engine.routing.missingInputs, isEmpty);
        await during(engine, engine.openInput());
        expect(engine.routing.missingInputs.single.deviceChannel, 9);
        engine.setInputMap(input(7));
        expect(engine.routing.missingInputs, isEmpty);
      });

      test('refuses a map the engine cannot have', () {
        final engine = engineOn(inputBuses: const [1]);
        final wide = AudChannelMap.consecutive(const [2, 2]);
        expect(() => engine.setOutputMap(wide), throwsArgumentError);
        expect(() => engine.setInputMap(wide), throwsArgumentError);
        expect(() => engineOn(outputMap: wide), throwsArgumentError);
        final plain = open(inputChannels: 1);
        expect(() => plain.setOutputMap(wide), throwsStateError);
        expect(() => plain.setInputMap(wide), throwsStateError);
      });

      test('a choice while created, prepared and stopped', () async {
        final engine = engineOn();
        tone(engine);
        await engine.chooseOutput(usb);
        expect(engine.state, AudEngineState.created);
        expect(engine.format.outputDeviceId, usb);
        engine.prepare();
        await engine.chooseOutput(null);
        expect(engine.state, AudEngineState.prepared);
        expect(engine.format.outputDeviceId, 'null:out');
        engine.start();
        expect(sounding(engine), {0, 1});
        engine.stop();
        await engine.chooseOutput(usb);
        expect(engine.state, AudEngineState.stopped);
        engine.start();
        expect(engine.format.deviceOutputChannels, 8);
        expect(sounding(engine), {0, 1});
      });

      test('a choice prepares the graph for another rate', () async {
        final engine = engineOn();
        tone(engine);
        engine.start();
        final suspended = reach(engine, AudEngineState.suspended);
        final choice = engine.chooseOutput(usb);
        // While the stream opens the device, the rate becomes another.
        unawaited(
          suspended.then(
            (_) => engine.session.inject(AudIoFault.sampleRate, 44100),
          ),
        );
        await during(engine, choice);
        await _waitFor(() => engine.graph.sampleRate == 44100);
        await reach(engine, AudEngineState.running);
      });

      test('one change at a time, none while suspended', () async {
        final engine = engineOn(inputBuses: const [1]);
        engine.start();
        final choice = engine.chooseOutput(usb);
        await expectLater(engine.chooseOutput(null), throwsStateError);
        await expectLater(engine.openInput(), throwsStateError);
        await during(engine, choice);
        engine.session.interrupt();
        await reach(engine, AudEngineState.suspended);
        await expectLater(engine.chooseOutput(null), throwsStateError);
      });

      test('a device that does not open: back on the last one', () async {
        final engine = engineOn(
          recoveryTimeout: const Duration(milliseconds: 100),
        );
        tone(engine);
        engine.start();
        _playOn(engine, 480);
        final choice = engine.chooseOutput(usb);
        // Every attempt of the recovery fails, then the last device opens.
        final failed = engine.notifications
            .firstWhere((n) => n.type == AudIoNotificationType.failed)
            .timeout(timeout);
        engine.session.inject(AudIoFault.failOpen, 1000);
        unawaited(
          failed.then((_) => engine.session.inject(AudIoFault.failOpen)),
        );
        await expectLater(
          during(engine, choice),
          throwsA(
            isA<AudIoException>().having(
              (e) => e.message,
              'message',
              'The device does not open',
            ),
          ),
        );
        expect(engine.state, AudEngineState.running);
        expect(engine.routing.chosenOutput, isNull);
        expect(engine.format.outputDeviceId, 'null:out');
        expect(sounding(engine), {0, 1});
      });

      test('an interruption meanwhile: the choice holds afterwards', () async {
        final engine = engineOn();
        tone(engine);
        engine.start();
        _playOn(engine, 480);
        final suspended = reach(engine, AudEngineState.suspended);
        final choice = engine.chooseOutput(usb);
        unawaited(suspended.then((_) => engine.session.interrupt()));
        await during(engine, choice);
        engine.session.resume();
        await reach(engine, AudEngineState.running);
        await _waitFor(() => engine.stream.state == AudIoState.running);
        expect(engine.format.outputDeviceId, usb);
        expect(sounding(engine), {0, 1});
      });

      test(
        'a choice before the start while the system holds the audio',
        () async {
          final engine = engineOn(manualClock: false);
          engine.prepare();
          final held = next(engine, AudIoNotificationType.interrupted);
          engine.session.inject(AudIoFault.interrupt, 1);
          await held;
          expect(engine.state, AudEngineState.prepared);
          await engine.chooseOutput(usb).timeout(timeout);
          expect(engine.routing.chosenOutput, usb);
          // It is not stuck: the next choice is taken, too.
          await engine.chooseOutput(null).timeout(timeout);
          await engine.chooseOutput(usb).timeout(timeout);
          final resumed = next(engine, AudIoNotificationType.resumed);
          engine.session.inject(AudIoFault.interrupt);
          await resumed;
          expect(engine.routing.output!.id, usb);
          engine.start();
          await reach(engine, AudEngineState.running);
          expect(engine.format.outputDeviceId, usb);
        },
      );

      test('disposed while it chooses', () async {
        final engine = engineOn();
        engine.start();
        final suspended = reach(engine, AudEngineState.suspended);
        final choice = expectLater(engine.chooseOutput(usb), throwsStateError);
        await suspended;
        engine.dispose();
        await choice;
      });

      test('on a device with a clock of its own', () async {
        final engine = engineOn(manualClock: false, inputBuses: const [1]);
        tone(engine);
        engine.start();
        await engine.openInput(deviceId: usb);
        await engine.chooseOutput(usb);
        expect(engine.format.outputDeviceId, usb);
        expect(engine.format.inputDeviceId, usb);
        expect(engine.roundTripFrames, greaterThan(0));
        await engine.chooseOutput(null);
        expect(engine.state, AudEngineState.running);
        expect(engine.counters.renderErrors, 0);
      });

      test('where the system chooses the output it says so', () async {
        final engine = engineOn(
          platform: _Plugged(8, chooses: false),
          outputDeviceId: usb,
        );
        expect(engine.choosesOutput, isFalse);
        // What the configuration names is not asked for.
        expect(engine.routing.chosenOutput, isNull);
        expect(engine.format.outputDeviceId, 'null:out');
        await expectLater(engine.chooseOutput(usb), throwsUnsupportedError);
        await engine.chooseOutput(null);
      });

      test('names the output the system moved the stream to', () {
        final engine = engineOn(platform: const _Moved());
        expect(engine.format.outputDeviceId, 'null:out');
        expect(engine.routing.output!.id, 'headphones');
      });

      test('report() names the devices', () {
        final engine = engineOn(outputDeviceId: usb);
        expect(
          engine.report(),
          allOf(
            contains('devices: AudRouting(output: Null interface; '),
            contains('2 out of 8'),
          ),
        );
      });
    });

    group('tells its extensions (ticket 26)', () {
      test('started, stopping and disposing, newest first at the end', () {
        final engine = open();
        final log = <String>[];
        final a = _Extension('a', log);
        final b = _Extension('b', log);
        engine
          ..addExtension(a)
          ..addExtension(b);
        expect(engine.extensions, [a, b]);
        engine.start();
        engine.stop();
        engine.start();
        engine.dispose();
        expect(log, [
          'a started running',
          'b started running',
          'a stopping running',
          'b stopping running',
          'a started running',
          'b started running',
          'a stopping running',
          'b stopping running',
          'b disposing stopped, graph alive',
          'a disposing stopped, graph alive',
        ]);
        expect(engine.extensions, isEmpty);
      });

      test('a new format starts the timing again', () async {
        final engine = open();
        final log = <String>[];
        engine
          ..addExtension(_Extension('a', log))
          ..start();
        final changed = next(engine, AudIoNotificationType.formatChanged);
        engine.session.inject(AudIoFault.sampleRate, 44100);
        await changed;
        await _waitFor(() => log.contains('a timing 44100'));
      });

      test('an error of the timing goes to the zone', () async {
        final errors = <Object>[];
        await runZonedGuarded(() async {
          final engine = open();
          engine
            ..addExtension(_Extension('a', [], throwOnTiming: true))
            ..start();
          engine.session.inject(AudIoFault.sampleRate, 44100);
          await _waitFor(() => errors.isNotEmpty);
        }, (e, _) => errors.add(e));
        expect(errors.single, isA<StateError>());
      });

      test('a throwing extension does not keep the graph alive', () {
        final engine = open();
        final log = <String>[];
        engine
          ..addExtension(_Extension('a', log))
          ..addExtension(_Extension('b', log, throwOnDispose: true))
          ..start();
        expect(engine.dispose, throwsStateError);
        expect(log, [
          'a started running',
          'b started running',
          'a stopping running',
          'b stopping running',
          'b disposing stopped, graph alive',
          'a disposing stopped, graph alive',
        ]);
        expect(engine.graph.isDisposed, isTrue);
        expect(engine.stream.isClosed, isTrue);
        expect(engine.state, AudEngineState.disposed);
      });

      test('a throwing stop does not keep the graph alive', () {
        final engine = open();
        final log = <String>[];
        engine
          ..addExtension(_Extension('a', log, throwOnStop: true))
          ..start();
        expect(engine.dispose, throwsStateError);
        expect(log, ['a started running', 'a disposing stopped, graph alive']);
        expect(engine.graph.isDisposed, isTrue);
        expect(engine.stream.isClosed, isTrue);
        expect(engine.state, AudEngineState.disposed);
      });

      test('the timing is the graph\'s after the first block', () {
        final engine = open();
        build(engine.graph);
        expect(engine.timing.valid, isFalse);
        engine.start();
        play(engine, 960);
        final timing = engine.timing;
        expect(timing.valid, isTrue);
        expect(timing.sampleRate, engine.format.sampleRate);
        expect(timing.samplePosition + timing.frames, 960);
        expect(timing.maxPeriodNs, greaterThan(0));
        expect(
          timing.hostTimeAt(timing.samplePosition + 48),
          greaterThan(timing.hostTimeNs),
        );
      });

      test('twice is refused, removed hears nothing, disposed refuses', () {
        final engine = open();
        final log = <String>[];
        final a = _Extension('a', log);
        engine.addExtension(a);
        expect(() => engine.addExtension(a), throwsStateError);
        engine
          ..removeExtension(a)
          ..start()
          ..dispose();
        expect(log, isEmpty);
        expect(() => engine.addExtension(a), throwsStateError);
      });
    });
  });
}

// Records what the engine tells it, with the state the engine is in.
class _Extension extends AudEngineExtension {
  _Extension(
    this.name,
    this.log, {
    this.throwOnDispose = false,
    this.throwOnTiming = false,
    this.throwOnStop = false,
  });

  @override
  final String name;
  final List<String> log;
  final bool throwOnDispose;
  final bool throwOnTiming;
  final bool throwOnStop;

  @override
  void engineStarted(AudEngine engine) =>
      log.add('$name started ${engine.stream.state.name}');

  @override
  void engineStopping(AudEngine engine) {
    if (throwOnStop) throw StateError('stop');
    log.add('$name stopping ${engine.stream.state.name}');
  }

  @override
  void engineTimingChanged(AudEngine engine) {
    if (throwOnTiming) throw StateError('timing');
    log.add('$name timing ${engine.format.sampleRate.round()}');
  }

  @override
  void engineDisposing(AudEngine engine) {
    final graph = engine.graph as AudGraphFfi;
    log.add(
      '$name disposing ${engine.stream.state.name}, '
      'graph ${graph.isDisposed ? 'gone' : 'alive'}',
    );
    if (throwOnDispose) throw StateError('dispose');
  }
}

class _WebPackage implements AudNodePackage {
  const _WebPackage();

  @override
  String get name => 'web_only';
}

// A configuration whose budget the graph refuses; its constructor asserts
// the budget, so only a release build would let it through.
class _NegativeBudget extends AudEngineConfig {
  const _NegativeBudget()
    : super(
        backend: AudIoBackend.nullDevice,
        outputChannels: 1,
        manualClock: true,
      );

  @override
  int? get cacheBudget => -1;
}

// Plugs an interface of [channels] channels in before the engine opens its
// stream.
class _Plugged extends AudIoPlatform {
  _Plugged(this.channels, {this.chooses}) : super.native();

  final int channels;
  final bool? chooses;

  @override
  bool? choosesOutput() => chooses;

  @override
  void attach(AudIoSession session) {
    if (channels > 0) session.inject(AudIoFault.hotPlug, channels);
  }
}

// Lists only the headphones the system plays on, as iOS lists its route.
class _Moved extends AudIoPlatform {
  const _Moved() : super.native();

  @override
  bool? choosesOutput() => false;

  @override
  List<AudIoDevice> devices() => const [
    AudIoDevice(
      id: 'headphones',
      name: 'Headphones',
      directions: AudIoDirection.output,
      isDefaultOutput: true,
    ),
  ];
}

// Keeps the session the engine opens.
class _Platform extends AudIoPlatform {
  _Platform() : super.native();

  AudIoSession? session;

  @override
  void attach(AudIoSession session) => this.session = session;
}

/// Plays [frames] whatever the channels of the device are.
void _playOn(AudEngineFfi engine, int frames) {
  for (var done = 0; done < frames; done += 480) {
    engine.stream.debugProcess(frames: 480, hostTimeNs: AudClock.nowNs());
  }
}

Future<void> _waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
