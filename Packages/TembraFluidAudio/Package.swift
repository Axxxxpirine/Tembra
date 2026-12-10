// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TembraFluidAudio",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TembraFluidAudio", targets: ["TembraFluidAudio"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.15.8",
            traits: []
        )
    ],
    targets: [
        .target(
            name: "TembraFluidAudio",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio")
            ]
        )
    ]
)
