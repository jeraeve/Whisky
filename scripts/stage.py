#!/usr/bin/env python3
"""Stage Whisky as a plain Swift package plus bundle resources, for building without Xcode.

usage: stage.py <repo> <work dir> <version> <build>
"""
import json
import plistlib
import re
import shutil
import sys
from pathlib import Path

repo, work, version, build = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4]
pkg, res = work / "pkg", work / "resources"
pkg.mkdir(parents=True, exist_ok=True)
res.mkdir(exist_ok=True)

# Sources. #Preview needs a macro plugin that only ships with Xcode, so drop those blocks.
for name, src in {"WhiskyKit": "WhiskyKit/Sources/WhiskyKit", "Whisky": "Whisky",
                  "WhiskyCmd": "WhiskyCmd", "WhiskyThumbnail": "WhiskyThumbnail"}.items():
    for f in (repo / src).rglob("*.swift"):
        if f.name.startswith("._"):
            continue
        out = pkg / "Sources" / name / f.relative_to(repo / src)
        out.parent.mkdir(parents=True, exist_ok=True)
        text = re.sub(r"^#Preview.*?^}\n?", "", f.read_text(), flags=re.M | re.S)
        if not out.exists() or out.read_text() != text:
            out.write_text(text)

# Xcode links app extensions with NSExtensionMain as the entry point; SwiftPM wants a main of its own
(pkg / "Sources/WhiskyThumbnail/main.swift").write_text('''import Foundation

@_silgen_name("NSExtensionMain")
func extensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv))
''')

pins = {p["identity"]: p["state"]["revision"] for p in json.loads(
    (repo / "Whisky.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"]}
(pkg / "Package.swift").write_text(f'''// swift-tools-version: 6.0
import PackageDescription

let semver = Target.Dependency.product(name: "SemanticVersion", package: "SemanticVersion")
let frameworks = LinkerSetting.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
let package = Package(
    name: "WhiskyBuild",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/SwiftPackageIndex/SemanticVersion", revision: "{pins['semanticversion']}"),
        .package(url: "https://github.com/sparkle-project/Sparkle", revision: "{pins['sparkle']}"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", revision: "{pins['swift-argument-parser']}"),
        .package(url: "https://github.com/scottrhoyt/SwiftyTextTable", revision: "{pins['swiftytexttable']}"),
        .package(url: "https://github.com/jkandzi/Progress.swift", revision: "{pins['progress.swift']}")
    ],
    targets: [
        .target(name: "WhiskyKit", dependencies: [semver]),
        .executableTarget(name: "Whisky", dependencies: [
            "WhiskyKit", semver, .product(name: "Sparkle", package: "Sparkle")
        ], linkerSettings: [frameworks]),
        .executableTarget(name: "WhiskyCmd", dependencies: [
            "WhiskyKit", semver,
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
            .product(name: "SwiftyTextTable", package: "SwiftyTextTable"),
            .product(name: "Progress", package: "Progress.swift")
        ]),
        .executableTarget(name: "WhiskyThumbnail", dependencies: ["WhiskyKit"],
            swiftSettings: [.unsafeFlags(["-application-extension"])])
    ]
)
''')

# String catalog -> .lproj/Localizable.strings
catalog = json.loads((repo / "Whisky/Localizable.xcstrings").read_text())
tables = {}
for key, entry in catalog["strings"].items():
    for lang, loc in entry.get("localizations", {}).items():
        tables.setdefault(lang, {})[key] = loc["stringUnit"]["value"]
for lang, table in tables.items():
    d = res / f"{lang}.lproj"
    d.mkdir(exist_ok=True)
    (d / "Localizable.strings").write_bytes(plistlib.dumps(table, fmt=plistlib.FMT_BINARY))

# App icon
iconset = work / "AppIcon.iconset"
iconset.mkdir(exist_ok=True)
src = repo / "Whisky/Assets.xcassets/AppIcon.appiconset"
for img in json.loads((src / "Contents.json").read_text())["images"]:
    if "filename" in img:
        suffix = "@2x" if img["scale"] == "2x" else ""
        shutil.copyfile(src / img["filename"], iconset / f"icon_{img['size']}{suffix}.png")


# Info.plists: the checked-in ones plus the keys Xcode generates from build settings
def info(path, **extra):
    d = plistlib.loads((repo / path).read_bytes())
    d.update(CFBundleInfoDictionaryVersion="6.0", CFBundleDevelopmentRegion="en",
             CFBundleShortVersionString=version, CFBundleVersion=build,
             CFBundleSupportedPlatforms=["MacOSX"], LSMinimumSystemVersion="14.0", **extra)
    return d


app = info("Whisky/Info.plist", CFBundleExecutable="Whisky", CFBundleName="Whisky",
           CFBundleIdentifier="com.isaacmarovitz.Whisky", CFBundlePackageType="APPL",
           CFBundleIconFile="AppIcon", LSApplicationCategoryType="public.app-category.utilities",
           NSHumanReadableCopyright="Copyright © Whisky",
           NSAppleEventsUsageDescription="Whisky needs to access Terminal to launcher processes in a Terminal window.",
           NSCameraUsageDescription="A Windows application is trying to access the camera.",
           NSMicrophoneUsageDescription="A Windows application is trying to access the microphone.")
ext = info("WhiskyThumbnail/Info.plist", CFBundleExecutable="WhiskyThumbnail", CFBundleName="WhiskyThumbnail",
           CFBundleDisplayName="WhiskyThumbnail", CFBundlePackageType="XPC!",
           CFBundleIdentifier="com.isaacmarovitz.Whisky.WhiskyThumbnail")
ext["NSExtension"]["NSExtensionPrincipalClass"] = "WhiskyThumbnail.ThumbnailProvider"
(work / "App-Info.plist").write_bytes(plistlib.dumps(app))
(work / "Ext-Info.plist").write_bytes(plistlib.dumps(ext))
