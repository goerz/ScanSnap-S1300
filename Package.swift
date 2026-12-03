// swift-tools-version: 6.2

// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import PackageDescription

// The firmware is embedded when `make firmware` has put a checked copy into
// Sources/ScanSnapFirmware (git-ignored). SwiftPM caches this manifest by its
// text, so the Makefile builds with `--manifest-cache none` to notice the file
// arriving or leaving.
// The copy keeps a name SwiftPM can turn into an accessor.
let firmwareFile = "firmware.nal"
let embedsFirmware = FileManager.default.fileExists(
    atPath: Context.packageDirectory + "/Sources/ScanSnapFirmware/" + firmwareFile
)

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
        // The scanner firmware, when a local copy is present at build time.
        .target(
            name: "ScanSnapFirmware",
            resources: embedsFirmware ? [.embedInCode(firmwareFile)] : [],
            swiftSettings: embedsFirmware ? [.define("SCANSNAP_EMBEDDED_FIRMWARE")] : []
        ),
        // The command line: options, settings resolution, the session.
        .target(
            name: "ScanSnapCLI",
            dependencies: [
                "ScanSnapCore",
                "ScanSnapFirmware",
                "ScanSnapImaging",
                "ScanSnapMac",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "scansnap",
            dependencies: ["ScanSnapCLI"]
        ),
        // A scanner in software, for the tests of both layers.
        .target(
            name: "ScanSnapTestSupport",
            dependencies: ["ScanSnapCore"],
            path: "Tests/ScanSnapTestSupport"
        ),
        .testTarget(
            name: "ScanSnapCoreTests",
            dependencies: ["ScanSnapCore", "ScanSnapTestSupport"]
        ),
        .testTarget(
            name: "ScanSnapImagingTests",
            dependencies: ["ScanSnapCore", "ScanSnapImaging"]
        ),
        .testTarget(
            name: "ScanSnapCLITests",
            dependencies: ["ScanSnapCLI", "ScanSnapCore", "ScanSnapImaging", "ScanSnapMac", "ScanSnapTestSupport"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
