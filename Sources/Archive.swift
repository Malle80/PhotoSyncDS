import Photos
import CryptoKit

struct Record: Codable {
    let stem: String
    let modified: Date?
    let hashes: [String:String]
}

actor Archive {
    let folder: URL
    let fm = FileManager.default
    private let indexRoot: String
    init(_ folder: URL) {
        self.folder = folder
        self.indexRoot = ExportHistory.identity(folder)
    }

    func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var count = 0
        while let block = try handle.read(upToCount: 1048576), !block.isEmpty {
            hash.update(data: block)
            count += block.count
        }
        guard count > 0 else { throw Problem("Leere Datei") }
        return Data(hash.finalize()).base64EncodedString()
    }

    // Only touch files just installed or already verified against our index.
    private func applyDates(_ files: [URL], captured: Date?, edited: Date?) -> String {
        guard let captured = captured else { return " · Aufnahmedatum fehlt" }
        let modified = edited ?? captured
        var warnings = [String]()
        for file in files {
            do {
                let info = try fm.attributesOfItem(atPath: file.path)
                guard (info[.type] as? FileAttributeType) == .typeRegular else {
                    throw Problem("Keine reguläre Datei")
                }
                func matches(_ value: Any?, _ expected: Date) -> Bool {
                    guard let date = value as? Date else { return false }
                    return abs(date.timeIntervalSince(expected)) < 1
                }
                let needsCreation = !matches(info[.creationDate], captured)
                let needsModification = !matches(info[.modificationDate], modified)
                if !needsCreation && !needsModification { continue }
                // Some SMB volumes allow mtime but don't support setting birth time.
                if needsCreation {
                    try? fm.setAttributes([.creationDate: captured], ofItemAtPath: file.path)
                }
                try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
                let actual = try fm.attributesOfItem(atPath: file.path)
                if !matches(actual[.creationDate], captured) {
                    warnings.append(file.lastPathComponent + " Erstelldatum abweichend")
                }
                if !matches(actual[.modificationDate], modified) {
                    warnings.append(file.lastPathComponent + " Änderungsdatum abweichend")
                }
            } catch {
                warnings.append(file.lastPathComponent + " " + error.localizedDescription)
            }
        }
        return warnings.isEmpty ? "" : " · Warnung · " + warnings.joined(separator: ", ")
    }

    func save(_ asset: PHAsset) async throws -> (message: String, dateWarning: Bool) {
        let resources = PHAssetResource.assetResources(for: asset)
        let adjusted = resources.contains { $0.type == .adjustmentData }
        let edited = adjusted ? asset.modificationDate : nil
        let video = asset.mediaType == .video
        let live = resources.first { $0.type == .fullSizePairedVideo } ?? resources.first { $0.type == .pairedVideo }
        let paired = !video && (live != nil || asset.mediaSubtypes.contains(.photoLive))
        let extensions = video ? ["MOV"] : paired ? ["HEIC","MOV"] : ["HEIC"]
        let original = resources.first { $0.type == .photo || $0.type == .video }?.originalFilename ?? "Aufnahme"
        let base = ((original as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = base.isEmpty || base.hasPrefix(".") ? "Aufnahme" : base
        let cache = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("PhotoSyncDS/Index")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data((indexRoot + "|" + asset.localIdentifier).utf8))
            .map { String(format:"%02x", $0) }.joined()
        let index = cache.appendingPathComponent(key)
        // Adopt an older mount-path index only if its files match this share.
        if indexRoot != folder.standardizedFileURL.path, !fm.fileExists(atPath: index.path),
           let legacy = try? ExportHistory.index(folder.standardizedFileURL.path, asset.localIdentifier),
           let data = try? Data(contentsOf: legacy),
           let record = try? JSONDecoder().decode(Record.self, from: data),
           (record.stem as NSString).lastPathComponent == record.stem,
           !record.hashes.isEmpty, record.hashes.allSatisfy({ entry in
               guard extensions.contains(entry.key) else { return false }
               let url = folder.appendingPathComponent(record.stem + "." + entry.key)
               return (try? digest(url)) == entry.value
           }) {
            try data.write(to: index, options: .withoutOverwriting)
        }
        let old = try fm.fileExists(atPath:index.path) ? JSONDecoder().decode(Record.self, from: Data(contentsOf:index)) : nil
        var stem = old?.stem ?? name
        func target(_ ext: String) -> URL { folder.appendingPathComponent(stem + "." + ext) }
        var number = 1
        while old == nil && ["MOV","HEIC"].contains(where: { fm.fileExists(atPath:target($0).path) }) {
            number += 1
            stem = name + "_\(number)"
        }
        guard (stem as NSString).lastPathComponent == stem else { throw Problem("Ungültiger Name") }
        if let old = old, Set(old.hashes.keys) != Set(extensions) { throw Problem("Dateityp geändert. Bitte neuen Zielordner verwenden.") }
        var known = [String:String]()
        for ext in extensions where fm.fileExists(atPath:target(ext).path) {
            let hash = try digest(target(ext))
            guard old?.hashes[ext] == hash else { throw Problem("Zieldatei wurde extern geändert. Übersprungen.") }
            known[ext] = hash
        }
        if known.count == extensions.count && asset.modificationDate != nil && old?.modified == asset.modificationDate {
            let warning = applyDates(extensions.map(target), captured: asset.creationDate, edited: edited)
            return ("Geprüft · " + stem + warning, !warning.isEmpty)
        }
        let stage = folder.appendingPathComponent(".PhotoSync-" + UUID().uuidString)
        try fm.createDirectory(at:stage, withIntermediateDirectories:false)
        var keep = false
        defer { if !keep { try? fm.removeItem(at:stage) } }
        func temp(_ ext:String) -> URL { stage.appendingPathComponent("new." + ext) }
        func backup(_ ext:String) -> URL { stage.appendingPathComponent("old." + ext) }
        if video { try await Media.movie(asset, to:temp("MOV")) }
        else {
            try autoreleasepool { try Media.image(asset, to:temp("HEIC")) }
            if paired {
                guard let resource = live else { throw Problem("Live-Video fehlt") }
                try await Media.live(resource, to:temp("MOV"))
            }
        }
        var hashes = [String:String]()
        for ext in extensions { hashes[ext] = try digest(temp(ext)) }
        var moved = [String](), installed = [String]()
        do {
            for ext in extensions {
                if let expected = known[ext] {
                    guard try digest(target(ext)) == expected else { throw Problem("Datei während Export geändert") }
                    try fm.moveItem(at:target(ext), to:backup(ext))
                    moved.append(ext)
                }
                try fm.moveItem(at:temp(ext), to:target(ext))
                installed.append(ext)
            }
            let record = Record(stem:stem, modified:asset.modificationDate, hashes:hashes)
            try JSONEncoder().encode(record).write(to:index, options:.atomic)
        } catch {
            let cause = error
            do {
                for ext in installed { try fm.moveItem(at:target(ext), to:temp(ext)) }
                for ext in moved { try fm.moveItem(at:backup(ext), to:target(ext)) }
            } catch {
                keep = true
                throw Problem("Wiederherstellung prüfen unter " + stage.path)
            }
            throw cause
        }
        let note = paired ? (live?.type == .pairedVideo ? " · Original-MOV" : " · bearbeitete MOV") : ""
        let warning = applyDates(extensions.map(target), captured: asset.creationDate, edited: edited)
        return ("Gesichert · " + stem + note + warning, !warning.isEmpty)
    }
}
