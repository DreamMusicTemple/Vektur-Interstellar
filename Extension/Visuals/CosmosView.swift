import SwiftUI
import MetalKit

/// SwiftUI wrapper for the Metal cosmos display.
struct CosmosView: UIViewRepresentable {
    let model: PanelModel
    /// Passed as a value (read in the parent's body) so SwiftUI reliably calls updateUIView when it changes.
    var active: Bool

    final class Coordinator { var renderer: CosmosRenderer? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.framebufferOnly = true
        view.isOpaque = true
        view.backgroundColor = .black
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = model.effectiveFPS
        view.isAccessibilityElement = false
        if let renderer = CosmosRenderer(view: view) {
            renderer.inputs = { [weak model] in model?.cosmosInputs() ?? CosmosInputs() }
            view.delegate = renderer
            context.coordinator.renderer = renderer
        }
        view.isPaused = !active || context.coordinator.renderer == nil
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        view.preferredFramesPerSecond = model.effectiveFPS
        view.isPaused = !active || context.coordinator.renderer == nil
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
    }
}

extension PanelModel {
    /// Snapshot of everything the display reacts to.
    func cosmosInputs() -> CosmosInputs {
        var i = CosmosInputs()
        i.density = value(.density); i.drift = value(.drift); i.evolve = value(.evolve); i.bloom = value(.bloom)
        i.stretch = value(.stretch); i.body = value(.body); i.particles = value(.particles); i.resonance = value(.resonance)
        i.size = value(.size); i.decay = value(.decay); i.space = value(.space); i.shimmer = value(.shimmer)
        i.width = value(.width); i.character = value(.character)
        i.revFreeze = value(.revFreeze) >= 0.5; i.freeze = value(.freeze) >= 0.5
        i.intensity = Float(visuals.intensity); i.calm = visuals.calm; i.highQuality = effectiveHighQuality
        i.snapshot = audioUnit.visualSnapshot()
        return i
    }
}
