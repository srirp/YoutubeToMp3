import Foundation

struct AudioStream {
    let title: String
    let url: URL
    let size: Int64
    let fileExtension: String
    let userAgent: String
    let client: String
}

enum YTError: LocalizedError {
    case badLink, unavailable(String), noAudio, http(Int)
    var errorDescription: String? {
        switch self {
        case .badLink: return "That doesn't look like a YouTube link."
        case .unavailable(let r): return "YouTube refused this video: \(r)"
        case .noAudio: return "No downloadable audio stream found."
        case .http(let c): return "Download failed (HTTP \(c))."
        }
    }
}

/// Talks to YouTube's InnerTube API the same way the mobile clients do, and
/// returns the best audio-only stream (usually AAC in an .m4a container).
/// NOTE: YouTube changes this API often; if it stops working, the client
/// versions below are the first thing to update.
enum YouTubeExtractor {
    private struct Client {
        let name: String, version: String, userAgent: String
        let extra: [String: Any]
    }

    private static let clients: [Client] = [
        Client(name: "ANDROID_VR", version: "1.60.19",
               userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
               extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32,
                       "osName": "Android", "osVersion": "12L"]),
        Client(name: "IOS", version: "20.10.4",
               userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
               extra: ["deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]),
    ]

    static func videoID(from text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased() else { return nil }
        if host.contains("youtu.be") { return url.pathComponents.dropFirst().first }
        guard host.contains("youtube.com") else { return nil }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "v" })?.value { return v }
        let p = url.pathComponents
        if p.count >= 3, ["shorts", "embed", "live"].contains(p[1]) { return p[2] }
        return nil
    }

    /// Returns one candidate stream per client that answered; the downloader
    /// tries them in order because some clients' URLs get 403 without a PO token.
    static func resolveAll(link: String) async throws -> (streams: [AudioStream], errors: [String]) {
        guard let id = videoID(from: link) else { throw YTError.badLink }
        var streams: [AudioStream] = []
        var errors: [String] = []
        for client in clients {
            do { streams.append(try await fetch(id: id, client: client)) }
            catch { errors.append("\(client.name) lookup: \(error.localizedDescription)") }
        }
        if streams.isEmpty { throw YTError.unavailable(errors.joined(separator: " | ")) }
        return (streams, errors)
    }

    private static func fetch(id: String, client: Client) async throws -> AudioStream {
        var clientBody: [String: Any] = ["clientName": client.name, "clientVersion": client.version, "hl": "en"]
        client.extra.forEach { clientBody[$0.key] = $0.value }
        let body: [String: Any] = [
            "videoId": id,
            "context": ["client": clientBody],
            "contentCheckOk": true, "racyCheckOk": true,
        ]
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw YTError.noAudio }

        let playability = json["playabilityStatus"] as? [String: Any]
        if let status = playability?["status"] as? String, status != "OK" {
            throw YTError.unavailable((playability?["reason"] as? String) ?? status)
        }
        let title = ((json["videoDetails"] as? [String: Any])?["title"] as? String) ?? id
        let formats = ((json["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [[String: Any]]) ?? []

        // Audio-only AAC (mp4a) with a plain URL, highest bitrate first.
        let best = formats
            .filter { ($0["mimeType"] as? String)?.hasPrefix("audio/mp4") == true && $0["url"] != nil }
            .max { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
        guard let f = best, let urlStr = f["url"] as? String, let url = URL(string: urlStr),
              let sizeStr = f["contentLength"] as? String, let size = Int64(sizeStr)
        else { throw YTError.noAudio }

        return AudioStream(title: title, url: url, size: size, fileExtension: "m4a", userAgent: client.userAgent, client: client.name)
    }
}
