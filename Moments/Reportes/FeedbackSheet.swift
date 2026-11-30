import SwiftUI
import FirebaseAuth
import FirebaseFirestore

/// Tipos de comentario que el usuario puede enviar al equipo desde Ajustes.
enum FeedbackCategory: String, CaseIterable, Identifiable {
    case bug, idea, safety, other

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .bug: return "ladybug"
        case .idea: return "lightbulb"
        case .safety: return "shield"
        case .other: return "bubble.left"
        }
    }

    var title: String {
        NSLocalizedString("feedback.type.\(rawValue).title", comment: "Feedback category title")
    }

    var subtitle: String {
        NSLocalizedString("feedback.type.\(rawValue).subtitle", comment: "Feedback category subtitle")
    }
}

/// Hoja de «Enviar comentarios»: se rellena y se envía sin salir de la app (colección `feedback`).
struct FeedbackSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var category: FeedbackCategory?
    @State private var message = ""
    @State private var isSubmitting = false
    @State private var sent = false
    @State private var failed = false

    private static let maxLength = 4000

    private var primaryText: Color { colorScheme == .dark ? .white : .black.opacity(0.9) }
    private var secondaryText: Color { colorScheme == .dark ? .white.opacity(0.64) : .black.opacity(0.58) }
    private var canSend: Bool {
        category != nil && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            NativeReportSheetHeader(title: NSLocalizedString("feedback.title", comment: "Send feedback"),
                                    onBack: { dismiss() })

            if sent {
                successView
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(NSLocalizedString("feedback.subtitle", comment: "Feedback sheet subtitle"))
                            .font(.system(size: legacyPoppinsSize(15)))
                            .foregroundStyle(secondaryText)
                            .padding(.horizontal, 20)

                        NativeReportOptionsSection {
                            ForEach(Array(FeedbackCategory.allCases.enumerated()), id: \.element) { index, option in
                                NativeReportOptionRow(
                                    icon: option.icon,
                                    title: option.title,
                                    subtitle: option.subtitle,
                                    isSelected: category == option,
                                    showsChevron: category != option
                                ) {
                                    withAnimation(.easeInOut(duration: 0.2)) { category = option }
                                }
                                if index < FeedbackCategory.allCases.count - 1 {
                                    NativeReportDivider()
                                }
                            }
                        }

                        if category != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                NativeReportDetailsSection(
                                    title: NSLocalizedString("feedback.message.title", comment: "Your message"),
                                    placeholder: NSLocalizedString("feedback.message.placeholder", comment: "Feedback placeholder"),
                                    text: $message
                                )
                                if failed {
                                    Text(NSLocalizedString("feedback.error", comment: "Feedback send error"))
                                        .font(.system(size: legacyPoppinsSize(13)))
                                        .foregroundStyle(.red)
                                }
                            }
                            .padding(.horizontal, 20)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 120)
                }
                .onChange(of: message) { _, newValue in
                    failed = false
                    if newValue.count > Self.maxLength { message = String(newValue.prefix(Self.maxLength)) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if canSend {
                        NativeReportSubmitBar(
                            isSubmitting: isSubmitting,
                            title: NSLocalizedString("feedback.send", comment: "Send feedback button"),
                            action: submit
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var successView: some View {
        VStack(spacing: 20) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.1))
                    .frame(width: 100, height: 100)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 50))
                    .foregroundStyle(.green)
            }
            VStack(spacing: 8) {
                Text(NSLocalizedString("feedback.success.title", comment: "Feedback sent title"))
                    .font(.system(size: legacyPoppinsSize(20), weight: .semibold))
                    .foregroundStyle(primaryText)
                Text(NSLocalizedString("feedback.success.message", comment: "Feedback sent message"))
                    .font(.system(size: legacyPoppinsSize(15)))
                    .foregroundStyle(secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 40)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { dismiss() }
        }
    }

    private func submit() {
        guard let category, let uid = Auth.auth().currentUser?.uid, !isSubmitting else { return }
        isSubmitting = true
        failed = false

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var systemInfo = utsname()
        uname(&systemInfo)
        let model = withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }

        let data: [String: Any] = [
            "userId": uid,
            "category": category.rawValue,
            "message": message.trimmingCharacters(in: .whitespacesAndNewlines),
            "platform": "ios",
            "appVersion": "\(version) (\(build))",
            "osVersion": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "device": model,
            "locale": Locale.current.identifier,
            "status": "new",
            "priority": category == .safety ? "high" : "normal",
            "createdAt": FieldValue.serverTimestamp(),
        ]

        Task {
            do {
                _ = try await Firestore.firestore().collection("feedback").addDocument(data: data)
                await MainActor.run {
                    isSubmitting = false
                    withAnimation { sent = true }
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    failed = true
                }
            }
        }
    }
}
