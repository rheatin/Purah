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
        #expect(occurrences <= 28)
    }

    @Test("Drawer panels never hardcode design: .rounded overrides")
    func testDrawerPanelZeroHardcodedRoundedDesign() throws {
        let occurrences = try Self.drawerPanelSources().reduce(0) {
            $0 + $1.components(separatedBy: "design: .rounded").count - 1
        }
        #expect(occurrences == 0)
    }

    @Test("Drawer panels route >=4pt card and control radii through theme geometry tokens")
    func testDrawerPanelZeroHardcodedControlOrCardCornerLiterals() throws {
        let regex = try NSRegularExpression(
            pattern: #"(\.cornerRadius\(|cornerRadius:\s*)(4|5|6|7|8|9|1[0-9]|2[0-9])\b"#
        )
        let matches = try Self.drawerPanelSources().reduce(0) { total, source in
            let range = NSRange(source.startIndex..<source.endIndex, in: source)
            return total + regex.numberOfMatches(in: source, range: range)
        }
        #expect(matches == 0)
    }
}
