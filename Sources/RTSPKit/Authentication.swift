import CryptoKit
import Foundation

/// Builds `Authorization` headers for RTSP servers that ask for Basic or Digest credentials.
struct RTSPAuthenticator {
    let username: String
    let password: String
    private var scheme: Scheme

    private enum Scheme {
        case basic
        case digest(realm: String, nonce: String, opaque: String?, qop: Bool)
    }

    /// - Parameter challenge: the value of the `WWW-Authenticate` header.
    init?(username: String, password: String, challenge: String) {
        self.username = username
        self.password = password
        let trimmed = challenge.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("digest") {
            let fields = Self.fields(String(trimmed.dropFirst("digest".count)))
            guard let realm = fields["realm"], let nonce = fields["nonce"] else { return nil }
            let qop = fields["qop"]?.split(separator: ",")
                .contains { $0.trimmingCharacters(in: .whitespaces) == "auth" } ?? false
            scheme = .digest(realm: realm, nonce: nonce, opaque: fields["opaque"], qop: qop)
        } else if trimmed.lowercased().hasPrefix("basic") {
            scheme = .basic
        } else {
            return nil
        }
    }

    func header(method: String, uri: String, requestCount: Int) -> String {
        switch scheme {
        case .basic:
            return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        case .digest(let realm, let nonce, let opaque, let qop):
            let ha1 = Self.md5("\(username):\(realm):\(password)")
            let ha2 = Self.md5("\(method):\(uri)")
            var value = "Digest username=\"\(username)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\""
            if qop {
                let count = String(format: "%08x", requestCount)
                let clientNonce = Self.md5("\(nonce):\(requestCount)").prefix(16)
                let response = Self.md5("\(ha1):\(nonce):\(count):\(clientNonce):auth:\(ha2)")
                value += ", qop=auth, nc=\(count), cnonce=\"\(clientNonce)\", response=\"\(response)\""
            } else {
                value += ", response=\"\(Self.md5("\(ha1):\(nonce):\(ha2)"))\""
            }
            if let opaque {
                value += ", opaque=\"\(opaque)\""
            }
            return value
        }
    }

    /// Parses `key="value", key=value` pairs.
    static func fields(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var rest = Substring(text)
        while let equals = rest.firstIndex(of: "=") {
            let key = rest[..<equals].trimmingCharacters(in: CharacterSet(charactersIn: " ,")).lowercased()
            rest = rest[rest.index(after: equals)...]
            let value: Substring
            if rest.first == "\"" {
                rest = rest.dropFirst()
                let end = rest.firstIndex(of: "\"") ?? rest.endIndex
                value = rest[..<end]
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                value = rest[..<end]
                rest = rest[end...]
            }
            result[key] = String(value).trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
