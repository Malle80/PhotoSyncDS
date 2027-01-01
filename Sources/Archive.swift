import Photos
import Darwin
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
    private var numbered: [String: Set<Int>]?

    private func existingNumbers(_ name: String) -> [Int] {
        if numbered == nil {
            var found = [String: Set<Int>]()
            for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                guard ["HEIC", "MOV"].contains(url.pathExtension.uppercased()) else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                guard let separator = stem.lastIndex(of: "_"),
                      let n = Int(stem[stem.index(after: separator)...]), n > 0 else { continue }
                found[String(stem[..<separator]), default: []].insert(n)
            }
            numbered = found
        }
        return numbered?[name]?.sorted() ?? []
    }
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

    private struct DateCheck {
        let file: URL
        let captured: Date
        let hash: String
        let firstError: String?
    }
    private var checks = [URL: DateCheck]()

    private func differences(_ url: URL, _ date: Date) throws -> [FileAttributeKey] {
        let values = try fm.attributesOfItem(atPath: url.path)
        guard (values[.type] as? FileAttributeType) == .typeRegular else {
            throw Problem("Keine reguläre Datei")
        }
        let keys: [FileAttributeKey] = [.creationDate, .modificationDate]
        return keys.filter { key in
            guard let actual = values[key] as? Date else { return true }
            return abs(actual.timeIntervalSince(date)) >= 1
        }
    }

    private func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.localizedDescription) (\(e.domain) \(e.code))"
    }

    // Only schedule new files and exports already verified by content.
    private func applyDates(_ files: [URL], captured: Date?, hashes: [String:String]) -> String {
        guard let captured = captured else { return " · Aufnahmedatum fehlt in Fotos" }
        for file in files {
            guard let hash = hashes[file.pathExtension] else { continue }
            var issue: String?
            do {
                let pending = try differences(file, captured)
                if !pending.isEmpty {
                    var url = file
                    var values = URLResourceValues()
                    values.creationDate = captured
                    values.contentModificationDate = captured
                    try url.setResourceValues(values)
                }
            } catch {
                issue = describe(error)
            }
            checks[file] = DateCheck(file: file, captured: captured, hash: hash, firstError: issue)
        }
        return ""
    }

    // Check again after the export batch. Retry the fields independently so that
    // an unsupported creation date cannot prevent setting the modification date.
    func verifyDates() -> [String] {
        var warnings = [String]()
        for check in checks.values {
            let file = check.file
            let date = check.captured
            var details = [String]()
            if let error = check.firstError { details.append("Erster Versuch: " + error) }
            do {
                let missing = try differences(file, date)
                guard !missing.isEmpty else { continue }
                guard try digest(file) == check.hash else {
                    throw Problem("Datei inzwischen geändert, Datum nicht erneut gesetzt")
                }
                for key in missing {
                    do {
                        try fm.setAttributes([key: date], ofItemAtPath: file.path)
                    } catch {
                        details.append(key.rawValue + ": " + describe(error))
                    }
                }
                let remaining = try differences(file, date)
                guard !remaining.isEmpty else { continue }
                let fields = remaining.map { $0 == .creationDate ? "Erstelldatum" : "Änderungsdatum" }
                details.append(fields.joined(separator: " und ") + " abweichend, erwartet " +
                    date.formatted(date: .numeric, time: .standard))
            } catch {
                details.append(describe(error))
            }
            warnings.append("Datum · " + file.lastPathComponent + " · " + details.joined(separator: " · "))
        }
        checks.removeAll()
        return warnings
    }

    func save(_ asset: PHAsset) async throws -> (message: String, dateWarning: Bool) {
        let resources = PHAssetResource.assetResources(for: asset)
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
        func target(_ stem: String, _ ext: String) -> URL {
            folder.appendingPathComponent(stem + "." + ext)
        }
        func identical(_ stem: String, _ expected: [String:String]) -> (message: String, dateWarning: Bool) {
            let files = extensions.map { target(stem, $0) }
            let warning = applyDates(files, captured: asset.creationDate, hashes: expected)
            return ("Identisch · " + stem + warning, !warning.isEmpty)
        }
        func matches(_ stem: String, _ expected: [String:String]) throws -> Bool {
            guard Set(expected.keys) == Set(extensions), !stem.isEmpty,
                  (stem as NSString).lastPathComponent == stem else { return false }
            for ext in extensions {
                let url = target(stem, ext)
                guard fm.fileExists(atPath: url.path) else { return false }
                let info = try fm.attributesOfItem(atPath: url.path)
                guard info[.type] as? FileAttributeType == .typeRegular,
                      (info[.size] as? NSNumber)?.int64Value != 0,
                      try digest(url) == expected[ext] else { return false }
            }
            return true
        }
        if let old = old, asset.modificationDate != nil, old.modified == asset.modificationDate,
           try matches(old.stem, old.hashes) {
            return identical(old.stem, old.hashes)
        }

        // Encode locally. Existing destination files are never opened for writing.
        let stage = fm.temporaryDirectory.appendingPathComponent("PhotoSync-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        func temp(_ ext:String) -> URL { stage.appendingPathComponent("new." + ext) }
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
        func remember(_ stem: String) throws {
            let record = Record(stem: stem, modified: asset.modificationDate, hashes: hashes)
            try JSONEncoder().encode(record).write(to: index, options: .atomic)
        }
        // Check the previous export first, including numbered versions.
        if let old = old, try matches(old.stem, hashes) {
            try remember(old.stem)
            return identical(old.stem, hashes)
        }
        // A missing lower suffix must not hide an identical higher version.
        for n in existingNumbers(name) {
            let previous = name + "_" + String(n)
            if try matches(previous, hashes) {
                try remember(previous)
                return identical(previous, hashes)
            }
        }
        var number = 0
        while true {
            let stem = number == 0 ? name : name + "_\(number)"
            let occupied = ["HEIC", "MOV"].contains { ext in
                let path = target(stem, ext).path
                return fm.fileExists(atPath: path) || (try? fm.destinationOfSymbolicLink(atPath: path)) != nil
            }
            if occupied {
                if try matches(stem, hashes) {
                    try remember(stem)
                    return identical(stem, hashes)
                }
                number += 1
                continue
            }
            var created = [(url: URL, handle: FileHandle)]()
            do {
                // Reserve all members of a Live Photo before copying either one.
                for ext in extensions {
                    let url = target(stem, ext)
                    let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o666))
                    guard fd >= 0 else {
                        let code = errno
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                    }
                    created.append((url, FileHandle(fileDescriptor: fd, closeOnDealloc: true)))
                }
                for (ext, file) in zip(extensions, created) {
                    let source = try FileHandle(forReadingFrom: temp(ext))
                    defer { try? source.close() }
                    while let block = try source.read(upToCount: 1048576), !block.isEmpty {
                        try file.handle.write(contentsOf: block)
                    }
                    try file.handle.synchronize()
                }
                for file in created { try file.handle.close() }
            } catch {
                let failure = error as NSError
                for file in created {
                    try? file.handle.close()
                    try fm.removeItem(at: file.url)
                }
                if failure.domain == NSPOSIXErrorDomain && failure.code == Int(EEXIST) {
                    number += 1
                    continue
                }
                throw error
            }
            if number > 0 { numbered?[name, default: []].insert(number) }
            let warning = applyDates(created.map { $0.url }, captured: asset.creationDate, hashes: hashes)
            try remember(stem)
            let note = paired ? (live?.type == .pairedVideo ? " · Original-MOV" : " · bearbeitete MOV") : ""
            return ("Gesichert · " + stem + note + warning, !warning.isEmpty)
        }
    }
}
