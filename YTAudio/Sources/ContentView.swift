import SwiftUI

struct ContentView: View {
    @State private var link = ""
    @State private var status = ""
    @State private var progress = 0.0
    @State private var busy = false
    @State private var files = Downloader.savedFiles()

    var body: some View {
        NavigationView {
            List {
                Section {
                    TextField("Paste YouTube link", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Paste from clipboard") {
                        if let s = UIPasteboard.general.string { link = s }
                    }
                    Button(busy ? "Downloading…" : "Download audio") { start() }
                        .disabled(busy || link.isEmpty)
                    if busy { ProgressView(value: progress) }
                    if !status.isEmpty { Text(status).font(.footnote).foregroundColor(.secondary) }
                }
                Section("Saved (also visible in Files › On My iPhone › YT Audio)") {
                    ForEach(files, id: \.self) { url in
                        HStack {
                            Text(url.deletingPathExtension().lastPathComponent).lineLimit(2)
                            Spacer()
                            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        }
                    }
                    .onDelete { idx in
                        idx.map { files[$0] }.forEach { try? FileManager.default.removeItem(at: $0) }
                        files = Downloader.savedFiles()
                    }
                }
            }
            .navigationTitle("YT Audio")
        }
    }

    private func start() {
        busy = true; progress = 0; status = "Starting yt-dlp…"
        let input = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = Downloader.documents.path
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSString?
            let path = PythonBridge.downloadURL(input, outputDir: dir, progress: { f, msg in
                DispatchQueue.main.async { progress = f; status = msg }
            }, error: &err)
            DispatchQueue.main.async {
                if let path = path {
                    status = "Saved: " + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                    link = ""
                } else {
                    status = (err as String?) ?? "Download failed"
                }
                files = Downloader.savedFiles()
                busy = false
            }
        }
    }
}
