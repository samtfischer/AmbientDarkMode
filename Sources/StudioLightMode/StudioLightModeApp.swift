import SwiftUI

@main
struct StudioLightModeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel()

    init() {
        AppDelegate.sharedModel = model
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var automaticallyUpdates = AppDelegate.automaticallyUpdates
    @State private var launchAtLogin = AppDelegate.launchAtLogin

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("Enable monitoring", isOn: $model.monitoringEnabled)
                Toggle("Hide menu bar icon", isOn: $model.hideMenuBarIcon)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { newValue in
                        AppDelegate.setLaunchAtLogin(newValue)
                        launchAtLogin = AppDelegate.launchAtLogin
                    }

                Group {
                    infoRow(title: "Raw reading", value: model.currentRawDescription)
                    infoRow(title: "Source", value: model.currentSourceDescription)
                    infoRow(title: "Appearance", value: model.currentAppearanceDescription)
                    infoRow(title: "Decision", value: model.pendingDecisionDescription)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Switch to Dark At \(model.formattedThreshold(model.darkThreshold))")
                    Slider(value: $model.darkThreshold, in: 0...model.rawThresholdSliderUpperBound)

                    Text("Switch to Light At \(model.formattedThreshold(model.lightThreshold))")
                    Slider(value: $model.lightThreshold, in: 0...model.rawThresholdSliderUpperBound)

                    Text("Dwell Time: \(Int(model.dwellSeconds))s")
                    Slider(value: $model.dwellSeconds, in: 2...30, step: 1)

                    Text("Poll Interval: \(model.pollInterval, specifier: "%.1f")s")
                    Slider(value: $model.pollInterval, in: 0.5...10, step: 0.5)
                }

                Button("Set Thresholds Around Raw Reading") {
                    model.setThresholdsFromCurrentLevel()
                }
                .disabled(model.currentRawValue == nil)

                Divider()

                DisclosureGroup("iOS Dark Mode Sync (Email)", isExpanded: $model.showIOSSyncSettings) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Sync iOS Dark Mode via email", isOn: $model.iosEmailSyncEnabled)

                        infoRow(title: "iOS Sync Status", value: model.iosSyncStatus)

                        Picker("Method", selection: $model.iosEmailDeliveryMethod) {
                            ForEach(EmailDeliveryMethod.allCases) { method in
                                Text(method.displayName).tag(method)
                            }
                        }
                        .pickerStyle(.segmented)

                        if model.iosEmailDeliveryMethod == .smtp {
                            labeledField("iCloud Email (From)", prompt: "you@icloud.com", text: $model.iosEmailFrom)
                            labeledField("Recipient Email (optional)", prompt: "Defaults to From email", text: $model.iosEmailTo)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("App-Specific Password (Keychain)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                SecureField("xxxx-xxxx-xxxx-xxxx", text: $model.iosSmtpPassword)
                                    .textFieldStyle(.roundedBorder)
                            }

                            HStack(spacing: 8) {
                                labeledField("SMTP Host", prompt: "smtp.mail.me.com", text: $model.iosSmtpHost)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Port")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    TextField("587", value: $model.iosSmtpPort, format: .number.grouping(.never))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 68)
                                }
                            }

                            labeledField("SMTP Username (optional)", prompt: "Defaults to From email", text: $model.iosSmtpUsername)
                        } else {
                            labeledField("Recipient iCloud Email", prompt: "you@icloud.com", text: $model.iosEmailTo)
                            labeledField("Sender Email (optional)", prompt: "Default Mail account", text: $model.iosEmailFrom)
                        }

                        labeledField("Subject Prefix", prompt: "[AmbientDarkMode]", text: $model.iosSubjectPrefix)

                        let config = model.currentIOSSyncConfig
                        Text("Subjects: \"\(config.subject(forDarkMode: true))\" / \"\(config.subject(forDarkMode: false))\"")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)

                        HStack(spacing: 8) {
                            Button("Test Dark Email") {
                                model.sendTestIOSEmail(darkMode: true)
                            }
                            .disabled(model.isSendingIOSEmail)

                            Button("Test Light Email") {
                                model.sendTestIOSEmail(darkMode: false)
                            }
                            .disabled(model.isSendingIOSEmail)
                        }
                    }
                    .padding(.top, 8)
                }

                Divider()

                Text("Studio Display note: this app reads the display's HID ambient-light sensor directly when that service is available, and only falls back to a proxy signal on hardware that doesn't expose a readable sensor path.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("Automatically check, download, and install updates", isOn: $automaticallyUpdates)
                    .onChange(of: automaticallyUpdates) { newValue in
                        AppDelegate.automaticallyUpdates = newValue
                    }

                HStack(spacing: 8) {
                    Button("Check for Updates…") {
                        AppDelegate.checkForUpdates()
                    }

                    Button("Quit") {
                        NSApplication.shared.terminate(nil)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 390)
    }

    @ViewBuilder
    private func labeledField(_ title: String, prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder
    private func infoRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
