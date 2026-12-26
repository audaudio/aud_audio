<!--
@license
Copyright (c) Audanika. All Rights Reserved.

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Move a loop and send releases in the example

## Motivation

- The sampler takes messages while its notes sound: a loop moves under a held
  note, and one message reaches every region. Tests prove that on the null
  device, but whether it clicks is for a person to hear, and whether a phone
  keeps up is for a phone to show.
- The sampler page had no control for either.

## Strategy

- Give the page the two controls and let it tell what it measured, so that
  nobody needs a debugger next to the device.
- Generate everything on the device, as the page did before: no new samples.
- Keep to the public API of the engine and the sampler.

## The loop

- The key that was played last chooses the region. Two sliders set the first and
  the last frame of its loop, and the notes that sound follow.
- The loop never gets shorter than a tenth of a second; the end the finger does
  not move stays where it is.
- A loop that was moved gets a crossfade of 20 ms, since its ends no longer fit
  each other.
- A text below the sliders says what is to be expected: an end moved far to the
  left takes the voice back at once, without a crossfade.

## 2,000 regions

- A fourth instrument has 100 keys with 20 velocity layers each on the samples
  of the first. A note still plays one region, so the number of regions alone
  makes the difference.
- The button sends the release to all of them ten times a second for a minute,
  another value each time, while the auto-play holds notes.
- Afterwards the page shows the late callbacks, the overruns, the refused
  messages and the longest render next to the time of a block.
- The engine does not count late renders as such; late callbacks and overruns
  are what a listener would notice.

## Dependency updates

- `aud_dsp_sampler` 1.1.0 brings the messages to one region or to all of them.

## Proof

- `sampler_controls_test.dart` runs on the null device, silent. It compares the
  region of every note and velocity with the SFZ text, moves the loop under a
  held note and asks the sampler for the loop it has.
- Twenty messages to 2,000 regions on the iPad simulator, in two runs: at most
  one late callback, no overrun, no refused message, the longest render below
  half a millisecond of the 5.3 ms a block has.
- A run that is stopped ends before the next one begins.

## Open Points

- A person has to move the loop and listen on a real device.
- The minute with 2,000 regions has not run on a phone yet.
