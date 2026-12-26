// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

// The loop sliders and the messages to 2,000 regions on the sampler page, on
// the null device, which plays nothing:
//
//   flutter test integration_test/sampler_controls_test.dart -d <device>

import 'package:aud_audio/aud_audio.dart';
import 'package:aud_audio_example/instruments.dart';
import 'package:aud_audio_example/main.dart';
import 'package:aud_audio_example/sampler_page.dart';
import 'package:aud_dsp_sampler/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('knows the region of a note in every instrument', () {
    for (var index = 0; index < Instruments.names.length; index++) {
      final regions = Instruments.sfz(index).split('<region>').skip(1).toList();
      int value(String region, String opcode, int missing) => int.parse(
        RegExp('\\b$opcode=(\\d+)').firstMatch(region)?.group(1) ?? '$missing',
      );
      for (var note = 0; note < 128; note++) {
        for (final velocity in const [1, 6, 7, 64, 121, 122, 127]) {
          final played = [
            for (final (i, region) in regions.indexed)
              if (note >= value(region, 'lokey', 0) &&
                  note <= value(region, 'hikey', 127) &&
                  velocity >= value(region, 'lovel', 0) &&
                  velocity <= value(region, 'hivel', 127))
                i,
          ];
          expect(
            [?Instruments.regionOf(index, note: note, velocity: velocity)],
            played,
            reason: '${Instruments.names[index]}, note $note at $velocity',
          );
        }
      }
    }
    expect(Instruments.manyRegions, 2000);
  });

  testWidgets('moves a loop under a note and sends 2,000 releases', (
    tester,
  ) async {
    await tester.pumpWidget(
      const EngineApp(
        config: AudEngineConfig(backend: AudIoBackend.nullDevice),
      ),
    );
    await tester.tap(find.byKey(const Key('page-sampler')));
    await tester.pump();
    final page = tester.state<SamplerPageState>(find.byType(SamplerPage));
    final graph = page.engine.graph;

    Future<void> until(bool Function() condition) async {
      final end = DateTime.now().add(const Duration(seconds: 15));
      while (!condition()) {
        if (DateTime.now().isAfter(end)) fail('timed out');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
    }

    // What sfizz answers to a message without arguments.
    Future<List<Object?>> ask(String path) async {
      List<Object?>? answer;
      final messages = graph.messages.listen((message) {
        if (message.path == path) answer = message.arguments;
      });
      graph.sendMessage(page.node!, AudOscMessage(path));
      await until(() => answer != null);
      await messages.cancel();
      return answer!;
    }

    int frames(Object? value) =>
        value is AudOscInt64 ? value.value : value! as int;

    await until(() => page.load != null && !page.load!.isRunning);
    expect(page.load!.succeeded, isTrue, reason: page.load!.message);
    page.engine.start();

    // A key that is held chooses the region of the sliders.
    page.playKey(60, 100);
    await until(() => page.voices == 1);
    expect(page.region, 2);
    page.setLoop(start: 12000);
    page.setLoop(end: 30000);
    expect(page.loop, (12000, 30000));
    final range = await ask('/region2/loop_range');
    expect(range.map(frames), [12000, 30000]);
    expect((await ask('/region2/loop_crossfade')).single, closeTo(0.02, 1e-6));
    // The loop never gets shorter than a tenth of a second.
    page.setLoop(end: 0);
    expect(page.loop, (12000, 12000 + SamplerPageState.shortestLoop - 1));

    // The sliders themselves.
    final end = find.byKey(const Key('loop-end'));
    await tester.scrollUntilVisible(
      end,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    final box = tester.getRect(end);
    await tester.tapAt(Offset(box.left + box.width * 0.75, box.center.dy));
    await tester.pump();
    expect(page.loop.$2, closeTo(0.75 * AudSfzTestInstrument.frames, 2000));

    // The note goes on through all of it.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 1)),
    );
    await until(() => page.voices == 1);
    page.noteOff(60);
    expect(page.refused, 0);

    // The release of every region of the large instrument.
    await tester.runAsync(() => page.sendReleases(count: 20));
    await tester.pump();
    expect(page.instrumentIndex, Instruments.many);
    expect(page.regions, Instruments.manyRegions);
    expect(
      page.releaseReport,
      startsWith('20 messages to 2000 regions in 2 s: '),
    );
    expect(page.releaseReport, contains(' 0 refused'));
    expect(page.isSendingReleases, isFalse);
    expect(page.autoPlaying, isFalse);
    for (final region in const [0, 1999]) {
      expect(
        (await ask('/region$region/ampeg_release')).single,
        closeTo(0.5, 1e-6),
      );
    }
    debugPrint(page.releaseReport);

    // Stopped before its first message, and no second run beside the first.
    await tester.runAsync(() async {
      final run = page.sendReleases(count: 20);
      page.stopReleases();
      expect(page.isSendingReleases, isTrue);
      await page.sendReleases(count: 20);
      expect(page.releaseReport, isNull);
      await run;
    });
    await tester.pump();
    expect(page.releaseReport, startsWith('0 messages '));
    expect(page.isSendingReleases, isFalse);
    expect(page.engine.counters.renderErrors, 0);
    page.engine.stop();
  });
}
