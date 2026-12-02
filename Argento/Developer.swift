import Foundation
import CoreImage
import ImageIO
import Photos
import UIKit

struct DevelopSettings {
    var look: Look
    var film: FilmSettings
    var exposure: Double
    var applyLook: Bool
}

/// "Camera oscura": sviluppa il RAW (stile Process Zero) e applica il Look.
enum Developer {
    static let context = CIContext(options: [.cacheIntermediates: false])

    static func develop(_ capture: CapturedPhoto, settings: DevelopSettings, scale: CGFloat = 1) -> CIImage? {
        var image: CIImage?
        if let dng = capture.dng {
            image = developRAW(dng, settings: settings, scale: Float(scale))
        } else if let data = capture.processed {
            image = developProcessed(data, settings: settings, scale: scale)
        }
        guard let img = image else { return nil }
        return img.cropped(to: capture.aspect.cropRect(for: img.extent))
    }

    /// Sviluppo minimo: un solo scatto, niente tone mapping locale, quasi niente riduzione rumore.
    static func developRAW(_ dng: Data, settings: DevelopSettings, scale: Float) -> CIImage? {
        guard let raw = CIRAWFilter(imageData: dng, identifierHint: "com.adobe.raw-image") else { return nil }
        raw.scaleFactor = scale
        raw.exposure = Float(settings.exposure)
        raw.boostAmount = 0.8
        if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
        if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0.1 }
        if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 0.4 }
        if raw.isSharpnessSupported { raw.sharpnessAmount = 0.15 }
        guard var img = raw.outputImage else { return nil }
        if settings.applyLook {
            img = FilmEngine.shared.apply(look: settings.look, film: settings.film, to: img)
        }
        return img
    }

    static func developProcessed(_ data: Data, settings: DevelopSettings, scale: CGFloat) -> CIImage? {
        guard var img = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        if scale < 1 {
            img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        if abs(settings.exposure) > 0.001 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: settings.exposure])
        }
        if settings.applyLook {
            img = FilmEngine.shared.apply(look: settings.look, film: settings.film, to: img)
        }
        return img
    }

    /// JPG con i metadati dello scatto originale (data, ISO, tempo, obiettivo, GPS…),
    /// come fa Halide: così Foto riconosce JPG e RAW come la stessa foto.
    static func jpegData(_ img: CIImage, metadataFrom source: Data? = nil) -> Data? {
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let rect = CGRect(x: img.extent.minX.rounded(), y: img.extent.minY.rounded(),
                          width: img.extent.width.rounded(.down), height: img.extent.height.rounded(.down))
        guard let cg = context.createCGImage(img, from: rect, format: .RGBA8, colorSpace: cs) else { return nil }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }

        var props: [CFString: Any] = [:]
        if let source,
           let src = CGImageSourceCreateWithData(source as CFData, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            // tengo solo i blocchi di metadati descrittivi
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary,
                        kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] {
                if let v = original[key] { props[key] = v }
            }
            if var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1   // i pixel sono già ruotati
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
            if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = cg.width
                exif[kCGImagePropertyExifPixelYDimension] = cg.height
                props[kCGImagePropertyExifDictionary] = exif
            }
        }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImageDestinationLossyCompressionQuality] = 0.93

        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func uiImage(_ img: CIImage, maxSide: CGFloat) -> UIImage? {
        let longest = max(img.extent.width, img.extent.height)
        guard longest > 0 else { return nil }
        let s = min(1, maxSide / longest)
        var scaled = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        scaled = scaled.transformed(by: CGAffineTransform(translationX: -scaled.extent.minX, y: -scaled.extent.minY))
        let rect = CGRect(x: 0, y: 0, width: floor(scaled.extent.width), height: floor(scaled.extent.height))
        guard let cg = context.createCGImage(scaled, from: rect, format: .RGBA8,
                                             colorSpace: CGColorSpace(name: CGColorSpace.displayP3)) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Esito del salvataggio nel Rullino.
enum SaveResult {
    case paired                 // JPG + RAW nella stessa foto
    case single                 // solo JPG (nessun RAW)
    case separate(String)       // coppia rifiutata: JPG e DNG come due foto; il testo spiega perché
    case failed(String)
}

/// Salva nel Rullino. Prova in ordine:
/// 1. JPG + DNG abbinati, passando i file (metodo dei sample Apple);
/// 2. JPG + DNG abbinati, passando i dati in memoria;
/// 3. DNG e JPG come due foto separate (il JPG per ultimo, così è la foto più recente).
enum PhotoSaver {
    static func save(photo: Data, uti: String, dng: Data?, completion: @escaping (SaveResult) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(.failed("permesso Foto non concesso (stato \(status.rawValue))"))
                return
            }
            guard let dng else {
                saveSingle(photo, uti: uti) { error in
                    completion(error == nil ? .single : .failed(error!))
                }
                return
            }
            savePairFromFiles(photo: photo, uti: uti, dng: dng) { fileError in
                guard let fileError else { completion(.paired); return }
                savePair(photo: photo, uti: uti, dng: dng) { dataError in
                    guard dataError != nil else { completion(.paired); return }
                    let reason = fileError
                    saveSingle(dng, uti: "com.adobe.raw-image") { _ in
                        saveSingle(photo, uti: uti) { jpgError in
                            if let jpgError {
                                completion(.failed(jpgError))
                            } else {
                                completion(.separate(reason))
                            }
                        }
                    }
                }
            }
        }
    }

    private static func savePairFromFiles(photo: Data, uti: String, dng: Data, completion: @escaping (String?) -> Void) {
        let dir = FileManager.default.temporaryDirectory
        let id = UUID().uuidString
        let jpgURL = dir.appendingPathComponent("\(id).jpg")
        let dngURL = dir.appendingPathComponent("\(id).dng")
        do {
            try photo.write(to: jpgURL)
            try dng.write(to: dngURL)
        } catch {
            completion("scrittura file temporanei")
            return
        }
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.uniformTypeIdentifier = uti
            request.addResource(with: .photo, fileURL: jpgURL, options: photoOptions)
            let rawOptions = PHAssetResourceCreationOptions()
            rawOptions.uniformTypeIdentifier = "com.adobe.raw-image"
            rawOptions.shouldMoveFile = true
            request.addResource(with: .alternatePhoto, fileURL: dngURL, options: rawOptions)
        }, completionHandler: { ok, error in
            try? FileManager.default.removeItem(at: jpgURL)
            try? FileManager.default.removeItem(at: dngURL)
            completion(ok ? nil : describe(error))
        })
    }

    private static func savePair(photo: Data, uti: String, dng: Data, completion: @escaping (String?) -> Void) {
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.uniformTypeIdentifier = uti
            request.addResource(with: .photo, data: photo, options: photoOptions)
            let rawOptions = PHAssetResourceCreationOptions()
            rawOptions.uniformTypeIdentifier = "com.adobe.raw-image"
            request.addResource(with: .alternatePhoto, data: dng, options: rawOptions)
        }, completionHandler: { ok, error in
            completion(ok ? nil : describe(error))
        })
    }

    private static func saveSingle(_ data: Data, uti: String, completion: @escaping (String?) -> Void) {
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = uti
            request.addResource(with: .photo, data: data, options: options)
        }, completionHandler: { ok, error in
            completion(ok ? nil : describe(error))
        })
    }

    private static func describe(_ error: Error?) -> String {
        guard let error else { return "errore sconosciuto di Foto" }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }
}
