import Foundation

struct SaveFolderAuthorization: Equatable {
    var url: URL
    var bookmark: Data
    var isStale: Bool
    var displayPath: String { url.path }
}

enum FileAccessError: Error, Equatable {
    case authorizationMissing
    case folderUnavailable(String)
    case writeFailed(String)
    case encodingFailed(String)

    var userFacingReason: String {
        switch self {
        case .authorizationMissing: AppLocalization.string("save_failure.authorization_missing", defaultValue: "DoraZoom no longer has permission to write to your chosen folder.")
        case .folderUnavailable(let path): AppLocalization.string("save_failure.folder_unavailable", defaultValue: "The folder is missing or not writable:") + " " + path
        case .writeFailed(let reason): AppLocalization.string("save_failure.write_failed", defaultValue: "The image could not be written:") + " " + reason
        case .encodingFailed(let reason): AppLocalization.string("save_failure.encoding_failed", defaultValue: "The image could not be encoded:") + " " + reason
        }
    }
}

@MainActor protocol SaveFolderBookmarkStoring: AnyObject { var storedBookmark: Data? { get set } }

@MainActor
final class UserDefaultsSaveFolderBookmarkStore: SaveFolderBookmarkStoring {
    static let defaultsKey = "snipSaveDirectoryBookmark"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var storedBookmark: Data? {
        get { defaults.data(forKey: Self.defaultsKey) }
        set { defaults.set(newValue, forKey: Self.defaultsKey) }
    }
}

@MainActor
final class FileAccessService {
    private let store: SaveFolderBookmarkStoring
    private let makeBookmark: @MainActor @Sendable (URL) throws -> Data
    private let resolveBookmark: @MainActor @Sendable (Data) throws -> (url: URL, isStale: Bool)
    private let acquireAccess: @MainActor @Sendable (URL) -> Bool
    private let releaseAccess: @MainActor @Sendable (URL) -> Void

    init(
        store: SaveFolderBookmarkStoring = UserDefaultsSaveFolderBookmarkStore(),
        makeBookmark: @escaping @MainActor @Sendable (URL) throws -> Data = FileAccessService.securityScopedBookmark,
        resolveBookmark: @escaping @MainActor @Sendable (Data) throws -> (url: URL, isStale: Bool) = FileAccessService.resolveSecurityScopedBookmark,
        acquireAccess: @escaping @MainActor @Sendable (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        releaseAccess: @escaping @MainActor @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.store = store; self.makeBookmark = makeBookmark; self.resolveBookmark = resolveBookmark
        self.acquireAccess = acquireAccess; self.releaseAccess = releaseAccess
    }

    static func securityScopedBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolveSecurityScopedBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }

    var hasStoredAuthorization: Bool { store.storedBookmark != nil }

    func grantAccess(to url: URL) throws -> SaveFolderAuthorization {
        do {
            let bookmark = try makeBookmark(url)
            store.storedBookmark = bookmark
            return SaveFolderAuthorization(url: url, bookmark: bookmark, isStale: false)
        } catch { throw FileAccessError.authorizationMissing }
    }

    func resolveAuthorization() throws -> SaveFolderAuthorization {
        guard let data = store.storedBookmark else { throw FileAccessError.authorizationMissing }
        let resolved: (url: URL, isStale: Bool)
        do { resolved = try resolveBookmark(data) }
        catch { store.storedBookmark = nil; throw FileAccessError.authorizationMissing }
        if resolved.isStale, let refreshed = try? makeBookmark(resolved.url) { store.storedBookmark = refreshed }
        return SaveFolderAuthorization(url: resolved.url, bookmark: store.storedBookmark ?? data, isStale: resolved.isStale)
    }

    func clearAuthorization() { store.storedBookmark = nil }

    func withAuthorizedFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let url = try resolveAuthorization().url
        let acquired = acquireAccess(url)
        defer { if acquired { releaseAccess(url) } }
        return try body(url)
    }
}
