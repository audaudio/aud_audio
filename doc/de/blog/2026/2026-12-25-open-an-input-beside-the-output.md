<!--
@license
Copyright (c) Audanika. All Rights Reserved.

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Einen Eingang neben dem laufenden Ausgang öffnen

## Motivation

- Die Engine öffnete nur einen Ausgang. Eine App, die über sie spielt, musste
  für ein Mikrofon einen zweiten Stream mit eigener Uhr öffnen, und nichts
  sagte, wohin ein aufgenommener Klang im Gespielten gehört.

## Strategie

- Ein Duplex-Stream, solange ein Eingang offen ist, ein Ausgabe-Stream, solange
  keiner es ist, und ein Wechsel dazwischen, den man nicht hört.
- Alles behalten, was die App gebaut hat: Knoten, Parameter, Transport und Uhr.

## Der Wechsel des Streams

```mermaid
sequenceDiagram
  App->>Engine: openInput()
  Engine->>Graph: fadeOutput(audible: false)
  Engine->>Engine: warten, bis die Rampe das Gerät verließ
  Engine->>IO: Ausgabe-Stream schließen
  Engine->>IO: Duplex-Stream öffnen, startPosition
  Engine->>Graph: fadeOutput(audible: true)
  Engine-->>App: sobald der Eingang liefert
```

- Eine App, die den Graphen selbst ausgeblendet hatte, findet ihn danach still.
- Öffnet der Eingang nicht, kommt der Ausgabe-Stream zurück, und der Aufruf
  wirft, was der Eingang sagte.
- `closeInput` geht denselben Weg zurück.
- `notifications` ist ein Strom von Ereignissen, gleich welcher Audio-Stream
  läuft.

## Die Uhr

- Die Sample-Uhr läuft weiter, damit Zeiten von vor dem Wechsel gelten. Der Plan
  ließ sie wieder bei 0 beginnen; jedes geplante Ereignis wäre verrutscht.
- Der neue Stream beginnt absichtlich einen Frame zu spät. Der Sprung sagt einem
  Knoten, der aufnimmt, dass das Signal dort abriss.

## Der Rundweg

- `roundTripFrames` ist die Ausgangs- plus die Eingangslatenz, die der Stream
  mit seinem letzten Block meldete: um wie viele Frames später, als der Graph
  ihn renderte, ein Klang wieder am Eingang ist.
- `measurement` in der Konfiguration bittet iOS um einen Eingang ohne seine
  Bearbeitung.

## Nachweis

- 148 Tests auf dem Null-Gerät, das seinen Ausgang an den Eingang gibt: der
  Wechsel, während ein Ton klingt, eine Rate, die sich dabei ändert, ein
  Eingang, der scheitert, Aufrufe mitten im Wechsel, eine beendete Engine.

## Offene Punkte

- Ein Mensch muss auf einem echten Gerät hören, ob es klickt.
- Die Latenzen sind, was das Gerät meldet; wie weit sie danebenliegen, zeigt ein
  Kabel vom Ausgang zum Eingang.
