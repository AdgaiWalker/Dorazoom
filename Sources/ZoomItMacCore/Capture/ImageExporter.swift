import AppKit
import UniformTypeIdentifiers

enum SaveOutcome: Equatable { case saved(URL), failed(FileAccessError) }

@MainActor
enum ImageExporter {
    @discardableResult
    static func copyToPasteboard(_ image: CGImage) -> Int {
        let rep = NSBitmapImageRep(cgImage: image), pb = NSPasteboard.general
        pb.clearContents()
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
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

    static func presentSavePanel(for image: CGImage) {
        guard let png = pngData(for: image) else {
            presentSaveFailure(.encodingFailed("PNG encoding returned no data"), for: image, fileAccess: FileAccessService())
            return
        }
        while true {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedFilename()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                return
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
                if alert.runModal() != .alertFirstButtonReturn { return }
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

    static func pngData(for image: CGImage) -> Data? { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }

    private static func fail(_ error: FileAccessError, image: CGImage, fileAccess: FileAccessService) -> SaveOutcome {
        presentSaveFailure(error, for: image, fileAccess: fileAccess); return .failed(error)
    }

    static func presentSaveFailure(_ error: FileAccessError, for image: CGImage, fileAccess: FileAccessService) {
        copyToPasteboard(image); NSApp.activate(ignoringOtherApps: true)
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

    static func suggestedFilename() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmmss"
        return "\(AppInfo.productName) \(f.string(from: Date())).png"
    }
}
