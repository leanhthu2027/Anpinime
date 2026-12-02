// AnyAnime/AnimePayloadDecoder.swift
import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(Compression)
import Compression
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Native iOS AES-256-CBC + raw DEFLATE decoder for AnimeVietsub `/ajax/player` payloads.
/// Runs completely in Swift without relying on WebCrypto or remote `pako.min.js`.
enum AnimePayloadDecoder {
    enum DecodedSource {
        case manifest(String, baseURL: URL)
        case videoURL(URL)
        case iframeURL(URL)
    }

    static let defaultKey = "dm_thang_suc_vat_get_link_an_dbt"

    static func decodePayload(_ rawText: String, baseURL: URL) -> DecodedSource? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = extractSource(from: trimmed, baseURL: baseURL) {
            return direct
        }

        var candidates: [String] = []
        var extraKey: String? = nil

        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            if let dict = json as? [String: Any] {
                if let playTech = dict["playTech"] as? String, !playTech.isEmpty {
                    extraKey = playTech
                }
                collectEncryptedCandidates(dict["data"], into: &candidates)
                collectEncryptedCandidates(dict["link"], into: &candidates)
                collectEncryptedCandidates(dict["sources"], into: &candidates)
                collectEncryptedCandidates(dict["html"], into: &candidates)
            } else {
                collectEncryptedCandidates(json, into: &candidates)
            }
        } else if looksLikeCiphertext(trimmed) {
            candidates.append(trimmed)
        }

        var keys = [defaultKey]
        if let extraKey, extraKey != defaultKey {
            keys.append(extraKey)
        }

        for cipherText in candidates {
            guard let rawBytes = decodeBase64URL(cipherText), rawBytes.count > 16 else { continue }
            for key in keys {
                guard let clear = decryptAES256CBCAndInflate(rawBytes, keyText: key) else { continue }
                if let source = extractSource(from: clear, baseURL: baseURL) {
                    return source
                }
            }
        }

        return nil
    }

    static func decodeDataManifest(_ dataURI: String) -> String? {
        let trimmed = dataURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:"),
              let comma = trimmed.firstIndex(of: ",") else { return nil }
        let meta = trimmed[..<comma].lowercased()
        let body = String(trimmed[trimmed.index(after: comma)...])
        let decodedText: String?
        if meta.contains(";base64") {
            let cleaned = body.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            if let data = Data(base64Encoded: cleaned) {
                decodedText = String(data: data, encoding: .utf8)
            } else {
                decodedText = nil
            }
        } else {
            decodedText = body.removingPercentEncoding ?? body
        }
        guard let manifest = decodedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              manifest.uppercased().hasPrefix("#EXTM3U") else { return nil }
        return manifest
    }

    static func extractSource(from text: String, baseURL: URL) -> DecodedSource? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if cleaned.uppercased().hasPrefix("#EXTM3U") {
            return .manifest(cleaned, baseURL: baseURL)
        }

        if cleaned.lowercased().hasPrefix("data:"), let manifest = decodeDataManifest(cleaned) {
            return .manifest(manifest, baseURL: baseURL)
        }

        // Unwrap JSON-quoted string (e.g. "\"#EXTM3U\\n#EXT-X-VERSION:3...\"")
        if cleaned.hasPrefix("\""), cleaned.hasSuffix("\""),
           let data = cleaned.data(using: .utf8),
           let unquoted = try? JSONDecoder().decode(String.self, from: data) {
            let inner = unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
            if inner.uppercased().hasPrefix("#EXTM3U") {
                return .manifest(inner, baseURL: baseURL)
            }
            if inner.lowercased().hasPrefix("data:"), let manifest = decodeDataManifest(inner) {
                return .manifest(manifest, baseURL: baseURL)
            }
            if inner != cleaned, let nested = extractSource(from: inner, baseURL: baseURL) {
                return nested
            }
        }

        if let data = cleaned.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            if let found = extractFromJSON(json, baseURL: baseURL, depth: 0) {
                return found
            }
        }

        let normalized = cleaned.replacingOccurrences(of: "\\/", with: "/")
        if let mediaURL = firstMatch(#"(?i)<(?:video|source)\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#, in: normalized) {
            if let manifest = decodeDataManifest(mediaURL) {
                return .manifest(manifest, baseURL: baseURL)
            }
            if let url = resolvedHTTPURL(mediaURL, baseURL: baseURL) {
                return .videoURL(url)
            }
        }
        if let iframeStr = firstMatch(#"(?i)<iframe\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#, in: normalized),
           let url = resolvedHTTPURL(iframeStr, baseURL: baseURL) {
            return .iframeURL(url)
        }
        if let m3u8 = firstMatch(#"(?i)(https?://[^\s"'<>]+\.(?:m3u8|mp4|mkv|webm)(?:[^\s"'<>]*)?)"#, in: normalized),
           let url = resolvedHTTPURL(m3u8, baseURL: baseURL) {
            return .videoURL(url)
        }
        if !normalized.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" }),
           let url = resolvedHTTPURL(normalized, baseURL: baseURL) {
            return isDirectMediaURL(url) ? .videoURL(url) : .iframeURL(url)
        }

        return nil
    }

    private static func extractFromJSON(_ value: Any, baseURL: URL, depth: Int) -> DecodedSource? {
        guard depth < 8 else { return nil }
        if let str = value as? String {
            let s = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.uppercased().hasPrefix("#EXTM3U") {
                return .manifest(s, baseURL: baseURL)
            }
            if s.lowercased().hasPrefix("data:"), let manifest = decodeDataManifest(s) {
                return .manifest(manifest, baseURL: baseURL)
            }
            let unescaped = s.replacingOccurrences(of: "\\/", with: "/")
            if (unescaped.hasPrefix("http://") || unescaped.hasPrefix("https://") || unescaped.hasPrefix("//") || unescaped.hasPrefix("/")),
               let url = resolvedHTTPURL(unescaped, baseURL: baseURL) {
                return isDirectMediaURL(url) ? .videoURL(url) : .iframeURL(url)
            }
            return nil
        }
        if let arr = value as? [Any] {
            var iframeFallback: DecodedSource?
            for elem in arr {
                guard let found = extractFromJSON(elem, baseURL: baseURL, depth: depth + 1) else { continue }
                switch found {
                case .manifest, .videoURL: return found
                case .iframeURL: if iframeFallback == nil { iframeFallback = found }
                }
            }
            return iframeFallback
        }
        if let dict = value as? [String: Any] {
            var iframeFallback: DecodedSource?
            for key in ["sources", "player", "file", "src", "url", "data", "link", "html"] {
                guard let child = dict[key],
                      let found = extractFromJSON(child, baseURL: baseURL, depth: depth + 1) else { continue }
                switch found {
                case .manifest, .videoURL: return found
                case .iframeURL: if iframeFallback == nil { iframeFallback = found }
                }
            }
            return iframeFallback
        }
        return nil
    }

    private static func collectEncryptedCandidates(_ value: Any?, into out: inout [String]) {
        guard let value else { return }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if looksLikeCiphertext(trimmed), !out.contains(trimmed) {
                out.append(trimmed)
            }
        } else if let arr = value as? [Any] {
            for elem in arr { collectEncryptedCandidates(elem, into: &out) }
        } else if let dict = value as? [String: Any] {
            for key in ["file", "src", "url", "data", "link"] {
                collectEncryptedCandidates(dict[key], into: &out)
            }
        }
    }

    private static func looksLikeCiphertext(_ value: String) -> Bool {
        guard value.count >= 24 else { return false }
        let lower = value.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") || lower.hasPrefix("#extm3u") {
            return false
        }
        if value.hasPrefix("{") || value.hasPrefix("[") || value.hasPrefix("<") {
            return false
        }
        return true
    }

    private static func isDirectMediaURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["m3u8", "mp4", "m4v", "mkv", "webm"].contains(ext) { return true }
        let lower = url.absoluteString.lowercased()
        return lower.contains(".m3u8") || lower.contains("/hls/") || lower.contains("/stream/hls")
    }

    private static func resolvedHTTPURL(_ raw: String, baseURL: URL) -> URL? {
        let clean = raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\/", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: clean, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var clean = input
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let remainder = clean.count % 4
        if remainder != 0 {
            clean += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: clean)
    }

    private static func decryptAES256CBCAndInflate(_ raw: Data, keyText: String) -> String? {
        #if canImport(CommonCrypto) && canImport(CryptoKit)
        guard raw.count > 16 else { return nil }
        let keyData = Data(SHA256.hash(data: Data(keyText.utf8)))
        let iv = Data(raw.prefix(16))
        let cipherData = Data(raw.dropFirst(16))
        guard !cipherData.isEmpty else { return nil }

        let bufferSize = cipherData.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: bufferSize)
        var numBytesDecrypted: size_t = 0

        let status = keyData.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                cipherData.withUnsafeBytes { dataPtr in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress,
                        kCCKeySizeAES256,
                        ivPtr.baseAddress,
                        dataPtr.baseAddress,
                        cipherData.count,
                        &outBytes,
                        bufferSize,
                        &numBytesDecrypted
                    )
                }
            }
        }
        guard status == kCCSuccess, numBytesDecrypted > 0 else { return nil }
        let clear = Data(outBytes.prefix(numBytesDecrypted))

        #if canImport(Compression)
        if let inflated = inflateRaw(clear), let text = String(data: inflated, encoding: .utf8), !text.isEmpty {
            return text
        }
        #endif

        return String(data: clear, encoding: .utf8)
        #else
        return nil
        #endif
    }

    #if canImport(Compression)
    private static func inflateRaw(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        // Grow output buffer up to 4 MiB for long episode HLS playlists.
        let maxCapacity = 4 * 1024 * 1024
        var capacity = max(65_536, data.count * 8)
        while capacity <= maxCapacity {
            var dst = [UInt8](repeating: 0, count: capacity)
            let decodedSize = data.withUnsafeBytes { srcPtr -> Int in
                guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(&dst, capacity, base, data.count, nil, COMPRESSION_ZLIB)
            }
            if decodedSize > 0 && decodedSize < capacity {
                return Data(dst.prefix(decodedSize))
            }
            if decodedSize == 0 {
                return nil
            }
            capacity *= 2
        }
        return nil
    }
    #endif

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges > 1,
              match.range(at: 1).location != NSNotFound else { return nil }
        return (text as NSString).substring(with: match.range(at: 1))
    }
}
