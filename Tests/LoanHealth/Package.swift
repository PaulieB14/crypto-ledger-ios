// swift-tools-version:6.0
import PackageDescription

// Health factor and liquidation-price math, runnable without Xcode.
//   cd Tests/LoanHealth && swift run
//
// Sources/LoanHealth/LoanHealth.swift is a symlink to App/LoanHealth.swift.
let package = Package(
    name: "LoanHealth",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "LoanHealth", path: "Sources/LoanHealth")]
)
