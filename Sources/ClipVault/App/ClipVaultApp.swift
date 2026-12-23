import AppKit

/// ClipVault is a menu bar app: it starts as an accessory (no Dock icon) and the
/// coordinator switches to a regular activation policy if the user asks for one.
@main
enum ClipVaultApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        // The delegate is referenced weakly by NSApplication; keep it alive for the run.
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
