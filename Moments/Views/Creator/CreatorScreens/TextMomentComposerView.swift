import FirebaseAuth
import FirebaseFirestore
import SwiftUI

/// Pantalla para escribir un momento de texto: fuente, color y si va oculto.
struct TextMomentComposerView: View {
    @Binding var draft: TextMomentDraft
    @Binding var showCreatorView: Bool
    @Binding var isModeBarHidden: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isEditing = true
    @FocusState private var isFocused: Bool

    @State private var audience: ContentAudience = .everyone
    @State private var selectedListId: String?
    @State private var selectedListName: String?
    @State private var customSelectedUsers: [String] = []
    @State private var showsAudience = false
    @State private var isPublishing = false
    @State private var publishError: String?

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
        .disabled(isPublishing)
        .task { await loadDefaultAudience() }
        .sheet(isPresented: $showsAudience) {
            AudienceSelectionView(
                selectedAudience: $audience,
                selectedListId: $selectedListId,
                selectedListName: $selectedListName,
                customSelectedUsers: $customSelectedUsers
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(.clear)
        }
        .alert(
            NSLocalizedString("common.error", comment: ""),
            isPresented: Binding(get: { publishError != nil }, set: { if !$0 { publishError = nil } })
        ) {} message: {
            Text(verbatim: publishError ?? "")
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

            audienceButton

            Spacer()

            Button(action: publish) {
                Group {
                    if isPublishing {
                        ProgressView()
                    } else {
                        Text(NSLocalizedString("comments.actions.publish", comment: "Publish"))
                            .font(.system(size: legacyPoppinsSize(15), weight: .semibold))
                    }
                }
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 16)
                .frame(minWidth: 40, minHeight: 40)
                .momentsChromeGlass(in: Capsule())
            }
            .disabled(!draft.canPublish || isPublishing)
            .opacity(draft.canPublish ? 1 : 0.45)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private var audienceButton: some View {
        Button { showsAudience = true } label: {
            HStack(spacing: 6) {
                AudienceIconView(audience: audience, size: 16, colorScheme: colorScheme)
                Text(verbatim: selectedListName.flatMap { audience == .customList ? $0 : nil } ?? audience.title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            if remaining < 60 {
                Text(verbatim: "\(remaining)")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(remaining < 0 ? Color.red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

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

    // MARK: - Publicar

    private func publish() {
        guard draft.canPublish, !isPublishing, let userId = Auth.auth().currentUser?.uid else { return }
        isFocused = false
        // Sin conexión la escritura se quedaría esperando sin avisar.
        guard NetworkMonitor.shared.isConnected else {
            HapticManager.shared.notification(.error)
            publishError = NSLocalizedString("auth.error.network", comment: "")
            return
        }
        isPublishing = true

        let setting: CaptionAndDetailsView.AudienceSetting
        switch audience {
        case .everyone: setting = .everyone
        case .mutuals: setting = .mutuals
        case .bestFriends: setting = .bestFriends
        case .custom, .customList: setting = .custom
        case .onlyMe: setting = .onlyMe
        }

        FirestoreService.shared.createMomentWithVisibility(
            userId: userId,
            content: "",
            mediaItems: [],
            audienceSetting: setting,
            selectedListId: audience == .customList ? selectedListId : nil,
            customViewers: audience == .custom ? customSelectedUsers : nil,
            aspectRatio: "1:1",
            textMoment: draft.content
        ) { _, error in
            Task { @MainActor in
                isPublishing = false
                if let error {
                    HapticManager.shared.notification(.error)
                    publishError = error.localizedDescription
                    return
                }
                HapticManager.shared.notification(.success)
                draft = TextMomentDraft()
                NotificationCenter.default.post(name: NSNotification.Name("ReturnToFeedAfterMomentPublish"), object: nil)
                showCreatorView = false
            }
        }
    }

    /// Misma audiencia por defecto que los momentos con foto.
    private func loadDefaultAudience() async {
        guard let userId = Auth.auth().currentUser?.uid,
              let data = try? await Firestore.firestore().collection("users").document(userId).getDocument().data(),
              let settings = data["contentVisibilitySettings"] as? [String: Any],
              let rawValue = settings["postAudience"] as? String,
              let saved = ContentAudience(rawValue: rawValue) else { return }
        if saved == .custom {
            customSelectedUsers = settings["postCustomUsers"] as? [String] ?? []
        }
        if saved == .customList {
            selectedListId = settings["postCustomListId"] as? String
            selectedListName = settings["postCustomListName"] as? String
        }
        audience = saved
    }
}
