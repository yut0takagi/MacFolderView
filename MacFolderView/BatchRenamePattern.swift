import Foundation

struct BatchRenamePattern {
    var prefix: String = ""
    var suffix: String = ""
    var startNumber: Int = 1
    var digitCount: Int = 3

    func apply(to urls: [URL], existingNames: Set<String> = []) -> [(from: URL, to: URL)] {
        var usedNames = existingNames
        var number = startNumber
        var result: [(from: URL, to: URL)] = []

        for url in urls {
            let ext = url.pathExtension
            var newName: String
            repeat {
                let numberString = String(format: "%0\(max(digitCount, 1))d", number)
                let base = prefix + numberString + suffix
                newName = ext.isEmpty ? base : "\(base).\(ext)"
                number += 1
            } while usedNames.contains(newName)
            usedNames.insert(newName)

            let dest = url.deletingLastPathComponent().appending(path: newName)
            result.append((from: url, to: dest))
        }

        return result
    }
}
