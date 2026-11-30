import AppKit

private final class UpdateDownloadProgress: NSObject, URLSessionDownloadDelegate {
    let handler: (Double) -> Void
    init(_ handler: @escaping (Double) -> Void) { self.handler = handler }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            DispatchQueue.main.async { self.handler(min(1,Double(totalBytesWritten)/Double(totalBytesExpectedToWrite))) }
        }
    }
}

final class AppUpdater {
    enum State {
        case idle, checking, available(AvailableUpdate), downloading(AvailableUpdate,Double), preparing(AvailableUpdate)
        case ready(AvailableUpdate,URL), installing, current, failed(String)
    }
    var state: State = .idle { didSet { changed?() } }
    var changed: (() -> Void)?
    var checked: ((Bool) -> Void)?
    var defaults = UserDefaults.standard
    var requestedInstall = false
    var lastPromptedVersion: String?
    private var work: Task<Void,Never>?
    private var directory: URL?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 600
        return URLSession(configuration:configuration)
    }()
    // Test transports exercise the same state machine without publishing fixture releases.
    var fetch: ((URLRequest) async throws -> (Data,URLResponse))?
    var fetchArchive: ((URL, @escaping (Double) -> Void) async throws -> (URL,URLResponse))?
    var currentVersion = AvailableUpdate.currentVersion
    static var supportDirectory: URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Hzip-tool/Updates",isDirectory:true)
    }
    var isWorking: Bool {
        switch state { case .checking,.downloading,.preparing,.installing: return true; default: return false }
    }
    var keepsApplicationRunning: Bool {
        switch state { case .downloading,.preparing,.ready,.installing: return true; default: return false }
    }
    var status: String {
        switch state {
        case .idle: return "当前版本 \(AvailableUpdate.currentVersion) · 从 GitHub 正式发布检查"
        case .checking: return "正在检查 GitHub 上的新版本…"
        case .available(let update): return "发现新版本 \(update.version.text)"
        case .downloading(_,let fraction): return "正在下载更新 · \(Int(fraction*100))%"
        case .preparing: return "正在校验安装包…"
        case .ready(let update,_): return "\(update.version.text) 已就绪 · 等待任务完成后重启"
        case .installing: return "正在安装更新并重启…"
        case .current: return "当前已是最新正式版本（\(AvailableUpdate.currentVersion)）"
        case .failed(let message): return "更新未完成：\(message)"
        }
    }
    func check(manual: Bool = false) {
        guard !isWorking else { return }
        switch state { case .ready: checked?(manual); return; default: break }
        if !manual {
            guard defaults.bool(forKey:"checkUpdatesAutomatically") else { return }
            if let date = defaults.object(forKey:"lastUpdateCheck") as? Date {
                let elapsed = Date().timeIntervalSince(date)
                if elapsed >= 0 && elapsed < 24*60*60 { return }
            }
        }
        state = .checking
        work = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                var request = URLRequest(url:AvailableUpdate.latestURL)
                request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
                request.setValue("2022-11-28",forHTTPHeaderField:"X-GitHub-Api-Version")
                request.setValue("Hzip-tool/\(AvailableUpdate.currentVersion)",forHTTPHeaderField:"User-Agent")
                let (data,response): (Data,URLResponse)
                if let fetch = self.fetch { (data,response) = try await fetch(request) }
                else { (data,response) = try await self.session.data(for:request) }
                try Task.checkCancellation()
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { self.state = .failed("仓库暂时没有正式 Release。") }
                else {
                    try self.validateResponse(response)
                    guard data.count < 2*1024*1024 else { throw UpdateFailure("GitHub 返回的版本信息过大。") }
                    let release = try JSONDecoder().decode(GitHubRelease.self,from:data)
                    let update = try AvailableUpdate.select(release,current:self.currentVersion,architecture:AvailableUpdate.architecture)
                    self.defaults.set(Date(),forKey:"lastUpdateCheck")
                    self.state = update.map { .available($0) } ?? .current
                }
                self.work = nil; self.checked?(manual)
            } catch is CancellationError { self.work = nil; self.state = .idle }
            catch {
                self.work = nil; self.state = Task.isCancelled ? .idle : .failed(error.localizedDescription)
                if !Task.isCancelled { self.checked?(manual) }
            }
        }
    }
    private func validateResponse(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            if code == 403 || code == 429 { throw UpdateFailure("GitHub 请求达到限额，请稍后再试。") }
            throw UpdateFailure("GitHub 请求失败（HTTP \(code)）。")
        }
        guard response.url?.scheme == "https" else { throw UpdateFailure("更新下载必须使用 HTTPS。") }
    }
    func download(_ update: AvailableUpdate, requested: Bool) {
        guard !isWorking else { return }
        let target = Bundle.main.bundleURL
        guard target.pathExtension == "app", !target.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath:target.deletingLastPathComponent().path),
              FileManager.default.isWritableFile(atPath:target.path) else {
            state = .failed("请先将 Hzip-tool 安装到可写的应用程序目录，或从发布页手动安装。")
            return
        }
        requestedInstall = requested; state = .downloading(update,0)
        work = Task { @MainActor [weak self] in
            guard let self = self else { return }
            var workspace: URL?
            do {
                let fm = FileManager.default
                try fm.createDirectory(at:Self.supportDirectory,withIntermediateDirectories:true)
                let folder = Self.supportDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                workspace = folder
                var expected = AvailableUpdate.digest(update.asset.digest)
                if expected == nil, let checksum = update.checksumAsset {
                    let (data,response): (Data,URLResponse)
                    if let fetch = self.fetch { (data,response) = try await fetch(URLRequest(url:checksum.browser_download_url)) }
                    else { (data,response) = try await self.session.data(from:checksum.browser_download_url) }
                    try self.validateResponse(response)
                    guard data.count < 64*1024, let text = String(data:data,encoding:.utf8) else { throw UpdateFailure("校验文件无效。") }
                    expected = try AvailableUpdate.checksum(text,filename:update.asset.name)
                }
                guard let expected = expected else { throw UpdateFailure("缺少安装包校验值。") }
                let handler: (Double) -> Void = { [weak self] value in
                    if case .downloading = self?.state { self?.state = .downloading(update,value) }
                }
                let (temporary,response): (URL,URLResponse)
                if let download = self.fetchArchive { (temporary,response) = try await download(update.asset.browser_download_url,handler) }
                else {
                    let progress = UpdateDownloadProgress(handler)
                    (temporary,response) = try await self.session.download(from:update.asset.browser_download_url,delegate:progress)
                }
                try self.validateResponse(response); try Task.checkCancellation()
                let archive = folder.appendingPathComponent("update.zip")
                try fm.moveItem(at:temporary,to:archive)
                let size = try archive.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                guard Int64(size) == update.asset.size else { throw UpdateFailure("安装包下载不完整，请重试。") }
                self.state = .preparing(update)
                let app = try await Task.detached(priority:.utility) {
                    try AvailableUpdate.verifyHash(archive,expected:expected)
                    let app = try UpdateTools.extract(archive,to:folder.appendingPathComponent("expanded",isDirectory:true))
                    try UpdateTools.validateApp(app,version:update.version.text)
                    return app
                }.value
                try Task.checkCancellation()
                self.directory = folder; self.work = nil; self.state = .ready(update,app)
            } catch {
                if let folder = workspace { try? FileManager.default.removeItem(at:folder) }
                self.work = nil; self.requestedInstall = false
                self.state = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }
    func cancel() {
        work?.cancel(); requestedInstall = false
        if work == nil {
            if let directory = directory { try? FileManager.default.removeItem(at:directory) }
            directory = nil; state = .idle
        }
    }
    func installWhenIdle(_ idle: Bool) {
        guard idle, case .ready(let update,let source) = state,
              requestedInstall || (defaults.bool(forKey:"checkUpdatesAutomatically") && defaults.bool(forKey:"installUpdatesAutomatically")),
              let directory = directory else { return }
        do {
            let helper = directory.appendingPathComponent("HzipUpdater")
            try FileManager.default.copyItem(at:Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/HzipUpdater"),to:helper)
            let process = Process(); process.executableURL = helper
            process.arguments = [source.path,Bundle.main.bundleURL.path,String(ProcessInfo.processInfo.processIdentifier),update.version.text,directory.path]
            process.currentDirectoryURL = directory
            try process.run(); state = .installing; NSApp.terminate(nil)
        } catch { state = .failed(error.localizedDescription) }
    }
}

extension AppDelegate {
    func startUpdateChecks() {
        guard !CommandLine.arguments.contains("--self-test"), !CommandLine.arguments.contains("--render-preview") else { return }
        updater.defaults = defaults
        updater.changed = { [weak self] in self?.refreshUpdateControls() }
        updater.checked = { [weak self] manual in self?.updateCheckFinished(manual:manual) }
        updateTimer = Timer.scheduledTimer(withTimeInterval:3,repeats:true) { [weak self] _ in self?.processPendingUpdate() }
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval:60*60,repeats:true) { [weak self] _ in self?.updater.check() }
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in
            self?.showUpdateResult(); self?.updater.check()
        }
    }
    @objc func checkForUpdates() { updater.check(manual:true) }
    func updateCheckFinished(manual: Bool) {
        refreshUpdateControls()
        if case .available(let update) = updater.state {
            if defaults.bool(forKey:"installUpdatesAutomatically") && defaults.bool(forKey:"checkUpdatesAutomatically") {
                updater.download(update,requested:false)
            } else { presentAvailableUpdate(update,manual:manual) }
        } else if manual, window.attachedSheet == nil {
            switch updater.state {
            case .current: alert("已是最新版本",updater.status)
            case .failed(let text): alert("无法检查更新",text)
            default: break
            }
        }
    }
    func presentAvailableUpdate(_ update: AvailableUpdate, manual: Bool = false) {
        guard !runner.busy, window.attachedSheet == nil, setupPanel == nil, accessPanel == nil,
              manual || updater.lastPromptedVersion != update.version.text else { return }
        updater.lastPromptedVersion = update.version.text
        let alert = NSAlert(); alert.messageText = "发现 Hzip-tool \(update.version.text)"
        alert.informativeText = "当前版本 \(AvailableUpdate.currentVersion)。下载校验完成后，应用会等待当前任务结束，再安装并重新打开。" +
            (update.notes.isEmpty ? "" : "\n\n"+String(update.notes.prefix(1200)))
        alert.addButton(withTitle:"下载并更新"); alert.addButton(withTitle:"稍后"); alert.addButton(withTitle:"查看发布说明")
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for:window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.updater.download(update,requested:true) }
            else if response == .alertThirdButtonReturn { NSWorkspace.shared.open(update.pageURL) }
        }
    }
    func processPendingUpdate() {
        guard !isSelfTesting else { return }
        showUpdateResult()
        let editing = (window.firstResponder as? NSTextView)?.isFieldEditor == true
        let idle = !runner.busy && !editing && window.attachedSheet == nil && setupPanel == nil && accessPanel == nil
        if case .available(let update) = updater.state, idle {
            if defaults.bool(forKey:"checkUpdatesAutomatically") && defaults.bool(forKey:"installUpdatesAutomatically") { updater.download(update,requested:false) }
            else { presentAvailableUpdate(update) }
        }
        updater.installWhenIdle(idle)
    }
    func refreshUpdateControls() {
        updateStatusLabel?.stringValue = updater.status
        updateStatusLabel?.toolTip = updater.status
        updateCheckButton?.isEnabled = !updater.isWorking
        updateActionButton?.isHidden = true
        switch updater.state {
        case .available:
            updateActionButton?.title = "下载并更新"; updateActionButton?.isHidden = false
        case .ready:
            updateActionButton?.title = "更新并重启"; updateActionButton?.isHidden = false
        case .downloading,.preparing:
            updateActionButton?.title = "取消更新"; updateActionButton?.isHidden = false
        default: break
        }
        if !updater.keepsApplicationRunning { finishBackgroundWorkIfNeeded() }
    }
    func updateAction() {
        switch updater.state {
        case .available(let update): updater.download(update,requested:true)
        case .ready: updater.requestedInstall = true; processPendingUpdate()
        case .downloading,.preparing: updater.cancel()
        default: break
        }
    }
    func addUpdateSettings(y: CGFloat) {
        settingsSection("软件更新",icon:"arrow.triangle.2.circlepath",y:y)
        let panel = addCard(y:y+36,height:242)
        settingRow("自动检查更新",detail:"每天检查 GitHub 正式 Release，启动和后台运行时检查。",key:"checkUpdatesAutomatically",y:0,in:panel,rowHeight:68)
        settingRow("自动安装更新",detail:"自动下载并校验，等待任务完成后安装并重启。",key:"installUpdatesAutomatically",y:68,in:panel,rowHeight:68)
        let text = label(updater.status,NSRect(x:20,y:148,width:panel.bounds.width-40,height:32),size:12,color:PreferencePalette.secondary)
        text.autoresizingMask = [.width]; text.maximumNumberOfLines = 2; text.lineBreakMode = .byTruncatingTail
        panel.addSubview(text); updateStatusLabel = text
        updateCheckButton = action("检查更新",x:16,y:196,w:100,in:panel) { [weak self] in self?.checkForUpdates() }
        updateActionButton = action("下载并更新",x:126,y:196,w:120,primary:true,in:panel) { [weak self] in self?.updateAction() }
        let releases = action("GitHub 发布页",x:panel.bounds.width-152,y:196,w:132,in:panel) { NSWorkspace.shared.open(AvailableUpdate.releasesURL) }
        releases.autoresizingMask = [.minXMargin]
        refreshUpdateControls()
    }
    func showUpdateResult() {
        let file = AppUpdater.supportDirectory.appendingPathComponent("result.json")
        guard let data = try? Data(contentsOf:file), let result = try? JSONDecoder().decode(UpdateInstallResult.self,from:data) else { return }
        if !result.success, window.attachedSheet != nil { return }
        try? FileManager.default.removeItem(at:file)
        if result.success { statusLabel.stringValue = "已更新到 \(result.version)" }
        else { alert("更新未完成",result.message) }
    }
}
