<!--
@license
Copyright (c) Audanika. All Rights Reserved.

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Open an input beside the running output

## Motivation

- The engine opened an output only. An app that plays through it had to open a
  second stream for a microphone, with a clock of its own, and nothing told
  where a recorded sound belongs in what was played.

## Strategy

- One duplex stream while an input is open, one output stream while none is, and
  a change between them that is not heard.
- Keep everything the app built: nodes, parameters, transport and clock.

## The change of the stream

```mermaid
sequenceDiagram
  App->>Engine: openInput()
  Engine->>Graph: fadeOutput(audible: false)
  Engine->>Engine: wait until the fade left the device
  Engine->>IO: close the output stream
  Engine->>IO: open a duplex stream, startPosition
  Engine->>Graph: fadeOutput(audible: true)
  Engine-->>App: once the input delivers
```

- An app that had faded the graph out itself finds it silent afterwards.
- When the input does not open, the output stream comes back and the call throws
  what the input said.
- `closeInput` goes the same way back.
- `notifications` is one stream of events, whichever audio stream runs.

## The clock

- The sample clock goes on, so that times from before the change stay valid. The
  plan had let it begin at 0 again; every scheduled event would have moved.
- The new stream begins one frame late on purpose. The leap tells a node that
  records that the signal broke there.

## The round trip

- `roundTripFrames` is the output latency plus the input latency the stream
  reported with its last block: how many frames later than the graph rendered
  it a sound is back at the input.
- `measurement` in the config asks iOS for an input without its processing.

## Proof

- 148 tests on the null device, which hands its output to its input: the change
  while a tone sounds, a rate that changes with it, an input that fails, calls
  in the middle of a change, a disposed engine.

## Open Points

- A person has to listen for a click on a real device.
- The latencies are what the device reports; how far they are off shows a cable
  from the output to the input.
