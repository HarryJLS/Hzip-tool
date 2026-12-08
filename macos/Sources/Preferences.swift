import AppKit
import Quartz

extension AppDelegate {
    func registerSettings() {
        // Preserve the previous shared preference when introducing separate defaults.
        let open = defaults.object(forKey:"openAfter") as? Bool ?? true
        defaults.register(defaults:["threads":1,"ignoreMetadata":true,"openAfter":true,
            "openAfterCompression":open,"openAfterExtraction":open,
            "rememberPasswords":false,"autoFill":true,"appendDate":false,
            "doubleClickExtract":false,"customExcludes":"","keepAlive":false,
            "showSetupAtLaunch":true,"permissionHelp":true,"completionPrompt":false,"completionSound":false,
            "checkUpdatesAutomatically":true,"installUpdatesAutomatically":false])
    }
    func shouldNotifyCompletion(action: String, result: CoreResult) -> Bool {
        result.error == nil && ["compress","extract"].contains(action)
    }
    func showCompletion(_ result: CoreResult, name: String, action: String) {
        guard window.attachedSheet == nil else { return }
        presentWindow()
        let alert = NSAlert(); alert.messageText = action == "compress" ? "压缩完成" : "解压完成"
        let warningLine = result.warningCount > 0 ? "\n跳过 \(result.warningCount) 项已移除或不支持的内容" : ""
        alert.informativeText = name+"\n耗时 "+String(format:"%.2f",result.seconds)+" 秒"+warningLine+(result.output.map { "\n\n"+$0.path } ?? "")
        alert.addButton(withTitle:"完成")
        if result.output != nil { alert.addButton(withTitle:"在 Finder 中显示") }
        alert.showsSuppressionButton = true; alert.suppressionButton?.title = "不再弹出完成提示"
        alert.beginSheetModal(for:window) { [weak self] response in
            if alert.suppressionButton?.state == .on { self?.defaults.set(false,forKey:"completionPrompt") }
            if response == .alertSecondButtonReturn, let output = result.output { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            self?.finishBackgroundWorkIfNeeded()
        }
    }

    func showPreferencesPage() {
        title("通用设置","让文件处理，更合你的习惯。")
        let saved = PreferenceStatusLabel(labelWithString:"✓  修改即时保存")
        saved.frame = NSRect(x:header.bounds.width-174,y:40,width:144,height:26)
        saved.font = .systemFont(ofSize:11,weight:.medium); saved.textColor = PreferencePalette.green
        saved.alignment = .center; saved.autoresizingMask = [.minXMargin]
        header.addSubview(saved); preferenceSaveLabel = saved
        let tabs = PreferenceSurfaceView(frame:NSRect(x:30,y:106,width:width-60,height:46))
        tabs.fill = PreferencePalette.blueWash
        tabs.autoresizingMask = [.width]
        header.addSubview(tabs); preferenceTabs = tabs
        tabs.identifier = NSUserInterfaceItemIdentifier("preferencePane")
        let stack = NSStackView(frame:tabs.bounds.insetBy(dx:5,dy:5))
        stack.orientation = .horizontal; stack.distribution = .fillEqually; stack.spacing = 5
        stack.autoresizingMask = [.width,.height]; tabs.addSubview(stack)
        for (index,item) in [("启动与提示","bell"),("文件与预览","folder"),("性能与缓存","cpu")].enumerated() {
            let button = PreferenceTabButton(item.0,icon:item.1,selected:preferencePane == index)
            button.heightAnchor.constraint(equalToConstant:36).isActive = true
            button.handler = { [weak self] in
                self?.preferencePane = index; self?.navigate("preferences")
            }
            stack.addArrangedSubview(button)
        }
        switch preferencePane {
        case 1: showFilePreferences()
        case 2: showPerformancePreferences()
        default: showPromptPreferences()
        }
    }
    func settingsSection(_ text: String, icon: String, y: CGFloat) {
        if page == "preferences" {
            body.addSubview(symbol(icon,NSRect(x:32,y:y+4,width:17,height:17),color:PreferencePalette.blue))
            body.addSubview(label(text,NSRect(x:59,y:y,width:width-89,height:25),size:13,weight:.semibold,color:PreferencePalette.text))
            return
        }
        body.addSubview(IconTile(icon,frame:NSRect(x:30,y:y,width:28,height:28)))
        body.addSubview(label(text,NSRect(x:70,y:y+2,width:width-100,height:25),size:14,weight:.semibold))
    }
    @discardableResult func settingRow(_ name: String, detail: String, key: String, y: CGFloat, in view: NSView, separator: Bool = true, rowHeight: CGFloat = 76) -> ActionToggle {
        let row = SettingRowView(frame:NSRect(x:0,y:y,width:view.bounds.width,height:rowHeight))
        row.freshStyle = page == "preferences"
        row.autoresizingMask = [.width]; row.toolTip = detail; view.addSubview(row)
        let title = label(name,NSRect(x:24,y:14,width:view.bounds.width-120,height:23),weight:.medium,color:page == "preferences" ? PreferencePalette.text : ink)
        title.autoresizingMask = [.width]; row.addSubview(title)
        let hint = label(detail,NSRect(x:24,y:39,width:view.bounds.width-120,height:rowHeight-43),size:12,color:page == "preferences" ? PreferencePalette.secondary : muted)
        hint.maximumNumberOfLines = 2; hint.lineBreakMode = .byWordWrapping
        hint.autoresizingMask = [.width]; hint.toolTip = detail; row.addSubview(hint)
        let toggle = ActionToggle(key:key,on:defaults.bool(forKey:key),frame:NSRect(x:view.bounds.width-69,y:(rowHeight-26)/2,width:49,height:26))
        toggle.autoresizingMask = [.minXMargin]; toggle.setAccessibilityLabel(name); toggle.setAccessibilityHelp(detail)
        toggle.handler = { [weak self,weak toggle] in
            self?.defaults.set(toggle?.state == .on,forKey:key)
            self?.statusLabel.stringValue = "已保存 · "+name
            self?.preferenceSaveLabel?.stringValue = "✓  已保存"
            if key == "checkUpdatesAutomatically", toggle?.state == .on, self?.isSelfTesting == false {
                self?.updater.check()
            }
        }
        row.toggle = toggle; row.addSubview(toggle)
        if separator {
            let line = NSBox(frame:NSRect(x:24,y:y+rowHeight-1,width:view.bounds.width-48,height:1))
            line.boxType = .custom; line.borderWidth = 0; line.fillColor = page == "preferences" ? PreferencePalette.border : .separatorColor
            line.autoresizingMask = [.width]; view.addSubview(line)
        }
        return toggle
    }

    func showPromptPreferences() {
        let quick = addCard(y:16,height:88)
        (quick as? PreferenceSurfaceView)?.highlighted = true
        quick.addSubview(IconTile("lock.open",frame:NSRect(x:24,y:24,width:40,height:40),tint:PreferencePalette.green))
        quick.addSubview(label("权限快速设置",NSRect(x:76,y:18,width:quick.bounds.width-256,height:25),size:15,weight:.semibold,color:PreferencePalette.text))
        quick.addSubview(label("启用 Finder 右键菜单，按需授权文件访问。",NSRect(x:76,y:48,width:quick.bounds.width-256,height:22),size:12,color:PreferencePalette.secondary))
        let setup = action("开始设置",x:quick.bounds.width-150,y:27,w:130,primary:true,in:quick) { [weak self] in self?.showSetup() }
        setup.autoresizingMask = [.minXMargin]
        settingsSection("启动与权限提示",icon:"bell",y:128)
        let prompts = addCard(y:160,height:152)
        settingRow("首次使用时显示引导",detail:"完成引导后不再自动显示，也可以稍后设置。",key:"showSetupAtLaunch",y:0,in:prompts)
        settingRow("无法访问文件时显示权限帮助",detail:"前往系统设置授权，返回后继续原任务。",key:"permissionHelp",y:76,in:prompts,separator:false)
        settingsSection("完成任务时",icon:"checkmark.circle",y:336)
        let completion = addCard(y:368,height:152)
        settingRow("显示完成提示",detail:"压缩或解压成功后提醒；关闭后可在任务记录中查看。",key:"completionPrompt",y:0,in:completion)
        settingRow("播放完成提示音",detail:"只在压缩或解压成功时播放。",key:"completionSound",y:76,in:completion,separator:false)
        addUpdateSettings(y:544)
        body.frame.size.height = max(scroll.contentSize.height,846)
    }

    func showFilePreferences() {
        settingsSection("压缩与解压",icon:"archivebox",y:0)
        let files = addCard(y:34,height:272)
        settingRow("排除系统隐藏文件",detail:"忽略 .DS_Store、._*、__MACOSX 等元数据，保持压缩包整洁。",key:"ignoreMetadata",y:0,in:files,rowHeight:68)
        settingRow("压缩包名称添加日期",detail:"在自动生成的压缩包名称后添加当天日期。",key:"appendDate",y:68,in:files,rowHeight:68)
        settingRow("压缩完成后打开所在目录",detail:"在 Finder 中选中新生成的压缩包。",key:"openAfterCompression",y:136,in:files,rowHeight:68)
        settingRow("解压完成后打开目标目录",detail:"压缩和解压可分别设置；单次任务也可单独调整。",key:"openAfterExtraction",y:204,in:files,separator:false,rowHeight:68)
        let opening = addCard(y:322,height:122)
        opening.addSubview(label("打开压缩包时",NSRect(x:20,y:18,width:240,height:24),weight:.medium,color:PreferencePalette.text))
        let behavior = NSPopUpButton(frame:NSRect(x:opening.bounds.width-252,y:14,width:232,height:30))
        behavior.addItems(withTitles:["浏览内容（默认）","进入解压页面"])
        behavior.selectItem(at:defaults.bool(forKey:"doubleClickExtract") ? 1 : 0)
        behavior.contentTintColor = PreferencePalette.blue; behavior.font = .systemFont(ofSize:12,weight:.medium)
        behavior.autoresizingMask = [.minXMargin]; behavior.target = self; behavior.action = #selector(archiveOpeningChanged(_:))
        behavior.setAccessibilityLabel("打开压缩包时的行为"); opening.addSubview(behavior)
        opening.addSubview(label("双击用 Hzip-tool 打开后，按所选方式显示。",NSRect(x:20,y:53,width:opening.bounds.width-40,height:22),size:12,color:PreferencePalette.secondary))
        action("设置默认打开应用…",x:16,y:81,w:178,in:opening) { [weak self] in self?.configureDefaultOpening() }
        settingsSection("自定义排除规则",icon:"line.3.horizontal.decrease.circle",y:468)
        let excludes = addCard(y:508,height:100)
        excludes.addSubview(label("用逗号分隔，支持 * 通配符，例如：*.tmp, *.log, node_modules",NSRect(x:20,y:16,width:excludes.bounds.width-40,height:22),size:12,color:PreferencePalette.secondary))
        let input = field(defaults.string(forKey:"customExcludes") ?? "",NSRect(x:20,y:57,width:excludes.bounds.width-136,height:28),placeholder:"*.tmp, *.log")
        input.textColor = PreferencePalette.text; input.backgroundColor = PreferencePalette.surface
        input.autoresizingMask = [.width]; input.setAccessibilityLabel("自定义排除规则"); excludes.addSubview(input)
        input.identifier = NSUserInterfaceItemIdentifier("customExcludes"); input.delegate = self
        let save = action("保存规则",x:excludes.bounds.width-106,y:53,w:88,primary:true,in:excludes) { [weak self,weak input] in
            self?.defaults.set(input?.stringValue ?? "",forKey:"customExcludes"); self?.statusLabel.stringValue = "排除规则已保存"
            self?.preferenceSaveLabel?.stringValue = "✓  已保存"
        }; save.autoresizingMask = [.minXMargin]
        save.keyEquivalent = "\r"; input.target = save; input.action = #selector(ActionButton.performAction)
        input.toolTip = "用逗号分隔规则；按回车或点击「保存规则」保存。"
        preferenceSaveLabel?.stringValue = "开关即时保存"
        body.frame.size.height = max(scroll.contentSize.height,632)
    }

    @objc func archiveOpeningChanged(_ sender: NSPopUpButton) {
        defaults.set(sender.indexOfSelectedItem == 1,forKey:"doubleClickExtract")
        statusLabel.stringValue = "已保存 · 打开压缩包时"+(sender.indexOfSelectedItem == 1 ? "进入解压页面" : "浏览内容")
        preferenceSaveLabel?.stringValue = "✓  已保存"
    }

    func showPerformancePreferences() {
        settingsSection("性能与资源",icon:"cpu",y:0)
        let perf = addCard(y:34,height:122)
        perf.addSubview(label("7Z 工作线程上限",NSRect(x:20,y:19,width:240,height:24),weight:.medium,color:PreferencePalette.text))
        let threads = NSPopUpButton(frame:NSRect(x:perf.bounds.width-205,y:16,width:185,height:30))
        threads.addItems(withTitles:["1 · 轻量（默认）","2 · 均衡","4 · 更快","8 · 高性能"])
        threads.selectItem(at:[1,2,4,8].firstIndex(of:defaults.integer(forKey:"threads")) ?? 0)
        threads.contentTintColor = PreferencePalette.blue; threads.font = .systemFont(ofSize:12,weight:.medium)
        threads.autoresizingMask = [.minXMargin]; threads.target = self; threads.action = #selector(threadsChanged(_:)); perf.addSubview(threads)
        threads.setAccessibilityLabel("7Z 工作线程上限")
        perf.addSubview(label("线程越多，CPU 与内存开销越高。可同时启动最多 2 个独立压缩。",NSRect(x:20,y:59,width:perf.bounds.width-40,height:22),size:12,color:PreferencePalette.secondary))
        perf.addSubview(label("ZIP 采用流式处理；7Z 根据压缩模式使用 4–32 MB 字典。",NSRect(x:20,y:88,width:perf.bounds.width-40,height:20),size:11,color:PreferencePalette.secondary))
        settingsSection("后台运行",icon:"moon",y:180)
        let background = addCard(y:214,height:98)
        settingRow("关闭窗口后保持后台运行",detail:"开启后点击 Dock 图标可重新打开，使用 ⌘Q 完全退出。",key:"keepAlive",y:0,in:background,separator:false)
        background.addSubview(label("关闭此项时，正在进行的任务完成后再退出。",NSRect(x:20,y:71,width:background.bounds.width-40,height:19),size:11,color:PreferencePalette.secondary))
        settingsSection("预览缓存",icon:"externaldrive",y:336)
        let cache = addCard(y:370,height:144)
        cache.addSubview(label("临时提取的预览文件",NSRect(x:20,y:16,width:cache.bounds.width-40,height:24),size:14,weight:.medium,color:PreferencePalette.text))
        cache.addSubview(label("当前缓存："+prettySize(previewCacheSize()),NSRect(x:20,y:49,width:cache.bounds.width-40,height:22),size:12,color:PreferencePalette.secondary))
        cache.addSubview(label("退出时自动清理；仅清理本次运行生成的预览文件。",NSRect(x:20,y:78,width:cache.bounds.width-40,height:20),size:11,color:PreferencePalette.secondary))
        let clear = action("清理预览缓存",x:16,y:104,w:144,in:cache) { [weak self] in self?.clearPreviewCache() }
        clear.isEnabled = !runner.busy && !previewDirectories.isEmpty
        body.frame.size.height = max(scroll.contentSize.height,538)
    }
    @objc func threadsChanged(_ sender: NSPopUpButton) {
        defaults.set([1,2,4,8][sender.indexOfSelectedItem],forKey:"threads"); statusLabel.stringValue = "线程设置已保存"
        preferenceSaveLabel?.stringValue = "✓  已保存"
    }
    func previewCacheSize() -> UInt64 {
        previewDirectories.reduce(0) { total, folder in
            let walker = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey])
            var size = total
            while let url = walker?.nextObject() as? URL {
                if let values = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]), values.isRegularFile == true { size += UInt64(max(0,values.fileSize ?? 0)) }
            }
            return size
        }
    }
    func clearPreviewCache() {
        guard !runner.busy else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared()?.orderOut(nil) }
        previewURL = nil
        var remaining: [URL] = []
        for folder in previewDirectories {
            do { if FileManager.default.fileExists(atPath:folder.path) { try FileManager.default.removeItem(at:folder) } }
            catch { remaining.append(folder) }
        }
        previewDirectories = remaining
        statusLabel.stringValue = remaining.isEmpty ? "预览缓存已清理" : "部分预览缓存无法清理，请稍后重试"
        render()
    }
}
