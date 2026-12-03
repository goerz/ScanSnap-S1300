// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT
//
// Color conversions through macOS ColorSync, for predicting lab-printed patch colors.
//
// Built and called by make_chart.py (swiftc -O -o .build/colorsync colorsync.swift).
// Usage: colorsync MODE PROFILE < input > output
// Input: one color per line, three floats in 0...1 separated by spaces.
// Modes:
//   srgb-to-device-perceptual | srgb-to-device-relative
//       sRGB to the printer's device RGB, with that rendering intent (B2A0 or B2A1)
//   device-to-xyz
//       printer device RGB to media-relative XYZ (D50 PCS), through A2B1
//   srgb-to-xyz
//       sRGB to XYZ (D50 PCS); PROFILE is ignored
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: colorsync MODE PROFILE\n".data(using: .utf8)!)
    exit(2)
}
let mode = args[1]
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
// XYZ rather than a CGColorSpace Lab space: ColorSync's Lab spaces showed a 0.5 offset
// in a and b that depended on the conversion path. Lab is computed by the caller.
let xyz = CGColorSpace(name: CGColorSpace.genericXYZ)!
var printer: CGColorSpace? = nil
if mode != "srgb-to-xyz" {
    let data = try! Data(contentsOf: URL(fileURLWithPath: args[2]))
    printer = CGColorSpace(iccData: data as CFData)
    guard printer != nil else {
        FileHandle.standardError.write("cannot read profile\n".data(using: .utf8)!)
        exit(1)
    }
}

func convert(_ v: [CGFloat], from src: CGColorSpace, to dst: CGColorSpace,
             intent: CGColorRenderingIntent) -> [CGFloat] {
    let c = CGColor(colorSpace: src, components: v + [1])!
    let out = c.converted(to: dst, intent: intent, options: nil)!
    return Array(out.components!.prefix(dst.numberOfComponents))
}

func fmt(_ v: [CGFloat]) -> String { v.map { String(format: "%.6f", Double($0)) }.joined(separator: " ") }

while let line = readLine() {
    let v = line.split(separator: " ").compactMap { Double($0) }.map { CGFloat($0) }
    guard v.count == 3 else { continue }
    switch mode {
    case "srgb-to-device-perceptual":
        print(fmt(convert(v, from: srgb, to: printer!, intent: .perceptual)))
    case "srgb-to-device-relative":
        print(fmt(convert(v, from: srgb, to: printer!, intent: .relativeColorimetric)))
    case "device-to-xyz":
        print(fmt(convert(v, from: printer!, to: xyz, intent: .relativeColorimetric)))
    case "srgb-to-xyz":
        print(fmt(convert(v, from: srgb, to: xyz, intent: .relativeColorimetric)))
    default:
        FileHandle.standardError.write("unknown mode \(mode)\n".data(using: .utf8)!)
        exit(2)
    }
}
