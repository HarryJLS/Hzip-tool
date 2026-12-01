import AppKit

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
withExtendedLifetime(delegate) {
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    if CommandLine.arguments.contains("--diagnostics") {
        let report = "window=\(delegate.window.windowNumber) visible=\(delegate.window.isVisible) frame=\(delegate.window.frame) windows=\(application.windows.count)\n"
        FileHandle.standardError.write(Data(report.utf8))
    }
    if let index = CommandLine.arguments.firstIndex(of:"--render-preview"), CommandLine.arguments.count > index+1 {
        if let appearanceIndex = CommandLine.arguments.firstIndex(of:"--preview-appearance"), CommandLine.arguments.count > appearanceIndex+1 {
            delegate.window.appearance = NSAppearance(named:CommandLine.arguments[appearanceIndex+1] == "dark" ? .darkAqua : .aqua)
        }
        if CommandLine.arguments.contains("--preview-compact") { delegate.window.setContentSize(NSSize(width:970,height:730)); delegate.layout() }
        if let sidebarIndex = CommandLine.arguments.firstIndex(of:"--preview-sidebar-width"), CommandLine.arguments.count > sidebarIndex+1,
           let sidebarWidth = Double(CommandLine.arguments[sidebarIndex+1]) { delegate.resizeSidebar(to:CGFloat(sidebarWidth)) }
        let folder = URL(fileURLWithPath:CommandLine.arguments[index+1])
        try! FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for page in ["compress","extract","archive","preferences","preferences-updates","preferences-files","preferences-files-rules","preferences-performance","passwords","services","services-opening","services-details","about"] {
            delegate.preferencePane = page.hasPrefix("preferences-files") ? 1 : (page == "preferences-performance" ? 2 : 0)
            delegate.navigate(page.hasPrefix("preferences") ? "preferences" : (page.hasPrefix("services") ? "services" : page))
            if page == "services-details" || page == "services-opening" {
                delegate.scroll.contentView.scroll(to:NSPoint(x:0,y:page == "services-details" ? 670 : 380)); delegate.scroll.reflectScrolledClipView(delegate.scroll.contentView)
            }
            if page == "preferences-files-rules" || page == "preferences-updates" {
                delegate.scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,delegate.body.bounds.height-delegate.scroll.contentSize.height)))
                delegate.scroll.reflectScrolledClipView(delegate.scroll.contentView)
            }
            delegate.root.layoutSubtreeIfNeeded()
            let bitmap = delegate.root.bitmapImageRepForCachingDisplay(in:delegate.root.bounds)!
            delegate.root.cacheDisplay(in:delegate.root.bounds,to:bitmap)
            try! bitmap.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(page+".png"))
        }
        delegate.navigate("extract")
        delegate.footer.tint = PreferencePalette.mintWash
        delegate.progressBar.isHidden = false; delegate.progressBar.doubleValue = 42
        delegate.statusLabel.stringValue = "正在解压…  42%"; delegate.statusLabel.textColor = PreferencePalette.green
        delegate.startButton?.isHidden = true; delegate.cancelButton.isHidden = false
        delegate.root.layoutSubtreeIfNeeded()
        let progressImage = delegate.root.bitmapImageRepForCachingDisplay(in:delegate.root.bounds)!
        delegate.root.cacheDisplay(in:delegate.root.bounds,to:progressImage)
        try! progressImage.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("extract-progress.png"))
        let setup = delegate.makeSetupContent()
        setup.appearance = delegate.window.appearance
        let bitmap = setup.bitmapImageRepForCachingDisplay(in:setup.bounds)!
        setup.cacheDisplay(in:setup.bounds,to:bitmap)
        try! bitmap.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("setup.png"))
        for readOnly in [false,true] {
            let recovery = FileAccessRecovery(url:FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/工作资料"),writing:readOnly,action:"compress",request:nil,readOnly:readOnly,retry:nil)
            let view = delegate.makeFileAccessContent(recovery); view.appearance = delegate.window.appearance
            let image = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:image)
            try! image.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(readOnly ? "permission-readonly.png" : "permission-help.png"))
        }
        exit(0)
    }
    if CommandLine.arguments.contains("--self-test") { delegate.runSelfTest() }
    application.run()
}
