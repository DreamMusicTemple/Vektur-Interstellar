import MetalKit
import simd
import UIKit

/// Everything the display reacts to, sampled once per frame.
struct CosmosInputs {
    var density: Float = 0.5, drift: Float = 0.4, evolve: Float = 0.4, bloom: Float = 0.5
    var stretch: Float = 8, body: Float = 0.7, particles: Float = 0.8, resonance: Float = 0.3
    var size: Float = 0.6, decay: Float = 0.6, space: Float = 0.5, shimmer: Float = 0.2, width: Float = 0.8
    var character: Float = 0, revFreeze: Bool = false, freeze: Bool = false
    var intensity: Float = 1, calm = false, highQuality = true
    var snapshot = ISVisualSnapshot()
}

/// Draws the cosmos with five fullscreen passes (see Cosmos.metal). Runs on the main thread via MTKView.
final class CosmosRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let scenePSO, feedbackPSO, brightPSO, blurPSO, compositePSO: MTLRenderPipelineState
    private let sampler: MTLSamplerState

    private var sceneTex: MTLTexture?
    private var feedTex: [MTLTexture] = []
    private var bloomTex: [MTLTexture] = []
    private var feedIndex = 0
    private var texSize = CGSize.zero

    /// Supplies parameters + engine telemetry. Called on the main thread each frame.
    var inputs: () -> CosmosInputs = { CosmosInputs() }

    // animation state
    private var lastTime: CFTimeInterval = 0
    private var time: Float = 0, travel: Float = 0, nebT: Float = 0, hue: Float = 0
    private var planetAngle = [Float](repeating: 0, count: 8)
    private var planetGlow = [Float](repeating: 0, count: 8)
    private var sm: [String: Float] = [:]
    private var uniforms = [SIMD4<Float>](repeating: .zero, count: 99)

    static let hdrFormat: MTLPixelFormat = .rgba16Float

    init?(view: MTKView) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: Bundle(for: CosmosRenderer.self)) else { return nil }
        self.device = device
        self.queue = queue

        func pipeline(_ fragment: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "cosmosVertex")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let s = pipeline("cosmosScene", Self.hdrFormat),
              let f = pipeline("cosmosFeedback", Self.hdrFormat),
              let b = pipeline("cosmosBright", Self.hdrFormat),
              let bl = pipeline("cosmosBlur", Self.hdrFormat),
              let c = pipeline("cosmosComposite", view.colorPixelFormat) else { return nil }
        scenePSO = s; feedbackPSO = f; brightPSO = b; blurPSO = bl; compositePSO = c

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        guard let samp = device.makeSamplerState(descriptor: sd) else { return nil }
        sampler = samp
        super.init()
        for i in 0..<8 { planetAngle[i] = Float(i) * 2.399 }
    }

    // MARK: textures

    private func makeTexture(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.hdrFormat, width: max(1, w), height: max(1, h), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    private func ensureTextures(drawable: CGSize, highQuality: Bool) {
        let scale: CGFloat = highQuality ? 0.85 : 0.5
        let target = CGSize(width: (drawable.width * scale).rounded(), height: (drawable.height * scale).rounded())
        guard target != texSize || sceneTex == nil else { return }
        texSize = target
        let w = Int(target.width), h = Int(target.height)
        sceneTex = makeTexture(w, h)
        feedTex = [makeTexture(w, h), makeTexture(w, h)].compactMap { $0 }
        bloomTex = [makeTexture(w / 2, h / 2), makeTexture(w / 2, h / 2)].compactMap { $0 }
        feedIndex = 0
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { texSize = .zero }

    // MARK: frame

    private func smooth(_ key: String, _ target: Float, _ dt: Float, rate: Float = 4) -> Float {
        let cur = sm[key] ?? target
        let v = cur + (target - cur) * (1 - exp(-dt * rate))
        sm[key] = v
        return v
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(lastTime == 0 ? 1.0 / 60.0 : min(0.1, now - lastTime))
        lastTime = now
        let inp = inputs()
        ensureTextures(drawable: view.drawableSize, highQuality: inp.highQuality)
        guard let sceneTex, feedTex.count == 2, bloomTex.count == 2,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }

        fillUniforms(inp, dt: dt, aspect: Float(view.drawableSize.width / max(1, view.drawableSize.height)))

        let prev = feedTex[feedIndex], cur = feedTex[1 - feedIndex]
        feedIndex = 1 - feedIndex

        run(cmd, sceneTex, scenePSO) { e in e.setFragmentBytes(self.uniforms, length: self.uniforms.count * 16, index: 0) }
        run(cmd, cur, feedbackPSO) { e in
            e.setFragmentTexture(sceneTex, index: 0); e.setFragmentTexture(prev, index: 1)
            e.setFragmentSamplerState(self.sampler, index: 0)
            e.setFragmentBytes(self.uniforms, length: self.uniforms.count * 16, index: 0)
        }
        run(cmd, bloomTex[0], brightPSO) { e in
            e.setFragmentTexture(cur, index: 0); e.setFragmentSamplerState(self.sampler, index: 0)
            e.setFragmentBytes(self.uniforms, length: self.uniforms.count * 16, index: 0)
        }
        for radius: Float in [1.0, 2.2] {
            blur(cmd, from: bloomTex[0], to: bloomTex[1], dir: SIMD4<Float>(1, 0, radius, 0))
            blur(cmd, from: bloomTex[1], to: bloomTex[0], dir: SIMD4<Float>(0, 1, radius, 0))
        }
        pass.colorAttachments[0].loadAction = .dontCare
        if let e = cmd.makeRenderCommandEncoder(descriptor: pass) {
            e.setRenderPipelineState(compositePSO)
            e.setFragmentTexture(cur, index: 0); e.setFragmentTexture(bloomTex[0], index: 1)
            e.setFragmentSamplerState(sampler, index: 0)
            e.setFragmentBytes(uniforms, length: uniforms.count * 16, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
    }

    private func run(_ cmd: MTLCommandBuffer, _ target: MTLTexture, _ pso: MTLRenderPipelineState, _ bind: (MTLRenderCommandEncoder) -> Void) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let e = cmd.makeRenderCommandEncoder(descriptor: rp) else { return }
        e.setRenderPipelineState(pso)
        bind(e)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }

    private func blur(_ cmd: MTLCommandBuffer, from: MTLTexture, to: MTLTexture, dir: SIMD4<Float>) {
        var d = dir
        run(cmd, to, blurPSO) { e in
            e.setFragmentTexture(from, index: 0); e.setFragmentSamplerState(self.sampler, index: 0)
            e.setFragmentBytes(&d, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }
    }

    // MARK: parameter -> visual mapping

    private func fillUniforms(_ i: CosmosInputs, dt: Float, aspect: Float) {
        let snap = i.snapshot
        let calm = i.calm || UIAccessibility.isReduceMotionEnabled
        let out = smooth("out", min(1, snap.outLevel * 3.2), dt, rate: 10)
        let inL = smooth("in", min(1, snap.inLevel * 3.2), dt, rate: 10)

        // "trip": how far into feedback / colour / blur territory we go
        let tail = i.decay * 0.6 + i.space * 0.4
        var trip = sstep(0.45, 1.0, tail) * 0.75 + i.shimmer * 0.2 + (i.revFreeze ? 0.6 : 0) + (i.freeze ? 0.12 : 0) + i.bloom * 0.08
        trip = min(1.25, trip) * i.intensity * (calm ? 0.45 : 1)
        trip = smooth("trip", trip, dt, rate: 2)
        let feedback = min(calm ? 0.78 : 0.9, 0.3 + trip * 0.55)
        let chroma = (trip * (0.35 + i.width * 0.65) + out * 0.25 * i.intensity) * (calm ? 0.3 : 1)
        let dreamy = min(1, trip * 0.75)
        let bloom = min(1, i.bloom * 0.55 + i.shimmer * 0.3 + trip * 0.3 + out * 0.15)
        let zoom = min(1.4, 0.15 + trip * 0.8 + i.drift * 0.3)

        let speed = 0.12 + i.drift * 0.8 + out * 1.4 + trip * 0.9 + (i.freeze ? -0.08 : 0)
        let stretchN = log(max(1, i.stretch)) / log(50)
        time += dt
        travel += dt * smooth("speed", speed * (1.1 - stretchN * 0.5), dt, rate: 3)
        nebT += dt * (0.25 + i.evolve * 1.2 + trip * 0.6)
        hue += dt * (trip * 0.35 + i.evolve * 0.04) * (calm ? 0.15 : 1)
        if hue > .pi * 2 { hue -= .pi * 2 }

        let sunY: Float = 0.06
        uniforms[0] = SIMD4(Float(texSize.width), Float(texSize.height), time, aspect)
        uniforms[1] = SIMD4(i.density, travel, i.evolve, bloom)
        uniforms[2] = SIMD4(trip, chroma, hue, feedback)
        uniforms[3] = SIMD4(out, inL, i.character, nebT)
        uniforms[4] = SIMD4(snap.phase, Float(snap.segIndex), Float(snap.hasKey), sunY)
        uniforms[5] = SIMD4(i.body, i.resonance, i.size, i.shimmer)
        uniforms[6] = SIMD4(i.width, stretchN, i.freeze ? 1 : 0, calm ? 1 : 0)

        // palette: CHARACTER morph, nudged round the colour wheel by the detected key
        var pal = Self.palette(i.character)
        if snap.hasKey != 0 {
            let a = smooth("keyhue", Float(snap.root) / 12 * .pi * 2 * 0.25, dt, rate: 1.5)
            pal = pal.map { Self.hueRotate($0, a) }
        }
        uniforms[96] = SIMD4(pal[0], 1); uniforms[97] = SIMD4(pal[1], 1); uniforms[98] = SIMD4(pal[2], 1)

        // planets: one per segment (max 8), the playing one glows
        let nP = max(1, min(8, Int(snap.segments)))
        struct Planet { var pos: SIMD4<Float>; var col: SIMD4<Float>; var depth: Float }
        var planets: [Planet] = []
        let active = Int(snap.segIndex) % 8
        for k in 0..<nP {
            let orbit = (0.2 + Float(k) * 0.075) * (0.75 + i.size * 0.5)
            planetAngle[k] += dt * (0.05 + 0.1 * i.evolve + 0.04 * i.drift) / (1 + Float(k) * 0.35) * (calm ? 0.5 : 1)
            let a = planetAngle[k] + Float(k) * 2.399
            let depth = sin(a)
            planetGlow[k] += ((k == active ? 1 : 0) - planetGlow[k]) * (1 - exp(-dt * 6))
            let x = cos(a) * orbit * 1.35 * min(1.6, aspect)
            let y = sunY + sin(a) * orbit * 0.32
            let base: Float = 0.022 + 0.01 * Float(k % 3) + i.size * 0.016
            let r = base * (0.8 + 0.3 * (1 - depth) * 0.5)
            let hueK = Float(k) / Float(nP)
            let c = Self.hueRotate(SIMD3<Float>(0.85, 0.55, 0.4), hueK * .pi * 2 + i.character * 2)
            let ring: Float = (i.resonance > 0.25 && (k % 2 == 0 || k == active)) ? min(1, i.resonance * 1.4) : 0
            planets.append(Planet(pos: SIMD4(x, y, r, planetGlow[k] * (0.6 + out)), col: SIMD4(c * 0.9 + 0.1, ring), depth: depth))
        }
        planets.sort { $0.depth > $1.depth }  // positive depth (sin > 0) is behind the sun in screen space (higher y)
        for k in 0..<8 {
            uniforms[8 + k] = k < planets.count ? planets[k].pos : .zero
            uniforms[16 + k] = k < planets.count ? planets[k].col : .zero
        }

        // particles: live grains from the engine
        var s = snap
        let alive = withUnsafeBytes(of: &s.pAlive) { Array($0.bindMemory(to: Int32.self)) }
        let phase = withUnsafeBytes(of: &s.pPhase) { Array($0.bindMemory(to: Float.self)) }
        let gain = withUnsafeBytes(of: &s.pGain) { Array($0.bindMemory(to: Float.self)) }
        let semis = withUnsafeBytes(of: &s.pSemis) { Array($0.bindMemory(to: Float.self)) }
        let pan = withUnsafeBytes(of: &s.pPan) { Array($0.bindMemory(to: Float.self)) }
        let band = withUnsafeBytes(of: &s.pBand) { Array($0.bindMemory(to: Int32.self)) }
        let partLevel = 0.5 + i.particles
        for k in 0..<36 {
            guard k < alive.count, alive[k] != 0 else { uniforms[24 + k] = .zero; uniforms[60 + k] = .zero; continue }
            let ph = phase[k]
            let bandY = (Float(band[k]) - 2.5) / 2.5
            var ang = atan2(bandY * 0.9 + semis[k] * 0.015, pan[k] + 0.0001)
            ang += (Self.hash(Float(k)) - 0.5) * 0.7
            let radius = 0.03 + pow(ph, 1.5) * 0.95
            let x = cos(ang) * radius * aspect * 0.62
            let y = sunY + sin(ang) * radius * 0.62
            let size = sin(.pi * ph) * min(1.5, gain[k] * 1.3 + 0.25) * partLevel
            uniforms[24 + k] = SIMD4(x, y, max(0, size), 0.25 + trip * 0.5 + out * 0.3)
            uniforms[60 + k] = SIMD4(Self.particleColour(semis: semis[k]), 1)
        }
        uniforms[7] = SIMD4(Float(planets.count), 36, dreamy, zoom)
    }

    // MARK: colour helpers

    private func sstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }

    static func hash(_ x: Float) -> Float { let s = sin(x * 127.1 + 311.7) * 43758.5453; return s - floor(s) }

    static func hueRotate(_ c: SIMD3<Float>, _ a: Float) -> SIMD3<Float> {
        let k = SIMD3<Float>(repeating: 0.57735027)
        let ca = cos(a)
        return c * ca + simd_cross(k, c) * sin(a) + k * simd_dot(k, c) * (1 - ca)
    }

    /// Pitched-up grains glow cyan -> violet, pitched-down amber -> red, unpitched warm white.
    static func particleColour(semis: Float) -> SIMD3<Float> {
        if semis > 0.5 {
            return simd_mix(SIMD3<Float>(0.30, 0.90, 1.00), SIMD3<Float>(0.78, 0.45, 1.00), SIMD3<Float>(repeating: min(1, semis / 24)))
        } else if semis < -0.5 {
            return simd_mix(SIMD3<Float>(1.00, 0.70, 0.30), SIMD3<Float>(1.00, 0.28, 0.42), SIMD3<Float>(repeating: min(1, -semis / 24)))
        }
        return SIMD3<Float>(1.0, 0.94, 0.82)
    }

    /// Nebula palettes for Clean, Shimmer, Dark, Choir, Glass (CHARACTER morph).
    static func palette(_ character: Float) -> [SIMD3<Float>] {
        let P: [[SIMD3<Float>]] = [
            [SIMD3(0.05, 0.15, 0.45), SIMD3(0.10, 0.55, 0.75), SIMD3(0.85, 0.90, 1.00)],
            [SIMD3(0.35, 0.10, 0.55), SIMD3(0.15, 0.75, 0.95), SIMD3(1.00, 0.75, 0.95)],
            [SIMD3(0.25, 0.02, 0.08), SIMD3(0.35, 0.05, 0.35), SIMD3(1.00, 0.45, 0.25)],
            [SIMD3(0.45, 0.25, 0.05), SIMD3(0.55, 0.20, 0.55), SIMD3(1.00, 0.90, 0.60)],
            [SIMD3(0.05, 0.30, 0.35), SIMD3(0.60, 0.95, 0.90), SIMD3(0.90, 1.00, 1.00)],
        ]
        let c = min(1, max(0, character)) * 4
        let i = min(3, Int(c)), f = c - Float(i)
        return (0..<3).map { simd_mix(P[i][$0], P[i + 1][$0], SIMD3<Float>(repeating: f)) }
    }
}
