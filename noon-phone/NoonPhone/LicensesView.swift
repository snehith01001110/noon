import NoonPhoneKit
import SwiftUI

/// The open-source components in this app with their license texts, from Licenses.json
/// (scripts/generate-notices.py writes it).
struct LicensesView: View {
    /// Shown beside Licenses; Apple asks for it inside the app.
    static let privacyPolicy = URL(string: "https://thenoonlight.com/privacy/")!

    @State private var list: LicenseList?

    var body: some View {
        List {
            Section {
                ForEach(list?.components ?? [], id: \.self) { component in
                    NavigationLink {
                        LicenseText(component: component, texts: component.texts.compactMap { list?.texts[$0] })
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(component.name)
                            Text("\(component.version) · \(component.license)").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Noon is open source under the Apache License 2.0. It includes these components.").textCase(nil)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
        .task { list = await LicenseList.load() }
    }
}

private struct LicenseText: View {
    let component: LicenseList.Component
    let texts: [String]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(texts, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LicenseList: Decodable, Sendable {
    struct Component: Decodable, Hashable, Sendable {
        let name, version, license: String
        /// Indexes into `texts`: many components share one text.
        let texts: [Int]
    }
    let components: [Component]
    let texts: [String]

    @concurrent static func load() async -> LicenseList? {
        guard let url = Bundle.main.url(forResource: "Licenses", withExtension: "json"), let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(LicenseList.self, from: data)
    }
}
