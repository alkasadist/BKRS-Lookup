import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum ClipboardImage: Sendable {
    case file(URL)
    case data(Data)

    @MainActor
    static func read(from pasteboard: NSPasteboard) -> ClipboardImage? {
        // Finder can also put a filename or icon on the pasteboard. Use the original file.
        if pasteboard.types?.contains(.fileURL) == true {
            let options: [NSPasteboard.ReadingOptionKey: Any] = [
                .urlReadingFileURLsOnly: true,
                .urlReadingContentsConformToTypes: [UTType.image.identifier],
            ]
            guard let url = pasteboard.readObjects(forClasses: [NSURL.self], options: options)?.first as? URL
            else { return nil }
            return .file(url)
        }
        for type in pasteboard.types ?? [] where UTType(type.rawValue)?.conforms(to: .image) == true {
            if let data = pasteboard.data(forType: type) { return .data(data) }
        }
        return nil
    }

    func recognizeChinese() async throws -> String {
        try Task.checkCancellation()
        let source: CGImageSource?
        switch self {
        case .file(let url): source = CGImageSourceCreateWithURL(url as CFURL, nil)
        case .data(let data): source = CGImageSourceCreateWithData(data as CFData, nil)
        }
        // Apply the camera orientation and limit memory use for large photos.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }

        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant"]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined()
        return text.replacingOccurrences(of: #"[^\p{Han}]"#, with: "", options: .regularExpression)
    }
}
