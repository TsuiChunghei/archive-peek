import SwiftUI

extension View {

    /// Hides the separator macOS draws between list rows.
    ///
    /// `listRowSeparator` is macOS 13+, so on macOS 12 the rows keep the system's
    /// own separator and the list looks like any other list there.
    @ViewBuilder
    func listRowSeparatorHidden() -> some View {
        if #available(macOS 13.0, *) {
            self.listRowSeparator(.hidden)
        } else {
            self
        }
    }
}
