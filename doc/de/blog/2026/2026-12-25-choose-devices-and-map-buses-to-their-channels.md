<!--
@license
Copyright (c) Audanika. All Rights Reserved.

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Geräte wählen und Busse auf ihre Kanäle legen

## Motivation

- Die Engine spielte auf dem Standardausgang und hörte den Standardeingang, zwei
  Kanäle breit. Eine App konnte keine Wahl anbieten, und ein zweites Paar
  Ausgänge - ein Vorhörmix, ein Klick für den Schlagzeuger - war unerreichbar.

## Strategie

- Die Wahl gehört der Engine, nicht dem Graphen: Ein Dokument spielt auf einem
  anderen Rechner mit anderen Geräten.
- Knoten, Parameter, Transport und Uhr überstehen jeden Wechsel.
- Ein Wert, `AudRouting`, sagt, was gewählt ist, benutzt wird und fehlt.
- Ohne Busse in der Konfiguration ändert sich für bestehende Apps nichts.

## Die Wahl

- `devices` und `deviceChanges` listen, was da ist; `chooseOutput`,
  `chooseInput` und `openInput(deviceId:)` nehmen eines, während die Engine
  spielt.
- Der Ausgang blendet aus, der Stream öffnet neu, der Ausgang blendet ein. Ein
  Gerät mit anderer Rate lässt den Graphen neu vorbereiten.
- Öffnet ein Gerät nicht, bleibt die Engine auf dem letzten, und der Aufruf
  wirft, was das Gerät sagte.
- Ein Wechsel nach dem anderen: Ein zweiter Aufruf währenddessen wirft einen
  `StateError`.

## Das Ausweichen

```mermaid
flowchart LR
  A[gewähltes Gerät spielt] -->|Kabel gezogen| B[Standardgerät spielt]
  B -->|chooseOutput| A
  B -->|Gerät kommt zurück| B
```

- Nur die Richtung, deren Gerät verschwand, weicht aus, und `routing` sagt es,
  bis die App neu wählt. Von selbst kehrt die Engine nicht zurück.
- Ein Ausgang aus der Konfiguration, der nicht angeschlossen ist, weicht beim
  Start aus; ein fehlender Eingang öffnet nicht, denn eine Aufnahme mit dem
  falschen Mikrofon ist schlimmer als keine.

## Die Busse

- `outputBuses` und `inputBuses` geben `graph.io` je Eintrag einen Bus;
  `setOutputMap` und `setInputMap` führen sie zu den Kanälen des Geräts.
- Ohne Map liegen die Ausgänge übereinander auf den ersten Kanälen, und die
  Eingänge nehmen einen Kanal nach dem anderen.

## Aktualisierte Abhängigkeiten

- `aud_audio_io` wechselt die Geräte eines laufenden Streams, öffnet breite
  Geräte ganz und führt die Maps aus.

## Nachweis

- Die Tests laufen auf einem Null-Gerät mit einem Interface von acht Kanälen,
  das kommt und geht: der Wechsel, während ein Ton klingt, ein gezogenes Gerät,
  eines, das scheitert, eine andere Rate, eine Unterbrechung dabei, eine
  beendete Engine.
- Zwei Mono-Busse an den Eingängen 1 und 5 tragen dieselben Frames.
- Ein älterer Test band den Weg des Transports daran, wie schnell der Rechner
  rendert; er vergleicht ihn nun mit der Sample-Uhr.

## Offene Punkte

- Noch hat niemand ein Interface mit mehr als zwei Kanälen gehört.
- Ob ein Bus auf fehlenden Kanälen still bleibt, wie jetzt, oder in die ersten
  beiden gemischt wird.
