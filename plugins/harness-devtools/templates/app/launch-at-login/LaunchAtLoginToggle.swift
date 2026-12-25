#if os(macOS)
import SwiftUI

/// The switch for the app's settings window.
struct LaunchAtLoginToggle: View {
    @State private var loginItem = LoginItem()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("登入時自動開啟", isOn: $loginItem.isOn)
                .disabled(!loginItem.isInstalled)
            if !loginItem.isInstalled {
                Text("把這個 App 移到「應用程式」資料夾後才能設定。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if loginItem.needsApproval {
                Button("到系統設定允許…", action: loginItem.openSystemSettings)
            }
            if let message = loginItem.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        // The user may be coming back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }
}
#endif
