import LocalAuthentication
import NoonPhoneKit
import SwiftUI

struct PrivacyView: View {
    @Environment(PhoneNotifications.self) private var notifications
    @Environment(PhoneLock.self) private var lock

    private var method: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        default: "Device Passcode"
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Require \(method)", isOn: Binding(get: { lock.settings.requireUnlock }, set: { on in
                    Task { await lock.setRequireUnlock(on) }
                }))
            } footer: {
                Text("Unlock Noon each time you open it or return from another app. You can also use your device passcode.")
            }
            Section {
                Toggle("Hide names", isOn: Binding(get: { lock.settings.hideNames }, set: { hide in
                    if lock.setHideNames(hide) { notifications.previewsChanged(hideNames: hide) }
                }))
            } footer: {
                Text("Show only agent counts and activity on the Lock Screen and Dynamic Island. Alerts use generic wording. Turning this on clears previous Noon notifications.")
            }
            Section {} footer: {
                Text("Noon always hides your screen in the app switcher.")
            }
            if let problem = lock.problem {
                Text(problem).foregroundStyle(Theme.waiting)
            }
        }
        .disabled(lock.busy)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Privacy Mode")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LockedView: View {
    @Environment(PhoneLock.self) private var lock

    var body: some View {
        VStack(spacing: 18) {
            if lock.settings.requireUnlock || lock.problem != nil {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(Theme.accent)
                Text("Noon is locked").font(.title2.bold())
                if let problem = lock.problem {
                    Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Button("Unlock Noon") { Task { await lock.unlock() } }
                    .disabled(lock.busy).buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                ProgressView()
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }
}
