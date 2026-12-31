import SwiftUI

/// Pantalla para escribir un momento de texto: fuente, color y si va oculto.
struct TextMomentComposerView: View {
    @Binding var draft: TextMomentDraft
    @Binding var showCreatorView: Bool
    @Binding var isModeBarHidden: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isEditing = true
    @FocusState private var isFocused: Bool

    private let fontSize: CGFloat = 28

    private var showsInk: Bool { draft.isHidden && !isEditing && !draft.trimmedText.isEmpty }
    private var tint: Color { draft.color.color(for: colorScheme) }
    private var remaining: Int { draft.characterLimit - draft.text.count }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView {
                Group {
                    if showsInk {
                        inkPreview
                    } else {
                        editor
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)

            controls
        }
        .onAppear { isEditing = !draft.isHidden || draft.trimmedText.isEmpty }
        .onDisappear { isModeBarHidden = false }
        .onChange(of: isFocused) { _, focused in
            isModeBarHidden = focused
            if !focused, draft.isHidden { isEditing = false }
        }
        .onChange(of: draft.isHidden) { _, hidden in
            HapticManager.shared.selection()
            if hidden, !draft.trimmedText.isEmpty {
                isFocused = false
                isEditing = false
            } else {
                isEditing = true
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button { showCreatorView = false } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 40, height: 40)
                    .momentsChromeGlass(in: Circle())
            }
            .accessibilityLabel(NSLocalizedString("common.close", comment: ""))

            Spacer()

            if remaining < 60 {
                Text(verbatim: "\(remaining)")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(remaining < 0 ? Color.red : .secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var editor: some View {
        TextField(
            "",
            text: $draft.text,
            prompt: Text(NSLocalizedString("textMoment.placeholder", comment: "")),
            axis: .vertical
        )
        .font(draft.font.font(size: fontSize))
        .lineSpacing(fontSize * 0.25)
        .foregroundStyle(tint)
        .tint(tint)
        .focused($isFocused)
    }

    private var inkPreview: some View {
        VStack(alignment: .leading, spacing: 26) {
            HiddenTextView(text: draft.trimmedText, fontSize: fontSize, font: draft.font, color: draft.color)

            Label(NSLocalizedString("textMoment.tryHint", comment: ""), systemImage: "hand.draw")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            isEditing = true
            Task { isFocused = true }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(TextMomentFont.allCases, id: \.self) { option in
                    Button {
                        HapticManager.shared.selection()
                        draft.font = option
                    } label: {
                        Text(verbatim: "Aa")
                            .font(option.font(size: 20))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(Color.primary.opacity(option == draft.font ? 0.12 : 0)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.accessibilityName)
                    .accessibilityAddTraits(option == draft.font ? .isSelected : [])
                }
            }

            HStack(spacing: 6) {
                ForEach(TextMomentColor.allCases, id: \.self) { option in
                    Button {
                        HapticManager.shared.selection()
                        draft.color = option
                    } label: {
                        Circle()
                            .fill(option.color(for: colorScheme))
                            .frame(width: 26, height: 26)
                            .padding(5)
                            .overlay(Circle().stroke(Color.primary.opacity(option == draft.color ? 0.85 : 0), lineWidth: 2))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.accessibilityName)
                    .accessibilityAddTraits(option == draft.color ? .isSelected : [])
                }
            }

            Toggle(isOn: $draft.isHidden) {
                Label(NSLocalizedString("textMoment.hide", comment: ""), systemImage: "eye.slash")
                    .font(.system(size: 16, weight: .semibold))
            }
            .tint(Color(hex: "7C3AED"))
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        // Hueco para la barra de modos, que se esconde al escribir.
        .padding(.bottom, isModeBarHidden ? 12 : 70)
    }
}
