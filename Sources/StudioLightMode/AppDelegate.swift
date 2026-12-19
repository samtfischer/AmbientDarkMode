import AppKit
import Combine
import ServiceManagement
import Sparkle
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?
    static var sharedModel: AppModel?
    private static let panelSize = NSSize(width: 390, height: 540)

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var detachedWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var keyMonitor: Any?
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    static func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        shared?.updaterController.checkForUpdates(nil)
    }

    static var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Failed to update launch at login: \(error.localizedDescription)")
        }
    }

    static var automaticallyUpdates: Bool {
        get {
            guard let updater = shared?.updaterController.updater else {
                return true
            }
            return updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
        }
        set {
            guard let updater = shared?.updaterController.updater else {
                return
            }
            updater.automaticallyChecksForUpdates = newValue
            updater.automaticallyDownloadsUpdates = newValue
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSApp.setActivationPolicy(.accessory)
        _ = updaterController
        installUndoRedoKeyMonitor()

        guard let model = Self.sharedModel else {
            return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let hostingController = NSHostingController(rootView: ContentView(model: model))
        hostingController.title = "Ambient Dark Mode"
        popover.contentViewController = hostingController
        popover.contentSize = Self.panelSize

        self.popover = popover
        updateStatusItemVisibility(hidden: model.hideMenuBarIcon, model: model)

        Publishers.CombineLatest(model.$currentLevel, model.$darkThreshold)
            .receive(on: RunLoop.main)
            .sink { [weak self] currentLevel, darkThreshold in
                guard let button = self?.statusItem?.button else { return }
                button.image = self?.makeStatusImage(currentLevel: currentLevel, darkThreshold: darkThreshold)
                button.image?.isTemplate = true
            }
            .store(in: &cancellables)

        model.$hideMenuBarIcon
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] hidden in
                guard let self, let model = Self.sharedModel else { return }
                self.updateStatusItemVisibility(hidden: hidden, model: model)
                if hidden {
                    self.showStandaloneWindow()
                }
            }
            .store(in: &cancellables)
    }

    private func installUndoRedoKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let key = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }

            if flags == .command && key == "z" {
                Self.sharedModel?.undo()
                return nil
            }

            if (flags == .command && key == "y") || (flags == [.command, .shift] && key == "z") {
                Self.sharedModel?.redo()
                return nil
            }

            return event
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Self.sharedModel?.hideMenuBarIcon == true {
            showStandaloneWindow()
            return true
        }

        return false
    }

    func popoverShouldDetach(_ popover: NSPopover) -> Bool {
        true
    }

    func detachableWindow(for popover: NSPopover) -> NSWindow? {
        guard let model = Self.sharedModel else {
            return nil
        }

        if let detachedWindow {
            return detachedWindow
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Ambient Dark Mode"
        window.isReleasedWhenClosed = false
        window.setContentSize(Self.panelSize)
        window.minSize = Self.panelSize
        window.delegate = self
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace]
        window.contentViewController = NSHostingController(rootView: ContentView(model: model))
        window.center()

        detachedWindow = window
        return window
    }

    func popoverDidDetach(_ popover: NSPopover) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window == detachedWindow else {
            return
        }

        detachedWindow = nil
    }

    @objc
    private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else {
            return
        }

        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func makeStatusImage(currentLevel: Double?, darkThreshold: Double) -> NSImage? {
        let systemName: String
        if let currentLevel {
            systemName = currentLevel <= darkThreshold ? "moon.stars.fill" : "sun.max.fill"
        } else {
            systemName = "circle.lefthalf.filled"
        }

        return NSImage(systemSymbolName: systemName, accessibilityDescription: "Ambient Dark Mode")
    }

    private func updateStatusItemVisibility(hidden: Bool, model: AppModel) {
        if hidden {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
            return
        }

        if statusItem == nil {
            let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = statusItem.button {
                button.action = #selector(togglePopover(_:))
                button.target = self
            }
            self.statusItem = statusItem
        }

        statusItem?.button?.image = makeStatusImage(currentLevel: model.currentLevel, darkThreshold: model.darkThreshold)
        statusItem?.button?.image?.isTemplate = true
    }

    private func showStandaloneWindow() {
        if popover?.isShown == true {
            popover?.close()
        }

        guard let popover else {
            return
        }

        let window = detachableWindow(for: popover)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
