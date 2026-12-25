// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'package:aud_audio_io/aud_audio_io.dart';

// #############################################################################
/// Where an engine plays and records: the devices the app chose, those the
/// engine is on, and the channels they lack.
class AudRouting {
  /// Creates a routing.
  const AudRouting({
    this.chosenOutput,
    this.chosenInput,
    this.output,
    this.input,
    this.outputFellBack = false,
    this.inputFellBack = false,
    this.missingOutputs = const [],
    this.missingInputs = const [],
  });

  // ...........................................................................
  /// The id of the output the app chose; null: the default output.
  final String? chosenOutput;

  /// The id of the input the app chose; null: the default input.
  final String? chosenInput;

  /// The device the engine plays on; null while the system does not list it.
  final AudIoDevice? output;

  /// The device the engine records from; null while the input is closed.
  final AudIoDevice? input;

  /// Whether the chosen output went and the engine plays on the default one.
  /// It stays there when the device returns, until the app chooses again.
  final bool outputFellBack;

  /// Whether the chosen input went and the engine records from the default
  /// one; as [outputFellBack].
  final bool inputFellBack;

  /// The routes of the output buses to channels [output] does not have; they
  /// are silent.
  final List<AudChannelRoute> missingOutputs;

  /// The routes of the input buses to channels [input] does not have; they
  /// are silent.
  final List<AudChannelRoute> missingInputs;

  // ...........................................................................
  @override
  bool operator ==(Object other) =>
      other is AudRouting &&
      other.chosenOutput == chosenOutput &&
      other.chosenInput == chosenInput &&
      other.output == output &&
      other.input == input &&
      other.outputFellBack == outputFellBack &&
      other.inputFellBack == inputFellBack &&
      AudChannelMap(other.missingOutputs) == AudChannelMap(missingOutputs) &&
      AudChannelMap(other.missingInputs) == AudChannelMap(missingInputs);

  @override
  int get hashCode => Object.hash(
    chosenOutput,
    chosenInput,
    output,
    input,
    outputFellBack,
    inputFellBack,
    Object.hashAll(missingOutputs),
    Object.hashAll(missingInputs),
  );

  @override
  String toString() {
    String side(
      AudIoDevice? device,
      bool fellBack,
      List<AudChannelRoute> missing,
    ) => [
      device?.name ?? 'none',
      if (fellBack) 'fell back',
      if (missing.isNotEmpty) 'missing ${missing.join(', ')}',
    ].join(', ');
    return 'AudRouting(output: '
        '${side(output, outputFellBack, missingOutputs)}; input: '
        '${side(input, inputFellBack, missingInputs)})';
  }
}
