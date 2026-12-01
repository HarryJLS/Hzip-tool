import AppKit
import UniformTypeIdentifiers
import FinderSync

/// Use the precise legacy pane anchors first: current macOS still resolves them.
/// A successful open only confirms URL delivery, never the user's authorization.
enum SettingsDestination: Equatable {
    case finder, services, files, fullDisk
    var urls: [URL] {
        let links: [String]
        switch self {
        case .finder:
            links = ["x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.FinderSync"]
        case .services:
            links = ["x-apple.systempreferences:com.apple.preference.keyboard?Services",
                     "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?shortcuts",
                     "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"]
        case .files:
            links = ["x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
                     "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders",
                     "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"]
        case .fullDisk:
            links = ["x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
                     "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
                     "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"]
        }
        return links.compactMap(URL.init(string:))
    }
    var privacyCategory: String { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? "隐私与安全" : "隐私与安全性" }
    var path: String {
        switch self {
        case .finder: return "访达扩展 → Hzip-tool"
        case .services: return "键盘 → 键盘快捷键 → 服务"
        case .files: return privacyCategory+" → 文件与文件夹"
        case .fullDisk: return privacyCategory+" → 完全磁盘访问权限"
        }
    }
}

struct FileAccessRecovery {
    let url: URL?
    let writing: Bool
    let action: String?
    let request: [String:Any]?
    let readOnly: Bool
    let retry: (() -> Void)?
    var canVerifyLocation: Bool { url != nil }
}

extension AppDelegate {
    var needsSetup: Bool { defaults.bool(forKey:"showSetupAtLaunch") && !defaults.bool(forKey:"hasSeenSetup") }
    var shouldShowSetup: Bool {
        !isSelfTesting && !suppressAutomaticSetup && needsSetup &&
        !CommandLine.arguments.contains { ["--self-test","--render-preview","--diagnostics"].contains($0) }
    }
    var installedInApplications: Bool {
        let parent = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        return parent == "/Applications" || parent == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    }
    var enginesAvailable: Bool {
        ["fastzip-core","7zz"].allSatisfy {
            FileManager.default.isExecutableFile(atPath:Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/"+$0).path)
        }
    }
    var installationDescription: String {
        if !enginesAvailable { return "压缩引擎缺失，请重新安装应用。" }
        return installedInApplications ? "已安装到应用程序 · 引擎已就绪" : "建议将 Hzip-tool 拖入「应用程序」，再启用访达扩展。"
    }

    @discardableResult func openSettings(_ destination: SettingsDestination) -> Bool {
        NSUpdateDynamicServices()
        if destination == .finder && settingsOpener == nil {
            FIFinderSyncController.showExtensionManagementInterface()
            returningFromSettings = true; lastSettingsDestination = destination
            statusLabel.stringValue = "请在访达扩展中开启 Hzip-tool，返回后检查右键菜单"
            return true
        }
        for url in destination.urls {
            if settingsOpener?(url) ?? NSWorkspace.shared.open(url) {
                returningFromSettings = true; lastSettingsDestination = destination
                statusLabel.stringValue = "请在系统设置中完成："+destination.path+"；返回后可检查权限"
                return true
            }
        }
        if !isSelfTesting { alert("请手动打开系统设置","系统设置 → "+destination.path+"\n\n找到 Hzip-tool，开启需要的项目。") }
        statusLabel.stringValue = "请手动打开：系统设置 → "+destination.path
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard returningFromSettings else { return }
        returningFromSettings = false
        NSUpdateDynamicServices()
        if accessPanel != nil { checkRecoveryAccess() }
        else if lastSettingsDestination == .finder { refreshFinderMenuStatus() }
        else { statusLabel.stringValue = lastSettingsDestination == .services ? "已返回 Hzip-tool · 在 Finder 中选中文件 → 右键 → 服务" : "已返回 Hzip-tool · 可选择目标文件检查访问" }
    }

    func refreshFinderMenuStatus() {
        NSUpdateDynamicServices()
        statusLabel.stringValue = FIFinderSyncController.isExtensionEnabled ?
            "Hzip-tool 访达扩展已启用 · 在 Finder 中选中文件后右键操作" :
            "请在访达扩展中开启 Hzip-tool ·「右键 → 服务」也可使用"
    }

    /// Keep the title, detail and actions on common edges, even at the minimum window size.
    @discardableResult func guideCard(y: CGFloat, name: String, detail: String, icon: String, tint: NSColor = accent,
                                      steps: String, primary: String, secondary: String? = nil,
                                      perform: @escaping () -> Void, alternate: (() -> Void)? = nil) -> FlippedView {
        let c = addCard(y:y,height:146)
        c.addSubview(IconTile(icon,frame:NSRect(x:20,y:19,width:34,height:34),tint:tint))
        let nameLabel = label(name,NSRect(x:68,y:17,width:c.bounds.width-88,height:25),size:15,weight:.semibold)
        nameLabel.autoresizingMask = [.width]; c.addSubview(nameLabel)
        let description = label(detail,NSRect(x:68,y:47,width:c.bounds.width-88,height:22),size:12,color:muted)
        description.autoresizingMask = [.width]; description.toolTip = detail; c.addSubview(description)
        let route = label(steps,NSRect(x:20,y:74,width:c.bounds.width-40,height:22),size:12)
        route.autoresizingMask = [.width]; route.toolTip = steps; c.addSubview(route)
        action(primary,x:16,y:104,w:166,primary:true,in:c,perform)
        if let secondary = secondary, let alternate = alternate { action(secondary,x:192,y:104,w:156,in:c,alternate) }
        return c
    }

    func showServices() {
        title("权限与右键菜单","跟着步骤设置，完成后即可回到 Finder 使用。")
        let installation = addCard(y:8,height:76)
        installation.addSubview(IconTile(enginesAvailable && installedInApplications ? "checkmark" : "exclamationmark",frame:NSRect(x:20,y:20,width:34,height:34),tint:enginesAvailable && installedInApplications ? .systemGreen : .systemOrange))
        installation.addSubview(label(installationDescription,NSRect(x:68,y:16,width:installation.bounds.width-240,height:23),size:12,weight:.medium))
        let version = ProcessInfo.processInfo.operatingSystemVersion
        installation.addSubview(label("macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion) · 按需开启权限",NSRect(x:68,y:44,width:installation.bounds.width-240,height:20),size:11,color:muted))
        let showApp = action("在 Finder 中显示",x:installation.bounds.width-166,y:21,w:146,in:installation) {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }; showApp.autoresizingMask = [.minXMargin]
        settingsSection("快捷设置",icon:"checklist",y:108)
        guideCard(y:148,name:"01  启用 Finder 右键菜单",detail:"开启 Hzip-tool 访达扩展，右键显示蓝绿金色闪电图标。",icon:"cursorarrow.click",tint:.systemOrange,
                  steps:"访达扩展 → 开启 Hzip-tool；替换原版菜单时关闭 FastZip。",primary:"前往访达扩展",secondary:"检查右键菜单",
                  perform:{ [weak self] in self?.openSettings(.finder) },alternate:{ [weak self] in
            self?.refreshFinderMenuStatus()
        })
        guideCard(y:308,name:"02  允许访问所需文件",detail:"访问桌面、文稿或外置磁盘时，在系统提示中选择「允许」。",icon:"folder.badge.plus",tint:.systemBlue,
                  steps:"系统设置 → "+SettingsDestination.files.path,primary:"前往文件访问设置",secondary:"选择文件以授权…",
                  perform:{ [weak self] in self?.openSettings(.files) },alternate:{ [weak self] in self?.chooseAccessFile() })
        guideCard(y:468,name:"03  双击直接用 Hzip-tool 打开",detail:"按格式设置默认应用；ZIP、7Z 可以分别选择。",icon:"doc.zipper",tint:.systemTeal,
                  steps:"双击后显示内容预览或解压页面，可在「通用设置」中调整。",primary:"设置默认打开应用…",secondary:"调整打开行为",
                  perform:{ [weak self] in self?.configureDefaultOpening() },alternate:{ [weak self] in self?.preferencePane = 1; self?.navigate("preferences") })
        settingsSection("云端文件与预览",icon:"icloud",y:648)
        let cloud = addCard(y:688,height:150)
        cloud.addSubview(label("iCloud、OneDrive、Dropbox",NSRect(x:20,y:17,width:cloud.bounds.width-40,height:24),size:14,weight:.medium))
        cloud.addSubview(label("先在 Finder 中下载文件，再通过「右键 → 服务」或拖入窗口处理。",NSRect(x:20,y:49,width:cloud.bounds.width-40,height:22),size:12,color:muted))
        cloud.addSubview(label("在应用内选中预览列表中的文件，按空格即可预览。",NSRect(x:20,y:77,width:cloud.bounds.width-40,height:22),size:12,color:muted))
        action("选择压缩包…",x:16,y:108,w:152,in:cloud) { [weak self] in self?.navigate("archive"); self?.chooseArchive() }
        settingsSection("仍然无法访问？",icon:"questionmark.circle",y:862)
        let advanced = addCard(y:902,height:140)
        advanced.addSubview(label("仅在处理受保护的目录时，按需开启完全磁盘访问。",NSRect(x:20,y:17,width:advanced.bounds.width-40,height:24),size:12,weight:.medium))
        advanced.addSubview(label("点击 + 添加 Hzip-tool；如果系统要求退出应用，先完成任务再重新打开。",NSRect(x:20,y:49,width:advanced.bounds.width-40,height:22),size:11,color:muted))
        action("完全磁盘访问设置",x:16,y:93,w:166,in:advanced) { [weak self] in self?.openSettings(.fullDisk) }
        action("查看应用位置",x:192,y:93,w:144,in:advanced) { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
        let reference = addCard(y:1058,height:128)
        reference.addSubview(label("原版 FastZip 使用说明",NSRect(x:20,y:15,width:reference.bounds.width-40,height:24),size:13,weight:.medium))
        reference.addSubview(label("原版的访达扩展、云盘手势与独立预览插件适用于原版应用。",NSRect(x:20,y:46,width:reference.bounds.width-40,height:22),size:11,color:muted))
        for (i,item) in [("访达扩展文档","finderfastzip.html"),("云盘菜单文档","icloudfastzip.html"),("空格预览文档","sys-nd/248.html")].enumerated() {
            action(item.0+" ↗",x:16+CGFloat(i)*176,y:82,w:164,in:reference) { NSWorkspace.shared.open(URL(string:"https://www.aodo365.com/"+item.1)!) }
        }
        body.frame.size.height = 1210
    }

    func chooseAccessFile() {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = true
        panel.title = "选择需要访问的文件或文件夹"; panel.prompt = "确认访问"
        panel.message = "先选择桌面、文稿或磁盘中的目标文件，系统会按需显示授权提示。"
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self = self else { return }
            do { try FileAccess.check(["paths":[url.path]]); self.statusLabel.stringValue = "可以读取："+url.lastPathComponent }
            catch { self.showFileAccessHelp(url,writing:false) }
        }
    }

    func configureDefaultOpening() {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "用 Hzip-tool 默认打开哪些格式？"
        alert.informativeText = "确认后，双击所选格式的压缩包将使用 Hzip-tool。系统可能再次询问是否允许更改。"
        alert.addButton(withTitle:"应用所选格式"); alert.addButton(withTitle:"取消")
        let view = FlippedView(frame:NSRect(x:0,y:0,width:360,height:74))
        let zip = ActionCheck("ZIP 压缩包",on:true,frame:NSRect(x:0,y:3,width:340,height:26))
        let seven = ActionCheck("7Z 压缩包",on:true,frame:NSRect(x:0,y:41,width:340,height:26))
        view.addSubview(zip); view.addSubview(seven); alert.accessoryView = view
        alert.beginSheetModal(for:window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self = self else { return }
            let formats = [("zip",zip),("7z",seven)].filter { $0.1.state == .on }.map { $0.0 }
            guard !formats.isEmpty else { self.statusLabel.stringValue = "未选择格式，默认打开应用未更改"; return }
            self.setDefaultOpening(formats)
        }
    }
    func setDefaultOpening(_ formats: [String]) {
        guard let ext = formats.first else { statusLabel.stringValue = "默认打开应用已更新"; return }
        guard let type = UTType(filenameExtension:ext) else { alert("无法识别格式",ext); return }
        NSWorkspace.shared.setDefaultApplication(at:Bundle.main.bundleURL,toOpen:type) { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error { self.alert("未能更改默认打开应用",error.localizedDescription+"\n\n可在 Finder 中选中压缩包，按 ⌘I，在「打开方式」中选择 Hzip-tool，再点击「全部更改」。") }
                else { self.setDefaultOpening(Array(formats.dropFirst())) }
            }
        }
    }

    func makeSetupContent() -> NSView {
        let view = SurfaceView(frame:NSRect(x:0,y:0,width:600,height:562))
        let logo = NSImageView(frame:NSRect(x:24,y:25,width:52,height:52)); logo.image = makeLogo(size:128); view.addSubview(logo)
        view.addSubview(label("几步设置，开始使用",NSRect(x:92,y:28,width:470,height:31),size:23,weight:.semibold))
        view.addSubview(label("Hzip-tool · 设置完成后回到这里继续",NSRect(x:93,y:66,width:470,height:22),size:12,color:muted))
        view.addSubview(label(installationDescription,NSRect(x:28,y:108,width:544,height:22),size:11,color:installedInApplications && enginesAvailable ? muted : .systemOrange))
        for (i,item) in [("cursorarrow.click","启用右键菜单","在访达扩展中开启 Hzip-tool","前往访达扩展",SettingsDestination.finder),
                          ("folder.badge.plus","允许文件访问","在文件与文件夹中开启需要的目录","前往文件访问设置",SettingsDestination.files)].enumerated() {
            let c = card(NSRect(x:24,y:148+CGFloat(i)*114,width:552,height:100)); view.addSubview(c)
            c.addSubview(IconTile(item.0,frame:NSRect(x:16,y:16,width:34,height:34),tint:i == 0 ? .systemOrange : .systemBlue))
            c.addSubview(label(item.1,NSRect(x:64,y:13,width:466,height:25),size:15,weight:.semibold))
            c.addSubview(label(item.2,NSRect(x:64,y:44,width:466,height:21),size:12,color:muted))
            action(item.3,x:60,y:67,w:166,primary:true,in:c) { [weak self] in self?.openSettings(item.4) }
        }
        view.addSubview(label("列表没有 Hzip-tool？先添加文件，触发系统的按需授权。",NSRect(x:28,y:382,width:544,height:22),size:11,color:muted))
        let quiet = ActionCheck("不再自动显示此引导",on:!defaults.bool(forKey:"showSetupAtLaunch"),frame:NSRect(x:27,y:422,width:330,height:26))
        quiet.identifier = NSUserInterfaceItemIdentifier("suppressSetup")
        quiet.handler = { [weak self,weak quiet] in self?.defaults.set(quiet?.state != .on,forKey:"showSetupAtLaunch") }; view.addSubview(quiet)
        view.addSubview(label("更多选项在「权限与右键菜单」中，稍后也能继续设置。",NSRect(x:28,y:457,width:544,height:22),size:11,color:muted))
        action("稍后设置",x:296,y:509,w:128,in:view) { [weak self] in self?.dismissSetup(markSeen:false) }
        let start = action("开始使用",x:432,y:509,w:144,primary:true,in:view) { [weak self] in self?.completeSetup() }
        start.keyEquivalent = "\r"
        return view
    }
    @objc func showSetup() {
        guard setupPanel == nil, window.attachedSheet == nil, !runner.busy else { return }
        window.makeKeyAndOrderFront(nil); NSUpdateDynamicServices()
        let panel = makeGuidePanel(makeSetupContent()); setupPanel = panel
        window.beginSheet(panel) { [weak self,weak panel] _ in
            if self?.setupPanel === panel { self?.setupPanel = nil }
        }
    }
    func makeGuidePanel(_ content: NSView) -> NSPanel {
        let panel = NSPanel(contentRect:content.bounds,styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.contentView = content
        return panel
    }
    func completeSetup() { dismissSetup(markSeen:true) }
    func dismissSetup(markSeen: Bool) {
        guard let panel = setupPanel else { return }
        if markSeen { defaults.set(true,forKey:"hasSeenSetup") }
        window.endSheet(panel); panel.orderOut(nil); setupPanel = nil
    }

    func makeFileAccessContent(_ recovery: FileAccessRecovery) -> NSView {
        let view = SurfaceView(frame:NSRect(x:0,y:0,width:600,height:586))
        view.addSubview(IconTile(recovery.readOnly ? "externaldrive.badge.exclamationmark" : "lock.open",frame:NSRect(x:28,y:28,width:46,height:46),tint:.systemOrange))
        view.addSubview(label(recovery.readOnly ? "这个位置是只读的" : "还差一步，允许文件访问",NSRect(x:92,y:30,width:478,height:30),size:22,weight:.semibold))
        view.addSubview(label(recovery.writing ? "文件仍保留在原处，请先调整保存位置或权限。" : "文件尚未处理，完成设置后可以继续原任务。",NSRect(x:93,y:69,width:477,height:23),size:12,color:muted))
        let location = card(NSRect(x:24,y:112,width:552,height:65)); view.addSubview(location)
        location.addSubview(symbol("folder",NSRect(x:16,y:21,width:22,height:22),color:muted))
        let path = recovery.url?.path ?? (recovery.request?["paths"] as? [String])?.first ?? "当前任务涉及的文件或目录"
        let pathLabel = label(path,NSRect(x:50,y:22,width:482,height:24),size:12)
        pathLabel.lineBreakMode = .byTruncatingMiddle; pathLabel.toolTip = path; location.addSubview(pathLabel)
        let steps = recovery.readOnly ? ["重新选择可写入的文件夹，例如下载目录。","若使用外置磁盘，请确认磁盘格式与写入权限。","返回后重试；更改隐私授权无法让只读磁盘可写。"] :
            ["点击下方按钮，前往「文件与文件夹」。","找到 Hzip-tool，开启对应目录的访问开关。","回到此窗口检查访问，确认后继续任务。"]
        for (i,text) in steps.enumerated() {
            view.addSubview(IconTile("\(i+1).circle.fill",frame:NSRect(x:28,y:200+CGFloat(i)*44,width:28,height:28)))
            view.addSubview(label(text,NSRect(x:70,y:203+CGFloat(i)*44,width:504,height:24),size:12))
        }
        let hint = recovery.readOnly ? "如果文件夹本身禁止写入，可在 Finder「显示简介」中检查权限。" : "列表没有 Hzip-tool？先重新选择文件。受保护目录可使用完全磁盘访问。"
        view.addSubview(label(hint,NSRect(x:28,y:340,width:544,height:24),size:11,color:muted))
        let status = label("等待设置 · 完成后点击检查访问",NSRect(x:28,y:380,width:544,height:24),size:12,weight:.medium,color:muted)
        view.addSubview(status); accessStatus = status
        let primary = action(recovery.readOnly ? "选择其他保存位置…" : "前往文件访问设置",x:24,y:420,w:178,primary:true,in:view) { [weak self] in
            if recovery.readOnly { self?.reselectRecoveryLocation() } else { self?.openSettings(.files) }
        }
        primary.identifier = NSUserInterfaceItemIdentifier("accessPrimary"); primary.keyEquivalent = "\r"
        action("检查访问",x:214,y:420,w:124,in:view) { [weak self] in self?.checkRecoveryAccess() }
        if !recovery.readOnly {
            action(recovery.writing ? "换个保存位置…" : "重新选择文件…",x:350,y:420,w:174,in:view) { [weak self] in self?.reselectRecoveryLocation() }
            action("完全磁盘访问设置…",x:24,y:464,w:178,in:view) { [weak self] in self?.openSettings(.fullDisk) }
        }
        let quiet = ActionCheck("以后只显示简短错误提示",on:false,frame:NSRect(x:28,y:509,width:290,height:26))
        quiet.handler = { [weak self,weak quiet] in self?.defaults.set(quiet?.state != .on,forKey:"permissionHelp") }; view.addSubview(quiet)
        let cancel = action("取消",x:322,y:536,w:108,in:view) { [weak self] in self?.dismissAccessHelp() }; cancel.keyEquivalent = "\u{1b}"
        let retry = action("继续原任务",x:438,y:536,w:138,primary:true,in:view) { [weak self] in self?.retryRecovery() }
        retry.isEnabled = false; accessRetryButton = retry
        return view
    }

    func showFileAccessHelp(_ url: URL?, writing: Bool, action: String? = nil, request: [String:Any]? = nil,
                            readOnly: Bool = false, retry: (() -> Void)? = nil) {
        guard defaults.bool(forKey:"permissionHelp") else {
            alert(writing ? "无法写入这个位置" : "无法访问所选文件","请检查文件权限，或重新选择文件和保存位置。"+(url.map { "\n\n"+$0.path } ?? "")); return
        }
        guard window.attachedSheet == nil else { return }
        window.makeKeyAndOrderFront(nil)
        let recovery = FileAccessRecovery(url:url,writing:writing,action:action,request:request,readOnly:readOnly,retry:retry)
        accessRecovery = recovery
        let panel = makeGuidePanel(makeFileAccessContent(recovery)); accessPanel = panel
        window.beginSheet(panel) { [weak self,weak panel] _ in
            if self?.accessPanel === panel { self?.accessPanel = nil }
        }
        updateAccessDefaultButton()
    }

    func recoveryProbe(_ recovery: FileAccessRecovery) -> [String:Any]? {
        if let request = recovery.request { return request }
        guard let url = recovery.url else { return nil }
        return recovery.writing ? ["destination":url.path] : ["paths":[url.path]]
    }
    @discardableResult func checkRecoveryAccess() -> Bool {
        guard let recovery = accessRecovery, let probe = recoveryProbe(recovery) else { return false }
        do {
            try FileAccess.check(probe)
            accessStatus?.textColor = .systemGreen
            accessStatus?.stringValue = recovery.canVerifyLocation ? "所选位置已可访问 · 可以继续任务" : "已检查所选项目 · 子目录权限将在重试时确认"
            accessRetryButton?.isEnabled = recovery.retry != nil
            updateAccessDefaultButton()
            return true
        } catch {
            accessStatus?.textColor = .systemOrange
            accessStatus?.stringValue = "仍无法访问 · 请确认目录开关，或重新选择位置"
            accessRetryButton?.isEnabled = false
            updateAccessDefaultButton()
            return false
        }
    }
    func updateAccessDefaultButton() {
        let primary = accessPanel?.contentView?.subviews.compactMap { $0 as? ActionButton }.first { $0.identifier?.rawValue == "accessPrimary" }
        let ready = accessRetryButton?.isEnabled == true
        primary?.keyEquivalent = ready ? "" : "\r"
        accessRetryButton?.keyEquivalent = ready ? "\r" : ""
        accessPanel?.defaultButtonCell = (ready ? accessRetryButton : primary)?.cell as? NSButtonCell
    }
    func retryRecovery() {
        guard accessRetryButton?.isEnabled == true, checkRecoveryAccess(), let retry = accessRecovery?.retry else { return }
        dismissAccessHelp()
        DispatchQueue.main.async(execute:retry)
    }
    func dismissAccessHelp() {
        if let panel = accessPanel { window.endSheet(panel); panel.orderOut(nil) }
        accessPanel = nil
        accessRecovery = nil; accessStatus = nil; accessRetryButton = nil; returningFromSettings = false
    }
    func reselectRecoveryLocation() {
        guard let recovery = accessRecovery else { return }
        dismissAccessHelp()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let compressing = recovery.action == "compress" || (recovery.action == nil && self.page == "compress")
            if recovery.writing {
                if compressing { self.navigate("compress"); self.chooseCompressionDestination() }
                else { self.navigate("extract"); self.chooseExtractionDestination() }
            } else if compressing { self.navigate("compress"); self.chooseFiles(replaceSelection:true) }
            else { self.navigate(recovery.action == "extract" ? "extract" : "archive"); self.chooseArchive() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !isSelfTesting && !runner.busy && !updater.keepsApplicationRunning && !defaults.bool(forKey:"keepAlive")
    }
    func finishBackgroundWorkIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isSelfTesting, !self.runner.busy,
                  !self.updater.keepsApplicationRunning,
                  !self.defaults.bool(forKey:"keepAlive"),
                  !NSApp.windows.contains(where:{ $0.isVisible }) else { return }
            NSApp.terminate(nil)
        }
    }
}
