import DropDown
import UIKit

/// Line Follower settings panel: swipe down to hide, up to show.
final class LineFollowerSettingsView: UIView, UIGestureRecognizerDelegate {
    private static let margin: CGFloat = 12
    private static let rowHeight: CGFloat = 42
    private static let headerHeight: CGFloat = 48

    var onBluetooth: (() -> Void)?
    var onCamera: (() -> Void)?
    var onStart: (() -> Void)?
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
    private let autoSwitch = UISwitch()
    private let resetButton = UIButton(type: .system)
    private let bluetoothButton = UIButton(type: .custom)
    private let cameraButton = UIButton(type: .custom)
    private let maskBox = UIButton(type: .system)
    private let colourButton = UIButton(type: .system)
    private let colourBar = UIView()
    private let colourList = DropDown()
    private let speedValue = LineFollowerSettingsView.makeValue()
    private let resolutionValue = LineFollowerSettingsView.makeValue()
    private let latencyValue = LineFollowerSettingsView.makeValue()
    private let coverageValue = LineFollowerSettingsView.makeValue()
    private var steppers: [SettingStepper] = []

    init(settings: LineFollowerSettings) {
        self.settings = settings
        super.init(frame: .zero)
        backgroundColor = Colors.freeRoamButtonsColor
        layer.cornerRadius = 15
        addSwipes()
        let bar = makeBar()
        let header = makeHeader()
        for view in [bar, header, scrollView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        layoutContent(bar: bar, header: header)
        buildContent()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Updates from the screen

    /// Also flips back when the robot stops by itself or cannot start.
    func setRunning(_ running: Bool) {
        autoSwitch.setOn(running, animated: true)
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

    func setSignal(latency: String, coverage: String) {
        latencyValue.text = latency
        coverageValue.text = coverage
    }

    /// Shows the current settings again, after they were changed from outside.
    func refresh() {
        for stepper in steppers { stepper.refresh() }
        refreshColour()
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

    private func layoutContent(bar: UIView, header: UIView) {
        let margin = LineFollowerSettingsView.margin
        stack.axis = .vertical
        // Rows share the panel height equally, so no empty space is left at the bottom.
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.widthAnchor.constraint(equalToConstant: adapted(dimensionSize: 50, to: .height)),
            bar.heightAnchor.constraint(equalToConstant: 5),
            header.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            // In line with the names and the stepper boxes below, which sit 8 pt inside the rows.
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin + 8),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(margin + 8)),
            header.heightAnchor.constraint(equalToConstant: LineFollowerSettingsView.headerHeight),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -margin),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -margin * 2),
            stack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor)
        ])
    }

    private func makeBar() -> UIView {
        let bar = UIView()
        bar.backgroundColor = Colors.title
        bar.layer.cornerRadius = 2
        return bar
    }

    private func makeHeader() -> UIStackView {
        let auto = LineFollowerSettingsView.makeLabel()
        auto.text = Strings.autoMode
        autoSwitch.onTintColor = Colors.title
        autoSwitch.addTarget(self, action: #selector(autoChanged), for: .valueChanged)
        autoSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        resetButton.setImage(UIImage(systemName: "arrow.counterclockwise"), for: .normal)
        resetButton.tintColor = .label
        resetButton.accessibilityLabel = Strings.lineFollowerResetDefaults
        resetButton.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
        for (button, action) in [(bluetoothButton, #selector(bluetoothTapped)), (cameraButton, #selector(cameraTapped))] {
            button.imageView?.contentMode = .scaleAspectFit
            button.addTarget(self, action: action, for: .touchUpInside)
        }
        cameraButton.setImage(Images.frontCamera, for: .normal)
        setBluetoothConnected(isBluetoothConnected)
        for button in [resetButton, bluetoothButton, cameraButton] {
            button.widthAnchor.constraint(equalToConstant: 40).isActive = true
            button.heightAnchor.constraint(equalToConstant: 40).isActive = true
        }
        let row = UIStackView(arrangedSubviews: [auto, autoSwitch, UIView(), resetButton, bluetoothButton, cameraButton])
        row.spacing = 8
        row.alignment = .center
        row.setCustomSpacing(20, after: auto)
        row.setCustomSpacing(16, after: bluetoothButton)
        return row
    }

    private func buildContent() {
        let steering = makeStepper(title: Strings.lineFollowerSteering, min: 0.2, max: 2, steps: 18,
                                   get: { [settings] in settings.steeringGain },
                                   set: { [settings] in settings.steeringGain = $0 },
                                   format: { String(format: "%.1fx", $0) })
        let maxCorrection = makeStepper(title: Strings.lineFollowerMaxCorrection, min: 0.1, max: 1, steps: 18,
                                        get: { [settings] in settings.maxCorrection },
                                        set: { [settings] in settings.maxCorrection = $0 },
                                        format: { String(format: "%.2f", $0) })
        let sensitivity = makeStepper(title: Strings.lineFollowerSensitivity, min: 0, max: 100, steps: 20,
                                      get: { [settings] in Double(settings.sensitivity) },
                                      set: { [settings] in settings.sensitivity = Int($0.rounded()) },
                                      format: { String(format: "%d", Int($0.rounded())) })
        let damping = makeStepper(title: Strings.lineFollowerDamping, min: 0, max: 1, steps: 50,
                                  get: { [settings] in settings.kD },
                                  set: { [settings] in settings.kD = $0 },
                                  format: { String(format: "%.2f", $0) })
        let minSpeed = makeStepper(title: Strings.lineFollowerMinSpeed, min: -1, max: 0.5, steps: 30,
                                   get: { [settings] in settings.minSpeed },
                                   set: { [settings] in settings.minSpeed = Swift.min($0, settings.maxSpeed) },
                                   format: { String(format: "%.2f", $0) })

        speedValue.text = "*** fps"
        resolutionValue.text = "***"
        stack.addArrangedSubview(makeRow([steering, makeMaskBox()]))
        stack.addArrangedSubview(makeColourRow())
        stack.addArrangedSubview(makeRow([LineFollowerSettingsView.makeName(Strings.speed), speedValue,
                                          LineFollowerSettingsView.makeName(Strings.lineFollowerResolution), resolutionValue]))
        stack.addArrangedSubview(makeRow([LineFollowerSettingsView.makeName(Strings.lineFollowerLatency), latencyValue,
                                          LineFollowerSettingsView.makeName(Strings.lineFollowerCoverage), coverageValue]))
        stack.addArrangedSubview(makeRow([maxCorrection, sensitivity]))
        stack.addArrangedSubview(makeRow([damping, minSpeed]))
    }

    private func makeRow(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.distribution = .fillEqually
        row.alignment = .fill
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: LineFollowerSettingsView.rowHeight).isActive = true
        return row
    }

    private func makeStepper(title: String, min: Double, max: Double, steps: Int,
                             get: @escaping () -> Double, set: @escaping (Double) -> Void,
                             format: @escaping (Double) -> String) -> SettingStepper {
        let stepper = SettingStepper(title: title, min: min, max: max, steps: steps, get: get, set: set, format: format)
        stepper.onChange = { [weak self] in self?.onChange?() }
        steppers.append(stepper)
        return stepper
    }

    private func makeMaskBox() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = Strings.lineFollowerShowMask
        configuration.imagePadding = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 0)
        configuration.baseForegroundColor = Colors.border
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = .systemFont(ofSize: 17)
            return attributes
        }
        maskBox.configuration = configuration
        maskBox.contentHorizontalAlignment = .leading
        maskBox.configurationUpdateHandler = { button in
            var updated = button.configuration
            updated?.image = UIImage(systemName: button.isSelected ? "checkmark.square.fill" : "square")
            button.configuration = updated
        }
        maskBox.addTarget(self, action: #selector(maskTapped), for: .touchUpInside)
        return maskBox
    }

    private func makeColourRow() -> UIStackView {
        let title = LineFollowerSettingsView.makeName(Strings.lineFollowerLineColour)
        colourButton.contentHorizontalAlignment = .leading
        colourButton.addTarget(self, action: #selector(colourTapped), for: .touchUpInside)
        setupColourList()
        colourBar.layer.cornerRadius = 4
        colourBar.translatesAutoresizingMaskIntoConstraints = false
        let barSlot = UIView()
        barSlot.addSubview(colourBar)
        NSLayoutConstraint.activate([
            colourBar.leadingAnchor.constraint(equalTo: barSlot.leadingAnchor, constant: 8),
            colourBar.trailingAnchor.constraint(equalTo: barSlot.trailingAnchor, constant: -8),
            colourBar.centerYAnchor.constraint(equalTo: barSlot.centerYAnchor),
            colourBar.heightAnchor.constraint(equalToConstant: 16)
        ])
        let row = UIStackView(arrangedSubviews: [title, colourButton, barSlot])
        row.alignment = .fill
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: LineFollowerSettingsView.rowHeight).isActive = true
        title.widthAnchor.constraint(equalTo: colourButton.widthAnchor).isActive = true
        barSlot.widthAnchor.constraint(equalTo: title.widthAnchor, multiplier: 2).isActive = true
        return row
    }

    // MARK: - Colour

    private func refreshColour() {
        var configuration = UIButton.Configuration.plain()
        configuration.title = LineFollowerSettingsView.name(of: settings.preset)
        configuration.baseForegroundColor = Colors.border
        configuration.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 6
        configuration.contentInsets = .zero
        colourButton.configuration = configuration
        colourBar.backgroundColor = displayColour(settings.preset)
    }

    private func displayColour(_ preset: ColorPreset) -> UIColor {
        switch preset {
        case .white: return .white
        case .red: return .red
        case .green: return UIColor(red: 0, green: 160.0 / 255, blue: 0, alpha: 1)
        case .blue: return .blue
        case .yellow: return .yellow
        case .custom:
            return UIColor(red: CGFloat(settings.red) / 255, green: CGFloat(settings.green) / 255,
                           blue: CGFloat(settings.blue) / 255, alpha: 1)
        case .black: return .black
        }
    }

    // Same DropDown list as Model and Object on the Autopilot and Object Tracking panels.
    private func setupColourList() {
        colourList.anchorView = colourButton
        colourList.dataSource = ColorPreset.allCases.map { LineFollowerSettingsView.name(of: $0) }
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
            refreshColour()
            onChange?()
        }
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

    // MARK: - Actions

    @objc private func bluetoothTapped() { onBluetooth?() }
    @objc private func cameraTapped() { onCamera?() }
    @objc private func resetTapped() { onReset?() }

    @objc private func autoChanged(_ sender: UISwitch) {
        if sender.isOn { onStart?() } else { onStop?() }
    }

    @objc private func maskTapped() {
        maskBox.isSelected.toggle()
        onShowMask?(maskBox.isSelected)
    }

    // MARK: - Factories

    private static func makeLabel(size: CGFloat = 17, alignment: NSTextAlignment = .natural) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: size)
        label.textColor = Colors.border
        label.textAlignment = alignment
        return label
    }

    private static func makeName(_ text: String) -> UILabel {
        let label = PaddedLabel()
        label.font = .systemFont(ofSize: 17)
        label.textColor = Colors.border
        label.numberOfLines = 2
        label.text = text
        return label
    }

    private static func makeValue() -> UILabel {
        makeLabel(alignment: .center)
    }
}

private final class PaddedLabel: UILabel {
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)))
    }
}

/// Name and a - value + box; changes apply live.
private final class SettingStepper: UIView {
    var onChange: (() -> Void)?

    private let min: Double
    private let max: Double
    private let steps: Int
    private let get: () -> Double
    private let set: (Double) -> Void
    private let format: (Double) -> String
    private let valueLabel = UILabel()

    init(title: String, min: Double, max: Double, steps: Int, get: @escaping () -> Double,
         set: @escaping (Double) -> Void, format: @escaping (Double) -> String) {
        self.min = min
        self.max = max
        self.steps = steps
        self.get = get
        self.set = set
        self.format = format
        super.init(frame: .zero)
        build(title)
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        valueLabel.text = format(get())
    }

    private func build(_ title: String) {
        let name = PaddedLabel()
        name.font = .systemFont(ofSize: 17)
        name.textColor = Colors.border
        name.numberOfLines = 1
        name.text = title

        let minus = makeButton(Images.minus, #selector(minusTapped))
        let plus = makeButton(Images.plus, #selector(plusTapped))
        valueLabel.font = .systemFont(ofSize: 17)
        valueLabel.textColor = Colors.border
        valueLabel.textAlignment = .center

        let box = UIStackView(arrangedSubviews: [minus, valueLabel, plus])
        box.translatesAutoresizingMaskIntoConstraints = false
        // Small icons leave the room to the value.
        minus.widthAnchor.constraint(equalToConstant: 18).isActive = true
        plus.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let slot = UIView()
        slot.addSubview(box)
        NSLayoutConstraint.activate([
            box.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
            box.heightAnchor.constraint(equalToConstant: 34),
            box.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: slot.trailingAnchor, constant: -8)
        ])

        let row = UIStackView(arrangedSubviews: [name, slot])
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    private func makeButton(_ image: UIImage?, _ action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(image, for: .normal)
        button.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 11), forImageIn: .normal)
        button.tintColor = Colors.border
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func step(_ delta: Int) {
        let position = Swift.max(0, Swift.min(steps, Int(((get() - min) / (max - min) * Double(steps)).rounded()) + delta))
        set(min + (max - min) * Double(position) / Double(steps))
        refresh()
        onChange?()
    }

    @objc private func minusTapped() { step(-1) }
    @objc private func plusTapped() { step(1) }
}
