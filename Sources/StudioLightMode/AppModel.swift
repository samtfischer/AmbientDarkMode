import Combine
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var monitoringEnabled: Bool {
        didSet { persist("monitoringEnabled", monitoringEnabled) }
    }
    @Published var hideMenuBarIcon: Bool {
        didSet { persist("hideMenuBarIcon", hideMenuBarIcon) }
    }
    @Published var darkThreshold: Double {
        didSet {
            if darkThreshold > lightThreshold {
                lightThreshold = darkThreshold
            }
            persist("darkThreshold", darkThreshold)
        }
    }
    @Published var lightThreshold: Double {
        didSet {
            if lightThreshold < darkThreshold {
                darkThreshold = lightThreshold
            }
            persist("lightThreshold", lightThreshold)
        }
    }
    @Published var dwellSeconds: Double {
        didSet { persist("dwellSeconds", dwellSeconds) }
    }
    @Published var pollInterval: Double {
        didSet {
            persist("pollInterval", pollInterval)
            restartTimer()
        }
    }

    @Published var iosEmailSyncEnabled: Bool {
        didSet {
            persist("iosEmailSyncEnabled", iosEmailSyncEnabled)
            if !iosEmailSyncEnabled {
                iosSyncStatus = "Disabled"
            } else if iosSyncStatus == "Disabled" {
                iosSyncStatus = "Ready"
            }
        }
    }
    @Published var iosEmailDeliveryMethod: EmailDeliveryMethod {
        didSet { persist("iosEmailDeliveryMethod", iosEmailDeliveryMethod.rawValue) }
    }
    @Published var iosEmailFrom: String {
        didSet { persist("iosEmailFrom", iosEmailFrom) }
    }
    @Published var iosEmailTo: String {
        didSet { persist("iosEmailTo", iosEmailTo) }
    }
    @Published var iosSmtpHost: String {
        didSet { persist("iosSmtpHost", iosSmtpHost) }
    }
    @Published var iosSmtpPort: Int {
        didSet { persist("iosSmtpPort", iosSmtpPort) }
    }
    @Published var iosSmtpUsername: String {
        didSet { persist("iosSmtpUsername", iosSmtpUsername) }
    }
    @Published var iosSmtpPassword: String {
        didSet { KeychainHelper.savePassword(iosSmtpPassword) }
    }
    @Published var iosSubjectPrefix: String {
        didSet { persist("iosSubjectPrefix", iosSubjectPrefix) }
    }

    @Published var showIOSSyncSettings = false
    @Published private(set) var currentLevel: Double?
    @Published private(set) var currentRawValue: Double?
    @Published private(set) var currentRawUnit = ""
    @Published private(set) var currentRawDescription = "Unavailable"
    @Published private(set) var currentSourceDescription = "No sensor source"
    @Published private(set) var currentAppearanceDescription = "Unknown"
    @Published private(set) var pendingDecisionDescription = "Stable"
    @Published private(set) var iosSyncStatus = "Disabled"
    @Published private(set) var isSendingIOSEmail = false

    private let defaults = UserDefaults.standard
    private let appearanceController = AppearanceController()
    private let iosEmailSyncController = IOSEmailSyncController()
    private var timer: Timer?
    private var source: AmbientLightSource?
    private var pendingMode: Bool?
    private var pendingSince: Date?
    private var lastAppliedMode: Bool?

    init() {
        monitoringEnabled = defaults.object(forKey: "monitoringEnabled") as? Bool ?? true
        hideMenuBarIcon = defaults.object(forKey: "hideMenuBarIcon") as? Bool ?? false
        let storedDarkThreshold = defaults.object(forKey: "darkThreshold") as? Double
        let storedLightThreshold = defaults.object(forKey: "lightThreshold") as? Double
        darkThreshold = Self.migrateThreshold(storedDarkThreshold, fallback: 30)
        lightThreshold = Self.migrateThreshold(storedLightThreshold, fallback: 80)
        dwellSeconds = defaults.object(forKey: "dwellSeconds") as? Double ?? 8
        pollInterval = defaults.object(forKey: "pollInterval") as? Double ?? 2

        let syncEnabled = defaults.object(forKey: "iosEmailSyncEnabled") as? Bool ?? false
        iosEmailSyncEnabled = syncEnabled
        let storedMethod = defaults.string(forKey: "iosEmailDeliveryMethod") ?? EmailDeliveryMethod.smtp.rawValue
        iosEmailDeliveryMethod = EmailDeliveryMethod(rawValue: storedMethod) ?? .smtp
        iosEmailFrom = defaults.string(forKey: "iosEmailFrom") ?? ""
        iosEmailTo = defaults.string(forKey: "iosEmailTo") ?? ""
        iosSmtpHost = defaults.string(forKey: "iosSmtpHost") ?? "smtp.mail.me.com"
        let storedPort = defaults.object(forKey: "iosSmtpPort") as? Int ?? 587
        iosSmtpPort = (1...65535).contains(storedPort) ? storedPort : 587
        iosSmtpUsername = defaults.string(forKey: "iosSmtpUsername") ?? ""
        iosSmtpPassword = KeychainHelper.loadPassword()
        iosSubjectPrefix = defaults.string(forKey: "iosSubjectPrefix") ?? "[AmbientDarkMode]"
        iosSyncStatus = syncEnabled ? "Ready" : "Disabled"

        lastAppliedMode = appearanceController.currentDarkMode()
        updateAppearanceDescription()
        setupUndoTracking()
        restartTimer()
        pollSensor()
    }

    func setThresholdsFromCurrentLevel() {
        guard let currentRawValue else { return }
        let unitStep = currentRawUnit == "%" ? 10.0 : max(10.0, currentRawValue * 0.2)
        darkThreshold = max(0, currentRawValue - unitStep)
        lightThreshold = currentRawValue + unitStep
    }

    var rawThresholdSliderUpperBound: Double {
        let candidates = [
            100.0,
            currentRawValue ?? 0,
            darkThreshold,
            lightThreshold,
        ]
        let base = candidates.max() ?? 100

        if currentRawUnit == "%" {
            return 100
        }

        return min(max(200, ceil(base * 1.5 / 10) * 10), 10_000)
    }

    func formattedThreshold(_ value: Double) -> String {
        switch currentRawUnit {
        case "%":
            return String(format: "%.0f%%", value)
        case "":
            return String(format: "%.0f", value)
        default:
            return String(format: "%.1f %@", value, currentRawUnit)
        }
    }

    private func restartTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(pollInterval, 0.5), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollSensor()
            }
        }
    }

    private func pollSensor() {
        guard monitoringEnabled else {
            pendingDecisionDescription = "Monitoring paused"
            return
        }

        if source == nil {
            source = AmbientLightSourceFactory.bestAvailableSource()
        }

        var reading = source?.currentReading()
        if reading == nil {
            source = AmbientLightSourceFactory.bestAvailableSource()
            reading = source?.currentReading()
        }

        guard let reading else {
            currentLevel = nil
            currentRawValue = nil
            currentRawUnit = ""
            currentRawDescription = "Unavailable"
            currentSourceDescription = "No compatible ambient source found"
            pendingDecisionDescription = "Waiting for a sensor source"
            return
        }

        currentLevel = reading.normalizedLevel
        currentRawValue = reading.rawValue
        currentRawUnit = reading.rawUnit
        currentRawDescription = reading.rawDescription
        currentSourceDescription = reading.sourceDescription

        evaluate(rawValue: reading.rawValue)
    }

    private func evaluate(rawValue: Double) {
        let desiredMode: Bool?
        if rawValue <= darkThreshold {
            desiredMode = true
        } else if rawValue >= lightThreshold {
            desiredMode = false
        } else {
            desiredMode = nil
        }

        guard let desiredMode else {
            pendingMode = nil
            pendingSince = nil
            pendingDecisionDescription = "Inside hysteresis window"
            return
        }

        if lastAppliedMode == nil {
            lastAppliedMode = appearanceController.currentDarkMode()
        }

        guard desiredMode != lastAppliedMode else {
            pendingMode = nil
            pendingSince = nil
            pendingDecisionDescription = desiredMode ? "Already dark" : "Already light"
            return
        }

        let now = Date()
        if pendingMode != desiredMode {
            pendingMode = desiredMode
            pendingSince = now
        }

        let elapsed = now.timeIntervalSince(pendingSince ?? now)
        let remaining = max(0, dwellSeconds - elapsed)
        pendingDecisionDescription = desiredMode
            ? String(format: "Dark mode in %.0fs", ceil(remaining))
            : String(format: "Light mode in %.0fs", ceil(remaining))

        guard elapsed >= dwellSeconds else {
            return
        }

        appearanceController.setDarkMode(desiredMode)
        lastAppliedMode = desiredMode
        pendingMode = nil
        pendingSince = nil
        updateAppearanceDescription()
        pendingDecisionDescription = desiredMode ? "Switched to dark" : "Switched to light"

        if iosEmailSyncEnabled {
            triggerIOSEmailSync(darkMode: desiredMode, isTest: false)
        }
    }

    func sendTestIOSEmail(darkMode: Bool) {
        triggerIOSEmailSync(darkMode: darkMode, isTest: true)
    }

    var currentIOSSyncConfig: IOSEmailSyncConfig {
        IOSEmailSyncConfig(
            deliveryMethod: iosEmailDeliveryMethod,
            fromEmail: iosEmailFrom,
            toEmail: iosEmailTo,
            smtpHost: iosSmtpHost,
            smtpPort: iosSmtpPort,
            smtpUsername: iosSmtpUsername,
            smtpPassword: iosSmtpPassword,
            subjectPrefix: iosSubjectPrefix
        )
    }

    private func triggerIOSEmailSync(darkMode: Bool, isTest: Bool) {
        let config = currentIOSSyncConfig
        let label = darkMode ? "Dark" : "Light"
        let prefix = isTest ? "test " : ""
        iosSyncStatus = "Sending \(prefix)\(label) trigger..."
        isSendingIOSEmail = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await iosEmailSyncController.sendTrigger(darkMode: darkMode, config: config)
            isSendingIOSEmail = false

            let timeString = Self.statusTimeFormatter.string(from: Date())
            switch result {
            case .success(let modeLabel):
                iosSyncStatus = "Sent \(prefix)\(modeLabel) email at \(timeString)"
            case .failure(let error):
                iosSyncStatus = "Error: \(error.localizedDescription)"
            }
        }
    }

    private static let statusTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func updateAppearanceDescription() {
        if let lastAppliedMode {
            currentAppearanceDescription = lastAppliedMode ? "Dark" : "Light"
        } else {
            currentAppearanceDescription = "Unknown"
        }
    }

    private func persist(_ key: String, _ value: Any) {
        defaults.set(value, forKey: key)
    }

    private struct SettingsSnapshot: Equatable {
        let monitoringEnabled: Bool
        let hideMenuBarIcon: Bool
        let darkThreshold: Double
        let lightThreshold: Double
        let dwellSeconds: Double
        let pollInterval: Double
        let iosEmailSyncEnabled: Bool
        let iosEmailDeliveryMethod: EmailDeliveryMethod
        let iosEmailFrom: String
        let iosEmailTo: String
        let iosSmtpHost: String
        let iosSmtpPort: Int
        let iosSmtpUsername: String
        let iosSubjectPrefix: String
    }

    private let undoManager = UndoManager()
    private var lastSnapshot: SettingsSnapshot?
    private var isApplyingUndoRedo = false
    private var undoCancellable: AnyCancellable?

    func undo() {
        undoManager.undo()
    }

    func redo() {
        undoManager.redo()
    }

    private func currentSnapshot() -> SettingsSnapshot {
        SettingsSnapshot(
            monitoringEnabled: monitoringEnabled,
            hideMenuBarIcon: hideMenuBarIcon,
            darkThreshold: darkThreshold,
            lightThreshold: lightThreshold,
            dwellSeconds: dwellSeconds,
            pollInterval: pollInterval,
            iosEmailSyncEnabled: iosEmailSyncEnabled,
            iosEmailDeliveryMethod: iosEmailDeliveryMethod,
            iosEmailFrom: iosEmailFrom,
            iosEmailTo: iosEmailTo,
            iosSmtpHost: iosSmtpHost,
            iosSmtpPort: iosSmtpPort,
            iosSmtpUsername: iosSmtpUsername,
            iosSubjectPrefix: iosSubjectPrefix
        )
    }

    private func applySnapshot(_ snapshot: SettingsSnapshot) {
        isApplyingUndoRedo = true
        defer { isApplyingUndoRedo = false }

        monitoringEnabled = snapshot.monitoringEnabled
        hideMenuBarIcon = snapshot.hideMenuBarIcon
        darkThreshold = snapshot.darkThreshold
        lightThreshold = snapshot.lightThreshold
        dwellSeconds = snapshot.dwellSeconds
        pollInterval = snapshot.pollInterval
        iosEmailSyncEnabled = snapshot.iosEmailSyncEnabled
        iosEmailDeliveryMethod = snapshot.iosEmailDeliveryMethod
        iosEmailFrom = snapshot.iosEmailFrom
        iosEmailTo = snapshot.iosEmailTo
        iosSmtpHost = snapshot.iosSmtpHost
        iosSmtpPort = snapshot.iosSmtpPort
        iosSmtpUsername = snapshot.iosSmtpUsername
        iosSubjectPrefix = snapshot.iosSubjectPrefix
        lastSnapshot = snapshot
    }

    private func registerUndo(from oldSnapshot: SettingsSnapshot, to newSnapshot: SettingsSnapshot) {
        undoManager.registerUndo(withTarget: self) { target in
            target.applySnapshot(oldSnapshot)
            target.registerUndo(from: newSnapshot, to: oldSnapshot)
        }
    }

    private func setupUndoTracking() {
        lastSnapshot = currentSnapshot()
        undoCancellable = objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.isApplyingUndoRedo else { return }
                let updated = self.currentSnapshot()
                guard let previous = self.lastSnapshot, updated != previous else { return }
                self.registerUndo(from: previous, to: updated)
                self.lastSnapshot = updated
            }
    }

    private static func migrateThreshold(_ storedValue: Double?, fallback: Double) -> Double {
        guard let storedValue else {
            return fallback
        }

        // Older builds stored thresholds on a 0...1 normalized scale.
        if storedValue <= 1 {
            return fallback
        }

        return storedValue
    }
}
