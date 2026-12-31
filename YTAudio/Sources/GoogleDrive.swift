import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// Minimal Google Drive client: OAuth (PKCE, no SDK, no client secret) + resumable upload.
/// Uses the `drive.file` scope, so the app can only see files and folders it created itself.
final class GoogleDrive: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleDrive()
    static let folderName = "YT Audio"

    struct DriveError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @Published var signedIn: Bool
    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID, forKey: "driveClientID") }
    }

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var session: ASWebAuthenticationSession?

    override init() {
        clientID = UserDefaults.standard.string(forKey: "driveClientID") ?? ""
        signedIn = Keychain.get("driveRefreshToken") != nil
        super.init()
    }

    private static let suffix = ".apps.googleusercontent.com"
    private var cleanClientID: String {
        // Drop any whitespace/newlines (including ones pasted in the middle) and surrounding quotes.
        clientID.components(separatedBy: .whitespacesAndNewlines).joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }
    private var redirectScheme: String {
        "com.googleusercontent.apps." + cleanClientID.replacingOccurrences(of: Self.suffix, with: "")
    }
    private var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    // MARK: Sign in / out

    @MainActor
    func signIn() async throws {
        guard cleanClientID.hasSuffix(Self.suffix) else {
            throw DriveError(message: "Enter your Google iOS client ID first (ends with .apps.googleusercontent.com).")
        }
        // The id part is digits, letters and dashes. Anything else (":" "/" "https", a pasted URL or
        // a second copy of the id) would make an invalid URL scheme, which crashes the sign-in session.
        let idPart = cleanClientID.replacingOccurrences(of: Self.suffix, with: "")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        guard !idPart.isEmpty, idPart.unicodeScalars.allSatisfy(allowed.contains) else {
            throw DriveError(message: "The client ID has unexpected characters. Paste only the Client ID, like 1234567890-abcdef.apps.googleusercontent.com (no https://, no spaces, no client secret).")
        }
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: cleanClientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "https://www.googleapis.com/auth/drive.file"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            var finished = false
            func finish(_ r: Result<URL, Error>) {
                if finished { return }
                finished = true
                cont.resume(with: r)
            }
            let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: redirectScheme) { url, err in
                if let url { finish(.success(url)) }
                else if let e = err as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                    finish(.failure(DriveError(message: "Sign-in was cancelled.")))
                } else {
                    finish(.failure(err ?? DriveError(message: "Sign-in failed")))
                }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            self.session = s
            if !s.start() {
                finish(.failure(DriveError(message: "Could not open the Google sign-in page. Check the client ID and try again.")))
            }
        }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let code = items.first(where: { $0.name == "code" })?.value else {
            let e = items.first(where: { $0.name == "error" })?.value ?? "no code returned"
            throw DriveError(message: "Google sign-in failed: \(e)")
        }
        let tok = try await tokenRequest([
            "client_id": cleanClientID, "code": code, "code_verifier": verifier,
            "redirect_uri": redirectURI, "grant_type": "authorization_code",
        ])
        guard let refresh = tok.refresh_token else { throw DriveError(message: "Google returned no refresh token") }
        Keychain.set(refresh, for: "driveRefreshToken")
        accessToken = tok.access_token
        accessExpiry = Date().addingTimeInterval(TimeInterval(tok.expires_in - 60))
        signedIn = true
    }

    @MainActor
    func signOut() {
        Keychain.delete("driveRefreshToken")
        accessToken = nil
        signedIn = false
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        return windows.first(where: { $0.isKeyWindow }) ?? windows.first ?? ASPresentationAnchor()
    }

    // MARK: Upload

    /// Uploads `file` into the "YT Audio" folder of the user's Drive. Returns the Drive file id.
    @discardableResult
    func upload(_ file: URL) async throws -> String {
        let token = try await validToken()
        let folder = try await folderID(token: token)
        let mime = Self.mimeType(for: file.pathExtension)

        // 1. Start a resumable session.
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!)
        start.httpMethod = "POST"
        start.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
        start.httpBody = try JSONSerialization.data(withJSONObject: ["name": file.lastPathComponent, "parents": [folder]])
        let (sd, sr) = try await URLSession.shared.data(for: start)
        try Self.check(sr, sd)
        guard let loc = (sr as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), let upURL = URL(string: loc) else {
            throw DriveError(message: "Drive gave no upload URL")
        }

        // 2. Send the bytes straight from disk.
        var put = URLRequest(url: upURL)
        put.httpMethod = "PUT"
        put.setValue(mime, forHTTPHeaderField: "Content-Type")
        let (pd, pr) = try await URLSession.shared.upload(for: put, fromFile: file)
        try Self.check(pr, pd)
        let obj = try JSONSerialization.jsonObject(with: pd) as? [String: Any]
        return obj?["id"] as? String ?? ""
    }

    private func folderID(token: String) async throws -> String {
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        let q = "name='\(Self.folderName)' and mimeType='application/vnd.google-apps.folder' and trashed=false"
        c.queryItems = [.init(name: "q", value: q), .init(name: "fields", value: "files(id)"), .init(name: "spaces", value: "drive")]
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (d, resp) = try await URLSession.shared.data(for: r)
        try Self.check(resp, d)
        if let files = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["files"] as? [[String: Any]],
           let id = files.first?["id"] as? String { return id }

        var create = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!)
        create.httpMethod = "POST"
        create.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": Self.folderName, "mimeType": "application/vnd.google-apps.folder",
        ])
        let (cd, cr) = try await URLSession.shared.data(for: create)
        try Self.check(cr, cd)
        guard let id = (try JSONSerialization.jsonObject(with: cd) as? [String: Any])?["id"] as? String else {
            throw DriveError(message: "Could not create Drive folder")
        }
        return id
    }

    // MARK: Tokens

    private struct Token: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
    }

    private func validToken() async throws -> String {
        if let t = accessToken, accessExpiry > Date() { return t }
        guard let refresh = Keychain.get("driveRefreshToken") else {
            throw DriveError(message: "Not signed in to Google Drive")
        }
        do {
            let tok = try await tokenRequest([
                "client_id": cleanClientID, "refresh_token": refresh, "grant_type": "refresh_token",
            ])
            accessToken = tok.access_token
            accessExpiry = Date().addingTimeInterval(TimeInterval(tok.expires_in - 60))
            return tok.access_token
        } catch {
            await MainActor.run { signOut() }
            throw DriveError(message: "Google session expired, please sign in again. (\(error.localizedDescription))")
        }
    }

    private func tokenRequest(_ params: [String: String]) async throws -> Token {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = params.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
        let (d, resp) = try await URLSession.shared.data(for: r)
        try Self.check(resp, d)
        return try JSONDecoder().decode(Token.self, from: d)
    }

    // MARK: Helpers

    private static func check(_ resp: URLResponse, _ data: Data) throws {
        guard let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) else { return }
        var msg = "HTTP \(h.statusCode)"
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let e = o["error_description"] as? String { msg += ": \(e)" }
            else if let e = (o["error"] as? [String: Any])?["message"] as? String { msg += ": \(e)" }
            else if let e = o["error"] as? String { msg += ": \(e)" }
        }
        throw DriveError(message: "Google Drive error (\(msg))")
    }

    private static func formEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? s
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String((0..<n).map { _ in chars.randomElement()! })
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "m4a", "mp4": return "audio/mp4"
        case "mp3": return "audio/mpeg"
        case "webm": return "audio/webm"
        case "opus": return "audio/ogg"
        default: return "application/octet-stream"
        }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

private enum Keychain {
    static func set(_ value: String, for key: String) {
        delete(key)
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrAccount: key,
                    kSecValueData: Data(value.utf8)] as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        var out: CFTypeRef?
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrAccount: key,
                                  kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ key: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrAccount: key] as CFDictionary)
    }
}
