import SwiftUI

/// The "there is nothing here" screen.
///
/// ContentUnavailableView is macOS 14+, and the app runs on macOS 12, so the empty
/// state is drawn here instead: the same three parts the system draws — a symbol, a
/// title and a line of explanation — in the same quiet arrangement.
struct EmptyStateView: View {

    let title: String
    let systemImage: String
    var description: String?

    init(_ title: String, systemImage: String, description: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            if let description {
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
