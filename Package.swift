// swift-tools-version: 6.0
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let native = root + "/.deps/native"
let third = native + "/third-party"
let archives = [
    native + "/lib/libchiaki.a",
    native + "/lib/libaway.a",
    third + "/nanopb/libprotobuf-nanopb.a", third + "/libjerasure.a",
    third + "/libgf_complete.a", third + "/curl/lib/libcurl.a",
] + ["json-c/lib/libjson-c", "libevent/lib/libevent", "miniupnpc/lib/libminiupnpc",
     "opus/lib/libopus", "openssl@3/lib/libssl", "openssl@3/lib/libcrypto"].map {
         "/opt/homebrew/opt/" + $0 + ".a"
     }
let package = Package(
    name: "LumaDeck", platforms: [.macOS("27.2")],
    targets: [
        .target(name: "CTransport", cSettings: [
            .unsafeFlags(["-I" + root + "/.deps/chiaki/lib/include", "-I" + native + "/lib/include",
                          "-I" + native + "/lib", "-I/opt/homebrew/opt/openssl@3/include"])
        ], linkerSettings: [.unsafeFlags(archives), .linkedLibrary("z"),
                            .linkedFramework("CoreServices"), .linkedFramework("SystemConfiguration"),
                            .linkedFramework("Security")]),
        .target(name: "CAudio", linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")]),
        .executableTarget(name: "LumaDeck", dependencies: ["CTransport","CAudio"],
            resources: [.copy("Resources/Video.metal"), .copy("Resources/Neural")]),
        .testTarget(name: "LumaDeckTests", dependencies: ["LumaDeck","CTransport","CAudio"])
    ], swiftLanguageModes: [.v5]
)
