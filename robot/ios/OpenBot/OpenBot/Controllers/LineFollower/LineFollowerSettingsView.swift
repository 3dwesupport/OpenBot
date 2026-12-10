import DropDown
import UIKit

/// Line Follower panel, laid out like the Autopilot one: swipe down to hide, up to show.
final class LineFollowerSettingsView: UIView, UIGestureRecognizerDelegate {
    private static let margin: CGFloat = 20
    private static let buttonSize: CGFloat = 60
    private static let controlBarHeight: CGFloat = 92

    var onBluetooth: (() -> Void)?
    var onCamera: (() -> Void)?
    var onStart: (() -> Void)?
    var onPause: (() -> Void)?
    var onStop: (() -> Void)?
    var onShowMask: ((Bool) -> Void)?
    var onCustomColour: (() -> Void)?
    var onReset: (() -> Void)?
    /// Called after every change of the settings, which the screen keeps and applies.
    var onChange: (() -> Void)?
    /// Bottom constraint set by the screen; swipes move it.
    var bottomConstraint: NSLayoutConstraint?

    private let settings: LineFollowerSettings
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let bluetoothButton = UIButton(type: .custom)
    private let cameraButton = UIButton(type: .custom)
    private let colourButton = UIButton(type: .system)
    private let colourList = DropDown()
    private let speedValue = LineFollowerSettingsView.makeLabel()
    private let resolutionValue = LineFollowerSettingsView.makeLabel(alignment: .right)
    private let advancedStack = UIStackView()
    private let signalLabel = LineFollowerSettingsView.makeLabel()
    private let sensitivityLabel = LineFollowerSettingsView.makeLabel()
    private let sensitivitySlider = UISlider()
    private let startButton = LineFollowerSettingsView.makeSquareButton("play.fill")
    private let pauseButton = LineFollowerSettingsView.makeSquareButton("pause.fill")
    private let stopButton = LineFollowerSettingsView.makeSquareButton("stop.fill")
    private let controlInfo = LineFollowerSettingsView.makeLabel(size: 13.5)
    private let speedInfo = LineFollowerSettingsView.makeLabel(size: 13.5, alignment: .right)
    private var sliders: [SettingSlider] = []

    init(settings: LineFollowerSettings) {
        self.settings = settings
        super.init(frame: .zero)
        backgroundColor = Colors.freeRoamButtonsColor
        layer.cornerRadius = 15
        addSwipes()
        let bar = makeBar()
        let header = makeHeader()
        let controlBar = makeControlBar()
        for view in [bar, header, scrollView, controlBar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        layoutContent(bar: bar, header: header, controlBar: controlBar)
        buildContent()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Updates from the screen

    func setRunning(_ running: Bool) {
        LineFollowerSettingsView.setEnabled(startButton, !running)
        LineFollowerSettingsView.setEnabled(pauseButton, running)
        // Switching camera mid-drive would stop the robot, so only when stopped.
        cameraButton.isEnabled = !running
        cameraButton.alpha = running ? 0.4 : 1
    }

    func setBluetoothConnected(_ connected: Bool) {
        bluetoothButton.setImage(connected ? Images.bluetoothConnected_v2 : Images.bluetoothDisconnected_v2, for: .normal)
    }

    func setTiming(speed: String, resolution: String) {
        speedValue.text = speed
        resolutionValue.text = resolution
    }

    func setSignal(_ text: String) {
        signalLabel.text = text
    }

    func setControlInfo(_ text: String) {
        controlInfo.text = text
    }

    func setSpeedInfo(_ text: String) {
        speedInfo.text = text
    }

    /// Shows the current settings again, after they were changed from outside.
    func refresh() {
        for slider in sliders { slider.refresh() }
        sensitivitySlider.value = Float(settings.sensitivity)
        sensitivityLabel.text = String(format: Strings.lineFollowerSensitivity, settings.sensitivity)
        refreshColourButton()
    }

    // MARK: - Swipe

    private func addSwipes() {
        for direction in [UISwipeGestureRecognizer.Direction.down, .up] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = direction
            swipe.delegate = self
            addGestureRecognizer(swipe)
        }
    }

    // Same distances as the other screens' panels.
    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
        bottomConstraint?.constant = gesture.direction == .down ? width - adapted(dimensionSize: 50, to: .height) + 5 : 5
        UIView.animate(withDuration: 0.25) { self.superview?.layoutIfNeeded() }
    }

    // Swipes still work over the scrolling settings.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: - Layout

    private func layoutContent(bar: UIView, header: UIView, controlBar: UIView) {
        let margin = LineFollowerSettingsView.margin
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.widthAnchor.constraint(equalToConstant: adapted(dimensionSize: 50, to: .height)),
            bar.heightAnchor.constraint(equalToConstant: 5),
            header.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: controlBar.topAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -margin),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -margin * 2),
            controlBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            // Same height above the edge as the other screens, in portrait and landscape.
            controlBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
    }

    private func makeBar() -> UIView {
        let bar = UIView()
        bar.backgroundColor = Colors.title
        bar.layer.cornerRadius = 2
        return bar
    }

    // Bluetooth and camera on the right, like the top row on Android.
    private func makeHeader() -> UIStackView {
        for (button, action) in [(bluetoothButton, #selector(bluetoothTapped)), (cameraButton, #selector(cameraTapped))] {
            button.imageView?.contentMode = .scaleAspectFit
            button.addTarget(self, action: action, for: .touchUpInside)
            button.widthAnchor.constraint(equalToConstant: 40).isActive = true
            button.heightAnchor.constraint(equalToConstant: 40).isActive = true
        }
        cameraButton.setImage(Images.frontCamera, for: .normal)
        setBluetoothConnected(isBluetoothConnected)
        let row = UIStackView(arrangedSubviews: [UIView(), bluetoothButton, cameraButton])
        row.spacing = 16
        row.alignment = .center
        return row
    }

    // Own row under Steering, like Android.
    private func makeColourRow() -> UIStackView {
        let title = LineFollowerSettingsView.makeLabel()
        title.text = Strings.lineFollowerLineColour
        title.setContentHuggingPriority(.required, for: .horizontal)
        colourButton.contentHorizontalAlignment = .leading
        colourButton.addTarget(self, action: #selector(colourTapped), for: .touchUpInside)
        setupColourList()
        let row = UIStackView(arrangedSubviews: [title, colourButton])
        row.spacing = 16
        row.alignment = .center
        return row
    }

    private func buildContent() {
        addSlider(to: stack, min: 0.2, max: 2, steps: 18, get: { [settings] in settings.steeringGain },
                  set: { [settings] in settings.steeringGain = $0 }, title: Strings.lineFollowerSteering)
        stack.addArrangedSubview(makeColourRow())
        stack.addArrangedSubview(makeTimingRow())
        stack.addArrangedSubview(makeToggleRow())
        buildAdvanced()
        stack.addArrangedSubview(advancedStack)
    }

    private func makeTimingRow() -> UIStackView {
        let speed = LineFollowerSettingsView.makeLabel()
        speed.text = Strings.speed
        let input = LineFollowerSettingsView.makeLabel()
        input.text = Strings.input
        speedValue.text = "*** fps"
        resolutionValue.text = "***"
        let left = UIStackView(arrangedSubviews: [speed, speedValue])
        left.spacing = 8
        speed.setContentHuggingPriority(.required, for: .horizontal)
        let right = UIStackView(arrangedSubviews: [input, resolutionValue])
        right.spacing = 8
        input.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [left, right])
        row.distribution = .fillEqually
        row.spacing = 16
        return row
    }

    private func makeToggleRow() -> UIStackView {
        let mask = makeSwitch(Strings.lineFollowerShowMask, action: #selector(maskChanged))
        let advanced = makeSwitch(Strings.lineFollowerAdvanced, action: #selector(advancedChanged))
        let row = UIStackView(arrangedSubviews: [mask, advanced])
        row.distribution = .fillEqually
        row.spacing = 12
        return row
    }

    private func makeSwitch(_ title: String, action: Selector) -> UIStackView {
        let toggle = UISwitch()
        toggle.onTintColor = Colors.title
        toggle.addTarget(self, action: action, for: .valueChanged)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        let label = LineFollowerSettingsView.makeLabel(size: 15)
        label.text = title
        label.numberOfLines = 2
        let row = UIStackView(arrangedSubviews: [toggle, label])
        row.spacing = 8
        row.alignment = .center
        return row
    }

    private func buildAdvanced() {
        advancedStack.axis = .vertical
        advancedStack.spacing = 8
        advancedStack.isHidden = true
        advancedStack.addArrangedSubview(signalLabel)
        advancedStack.addArrangedSubview(sensitivityLabel)
        sensitivitySlider.minimumValue = 0
        sensitivitySlider.maximumValue = 100
        sensitivitySlider.tintColor = Colors.title
        sensitivitySlider.addTarget(self, action: #selector(sensitivityChanged), for: .valueChanged)
        advancedStack.addArrangedSubview(sensitivitySlider)
        addSlider(to: advancedStack, min: 0.1, max: 1, steps: 18, get: { [settings] in settings.maxCorrection },
                  set: { [settings] in settings.maxCorrection = $0 }, title: Strings.lineFollowerMaxCorrection)
        addSlider(to: advancedStack, min: -1, max: 0.5, steps: 30, get: { [settings] in settings.minSpeed },
                  set: { [settings] in settings.minSpeed = Swift.min($0, settings.maxSpeed) }, title: Strings.lineFollowerMinSpeed)
        addSlider(to: advancedStack, min: 0, max: 1, steps: 50, get: { [settings] in settings.kD },
                  set: { [settings] in settings.kD = $0 }, title: Strings.lineFollowerDamping)
        let reset = UIButton(type: .system)
        reset.setTitle(Strings.lineFollowerResetDefaults, for: .normal)
        reset.contentHorizontalAlignment = .leading
        reset.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
        advancedStack.addArrangedSubview(reset)
    }

    // Same sizes and gaps as the Controller / Drive Mode / Speed bar of the other screens.
    private func makeControlBar() -> UIView {
        let bar = UIView()
        bar.widthAnchor.constraint(equalToConstant: width).isActive = true
        bar.heightAnchor.constraint(equalToConstant: LineFollowerSettingsView.controlBarHeight).isActive = true
        let items: [(UIButton, String, Selector, CGFloat)] = [
            (startButton, Strings.lineFollowerStart, #selector(startTapped), width / 2 - 110),
            (pauseButton, Strings.lineFollowerPause, #selector(pauseTapped), width / 2 - 30),
            (stopButton, Strings.lineFollowerStop, #selector(stopTapped), width / 2 + 50)
        ]
        for (button, title, action, leading) in items {
            button.addTarget(self, action: action, for: .touchUpInside)
            let label = LineFollowerSettingsView.makeLabel(size: 13.5, alignment: .center)
            label.font = .boldSystemFont(ofSize: 13.5)
            label.text = title
            for view in [button, label] {
                view.translatesAutoresizingMaskIntoConstraints = false
                bar.addSubview(view)
            }
            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: bar.topAnchor),
                button.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: leading),
                label.topAnchor.constraint(equalTo: bar.topAnchor, constant: 62),
                label.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                label.widthAnchor.constraint(equalToConstant: 76)
            ])
        }
        controlInfo.text = "xxx,xxx"
        speedInfo.text = "---,--- rpm"
        for label in [controlInfo, speedInfo] {
            label.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(label)
            label.centerYAnchor.constraint(equalTo: startButton.centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            controlInfo.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 13),
            controlInfo.trailingAnchor.constraint(lessThanOrEqualTo: startButton.leadingAnchor, constant: -4),
            speedInfo.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            speedInfo.leadingAnchor.constraint(greaterThanOrEqualTo: stopButton.trailingAnchor, constant: 4)
        ])
        return bar
    }

    // MARK: - Colour

    private func refreshColourButton() {
        var configuration = UIButton.Configuration.plain()
        configuration.title = LineFollowerSettingsView.name(of: settings.preset)
        configuration.baseForegroundColor = Colors.border
        configuration.imagePadding = 8
        configuration.contentInsets = .zero
        if settings.preset == .custom { configuration.image = customDot() }
        colourButton.configuration = configuration
    }

    // Same DropDown list as Model and Object on the Autopilot and Object Tracking panels.
    private func setupColourList() {
        colourList.anchorView = colourButton
        colourList.dataSource = ColorPreset.allCases.map { LineFollowerSettingsView.name(of: $0) }
        // White list like Android's colour spinner; dark in dark mode.
        colourList.backgroundColor = .systemBackground
        colourList.textColor = .label
        colourList.width = 150
        colourList.selectionAction = { [weak self] index, _ in self?.choose(ColorPreset.allCases[index]) }
    }

    @objc private func colourTapped() {
        // Opens under the name, or above it when there is no room below.
        colourList.bottomOffset = CGPoint(x: 0, y: colourButton.bounds.height)
        // Ticks the colour in use, also after Custom was cancelled.
        colourList.selectRow(at: ColorPreset.allCases.firstIndex(of: settings.preset))
        colourList.show()
    }

    private func choose(_ preset: ColorPreset) {
        // Custom again reopens the colour pop-up.
        if preset == .custom {
            onCustomColour?()
        } else if preset != settings.preset {
            settings.preset = preset
            refreshColourButton()
            onChange?()
        }
    }

    // Thin grey ring so a white circle still shows.
    private func customDot() -> UIImage {
        let size = CGSize(width: 14, height: 14)
        let color = UIColor(red: CGFloat(settings.red) / 255, green: CGFloat(settings.green) / 255, blue: CGFloat(settings.blue) / 255, alpha: 1)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            color.setFill()
            UIColor.gray.setStroke()
            let dot = UIBezierPath(ovalIn: rect)
            dot.fill()
            dot.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    private static func name(of preset: ColorPreset) -> String {
        switch preset {
        case .black: return Strings.lineFollowerColourBlack
        case .white: return Strings.lineFollowerColourWhite
        case .red: return Strings.lineFollowerColourRed
        case .green: return Strings.lineFollowerColourGreen
        case .blue: return Strings.lineFollowerColourBlue
        case .yellow: return Strings.lineFollowerColourYellow
        case .custom: return Strings.lineFollowerColourCustom
        }
    }

    // MARK: - Sliders

    private func addSlider(to container: UIStackView, min: Double, max: Double, steps: Int,
                           get: @escaping () -> Double, set: @escaping (Double) -> Void, title: String) {
        let slider = SettingSlider(min: min, max: max, steps: steps, title: title, get: get, set: set)
        slider.onChange = { [weak self] in self?.onChange?() }
        sliders.append(slider)
        container.addArrangedSubview(slider.label)
        container.addArrangedSubview(slider.control)
    }

    @objc private func sensitivityChanged() {
        settings.sensitivity = Int(sensitivitySlider.value.rounded())
        sensitivityLabel.text = String(format: Strings.lineFollowerSensitivity, settings.sensitivity)
        onChange?()
    }

    // MARK: - Actions

    @objc private func bluetoothTapped() { onBluetooth?() }
    @objc private func cameraTapped() { onCamera?() }
    @objc private func startTapped() { onStart?() }
    @objc private func pauseTapped() { onPause?() }
    @objc private func stopTapped() { onStop?() }
    @objc private func resetTapped() { onReset?() }

    @objc private func maskChanged(_ sender: UISwitch) {
        onShowMask?(sender.isOn)
    }

    @objc private func advancedChanged(_ sender: UISwitch) {
        advancedStack.isHidden = !sender.isOn
    }

    // MARK: - Factories

    private static func makeLabel(size: CGFloat = 17, alignment: NSTextAlignment = .natural) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: size)
        label.textColor = Colors.border
        label.textAlignment = alignment
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }

    // 60 pt square like the Controller / Drive Mode / Speed buttons.
    private static func makeSquareButton(_ symbol: String) -> UIButton {
        let button = UIButton(type: .custom)
        let icon = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26))
        button.setImage(icon, for: .normal)
        button.tintColor = .white
        button.backgroundColor = Colors.title
        button.layer.cornerRadius = 3
        button.widthAnchor.constraint(equalToConstant: buttonSize).isActive = true
        button.heightAnchor.constraint(equalToConstant: buttonSize).isActive = true
        return button
    }

    // Disabled buttons use the same dim blue as the other screens.
    private static func setEnabled(_ button: UIButton, _ enabled: Bool) {
        button.isEnabled = enabled
        button.backgroundColor = enabled ? Colors.title : Colors.titleDeactivated
    }
}

/// A labelled slider over a value range; changes apply live.
private final class SettingSlider: NSObject {
    let label = UILabel()
    let control = UISlider()
    var onChange: (() -> Void)?

    private let min: Double
    private let max: Double
    private let steps: Int
    private let title: String
    private let get: () -> Double
    private let set: (Double) -> Void

    init(min: Double, max: Double, steps: Int, title: String, get: @escaping () -> Double, set: @escaping (Double) -> Void) {
        self.min = min
        self.max = max
        self.steps = steps
        self.title = title
        self.get = get
        self.set = set
        super.init()
        label.font = .systemFont(ofSize: 17)
        label.textColor = Colors.border
        control.minimumValue = 0
        control.maximumValue = Float(steps)
        control.tintColor = Colors.title
        control.addTarget(self, action: #selector(changed), for: .valueChanged)
        refresh()
    }

    func refresh() {
        let value = get()
        control.value = Float(((value - min) / (max - min) * Double(steps)).rounded())
        label.text = String(format: title, value)
    }

    @objc private func changed() {
        let progress = Int(control.value.rounded())
        set(min + (max - min) * Double(progress) / Double(steps))
        refresh()
        onChange?()
    }
}
