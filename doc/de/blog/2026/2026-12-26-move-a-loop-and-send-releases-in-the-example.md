<!--
@license
Copyright (c) Audanika. All Rights Reserved.

Use of this source code is governed by terms that can be
found in the LICENSE file in the root of this package.
-->

# Im Beispiel einen Loop verschieben und Releases senden

## Motivation

- Der Sampler nimmt Nachrichten an, während seine Noten klingen: Ein Loop
  wandert unter einer gehaltenen Note, und eine Nachricht erreicht jede Region.
  Tests belegen das auf dem Null-Gerät. Ob es klickt, muss aber ein Mensch
  hören, und ob ein Telefon mitkommt, muss ein Telefon zeigen.
- Die Sampler-Seite hatte für beides kein Bedienelement.

## Strategie

- Der Seite beide Bedienelemente geben und sie sagen lassen, was sie gemessen
  hat, damit neben dem Gerät niemand einen Debugger braucht.
- Alles auf dem Gerät erzeugen, wie die Seite es schon tat: keine neuen Samples.
- Bei der öffentlichen API der Engine und des Samplers bleiben.

## Der Loop

- Die zuletzt gespielte Taste wählt die Region. Zwei Regler setzen den ersten
  und den letzten Frame ihres Loops, und die klingenden Noten folgen.
- Der Loop wird nie kürzer als eine Zehntelsekunde; das Ende, das der Finger
  nicht bewegt, bleibt, wo es ist.
- Ein verschobener Loop bekommt eine Überblendung von 20 ms, weil seine Enden
  nicht mehr zueinander passen.
- Ein Text unter den Reglern sagt, was zu erwarten ist: Ein weit nach links
  gezogenes Ende holt die Stimme sofort zurück, ohne Überblendung.

## 2.000 Regionen

- Ein viertes Instrument hat 100 Tasten mit je 20 Anschlagsstufen auf den
  Samples des ersten. Eine Note spielt weiterhin eine Region, also macht allein
  die Zahl der Regionen den Unterschied.
- Der Knopf schickt das Release eine Minute lang zehnmal je Sekunde an alle,
  jedes Mal mit einem anderen Wert, während das Auto-Play Noten hält.
- Danach zeigt die Seite die verspäteten Callbacks, die Aussetzer, die
  abgelehnten Nachrichten und den längsten Render neben der Dauer eines Blocks.
- Verspätete Render zählt die Engine nicht eigens; verspätete Callbacks und
  Aussetzer sind das, was ein Hörer bemerken würde.

## Aktualisierte Abhängigkeiten

- `aud_dsp_sampler` 1.1.0 bringt die Nachrichten an eine oder an alle Regionen.

## Nachweis

- `sampler_controls_test.dart` läuft stumm auf dem Null-Gerät. Er vergleicht die
  Region jeder Note und Anschlagsstärke mit dem SFZ-Text, verschiebt den Loop
  unter einer gehaltenen Note und fragt den Sampler nach dem Loop, den er hat.
- Zwanzig Nachrichten an 2.000 Regionen im iPad-Simulator, in zwei Läufen:
  höchstens ein verspäteter Callback, kein Aussetzer, keine abgelehnte
  Nachricht, der längste Render unter einer halben Millisekunde von den 5,3 ms
  eines Blocks.
- Ein angehaltener Lauf endet, bevor der nächste beginnt.

## Offene Punkte

- Ein Mensch muss den Loop auf einem echten Gerät verschieben und zuhören.
- Die Minute mit 2.000 Regionen lief noch auf keinem Telefon.
