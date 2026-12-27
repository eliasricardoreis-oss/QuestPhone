import simd
import QuartzCore

// Transforma as maos em dois controles de Quest (0 = esquerda, 1 = direita).
//   polegar+indicador = gatilho        punho fechado = grip
//   polegar+medio = X / A              polegar+mindinho = Y / B
//   polegar+anelar e arrastar = analogico
struct HandControllers {
    var menu = false
    private var rot = [simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)]
    private var smooth = [simd_float3(0, 0, 0), simd_float3(0, 0, 0)]
    func sendMenu() {
        kl_ovrp_set_controller_input(0, menu ? 0x100000 : 0, 0, 0, 0, 0, 0)
    }
    private var lastPos: [simd_float3?] = [nil, nil]
    private var lastTime: [Double] = [0, 0]
    private var anchor: [simd_float3?] = [nil, nil]
    private let floorHeight: Float = 1.6   // ARKit comeca na altura dos olhos

    func head(_ pose: simd_float4x4) {
        let q = simd_quatf(pose).vector
        let p = pose.columns.3
        Head.push(simd_quatf(pose))
        kl_ovrp_set_head_pose(p.x, p.y + floorHeight, p.z, q.x, q.y, q.z, q.w)
    }

    // joints: 21 pontos no mundo, na ordem do VRController; nil = nao visto
    mutating func update(hand h: Int, joints j: [simd_float3?], pose: simd_float4x4) {
        guard let wrist = j[0], let palmBase = j[9], let thumb = j[4] else { return lost(h) }
        let palm = max(simd_distance(wrist, palmBase), 0.04)

        func pinch(_ tip: Int) -> Float {
            guard let t = j[tip] else { return 0 }
            let d = simd_distance(thumb, t) / palm
            return simd_clamp((0.7 - d) / 0.45, 0, 1)
        }
        let curled = [12, 16, 20].filter { i in
            j[i].map { simd_distance(wrist, $0) < palm * 1.3 } ?? false
        }.count
        let fist = curled >= 2

        var buttons: UInt32 = 0
        if !fist && pinch(12) > 0.8 { buttons |= h == 0 ? 0x100 : 0x1 }
        if !fist && pinch(20) > 0.8 { buttons |= h == 0 ? 0x200 : 0x2 }

        if menu && h == 0 { buttons |= 0x100000 }

        var stick = simd_float2(0, 0)
        if !fist && pinch(16) > 0.8 {
            let start = anchor[h] ?? palmBase
            anchor[h] = start
            let delta = palmBase - start
            let right = simd_float3(pose.columns.0.x, pose.columns.0.y, pose.columns.0.z)
            let up = simd_float3(0, 1, 0)
            stick = simd_clamp(simd_float2(simd_dot(delta, right), simd_dot(delta, up)) / 0.08,
                               simd_float2(-1, -1), simd_float2(1, 1))
        } else {
            anchor[h] = nil
        }

        let now = CACurrentMediaTime()
        var v = simd_float3(0, 0, 0)
        if let last = lastPos[h], now - lastTime[h] < 0.2, now > lastTime[h] {
            v = (palmBase - last) / Float(now - lastTime[h])
        }
        lastPos[h] = palmBase
        lastTime[h] = now

        // o controle gira junto com a mao
        var target = simd_quatf(pose)
        if let index = j[5], let little = j[17] {
            let z = -simd_normalize(palmBase - wrist)
            var y = index - little
            y = simd_normalize(y - z * simd_dot(y, z))
            let m = simd_float3x3(simd_cross(y, z), y, z)
            if m.determinant.isFinite && abs(m.determinant - 1) < 0.1 { target = simd_quatf(m) }
        }
        rot[h] = simd_slerp(rot[h], target, 0.4)
        smooth[h] += (v - smooth[h]) * 0.5
        v = smooth[h]
        let q = rot[h].vector
        kl_ovrp_set_hand_motion(Int32(h), palmBase.x, palmBase.y + floorHeight, palmBase.z,
                                q.x, q.y, q.z, q.w, v.x, v.y, v.z, 0, 0, 0)
        kl_ovrp_set_controller_input(Int32(h), buttons, buttons,
                                     fist ? 0 : pinch(8), fist ? 1 : 0, stick.x, stick.y)
    }

    mutating func lost(_ h: Int) {
        lastPos[h] = nil
        anchor[h] = nil
        kl_ovrp_set_controller_input(Int32(h), menu && h == 0 ? 0x100000 : 0, 0, 0, 0, 0, 0)
    }
}
