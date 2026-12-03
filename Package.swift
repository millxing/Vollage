// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "Vollage",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "FrameShiftEffects"),
        .target(name: "AbletonLink", path: "Vendor/link",
                sources: ["extensions/abl_link/src/abl_link.cpp"],
                publicHeadersPath: "extensions/abl_link/include",
                cxxSettings: [.headerSearchPath("include"), .headerSearchPath("modules/asio-standalone/asio/include"),
                              .define("LINK_PLATFORM_MACOSX"), .define("LINK_PLATFORM_UNIX")]),
        .executableTarget(name: "Vollage", dependencies: ["FrameShiftEffects", "AbletonLink"], path: "Sources/VollageNative", swiftSettings: [.defaultIsolation(MainActor.self)])
    ],
    cxxLanguageStandard: .cxx17
)
