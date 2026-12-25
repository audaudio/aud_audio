// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'dart:async';
import 'dart:ffi';

import 'package:aud_audio_core/aud_audio_core_bindings.dart' as core;
import 'package:aud_audio_core/aud_audio_core_ffi.dart';
import 'package:aud_audio_graph/aud_audio_graph_ffi.dart';
import 'package:aud_audio_io/aud_audio_io_ffi.dart';

import 'aud_engine.dart';
import 'aud_engine_config.dart';
import 'aud_engine_extension.dart';
import 'aud_engine_numbers.dart';
import 'aud_engine_state.dart';
import 'aud_native_node_package.dart';
import 'aud_node_package.dart';

// #############################################################################
/// The native [AudEngine]: the glue runs in Dart on the control thread
/// (decision 1 of ticket 22); the stream's format hold keeps the audio
/// thread away from the graph while it is prepared again.
class AudEngineFfi implements AudEngine {
  /// Opens the session and creates the graph, then opens the stream with
  /// the graph's render function; see [AudEngine.new].
  AudEngineFfi({
    this.config = const AudEngineConfig(),
    List<AudNodePackage> packages = const [],
    AudIoPlatform? platform,
  }) : _packages = List.unmodifiable(packages) {
    session = AudIoSessionFfi(
      backend: config.backend,
      manualClock: config.manualClock,
      recoveryTimeout: config.recoveryTimeout,
      measurement: config.measurement,
      listen: config.listen,
      platform: platform,
    );
    AudGraphFfi? created;
    try {
      created = AudGraphFfi(
        maxFrames: config.maxFrames,
        inputChannels: [if (config.inputChannels > 0) config.inputChannels],
        outputChannels: [config.outputChannels],
        options: config.graphOptions,
        listen: config.listen,
      );
      _stream = session.open(
        config.streamConfig,
        render: renderFunction,
        user: created.pointer.cast(),
      );
      // Last, so that an engine that fails to open leaves the budget of the
      // process alone. A budget the graph refuses - release builds drop the
      // assert of the configuration - releases what is open, too.
      if (config.cacheBudget case final budget?) created.cacheBudget = budget;
    } catch (_) {
      created?.dispose();
      session.dispose();
      rethrow;
    }
    graph = created;
    _subscription = session.notifications.listen(_onSessionNotification);
    _graphSubscription = created.notifications.listen(_onGraphNotification);
  }

  /// The render function of the graph as the stream calls it.
  static core.AudRenderFunction get renderFunction =>
      Native.addressOf<NativeFunction<core.AudRenderFunctionFunction>>(
        aud_graph_render,
      );

  // ...........................................................................
  @override
  final AudEngineConfig config;

  @override
  late final AudIoSessionFfi session;

  @override
  AudIoStreamFfi get stream => _stream;

  @override
  Stream<AudIoNotification> get notifications => _notifications.stream;

  @override
  late final AudGraphFfi graph;

  @override
  AudEngineState get state => _state;

  @override
  Stream<AudEngineState> get states => _states.stream;

  @override
  AudIoStreamFormat get format => stream.format;

  @override
  AudIoRoute get route => _route ??= _readRoute();

  @override
  AudIoCounters get counters => stream.counters;

  @override
  AudGraphStats get stats => graph.stats;

  @override
  AudGraphTiming get timing => graph.timing;

  @override
  List<AudNodeDescriptor> get nodeTypes => graph.nodeTypes;

  @override
  List<AudPackageRegistration> get registrations =>
      List.unmodifiable(_registrations);

  @override
  List<AudEngineExtension> get extensions => List.unmodifiable(_extensions);

  @override
  AudEngineNumbers get numbers {
    final stats = graph.stats;
    final counters = stream.counters;
    final format = stream.format;
    final cache = graph.cacheUsage;
    final loads = loadNumbers(graph.loads);
    return AudEngineNumbers(
      sampleRate: format.sampleRate,
      bufferFrames: format.bufferFrames,
      blocksRendered: stats.blocksRendered,
      renderTimeMaxNs: stats.renderTimeMaxNs,
      renderTimeMeanNs: stats.blocksRendered == 0
          ? 0
          : stats.renderTimeSumNs / stats.blocksRendered,
      callbacks: counters.callbacks,
      callbackTimeMaxNs: counters.callbackTimeMaxNs,
      callbackTimeMeanNs: counters.callbackTimeMeanNs,
      xruns: counters.xruns,
      lateCallbacks: counters.lateCallbacks,
      recoveries: counters.recoveries,
      recoveryTimeMaxNs: counters.recoveryTimeMaxNs,
      outputLatencyFrames: counters.lastTime.outputLatencyFrames,
      commandToSoundNs: List.unmodifiable(_commandToSound),
      cacheBytes: cache.bytes,
      cacheBudget: cache.budget,
      cacheTrimmed: cache.trimmed,
      loadsRunning: loads.running,
      loadsFailed: loads.failed,
      loadTimeMaxNs: loads.timeMaxNs,
    );
  }

  /// The loads of [loads] that run, those that failed and the longest that
  /// ended, in nanoseconds. A load that ended with `AUD_ERROR_CANCELLED`
  /// did not fail, whether it was asked to stop, a newer load replaced it
  /// or its node went.
  static ({int running, int failed, int timeMaxNs}) loadNumbers(
    Iterable<AudLoad> loads,
  ) {
    var running = 0;
    var failed = 0;
    var timeMaxNs = 0;
    for (final load in loads) {
      if (load.isRunning) {
        running += 1;
        continue;
      }
      if (!load.succeeded && load.result != AUD_ERROR_CANCELLED) failed += 1;
      final time = load.endNs - load.startNs;
      if (time > timeMaxNs) timeMaxNs = time;
    }
    return (running: running, failed: failed, timeMaxNs: timeMaxNs);
  }

  // ...........................................................................
  @override
  bool get isInputOpen => _inputOpen;

  @override
  int get roundTripFrames {
    if (!_inputOpen || _stream.isClosed) return 0;
    final time = _stream.counters.lastTime;
    return time.outputLatencyFrames + time.inputLatencyFrames;
  }

  @override
  Future<void> openInput() async {
    _checkNotDisposed();
    if (config.inputChannels == 0) {
      throw StateError('The engine has no input: set inputChannels');
    }
    if (_inputOpen) throw StateError('The input is open');
    if (session.permission != AudIoPermission.granted) {
      throw const AudIoException(
        AUD_IO_ERROR_PERMISSION,
        'The input needs the permission; ask with session.requestPermission()',
      );
    }
    await _changeStream(input: true);
  }

  @override
  Future<void> closeInput() async {
    _checkNotDisposed();
    if (!_inputOpen && !_changing) return;
    await _changeStream(input: false);
  }

  // ...........................................................................
  @override
  void addExtension(AudEngineExtension extension) {
    _checkNotDisposed();
    if (_extensions.contains(extension)) {
      throw StateError('The extension ${extension.name} was added before');
    }
    _extensions.add(extension);
  }

  @override
  void removeExtension(AudEngineExtension extension) =>
      _extensions.remove(extension);

  // ...........................................................................
  @override
  void prepare() {
    _checkNotDisposed();
    if (_state != AudEngineState.created && _state != AudEngineState.stopped) {
      throw StateError('Cannot prepare the engine when it is ${_state.name}');
    }
    if (_registrations.isEmpty) _register();
    if (_stream.isClosed) _adopt(_open(input: false), input: false);
    final format = stream.format;
    graph.prepare(sampleRate: format.sampleRate, maxFrames: format.maxFrames);
    _acknowledge(format);
    _enter(AudEngineState.prepared);
  }

  @override
  void start() {
    _checkNotDisposed();
    if (_state == AudEngineState.running) return;
    if (_state == AudEngineState.suspended) {
      // A recovery that failed for good: the stream tries again.
      if (_stream.isClosed) {
        // No stream opened after the input changed.
        _adopt(_open(input: false), input: false);
        _resumeStream();
      } else if (stream.state == AudIoState.failed) {
        stream.start();
        _reprepare(stream.format.generation);
      }
      return;
    }
    if (_state != AudEngineState.prepared) prepare();
    graph.start();
    stream.start();
    _enter(AudEngineState.running);
    _tell((extension) => extension.engineStarted(this));
  }

  @override
  void stop() {
    _checkNotDisposed();
    if (_state != AudEngineState.running &&
        _state != AudEngineState.suspended) {
      return;
    }
    _tell((extension) => extension.engineStopping(this));
    if (!_stream.isClosed) stream.stop();
    graph.stop();
    _enter(AudEngineState.stopped);
  }

  /// Stops a running engine first, telling the extensions that it stops.
  /// Then tells the extensions, newest first, that it goes: they stop what
  /// feeds the graph from other threads before its memory goes. An extension that
  /// throws does not keep the engine from releasing the stream, the graph
  /// and the session; the first error is thrown afterwards.
  @override
  void dispose() {
    if (_state == AudEngineState.disposed) return;
    Object? error;
    StackTrace? trace;
    try {
      stop();
    } catch (e, s) {
      error = e;
      trace = s;
      if (!_stream.isClosed) stream.stop();
      graph.stop();
      _enter(AudEngineState.stopped);
    }
    for (final extension in _extensions.reversed.toList()) {
      try {
        extension.engineDisposing(this);
      } catch (e, s) {
        error ??= e;
        trace ??= s;
      }
    }
    _extensions.clear();
    unawaited(_subscription.cancel());
    unawaited(_graphSubscription.cancel());
    stream.close();
    graph.dispose();
    session.dispose();
    _enter(AudEngineState.disposed);
    unawaited(_states.close());
    unawaited(_notifications.close());
    if (error != null) Error.throwWithStackTrace(error, trace!);
  }

  @override
  int pump() => session.pump() + graph.pump();

  // ...........................................................................
  @override
  Future<int> measureCommandToSound({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    _checkNotDisposed();
    if (_state != AudEngineState.running) {
      throw StateError('Measure only while the engine is running');
    }
    final adopted = graph.notifications
        .where((n) => n is AudRevisionAdoptedNotification)
        .cast<AudRevisionAdoptedNotification>();
    final sentNs = AudClock.nowNs();
    final revision = graph.transaction((_) {});
    final notification = await adopted
        .firstWhere((n) => n.revision >= revision)
        .timeout(timeout);
    final latency =
        presentationTimeNs(notification.samplePosition, stream.counters) -
        sentNs;
    _commandToSound.add(latency);
    return latency;
  }

  /// The host time at which the frame at [samplePosition] reaches the
  /// output, extrapolated from the time of the last callback in [counters].
  static int presentationTimeNs(int samplePosition, AudIoCounters counters) {
    final time = counters.lastTime;
    if (time.sampleRate <= 0) return time.hostTimeNs;
    final frames = samplePosition - time.samplePosition;
    return time.hostTimeNs + (frames * 1e9 / time.sampleRate).round();
  }

  @override
  String report() {
    final format = stream.format;
    final buffer = StringBuffer()
      ..writeln('aud_audio engine report')
      ..writeln('state: ${_state.name}')
      ..writeln('backend: ${format.backend}')
      ..writeln('route: ${route.name}')
      ..writeln(
        'format: ${format.sampleRate.toStringAsFixed(0)} Hz, '
        '${format.outputChannels} out, buffer ${format.bufferFrames}, '
        'burst ${format.burstFrames}, max block ${format.maxFrames}, '
        'generation ${format.generation}',
      )
      ..writeln(
        'packages: ${_registrations.map((r) => '${r.package} '
            '${r.result}').join(', ')}',
      );
    for (final MapEntry(:key, :value) in numbers.toJson().entries) {
      buffer.writeln('$key: $value');
    }
    return buffer.toString();
  }

  // ######################
  // Private
  // ######################

  final List<AudNodePackage> _packages;
  final List<AudPackageRegistration> _registrations = [];
  final List<int> _commandToSound = [];
  final StreamController<AudEngineState> _states =
      StreamController<AudEngineState>.broadcast();
  late final StreamSubscription<AudIoNotification> _subscription;
  late final StreamSubscription<AudGraphNotification> _graphSubscription;
  final List<AudEngineExtension> _extensions = [];
  final StreamController<AudIoNotification> _notifications =
      StreamController<AudIoNotification>.broadcast();
  late AudIoStreamFfi _stream;
  bool _inputOpen = false;
  bool _changing = false;
  AudEngineState _state = AudEngineState.created;
  AudIoRoute? _route;
  int _acknowledged = 1;

  void _enter(AudEngineState state) {
    _state = state;
    _states.add(state);
  }

  void _checkNotDisposed() {
    if (_state == AudEngineState.disposed) {
      throw StateError('The engine is disposed');
    }
  }

  // ...........................................................................
  void _register() {
    for (final package in _packages) {
      final code = package is AudNativeNodePackage
          ? package.registerWith(graph.hostApi)
          : AUD_ERROR_UNSUPPORTED;
      _registrations.add(AudPackageRegistration(package.name, code));
    }
  }

  // ...........................................................................
  // The input

  /// How long the engine waits for the fade to leave the device; a device
  /// that calls back takes a fraction of it.
  static const Duration _fadeTimeout = Duration(milliseconds: 300);

  /// How long the engine waits for the first block with an input. A device
  /// that takes longer delivers later.
  static const Duration _firstBlockTimeout = Duration(seconds: 1);

  /// Puts a stream with or without the [input] in the place of the stream.
  Future<void> _changeStream({required bool input}) async {
    if (_changing) throw StateError('The input opens or closes already');
    _checkChangeable();
    _changing = true;
    try {
      if (_state != AudEngineState.running) {
        _replaceStream(input: input);
        return;
      }
      // An app that faded the graph out itself keeps it silent.
      final audible = graph.outputAudible;
      graph.fadeOutput(audible: false);
      try {
        await _faded();
        _checkNotDisposed();
        _checkChangeable();
        _replaceStream(input: input);
      } finally {
        if (audible && !graph.isDisposed) graph.fadeOutput(audible: true);
      }
      if (input) await _delivers();
    } finally {
      _changing = false;
    }
  }

  /// Throws while the stream is not the engine's to change: the system or a
  /// recovery holds it. A stream whose recovery failed can be replaced, e.g.
  /// one whose input was unplugged.
  void _checkChangeable() {
    if (_state == AudEngineState.suspended &&
        !_stream.isClosed &&
        _stream.state != AudIoState.failed) {
      throw StateError('Cannot change the input while the engine is suspended');
    }
  }

  /// Completes once the last frame of the fade has left the output.
  Future<void> _faded() {
    final options = config.graphOptions;
    final fade = options.fadeFrames > 0
        ? options.fadeFrames
        : (graph.sampleRate * 0.005).round();
    final end =
        graph.samplePosition +
        fade +
        graph.maxFrames +
        _stream.counters.lastTime.outputLatencyFrames;
    return _until(
      () => _state != AudEngineState.running || graph.samplePosition >= end,
      _fadeTimeout,
    );
  }

  /// Completes once the stream rendered a block, which carries its
  /// latencies. With the manual clock the caller renders it.
  Future<void> _delivers() async {
    if (config.manualClock) return;
    await _until(
      () =>
          _state != AudEngineState.running ||
          _stream.isClosed ||
          _stream.counters.renders > 0,
      _firstBlockTimeout,
    );
  }

  static Future<void> _until(bool Function() done, Duration timeout) async {
    final watch = Stopwatch()..start();
    while (!done() && watch.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  /// Closes the stream and opens the next. When that fails the output comes
  /// back and the error is thrown.
  void _replaceStream({required bool input}) {
    final runs =
        _state == AudEngineState.running || _state == AudEngineState.suspended;
    _suspend();
    _stream.close();
    AudIoStreamFfi? next;
    try {
      next = _open(input: input);
      _adopt(next, input: input);
      if (runs) _resumeStream();
    } catch (_) {
      next?.close();
      _inputOpen = false;
      if (input) {
        _adopt(_open(input: false), input: false);
        if (runs) _resumeStream();
      }
      rethrow;
    } finally {
      _timingChanged();
    }
  }

  /// Opens a stream that goes on with the clock of the graph. No device ran
  /// in between, so its position moves by a frame, as after a recovery: a
  /// node that needs an unbroken signal sees the gap.
  AudIoStreamFfi _open({required bool input}) => session.open(
    config.streamConfigFor(
      input: input,
      startPosition: graph.samplePosition == 0 ? 0 : graph.samplePosition + 1,
    ),
    render: renderFunction,
    user: graph.pointer.cast(),
  );

  /// Takes [stream] and prepares the graph if its format is another. An
  /// engine that is stopped or not yet prepared does so at its next start.
  void _adopt(AudIoStreamFfi stream, {required bool input}) {
    _stream = stream;
    _inputOpen = input;
    _route = null;
    final format = stream.format;
    _acknowledged = format.generation;
    if (_state == AudEngineState.created || _state == AudEngineState.stopped) {
      return;
    }
    if (format.sampleRate != graph.sampleRate ||
        format.maxFrames != graph.maxFrames) {
      graph.prepare(sampleRate: format.sampleRate, maxFrames: format.maxFrames);
    }
  }

  /// Starts the stream and renders on.
  void _resumeStream() {
    _stream.start();
    graph.resume();
    _enter(AudEngineState.running);
  }

  // ...........................................................................
  /// Acts on what concerns the stream that renders the graph and hands it
  /// on; what a stream left behind that is gone concerns nobody.
  void _onSessionNotification(AudIoNotification notification) {
    if (notification.streamId != 0 && notification.streamId != _stream.id) {
      return;
    }
    if (notification.streamId != 0) _onNotification(notification);
    if (!_notifications.isClosed) _notifications.add(notification);
  }

  void _onNotification(AudIoNotification notification) {
    if (notification.type == AudIoNotificationType.routeChanged ||
        notification.type == AudIoNotificationType.devicesChanged ||
        notification.type == AudIoNotificationType.formatChanged) {
      _route = null;
    }
    switch (notification.type) {
      case AudIoNotificationType.interrupted:
      case AudIoNotificationType.disconnected:
        _suspend();
      case AudIoNotificationType.formatChanged:
      case AudIoNotificationType.routeChanged:
      case AudIoNotificationType.resumed:
      case AudIoNotificationType.recovered:
        _reprepare(notification.generation);
      default:
        break;
    }
  }

  void _onGraphNotification(AudGraphNotification notification) {
    if (notification is AudTimeResetNotification) _timingChanged();
  }

  /// Tells the extensions that the timing starts again. They hear it from a
  /// notification, so an error goes to the zone instead of the caller.
  void _timingChanged() {
    _tell((extension) {
      try {
        extension.engineTimingChanged(this);
      } catch (e, s) {
        Zone.current.handleUncaughtError(e, s);
      }
    });
  }

  /// Calls [f] with each extension, in the order they were added.
  void _tell(void Function(AudEngineExtension extension) f) {
    List.of(_extensions).forEach(f);
  }

  void _suspend() {
    if (_state != AudEngineState.running) return;
    graph.suspend();
    _enter(AudEngineState.suspended);
  }

  /// The one sequence of lifecycle-001: suspend, prepare for the new
  /// format, resume, acknowledge. The graph is prepared only while the
  /// stream holds it - after a new generation of the format, until it is
  /// acknowledged - so the audio thread never renders a graph that is being
  /// prepared; without a new format the graph just resumes.
  void _reprepare(int generation) {
    final format = stream.format;
    final held = format.generation != _acknowledged;
    if (_state == AudEngineState.running ||
        _state == AudEngineState.suspended) {
      _suspend();
      if (held) {
        graph.prepare(
          sampleRate: format.sampleRate,
          maxFrames: format.maxFrames,
        );
      }
      graph.resume();
      _enter(AudEngineState.running);
    } else if (_state == AudEngineState.prepared && held) {
      graph.prepare(sampleRate: format.sampleRate, maxFrames: format.maxFrames);
    } else if (held) {
      // Stopped or created: the next prepare acknowledges the format.
      return;
    }
    if (held) {
      _acknowledge(format);
      _timingChanged();
    }
  }

  void _acknowledge(AudIoStreamFormat format) {
    stream.acknowledge(format.generation);
    _acknowledged = format.generation;
  }

  AudIoRoute _readRoute() {
    final id = stream.format.outputDeviceId;
    for (final device in session.devices) {
      if (device.id == id) return device.route;
    }
    return AudIoRoute.unknown;
  }
}
