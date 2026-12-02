import SwiftUI
import MetalKit
import CoreImage

/// Disegna il mirino (con il Look già applicato) su una vista Metal.
final class PreviewRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    private lazy var queue: MTLCommandQueue? = device?.makeCommandQueue()
    private lazy var context: CIContext? = {
        guard let device else { return nil }
        return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }()
    private var image: CIImage?
    private let lock = NSLock()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    func update(_ img: CIImage) {
        lock.lock()
        image = img
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let img = image
        lock.unlock()
        guard let img, let context, let queue,
              let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer() else { return }
        let size = view.drawableSize
        guard size.width > 0, size.height > 0, img.extent.width > 0, img.extent.height > 0 else { return }

        // riempie la vista (aspect fill), centrato
        let s = max(size.width / img.extent.width, size.height / img.extent.height)
        var scaled = img
            .transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
        scaled = scaled.transformed(by: CGAffineTransform(
            translationX: (size.width - scaled.extent.width) / 2,
            y: (size.height - scaled.extent.height) / 2))
        let bounds = CGRect(origin: .zero, size: size)
        let final = scaled.composited(over: CIImage(color: .black).cropped(to: bounds))

        context.render(final, to: drawable.texture, commandBuffer: buffer, bounds: bounds, colorSpace: colorSpace)
        buffer.present(drawable)
        buffer.commit()
    }
}

struct MetalPreview: UIViewRepresentable {
    let renderer: PreviewRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.backgroundColor = .black
        view.delegate = renderer
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
