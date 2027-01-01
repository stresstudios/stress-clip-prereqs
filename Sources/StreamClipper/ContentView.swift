import SwiftUI

/// Root view: the project launcher, or the workspace of the open project.
struct ContentView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        Group {
            if let project = app.active {
                WorkspaceView(project: project)
            } else {
                LauncherView()
            }
        }
        .background(Color.white)
        .preferredColorScheme(.light)
        .alert("Notice", isPresented: Binding(
            get: { app.alertMessage != nil },
            set: { if !$0 { app.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.alertMessage ?? "")
        }
    }
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(lines.isEmpty ? "Logs from ffmpeg and whisper-cli appear here." : lines.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(lines.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .id("logBottom")
            }
            .frame(height: 160)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .onChange(of: lines.count) { _ in
                proxy.scrollTo("logBottom", anchor: .bottom)
            }
        }
    }
}
