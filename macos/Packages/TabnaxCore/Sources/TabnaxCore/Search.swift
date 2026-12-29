import Foundation
import CryptoKit

/// Search never joins fields or drops meaningful symbols. Formatting separators are
/// optional, but a separator-only term still has to occur literally in one field.
enum SearchText {
    static let locale = Locale(identifier: "en_US_POSIX")
    private static let separators = Set("-_./\\'’‐‑‒–—−")
    static func fold(_ text: String) -> String {
        // ASCII has neither width nor accent variants and POSIX case folding is lowercase.
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }
    static func isSeparator(_ c: Character) -> Bool { c.isWhitespace || separators.contains(c) }
    static func compact(_ text: String) -> String { text.filter { !isSeparator($0) } }
    static func terms(_ query: String) -> [String] { fold(query).split(whereSeparator: \.isWhitespace).map(String.init) }

    /// A missing bit rules out a match. ASCII characters 64 apart share a bit,
    /// so a hit still goes through the scorer. Unicode bypasses this check.
    static func asciiMask(_ characters: [Character]) -> UInt64? {
        var mask: UInt64 = 0
        for character in characters {
            guard let byte = character.asciiValue else { return nil }
            mask |= 1 &<< byte
        }
        return mask
    }
}

/// A query term with its separator-free needle, derived once per query instead of once
/// per target field on every keystroke.
struct SearchTerm: Sendable {
    let text: String
    let needle: [Character]
    let requiredMask: UInt64
    init(_ text: String) {
        self.text = text
        needle = Array(SearchText.compact(text))
        requiredMask = SearchText.asciiMask(needle) ?? 0
    }
}

struct SearchField: Equatable, Sendable {
    let text: String
    let compact: [Character]
    let isStart: [Bool]
    private let mask: UInt64
    private let isSymbol: [Bool]
    private let initials: [Character]
    init(_ value: String) {
        text = SearchText.fold(value)
        var characters: [Character] = [], boundaries: [Bool] = [], initials: [Character] = []
        var segment = ""
        var previous: Character?
        func appendSegment() {
            guard !segment.isEmpty else { return }
            for (index, character) in SearchText.fold(segment).enumerated() {
                if index == 0 { initials.append(character) }
                characters.append(character)
                boundaries.append(index == 0)
            }
            segment = ""
        }
        let widthFolded = value.utf8.allSatisfy({ $0 < 128 }) ? value
            : value.folding(options: [.widthInsensitive], locale: SearchText.locale)
        for character in widthFolded {
            if SearchText.isSeparator(character) { appendSegment(); previous = character; continue }
            // Camel-case initials work alongside ordinary word initials. Fold words,
            // not individual characters, so catalogue refresh remains inexpensive.
            if character.isUppercase && previous?.isLowercase == true { appendSegment() }
            segment.append(character); previous = character
        }
        appendSegment()
        compact = characters
        mask = SearchText.asciiMask(characters) ?? .max
        isStart = boundaries
        isSymbol = characters.map { !$0.isLetter && !$0.isNumber }
        self.initials = initials
    }
    func score(_ term: SearchTerm) -> Int? {
        let needle = term.needle
        guard !needle.isEmpty else { return text.contains(term.text) ? 5_000 : nil }
        guard term.requiredMask & mask == term.requiredMask, needle.count <= compact.count else { return nil }
        if needle.count == compact.count { return needle == compact ? 8_000 : nil }
        // Prefix and word-prefix matches cannot be beaten by later occurrences.
        var substring = false
        for start in 0...(compact.count - needle.count) where compact[start] == needle[0] {
            if substring && !isStart[start] { continue }
            if needle.count == 1 || compact[start..<(start + needle.count)].elementsEqual(needle) {
                if start == 0 { return 7_000 }
                if isStart[start] { return 6_000 }
                substring = true
            }
        }
        if substring { return 5_000 }
        guard needle.count >= 2 else { return nil }
        // Every scored match is an ordered subsequence; most fields fail that linear check,
        // so they skip the quadratic scorer below entirely.
        var matched = 0
        for character in compact where character == needle[matched] {
            matched += 1
            if matched == needle.count { break }
        }
        guard matched == needle.count else { return nil }
        var previous = Array(repeating: Int.min, count: compact.count)
        for i in compact.indices where compact[i] == needle[0] { previous[i] = (isStart[i] ? 100 : 0) - min(i, 100) }
        for character in needle.dropFirst() {
            var next = Array(repeating: Int.min, count: compact.count), best = Int.min
            for i in compact.indices {
                if i > 0 {
                    let p = i - 1
                    if previous[p] != Int.min { best = max(best, previous[p] + p) }
                    // Gaps may contain letters/digits only, never meaningful symbols.
                    if isSymbol[p] { best = previous[p] == Int.min ? Int.min : previous[p] + p }
                }
                if compact[i] == character, best != Int.min {
                    next[i] = best - i + (isStart[i] ? 100 : 0)
                    if i > 0, previous[i-1] != Int.min { next[i] = max(next[i], previous[i-1] + 30) }
                }
            }
            previous = next
        }
        guard let best = previous.max(), best != Int.min else { return nil }
        var index = 0
        for initial in initials where index < needle.count { if initial == needle[index] { index += 1 } }
        return (index == needle.count ? 4_000 : 2_000) + max(0, min(500, best))
    }
}

/// Opt-in, bounded local choice memory. Only salted digests are encoded: no raw
/// query, title, app name or context. Digests affect ranking, never target identity.
public struct SearchMemory: Codable, Equatable, Sendable {
    public static let capacity = 128
    public let salt: UUID
    public private(set) var revision: UInt64 = 0
    private struct Entry: Codable, Equatable, Sendable { let query: String; let target: String }
    private var entries: [Entry] = []
    public var count: Int { entries.count }
    public init() { salt = UUID() }
    private enum CodingKeys: CodingKey { case salt, entries, revision }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        salt = try values.decode(UUID.self, forKey: .salt)
        revision = try values.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        let decoded = try values.decode([Entry].self, forKey: .entries)
        var seen = Set<String>()
        entries = decoded.suffix(Self.capacity).reversed().filter {
            $0.query.count == 64 && $0.target.count == 64 && ($0.query + $0.target).allSatisfy { $0.isHexDigit }
                && seen.insert($0.query + $0.target).inserted
        }.reversed()
    }
    private func digest(_ fields: [String]) -> String {
        // Length framing prevents field-boundary collisions. The random local salt
        // also prevents a portable hash dictionary across installations or clears.
        let data = (salt.uuidString + fields.map { "\($0.utf8.count):\($0)" }.joined()).data(using: .utf8)!
        let hex = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: data).flatMap { [hex[Int($0 >> 4)], hex[Int($0 & 15)]] }, as: UTF8.self)
    }
    private func queryKey(_ query: String) -> String? {
        let terms = SearchText.terms(query).map { let compact = SearchText.compact($0); return compact.isEmpty ? $0 : compact }.sorted()
        return terms.isEmpty ? nil : digest(terms)
    }
    private func targetKey(_ target: Target) -> String {
        digest([target.bundleID.isEmpty ? target.app : target.bundleID,
                target.id.window == nil ? "app" : "item", target.title, target.group])
    }
    func bonuses(query: String, targets: [Target]) -> [TargetID: Int] {
        guard !entries.isEmpty, let key = queryKey(query) else { return [:] }
        let ranks = Dictionary(entries.enumerated().filter { $0.element.query == key }.map { ($0.element.target, 300 + $0.offset) }, uniquingKeysWith: max)
        guard !ranks.isEmpty else { return [:] }
        return Dictionary(targets.compactMap { target in ranks[targetKey(target)].map { (target.id, $0) } }, uniquingKeysWith: max)
    }
    public mutating func remember(query: String, target: Target) {
        guard let key = queryKey(query), target.isRunning, target.available else { return }
        let entry = Entry(query: key, target: targetKey(target))
        entries.removeAll { $0 == entry }; entries.append(entry)
        revision &+= 1
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }
}
