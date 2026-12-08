import AppKit

private func requireSelfTest(_ condition: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
    guard condition() else { failSelfTest("Assertion failed",file:file,line:line) }
}
private func failSelfTest(_ message: String, file: StaticString = #filePath, line: UInt = #line) -> Never {
    fputs("AppKit self-test failed at \(file):\(line): \(message)\n",stderr)
    exit(1)
}
private func descendants(of view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants(of:$0) }
}

extension AppDelegate {
    /// In-process AppKit integration test, independent of OS UI automation.
    /// Runs real button handlers and worker callbacks against disposable files.
    func runSelfTest() {
        isSelfTesting = true
        Task { @MainActor in
            do { try await self.runUpdateSelfTests(); await self.runArchiveSelfTest() }
            catch { failSelfTest(error.localizedDescription) }
        }
    }
    @MainActor private func runArchiveSelfTest() async {
        isSelfTesting = true
        let suite = "FastZip-self-test-"+UUID().uuidString
        settings = UserDefaults(suiteName:suite)!
        settings.setPersistentDomain(["threads":1,"ignoreMetadata":true,"openAfter":false,"customExcludes":"*.tmp","appendDate":true,"autoFill":false,"rememberPasswords":false,"keepAlive":false],forName:suite)
        registerSettings()
        requireSelfTest(!defaults.bool(forKey:"openAfterCompression") && !defaults.bool(forKey:"openAfterExtraction"))
        let originalSize = root.bounds.size, originalAppearance = window.appearance
        let originalSidebarWidth = sidebarWidth
        resizeSidebar(to:340)
        requireSelfTest(sidebarWidth == min(340,root.bounds.width-730))
        requireSelfTest(scroll.frame.minX == sidebarWidth && sidebarDivider.frame.midX == sidebarWidth)
        requireSelfTest(navigation["compress"]!.frame.width == sidebarWidth-28)
        let passivePoint = sidebar.convert(NSPoint(x:100,y:570),to:root)
        requireSelfTest(sidebar.hitTest(passivePoint) === sidebar)
        let navigationButton = navigation["compress"]!
        let navigationPoint = sidebar.convert(NSPoint(x:navigationButton.frame.midX,y:navigationButton.frame.midY),to:root)
        requireSelfTest(sidebar.hitTest(navigationPoint) === navigationButton)
        let dragStart = sidebarWidth
        sidebarDivider.mouseDown(with:NSEvent.mouseEvent(with:.leftMouseDown,location:NSPoint(x:dragStart,y:100),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
        sidebarDivider.mouseDragged(with:NSEvent.mouseEvent(with:.leftMouseDragged,location:NSPoint(x:dragStart-40,y:100),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
        requireSelfTest(sidebarWidth == max(212,dragStart-40))
        sidebarDivider.onFinish?(); requireSelfTest(defaults.double(forKey:"sidebarWidth") == Double(sidebarWidth))
        resizeSidebar(to:0); requireSelfTest(sidebarWidth == 212)
        for appearance in [NSAppearance.Name.aqua,.darkAqua] {
            window.appearance = NSAppearance(named:appearance)
            for size in [NSSize(width:970,height:730),NSSize(width:1060,height:790),NSSize(width:1280,height:860)] {
                window.setContentSize(size); resizeSidebar(to:340)
                for pane in 0...2 {
                    preferencePane = pane; navigate("preferences"); root.layoutSubtreeIfNeeded()
                    let views = descendants(of:body)
                    let tabs = descendants(of:header).compactMap { $0 as? PreferenceTabButton }
                    requireSelfTest(tabs.count == 3 && tabs.filter { $0.state == .on }.count == 1)
                    for control in views.compactMap({ $0 as? NSControl }) {
                        requireSelfTest(control.frame.width > 0 && control.frame.height > 0)
                        requireSelfTest(control.superview!.bounds.insetBy(dx:-1,dy:-1).contains(control.frame))
                    }
                    let rows = views.compactMap { $0 as? SettingRowView }
                    for row in rows {
                        let toggle = row.toggle!
                        let point = row.convert(NSPoint(x:toggle.bounds.midX,y:toggle.bounds.midY),from:toggle)
                        requireSelfTest(row.hitTest(row.convert(point,to:row.superview)) === toggle)
                    }
                }
            }
        }
        window.appearance = originalAppearance; window.setContentSize(originalSize); resizeSidebar(to:originalSidebarWidth); preferencePane = 0
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("FastZip-UI-test-"+UUID().uuidString)
        let source = temp.appendingPathComponent("测试资料")
        let text = String(repeating:"FastZip 原生界面测试\n",count:10000)
        try! FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
        try! text.write(to:source.appendingPathComponent("中文 文档.txt"),atomically:true,encoding:.utf8)
        try! "second".write(to:source.appendingPathComponent("other.txt"),atomically:true,encoding:.utf8)
        application(NSApp,open:[FinderRequest(command:"custom",urls:[source]).url])
        requireSelfTest(page == "compress" && inputs.map(\.path) == [source.path] && !runner.busy)
        requireSelfTest((window.firstResponder as? NSTextView)?.delegate !== passwordField && window.firstResponder !== passwordField)
        let finderEvent = NSAppleEventDescriptor(eventClass:AEEventClass(kInternetEventClass),eventID:AEEventID(kAEGetURL),
            targetDescriptor:nil,returnID:AEReturnID(kAutoGenerateReturnID),transactionID:AETransactionID(kAnyTransactionID))
        finderEvent.setParam(NSAppleEventDescriptor(string:FinderRequest(command:"encrypt-zip",urls:[source]).url.absoluteString),
            forKeyword:AEKeyword(keyDirectObject))
        receiveFinderURL(finderEvent,withReplyEvent:NSAppleEventDescriptor.null())
        requireSelfTest(format == "zip" && inputs.map(\.path) == [source.path] && !runner.busy)
        application(NSApp,open:[FinderRequest(command:"encrypt-7z",urls:[source]).url])
        requireSelfTest(format == "7z" && formatControl!.selectedSegment == 1 && !runner.busy)
        requireSelfTest(passwordField!.stringValue.isEmpty)
        requireSelfTest((window.firstResponder as? NSTextView)?.delegate !== passwordField && window.firstResponder !== passwordField)
        // Clicking inside password field focuses it; clicking outside resigns focus.
        let previewWindow = window as! PreviewWindow
        requireSelfTest(window.makeFirstResponder(passwordField))
        let isPasswordFocused: () -> Bool = {
            if self.window.firstResponder === self.passwordField { return true }
            if let editor = self.window.firstResponder as? NSTextView, editor.delegate === self.passwordField { return true }
            return false
        }
        requireSelfTest(isPasswordFocused())
        let insidePassword = passwordField!.convert(NSPoint(x:passwordField!.bounds.midX,y:passwordField!.bounds.midY),to:nil)
        previewWindow.resignTextFieldIfClickedOutside(NSEvent.mouseEvent(with:.leftMouseDown,location:insidePassword,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:10,clickCount:1,pressure:1)!)
        requireSelfTest(isPasswordFocused())
        let outsidePassword = NSPoint(x:20,y:20)
        previewWindow.resignTextFieldIfClickedOutside(NSEvent.mouseEvent(with:.leftMouseDown,location:outsidePassword,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:11,clickCount:1,pressure:1)!)
        requireSelfTest(!isPasswordFocused())
        // Verify footer button non-overlap & CompressionProgressPanel expand/close interactions.
        let mockID1 = UUID(), mockID2 = UUID()
        registerTask(id:mockID1,request:["action":"compress","destination":temp.appendingPathComponent("a.zip").path],name:"a.zip")
        registerTask(id:mockID2,request:["action":"compress","destination":temp.appendingPathComponent("b.zip").path],name:"b.zip")
        pendingCompressions.append(PendingCompression(request:["action":"compress","destination":temp.appendingPathComponent("c.zip").path],name:"c.zip",record:false,notify:false,attempted:[]) { _ in })
        updateTask(id:mockID1,percent:45,message:"正在压缩…")
        updateTask(id:mockID2,percent:15,message:"正在压缩…")
        requireSelfTest(!startButton!.isHidden && !cancelButton.isHidden && tasksButton.isHidden)
        requireSelfTest(!startButton!.frame.intersects(cancelButton.frame))
        requireSelfTest(!progressBar.frame.intersects(cancelButton.frame) && !statusLabel.frame.intersects(cancelButton.frame))
        requireSelfTest(compressionProgress.isVisible && !compressionProgress.isExpanded && compressionProgress.tasks.count == 3)
        let collapsedHeight = compressionProgress.frame.height
        compressionProgress.expandButton.performClick(nil)
        requireSelfTest(compressionProgress.isExpanded && compressionProgress.frame.height > collapsedHeight && compressionProgress.expandButton.title == "收起")
        updateTask(id:mockID1,percent:72,message:"正在压缩…")
        requireSelfTest(compressionProgress.isExpanded && compressionProgress.tasks.first?.percent == 72)
        compressionProgress.expandButton.performClick(nil)
        requireSelfTest(!compressionProgress.isExpanded && compressionProgress.frame.height == collapsedHeight && compressionProgress.expandButton.title == "展开")
        compressionProgress.closeButton.performClick(nil)
        requireSelfTest(!compressionProgress.isVisible && compressionProgressDismissed && !tasksButton.isHidden && activeTasks.count == 2)
        requireSelfTest(!startButton!.frame.intersects(cancelButton.frame) && !cancelButton.frame.intersects(tasksButton.frame) && !statusLabel.frame.intersects(tasksButton.frame))
        updateTask(id:mockID2,percent:30,message:"正在压缩…")
        requireSelfTest(!compressionProgress.isVisible)
        tasksButton.performClick(nil)
        requireSelfTest(compressionProgress.isVisible && compressionProgress.isExpanded && !compressionProgressDismissed && tasksButton.isHidden)
        pendingCompressions.removeAll(); activeTasks.removeAll(); taskOrder.removeAll(); activeDestinationPaths.removeAll()
        refreshTaskUI()
        requireSelfTest(!compressionProgress.isVisible && !compressionProgress.isExpanded && !compressionProgressDismissed && cancelButton.isHidden && tasksButton.isHidden)
        requireSelfTest(handleArchiveCommand("unknown",urls:[source]) != nil)
        requireSelfTest(handleArchiveCommand("zip",urls:[]) != nil && !runner.busy)
        // Run setup explicitly; automation must never consume real first-run state.
        requireSelfTest(!shouldShowSetup && needsSetup && !defaults.bool(forKey:"hasSeenSetup"))
        showSetup(); requireSelfTest(setupPanel != nil)
        let suppress = setupPanel!.contentView!.subviews.compactMap { $0 as? ActionCheck }.first { $0.identifier?.rawValue == "suppressSetup" }!
        suppress.performClick(nil); requireSelfTest(!needsSetup && !defaults.bool(forKey:"showSetupAtLaunch"))
        suppress.performClick(nil); requireSelfTest(needsSetup)
        dismissSetup(markSeen:false)
        try? await Task.sleep(nanoseconds:50_000_000)
        requireSelfTest(!defaults.bool(forKey:"hasSeenSetup") && needsSetup)
        showSetup(); requireSelfTest(setupPanel != nil)
        completeSetup(); requireSelfTest(defaults.bool(forKey:"hasSeenSetup"))
        requireSelfTest(!needsSetup)
        // A failed precise link must fall back without changing any authorization.
        var openedSettings: [URL] = []
        settingsOpener = { url in openedSettings.append(url); return openedSettings.count == 2 }
        requireSelfTest(openSettings(.services) && openedSettings.count == 2)
        requireSelfTest(openedSettings.first!.absoluteString.contains("?Services"))
        openedSettings = []; settingsOpener = { url in openedSettings.append(url); return false }
        requireSelfTest(!openSettings(.files) && openedSettings.count == SettingsDestination.files.urls.count)
        requireSelfTest(openedSettings.first!.absoluteString.contains("Privacy_FilesAndFolders"))
        openedSettings = []; settingsOpener = { url in openedSettings.append(url); return true }
        requireSelfTest(openSettings(.fullDisk) && openedSettings.count == 1)
        requireSelfTest(openedSettings[0].absoluteString.contains("Privacy_AllFiles"))
        returningFromSettings = false
        navigate("preferences")
        descendants(of:header).compactMap { $0 as? PreferenceTabButton }.last!.performClick(nil)
        requireSelfTest(preferencePane == 2)
        descendants(of:header).compactMap { $0 as? PreferenceTabButton }.first!.performClick(nil)
        requireSelfTest(preferencePane == 0)
        let toggles = descendants(of:body).compactMap { $0 as? ActionToggle }
        let help = toggles.first { $0.identifier?.rawValue == "permissionHelp" }!
        requireSelfTest(help.subviews.isEmpty && help.isBordered == false)
        requireSelfTest(help.acceptsFirstResponder && help.accessibilityValue() as? Int == 1)
        help.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",isARepeat:false,keyCode:49)!)
        requireSelfTest(!defaults.bool(forKey:"permissionHelp"))
        help.performClick(nil); requireSelfTest(defaults.bool(forKey:"permissionHelp"))
        let helpRow = help.superview as! SettingRowView
        helpRow.mouseDown(with:NSEvent.mouseEvent(with:.leftMouseDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!)
        requireSelfTest(!defaults.bool(forKey:"permissionHelp") && preferenceSaveLabel?.stringValue == "✓  已保存")
        help.performClick(nil)
        let success = CoreResult(output:nil,entries:[],seconds:0,error:nil,kind:"result")
        requireSelfTest(shouldNotifyCompletion(action:"compress",result:success) && shouldNotifyCompletion(action:"extract",result:success))
        requireSelfTest(!shouldNotifyCompletion(action:"preview",result:success) && !shouldNotifyCompletion(action:"list",result:success))
        requireSelfTest(!shouldNotifyCompletion(action:"extract",result:CoreResult(output:nil,entries:[],seconds:0,error:"cancelled",kind:"cancelled")))
        preferencePane = 1; navigate("preferences")
        let ruleInput = descendants(of:body).compactMap { $0 as? NSTextField }.first { $0.isEditable }!
        ruleInput.stringValue = "*.log, node_modules"
        resizeSidebar(to:300); requireSelfTest(ruleInput.stringValue == "*.log, node_modules")
        controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:ruleInput))
        requireSelfTest(preferenceSaveLabel?.stringValue == "规则待保存" && defaults.string(forKey:"customExcludes") == "*.tmp")
        requireSelfTest(NSApp.sendAction(ruleInput.action!,to:ruleInput.target,from:ruleInput))
        requireSelfTest(defaults.string(forKey:"customExcludes") == "*.log, node_modules")
        defaults.set("*.tmp",forKey:"customExcludes")
        let openCompression = descendants(of:body).compactMap { $0 as? ActionToggle }.first { $0.identifier?.rawValue == "openAfterCompression" }!
        openCompression.performClick(nil)
        requireSelfTest(defaults.bool(forKey:"openAfterCompression") && !defaults.bool(forKey:"openAfterExtraction"))
        navigate("compress"); requireSelfTest(openCheck!.state == .on)
        navigate("extract"); requireSelfTest(openCheck!.state == .off)
        defaults.set(false,forKey:"openAfterCompression")
        preferencePane = 2; navigate("preferences")
        let background = descendants(of:body).compactMap { $0 as? ActionToggle }.first { $0.identifier?.rawValue == "keepAlive" }!
        isSelfTesting = false
        requireSelfTest(applicationShouldTerminateAfterLastWindowClosed(NSApp))
        background.performClick(nil)
        requireSelfTest(defaults.bool(forKey:"keepAlive") && !applicationShouldTerminateAfterLastWindowClosed(NSApp))
        background.performClick(nil)
        requireSelfTest(!defaults.bool(forKey:"keepAlive") && applicationShouldTerminateAfterLastWindowClosed(NSApp))
        isSelfTesting = true
        let denied = source.appendingPathComponent("denied.txt")
        try! "private".write(to:denied,atomically:true,encoding:.utf8)
        try! FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:denied.path)
        do {
            try FileAccess.check(["paths":[denied.path]])
            failSelfTest("Unreadable input must fail the access check")
        } catch let issue as FileAccessIssue { requireSelfTest(!issue.writing && FileAccess.isPermissionError(issue.underlying)) }
        catch { failSelfTest("Unexpected access error: \(error)") }
        // Exercise the actual permission sheet: opening Settings never resumes a task.
        var recoveredTasks = 0
        showFileAccessHelp(denied,writing:false,action:"compress",request:["paths":[denied.path]]) { recoveredTasks += 1 }
        requireSelfTest(accessPanel != nil && !accessRetryButton!.isEnabled)
        let permissionPrimary = accessPanel!.contentView!.subviews.compactMap { $0 as? ActionButton }.first { $0.identifier?.rawValue == "accessPrimary" }!
        requireSelfTest(permissionPrimary.keyEquivalent == "\r")
        openedSettings = []; permissionPrimary.performClick(nil)
        requireSelfTest(openedSettings.count == 1 && openedSettings[0].absoluteString.contains("Privacy_FilesAndFolders"))
        applicationDidBecomeActive(Notification(name:NSApplication.didBecomeActiveNotification))
        requireSelfTest(!accessRetryButton!.isEnabled && recoveredTasks == 0)
        try! FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:denied.path)
        returningFromSettings = true
        applicationDidBecomeActive(Notification(name:NSApplication.didBecomeActiveNotification))
        requireSelfTest(accessRetryButton!.isEnabled && recoveredTasks == 0 && permissionPrimary.keyEquivalent.isEmpty)
        requireSelfTest(accessRetryButton!.keyEquivalent == "\r")
        // Check again at click time: revoked access must not start the stored task.
        try! FileManager.default.setAttributes([.posixPermissions:0],ofItemAtPath:denied.path)
        accessRetryButton!.performClick(nil)
        requireSelfTest(recoveredTasks == 0 && !accessRetryButton!.isEnabled)
        try! FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:denied.path)
        requireSelfTest(checkRecoveryAccess())
        accessRetryButton!.performClick(nil)
        try? await Task.sleep(nanoseconds:50_000_000)
        requireSelfTest(recoveredTasks == 1 && accessPanel == nil && accessRecovery == nil)
        settingsOpener = nil
        try! FileManager.default.removeItem(at:denied)
        let protected = temp.appendingPathComponent("readonly")
        try! FileManager.default.createDirectory(at:protected,withIntermediateDirectories:true)
        try! FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:protected.path)
        do {
            try FileAccess.check(["paths":[source.path],"destination":protected.path])
            failSelfTest("Unwritable destination must fail the access check")
        } catch let issue as FileAccessIssue { requireSelfTest(issue.writing && FileAccess.isPermissionError(issue.underlying)) }
        catch { failSelfTest("Unexpected write error: \(error)") }
        try! FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:protected.path)
        requireSelfTest(FileAccess.isReadOnlyError(NSError(domain:NSPOSIXErrorDomain,code:Int(EROFS))))
        requireSelfTest(!FileAccess.isReadOnlyError(NSError(domain:NSPOSIXErrorDomain,code:Int(EACCES))))
        requireSelfTest(FileAccess.isPermissionError(NSError(domain:NSCocoaErrorDomain,code:NSFileWriteVolumeReadOnlyError)))
        requireSelfTest(FileAccess.isReadOnlyError(NSError(domain:NSCocoaErrorDomain,code:NSFileWriteVolumeReadOnlyError)))
        requireSelfTest(FileAccess.isPermissionMessage("Operation not permitted (os error 1)"))
        // Long multi-line errors must stay inside a bounded scrollable alert sheet
        // so the OK button never moves off-screen or freezes AppKit layout.
        let shortAlert = makeAlert("提示", "简短错误信息")
        requireSelfTest(shortAlert.accessoryView == nil && shortAlert.buttons.count == 1)
        let hugeError = (0..<2000).map { "WARNING: errno=2 : No such file or directory\ncode/project/file_\($0).md" }.joined(separator:"\n\n")
        let longAlert = makeAlert("无法完成操作", hugeError)
        longAlert.layout()
        requireSelfTest(longAlert.accessoryView is NSScrollView && longAlert.buttons.count == 2)
        requireSelfTest(longAlert.window.frame.height < 480)
        requireSelfTest(historySummary(hugeError).count < 200)
        var stage = 0
        var separateCount = 0
        let archivePath = temp.appendingPathComponent("test.7z")
        operationObserver = { [weak self] result in
            guard let self = self else { exit(1) }
            if let error = result.error { self.settings.removePersistentDomain(forName:suite); fputs("AppKit self-test failed: \(error)\n",stderr); exit(1) }
            switch stage {
            case 0:
                requireSelfTest(!self.compressionProgress.isVisible)
                requireSelfTest(FileManager.default.fileExists(atPath:archivePath.path))
                stage = 1; self.archive = archivePath; self.archivePassword = "中文密码123"
                self.navigate("archive"); self.loadArchive()
            case 1:
                requireSelfTest(self.archiveTable != nil && self.entries.count >= 3)
                self.navigate("archive")
                requireSelfTest(self.archiveTable!.numberOfRows == self.entries.count)
                self.search!.stringValue = "中文"
                self.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:self.search!))
                requireSelfTest(self.visibleEntries.count == 1)
                self.archiveTable!.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
                stage = 2; self.previewSelected()
            case 2:
                requireSelfTest((try! String(contentsOf:result.output!,encoding:.utf8)) == text)
                self.navigate("extract")
                self.outputField!.stringValue = temp.appendingPathComponent("restored").path
                self.openCheck!.state = .off
                stage = 3; self.startButton!.performClick(nil)
            case 3:
                let file = temp.appendingPathComponent("restored/测试资料/中文 文档.txt")
                requireSelfTest((try! String(contentsOf:file,encoding:.utf8)) == text)
                self.inputs = [source]; self.navigate("compress")
                self.formatControl!.selectedSegment = 0; self.formatChanged()
                self.modeControl!.selectedSegment = 0; self.modeChanged()
                requireSelfTest(!self.algorithmControl!.isEnabled)
                self.modeControl!.selectedSegment = 1; self.modeChanged()
                requireSelfTest(self.algorithmControl!.isEnabled && !self.headerCheck!.isEnabled)
                self.algorithmControl!.selectItem(at:1); self.algorithmChanged()
                requireSelfTest(self.zipMethod == "zstd")
                self.passwordField!.stringValue = "中文密码123"
                self.outputField!.stringValue = temp.appendingPathComponent("test.zip").path
                self.openCheck!.state = .off
                stage = 4; self.startButton!.performClick(nil)
            case 4:
                requireSelfTest(!self.compressionProgress.isVisible)
                self.archive = result.output; self.archivePassword = "中文密码123"
                stage = 5; self.navigate("archive"); self.loadArchive()
            case 5:
                requireSelfTest(self.entries.count >= 3)
                self.navigate("extract")
                self.outputField!.stringValue = temp.appendingPathComponent("restored-zstd").path
                self.openCheck!.state = .off
                stage = 6; self.startButton!.performClick(nil)
            case 6:
                let file = temp.appendingPathComponent("restored-zstd/测试资料/中文 文档.txt")
                requireSelfTest((try! String(contentsOf:file,encoding:.utf8)) == text)
                let sources = ["service-one","service-two","service-three"].map { temp.appendingPathComponent($0) }
                for folder in sources {
                    try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    for name in ["keep.txt","ignored.tmp",".localized"] {
                        try! "content".write(to:folder.appendingPathComponent(name),atomically:true,encoding:.utf8)
                    }
                }
                stage = 7; self.application(NSApp,open:[FinderRequest(command:"separate-zip",urls:sources).url])
                requireSelfTest(self.runner.taskCount == 2 && self.activeTasks.count == 2 && self.pendingCompressions.count == 1 && !self.window.isVisible && !self.shouldShowSetup && self.compressionProgress.isVisible)
            default:
                requireSelfTest(separateCount < 2 ? self.compressionProgress.isVisible : !self.compressionProgress.isVisible)
                let date = DateFormatter(); date.dateFormat = "yyyy-MM-dd"
                requireSelfTest(result.output!.lastPathComponent.contains(date.string(from:Date())))
                let check = Process(), output = Pipe()
                check.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/7zz")
                check.arguments = ["l","-ba","--",result.output!.path]; check.standardOutput = output
                try! check.run()
                let listing = String(data:output.fileHandleForReading.readDataToEndOfFile(),encoding:.utf8)!
                check.waitUntilExit()
                requireSelfTest(check.terminationStatus == 0 && listing.contains("keep.txt") && !listing.contains("ignored.tmp") && !listing.contains(".localized"))
                separateCount += 1
                if separateCount < 3 { return }
                let cached = self.previewDirectories
                requireSelfTest(self.previewCacheSize() > 0)
                self.clearPreviewCache()
                requireSelfTest(self.previewURL == nil && self.previewDirectories.isEmpty && self.previewCacheSize() == 0)
                requireSelfTest(cached.allSatisfy { !FileManager.default.fileExists(atPath:$0.path) })
                requireSelfTest(FileManager.default.fileExists(atPath:archivePath.path))
                try? FileManager.default.removeItem(at:temp)
                self.settings.removePersistentDomain(forName:suite)
                print("AppKit integration: Finder command URL routing, custom/encrypted menu preparation, invalid action rejection, settings-link fallback, permission-sheet primary action, check on return, no automatic retry, revoked-access recheck, setup suppression / defer / completion, permission-help toggle, completion eligibility, independent output-opening preferences and migration, background preference, preview-cache cleanup, read/write permission checks, compression controls, encrypted 7Z / Zstandard ZIP, archive list, search, preview, extraction, concurrent separate batch compression from Finder command, excludes and date naming passed.")
                exit(0)
            }
        }
        acceptFiles([source],forceCompress:true)
        formatControl!.selectedSegment = 1; formatChanged()
        requireSelfTest(headerCheck!.isEnabled && solidCheck!.isEnabled)
        modeControl!.selectedSegment = 1; modeChanged()
        passwordField!.stringValue = "中文密码123"; headerCheck!.state = .on
        outputField!.stringValue = archivePath.path; openCheck!.state = .off
        startButton!.performClick(nil)
        requireSelfTest(runner.busy && compressionProgress.isVisible && !applicationShouldTerminateAfterLastWindowClosed(NSApp))
        requireSelfTest(!windowShouldClose(window) && !window.isVisible)
        window.makeKeyAndOrderFront(nil)
    }
}
