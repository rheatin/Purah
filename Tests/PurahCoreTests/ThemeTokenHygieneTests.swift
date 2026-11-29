import Testing
import Foundation

@Suite("Theme Token Hygiene")
struct ThemeTokenHygieneTests {
    private static func drawerPanelSources() throws -> [String] {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PurahUI/DrawerPanels", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        let sources = try files
            .filter { $0.pathExtension == "swift" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
        try #require(!sources.isEmpty, "Expected Swift drawer panel sources under \(directory.path)")
        return sources
    }

    @Test("Drawer panels keep raw color construction below the budget")
    func testDrawerPanelRawColorBudget() throws {
        let occurrences = try Self.drawerPanelSources().reduce(0) {
            $0 + $1.components(separatedBy: "Color(hex:").count - 1
        }
        #expect(occurrences <= 76)
    }

    @Test("Drawer panels keep raw corner radius below the budget")
    func testDrawerPanelRawCornerBudget() throws {
        let occurrences = try Self.drawerPanelSources().reduce(0) {
            let rounded = $1.components(separatedBy: ".cornerRadius(").count - 1
            let initializer = $1.components(separatedBy: "cornerRadius:").count - 1
            return $0 + rounded + initializer
        }
        #expect(occurrences <= 212)
    }
}
