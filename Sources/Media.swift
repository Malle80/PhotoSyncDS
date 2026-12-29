import Photos
import AVFoundation
import UniformTypeIdentifiers
import ImageIO

struct Problem: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

enum Media {
    static func image(_ asset: PHAsset, to url: URL) throws {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        var bytes: Data?
        var failure: Error?
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
            bytes = data
            failure = info?[PHImageErrorKey] as? Error
        }
        if let failure = failure { throw failure }
        guard let data = bytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw Problem("Aktuelles Bild fehlt") }
        if (CGImageSourceGetType(source) as String?) == UTType.heic.identifier {
            try data.write(to: url, options: .withoutOverwriting)
            return
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else { throw Problem("HEIC-Encoder fehlt") }
        let settings = [kCGImageDestinationLossyCompressionQuality as String: 0.96]
        CGImageDestinationAddImageFromSource(dest, source, 0, settings as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Problem("HEIC konnte nicht geschrieben werden") }
    }

    static func live(_ resource: PHAssetResource, to url: URL) async throws {
        guard UTType(resource.uniformTypeIdentifier)?.conforms(to: .quickTimeMovie) == true
        else { throw Problem("Live-Video liegt nicht im MOV-Format vor") }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error = error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }

    static func movie(_ asset: PHAsset, to url: URL) async throws {
        let options = PHVideoRequestOptions()
        options.version = .current
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        let session: AVAssetExportSession = try await withCheckedThrowingContinuation { c in
            PHImageManager.default().requestExportSession(forVideo: asset, options: options,
                exportPreset: AVAssetExportPresetHighestQuality) { session, info in
                if let session = session { c.resume(returning: session) }
                else { c.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? Problem("Video nicht verfügbar")) }
            }
        }
        guard session.supportedFileTypes.contains(.mov) else { throw Problem("MOV-Export nicht unterstützt") }
        session.outputURL = url
        session.outputFileType = .mov
        await session.export()
        guard session.status == .completed else { throw session.error ?? Problem("Videoexport fehlgeschlagen") }
    }
}
