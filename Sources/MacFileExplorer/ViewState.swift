import SwiftUI

/// SwiftUI's `State` property wrapper under another name.
///
/// In the macOS 27 SDK, `@State` is a macro whose plugin ships only with
/// Xcode. Command Line Tools builds can't expand it, so views use the
/// property wrapper directly through this alias. It behaves the same.
typealias ViewState<Value> = SwiftUI.State<Value>
