import Foundation

/// LRC parsing + plain-text fallback + active-line search.
/// Everything funnels through `toLyricLines` -> `[LyricLine]`, so word-level
/// timing (enhanced LRC) can extend this file without changing the renderer.

private let timeTagRegex = try! NSRegularExpression(
    pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
)
private let metaTagRegex = try! NSRegularExpression(
    pattern: #"^\[([a-zA-Z#][\w#]*):([^\]]*)\]"#
)

private func group(_ match: NSTextCheckingResult, _ index: Int, in string: String) -> String? {
    let range = match.range(at: index)
    guard range.location != NSNotFound, let swiftRange = Range(range, in: string) else { return nil }
    return String(string[swiftRange])
}

/// Parse LRC text. Falls back to untimed lines when no time tags exist.
func parseLrc(_ raw: String) -> ParsedLyrics {
    var meta: [String: String] = [:]
    var lines: [LyricLine] = []
    var offsetSec: Double = 0

    for rawLine in raw.components(separatedBy: .newlines) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { continue }

        let nsLine = line as NSString
        let matches = timeTagRegex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
        var times: [Double] = []
        for match in matches {
            guard let minStr = group(match, 1, in: line), let secStr = group(match, 2, in: line),
                  let min = Double(minStr), let sec = Double(secStr) else { continue }
            let fracRaw = group(match, 3, in: line) ?? "0"
            let frac = (Double(fracRaw) ?? 0) / pow(10.0, Double(fracRaw.count))
            times.append(min * 60 + sec + frac)
        }

        if !times.isEmpty {
            let text = timeTagRegex
                .stringByReplacingMatches(
                    in: line, range: NSRange(location: 0, length: nsLine.length), withTemplate: ""
                )
                .trimmingCharacters(in: .whitespaces)
            for time in times { lines.append(LyricLine(time: time, text: text)) }
            continue
        }

        if let match = metaTagRegex.firstMatch(
            in: line, range: NSRange(location: 0, length: nsLine.length)
        ), let keyRaw = group(match, 1, in: line), let value = group(match, 2, in: line) {
            let key = keyRaw.lowercased()
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            meta[key] = trimmed
            if key == "offset", let ms = Double(trimmed), ms.isFinite {
                offsetSec = ms / 1000
            }
        }
    }

    if offsetSec != 0 {
        for i in lines.indices { lines[i].time = max(0, lines[i].time + offsetSec) }
    }
    lines.sort { $0.time < $1.time }
    return ParsedLyrics(meta: meta, lines: lines, timed: !lines.isEmpty)
}

/// Spread plain-text lyrics evenly across a duration so non-LRC songs still highlight.
/// The first line starts at `leadIn` seconds.
func plainTextToLines(_ raw: String, duration: Double, leadIn: Double = 2) -> [LyricLine] {
    let texts = raw.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    if texts.isEmpty { return [] }
    let span = max(duration - leadIn, Double(texts.count))
    let step = span / Double(texts.count)
    return texts.enumerated().map { i, text in LyricLine(time: leadIn + Double(i) * step, text: text) }
}

/// Lyrics entry point: timed LRC when possible, otherwise spread plain text.
func toLyricLines(_ raw: String?, duration: Double) -> [LyricLine] {
    guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    let parsed = parseLrc(raw)
    if parsed.timed { return parsed.lines }
    return plainTextToLines(raw, duration: duration > 0 ? duration : 180)
}

/// Index of the active line at time `t` (last line with time <= t), or -1.
func findActiveIndex(_ lines: [LyricLine], at t: Double) -> Int {
    var lo = 0
    var hi = lines.count - 1
    var ans = -1
    while lo <= hi {
        let mid = (lo + hi) >> 1
        if lines[mid].time <= t {
            ans = mid
            lo = mid + 1
        } else {
            hi = mid - 1
        }
    }
    return ans
}

func formatTime(_ sec: Double) -> String {
    let value = (sec.isFinite && sec >= 0) ? sec : 0
    let m = Int(value / 60)
    let s = Int(value.truncatingRemainder(dividingBy: 60))
    return String(format: "%d:%02d", m, s)
}

/// `[mm:ss.xx]` formatting, inverse of the parser (used in tests/tooling).
func formatLrcTime(_ sec: Double) -> String {
    let m = Int(sec / 60)
    let s = sec - Double(m * 60)
    let whole = Int(s)
    let centi = Int(((s - Double(whole)) * 100).rounded())
    return String(format: "[%02d:%02d.%02d]", m, whole, centi)
}
