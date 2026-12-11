import AppKit
import SceneKit
import simd

// The bundled cats use embedded GLB 2.0 buffers, one mesh and one skin.
// Deliberately refuse external URIs and formats outside this asset's subset.
private enum GLBError: Error { case badAsset }
private struct CatGLB {
    struct Document: Decodable {
        struct Accessor: Decodable {
            let bufferView: Int, count: Int, componentType: Int, type: String
            let byteOffset: Int?, normalized: Bool?, max: [Float]?
            let sparse: Int?
        }
        struct View: Decodable { let buffer: Int, byteLength: Int; let byteOffset: Int?, byteStride: Int? }
        struct Node: Decodable {
            let name: String?, children: [Int]?, mesh: Int?, skin: Int?
            let translation: [Float]?, rotation: [Float]?, scale: [Float]?
        }
        struct Primitive: Decodable {
            let attributes: [String: Int], indices: Int, material: Int
            let mode: Int?
        }
        struct Mesh: Decodable { let primitives: [Primitive] }
        struct Skin: Decodable { let inverseBindMatrices: Int, joints: [Int] }
        struct Image: Decodable { let bufferView: Int? }
        struct Texture: Decodable { let source: Int }
        struct TextureRef: Decodable { let index: Int }
        struct Material: Decodable {
            struct PBR: Decodable { let baseColorTexture: TextureRef?, baseColorFactor: [CGFloat]? }
            let pbrMetallicRoughness: PBR?, normalTexture: TextureRef?
        }
        struct Animation: Decodable {
            struct Sampler: Decodable { let input: Int, output: Int, interpolation: String? }
            struct Channel: Decodable {
                struct Target: Decodable { let node: Int, path: String }
                let sampler: Int, target: Target
            }
            let name: String, samplers: [Sampler], channels: [Channel]
        }
        struct Scene: Decodable { let nodes: [Int] }
        let accessors: [Accessor], bufferViews: [View], nodes: [Node], meshes: [Mesh], skins: [Skin]
        let images: [Image], textures: [Texture], materials: [Material], animations: [Animation]
        let scenes: [Scene], scene: Int?
    }
    let doc: Document
    private let bin: Data

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        func word(_ i: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
        }
        guard data.count >= 28, word(0) == 0x46546c67, word(4) == 2,
              word(8) == data.count, word(16) == 0x4e4f534a else { throw GLBError.badAsset }
        let jsonEnd = 20 + word(12)
        guard jsonEnd + 8 <= data.count, word(jsonEnd + 4) == 0x004e4942,
              jsonEnd + 8 + word(jsonEnd) == data.count else { throw GLBError.badAsset }
        doc = try JSONDecoder().decode(Document.self, from: data.subdata(in: 20..<jsonEnd))
        bin = data.subdata(in: (jsonEnd + 8)..<data.count)
    }

    func view(_ index: Int) throws -> Data {
        guard doc.bufferViews.indices.contains(index) else { throw GLBError.badAsset }
        let item = doc.bufferViews[index], offset = item.byteOffset ?? 0
        guard item.buffer == 0, offset >= 0, offset <= bin.count,
              item.byteLength >= 0, item.byteLength <= bin.count - offset else { throw GLBError.badAsset }
        return bin.subdata(in: offset..<(offset + item.byteLength))
    }

    func accessor(_ index: Int, _ type: String, _ kind: Int) throws -> (Data, Int, Int, Int) {
        guard doc.accessors.indices.contains(index) else { throw GLBError.badAsset }
        let a = doc.accessors[index], bytes = kind == 5121 ? 1 : kind == 5123 ? 2 : 4
        let components = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16][type] ?? 0
        guard a.componentType == kind, a.type == type, a.sparse == nil, components > 0,
              doc.bufferViews.indices.contains(a.bufferView) else { throw GLBError.badAsset }
        let data = try view(a.bufferView), offset = a.byteOffset ?? 0, stride = bytes * components
        let inputStride = doc.bufferViews[a.bufferView].byteStride ?? stride
        guard inputStride >= stride, offset >= 0, offset <= data.count, a.count > 0,
              stride <= data.count - offset,
              a.count - 1 <= (data.count - offset - stride) / inputStride else { throw GLBError.badAsset }
        if inputStride == stride {
            return (data.subdata(in: offset..<(offset + stride * a.count)), a.count, components, bytes)
        }
        var packed = Data(count: stride * a.count)
        packed.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                guard let to = destination.baseAddress, let from = source.baseAddress else { return }
                for i in 0..<a.count {
                    to.advanced(by: i * stride).copyMemory(from: from.advanced(by: offset + i * inputStride),
                                                           byteCount: stride)
                }
            }
        }
        return (packed, a.count, components, bytes)
    }

    func floats(_ index: Int, _ type: String) throws -> [Float] {
        let (data, _, _, _) = try accessor(index, type, 5126)
        return data.withUnsafeBytes { bytes in
            stride(from: 0, to: data.count, by: 4).map {
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
            }
        }
    }
}

@MainActor
final class SiameseRig {
    static let clip = "Stand_Sit_Lie_Rise"
    static let sit: Float = 1.5667
    static let lie: Float = 3.9333
    static let standAfterRise: Float = 7.4
    let figure = SCNNode()
    var duration: Float { animationTracks[selectedClip]?.compactMap { $0.keyframes.last }.max() ?? 0 }
    let isCollection: Bool
    private let poseNodes: [SCNNode]
    private let animationTracks: [String: [Track]]
    private var selectedClip: String
    private var timer: Timer?
    private var time: Float = 0

    private struct Track {
        let node: Int, path: String, keyframes: [Float], values: [Float], step: Bool
        func apply(at time: Float, to node: SCNNode) {
            var lo = 0, hi = keyframes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if keyframes[mid] <= time { lo = mid + 1 } else { hi = mid }
            }
            let a = max(0, lo - 1), b = min(a + 1, keyframes.count - 1)
            let fraction = a == b || step ? 0 : min(1, max(0, (time - keyframes[a]) / (keyframes[b] - keyframes[a])))
            if path == "rotation" {
                func quaternion(_ i: Int) -> simd_quatf {
                    let offset = i * 4
                    return simd_normalize(simd_quatf(ix: values[offset], iy: values[offset + 1],
                                                     iz: values[offset + 2], r: values[offset + 3]))
                }
                node.simdOrientation = simd_slerp(quaternion(a), quaternion(b), fraction)
            } else {
                func vector(_ i: Int) -> SIMD3<Float> {
                    SIMD3(values[i * 3], values[i * 3 + 1], values[i * 3 + 2])
                }
                let result = vector(a) + (vector(b) - vector(a)) * fraction
                if path == "scale" { node.simdScale = result } else { node.simdPosition = result }
            }
        }
    }

    init(url: URL, collection: Bool = false) throws {
        let glb = try CatGLB(url), doc = glb.doc
        let scene = doc.scene ?? 0
        let initialClip = collection ? "Idle" : Self.clip
        guard doc.meshes.count == 1, !doc.meshes[0].primitives.isEmpty, doc.skins.count == 1,
              let meshIndex = doc.nodes.firstIndex(where: { $0.mesh == 0 && $0.skin == 0 }),
              doc.animations.contains(where: { $0.name == initialClip }),
              doc.scenes.indices.contains(scene) else { throw GLBError.badAsset }
        isCollection = collection
        selectedClip = initialClip
        let skin = doc.skins[0]
        let nodes = try doc.nodes.map { spec -> SCNNode in
            let node = SCNNode()
            let t = spec.translation ?? [0, 0, 0], s = spec.scale ?? [1, 1, 1], r = spec.rotation ?? [0, 0, 0, 1]
            guard t.count == 3, s.count == 3, r.count == 4 else { throw GLBError.badAsset }
            node.name = spec.name
            node.simdPosition = .init(t[0], t[1], t[2])
            node.simdScale = .init(s[0], s[1], s[2])
            node.simdOrientation = simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3])
            return node
        }
        poseNodes = nodes
        for (index, spec) in doc.nodes.enumerated() {
            for child in spec.children ?? [] {
                guard nodes.indices.contains(child), child != index,
                      nodes[child].parent == nil else { throw GLBError.badAsset }
                nodes[index].addChildNode(nodes[child])
            }
        }

        let matrices = try glb.floats(skin.inverseBindMatrices, "MAT4")
        guard matrices.count == skin.joints.count * 16,
              skin.joints.allSatisfy(nodes.indices.contains) else { throw GLBError.badAsset }
        let transforms: [NSValue] = skin.joints.indices.map { index in
            func column(_ i: Int) -> SIMD4<Float> {
                let p = index * 16 + i * 4
                return .init(matrices[p], matrices[p + 1], matrices[p + 2], matrices[p + 3])
            }
            return NSValue(scnMatrix4: SCNMatrix4(simd_float4x4(column(0), column(1), column(2), column(3))))
        }
        for primitive in doc.meshes[0].primitives {
        guard primitive.mode == nil || primitive.mode == 4 else { throw GLBError.badAsset }
        func source(_ name: String, semantic: SCNGeometrySource.Semantic, type: String, kind: Int)
            throws -> SCNGeometrySource {
            guard let index = primitive.attributes[name], doc.accessors.indices.contains(index) else { throw GLBError.badAsset }
            let accessorKind = doc.accessors[index].componentType
            if kind == 5126, accessorKind == 5123, doc.accessors[index].normalized == true {
                let (packed, count, components, _) = try glb.accessor(index, type, accessorKind)
                let values: [Float] = packed.withUnsafeBytes { buffer in
                    stride(from: 0, to: packed.count, by: 2).map {
                        Float(UInt16(littleEndian: buffer.loadUnaligned(fromByteOffset: $0, as: UInt16.self))) / 65535
                    }
                }
                return SCNGeometrySource(data: values.withUnsafeBytes { Data($0) }, semantic: semantic, vectorCount: count,
                                         usesFloatComponents: true, componentsPerVector: components,
                                         bytesPerComponent: 4, dataOffset: 0, dataStride: 4 * components)
            }
            let (packed, count, components, bytes) = try glb.accessor(index, type, kind)
            return SCNGeometrySource(data: packed, semantic: semantic, vectorCount: count,
                                     usesFloatComponents: kind == 5126, componentsPerVector: components,
                                     bytesPerComponent: bytes, dataOffset: 0, dataStride: bytes * components)
        }
        let position = try source("POSITION", semantic: .vertex, type: "VEC3", kind: 5126)
        let normal = try source("NORMAL", semantic: .normal, type: "VEC3", kind: 5126)
        var sources = [position, normal]
        if primitive.attributes["TEXCOORD_0"] != nil {
            sources.append(try source("TEXCOORD_0", semantic: .texcoord, type: "VEC2", kind: 5126))
        }
        if primitive.attributes["COLOR_0"] != nil {
            sources.append(try source("COLOR_0", semantic: .color, type: "VEC4", kind: 5126))
        }
        let joints = try source("JOINTS_0", semantic: .boneIndices, type: "VEC4", kind: 5121)
        let weights = try source("WEIGHTS_0", semantic: .boneWeights, type: "VEC4", kind: 5126)
        guard doc.accessors.indices.contains(primitive.indices),
              [5123, 5125].contains(doc.accessors[primitive.indices].componentType) else { throw GLBError.badAsset }
        let (indexData, indexCount, _, indexBytes) = try glb.accessor(primitive.indices, "SCALAR",
                                                                     doc.accessors[primitive.indices].componentType)
        guard indexCount % 3 == 0, doc.materials.indices.contains(primitive.material) else { throw GLBError.badAsset }
        let element = SCNGeometryElement(data: indexData, primitiveType: .triangles,
                                         primitiveCount: indexCount / 3, bytesPerIndex: indexBytes)
        let geometry = SCNGeometry(sources: sources, elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.isDoubleSided = true
        func texture(_ ref: CatGLB.Document.TextureRef) throws -> NSImage {
            guard doc.textures.indices.contains(ref.index),
                  doc.images.indices.contains(doc.textures[ref.index].source),
                  let view = doc.images[doc.textures[ref.index].source].bufferView,
                  let image = NSImage(data: try glb.view(view)) else { throw GLBError.badAsset }
            return image
        }
        let spec = doc.materials[primitive.material]
        if let base = spec.pbrMetallicRoughness?.baseColorTexture {
            material.diffuse.contents = try texture(base)
            if collection, let factor = spec.pbrMetallicRoughness?.baseColorFactor, factor.count == 4 {
                material.multiply.contents = NSColor(srgbRed: factor[0], green: factor[1], blue: factor[2], alpha: factor[3])
            }
        } else if let factor = spec.pbrMetallicRoughness?.baseColorFactor, factor.count == 4 {
            material.diffuse.contents = NSColor(srgbRed: factor[0], green: factor[1], blue: factor[2], alpha: factor[3])
        }
        if let ref = spec.normalTexture {
            material.normal.contents = try texture(ref)
            material.normal.intensity = 0.55
        }
        geometry.materials = [material]
        let skinner = SCNSkinner(baseGeometry: geometry, bones: skin.joints.map { nodes[$0] },
                                 boneInverseBindTransforms: transforms, boneWeights: weights, boneIndices: joints)
        let mesh = SCNNode()
        mesh.geometry = geometry
        mesh.skinner = skinner
        nodes[meshIndex].addChildNode(mesh)
        }
        for root in doc.scenes[scene].nodes {
            guard nodes.indices.contains(root), nodes[root].parent == nil else { throw GLBError.badAsset }
            figure.addChildNode(nodes[root])
        }
        animationTracks = try doc.animations.reduce(into: [:]) { output, animation in
        output[animation.name] = try animation.channels.map { channel in
            let target = channel.target
            guard nodes.indices.contains(target.node), animation.samplers.indices.contains(channel.sampler),
                  ["scale", "translation", "rotation"].contains(target.path) else { throw GLBError.badAsset }
            let sampler = animation.samplers[channel.sampler], rotations = target.path == "rotation"
            let keyframes = try glb.floats(sampler.input, "SCALAR")
            let values = try glb.floats(sampler.output, rotations ? "VEC4" : "VEC3")
            guard values.count == keyframes.count * (rotations ? 4 : 3),
                  sampler.interpolation == nil || ["STEP", "LINEAR"].contains(sampler.interpolation ?? ""),
                  zip(keyframes, keyframes.dropFirst()).allSatisfy({ $0 < $1 }) else { throw GLBError.badAsset }
            return Track(node: target.node, path: target.path, keyframes: keyframes,
                         values: values, step: sampler.interpolation == "STEP")
        }
        }
        figure.eulerAngles.y = collection ? 0.04 : -.pi * 0.30
        let positionIndex = doc.meshes[0].primitives[0].attributes["POSITION"]
        let height = positionIndex.flatMap { doc.accessors[$0].max }.flatMap { $0.count >= 2 ? $0[1] : nil } ?? 0.34
        let scale: Float = collection ? min(5.6, 1.72 / max(0.22, height)) : 2.63
        figure.scale = .init(scale, scale, scale)
        figure.position = .init(0, -0.94, 0)
        seek(0)
    }

    func seek(_ value: Float) {
        time = max(0, min(value, duration))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        for track in animationTracks[selectedClip] ?? [] { track.apply(at: time, to: poseNodes[track.node]) }
        SCNTransaction.commit()
    }
    func stop() { timer?.invalidate(); timer = nil }

    func play(_ clip: String, loop: Bool, then: (() -> Void)? = nil) {
        guard animationTracks[clip] != nil else { return }
        stop()
        selectedClip = clip
        seek(0)
        let length = Double(duration)
        guard length > 0, !loop || !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let began = ProcessInfo.processInfo.systemUptime
        let ticker = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] tick in
            MainActor.assumeIsolated {
                guard let self else { tick.invalidate(); return }
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                self.seek(Float(loop ? elapsed.truncatingRemainder(dividingBy: length) : min(elapsed, length)))
                if !loop && elapsed >= length { self.stop(); then?() }
            }
        }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    func move(to requested: Float, animated: Bool, fullSequence: Bool = false) {
        stop()
        let target = min(duration, max(0, requested))
        if !animated { seek(target); return }
        if fullSequence { seek(0) }
        let start = time
        let span = abs(target - start)
        guard span > 0.001 else { return }
        let length = fullSequence ? Double(span) : min(1.3, max(0.28, Double(span) * 0.5))
        let began = ProcessInfo.processInfo.systemUptime
        let ticker = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] tick in
            MainActor.assumeIsolated {
                guard let self else { tick.invalidate(); return }
                let progress = min(1, Float((ProcessInfo.processInfo.systemUptime - began) / length))
                self.seek(start + (target - start) * progress)
                if progress >= 1 { self.stop() }
            }
        }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }
}
