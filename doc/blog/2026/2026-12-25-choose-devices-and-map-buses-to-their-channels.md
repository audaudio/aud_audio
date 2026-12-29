<!--
@license
Copyright (c) Audanika. All Rights Reserved.

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Choose devices and map buses to their channels

## Motivation

- The engine played on the default output and heard the default input, two
  channels wide. An app could not offer a choice, and a second pair of outputs -
  a cue mix, a click for the drummer - was out of reach.

## Strategy

- The choice belongs to the engine, not to the graph: a document plays on another
  computer with other devices.
- Keep nodes, parameters, transport and clock through every change.
- One value, `AudRouting`, says what is chosen, in use and missing.
- Without buses in the config nothing changes for existing apps.

## The choice

- `devices` and `deviceChanges` list what is there, `chooseOutput`,
  `chooseInput` and `openInput(deviceId:)` take one while the engine plays.
- The output fades out, the stream reopens, the output fades in. A device of
  another rate prepares the graph again.
- A device that does not open leaves the engine on the last one, and the call
  throws what the device said.
- One change at a time: a second call meanwhile throws a `StateError`.

## The fall-back

```mermaid
flowchart LR
  A[chosen device plays] -->|cable pulled| B[default device plays]
  B -->|chooseOutput| A
  B -->|device comes back| B
```

- Only the direction whose device went falls back, and `routing` says so until
  the app chooses again. The engine does not return by itself.
- An output the config names and nobody plugged in falls back at the start; an
  input that is missing does not open, since a recording of the wrong microphone
  is worse than none.

## The buses

- `outputBuses` and `inputBuses` give `graph.io` a bus per entry;
  `setOutputMap` and `setInputMap` lead them to the channels of the device.
- By default the outputs lie on top of each other on the first channels, and the
  inputs take one channel after the other.

## Dependency updates

- `aud_audio_io` changes the devices of a running stream, opens wide devices
  whole and carries out the maps.

## Proof

- The tests run on a null device with an interface of eight channels that comes
  and goes: the change while a tone sounds, a pulled device, a failing one,
  another rate, an interruption meanwhile, a disposed engine.
- Two mono buses on the inputs 1 and 5 hold the same frames.
- An older test bound the way of the transport to how fast the computer renders;
  it now compares it with the sample clock.

## Open Points

- No interface of more than two channels was heard yet.
- Whether a bus on missing channels shall stay silent, as now, or fold into the
  first two.
