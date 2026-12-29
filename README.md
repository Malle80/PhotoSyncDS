# PhotoSync DS 0.1 · Lokaler Test auf macOS 14 oder neuer

1. ZIP entpacken und PhotoSyncDS.xcodeproj in Xcode 15 oder neuer öffnen.
2. Schema PhotoSyncDS und „My Mac“ auswählen. Mit ⌘R starten. Für den lokalen Build ist „Sign to Run Locally“ vorgesehen. Alternativ im entpackten Ordner im Terminal bash Build.command ausführen.
3. Fotozugriff erlauben. PhotoKit verlangt zum Lesen der Mediathek die Berechtigungsstufe Lesen und Schreiben. Die App ruft keine Änderungsfunktionen der Mediathek auf. iCloud-Inhalte können von Apple nachgeladen werden. Die App hat keine eigene Serveranbindung.
4. DS im Finder verbinden (⌘K), einen leeren Testordner wählen. Album auswählen, einzelne Aufnahmen mit ⌘-Klick oder „Alle auswählen“ markieren, exportieren. Nach Änderungen am iPhone die Synchronisierung abwarten und vor der Auswahl „Aktualisieren“ drücken.

## Erster Test vor einem großen Export

- Unbearbeitetes HEIC, zugeschnittenes Foto, Live Photo mit geändertem Schlüsselbild, Abpraller, Schleife, Langzeitbelichtung und normales Video auswählen.
- Aktuelles Bild mit Fotos vergleichen. In Synology Photos nach der Indizierung kontrollieren, ob HEIC und MOV gemeinsam erscheinen. Aufnahmedatum und Standort mitprüfen.
- Erneut exportieren. Unveränderte Dateien sollten übersprungen werden. Danach ein Testfoto bearbeiten und aktualisieren. Nur die bearbeitete Aufnahme sollte erneut geschrieben werden.
- Originale behalten. Diese Version wurde noch nicht auf macOS gebaut oder mit einer DS getestet.

## Verhalten und Grenzen

Aktuelle HEIC-Daten werden direkt kopiert. Andere Bilder werden über ImageIO als HEIC neu kodiert. Dabei können Qualität, HDR, Aufnahmeinformationen oder die interne Live-Photo-Kennung verloren gehen. Die App übernimmt eingebettete Metadaten soweit verfügbar, ergänzt keine fehlenden GPS-Daten und übernimmt keine manuell geänderten Orts- oder Datumsangaben aus der Datenbank separat. Dateien können private Standortdaten enthalten.

Für Live Photos hat fullSizePairedVideo Vorrang vor pairedVideo. Wenn nur die Original-MOV vorliegt, kann sie vom bearbeiteten Foto abweichen. Effekte werden nicht nachgebaut. Erkannt werden Paare anhand der verfügbaren Ressourcen oder des Live-Merkmals. Ohne beides wird nur das Bild exportiert. Eigene Videos werden als MOV neu ausgegeben. Ein abgebrochener Export stoppt nach der laufenden Aufnahme.

Der lokale Index unter ~/Library/Application Support/PhotoSyncDS/Index vergleicht Zielpfad, Fotokennung, Änderungsdatum und Datei-Prüfsummen. Das Lesen großer MOVs über WLAN kostet Zeit. Fremde Dateien werden nicht absichtlich ersetzt. Namenskonflikte erhalten Nummern. Bei verlorenem Index oder geändertem Freigabepfad können Kopien entstehen. Nicht parallel in denselben Ordner exportieren. Während der Übertragung entstehen temporäre versteckte Ordner .PhotoSync-… im Ziel. Bei Verbindungsabbruch diese auf Sicherungskopien prüfen. Es gibt keine Löschsynchronisation.

## Aufbau

Sources/App.swift enthält SwiftUI und Albumwahl, Media.swift liest PhotoKit und kodiert Medien, Archive.swift verwaltet Zielordner und Wiederholungsexporte. Keine externen Pakete.
