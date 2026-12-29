import SwiftUI
import Photos
import AppKit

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

struct Dashboard: View {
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
                    Button("Exportieren") { confirm = true }.buttonStyle(.borderedProminent)
                        .disabled(folder == nil || selected.isEmpty)
                }
            }
            if running { ProgressView(value:Double(done),total:Double(max(total,1))) }
            if !log.isEmpty {
                ScrollView { Text(log).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    .frame(height:90)
            }
        }.padding(20).task { await load() }
        .alert("Auswahl exportieren?",isPresented:$confirm) {
            Button("Abbrechen",role:.cancel) {}
            Button("Export starten") { Task { await run() } }
        } message: {
            Text("Bereits von dieser App exportierte Dateien werden bei neuen Bearbeitungen aktualisiert. Fehlt die bearbeitete Live-MOV, wird die Original-MOV verwendet. Standortdaten können enthalten sein.")
        }
    }

    @MainActor func load() async {
        let access = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
        authorized = access == .authorized || access == .limited
        guard authorized else {
            assets = []; selected.removeAll()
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
        assets = result.objects(at:IndexSet(integersIn:0..<result.count))
        selected.removeAll()
        status = "Aufnahmen oder ganzes Album auswählen"
    }

    @MainActor func run() async {
        guard let folder = folder, !running else { return }
        running = true; stop = false; done = 0; log = ""
        defer { running = false }
        let archive = Archive(folder)
        let batch = assets.filter { selected.contains($0.localIdentifier) }
        total = batch.count
        var errors = 0
        for item in batch {
            if stop { break }
            status = "Exportiere \(done+1) von \(total)"
            do {
                let message = try await archive.save(item)
                log = message + "\n" + log
            } catch {
                errors += 1
                let name = PHAssetResource.assetResources(for:item).first?.originalFilename ?? item.localIdentifier
                log = "Fehler · " + name + " · " + error.localizedDescription + "\n" + log
            }
            log = String(log.prefix(18000))
            done += 1
        }
        status = "\(done) von \(total) geprüft · \(errors) Fehler"
    }
}
