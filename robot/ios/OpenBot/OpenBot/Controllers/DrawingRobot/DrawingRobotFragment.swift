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
    /// Shows the camera image behind the grid. Its session also tells where the robot is.
    private let cameraView = ARSCNView()
    /// ARKit moves its view to the middle of its parent when the phone rotates, so it needs a parent as large as the grid.
    private let cameraBox = UIView()
    private var session: ARSession { cameraView.session }
    private let bluetooth = bluetoothDataController.shared

    private let header = UIView(), controls = UIStackView()
    private let tools = UIStackView()
    /// The controls scroll when they don't fit, which happens in landscape on small phones.
    private let scrollView = UIScrollView()
    private let canvas = DrawingCanvasView()
    private let bluetoothButton = UIButton(type: .custom)
    private let statusLabel = UILabel()
    private let undoButton = UIButton(type: .system), redoButton = UIButton(type: .system), clearButton = UIButton(type: .system)
    private let sizeWheel = SizeWheelView()
    private let speedLabel = UILabel()
    private let speedSlider = UISlider()
    private let startButton = UIButton(type: .system), stopButton = UIButton(type: .system)
    private lazy var toolsHeight = tools.heightAnchor.constraint(equalToConstant: 72)
    private lazy var startHeight = startButton.heightAnchor.constraint(equalToConstant: 60)
    private var portraitConstraints: [NSLayoutConstraint] = [], landscapeConstraints: [NSLayoutConstraint] = []

    private static let margin: CGFloat = 20
    private static let minGap: CGFloat = 8
    private static let landscapeMargin: CGFloat = 12
    private static let landscapeCornerRadius: CGFloat = 12

    private static let minSpeed: Float = 40, maxSpeed: Float = 75, speedStep: Float = 5

    // Settings, remembered between runs.
    private static let sizeKey = "drawingRobot.areaMeters"
    private static let speedKey = "drawingRobot.speedPercent"

    /// Waypoints in meters from the start of the line. Empty when there is nothing to drive.
    private var plannedPath: [SIMD2<Float>] = []
    /// Where the robot faces at the start, in radians to the right of up on the drawing.
    private var startHeading: Float = 0
    /// False while the status shows a message.
    private var isLengthShown = false

    // Latest camera pose from ARKit (main thread).
    private var pose: (position: simd_float3, orientation: simd_quatf, tracking: Tracking)?
    private enum Tracking {
        case normal
        /// Not accurate for a moment, for example after a fast turn.
        case limited
        case lost
    }

    // Drawing run (main thread).
    private var isRunning = false
    private var follower: PathFollower?
    private var startPose: StartPose?
    private var jumpFilter = JumpFilter()
    private var lastUpdate: TimeInterval = 0
    /// When the position was lost during this run.
    private var trackingLimitedSince: TimeInterval?
    /// Runs on its own queue, so it still works when the main thread or ARKit hangs.
    private var watchdog: DispatchSourceTimer?
    private let watchdogQueue = DispatchQueue(label: "DrawingWatchdog", qos: .userInitiated)
    /// Only used on `watchdogQueue`.
    private var lastPoseTime: TimeInterval = 0

    private static let watchdogTimeout: TimeInterval = 0.7
    private static let watchdogCheck: TimeInterval = 0.2
    /// The robot waits this long for the camera to find its position again.
    private static let trackingLimitedTimeout: TimeInterval = 2
    private static let stopResendDelay: TimeInterval = 0.1
    /// ARKit gives 60 poses a second and Android 30, which `PathFollower` is made for. So every second one is skipped.
    private static let minUpdateInterval: TimeInterval = 0.025

    // MARK: - Life cycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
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
        finishRun()
        session.pause()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The grid next to the controls in landscape, above them in portrait.
        let isLandscape = view.bounds.width > view.bounds.height
        NSLayoutConstraint.deactivate(isLandscape ? portraitConstraints : landscapeConstraints)
        NSLayoutConstraint.activate(isLandscape ? landscapeConstraints : portraitConstraints)
        toolsHeight.constant = isLandscape ? 64 : 72
        startHeight.constant = isLandscape ? 56 : 60
        for button in [startButton, stopButton] {
            button.layer.cornerRadius = startHeight.constant / 2
        }
        let cornerRadius = isLandscape ? DrawingRobotFragment.landscapeCornerRadius : 0
        cameraBox.layer.cornerRadius = cornerRadius
        canvas.layer.cornerRadius = cornerRadius
        canvas.layer.borderWidth = isLandscape ? 2 : 0
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - UI

    private func setupViews() {
        canvas.accessibilityLabel = Strings.drawingRobot
        cameraView.backgroundColor = Colors.lightBlack
        cameraBox.backgroundColor = Colors.lightBlack
        cameraBox.clipsToBounds = true
        setupHeader()
        setupTools()
        setupSpeedSlider()
        setupStartStop()

        let divider = UIView()
        divider.backgroundColor = .systemGray5
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        controls.axis = .vertical
        let gaps = [UIView(), UIView(), UIView()]
        [tools, divider, gaps[0], makeSizeRow(), gaps[1], makeSpeedRow(), gaps[2]].forEach(controls.addArrangedSubview)
        setupConstraints(gaps: gaps)
    }

    private func setupHeader() {
        let back = UIButton(type: .system)
        configure(icon: back, symbol: "arrow.left", label: Strings.drawingRobotBack, action: #selector(backPressed))
        let title = UILabel()
        title.text = Strings.drawingRobot
        title.font = .systemFont(ofSize: 22)
        title.textColor = .label
        title.adjustsFontSizeToFitWidth = true
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bluetoothButton.accessibilityLabel = Strings.bluetooth
        bluetoothButton.addTarget(self, action: #selector(bluetoothPressed), for: .touchUpInside)
        for item in [back, title, bluetoothButton] {
            item.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(item)
            item.centerYAnchor.constraint(equalTo: header.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 56),
            back.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 12),
            title.trailingAnchor.constraint(lessThanOrEqualTo: bluetoothButton.leadingAnchor, constant: -8),
            bluetoothButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8),
            bluetoothButton.widthAnchor.constraint(equalToConstant: 48),
            bluetoothButton.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    /// The line's length or a message, and the buttons to change the line.
    private func setupTools() {
        statusLabel.numberOfLines = 5
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.7
        // A long message must not make the grid smaller in landscape.
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.textColor = .label
        statusLabel.font = .systemFont(ofSize: 13)
        configure(icon: undoButton, symbol: "arrow.uturn.backward", label: Strings.drawingRobotUndo, action: #selector(undoPressed))
        configure(icon: redoButton, symbol: "arrow.uturn.forward", label: Strings.drawingRobotRedo, action: #selector(redoPressed))
        configure(icon: clearButton, symbol: "trash", label: Strings.drawingRobotClear, action: #selector(clearPressed))
        fill(tools, with: [statusLabel, undoButton, redoButton, clearButton], trailing: 8)
        // Otherwise the text shrinks to the height of the previous one.
        statusLabel.heightAnchor.constraint(equalTo: tools.heightAnchor).isActive = true
        tools.spacing = 12
    }

    private func configure(icon button: UIButton, symbol: String, label: String, action: Selector) {
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = label
        button.addTarget(self, action: action, for: .touchUpInside)
        button.widthAnchor.constraint(equalToConstant: 48).isActive = true
        button.heightAnchor.constraint(equalToConstant: 48).isActive = true
    }

    private func fill(_ row: UIStackView, with views: [UIView], trailing: CGFloat = DrawingRobotFragment.margin) {
        views.forEach(row.addArrangedSubview)
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.insetsLayoutMarginsFromSafeArea = false
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: DrawingRobotFragment.margin, bottom: 0, trailing: trailing)
    }

    private func name(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 17)
        label.textColor = .label
        return label
    }

    private func makeSizeRow() -> UIView {
        sizeWheel.onTurned = { [weak self] in self?.updateFloorSize() }
        sizeWheel.setSize(UserDefaults.standard.integer(forKey: DrawingRobotFragment.sizeKey))
        sizeWheel.onSizeChanged = { [weak self] in self?.sizeChanged() }
        // The size in the wheel is a bit below its middle.
        let label = name(Strings.drawingRobotFloorSize)
        let box = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        sizeWheel.setContentHuggingPriority(.required, for: .horizontal)
        sizeWheel.setContentCompressionResistancePriority(.required, for: .horizontal)
        sizeWheel.setContentHuggingPriority(.required, for: .vertical)
        sizeWheel.setContentCompressionResistancePriority(.required, for: .vertical)
        let row = UIStackView()
        fill(row, with: [box, sizeWheel], trailing: 36)
        row.heightAnchor.constraint(equalTo: sizeWheel.heightAnchor).isActive = true
        return row
    }

    private func makeSpeedRow() -> UIView {
        speedLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        speedLabel.textColor = .label
        let label = name(Strings.drawingRobotSpeed)
        for item in [label, speedLabel] {
            item.setContentHuggingPriority(.required, for: .horizontal)
            item.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let row = UIStackView()
        fill(row, with: [label, speedSlider, speedLabel])
        row.spacing = 20
        row.heightAnchor.constraint(equalToConstant: 48).isActive = true
        return row
    }

    private func setupSpeedSlider() {
        speedSlider.minimumValue = DrawingRobotFragment.minSpeed
        speedSlider.maximumValue = DrawingRobotFragment.maxSpeed
        speedSlider.value = UserDefaults.standard.object(forKey: DrawingRobotFragment.speedKey) as? Float ?? 60
        speedSlider.minimumTrackTintColor = Colors.drawingBlue
        speedSlider.thumbTintColor = Colors.drawingBlue
        speedSlider.accessibilityLabel = Strings.drawingRobotSpeed
        speedSlider.addTarget(self, action: #selector(speedChanged), for: .valueChanged)
        showSpeed()
    }

    private func setupStartStop() {
        configure(main: startButton, title: Strings.drawingRobotStart, color: Colors.drawingBlue)
        startButton.addTarget(self, action: #selector(startPressed), for: .touchUpInside)
        configure(main: stopButton, title: Strings.stopLabel, color: UIColor(red: 0.8, green: 0, blue: 0, alpha: 1))
        // Stop on finger down, not on release, so the robot stops the moment the button is touched.
        stopButton.addTarget(self, action: #selector(stopPressed), for: .touchDown)
    }

    private func configure(main button: UIButton, title: String, color: UIColor) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 18, weight: .medium)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = color
    }

    private func setupConstraints(gaps: [UIView]) {
        for item in [header, cameraBox, canvas, scrollView, startButton, stopButton] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        cameraView.translatesAutoresizingMaskIntoConstraints = false
        cameraBox.addSubview(cameraView)
        controls.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(controls)
        let safe = view.safeAreaLayoutGuide
        let edge = DrawingRobotFragment.landscapeMargin
        let bottomGap = UILayoutGuide()
        view.addLayoutGuide(bottomGap)
        // Showing all controls is more important than a large grid, and that more than large gaps.
        let showAllControls = scrollView.heightAnchor.constraint(greaterThanOrEqualTo: controls.heightAnchor)
        showAllControls.priority = .defaultHigh - 1
        let fillWidth = canvas.widthAnchor.constraint(equalTo: safe.widthAnchor)
        fillWidth.priority = .defaultHigh - 2
        let fillHeight = canvas.heightAnchor.constraint(equalTo: safe.heightAnchor, constant: -2 * edge)
        fillHeight.priority = .defaultHigh - 2
        let smallGaps = gaps[0].heightAnchor.constraint(equalToConstant: DrawingRobotFragment.minGap)
        smallGaps.priority = .defaultLow
        NSLayoutConstraint.activate([
            canvas.heightAnchor.constraint(equalTo: canvas.widthAnchor),
            cameraBox.topAnchor.constraint(equalTo: canvas.topAnchor),
            cameraView.topAnchor.constraint(equalTo: cameraBox.topAnchor),
            cameraBox.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            cameraView.bottomAnchor.constraint(equalTo: cameraBox.bottomAnchor),
            cameraBox.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            cameraView.leadingAnchor.constraint(equalTo: cameraBox.leadingAnchor),
            cameraBox.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            cameraView.trailingAnchor.constraint(equalTo: cameraBox.trailingAnchor),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scrollView.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            showAllControls,
            // The gaps share the spare height.
            controls.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor),
            gaps[0].heightAnchor.constraint(greaterThanOrEqualToConstant: DrawingRobotFragment.minGap),
            gaps[1].heightAnchor.constraint(equalTo: gaps[0].heightAnchor),
            gaps[2].heightAnchor.constraint(equalTo: gaps[0].heightAnchor),
            smallGaps,
            toolsHeight,
            startHeight,
            controls.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            controls.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            controls.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            // Outside of the scrolling part, so Stop is always in reach.
            startButton.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            startButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: DrawingRobotFragment.margin),
            startButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -DrawingRobotFragment.margin),
            stopButton.topAnchor.constraint(equalTo: startButton.topAnchor),
            stopButton.bottomAnchor.constraint(equalTo: startButton.bottomAnchor),
            stopButton.leadingAnchor.constraint(equalTo: startButton.leadingAnchor),
            stopButton.trailingAnchor.constraint(equalTo: startButton.trailingAnchor),
        ])
        portraitConstraints = [
            header.topAnchor.constraint(equalTo: safe.topAnchor),
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            canvas.topAnchor.constraint(equalTo: header.bottomAnchor),
            canvas.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            canvas.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor),
            fillWidth,
            scrollView.topAnchor.constraint(equalTo: canvas.bottomAnchor),
            bottomGap.topAnchor.constraint(equalTo: startButton.bottomAnchor),
            bottomGap.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            bottomGap.heightAnchor.constraint(equalTo: gaps[0].heightAnchor),
        ]
        landscapeConstraints = [
            canvas.topAnchor.constraint(equalTo: safe.topAnchor, constant: edge),
            canvas.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: edge),
            canvas.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, multiplier: 0.5, constant: -edge / 2),
            canvas.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -edge),
            fillHeight,
            header.topAnchor.constraint(equalTo: canvas.topAnchor),
            header.leadingAnchor.constraint(equalTo: canvas.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            startButton.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -edge),
        ]
    }

    private func showStatus(_ text: String) {
        statusLabel.text = text
        statusLabel.accessibilityLabel = nil
        isLengthShown = false
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func showLineLength() {
        isLengthShown = true
        updateLineLength()
        // VoiceOver can't tell where the arrow points.
        let help = lineText(PathPlanner.drivingLength(plannedPath)).line + ". " + Strings.drawingRobotReady
        statusLabel.accessibilityLabel = help
        UIAccessibility.post(notification: .announcement, argument: help)
    }

    /// Counts up or down with the grid while the size wheel turns.
    private func updateLineLength() {
        let (length, line) = lineText(PathPlanner.drivingLength(plannedPath) * Float(canvas.floorSize) / areaSize)
        let text = NSMutableAttributedString(string: line)
        text.addAttribute(.font, value: UIFont.systemFont(ofSize: 18, weight: .semibold), range: (line as NSString).range(of: length))
        statusLabel.attributedText = text
    }

    private func lineText(_ meters: Float) -> (length: String, line: String) {
        let length = String(format: Strings.drawingRobotLength, locale: .current, meters)
        return (length, String(format: Strings.drawingRobotLine, length))
    }

    /// The same icon as on the other driving screens.
    @objc private func updateConnection() {
        bluetoothButton.setImage(isBluetoothConnected ? Images.bluetoothConnected_v2 : Images.bluetoothDisconnected_v2, for: .normal)
        if isRunning && !isBluetoothConnected {
            // Otherwise the robot would suddenly drive on after a reconnect.
            finishRun(Strings.drawingRobotNotConnected)
        }
        if isBluetoothConnected && !isRunning {
            // The robot answers with its type, which decides how it steers.
            bluetooth.sendData(payload: "f\n")
        }
    }

    private func updateButtons() {
        undoButton.isEnabled = !isRunning && canvas.canUndo
        redoButton.isEnabled = !isRunning && canvas.canRedo
        clearButton.isEnabled = !isRunning && !canvas.stroke.isEmpty
        speedSlider.isEnabled = !isRunning
        sizeWheel.isEnabled = !isRunning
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

    private func sizeChanged() {
        UserDefaults.standard.set(sizeWheel.size, forKey: DrawingRobotFragment.sizeKey)
        canvas.clearTrail()
        updateFloorSize()
        planPath()
    }

    /// The grid zooms with the size wheel, or changes at once when the user wants less motion.
    private func updateFloorSize() {
        canvas.floorSize = UIAccessibility.isReduceMotionEnabled ? CGFloat(sizeWheel.size) : sizeWheel.position
        if isLengthShown {
            updateLineLength()
        }
    }

    private func planPath() {
        plannedPath = PathPlanner.plan(canvas.stroke, areaSize: areaSize)
        startHeading = PathPlanner.startHeading(canvas.stroke, areaSize: areaSize)
        canvas.startHeading = CGFloat(startHeading)
        if canvas.stroke.isEmpty {
            showStatus(Strings.drawingRobotHint)
        } else if plannedPath.isEmpty {
            showStatus(Strings.drawingRobotTooShort)
        } else {
            showLineLength()
        }
        updateButtons()
    }

    @objc private func speedChanged() {
        // Stays on the steps.
        speedSlider.value = speedPercent
        UserDefaults.standard.set(speedPercent, forKey: DrawingRobotFragment.speedKey)
        showSpeed()
    }

    private func showSpeed() {
        speedLabel.text = "\(Int(speedPercent))%"
        speedSlider.accessibilityValue = speedLabel.text
    }

    private var speedPercent: Float {
        (speedSlider.value / DrawingRobotFragment.speedStep).rounded() * DrawingRobotFragment.speedStep
    }

    private var areaSize: Float { Float(sizeWheel.size) }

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
        // The drawing starts where the robot is now, and the line starts straight ahead of it.
        startPose = StartPose(position: pose.position, orientation: pose.orientation, startHeading: startHeading)
        follower = PathFollower(waypoints: plannedPath, maxSpeed: speedPercent / 100,
                                carSteering: bluetooth.robotInfo.hasPrefix("fRC_CAR:"))
        jumpFilter = JumpFilter()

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
        finishRun()
    }

    @objc private func appWillResignActive() {
        finishRun()
    }

    /// Does nothing when not driving. Without a message it shows the line's length.
    private func finishRun(_ message: String? = nil) {
        guard isRunning else {
            return
        }
        stopDriving()
        if let message = message {
            showStatus(message)
        } else {
            showLineLength()
        }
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
            if trackingLimitedSince != nil {
                trackingLimitedSince = nil
                follower?.resume()
                jumpFilter.resume()
            }
        case .limited:
            // Without a position the robot must not drive, but a fast turn often loses it only briefly.
            send(.stop)
            let since = trackingLimitedSince ?? time
            trackingLimitedSince = since
            if time - since > DrawingRobotFragment.trackingLimitedTimeout {
                finishRun(Strings.pointGoalTrackingLost)
            }
            return
        case .lost:
            finishRun(Strings.pointGoalTrackingLost)
            return
        }

        let (measured, heading) = startPose.relative(position: position, orientation: orientation)
        let robot = jumpFilter.filter(measured, time: time)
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
        case .stuck:
            finishRun(Strings.drawingRobotStuck)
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
        if (error as? ARError)?.code == .cameraUnauthorized {
            askForCamera()
        }
    }

    private func askForCamera() {
        guard presentedViewController == nil else {
            return
        }
        let alert = UIAlertController(title: Strings.important, message: String(format: Strings.allowPermissionMessageFormat, Strings.camera), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.cancel, style: .default))
        alert.addAction(UIAlertAction(title: String(format: Strings.allowButtonFormat, Strings.camera), style: .cancel) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        present(alert, animated: true)
    }
}
