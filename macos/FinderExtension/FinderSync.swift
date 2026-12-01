import AppKit
import FinderSync

@objc(HzipFinderSync)
final class HzipFinderSync: FIFinderSync {
    private static let commands = FinderRequest.commands.sorted()
    private var menuURLs: [URL] = []
    private let logo: NSImage = {
        let image = NSImage(contentsOf:Bundle.main.url(forResource:"MenuIcon",withExtension:"png")!)!
        image.size = NSSize(width:16,height:16)
        image.isTemplate = false
        return image
    }()

    override init() {
        super.init()
        // Receive Finder menu requests anywhere; no badge updates or file polling.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath:"/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let urls = FIFinderSyncController.default().selectedItemURLs(), !urls.isEmpty else { return nil }
        menuURLs = urls
        let menu = NSMenu(title:"Hzip-tool")
        menu.autoenablesItems = false
        for entry in FinderMenuEntry.entries(for:urls) {
            menu.addItem(item(entry.title,command:entry.command))
        }
        let app = NSMenuItem(title:"Hzip-tool",action:nil,keyEquivalent:"")
        app.image = logo
        let more = NSMenu(title:"Hzip-tool")
        more.autoenablesItems = false
        more.addItem(item("设置常用密码…",command:"password"))
        more.addItem(item("打开 Hzip-tool",command:"show"))
        app.submenu = more
        menu.addItem(app)
        return menu
    }

    private func item(_ title: String, command: String) -> NSMenuItem {
        let item = NSMenuItem(title:title,action:#selector(runCommand(_:)),keyEquivalent:"")
        item.target = self
        item.image = logo
        // Finder reconstructs menu items across processes; use its supported integer tag.
        item.tag = Self.commands.firstIndex(of:command)! + 1
        return item
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        let index = sender.tag - 1
        guard Self.commands.indices.contains(index) else { return }
        let command = Self.commands[index]
        let urls = command == "show" ? [] : (FIFinderSyncController.default().selectedItemURLs() ?? menuURLs)
        guard command == "show" || !urls.isEmpty else { return }
        let url = FinderRequest(command:command,urls:urls).url
        // Target the containing app explicitly when a development copy also exists.
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !FinderRequest.runsInBackground(command)
        NSWorkspace.shared.open([url],withApplicationAt:app,configuration:configuration) { _, error in
            if let error = error { NSLog("Hzip-tool Finder command could not open the app: %@",error.localizedDescription) }
        }
    }
}
