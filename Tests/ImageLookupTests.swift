// Run from the repository root with:
// xcrun swiftc ImageLookup.swift Tests/ImageLookupTests.swift -o /tmp/bkrs-ocr-tests && /tmp/bkrs-ocr-tests
import AppKit

@main
@MainActor
enum ImageLookupTests {
    static func main() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        board.setString("学习", forType: .string)
        precondition(ClipboardImage.read(from: board) == nil)

        for (sample, expected) in [("学习", "学习"), ("漢語學習", "漢語學習"),
                                   ("你好，世界！", "你好世界"), ("Hello", "")] {
            board.clearContents()
            board.setData(png(sample), forType: .png)
            let result = try await ClipboardImage.read(from: board)?.recognizeChinese()
            precondition(result == expected, "Unexpected OCR result for \(sample): \(String(describing: result))")
        }

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try png("北京").write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        board.clearContents()
        board.writeObjects([file as NSURL])
        let result = try await ClipboardImage.read(from: board)?.recognizeChinese()
        precondition(result == "北京")

        do {
            _ = try await ClipboardImage.data(Data()).recognizeChinese()
            preconditionFailure("Accepted an invalid image")
        } catch CocoaError.fileReadCorruptFile {}
        print("Image lookup tests passed")
    }

    private static func png(_ sample: String) -> Data {
        let size = NSSize(width: (sample.count + 1) * 64, height: 154)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (sample as NSString).draw(at: NSPoint(x: 32, y: 32), withAttributes: [
                .font: NSFont(name: "PingFangSC-Regular", size: 64)!,
                .foregroundColor: NSColor.black,
            ])
            return true
        }
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return bitmap.representation(using: .png, properties: [:])!
    }
}
