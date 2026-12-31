import SwiftUI

struct SearchResult: Identifiable, Decodable {
    let id: String
    let title: String
    let channel: String
    let duration: Double
    let url: String
    let thumb: String

    var durationText: String {
        let t = Int(duration)
        if t <= 0 { return "" }
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }
}

struct ContentView: View {
    @State private var link = ""
    @State private var status = ""
    @State private var driveStatus = ""
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searching = false
    @State private var searchError = ""
    @State private var progress = 0.0
    @State private var busy = false
    @State private var wholePlaylist = false
    @State private var files = Downloader.savedFiles()
    @StateObject private var drive = GoogleDrive.shared
    @AppStorage("uploadToDrive") private var uploadToDrive = false
    @AppStorage("keepLocalCopy") private var keepLocal = true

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
                    Toggle("Whole playlist (max 50 tracks)", isOn: $wholePlaylist)
                    Button(busy ? "Downloading…" : (wholePlaylist ? "Download playlist" : "Download audio")) {
                        wholePlaylist ? startPlaylist() : start()
                    }
                        .disabled(busy || link.isEmpty)
                    if busy { ProgressView(value: progress) }
                    if !status.isEmpty { Text(status).font(.footnote).foregroundColor(.secondary) }
                }
                Section("Search YouTube") {
                    HStack {
                        TextField("Search songs or videos", text: $query)
                            .submitLabel(.search)
                            .onSubmit { search() }
                        if searching { ProgressView() }
                        else {
                            Button { search() } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless)
                                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    if !searchError.isEmpty {
                        Text(searchError).font(.footnote).foregroundColor(.red)
                    }
                    ForEach(results) { r in
                        Button { download(r) } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: URL(string: r.thumb)) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: { Color.gray.opacity(0.2) }
                                .frame(width: 80, height: 45).clipped().cornerRadius(6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.title).font(.subheadline).lineLimit(2)
                                    Text([r.channel, r.durationText].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.down.circle")
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                }
                Section("Google Drive") {
                    if drive.signedIn {
                        Toggle("Upload new downloads to Drive", isOn: $uploadToDrive)
                        Toggle("Keep copy on this iPhone", isOn: $keepLocal)
                        Text("Files go to a \"\(GoogleDrive.folderName)\" folder in My Drive.")
                            .font(.footnote).foregroundColor(.secondary)
                        Button("Sign out of Google", role: .destructive) { drive.signOut(); uploadToDrive = false }
                    } else {
                        TextField("Google iOS client ID", text: $drive.clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Sign in with Google") { signInToDrive() }
                            .disabled(drive.clientID.isEmpty)
                        if !driveStatus.isEmpty {
                            Text(driveStatus).font(.footnote).foregroundColor(.red)
                        }
                    }
                }
                Section("Saved (also visible in Files › On My iPhone › YT Audio)") {
                    ForEach(files, id: \.self) { url in
                        HStack {
                            Text(url.deletingPathExtension().lastPathComponent).lineLimit(2)
                            Spacer()
                            if drive.signedIn {
                                Button { uploadFile(url) } label: { Image(systemName: "icloud.and.arrow.up") }
                                    .buttonStyle(.borderless).disabled(busy)
                            }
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

    private func search() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !searching else { return }
        searching = true; searchError = ""
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSString?
            let json = PythonBridge.searchQuery(q, error: &err)
            let decoded = json.flatMap { try? JSONDecoder().decode([SearchResult].self, from: Data($0.utf8)) }
            DispatchQueue.main.async {
                searching = false
                if let decoded {
                    results = decoded
                    if decoded.isEmpty { searchError = "No results." }
                } else {
                    searchError = (err as String?) ?? "Search failed"
                }
            }
        }
    }

    private func download(_ r: SearchResult) {
        guard !busy else { return }
        status = "Selected: " + r.title
        start(r.url)
    }

    private func start(_ url: String? = nil) {
        busy = true; progress = 0; status = "Starting yt-dlp…"
        let input = (url ?? link).trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = Downloader.documents.path
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSString?
            let path = PythonBridge.downloadURL(input, outputDir: dir, progress: { f, msg in
                DispatchQueue.main.async { progress = f; status = msg }
            }, error: &err)
            DispatchQueue.main.async {
                if let path = path {
                    status = "Saved: " + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                    if url == nil { link = "" }
                    if uploadToDrive && drive.signedIn { uploadFile(URL(fileURLWithPath: path), deleteAfter: !keepLocal) }
                } else {
                    status = (err as String?) ?? "Download failed"
                }
                files = Downloader.savedFiles()
                busy = false
            }
        }
    }

    private func startPlaylist() {
        busy = true; progress = 0; status = "Reading playlist…"
        let input = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = Downloader.documents.path
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSString?
            let json = PythonBridge.downloadPlaylistURL(input, outputDir: dir, progress: { f, msg in
                DispatchQueue.main.async { progress = f; status = msg }
            }, error: &err)
            DispatchQueue.main.async {
                guard let json = json, let data = json.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    status = (err as String?) ?? "Playlist download failed"
                    files = Downloader.savedFiles(); busy = false
                    return
                }
                let title = obj["title"] as? String ?? "playlist"
                let paths = (obj["files"] as? [String]) ?? []
                let failed = (obj["failed"] as? [String]) ?? []
                link = ""
                var msg = "Saved \(paths.count) track(s) from \(title)"
                if !failed.isEmpty { msg += "; \(failed.count) failed" }
                status = msg
                files = Downloader.savedFiles()
                guard uploadToDrive && drive.signedIn && !paths.isEmpty else { busy = false; return }
                let deleteAfter = !keepLocal
                Task {
                    var ok = 0
                    for (i, p) in paths.enumerated() {
                        let u = URL(fileURLWithPath: p)
                        progress = Double(i) / Double(paths.count)
                        status = "Uploading \(i + 1)/\(paths.count) to Google Drive…"
                        do {
                            try await drive.upload(u)
                            ok += 1
                            if deleteAfter { try? FileManager.default.removeItem(at: u) }
                        } catch {
                            status = "Drive upload failed: " + error.localizedDescription
                            break
                        }
                    }
                    if ok == paths.count { status = msg + "; uploaded \(ok) to Drive" }
                    files = Downloader.savedFiles()
                    busy = false
                }
            }
        }
    }

    private func signInToDrive() {
        Task {
            driveStatus = "Opening Google sign-in…"
            do {
                try await drive.signIn()
                uploadToDrive = true; driveStatus = ""; status = "Signed in to Google Drive"
            } catch {
                driveStatus = error.localizedDescription
            }
        }
    }

    private func uploadFile(_ url: URL, deleteAfter: Bool = false) {
        busy = true; progress = 0
        status = "Uploading to Google Drive…"
        Task {
            do {
                try await drive.upload(url)
                status = "Uploaded to Drive: " + url.deletingPathExtension().lastPathComponent
                if deleteAfter { try? FileManager.default.removeItem(at: url) }
            } catch {
                status = "Drive upload failed: " + error.localizedDescription
            }
            files = Downloader.savedFiles()
            busy = false
        }
    }
}
