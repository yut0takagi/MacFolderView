import Foundation

struct BatchRenamePattern {
    var prefix: String = ""
    var suffix: String = ""
    var startNumber: Int = 1
    var digitCount: Int = 3

    func apply(to urls: [URL], existingNames: Set<String> = []) -> [(from: URL, to: URL)] {
        var usedNames = existingNames
        var number = max(startNumber, 0)
        let safeDigitCount = min(max(digitCount, 1), 10)
        let safePrefix = Self.sanitize(prefix)
        let safeSuffix = Self.sanitize(suffix)
        var result: [(from: URL, to: URL)] = []

        for url in urls {
            let ext = url.pathExtension
            var newName: String
            repeat {
                let numberString = String(format: "%0\(safeDigitCount)ld", number)
                let base = safePrefix + numberString + safeSuffix
                newName = ext.isEmpty ? base : "\(base).\(ext)"
                number += 1
            } while usedNames.contains(newName)
            usedNames.insert(newName)

            let dest = url.deletingLastPathComponent().appending(path: newName)
            result.append((from: url, to: dest))
        }

        return result
    }

    /// Strips path separators so `prefix`/`suffix` can never turn `newName` into more than
    /// one path component — prevents e.g. `prefix = "../../../etc/evil"` from escaping the
    /// target directory when passed to `URL.appending(path:)`. Also collapses any leftover
    /// `".."` runs: removing `/` from a string like `"../../etc"` first yields `"....etc"`,
    /// where the now-adjacent dots still spell out `".."` — looping until none remain (not
    /// a single pass) also catches the case where slash-removal newly juxtaposes two dots
    /// that weren't adjacent before (e.g. `"a./.b"` -> `"a..b"`).
    private static func sanitize(_ component: String) -> String {
        var result = component.replacingOccurrences(of: "/", with: "")
        while result.contains("..") {
            result = result.replacingOccurrences(of: "..", with: "")
        }
        return result
    }
}
