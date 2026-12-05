// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ScanSnapCore

extension RasterPage {
    /// The page as an 8-bit image for Vision and the language model (a
    /// black-and-white page as gray, black 0 and white 255). The image
    /// holds a copy of the pixels: Vision reads nothing from a provider
    /// that hands them out on request (`CGDataProviderDirectCallbacks`).
    var cgImage: CGImage? {
        let page = expandedToGray()
        guard let provider = CGDataProvider(data: Data(page.pixels) as CFData) else { return nil }
        let space = page.kind == .rgb ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        return CGImage(width: page.width, height: page.height, bitsPerComponent: 8, bitsPerPixel: 8 * page.components,
                       bytesPerRow: page.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
