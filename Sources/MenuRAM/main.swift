import AppKit

// AppKit otherwise indexes window titles for Spotlight, pulling in ~0.5 MB of Spotlight and Siri frameworks.
UserDefaults.standard.register(defaults: ["NSEnableWindowTabIndexing": false])

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
