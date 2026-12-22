import SwiftUI
import RealityKit
import ARKit
import Combine
import AVFoundation
import UIKit.UIGestureRecognizerSubclass

/// A RealityKit view that shows the figures either on the shelf (a 3D turntable)
/// or in the room (AR camera).
struct StageView: UIViewRepresentable {
    enum Mode { case shelf, room }

    let mode: Mode
    let party: Party
    let actionRequest: ActionRequest?
    let keepGoing: Bool
    var onPlacedChange: ((Bool) -> Void)? = nil
    var onCameraOff: (() -> Void)? = nil
    var resetViewID: UUID? = nil
    var onTurned: (() -> Void)? = nil
    var turnRequest: TurnRequest? = nil
    var onTouch: (() -> Void)? = nil
    /// A new id takes a photo of what the view shows (in the room: with the camera picture).
    var photoRequest: UUID? = nil
    var onPhoto: ((UIImage) -> Void)? = nil
    /// A figure was tapped (only when several are out).
    var onChoose: ((UUID) -> Void)? = nil

    func makeCoordinator() -> StageCoordinator {
        StageCoordinator(mode: mode, initialRequestID: actionRequest?.id)
    }

    func makeUIView(context: Context) -> ARView {
        context.coordinator.makeView()
    }

    func updateUIView(_ view: ARView, context: Context) {
        let c = context.coordinator
        c.onPlacedChange = onPlacedChange
        c.onCameraOff = onCameraOff
        c.onTurned = onTurned
        c.onTouch = onTouch
        c.onPhoto = onPhoto
        c.onChoose = onChoose
        c.takePhoto(id: photoRequest)
        c.resetView(id: resetViewID)
        c.turn(turnRequest)
        c.apply(party: party, request: actionRequest, keepGoing: keepGoing)
    }

    static func dismantleUIView(_ view: ARView, coordinator: StageCoordinator) {
        coordinator.tearDown()
    }
}

final class StageCoordinator: NSObject {
    let mode: StageView.Mode
    /// Holds everyone who is out. Each figure has its own rig on its own spot.
    private let stage = Entity()
    private var rigs: [UUID: FigureRig] = [:]
    /// The figure that makes the sounds for everybody: the one chosen when the move started.
    private var leadID: UUID?
    var onPlacedChange: ((Bool) -> Void)?
    var onCameraOff: (() -> Void)?
    var onTurned: (() -> Void)?
    var onTouch: (() -> Void)?
    var onPhoto: ((UIImage) -> Void)?
    var onChoose: ((UUID) -> Void)?
    private var lastPhotoID: UUID?
    private var lastResetID: UUID?
    private var lastTurnID: UUID?
    private static let shelfAngle = simd_quatf(angle: 0.35, axis: [0, 1, 0])

    private var arView: ARView?
    private var updateSubscription: Cancellable?
    private var lastParty: Party?
    private var lastRequestID: UUID?
    private var anchor: AnchorEntity?
    private var placed = false

    init(mode: StageView.Mode, initialRequestID: UUID?) {
        self.mode = mode
        self.lastRequestID = initialRequestID
    }

    func makeView() -> ARView {
        let view: ARView
        switch mode {
        case .shelf:
            view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
            setUpShelf(in: view)
        case .room:
            view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
            setUpRoom(in: view)
        }
        arView = view
        updateSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tick(event.deltaTime)
        }
        return view
    }

    /// Camera button: grabs the rendered picture (figure, shelf or the real room behind it).
    /// Only the 3D picture is taken, never the buttons on top.
    func takePhoto(id: UUID?) {
        guard let id, id != lastPhotoID, let view = arView else { return }
        lastPhotoID = id
        // The mark under the chosen figure stays out of the picture.
        marker.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            view.snapshot(saveToHDR: false) { image in
                DispatchQueue.main.async {
                    self?.updateMarker()
                    if let image { self?.onPhoto?(image) }
                }
            }
        }
    }

    /// Turn buttons in the room: ease the figures round by the requested angle.
    func turn(_ request: TurnRequest?) {
        guard let request else { return }
        guard lastTurnID != nil else { lastTurnID = request.id; return }   // first update: just remember
        guard request.id != lastTurnID else { return }
        lastTurnID = request.id
        guard mode == .room else { return }
        for rig in rigs.values {        // everyone turns on their own spot
            var t = rig.root.transform
            t.rotation = simd_quatf(angle: request.angle, axis: [0, 1, 0]) * t.rotation
            rig.root.move(to: t, relativeTo: rig.root.parent, duration: 0.4, timingFunction: .easeInOut)
        }
    }

    /// Smoothly turns the shelf figure back to its default angle (room view: no change).
    func resetView(id: UUID?) {
        guard let id else { return }
        guard let last = lastResetID else { lastResetID = id; return }   // first update: just remember
        guard id != last else { return }
        lastResetID = id
        guard mode == .shelf else { return }
        resetZoom()
        for rig in rigs.values {
            var t = rig.turntable.transform
            t.rotation = Self.shelfAngle
            rig.turntable.move(to: t, relativeTo: rig.turntable.parent, duration: 0.4, timingFunction: .easeInOut)
        }
    }

    func apply(party: Party, request: ActionRequest?, keepGoing: Bool) {
        if party != lastParty {
            if mode == .shelf, let last = lastParty,
               last.look.animal != party.look.animal && last.chosenID == party.chosenID
                || last.figures.count != party.figures.count { resetZoom() }
            bringOut(party)
        }
        if let request, request.id != lastRequestID {
            lastRequestID = request.id
            // Everyone starts at the same moment; one of them plays the music for all.
            leadID = party.chosenID
            for (id, rig) in rigs {
                rig.makesSound = id == leadID
                rig.play(request.action)
            }
        }
        for rig in rigs.values { rig.keepGoing = keepGoing }
    }

    // MARK: - Several figures

    private struct Spot { var x: Float; var z: Float; var back = false }

    /// Where the figures stand, in steps of `cell` (x) and metres (z). Up to three in a row; the
    /// fourth and fifth stand behind, in the gaps.
    private static let spots: [[Spot]] = [
        [Spot(x: 0, z: 0)],
        [Spot(x: -0.5, z: 0), Spot(x: 0.5, z: 0)],
        [Spot(x: -1, z: 0), Spot(x: 0, z: 0), Spot(x: 1, z: 0)],
        [Spot(x: -0.5, z: 0.03), Spot(x: 0.5, z: 0.03),
         Spot(x: -1, z: -0.19, back: true), Spot(x: 1, z: -0.19, back: true)],
        [Spot(x: -1, z: 0.03), Spot(x: 0, z: 0.03), Spot(x: 1, z: 0.03),
         Spot(x: -0.5, z: -0.19, back: true), Spot(x: 0.5, z: -0.19, back: true)],
    ]
    private static let cell: Float = 0.17
    /// The step the back row stands on (shelf only), so nobody hides behind the front row.
    private static let stepHeight: Float = 0.08
    /// Toy size in the room: about 30 cm tall. Pinch to change.
    private var baseScale: Float { mode == .room ? 1.5 : 1 }

    /// Figures moved or resized by hand in the room keep their place and size.
    private var handMoved: Set<UUID> = []
    private var handSized: Set<UUID> = []
    private var gestures: [UUID: [UIGestureRecognizer]] = [:]
    private var arranged: [Float] = []

    /// A soft round mark under the chosen figure, only when there is more than one.
    private lazy var marker: ModelEntity = {
        var glow = UnlitMaterial(color: UIColor(hex: 0xF4A259))
        glow.blending = .transparent(opacity: .init(floatLiteral: 0.55))
        return ModelEntity(mesh: .generateCylinder(height: 0.001, radius: 0.5), materials: [glow])
    }()

    private func bringOut(_ party: Party) {
        let before = lastParty
        lastParty = party
        let ids = Set(party.figures.map(\.id))

        for (id, rig) in rigs where !ids.contains(id) {
            rigs[id] = nil
            gestures.removeValue(forKey: id)?.forEach { arView?.removeGestureRecognizer($0) }
            handMoved.remove(id)
            handSized.remove(id)
            var t = rig.root.transform
            t.scale = .init(repeating: 0.001)
            rig.root.move(to: t, relativeTo: stage, duration: 0.25, timingFunction: .easeIn)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) { rig.root.removeFromParent() }
        }

        for figure in party.figures {
            if let rig = rigs[figure.id] {
                if before?.figures.first(where: { $0.id == figure.id })?.look != figure.look { rig.setLook(figure.look) }
                continue
            }
            let rig = FigureRig()
            rig.makesSound = false
            rig.setLook(figure.look)
            if mode == .shelf { rig.turntable.orientation = Self.shelfAngle }
            if before != nil { rig.root.scale = .init(repeating: 0.001) }    // grows into its spot
            stage.addChild(rig.root)
            if let other = rigs.values.first(where: \.isMoving) { rig.join(other) }
            rigs[figure.id] = rig
            if mode == .room { installHands(on: rig, id: figure.id) }
            if let index = party.figures.firstIndex(where: { $0.id == figure.id }) {
                rig.root.position = place(index, of: party.figures.count)
            }
        }

        // The one that made the music left: another carries on, or it goes quiet.
        if let lead = leadID, rigs[lead] == nil {
            leadID = party.chosenID
            rigs[party.chosenID]?.makesSound = true
            if rigs[party.chosenID]?.isMoving != true { SoundBoard.shared.play(nil) }
        }
        arrange(animated: before != nil)
        updateMarker()
    }

    private func place(_ index: Int, of count: Int) -> SIMD3<Float> {
        let spot = Self.spots[count - 1][index]
        let y = spot.back && mode == .shelf ? Self.stepHeight : 0
        return [spot.x * Self.cell, y, spot.z] * baseScale
    }

    /// Long figures (dinosaurs) are a little smaller while they share the shelf.
    private func size(of rig: FigureRig, count: Int) -> Float {
        let room: Float = count == 2 ? 0.21 : 0.185
        return baseScale * (count == 1 ? 1 : min(1, room / rig.footprint))
    }

    /// Everyone glides to their spot.
    private func arrange(animated: Bool) {
        guard let party = lastParty else { return }
        let count = party.figures.count
        arranged = footprints(party)
        for (index, figure) in party.figures.enumerated() {
            guard let rig = rigs[figure.id] else { continue }
            rig.inGroup = count > 1
            rig.runRadius = count > 1 ? 0.035 : (mode == .room ? 0.15 : 0.09)
            var t = rig.root.transform
            if !handMoved.contains(figure.id) { t.translation = place(index, of: count) }
            if !handSized.contains(figure.id) { t.scale = .init(repeating: size(of: rig, count: count)) }
            if animated {
                rig.root.move(to: t, relativeTo: stage, duration: 0.5, timingFunction: .easeInOut)
            } else {
                rig.root.stopAllAnimations()
                rig.root.transform = t
            }
        }
        if mode == .shelf { setShelf(for: count, animated: animated) }
    }

    /// Changes when another figure (or its model) needs another size.
    private func footprints(_ party: Party) -> [Float] { party.figures.map { rigs[$0.id]?.footprint ?? 0 } }

    private func updateMarker() {
        guard let party = lastParty, party.figures.count > 1, let rig = rigs[party.chosenID] else {
            marker.removeFromParent()
            return
        }
        let width = max(0.13, min(rig.footprint, 0.3) * 1.15)
        marker.scale = [width, 1, width]
        marker.position = [0, 0.001, 0]
        marker.isEnabled = true
        if marker.parent !== rig.root { rig.root.addChild(marker) }
    }

    /// The figure drawn nearest to a touch, or nil when the touch is not on a figure.
    private func figure(at point: CGPoint) -> UUID? {
        guard let view = arView else { return nil }
        var best: (id: UUID, distance: CGFloat)?
        for (id, rig) in rigs {
            guard let middle = view.project(rig.root.convert(position: [0, 0.1, 0], to: nil)),
                  let top = view.project(rig.root.convert(position: [0, 0.22, 0], to: nil)) else { continue }
            let reach = max(36, hypot(top.x - middle.x, top.y - middle.y))
            let distance = hypot(point.x - middle.x, point.y - middle.y)
            if distance < reach, distance < best?.distance ?? .infinity { best = (id, distance) }
        }
        return best?.id
    }

    private func choose(at point: CGPoint) {
        guard rigs.count > 1, let id = figure(at: point) else { return }
        let callback = onChoose
        DispatchQueue.main.async { callback?(id) }
    }

    /// Room: drag and pinch each figure by itself.
    private func installHands(on rig: FigureRig, id: UUID) {
        guard let view = arView else { return }
        let installed = view.installGestures([.scale, .translation], for: rig.root)
        for g in installed {
            g.delegate = self
            g.addTarget(self, action: #selector(handleHand(_:)))
        }
        gestures[id] = installed.compactMap { $0 as? UIGestureRecognizer }
    }

    @objc private func handleHand(_ gesture: UIGestureRecognizer) {
        guard gesture.state == .changed,
              let id = gestures.first(where: { $0.value.contains(gesture) })?.key else { return }
        if gesture is EntityScaleGestureRecognizer { handSized.insert(id) } else { handMoved.insert(id) }
    }

    func tearDown() {
        updateSubscription?.cancel()
        updateSubscription = nil
        // A dance tune keeps looping by itself, so end it with the view it belongs to.
        if rigs.values.contains(where: \.isMoving) { SoundBoard.shared.play(nil) }
        if mode == .room {
            arView?.session.pause()
        }
    }

    // Shelf camera: the view can be wide (menu shown) or tall (menu hidden, full screen).
    // The field of view is vertical, so a tall view would cut off long figures at the sides:
    // move the camera back until about half a metre (the shelf and a dinosaur) fits across.
    private static let shelfTarget: SIMD3<Float> = [0, 0.1, -0.04]
    private static let shelfEye: SIMD3<Float> = [0, 0.23, 0.66]
    private var shelfCamera: PerspectiveCamera?
    private var cameraBack: Float = 1
    /// Several figures: the camera steps back and looks a little higher (the back row).
    private var groupBack: Float = 1
    private var groupLift: Float = 0
    private var lift: Float = 0

    /// How far back a group needs the camera. A wide, tall view (iPad) has space at the sides.
    private func groupDistance(in size: CGSize) -> Float {
        size.width > size.height * 1.6 && size.height > 300 ? 1 + (groupBack - 1) * 0.4 : groupBack
    }

    private func frameShelf(_ dt: Double) {
        guard let camera = shelfCamera, let view = arView, view.bounds.height > 1 else { return }
        let aspect = Float(view.bounds.width / view.bounds.height)
        let want = max(1, 0.72 * 1.45 / max(aspect, 0.2)) * userZoom * groupDistance(in: view.bounds.size)
        // On a small phone the round buttons take the top of the view: keep the back row below them.
        let wantLift = groupLift > 0 && view.bounds.height < 240 ? groupLift + 0.05 : groupLift
        let ease = Float(min(1, dt * 10))
        guard abs(want - cameraBack) > 0.0005 || simd_length(slideTarget - slideOffset) > 0.0002
                || abs(wantLift - lift) > 0.0002 else { return }
        cameraBack += (want - cameraBack) * ease
        slideOffset += (slideTarget - slideOffset) * ease
        lift += (wantLift - lift) * ease
        let back = Self.shelfEye - Self.shelfTarget
        let right = simd_normalize(simd_cross([0, 1, 0], back))
        let up = simd_normalize(simd_cross(back, right))
        let target = Self.shelfTarget + [0, lift, 0] + right * slideOffset.x + up * slideOffset.y
        camera.look(at: target, from: target + back * cameraBack, relativeTo: nil)
    }

    private func tick(_ dt: Double) {
        if mode == .shelf { frameShelf(dt) }
        for rig in rigs.values { rig.update(deltaTime: dt) }
        if let party = lastParty, footprints(party) != arranged {
            arrange(animated: true)
            updateMarker()
        }

        if mode == .room, let anchor {
            let nowPlaced = anchor.isAnchored
            if nowPlaced != placed {
                placed = nowPlaced
                if nowPlaced { faceCamera() }
                let callback = onPlacedChange
                DispatchQueue.main.async { callback?(nowPlaced) }
            }
        }
    }

    // MARK: - Shelf (3D turntable)

    private func setUpShelf(in view: ARView) {
        view.environment.background = .color(UIColor(hex: 0xF3EEE6))

        let world = AnchorEntity(world: .zero)

        let shelf = ModelEntity(
            mesh: .generateCylinder(height: 0.02, radius: 0.2),
            materials: [SimpleMaterial(color: UIColor(hex: 0xD9B98F), roughness: .float(0.85), isMetallic: false)]
        )
        shelf.position = [0, -0.01, -0.07]
        world.addChild(shelf)
        shelfBoard = shelf

        let step = ModelEntity(
            mesh: .generateBox(size: [0.52, Self.stepHeight, 0.17], cornerRadius: 0.012),
            materials: [SimpleMaterial(color: UIColor(hex: 0xE3C9A3), roughness: .float(0.85), isMetallic: false)]
        )
        step.position = Self.stepDown
        step.isEnabled = false
        world.addChild(step)
        shelfStep = step

        world.addChild(stage)

        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 38
        camera.look(at: Self.shelfTarget, from: Self.shelfEye, relativeTo: nil)
        world.addChild(camera)
        shelfCamera = camera

        let sun = DirectionalLight()
        sun.light.intensity = 2800
        sun.shadow = DirectionalLightComponent.Shadow(maximumDistance: 2, depthBias: 2)
        sun.look(at: [0, 0, 0], from: [0.4, 1.0, 0.7], relativeTo: nil)
        world.addChild(sun)

        view.scene.addAnchor(world)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSpin(_:)))
        pan.maximumNumberOfTouches = 1          // two fingers are for zooming
        view.addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleZoom(_:)))
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
        let twice = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        twice.numberOfTapsRequired = 2
        view.addGestureRecognizer(twice)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleShelfTap(_:))))
    }

    @objc private func handleShelfTap(_ gesture: UITapGestureRecognizer) {
        choose(at: gesture.location(in: arView))
    }

    private var shelfBoard: ModelEntity?
    private var shelfStep: ModelEntity?
    private static let stepUp: SIMD3<Float> = [0, stepHeight / 2, -0.2]
    private static let stepDown: SIMD3<Float> = [0, -stepHeight / 2 - 0.03, -0.2]

    /// The round shelf grows for more figures, and a step comes up for the back row.
    private func setShelf(for count: Int, animated: Bool) {
        groupBack = [1, 1.05, 1.25, 1.35, 1.35][count - 1]
        groupLift = count > 3 ? 0.03 : 0
        let time: Double = animated ? 0.5 : 0
        if let board = shelfBoard {
            var t = board.transform
            t.scale = count == 1 ? [1, 1, 1] : (count < 4 ? [count == 2 ? 1.15 : 1.5, 1, 1.05] : [1.7, 1, 1.35])
            board.move(to: t, relativeTo: board.parent, duration: time, timingFunction: .easeInOut)
        }
        if let step = shelfStep {
            let up = count > 3
            if up { step.isEnabled = true }
            var t = step.transform
            t.translation = up ? Self.stepUp : Self.stepDown
            step.move(to: t, relativeTo: step.parent, duration: time, timingFunction: .easeInOut)
            if !up {
                DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self, weak step] in
                    if (self?.lastParty?.figures.count ?? 1) < 4 { step?.isEnabled = false }
                }
            }
        }
    }

    // Pinch on the shelf moves the camera closer (up to 2.5x) or a little further (dolly, the
    // figure keeps its size), toward the spot between the fingers. Double-tap, Reset
    // or picking another figure eases it back.
    private var userZoom: Float = 1            // camera distance factor: 0.4 = 2.5x closer
    private var zoomAtStart: Float = 1
    private var slideOffset = SIMD2<Float>(0, 0)   // metres, right/up in the camera's view
    private var slideTarget = SIMD2<Float>(0, 0)

    private var lastPinchPoint: CGPoint = .zero

    /// Pinch zooms toward the point between the fingers; moving both fingers slides the view.
    @objc private func handleZoom(_ gesture: UIPinchGestureRecognizer) {
        guard let view = arView else { return }
        let p = gesture.location(in: view)
        switch gesture.state {
        case .began:
            zoomAtStart = userZoom
            lastPinchPoint = p
        case .changed:
            let h = Float(max(view.bounds.height, 1))
            let metresPerPoint = sceneViewHeight(at: userZoom) / h
            // slide with the fingers
            let d = CGPoint(x: p.x - lastPinchPoint.x, y: p.y - lastPinchPoint.y)
            lastPinchPoint = p
            var target = slideTarget
            target.x -= Float(d.x) * metresPerPoint
            target.y += Float(d.y) * metresPerPoint
            // zoom, keeping the spot under the fingers where it is
            let old = userZoom
            let new = min(1.25, max(0.4, zoomAtStart / Float(max(gesture.scale, 0.05))))
            if gesture.numberOfTouches >= 2 {
                let fx = (Float(p.x) - Float(view.bounds.midX)) * metresPerPoint
                let fy = (Float(view.bounds.midY) - Float(p.y)) * metresPerPoint
                target.x += fx * (1 - new / old)
                target.y += fy * (1 - new / old)
            }
            userZoom = new
            let limit: Float = 0.2 * (1.2 - min(1, userZoom))       // no sliding at full view
            target.x = min(limit, max(-limit, target.x))
            target.y = min(limit, max(-limit, target.y))
            slideTarget = target
            let callback = onTurned
            DispatchQueue.main.async { callback?() }      // Reset lights up, like after turning
        default: break
        }
    }

    /// Height of the scene the camera sees at the figure's distance, for a zoom factor.
    private func sceneViewHeight(at zoom: Float) -> Float {
        guard let view = arView, view.bounds.height > 1 else { return 0.3 }
        let aspect = Float(view.bounds.width / view.bounds.height)
        let back = max(1, 0.72 * 1.45 / max(aspect, 0.2)) * zoom * groupDistance(in: view.bounds.size)
        return 2 * tan(19 * Float.pi / 180) * simd_length(Self.shelfEye - Self.shelfTarget) * back
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) { resetZoom() }

    private func resetZoom() {
        userZoom = 1
        slideTarget = .zero
    }

    @objc private func handleSpin(_ gesture: UIPanGestureRecognizer) {
        guard let view = arView else { return }
        let dx = Float(gesture.translation(in: view).x)
        gesture.setTranslation(.zero, in: view)
        let turn = simd_quatf(angle: dx * 0.012, axis: [0, 1, 0])
        for rig in rigs.values {
            rig.turntable.stopAllAnimations()
            rig.turntable.orientation = turn * rig.turntable.orientation
        }
        if abs(dx) > 0.5 {
            let callback = onTurned
            DispatchQueue.main.async { callback?() }
        }
    }

    // MARK: - Room (AR)

    private func setUpRoom(in view: ARView) {
        // Always draw the camera picture behind the figure.
        view.environment.background = .cameraFeed()
        view.session.delegate = self
        startRoomSession(in: view)

        // Show Apple's gentle "move your phone" guide until the floor is found.
        let coaching = ARCoachingOverlayView()
        coaching.session = view.session
        coaching.goal = .horizontalPlane
        coaching.activatesAutomatically = true
        coaching.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(coaching)

        let floor = AnchorEntity(plane: .horizontal, classification: .any, minimumBounds: [0.2, 0.2])
        floor.addChild(stage)
        view.scene.addAnchor(floor)
        anchor = floor

        // Pinch (RealityKit, see installHands) and our own two-finger twist work at the same time;
        // the twist only turns the figures about their upright axis.
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(handleTwist(_:)))
        twist.delegate = self
        view.addGestureRecognizer(twist)
        let watcher = TouchWatcher { [weak self] in self?.onTouch?() }
        watcher.delegate = self
        view.addGestureRecognizer(watcher)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        view.addGestureRecognizer(tap)
    }

    /// Starts the camera once access is known. With the camera off the view says so
    /// calmly (no popup); iOS asks for access the first time only.
    private func startRoomSession(in view: ARView, fresh: Bool = true) {
        let run = { [weak view] in
            guard let view else { return }
            let config = ARWorldTrackingConfiguration()
            config.planeDetection = [.horizontal]
            config.environmentTexturing = .automatic
            view.session.run(config, options: fresh ? [.resetTracking, .removeExistingAnchors] : [])
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async(execute: run)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { run() } else { self?.reportCameraOff() }
                }
            }
        default:
            reportCameraOff()
        }
    }

    private func reportCameraOff() {
        let callback = onCameraOff
        DispatchQueue.main.async { callback?() }
    }

    @objc private func handleTwist(_ g: UIRotationGestureRecognizer) {
        guard g.state == .changed || g.state == .ended else { return }
        let turn = simd_quatf(angle: -Float(g.rotation), axis: [0, 1, 0])
        for rig in rigs.values {
            rig.root.stopAllAnimations()
            rig.root.orientation = turn * rig.root.orientation
        }
        g.rotation = 0
    }

    /// Tap the floor to move the figures there; tap a figure to choose it.
    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let view = arView else { return }
        let point = gesture.location(in: view)
        if view.entity(at: point) != nil { choose(at: point); return } // tapped a figure itself
        guard let hit = view.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first else {
            return
        }
        let spot = AnchorEntity(world: hit.worldTransform)
        view.scene.addAnchor(spot)
        stage.removeFromParent()
        stage.position = .zero
        spot.addChild(stage)
        handMoved = []
        arrange(animated: false)
        if let old = anchor { view.scene.removeAnchor(old) }
        anchor = spot
        faceCamera()
    }

    private func faceCamera() {
        guard let view = arView else { return }
        let cam = view.cameraTransform.translation
        let here = stage.position(relativeTo: nil)
        let dir = cam - here
        let yaw = atan2(dir.x, dir.z)
        stage.setOrientation(simd_quatf(angle: yaw, axis: [0, 1, 0]), relativeTo: nil)
        for rig in rigs.values { rig.root.orientation = simd_quatf(angle: 0, axis: [0, 1, 0]) }
    }
}

extension StageCoordinator: ARSessionDelegate {
    func session(_ session: ARSession, didFailWithError error: Error) {
        if let arError = error as? ARError, arError.code == .cameraUnauthorized {
            reportCameraOff()
        } else {
            print("Figure Shelf: AR session failed: \(error)")
        }
    }

    /// Back from the background (or an interruption): start the camera again.
    func sessionInterruptionEnded(_ session: ARSession) {
        guard let view = arView else { return }
        startRoomSession(in: view, fresh: false)
    }
}

extension StageCoordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Notices every touch on the room view (to keep the menu awake) without taking any.
final class TouchWatcher: UIGestureRecognizer {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) {
        self.action = action
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        action()
        state = .failed
    }
}
