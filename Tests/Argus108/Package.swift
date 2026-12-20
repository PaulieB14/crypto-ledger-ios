// swift-tools-version:6.0
import PackageDescription

// Refresh cooldown, market PnL, privacy redaction, and the new loan what-if
// math. Runnable without Xcode:
//   cd Tests/Argus108 && swift run
let package = Package(
    name: "Argus108",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "Argus108", path: "Sources/Argus108")]
)
