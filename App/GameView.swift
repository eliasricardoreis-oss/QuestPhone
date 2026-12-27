import simd
import MetalKit

// liga o jogo e mostra a imagem de cada olho na metade dele
final class GameView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private let status = UILabel()
    private static var started = false   // o Klepton so liga uma vez por processo
    private var shown = false

    init(area: CGRect) {
        let dev = MTLCreateSystemDefaultDevice()
        super.init(frame: area, device: dev)
        colorPixelFormat = .bgra8Unorm_srgb
        preferredFramesPerSecond = 60
        queue = dev?.makeCommandQueue()
        if let lib = dev.flatMap(makeShaderLibrary) {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "gameVertex")
            d.fragmentFunction = lib.makeFunction(name: "gameFragment")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? dev?.makeRenderPipelineState(descriptor: d)
        }
        status.textColor = .green
        status.numberOfLines = 0
        status.textAlignment = .center
        status.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        status.text = "ligando o jogo..."
        addSubview(status)
        delegate = self
        start()
    }

    required init(coder: NSCoder) { fatalError() }

    private func start() {
        if Self.started { return }
        Self.started = true
        let res = Bundle.main.resourcePath ?? ""
        let docs = NSHomeDirectory() + "/Documents"
        let fm = FileManager.default
        // os dados ficam no app; o Klepton procura em Documents, entao criamos atalhos
        for dir in ["jogo", "android-files"] {
            try? fm.createDirectory(atPath: docs + "/" + dir, withIntermediateDirectories: true)
        }
        for (from, to) in [("jogo.apk", "jogo.apk"), ("jogo-assets", "jogo/assets"), ("obb", "android-files/obb")]
        where fm.fileExists(atPath: res + "/" + from) {
            try? fm.removeItem(atPath: docs + "/" + to)
            try? fm.createSymbolicLink(atPath: docs + "/" + to, withDestinationPath: res + "/" + from)
        }
        setenv("KL_TARGET", "jogo", 1)
        setenv("KL_GLFB", "1", 1)
        // mostra o fim do log enquanto o jogo nao desenha, para ver onde parou
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            if self.shown { return timer.invalidate() }
            guard let log = try? String(contentsOfFile: docs + "/klepton-boot.log", encoding: .isoLatin1)
            else { return }
            let end = log.split(separator: "\n").suffix(18).joined(separator: "\n")
            self.status.text = "estado \(kl_app_guest_state())\n" + end
        }
        let thread = Thread { [weak self] in
            var ok = kl_app_configure(res, docs) == 0
            if ok { ok = kl_app_boot() == 0 }
            if ok {
                EyeTextures.install()
                ok = kl_app_guest_start() == 0
            }
            if !ok { DispatchQueue.main.async { self?.fail() } }
        }
        thread.stackSize = 8 << 20
        thread.start()
    }

    private func fail() {
        let msg = kl_app_status().map { String(cString: $0) } ?? "sem mensagem"
        status.isHidden = false
        status.text = "Falhou: \(msg)\nVeja klepton-boot.log no app Arquivos."
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        status.frame = bounds.insetBy(dx: 30, dy: 30)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let state = kl_app_guest_state()
        if state == 1 { kl_app_guest_publish() }
        guard let pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cmd = queue?.makeCommandBuffer(),
              let enc = { () -> MTLRenderCommandEncoder? in
                  let value = kl_glfb_gpu_fence_value()   // espera a GPU do jogo terminar
                  if value != 0, let ev = EyeTextures.fence { cmd.encodeWaitForEvent(ev, value: value) }
                  return cmd.makeRenderCommandEncoder(descriptor: pass)
              }() else { return }
        enc.setRenderPipelineState(pipeline)
        let stage = kl_ovrp_last_complete_stage()
        let w = Double(drawableSize.width) / 2, h = Double(drawableSize.height)
        let lens = UserDefaults.standard.object(forKey: "lens") as? Bool ?? true
        for eye in 0..<2 where stage >= 0 {
            var slice: Int32 = 0
            guard let raw = kl_glfb_eye_mtl_texture(Int32(eye), stage, &slice),
                  var tex = Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue() as? MTLTexture
            else { continue }
            if tex.textureType == .type2D, let v = tex.makeTextureView(
                pixelFormat: tex.pixelFormat, textureType: .type2DArray,
                levels: 0..<1, slices: 0..<1) {
                tex = v
            }
            if tex.textureType != .type2DArray { continue }
            var p = SIMD4<Float>(Float(slice), Float(kl_glfb_eye_mtl_origin_top_left(Int32(eye), stage)),
                                 lens ? 1 : 0, Float(w / h))
            enc.setViewport(MTLViewport(originX: Double(eye) * w, originY: 0, width: w, height: h,
                                        znear: 0, zfar: 1))
            enc.setFragmentBytes(&p, length: 16, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            var warp = Head.warp(from: app_stage_tag(stage))
            enc.setFragmentBytes(&warp, length: MemoryLayout<simd_float3x3>.size, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            shown = true
        }
        status.isHidden = shown && state >= 0
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
