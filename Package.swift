// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Notepad",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "NotepadCore", targets: ["NotepadCore"]),
    ],
    targets: [
        // Everything that isn't tied to one kind of device. No AppKit-only or UIKit-only code.
        .target(name: "NotepadCore", path: "Sources/NotepadCore"),
        // The Mac app.
        .executableTarget(name: "Notepad", dependencies: ["NotepadCore"], path: "Sources/Notepad"),
        .testTarget(name: "NotepadCoreTests", dependencies: ["NotepadCore"], path: "Tests/NotepadCoreTests"),
    ]
)
