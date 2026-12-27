import Foundation

/// Conservative visible-truncation check, independent of the CNN's predicted character.
/// The invisible portion cannot be reconstructed; ambiguous edge contact is accepted.
enum CampusCardCaptchaImageQuality {
    private static let width = 120, height = 40

    private struct Ink {
        let color: Int
        var points: [Int]
        var minX: Int, maxX: Int, minY: Int, maxY: Int
        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
        var density: Double { Double(points.count) / Double(width * height) }
        var touchesEdge: Bool { minX == 0 || minY == 0 || maxX == 119 || maxY == 39 }

        mutating func merge(_ other: Ink) {
            points.append(contentsOf: other.points)
            minX = min(minX, other.minX); maxX = max(maxX, other.maxX)
            minY = min(minY, other.minY); maxY = max(maxY, other.maxY)
        }

        func isAdjacentFragment(to other: Ink) -> Bool {
            let gapX = max(0, max(minX, other.minX) - min(maxX, other.maxX) - 1)
            let gapY = max(0, max(minY, other.minY) - min(maxY, other.maxY) - 1)
            let overlapsX = max(minX, other.minX) <= min(maxX, other.maxX)
            let overlapsY = max(minY, other.minY) <= min(maxY, other.maxY)
            // Rejoin a stroke interrupted by a thin line, or an i/j dot, but do not
            // combine distant same-color characters into one oversized glyph.
            return max(maxX, other.maxX) - min(minX, other.minX) < 40
                && ((gapX <= 2 && overlapsY) || (gapY <= 6 && overlapsX))
        }
    }

    static func hasClippedStroke(_ rgba: [UInt8]) -> Bool {
        guard rgba.count == width * height * 4 else { return false }
        var colors = [Int](repeating: 0, count: width * height)
        var frequency: [Int: Int] = [:]
        for index in colors.indices {
            let p = index * 4
            let color = Int(rgba[p]) << 16 | Int(rgba[p + 1]) << 8 | Int(rgba[p + 2])
            colors[index] = color
            frequency[color, default: 0] += 1
        }
        var visited = [Bool](repeating: false, count: colors.count)
        var byColor: [Int: [Ink]] = [:]
        for seed in colors.indices where !visited[seed] {
            let color = colors[seed]
            guard color != 0xffffff, frequency[color, default: 0] >= 26 else { continue }
            visited[seed] = true
            var points = [seed], cursor = 0
            var minX = seed % width, maxX = minX, minY = seed / width, maxY = minY
            while cursor < points.count {
                let index = points[cursor]
                cursor += 1
                let x = index % width, y = index / width
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                        let next = ny * width + nx
                        if !visited[next], colors[next] == color {
                            visited[next] = true
                            points.append(next)
                        }
                    }
                }
            }
            byColor[color, default: []].append(Ink(color: color, points: points,
                minX: minX, maxX: maxX, minY: minY, maxY: maxY))
        }
        var glyphs: [Ink] = []
        for color in byColor.keys.sorted() {
            var fragments = byColor[color]!
            var merged = true
            while merged {
                merged = false
                outer: for i in fragments.indices {
                    for j in (i + 1)..<fragments.count where fragments[i].isAdjacentFragment(to: fragments[j]) {
                        fragments[i].merge(fragments[j])
                        fragments.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
            glyphs.append(contentsOf: fragments)
        }
        let intact = glyphs.filter {
            !$0.touchesEdge && $0.points.count >= 40 && (2...36).contains($0.width)
                && $0.height >= 14 && $0.density >= 0.12
        }
        let referenceWidth = intact.count >= 2 ? median(intact.map { Double($0.width) }) : nil
        let referenceHeight = intact.count >= 2 ? median(intact.map { Double($0.height) }) : nil
        for glyph in glyphs {
            guard glyph.touchesEdge, glyph.points.count >= 26, (2...40).contains(glyph.width),
                  glyph.height >= 8, glyph.density >= 0.12 else { continue }
            // An upright narrow stroke may be a complete i/l, not a sliced wide glyph.
            if glyph.width <= 8 && glyph.height >= glyph.width * 3 { continue }
            for edge in 0..<4 {
                let vertical = edge < 2
                let extent = vertical ? glyph.height : glyph.width
                let reference = vertical ? referenceHeight : referenceWidth
                // Relative visible size is evidence, not a percentage of content lost.
                // Without intact peers, only a very small remnant can trigger refresh.
                guard Double(extent) <= (reference.map { $0 * 0.75 } ?? (vertical ? 12 : 5)) else { continue }
                var profile = [[Int]](repeating: [], count: 4)
                for index in glyph.points {
                    let x = index % width, y = index / width
                    let depth: Int
                    switch edge {
                    case 0: depth = y
                    case 1: depth = height - 1 - y
                    case 2: depth = x
                    default: depth = width - 1 - x
                    }
                    if (0..<4).contains(depth) { profile[depth].append(vertical ? x : y) }
                }
                let boundary = Set(profile[0])
                let span = vertical ? glyph.width : glyph.height
                let required = max(4, Int(ceil(Double(span) * 0.25)))
                var run = 0, longest = 0, previous = -2
                for p in boundary.sorted() {
                    run = p == previous + 1 ? run + 1 : 1
                    longest = max(longest, run); previous = p
                }
                guard longest >= required else { continue }
                // A normal rounded cap tapers toward the boundary; a broad section
                // cut through the glyph remains comparable to the inner scan lines.
                let inner = median(profile.dropFirst().map { Double(Set($0).count) })
                if Double(boundary.count) >= inner * 0.8 { return true }
            }
        }
        return false
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted(), middle = values.count / 2
        return values.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
