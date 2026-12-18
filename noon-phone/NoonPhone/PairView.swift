import NoonPhoneKit
import SwiftUI
import VisionKit

/// The first screen: how to pair, a scanner, and pasting the link instead.
struct PairView: View {
    @Environment(NoonClient.self) private var client
    @State private var scanning = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "sun.horizon.fill").font(.system(size: 56)).foregroundStyle(Theme.accent)
            VStack(spacing: 10) {
                Text("Noon").font(.largeTitle.weight(.bold))
                Text("See your agents and answer them from your phone.").foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(alignment: .leading, spacing: 12) {
                step(1, "On your Mac, open Noon → Settings → iPhone.")
                step(2, "Click Pair iPhone… to show a code.")
                step(3, "Scan it here, or with the Camera app.")
            }
            .padding(.horizontal, 8)
            Spacer()
            VStack(spacing: 12) {
                Button {
                    problem = nil
                    scanning = true
                } label: {
                    Label("Scan Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!QRScanner.isAvailable)
                Button("Paste Pairing Link") { paste() }
                if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.waiting).multilineTextAlignment(.center) }
                Text("Your iPhone reaches the Mac over SSH. To use it away from the Mac’s network, turn on Tailscale on both.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $scanning) {
            QRScanner { text in
                scanning = false
                accept(text)
            }
            .ignoresSafeArea()
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.accent)
            Text(text)
        }
    }

    private func paste() {
        guard let text = UIPasteboard.general.string else { problem = "There’s nothing to paste. In Noon’s pairing sheet, click Copy Link."; return }
        accept(text)
    }

    private func accept(_ text: String) {
        if PhoneLinkPairing(text: text) != nil { problem = NoonPhoneApp.newerCode; return }
        guard let pairing = PhonePairing(text: text) else { problem = "That isn’t a Noon pairing code."; return }
        client.pair(pairing)
    }
}

/// VisionKit's live scanner, for QR codes.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in items {
                guard !done, case let .barcode(code) = item, let text = code.payloadStringValue,
                      text.hasPrefix("\(PhonePairing.scheme)://") else { continue }
                done = true
                scanner.stopScanning()
                found(text)
            }
        }
    }
}
