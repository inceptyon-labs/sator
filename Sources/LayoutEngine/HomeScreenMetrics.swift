import Foundation

/// The Home Screen grid as SpringBoard reports it (getHomeScreenIconMetrics), in points.
public struct HomeScreenMetrics: Sendable, Hashable {
    public var columns = 4
    public var rows = 6
    public var dockCount = 4
    public var folderColumns = 3
    public var folderRows = 3
    public var maxPages = 15
    public var folderMaxPages = 15
    public var screenWidth = 440.0
    public var screenHeight = 956.0
    public var iconSize = 80.0

    /// An iPhone's grid, for layouts whose device never reported one.
    public static let phone = HomeScreenMetrics()

    /// A 12.9-inch iPad's grid, for drawing an iPad that hasn't reported its own.
    public static let pad = {
        var metrics = HomeScreenMetrics()
        (metrics.screenWidth, metrics.screenHeight, metrics.iconSize) = (1024, 1366, 68)
        (metrics.folderColumns, metrics.folderRows, metrics.dockCount) = (4, 4, 26)
        return metrics
    }()

    public init() {}

    /// No iPhone's screen is this wide.
    public var isPad: Bool { min(screenWidth, screenHeight) >= 600 }

    /// On an iPad, a small widget's side and the distance from one cell to the next, which is
    /// how much wider a medium widget is. From the widget sizes in Apple's Human Interface
    /// Guidelines; a 12.9-inch iPad's own picture of its Home Screen matches them.
    public var padCell: (widget: Double, pitch: Double) {
        switch (screenWidth, screenHeight) {
        case (768, 1024), (744, 1133): (120, 140)
        case (810, 1080): (124, 148)
        case (820, 1180), (834, 1194): (136, 164)
        case (834, 1112): (132, 156)
        case (954, 1373), (970, 1389): (162, 188)
        case (1192, 1590): (188, 224)
        default: (screenWidth * 160 / 1024, screenWidth * 196 / 1024)
        }
    }

    /// How many items fit on one folder page.
    public var folderPageSize: Int { folderColumns * folderRows }

    /// Missing or invalid values keep the iPhone defaults.
    public init(_ value: PlistValue) {
        func count(_ key: String) -> Int? { value[key]?.int.flatMap { $0 > 0 ? Int($0) : nil } }
        func points(_ key: String) -> Double? { value[key]?.double.flatMap { $0 > 0 ? $0 : nil } }
        columns = count("homeScreenIconColumns") ?? columns
        rows = count("homeScreenIconRows") ?? rows
        dockCount = count("homeScreenIconDockMaxCount") ?? dockCount
        folderColumns = count("homeScreenIconFolderColumns") ?? folderColumns
        folderRows = count("homeScreenIconFolderRows") ?? folderRows
        maxPages = count("homeScreenIconMaxPages") ?? maxPages
        folderMaxPages = count("homeScreenIconFolderMaxPages") ?? folderMaxPages
        screenWidth = points("homeScreenWidth") ?? screenWidth
        screenHeight = points("homeScreenHeight") ?? screenHeight
        iconSize = points("homeScreenIconWidth") ?? iconSize
        if isPad {
            // Upright, as pages are drawn.
            (screenWidth, screenHeight) = (min(screenWidth, screenHeight), max(screenWidth, screenHeight))
            // An iPad reports the 5 columns of its grid from before widgets. Upright, it has 4 now.
            columns = 4
        }
    }
}
