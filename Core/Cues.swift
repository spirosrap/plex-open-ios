import Foundation

struct Cue: Equatable {
    let start, end: Double
    let text: String
    private var latestEnd = 0.0

    static func parse(_ raw: String) -> [Cue] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [Cue] = []
        var index = 0
        while index < lines.count {
            let time = lines[index].components(separatedBy: "-->")
            index += 1
            guard time.count == 2, let start = seconds(time[0]), let end = seconds(time[1]), end > start else { continue }
            var body: [String] = []
            while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[index])
                index += 1
            }
            let text = body.joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            if !text.isEmpty { result.append(Cue(start: start, end: end, text: text)) }
        }
        result.sort { $0.start < $1.start }
        var latestEnd = 0.0
        for i in result.indices {
            latestEnd = max(result[i].end, latestEnd)
            result[i].latestEnd = latestEnd
        }
        return result
    }

    private static func seconds(_ line: String) -> Double? {
        guard let value = line.split(whereSeparator: \.isWhitespace).first else { return nil }
        let parts = value.replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var time: Double = 0
        for part in parts {
            guard let n = Double(part), n.isFinite, n >= 0 else { return nil }
            time = time * 60 + n
        }
        return time
    }

    static func at(_ seconds: Double, in cues: [Cue]) -> String {
        var low = 0
        var high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= seconds { low = mid + 1 } else { high = mid }
        }
        // Nearby captions can overlap. Stop as soon as all earlier lines have expired.
        var lines: [String] = []
        while low > 0 {
            low -= 1
            let cue = cues[low]
            if seconds >= cue.latestEnd { break }
            if seconds < cue.end { lines.append(cue.text) }
        }
        return lines.reversed().joined(separator: "\n")
    }
}
