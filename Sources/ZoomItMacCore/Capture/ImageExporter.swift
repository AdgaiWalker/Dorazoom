import AppKit
import ImageIO
import UniformTypeIdentifiers

enum SaveOutcome: Equatable { case saved(URL), failed(FileAccessError) }

/// Provides `.tiff` on demand only when a receiving app explicitly asks for TIFF
/// instead of `.png`, eliminating eager 30–60 MB TIFF encoding on every screenshot copy.
private final class LazyImagePasteboardProvider: NSObject, NSPasteboardItemDataProvider {
    private let image: CGImage

    init(image: CGImage) {
        self.image = image
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff else { return }
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }
}

@MainActor
enum ImageExporter {
    private static let filenameDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f
    }()

    @discardableResult
    static func copyToPasteboard(_ image: CGImage, preencodedPNG: Data? = nil) -> Int {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if let png = preencodedPNG ?? pngData(for: image) {
            item.setData(png, forType: .png)
        }
        // Register lazy TIFF provider so legacy apps requesting TIFF still get full fidelity
        // without paying the 30–60 MB TIFF encode/copy cost during normal PNG paste flows.
        let tiffProvider = LazyImagePasteboardProvider(image: image)
        item.setDataProvider(tiffProvider, forTypes: [.tiff])
        pb.writeObjects([item])
        return pb.changeCount
    }

    @discardableResult
    static func copyStringToPasteboard(_ value: String) -> Int {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        return pb.changeCount
    }

    static func saveImage(
        _ image: CGImage,
        settings: AppSettings,
        fileAccess: FileAccessService = FileAccessService(),
        onWillShowSaveDialog: (() -> Void)? = nil
    ) {
        if settings.copySnipToClipboardOnSave { copyToPasteboard(image) }
        if settings.saveSnipToDirectory {
            writeToDirectory(image, directoryPath: settings.snipSaveDirectory, fileAccess: fileAccess)
        } else {
            onWillShowSaveDialog?()
            presentSavePanel(for: image)
        }
    }

    @discardableResult
    static func presentSavePanel(for image: CGImage) -> URL? {
        guard let png = pngData(for: image) else {
            presentSaveFailure(.encodingFailed("PNG encoding returned no data"), for: image, fileAccess: FileAccessService())
            return nil
        }
        while true {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedFilename()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            AppPresentation.activateAppIfInteractive()
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            do {
                try png.write(to: url, options: .atomic)
                return url
            } catch {
                copyToPasteboard(image)
                let alert = NSAlert()
                alert.messageText = AppLocalization.string("save_failure.title", defaultValue: "DoraZoom could not save the image")
                alert.informativeText = error.localizedDescription + "\n\n" + AppLocalization.string(
                    "save_failure.clipboard_notice",
                    defaultValue: "The image is on the clipboard, so it is not lost."
                )
                alert.addButton(withTitle: AppLocalization.string("save_failure.save_as", defaultValue: "Save As…"))
                alert.addButton(withTitle: AppLocalization.string("common.cancel", defaultValue: "Cancel"))
                if alert.runModal() != .alertFirstButtonReturn { return nil }
            }
        }
    }

    @discardableResult
    static func writeToDirectory(_ image: CGImage, directoryPath: String, fileAccess: FileAccessService = FileAccessService()) -> SaveOutcome {
        guard let png = pngData(for: image) else { return fail(.encodingFailed("PNG encoding returned no data"), image: image, fileAccess: fileAccess) }
        do {
            let url = fileAccess.hasStoredAuthorization
                ? try fileAccess.withAuthorizedFolder { try write(png, into: $0) }
                : try write(png, into: resolvedSaveDirectory(directoryPath))
            return .saved(url)
        } catch let error as FileAccessError { return fail(error, image: image, fileAccess: fileAccess) }
        catch { return fail(.writeFailed(error.localizedDescription), image: image, fileAccess: fileAccess) }
    }

    static func write(_ png: Data, into folder: URL) throws -> URL {
        let fm = FileManager.default
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch { throw FileAccessError.folderUnavailable(folder.path) }
        guard fm.isWritableFile(atPath: folder.path) else { throw FileAccessError.folderUnavailable(folder.path) }
        let url = folder.appendingPathComponent(suggestedFilename())
        do { try png.write(to: url, options: .atomic) } catch { throw FileAccessError.writeFailed(error.localizedDescription) }
        return url
    }

    /// Encodes a `CGImage` directly to PNG via ImageIO without `NSBitmapImageRep` double-copy,
    /// preserving embedded wide-gamut ICC profiles (Display P3).
    static func pngData(for image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func fail(_ error: FileAccessError, image: CGImage, fileAccess: FileAccessService) -> SaveOutcome {
        presentSaveFailure(error, for: image, fileAccess: fileAccess); return .failed(error)
    }

    static func presentSaveFailure(_ error: FileAccessError, for image: CGImage, fileAccess: FileAccessService) {
        copyToPasteboard(image); AppPresentation.activateAppIfInteractive()
        let alert = NSAlert()
        alert.messageText = AppLocalization.string("save_failure.title", defaultValue: "DoraZoom could not save the image")
        alert.informativeText = error.userFacingReason + "\n\n" + AppLocalization.string("save_failure.clipboard_notice", defaultValue: "The image is on the clipboard, so it is not lost.")
        alert.addButton(withTitle: AppLocalization.string("save_failure.choose_folder", defaultValue: "Choose Folder Again…"))
        alert.addButton(withTitle: AppLocalization.string("save_failure.save_as", defaultValue: "Save As…"))
        alert.addButton(withTitle: AppLocalization.string("common.cancel", defaultValue: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let url = chooseSaveDirectory() else { return }
            _ = try? fileAccess.grantAccess(to: url)
            writeToDirectory(image, directoryPath: url.path, fileAccess: fileAccess)
        case .alertSecondButtonReturn: presentSavePanel(for: image)
        default: break
        }
    }

    static func chooseSaveDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = AppLocalization.string("common.choose", defaultValue: "Choose")
        panel.title = AppLocalization.string("save_failure.choose_folder.title", defaultValue: "DoraZoom: Choose Save Folder")
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func resolvedSaveDirectory(_ directoryPath: String) -> URL {
        let trimmed = directoryPath.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? defaultSaveDirectory() : URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
    }

    static func defaultSaveDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    static func makeSnipExecutor(
        settings: AppSettings,
        fileAccess: FileAccessService,
        presentSavePanel: ((CGImage) -> Void)? = nil
    ) -> SnipExportExecutor<CGImage> {
        SnipExportExecutor<CGImage>(
            copyToPasteboard: { copyToPasteboard($0) },
            writeToDirectory: { writeToDirectory($0, directoryPath: settings.snipSaveDirectory, fileAccess: fileAccess) },
            presentSavePanel: { if let presentSavePanel { presentSavePanel($0) } else { _ = Self.presentSavePanel(for: $0) } },
            copyOCR: { OcrService.recognizeAndCopy($0, completion: $1) }
        )
    }

    nonisolated static func filenameTimestamp(for date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        return f.string(from: date)
    }

    static func suggestedFilename() -> String {
        "\(AppInfo.productName) \(filenameDateFormatter.string(from: Date())).png"
    }
}
