import AppKit
import ExplorerCore
import SwiftUI

/// The languages the app speaks. Translations live in Localization/<code>.lproj
/// in the repo and are copied into the app's Resources by build-app.sh.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case chineseTaiwan = "zh-Hant"
    case japanese = "ja"
    case korean = "ko"
    case spanishSpain = "es"
    case spanishLatinAmerica = "es-419"
    case french = "fr"

    var id: String { rawValue }

    /// Shown in the language menus, always in the language itself.
    var nativeName: String {
        switch self {
        case .english: return "English"
        case .chineseTaiwan: return "繁體中文（台灣）"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .spanishSpain: return "Español (España)"
        case .spanishLatinAmerica: return "Español (Latinoamérica)"
        case .french: return "Français"
        }
    }

    /// What macOS calls it in AppleLanguages, so its own menus, file kinds
    /// and dates match.
    var appleLanguage: String {
        switch self {
        case .chineseTaiwan: return "zh-Hant-TW"
        default: return rawValue
        }
    }

    var locale: Locale { Locale(identifier: appleLanguage) }

    /// Which of the two plural forms a count takes.
    func usesSingular(_ n: Int) -> Bool {
        switch self {
        case .english, .spanishSpain, .spanishLatinAmerica: return n == 1
        case .french: return n == 0 || n == 1
        case .chineseTaiwan, .japanese, .korean: return false  // no plural forms
        }
    }
}

/// Looks up the app's text in the chosen language. The language is fixed for
/// the life of the process; changing it restarts the app.
enum Loc {
    static let languageKey = "appLanguage"

    /// The language for this run: the one picked in the app, else English.
    static let language: AppLanguage = {
        let saved = UserDefaults.standard.string(forKey: languageKey) ?? ""
        return AppLanguage(rawValue: saved) ?? .english
    }()

    static var locale: Locale { language.locale }

    /// The .lproj folder for the language, or nil for English (the text in
    /// the code is the English).
    private static let table: Bundle? = {
        guard language != .english else { return nil }
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r) }
        #if DEBUG
        // `swift run` has no app bundle; point at the repo's Localization folder.
        if let d = ProcessInfo.processInfo.environment["MFE_LOCALIZATION_DIR"] { dirs.insert(URL(fileURLWithPath: d), at: 0) }
        #endif
        for d in dirs {
            let url = d.appendingPathComponent(language.rawValue + ".lproj")
            if let b = Bundle(url: url) { return b }
        }
        return nil
    }()

    /// Tells macOS which language this app uses, before any window opens, so
    /// the standard menus (Quit, Services, Undo), Open dialogs, file kinds
    /// and number formats match. Called first thing at launch.
    static func applyToSystem() {
        UserDefaults.standard.set([language.appleLanguage], forKey: "AppleLanguages")
    }

    /// A key may end in "|context" when the same English means two things
    /// ("Copy|undo" for the Undo menu, "Copy" for the command). The context
    /// is never shown.
    static func text(_ key: String) -> String {
        let english = key.firstIndex(of: "|").map { String(key[..<$0]) } ?? key
        guard let table else { return english }
        let s = table.localizedString(forKey: key, value: "\u{0}", table: nil)
        return s == "\u{0}" || s.isEmpty ? english : s
    }

    /// The English for text shown in the app's language, such as a menu
    /// title, so the jump-to-folder finder can match commands by their
    /// English names too. Nil for text the app didn't translate itself.
    static func english(for shown: String) -> String? {
        reverse[shown]
    }

    private static let reverse: [String: String] = {
        guard let table, let url = table.url(forResource: "Localizable", withExtension: "strings"),
              let dict = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        var out: [String: String] = [:]
        for (key, shown) in dict where !key.contains("%") {
            let english = key.firstIndex(of: "|").map { String(key[..<$0]) } ?? key
            if out[shown] == nil { out[shown] = english }
        }
        return out
    }()

    /// Saves a new language and restarts the app so all of it switches.
    @MainActor static func switchLanguage(to new: AppLanguage) {
        guard new != language else { return }
        UserDefaults.standard.set(new.rawValue, forKey: languageKey)
        UserDefaults.standard.set([new.appleLanguage], forKey: "AppleLanguages")
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { return }  // a debug build: restart it by hand
        AppModel.shared.indexService.saveNow()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// The text in the app's language. The English text is the key.
func L(_ key: String) -> String { Loc.text(key) }

/// The text with values filled in. Translations may reorder them with %1$@.
func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: Loc.text(key), locale: Loc.locale, arguments: args)
}

/// Singular or plural text for a count, by the language's rule. Both keys
/// take the count as their first value.
func Lp(_ one: String, _ other: String, _ n: Int, _ args: CVarArg...) -> String {
    let key = Loc.language.usesSingular(n) ? one : other
    return String(format: Loc.text(key), locale: Loc.locale, arguments: args)
}

extension KindFilter {
    /// The kind's name in the app's language (the filter word stays English).
    var title: String {
        switch self {
        case .folder: return L("Folder")
        case .file: return L("File")
        case .image: return L("Image")
        case .video: return L("Video")
        case .audio: return L("Audio")
        case .document: return L("Document")
        case .archive: return L("Archive")
        case .app: return L("App")
        case .code: return L("Code")
        case .pdf: return L("PDF")
        case .text: return L("Text")
        }
    }
}

extension SearchWarning {
    /// The warning in the app's language. Filter words stay as typed.
    var localized: String {
        switch self {
        case .extNeedsValue: return L("ext: needs a value, such as ext:pdf")
        case let .unknownKind(v): return L("Unknown kind “%@”", v)
        case let .badSize(v): return L("Can't read the size “%@”", v)
        case let .badDate(v): return L("Can't read the date “%@”", v)
        case .regexNeedsPattern: return L("regex: needs a pattern")
        case let .badPattern(v, reason): return L("Can't read the pattern “%@”: %@", v, reason)
        case .tooComplex: return L("This search is too complex, so part of it was left out.")
        case let .folderNotIndexed(path): return L("The folder %@ is not in the index.", (path as NSString).abbreviatingWithTildeInPath)
        case .tagNeedsName: return L("tag: needs a tag name, such as tag:red")
        case .tagsIncomplete: return L("Spotlight didn't list every tagged item, so tag: results may be incomplete.")
        }
    }
}

/// Picks the app's language. Each language is listed in its own name. The app
/// restarts in the new language, so menus and messages all switch together.
struct LanguagePicker: View {
    @ViewState private var choice = Loc.language

    var body: some View {
        Picker(selection: $choice) {
            ForEach(AppLanguage.allCases) { Text($0.nativeName).tag($0) }
        } label: {
            Label(L("Language"), systemImage: "globe")
        }
        .onChange(of: choice) { _, new in
            guard new != Loc.language else { return }
            if !AppModel.shared.operations.jobs.isEmpty {
                FileActions.alert(L("Files are still being copied or moved."),
                                  info: L("Change the language when they're done, because the app restarts to switch."))
                choice = Loc.language
                return
            }
            Loc.switchLanguage(to: new)
        }
    }
}
