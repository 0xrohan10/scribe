import Foundation

struct LinearKeyStore {
    let directory: URL
    private var file: URL { directory.appending(path: "api-key") }

    var isConfigured: Bool { FileManager.default.fileExists(atPath: file.path) }

    func load() throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

    func save(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let temporary = directory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        guard manager.createFile(atPath: temporary.path, contents: Data(key.utf8), attributes: [.posixPermissions: 0o600]),
              rename(temporary.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func remove() throws {
        try FileManager.default.removeItem(at: file)
    }
}
