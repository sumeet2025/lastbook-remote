import LastbookRemoteKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var cleared = false
    @State private var customGB = ""

    private let caps: [Int64] = [100 * 1024 * 1024, 500 * 1024 * 1024] + [1, 2, 5, 10, 20, 50, 100].map { Int64($0) * 1024 * 1024 * 1024 }

    var body: some View {
        Form {
            Section {
                Picker("Offline storage limit", selection: $model.storageCap) {
                    ForEach(capChoices, id: \.self) { c in
                        Text(Format.size(c) ?? "").tag(c)
                    }
                }
                HStack {
                    Text("Custom limit (GB)")
                    TextField("GB", text: $customGB)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                    Button("Apply") { applyCustomCap() }
                        .disabled(parsedCustomGB == nil)
                }
                LabeledContent("Used", value: Format.size(model.usedBytes) ?? "Nothing")
            } header: {
                Text("Save for offline")
            } footer: {
                Text("A save that would go over the limit is refused. Lowering the limit does not delete anything already saved.")
            }

            Section {
                Button("Clear cache") {
                    model.clearCache()
                    cleared = true
                }
                if cleared {
                    Label("Cache cleared", systemImage: "checkmark").foregroundStyle(.secondary)
                }
            } footer: {
                Text("Removes temporary copies of documents you viewed, thumbnails and web pages. Saved items are kept.")
            }

            Section("Privacy") {
                Text("This app talks only to the Lastbook computers you add. It has no analytics, accounts or third-party services. Access keys are kept in the Keychain on this device only.")
                    .font(.footnote)
            }

            Section {
                Text("• Pairing codes and QR codes instead of a shared access link\n• Finding computers automatically (Bonjour)\n• HTTPS with a pinned certificate\n• Computer names, including Tailscale MagicDNS\n• H.264 copies of AV1 and VP9 videos")
                    .font(.footnote)
            } header: {
                Text("When Lastbook supports it")
            } footer: {
                Text("These need changes in Lastbook first. Today the app uses the access link from Share this library with my devices, or server.py --lan.")
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                Link("Lastbook Remote on GitHub", destination: URL(string: "https://github.com/sumeet2025/lastbook-remote")!)
                Link("Lastbook", destination: URL(string: "https://lastbook.org")!)
            }
        }
        .navigationTitle("Settings")
    }

    private var capChoices: [Int64] {
        var values = caps
        if !values.contains(model.storageCap) {
            values.append(model.storageCap)
            values.sort()
        }
        return values
    }

    private var parsedCustomGB: Int64? {
        let raw = customGB.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let g = Double(raw), g > 0, g <= 1000 else { return nil }
        return Int64((g * 1024 * 1024 * 1024).rounded())
    }

    private func applyCustomCap() {
        guard let value = parsedCustomGB else { return }
        model.storageCap = value
        customGB = ""
    }
}
