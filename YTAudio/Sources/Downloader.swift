import Foundation

enum Downloader {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = s.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(120))
    }

    /// Downloads in 8 MB ranged chunks (googlevideo throttles/refuses big single requests).
    static func download(_ stream: AudioStream, progress: @escaping (Double) -> Void) async throws -> URL {
        let dest = documents.appendingPathComponent("\(safeName(stream.title)).\(stream.fileExtension)")
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dest)
        defer { try? handle.close() }

        let chunk: Int64 = 8 * 1024 * 1024
        var offset: Int64 = 0
        while offset < stream.size {
            try Task.checkCancellation()
            let end = min(offset + chunk, stream.size) - 1
            // Mobile clients request ranges via the `range` query parameter.
            var comps = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)!
            var items = (comps.queryItems ?? []).filter { $0.name != "range" }
            items.append(URLQueryItem(name: "range", value: "\(offset)-\(end)"))
            comps.queryItems = items
            var req = URLRequest(url: comps.url!)
            req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let code = (resp as? HTTPURLResponse)?.statusCode, !(200...299).contains(code) {
                try? FileManager.default.removeItem(at: dest)
                throw YTError.http(code)
            }
            try handle.write(contentsOf: data)
            offset = end + 1
            progress(Double(offset) / Double(stream.size))
        }
        return dest
    }

    static func savedFiles() -> [URL] {
        var urls: [URL] = []
        if let en = FileManager.default.enumerator(
            at: documents, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) {
            for case let u as URL in en { urls.append(u) }
        }
        return urls.filter { ["m4a","webm","mp4","opus","mp3"].contains($0.pathExtension) }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }
}
