//
// Drawing robot: draw a shape (or pick one), press Start, and the robot traces it on the floor with a pen.
// ARKit tracks where the robot really is, so wheel slip is corrected while it drives.
//

import Foundation
import UIKit
import SceneKit
import ARKit
import CoreBluetooth
import simd

class DrawingRobotFragment: UIViewController, ARSCNViewDelegate {
    private var sceneView: ARSCNView!
    private let bluetooth = bluetoothDataController.shared

    private let canvas = DrawingCanvasView()
    private let shapePicker = UISegmentedControl()
    private let sizeLabel = UILabel(), sizeSlider = UISlider()
    private let penLabel = UILabel(), penSlider = UISlider()
    private let powerLabel = UILabel(), powerSlider = UISlider()
    private let panel = UIView()
    private let panelStack = UIStackView()
    private let startButton = UIButton(type: .system)
    private let stopButton = UIButton(type: .system)
    private let hintLabel = ToastLabel()
    private var hintHideWork: DispatchWorkItem?

    /// The pickable shapes plus the last segment, "draw your own".
    private static let shapeSymbols = ["square", "triangle", "star", "house", "circle", "scribble"]
    private static let freehandIndex = shapeSymbols.count - 1

    // Settings, remembered between runs.
    private static let sizeKey = "drawingRobot.sizeCm"
    private static let penKey = "drawingRobot.penOffsetCm"
    private static let powerKey = "drawingRobot.powerPercent"

    // Latest camera pose from ARKit (main thread).
    private var pose: (position: simd_float3, orientation: simd_quatf, tracking: Bool)?
    private var floorY: Float?
    private let previewRoot = SCNNode()
    private var lastPreview: TimeInterval = 0
    private var lastFloorCheck: TimeInterval = 0

    // Drawing run (main thread).
    private var isRunning = false
    private var controller: DrawingController?
    private var runStart: (pen: SIMD2<Float>, forward: SIMD2<Float>)?
    private var lastPoseTime: TimeInterval = 0
    private var trackingLimitedSince: TimeInterval?
    private var safetyTimer: Timer?
    private var lastControl: (left: Int, right: Int)?
    private var lastSend: TimeInterval = 0
    private var lastLine = 0

    private static let watchdogTimeout: TimeInterval = 0.7
    private static let safetyTick: TimeInterval = 0.25
    private static let trackingLimitedTimeout: TimeInterval = 2
    private static let stopResendDelay: TimeInterval = 0.1
    /// Commands are sent at most this often, so Bluetooth isn't flooded at the camera's 60 fps.
    private static let sendInterval: TimeInterval = 0.05

    // MARK: - Life cycle

    override func viewDidLoad() {
        super.viewDidLoad()
        sceneView = ARSCNView(frame: view.bounds)
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sceneView.scene = SCNScene()
        sceneView.scene.rootNode.addChildNode(previewRoot)
        sceneView.delegate = self
        view.addSubview(sceneView)
        setupNavigationBarItem()
        setupPanel()
        setupButtons()
        setupHintLabel()
        NotificationCenter.default.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        selectShape(DrawingShape.square.rawValue)
        showHint(Strings.drawingRobotHint)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard ARWorldTrackingConfiguration.isSupported else {
            showHint(Strings.drawingRobotNoAR)
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        floorY = nil
        sceneView.session.run(configuration)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDriving()
        sceneView.session.pause()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Canvas and settings side by side in landscape, stacked in portrait.
        panelStack.axis = view.bounds.width > view.bounds.height ? .horizontal : .vertical
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - UI

    private func setupPanel() {
        panel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        panel.layer.cornerRadius = 14
        view.addSubview(panel)

        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.accessibilityLabel = Strings.drawingRobot
        canvas.onStrokeFinished = { [weak self] stroke in
            self?.strokeFinished(stroke)
        }

        for (index, symbol) in DrawingRobotFragment.shapeSymbols.enumerated() {
            shapePicker.insertSegment(with: UIImage(systemName: symbol), at: index, animated: false)
        }
        shapePicker.selectedSegmentTintColor = .white
        shapePicker.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        shapePicker.addTarget(self, action: #selector(shapeChanged), for: .valueChanged)

        let drawColumn = UIStackView(arrangedSubviews: [canvas, shapePicker])
        drawColumn.axis = .vertical
        drawColumn.spacing = 8

        let defaults = UserDefaults.standard
        configure(slider: sizeSlider, min: 20, max: 100, value: defaults.object(forKey: DrawingRobotFragment.sizeKey) as? Float ?? 40)
        configure(slider: penSlider, min: 0, max: 30, value: defaults.object(forKey: DrawingRobotFragment.penKey) as? Float ?? 10)
        configure(slider: powerSlider, min: 30, max: 100, value: defaults.object(forKey: DrawingRobotFragment.powerKey) as? Float ?? 50)
        let settingsColumn = UIStackView(arrangedSubviews: [sizeLabel, sizeSlider, penLabel, penSlider, powerLabel, powerSlider])
        settingsColumn.axis = .vertical
        settingsColumn.spacing = 2
        for label in [sizeLabel, penLabel, powerLabel] {
            label.textColor = .white
            label.font = UIFont.systemFont(ofSize: 13)
            label.adjustsFontSizeToFitWidth = true
        }
        settingsColumn.setCustomSpacing(10, after: sizeSlider)
        settingsColumn.setCustomSpacing(10, after: penSlider)
        updateSettingLabels()

        panelStack.addArrangedSubview(drawColumn)
        panelStack.addArrangedSubview(settingsColumn)
        panelStack.spacing = 12
        panelStack.alignment = .top
        panel.addSubview(panelStack)

        panel.translatesAutoresizingMaskIntoConstraints = false
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            panelStack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 10),
            panelStack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 10),
            panelStack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -10),
            panelStack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10),
            canvas.widthAnchor.constraint(equalToConstant: 200),
            canvas.heightAnchor.constraint(equalToConstant: 200),
            shapePicker.heightAnchor.constraint(equalToConstant: 32),
            settingsColumn.widthAnchor.constraint(equalToConstant: 200),
        ])
    }

    private func configure(slider: UISlider, min: Float, max: Float, value: Float) {
        slider.minimumValue = min
        slider.maximumValue = max
        slider.value = Swift.min(max, Swift.max(min, value))
        slider.addTarget(self, action: #selector(settingChanged), for: .valueChanged)
    }

    private func updateSettingLabels() {
        sizeLabel.text = String(format: Strings.drawingRobotSize, Int(sizeSlider.value.rounded()))
        penLabel.text = String(format: Strings.drawingRobotPenOffset, Int(penSlider.value.rounded()))
        powerLabel.text = String(format: Strings.drawingRobotPower, Int(powerSlider.value.rounded()))
    }

    private func setupButtons() {
        configure(button: startButton, symbol: "play.fill", color: .systemGreen, label: Strings.startLabel)
        startButton.addTarget(self, action: #selector(startPressed), for: .touchUpInside)
        configure(button: stopButton, symbol: "stop.fill", color: .systemRed, label: Strings.stopLabel)
        // Stop on finger down, not on release, so the robot stops the moment the button is touched.
        stopButton.addTarget(self, action: #selector(stopPressed), for: .touchDown)
        stopButton.isHidden = true
        for button in [startButton, stopButton] {
            view.addSubview(button)
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
                button.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
                button.widthAnchor.constraint(equalToConstant: 64),
                button.heightAnchor.constraint(equalToConstant: 64),
            ])
        }
    }

    private func configure(button: UIButton, symbol: String, color: UIColor, label: String) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.tintColor = .white
        button.backgroundColor = color
        button.layer.cornerRadius = 32
        button.accessibilityLabel = label
    }

    private func setupHintLabel() {
        hintLabel.textInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        hintLabel.numberOfLines = 0
        hintLabel.textAlignment = .center
        hintLabel.textColor = .white
        hintLabel.font = UIFont.systemFont(ofSize: 15)
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        hintLabel.layer.cornerRadius = 10
        hintLabel.clipsToBounds = true
        hintLabel.alpha = 0
        view.addSubview(hintLabel)
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hintLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
        ])
    }

    /// Shows a hint; `sticky` keeps it up (progress while drawing), otherwise it fades after 4 s.
    private func showHint(_ text: String, sticky: Bool = false) {
        hintHideWork?.cancel()
        hintLabel.text = text
        UIView.animate(withDuration: 0.2) { self.hintLabel.alpha = 1 }
        guard !sticky else {
            return
        }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.3) { self?.hintLabel.alpha = 0 }
        }
        hintHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func setupNavigationBarItem() {
        if let icon = UIImage(named: "back")?.withRenderingMode(.alwaysOriginal) {
            navigationItem.leftBarButtonItem = UIBarButtonItem(image: icon, title: Strings.drawingRobot, target: self, action: #selector(back(sender:)), titleColor: Colors.navigationColor ?? .white)
        }
    }

    @objc private func back(sender: UIBarButtonItem) {
        _ = navigationController?.popViewController(animated: true)
    }

    // MARK: - Choosing the drawing

    @objc private func shapeChanged() {
        selectShape(shapePicker.selectedSegmentIndex)
    }

    private func selectShape(_ index: Int) {
        shapePicker.selectedSegmentIndex = index
        if let shape = DrawingShape(rawValue: index), let path = DrawingMath.prepare(shape.points) {
            canvas.setPath(path)
        } else {
            canvas.clear()
            showHint(Strings.drawingRobotDrawHint)
        }
        lastPreview = 0
    }

    private func strokeFinished(_ stroke: [CGPoint]) {
        shapePicker.selectedSegmentIndex = DrawingRobotFragment.freehandIndex
        guard let path = DrawingMath.prepare(stroke), strokeLength(stroke) > 40 else {
            canvas.clear()
            showHint(Strings.drawingRobotTooShort)
            return
        }
        canvas.setPath(path)
        lastPreview = 0
        showHint(String(format: Strings.drawingRobotLines, path.count - 1))
    }

    private func strokeLength(_ stroke: [CGPoint]) -> CGFloat {
        zip(stroke, stroke.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    @objc private func settingChanged() {
        let defaults = UserDefaults.standard
        defaults.set(sizeSlider.value.rounded(), forKey: DrawingRobotFragment.sizeKey)
        defaults.set(penSlider.value.rounded(), forKey: DrawingRobotFragment.penKey)
        defaults.set(powerSlider.value.rounded(), forKey: DrawingRobotFragment.powerKey)
        updateSettingLabels()
        lastPreview = 0
    }

    private var drawingSize: Float { sizeSlider.value.rounded() / 100 }
    private var penOffset: Float { penSlider.value.rounded() / 100 }
    private var power: Float { powerSlider.value.rounded() / 100 }

    // MARK: - Driving

    @objc private func startPressed() {
        guard !isRunning else {
            return
        }
        guard canvas.path.count >= 2 else {
            showHint(Strings.drawingRobotDrawHint)
            return
        }
        guard let pose = pose, pose.tracking else {
            showHint(Strings.drawingRobotWaitTracking)
            return
        }
        if bluetooth.discoveredPeripheral?.state != .connected {
            showHint(Strings.drawingRobotNotConnected)
            return
        }
        let forward = DrawingMath.floorForward(pose.orientation)
        let pen = DrawingMath.penPosition(camera: pose.position, forward: forward, penOffset: penOffset)
        let waypoints = DrawingMath.floorWaypoints(unit: canvas.path, size: drawingSize, pen: pen, forward: forward)
        controller = DrawingController(waypoints: waypoints)
        runStart = (pen, forward)
        showPreview(waypoints)

        isRunning = true
        trackingLimitedSince = nil
        lastControl = nil
        lastLine = 0
        lastPoseTime = Date.timeIntervalSinceReferenceDate
        canvas.trail = []
        canvas.completedLines = 0
        setEditing(enabled: false)
        safetyTimer = Timer.scheduledTimer(withTimeInterval: DrawingRobotFragment.safetyTick, repeats: true) { [weak self] _ in
            self?.safetyTick()
        }
    }

    @objc private func stopPressed() {
        guard isRunning else {
            return
        }
        stopDriving()
        showHint(Strings.drawingRobotStopped)
    }

    @objc private func appWillResignActive() {
        if isRunning {
            stopDriving()
        }
    }

    private func setEditing(enabled: Bool) {
        canvas.isLocked = !enabled
        for control in [shapePicker, sizeSlider, penSlider, powerSlider] as [UIControl] {
            control.isEnabled = enabled
        }
        startButton.isHidden = !enabled
        stopButton.isHidden = enabled
    }

    private func safetyTick() {
        guard isRunning else {
            return
        }
        if Date.timeIntervalSinceReferenceDate - lastPoseTime > DrawingRobotFragment.watchdogTimeout {
            stopDriving()
            showHint(Strings.pointGoalWatchdog)
        }
    }

    /// Stops the motors first, then cleans up. Safe to call when not driving.
    private func stopDriving() {
        let wasRunning = isRunning
        isRunning = false
        sendControl(left: 0, right: 0, force: true)
        // A write without response is skipped while the Bluetooth buffer is full; this one is queued.
        bluetooth.stopRobot()
        if wasRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + DrawingRobotFragment.stopResendDelay) { [weak self] in
                guard let self = self, !self.isRunning else {
                    return
                }
                self.sendControl(left: 0, right: 0, force: true)
            }
        }
        safetyTimer?.invalidate()
        safetyTimer = nil
        controller = nil
        setEditing(enabled: true)
        lastPreview = 0
    }

    private func onPose(position: simd_float3, orientation: simd_quatf, tracking: Bool) {
        pose = (position, orientation, tracking)
        guard isRunning, var controller = controller, let start = runStart else {
            updatePreviewIfNeeded()
            return
        }
        let now = Date.timeIntervalSinceReferenceDate
        guard tracking else {
            // The position can't be trusted right now: hold still, and give up after a longer outage.
            lastPoseTime = now
            sendControl(left: 0, right: 0, force: false)
            let since = trackingLimitedSince ?? now
            trackingLimitedSince = since
            if now - since > DrawingRobotFragment.trackingLimitedTimeout {
                stopDriving()
                showHint(Strings.pointGoalTrackingLost)
            }
            return
        }
        lastPoseTime = now
        trackingLimitedSince = nil

        let forward = DrawingMath.floorForward(orientation)
        let pen = DrawingMath.penPosition(camera: position, forward: forward, penOffset: penOffset)
        let unit = DrawingMath.unitPoint(floor: pen, unitStart: canvas.path[0], size: drawingSize, start: start.pen, forward: start.forward)
        // Only add points that moved, so the trail stays short.
        if canvas.trail.last.map({ hypot(unit.x - $0.x, unit.y - $0.y) >= 0.005 }) ?? true {
            canvas.trail.append(unit)
        }

        let command = controller.step(pen: pen, forward: forward)
        self.controller = controller
        if controller.currentLine != lastLine {
            lastLine = controller.currentLine
            canvas.completedLines = controller.currentLine - 1
            showHint(String(format: Strings.drawingRobotProgress, controller.currentLine, controller.lineCount), sticky: true)
        }
        switch command {
        case .finished:
            canvas.completedLines = controller.lineCount
            stopDriving()
            showHint(Strings.drawingRobotDone)
        case let .motors(left, right):
            let scale = power * 255
            sendControl(left: Int((max(-1, min(1, left)) * scale).rounded()), right: Int((max(-1, min(1, right)) * scale).rounded()), force: false)
        }
    }

    private func sendControl(left: Int, right: Int, force: Bool) {
        let now = Date.timeIntervalSinceReferenceDate
        if !force {
            if let last = lastControl, last.left == left, last.right == right {
                return
            }
            // Stops always go out; other changes at most every sendInterval.
            if (left != 0 || right != 0), now - lastSend < DrawingRobotFragment.sendInterval {
                return
            }
        }
        lastControl = (left, right)
        lastSend = now
        bluetooth.sendData(payload: "c\(left),\(right)\n")
        NotificationCenter.default.post(name: .updateSpeedLabel, object: "\(left),\(right)")
    }

    // MARK: - AR preview of the drawing on the floor

    private func updatePreviewIfNeeded() {
        let now = Date.timeIntervalSinceReferenceDate
        guard !isRunning, now - lastPreview > 0.2, let pose = pose, pose.tracking, canvas.path.count >= 2 else {
            if canvas.path.count < 2 {
                previewRoot.childNodes.forEach { $0.removeFromParentNode() }
            }
            return
        }
        lastPreview = now
        let forward = DrawingMath.floorForward(pose.orientation)
        let pen = DrawingMath.penPosition(camera: pose.position, forward: forward, penOffset: penOffset)
        showPreview(DrawingMath.floorWaypoints(unit: canvas.path, size: drawingSize, pen: pen, forward: forward))
    }

    /// Draws the planned lines on the floor in the camera view.
    private func showPreview(_ waypoints: [SIMD2<Float>]) {
        previewRoot.childNodes.forEach { $0.removeFromParentNode() }
        guard let first = waypoints.first, let pose = pose else {
            return
        }
        let y = (floorY ?? pose.position.y - PointGoalMath.startingCameraHeight(robotInfo: bluetooth.robotInfo)) + 0.002
        let material = SCNMaterial()
        material.diffuse.contents = UIColor.systemYellow
        material.lightingModel = .constant
        for (a, b) in zip(waypoints, waypoints.dropFirst()) {
            let d = b - a
            let length = simd_length(d)
            guard length > 0.001 else {
                continue
            }
            let box = SCNBox(width: 0.012, height: 0.002, length: CGFloat(length), chamferRadius: 0)
            box.firstMaterial = material
            let node = SCNNode(geometry: box)
            let mid = (a + b) / 2
            node.simdPosition = simd_float3(mid.x, y, mid.y)
            node.eulerAngles.y = atan2(d.x, d.y)
            previewRoot.addChildNode(node)
        }
        let start = SCNSphere(radius: 0.015)
        let startMaterial = SCNMaterial()
        startMaterial.diffuse.contents = UIColor.systemGreen
        startMaterial.lightingModel = .constant
        start.firstMaterial = startMaterial
        let startNode = SCNNode(geometry: start)
        startNode.simdPosition = simd_float3(first.x, y, first.y)
        previewRoot.addChildNode(startNode)
    }

    // MARK: - ARKit callbacks (render thread)

    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        guard let frame = sceneView.session.currentFrame else {
            return
        }
        let transform = frame.camera.transform
        let position = simd_make_float3(transform.columns.3)
        let orientation = simd_quatf(transform)
        var tracking = false
        if case .normal = frame.camera.trackingState {
            tracking = true
        }
        var floorPlanes: [(y: Float, area: Float)]?
        if time - lastFloorCheck > 0.5 {
            lastFloorCheck = time
            floorPlanes = frame.anchors.compactMap { anchor in
                guard let plane = anchor as? ARPlaneAnchor, plane.alignment == .horizontal else {
                    return nil
                }
                let center = plane.transform * simd_float4(plane.center, 1)
                return (center.y, plane.extent.x * plane.extent.z)
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else {
                return
            }
            if let planes = floorPlanes, let y = PointGoalMath.pickFloorY(planes: planes, cameraY: position.y, lockedFloorY: self.floorY) {
                self.floorY = y
            }
            self.onPose(position: position, orientation: orientation, tracking: tracking)
        }
    }
}
