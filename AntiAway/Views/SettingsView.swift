import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var updateService: UpdateService
    @State private var automaticallyChecksForUpdates: Bool

    init(appState: AppState, updateService: UpdateService) {
        self.appState = appState
        self.updateService = updateService
        _automaticallyChecksForUpdates = State(
            initialValue: updateService.automaticallyChecksForUpdates
        )
    }

    var body: some View {
        Form {
            Section("Activity") {
                Toggle("Stay active", isOn: Binding(
                    get: { appState.isEnabled },
                    set: { appState.setEnabled($0) }
                ))
                .disabled(appState.scheduleEnabled)
                Picker("Activity interval", selection: $appState.interval) {
                    ForEach(ActivityInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                Text("AntiAway posts a mouse-moved event at the pointer’s current location. It never clicks, types, or moves the pointer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Daily schedule") {
                Toggle("Use schedule", isOn: Binding(
                    get: { appState.scheduleEnabled },
                    set: { appState.setScheduleEnabled($0) }
                ))

                DatePicker(
                    "Start",
                    selection: Binding(
                        get: { appState.scheduleStartTime },
                        set: { appState.setScheduleStartTime($0) }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .disabled(!appState.scheduleEnabled)

                DatePicker(
                    "End",
                    selection: Binding(
                        get: { appState.scheduleEndTime },
                        set: { appState.setScheduleEndTime($0) }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .disabled(!appState.scheduleEnabled)

                Text(appState.scheduleEnabled
                     ? "\(appState.scheduleStatusDescription). Overnight ranges are supported. Equal times mean all day."
                     : "Enable this to start and stop AntiAway automatically every day.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Launch AntiAway at login", isOn: Binding(
                    get: { appState.loginItemEnabled },
                    set: { appState.setLoginItemEnabled($0) }
                ))
            }

            Section("Appearance") {
                Toggle("Show AntiAway in the Dock", isOn: $appState.showDockIcon)
                Text("AntiAway starts as a menu-bar-only app. Enable this only if you want a Dock icon and a regular app window presence.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Show welcome screen") { appState.showOnboarding() }
            }

            Section("Permission") {
                LabeledContent("Accessibility") {
                    Text(appState.accessibilityGranted ? "Allowed" : "Not allowed")
                        .foregroundStyle(appState.accessibilityGranted ? .green : .orange)
                }
                Button("Refresh permission") { appState.refreshPermission() }
                if !appState.accessibilityGranted {
                    Button("Open Accessibility Settings") {
                        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            Section("Updates") {
                Toggle("Automatically check for updates", isOn: $automaticallyChecksForUpdates)
                    .onChange(of: automaticallyChecksForUpdates) { _, enabled in
                        updateService.setAutomaticallyChecksForUpdates(enabled)
                    }

                Button("Check for Updates…") {
                    updateService.checkForUpdates()
                }
                .disabled(!updateService.canCheckForUpdates)

                LabeledContent("Installed version", value: installedVersion)
            }

            Section("Application") {
                Button("Quit AntiAway", role: .destructive) {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 560)
        .padding()
        .background(SettingsWindowConfiguration(isUpdating: updateService.updateSessionInProgress))
    }

    private var installedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }
}

// Access only the Settings window, even when the menu bar panel is key.
struct SettingsWindowConfiguration: NSViewRepresentable {
    let isUpdating: Bool

    func makeNSView(context: Context) -> WindowAnchor {
        WindowAnchor()
    }

    func updateNSView(_ view: WindowAnchor, context: Context) {
        view.isUpdating = isUpdating
    }

    final class WindowAnchor: NSView {
        var isUpdating = false {
            didSet {
                if oldValue != isUpdating { updateLevel() }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
            guard let window else { return }
            // SwiftUI can reset the scene's Space behavior after attaching the view.
            center.addObserver(self, selector: #selector(windowDidUpdate(_:)),
                               name: NSWindow.didUpdateNotification, object: window)
            configureSpaces()
            window.hidesOnDeactivate = false
            updateLevel()
        }

        @objc private func windowDidUpdate(_ notification: Notification) {
            configureSpaces()
        }

        private func configureSpaces() {
            let spaces: NSWindow.CollectionBehavior = [
                .canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary
            ]
            guard let window, window.collectionBehavior != spaces else { return }
            window.collectionBehavior = spaces
        }

        private func updateLevel() {
            // Let Sparkle display its own windows above Settings.
            window?.level = isUpdating ? .normal : .floating
        }
    }
}
