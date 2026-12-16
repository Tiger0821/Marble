import Foundation

/// A version like "1.9", "1.10" or "v2.0.1", compared number by number, so 1.10 is newer than
/// 1.9 and 1.9 equals 1.9.0. Also used for build numbers ("9", "10").
public struct AppVersion: Comparable, Hashable, CustomStringConvertible {
    public let parts: [Int]

    /// Accepts an optional leading "v" and stops at the first part that isn't a number
    /// ("1.10-beta" is 1.10). Nil when there's no number at all.
    public init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.first == "v" || s.first == "V" { s.removeFirst() }
        var parts: [Int] = []
        for piece in s.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = piece.prefix(while: \.isASCII).prefix(while: \.isNumber)
            guard let n = Int(digits) else { break }
            parts.append(n)
            if digits.count != piece.count { break }   // "10-beta": keep 10, stop there
        }
        guard !parts.isEmpty else { return nil }
        self.parts = parts
    }

    public init(_ parts: [Int]) { self.parts = parts.isEmpty ? [0] : parts }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    private func padded(to n: Int) -> [Int] { parts + Array(repeating: 0, count: max(0, n - parts.count)) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        return a.padded(to: n).lexicographicallyPrecedes(b.padded(to: n))
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.parts.count, b.parts.count)
        return a.padded(to: n) == b.padded(to: n)
    }

    public func hash(into h: inout Hasher) {
        var p = parts
        while p.count > 1, p.last == 0 { p.removeLast() }
        h.combine(p)
    }
}
