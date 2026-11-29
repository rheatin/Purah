import Foundation

public struct PurahThemeTypography: Codable, Equatable, Hashable, Sendable {
    public var displayFontFamily: String?
    public var bodyFontFamily: String?
    public var monoFontFamily: String?
    public var cjkFontFamily: String?
    public var titleTracking: Double
    public var labelTracking: Double
    public var uppercaseSectionLabels: Bool

    public static let `default` = PurahThemeTypography(
        displayFontFamily: nil,
        bodyFontFamily: nil,
        monoFontFamily: nil,
        cjkFontFamily: nil,
        titleTracking: 0.0,
        labelTracking: 0.2,
        uppercaseSectionLabels: false
    )

    private enum CodingKeys: String, CodingKey {
        case displayFontFamily, bodyFontFamily, monoFontFamily, cjkFontFamily
        case titleTracking, labelTracking, uppercaseSectionLabels
    }

    public init(
        displayFontFamily: String?,
        bodyFontFamily: String?,
        monoFontFamily: String?,
        cjkFontFamily: String?,
        titleTracking: Double,
        labelTracking: Double,
        uppercaseSectionLabels: Bool
    ) {
        self.displayFontFamily = displayFontFamily
        self.bodyFontFamily = bodyFontFamily
        self.monoFontFamily = monoFontFamily
        self.cjkFontFamily = cjkFontFamily
        self.titleTracking = min(4, max(-1, titleTracking))
        self.labelTracking = min(4, max(-1, labelTracking))
        self.uppercaseSectionLabels = uppercaseSectionLabels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            displayFontFamily: try container.decodeIfPresent(String.self, forKey: .displayFontFamily),
            bodyFontFamily: try container.decodeIfPresent(String.self, forKey: .bodyFontFamily),
            monoFontFamily: try container.decodeIfPresent(String.self, forKey: .monoFontFamily),
            cjkFontFamily: try container.decodeIfPresent(String.self, forKey: .cjkFontFamily),
            titleTracking: try container.decodeIfPresent(Double.self, forKey: .titleTracking) ?? 0,
            labelTracking: try container.decodeIfPresent(Double.self, forKey: .labelTracking) ?? 0.2,
            uppercaseSectionLabels: try container.decodeIfPresent(Bool.self, forKey: .uppercaseSectionLabels) ?? false
        )
    }
}
