import SwiftUI
import ARKit
import SceneKit
import Vision

struct Root: UIViewControllerRepresentable {
    var game = false
    func makeUIViewController(context: Context) -> VRController {
        let vc = VRController()
        vc.game = game
        return vc
    }
    func updateUIViewController(_ vc: VRController, context: Context) {}
}

final class VRController: UIViewController, ARSessionDelegate {
    var game = false
    private var filters = [[OneEuro]](repeating: [OneEuro](repeating: OneEuro(), count: 21), count: 2)
    private var seenAt: [Double] = [0, 0]
    private var palmAt: [simd_float2?] = [nil, nil]
    private let session = ARSession()
    private var controllers = HandControllers()
    private let scene = SCNScene()
    private let head = SCNNode()
    private var eyes: [SCNView] = []
    private let paint = SCNNode()
    private var joints: [[SCNNode]] = []
    private var depth: [Float] = [0.4, 0.4]
    private var last: [simd_float3?] = [nil, nil]
    private let colors: [UIColor] = [.cyan, .magenta]
    private let queue = DispatchQueue(label: "hands")
    private var busy = false
    private var labels = [UILabel(), UILabel()]
    private let haptics = Haptics()
    private var toys: Toys?
    private var palmSize: [Float] = [0.09, 0.09]      // metros; o LiDAR calibra
    private typealias Held = (p: simd_float3, t: Double)
    private var held = [[Held?]](repeating: [Held?](repeating: nil, count: 21), count: 2)
    private var lastFrame: Double = 0
    private var batteryAt: Double = 0
    private var tracking = ""
    private var frames = 0, detections = 0
    private var since = CACurrentMediaTime()

    override func viewDidLoad() {
        super.viewDidLoad()
        UIApplication.shared.isIdleTimerDisabled = true
        scene.background.contents = UIColor(white: 0.06, alpha: 1)

        // chao em grade para sentir o 6DoF
        for i in -10...10 {
            for alongX in [true, false] {
                let box = SCNBox(width: alongX ? 10 : 0.01, height: 0.005,
                                 length: alongX ? 0.01 : 10, chamferRadius: 0)
                box.firstMaterial = material(.darkGray)
                let n = SCNNode(geometry: box)
                n.position = SCNVector3(alongX ? 0 : Float(i) * 0.5, -1.4, alongX ? Float(i) * 0.5 : 0)
                scene.rootNode.addChildNode(n)
            }
        }
        scene.rootNode.addChildNode(head)
        scene.rootNode.addChildNode(paint)

        for h in 0..<2 {
            joints.append((0..<21).map { _ in
                let s = SCNSphere(radius: 0.007)
                s.firstMaterial = material(colors[h])
                let n = SCNNode(geometry: s)
                n.isHidden = true
                scene.rootNode.addChildNode(n)
                return n
            })
        }

        for offset: Float in game ? [] : [-0.032, 0.032] {
            let cam = SCNNode()
            cam.camera = SCNCamera()
            cam.camera?.fieldOfView = 80
            cam.camera?.zNear = 0.02
            cam.simdPosition = simd_float3(offset, 0, 0)
            head.addChildNode(cam)
            let v = SCNView()
            v.scene = scene
            v.pointOfView = cam
            v.rendersContinuously = true
            v.isPlaying = true
            if UserDefaults.standard.bool(forKey: "lens") {
                v.technique = lensTechnique([
                    "passes": ["lens": ["draw": "DRAW_QUAD",
                        "metalVertexShader": "lensVertex", "metalFragmentShader": "lensFragment",
                        "inputs": ["colorSampler": "COLOR"], "outputs": ["color": "COLOR"]]],
                    "sequence": ["lens"]])
            }
            view.addSubview(v)
            eyes.append(v)
        }

        if game {
            let g = GameView(area: view.bounds)
            g.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(g)
        } else {
            toys = Toys(parent: scene.rootNode)
        }
        // um status por olho, por cima do jogo
        for l in labels {
            l.textColor = .green
            l.textAlignment = .center
            l.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
            l.isHidden = !Cfg.hud
            view.addSubview(l)
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(clear)))
        let twice = UITapGestureRecognizer(target: self, action: #selector(recenter))
        twice.numberOfTapsRequired = 2
        view.addGestureRecognizer(twice)
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(holdMenu)))

        session.delegate = self
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        session.run(config)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width / 2, h = view.bounds.height
        if eyes.count == 2 {
        eyes[0].frame = CGRect(x: 0, y: 0, width: w - 1, height: h)
        eyes[1].frame = CGRect(x: w + 1, y: 0, width: w - 1, height: h)
        }
        for (i, l) in labels.enumerated() {
            l.frame = CGRect(x: CGFloat(i) * w, y: h * 0.82, width: w, height: 16)
        }
    }

    private func material(_ color: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.diffuse.contents = color
        m.lightingModel = .constant
        return m
    }

    @objc private func clear() {
        paint.childNodes.forEach { $0.removeFromParentNode() }
        toys?.reset()
    }

    // toque duplo: a posicao e direcao atuais viram o centro
    @objc private func recenter() {
        guard let cam = session.currentFrame?.camera else { return }
        var t = simd_float4x4(simd_quatf(angle: cam.eulerAngles.y, axis: simd_float3(0, 1, 0)))
        t.columns.3 = cam.transform.columns.3
        session.setWorldOrigin(relativeTransform: t)
        // o mundo mudou: esquece o historico antigo
        filters = [[OneEuro]](repeating: [OneEuro](repeating: OneEuro(), count: 21), count: 2)
        held = held.map { $0.map { _ in nil } }
        last = [nil, nil]
        for h in 0..<2 { controllers.lost(h) }
    }

    // segurar o dedo: botao Menu do controle esquerdo
    @objc private func holdMenu(_ g: UILongPressGestureRecognizer) {
        controllers.menu = g.state == .began || g.state == .changed
        controllers.sendMenu()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        head.simdTransform = frame.camera.transform
        controllers.head(frame.camera.transform)
        frames += 1
        let now = CACurrentMediaTime()
        if game { haptics.poll() }
        toys?.step(controllers, dt: Float(min(max(frame.timestamp - lastFrame, 0), 0.05)))
        lastFrame = frame.timestamp
        if now - since >= 1 {
            switch frame.camera.trackingState {
            case .normal: tracking = ""
            case .limited(.insufficientFeatures): tracking = " | POUCA LUZ/TEXTURA"
            case .limited(.excessiveMotion): tracking = " | DEVAGAR"
            default: tracking = " | SEM 6DoF"
            }
            if ProcessInfo.processInfo.thermalState.rawValue >= 2 { tracking += " | ESQUENTANDO" }
            let e = now - seenAt[0] < 0.3 ? controllers.buttonName(0) : "--"
            let d = now - seenAt[1] < 0.3 ? controllers.buttonName(1) : "--"
            let text = "E \(e) | D \(d) | \(detections) fps\(tracking)"
            labels.forEach { $0.text = text }
            frames = 0; detections = 0; since = now
        }
        if now - batteryAt > 10 {
            batteryAt = now
            let device = UIDevice.current
            if device.batteryLevel >= 0 { kl_ovrp_set_battery_level(Int32(device.batteryLevel * 100)) }
            kl_ovrp_set_battery_charging(device.batteryState == .charging ? 1 : 0)
        }
        if busy { return }
        busy = true
        let image = frame.capturedImage
        let k = frame.camera.intrinsics
        let pose = frame.camera.transform
        let depthMap = frame.sceneDepth?.depthMap
        let captured = frame.timestamp
        queue.async(qos: .userInteractive) { [weak self] in
            let request = VNDetectHumanHandPoseRequest()
            request.maximumHandCount = 2
            try? VNImageRequestHandler(cvPixelBuffer: image, orientation: .up).perform([request])
            let found = request.results ?? []
            let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            DispatchQueue.main.async {
                self?.apply(found, size: size, k: k, pose: pose, depthMap: depthMap, captured: captured)
                self?.busy = false
            }
        }
    }

    private func apply(_ hands: [VNHumanHandPoseObservation], size: CGSize,
                       k: simd_float3x3, pose: simd_float4x4, depthMap: CVPixelBuffer?, captured: Double) {
        detections += 1
        var seen = [false, false]
        let order: [VNHumanHandPoseObservation.JointName] = [
            .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
            .indexMCP, .indexPIP, .indexDIP, .indexTip,
            .middleMCP, .middlePIP, .middleDIP, .middleTip,
            .ringMCP, .ringPIP, .ringDIP, .ringTip,
            .littleMCP, .littlePIP, .littleDIP, .littleTip]

        let now = CACurrentMediaTime()
        for obs in hands {
            var h = obs.chirality == .right ? 1 : 0
            if seen[h] { h = 1 - h }
            guard let pts = try? obs.recognizedPoints(.all) else { continue }
            func px(_ j: VNHumanHandPoseObservation.JointName) -> simd_float2? {
                guard let p = pts[j], p.confidence > 0.3 else { return nil }
                return simd_float2(Float(p.location.x * size.width),
                                   Float((1 - p.location.y) * size.height))
            }
            guard let wrist = px(.wrist), let middle = px(.middleMCP) else { continue }
            let palm = simd_distance(wrist, middle)
            if palm < 5 { continue }
            // o Vision as vezes troca esquerda/direita: confia na posicao anterior
            let other = 1 - h
            if !seen[other], now - seenAt[other] < 0.3, let o = palmAt[other], simd_distance(o, middle) < palm,
               palmAt[h].map({ simd_distance($0, middle) > palm * 2 }) ?? true { h = other }
            seen[h] = true
            palmAt[h] = middle
            let dt = Float(now - seenAt[h])
            seenAt[h] = now

            // profundidade: LiDAR quando tem; senao, o tamanho da mao (calibrado pelo LiDAR)
            let size3 = palmSize[h] * Cfg.handSize
            var d = k[0][0] * size3 / palm
            if let a = px(.indexMCP), let b = px(.littleMCP), simd_distance(a, b) > 5 {
                d = min(d, k[0][0] * size3 * 0.72 / simd_distance(a, b))
            }
            let measured = depthMap.flatMap { lidarDepth($0, (wrist + middle) / 2, size) }
            let target = min(max(measured ?? d, 0.15), 1.0)
            if dt > 0.3 {
                depth[h] = target
            } else {
                // variacao grande = movimento real; pequena = ruido
                let jump = abs(target - depth[h])
                let base: Float = measured == nil ? 0.15 : 0.35
                depth[h] += (target - depth[h]) * min(base + jump * 4, 0.85)
            }
            if let m = measured {
                let real = m * palm / k[0][0]
                if real > 0.06 && real < 0.12 { palmSize[h] += (real - palmSize[h]) * 0.03 }
            }

            func world(_ p: simd_float2) -> simd_float3 {
                let z = depth[h]
                let c = simd_float4((p.x - k[2][0]) * z / k[0][0],
                                    -(p.y - k[2][1]) * z / k[1][1], -z, 1)
                let w = pose * c
                return simd_float3(w.x, w.y, w.z)
            }
            var points = [simd_float3?](repeating: nil, count: 21)
            for (i, name) in order.enumerated() {
                if let p = px(name) {
                    let q = filters[h][i].step(world(p), dt: max(dt, 0.001))
                    points[i] = q
                    held[h][i] = (q, now)
                } else if let old = held[h][i], now - old.t < 0.15 {
                    points[i] = old.p   // dedo escondido por um instante
                }
            }
            // palma virada para o rosto (sinal muda entre as maos)
            var facing = false
            if let a = px(.indexMCP), let b = px(.littleMCP) {
                let u = a - wrist, v = b - wrist
                let cross = (u.x * v.y - u.y * v.x) / (palm * palm)
                facing = h == 0 ? cross > 0.25 : cross < -0.25
            }
            controllers.update(hand: h, joints: points, pose: pose, palmFacing: facing,
                               age: CACurrentMediaTime() - captured)
            for (i, name) in order.enumerated() {
                if let p = points[i] {
                    joints[h][i].simdPosition = p
                    joints[h][i].isHidden = false
                } else {
                    joints[h][i].isHidden = true
                }
            }

            if !controllers.gripping(h), let t = px(.thumbTip), let i = px(.indexTip), simd_distance(t, i) < palm * 0.3 {
                stroke(h, to: world((t + i) / 2))
            } else {
                last[h] = nil
            }
        }
        for h in 0..<2 where !seen[h] && now - seenAt[h] > 0.3 {
            joints[h].forEach { $0.isHidden = true }
            last[h] = nil
            controllers.lost(h)
        }
    }

    private func stroke(_ h: Int, to point: simd_float3) {
        guard let from = last[h] else { last[h] = point; return }
        let length = simd_distance(from, point)
        if length < 0.005 { return }
        if length < 0.2 {
            let tube = SCNCylinder(radius: 0.006, height: CGFloat(length))
            tube.radialSegmentCount = 6
            tube.firstMaterial = material(colors[h])
            let n = SCNNode(geometry: tube)
            n.simdPosition = (from + point) / 2
            n.simdOrientation = simd_quatf(from: simd_float3(0, 1, 0), to: simd_normalize(point - from))
            paint.addChildNode(n)
            if paint.childNodes.count > 1500 { paint.childNodes.first?.removeFromParentNode() }
        }
        last[h] = point
    }
}
