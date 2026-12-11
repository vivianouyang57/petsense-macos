import AppKit
import Combine
import SceneKit

struct PetMesh: Decodable {
    let vertices: [Float]
    let indices: [UInt16]
}

struct PetPart: Decodable {
    let position: [Float]
    let size: [Float]
    let tint: UInt32
    let turn: [Float]
    let mesh: String
}

struct PetGeometry: Decodable {
    let normal: [PetPart]
    let crouch: [PetPart]
}

struct PetShapes: Decodable {
    let figures: [String: PetGeometry]
    let ear: PetMesh
    static func load() throws -> Self {
        guard let url = Bundle.main.url(forResource: "pets", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Keep the pet's desktop position unchanged as its controls appear or disappear.
struct PetCallLayout {
    static let petSize = NSSize(width: 234, height: 162)
    static let barHeight: CGFloat = 156
    static let compactHeight: CGFloat = 50

    let window: NSRect
    let pet: NSRect
    let bar: NSRect

    init(petOrigin: NSPoint, screen: NSRect?, active: Bool, expanded: Bool = true) {
        let height = active ? (expanded ? Self.barHeight : Self.compactHeight) : 0
        let above = screen.map { petOrigin.y + Self.petSize.height + height <= $0.maxY } ?? true
        let offset: CGFloat = above ? 0 : height
        window = NSRect(x: petOrigin.x, y: petOrigin.y - offset,
                        width: Self.petSize.width, height: Self.petSize.height + height)
        pet = NSRect(origin: NSPoint(x: 0, y: offset), size: Self.petSize)
        bar = NSRect(x: 0, y: above ? Self.petSize.height : 0, width: Self.petSize.width, height: height)
    }
}

@MainActor
final class FloatingFigure: SCNView {
    var openChat: (() -> Void)?
    var makeActionsMenu: (() -> NSMenu)?
    private let modelRoot = SCNNode()
    private let shapes: PetShapes?
    private var earGeometry: SCNGeometry?
    private var shape: PetGeometry?
    private var siamese: SiameseRig?
    var hasSiameseRig: Bool { siamese?.isCollection == false }
    var hasCollectionRig: Bool { siamese?.isCollection == true }
    private var nodes = [SCNNode]()
    private var downAt: NSPoint?
    private var originalOrigin: NSPoint?
    private var dragging = false
    private var turning = false
    private var initialYaw: CGFloat = 0
    private var travelTimer: Timer?
    private var subscriptions = Set<AnyCancellable>()

    init(state: PetState) {
        shapes = try? PetShapes.load()
        super.init(frame: .zero, options: nil)
        autoresizingMask = [.width, .height]
        backgroundColor = .clear
        isPlaying = true
        rendersContinuously = false
        antialiasingMode = .multisampling4X
        layer?.backgroundColor = NSColor.clear.cgColor
        let stage = SCNScene()
        stage.background.contents = NSColor.clear
        stage.rootNode.addChildNode(modelRoot)
        modelRoot.eulerAngles = SCNVector3(0.04, -0.25, 0)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.19
        camera.position = SCNVector3(0, 0, 5)
        stage.rootNode.addChildNode(camera)
        addLight(to: stage, ambient: true, intensity: 500, location: .init())
        addLight(to: stage, ambient: false, intensity: 930, location: .init(-2, 3, 4))
        scene = stage
        pointOfView = camera
        if let ear = shapes?.ear { earGeometry = Self.geometry(for: ear) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        state.$breed.sink { [weak self, weak state] breed in
            self?.select(breed, pose: state?.pose ?? .ready)
            self?.updateAccessibility(breed: breed, language: state?.language ?? .zh)
        }.store(in: &subscriptions)
        state.$language.sink { [weak self, weak state] language in
            if let breed = state?.breed { self?.updateAccessibility(breed: breed, language: language) }
        }.store(in: &subscriptions)
        state.$pose.sink { [weak self] pose in
            self?.setPose(pose, animate: true)
        }.store(in: &subscriptions)
        state.$speaking.removeDuplicates().sink { [weak self] speaking in
            self?.setSpeaking(speaking)
        }.store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { openChat?(); return true }

    private func updateAccessibility(breed: Breed, language: AppLanguage) {
        let details = hasCollectionRig ? language.text(" · Vinish 3D 模型", " · Vinish 3D model") : ""
        setAccessibilityLabel(breed.name(in: language) + language.text(" · PetSense 桌宠", " · PetSense desktop pet") + details)
        setAccessibilityHelp(language.text("点击聊天。拖动来移动，按住 Option 拖动来旋转。右键选择动作和品种。",
                                           "Click to chat. Drag to move, Option-drag to rotate, or right-click for actions and breeds."))
    }

    private static func geometry(for mesh: PetMesh) -> SCNGeometry {
        let vertices = stride(from: 0, to: mesh.vertices.count, by: 6).map {
            SCNVector3(mesh.vertices[$0], mesh.vertices[$0 + 1], mesh.vertices[$0 + 2])
        }
        let normals = stride(from: 0, to: mesh.vertices.count, by: 6).map {
            SCNVector3(mesh.vertices[$0 + 3], mesh.vertices[$0 + 4], mesh.vertices[$0 + 5])
        }
        let bytes = mesh.indices.withUnsafeBytes { Data($0) }
        let faces = SCNGeometryElement(data: bytes, primitiveType: .triangles,
                                       primitiveCount: mesh.indices.count / 3, bytesPerIndex: 2)
        return SCNGeometry(sources: [.init(vertices: vertices), .init(normals: normals)], elements: [faces])
    }

    private func addLight(to stage: SCNScene, ambient: Bool, intensity: CGFloat, location: SCNVector3) {
        let node = SCNNode()
        node.light = SCNLight()
        node.light?.type = ambient ? .ambient : .omni
        node.light?.intensity = intensity
        node.position = location
        stage.rootNode.addChildNode(node)
    }

    private func select(_ breed: Breed, pose: Pose) {
        stopTravel()
        siamese?.stop()
        siamese?.figure.removeFromParentNode()
        siamese = nil
        shape = nil
        for node in nodes { node.removeFromParentNode() }
        nodes = []
        if let model = breed.collectionModel,
           let url = Bundle.main.url(forResource: model, withExtension: "glb", subdirectory: breed.modelFolder),
           let cat = try? SiameseRig(url: url, collection: true) {
            siamese = cat
            modelRoot.addChildNode(cat.figure)
            cat.play(pose == .crouch ? "Sit" : "Idle", loop: true)
            return
        }
        if breed.id == "siamese",
           let file = Bundle.main.url(forResource: "Siamese", withExtension: "glb"),
           let rig = try? SiameseRig(url: file) {
            siamese = rig
            modelRoot.addChildNode(rig.figure)
            rig.seek(pose == .lie ? SiameseRig.lie : pose == .crouch ? SiameseRig.sit : 0)
            return
        }
        guard let next = shapes?.figures[breed.id] ?? shapes?.figures["british"] else { return }
        shape = next
        nodes = next.normal.map { part in
            let geometry: SCNGeometry
            if part.mesh == "ear", let shaped = earGeometry?.copy() as? SCNGeometry {
                geometry = shaped
            } else {
                let sphere = SCNSphere(radius: 1)
                sphere.segmentCount = 18
                geometry = sphere
            }
            let material = SCNMaterial()
            material.lightingModel = .lambert
            material.isDoubleSided = true
            material.diffuse.contents = NSColor(
                srgbRed: CGFloat((part.tint >> 16) & 255) / 255,
                green: CGFloat((part.tint >> 8) & 255) / 255,
                blue: CGFloat(part.tint & 255) / 255, alpha: 1
            )
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.eulerAngles = .init(part.turn[0], part.turn[1], part.turn[2])
            modelRoot.addChildNode(node)
            return node
        }
        setPose(pose, animate: false)
    }

    private func setPose(_ pose: Pose, animate: Bool) {
        if let siamese {
            if siamese.isCollection {
                siamese.play(pose == .crouch ? "Sit" : "Idle", loop: true)
                return
            }
            siamese.move(to: pose == .lie ? SiameseRig.lie : pose == .crouch ? SiameseRig.sit : SiameseRig.standAfterRise,
                         animated: animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            return
        }
        guard let shape else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.24 : 0
        for (node, part) in zip(nodes, pose != .ready ? shape.crouch : shape.normal) {
            node.position = .init(part.position[0], part.position[1], part.position[2])
            node.scale = .init(part.size[0], part.size[1], part.size[2])
        }
        SCNTransaction.commit()
    }

    func lieDown() {
        siamese?.move(to: SiameseRig.lie, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func playSequence() {
        guard let siamese else { return }
        siamese.move(to: siamese.duration, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                     fullSequence: true)
    }

    func playCollectionMotion(_ clip: String, returnTo pose: Pose) {
        guard let cat = siamese, cat.isCollection else { return }
        stopTravel()
        let initialAngle = modelRoot.eulerAngles.y
        cat.play(clip, loop: false) { [weak self, weak cat] in
            guard self?.siamese === cat else { return }
            self?.stopTravel()
            self?.updateYaw(initialAngle)
            cat?.play(pose == .crouch ? "Sit" : "Idle", loop: true)
        }
        let distances: [String: CGFloat] = ["Walk": 62, "Trot": 92, "Run": 120]
        guard let distance = distances[clip], let window, let screen = window.screen ?? NSScreen.main else { return }
        let origin = window.frame.origin, visible = screen.visibleFrame
        let left = visible.minX + 6, right = max(left, visible.maxX - window.frame.width - 6)
        let shift = right - origin.x >= distance ? distance : -distance
        let target = min(right, max(left, origin.x + shift))
        guard abs(target - origin.x) >= 2 else { return }
        updateYaw(target > origin.x ? 1.24 : -1.24)
        // Move the desktop window, not just the feet, while the selected clip plays.
        let began = ProcessInfo.processInfo.systemUptime, length = max(0.2, Double(cat.duration))
        let ticker = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak window] tick in
            MainActor.assumeIsolated {
                guard let self, let window else { tick.invalidate(); return }
                let progress = min(1, (ProcessInfo.processInfo.systemUptime - began) / length)
                window.setFrameOrigin(.init(x: origin.x + (target - origin.x) * progress, y: origin.y))
                if progress >= 1 { self.stopTravel() }
            }
        }
        travelTimer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    private func stopTravel() {
        travelTimer?.invalidate()
        travelTimer = nil
    }

    private func updateYaw(_ angle: CGFloat) {
        modelRoot.eulerAngles.y = angle.remainder(dividingBy: 2 * .pi)
        needsDisplay = true
    }

    func turn(by amount: CGFloat) {
        stopTravel()
        updateYaw(modelRoot.eulerAngles.y + amount)
    }

    func faceFront() {
        stopTravel()
        updateYaw(0)
    }

    private func setSpeaking(_ talking: Bool) {
        modelRoot.removeAction(forKey: "talk")
        if talking && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let rise = SCNAction.moveBy(x: 0, y: 0.032, z: 0, duration: 0.16)
            modelRoot.runAction(.repeatForever(.sequence([rise, rise.reversed()])), forKey: "talk")
        } else {
            modelRoot.position = .init()
        }
    }

    override func mouseDown(with event: NSEvent) {
        stopTravel()
        downAt = NSEvent.mouseLocation
        originalOrigin = window?.frame.origin
        turning = event.modifierFlags.contains(.option)
        initialYaw = modelRoot.eulerAngles.y
        dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let window, let downAt, let originalOrigin else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - downAt.x, dy = now.y - downAt.y
        if !dragging && hypot(dx, dy) < 4 { return }
        dragging = true
        if turning {
            updateYaw(initialYaw + dx * 0.018)
        } else {
            window.setFrameOrigin(.init(x: originalOrigin.x + dx, y: originalOrigin.y + dy))
        }
    }
    override func mouseUp(with event: NSEvent) {
        let click = downAt != nil && !dragging
        downAt = nil
        originalOrigin = nil
        dragging = false
        if click { openChat?() }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = makeActionsMenu?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
