// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'dart:async';

import 'package:aud_audio_core/aud_audio_core.dart';
import 'package:aud_audio_graph/aud_audio_graph.dart';
import 'package:aud_audio_io/aud_audio_io.dart';

import 'aud_engine_config.dart';
import 'aud_engine_extension.dart';
import 'aud_engine_factory_stub.dart'
    if (dart.library.ffi) 'aud_engine_factory_native.dart'
    as platform_factory;
import 'aud_engine_numbers.dart';
import 'aud_engine_state.dart';
import 'aud_node_package.dart';
import 'aud_routing.dart';

// #############################################################################
/// The Audanika Audio Engine: a graph of `aud_audio_graph` rendered by an
/// output stream of `aud_audio_io`, with the DSP packages of the app, and
/// on demand with an input beside the output ([openInput]).
///
/// The engine opens a session and a stream, creates the graph and hands
/// the graph's render function to the stream. It keeps the lifecycle of
/// decision lifecycle-001: changes of the format or the route,
/// interruptions and lost devices all run one sequence - suspend the
/// graph, prepare it for the new rate and block size, resume it,
/// acknowledge the format to the stream - while the stream holds the
/// graph and plays silence. The transport, the graph and its nodes survive.
///
/// One API on every platform (web-001): on native platforms the engine is
/// an `AudEngineFfi` of `aud_audio_ffi.dart`; the web has no engine until
/// S5.
abstract interface class AudEngine {
  /// Opens the engine with [config]; [packages] register their node types
  /// at the start; [platform] replaces what the platform adds to the
  /// session (tests).
  factory AudEngine({
    AudEngineConfig config = const AudEngineConfig(),
    List<AudNodePackage> packages = const [],
    AudIoPlatform? platform,
  }) => platform_factory.createEngine(
    config: config,
    packages: packages,
    platform: platform,
  );

  // ...........................................................................
  /// The configuration.
  AudEngineConfig get config;

  /// The state.
  AudEngineState get state;

  /// Every state the engine enters, in order.
  Stream<AudEngineState> get states;

  /// The session of the engine.
  AudIoSession get session;

  /// The stream that renders the graph. [openInput] and [closeInput] put
  /// another in its place, whose counters start anew; [notifications] goes
  /// on across them.
  AudIoStream get stream;

  /// The notifications of the session and of the stream that renders the
  /// graph, whichever it is: the permission, interruptions, changes of the
  /// route and the format. The engine has acted on one before it is here.
  Stream<AudIoNotification> get notifications;

  /// The graph.
  AudGraph get graph;

  /// The format of the stream.
  AudIoStreamFormat get format;

  /// The route the output plays through.
  AudIoRoute get route;

  /// The counters of the stream.
  AudIoCounters get counters;

  /// The statistics of the graph.
  AudGraphStats get stats;

  /// The timing of the engine as its last block saw it, for the control
  /// side (midi-003): the fitted output time of the block, the output
  /// latency the stream reported and the longest period between two
  /// renders; not valid before the first block.
  AudGraphTiming get timing;

  /// The node types the graph knows: its own and those of the packages.
  List<AudNodeDescriptor> get nodeTypes;

  /// The outcome of each package's registration; empty before [prepare].
  List<AudPackageRegistration> get registrations;

  /// Render time, xruns and the command-to-sound latencies measured so far.
  AudEngineNumbers get numbers;

  /// The extensions, in the order they were added.
  List<AudEngineExtension> get extensions;

  // ...........................................................................
  /// Whether the input is open.
  bool get isInputOpen;

  /// The frames from the moment the graph renders a sound to the moment the
  /// same sound, played by the output and heard by the input, is back at the
  /// input bus: the output latency plus the input latency that the stream
  /// reported with its last block. 0 while the input is closed.
  int get roundTripFrames;

  /// Opens the input beside the output, on one clock: the output buses of
  /// `graph.io` as a source then carry what the input hears. Needs
  /// [AudEngineConfig.inputChannels] or [AudEngineConfig.inputBuses] and the
  /// microphone permission; ask for it with `session.requestPermission()`.
  ///
  /// The input is the one chosen last, by [AudEngineConfig.inputDeviceId] or
  /// [chooseInput]; [deviceId] chooses another.
  ///
  /// The engine fades the output out, changes the stream and fades in again,
  /// unless the app had faded the graph out itself. The nodes, their
  /// parameters and the transport stay, and the sample clock goes on where
  /// it stood. While the engine runs the future completes once the input
  /// delivers, so that [roundTripFrames] holds.
  ///
  /// Throws an [AudIoException] without the permission or when the input
  /// does not open - the output plays on then -, a [StateError] when it is
  /// open already, while it opens or closes, for an engine without input
  /// channels, and while an interruption or a recovery holds the engine.
  Future<void> openInput({String? deviceId});

  /// Closes the input as [openInput] opens it; does nothing when it is
  /// closed.
  Future<void> closeInput();

  // ...........................................................................
  /// The devices of the platform with their channels and rates.
  List<AudIoDevice> get devices;

  /// The devices whenever one comes or goes.
  Stream<List<AudIoDevice>> get deviceChanges;

  /// Whether [chooseOutput] can choose; false on iOS, where the system
  /// routes the output.
  bool get choosesOutput;

  /// The devices the app chose, those the engine is on, and the routes they
  /// have no channel for.
  AudRouting get routing;

  /// The [routing] whenever it changes: by a choice, a new map, a device that
  /// goes, a new default device, an input that opens or closes.
  Stream<AudRouting> get routingChanges;

  /// Plays on the output [deviceId]; null follows the default output.
  ///
  /// The engine fades the output out, changes the device and fades in again,
  /// unless the app had faded the graph out itself. The nodes, their
  /// parameters and the transport stay and the clock goes on; the graph is
  /// prepared again when the rate is another. An engine that does not run
  /// changes at once. The future completes when the device plays.
  ///
  /// Throws an [AudIoException] for a device that is not there or does not
  /// open - the engine plays on where it was -, a [StateError] while another
  /// change of a device or of the input goes on, and while an interruption or
  /// a recovery holds the engine.
  /// Throws an [UnsupportedError] for a device where the system chooses the
  /// output ([choosesOutput]).
  ///
  /// When the device goes later, the engine plays on the default output and
  /// [routing] says so. It does not go back by itself.
  Future<void> chooseOutput(String? deviceId);

  /// Records from the input [deviceId]; null follows the default input. While
  /// the input is closed the choice holds for the next [openInput].
  ///
  /// The engine fades the output out, changes the device and fades in again,
  /// unless the app had faded the graph out itself. The nodes, their
  /// parameters and the transport stay and the clock goes on; the graph is
  /// prepared again when the rate is another. An engine that does not run
  /// changes at once. The future completes when the device plays.
  ///
  /// Throws an [AudIoException] for a device that is not there or does not
  /// open - the engine plays on where it was -, a [StateError] while another
  /// change of a device or of the input goes on, and while an interruption or
  /// a recovery holds the engine.
  /// When the device goes later, the engine records from the default input
  /// and [routing] says so. It does not go back by itself.
  Future<void> chooseInput(String? deviceId);

  /// Moves the output buses to other channels of the device, with a fade of
  /// 5 ms while the engine plays. Two buses on the same channel add up; a
  /// route to a channel the device does not have is silent and among
  /// [AudRouting.missingOutputs].
  ///
  /// Throws a [StateError] for an engine without
  /// [AudEngineConfig.outputBuses] and an [ArgumentError] for a map the buses
  /// cannot have.
  void setOutputMap(AudChannelMap map);

  /// Lets the input buses record other channels of the device, as
  /// [setOutputMap] does for the output; every bus hears the same block. The
  /// map holds for the next [openInput] while the input is closed. Needs
  /// [AudEngineConfig.inputBuses].
  void setInputMap(AudChannelMap map);

  // ...........................................................................
  /// Adds [extension]; it hears the lifecycle from now on and is told
  /// before the engine disposes the graph.
  void addExtension(AudEngineExtension extension);

  /// Removes [extension]; the engine no longer tells it anything.
  void removeExtension(AudEngineExtension extension);

  // ...........................................................................
  /// Registers the packages and prepares the graph for the format of the
  /// stream.
  void prepare();

  /// Starts the graph and the stream; prepares first if needed.
  void start();

  /// Stops the stream and the graph: start-up in reverse.
  void stop();

  /// Stops and releases the stream, the graph and the session.
  void dispose();

  /// Takes the notifications of the session and the graph when the
  /// configuration does not listen; returns how many were taken. With
  /// `AudEngineConfig.listen` the native threads wake the engine instead.
  int pump();

  // ...........................................................................
  /// Measures the command-to-sound latency once: from the host time of an
  /// empty transaction to the presentation time of the first block that
  /// renders it. The engine must be running.
  Future<int> measureCommandToSound({
    Duration timeout = const Duration(seconds: 2),
  });

  /// A text of the state, the format, the route and the numbers, for a
  /// report the user copies.
  String report();
}
