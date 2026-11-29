import AppKit
import Darwin

let arguments = CommandLine.arguments
guard arguments.count == 6, let parentPID = Int32(arguments[3]), parentPID > 1,
      ReleaseVersion(arguments[4]) != nil else { exit(2) }
let source = URL(fileURLWithPath:arguments[1]), target = URL(fileURLWithPath:arguments[2])
let version = arguments[4], workspace = URL(fileURLWithPath:arguments[5])
let fm = FileManager.default
let resultURL = workspace.deletingLastPathComponent().appendingPathComponent("result.json")
func record(_ success: Bool, _ message: String) {
    let result = UpdateInstallResult(success:success,version:version,message:message)
    if let data = try? JSONEncoder().encode(result) { try? data.write(to:resultURL,options:.atomic) }
}
// The app never gets replaced while its parent is still alive.
let deadline = Date().addingTimeInterval(60)
while kill(parentPID,0) == 0 || errno == EPERM {
    guard Date() < deadline else { record(false,"应用未退出，已取消安装。旧版未修改。"); exit(1) }
    Thread.sleep(forTimeInterval:0.2)
}
do {
    let extensionPath = target.appendingPathComponent("Contents/PlugIns/Hzip Finder.appex").path
    _ = try? UpdateTools.run("/usr/bin/pluginkit",["-r",extensionPath])
    for app in NSRunningApplication.runningApplications(withBundleIdentifier:"local.fastzip.lite.finder") { app.terminate() }
    try UpdateTransaction.install(source:source,target:target,validate:{ try UpdateTools.validateApp($0,version:version) },activate:{ app in
        try UpdateTools.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",["-f",app.path])
        try UpdateTools.run("/usr/bin/pluginkit",["-a",extensionPath])
        record(true,"")
        try UpdateTools.run("/usr/bin/open",["-n",app.path])
    })
    try? fm.removeItem(at:workspace)
} catch {
    record(false,error.localizedDescription)
    _ = try? UpdateTools.run("/usr/bin/pluginkit",["-a",target.appendingPathComponent("Contents/PlugIns/Hzip Finder.appex").path])
    _ = try? UpdateTools.run("/usr/bin/open",["-n",target.path])
    try? fm.removeItem(at:workspace)
    exit(1)
}
