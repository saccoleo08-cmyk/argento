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

    static func jpegData(_ img: CIImage) -> Data? {
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: img, colorSpace: cs, options: [key: 0.93])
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

/// Salva nel Rullino: il JPG come foto principale e il DNG come RAW abbinato (RAW+JPEG).
enum PhotoSaver {
    static func save(photo: Data, uti: String, dng: Data?, completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(false)
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let photoOptions = PHAssetResourceCreationOptions()
                photoOptions.uniformTypeIdentifier = uti
                request.addResource(with: .photo, data: photo, options: photoOptions)
                if let dng {
                    let rawOptions = PHAssetResourceCreationOptions()
                    rawOptions.uniformTypeIdentifier = "com.adobe.raw-image"
                    request.addResource(with: .alternatePhoto, data: dng, options: rawOptions)
                }
            }, completionHandler: { ok, _ in
                completion(ok)
            })
        }
    }
}
