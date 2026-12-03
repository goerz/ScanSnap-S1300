// swift-tools-version: 6.2

// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
    name: "ScanSnap",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "scansnap", targets: ["scansnap"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
        .package(url: "https://github.com/dduan/TOMLDecoder.git", exact: "0.4.5"),
    ],
    targets: [
        // Foundation only: protocol encoding, descrambling, calibration math,
        // profiles, name templates, PDF writer, G4 encoder.
        .target(
            name: "ScanSnapCore",
            dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")]
        ),
        // The image-processing pipeline. Accelerate only behind #if canImport.
        .target(
            name: "ScanSnapImaging",
            dependencies: ["ScanSnapCore"]
        ),
        // IOUSBHost transport, Vision OCR, FoundationModels extractor, ImageIO codecs.
        .target(
            name: "ScanSnapMac",
            dependencies: ["ScanSnapCore", "ScanSnapImaging"]
        ),
        // The command line: options, settings resolution, the session.
        .target(
            name: "ScanSnapCLI",
            dependencies: [
                "ScanSnapCore",
                "ScanSnapImaging",
                "ScanSnapMac",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "scansnap",
            dependencies: ["ScanSnapCLI"]
        ),
        .testTarget(
            name: "ScanSnapCoreTests",
            dependencies: ["ScanSnapCore"]
        ),
        .testTarget(
            name: "ScanSnapCLITests",
            dependencies: ["ScanSnapCLI", "ScanSnapCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
