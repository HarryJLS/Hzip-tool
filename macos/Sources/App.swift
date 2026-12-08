import AppKit
import Quartz

struct TaskRecord: Codable {
    let title: String; let action: String; let output: String
    let date: Date; let seconds: Double; let success: Bool; let message: String
}

struct ActiveTaskState {
    let name: String
    let action: String
    let destination: String?
    var progress: Double
    var message: String
}

struct PendingCompression {
    let id: UUID = UUID()
    let request: [String:Any]
    let name: String
    let record: Bool
    let notify: Bool
    let attempted: Set<String>
    let completion: (CoreResult) -> Void
}

final class ArchiveTable: NSTableView {
    var onSpace: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { onSpace?() } else { super.keyDown(with:event) }
    }
}

final class PreviewWindow: NSWindow {
    weak var previewOwner: AppDelegate?
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewOwner?.previewURL != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = previewOwner; panel.delegate = previewOwner }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            resignTextFieldIfClickedOutside(event)
        }
        super.sendEvent(event)
    }
    func resignTextFieldIfClickedOutside(_ event: NSEvent) {
        let activeField: NSView?
        if let editor = firstResponder as? NSTextView, let owner = editor.delegate as? NSView {
            activeField = owner
        } else if let field = firstResponder as? NSTextField {
            activeField = field
        } else {
            activeField = nil
        }
        guard let field = activeField, field.window === self else { return }
        let point = field.convert(event.locationInWindow,from:nil)
        if !field.visibleRect.contains(point) {
            makeFirstResponder(nil)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var window: NSWindow!
    let root = LayoutView(), header = FlippedView(), scroll = NSScrollView(), body = FlippedView()
    let sidebar = SidebarView(material:.sidebar,blending:.behindWindow)
    let sidebarDivider = SidebarDivider()
    var sidebarWidth: CGFloat = 212
    let backdrop = NSVisualEffectView()
    let ambient = AmbientView(), footer = GlassView(material:.headerView)
    var preferenceSaveLabel: NSTextField?
    var preferenceTabs: NSView?
    let updater = AppUpdater()
    var updateTimer: Timer?, updateCheckTimer: Timer?
    weak var updateStatusLabel: NSTextField?
    weak var updateCheckButton: ActionButton?, updateActionButton: ActionButton?
    var setupPanel: NSPanel?
    var accessPanel: NSPanel?
    var accessRecovery: FileAccessRecovery?
    var accessStatus: NSTextField?
    var accessRetryButton: ActionButton?
    var settingsOpener: ((URL) -> Bool)?
    var returningFromSettings = false
    var lastSettingsDestination: SettingsDestination?
    let runner = CoreRunner()
    let compressionProgress = CompressionProgressPanel()
    var compressionProgressDismissed = false
    var activeTasks: [UUID: ActiveTaskState] = [:]
    var taskOrder: [UUID] = []
    var pendingCompressions: [PendingCompression] = []
    var activeDestinationPaths: Set<String> = []
    let maxConcurrentCompressions = 2
    var latestTaskID: UUID? { taskOrder.last }
    var activeCompressionCount: Int {
        activeTasks.values.reduce(0) { $0 + ($1.action == "compress" ? 1 : 0) }
    }
    var hasActiveNonCompression: Bool {
        activeTasks.values.contains { $0.action != "compress" }
    }
    var page = "compress"
    var navigation: [String:ActionButton] = [:]
    var heading: NSTextField!, subtitle: NSTextField!, statusLabel: NSTextField!, progressBar: TaskProgressView!, cancelButton: ActionButton!, tasksButton: ActionButton!
    var inputs: [URL] = [], archive: URL?, entries: [ArchiveEntry] = [], visibleEntries: [ArchiveEntry] = []
    var inputTable: NSTableView?, archiveTable: ArchiveTable?, search: NSSearchField?
    var outputField: NSTextField?, passwordField: NSSecureTextField?, splitField: NSTextField?
    var formatControl: NSSegmentedControl?, modeControl: NSSegmentedControl?
    var algorithmControl: NSPopUpButton?, algorithmHint: NSTextField?
    var solidCheck: ActionCheck?, headerCheck: ActionCheck?, ignoreCheck: ActionCheck?, mergeCheck: ActionCheck?, trashCheck: ActionCheck?, openCheck: ActionCheck?
    var startButton: ActionButton?, summary: NSTextField?, archiveStatus: NSTextField?
    var previewURL: URL?, previewDirectories: [URL] = []
    var pendingOpen: [URL] = []
    var suppressAutomaticSetup = false
    var backgroundFinderRequest = false
    var isSelfTesting = false
    var operationObserver: ((CoreResult) -> Void)?
    var format = "zip", mode = 1, destination: URL?, archivePassword = ""
    var zipMethod = "deflate"
    var settings = UserDefaults.standard
    var preferencePane = 0
    var history: [TaskRecord] {
        get { (try? JSONDecoder().decode([TaskRecord].self, from:UserDefaults.standard.data(forKey:"history") ?? Data())) ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(Array(newValue.prefix(100))), forKey:"history") }
    }
    var defaults: UserDefaults { settings }
    var width: CGFloat { max(650, body.bounds.width) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard window == nil else { return }
        NSAppleEventManager.shared().setEventHandler(self,andSelector:#selector(receiveFinderURL(_:withReplyEvent:)),
            forEventClass:AEEventClass(kInternetEventClass),andEventID:AEEventID(kAEGetURL))
        registerSettings()
        sidebarWidth = CGFloat(defaults.object(forKey:"sidebarWidth") as? Double ?? 212)
        window = PreviewWindow(contentRect:NSRect(x:0,y:0,width:1060,height:790),styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        (window as! PreviewWindow).previewOwner = self
        window.title = "Hzip-tool"; window.minSize = NSSize(width:970,height:730); window.delegate = self
        window.initialFirstResponder = nil
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.isOpaque = false; window.backgroundColor = .clear
        window.isReleasedWhenClosed = false; window.center(); window.contentView = root
        backdrop.material = .underWindowBackground; backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState; root.addSubview(backdrop)
        root.addSubview(ambient); root.addSubview(sidebar); root.addSubview(header); root.addSubview(scroll); root.addSubview(footer); root.addSubview(sidebarDivider)
        footer.effect.alphaValue = 0.38
        sidebarDivider.onResize = { [weak self] value in self?.resizeSidebar(to:value) }
        sidebarDivider.onFinish = { [weak self] in
            guard let self = self else { return }; self.defaults.set(Double(self.sidebarWidth),forKey:"sidebarWidth")
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(accessibilityDisplayChanged),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        root.registerForDraggedTypes([.fileURL])
        root.onFiles = { [weak self] urls in self?.acceptFiles(urls,forceCompress:self?.page == "compress") }
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.documentView = body
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top:0,left:0,bottom:12,right:0)
        heading = label("",NSRect(x:30,y:31,width:480,height:32),size:25,weight:.semibold)
        subtitle = label("",NSRect(x:31,y:69,width:650,height:20),size:12,color:muted)
        header.addSubview(heading); header.addSubview(subtitle)
        buildSidebar()
        statusLabel = label("就绪 · 所有文件均在本机处理",NSRect(x:245,y:0,width:520,height:18),size:11,color:muted)
        progressBar = TaskProgressView(frame:NSRect(x:245,y:0,width:620,height:4)); progressBar.minValue = 0; progressBar.maxValue = 100
        progressBar.isHidden = true
        cancelButton = ActionButton("取消任务",frame:NSRect(x:0,y:0,width:96,height:34)) { [weak self] in self?.cancelAllTasks() }
        cancelButton.isHidden = true
        tasksButton = ActionButton("任务进度",frame:NSRect(x:0,y:0,width:90,height:34)) { [weak self] in self?.showCompressionProgressPanel(expanded:true) }
        tasksButton.isHidden = true
        compressionProgress.onClose = { [weak self] in
            guard let self = self else { return }
            self.compressionProgressDismissed = true
            self.compressionProgress.hide()
            self.refreshTaskUI()
        }
        root.addSubview(statusLabel); root.addSubview(progressBar); root.addSubview(tasksButton); root.addSubview(cancelButton)
        root.onLayout = { [weak self] in self?.layout() }
        buildMenu(); NSApp.servicesProvider = self; NSUpdateDynamicServices()
        NSApp.applicationIconImage = makeLogo(size:256)
        layout(); render()
        let args = CommandLine.arguments.contains("--render-preview") || CommandLine.arguments.contains("--self-test") ? [] : CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath:$0) }
        let urls = pendingOpen + args; pendingOpen = []
        if !urls.isEmpty { acceptFiles(urls) }
        // URL-scheme launches are delivered after the initial run-loop turn.
        // Give a Finder request time to mark itself as background before the
        // normal app-launch window and setup guide can appear.
        DispatchQueue.main.asyncAfter(deadline: .now()+0.4) { [weak self] in
            guard let self = self else { return }
            if self.backgroundFinderRequest {
                self.window.orderOut(nil)
                self.finishBackgroundWorkIfNeeded()
                return
            }
            self.presentWindow()
            if self.shouldShowSetup { self.showSetup() }
        }
        startUpdateChecks()
    }

    func presentWindow(activate: Bool = true) {
        backgroundFinderRequest = false
        let wasVisible = window.isVisible
        window.makeKeyAndOrderFront(nil)
        if activate { NSApp.activate(ignoringOtherApps:true) }
        if !wasVisible { window.makeFirstResponder(nil) }
    }

    func resizeSidebar(to value: CGFloat) {
        sidebarWidth = min(max(212,value),min(340,max(212,root.bounds.width-730)))
        layout()
    }
    func layout() {
        let w = root.bounds.width, h = root.bounds.height
        sidebarWidth = min(max(212,sidebarWidth),min(340,max(212,w-730)))
        let contentWidth = w-sidebarWidth
        backdrop.frame = root.bounds; ambient.frame = root.bounds
        sidebar.frame = NSRect(x:0,y:0,width:sidebarWidth,height:h)
        sidebarDivider.frame = NSRect(x:sidebarWidth-4,y:0,width:8,height:h)
        let headerHeight: CGFloat = page == "preferences" ? 164 : 104
        header.frame = NSRect(x:sidebarWidth,y:0,width:contentWidth,height:headerHeight)
        scroll.frame = NSRect(x:sidebarWidth,y:headerHeight,width:contentWidth,height:h-headerHeight-50)
        footer.frame = NSRect(x:sidebarWidth,y:h-50,width:contentWidth,height:50)
        body.frame.size.width = scroll.contentSize.width
        heading?.frame.size.width = contentWidth-80
        subtitle?.frame.size.width = contentWidth-80
        preferenceSaveLabel?.frame.origin.x = contentWidth-174
        preferenceTabs?.frame.size.width = contentWidth-60
        layoutFooter()
        for (id,button) in navigation {
            button.frame.size.width = sidebarWidth-28
            if id == "about" { button.frame.origin.y = h-76 }
        }
    }
    func layoutFooter() {
        let w = root.bounds.width, h = root.bounds.height
        let rightMargin: CGFloat = 30
        let spacing: CGFloat = 10
        let buttonY = h - 42
        var rightX = w - rightMargin
        if let start = startButton, start.superview == root, !start.isHidden {
            let startWidth: CGFloat = 140
            start.frame = NSRect(x:rightX-startWidth,y:buttonY,width:startWidth,height:34)
            rightX = start.frame.minX - spacing
        }
        if let cancel = cancelButton, !cancel.isHidden {
            let cancelWidth: CGFloat = 96
            cancel.frame = NSRect(x:rightX-cancelWidth,y:buttonY,width:cancelWidth,height:34)
            rightX = cancel.frame.minX - spacing
        }
        if let tasks = tasksButton, !tasks.isHidden {
            let tasksWidth: CGFloat = 90
            tasks.frame = NSRect(x:rightX-tasksWidth,y:buttonY,width:tasksWidth,height:34)
            rightX = tasks.frame.minX - spacing
        }
        let leftX = sidebarWidth + 33
        let trailing = rightX == w - rightMargin ? w - rightMargin : rightX - 6
        let available = max(0, trailing - leftX)
        statusLabel?.frame = NSRect(x:leftX,y:h-32,width:available,height:18)
        progressBar?.frame = NSRect(x:leftX,y:h-11,width:available,height:4)
    }

    /// Keep the window chrome useful when more than one compression worker is
    /// running. A compression may coexist with another compression, while
    /// preview/list/extract/test remain serialized because they share the
    /// archive selection shown by the window.
    func registerTask(id: UUID, request: [String:Any], name: String) {
        let action = request["action"] as? String ?? ""
        let destination = request["destination"] as? String
        activeTasks[id] = ActiveTaskState(name:name,action:action,destination:destination,progress:0,message:"正在准备…")
        taskOrder.removeAll { $0 == id }
        taskOrder.append(id)
        if action == "compress", let destination { activeDestinationPaths.insert(destination) }
        refreshTaskUI()
    }
    func updateTask(id: UUID, percent: Double, message: String) {
        guard activeTasks[id] != nil else { return }
        activeTasks[id]?.progress = max(0,min(100,percent))
        activeTasks[id]?.message = message
        refreshTaskUI()
    }
    func removeTask(id: UUID) {
        guard let task = activeTasks.removeValue(forKey:id) else { return }
        taskOrder.removeAll { $0 == id }
        if let destination = task.destination { activeDestinationPaths.remove(destination); activeDestinationPaths.remove(destination+".001") }
        drainPendingCompressions()
        refreshTaskUI()
    }
    func cancelAllTasks() {
        pendingCompressions.removeAll()
        let activeDestinations = activeTasks.values.compactMap(\.destination)
        activeDestinationPaths = Set(activeDestinations + activeDestinations.map { $0 + ".001" })
        runner.cancel()
        refreshTaskUI()
    }
    func drainPendingCompressions() {
        while activeCompressionCount < maxConcurrentCompressions, !pendingCompressions.isEmpty {
            let job = pendingCompressions.removeFirst()
            if let destination = job.request["destination"] as? String {
                activeDestinationPaths.remove(destination)
                activeDestinationPaths.remove(destination+".001")
            }
            perform(job.request,title:job.name,record:job.record,notify:job.notify,attempted:job.attempted,completion:job.completion)
        }
    }
    func compressionTaskSnapshots() -> [CompressionTaskItem] {
        let running = taskOrder.compactMap { id -> CompressionTaskItem? in
            guard let task = activeTasks[id], task.action == "compress" else { return nil }
            return CompressionTaskItem(id:id,name:task.name,percent:task.progress,message:task.message,queued:false)
        }
        let queued = pendingCompressions.map { job in
            CompressionTaskItem(id:job.id,name:job.name,percent:0,message:"排队中",queued:true)
        }
        return running + queued
    }
    func showCompressionProgressPanel(expanded: Bool) {
        let snapshots = compressionTaskSnapshots()
        guard !snapshots.isEmpty else { return }
        compressionProgressDismissed = false
        compressionProgress.setExpanded(expanded)
        compressionProgress.showOrUpdate(tasks:snapshots,present:true)
        refreshTaskUI()
    }
    func refreshTaskUI() {
        refreshStartButton()
        guard let id = latestTaskID, let task = activeTasks[id] else {
            progressBar?.isHidden = true
            cancelButton?.isHidden = true
            tasksButton?.isHidden = true
            compressionProgressDismissed = false
            compressionProgress.reset()
            layoutFooter()
            return
        }
        footer.tint = PreferencePalette.mintWash
        statusLabel.textColor = PreferencePalette.green
        let count = activeTasks.count
        let queued = pendingCompressions.count
        let suffix = count > 1 || queued > 0
            ? "（\(count) 个进行中\(queued > 0 ? "，\(queued) 个排队" : "")）"
            : ""
        statusLabel.stringValue = "\(task.message) · \(task.name)\(suffix)"
        progressBar?.isHidden = false
        progressBar?.doubleValue = task.progress
        cancelButton?.isHidden = false
        cancelButton?.title = count > 1 || queued > 0 ? "取消全部" : "取消任务"
        let snapshots = compressionTaskSnapshots()
        if snapshots.isEmpty {
            compressionProgressDismissed = false
            compressionProgress.reset()
            tasksButton?.isHidden = true
        } else {
            tasksButton?.isHidden = !compressionProgressDismissed
            compressionProgress.showOrUpdate(tasks:snapshots,present:!compressionProgressDismissed)
        }
        layoutFooter()
    }
    func refreshStartButton() {
        if let button = startButton {
            if page == "compress" {
                button.isHidden = inputs.isEmpty
                button.isEnabled = !inputs.isEmpty && !hasActiveNonCompression
            } else {
                button.isHidden = runner.busy
                button.isEnabled = !runner.busy && archive != nil
            }
        }
        layoutFooter()
    }

    @objc func accessibilityDisplayChanged() {
        func invalidate(_ view: NSView) {
            view.needsDisplay = true; view.subviews.forEach(invalidate)
        }
        invalidate(root)
    }

    func buildSidebar() {
        let logo = NSImageView(frame:NSRect(x:24,y:43,width:44,height:44)); logo.image = makeLogo(size:128); sidebar.addSubview(logo)
        sidebar.addSubview(label("Hzip-tool",NSRect(x:80,y:46,width:112,height:26),size:20,weight:.semibold))
        sidebar.addSubview(label("本机压缩工具",NSRect(x:82,y:75,width:112,height:16),size:10,weight:.medium,color:muted))
        sidebar.addSubview(label("工作空间",NSRect(x:24,y:113,width:160,height:18),size:11,color:muted))
        let items = [("compress","压缩文件","archivebox"),("extract","解压文件","tray.and.arrow.down"),("archive","压缩包预览","doc.text.magnifyingglass"),("history","任务记录","clock.arrow.circlepath"),("preferences","通用设置","slider.horizontal.3"),("passwords","密码本","key"),("services","权限与右键菜单","cursorarrow.click")]
        for (i,item) in items.enumerated() {
            let y: CGFloat = CGFloat(i < 4 ? 145+i*45 : 364+(i-4)*45)
            let button = ActionButton(item.1,frame:NSRect(x:14,y:y,width:184,height:38)) { [weak self] in self?.navigate(item.0) }
            button.navigationStyle = true; button.autoresizingMask = [.width]
            button.isBordered = false; button.alignment = .left; button.imagePosition = .imageLeading
            button.image = NSImage(systemSymbolName:item.2,accessibilityDescription:item.1)
            button.imageHugsTitle = true; button.font = .systemFont(ofSize:13,weight:.medium)
            button.wantsLayer = true; button.layer?.cornerRadius = 7
            sidebar.addSubview(button); navigation[item.0] = button
        }
        sidebar.addSubview(label("偏好设置",NSRect(x:24,y:331,width:160,height:18),size:11,color:muted))
        let about = ActionButton("关于 Hzip-tool",frame:NSRect(x:14,y:690,width:184,height:38)) { [weak self] in self?.navigate("about") }
        about.navigationStyle = true; about.autoresizingMask = [.width]
        about.isBordered = false; about.contentTintColor = muted
        sidebar.addSubview(about); navigation["about"] = about
    }

    func buildMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle:"关于 Hzip-tool",action:#selector(showAbout),keyEquivalent:"").target = self
        appMenu.addItem(withTitle:"检查更新…",action:#selector(checkForUpdates),keyEquivalent:"").target = self
        appMenu.addItem(withTitle:"设置…",action:#selector(showPreferences),keyEquivalent:",").target = self
        appMenu.addItem(withTitle:"首次使用引导…",action:#selector(showSetup),keyEquivalent:"").target = self
        let services = NSMenuItem(title:"服务",action:nil,keyEquivalent:""); services.submenu = NSMenu(); appMenu.addItem(services); NSApp.servicesMenu = services.submenu
        appMenu.addItem(.separator()); appMenu.addItem(withTitle:"隐藏 Hzip-tool",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        appMenu.addItem(withTitle:"退出 Hzip-tool",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let fileItem = NSMenuItem(); fileItem.title = "文件"; menu.addItem(fileItem); let file = NSMenu(title:"文件"); fileItem.submenu = file
        file.addItem(withTitle:"打开压缩包…",action:#selector(openArchiveMenu),keyEquivalent:"o").target = self
        file.addItem(withTitle:"添加压缩文件…",action:#selector(addFilesMenu),keyEquivalent:"n").target = self
        file.addItem(withTitle:"快速预览",action:#selector(previewMenu),keyEquivalent:" ").target = self
        let edit = NSMenuItem(); edit.title = "编辑"; menu.addItem(edit); edit.submenu = NSMenu(title:"编辑")
        for (name,selector,key) in [("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.submenu?.addItem(withTitle:name,action:Selector(selector),keyEquivalent:key)
        }
        NSApp.mainMenu = menu
    }
    @objc func showAbout() { navigate("about") }
    @objc func showPreferences() { navigate("preferences") }
    @objc func openArchiveMenu() { chooseArchive() }
    @objc func addFilesMenu() { chooseFiles() }
    @objc func previewMenu() { previewSelected() }
    func navigate(_ id: String) { page = id; render(); scroll.contentView.scroll(to:.zero); scroll.reflectScrolledClipView(scroll.contentView) }

    func render() {
        startButton?.removeFromSuperview()
        body.subviews.forEach { $0.removeFromSuperview() }
        preferenceSaveLabel?.removeFromSuperview(); preferenceSaveLabel = nil
        preferenceTabs?.removeFromSuperview(); preferenceTabs = nil
        heading.textColor = ink
        subtitle.textColor = muted
        heading.font = .systemFont(ofSize:26,weight:.semibold)
        layout()
        body.frame.size.height = 630
        inputTable = nil; archiveTable = nil; search = nil; startButton = nil
        outputField = nil; passwordField = nil; splitField = nil; archiveStatus = nil; summary = nil
        algorithmControl = nil; algorithmHint = nil
        for (id,button) in navigation {
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                button.layer?.backgroundColor = (id == page ? PreferencePalette.surface.withAlphaComponent(0.55) : NSColor.clear).cgColor
            }
            button.contentTintColor = id == page ? accent : muted
        }
        switch page {
        case "compress": showCompress()
        case "extract": showExtract()
        case "archive": showArchive()
        case "history": showHistory()
        case "preferences": showPreferencesPage()
        case "passwords": showPasswords()
        case "services": showServices()
        default: showAboutPage()
        }
        refreshStartButton()
        window?.makeFirstResponder(nil)
    }

    func title(_ name: String, _ detail: String) { heading.stringValue = name; subtitle.stringValue = detail }
    func section(_ text: String, at y: CGFloat) { body.addSubview(label(text,NSRect(x:30,y:y,width:width-60,height:24),size:14,weight:.semibold)) }
    func addCard(y: CGFloat, height: CGFloat) -> FlippedView {
        let frame = NSRect(x:30,y:y,width:width-60,height:height)
        let v: FlippedView = PreferenceSurfaceView(frame:frame)
        v.autoresizingMask = [.width]; body.addSubview(v); return v
    }
    @discardableResult func action(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat = 120, primary: Bool = false, in view: NSView? = nil, _ handler: @escaping () -> Void) -> ActionButton {
        let b = ActionButton(text,frame:NSRect(x:x,y:y,width:w,height:34),primary:primary,action:handler)
        (view ?? body).addSubview(b); return b
    }

    func dropZone(y: CGFloat, extraction: Bool) {
        let zone = DropZone(frame:NSRect(x:30,y:y,width:width-60,height:116)); zone.autoresizingMask = [.width]
        zone.onFiles = { [weak self] urls in self?.acceptFiles(urls, forceCompress:!extraction) }
        zone.addSubview(symbol(extraction ? "tray.and.arrow.down" : "archivebox",NSRect(x:24,y:27,width:44,height:44)))
        zone.addSubview(label(extraction ? "将压缩包拖到这里" : "将文件或文件夹拖到这里",NSRect(x:88,y:27,width:410,height:27),size:17,weight:.medium))
        zone.addSubview(label(extraction ? "支持 ZIP、7Z、RAR、TAR 等常见格式" : "支持批量添加 · 保留目录结构",NSRect(x:88,y:61,width:420,height:19),size:12,color:muted))
        let b = action(extraction ? "选择压缩包…" : "添加文件…",x:zone.bounds.width-155,y:39,w:132,in:zone) { [weak self] in
            if extraction { self?.chooseArchive() } else { self?.chooseFiles() }
        }; b.autoresizingMask = [.minXMargin]
        body.addSubview(zone)
    }

    func showCompress() {
        title("压缩文件","轻松打包，安心分享。所有文件在本机处理。")
        dropZone(y:8,extraction:false)
        let selected = addCard(y:138,height:inputs.isEmpty ? 58 : 134)
        selected.addSubview(label(inputs.isEmpty ? "尚未添加文件" : "已添加 \(inputs.count) 个项目",NSRect(x:18,y:17,width:450,height:22),size:13,weight:.medium,color:inputs.isEmpty ? muted : ink))
        if !inputs.isEmpty {
            let clear = action("清空",x:selected.bounds.width-78,y:10,w:60,in:selected) { [weak self] in self?.inputs = []; self?.render() }; clear.autoresizingMask = [.minXMargin]
            inputTable = table(in:selected,frame:NSRect(x:10,y:48,width:selected.bounds.width-20,height:76),columns:[("name","文件",470),("size","大小",115)])
        }
        let sy: CGFloat = inputs.isEmpty ? 212 : 288
        section("压缩选项",at:sy)
        let settings = addCard(y:sy+33,height:380)
        settings.addSubview(label("保存到",NSRect(x:18,y:20,width:94,height:22)))
        let initial = destination ?? compressionDestination()
        outputField = field(initial.path,NSRect(x:112,y:16,width:settings.bounds.width-222,height:28))
        outputField!.autoresizingMask = [.width]; settings.addSubview(outputField!)
        let browse = action("浏览…",x:settings.bounds.width-94,y:13,w:76,in:settings) { [weak self] in self?.chooseCompressionDestination() }; browse.autoresizingMask = [.minXMargin]
        settings.addSubview(label("压缩格式",NSRect(x:18,y:65,width:94,height:22)))
        formatControl = NSSegmentedControl(labels:["ZIP","7Z"],trackingMode:.selectOne,target:self,action:#selector(formatChanged))
        formatControl!.frame = NSRect(x:112,y:60,width:172,height:30); formatControl!.selectedSegment = format == "zip" ? 0 : 1; settings.addSubview(formatControl!)
        settings.addSubview(label("ZIP 兼容性更好 · 7Z 压缩率更高",NSRect(x:304,y:66,width:340,height:20),size:11,color:muted))
        settings.addSubview(label("压缩模式",NSRect(x:18,y:110,width:94,height:22)))
        modeControl = NSSegmentedControl(labels:["快速打包","快速压缩","标准压缩","极限压缩"],trackingMode:.selectOne,target:self,action:#selector(modeChanged))
        modeControl!.frame = NSRect(x:112,y:104,width:410,height:31); modeControl!.selectedSegment = mode; settings.addSubview(modeControl!)
        summary = label(modeDescription(),NSRect(x:112,y:143,width:settings.bounds.width-134,height:20),size:11,color:muted); settings.addSubview(summary!)
        settings.addSubview(label("ZIP 算法",NSRect(x:18,y:182,width:94,height:22)))
        algorithmControl = NSPopUpButton(frame:NSRect(x:112,y:176,width:210,height:30))
        algorithmControl!.addItems(withTitles:["Deflate · 兼容优先","Zstandard · 速度优先"])
        algorithmControl!.selectItem(at:zipMethod == "zstd" ? 1 : 0)
        algorithmControl!.target = self; algorithmControl!.action = #selector(algorithmChanged); settings.addSubview(algorithmControl!)
        algorithmHint = label("",NSRect(x:336,y:182,width:settings.bounds.width-350,height:20),size:11,color:muted); settings.addSubview(algorithmHint!)
        updateAlgorithmControls()
        settings.addSubview(label("加密密码",NSRect(x:18,y:236,width:94,height:22)))
        passwordField = NSSecureTextField(frame:NSRect(x:112,y:230,width:260,height:28)); passwordField!.placeholderString = "可选，留空则不加密"; settings.addSubview(passwordField!)
        headerCheck = ActionCheck("加密文件名（7Z）",on:false,frame:NSRect(x:390,y:234,width:230,height:22)); headerCheck!.isEnabled = format == "7z"; settings.addSubview(headerCheck!)
        settings.addSubview(label("分卷大小",NSRect(x:18,y:280,width:94,height:22)))
        splitField = field("0",NSRect(x:112,y:274,width:92,height:28)); settings.addSubview(splitField!)
        settings.addSubview(label("MB，0 表示不分卷",NSRect(x:218,y:280,width:190,height:20),size:12,color:muted))
        solidCheck = ActionCheck("固实压缩（7Z）",on:false,frame:NSRect(x:390,y:278,width:230,height:22)); solidCheck!.isEnabled = format == "7z"; settings.addSubview(solidCheck!)
        ignoreCheck = ActionCheck("排除 .DS_Store 等系统隐藏文件",on:defaults.bool(forKey:"ignoreMetadata"),frame:NSRect(x:18,y:332,width:330,height:24)); settings.addSubview(ignoreCheck!)
        openCheck = ActionCheck("完成后打开所在目录",on:defaults.bool(forKey:"openAfterCompression"),frame:NSRect(x:390,y:332,width:240,height:24)); settings.addSubview(openCheck!)
        startButton = action("开始压缩",x:root.bounds.width-170,y:root.bounds.height-42,w:140,primary:true,in:root) { [weak self] in self?.beginCompression() }
        body.frame.size.height = max(scroll.contentSize.height,sy+433)
    }

    func compressionDestination() -> URL {
        compressionDestination(for:inputs,format:format)
    }
    func compressionDestination(for files: [URL], format: String) -> URL {
        let first = files.first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/归档")
        var name = files.count > 1 ? "归档" : first.deletingPathExtension().lastPathComponent
        if files.count == 1, (try? first.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true { name = first.lastPathComponent }
        if defaults.bool(forKey:"appendDate") { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; name += "_"+f.string(from:Date()) }
        return uniqueURL(first.deletingLastPathComponent().appendingPathComponent(name+"."+format),reserving:activeDestinationPaths)
    }
    func compressionExcludes(ignoreMetadata: Bool) -> [String] {
        var excludes = defaults.string(forKey:"customExcludes")?.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty } ?? []
        if ignoreMetadata { excludes += [".DS_Store","._*","__MACOSX",".localized",".Spotlight-V100",".Trashes",".fseventsd"] }
        return excludes
    }
    func modeDescription() -> String {
        ["仅打包，不压缩。适合图片、视频等已压缩文件。","较低压缩率，优先节省 CPU 与处理时间。","平衡压缩率与速度，7Z 使用 8 MB 字典。","提高压缩率，耗时和内存会增加；7Z 使用 32 MB 字典。"][mode]
    }
    @objc func formatChanged() {
        format = formatControl?.selectedSegment == 1 ? "7z" : "zip"
        if let output = outputField { output.stringValue = URL(fileURLWithPath:output.stringValue).deletingPathExtension().appendingPathExtension(format).path }
        solidCheck?.isEnabled = format == "7z"; headerCheck?.isEnabled = format == "7z"
        if format == "zip" { solidCheck?.state = .off; headerCheck?.state = .off }
        updateAlgorithmControls()
    }
    func updateAlgorithmControls() {
        algorithmControl?.isEnabled = format == "zip" && mode != 0
        algorithmHint?.stringValue = mode == 0 ? "仅打包，不进行压缩" : (format == "7z" ? "7Z 使用 LZMA2" : (zipMethod == "zstd" ? "解压工具需支持 Zstandard" : "适合系统自带解压工具"))
    }
    @objc func algorithmChanged() { zipMethod = algorithmControl?.indexOfSelectedItem == 1 ? "zstd" : "deflate"; updateAlgorithmControls() }
    @objc func modeChanged() { mode = modeControl?.selectedSegment ?? 1; summary?.stringValue = modeDescription(); updateAlgorithmControls() }
    func chooseCompressionDestination() {
        let panel = NSSavePanel(); panel.title = "保存压缩包"; panel.nameFieldStringValue = URL(fileURLWithPath:outputField?.stringValue ?? "归档.zip").lastPathComponent
        panel.directoryURL = URL(fileURLWithPath:outputField?.stringValue ?? compressionDestination().path).deletingLastPathComponent()
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.destination = url.pathExtension.lowercased() == self?.format ? url : url.appendingPathExtension(self?.format ?? "zip")
            self?.outputField?.stringValue = self?.destination?.path ?? url.path
        }
    }
    func chooseFiles(replaceSelection: Bool = false) {
        let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.title = "添加需要压缩的文件"; panel.prompt = "添加"
        panel.beginSheetModal(for:window) { [weak self] response in
            if response == .OK {
                if replaceSelection { self?.inputs = [] }
                self?.acceptFiles(panel.urls,forceCompress:true)
            }
        }
    }
    func acceptFiles(_ urls: [URL], forceCompress: Bool = false) {
        guard !runner.busy || (forceCompress && !hasActiveNonCompression) else {
            alert("任务正在进行", "预览、解压或检查任务尚未完成，请先等待或取消任务。")
            return
        }
        if !forceCompress, urls.count == 1, let url = urls.first, archiveURL(url) {
            archive = url; archivePassword = ""; entries = []; page = defaults.bool(forKey:"doubleClickExtract") ? "extract" : "archive"; render()
            if page == "archive" { loadArchive() }
        } else {
            inputs = Array(NSOrderedSet(array:inputs+urls).array as? [URL] ?? urls); destination = nil; page = "compress"; render()
        }
    }
    func chooseArchive() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.title = "打开压缩包"
        panel.beginSheetModal(for:window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.archive = url; self?.archivePassword = ""; self?.entries = []
                if self?.page != "extract" { self?.page = "archive" }; self?.render(); if self?.page == "archive" { self?.loadArchive() }
            }
        }
    }
    func requestBase(_ action: String) -> [String:Any] { ["action":action,"threads":defaults.integer(forKey:"threads")] }
    func beginCompression() {
        guard !inputs.isEmpty else { return }
        guard let value = UInt64(splitField?.stringValue ?? "0"), value <= 1_048_576 else { alert("分卷大小无效","请输入 0 到 1,048,576 之间的整数（MB）。"); return }
        let requested = URL(fileURLWithPath:outputField?.stringValue ?? compressionDestination().path)
        let dest = activeDestinationPaths.contains(requested.path) ? uniqueURL(requested,reserving:activeDestinationPaths) : requested
        if dest != requested { outputField?.stringValue = dest.path }
        var request = requestBase("compress")
        request["paths"] = inputs.map(\.path); request["destination"] = dest.path; request["format"] = format
        if format == "zip" { request["zip_method"] = zipMethod }
        request["level"] = [0,1,5,9][mode]; request["dictionary_mb"] = mode == 3 ? 32 : (mode == 1 ? 4 : 8)
        request["solid"] = format == "7z" && solidCheck?.state == .on
        request["header_encryption"] = format == "7z" && headerCheck?.state == .on
        request["split_mb"] = value; request["password"] = passwordField?.stringValue ?? ""
        request["excludes"] = compressionExcludes(ignoreMetadata:ignoreCheck?.state == .on)
        let open = openCheck?.state == .on
        perform(request,title:dest.lastPathComponent) { [weak self] result in
            if let output = result.output { self?.destination = uniqueURL(dest,reserving:self?.activeDestinationPaths ?? []); self?.outputField?.stringValue = self?.destination?.path ?? ""
                if open { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            }
        }
    }

    func showExtract() {
        title("解压文件","选择压缩包与目标目录，保留完整的文件结构。")
        dropZone(y:8,extraction:true)
        let source = addCard(y:138,height:76)
        source.addSubview(symbol("doc.zipper",NSRect(x:18,y:21,width:30,height:30)))
        source.addSubview(label(archive?.lastPathComponent ?? "尚未选择压缩包",NSRect(x:62,y:17,width:source.bounds.width-170,height:24),size:14,weight:.medium))
        source.addSubview(label(archive?.deletingLastPathComponent().path ?? "ZIP / 7Z / RAR / TAR / GZIP / BZIP2 / XZ / ISO / CAB",NSRect(x:62,y:44,width:source.bounds.width-90,height:18),size:11,color:muted))
        section("解压选项",at:237)
        let options = addCard(y:271,height:227)
        options.addSubview(label("目标目录",NSRect(x:18,y:24,width:94,height:22)))
        let target = archive.map { uniqueURL($0.deletingPathExtension()) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/归档")
        outputField = field(target.path,NSRect(x:112,y:18,width:options.bounds.width-222,height:28)); outputField!.autoresizingMask = [.width]; options.addSubview(outputField!)
        let browse = action("浏览…",x:options.bounds.width-94,y:15,w:76,in:options) { [weak self] in self?.chooseExtractionDestination() }; browse.autoresizingMask = [.minXMargin]
        mergeCheck = ActionCheck("直接解压到此目录（同名项目自动重命名）",on:false,frame:NSRect(x:112,y:66,width:480,height:24)); options.addSubview(mergeCheck!)
        options.addSubview(label("加密密码",NSRect(x:18,y:111,width:94,height:22)))
        passwordField = NSSecureTextField(frame:NSRect(x:112,y:104,width:options.bounds.width-136,height:28)); passwordField!.placeholderString = "可选，遇到加密文件时会询问"; passwordField!.stringValue = archivePassword
        passwordField!.autoresizingMask = [.width]; options.addSubview(passwordField!)
        openCheck = ActionCheck("完成后打开目标目录",on:defaults.bool(forKey:"openAfterExtraction"),frame:NSRect(x:18,y:157,width:400,height:24)); options.addSubview(openCheck!)
        trashCheck = ActionCheck("解压成功后，将原压缩包移到废纸篓",on:false,frame:NSRect(x:18,y:192,width:500,height:24)); options.addSubview(trashCheck!)
        let preview = action("浏览内容",x:30,y:522,w:118) { [weak self] in self?.navigate("archive"); self?.loadArchive() }; preview.isEnabled = archive != nil && !runner.busy
        let test = action("检查完整性",x:162,y:522,w:118) { [weak self] in self?.testArchive() }; test.isEnabled = archive != nil && !runner.busy
        startButton = action("开始解压",x:root.bounds.width-170,y:root.bounds.height-42,w:140,primary:true,in:root) { [weak self] in self?.beginExtraction() }
        body.addSubview(label("默认创建独立文件夹，已有文件不会被覆盖。",NSRect(x:31,y:581,width:width-62,height:20),size:12,color:muted))
    }
    func chooseExtractionDestination() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.title = "选择解压位置"
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self = self else { return }
            let dest = self.mergeCheck?.state == .on ? url : uniqueURL(url.appendingPathComponent(self.archive?.deletingPathExtension().lastPathComponent ?? "归档"))
            self.outputField?.stringValue = dest.path
        }
    }
    func beginExtraction() {
        guard let archive = archive else { return }
        var request = requestBase("extract"); request["paths"] = [archive.path]
        request["destination"] = outputField?.stringValue ?? uniqueURL(archive.deletingPathExtension()).path
        request["password"] = passwordField?.stringValue ?? archivePassword; request["merge"] = mergeCheck?.state == .on
        let trash = trashCheck?.state == .on, open = openCheck?.state == .on
        perform(request,title:archive.lastPathComponent) { [weak self] result in
            if trash {
                do { try FileManager.default.trashItem(at:archive,resultingItemURL:nil) }
                catch { self?.alert("已解压，原文件保留",error.localizedDescription) }
            }
            if let output = result.output, open { NSWorkspace.shared.open(output) }
        }
    }
    func testArchive() {
        guard let archive = archive else { return }
        var r = requestBase("test"); r["paths"] = [archive.path]; r["password"] = archivePassword
        perform(r,title:archive.lastPathComponent) { [weak self] _ in self?.alert("压缩包完整","所有文件均通过完整性检查。") }
    }

    func showArchive() {
        title("压缩包预览","浏览内容无需完整解压。选中文件，按空格快速预览。")
        let top = addCard(y:8,height:77)
        top.addSubview(symbol("doc.zipper",NSRect(x:17,y:23,width:31,height:31)))
        top.addSubview(label(archive?.lastPathComponent ?? "打开一个压缩包",NSRect(x:62,y:16,width:top.bounds.width-220,height:25),size:15,weight:.semibold))
        archiveStatus = label(archive == nil ? "支持 ZIP、7Z、RAR 和多种归档格式" : "\(entries.count) 个项目 · 原始大小 \(prettySize(entries.reduce(0) { $0 + $1.size }))",NSRect(x:62,y:46,width:top.bounds.width-110,height:18),size:11,color:muted); top.addSubview(archiveStatus!)
        let open = action("打开…",x:top.bounds.width-117,y:22,w:96,in:top) { [weak self] in self?.chooseArchive() }; open.autoresizingMask = [.minXMargin]
        search = NSSearchField(frame:NSRect(x:30,y:106,width:width-60,height:29)); search!.placeholderString = "搜索文件名或路径"; search!.delegate = self; search!.autoresizingMask = [.width]; body.addSubview(search!)
        visibleEntries = entries
        let container = addCard(y:153,height:364)
        archiveTable = table(in:container,frame:NSRect(x:1,y:1,width:container.bounds.width-2,height:362),columns:[("name","文件名 / 路径",360),("size","原始大小",110),("packed","压缩大小",110),("lock","加密",50)]) as? ArchiveTable
        archiveTable?.onSpace = { [weak self] in self?.previewSelected() }
        archiveTable?.target = self; archiveTable?.doubleAction = #selector(doubleClickEntry)
        let menu = NSMenu(); menu.addItem(withTitle:"快速预览",action:#selector(previewMenu),keyEquivalent:"").target = self
        menu.addItem(withTitle:"解压压缩包…",action:#selector(extractMenu),keyEquivalent:"").target = self; archiveTable?.menu = menu
        let preview = action("快速预览",x:30,y:540,w:116) { [weak self] in self?.previewSelected() }; preview.isEnabled = archive != nil && !runner.busy
        let refresh = action("重新读取",x:160,y:540,w:116) { [weak self] in self?.loadArchive() }; refresh.isEnabled = archive != nil && !runner.busy
        startButton = action("解压到…",x:root.bounds.width-170,y:root.bounds.height-42,w:140,primary:true,in:root) { [weak self] in self?.navigate("extract") }
        if archive == nil { body.addSubview(label("点击「打开」或将压缩包拖入窗口。",NSRect(x:32,y:595,width:width-64,height:20),size:12,color:muted)) }
    }
    @objc func extractMenu() { navigate("extract") }
    @objc func doubleClickEntry() { previewSelected() }
    func loadArchive() {
        guard let archive = archive, !runner.busy else { return }
        var r = requestBase("list"); r["paths"] = [archive.path]; r["password"] = archivePassword
        entries = []; visibleEntries = []; archiveTable?.reloadData(); archiveStatus?.stringValue = "正在读取压缩包目录…"
        perform(r,title:archive.lastPathComponent,record:false) { [weak self] result in
            self?.entries = result.entries; self?.visibleEntries = result.entries; self?.archiveTable?.reloadData()
            self?.archiveStatus?.stringValue = "\(result.entries.count) 个项目 · 原始大小 \(prettySize(result.entries.reduce(0) { $0 + $1.size }))"
        }
    }
    func controlTextDidChange(_ obj: Notification) {
        if let input = obj.object as? NSTextField, input.identifier?.rawValue == "customExcludes" {
            let saved = input.stringValue == (defaults.string(forKey:"customExcludes") ?? "")
            preferenceSaveLabel?.stringValue = saved ? "开关即时保存" : "规则待保存"
            statusLabel.stringValue = saved ? "排除规则与已保存内容一致" : "排除规则尚未保存 · 按回车或点击「保存规则」"
            return
        }
        guard let field = obj.object as? NSSearchField, field == search else { return }
        let query = field.stringValue
        visibleEntries = query.isEmpty ? entries : entries.filter { $0.path.localizedCaseInsensitiveContains(query) }
        archiveTable?.reloadData()
    }
    func previewSelected() {
        guard !runner.busy, let archive = archive, let table = archiveTable, visibleEntries.indices.contains(table.selectedRow) else { return }
        let entry = visibleEntries[table.selectedRow]
        guard !entry.directory else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FastZip-preview-"+UUID().uuidString)
        var r = requestBase("preview"); r["paths"] = [archive.path]; r["password"] = archivePassword
        r["member"] = entry.path; r["destination"] = folder.path
        perform(r,title:entry.path,record:false) { [weak self] result in
            guard let self = self, let url = result.output else { return }
            self.previewURL = url; self.previewDirectories.append(folder)
            if !self.isSelfTesting, let panel = QLPreviewPanel.shared() { panel.updateController(); panel.reloadData(); panel.makeKeyAndOrderFront(nil) }
        }
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewURL as NSURL? }

    func table(in parent: NSView, frame: NSRect, columns: [(String,String,CGFloat)]) -> NSTableView {
        let s = NSScrollView(frame:frame); s.hasVerticalScroller = true; s.autoresizingMask = [.width,.height]
        s.drawsBackground = false
        let t: NSTableView = page == "archive" ? ArchiveTable() : NSTableView()
        t.identifier = NSUserInterfaceItemIdentifier(page == "archive" ? "archive" : "inputs")
        t.frame = NSRect(x:0,y:0,width:frame.width,height:frame.height)
        t.dataSource = self; t.delegate = self; t.rowHeight = 31; t.intercellSpacing = NSSize(width:10,height:1)
        t.usesAlternatingRowBackgroundColors = true; t.style = .plain; t.allowsMultipleSelection = false
        t.backgroundColor = .clear
        t.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        for (id,name,w) in columns { let col = NSTableColumn(identifier:NSUserInterfaceItemIdentifier(id)); col.title = name; col.width = w; t.addTableColumn(col) }
        s.documentView = t; parent.addSubview(s); return t
    }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView.identifier?.rawValue == "archive" ? visibleEntries.count : inputs.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = column?.identifier.rawValue ?? "name"
        var text = "", image: String? = nil
        if tableView.identifier?.rawValue == "archive", visibleEntries.indices.contains(row) {
            let e = visibleEntries[row]
            switch id { case "size": text = e.directory ? "—" : prettySize(e.size)
            case "packed": text = e.directory || e.packed == 0 ? "—" : prettySize(e.packed)
            case "lock": text = e.encrypted ? "是" : "—"
            default: text = e.path; image = e.directory ? "folder.fill" : "doc" }
        } else if inputs.indices.contains(row) {
            let url = inputs[row]; let values = try? url.resourceValues(forKeys:[.fileSizeKey,.isDirectoryKey])
            if id == "size" { text = values?.isDirectory == true ? "文件夹" : prettySize(UInt64(values?.fileSize ?? 0)) }
            else { text = url.lastPathComponent; image = values?.isDirectory == true ? "folder.fill" : "doc" }
        }
        let v = NSTableCellView(); let x: CGFloat = image == nil ? 6 : 31
        let textField = label(text,NSRect(x:x,y:7,width:max(40,(column?.width ?? 240)-x-8),height:19),size:12,color:id == "name" ? ink : muted)
        textField.autoresizingMask = [.width]; v.textField = textField; v.addSubview(textField)
        if let image = image { let iv = symbol(image,NSRect(x:7,y:8,width:17,height:17),color:muted); v.imageView = iv; v.addSubview(iv) }
        return v
    }

    func perform(_ request: [String:Any], title name: String, record: Bool = true, notify: Bool = true, attempted: Set<String> = [], completion: @escaping (CoreResult) -> Void) {
        let action = request["action"] as? String ?? ""
        let isCompression = action == "compress"
        // Compression workers are independent. Other operations still use the
        // single archive selection shown in the window, so keep them serial.
        guard !runner.busy || (isCompression && !hasActiveNonCompression) else { return }
        do { try FileAccess.check(request) }
        catch {
            let issue = error as? FileAccessIssue
            let underlying = issue?.underlying ?? error
            let result = CoreResult(output:nil,entries:[],seconds:0,error:underlying.localizedDescription,kind:FileAccess.isPermissionError(underlying) ? "permission" : "error")
            statusLabel.stringValue = "无法访问所选位置"
            if !isSelfTesting {
                if result.kind == "permission" {
                    showFileAccessHelp(issue?.url,writing:issue?.writing ?? false,action:action,
                        request:request,readOnly:FileAccess.isReadOnlyError(underlying)) { [weak self] in
                        self?.perform(request,title:name,record:record,notify:notify,attempted:attempted,completion:completion)
                    }
                }
                else { alert("无法访问所选位置",underlying.localizedDescription) }
            }
            operationObserver?(result); return
        }
        if isCompression && activeCompressionCount >= maxConcurrentCompressions {
            if let destination = request["destination"] as? String {
                activeDestinationPaths.insert(destination)
                activeDestinationPaths.insert(destination+".001")
            }
            pendingCompressions.append(PendingCompression(request:request,name:name,record:record,notify:notify,attempted:attempted,completion:completion))
            refreshTaskUI()
            return
        }
        let id = UUID()
        registerTask(id:id,request:request,name:name)
        runner.run(id:id,request,progress:{ [weak self] pct,message in
            self?.updateTask(id:id,percent:pct,message:message)
        }) { [weak self] result in
            guard let self = self else { return }
            self.removeTask(id:id)
            if self.activeTasks.isEmpty && self.pendingCompressions.isEmpty {
                self.footer.tint = PreferencePalette.sidebar
                self.statusLabel.textColor = muted
                self.progressBar.isHidden = true; self.cancelButton.isHidden = true; self.tasksButton.isHidden = true
                self.layoutFooter()
            } else {
                self.refreshTaskUI()
            }
            if result.kind == "password", result.error != nil {
                let current = request["password"] as? String ?? ""; var tried = attempted; tried.insert(current)
                if self.defaults.bool(forKey:"autoFill"), let candidate = PasswordVault.shared.records.reversed().prefix(20).compactMap({PasswordVault.shared.password($0.id)}).first(where:{!tried.contains($0)}) {
                    var retry = request; retry["password"] = candidate
                    self.perform(retry,title:name,record:record,notify:notify,attempted:tried,completion:completion); return
                }
                self.statusLabel.stringValue = "压缩包需要密码"
                self.askPassword(name) { password in
                    guard let password = password else { self.statusLabel.stringValue = "已取消输入密码"; return }
                    var retry = request; retry["password"] = password
                    self.perform(retry,title:name,record:record,notify:notify,attempted:tried,completion:completion)
                }; return
            }
            if record && !self.isSelfTesting {
                let message = result.error.map(self.historySummary) ?? (result.warningCount == 0 ? "完成" : "完成，跳过 \(result.warningCount) 项已移除或不支持的内容")
                self.history.insert(TaskRecord(title:name,action:action,output:result.output?.path ?? "",date:Date(),seconds:result.seconds,success:result.error == nil,message:message),at:0)
            }
            if let error = result.error {
                if self.activeTasks.isEmpty {
                    self.statusLabel.stringValue = result.kind == "cancelled" ? "任务已取消" : "任务未完成"
                }
                if result.kind != "cancelled" && !self.isSelfTesting {
                    if FileAccess.isPermissionMessage(error) {
                        self.showFileAccessHelp(nil,writing:error.lowercased().contains("read-only"),action:action,
                            request:request,readOnly:error.lowercased().contains("read-only")) { [weak self] in
                            self?.perform(request,title:name,record:record,notify:notify,attempted:attempted,completion:completion)
                        }
                    }
                    else { self.alert("无法完成操作",error) }
                }
            } else {
                if self.activeTasks.isEmpty {
                    let warning = result.warningCount == 0 ? "" : "（跳过 \(result.warningCount) 项已移除或不支持的内容）"
                    self.statusLabel.stringValue = "完成 · \(String(format:"%.2f",result.seconds)) 秒 · \(name)\(warning)"
                }
                if let password = request["password"] as? String, !password.isEmpty {
                    if action != "compress" { self.archivePassword = password }
                    if !self.isSelfTesting && self.defaults.bool(forKey:"rememberPasswords"), !PasswordVault.shared.add(password,name:name) {
                        self.alert("密码未保存","操作已完成，但无法将密码写入钥匙串。")
                    }
                }
                completion(result)
                if notify && !self.runner.busy && self.shouldNotifyCompletion(action:action,result:result) {
                    if self.defaults.bool(forKey:"completionSound") && !self.isSelfTesting { NSSound(named:"Glass")?.play() }
                    if self.defaults.bool(forKey:"completionPrompt") && !self.isSelfTesting { self.showCompletion(result,name:name,action:action) }
                }
            }
            if self.page == "history" { self.render() }
            self.operationObserver?(result)
            self.finishBackgroundWorkIfNeeded()
        }
    }
    func askPassword(_ name: String, completion: @escaping (String?) -> Void) {
        presentWindow()
        let a = NSAlert(); a.messageText = "请输入压缩包密码"; a.informativeText = name
        a.addButton(withTitle:"继续"); a.addButton(withTitle:"取消")
        let p = NSSecureTextField(frame:NSRect(x:0,y:0,width:320,height:28)); p.placeholderString = "密码"; a.accessoryView = p
        a.window.initialFirstResponder = p
        a.beginSheetModal(for:window) { response in completion(response == .alertFirstButtonReturn ? p.stringValue : nil) }
    }
    func historySummary(_ message: String) -> String {
        let lines = message.components(separatedBy:.newlines)
            .map { $0.trimmingCharacters(in:.whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return "任务未完成" }
        let clipped = first.count > 160 ? String(first.prefix(160)) + "…" : first
        return lines.count > 1 ? "\(clipped)（共 \(lines.count) 条）" : clipped
    }
    func makeAlert(_ title: String, _ message: String) -> NSAlert {
        let a = NSAlert()
        a.messageText = title
        a.addButton(withTitle:"好")
        let trimmed = message.trimmingCharacters(in:.whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy:.newlines)
        if lines.count <= 4 && trimmed.count <= 240 {
            a.informativeText = trimmed
            return a
        }
        // Long multi-line errors in NSAlert.informativeText push the sheet and its
        // buttons far off-screen and can freeze AppKit layout. Keep the sheet
        // compact with a fixed-height scrollable text box.
        let firstLine = lines.first { !$0.trimmingCharacters(in:.whitespaces).isEmpty } ?? title
        let summaryLine = firstLine.count > 160 ? String(firstLine.prefix(160)) + "…" : firstLine
        a.informativeText = lines.count > 1
            ? "\(summaryLine)\n共 \(lines.count) 行详细信息，可滚动或复制查看。"
            : summaryLine
        let displayLimit = 16_384
        let bodyText = trimmed.count > displayLimit
            ? String(trimmed.prefix(displayLimit)) + "\n\n…（内容过长，仅显示前 \(displayLimit) 个字符）"
            : trimmed
        let scrollView = NSScrollView(frame:NSRect(x:0,y:0,width:440,height:180))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.autohidesScrollers = false
        let textView = NSTextView(frame:NSRect(x:0,y:0,width:424,height:180))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.font = .monospacedSystemFont(ofSize:11,weight:.regular)
        textView.textContainerInset = NSSize(width:6,height:6)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = bodyText
        scrollView.documentView = textView
        a.accessoryView = scrollView
        a.addButton(withTitle:"复制详情")
        return a
    }
    func alert(_ title: String, _ message: String) {
        presentWindow()
        let a = makeAlert(title, message)
        a.beginSheetModal(for:window) { response in
            if response == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message,forType:.string)
            }
        }
    }

    func showHistory() {
        title("任务记录","最近 100 次操作，仅保存在这台 Mac 上。")
        let items = history
        if items.isEmpty {
            let c = addCard(y:14,height:220); c.addSubview(symbol("clock.arrow.circlepath",NSRect(x:30,y:36,width:46,height:46)))
            c.addSubview(label("还没有任务记录",NSRect(x:30,y:112,width:500,height:28),size:20,weight:.medium))
            c.addSubview(label("完成一次压缩或解压后，结果会出现在这里。",NSRect(x:30,y:156,width:580,height:22),color:muted)); return
        }
        for (i,t) in items.enumerated() {
            let c = addCard(y:CGFloat(i)*96+8,height:82)
            c.addSubview(symbol(t.success ? "checkmark.circle.fill" : "exclamationmark.circle",NSRect(x:18,y:26,width:28,height:28),color:t.success ? NSColor.systemGreen : NSColor.systemOrange))
            c.addSubview(label(t.title,NSRect(x:61,y:14,width:c.bounds.width-200,height:23),size:14,weight:.medium))
            let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
            let names = ["compress":"压缩","extract":"解压","test":"完整性检查"]
            let summary = t.success ? t.message : historySummary(t.message)
            c.addSubview(label("\(names[t.action] ?? t.action) · \(f.string(from:t.date)) · \(String(format:"%.2f",t.seconds)) 秒 · \(summary)",NSRect(x:61,y:45,width:c.bounds.width-90,height:19),size:11,color:muted))
            if t.success { let b = action("在 Finder 显示",x:c.bounds.width-144,y:14,w:126,in:c) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:t.output)]) }; b.autoresizingMask = [.minXMargin] }
        }
        let y = CGFloat(items.count)*96+20
        action("清空记录",x:30,y:y,w:120) { [weak self] in self?.history = []; self?.render() }
        body.frame.size.height = y+75
    }

    func preferenceCheck(_ name: String, key: String, y: CGFloat, in view: NSView) {
        let check = ActionCheck(name,on:defaults.bool(forKey:key),frame:NSRect(x:18,y:y,width:view.bounds.width-36,height:26))
        check.handler = { [weak check,weak self] in self?.defaults.set(check?.state == .on,forKey:key) }; view.addSubview(check)
    }

    func showPasswords() {
        title("密码本","常用密码存入本机钥匙串，下次解压时自动尝试。")
        let options = addCard(y:8,height:152)
        settingRow("自动保存成功使用的密码",detail:"压缩或解压成功后保存；默认关闭，可随时删除。",key:"rememberPasswords",y:0,in:options)
        settingRow("自动尝试密码本中的密码",detail:"遇到加密压缩包时尝试最近保存的密码，无需重复输入。",key:"autoFill",y:76,in:options,separator:false)
        settingsSection("已保存的密码",icon:"key",y:184)
        let records = PasswordVault.shared.records
        if !records.isEmpty {
            let add = action("添加密码…",x:width-170,y:177,w:140,primary:true) { [weak self] in self?.addPassword() }
            add.autoresizingMask = [.minXMargin]
        }
        if records.isEmpty {
            let c = addCard(y:224,height:248)
            let tile = IconTile("key.fill",frame:NSRect(x:(c.bounds.width-48)/2,y:29,width:48,height:48),tint:.systemTeal)
            tile.autoresizingMask = [.minXMargin,.maxXMargin]; c.addSubview(tile)
            let empty = label("添加你的第一个常用密码",NSRect(x:20,y:95,width:c.bounds.width-40,height:28),size:17,weight:.semibold)
            empty.alignment = .center; empty.autoresizingMask = [.width]; c.addSubview(empty)
            let detail = label("为密码取个名称，列表中只显示名称和隐藏的密码。",NSRect(x:20,y:134,width:c.bounds.width-40,height:22),size:12,color:muted)
            detail.alignment = .center; detail.autoresizingMask = [.width]; c.addSubview(detail)
            let add = action("添加密码…",x:(c.bounds.width-144)/2,y:183,w:144,primary:true,in:c) { [weak self] in self?.addPassword() }
            add.autoresizingMask = [.minXMargin,.maxXMargin]
        } else {
            for (i,r) in records.enumerated() {
                let c = addCard(y:224+CGFloat(i)*79,height:67)
                c.addSubview(IconTile("key.fill",frame:NSRect(x:18,y:17,width:32,height:32),tint:.systemTeal))
                c.addSubview(label(r.name,NSRect(x:59,y:13,width:c.bounds.width-220,height:22),weight:.medium))
                c.addSubview(label("••••••••  ·  本机钥匙串",NSRect(x:59,y:39,width:420,height:17),size:11,color:muted))
                let b = action("删除",x:c.bounds.width-89,y:16,w:70,in:c) { [weak self] in PasswordVault.shared.remove(r.id); self?.render() }; b.autoresizingMask = [.minXMargin]
            }
        }
        let y = records.isEmpty ? 492 : 224+CGFloat(records.count)*79+12
        body.addSubview(symbol("lock.shield",NSRect(x:32,y:y+2,width:16,height:16),color:muted))
        body.addSubview(label("密码仅保存在这台 Mac 的钥匙串中。",NSRect(x:57,y:y,width:width-87,height:22),size:11,color:muted))
        body.frame.size.height = max(scroll.contentSize.height,y+46)
    }
    func addPassword() {
        let a = NSAlert(); a.messageText = "添加常用密码"; a.informativeText = "密码将写入这台 Mac 的钥匙串。"
        a.addButton(withTitle:"保存"); a.addButton(withTitle:"取消")
        let v = FlippedView(frame:NSRect(x:0,y:0,width:340,height:102))
        let name = field("",NSRect(x:0,y:0,width:340,height:28),placeholder:"名称，例如：工作资料")
        let password = NSSecureTextField(frame:NSRect(x:0,y:49,width:340,height:28)); password.placeholderString = "密码"
        v.addSubview(name); v.addSubview(password); a.accessoryView = v; a.window.initialFirstResponder = name
        a.beginSheetModal(for:window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            if password.stringValue.isEmpty { self?.alert("请输入密码","密码不能为空。"); return }
            if PasswordVault.shared.add(password.stringValue,name:name.stringValue.isEmpty ? "常用密码" : name.stringValue) { self?.render() }
            else { self?.alert("无法保存密码","钥匙串写入失败，请确认钥匙串已解锁。") }
        }
    }

    func showAboutPage() {
        title("关于 Hzip-tool","轻量的原生 macOS 压缩工具。")
        let c = addCard(y:8,height:320)
        let logo = NSImageView(frame:NSRect(x:28,y:28,width:72,height:72)); logo.image = makeLogo(size:256); c.addSubview(logo)
        c.addSubview(label("Hzip-tool",NSRect(x:123,y:38,width:420,height:35),size:27,weight:.semibold))
        c.addSubview(label(AvailableUpdate.currentVersion+" · macOS 原生应用",NSRect(x:124,y:81,width:460,height:20),size:12,color:muted))
        for (i,text) in ["ZIP / 7Z 压缩与多格式解压","加密、分卷、固实压缩和快速打包","文件列表、空格预览与密码本","本地处理，默认单线程轻量模式"].enumerated() {
            c.addSubview(label(text,NSRect(x:30,y:143+CGFloat(i)*35,width:c.bounds.width-60,height:24),size:14))
        }
        let engine = addCard(y:355,height:123)
        engine.addSubview(label("Swift / AppKit + Rust + 7-Zip 26.06",NSRect(x:20,y:21,width:engine.bounds.width-40,height:24),size:14,weight:.medium))
        engine.addSubview(label("7-Zip © Igor Pavlov，使用 LGPL / BSD 及 unRAR 授权条款。",NSRect(x:20,y:61,width:engine.bounds.width-40,height:22),size:12,color:muted))
        action("查看第三方许可",x:30,y:502,w:156) { NSWorkspace.shared.open(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Third-Party-Notices.txt")) }
        body.addSubview(label("参考 FastZip 的功能与布局，采用独立代码与图标实现。",NSRect(x:32,y:571,width:width-64,height:23),size:12,color:muted))
        addUpdateSettings(y:616)
        body.frame.size.height = max(scroll.contentSize.height,920)
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        if urls.contains(where:{ $0.scheme == "hzip-tool" }) { suppressAutomaticSetup = true }
        for url in urls where url.scheme == "hzip-tool" {
            guard let request = FinderRequest(url:url) else { alert("无法执行右键操作","菜单请求无效，请重新选择文件后重试。"); continue }
            if let message = handleArchiveCommand(request.command,urls:request.urls) { alert("无法执行右键操作",message) }
        }
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { if window == nil { pendingOpen += files } else { presentWindow(); acceptFiles(files) } }
    }
    @objc func receiveFinderURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword:AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string:text) else { return }
        application(NSApp,open:[url])
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { presentWindow(); return true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updateTimer?.invalidate(); updateCheckTimer?.invalidate()
        if case .installing = updater.state {} else { updater.cancel() }
        if runner.busy || !pendingCompressions.isEmpty { cancelAllTasks() }
        compressionProgress.hide()
        for url in previewDirectories { try? FileManager.default.removeItem(at:url) }
        return .terminateNow
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if runner.busy { window.orderOut(nil); return false }
        return true
    }

    // Finder extension and legacy Services share the same action handlers.
    @objc func archiveService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        var urls = pasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        if urls.isEmpty, let paths = pasteboard.propertyList(forType:NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] { urls = paths.map { URL(fileURLWithPath:$0) } }
        suppressAutomaticSetup = true
        if let message = handleArchiveCommand(userData ?? "custom",urls:urls) { error.pointee = message as NSString }
    }
    @discardableResult func handleArchiveCommand(_ command: String, urls: [URL]) -> String? {
        guard FinderRequest.commands.contains(command) else { return "无法识别此右键操作。" }
        let compressionCommand = command == "zip" || command == "7z" || command.hasPrefix("pack-")
            || command.hasPrefix("separate-") || command == "custom" || command.hasPrefix("encrypt-")
        guard !runner.busy || compressionCommand || command == "show" else {
            return "当前有预览、解压或检查任务正在进行，请完成后重试。"
        }
        guard command == "show" || (!urls.isEmpty && urls.allSatisfy(\.isFileURL)) else { return "没有可处理的文件。" }
        if FinderRequest.runsInBackground(command) {
            backgroundFinderRequest = true
            dismissSetup(markSeen:false)
            window.orderOut(nil)
        } else {
            presentWindow()
        }
        if command == "show" { return nil }
        if command == "preview" { archive = urls[0]; archivePassword = ""; entries = []; navigate("archive"); loadArchive(); return nil }
        if command == "password" { navigate("passwords"); addPassword(); return nil }
        if command.hasPrefix("extract") {
            runExtractionBatch(urls,command:command); return nil
        }
        inputs = urls; destination = nil; page = "compress"; format = command.contains("7z") ? "7z" : "zip"
        mode = command.contains("pack") ? 0 : 1; render()
        if command == "custom" || command.contains("encrypt") { window.makeFirstResponder(nil); return nil }
        if command.contains("separate") { runSeparate(urls,format:format,level:mode == 0 ? 0 : 1); return nil }
        beginCompression()
        return nil
    }
    func runSeparate(_ urls: [URL], format: String, level: Int) {
        guard !urls.isEmpty else { return }
        // "分别压缩" means each selected item gets its own archive. Launch
        // those independent workers together instead of making the user wait
        // for item N before item N+1 begins.
        for first in urls {
            let dest = compressionDestination(for:[first],format:format)
            var r = requestBase("compress"); r["paths"] = [first.path]; r["destination"] = dest.path; r["format"] = format
            r["level"] = level; r["dictionary_mb"] = 4
            r["excludes"] = compressionExcludes(ignoreMetadata:defaults.bool(forKey:"ignoreMetadata"))
            perform(r,title:first.lastPathComponent,notify:urls.count == 1) { [weak self] result in
                if let self = self, urls.count == 1, self.defaults.bool(forKey:"openAfterCompression"), !self.isSelfTesting, let output = result.output { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            }
        }
    }
    func runExtractionBatch(_ urls: [URL], command: String) {
        guard let first = urls.first else { return }
        archive = first; archivePassword = ""; page = "extract"; render()
        var r = requestBase("extract"); r["paths"] = [first.path]
        r["destination"] = command.contains("current") ? first.deletingLastPathComponent().path : uniqueURL(first.deletingPathExtension()).path
        r["merge"] = command.contains("current")
        perform(r,title:first.lastPathComponent,notify:urls.count == 1) { [weak self] result in
            if command.contains("trash") { try? FileManager.default.trashItem(at:first,resultingItemURL:nil) }
            if let self = self, self.defaults.bool(forKey:"openAfterExtraction"), urls.count == 1, !self.isSelfTesting, let output = result.output { NSWorkspace.shared.open(output) }
            self?.runExtractionBatch(Array(urls.dropFirst()),command:command)
        }
    }
}
