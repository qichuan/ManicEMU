//
//  MetalFrameTap.swift
//  ManicEmu
//
//  Copies a region of one CAMetalLayer's frames into JPEGs, without any
//  cooperation from the renderer. Works for every core (Citra via MoltenVK,
//  libretro's Metal driver, DeltaCore) because they all obtain their
//  drawables through -[CAMetalLayer nextDrawable], which we swizzle.
//
//  Only the registered target layer is touched; every other layer pays a
//  single pointer comparison.
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//

import Metal
import QuartzCore
import CoreImage
import ImageIO
import ObjectiveC

final class MetalFrameTap
{
    static let shared = MetalFrameTap()

    private let lock = NSLock()

    // Guarded by `lock`.
    private weak var targetLayer: CAMetalLayer?
    private var cropRect: CGRect = .null // In drawable pixels, top-left origin.
    private var frameHandler: ((Data) -> Void)?
    private var isCaptureInFlight = false
    private var lastCaptureTime: CFTimeInterval = 0

    // Only touched on `captureQueue` (or while isCaptureInFlight guarantees exclusivity).
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var ciContext: CIContext?
    private var stagingTexture: MTLTexture?

    private let captureQueue = DispatchQueue(label: "com.aoshuang.ManicEmu.MetalFrameTap", qos: .userInteractive)
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private static let swizzleOnce: Void = {
        let cls: AnyClass = CAMetalLayer.self
        guard
            let original = class_getInstanceMethod(cls, #selector(CAMetalLayer.nextDrawable)),
            let replacement = class_getInstanceMethod(cls, #selector(CAMetalLayer.companionScreen_nextDrawable))
        else { return }

        method_exchangeImplementations(original, replacement)
    }()

    private init() {}

    /// Starts tapping `layer`. `handler` is called on a background queue with each encoded JPEG.
    /// Call on the main thread.
    func start(layer: CAMetalLayer, handler: @escaping (Data) -> Void)
    {
        _ = Self.swizzleOnce

        // Drawables must be readable for the blit. Renderers that recreate their
        // swapchain may flip this back; prepareToVend re-applies it.
        layer.framebufferOnly = false

        self.lock.lock()
        self.targetLayer = layer
        self.frameHandler = handler
        self.isCaptureInFlight = false
        self.lock.unlock()
    }

    /// Whether `layer` is the layer currently being tapped.
    func isTapping(_ layer: CAMetalLayer) -> Bool
    {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.targetLayer === layer
    }
    
    /// The region to capture, in the layer's drawable pixel coordinates (top-left origin).
    func updateCropRect(_ rect: CGRect)
    {
        self.lock.lock()
        self.cropRect = rect
        self.lock.unlock()
    }

    func stop()
    {
        self.lock.lock()
        self.targetLayer = nil
        self.frameHandler = nil
        self.cropRect = .null
        self.lock.unlock()
    }
}

fileprivate extension MetalFrameTap
{
    /// Called on the renderer's thread before every nextDrawable. Returns whether to capture the vended drawable.
    func prepareToVend(from layer: CAMetalLayer) -> Bool
    {
        self.lock.lock()
        defer { self.lock.unlock() }

        guard let targetLayer = self.targetLayer, targetLayer === layer, self.frameHandler != nil, !self.cropRect.isNull else { return false }

        let now = CACurrentMediaTime()

        // Safety valve: if a drawable was never presented, its handler may never fire.
        if self.isCaptureInFlight && now - self.lastCaptureTime > 0.5
        {
            self.isCaptureInFlight = false
        }

        guard !self.isCaptureInFlight, now - self.lastCaptureTime >= 1.0 / CompanionScreen.framesPerSecond else { return false }

        if layer.framebufferOnly
        {
            layer.framebufferOnly = false
        }

        self.isCaptureInFlight = true
        self.lastCaptureTime = now
        return true
    }

    /// Called on the renderer's thread with the drawable just vended.
    func capture(_ drawable: CAMetalDrawable)
    {
        let texture = drawable.texture

        self.lock.lock()
        let cropRect = self.cropRect
        self.lock.unlock()

        let bounds = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        let region = cropRect.intersection(bounds).integral

        guard !texture.isFramebufferOnly, !region.isNull, region.width >= 8, region.height >= 8 else {
            self.finishCapture()
            return
        }

        // Wait until the frame is actually on screen, i.e. fully rendered, then copy it.
        // The drawable's texture isn't reused for at least one more frame, so the blit has time to run.
        drawable.addPresentedHandler { [weak self] _ in
            self?.copy(texture, region: region)
        }
    }

    func copy(_ texture: MTLTexture, region: CGRect)
    {
        let device = texture.device
        if self.device !== device
        {
            self.device = device
            self.commandQueue = device.makeCommandQueue()
            self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: self.colorSpace, .cacheIntermediates: false])
            self.stagingTexture = nil
        }

        let width = Int(region.width)
        let height = Int(region.height)

        if let staging = self.stagingTexture, staging.width == width, staging.height == height, staging.pixelFormat == texture.pixelFormat
        {
            // Reuse.
        }
        else
        {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .private
            self.stagingTexture = device.makeTexture(descriptor: descriptor)
        }

        guard
            let staging = self.stagingTexture,
            let commandBuffer = self.commandQueue?.makeCommandBuffer(),
            let blit = commandBuffer.makeBlitCommandEncoder()
        else {
            self.finishCapture()
            return
        }

        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: Int(region.minX), y: Int(region.minY), z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: staging, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()

        commandBuffer.addCompletedHandler { [weak self] buffer in
            guard let self else { return }

            guard buffer.status == .completed else {
                self.finishCapture()
                return
            }

            self.captureQueue.async {
                self.encode(staging)
            }
        }
        commandBuffer.commit()
    }

    // Runs on captureQueue.
    func encode(_ texture: MTLTexture)
    {
        defer { self.finishCapture() }

        guard let ciContext = self.ciContext, var image = CIImage(mtlTexture: texture, options: [.colorSpace: self.colorSpace]) else { return }

        // Metal textures are top-left origin; Core Image is bottom-left.
        image = image.oriented(.downMirrored)
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))

        if image.extent.width > CompanionScreen.maxFrameWidth
        {
            let scale = CompanionScreen.maxFrameWidth / image.extent.width
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = ciContext.jpegRepresentation(of: image, colorSpace: self.colorSpace, options: [quality: CompanionScreen.jpegQuality]) else { return }

        self.lock.lock()
        let handler = self.frameHandler
        self.lock.unlock()

        handler?(jpeg)
    }

    func finishCapture()
    {
        self.lock.lock()
        self.isCaptureInFlight = false
        self.lock.unlock()
    }
}

extension CAMetalLayer
{
    /// After swizzling, this implementation answers -nextDrawable, and calling
    /// `companionScreen_nextDrawable()` from inside it invokes the original.
    @objc dynamic func companionScreen_nextDrawable() -> CAMetalDrawable?
    {
        let tap = MetalFrameTap.shared
        let shouldCapture = tap.prepareToVend(from: self)

        let drawable = self.companionScreen_nextDrawable()

        if shouldCapture
        {
            if let drawable
            {
                tap.capture(drawable)
            }
            else
            {
                tap.finishCapture()
            }
        }

        return drawable
    }
}
