import AppKit

// One copy at a time: a second one hands over to the first and leaves.
guard SingleInstance.claim() else { exit(0) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// No Dock icon: the app lives in the menu bar and its own window.
app.setActivationPolicy(.accessory)
app.run()
