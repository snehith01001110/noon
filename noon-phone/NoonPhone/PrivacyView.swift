import NoonPhoneKit
import SwiftUI

struct PrivacyView: View {
    @Environment(PhoneNotifications.self) private var notifications
    @State private var settings = try? PhonePrivacy.load()
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                Toggle("Hide names", isOn: Binding(get: { settings?.hideNames ?? true }, set: setPreviews))
                    .disabled(settings == nil)
            } footer: {
                Text("Show only agent counts and activity on the Lock Screen and Dynamic Island. Alerts use generic wording. Turning this on clears previous Noon notifications.")
            }
            Section {} footer: {
                Text("Noon always hides your screen in the app switcher.")
            }
            if failed || settings == nil {
                Text("Couldn’t access privacy settings. Try opening this page again.").foregroundStyle(Theme.waiting)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Privacy Mode")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func setPreviews(_ hide: Bool) {
        guard var updated = settings else { return }
        updated.hideNames = hide
        do {
            try updated.save()
            settings = updated
            failed = false
            notifications.previewsChanged(hideNames: hide)
        } catch { failed = true }
    }
}
