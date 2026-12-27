import Foundation

/// One tile in the multi-selection preview waterfall.
///
/// This is geometry input only: no view, no file access. Keeping it a plain value lets the
/// packing rules be unit-tested without a window, which matters because a bad column
/// choice is exactly the kind of thing a screenshot at one width will not reveal.
public struct WaterfallTile: Sendable, Equatable {

    /// Images get narrower tiles; documents need a little more room for their contents.
    public enum Width: Sendable, Equatable {
        case image
        case document
    }

    public let id: String
    public let width: Width
    /// `pixelWidth / pixelHeight` for an image, or `nil` when it is not known yet.
    public let aspectRatio: CGFloat?

    public init(id: String, width: Width, aspectRatio: CGFloat? = nil) {
        self.id = id
        self.width = width
        self.aspectRatio = aspectRatio
    }
}

/// Where one tile goes. `index` ties the frame back to the item that produced it.
public struct WaterfallFrame: Sendable, Equatable {
    public let id: String
    public let index: Int
    public let x: CGFloat
    public let y: CGFloat
    public let width: CGFloat
    public let height: CGFloat
}

public struct WaterfallResult: Sendable, Equatable {
    public let frames: [WaterfallFrame]
    public let height: CGFloat
    public let columnCount: Int
}

/// Packs mixed-width tiles into staggered columns (a waterfall / masonry layout).
///
/// The pane is divided into fine tracks. An image takes 3 tracks, a document 4, so a
/// document is about a third wider without ever overlapping its neighbour. Each tile is
/// dropped onto the *lowest* contiguous run of tracks it fits, which is what produces the
/// staggered bottom edge instead of the equal-height rows of a plain grid.
///
/// All sizes are points; the view just draws the returned frames.
public enum WaterfallLayout {

    public static let spacing: CGFloat = 10
    public static let imageTracks = 3
    public static let documentTracks = 4

    /// Roughly the narrowest image tile worth showing, used to pick the column count.
    public static let targetImageWidth: CGFloat = 180
    public static let maxColumns = 4

    public static let documentHeight: CGFloat = 200
    public static let minTileHeight: CGFloat = 120
    public static let maxTileHeight: CGFloat = 320

    public static func place(_ tiles: [WaterfallTile], in width: CGFloat) -> WaterfallResult {
        guard width > 0, !tiles.isEmpty else {
            return WaterfallResult(frames: [], height: 0, columnCount: 0)
        }

        let columns = min(
            maxColumns,
            max(1, Int((width + spacing) / (targetImageWidth + spacing)))
        )
        // Three tracks per image column, but never fewer than a document's span.
        let trackCount = max(documentTracks, columns * imageTracks)
        let trackWidth = (width - spacing * CGFloat(trackCount - 1)) / CGFloat(trackCount)
        guard trackWidth > 0 else {
            return WaterfallResult(frames: [], height: 0, columnCount: columns)
        }

        // Bottom of the stack in each track, already including the gap below the last tile.
        var bottoms = [CGFloat](repeating: 0, count: trackCount)
        var frames: [WaterfallFrame] = []
        frames.reserveCapacity(tiles.count)

        for (index, tile) in tiles.enumerated() {
            // With a single column there is no neighbour to share the row with, so an
            // image should use the full width instead of leaving a quarter-column gap.
            let wanted = tile.width == .image
                ? (columns == 1 ? trackCount : imageTracks)
                : documentTracks
            let span = min(trackCount, wanted)
            guard let start = lowestRun(for: span, in: bottoms) else { continue }

            let y = bottoms[start..<start + span].max() ?? 0
            let x = CGFloat(start) * (trackWidth + spacing)
            let tileWidth = CGFloat(span) * trackWidth + CGFloat(span - 1) * spacing
            let tileHeight: CGFloat
            switch tile.width {
            case .image:
                let ratio = tile.aspectRatio.flatMap { $0 > 0 ? $0 : nil } ?? 1.0
                tileHeight = min(max(tileWidth / ratio, minTileHeight), maxTileHeight)
            case .document:
                tileHeight = documentHeight
            }

            frames.append(
                WaterfallFrame(
                    id: tile.id,
                    index: index,
                    x: x,
                    y: y,
                    width: tileWidth,
                    height: tileHeight
                )
            )

            let next = y + tileHeight + spacing
            for track in start..<start + span { bottoms[track] = next }
        }

        return WaterfallResult(
            frames: frames,
            height: max(0, (bottoms.max() ?? spacing) - spacing),
            columnCount: columns
        )
    }

    /// Leftmost of the runs whose highest bottom is smallest.
    private static func lowestRun(for span: Int, in bottoms: [CGFloat]) -> Int? {
        guard span > 0, span <= bottoms.count else { return nil }
        var best = 0
        var bestBottom = CGFloat.greatestFiniteMagnitude
        for start in 0...(bottoms.count - span) {
            let bottom = bottoms[start..<start + span].max() ?? 0
            if bottom < bestBottom {
                best = start
                bestBottom = bottom
            }
        }
        return best
    }
}
