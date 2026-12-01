import Foundation

/// A Finder menu action carries only a command and local file paths to the app.
struct FinderRequest {
    static let commands: Set<String> = [
        "zip", "7z", "pack-zip", "pack-7z", "separate-zip", "separate-7z",
        "separate-pack-zip", "separate-pack-7z", "encrypt-zip", "encrypt-7z",
        "custom", "extract", "extract-current", "extract-trash",
        "extract-current-trash", "preview", "password", "show",
    ]
    static let backgroundCommands: Set<String> = [
        "zip", "7z", "pack-zip", "pack-7z", "separate-zip", "separate-7z",
        "separate-pack-zip", "separate-pack-7z", "extract", "extract-current",
        "extract-trash", "extract-current-trash",
    ]
    static func runsInBackground(_ command: String) -> Bool {
        backgroundCommands.contains(command)
    }
    let command: String
    let urls: [URL]

    init(command: String, urls: [URL]) {
        self.command = command
        self.urls = urls
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "hzip-tool"
        components.host = "archive"
        components.queryItems = [URLQueryItem(name:"command",value:command)] +
            urls.map { URLQueryItem(name:"path",value:$0.path) }
        return components.url!
    }

    init?(url: URL) {
        guard let components = URLComponents(url:url,resolvingAgainstBaseURL:false),
              components.scheme == "hzip-tool", components.host == "archive",
              components.path.isEmpty, components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let items = components.queryItems,
              items.allSatisfy({ ["command","path"].contains($0.name) }),
              items.filter({ $0.name == "command" }).count == 1,
              let command = items.first(where:{ $0.name == "command" })?.value,
              Self.commands.contains(command) else { return nil }
        let paths = items.filter { $0.name == "path" }
        guard paths.allSatisfy({ $0.value?.hasPrefix("/") == true && $0.value?.contains("\0") == false }),
              command == "show" || !paths.isEmpty else { return nil }
        self.command = command
        self.urls = paths.map { URL(fileURLWithPath:$0.value!) }
    }
}

struct FinderMenuEntry {
    let title: String
    let command: String

    static func entries(for urls: [URL]) -> [FinderMenuEntry] {
        guard !urls.isEmpty else { return [] }
        let archives = urls.allSatisfy {
            ["zip","7z","rar","tar","gz","gzip","bz2","bzip2","xz","lz","lzip",
             "iso","cab","pax","jar","ar","cpio","z","001","wim","dmg","tgz","tbz2","txz"]
                .contains($0.pathExtension.lowercased())
        }
        let base = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "归档"
        var entries: [FinderMenuEntry] = []
        if archives {
            entries += [
                .init(title:"解压到独立文件夹",command:"extract"),
                .init(title:"解压到当前文件夹",command:"extract-current"),
                .init(title:"解压到独立文件夹并移到废纸篓",command:"extract-trash"),
                .init(title:"解压到当前文件夹并移到废纸篓",command:"extract-current-trash"),
            ]
            if urls.count == 1 { entries.append(.init(title:"浏览压缩包",command:"preview")) }
        }
        entries += [
            .init(title:"快速打包为 \"\(base).7z\"",command:"pack-7z"),
            .init(title:"快速打包为 \"\(base).zip\"",command:"pack-zip"),
            .init(title:"压缩为 \"\(base).zip\"",command:"zip"),
            .init(title:"压缩为 \"\(base).7z\"",command:"7z"),
            .init(title:"加密压缩为 \"\(base).7z\"…",command:"encrypt-7z"),
            .init(title:"加密压缩为 \"\(base).zip\"…",command:"encrypt-zip"),
            .init(title:"自定义压缩…",command:"custom"),
        ]
        if urls.count > 1 {
            entries += [
                .init(title:"分别压缩为 ZIP",command:"separate-zip"),
                .init(title:"分别压缩为 7Z",command:"separate-7z"),
                .init(title:"分别打包为 ZIP",command:"separate-pack-zip"),
                .init(title:"分别打包为 7Z",command:"separate-pack-7z"),
            ]
        }
        return entries
    }
}
