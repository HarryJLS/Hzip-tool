import AppKit
import CryptoKit

private func assertUpdate(_ condition: Bool, _ text: String) throws {
    if !condition { throw UpdateFailure("Update integration test: "+text) }
}

extension AppDelegate {
    @MainActor func runUpdateSelfTests() async throws {
        let suite = "Hzip-update-test-"+UUID().uuidString
        let settings = UserDefaults(suiteName:suite)!
        defer { settings.removePersistentDomain(forName:suite) }
        settings.register(defaults:["checkUpdatesAutomatically":true,"installUpdatesAutomatically":false])
        let client = AppUpdater(); client.defaults = settings
        client.currentVersion = "0.0.0"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Hzip-updater-test-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { client.cancel(); try? FileManager.default.removeItem(at:root) }
        let package = root.appendingPathComponent("package.zip")
        let bundle = Bundle.main.bundleURL
        _ = try await Task.detached {
            try UpdateTools.run("/usr/bin/ditto",["-c","-k","--sequesterRsrc","--keepParent",bundle.path,package.path])
        }.value
        let data = try Data(contentsOf:package)
        let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        let version = AvailableUpdate.currentVersion
        let name = "Hzip-tool-\(version)-macOS-\(AvailableUpdate.architecture).zip"
        let url = URL(string:"https://github.com/HarryJLS/Hzip-tool/releases/download/v\(version)/\(name)")!
        var payload: [String:Any] = ["tag_name":"v"+version,"html_url":"https://github.com/HarryJLS/Hzip-tool/releases/tag/v"+version,
            "draft":false,"prerelease":false,"body":"Fixture update","assets":[["name":name,"size":data.count,"digest":"sha256:"+digest,"browser_download_url":url.absoluteString]]]
        let releaseData = try JSONSerialization.data(withJSONObject:payload)
        func response(_ url: URL, _ code: Int = 200) -> HTTPURLResponse {
            HTTPURLResponse(url:url,statusCode:code,httpVersion:"HTTP/1.1",headerFields:nil)!
        }
        client.fetch = { request in (releaseData,response(request.url!)) }
        client.fetchArchive = { url,progress in
            let download = root.appendingPathComponent(UUID().uuidString+".zip")
            try FileManager.default.copyItem(at:package,to:download)
            progress(0.5)
            return (download,response(url))
        }
        func waitForWork() async throws {
            let deadline = Date().addingTimeInterval(30)
            while client.isWorking {
                if Date() > deadline { throw UpdateFailure("Update integration timed out") }
                try await Task.sleep(nanoseconds:20_000_000)
            }
        }
        client.check(manual:true); try await waitForWork()
        guard case .available(let update) = client.state else { throw UpdateFailure("Fixture release was not detected: "+client.status) }
        client.download(update,requested:false); try await waitForWork()
        guard case .ready(_,let prepared) = client.state else { throw UpdateFailure("Fixture download was not prepared: "+client.status) }
        try assertUpdate(FileManager.default.fileExists(atPath:prepared.path),"real ZIP extracted and validated")
        client.requestedInstall = true; client.installWhenIdle(false)
        guard case .ready = client.state else { throw UpdateFailure("Update must wait while archive work is active") }
        client.requestedInstall = false; client.installWhenIdle(true)
        guard case .ready = client.state else { throw UpdateFailure("Automatic installation must respect the disabled preference") }
        client.cancel()
        try assertUpdate(!FileManager.default.fileExists(atPath:prepared.path),"cancel removes prepared update")
        settings.set(Date(),forKey:"lastUpdateCheck")
        client.check(); try assertUpdate(!client.isWorking,"daily automatic check throttle")
        settings.set(false,forKey:"checkUpdatesAutomatically"); settings.removeObject(forKey:"lastUpdateCheck")
        client.check(); try assertUpdate(!client.isWorking,"disabled automatic checks")
        client.currentVersion = version
        client.check(manual:true); try await waitForWork()
        guard case .current = client.state else { throw UpdateFailure("Manual checks must work when automatic checks are disabled") }
        for code in [403,404,500] {
            client.fetch = { request in (Data(),response(request.url!,code)) }
            client.check(manual:true); try await waitForWork()
            guard case .failed = client.state else { throw UpdateFailure("HTTP error must be reported") }
        }
        client.fetch = { request in (Data("invalid json".utf8),response(request.url!)) }
        client.check(manual:true); try await waitForWork()
        guard case .failed = client.state else { throw UpdateFailure("Malformed JSON must fail") }
        client.fetch = { request in
            try await Task.sleep(nanoseconds:5_000_000_000)
            return (releaseData,response(request.url!))
        }
        client.check(manual:true); client.cancel(); try await waitForWork()
        guard case .idle = client.state else { throw UpdateFailure("Cancelled check must return to idle") }
        client.currentVersion = "0.0.0"
        payload["assets"] = [["name":name,"size":data.count,"digest":"sha256:"+String(repeating:"0",count:64),"browser_download_url":url.absoluteString]]
        let badData = try JSONSerialization.data(withJSONObject:payload)
        client.fetch = { request in (badData,response(request.url!)) }
        client.check(manual:true); try await waitForWork()
        guard case .available(let badUpdate) = client.state else { throw UpdateFailure("Bad checksum fixture must be detected") }
        client.download(badUpdate,requested:false); try await waitForWork()
        guard case .failed = client.state else { throw UpdateFailure("Bad checksum must never become installable") }
        client.fetchArchive = { url,_ in
            try await Task.sleep(nanoseconds:5_000_000_000)
            return (package,response(url))
        }
        client.download(update,requested:false); client.cancel(); try await waitForWork()
        guard case .idle = client.state else { throw UpdateFailure("Cancelled download must return to idle") }
        print("Update integration: GitHub detection, real ZIP download/preparation, idle/install preference gates, throttle, manual checks, HTTP/JSON errors, hash failure and cancellation passed.")
    }
}
