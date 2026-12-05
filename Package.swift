// swift-tools-version:5.9
import PackageDescription

// scripts/build-whisper.sh installs whisper.cpp here. The paths must be absolute: the Swift Build system
// (the default of `swift build` and `swift test` from Xcode 27) runs the compiler in another directory.
let whisper = Context.packageDirectory + "/.build/whisper"
let inc: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I" + whisper + "/include"])]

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
                .unsafeFlags(["-L" + whisper + "/lib"]),
                .linkedLibrary("whisper"), .linkedLibrary("parakeet"), .linkedLibrary("ggml"), .linkedLibrary("ggml-base"),
                .linkedLibrary("ggml-cpu"), .linkedLibrary("ggml-metal"), .linkedLibrary("ggml-blas"),
                .linkedLibrary("c++"),
                .linkedFramework("Accelerate"), .linkedFramework("Metal"),
                .linkedFramework("MetalKit"), .linkedFramework("Foundation"),
            ]),
        .testTarget(name: "RadioTypeTests", dependencies: ["RadioType"], swiftSettings: inc),
    ])
