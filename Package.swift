// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "TembraCore", platforms: [.macOS(.v14), .iOS(.v26)], products: [.library(name: "TembraCore", targets: ["TembraCore"])], targets: [.target(name: "TembraCore", path: "Tembra/Core"), .testTarget(name: "TembraCoreTests", dependencies: ["TembraCore"], path: "Tests")])
