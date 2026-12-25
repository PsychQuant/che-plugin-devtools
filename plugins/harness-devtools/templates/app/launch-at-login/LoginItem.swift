#if os(macOS)
import AppKit
import Observation
import ServiceManagement

/// Launch at login. The system's status is the only source of truth: nothing is stored here, because
/// the user can change it in System Settings at any time.
@MainActor
@Observable
final class LoginItem {
    private(set) var status: SMAppService.Status
    private(set) var errorMessage: String?

    /// Registering from Downloads or a build folder would register that path, so the switch works only
    /// in a copy inside an Applications folder.
    let isInstalled: Bool

    @ObservationIgnored private let service: SMAppService

    init(service: SMAppService = SMAppService.mainApp, bundleURL: URL = Bundle.main.bundleURL) {
        self.service = service
        status = service.status
        isInstalled = Self.isInApplicationsFolder(bundleURL)
    }

    /// Setting it asks the system; afterwards it shows what the system says, also when that failed.
    var isOn: Bool {
        get { status == .enabled }
        set {
            errorMessage = nil
            do {
                if newValue { try service.register() } else { try service.unregister() }
            } catch {
                errorMessage = error.localizedDescription
            }
            refresh()
        }
    }

    var needsApproval: Bool { status == .requiresApproval }

    func refresh() { status = service.status }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    private static func isInApplicationsFolder(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        var folders = ["/Applications/"]
        // In the app sandbox, Foundation's home directory is the app's container, not the user's folder.
        if let user = getpwuid(getuid()) { folders.append(String(cString: user.pointee.pw_dir) + "/Applications/") }
        return folders.contains { path.hasPrefix($0) }
    }
}
#endif
