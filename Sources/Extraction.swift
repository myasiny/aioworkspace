import Foundation
import PDFKit
import Vision
import AppKit
import CryptoKit
import ImageIO
import AVFoundation
import Speech

struct ExtractedSource { var text: String; var complete: Bool; var notice: String?; var images: [String] = [] }
struct SourceTextExcerpt {
    let text: String
    let isTruncated: Bool

    init(_ source: String) {
        let scalars = source.unicodeScalars
        var lines = 1
        let visible = scalars.prefix(8_000).prefix { scalar in
            if scalar == "\n" { lines += 1 }
            return lines <= 160
        }
        text = String(visible)
        isTruncated = visible.endIndex != scalars.endIndex
    }
}

enum Extraction {
    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func previewImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
    static func imageText(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
    static func extract(_ url: URL, localeID: String = "en-US") async throws -> ExtractedSource {
        let ext = url.pathExtension.lowercased()
        if ["mp3", "m4a", "wav", "aiff", "mp4", "mov", "m4v"].contains(ext) {
            return try await transcribeMedia(url, localeID: localeID)
        }
        if ext == "ipynb" { return try notebook(url) }
        if ["png", "jpg", "jpeg", "heic", "tif", "tiff", "webp"].contains(ext) {
            return try await Task.detached {
                guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw MemoryError("This image could not be read.") }
                let text = try imageText(image)
                return ExtractedSource(text: "Image OCR (visual interpretation also required):\n\n\(text)", complete: true, notice: "Image is supplied to Codex for visual interpretation. OCR alone does not describe diagrams.", images: [url.path])
            }.value
        }
        if ext == "pdf" {
            return try await Task.detached {
                guard let doc = PDFDocument(url: url), !doc.isLocked else { throw MemoryError("The PDF is locked or unreadable. Its source is retained.") }
                guard doc.pageCount <= 500 else { throw MemoryError("This PDF has more than 500 pages. Split it into smaller documents before importing.") }
                var pages: [String] = []; var ocr = false
                for index in 0..<doc.pageCount {
                    guard let page = doc.page(at: index) else { continue }
                    var text = page.string ?? ""
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ocr = true
                        let image = page.thumbnail(of: NSSize(width: 1800, height: 2400), for: .mediaBox)
                        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { text = try imageText(cg) }
                    }
                    pages.append("## Page \(index + 1)\n\n\(text.isEmpty ? "[No text detected; inspect page visually]" : text)")
                }
                return ExtractedSource(text: pages.joined(separator: "\n\n"), complete: false,
                    notice: "PDF text\(ocr ? " and local OCR" : "") extracted. Embedded diagrams and layout may contain additional meaning. The original is retained for review.")
            }.value
        }
        if ["doc", "docx", "rtf", "odt"].contains(ext) {
            let result = try await Commands.run("/usr/bin/textutil", ["-convert", "txt", "-stdout", url.path])
            guard result.status == 0, !result.text.isEmpty else { throw MemoryError("The document could not be converted. Its source is retained.") }
            return ExtractedSource(text: result.text, complete: false, notice: "Document text extracted. Embedded objects and formatting are retained in the original until reviewed.")
        }
        if ["pptx", "xlsx"].contains(ext) {
            let listing = try await Commands.run("/usr/bin/unzip", ["-Z1", url.path])
            guard listing.status == 0 else { throw MemoryError("Could not read the Office archive.") }
            let paths = listing.text.split(separator: "\n").map(String.init).filter {
                ext == "pptx" ? ($0.hasPrefix("ppt/slides/slide") || $0.hasPrefix("ppt/notesSlides/notesSlide")) && $0.hasSuffix(".xml") : ($0 == "xl/sharedStrings.xml" || $0 == "xl/workbook.xml" || $0.hasPrefix("xl/worksheets/sheet")) && $0.hasSuffix(".xml")
            }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            var parts: [String] = []
            for path in paths {
                let output = try await Commands.run("/usr/bin/unzip", ["-p", url.path, path])
                let parser = XMLText(); let xml = XMLParser(data: Data(output.text.utf8)); xml.delegate = parser
                if xml.parse() { parts.append("## \(path)\n\n\(parser.text)") }
            }
            guard !parts.isEmpty else { throw MemoryError("No readable text was found in this Office file.") }
            return ExtractedSource(text: parts.joined(separator: "\n\n"), complete: false, notice: "Office text extracted. Slides may include unparsed diagrams; sheet values may reference shared strings and formulas. Original retained until reviewed.")
        }
        if ext == "zip" { throw MemoryError("Saved as a ZIP attachment. Import the expanded folder to generate notes from its files.") }
        guard let text = try readableText(url), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MemoryError("No readable text or supported media was found.")
        }
        if ext == "svg" {
            return ExtractedSource(text: text, complete: false, notice: "SVG markup extracted. Review the rendered image for visual details.")
        }
        return ExtractedSource(text: text, complete: true, notice: nil)
    }

    static func readableText(_ url: URL) throws -> String? {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 8_000_000 else { throw MemoryError("Text extraction is limited to 8 MB per file. Split it to generate AI notes.") }
        let bytes = try Data(contentsOf: url)
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            return String(data: bytes, encoding: .utf32)
        }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: bytes, encoding: .utf16)
        }
        guard !bytes.contains(0) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    private static func notebook(_ url: URL) throws -> ExtractedSource {
        guard let text = try readableText(url),
              let payload = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let cells = payload["cells"] as? [[String: Any]] else { throw MemoryError("The notebook could not be read.") }
        func lines(_ value: Any?) -> String {
            (value as? [String])?.joined() ?? value as? String ?? ""
        }
        let parts: [String] = cells.enumerated().compactMap { index, cell in
            let source = lines(cell["source"])
            let outputs = (cell["outputs"] as? [[String: Any]] ?? []).map { output in
                lines(output["text"] ?? (output["data"] as? [String: Any])?["text/plain"])
            }.filter { !$0.isEmpty }
            guard !source.isEmpty || !outputs.isEmpty else { return nil }
            let kind = (cell["cell_type"] as? String) ?? "source"
            let outputSection = outputs.isEmpty ? "" : "\n\nText output\n\n" + outputs.joined(separator: "\n\n")
            return "## Cell \(index + 1) · \(kind)\n\n\(source)\(outputSection)"
        }
        guard !parts.isEmpty else { throw MemoryError("The notebook has no readable cells.") }
        return ExtractedSource(text: parts.joined(separator: "\n\n"), complete: false,
                               notice: "Notebook cells and text outputs extracted. Review charts and other embedded outputs in the original.")
    }

    private static func transcribeMedia(_ url: URL, localeID: String) async throws -> ExtractedSource {
        let video = ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("YasinJr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let audio: AVAudioFile
        if let direct = try? AVAudioFile(forReading: url), direct.length > 0 {
            audio = direct
        } else if video {
            let asset = AVURLAsset(url: url)
            guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty,
                  let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw MemoryError("This video has no readable audio track.")
            }
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let audioURL = temporary.appendingPathComponent("audio.m4a")
            try await exporter.export(to: audioURL, as: .m4a)
            audio = try AVAudioFile(forReading: audioURL)
        } else { throw MemoryError("This audio file could not be read.") }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID)) else {
            throw MemoryError("On-device transcription is unavailable for the selected language.")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task {
            var lines: [String] = []
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds
                let timestamp = start.isFinite ? Int(max(0, start)) : 0
                lines.append(String(format: "[%02d:%02d] %@", timestamp / 60, timestamp % 60, text))
            }
            return lines.joined(separator: "\n")
        }
        do {
            try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
            let transcript = try await collect.value
            guard !transcript.isEmpty else { throw MemoryError("No speech was detected in this file.") }
            return ExtractedSource(text: transcript, complete: false,
                notice: video ? "On-device speech transcript. The video remains available for visual review." : "On-device speech transcript. Review against the audio before removing the source.")
        } catch {
            collect.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
private final class XMLText: NSObject, XMLParserDelegate {
    var text = ""
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if ["a:p", "a:t", "t", "v", "row", "w:p"].contains(elementName) { text += "\n" }
    }
}
