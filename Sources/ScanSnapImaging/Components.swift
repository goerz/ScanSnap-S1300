// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

/// A set of 8-connected pixels of a mask, with its bounding box.
struct Component {
    /// The pixels' indices (`y * width + x`), in the order the fill
    /// reached them.
    var pixels: [Int] = []
    var minX = 0, maxX = 0, minY = 0, maxY = 0

    var count: Int { pixels.count }
    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }

    /// Calls `body` with each component of `mask`, in the order of their
    /// first pixel row by row. The component passed is reused for the
    /// next one: what is kept of it must be copied.
    static func forEach(in mask: [Bool], width w: Int, height h: Int, _ body: (Component) -> Void) {
        var seen = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        var component = Component()
        for start in 0..<(w * h) where mask[start] && !seen[start] {
            component.pixels.removeAll(keepingCapacity: true)
            component.minX = w; component.maxX = 0; component.minY = h; component.maxY = 0
            stack.append(start)
            seen[start] = true
            while let i = stack.popLast() {
                component.pixels.append(i)
                let x = i % w, y = i / w
                component.minX = min(component.minX, x); component.maxX = max(component.maxX, x)
                component.minY = min(component.minY, y); component.maxY = max(component.maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let j = ny * w + nx
                        if mask[j] && !seen[j] {
                            seen[j] = true
                            stack.append(j)
                        }
                    }
                }
            }
            body(component)
        }
    }
}
