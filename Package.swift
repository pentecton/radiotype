// swift-tools-version:5.9
import PackageDescription

let inc: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I.build/whisper/include"])]

let package = Package(
    name: "RadioType",
    // The oldest macOS that the app opens on. Resources/Info.plist and scripts/build-whisper.sh name the same
    // version, and scripts/bundle.sh stops the build when the three differ. (.v15 needs tools version 6.0.)
    platforms: [.macOS("15.0")],
    targets: [
        .systemLibrary(name: "CWhisper", path: "Sources/CWhisper"),
        .executableTarget(
            name: "RadioType", dependencies: ["CWhisper"], swiftSettings: inc,
            linkerSettings: [
                .unsafeFlags(["-L.build/whisper/lib"]),
                .linkedLibrary("whisper"), .linkedLibrary("ggml"), .linkedLibrary("ggml-base"),
                .linkedLibrary("ggml-cpu"), .linkedLibrary("ggml-metal"), .linkedLibrary("ggml-blas"),
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"), .linkedFramework("Metal"),
                .linkedFramework("MetalKit"), .linkedFramework("Foundation"),
            ]),
        .testTarget(name: "RadioTypeTests", dependencies: ["RadioType"], swiftSettings: inc),
    ])
