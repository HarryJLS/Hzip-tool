import plistlib
import sys
from version import app_version, build_version

info = {
    "CFBundleName": "Hzip-tool Finder",
    "CFBundleDisplayName": "Hzip-tool",
    "CFBundleIdentifier": "local.fastzip.lite.finder",
    "CFBundleExecutable": "HzipFinder",
    "CFBundlePackageType": "XPC!",
    "CFBundleShortVersionString": app_version(),
    "CFBundleVersion": build_version(),
    "CFBundleIconFile": "AppIcon",
    "LSMinimumSystemVersion": "13.0",
    "NSHighResolutionCapable": True,
    "NSExtension": {
        "NSExtensionPointIdentifier": "com.apple.FinderSync",
        "NSExtensionPrincipalClass": "HzipFinderSync",
        "NSExtensionAttributes": {},
    },
}
with open(sys.argv[1], "wb") as output:
    plistlib.dump(info, output)
