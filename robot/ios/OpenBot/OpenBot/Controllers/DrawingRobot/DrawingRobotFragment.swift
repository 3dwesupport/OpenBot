//
// Draw & Drive: draw a line on the grid, press Start, and the robot drives it on the floor.
// ARKit tracks where the robot really is, so wheel slip is corrected while it drives.
//

import Foundation
import UIKit
import ARKit
import CoreBluetooth
import simd

class DrawingRobotFragment: UIViewController, ARSessionDelegate {
    private let session = ARSession()
    private let bluetooth = bluetoothDataController.shared

    private let topStack = UIStackView(), bottomStack = UIStackView()
    private let canvas = DrawingCanvasView()
    private let bluetoothButton = UIButton(type: .custom)
    private let statusLabel = UILabel()
    private let undoButton = UIButton(type: .system), redoButton = UIButton(type: .system), clearButton = UIButton(type: .system)
    private let sizeLabel = UILabel(), speedLabel = UILabel()
    private var sizeButtons: [UIButton] = []
    private let speedSlider = UISlider()
    private let startButton = UIButton(type: .system), stopButton = UIButton(type: .system)
    private var portraitConstraints: [NSLayoutConstraint] = [], landscapeConstraints: [NSLayoutConstraint] = []

    /// The grid stands for a floor area this many meters wide.
    private static let areaSizes = [1, 2, 3]
    private static let minSpeed: Float = 40, maxSpeed: Float = 75, speedStep: Float = 5

    // Settings, remembered between runs.
    private static let sizeKey = "drawingRobot.areaMeters"
    private static let speedKey = "drawingRobot.speedPercent"

    /// Waypoints in meters from the start of the line. Empty when there is nothing to drive.
    private var plannedPath: [SIMD2<Float>] = []
    private var areaMeters = 1

    // Latest camera pose from ARKit (main thread).
    private var pose: (position: simd_float3, orientation: simd_quatf, tracking: Tracking)?
    private enum Tracking {
        case normal
        /// Less accurate for a moment, for example while the robot turns quickly.
        case limited
        case lost
    }

    // Drawing run (main thread).
    private var isRunning = false
    private var follower: PathFollower?
    private var startPose: StartPose?
    private var lastUpdate: TimeInterval = 0
    private var trackingLimitedSince: TimeInterval?
    /// Runs on its own queue, so it still works when the main thread or ARKit hangs.
    private var watchdog: DispatchSourceTimer?
    private let watchdogQueue = DispatchQueue(label: "DrawingWatchdog", qos: .userInitiated)
    /// Only used on `watchdogQueue`.
    private var lastPoseTime: TimeInterval = 0

    private static let watchdogTimeout: TimeInterval = 0.7
    private static let watchdogCheck: TimeInterval = 0.2
    private static let trackingLimitedTimeout: TimeInterval = 2
    private static let stopResendDelay: TimeInterval = 0.1
    /// ARKit gives 60 poses a second and Android 30, which `PathFollower` is made for. So every second one is skipped.
    private static let minUpdateInterval: TimeInterval = 0.025

    // MARK: - Life cycle

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        view.backgroundColor = .white
        // ARKit runs without showing the camera: it is only needed to know where the robot is.
        session.delegate = self
        setupViews()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(updateConnection), name: .bluetoothConnected, object: nil)
        center.addObserver(self, selector: #selector(updateConnection), name: .bluetoothDisconnected, object: nil)
        canvas.onDrawingChanged = { [weak self] in self?.planPath() }
        planPath()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        updateConnection()
        guard ARWorldTrackingConfiguration.isSupported else {
            showStatus(Strings.drawingRobotNoAR)
            return
        }
        pose = nil
        session.run(ARWorldTrackingConfiguration())
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        // Leaving the screen must never leave the robot driving.
        finishRun(Strings.drawingRobotReady)
        session.pause()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The grid next to the controls in landscape, between them in portrait.
        let isLandscape = view.bounds.width > view.bounds.height
        NSLayoutConstraint.deactivate(isLandscape ? portraitConstraints : landscapeConstraints)
        NSLayoutConstraint.activate(isLandscape ? landscapeConstraints : portraitConstraints)
        bottomStack.spacing = isLandscape ? 4 : 10
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - UI

    private func setupViews() {
        canvas.accessibilityLabel = Strings.drawingRobot

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.textColor = .darkGray
        statusLabel.font = .systemFont(ofSize: 14)
        // Room for two lines, so the grid doesn't jump when the text changes.
        statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true

        configure(tool: undoButton, symbol: "arrow.uturn.backward", label: Strings.drawingRobotUndo, action: #selector(undoPressed))
        configure(tool: redoButton, symbol: "arrow.uturn.forward", label: Strings.drawingRobotRedo, action: #selector(redoPressed))
        configure(tool: clearButton, symbol: "trash.fill", label: Strings.drawingRobotClear, action: #selector(clearPressed))
        let tools = UIStackView(arrangedSubviews: [
            captioned(undoButton, Strings.drawingRobotUndo), captioned(redoButton, Strings.drawingRobotRedo),
            captioned(clearButton, Strings.drawingRobotClear),
        ])
        tools.distribution = .fillEqually

        let divider = UIView()
        divider.backgroundColor = Colors.drawingGrid
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true

        topStack.axis = .vertical
        topStack.spacing = 4
        [makeHeader(), statusLabel].forEach(topStack.addArrangedSubview)

        bottomStack.axis = .vertical
        [tools, divider, titled(Strings.drawingRobotPathSize, value: sizeLabel), makeSizePicker(),
         titled(Strings.drawingRobotSpeed, value: speedLabel), speedSlider, makeStartStop()].forEach(bottomStack.addArrangedSubview)
        setupSpeedSlider()
        setupConstraints()
    }

    private func makeHeader() -> UIView {
        let header = UIView()
        let back = UIButton(type: .system)
        configure(tool: back, symbol: "chevron.left", label: Strings.drawingRobotBack, action: #selector(backPressed))
        let title = UILabel()
        title.text = Strings.drawingRobot
        title.font = .boldSystemFont(ofSize: 22)
        title.textColor = .black
        title.textAlignment = .center
        title.adjustsFontSizeToFitWidth = true
        bluetoothButton.accessibilityLabel = Strings.bluetooth
        bluetoothButton.addTarget(self, action: #selector(bluetoothPressed), for: .touchUpInside)
        for item in [back, title, bluetoothButton] {
            item.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(item)
            item.centerYAnchor.constraint(equalTo: header.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 44),
            back.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            title.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(equalTo: bluetoothButton.leadingAnchor, constant: -8),
            bluetoothButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            bluetoothButton.widthAnchor.constraint(equalToConstant: 44),
            bluetoothButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        return header
    }

    /// A round gray button.
    private func configure(tool button: UIButton, symbol: String, label: String, action: Selector) {
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)), for: .normal)
        button.tintColor = .black
        button.backgroundColor = Colors.drawingOption
        button.layer.cornerRadius = 22
        button.accessibilityLabel = label
        button.addTarget(self, action: action, for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    private func captioned(_ button: UIButton, _ text: String) -> UIView {
        let caption = UILabel()
        caption.text = text
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .darkGray
        caption.isAccessibilityElement = false
        let stack = UIStackView(arrangedSubviews: [button, caption])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 2
        return stack
    }

    private func titled(_ text: String, value: UILabel) -> UIView {
        let title = UILabel()
        title.text = text
        title.font = .boldSystemFont(ofSize: 16)
        title.textColor = .black
        value.font = .systemFont(ofSize: 15)
        value.textColor = .darkGray
        value.setContentHuggingPriority(.required, for: .horizontal)
        return UIStackView(arrangedSubviews: [title, value])
    }

    private func makeSizePicker() -> UIView {
        for size in DrawingRobotFragment.areaSizes {
            let button = UIButton(type: .custom)
            button.tag = size
            button.setTitle(String(format: Strings.drawingRobotSize, size), for: .normal)
            button.setTitleColor(.black, for: .normal)
            button.setTitleColor(.white, for: .selected)
            button.titleLabel?.font = .systemFont(ofSize: 15)
            button.layer.cornerRadius = 22
            button.addTarget(self, action: #selector(sizePressed), for: .touchUpInside)
            sizeButtons.append(button)
        }
        let picker = UIStackView(arrangedSubviews: sizeButtons)
        picker.distribution = .fillEqually
        picker.backgroundColor = Colors.drawingOption
        picker.layer.cornerRadius = 22
        picker.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let saved = UserDefaults.standard.integer(forKey: DrawingRobotFragment.sizeKey)
        areaMeters = DrawingRobotFragment.areaSizes.contains(saved) ? saved : 1
        return picker
    }

    private func setupSpeedSlider() {
        speedSlider.minimumValue = DrawingRobotFragment.minSpeed
        speedSlider.maximumValue = DrawingRobotFragment.maxSpeed
        speedSlider.value = UserDefaults.standard.object(forKey: DrawingRobotFragment.speedKey) as? Float ?? 60
        speedSlider.minimumTrackTintColor = Colors.drawingBlue
        speedSlider.accessibilityLabel = Strings.drawingRobotSpeed
        speedSlider.addTarget(self, action: #selector(speedChanged), for: .valueChanged)
        showSpeed()
    }

    private func makeStartStop() -> UIView {
        configure(main: startButton, symbol: "play.fill", title: Strings.drawingRobotStart, color: Colors.drawingBlue)
        startButton.addTarget(self, action: #selector(startPressed), for: .touchUpInside)
        configure(main: stopButton, symbol: "stop.fill", title: Strings.stopLabel, color: UIColor(red: 0.8, green: 0, blue: 0, alpha: 1))
        // Stop on finger down, not on release, so the robot stops the moment the button is touched.
        stopButton.addTarget(self, action: #selector(stopPressed), for: .touchDown)
        return UIStackView(arrangedSubviews: [startButton, stopButton])
    }

    private func configure(main button: UIButton, symbol: String, title: String, color: UIColor) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.setTitle("  " + title, for: .normal)
        button.accessibilityLabel = title
        button.titleLabel?.font = .systemFont(ofSize: 18, weight: .medium)
        button.setTitleColor(.white, for: .normal)
        button.tintColor = .white
        button.backgroundColor = color
        button.layer.cornerRadius = 25
        button.heightAnchor.constraint(equalToConstant: 50).isActive = true
    }

    private func setupConstraints() {
        for item in [topStack, canvas, bottomStack] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let safe = view.safeAreaLayoutGuide
        // The space the grid can use. The grid is the largest square that fits in it.
        let space = UILayoutGuide()
        view.addLayoutGuide(space)
        let fillWidth = canvas.widthAnchor.constraint(equalTo: space.widthAnchor)
        fillWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            canvas.heightAnchor.constraint(equalTo: canvas.widthAnchor),
            canvas.widthAnchor.constraint(lessThanOrEqualTo: space.widthAnchor),
            canvas.heightAnchor.constraint(lessThanOrEqualTo: space.heightAnchor),
            canvas.centerXAnchor.constraint(equalTo: space.centerXAnchor),
            canvas.centerYAnchor.constraint(equalTo: space.centerYAnchor),
            fillWidth,
            space.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            topStack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            topStack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            bottomStack.leadingAnchor.constraint(equalTo: topStack.leadingAnchor),
            bottomStack.trailingAnchor.constraint(equalTo: topStack.trailingAnchor),
            bottomStack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
        ])
        portraitConstraints = [
            topStack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            space.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            space.topAnchor.constraint(equalTo: topStack.bottomAnchor, constant: 8),
            space.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -10),
        ]
        landscapeConstraints = [
            space.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            space.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            space.widthAnchor.constraint(equalTo: safe.widthAnchor, multiplier: 0.5, constant: -24),
            topStack.leadingAnchor.constraint(equalTo: space.trailingAnchor, constant: 16),
            bottomStack.topAnchor.constraint(greaterThanOrEqualTo: topStack.bottomAnchor),
        ]
    }

    private func showStatus(_ text: String) {
        statusLabel.text = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// The same icon as on the other driving screens.
    @objc private func updateConnection() {
        bluetoothButton.setImage(isBluetoothConnected ? Images.bluetoothConnected_v2 : Images.bluetoothDisconnected_v2, for: .normal)
        if isRunning && !isBluetoothConnected {
            // Otherwise the robot would suddenly drive on after a reconnect.
            finishRun(Strings.drawingRobotNotConnected)
        }
    }

    private func updateButtons() {
        undoButton.isEnabled = !isRunning && canvas.canUndo
        redoButton.isEnabled = !isRunning && canvas.canRedo
        clearButton.isEnabled = !isRunning && !canvas.stroke.isEmpty
        speedSlider.isEnabled = !isRunning
        for button in sizeButtons {
            button.isEnabled = !isRunning
            button.isSelected = button.tag == areaMeters
            button.backgroundColor = button.isSelected ? Colors.drawingBlue : .clear
        }
        startButton.isEnabled = !plannedPath.isEmpty
        startButton.alpha = startButton.isEnabled ? 1 : 0.4
        startButton.isHidden = isRunning
        stopButton.isHidden = !isRunning
    }

    @objc private func backPressed() {
        navigationController?.popViewController(animated: true)
    }

    @objc private func bluetoothPressed() {
        if let screen = storyboard?.instantiateViewController(withIdentifier: Strings.bluetoothScreen) {
            navigationController?.pushViewController(screen, animated: true)
        }
    }

    // MARK: - Choosing the drawing

    @objc private func undoPressed() { canvas.undo() }
    @objc private func redoPressed() { canvas.redo() }
    @objc private func clearPressed() { canvas.clear() }

    @objc private func sizePressed(_ sender: UIButton) {
        areaMeters = sender.tag
        UserDefaults.standard.set(areaMeters, forKey: DrawingRobotFragment.sizeKey)
        canvas.clearTrail()
        planPath()
    }

    private func planPath() {
        plannedPath = PathPlanner.plan(canvas.stroke, areaSize: areaSize)
        sizeLabel.text = String(format: Strings.drawingRobotSize, areaMeters)
        if canvas.stroke.isEmpty {
            showStatus(Strings.drawingRobotHint)
        } else {
            showStatus(plannedPath.isEmpty ? Strings.drawingRobotTooShort : Strings.drawingRobotReady)
        }
        updateButtons()
    }

    @objc private func speedChanged() {
        UserDefaults.standard.set(speedPercent, forKey: DrawingRobotFragment.speedKey)
        showSpeed()
    }

    private func showSpeed() {
        speedLabel.text = "\(Int(speedPercent))%"
    }

    private var speedPercent: Float {
        (speedSlider.value / DrawingRobotFragment.speedStep).rounded() * DrawingRobotFragment.speedStep
    }

    private var areaSize: Float { Float(areaMeters) }

    // MARK: - Driving

    @objc private func startPressed() {
        guard !isRunning, !plannedPath.isEmpty else {
            return
        }
        guard bluetooth.discoveredPeripheral?.state == .connected else {
            showStatus(Strings.drawingRobotNotConnected)
            return
        }
        guard let pose = pose, pose.tracking == .normal else {
            showStatus(Strings.drawingRobotWaitTracking)
            return
        }
        // The drawing starts where the robot is now, with "up" on the screen straight ahead of it.
        startPose = StartPose(position: pose.position, orientation: pose.orientation)
        follower = PathFollower(waypoints: plannedPath, maxSpeed: speedPercent / 100)

        isRunning = true
        trackingLimitedSince = nil
        canvas.clearTrail()
        canvas.isLocked = true
        // The phone would lock itself during a long drawing, and that stops the robot.
        UIApplication.shared.isIdleTimerDisabled = true
        updateButtons()
        showStatus(Strings.drawingRobotDriving)
        startWatchdog()
    }

    @objc private func stopPressed() {
        finishRun(Strings.drawingRobotReady)
    }

    @objc private func appWillResignActive() {
        finishRun(Strings.drawingRobotReady)
    }

    /// Does nothing when not driving.
    private func finishRun(_ message: String) {
        guard isRunning else {
            return
        }
        stopDriving()
        showStatus(message)
    }

    /// If camera poses stop arriving, the robot is stopped instead of driving on with its last command.
    private func startWatchdog() {
        feedWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + DrawingRobotFragment.watchdogCheck, repeating: DrawingRobotFragment.watchdogCheck)
        timer.setEventHandler { [weak self] in
            guard let self = self, ProcessInfo.processInfo.systemUptime - self.lastPoseTime > DrawingRobotFragment.watchdogTimeout else {
                return
            }
            // Again on every check, until the main thread has ended the run.
            self.bluetooth.stopRobot()
            DispatchQueue.main.async { [weak self] in
                self?.finishRun(Strings.pointGoalWatchdog)
            }
        }
        timer.resume()
        watchdog = timer
    }

    private func feedWatchdog() {
        let now = ProcessInfo.processInfo.systemUptime
        watchdogQueue.async { [weak self] in
            self?.lastPoseTime = now
        }
    }

    /// Stops the motors first, then cleans up.
    private func stopDriving() {
        isRunning = false
        send(.stop)
        // A write without response is skipped while the Bluetooth buffer is full; this one is queued.
        bluetooth.stopRobot()
        DispatchQueue.main.asyncAfter(deadline: .now() + DrawingRobotFragment.stopResendDelay) { [weak self] in
            guard let self = self, !self.isRunning else {
                return
            }
            self.send(.stop)
        }
        watchdog?.cancel()
        watchdog = nil
        follower = nil
        canvas.isLocked = false
        UIApplication.shared.isIdleTimerDisabled = false
        updateButtons()
    }

    private func onPose(position: simd_float3, orientation: simd_quatf, tracking: Tracking, time: TimeInterval) {
        pose = (position, orientation, tracking)
        guard isRunning, let startPose = startPose, time - lastUpdate >= DrawingRobotFragment.minUpdateInterval else {
            return
        }
        lastUpdate = time
        feedWatchdog()
        switch tracking {
        case .normal:
            trackingLimitedSince = nil
        case .limited:
            let since = trackingLimitedSince ?? time
            trackingLimitedSince = since
            if time - since > DrawingRobotFragment.trackingLimitedTimeout {
                finishRun(Strings.pointGoalTrackingLost)
                return
            }
        case .lost:
            finishRun(Strings.pointGoalTrackingLost)
            return
        }

        let (robot, heading) = startPose.relative(position: position, orientation: orientation)
        guard let control = follower?.update(position: robot, heading: heading), let status = follower?.status else {
            return
        }
        if let start = canvas.stroke.first {
            let point = CGPoint(x: start.x + CGFloat(robot.x / areaSize), y: start.y - CGFloat(robot.y / areaSize))
            canvas.setRobot(at: point, heading: CGFloat(heading))
        }
        switch status {
        case .following:
            send(control)
        case .finished:
            finishRun(Strings.drawingRobotDone)
        case .offCourse:
            finishRun(Strings.drawingRobotOffCourse)
        }
    }

    /// Called for every update, even if nothing changed: a command can get lost over Bluetooth.
    private func send(_ control: DriveControl) {
        let (left, right) = control.motorCommand
        bluetooth.sendData(payload: "c\(left),\(right)\n")
        NotificationCenter.default.post(name: .updateSpeedLabel, object: "\(left),\(right)")
    }

    // MARK: - ARKit (main thread)

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let transform = frame.camera.transform
        let tracking: Tracking
        switch frame.camera.trackingState {
        case .normal:
            tracking = .normal
        case .limited(.excessiveMotion), .limited(.insufficientFeatures):
            tracking = .limited
        default:
            tracking = .lost
        }
        onPose(position: simd_make_float3(transform.columns.3), orientation: simd_quatf(transform), tracking: tracking, time: frame.timestamp)
    }

    func sessionWasInterrupted(_ session: ARSession) {
        pose = nil
        finishRun(Strings.pointGoalTrackingLost)
    }

    /// For example when the user hasn't allowed the camera.
    func session(_ session: ARSession, didFailWithError error: Error) {
        pose = nil
        if isRunning {
            stopDriving()
        }
        showStatus(error.localizedDescription)
    }
}
