import AppKit

MainActor.assumeIsolated {
    if SingleInstance.handOverToEarlierCopy() { exit(0) }
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    withExtendedLifetime(delegate) {
        NSApplication.shared.run()
    }
}
