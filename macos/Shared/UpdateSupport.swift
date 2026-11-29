import Foundation
import CryptoKit

struct UpdateInstallResult: Codable {
    let success: Bool; let version: String; let message: String
}

struct UpdateFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ReleaseVersion: Comparable, Equatable {
    let parts: [Int]
    let text: String
    init?(_ value: String) {
        let text = value.hasPrefix("v") ? String(value.dropFirst()) : value
        let fields = text.split(separator:".",omittingEmptySubsequences:false)
        guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }),
              fields.allSatisfy({ $0.count == 1 || $0.first != "0" }) else { return nil }
        let parts = fields.compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.parts = parts; self.text = text
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.parts == rhs.parts }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String; let browser_download_url: URL; let size: Int64; let digest: String?
    }
    let tag_name: String; let html_url: URL; let body: String?; let draft: Bool; let prerelease: Bool
    let assets: [Asset]
}

struct AvailableUpdate {
    static let repository = "HarryJLS/Hzip-tool"
    static let latestURL = URL(string:"https://api.github.com/repos/\(repository)/releases/latest")!
    static let releasesURL = URL(string:"https://github.com/\(repository)/releases")!
    let version: ReleaseVersion; let asset: GitHubRelease.Asset; let checksumAsset: GitHubRelease.Asset?
    let pageURL: URL; let notes: String
    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.0.0" }
    static func trustedDownload(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.user == nil && url.password == nil && url.port == nil &&
        url.path.hasPrefix("/\(repository)/releases/download/")
    }
    static func select(_ release: GitHubRelease, current: String, architecture: String) throws -> AvailableUpdate? {
        guard !release.draft, !release.prerelease else { return nil }
        guard let version = ReleaseVersion(release.tag_name), let installed = ReleaseVersion(current) else {
            throw UpdateFailure("版本号无效，正式版本应使用 v数字.数字.数字。")
        }
        guard version > installed else { return nil }
        let name = "Hzip-tool-\(version.text)-macOS-\(architecture).zip"
        guard let asset = release.assets.first(where:{ $0.name == name }), trustedDownload(asset.browser_download_url),
              asset.size > 0, asset.size <= 200 * 1024 * 1024 else {
            throw UpdateFailure("新版尚未提供适用于本机的 ZIP 安装包，请稍后再试。")
        }
        let checksum = release.assets.first { $0.name == "SHA256SUMS.txt" }
        if digest(asset.digest) == nil {
            guard let checksum = checksum, trustedDownload(checksum.browser_download_url), checksum.size > 0, checksum.size < 64 * 1024 else {
                throw UpdateFailure("新版缺少 SHA-256 校验信息，无法自动安装。")
            }
        }
        let page = URL(string:"https://github.com/\(repository)/releases/tag/\(release.tag_name)")!
        return AvailableUpdate(version:version,asset:asset,checksumAsset:checksum,pageURL:page,notes:release.body ?? "")
    }
    static func digest(_ value: String?) -> String? {
        guard let value = value, value.hasPrefix("sha256:") else { return nil }
        return validHash(String(value.dropFirst(7)))
    }
    static func validHash(_ value: String) -> String? {
        guard value.count == 64, value.allSatisfy({ "0123456789abcdefABCDEF".contains($0) }) else { return nil }
        return value.lowercased()
    }
    static func checksum(_ text: String, filename: String) throws -> String {
        let matches = text.split(whereSeparator:\.isNewline).compactMap { line -> String? in
            let fields = line.split(maxSplits:1,whereSeparator:\.isWhitespace)
            guard fields.count == 2, String(fields[1]).trimmingCharacters(in:.whitespaces).trimmingCharacters(in:CharacterSet(charactersIn:"*")) == filename else { return nil }
            return validHash(String(fields[0]))
        }
        guard matches.count == 1 else { throw UpdateFailure("安装包的 SHA-256 校验信息无效。") }
        return matches[0]
    }
    static func verifyHash(_ url: URL, expected: String) throws {
        let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount:1024 * 1024), !data.isEmpty { hash.update(data:data) }
        let actual = hash.finalize().map { String(format:"%02x",$0) }.joined()
        guard actual == expected else { throw UpdateFailure("安装包校验失败，旧版未修改。请重新下载。") }
    }
}

enum UpdateTools {
    @discardableResult static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath:executable); process.arguments = arguments
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        let text = String(data:data,encoding:.utf8) ?? ""
        guard process.terminationStatus == 0 else { throw UpdateFailure("\(URL(fileURLWithPath:executable).lastPathComponent) 执行失败：\(text.prefix(1200))") }
        return text
    }
    static func validateArchiveEntries(_ text: String) throws {
        let entries = text.split(whereSeparator:\.isNewline)
        guard !entries.isEmpty, entries.count < 10000, entries.allSatisfy({ entry in
            let path = String(entry)
            let parts = path.split(separator:"/",omittingEmptySubsequences:false)
            let allowedRoot = path.hasPrefix("Hzip-tool.app/") || path == "__MACOSX/" ||
                path.hasPrefix("__MACOSX/Hzip-tool.app/") || path == "__MACOSX/._Hzip-tool.app"
            return allowedRoot && !path.contains("\\") &&
                !parts.contains("..") && !parts.contains(".") && !path.contains("\0")
        }) else { throw UpdateFailure("安装包目录结构无效。") }
    }
    static func extract(_ archive: URL, to directory: URL) throws -> URL {
        try validateArchiveEntries(run("/usr/bin/zipinfo",["-1",archive.path]))
        let details = try run("/usr/bin/zipinfo",["-l",archive.path])
        let pattern = try NSRegularExpression(pattern:"[0-9]+ files?, ([0-9]+) bytes uncompressed")
        guard let match = pattern.firstMatch(in:details,range:NSRange(details.startIndex...,in:details)),
              let range = Range(match.range(at:1),in:details), let expandedSize = Int64(details[range]),
              expandedSize <= 1024*1024*1024 else { throw UpdateFailure("安装包展开大小无效或超过 1 GB。") }
        guard !details.split(whereSeparator:\.isNewline).contains(where:{ $0.first == "l" }) else {
            throw UpdateFailure("安装包包含不支持的符号链接。")
        }
        try run("/usr/bin/ditto",["-x","-k",archive.path,directory.path])
        return directory.appendingPathComponent("Hzip-tool.app")
    }
    static func validateApp(_ app: URL, version: String, architecture: String = AvailableUpdate.architecture) throws {
        let fm = FileManager.default
        guard app.isFileURL, app.pathExtension == "app", let bundle = Bundle(url:app),
              bundle.bundleIdentifier == "local.fastzip.lite",
              bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String == version,
              bundle.object(forInfoDictionaryKey:"CFBundleExecutable") as? String == "HzipTool",
              let minimum = bundle.object(forInfoDictionaryKey:"LSMinimumSystemVersion") as? String else {
            throw UpdateFailure("安装包的应用标识或版本不匹配。")
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        guard minimum.compare(system,options:.numeric) != .orderedDescending else { throw UpdateFailure("新版需要 macOS \(minimum) 或以上。") }
        for relative in ["Contents/MacOS/HzipTool","Contents/MacOS/fastzip-core","Contents/MacOS/7zz","Contents/PlugIns/Hzip Finder.appex/Contents/MacOS/HzipFinder","Contents/MacOS/HzipUpdater"] {
            let binary = app.appendingPathComponent(relative)
            guard fm.isExecutableFile(atPath:binary.path) else { throw UpdateFailure("安装包缺少必要程序。") }
            try run("/usr/bin/lipo",[binary.path,"-verify_arch",architecture])
        }
        try run("/usr/bin/codesign",["--verify","--deep","--strict",app.path])
    }
}

/// All moves stay on the destination volume. The running app exits before this transaction starts.
enum UpdateTransaction {
    static func install(source: URL, target: URL, validate: (URL) throws -> Void, activate: (URL) throws -> Void) throws {
        let fm = FileManager.default, parent = target.deletingLastPathComponent()
        guard source.standardizedFileURL != target.standardizedFileURL, target.pathExtension == "app",
              fm.fileExists(atPath:target.path), fm.isWritableFile(atPath:parent.path), fm.isWritableFile(atPath:target.path) else {
            throw UpdateFailure("应用目录不可写，请将应用安装到可写的应用程序目录后重试。")
        }
        let token = UUID().uuidString
        let staged = parent.appendingPathComponent(".Hzip-update-\(token).app")
        let backup = parent.appendingPathComponent(".Hzip-previous-\(token)")
        defer { try? fm.removeItem(at:staged) }
        try validate(source)
        try fm.copyItem(at:source,to:staged)
        // Bundle inspection needs the .app suffix even for the temporary copy.
        try validate(staged)
        try fm.moveItem(at:target,to:backup)
        do {
            try fm.moveItem(at:staged,to:target)
            try validate(target)
            try activate(target)
        } catch {
            do {
                if fm.fileExists(atPath:target.path) { try fm.removeItem(at:target) }
                try fm.moveItem(at:backup,to:target)
            } catch { throw UpdateFailure("更新失败且无法恢复旧版。旧版保留在 \(backup.path)。\n\(error.localizedDescription)") }
            throw error
        }
        try? fm.removeItem(at:backup)
    }
}
