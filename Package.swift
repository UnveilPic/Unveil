// swift-tools-version: 5.9
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let ortLibraryDirectory = "\(packageDirectory)/tools/ort/runtime/lib"

let package = Package(
    name: "Unveil",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UnveilCore", targets: ["UnveilCore"]),
        .executable(name: "Unveil", targets: ["Unveil"]),
        .executable(name: "inpaint-bench", targets: ["inpaint-bench"]),
    ],
    targets: [
        .target(
            name: "COrt",
            path: "Sources/COrt",
            publicHeadersPath: "include",
            linkerSettings: [
                .unsafeFlags([
                    "-L\(ortLibraryDirectory)",
                    "-lonnxruntime",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", ortLibraryDirectory,
                ])
            ]
        ),
        .target(
            name: "UnveilCore",
            dependencies: ["COrt"],
            path: "Sources/UnveilCore"
        ),
        .executableTarget(
            name: "Unveil",
            dependencies: ["UnveilCore"],
            path: "Sources/Unveil"
        ),
        .executableTarget(
            name: "inpaint-bench",
            dependencies: ["UnveilCore"],
            path: "Sources/inpaint-bench"
        ),
        .testTarget(
            name: "UnveilCoreTests",
            dependencies: ["UnveilCore"],
            path: "Tests/UnveilCoreTests"
        ),
    ]
)
