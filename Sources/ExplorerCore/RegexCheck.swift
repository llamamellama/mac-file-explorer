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

    /// What's wrong with the pattern, or nil if it can be used.
    static func problem(_ pattern: String) -> String? {
        if pattern.range(of: #"\\[1-9]"#, options: .regularExpression) != nil {
            return "back-references such as \\1 aren't supported"
        }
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
