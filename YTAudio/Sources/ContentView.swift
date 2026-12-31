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
        busy = true; progress = 0; status = "Looking up video…"
        let input = link
        Task {
            do {
                let (streams, lookupErrors) = try await YouTubeExtractor.resolveAll(link: input)
                var failures: [String] = lookupErrors
                var saved: AudioStream?
                for stream in streams {
                    status = "Downloading via \(stream.client): \(stream.title)"
                    do {
                        _ = try await Downloader.download(stream) { p in
                            Task { @MainActor in progress = p }
                        }
                        saved = stream
                        break
                    } catch {
                        failures.append("\(stream.client): \(error.localizedDescription)")
                        progress = 0
                    }
                }
                guard let ok = saved else { throw YTError.unavailable(failures.joined(separator: " | ")) }
                status = "Saved: \(ok.title)"
                link = ""
            } catch {
                status = error.localizedDescription
            }
            files = Downloader.savedFiles()
            busy = false
        }
    }
}
