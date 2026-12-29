// @license
// Copyright (c) Audanika. All Rights Reserved.
//
// Use of this source code is governed by terms that can be
// found in the LICENSE file in the root of this package.

import 'dart:isolate';

import 'package:aud_dsp_sampler/testing.dart';
import 'package:path_provider/path_provider.dart';

// #############################################################################
/// The instruments of the sampler page, generated on the device
/// (scope-002): the samples of [AudSfzTestInstrument] with three settings
/// of envelope and filter, and once more on [manyRegions] regions, each an
/// SFZ text against the instrument's directory.
abstract final class Instruments {
  /// Writes the samples into the temporary directory and completes with
  /// the instrument. Computing them takes a moment, so another isolate
  /// writes them while the UI goes on.
  static Future<AudSfzTestInstrument> write() async {
    final temporary = await getTemporaryDirectory();
    return _writeOnIsolate('${temporary.path}/$_directory');
  }

  /// The SFZ text of the instrument [index]. Throws a [StateError] when
  /// the envelope and the filter of [AudSfzTestInstrument.sfz] are no
  /// longer where the other instruments replace them.
  static String sfz(int index) => switch (index) {
    0 => AudSfzTestInstrument.sfz,
    1 => _withGlobal(
      'ampeg_attack=0.002 ampeg_decay=0.6 ampeg_sustain=0 '
      'ampeg_release=0.15\n'
      'fil_type=lpf_2p cutoff=600 resonance=6 fil_veltrack=3600 '
      'fileg_decay=0.25 fileg_sustain=0 fileg_depth=3600 cutoff_oncc1=2400',
    ),
    many => _manyRegions,
    _ => _withGlobal(
      'ampeg_attack=0.08 ampeg_decay=0.5 ampeg_sustain=80 '
      'ampeg_release=0.8\n'
      'fil_type=lpf_4p cutoff=350 fil_veltrack=1200 cutoff_oncc1=3600',
    ),
  };

  /// The region of the instrument [index] that plays [note] at [velocity],
  /// counted from 0 in the SFZ text; null when none does.
  static int? regionOf(int index, {required int note, required int velocity}) {
    if (index == many) {
      if (note < _lowestKey || note >= _lowestKey + _keys) return null;
      return (note - _lowestKey) * _layers + velocity * _layers ~/ 128;
    }
    // The first region whose highest key is not below the note.
    const roots = AudSfzTestInstrument.rootKeys;
    for (var i = 0; i < roots.length - 1; i++) {
      if (note <= (roots[i] + roots[i + 1]) ~/ 2) return i;
    }
    return roots.length - 1;
  }

  // ...........................................................................
  /// The names of the instruments.
  static const List<String> names = [
    'Saw pad',
    'Pluck',
    'Mellow',
    '2,000 regions',
  ];

  /// The index of the instrument with [manyRegions] regions.
  static const int many = 3;

  /// The regions of the instrument [many]: a key each, in layers by velocity.
  static const int manyRegions = _keys * _layers;

  // ######################
  // Private
  // ######################

  // The directory of the samples in the temporary directory.
  static const String _directory = 'aud_test_instrument';

  // The keys and the velocity layers of the instrument with many regions.
  static const int _lowestKey = 24;
  static const int _keys = 100;
  static const int _layers = 20;

  // The head of the test instrument with a region for each key and layer. A
  // note still plays one region, so the number of regions alone counts.
  static String get _manyRegions {
    final regions = StringBuffer(
      AudSfzTestInstrument.sfz.split('<region>').first,
    );
    for (var key = _lowestKey; key < _lowestKey + _keys; key++) {
      final root =
          AudSfzTestInstrument.rootKeys[regionOf(0, note: key, velocity: 1)!];
      for (var layer = 0; layer < _layers; layer++) {
        // The velocities regionOf gives this layer.
        final low = (layer * 128 / _layers).ceil();
        final high = ((layer + 1) * 128 / _layers).ceil() - 1;
        regions.writeln(
          '<region> sample=${AudSfzTestInstrument.sampleName(root)} '
          'lokey=$key hikey=$key pitch_keycenter=$root '
          'lovel=$low hivel=$high',
        );
      }
    }
    return regions.toString();
  }

  // The envelope and the filter of the test instrument: from its attack to
  // its first region.
  static final RegExp _envelopeAndFilter = RegExp(
    r'ampeg_attack[\s\S]*?(?=<region>)',
  );

  // Writes the samples into [directory] on another isolate. A static
  // method, so that the closure takes nothing to the isolate but the
  // directory.
  static Future<AudSfzTestInstrument> _writeOnIsolate(String directory) =>
      Isolate.run(() => AudSfzTestInstrument.write(directory));

  // The test instrument with [opcodes] for its envelope and its filter.
  static String _withGlobal(String opcodes) {
    final sfz = AudSfzTestInstrument.sfz;
    final replaced = sfz.replaceFirst(_envelopeAndFilter, '$opcodes\n');
    if (replaced == sfz) {
      throw StateError(
        'AudSfzTestInstrument.sfz has no envelope before its regions: '
        'the instruments of the sampler page cannot replace it',
      );
    }
    return replaced;
  }
}
