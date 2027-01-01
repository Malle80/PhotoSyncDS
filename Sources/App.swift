import SwiftUI
import Photos
import AppKit
import CoreLocation
import MapKit
import CryptoKit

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

private struct AlbumCatalog {
    struct Folder: Identifiable {
        let id: String
        let path: String
    }

    var albums: [PHAssetCollection] = []
    var folders: [Folder] = []
    var parent: [String: String] = [:]
    var paths: [String: String] = [:]

    static func fetch() -> AlbumCatalog {
        var catalog = AlbumCatalog()
        func visit(_ items: PHFetchResult<PHCollection>, parentID: String, path: String) {
            for index in 0..<items.count {
                let item = items.object(at: index)
                let id = item.localIdentifier
                if let folder = item as? PHCollectionList {
                    guard catalog.paths[id] == nil else { continue }
                    let name = folder.localizedTitle ?? "Ordner"
                    let fullPath = path.isEmpty ? name : path + " › " + name
                    catalog.paths[id] = fullPath
                    catalog.folders.append(Folder(id: id, path: fullPath))
                    visit(PHCollection.fetchCollections(in: folder, options: nil),
                          parentID: id, path: fullPath)
                } else if item is PHAssetCollection {
                    catalog.parent[id] = parentID
                }
            }
        }
        visit(PHCollection.fetchTopLevelUserCollections(with: nil), parentID: "", path: "")
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        catalog.albums = result.objects(at: IndexSet(integersIn: 0..<result.count)).sorted {
            let order = ($0.localizedTitle ?? "Album").localizedStandardCompare($1.localizedTitle ?? "Album")
            return order == .orderedSame ? $0.localIdentifier < $1.localIdentifier : order == .orderedAscending
        }
        catalog.folders.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return catalog
    }
}

private struct AlbumPicker: View {
    let catalog: AlbumCatalog
    @Binding var selection: String
    var sync = false
    @State private var chosenFolder: String?

    // "*" includes every folder. An empty folder ID means top-level albums.
    private var scope: String {
        if let id = chosenFolder, id == "*" || id.isEmpty || catalog.paths[id] != nil {
            if selection.isEmpty || id == "*" || (catalog.parent[selection] ?? "") == id { return id }
        }
        return sync ? (catalog.parent[selection] ?? "*") : "*"
    }

    private var choices: [PHAssetCollection] {
        let id = scope
        return catalog.albums.filter { id == "*" || (catalog.parent[$0.localIdentifier] ?? "") == id }
    }

    var body: some View {
        if !catalog.folders.isEmpty {
            Picker("Ordner", selection: Binding(get: { scope }, set: { id in
                guard id != scope else { return }
                chosenFolder = id
                selection = ""
            })) {
                Text("Alle Ordner").tag("*")
                Text("Ohne Ordner").tag("")
                ForEach(catalog.folders) { folder in
                    Text(folder.path).tag(folder.id)
                }
            }.pickerStyle(.menu)
        }
        let visible = choices
        Picker(sync ? "Quelle" : "Album", selection: $selection) {
            if sync || scope != "*" || selection.isEmpty {
                Text(visible.isEmpty ? "Keine Alben" : "Album auswählen").tag("")
            }
            if scope == "*" {
                Text(sync ? "Gesamte Fotomediathek" : "Alle Aufnahmen").tag("*")
            }
            if sync && !selection.isEmpty && selection != "*" && !visible.contains(where: { $0.localIdentifier == selection }) {
                Text("Album nicht verfügbar").tag(selection)
            }
            ForEach(visible, id: \.localIdentifier) { item in
                let title = item.localizedTitle ?? "Album"
                let path = catalog.paths[catalog.parent[item.localIdentifier] ?? ""]
                Text(scope == "*" ? title + (path.map { "  ·  " + $0 } ?? "") : title)
                    .tag(item.localIdentifier)
            }
        }.pickerStyle(.menu)
    }
}

struct Dashboard: View {
    @State private var manualName = ""
    @State private var mode: FolderMode = .flat
    @State private var groups = [ExportGroup]()
    @State private var preview = false
    @State private var accepted = false
    @State private var planning = false
    @State private var filter = CaptureFilter()
    @State private var albumAssets = [PHAsset]()
    @State private var years = [Int]()
    @State private var catalog = AlbumCatalog()
    @State private var album = "*"
    @State private var assets = [PHAsset]()
    @State private var selected = Set<String>()
    @State private var station = Station.read()
    @State private var disk: URL?
    @AppStorage("exportYear") private var exportYear = String(Calendar(identifier: .gregorian).component(.year, from: Date()))
    @State private var usingStation = false
    @State private var settingsWindow: SettingsWindow?
    @State private var badgeFolders = [ExportHistory.Entry]()
    @State private var badgeTask: Task<Void, Never>?
    @State private var revision = 0
    @State private var folder: URL?
    @State private var status = "Bitte Fotomediathek freigeben"
    @State private var log = ""
    @State private var running = false
    @State private var stop = false
    @State private var done = 0
    @State private var total = 0
    @State private var authorized = false
    @State private var confirm = false

    private var selectedAlbum: PHAssetCollection? {
        catalog.albums.first { $0.localIdentifier == album }
    }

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
                AlbumPicker(catalog: catalog, selection: $album)
                Button("Alle auswählen") { selected = Set(assets.map(\.localIdentifier)) }
                Button("Keine") { selected.removeAll() }
            }.disabled(running || !authorized)
            .onChange(of: album) { _,_ in reload() }
            dateControls
                .disabled(running || !authorized)
                .onChange(of: filter) { _, _ in applyFilter() }
            List(assets,id: \.localIdentifier,selection:$selected) { asset in
                HStack(spacing:12) {
                    ExportBadge(asset: asset, folders: badgeFolders, revision: revision)
                    Thumbnail(asset:asset).id(asset.localIdentifier)
                    Text(PHAssetResource.assetResources(for:asset).first?.originalFilename ?? "Aufnahme")
                    Spacer()
                    if let date = asset.creationDate { Text(date,style:.date).foregroundStyle(.secondary) }
                    Text(asset.mediaType == .video ? "Video" : asset.mediaSubtypes.contains(.photoLive) ? "Live Photo" : "Foto")
                        .frame(width:90,alignment:.trailing)
                }.padding(.vertical,2).tag(asset.localIdentifier)
            }.disabled(running).listStyle(.inset).clipShape(RoundedRectangle(cornerRadius:10))
            HStack {
                settingsMenu
                Text(badgeRoot?.path ?? "Bitte in den Einstellungen ein Ziel wählen")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                if station.prefersNAS && station.enabled { Text("Auto-Sync aktiv").foregroundStyle(.teal) }
            }

            Divider()
            HStack {
                VStack(alignment:.leading) {
                    if mode == .albumName && !running && selectedAlbum == nil {
                        Text("Für „Albumname“ bitte ein Album auswählen.").foregroundStyle(.secondary)
                    }
                    Text(status).bold()
                    Text("\(selected.count) von \(assets.count) ausgewählt").foregroundStyle(.secondary)
                }
                Spacer()
                if running {
                    Button("Nach dieser Aufnahme stoppen") { stop = true }.disabled(stop)
                } else {
                    Button((mode == .region || mode == .albumName) ? "Ordner prüfen …" : "Exportieren") { prepareExport() }.buttonStyle(.borderedProminent)
                        .disabled(folder == nil || selected.isEmpty ||
                                  (mode == .albumName && selectedAlbum == nil) ||
                                  (mode == .manual && !ExportGroup.validName(manualName)))
                }
            }
            if running { ProgressView(value:Double(done),total:Double(max(total,1))) }
            if !log.isEmpty {
                ScrollView { Text(log).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    .frame(height:90)
            }
            Text("© Malle 2026").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(20).disabled(planning || settingsWindow != nil)
        .overlay {
            if planning && usingStation && station.enabled {
                Button("Vorbereitung abbrechen") { stop = true }.padding().background(.regularMaterial)
            }
        }
        .task {
            await load()
            restoreTarget()
            while !Task.isCancelled {
                checkStation()
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            }
        }
        .sheet(isPresented: $preview, onDismiss: {
            if accepted { confirm = true } else { groups = [] }
            accepted = false
        }) {
            FolderPreview(groups: $groups, lodging: station.lodging, usesAlbumName: mode == .albumName) {
                accepted = true
                preview = false
            }
        }
        .alert("Auswahl exportieren?",isPresented:$confirm) {
            Button("Abbrechen",role:.cancel) { groups = [] }
            Button("Export starten") { Task { await run() } }
        } message: {
            if usingStation {
                Text("Ziel: \(station.share)/\(exportYear) · \(selected.count) Aufnahmen")
            }
            if mode == .albumName, let name = groups.first?.name {
                Text("Unterordner: \(name)")
            }
            Text("Identische Dateien werden übersprungen. Bei Namenskonflikten wird die neue Datei nummeriert. Fehlt die bearbeitete Live-MOV, wird die Original-MOV verwendet. Standortdaten können enthalten sein.")
        }
    }


    private var settingsMenu: some View {
        HStack {
            Button(action: openSettings) {
                Label("Einstellungen", systemImage: "gearshape")
            }.keyboardShortcut(",", modifiers: .command)
            if station.prefersNAS && station.address != nil {
                if disk == nil { Button("Verbinden") { connect() } }
                else if station.enabled { Button("Jetzt synchronisieren") { checkStation(force: true) } }
            }
        }.disabled(running)
    }

    @MainActor private func restoreTarget() {
        mode = FolderMode(rawValue: station.folderMode ?? "") ?? .flat
        manualName = station.manualFolder ?? ""
        if !station.prefersNAS {
            disk = nil
            usingStation = false
            folder = nil
            if let path = station.localPath, !path.isEmpty {
                var directory: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue {
                    folder = URL(fileURLWithPath: path, isDirectory: true)
                    status = "Lokaler Export bereit"
                } else { status = "Lokaler Zielordner nicht verfügbar" }
            }
        }
        refreshBadges()
    }

    @MainActor private func openSettings() {
        guard settingsWindow == nil, !running, !planning else { return }
        let controller = SettingsWindow()
        let now = Calendar(identifier: .gregorian).component(.year, from: Date())
        let choices = Set(years + [Int(exportYear) ?? now] + Array((now - 20)...(now + 1))).sorted(by: >)
        settingsWindow = controller
        controller.closed = { settingsWindow = nil }
        let editor = ExportSettings(config: station, year: exportYear, mode: mode,
            manualName: manualName, useNAS: station.prefersNAS, localPath: station.localPath ?? "",
            catalog: catalog, years: choices) { [weak controller] value, year, open in
                controller?.close()
                guard let value = value else { return }
                let reset = station.address != value.address || station.prefersNAS != value.prefersNAS
                    || station.enabled != value.enabled || station.source != value.source
                if reset { disk = nil; folder = nil; usingStation = false }
                station = value
                exportYear = year
                UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "station")
                restoreTarget()
                if value.prefersNAS {
                    if open { connect() } else { checkStation() }
                }
            }
        controller.show(editor)
    }

    @MainActor private func connect() {
        guard let address = station.address else { return }
        if station.mount() != nil {
            checkStation(force: true)
        } else if !NSWorkspace.shared.open(address) {
            status = "SMB-Adresse konnte nicht geöffnet werden"
        }
    }

    private var badgeRoot: URL? {
        usingStation ? folder?.appendingPathComponent(exportYear, isDirectory: true) : folder
    }

    @MainActor private func refreshBadges() {
        badgeTask?.cancel()
        badgeFolders = []
        revision += 1
        guard let root = badgeRoot else { return }
        badgeTask = Task { @MainActor in
            let paths = await Task.detached(priority: .utility) { ExportHistory.catalog(root) }.value
            guard !Task.isCancelled, badgeRoot == root else { return }
            badgeFolders = paths
            revision += 1
        }
    }

    @MainActor private func checkStation(force: Bool = false) {
        guard station.prefersNAS, settingsWindow == nil, !running, !planning, !preview, !confirm, groups.isEmpty,
              station.address != nil else { return }
        guard let volume = station.mount() else {
            if disk != nil {
                if usingStation { folder = nil; usingStation = false; refreshBadges() }
                disk = nil
                status = "Synology getrennt"
            } else if force { status = "Bitte zuerst die Synology verbinden." }
            return
        }
        guard force || disk != volume else { return }
        disk = volume
        folder = volume
        usingStation = true
        refreshBadges()
        guard station.enabled, authorized else { status = "Synology verbunden"; return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let result: PHFetchResult<PHAsset>
        if station.source == "*" {
            result = PHAsset.fetchAssets(with: options)
        } else {
            guard !station.source.isEmpty,
                  let source = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [station.source], options: nil).firstObject
            else { status = "Sync-Album nicht verfügbar. Bitte Synology-Einstellungen prüfen."; return }
            result = PHAsset.fetchAssets(in: source, options: options)
        }
        let batch = result.objects(at: IndexSet(integersIn: 0..<result.count))
        guard !batch.isEmpty else { status = "Sync-Quelle ist leer"; return }
        let config = station
        stop = false
        planning = true
        status = "Synchronisierung wird vorbereitet …"
        Task { @MainActor in
            var plan = await Task.detached(priority: .userInitiated) {
                ExportGroup.syncPlan(batch, config: config)
            }.value
            if config.regions {
                var names = Set<String>()
                var tried = false
                for i in plan.indices {
                    if stop { planning = false; status = "Sync abgebrochen"; return }
                    guard config.mount()?.path == volume.path else {
                        planning = false
                        status = "Synology getrennt"
                        disk = nil
                        folder = nil
                        usingStation = false
                        refreshBadges()
                        return
                    }
                    status = "Ordner \(i + 1) von \(plan.count) bestimmen …"
                    let firstID = plan[i].items.first?.localIdentifier ?? ""
                    let raw = [config.host.lowercased(), config.share, plan[i].yearFolder ?? "", config.source,
                               String(config.radius), String(config.lodging), firstID].joined(separator: "|")
                    let key = "region." + SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
                    plan[i].stationKey = key
                    if let known = UserDefaults.standard.string(forKey: key), ExportGroup.validName(known) {
                        plan[i].name = known
                    } else if let point = plan[i].namingPoint {
                        if tried { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                        tried = true
                        if let city = try? await PlaceNames.label(point, lodging: config.lodging) {
                            let name = plan[i].datePrefix + city
                            if ExportGroup.validName(name) { plan[i].name = name }
                        }
                    }
                    let scope = (plan[i].yearFolder ?? "") + "/"
                    let base = plan[i].name
                    var suffix = 2
                    while names.contains(scope + plan[i].name.lowercased()) {
                        plan[i].name = base + " (\(suffix))"
                        suffix += 1
                    }
                    names.insert(scope + plan[i].name.lowercased())
                }
            }
            planning = false
            if stop { status = "Sync abgebrochen"; return }
            groups = plan
            await run()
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
            catalog = AlbumCatalog()
            album = ""
            albumAssets = []; assets = []; selected.removeAll()
            status = "Zugriff unter Systemeinstellungen › Datenschutz & Sicherheit › Fotos erlauben"
            return
        }
        catalog = AlbumCatalog.fetch()
        if album != "*" && !catalog.albums.contains(where: { $0.localIdentifier == album }) {
            album = ""
        }
        reload()
        refreshBadges()
    }

    func reload() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key:"creationDate",ascending:false)]
        options.predicate = NSPredicate(format:"mediaType == %d OR mediaType == %d",PHAssetMediaType.image.rawValue,PHAssetMediaType.video.rawValue)
        let result: PHFetchResult<PHAsset>
        guard authorized else { return }
        if album == "*" {
            result = PHAsset.fetchAssets(with: options)
        } else if let item = selectedAlbum {
            result = PHAsset.fetchAssets(in: item, options: options)
        } else {
            albumAssets = []
            assets = []
            selected.removeAll()
            status = "Bitte ein Album auswählen"
            return
        }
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
        case .albumName:
            guard let source = selectedAlbum else { return }
            var group = ExportGroup(name: "", items: batch)
            group.name = group.albumFolderName(source.localizedTitle ?? "")
            groups = [group]
            preview = true
            return
        case .region:
            break
        }
        stop = false
        let km = station.radius
        let precise = station.lodging
        planning = true
        status = "Export wird vorbereitet …"
        Task {
            let plan = await Task.detached(priority: .userInitiated) {
                ExportGroup.planRegions(batch, radius: km, precise: precise)
            }.value
            if stop { planning = false; status = "Abgebrochen"; return }
            groups = plan
            planning = false
            status = "Auswahl bereit"
            preview = true
        }
    }

    @MainActor func run() async {
        guard let folder = folder, !running else { return }
        running = true; stop = false; done = 0; log = ""
        defer { running = false; refreshBadges() }
        let plan = groups
        groups = []
        total = plan.reduce(0) { $0 + $1.items.count }
        var errors = 0
        var dateWarnings = 0
        var archives = [Archive]()
        for group in plan {
            if usingStation && (disk == nil || station.mount() != disk) { status = "Synology getrennt"; return }
            if stop { break }
            let archive: Archive
            do {
                let root: URL
                if usingStation {
                    let year = group.yearFolder ?? exportYear
                    guard !year.isEmpty else { throw Problem("Jahresordner fehlt") }
                    root = try ExportGroup(name: year).destination(in: folder)
                } else {
                    root = folder
                }
                archive = Archive(try group.destination(in: root))
                archives.append(archive)
                if let key = group.stationKey { UserDefaults.standard.set(group.name, forKey: key) }
            } catch {
                errors += group.items.count
                done += group.items.count
                log = String(("Fehler · " + group.name + " · " + error.localizedDescription + "\n" + log).prefix(18000))
                continue
            }
            for item in group.items {
                if stop { break }
                if usingStation && station.mount() != disk {
                    status = "Synology getrennt · Export angehalten"
                    return
                }
                status = "Exportiere \(done+1) von \(total)"
                do {
                    let result = try await archive.save(item)
                    let message = result.message
                    if result.dateWarning { dateWarnings += 1 }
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
        if !archives.isEmpty {
            status = "Prüfe Erstell- und Änderungsdatum …"
            if usingStation { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            for archive in archives {
                if usingStation && (disk == nil || station.mount() != disk) {
                    status = "Synology getrennt · Datumsprüfung unvollständig"
                    return
                }
                let warnings = await archive.verifyDates()
                dateWarnings += warnings.count
                if !warnings.isEmpty {
                    log = String((warnings.joined(separator: "\n") + "\n" + log).prefix(18000))
                }
            }
        }
        status = "\(done) von \(total) geprüft · \(errors) Fehler"
        if dateWarnings > 0 { status += " · \(dateWarnings) Datumswarnungen" }
    }
}

private enum FolderMode: String, CaseIterable {
    case flat = "Keine"
    case region = "Automatische Namensvergabe"
    case manual = "Manuell"
    case albumName = "Albumname"
}

private struct ExportGroup: Identifiable {
    let id = UUID()
    var name: String
    var items: [PHAsset] = []
    var yearFolder: String?
    var stationKey: String?
    var inferredCount = 0
    var anchor: CLLocation?
    var namingPoint: CLLocation?

    // Sample across the whole group to find a representative location.
    func representativeLocation(precise: Bool) -> CLLocation? {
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
        if precise { return CLLocation(latitude: best.coordinate.latitude, longitude: best.coordinate.longitude) }
        let c = best.coordinate
        return CLLocation(latitude: (c.latitude * 100).rounded() / 100,
                          longitude: (c.longitude * 100).rounded() / 100)
    }

    var valid: Bool { Self.validName(name) }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 200 && !name.hasPrefix(".") &&
        !name.hasSuffix(".") && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        name.rangeOfCharacter(from: invalidCharacters) == nil
    }

    private static let invalidCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)

    func albumFolderName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: Self.invalidCharacters)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = cleaned.isEmpty ? "Album" : cleaned
        // Preserve an existing ISO date in the Photos album title.
        let dated = base.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}($|[ _-])"#, options: .regularExpression) != nil
        var suggestion = dated ? base : datePrefix + base
        while suggestion.utf8.count > 200 { suggestion.removeLast() }
        return suggestion.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    }

    var datePrefix: String {
        guard let date = items.lazy.compactMap({ $0.creationDate }).min() else { return "Ohne Datum " }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date) + " "
    }

    var summary: String {
        let dates = [items.first?.creationDate, items.last?.creationDate].compactMap { $0 }
        let labels = dates.map { $0.formatted(date: .numeric, time: .omitted) }
        let span = labels.first == labels.last ? (labels.first ?? "Ohne Datum") : labels.joined(separator: " – ")
        return "\(items.count) Aufnahmen · \(span)"
    }

    // Dashboard supplies newest first. Process oldest first for stable region anchors.
    static func syncPlan(_ batch: [PHAsset], config: Station) -> [ExportGroup] {
        let calendar = Calendar(identifier: .gregorian)
        let buckets = Dictionary(grouping: batch) { asset -> String in
            guard let date = asset.creationDate else { return "Ohne Datum" }
            return String(calendar.component(.year, from: date))
        }
        var result = [ExportGroup]()
        for year in buckets.keys.sorted() {
            guard let items = buckets[year] else { continue }
            var parts = config.regions
                ? planRegions(items, radius: config.radius, precise: config.lodging)
                : [ExportGroup(name: "", items: items)]
            for i in parts.indices { parts[i].yearFolder = year }
            result.append(contentsOf: parts)
        }
        return result
    }

    static func planRegions(_ batch: [PHAsset], radius: Int, precise: Bool) -> [ExportGroup] {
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
            let prefix = groups[i].datePrefix
            groups[i].name = prefix + groups[i].name
            let point = groups[i].representativeLocation(precise: precise)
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
    let lodging: Bool
    let usesAlbumName: Bool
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
                        city = try await PlaceNames.label(point, lodging: lodging)
                        cache[key] = city
                    }
                    guard !Task.isCancelled, let index = groups.firstIndex(where: { $0.id == entry.id }),
                          groups[index].name == entry.name else { continue }
                    let base = entry.datePrefix + city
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
            if usesAlbumName {
                Text("Alle ausgewählten Aufnahmen kommen in diesen Ordner. Du kannst den Namen hier ändern.")
                Text("Ein vorhandenes Datum am Anfang des Albumnamens bleibt erhalten. Sonst wird das früheste ausgewählte Aufnahmedatum ergänzt.").foregroundStyle(.secondary)
            } else {
                Text("Namen direkt bearbeiten. Gleiche Namen legen Gruppen zusammen. Neue Namen können bei erneutem Export Kopien erzeugen.")
                Text("Das Datum entspricht der ersten Aufnahme der Gruppe. Ortsnamen sind Vorschläge von Apple Karten.").foregroundStyle(.secondary)
            }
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
        .onAppear { if !usesAlbumName { startLookup(groups) } }
        .onDisappear { lookup?.cancel() }
    }
}

private struct Station: Codable {
    var useNAS: Bool?
    var localPath: String?
    var folderMode: String?
    var manualFolder: String?
    var prefersNAS: Bool { useNAS ?? (address != nil) }
    var host = ""
    var share = ""
    var user = ""
    var source = ""
    var enabled = false
    var regions = false
    var radius = 30
    var lodging = false

    static func read() -> Station {
        guard let data = UserDefaults.standard.data(forKey: "station"),
              var value = try? JSONDecoder().decode(Station.self, from: data) else { return Station() }
        // Require explicit opt-in again before changing a saved sync destination.
        if let object = try? JSONSerialization.jsonObject(with: data),
           let legacy = object as? [String: Any], legacy["subfolder"] != nil {
            value.enabled = false
        }
        return value
    }

    var address: URL? {
        guard !host.isEmpty, host.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil,
              ExportGroup.validName(share), !user.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = "smb"
        c.host = host
        c.user = user
        c.path = "/" + share
        return c.url
    }

    func mount() -> URL? {
        guard address != nil else { return nil }
        let keys: Set<URLResourceKey> = [.volumeURLForRemountingKey]
        let disks = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: []) ?? []
        return disks.first { disk in
            guard let values = try? disk.resourceValues(forKeys: keys),
                  let remote = values.volumeURLForRemounting,
                  remote.scheme?.lowercased() == "smb",
                  remote.host?.lowercased() == host.lowercased(),
                  remote.pathComponents.count == 2,
                  remote.lastPathComponent.caseInsensitiveCompare(share) == .orderedSame else { return false }
            return remote.user == nil || remote.user == "" || remote.user?.removingPercentEncoding?.lowercased() == user.lowercased()
        }
    }

}

@MainActor
private final class SettingsWindow: NSObject, NSWindowDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: 610),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    var closed: (() -> Void)?

    func show(_ editor: ExportSettings) {
        window.title = "PhotoSync DS – Einstellungen"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: editor)
        window.contentMinSize = NSSize(width: 520, height: 430)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }

    func windowWillClose(_ notification: Notification) {
        closed?()
        closed = nil
    }
}

private struct ExportSettings: View {
    @State var config: Station
    @State var year: String
    @State var mode: FolderMode
    @State var manualName: String
    @State var useNAS: Bool
    @State var localPath: String
    let catalog: AlbumCatalog
    let years: [Int]
    let finish: (Station?, String, Bool) -> Void

    private var ready: Bool {
        if mode == .manual && !ExportGroup.validName(manualName) { return false }
        if useNAS { return config.address != nil && (!config.enabled || !config.source.isEmpty) }
        return !localPath.isEmpty
    }

    private func commit(connect: Bool) {
        var value = config
        value.useNAS = useNAS
        value.localPath = localPath
        value.folderMode = mode.rawValue
        value.manualFolder = manualName
        finish(value, year, connect)
    }

    private var destination: some View {
        Section("Exportziel") {
            Picker("Exportieren nach", selection: $useNAS) {
                Text("Lokal").tag(false)
                Text("Synology").tag(true)
            }.pickerStyle(.segmented)
            if useNAS {
                TextField("IP-Adresse oder Hostname", text: $config.host)
                TextField("Freigabe", text: $config.share, prompt: Text("photo"))
                TextField("Benutzername", text: $config.user)
                Picker("Jahresordner", selection: $year) {
                    ForEach(years, id: \.self) { value in Text(String(value)).tag(String(value)) }
                    Text("Ohne Datum").tag("Ohne Datum")
                }
                Text("Das Kennwort gibst du beim Verbinden im macOS-Dialog ein.").font(.caption)
            } else {
                Button("Zielordner wählen …") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url { localPath = url.path }
                }
                Text(localPath.isEmpty ? "Noch kein Ordner gewählt" : localPath)
                    .font(.caption).textSelection(.enabled)
                Text("Solange „Lokal“ gewählt ist, pausiert der Synology-Auto-Sync.").font(.caption)
            }
        }
    }

    @ViewBuilder private var organization: some View {
        Section("Manueller Export") {
            Picker("Unterordner", selection: $mode) {
                ForEach(FolderMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if mode == .albumName {
                Text("Ein Ordner pro Auswahl mit Datum und Albumname, z. B. 2025-01-25 SKV Jahresfeier. Vor dem Export kannst du den Namen ändern.").font(.caption)
            } else if mode == .manual {
                TextField("Ordnername", text: $manualName)
                if !ExportGroup.validName(manualName) {
                    Text("Bitte einen einzelnen gültigen Ordnernamen eingeben.").foregroundStyle(.red)
                }
            }
        }
        Section("Automatische Namensvergabe") {
            Picker("Umkreis", selection: $config.radius) {
                ForEach([5,10,20,30,50,100], id: \.self) { Text("\($0) km").tag($0) }
            }
            Toggle("Campingplätze und Hotels in Apple Karten suchen", isOn: $config.lodging)
            Text(config.lodging ? "Genauere GPS-Position je Gruppe an Apple." : "Gerundete GPS-Position je Gruppe an Apple.").font(.caption)
        }
    }

    private var automaticSync: some View {
        Section("Synology · Auto-Sync") {
            Toggle("Beim Verbinden automatisch sichern", isOn: $config.enabled)
            if config.enabled {
                AlbumPicker(catalog: catalog, selection: $config.source, sync: true)
                Toggle("Unterordner automatisch nach Ort benennen", isOn: $config.regions)
                Text("Alle Aufnahmen der Quelle nach Aufnahmejahr sichern, unabhängig von Auswahl und Filter.").font(.caption)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                destination
                organization
                if useNAS { automaticSync }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("Abbrechen") { finish(nil, year, false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Speichern") { commit(connect: false) }.disabled(!ready).keyboardShortcut(.defaultAction)
                if useNAS {
                    Button("Speichern und verbinden") { commit(connect: true) }.disabled(!ready)
                }
            }.padding()
        }.frame(minWidth: 520, minHeight: 430)
    }
}

private enum PlaceNames {
    static func label(_ point: CLLocation, lodging: Bool) async throws -> String {
        var title: String?
        if lodging {
            let request = MKLocalPointsOfInterestRequest(center: point.coordinate, radius: 300)
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.campground, .hotel])
            if let result = try? await MKLocalSearch(request: request).start() {
                let hits = result.mapItems.compactMap { item -> (Double, String)? in
                    guard let name = item.name, let location = item.placemark.location else { return nil }
                    let distance = location.distance(from: point)
                    let limit: Double = item.pointOfInterestCategory == .campground ? 300 : 80
                    return distance <= limit ? (distance, name) : nil
                }.sorted { $0.0 < $1.0 }
                if let first = hits.first, hits.count == 1 || hits[1].0 > first.0 + 40 { title = first.1 }
            }
        }
        try Task.checkCancellation()
        if title == nil {
            let places = try await CLGeocoder().reverseGeocodeLocation(point, preferredLocale: Locale(identifier: "de_DE"))
            if let place = places.first {
                title = place.locality ?? place.subAdministrativeArea ?? place.administrativeArea ?? place.country
            }
        }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let clean = (title ?? "").components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Problem("Kein Ort gefunden") }
        return clean
    }
}

enum ExportHistory {
    static func identity(_ url: URL) -> String {
        guard let v = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeURLForRemountingKey]),
              let volume = v.volume, let remote = v.volumeURLForRemounting,
              remote.scheme?.lowercased() == "smb", let host = remote.host,
              url.standardizedFileURL.pathComponents.starts(with: volume.standardizedFileURL.pathComponents)
        else { return url.standardizedFileURL.path }
        let relative = url.standardizedFileURL.pathComponents.dropFirst(volume.standardizedFileURL.pathComponents.count)
        return "smb://" + host.lowercased() + remote.path + "/" + relative.joined(separator: "/")
    }

    static func index(_ path: String, _ id: String) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: false)
        let key = SHA256.hash(data: Data((path + "|" + id).utf8)).map { String(format: "%02x", $0) }.joined()
        return base.appendingPathComponent("PhotoSyncDS/Index").appendingPathComponent(key)
    }

    struct Entry {
        let folder: URL
        let key: String
    }

    static func catalog(_ root: URL) -> [Entry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let folders = [root] + children.filter {
            guard let v = try? $0.resourceValues(forKeys: keys) else { return false }
            return v.isDirectory == true && v.isSymbolicLink != true
        }
        return folders.map { Entry(folder: $0, key: identity($0)) }
    }

    static func current(_ asset: PHAsset, folders: [Entry]) -> Bool {
        guard let date = asset.modificationDate else { return false }
        for entry in folders {
            let folder = entry.folder
            let candidates = entry.key == folder.standardizedFileURL.path ? [entry.key] : [entry.key, folder.standardizedFileURL.path]
            guard let data = candidates.lazy.compactMap({ key -> Data? in
                guard let url = try? ExportHistory.index(key, asset.localIdentifier) else { return nil }
                return try? Data(contentsOf: url)
            }).first,
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.modified == date, !record.hashes.isEmpty,
                  (record.stem as NSString).lastPathComponent == record.stem else { continue }
            if record.hashes.keys.allSatisfy({ ext in
                guard ext == "MOV" || ext == "HEIC" else { return false }
                let url = folder.appendingPathComponent(record.stem + "." + ext)
                guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]) else { return false }
                return v.isRegularFile == true && v.isSymbolicLink != true && (v.fileSize ?? 0) > 0
            }) { return true }
        }
        return false
    }
}

private struct ExportBadge: View {
    let asset: PHAsset
    let folders: [ExportHistory.Entry]
    let revision: Int
    @State private var checked = false
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green).opacity(checked && !folders.isEmpty ? 1 : 0)
            .help("Version im Exportindex und Dateien am Ziel vorhanden")
            .task(id: revision) {
                checked = false
                guard !folders.isEmpty else { return }
                let item = asset, paths = folders
                let result = await Task.detached(priority: .utility) {
                    ExportHistory.current(item, folders: paths)
                }.value
                if !Task.isCancelled { checked = result }
            }
    }
}
