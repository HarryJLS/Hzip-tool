import plistlib
import sys
from version import app_version, build_version

commands = [
    ("压缩为 ZIP", "zip"), ("压缩为 7Z", "7z"),
    ("快速打包为 ZIP", "pack-zip"), ("快速打包为 7Z", "pack-7z"),
    ("分别压缩为 ZIP", "separate-zip"), ("分别压缩为 7Z", "separate-7z"),
    ("分别打包为 ZIP", "separate-pack-zip"), ("分别打包为 7Z", "separate-pack-7z"),
    ("加密压缩为 ZIP…", "encrypt-zip"), ("加密压缩为 7Z…", "encrypt-7z"),
    ("自定义压缩…", "custom"),
    ("解压到独立文件夹", "extract"), ("解压到当前文件夹", "extract-current"),
    ("解压到独立文件夹并移到废纸篓", "extract-trash"),
    ("解压到当前文件夹并移到废纸篓", "extract-current-trash"),
    ("浏览压缩包", "preview"),
    ("设置常用密码…", "password"),
]
types = ["zip", "7z", "rar", "tar", "gz", "bz2", "xz", "lz", "iso", "cab", "pax", "jar", "ar", "cpio", "tgz", "tbz2", "txz", "001"]
info = {
    "CFBundleName": "Hzip-tool", "CFBundleDisplayName": "Hzip-tool",
    # Preserve preferences, Keychain access and existing file associations on rename.
    "CFBundleIdentifier": "local.fastzip.lite", "CFBundleExecutable": "HzipTool",
    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": app_version(), "CFBundleVersion": build_version(),
    "CFBundleIconFile": "AppIcon", "LSMinimumSystemVersion": "13.0",
    "NSHighResolutionCapable": True, "NSPrincipalClass": "NSApplication",
    "NSSupportsAutomaticTermination": False,
    "CFBundleURLTypes": [{"CFBundleURLName": "Hzip-tool Finder command", "CFBundleTypeRole": "Editor", "CFBundleURLSchemes": ["hzip-tool"]}],
    "CFBundleDocumentTypes": [{
        "CFBundleTypeName": "Archive", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
        "CFBundleTypeExtensions": types,
    }],
    "NSServices": [{
        # Finder flattens service submenus; keep the app name in every visible title.
        "NSMenuItem": {"default": "Hzip-tool · " + title},
        "NSMessage": "archiveService", "NSPortName": "Hzip-tool", "NSUserData": command,
        "NSSendTypes": ["public.file-url", "NSFilenamesPboardType"],
        "NSRequiredContext": {"NSTextContent": "FilePath"}, "NSTimeout": "30000",
    } for title, command in commands],
}
with open(sys.argv[1], "wb") as output:
    plistlib.dump(info, output)
