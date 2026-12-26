import AppKit
import Combine
import Metal
import OSLog
import QuartzCore
import SwiftUI

private let meterLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Cadence", category: "Waveform")

/// A drawable and an empty bitmap, prepared together on a serial worker.
/// Ownership moves once, to the main actor. Only the view paints the bitmap,
/// and the command buffer retains its storage until the GPU has read it.
private final class HUDWaveformFrame: @unchecked Sendable {
    let context: CGContext
    let commands: MTLCommandBuffer
    let drawable: CAMetalDrawable
    private let storage: MTLBuffer

    init?(layer: CAMetalLayer, queue: MTLCommandQueue, size: CGSize, scale: CGFloat) {
        let width = Int(size.width)
        let height = Int(size.height)
        let stride = (width * 4 + 255) & ~255
        guard let drawable = layer.nextDrawable(),
              drawable.texture.width == width, drawable.texture.height == height,
              let storage = queue.device.makeBuffer(length: stride * height, options: .storageModeShared),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: storage.contents(), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: stride, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                          CGImageAlphaInfo.premultipliedFirst.rawValue),
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { return nil }
        context.scaleBy(x: scale, y: scale)
        encoder.copy(from: storage, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * height,
                     sourceSize: MTLSize(width: width, height: height, depth: 1), to: drawable.texture,
                     destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        encoder.endEncoding()
        self.context = context
        self.commands = commands
        self.storage = storage
        self.drawable = drawable
    }
}

/// The recording bar keeps AppKit's normal drawing path while it opens.
/// On fast displays the settled meter can miss a whole refresh just waiting
/// for a window transaction, even if its pixels were drawn immediately.
@MainActor
private final class HUDWaveformPresenter {
    private static let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
    private static let worker = DispatchQueue(label: "Cadence.waveform", qos: .userInteractive)
    private let target = CAMetalLayer()
    private let queue: MTLCommandQueue
    private weak var owner: HUDWaveformSurface?
    private var ready: HUDWaveformFrame?
    private var waiting: DispatchWorkItem?
    private(set) var hasSubmitted = false

    init?(view: HUDWaveformSurface, host: CALayer, scale: CGFloat) {
        guard let queue = Self.queue, !view.bounds.isEmpty, scale > 0 else { return nil }
        self.queue = queue
        owner = view
        target.device = queue.device
        target.framebufferOnly = false
        target.isOpaque = false
        target.presentsWithTransaction = false
        target.displaySyncEnabled = false
        target.pixelFormat = .bgra8Unorm
        target.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        target.frame = view.bounds
        target.contentsScale = scale
        target.drawableSize = CGSize(width: ceil(view.bounds.width * scale), height: ceil(view.bounds.height * scale))
        host.addSublayer(target)
        prepare()
    }

    func matches(_ host: CALayer, bounds: CGRect, scale: CGFloat) -> Bool {
        target.superlayer === host && target.frame == bounds && target.contentsScale == scale
    }

    func detach() {
        owner = nil
        waiting?.cancel()
        waiting = nil
        ready = nil
        target.removeFromSuperlayer()
    }

    private func prepare() {
        let size = target.drawableSize
        let scale = target.contentsScale
        // Layer configuration and hierarchy stay on main. Only the potentially
        // blocking nextDrawable() call crosses queues. Resize replaces the layer.
        nonisolated(unsafe) let source = target
        Self.worker.async { [weak self, queue] in
            autoreleasepool {
                let frame = HUDWaveformFrame(layer: source, queue: queue, size: size, scale: scale)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let owner = self.owner else { return }
                    guard let frame else { owner.presentationFailed(); return }
                    self.ready = frame
                    if !self.hasSubmitted || self.waiting != nil {
                        self.waiting?.cancel()
                        self.waiting = nil
                        owner.refresh()
                    }
                }
            }
        }
    }

    /// Queue one request for the latest bars, never a backlog of captured
    /// levels. Keep AppKit in charge until the first buffer is submitted.
    func present(_ paint: (CGContext) -> Void) -> Bool {
        guard let frame = ready else {
            // The first allocation can take longer on a cold device. AppKit
            // can still paint that whole time, so only time out a busy layer.
            guard hasSubmitted else { return false }
            if waiting == nil {
                let timeout = DispatchWorkItem { [weak self] in self?.owner?.presentationFailed() }
                waiting = timeout
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(32), execute: timeout)
            }
            return true
        }
        ready = nil
        paint(frame.context)
        frame.commands.addCompletedHandler { [weak self] result in
            guard result.status == .error else { return }
            DispatchQueue.main.async { [weak self] in self?.owner?.presentationFailed() }
        }
        frame.commands.present(frame.drawable)
        frame.commands.commit()
        if !hasSubmitted {
            hasSubmitted = true
            // Clear the last AppKit sweep. Otherwise its bars remain visible
            // through the transparent regions of every later Metal frame.
            owner?.needsDisplay = true
        }
        // No presentation fence. A newer live sample may overtake this one.
        prepare()
        return true
    }
}

/// SwiftUI owns the pill and its accessibility. Only this small view receives
/// meter frames. Offscreen snapshots always use the same Core Graphics path.
final class HUDWaveformSurface: NSView {
    private weak var model: HUDViewModel?
    private var observation: AnyCancellable?
    private var revealed = false
    private var silent = true
    private var strokeColor: CGColor?
    private var presenter: HUDWaveformPresenter?
    private var presentationUnavailable = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func bind(_ model: HUDViewModel, revealed: Bool) {
        guard self.model !== model || self.revealed != revealed else { return }
        resetPresentation()
        self.revealed = revealed
        if self.model !== model {
            self.model = model
            observation = model.waveformFrames.sink { [weak self] in self?.refresh() }
        }
        needsDisplay = true
    }

    func unbind() {
        resetPresentation()
        observation = nil
        model = nil
        silent = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resetPresentation()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resetPresentation()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        strokeColor = nil
        resetPresentation()
    }

    override func layout() {
        super.layout()
        // With Reduce Motion the entrance has no display ticks to prepare
        // the meter. Arm it once the recording view has its final bounds.
        if let model { _ = activePresenter(for: model) }
    }

    private func resetPresentation() {
        presenter?.detach()
        presenter = nil
        presentationUnavailable = false
        needsDisplay = true
    }

    fileprivate func presentationFailed() {
        resetPresentation()
        // A stalled drawable or unavailable device must never block the
        // meter. Avoid retrying with every sample of this recording.
        presentationUnavailable = true
        meterLogger.debug("Drawing the recording meter with AppKit")
    }

    private func activePresenter(for model: HUDViewModel) -> HUDWaveformPresenter? {
        guard !presentationUnavailable, revealed, model.previousPresentation == nil,
              !model.captureEnded, model.state.isVisible, model.state.visualState.representsCapture,
              let window, let rate = window.screen?.maximumFramesPerSecond, rate > 60,
              window.isVisible, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty, !bounds.isEmpty, let layer else {
            if presenter != nil { resetPresentation() }
            return nil
        }
        let scale = window.backingScaleFactor
        if let presenter, !presenter.matches(layer, bounds: bounds, scale: scale) { resetPresentation() }
        if presenter == nil {
            presenter = HUDWaveformPresenter(view: self, host: layer, scale: scale)
            presentationUnavailable = presenter == nil
        }
        return presenter
    }

    fileprivate func refresh() {
        guard let model else { return }
        if let presenter = activePresenter(for: model) {
            let handled = presenter.present { context in
                context.clear(bounds)
                effectiveAppearance.performAsCurrentDrawingAppearance { paint(model, context) }
            }
            if handled { return }
        }
        guard revealed, silent, model.displayBars.contains(where: { $0 > 0 }),
              window?.isVisible == true, !visibleRect.isEmpty, let layer else {
            needsDisplay = true
            return
        }
        // Submit the first attack as one transaction on the small layer.
        // Avoid walking the hosting view or flushing unrelated window changes.
        // Sustained voice and decay use AppKit's ordinary coalesced redraw.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setNeedsDisplay()
        layer.displayIfNeeded()
        CATransaction.commit()
        // A layer being reattached may not have had a drawable backing yet.
        if silent { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model, !bounds.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        if presenter?.hasSubmitted == true, NSGraphicsContext.current?.isDrawingToScreen == true { return }
        paint(model, context)
    }

    private func paint(_ model: HUDViewModel, _ context: CGContext) {
        let levels = model.displayBars
        let barWidth = HUDMetrics.waveformBarWidth
        let barGap = HUDMetrics.waveformBarGap
        let maxHeight = max(22, bounds.height - 2)
        let minHeight: CGFloat = 6
        let totalWidth = CGFloat(levels.count) * (barWidth + barGap) - barGap
        let startX = max(0, (bounds.width - totalWidth) / 2)
        // AppKit clears a transparent view's backing store. A snapshot may
        // share the pill's graphics context, so never erase the background.
        let color = strokeColor ?? NSColor(FlowTheme.accent).withAlphaComponent(0.96).cgColor
        strokeColor = color
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color)
        context.setLineCap(.round)
        context.setLineWidth(barWidth)
        // One path, with caps included in each bar's measured height.
        context.beginPath()
        for (index, level) in levels.enumerated() {
            let boosted = pow(max(0, min(1, level)), 0.72)
            let height = minHeight + CGFloat(boosted) * (maxHeight - minHeight)
            let x = startX + CGFloat(index) * (barWidth + barGap) + barWidth / 2
            let extent = (height - barWidth) / 2
            context.move(to: CGPoint(x: x, y: bounds.midY - extent))
            context.addLine(to: CGPoint(x: x, y: bounds.midY + extent))
        }
        context.strokePath()
        silent = !levels.contains(where: { $0 > 0 })
        if revealed, !silent { model.liveWaveformDrawing?.record() }
    }
}
