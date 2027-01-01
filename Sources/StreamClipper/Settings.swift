import SwiftUI

/// User setting for the STRESS watermark and outro burned into exports.
/// On by default, so the shipped build carries the watermark until someone turns it off.
enum WatermarkSettings {
    static let key = "watermarkEnabled"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}

/// Opened from the app menu (Local Clipper › Settings…, ⌘,).
struct SettingsView: View {
    @AppStorage(WatermarkSettings.key) private var watermarkOn = true

    var body: some View {
        Form {
            Section("Watermark") {
                Toggle("Add the STRESS watermark and outro to exported clips", isOn: $watermarkOn)
                Text("Applies to clips exported from now on. Turn it off to export clean files without the logo mark or outro. Files already exported are not changed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if watermarkOn && !WatermarkAssets.missing.isEmpty {
                    Label("Missing watermark files: " + WatermarkAssets.missing.joined(separator: ", "),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                }
            }
            Section("Licenses") {
                Text("STRESS Clip includes ffmpeg and x264 (GPL), whisper.cpp (MIT) and a Whisper speech model (MIT). Their license texts, notices and source locations are in the app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Show Licenses Folder") {
                    if let folder = Bundle.main.resourceURL?.appendingPathComponent("Licenses") {
                        NSWorkspace.shared.open(folder)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 430)
    }
}
