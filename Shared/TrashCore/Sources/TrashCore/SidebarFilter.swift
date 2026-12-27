import Foundation

/// The filter state behind the sidebar and the toolbar's type picker.
///
/// Kept as a plain value type with no UI in it, for two reasons:
///
/// 1. **The two sidebar sections are independent choices.** Which trash folder is shown, and
///    which file kind, are separate decisions. That used to be expressed as one
///    `List(selection:)` binding, and a `List` has only one selection — so tapping an untagged
///    row in the Type section was consumed by the list's selection machinery instead of
///    running the row's action. Putting the rule in a testable value type means the
///    behaviour is pinned by unit tests rather than by whether a click happens to land.
///
/// 2. **Choosing a location means "show everything in it".** Tapping a trash folder while a
///    kind filter is active must clear that filter. A change observer cannot express this,
///    because the location is usually already selected and tapping an unchanged selection
///    fires no change event at all.
public struct SidebarFilter: Equatable, Sendable {

    /// `nil` means "every kind".
    public var kind: TrashItemKind?
    public var locationID: String?

    public init(kind: TrashItemKind? = nil, locationID: String? = nil) {
        self.kind = kind
        self.locationID = locationID
    }

    /// A trash folder was chosen: show that folder, so any kind filter is dropped.
    ///
    /// The folder and the kind are two ways of looking at the trash, not two filters
    /// stacked on each other: choosing a folder means "show me this folder", so the
    /// by-kind view is left behind.
    public mutating func selectLocation(_ id: String) {
        locationID = id
        kind = nil
    }

    /// "All" was chosen: keep the location, drop the kind filter.
    public mutating func selectAllKinds() {
        kind = nil
    }

    public mutating func selectKind(_ kind: TrashItemKind) {
        self.kind = kind
    }

    /// Whether a row should draw as the active one.
    ///
    /// A folder row is highlighted only in the folder view; in the by-kind view the
    /// list is no longer about one folder, so no folder row claims to be the active one.
    public func isLocationSelected(_ id: String) -> Bool {
        locationID == id && kind == nil
    }

    public func isKindSelected(_ kind: TrashItemKind) -> Bool {
        self.kind == kind
    }

    /// Whether an item belongs in the list this filter describes.
    ///
    /// A kind filter looks at *every* trash folder — "show me every image" is a question
    /// about the whole trash, not about one folder in it. Without one, the list is the
    /// folder that was chosen.
    public func includes(locationID: String, itemKind: TrashItemKind) -> Bool {
        if let kind {
            return kind == itemKind
        }
        return self.locationID == locationID
    }

    public var isAllKindsSelected: Bool { kind == nil }
}
