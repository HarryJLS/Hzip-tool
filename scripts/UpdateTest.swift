import Foundation
import CryptoKit

@main struct UpdateTests {
    static var assertions = 0
    static func require(_ value: Bool, _ message: String) {
        assertions += 1
        guard value else { fputs("Update test failed: \(message)\n",stderr); exit(1) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); require(false,message) } catch { assertions += 1 }
    }
    static func release(version: String = "v0.2.0", arch: String = "arm64", digest: String? = "sha256:"+String(repeating:"a",count:64),
                        url: String? = nil, draft: Bool = false, prerelease: Bool = false, checksums: Bool = false) throws -> GitHubRelease {
        let number = version.hasPrefix("v") ? String(version.dropFirst()) : version
        let name = "Hzip-tool-\(number)-macOS-\(arch).zip"
        var asset: [String:Any] = ["name":name,"browser_download_url":url ?? "https://github.com/HarryJLS/Hzip-tool/releases/download/\(version)/\(name)","size":1024]
        if let digest = digest { asset["digest"] = digest }
        var assets = [asset]
        if checksums { assets.append(["name":"SHA256SUMS.txt","size":200,"browser_download_url":"https://github.com/HarryJLS/Hzip-tool/releases/download/\(version)/SHA256SUMS.txt"]) }
        return try JSONDecoder().decode(GitHubRelease.self,from:JSONSerialization.data(withJSONObject:[
            "tag_name":version,"html_url":"https://github.com/HarryJLS/Hzip-tool/releases/tag/\(version)","body":"Release notes", "draft":draft,"prerelease":prerelease,"assets":assets]))
    }
    static func main() throws {
        require(ReleaseVersion("v0.1.10")! > ReleaseVersion("0.1.9")!,"numeric patch order")
        require(ReleaseVersion("1.0.0")! > ReleaseVersion("0.99.99")!,"major version order")
        for value in ["v1.2","v01.2.3","1.2.3-beta","-1.2.3","1.2.3.4","１.2.3",String(repeating:"9",count:100)+".0.0"] {
            require(ReleaseVersion(value) == nil,"reject invalid version \(value)")
        }
        let latest = try release()
        require(try AvailableUpdate.select(latest,current:"0.1.1",architecture:"arm64")?.version.text == "0.2.0","select newer matching architecture")
        require(try AvailableUpdate.select(latest,current:"0.2.0",architecture:"arm64") == nil,"same version")
        require(try AvailableUpdate.select(latest,current:"0.3.0",architecture:"arm64") == nil,"never downgrade")
        require(try AvailableUpdate.select(release(draft:true),current:"0.1.1",architecture:"arm64") == nil,"ignore drafts")
        require(try AvailableUpdate.select(release(prerelease:true),current:"0.1.1",architecture:"arm64") == nil,"ignore prereleases")
        rejects("reject wrong architecture") { _ = try AvailableUpdate.select(latest,current:"0.1.1",architecture:"x86_64") }
        require(try AvailableUpdate.select(release(arch:"x86_64"),current:"0.1.1",architecture:"x86_64") != nil,"Intel asset")
        for url in ["http://github.com/HarryJLS/Hzip-tool/releases/download/v0.2.0/test.zip","https://evil.com/HarryJLS/Hzip-tool/releases/download/v0.2.0/test.zip","https://github.com/other/repo/releases/download/v0.2.0/test.zip","https://github.com:443/HarryJLS/Hzip-tool/releases/download/v0.2.0/test.zip"] {
            rejects("reject untrusted URL") { _ = try AvailableUpdate.select(release(url:url),current:"0.1.1",architecture:"arm64") }
        }
        rejects("missing hash") { _ = try AvailableUpdate.select(release(digest:nil),current:"0.1.1",architecture:"arm64") }
        require(try AvailableUpdate.select(release(digest:nil,checksums:true),current:"0.1.1",architecture:"arm64") != nil,"checksum-file fallback")
        let hash = String(repeating:"a",count:64)
        require(try AvailableUpdate.checksum(hash+"  file.zip\n"+hash+" *other.zip",filename:"file.zip") == hash,"checksum selects exact filename")
        require(try AvailableUpdate.checksum(hash+" *file.zip",filename:"file.zip") == hash,"binary checksum format")
        rejects("missing checksum entry") { _ = try AvailableUpdate.checksum(hash+"  other.zip",filename:"file.zip") }
        rejects("ambiguous checksum entry") { _ = try AvailableUpdate.checksum(hash+"  file.zip\n"+hash+"  file.zip",filename:"file.zip") }
        for entries in ["../evil","Hzip-tool.app/../../evil","/Hzip-tool.app/file","Other.app/file","Hzip-tool.app/./file","Hzip-tool.app/..\\evil",""] {
            rejects("unsafe ZIP paths") { try UpdateTools.validateArchiveEntries(entries) }
        }
        try UpdateTools.validateArchiveEntries("Hzip-tool.app/\nHzip-tool.app/Contents/MacOS/HzipTool")
        try UpdateTools.validateArchiveEntries("__MACOSX/\n__MACOSX/Hzip-tool.app/Contents/._Info.plist")
        rejects("unsafe resource-fork paths") { try UpdateTools.validateArchiveEntries("__MACOSX/../../evil") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Hzip update tests 中文 "+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("archive.zip")
        try Data("abc".utf8).write(to:file)
        try AvailableUpdate.verifyHash(file,expected:"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        rejects("checksum mismatch") { try AvailableUpdate.verifyHash(file,expected:hash) }
        let source = root.appendingPathComponent("new.app"), target = root.appendingPathComponent("installed.app")
        let fm = FileManager.default
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        try fm.createDirectory(at:target,withIntermediateDirectories:false)
        try Data("new".utf8).write(to:source.appendingPathComponent("payload"))
        try Data("old".utf8).write(to:target.appendingPathComponent("payload"))
        let validate: (URL) throws -> Void = { url in
            guard try String(contentsOf:url.appendingPathComponent("payload"),encoding:.utf8) == "new" else { throw UpdateFailure("invalid content") }
        }
        rejects("activation failure rolls back") {
            try UpdateTransaction.install(source:source,target:target,validate:validate,activate:{ _ in throw UpdateFailure("simulated launch failure") })
        }
        require(try String(contentsOf:target.appendingPathComponent("payload"),encoding:.utf8) == "old","old app restored after launch failure")
        rejects("final validation failure rolls back") {
            try UpdateTransaction.install(source:source,target:target,validate:{ url in
                if url == target { throw UpdateFailure("simulated final validation failure") }
                try validate(url)
            },activate:{ _ in })
        }
        require(try String(contentsOf:target.appendingPathComponent("payload"),encoding:.utf8) == "old","old app restored after validation failure")
        rejects("invalid source leaves old app intact") {
            try UpdateTransaction.install(source:source,target:target,validate:{ _ in throw UpdateFailure("invalid source") },activate:{ _ in })
        }
        require(try String(contentsOf:target.appendingPathComponent("payload"),encoding:.utf8) == "old","old app preserved")
        try UpdateTransaction.install(source:source,target:target,validate:validate,activate:{ _ in })
        require(try String(contentsOf:target.appendingPathComponent("payload"),encoding:.utf8) == "new","successful transaction installs new app")
        require(try fm.contentsOfDirectory(atPath:root.path).filter { $0.hasPrefix(".Hzip-") }.isEmpty,"transaction cleans temporary siblings")
        rejects("same source and target") { try UpdateTransaction.install(source:target,target:target,validate:validate,activate:{ _ in }) }
        if CommandLine.arguments.count > 1 {
            let app = URL(fileURLWithPath:CommandLine.arguments[1])
            let version = Bundle(url:app)!.object(forInfoDictionaryKey:"CFBundleShortVersionString") as! String
            try UpdateTools.validateApp(app,version:version)
            let zip = root.appendingPathComponent("package.zip")
            try UpdateTools.run("/usr/bin/ditto",["-c","-k","--sequesterRsrc","--keepParent",app.path,zip.path])
            let expanded = try UpdateTools.extract(zip,to:root.appendingPathComponent("expanded"))
            try UpdateTools.validateApp(expanded,version:version)
            assertions += 1
            rejects("wrong bundle version") { try UpdateTools.validateApp(app,version:"99.0.0") }
            let copy = root.appendingPathComponent("Hzip-tool.app")
            try fm.copyItem(at:app,to:copy)
            try Data("tamper".utf8).write(to:copy.appendingPathComponent("Contents/Resources/Third-Party-Notices.txt"))
            rejects("tampered signature") { try UpdateTools.validateApp(copy,version:version) }
        }
        print("Update verification: \(assertions) assertions passed; versions, assets, checksum, ZIP paths, app validation, installation and rollback.")
    }
}
