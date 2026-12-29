// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.
import 'package:aud_audio/aud_audio.dart';
import 'package:test/test.dart';

void main() {
  group('AudRouting', () {
    const interface = AudIoDevice(
      id: 'usb',
      name: 'Interface',
      directions: AudIoDirection.duplex,
      maxOutputChannels: 8,
      maxInputChannels: 8,
    );
    const route = AudChannelRoute(bus: 1, busChannel: 0, deviceChannel: 8);

    AudRouting routing({
      String? chosenOutput = 'usb',
      String? chosenInput = 'usb',
      AudIoDevice? output = interface,
      AudIoDevice? input = interface,
      bool outputFellBack = false,
      bool inputFellBack = false,
      List<AudChannelRoute> missingOutputs = const [route],
      List<AudChannelRoute> missingInputs = const [route],
    }) => AudRouting(
      chosenOutput: chosenOutput,
      chosenInput: chosenInput,
      output: output,
      input: input,
      outputFellBack: outputFellBack,
      inputFellBack: inputFellBack,
      missingOutputs: List.of(missingOutputs),
      missingInputs: List.of(missingInputs),
    );

    test('is the default devices without a choice', () {
      const routing = AudRouting();
      expect(routing.chosenOutput, isNull);
      expect(routing.chosenInput, isNull);
      expect(routing.output, isNull);
      expect(routing.input, isNull);
      expect(routing.outputFellBack, isFalse);
      expect(routing.inputFellBack, isFalse);
      expect(routing.missingOutputs, isEmpty);
      expect(routing.missingInputs, isEmpty);
    });

    test('equals a routing with the same values', () {
      expect(routing(), routing());
      expect(routing().hashCode, routing().hashCode);
      for (final other in [
        routing(chosenOutput: null),
        routing(chosenInput: null),
        routing(output: null),
        routing(input: null),
        routing(outputFellBack: true),
        routing(inputFellBack: true),
        routing(missingOutputs: const []),
        routing(missingInputs: const []),
      ]) {
        expect(routing(), isNot(other));
      }
    });

    test('toString() names the devices and what is missing', () {
      expect(
        routing(
          input: null,
          outputFellBack: true,
          missingInputs: const [],
        ).toString(),
        'AudRouting(output: Interface, fell back, missing 1.0 ↔ 8; '
        'input: none)',
      );
    });
  });
}
