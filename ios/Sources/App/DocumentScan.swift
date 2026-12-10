import SwiftUI
import VisionKit
import Vision
import UIKit

struct DocumentScanner: UIViewControllerRepresentable {
    let finish: (VNDocumentCameraScan?) -> Void
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let finish: (VNDocumentCameraScan?) -> Void
        init(_ finish: @escaping (VNDocumentCameraScan?) -> Void) { self.finish = finish }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { finish(scan) }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finish(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { finish(nil) }
    }
}
enum DocumentScan {
    static func save(_ scan: VNDocumentCameraScan, owner: String, recognize: Bool) throws {
        guard scan.pageCount > 0, scan.pageCount <= 50 else { throw StudyFileError.invalidFile }
        let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: temp) { context in
            for index in 0..<scan.pageCount {
                context.beginPage()
                let image = scan.imageOfPage(at: index)
                let scale = min((bounds.width - 32) / image.size.width, (bounds.height - 32) / image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
            }
        }
        let name = "Конспект-" + String(UUID().uuidString.prefix(8))
        _ = try StudyFiles.save(temp, name: name + ".pdf", owner: owner)
        if recognize {
            var pages = [String]()
            for index in 0..<scan.pageCount {
                guard let image = scan.imageOfPage(at: index).cgImage else { continue }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.automaticallyDetectsLanguage = true
                try VNImageRequestHandler(cgImage: image).perform([request])
                pages.append(request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? "")
            }
            let text = pages.joined(separator: "\n\n")
            if !text.isEmpty {
                let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
                defer { try? FileManager.default.removeItem(at: target) }
                try Data(text.utf8).write(to: target, options: [.atomic, .completeFileProtection])
                _ = try StudyFiles.save(target, name: name + ".txt", owner: owner)
            }
        }
    }
}
