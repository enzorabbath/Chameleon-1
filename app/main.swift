import AppKit

let application = NSApplication.shared
if CommandLine.arguments.contains("--monitor") {
    // Chameleon Monitor (menu-bar helper)
    let monitor = MonitorController()
    application.delegate = monitor
    application.setActivationPolicy(.accessory)
    application.run()
} else {
    let controller = AppController()
    application.delegate = controller
    application.setActivationPolicy(.regular)
    application.run()
}
