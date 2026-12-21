# Translations

Mac File Explorer speaks English, Traditional Chinese (Taiwan), Japanese,
Korean, Spanish (Spain), Spanish (Latin America) and French. The app starts
in English; people pick another language in the welcome screen or in
Settings › General, and the app restarts in it.

## How it works

- **The English text in the code is the key.** Every piece of on-screen text
  goes through `L("…")`, or `Lp("one", "other", count, …)` for counts.
  `Sources/MacFileExplorer/Localization.swift` has both, plus the language
  list.
- **One folder per language:** `Localization/<code>.lproj` holds
  `Localizable.strings` (the app's text) and `InfoPlist.strings` (the
  explanations macOS shows when the app asks to see a folder).
  `scripts/build-app.sh` copies them into the app.
- **macOS's own text follows too.** At launch the app tells macOS its
  language, so the standard menus (Quit, Services, Undo), file kinds and
  dates match.

| Language | Code | Notes |
|---|---|---|
| English | `en` | The source. Generated from the code |
| 繁體中文（台灣） | `zh-Hant` | Taiwan vocabulary |
| 日本語 | `ja` | |
| 한국어 | `ko` | |
| Español (España) | `es` | Spain: Papelera, Ajustes del Sistema |
| Español (Latinoamérica) | `es-419` | Latin America: Basurero, Configuración del Sistema |
| Français | `fr` | France; works for Canada too |

Spanish has two tables because macOS itself names the Trash, System Settings
and Full Disk Access differently in Spain and Latin America, and the app's
instructions have to match what people see on their Mac.

## Wording rules

- **Mac things use Apple's words** in that language: the Trash, System
  Settings › Privacy & Security › Full Disk Access, Open Anyway, Get Info,
  Quick Look. People follow the app's instructions on their Mac, so the
  words must match exactly. Apple's own translations are in Finder's and
  System Settings' resources on any Mac.
- **Windows-only ideas use Windows 11 File Explorer's words** in that
  language: Quick access, Properties, the view names, Details and Preview
  panes.
- **Search words stay English:** `ext:`, `kind:image`, `size:large`,
  `dm:today`, `OR`, `NOT` and the like are the same in every language.
- **Natural, not literal.** Rewrite sentences as a native writer would.
  Placeholders may move: use `%1$@`, `%2$@` when the order changes.

## Adding or changing text

1. Use `L("New text")` in the code (or `Lp` for a count).
2. Run `scripts/check-localization.py --write-base` to update the English
   file.
3. Add the translation to every other language's `Localizable.strings`.
4. Run `scripts/test.sh`. It fails if any language is missing a line, has a
   line nothing uses, or has the wrong number of `%@` values, and if any
   on-screen text skips `L()`.

## Adding a language

1. Add a case to `AppLanguage` in `Localization.swift`: its code, its name in
   that language, its plural rule and, if needed, the code macOS uses
   (`zh-Hant-TW` for Taiwan).
2. Add the code to `LANGS` in `scripts/check-localization.py`.
3. Create `Localization/<code>.lproj` with both files, translated from
   `en.lproj`.
4. Run `scripts/test.sh`, then check the screens in that language (below).

## Checking the screens

Debug builds can show any language without installing the app:

```bash
MFE_LOCALIZATION_DIR="$PWD/Localization" .build/debug/MacFileExplorer -appLanguage ja
```

`DebugSnapshot.swift` describes how to save pictures of the windows for a
quick look at every screen.
