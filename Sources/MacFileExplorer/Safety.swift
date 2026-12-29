import AppKit
import UniformTypeIdentifiers

/// Compares files by what they are on disk (volume and file ID), not by how
/// their path is spelled. "~/Documents" and "~/documents", or a folder
/// reached through a symlink, are the same item.
enum FileIdentity {
    /// The item's identity. For a symlink this is the link itself.
    static func id(_ url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    static func same(_ a: URL, _ b: URL) -> Bool {
        if a.standardizedFileURL == b.standardizedFileURL { return true }
        guard let x = id(a), let y = id(b) else { return false }
        return x.isEqual(y)
    }

    /// Whether `inner` is `outer` or anywhere inside it. Symlinked folders on
    /// the way to `inner` are followed; `inner` itself is followed only when
    /// `followInner` is set (for a destination folder, not for a moved item).
    static func isInside(_ inner: URL, _ outer: URL, followInner: Bool) -> Bool {
        guard let target = id(outer) else { return false }
        let parent = inner.deletingLastPathComponent().resolvingSymlinksInPath()
        var cur = followInner ? inner.resolvingSymlinksInPath() : parent.appendingPathComponent(inner.lastPathComponent)
        while true {
            if let i = id(cur), i.isEqual(target) { return true }
            let up = cur.deletingLastPathComponent()
            if up.path == cur.path { return false }
            cur = up
        }
    }

    /// True if something exists at the path, including a broken symlink.
    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }
}

extension FileItem {
    /// A name made safe to show: characters that reorder text (used to make
    /// "Report\u{202E}fdp.app" look like "Reportppa.pdf") and line breaks are
    /// shown as visible marks, so what you see is what the name really is.
    static func visible(_ name: String) -> String {
        var out = ""
        var changed = false
        for scalar in name.unicodeScalars {
            switch scalar.value {
            case 0x200E, 0x200F, 0x061C, 0x202A...0x202E, 0x2066...0x2069:
                out += "�"
                changed = true
            case 0x0A, 0x0D, 0x2028, 0x2029:
                out += "⏎"
                changed = true
            case 0x09:
                out += " "
                changed = true
            case 0x00...0x1F, 0x7F:
                out += "�"
                changed = true
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return changed ? out : name
    }

    /// Things macOS runs, installs or follows when you open them, rather than
    /// showing a document: apps, Terminal commands, installers, Java apps,
    /// Automator actions, and Unix programs with no extension. (Scripts such as
    /// .sh or .py open in an editor by default, so they don't count.)
    static func runsCode(_ link: URL) -> Bool {
        // What a link leads to is what opens, whatever the link is called.
        let url = link.resolvingSymlinksInPath()
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty {
            return FileManager.default.isExecutableFile(atPath: url.path) && !isDirectory(url)
        }
        if ["app", "command", "tool", "terminal", "pkg", "mpkg", "jar", "workflow", "action",
            "prefpane", "saver", "qlgenerator", "fileloc", "inetloc"].contains(ext) {
            return true
        }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .application) || type.conforms(to: .applicationBundle)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }
}
