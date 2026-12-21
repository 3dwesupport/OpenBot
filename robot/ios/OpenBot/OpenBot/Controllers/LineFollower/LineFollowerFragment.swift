import AVFoundation
import CoreMotion
import UIKit

/// Line Follower: follows a coloured line seen by the camera and drives the robot along it.
class LineFollowerFragment: CameraController {
    private static let uiUpdateIntervalMs: Int64 = 500
    private static let maskUpdateIntervalMs: Int64 = 200
    private static let watchdogInterval: TimeInterval = 0.1
    // Stop is sent again on this many watchdog ticks (0.3 s).
    private static let stopRepeatTicks = 3
    private static let lowFpsStopMs: Int64 = 1000
    // Calm speed on straights (about 60% motor power).
    private static let baseSpeed = 0.3
    // Controller drive input above this takes over.
    private static let manualOverrideMin: Float = 0.05
    // Commands are real motor power: no Slow / Normal / Fast scaling.
    private static let motorScale = SpeedMode.FAST.rawValue
    // Robot type unknown: ask the board again after this long.
    private static let typeRequestIntervalMs: Int64 = 2000

    private let bluetooth = bluetoothDataController.shared
    private let gameController = GameController.shared
    private let webSocketMsgHandler = WebSocketMessageHandler()
    private let overlay = LineOverlayView()
    private let maskPreview = UIImageView()
    private var panel: LineFollowerSettingsView!
    private var settings = LineFollowerSettings()

    // Drive state: the controller, limiter and last command change under driveLock.
    private let driveLock = NSLock()
    private let controller = LineFollowerController(steering: LineSteering())
    private let limiter = MotorCommandLimiter()
    private let stallBoost = StallBoost()
    private var lastCommand = LineFollowerController.stop
    // Watchdog ticks left that repeat the stop, in case a Bluetooth write was dropped.
    private var stopRepeats = 0
    private var lowFpsSinceMs: Int64 = 0
    // Motor power limits of the connected robot type; default until the board answers.
    private var robotProfile = MotorPower.defaultProfile
    // Main thread only.
    private var lastTypeRequestMs: Int64 = 0

    // Processing queue state.
    private let processingQueue = DispatchQueue(label: "openbot.linefollower.processingqueue")
    private let streamQueue = DispatchQueue(label: "openbot.linefollower.streamqueue")
    private let pipeline = LineFramePipeline()
    private let timing = LineFollowerTiming()
    private var lastMaskMs: Int64 = 0
    private var lastUiUpdateMs: Int64 = 0

    // Read from more than one thread, under stateLock.
    private let stateLock = NSLock()
    private var frameBusy = false
    private var processedMs: Int64 = 0
    private var maskShown = false

    private let phoneMotion = PhoneMotion()
    private let motionManager = CMMotionManager()
    private var watchdog: Timer?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        createCameraView()
        loadSettings()
        setupOverlay()
        setupPanel()
        setupNavigationBarItem()
        observeNotifications()
        updateStateUi()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startMotionUpdates()
        panel.setBluetoothConnected(isBluetoothConnected)
        watchdog?.invalidate()
        // Common mode: the safety checks keep running while the settings are scrolled.
        let timer = Timer(timeInterval: LineFollowerFragment.watchdogInterval, repeats: true) { [weak self] _ in
            self?.checkWatchdog()
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    // Safety: no motor command survives leaving the screen.
    override func viewWillDisappear(_ animated: Bool) {
        watchdog?.invalidate()
        watchdog = nil
        motionManager.stopDeviceMotionUpdates()
        stopOnLeave()
        super.viewWillDisappear(animated)
    }

    // Like Android onPause: leaving the screen or the app always stops the motors.
    private func stopOnLeave() {
        if controller.state.isRunning {
            stopRobot(.paused)
        } else {
            driveLock.lock()
            sendStop()
            driveLock.unlock()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { stopSession() }
    }

    // Full-screen picture like the other screens; the panel floats over it.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        overlay.frame = view.bounds
        overlay.statusInsets = view.safeAreaInsets
        // Left of the panel in landscape, where it covers the right side.
        let freeWidth = view.bounds.width > view.bounds.height ? view.bounds.width - width : view.bounds.width
        maskPreview.frame = CGRect(x: freeWidth - 168, y: view.safeAreaInsets.top + 8, width: 160, height: 90)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Setup

    private func loadSettings() {
        settings = preferencesManager.getLineFollowerSettings()
        // No speed slider: speed follows the line ahead.
        settings.baseSpeed = LineFollowerFragment.baseSpeed
        pushSettings()
    }

    private func setupOverlay() {
        view.addSubview(overlay)
        maskPreview.backgroundColor = .black
        maskPreview.contentMode = .scaleAspectFit
        maskPreview.isHidden = true
        view.addSubview(maskPreview)
    }

    private func setupPanel() {
        panel = LineFollowerSettingsView(settings: settings)
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        // Same size and place as the Autopilot panel.
        let bottom = panel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 5)
        NSLayoutConstraint.activate([
            panel.widthAnchor.constraint(equalToConstant: width),
            panel.heightAnchor.constraint(equalToConstant: width),
            panel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            bottom
        ])
        panel.bottomConstraint = bottom
        panel.onChange = { [weak self] in self?.pushSettings() }
        panel.onStart = { [weak self] in self?.startRobot() }
        panel.onStop = { [weak self] in self?.stopRobot(.user) }
        panel.onBluetooth = { [weak self] in self?.openBluetoothSettings() }
        panel.onCamera = { [weak self] in self?.switchCameraView() }
        panel.onShowMask = { [weak self] shown in self?.showMask(shown) }
        panel.onCustomColour = { [weak self] in self?.showColourDialog() }
        panel.onReset = { [weak self] in self?.resetAdvanced() }
    }

    private func setupNavigationBarItem() {
        guard let icon = UIImage(named: "back")?.withRenderingMode(.alwaysOriginal) else { return }
        navigationItem.leftBarButtonItem = UIBarButtonItem(image: icon, title: Strings.LineFollower, target: self,
                                                           action: #selector(back(sender:)), titleColor: Colors.navigationColor ?? .white)
    }

    private func observeNotifications() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(bluetoothChanged), name: .bluetoothConnected, object: nil)
        center.addObserver(self, selector: #selector(bluetoothChanged), name: .bluetoothDisconnected, object: nil)
        center.addObserver(self, selector: #selector(updateDataFromControllerApp), name: .updateStringFromControllerApp, object: nil)
        center.addObserver(self, selector: #selector(updateLightsCommandFromControllerApp), name: .updateLightsCommandFromControllerApp, object: nil)
        center.addObserver(self, selector: #selector(toggleRun), name: .toggleNetworks, object: nil)
        center.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    // Home, app switcher or closing the app.
    @objc private func appWillResignActive() {
        stopOnLeave()
    }

    // MARK: - Settings

    private func pushSettings() {
        settings.clampSteering()
        let active = settings.copy()
        pipeline.apply(active)
        driveLock.lock()
        controller.applySettings(active)
        driveLock.unlock()
        // Every change is kept at once; no Save button.
        preferencesManager.setLineFollowerSettings(settings)
    }

    // Also resets values with no control on screen.
    private func resetAdvanced() {
        let defaults = LineFollowerSettings()
        settings.kAngle = defaults.kAngle
        settings.kPos = defaults.kPos
        settings.kD = defaults.kD
        settings.baseSpeed = LineFollowerFragment.baseSpeed
        settings.steeringGain = defaults.steeringGain
        settings.maxCorrection = defaults.maxCorrection
        settings.minSpeed = defaults.minSpeed
        settings.maxSpeed = defaults.maxSpeed
        settings.maxFps = defaults.maxFps
        settings.minContourArea = defaults.minContourArea
        settings.roiCentersPct = defaults.roiCentersPct
        settings.roiHeightPct = defaults.roiHeightPct
        settings.sensitivity = defaults.sensitivity
        panel.refresh()
        pushSettings()
    }

    private func showMask(_ shown: Bool) {
        stateLock.lock()
        maskShown = shown
        stateLock.unlock()
        maskPreview.isHidden = !shown
    }

    private func showColourDialog() {
        let dialog = LineColorDialog { [weak self] red, green, blue in
            guard let self = self else { return }
            self.settings.setCustomRgb(red, green, blue)
            self.settings.preset = .custom
            self.panel.refresh()
            self.pushSettings()
        }
        present(dialog, animated: true)
    }

    // MARK: - Start and stop

    private func startRobot() {
        if !isBluetoothConnected {
            showMessage(Strings.lineFollowerConnectFirst)
            // Puts the Auto Mode switch back off.
            updateStateUi()
            return
        }
        driveLock.lock()
        limiter.reset()
        limiter.setIntervalMs(MotorCommandLimiter.bluetoothIntervalMs)
        let started = controller.start()
        lowFpsSinceMs = 0
        driveLock.unlock()
        if !started { showMessage(Strings.lineFollowerCameraNotReady) }
        updateStateUi()
    }

    // Override leaves the motors to the controller.
    private func stopRobot(_ reason: LineFollowerState.StopReason) {
        driveLock.lock()
        controller.stop(reason)
        if reason != .manualOverride { sendStop() }
        driveLock.unlock()
        if reason == .user { pipeline.requestTrackerReset() }
        updateStateUi()
    }

    @objc private func toggleRun() {
        DispatchQueue.main.async {
            if self.controller.state.isRunning { self.stopRobot(.user) } else { self.startRobot() }
        }
    }

    private func checkWatchdog() {
        updateRobotProfile()
        driveLock.lock()
        let stopped = controller.check(nowMs: LineFollowerFragment.nowMs(), lastFrameMs: lastProcessedMs, connected: isBluetoothConnected)
        if stopped {
            sendStop()
        } else if stopRepeats > 0 && !controller.state.isRunning {
            stopRepeats -= 1
            bluetooth.sendData(payload: "c0,0\n")
        }
        driveLock.unlock()
        if stopped { updateStateUi() }
    }

    // MARK: - Motors

    // Main thread (Bluetooth replies arrive there). The type is only known once the board
    // answers its `f` request, so ask again until it does, like Android's MotorDriver.
    private func updateRobotProfile() {
        guard isBluetoothConnected else { return }
        if let type = MotorPower.robotType(fromInfo: bluetooth.robotInfo) {
            let profile = MotorPower.forRobot(type)
            driveLock.lock()
            robotProfile = profile
            driveLock.unlock()
            return
        }
        let now = LineFollowerFragment.nowMs()
        if now - lastTypeRequestMs < LineFollowerFragment.typeRequestIntervalMs { return }
        lastTypeRequestMs = now
        bluetooth.sendData(payload: "f\n")
    }

    // Caller holds driveLock.
    private func sendStop() {
        limiter.reset()
        stallBoost.reset()
        // Same path as drive commands; the robot only accepts write-without-response.
        bluetooth.sendData(payload: "c0,0\n")
        stopRepeats = LineFollowerFragment.stopRepeatTicks
        lastCommand = LineFollowerController.stop
    }

    // Caller holds driveLock.
    private func sendMotor(_ control: Control) {
        let left = Int((max(-1, min(1, control.getLeft())) * LineFollowerFragment.motorScale).rounded())
        let right = Int((max(-1, min(1, control.getRight())) * LineFollowerFragment.motorScale).rounded())
        bluetooth.sendData(payload: "c\(left),\(right)\n")
        stopRepeats = 0
    }

    // MARK: - Camera frames

    // Small pictures like Android's 320x180 analysis size: less to copy and shrink every frame.
    override func preferredSessionPreset() -> AVCaptureSession.Preset {
        .iFrame960x540
    }

    // Keeps adjusting while the robot drives into shadows or light, like Android's camera.
    override func configureCaptureDevice(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
        } catch {
            return
        }
        if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
        device.unlockForConfiguration()
    }

    override func didSwitchCamera(to device: AVCaptureDevice) {
        // Back to the small picture after a front camera that needed a larger one.
        let preset = sessionPreset(for: device)
        if captureSession.sessionPreset != preset && captureSession.canSetSessionPreset(preset) {
            captureSession.sessionPreset = preset
        }
        configureCaptureDevice(device)
    }

    override func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if webRTCClient != nil {
            streamQueue.async { webRTCClient.captureCurrentFrame(sampleBuffer: sampleBuffer) }
        }
        // Frames that arrive while one is processed are dropped.
        if !beginFrame() { return }
        let sensorMs = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds * 1000
        // The camera in use, not the saved choice: without a front camera the back one is used.
        let front = (connection.inputPorts.first?.input as? AVCaptureDeviceInput)?.device.position == .front
        processingQueue.async { [weak self] in
            self?.processFrame(pixelBuffer, sensorMs: sensorMs, front: front)
            self?.endFrame()
        }
    }

    private func beginFrame() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if frameBusy { return false }
        frameBusy = true
        return true
    }

    private func endFrame() {
        stateLock.lock()
        frameBusy = false
        stateLock.unlock()
    }

    private func processFrame(_ pixelBuffer: CVPixelBuffer, sensorMs: Double, front: Bool) {
        let start = LineFollowerFragment.nowMs()
        // Skip frames above the max rate to save battery.
        let minIntervalMs = Int64(1000 / max(1, pipeline.maxFps) - 3)
        if start - lastProcessedMs < minIntervalMs { return }
        let wantMask = isMaskShown && start - lastMaskMs >= LineFollowerFragment.maskUpdateIntervalMs
        if wantMask { lastMaskMs = start }
        let tilt = phoneMotion.tiltDeg(frontCamera: front)
        guard let frame = pipeline.process(pixelBuffer, tiltDeg: tilt, nowMs: start, includeMask: wantMask) else { return }
        controller.onCameraReady()
        drive(frame, nowMs: start, cameraDelayMs: Double(start) - sensorMs)
        lastProcessedMs = start
        publish(frame, startMs: start, front: front)
    }

    // MARK: - Drive loop

    private func drive(_ frame: LineFramePipeline.Frame, nowMs: Int64, cameraDelayMs: Double) {
        let fps = timing.fps > 0 ? timing.fps : SpeedLimiter.minScaleFps
        let scale = SpeedLimiter.scale(fps: fps, latencyMs: timing.latencyMs)
        driveLock.lock()
        let before = controller.state
        checkLowFps(running: before.isRunning, scale: scale, nowMs: nowMs)
        // Driving but the picture did not move: add power.
        let driving = before.isRunning && !LineFollowerFragment.isStill(lastCommand)
        let boost = stallBoost.update(driving: driving, motion: frame.motion, nowMs: nowMs)
        controller.setHeading(phoneMotion.headingDeg)
        let next = controller.onFrame(frame.result, speedScale: scale, nowMs: nowMs)
        let after = controller.state
        sendDrive(next, before: before, after: after, boost: boost, nowMs: nowMs, cameraDelayMs: cameraDelayMs)
        driveLock.unlock()
        if before != after { DispatchQueue.main.async { [weak self] in self?.updateStateUi() } }
    }

    // Caller holds driveLock.
    private func checkLowFps(running: Bool, scale: Double, nowMs: Int64) {
        if running && scale == 0 {
            if lowFpsSinceMs == 0 {
                lowFpsSinceMs = nowMs
            } else if nowMs - lowFpsSinceMs >= LineFollowerFragment.lowFpsStopMs {
                controller.stop(.lowFps)
            }
        } else {
            lowFpsSinceMs = 0
        }
    }

    // Caller holds driveLock.
    private func sendDrive(_ next: Control, before: LineFollowerState, after: LineFollowerState, boost: Double, nowMs: Int64, cameraDelayMs: Double) {
        // Lift weak commands so wheels turn; spins use fixed power.
        let spinning = controller.isSpinning
        let extra = spinning ? max(boost, MotorPower.spinRamp(controller.spinMs(nowMs: nowMs), profile: robotProfile)) : boost
        let command = MotorPower.compensate(next, multiplier: Int(LineFollowerFragment.motorScale), boost: extra, spin: spinning,
                                            profile: robotProfile)
        // Spinning moves the line far; drop old positions.
        if (after == .pivoting || after == .cornerTurn) && before != after { pipeline.requestTrackerReset() }
        if after.isRunning {
            if limiter.shouldSend(left: command.getLeft(), right: command.getRight(), nowMs: nowMs) {
                sendMotor(command)
                lastCommand = command
                timing.recordLatency(cameraDelayMs: cameraDelayMs, processingMs: Double(LineFollowerFragment.nowMs() - nowMs))
            }
        } else if before.isRunning {
            sendStop()
        }
    }

    private static func isStill(_ control: Control) -> Bool {
        control.getLeft() == 0 && control.getRight() == 0
    }

    // MARK: - Screen updates

    private func publish(_ frame: LineFramePipeline.Frame, startMs: Int64, front: Bool) {
        timing.recordFrame(startMs: startMs)
        let statusLine = infoText(frame: frame)
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isViewLoaded else { return }
            if let mask = frame.mask { self.maskPreview.image = mask }
            self.updateOverlay(frame, front: front)
            if let info = statusLine { self.showInfo(info) }
        }
    }

    // Timing, signal and wheel command text, at most every 500 ms.
    private func infoText(frame: LineFramePipeline.Frame) -> (speed: String, resolution: String, latency: String, coverage: String)? {
        let now = LineFollowerFragment.nowMs()
        if now - lastUiUpdateMs < LineFollowerFragment.uiUpdateIntervalMs { return nil }
        lastUiUpdateMs = now
        return (String(format: "%.0f fps", timing.fps),
                "\(frame.width)x\(frame.height)",
                String(format: "%.0f ms", timing.latencyMs),
                String(format: "%.0f%%", frame.coverage * 100))
    }

    private func showInfo(_ info: (speed: String, resolution: String, latency: String, coverage: String)) {
        panel.setTiming(speed: info.speed, resolution: info.resolution)
        panel.setSignal(latency: info.latency, coverage: info.coverage)
    }

    private func updateOverlay(_ frame: LineFramePipeline.Frame, front: Bool) {
        let state = controller.state
        var status = stateText(state)
        if frame.result.detected {
            status += String(format: "  %+.0f%%  %+.0f°  %.1f", frame.result.positionPct, frame.result.angleDeg, frame.result.confidence)
        }
        let mapper = PreviewMapper(viewWidth: Int(overlay.bounds.width), viewHeight: Int(overlay.bounds.height),
                                   imageWidth: frame.width, imageHeight: frame.height, fitStart: false, mirrored: front, fill: true)
        overlay.update(result: frame.result, mapper: mapper, imageWidth: frame.width, roiTop: frame.roiTop,
                       roiBottom: frame.roiBottom, status: status, statusColor: LineFollowerFragment.stateColor(state))
    }

    private func updateStateUi() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isViewLoaded else { return }
            self.panel.setRunning(self.controller.state.isRunning)
        }
    }

    // State name, plus why it stopped; shown on the camera view.
    private func stateText(_ state: LineFollowerState) -> String {
        var text = LineFollowerFragment.stateLabel(state)
        let reason = controller.stopReason
        if (state == .stopped || state == .error) && reason != .none {
            text += " · " + LineFollowerFragment.reasonLabel(reason)
        }
        return text
    }

    private static func stateLabel(_ state: LineFollowerState) -> String {
        switch state {
        case .ready: return Strings.lineFollowerStateReady
        case .tracking: return Strings.lineFollowerStateTracking
        case .lineLost: return Strings.lineFollowerStateLineLost
        case .pivoting: return Strings.lineFollowerStatePivoting
        case .cornerTurn: return Strings.lineFollowerStateCorner
        case .recovering: return Strings.lineFollowerStateRecovering
        case .stopped: return Strings.lineFollowerStateStopped
        case .error: return Strings.lineFollowerStateError
        case .idle: return Strings.lineFollowerStateIdle
        }
    }

    private static func reasonLabel(_ reason: LineFollowerState.StopReason) -> String {
        switch reason {
        case .paused: return Strings.lineFollowerReasonPaused
        case .lineEnded: return Strings.lineFollowerReasonLineEnded
        case .cameraStalled: return Strings.lineFollowerReasonCamera
        case .connectionLost: return Strings.lineFollowerReasonConnection
        case .lowFps: return Strings.lineFollowerReasonLowFps
        case .manualOverride: return Strings.lineFollowerReasonManual
        case .error: return Strings.lineFollowerReasonError
        case .none, .user: return Strings.lineFollowerReasonUser
        }
    }

    private static func stateColor(_ state: LineFollowerState) -> UIColor {
        switch state {
        case .tracking: return UIColor(red: 46.0 / 255, green: 125.0 / 255, blue: 50.0 / 255, alpha: 200.0 / 255)
        case .recovering, .lineLost, .pivoting, .cornerTurn:
            return UIColor(red: 239.0 / 255, green: 108.0 / 255, blue: 0, alpha: 200.0 / 255)
        case .error: return UIColor(red: 198.0 / 255, green: 40.0 / 255, blue: 40.0 / 255, alpha: 200.0 / 255)
        default: return UIColor(red: 69.0 / 255, green: 90.0 / 255, blue: 100.0 / 255, alpha: 200.0 / 255)
        }
    }

    private func showMessage(_ text: String) {
        let label = ToastLabel()
        label.text = text
        label.textColor = .white
        label.backgroundColor = UIColor(white: 0, alpha: 0.75)
        label.font = .systemFont(ofSize: 14)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.textInsets = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32)
        ])
        UIView.animate(withDuration: 0.3, delay: 2, options: [], animations: { label.alpha = 0 }) { _ in label.removeFromSuperview() }
    }

    // MARK: - Phone motion

    // Gravity and gyro for the camera tilt and the robot heading.
    private func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 0.02
        motionManager.startDeviceMotionUpdates(to: OperationQueue()) { [phoneMotion] motion, _ in
            guard let motion = motion else { return }
            // Core Motion gravity points down; PhoneMotion expects the Android sensor, which points up.
            phoneMotion.onGravity(Float(-motion.gravity.x), Float(-motion.gravity.y), Float(-motion.gravity.z))
            phoneMotion.onGyro(Float(motion.rotationRate.x), Float(motion.rotationRate.y), Float(motion.rotationRate.z),
                               timestampNs: Int64(motion.timestamp * 1e9))
        }
    }

    // MARK: - Controller app

    /// Drive commands from the controller app; moving the sticks while the robot follows takes over.
    @objc private func updateDataFromControllerApp(_ notification: Notification) {
        if gameController.selectedControlMode == ControlMode.GAMEPAD { return }
        guard let command = notification.object as? String else { return }
        let right = Float(Double(command.slice(from: "r:", to: ", ") ?? "0.0") ?? 0.0)
        let left = Float(Double(command.slice(from: "l:", to: "}}") ?? "0.0") ?? 0.0)
        let moving = abs(left) > LineFollowerFragment.manualOverrideMin || abs(right) > LineFollowerFragment.manualOverrideMin
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.controller.state.isRunning {
                if !moving { return }
                self.stopRobot(.manualOverride)
            }
            self.gameController.sendControlFromPhoneController(control: Control(left: left, right: right))
        }
    }

    /// Light, speed and network buttons of the controller app.
    @objc private func updateLightsCommandFromControllerApp(_ notification: Notification) {
        if gameController.selectedControlMode == ControlMode.GAMEPAD { return }
        guard let command = notification.object as? String else { return }
        let name = command
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: "command:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "INDICATOR_LEFT": webSocketMsgHandler.indicatorLeft()
        case "INDICATOR_RIGHT": webSocketMsgHandler.indicatorRight()
        case "INDICATOR_STOP": webSocketMsgHandler.cancelIndicator()
        case "SPEED_DOWN": webSocketMsgHandler.speedDown()
        case "SPEED_UP": webSocketMsgHandler.speedUp()
        case "DRIVE_MODE": webSocketMsgHandler.driveMode()
        case "NETWORK": toggleRun()
        default: break
        }
    }

    // MARK: - Navigation and notifications

    private func openBluetoothSettings() {
        guard let next = storyboard?.instantiateViewController(withIdentifier: Strings.bluetoothScreen) else { return }
        navigationController?.pushViewController(next, animated: true)
    }

    @objc private func back(sender: UIBarButtonItem) {
        navigationController?.popViewController(animated: true)
    }

    @objc private func bluetoothChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.panel.setBluetoothConnected(isBluetoothConnected)
        }
    }

    // MARK: - Shared state

    private var lastProcessedMs: Int64 {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return processedMs
        }
        set {
            stateLock.lock()
            processedMs = newValue
            stateLock.unlock()
        }
    }

    private var isMaskShown: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return maskShown
    }

    private static func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000)
    }
}
