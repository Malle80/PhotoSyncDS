# PhotoSync DS 0.1 · Lokaler Test auf macOS 14 oder neuer

1. ZIP entpacken und PhotoSyncDS.xcodeproj in Xcode 15 oder neuer öffnen.
2. Schema PhotoSyncDS und „My Mac“ auswählen. Mit ⌘R starten. Für den lokalen Build ist „Sign to Run Locally“ vorgesehen. Alternativ im entpackten Ordner im Terminal bash Build.command ausführen.
3. Fotozugriff erlauben. PhotoKit verlangt zum Lesen der Mediathek die Berechtigungsstufe Lesen und Schreiben. Die App ruft keine Änderungsfunktionen der Mediathek auf. iCloud-Inhalte können von Apple nachgeladen werden. Für automatische Ortsnamen sendet die App eine gerundete Position pro Gruppe an Apple. Die optionale Unterkunftssuche nutzt eine genauere Position.
4. Über das Zahnrad oder ⌘, die Einstellungen öffnen und ein Exportziel wählen. Für lokale Tests einen leeren Ordner auswählen. Für die Synology die SMB-Freigabe, den Benutzer und den Jahresordner einstellen. Die Anmeldung erfolgt über macOS. Album auswählen, einzelne Aufnahmen mit ⌘-Klick oder „Alle auswählen“ markieren, exportieren. Nach Änderungen am iPhone die Synchronisierung abwarten und vor der Auswahl „Aktualisieren“ drücken.

## Einstellungen

„Lokal“ pausiert den automatischen Synology-Export. Bei „Synology“ kann die App beim Start oder Einbinden der Freigabe die gesamte konfigurierte Quelle nach Aufnahmejahr sichern. Dieser Vorgang ist unabhängig von der manuellen Markierung und dem Datumsfilter. Die App muss laufen.

Für den manuellen Export stehen „Keine“, „Automatische Namensvergabe“ und „Manuell“ zur Auswahl. Die automatische Zuordnung berücksichtigt den Umkreis und benachbarte Aufnahmezeiten. Die Ordnervorschau lässt sich vor dem Export bearbeiten.

## Erster Test vor einem großen Export

- Unbearbeitetes HEIC, zugeschnittenes Foto, Live Photo mit geändertem Schlüsselbild, Abpraller, Schleife, Langzeitbelichtung und normales Video auswählen.
- Aktuelles Bild mit Fotos vergleichen. In Synology Photos nach der Indizierung kontrollieren, ob HEIC und MOV gemeinsam erscheinen. Aufnahmedatum und Standort mitprüfen.
- Erneut exportieren. Unveränderte Dateien sollten übersprungen werden. Danach ein Testfoto bearbeiten und aktualisieren. Nur die bearbeitete Aufnahme sollte erneut geschrieben werden.
- Originale behalten. Diese Version wurde noch nicht auf macOS gebaut oder mit einer DS getestet.

## Verhalten und Grenzen

Aktuelle HEIC-Daten werden direkt kopiert. Andere Bilder werden über ImageIO als HEIC neu kodiert. Dabei können Qualität, HDR, Aufnahmeinformationen oder die interne Live-Photo-Kennung verloren gehen. Die App übernimmt eingebettete Metadaten soweit verfügbar, ergänzt keine fehlenden GPS-Daten und übernimmt keine manuell geänderten Orts- oder Datumsangaben aus der Datenbank separat. Dateien können private Standortdaten enthalten.

Für Live Photos hat fullSizePairedVideo Vorrang vor pairedVideo. Wenn nur die Original-MOV vorliegt, kann sie vom bearbeiteten Foto abweichen. Effekte werden nicht nachgebaut. Erkannt werden Paare anhand der verfügbaren Ressourcen oder des Live-Merkmals. Ohne beides wird nur das Bild exportiert. Eigene Videos werden als MOV neu ausgegeben. Ein abgebrochener Export stoppt nach der laufenden Aufnahme.

Der lokale Index unter ~/Library/Application Support/PhotoSyncDS/Index vergleicht Zielpfad, Fotokennung, Änderungsdatum und Datei-Prüfsummen. Das Lesen großer MOVs über WLAN kostet Zeit. Gleichnamige und nummerierte Ausgaben im Zielordner werden anhand der Dateiinhalte verglichen. Identische Dateien bleiben unverändert. Bei anderen Inhalten entstehen neue Versionen mit _1, _2 usw. Ein Live Photo erhält für beide Dateien dieselbe Nummer. Bei einer erneuten Kodierung können auch visuell gleiche Bilder unterschiedliche Bytes haben. Der grüne Haken prüft Index, Änderungsdatum und Dateivorhandensein. Die Inhaltsprüfung erfolgt beim Export.

Für die aktuelle Aufnahme wird temporärer Speicherplatz auf dem Mac benötigt. Die App legt Zieldateien exklusiv neu an. Bei Stromausfall oder Verbindungsabbruch können unvollständige Dateien zurückbleiben. Es gibt keine Löschsynchronisation.

## Aufbau

Sources/App.swift enthält SwiftUI und Albumwahl, Media.swift liest PhotoKit und kodiert Medien, Archive.swift verwaltet Zielordner und Wiederholungsexporte. Keine externen Pakete.
