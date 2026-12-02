import Foundation
import AVFoundation
import CoreImage
import UIKit

struct LensOption: Identifiable, Equatable {
    let id: String
    let label: String
    let zoom: Double
    let device: AVCaptureDevice

    static func == (a: LensOption, b: LensOption) -> Bool { a.id == b.id }
}

final class CameraController: NSObject, ObservableObject {

    // MARK: Stato pubblicato (UI)

    @Published var authorized = false
    @Published var authChecked = false
    @Published var lenses: [LensOption] = []
    @Published var currentLensID = ""

    @Published var manualExposure = false { didSet { applyExposure() } }
    @Published var iso: Double = 100 { didSet { if manualExposure { applyExposure() } } }
    @Published var shutterIndex: Double = 0 { didSet { if manualExposure { applyExposure() } } }
    @Published var ev: Double = 0 { didSet { if !manualExposure { applyExposure() } } }

    @Published var manualFocus = false { didSet { applyFocus() } }
    @Published var lensPosition: Double = 0.5 { didSet { if manualFocus { applyFocus() } } }

    @Published var autoWB = true { didSet { applyWB() } }
    @Published var temperature: Double = 5500 { didSet { if !autoWB { applyWB() } } }

    @Published var look: Look = Looks.zero { didSet { pushLive() } }
    @Published var processMode: ProcessMode = .zero { didSet { pushLive() } }
    @Published var aspect: AspectRatio = .r4x3
    @Published var grid: GridMode = .thirds
    @Published var peaking = false { didSet { pushLive() } }
    @Published var activeControl: ActiveControl = .none

    @Published var histogram: [Float] = []
    @Published var readoutISO: Float = 0
    @Published var readoutShutter: Double = 0
    @Published var minISO: Double = 50
    @Published var maxISO: Double = 1600
    @Published var shutterOptions: [Double] = []
    @Published var rawSupported = false

    @Published var lastThumbnail: UIImage?
    @Published var lastCapture: CapturedPhoto?
    @Published var isSaving = false
    @Published var toast: String?
    @Published var focusPoint: CGPoint?

    let renderer = PreviewRenderer()

    // MARK: Sessione

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "argento.session")
    private let videoQueue = DispatchQueue(label: "argento.video", qos: .userInteractive)
    private let processingQueue = DispatchQueue(label: "argento.processing", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rawFormat: OSType?
    private var configured = false
    private var didSeedShutter = false

    // dati dello scatto in corso
    private var pendingDNG: Data?
    private var pendingProcessed: Data?
    private var pendingError: String?
    private var pendingAspect: AspectRatio = .r4x3
    private var pendingLook: Look = Looks.zero
    private var pendingLookOnProcessed = false

    // impostazioni lette dal thread video
    private struct Live {
        var look: Look
        var applyLook: Bool
        var peaking: Bool
    }
    private var live = Live(look: Looks.zero, applyLook: true, peaking: false)
    private let liveLock = NSLock()
    private var frameCount = 0
    private let histContext = CIContext(options: [.cacheIntermediates: false])

    static let shutterStops: [Double] = [
        1.0/8000, 1.0/6400, 1.0/5000, 1.0/4000, 1.0/3200, 1.0/2500, 1.0/2000, 1.0/1600,
        1.0/1250, 1.0/1000, 1.0/800, 1.0/640, 1.0/500, 1.0/400, 1.0/320, 1.0/250,
        1.0/200, 1.0/160, 1.0/125, 1.0/100, 1.0/80, 1.0/60, 1.0/50, 1.0/40,
        1.0/30, 1.0/25, 1.0/20, 1.0/15, 1.0/13, 1.0/10, 1.0/8, 1.0/6,
        1.0/5, 1.0/4, 0.3, 0.4, 0.5, 0.6, 0.8, 1.0
    ]

    var currentShutter: Double {
        guard !shutterOptions.isEmpty else { return 1.0 / 125 }
        let i = min(max(Int(shutterIndex.rounded()), 0), shutterOptions.count - 1)
        return shutterOptions[i]
    }

    static func formatShutter(_ s: Double) -> String {
        guard s > 0 else { return "--" }
        if s >= 0.3 { return String(format: "%.1f\"", s) }
        return "1/\(Int((1 / s).rounded()))"
    }

    // MARK: Avvio

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authorized = true
            authChecked = true
            sessionQueue.async { self.configure() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    self.authorized = ok
                    self.authChecked = true
                    if ok { self.sessionQueue.async { self.configure() } }
                }
            }
        default:
            authorized = false
            authChecked = true
        }
    }

    private func configure() {
        if configured {
            if !session.isRunning { session.startRunning() }
            return
        }
        configured = true

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back)
        let devices = discovery.devices
        guard let wide = devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? devices.first else { return }

        let wideFOV = Double(wide.activeFormat.videoFieldOfView)
        let options = devices.map { d -> LensOption in
            let fov = Double(d.activeFormat.videoFieldOfView)
            let z = tan(wideFOV * .pi / 360) / tan(fov * .pi / 360)
            let label: String
            if z >= 1, abs(z - z.rounded()) < 0.3 {
                label = "\(Int(z.rounded()))×"
            } else {
                label = String(format: "%.1f×", z)
            }
            return LensOption(id: d.uniqueID, label: label, zoom: z, device: d)
        }.sorted { $0.zoom < $1.zoom }

        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        session.commitConfiguration()

        DispatchQueue.main.async { self.lenses = options }
        switchTo(wide)
        session.startRunning()
    }

    /// Da chiamare sulla sessionQueue.
    private func switchTo(_ newDevice: AVCaptureDevice) {
        session.beginConfiguration()
        if let input { session.removeInput(input) }
        if let newInput = try? AVCaptureDeviceInput(device: newDevice), session.canAddInput(newInput) {
            session.addInput(newInput)
            input = newInput
            device = newDevice
        } else if let input, session.canAddInput(input) {
            session.addInput(input)
        }
        photoOutput.maxPhotoQualityPrioritization = .quality
        session.commitConfiguration()

        guard let d = device else { return }
        if let c = videoOutput.connection(with: .video), c.isVideoRotationAngleSupported(90) {
            c.videoRotationAngle = 90
        }
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
        rawFormat = photoOutput.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }

        let f = d.activeFormat
        let minI = Double(f.minISO), maxI = Double(f.maxISO)
        let minS = f.minExposureDuration.seconds, maxS = f.maxExposureDuration.seconds
        let opts = Self.shutterStops.filter { $0 >= minS * 0.999 && $0 <= maxS * 1.001 }
        let raw = rawFormat != nil
        let id = d.uniqueID

        DispatchQueue.main.async {
            self.currentLensID = id
            self.minISO = minI
            self.maxISO = maxI
            self.shutterOptions = opts
            self.rawSupported = raw
            if !self.didSeedShutter, let i = opts.firstIndex(where: { $0 >= 1.0 / 125 }) {
                self.didSeedShutter = true
                self.shutterIndex = Double(i)
            }
            if self.shutterIndex > Double(max(opts.count - 1, 0)) {
                self.shutterIndex = Double(max(opts.count - 1, 0))
            }
            self.iso = min(max(self.iso, minI), maxI)
            self.applyExposure()
            self.applyFocus()
            self.applyWB()
        }
    }

    func selectLens(_ option: LensOption) {
        guard option.id != currentLensID else { return }
        sessionQueue.async { self.switchTo(option.device) }
    }

    // MARK: Controlli manuali

    func applyExposure() {
        let manual = manualExposure
        let isoValue = Float(iso)
        let bias = Float(ev)
        let shutter = currentShutter
        sessionQueue.async { [weak self] in
            guard let d = self?.device else { return }
            do {
                try d.lockForConfiguration()
                if manual, d.isExposureModeSupported(.custom) {
                    let f = d.activeFormat
                    let s = min(max(shutter, f.minExposureDuration.seconds), f.maxExposureDuration.seconds)
                    let i = min(max(isoValue, f.minISO), f.maxISO)
                    d.setExposureModeCustom(duration: CMTime(seconds: s, preferredTimescale: 1_000_000_000),
                                            iso: i, completionHandler: nil)
                } else {
                    if d.isExposureModeSupported(.continuousAutoExposure) {
                        d.exposureMode = .continuousAutoExposure
                    }
                    let b = min(max(bias, d.minExposureTargetBias), d.maxExposureTargetBias)
                    d.setExposureTargetBias(b, completionHandler: nil)
                }
                d.unlockForConfiguration()
            } catch {}
        }
    }

    func applyFocus() {
        let manual = manualFocus
        let position = Float(min(max(lensPosition, 0), 1))
        sessionQueue.async { [weak self] in
            guard let d = self?.device else { return }
            do {
                try d.lockForConfiguration()
                if manual, d.isLockingFocusWithCustomLensPositionSupported {
                    d.setFocusModeLocked(lensPosition: position, completionHandler: nil)
                } else if d.isFocusModeSupported(.continuousAutoFocus) {
                    d.focusMode = .continuousAutoFocus
                }
                d.unlockForConfiguration()
            } catch {}
        }
    }

    func applyWB() {
        let auto = autoWB
        let temp = Float(temperature)
        sessionQueue.async { [weak self] in
            guard let d = self?.device else { return }
            do {
                try d.lockForConfiguration()
                if auto {
                    if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        d.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                } else if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                    var g = d.deviceWhiteBalanceGains(
                        for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: temp, tint: 0))
                    let m = d.maxWhiteBalanceGain
                    g.redGain = min(max(g.redGain, 1), m)
                    g.greenGain = min(max(g.greenGain, 1), m)
                    g.blueGain = min(max(g.blueGain, 1), m)
                    d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
                }
                d.unlockForConfiguration()
            } catch {}
        }
    }

    /// Tocco sul mirino: punto di messa a fuoco ed esposizione (coordinate 0...1 in verticale).
    func focus(at point: CGPoint) {
        if manualFocus { manualFocus = false }
        focusPoint = point
        let devicePoint = CGPoint(x: point.y, y: 1 - point.x)
        let manualExp = manualExposure
        sessionQueue.async { [weak self] in
            guard let d = self?.device else { return }
            do {
                try d.lockForConfiguration()
                if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.autoFocus) {
                    d.focusPointOfInterest = devicePoint
                    d.focusMode = .autoFocus
                }
                if !manualExp, d.isExposurePointOfInterestSupported,
                   d.isExposureModeSupported(.continuousAutoExposure) {
                    d.exposurePointOfInterest = devicePoint
                    d.exposureMode = .continuousAutoExposure
                }
                d.unlockForConfiguration()
            } catch {}
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if self.focusPoint == point { self.focusPoint = nil }
        }
    }

    func refreshReadout() {
        guard let d = device else { return }
        readoutISO = d.iso
        readoutShutter = d.exposureDuration.seconds
    }

    func toggleExposureMode() {
        if manualExposure {
            manualExposure = false
            if activeControl == .iso || activeControl == .shutter { activeControl = .none }
        } else {
            refreshReadout()
            iso = min(max(Double(readoutISO), minISO), maxISO)
            if !shutterOptions.isEmpty, readoutShutter > 0 {
                let target = log(readoutShutter)
                var best = 0
                var bestDist = Double.greatestFiniteMagnitude
                for (i, s) in shutterOptions.enumerated() {
                    let dist = abs(log(s) - target)
                    if dist < bestDist { bestDist = dist; best = i }
                }
                shutterIndex = Double(best)
            }
            manualExposure = true
        }
    }

    func toggleControl(_ c: ActiveControl) {
        if activeControl == c {
            activeControl = .none
            return
        }
        switch c {
        case .iso, .shutter:
            if !manualExposure { toggleExposureMode() }
        case .ev:
            if manualExposure { manualExposure = false }
        case .focus:
            if !manualFocus, let d = device { lensPosition = Double(d.lensPosition) }
        case .wb, .none:
            break
        }
        activeControl = c
    }

    func resetActiveControl() {
        switch activeControl {
        case .iso, .shutter: manualExposure = false; activeControl = .none
        case .ev: ev = 0
        case .focus: manualFocus = false
        case .wb: autoWB = true
        case .none: break
        }
    }

    func showToast(_ text: String, seconds: Double = 1.6) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if self.toast == text { self.toast = nil }
        }
    }

    private func pushLive() {
        liveLock.lock()
        live = Live(look: look, applyLook: processMode == .zero, peaking: peaking)
        liveLock.unlock()
    }

    // MARK: Scatto

    func capture() {
        guard !isSaving, device != nil else { return }
        isSaving = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let mode = processMode
        let aspect = self.aspect
        let look = self.look

        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings: AVCapturePhotoSettings
            var lookOnProcessed = false
            if mode == .zero, let raw = self.rawFormat {
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
            } else {
                if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                settings.photoQualityPrioritization = .quality
                // RAW non disponibile su questa lente: uso il file Apple ma applico comunque il Look
                lookOnProcessed = (mode == .zero)
            }
            if let c = self.photoOutput.connection(with: .video), let rc = self.rotationCoordinator {
                let angle = rc.videoRotationAngleForHorizonLevelCapture
                if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            }
            self.pendingDNG = nil
            self.pendingProcessed = nil
            self.pendingError = nil
            self.pendingAspect = aspect
            self.pendingLook = look
            self.pendingLookOnProcessed = lookOnProcessed
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func finish(_ capture: CapturedPhoto, look: Look, captureError: String?) {
        guard capture.dng != nil || capture.processed != nil else {
            done(error: "scatto fallito: " + (captureError ?? "nessun dato"), thumb: nil, capture: nil)
            return
        }
        let settings = DevelopSettings(look: look, film: look.film, exposure: 0,
                                       applyLook: capture.dng != nil || capture.lookOnProcessed)
        var image = Developer.develop(capture, settings: settings)
        var usable = capture
        // se lo sviluppo del RAW fallisce ma c'è il file Apple, uso quello
        if image == nil, capture.dng != nil, capture.processed != nil {
            usable = CapturedPhoto(dng: nil, processed: capture.processed,
                                   aspect: capture.aspect, lookOnProcessed: true)
            image = Developer.develop(usable, settings: settings)
        }
        guard let img = image else {
            done(error: capture.dng != nil ? "sviluppo del RAW fallito" : "lettura della foto fallita",
                 thumb: nil, capture: nil)
            return
        }
        guard let jpeg = Developer.jpegData(img, metadataFrom: capture.dng ?? capture.processed) else {
            done(error: "creazione del JPG fallita", thumb: nil, capture: nil)
            return
        }
        let thumb = Developer.uiImage(img, maxSide: 300)
        PhotoSaver.save(photo: jpeg, uti: "public.jpeg", dng: capture.dng) { result in
            switch result {
            case .paired, .single:
                self.done(error: nil, thumb: thumb, capture: usable)
            case .separate(let reason):
                self.done(error: nil, thumb: thumb, capture: usable,
                          note: "Salvata (RAW a parte – \(reason))")
            case .failed(let reason):
                self.done(error: reason, thumb: thumb, capture: usable)
            }
        }
    }

    private func done(error: String?, thumb: UIImage?, capture: CapturedPhoto?, note: String? = nil) {
        DispatchQueue.main.async {
            self.isSaving = false
            if let error {
                self.showToast("Errore – \(error)", seconds: 5)
            } else {
                self.lastThumbnail = thumb
                self.lastCapture = capture
                if let note {
                    self.showToast(note, seconds: 6)
                } else {
                    self.showToast("Salvata")
                }
            }
        }
    }

    // MARK: Istogramma

    private func computeHistogram(_ image: CIImage) {
        let bins = 64
        let small = image.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        guard let f = CIFilter(name: "CIAreaHistogram", parameters: [
            kCIInputImageKey: small,
            kCIInputExtentKey: CIVector(cgRect: small.extent),
            "inputCount": bins,
            "inputScale": 1.0
        ]), let out = f.outputImage else { return }
        var buf = [Float](repeating: 0, count: bins * 4)
        histContext.render(out, toBitmap: &buf, rowBytes: bins * 16,
                           bounds: CGRect(x: 0, y: 0, width: bins, height: 1),
                           format: .RGBAf, colorSpace: nil)
        var lum = [Float](repeating: 0, count: bins)
        for i in 0..<bins {
            lum[i] = 0.2126 * buf[i * 4] + 0.7152 * buf[i * 4 + 1] + 0.0722 * buf[i * 4 + 2]
        }
        let m = lum.max() ?? 0
        let norm = m > 0 ? lum.map { $0 / m } : lum
        DispatchQueue.main.async { self.histogram = norm }
    }
}

// MARK: - Frame video (mirino)

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var img = CIImage(cvPixelBuffer: pixelBuffer)
        let longest = max(img.extent.width, img.extent.height)
        if longest > 1440 {
            let s = 1440 / longest
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }

        liveLock.lock()
        let l = live
        liveLock.unlock()

        var out = l.applyLook ? FilmEngine.shared.apply(look: l.look, film: l.look.film, to: img) : img
        if l.peaking { out = Peaking.overlay(source: img, on: out) }
        renderer.update(out)

        frameCount += 1
        if frameCount % 8 == 0 { computeHistogram(out) }
    }
}

// MARK: - Foto scattata

extension CameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            let ns = error as NSError
            pendingError = "\(ns.domain) \(ns.code)"
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            pendingError = "file vuoto"
            return
        }
        if photo.isRawPhoto {
            pendingDNG = data
        } else {
            pendingProcessed = data
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        let capture = CapturedPhoto(dng: pendingDNG, processed: pendingProcessed,
                                    aspect: pendingAspect, lookOnProcessed: pendingLookOnProcessed)
        let look = pendingLook
        var captureError = pendingError
        if captureError == nil, let error {
            let ns = error as NSError
            captureError = "\(ns.domain) \(ns.code)"
        }
        processingQueue.async { self.finish(capture, look: look, captureError: captureError) }
    }
}
