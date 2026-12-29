import SwiftUI
import Photos
import AppKit
import CoreLocation

@main
struct PhotoSyncApp: App {
    var body: some Scene {
        Window("PhotoSync DS", id:"main") {
            Dashboard().frame(minWidth:760, minHeight:540)
        }.defaultSize(width:930,height:660)
    }
}

struct Thumbnail: View {
    let asset: PHAsset
    @State private var image: NSImage?
    @State private var request: PHImageRequestID?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius:6).fill(.quaternary)
            if let image = image { Image(nsImage:image).resizable().scaledToFill() }
        }.frame(width:58,height:44).clipShape(RoundedRectangle(cornerRadius:6))
        .onAppear {
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            request = PHImageManager.default().requestImage(for:asset, targetSize:CGSize(width:116,height:88),
                contentMode:.aspectFill, options:options) { result,_ in
                    DispatchQueue.main.async { image = result }
                }
        }.onDisappear { if let request = request { PHImageManager.default().cancelImageRequest(request) } }
    }
}

private struct CaptureFilter: Equatable {
    enum Mode: Hashable { case all, year, range }
    var mode: Mode = .all
    var year = Calendar.current.component(.year, from: Date())
    var from = Date()
    var through = Date()

    func bounds(in calendar: Calendar) -> Range<Date>? {
        switch mode {
        case .all:
            return nil
        case .year:
            guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = calendar.date(byAdding: .year, value: 1, to: start)
            else { return Date.distantPast..<Date.distantPast }
            return start..<end
        case .range:
            let start = calendar.startOfDay(for: from)
            guard let end = calendar.dateInterval(of: .day, for: through)?.end, start < end
            else { return start..<start }
            return start..<end
        }
    }
}

struct Dashboard: View {
    @State private var manualName = ""
    @State private var mode: FolderMode = .flat
    @State private var radius = 30
    @State private var groups = [ExportGroup]()
    @State private var preview = false
    @State private var accepted = false
    @State private var planning = false
    @State private var filter = CaptureFilter()
    @State private var albumAssets = [PHAsset]()
    @State private var years = [Int]()
    @State private var albums = [PHAssetCollection]()
    @State private var album = ""
    @State private var assets = [PHAsset]()
    @State private var selected = Set<String>()
    @State private var folder: URL?
    @State private var status = "Bitte Fotomediathek freigeben"
    @State private var log = ""
    @State private var running = false
    @State private var stop = false
    @State private var done = 0
    @State private var total = 0
    @State private var authorized = false
    @State private var confirm = false

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Image(systemName:"photo.stack").font(.largeTitle).foregroundStyle(.teal)
                VStack(alignment:.leading) {
                    Text("Fotoexport").font(.title2.bold())
                    Text("Aktuelles HEIC  ·  Live Photos mit MOV  ·  Videos als MOV").foregroundStyle(.secondary)
                }
                Spacer()
                Button(authorized ? "Aktualisieren" : "Fotos freigeben") {
                    Task { await load() }
                }.disabled(running)
            }
            HStack {
                Picker("Album", selection:$album) {
                    Text("Alle Aufnahmen").tag("")
                    ForEach(albums,id: \.localIdentifier) { item in
                        Text(item.localizedTitle ?? "Album").tag(item.localIdentifier)
                    }
                }.onChange(of:album) { _,_ in reload() }
                Button("Alle auswählen") { selected = Set(assets.map(\.localIdentifier)) }
                Button("Keine") { selected.removeAll() }
            }.disabled(running || !authorized)
            dateControls
                .disabled(running || !authorized)
                .onChange(of: filter) { _, _ in applyFilter() }
            List(assets,id: \.localIdentifier,selection:$selected) { asset in
                HStack(spacing:12) {
                    Thumbnail(asset:asset).id(asset.localIdentifier)
                    Text(PHAssetResource.assetResources(for:asset).first?.originalFilename ?? "Aufnahme")
                    Spacer()
                    if let date = asset.creationDate { Text(date,style:.date).foregroundStyle(.secondary) }
                    Text(asset.mediaType == .video ? "Video" : asset.mediaSubtypes.contains(.photoLive) ? "Live Photo" : "Foto")
                        .frame(width:90,alignment:.trailing)
                }.padding(.vertical,2).tag(asset.localIdentifier)
            }.disabled(running).listStyle(.inset).clipShape(RoundedRectangle(cornerRadius:10))
            HStack {
                Button("Zielordner wählen …") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK { folder = panel.url }
                }.disabled(running)
                Text(folder?.path ?? "Im Finder verbundene DiskStation oder lokalen Ordner wählen")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            folderControls.disabled(running)
            Divider()
            HStack {
                VStack(alignment:.leading) {
                    Text(status).bold()
                    Text("\(selected.count) von \(assets.count) ausgewählt").foregroundStyle(.secondary)
                }
                Spacer()
                if running {
                    Button("Nach dieser Aufnahme stoppen") { stop = true }.disabled(stop)
                } else {
                    Button(mode == .region ? "Ordner prüfen …" : "Exportieren") { prepareExport() }.buttonStyle(.borderedProminent)
                        .disabled(folder == nil || selected.isEmpty || (mode == .manual && !ExportGroup.validName(manualName)))
                }
            }
            if running { ProgressView(value:Double(done),total:Double(max(total,1))) }
            if !log.isEmpty {
                ScrollView { Text(log).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    .frame(height:90)
            }
        }.padding(20).disabled(planning).task { await load() }
        .sheet(isPresented: $preview, onDismiss: {
            if accepted { confirm = true } else { groups = [] }
            accepted = false
        }) {
            FolderPreview(groups: $groups) {
                accepted = true
                preview = false
            }
        }
        .alert("Auswahl exportieren?",isPresented:$confirm) {
            Button("Abbrechen",role:.cancel) { groups = [] }
            Button("Export starten") { Task { await run() } }
        } message: {
            Text("Bereits von dieser App exportierte Dateien werden bei neuen Bearbeitungen aktualisiert. Fehlt die bearbeitete Live-MOV, wird die Original-MOV verwendet. Standortdaten können enthalten sein.")
        }
    }

    private var folderControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Picker("Unterordner", selection: $mode) {
                    ForEach(FolderMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                if mode == .region {
                    Picker("Umkreis", selection: $radius) {
                        ForEach([5, 10, 20, 30, 50, 100], id: \.self) { Text("\($0) km").tag($0) }
                    }.fixedSize()
                } else if mode == .manual {
                    TextField("Ordnername", text: $manualName).textFieldStyle(.roundedBorder)
                }
                Spacer()
            }
            if mode == .region {
                Text("Für die Ortsnamen wird je Gruppe eine gerundete GPS-Position an Apple gesendet.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if mode == .manual && !manualName.isEmpty && !ExportGroup.validName(manualName) {
                Text("Bitte einen gültigen einzelnen Ordnernamen ohne Pfad eingeben.")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var dateControls: some View {
        HStack {
            Picker("Aufnahmedatum", selection: $filter.mode) {
                Text("Alle").tag(CaptureFilter.Mode.all)
                Text("Jahr").tag(CaptureFilter.Mode.year)
                Text("Zeitraum").tag(CaptureFilter.Mode.range)
            }.fixedSize()
            if filter.mode == .year {
                Picker("Jahr", selection: $filter.year) {
                    ForEach(years, id: \.self) { year in
                        Text(String(year)).tag(year)
                    }
                }.labelsHidden().frame(width: 100)
            } else if filter.mode == .range {
                DatePicker("Von", selection: $filter.from, displayedComponents: .date)
                DatePicker("Bis", selection: $filter.through, displayedComponents: .date)
            }
            Spacer()
        }
    }

    @MainActor func load() async {
        let access = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
        authorized = access == .authorized || access == .limited
        guard authorized else {
            albumAssets = []; assets = []; selected.removeAll()
            status = "Zugriff unter Systemeinstellungen › Datenschutz & Sicherheit › Fotos erlauben"
            return
        }
        let result = PHAssetCollection.fetchAssetCollections(with:.album,subtype:.any,options:nil)
        albums = result.objects(at:IndexSet(integersIn:0..<result.count))
        if !albums.contains(where: { $0.localIdentifier == album }) { album = "" }
        reload()
    }

    func reload() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key:"creationDate",ascending:false)]
        options.predicate = NSPredicate(format:"mediaType == %d OR mediaType == %d",PHAssetMediaType.image.rawValue,PHAssetMediaType.video.rawValue)
        let result: PHFetchResult<PHAsset>
        if let item = albums.first(where: { $0.localIdentifier == album }) {
            result = PHAsset.fetchAssets(in:item,options:options)
        } else { result = PHAsset.fetchAssets(with:options) }
        albumAssets = result.objects(at:IndexSet(integersIn:0..<result.count))
        let calendar = Calendar.current
        let current = calendar.component(.year, from: Date())
        var available: Set<Int> = [current, current - 1, filter.year]
        for asset in albumAssets {
            if let date = asset.creationDate {
                available.insert(calendar.component(.year, from: date))
            }
        }
        years = available.sorted(by: >)
        applyFilter()
    }

    private func applyFilter() {
        selected.removeAll()
        if let bounds = filter.bounds(in: .current) {
            guard !bounds.isEmpty else {
                assets = []
                status = "Das Enddatum liegt vor dem Startdatum."
                return
            }
            assets = albumAssets.filter { asset in
                guard let date = asset.creationDate else { return false }
                return bounds.contains(date)
            }
        } else {
            assets = albumAssets
        }
        status = assets.isEmpty ? "Keine passenden Aufnahmen" : "Aufnahmen auswählen"
    }

    @MainActor private func prepareExport() {
        let batch = assets.filter { selected.contains($0.localIdentifier) }
        guard !batch.isEmpty else { return }
        switch mode {
        case .flat:
            groups = [ExportGroup(name: "", items: batch)]
            confirm = true
            return
        case .manual:
            guard ExportGroup.validName(manualName) else { return }
            groups = [ExportGroup(name: manualName, items: batch)]
            confirm = true
            return
        case .region:
            break
        }
        let km = radius
        planning = true
        status = "Export wird vorbereitet …"
        Task {
            let plan = await Task.detached(priority: .userInitiated) {
                ExportGroup.planRegions(batch, radius: km)
            }.value
            groups = plan
            planning = false
            status = "Auswahl bereit"
            preview = true
        }
    }

    @MainActor func run() async {
        guard let folder = folder, !running else { return }
        running = true; stop = false; done = 0; log = ""
        defer { running = false }
        let plan = groups
        groups = []
        total = plan.reduce(0) { $0 + $1.items.count }
        var errors = 0
        for group in plan {
            if stop { break }
            let archive: Archive
            do {
                archive = Archive(try group.destination(in: folder))
            } catch {
                errors += group.items.count
                done += group.items.count
                log = String(("Fehler · " + group.name + " · " + error.localizedDescription + "\n" + log).prefix(18000))
                continue
            }
            for item in group.items {
                if stop { break }
                status = "Exportiere \(done+1) von \(total)"
                do {
                    let message = try await archive.save(item)
                    log = message + (group.name.isEmpty ? "" : " · " + group.name) + "\n" + log
                } catch {
                    errors += 1
                    let name = PHAssetResource.assetResources(for:item).first?.originalFilename ?? item.localIdentifier
                    log = "Fehler · " + name + " · " + error.localizedDescription + "\n" + log
                }
                log = String(log.prefix(18000))
                done += 1
            }
        }
        status = "\(done) von \(total) geprüft · \(errors) Fehler"
    }
}

private enum FolderMode: String, CaseIterable {
    case flat = "Keine"
    case region = "Automatische Namensvergabe"
    case manual = "Manuell"
}

private struct ExportGroup: Identifiable {
    let id = UUID()
    var name: String
    var items: [PHAsset] = []
    var inferredCount = 0
    var anchor: CLLocation?
    var namingPoint: CLLocation?

    // Sample across the whole group to find a representative location.
    func representativeLocation() -> CLLocation? {
        let points = items.compactMap { $0.location }.filter {
            CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy >= 0
        }
        guard !points.isEmpty else { return nil }
        let count = min(40, points.count)
        let sample = (0..<count).map { points[$0 * points.count / count] }
        var best = sample[0]
        var highest = 0
        for candidate in sample {
            let nearby = sample.filter { candidate.distance(from: $0) <= 5000 }.count
            if nearby > highest { highest = nearby; best = candidate }
        }
        let c = best.coordinate
        return CLLocation(latitude: (c.latitude * 100).rounded() / 100,
                          longitude: (c.longitude * 100).rounded() / 100)
    }

    var valid: Bool { Self.validName(name) }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 200 && !name.hasPrefix(".") &&
        !name.hasSuffix(".") && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)) == nil
    }

    var summary: String {
        let dates = [items.first?.creationDate, items.last?.creationDate].compactMap { $0 }
        let labels = dates.map { $0.formatted(date: .numeric, time: .omitted) }
        let span = labels.first == labels.last ? (labels.first ?? "Ohne Datum") : labels.joined(separator: " – ")
        return "\(items.count) Aufnahmen · \(span)"
    }

    // Dashboard supplies newest first. Process oldest first for stable region anchors.
    static func planRegions(_ batch: [PHAsset], radius: Int) -> [ExportGroup] {
        var groups = [ExportGroup]()
        var unknown = Self(name: "Ohne Standort")
        // Only dated GPS originals can anchor a gap. Never chain inferred locations.
        typealias Neighbor = (time: Date, region: Int)
        var previous: Neighbor?
        var pending = [PHAsset]()

        func assignPending(before next: Neighbor?) {
            for photo in pending {
                guard let time = photo.creationDate else {
                    unknown.items.append(photo)
                    continue
                }
                let left = previous.flatMap { neighbor -> Int? in
                    let seconds = time.timeIntervalSince(neighbor.time)
                    return (0...7200).contains(seconds) ? neighbor.region : nil
                }
                let right = next.flatMap { neighbor -> Int? in
                    let seconds = neighbor.time.timeIntervalSince(time)
                    return (0...7200).contains(seconds) ? neighbor.region : nil
                }
                let region: Int?
                if let a = left, let b = right {
                    region = a == b ? a : nil
                } else if let neighbor = previous, let a = left, time.timeIntervalSince(neighbor.time) <= 1800 {
                    region = a
                } else if let neighbor = next, let b = right, neighbor.time.timeIntervalSince(time) <= 1800 {
                    region = b
                } else {
                    region = nil
                }
                if let index = region {
                    groups[index].items.append(photo)
                    groups[index].inferredCount += 1
                } else {
                    unknown.items.append(photo)
                }
            }
            pending.removeAll(keepingCapacity: true)
        }

        for item in batch.reversed() {
            let point = item.location.flatMap { location -> CLLocation? in
                CLLocationCoordinate2DIsValid(location.coordinate) && location.horizontalAccuracy >= 0 ? location : nil
            }
            guard let point = point else { pending.append(item); continue }
            var best: Int?
            var limit = Double(radius) * 1000
            for index in groups.indices {
                guard let anchor = groups[index].anchor else { continue }
                let distance = point.distance(from: anchor)
                if distance <= limit { best = index; limit = distance }
            }
            let region = best ?? groups.count
            if best == nil {
                let c = point.coordinate
                let label = String(format: "Region %.3f, %.3f", c.latitude, c.longitude)
                groups.append(Self(name: label, anchor: point))
            }
            if let time = item.creationDate {
                let current: Neighbor = (time, region)
                assignPending(before: current)
                previous = current
            }
            groups[region].items.append(item)
        }
        assignPending(before: nil)
        if !unknown.items.isEmpty { groups.append(unknown) }
        for i in groups.indices {
            let point = groups[i].representativeLocation()
            groups[i].namingPoint = point
        }
        return groups
    }

    func destination(in root: URL) throws -> URL {
        if name.isEmpty { return root }
        guard valid else { throw Problem("Ungültiger Ordnername") }
        let url = root.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
        }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw Problem("Kein regulärer Zielordner")
        }
        return url
    }
}

private struct FolderPreview: View {
    @Binding var groups: [ExportGroup]
    let proceed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var progress = ""
    @State private var lookup: Task<Void, Never>?

    @MainActor private func startLookup(_ entries: [ExportGroup]) {
        let pending = entries.filter { $0.namingPoint != nil }
        guard !busy, !pending.isEmpty else { return }
        busy = true
        lookupMessage = ""
        lookup = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false; progress = "" } }
            var cache = [String: String]()
            var failures = 0
            let geocoder = CLGeocoder()
            for (offset, entry) in pending.enumerated() {
                guard !Task.isCancelled, let point = entry.namingPoint else { return }
                progress = "Ortsnamen · \(offset + 1) von \(pending.count)"
                let key = "\(point.coordinate.latitude),\(point.coordinate.longitude)"
                do {
                    let city: String
                    if let cached = cache[key] {
                        city = cached
                    } else {
                        if offset > 0 { try await Task.sleep(nanoseconds: 1_500_000_000) }
                        let places = try await geocoder.reverseGeocodeLocation(point, preferredLocale: Locale(identifier: "de_DE"))
                        guard let place = places.first,
                              let label = place.locality ?? place.subAdministrativeArea ?? place.administrativeArea ?? place.country
                        else { throw Problem("Kein Ort") }
                        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
                        city = label.components(separatedBy: forbidden).joined(separator: "-")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !city.isEmpty else { throw Problem("Kein Ort") }
                        cache[key] = city
                    }
                    guard !Task.isCancelled, let index = groups.firstIndex(where: { $0.id == entry.id }),
                          groups[index].name == entry.name else { continue }
                    let base = "Region " + city
                    var proposed = base
                    var suffix = 2
                    while groups.contains(where: { $0.id != entry.id && $0.name.caseInsensitiveCompare(proposed) == .orderedSame }) {
                        proposed = base + " (\(suffix))"
                        suffix += 1
                    }
                    var updated = entry
                    updated.name = proposed
                    guard updated.valid else { throw Problem("Ungültiger Ortsname") }
                    groups[index] = updated
                } catch {
                    if Task.isCancelled { return }
                    failures += 1
                    lookupMessage = "Ortsabfrage fehlgeschlagen (\(failures)). Bisherige Namen bleiben erhalten."
                }
            }
        }
    }
    @State private var lookupMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Unterordner prüfen").font(.title2.bold())
            Text("Namen direkt bearbeiten. Gleiche Namen legen Gruppen zusammen. Neue Namen können bei erneutem Export Kopien erzeugen.")
            Text("„Ortsname“ fragt bei Apple den Ort mit den meisten Aufnahmen im 5-km-Umkreis ab (Stichprobe).").foregroundStyle(.secondary)
            List($groups) { $group in
                HStack {
                    VStack(alignment: .leading) {
                        TextField("Ordnername", text: $group.name).textFieldStyle(.roundedBorder)
                        Text(group.summary).font(.caption)
                        if group.inferredCount > 0 {
                            Text("Davon ohne GPS nach Uhrzeit zugeordnet: \(group.inferredCount)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !group.valid { Text("Ungültiger Ordnername").foregroundStyle(.red) }
                    }
                    if group.namingPoint != nil {
                        Button("Ortsname") { startLookup([group]) }.buttonStyle(.bordered)
                    }
                }.padding(.vertical, 4)
            }.disabled(busy)
            if !lookupMessage.isEmpty { Text(lookupMessage).foregroundStyle(.orange) }
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Button("Stoppen") { lookup?.cancel(); busy = false }
                }
                Spacer()
                Button("Abbrechen") { lookup?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Weiter …") { proceed() }.keyboardShortcut(.defaultAction)
                    .disabled(busy || groups.isEmpty || !groups.allSatisfy { $0.valid })
            }
        }.padding(20).frame(width: 620, height: 460)
        .onAppear { startLookup(groups) }
        .onDisappear { lookup?.cancel() }
    }
}
