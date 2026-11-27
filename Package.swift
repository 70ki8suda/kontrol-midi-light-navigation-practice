// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KontrolMIDILightNavigationPractice",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "KontrolPractice", targets: ["KontrolPractice"]),
        .executable(name: "kontrol-probe", targets: ["kontrol-probe"]),
        .library(name: "KontrolPracticeCore", targets: ["KontrolPracticeCore"]),
        .library(name: "KontrolHardware", targets: ["KontrolHardware"]),
    ],
    targets: [
        .target(name: "KontrolPracticeCore"),
        .target(name: "KontrolHardware", dependencies: ["KontrolPracticeCore"]),
        .executableTarget(name: "KontrolPractice", dependencies: ["KontrolPracticeCore", "KontrolHardware"]),
        .executableTarget(name: "kontrol-probe", dependencies: ["KontrolPracticeCore", "KontrolHardware"]),
        .testTarget(name: "KontrolPracticeCoreTests", dependencies: ["KontrolPracticeCore"]),
        .testTarget(name: "KontrolHardwareTests", dependencies: ["KontrolHardware", "KontrolPracticeCore"]),
    ],
    swiftLanguageModes: [.v5]
)
