import Foundation

/// Name patterns for `regex:`, using the system's POSIX regular expressions
/// with the enhanced syntax, so `\d`, `\w` and `\b` work. They match the
/// name's UTF-8 bytes, ignoring letter case unless Match Case is on.
///
/// Back-references (`\1` … `\9`) are refused: they're the one feature that
/// makes this engine backtrack, and with it a crafted pattern could take
/// forever. Without them it matches in time proportional to the name.
enum RegexCheck {
    static func flags(matchCase: Bool) -> Int32 {
        var f = REG_EXTENDED | REG_ENHANCED | REG_NOSUB
        if !matchCase { f |= REG_ICASE }
        return f
    }

    /// Roughly how many steps the pattern becomes. The system writes out
    /// a{100} as a hundred copies, so counts inside counts, as in
    /// ((a{100}){100}){100}, would take all the memory there is.
    static func size(_ pattern: String) -> Int {
        var totals = [0], last = 0
        let p = Array(pattern)
        var i = 0
        func add(_ n: Int) { last = n; totals[totals.count - 1] = min(totals[totals.count - 1] + n, 1 << 30) }
        while i < p.count {
            switch p[i] {
            case "\\": i += 1; add(1)
            case "[":
                i += 1
                if i < p.count, p[i] == "^" { i += 1 }
                if i < p.count, p[i] == "]" { i += 1 }
                while i < p.count, p[i] != "]" { i += 1 }
                add(1)
            case "(": totals.append(0)
            case ")" where totals.count > 1: add(max(1, totals.removeLast()))
            case "{":
                let end = p[i...].firstIndex(of: "}") ?? p.endIndex
                let n = p[(i + 1)..<end].split(whereSeparator: { !$0.isNumber }).map { Int(String($0)) ?? 1 << 20 }.max() ?? 1
                let times = min(max(n, 1), 1 << 20)
                let more = min(last, 1 << 10) * (times - 1)
                totals[totals.count - 1] = min(totals[totals.count - 1] + more, 1 << 30)
                last = min(last + more, 1 << 30)
                i = min(end, p.count - 1)
            default: add(1)
            }
            i += 1
        }
        return totals.reduce(0) { min($0 + $1, 1 << 30) }
    }

    /// What's wrong with the pattern, or nil if it can be used.
    static func problem(_ pattern: String) -> String? {
        if pattern.range(of: #"\\[1-9]"#, options: .regularExpression) != nil {
            return "back-references such as \\1 aren't supported"
        }
        if size(pattern) > 1000 { return "the repeat counts are too large" }
        var re = regex_t()
        let rc = regcomp(&re, pattern, flags(matchCase: false))
        if rc == 0 {
            regfree(&re)
            return nil
        }
        var buf = [CChar](repeating: 0, count: 256)
        regerror(rc, &re, &buf, buf.count)
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
