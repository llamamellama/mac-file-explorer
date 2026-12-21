import Foundation

/// Turns names and queries into a form where case, accents, Unicode
/// composition and character width don't matter. Both sides of a comparison go through here.
public enum NameFolding {
    /// Folds UTF-8 bytes and appends the result to `out`.
    /// ASCII names (the vast majority) take a fast path.
    static func fold(_ bytes: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        var ascii = true
        for b in bytes where b >= 0x80 {
            ascii = false
            break
        }
        if ascii {
            for b in bytes {
                out.append((b >= 65 && b <= 90) ? b + 32 : b)
            }
            return
        }
        let s = String(decoding: bytes, as: UTF8.self)
        out.append(contentsOf: Array(foldString(s).utf8))
    }

    /// Folds a Swift string (used for queries and tests).
    public static func fold(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var utf8 = Array(s.utf8)
        utf8.withUnsafeMutableBufferPointer { buf in
            fold(UnsafeBufferPointer(buf), into: &out)
        }
        return out
    }

    static func foldString(_ s: String) -> String {
        // Accents don't matter either: "deja" finds "déjà". Japanese voiced
        // kana stay distinct (が isn't か); Foundation doesn't treat their
        // marks as accents.
        s.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    /// NFC form without case folding, for case-sensitive matching.
    public static func exactBytes(_ s: String) -> [UInt8] {
        Array(s.precomposedStringWithCanonicalMapping.utf8)
    }
}
