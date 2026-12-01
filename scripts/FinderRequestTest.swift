import Foundation

@main enum FinderRequestTest {
    static func main() {
        let files = [URL(fileURLWithPath:"/tmp/中文 & # % + 🌟.txt"), URL(fileURLWithPath:"/tmp/line\nbreak.txt")]
        for command in FinderRequest.commands {
            let request = FinderRequest(command:command,urls:files)
            let decoded = FinderRequest(url:request.url)!
            precondition(decoded.command == command && decoded.urls == files)
        }
        precondition(FinderRequest(url:FinderRequest(command:"show",urls:[]).url) != nil)
        for bad in [
            "hzip-tool://archive?command=zip", "hzip-tool://archive?command=unknown&path=/tmp/file",
            "hzip-tool://archive?command=zip&command=7z&path=/tmp/file",
            "hzip-tool://archive?command=zip&path=relative", "hzip-tool://archive?command=zip&path=%00",
            "hzip-tool://archive?command=zip&path=/tmp/file&other=1",
            "hzip-tool://archive/other?command=zip&path=/tmp/file", "hzip-tool://other?command=show",
            "https://archive?command=zip&path=/tmp/file",
        ] { precondition(FinderRequest(url:URL(string:bad)!) == nil, bad) }
        let single = FinderMenuEntry.entries(for:[files[0]])
        precondition(single.contains { $0.title.contains("中文 & # % + 🌟.zip") })
        precondition(!single.contains { $0.command.hasPrefix("extract") || $0.command.hasPrefix("separate") })
        let archives = [URL(fileURLWithPath:"/tmp/test.ZIP")]
        precondition(FinderMenuEntry.entries(for:archives).contains { $0.command == "preview" })
        precondition(FinderMenuEntry.entries(for:archives).contains { $0.command == "extract-trash" })
        let multiple = FinderMenuEntry.entries(for:files)
        precondition(multiple.contains { $0.command == "separate-pack-7z" })
        precondition(FinderMenuEntry.entries(for:[]).isEmpty)
        precondition((single+multiple+FinderMenuEntry.entries(for:archives)).allSatisfy { FinderRequest.commands.contains($0.command) })
        precondition(FinderRequest.runsInBackground("zip") && FinderRequest.runsInBackground("extract-current"))
        precondition(!FinderRequest.runsInBackground("custom") && !FinderRequest.runsInBackground("encrypt-zip"))
        precondition(!FinderRequest.runsInBackground("preview") && !FinderRequest.runsInBackground("show"))
        print("Finder commands: filenames round-trip, malformed requests rejected, single/multiple/archive menus passed.")
    }
}
