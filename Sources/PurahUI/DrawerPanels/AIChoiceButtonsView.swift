// Sources/PurahUI/DrawerPanels/AIChoiceButtonsView.swift
import SwiftUI

/// The options an answer offered, as buttons.
///
/// The prompt has told the model to close a question with a ```choices block
/// since before there was anywhere to show them: the block was parsed into
/// `AIChatMessage.choices` and never rendered, so "which one?" arrived as prose
/// the person had to retype. A choice is then sent as a turn of its own — the
/// same path a follow-up takes — so the agent sees it as an answer rather than
/// as a request to rewrite the text above it.
struct AIChoiceButtonsView: View {
    let choices: [String]
    let accentColor: Color
    let onChoose: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(choices, id: \.self) { choice in
                    Button {
                        onChoose(choice)
                    } label: {
                        Text(choice)
                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 220)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(accentColor.opacity(0.14)))
                            .overlay(Capsule().stroke(accentColor.opacity(0.35), lineWidth: 1))
                            .foregroundColor(accentColor)
                    }
                    .buttonStyle(TactileButtonStyle())
                    .help(choice)
                    .accessibilityLabel(choice)
                }
            }
            .padding(.trailing, 14)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .focusable(false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .mask(
            HStack(spacing: 0) {
                Color.black
                LinearGradient(
                    colors: [.black, .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 18)
            }
        )
        .padding(.trailing, 4)
    }
}
