import Foundation

/// Detect visible truncation, independently of the CNN's predicted character.
/// Exact RGB components suppress short interference marks in this CAPTCHA family.
enum CampusCardCaptchaImageQuality {
    static func hasClippedStroke(_ rgba: [UInt8]) -> Bool {
        let width = 120, height = 40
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
        for seed in colors.indices where !visited[seed] {
            let color = colors[seed]
            guard color != 0xffffff, frequency[color, default: 0] >= 26 else { continue }
            visited[seed] = true
            var component = [seed], cursor = 0
            var minX = seed % width, maxX = minX, minY = seed / width, maxY = minY
            while cursor < component.count {
                let index = component[cursor]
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
                            component.append(next)
                        }
                    }
                }
            }
            let spanX = maxX - minX + 1, spanY = maxY - minY + 1
            // Ignore dots, short speckles and long interference lines, rather than
            // treating any nonwhite border pixel as a damaged character.
            guard component.count >= 26, (2...40).contains(spanX), spanY >= 8 else { continue }
            var top = Set<Int>(), bottom = Set<Int>(), left = Set<Int>(), right = Set<Int>()
            for index in component {
                let x = index % width, y = index / width
                if y == 0 { top.insert(x) }
                if y == height - 1 { bottom.insert(x) }
                if x == 0 { left.insert(y) }
                if x == width - 1 { right.insert(y) }
            }
            // Require a continuous visible cross-section, not an isolated tip.
            func cut(_ positions: Set<Int>, span: Int) -> Bool {
                let required = max(2, Int(ceil(Double(span) * 0.25)))
                guard let first = positions.min(), let last = positions.max() else { return false }
                var run = 0
                for p in first...last {
                    run = positions.contains(p) ? run + 1 : 0
                    if run >= required { return true }
                }
                return false
            }
            if cut(top, span: spanX) || cut(bottom, span: spanX)
                || cut(left, span: spanY) || cut(right, span: spanY) { return true }
        }
        return false
    }
}
