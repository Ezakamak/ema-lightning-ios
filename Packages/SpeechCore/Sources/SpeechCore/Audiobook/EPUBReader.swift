// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct ImportedChapter: Equatable, Codable, Sendable, Identifiable {
    public var id: Int
    public var title: String
    public var text: String
    public init(id: Int, title: String, text: String) { self.id = id; self.title = title; self.text = text }
}

public enum ImportLimits {
    /// Plain text: real books are a few MB; a larger file is almost certainly not a single book (and would not fit in memory as text).
    public static let maximumTextBytes = 16 * 1024 * 1024
    /// EPUB and PDF are compressed containers; the text they hold is limited by `maximumCharacters`.
    public static let maximumContainerBytes = 100 * 1024 * 1024
    /// About 90 hours of speech; protects memory (text, manifest) and storage, never reached by ordinary books.
    public static let maximumCharacters = 5_000_000
}

public struct ImportedDocument: Equatable, Codable, Sendable {
    public var title: String
    public var chapters: [ImportedChapter]
    /// What to know about the text before listening to it.
    public var warnings: [String]
    /// What of the file is not in the text. This has to be said even where nobody looks at the document first.
    public var missing: [String]
    public init(title: String, chapters: [ImportedChapter], warnings: [String] = [], missing: [String] = []) {
        self.title = title; self.chapters = chapters; self.warnings = warnings; self.missing = missing
    }
    public var characterCount: Int { chapters.reduce(0) { $0 + $1.text.count } }
}

public enum DocumentImportError: Error, LocalizedError, Equatable {
    case empty, tooLarge(Int), unsupported(String), noText, tooLong(Int), corruptPDF, lockedPDF
    public var errorDescription: String? {
        switch self {
        case .empty: return "Dosya boş."
        case .tooLarge(let mb): return "Dosya çok büyük. En çok \(mb) MB olabilir."
        case .unsupported(let t): return "\(t.isEmpty ? "Bu dosya türü" : ".\(t.lowercased()) dosyaları") açılamıyor. PDF, EPUB ya da TXT seç."
        case .noText: return "Bu dosyada okunacak yazı bulunamadı. Sayfalar taranmış resimse uygulama onları okuyamaz. Yazısı seçilebilen bir PDF, EPUB ya da TXT seç."
        case .tooLong(let limit): return "Kitap çok uzun, en çok \(limit.formatted()) karakter olabilir. Dosyayı bölüp parçalarını ayrı ayrı aç."
        case .corruptPDF: return "PDF açılamadı. Dosya bozuk ya da eksik inmiş olabilir."
        case .lockedPDF: return "Bu PDF parolayla korunuyor. Parolasız bir kopyasını seç."
        }
    }
}

/// Reads EPUB 2/3 packages: container.xml → OPF → spine order, chapter titles from NCX or nav, tolerant XHTML text extraction.
public enum EPUBReader {
    public static func read(_ data: Data) throws -> ImportedDocument {
        let zip = try ZipArchive(data: data)
        if zip.contains("META-INF/encryption.xml"), let enc = try? zip.read("META-INF/encryption.xml"),
           let text = String(data: enc, encoding: .utf8), text.contains("EncryptedData"), !text.contains("IDPF") && !text.contains("fontobfuscation") && !text.contains("font") {
            throw ZipError.encrypted
        }
        let container = String(decoding: try zip.read("META-INF/container.xml"), as: UTF8.self)
        guard let opfPath = MarkupScanner.tokens(container).compactMap({ token -> String? in
            if case .open(let name, let attrs, _) = token, name == "rootfile" { return attrs["full-path"] }
            return nil
        }).first else { throw ZipError.missing("OPF") }
        let opf = String(decoding: try zip.read(opfPath), as: UTF8.self)
        let base = (opfPath as NSString).deletingLastPathComponent

        struct Item { let href: String; let type: String; let properties: String }
        var manifest: [String: Item] = [:]
        var spine: [(idref: String, linear: Bool)] = []
        var title = ""
        var ncxID: String?
        var inTitle = false
        for token in MarkupScanner.tokens(opf) {
            switch token {
            case .open(let name, let a, _):
                if name == "item", let id = a["id"], let href = a["href"] { manifest[id] = Item(href: href, type: a["media-type"] ?? "", properties: a["properties"] ?? "") }
                if name == "itemref", let idref = a["idref"] { spine.append((idref, a["linear"]?.lowercased() != "no")) }
                if name == "spine" { ncxID = a["toc"] }
                if name == "title", title.isEmpty { inTitle = true }
            case .text(let t): if inTitle { title += t }
            case .close(let name): if name == "title" { inTitle = false }
            }
        }
        title = MarkupScanner.decodeEntities(title).trimmingCharacters(in: .whitespacesAndNewlines)

        func resolve(_ href: String) -> String {
            let clean = href.components(separatedBy: "#")[0].removingPercentEncoding ?? href
            var parts: [String] = []
            for part in (base.isEmpty ? clean : base + "/" + clean).split(separator: "/") {
                if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(String(part)) }
            }
            return parts.joined(separator: "/")
        }

        // Titles by resolved path: EPUB3 nav first, then NCX.
        var titles: [String: String] = [:]
        if let nav = manifest.values.first(where: { $0.properties.contains("nav") }), let d = try? zip.read(resolve(nav.href)) {
            collectNavTitles(String(decoding: d, as: UTF8.self), navBase: (resolve(nav.href) as NSString).deletingLastPathComponent, into: &titles)
        }
        if titles.isEmpty, let id = ncxID, let ncx = manifest[id], let d = try? zip.read(resolve(ncx.href)) {
            collectNCXTitles(String(decoding: d, as: UTF8.self), ncxBase: (resolve(ncx.href) as NSString).deletingLastPathComponent, into: &titles)
        }

        var chapters: [ImportedChapter] = []
        var warnings: [String] = [], missing: [String] = []
        for ref in spine where ref.linear {
            guard let item = manifest[ref.idref], item.type.contains("html") || item.type.contains("xml") else { continue }
            let path = resolve(item.href)
            let raw: Data
            do { raw = try zip.read(path) }
            catch ZipError.encrypted { throw ZipError.encrypted }
            catch { if missing.isEmpty { missing.append("Bir bölüm okunamadığı için atlandı.") } else { missing = ["Bazı bölümler okunamadığı için atlandı."] }; continue }
            let html = String(data: raw, encoding: .utf8) ?? String(decoding: raw, as: UTF8.self)
            let extracted = HTMLText.extract(html)
            let text = TextCleaning.normalize(extracted.text).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let chapterTitle = titles[path] ?? extracted.heading ?? "Bölüm \(chapters.count + 1)"
            chapters.append(ImportedChapter(id: chapters.count, title: chapterTitle, text: text))
        }
        guard !chapters.isEmpty else { throw DocumentImportError.noText }
        let stripped = ProjectGutenberg.strip(chapters: chapters)
        if stripped.removed {
            chapters = stripped.chapters
            warnings.append("Baştaki ve sondaki Project Gutenberg lisans yazısı çıkarıldı.")
        }
        return ImportedDocument(title: title.isEmpty ? "Kitap" : title, chapters: chapters, warnings: warnings, missing: missing)
    }

    private static func collectNavTitles(_ html: String, navBase: String, into titles: inout [String: String]) {
        var inTOC = false
        var depth = 0
        var href: String?
        var label = ""
        for token in MarkupScanner.tokens(html) {
            switch token {
            case .open(let name, let a, _):
                if name == "nav" { depth += 1; if a["type"]?.contains("toc") == true { inTOC = true } }
                if inTOC, name == "a" { href = a["href"]; label = "" }
            case .text(let t): if inTOC, href != nil { label += t }
            case .close(let name):
                if inTOC, name == "a", let h = href {
                    let clean = (h.components(separatedBy: "#")[0]).removingPercentEncoding ?? h
                    var parts: [String] = []
                    for part in (navBase.isEmpty ? clean : navBase + "/" + clean).split(separator: "/") {
                        if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(String(part)) }
                    }
                    let path = parts.joined(separator: "/")
                    let cleaned = MarkupScanner.decodeEntities(label).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    if titles[path] == nil, !cleaned.isEmpty { titles[path] = cleaned }
                    href = nil
                }
                if name == "nav" { depth -= 1; if depth <= 0 { inTOC = false } }
            }
        }
    }

    private static func collectNCXTitles(_ xml: String, ncxBase: String, into titles: inout [String: String]) {
        var label = ""
        var inLabel = false
        var pendingLabel: String?
        for token in MarkupScanner.tokens(xml) {
            switch token {
            case .open(let name, let a, _):
                if name == "navlabel" { inLabel = true; label = "" }
                if name == "content", let src = a["src"], let l = pendingLabel {
                    let clean = (src.components(separatedBy: "#")[0]).removingPercentEncoding ?? src
                    var parts: [String] = []
                    for part in (ncxBase.isEmpty ? clean : ncxBase + "/" + clean).split(separator: "/") {
                        if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(String(part)) }
                    }
                    let path = parts.joined(separator: "/")
                    if titles[path] == nil { titles[path] = l }
                    pendingLabel = nil
                }
            case .text(let t): if inLabel { label += t }
            case .close(let name):
                if name == "navlabel" {
                    inLabel = false
                    let cleaned = MarkupScanner.decodeEntities(label).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    pendingLabel = cleaned.isEmpty ? nil : cleaned
                }
            }
        }
    }
}

/// XHTML/HTML → plain text with paragraph breaks.
public enum HTMLText {
    private static let blockTags: Set<String> = ["p", "div", "section", "article", "li", "tr", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "figure", "figcaption", "table", "ul", "ol", "dd", "dt"]
    private static let skipTags: Set<String> = ["head", "script", "style", "svg", "nav"]

    public static func extract(_ html: String) -> (text: String, heading: String?) {
        var out = ""
        var heading: String?
        var skipDepth = 0
        var inHeading = false
        var headingBuffer = ""
        for token in MarkupScanner.tokens(html) {
            switch token {
            case .open(let name, _, let selfClosing):
                if skipTags.contains(name) { if !selfClosing { skipDepth += 1 }; continue }
                if skipDepth > 0 { continue }
                if name == "br" { out += "\n" }
                else if blockTags.contains(name) { out += "\n\n" }
                if heading == nil, ["h1", "h2", "h3"].contains(name), !selfClosing { inHeading = true; headingBuffer = "" }
            case .close(let name):
                if skipTags.contains(name) { skipDepth = max(0, skipDepth - 1); continue }
                if skipDepth > 0 { continue }
                if blockTags.contains(name) { out += "\n\n" }
                if inHeading, ["h1", "h2", "h3"].contains(name) {
                    inHeading = false
                    let cleaned = MarkupScanner.decodeEntities(headingBuffer).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    if !cleaned.isEmpty { heading = cleaned }
                }
            case .text(let t):
                if skipDepth > 0 { continue }
                let decoded = MarkupScanner.decodeEntities(t)
                let squeezed = decoded.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
                out += squeezed
                if inHeading { headingBuffer += squeezed }
            }
        }
        // collapse runs of spaces and >2 newlines
        let lines = out.components(separatedBy: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
        var result: [String] = []
        var blank = 0
        for line in lines.indices {
            if lines[line].isEmpty { blank += 1; if blank <= 1 { result.append("") } } else { blank = 0; result.append(lines[line]) }
        }
        return (result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), heading)
    }
}
