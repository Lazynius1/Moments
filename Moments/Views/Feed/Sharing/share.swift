import Combine
import SwiftUI
import FirebaseAuth
import FirebaseFirestore
import Kingfisher
import Photos
import PhotosUI
import UIKit
import Foundation
import AVKit

private func buildMomentShareURLString(_ moment: Moment) -> String {
    guard let momentId = moment.id else {
        return "https://momentsapp.app/moment"
    }
    
    var components = URLComponents(string: "https://momentsapp.app/moment/\(momentId)")
    if !moment.authorId.isEmpty {
        components?.queryItems = [URLQueryItem(name: "a", value: moment.authorId)]
    }
    
    return components?.url?.absoluteString ?? "https://momentsapp.app/moment/\(momentId)"
}

// MARK: - ✅ Modern Share Bottom Sheet (Rediseñado)
enum ShareSheetViewState {
    case main
    case messaging
}

struct ModernShareBottomSheet: View {
    let moment: Moment
    @Binding var isPresented: Bool
    @State private var viewState: ShareSheetViewState = .main
    @State private var showStoryCreator = false
    
    var body: some View {
        ZStack {
            // Fondo transparente para cerrar
            Color.clear
                .ignoresSafeArea()
                .onTapGesture {
                    if viewState == .main {
                        withAnimation(.easeOut(duration: 0.3)) {
                            isPresented = false
                        }
                    } else {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                            viewState = .main
                        }
                    }
                }
            
            VStack {
                Spacer()
                
                ZStack {
                    if viewState == .main {
                        MainActionsView(
                            moment: moment,
                            onClose: {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    isPresented = false
                                }
                            },
                            onSendMessage: {
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                    viewState = .messaging
                                }
                            },
                            onAddToStory: { showStoryCreator = true },
                            onExternalShare: { shareExternally() }
                        )
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.95)),
                            removal: .opacity.combined(with: .scale(scale: 0.95))
                        ))
                    } else {
                        ModernShareSheet(
                            moment: moment,
                            onBack: {
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                    viewState = .main
                                }
                            },
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    isPresented = false
                                }
                            }
                        )
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        ))
                    }
                }
                .background(
                    Color.clear
                        .momentsChromeGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                )
                .shadow(color: .black.opacity(0.3), radius: 20, x: 0, y: 10)
                .padding(.horizontal, 12)
                .padding(.bottom, 20)
            }
        }
        .fullScreenCover(isPresented: $showStoryCreator) {
            AddToStoryView(moment: moment)
        }
    }
    
    private func shareExternally() {
        guard moment.id != nil else { return }
        let freshUsername = UserCacheService.shared.getCachedUser(userId: moment.authorId)?.username ?? moment.username
        let shareText = String(format: NSLocalizedString("share.moment.by", comment: ""), freshUsername)
        let shareUrl = URL(string: buildMomentShareURLString(moment))!
        
        let activityController = UIActivityViewController(
            activityItems: [shareText, shareUrl],
            applicationActivities: nil
        )
        
        if let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
           let window = windowScene.windows.first(where: { $0.isKeyWindow }),
           let presenter = topViewController(from: window.rootViewController) {
            if let popover = activityController.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(
                    x: presenter.view.bounds.midX,
                    y: presenter.view.bounds.midY,
                    width: 0,
                    height: 0
                )
                popover.permittedArrowDirections = []
            }
            presenter.present(activityController, animated: true)
        }
        
        withAnimation(.easeOut(duration: 0.3)) {
            isPresented = false
        }
    }

    private func topViewController(from root: UIViewController?) -> UIViewController? {
        if let nav = root as? UINavigationController {
            return topViewController(from: nav.visibleViewController)
        }
        if let tab = root as? UITabBarController {
            return topViewController(from: tab.selectedViewController)
        }
        if let presented = root?.presentedViewController {
            return topViewController(from: presented)
        }
        return root
    }
}


// MARK: - Main Actions View
struct MainActionsView: View {
    let moment: Moment
    let onClose: () -> Void
    let onSendMessage: () -> Void
    let onAddToStory: () -> Void
    let onExternalShare: () -> Void
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                StoryRingAvatarView(
                    userId: moment.authorId,
                    size: 44,
                    lineWidth: 2.4
                )
                .onTapGesture {
                    guard !moment.authorId.isEmpty else { return }
                    LegacyNavigationBridge.profile(userId: moment.authorId)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text("share.moment.title")
                        .font(.system(size: legacyPoppinsSize(18), weight: .semibold))
                        .foregroundStyle(.primary)
                    
                    LiveUsernameContent(userId: moment.authorId, fallbackUsername: moment.username) { username in
                        Text(String(format: NSLocalizedString("share.moment.from", comment: ""), username))
                    }
                        .font(.system(size: legacyPoppinsSize(14)))
                        .foregroundStyle(.secondary)
                }
                
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 24)
            
            // Actions
            VStack(spacing: 8) {
                ShareActionButton(
                    icon: "paperplane.fill",
                    title: NSLocalizedString("messaging.sendMessage", comment: ""),
                    subtitle: NSLocalizedString("contextMenu.shareMoment.subtitle", comment: ""),
                    iconColor: .primary,
                    isPrimary: false,
                    action: onSendMessage
                )
                
                // Una historia se monta sobre una imagen, y un texto no la tiene.
                if moment.textMoment == nil {
                    ShareActionButton(
                        icon: "plus.circle.fill",
                        title: NSLocalizedString("share.addToStory", comment: ""),
                        subtitle: NSLocalizedString("creator.story.subtitle", comment: ""),
                        iconColor: .blue,
                        usesStoryRingIcon: true,
                        isPrimary: false,
                        action: onAddToStory
                    )
                }
                
                ShareActionButton(
                    icon: AttachmentIcon.share.rawValue,
                    title: NSLocalizedString("contextMenu.copyLink", comment: ""),
                    subtitle: NSLocalizedString("contextMenu.copyLink.subtitle", comment: ""),
                    iconColor: .purple,
                    isPrimary: false,
                    action: onExternalShare
                )
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
    }
}


// MARK: - ✅ Share Action Button (Rediseñado como Context Menu)
struct ShareActionButton: View {
    let icon: String
    let title: String
    let subtitle: String
    let iconColor: Color
    var usesStoryRingIcon: Bool = false
    let isPrimary: Bool
    let action: () -> Void
    
    var body: some View {
        MomentRowButton(feedback: .menu, action: action) {
            HStack(spacing: 16) {
                Group {
                    if usesStoryRingIcon {
                        StoryAddGlyph(size: 24)
                    } else if let customIcon = AttachmentIcon(rawValue: icon) {
                        AttachmentIconView(icon: customIcon, preset: .shareSheetRow, tintColor: .primary)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 28)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: legacyPoppinsSize(16), weight: .semibold))
                        .foregroundStyle(.primary)
                    
                    Text(subtitle)
                        .font(.system(size: legacyPoppinsSize(13)))
                        .foregroundStyle(.secondary)
                }
                
                Spacer()
                
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
    }
}

private struct StoryAddGlyph: View {
    let size: CGFloat
    private let lineWidth: CGFloat = 2.1
    private let gapAngle: Double = 16
    private let privacyService = PrivacyService()

    @State private var snapshot = StoryRingSnapshot(
        hasStory: false,
        hasUnseenStory: false,
        storyCount: 0,
        storyViewedStatus: [],
        storyAudiences: []
    )

    private var displayedSegmentCount: Int {
        max(snapshot.storyCount + 1, 1)
    }

    var body: some View {
        ZStack {
            if displayedSegmentCount == 1 {
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [Color.blue, Color.purple, Color.pink],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
            } else {
                ForEach(0..<displayedSegmentCount, id: \.self) { index in
                    StoryAddGlyphSegment(
                        index: index,
                        totalSegments: displayedSegmentCount,
                        gapAngle: gapAngle,
                        lineWidth: lineWidth
                    )
                }
            }

            Circle()
                .fill(Color(.systemBackground).opacity(0.9))
                .frame(width: size * 0.44, height: size * 0.44)

            Image(systemName: "plus")
                .font(.system(size: size * 0.34, weight: .bold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.blue, Color.purple, Color.pink],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(-90))
        .onAppear {
            resolveOwnStorySnapshot()
        }
    }

    private func resolveOwnStorySnapshot() {
        guard let currentUserId = Auth.auth().currentUser?.uid, !currentUserId.isEmpty else {
            snapshot = StoryRingSnapshot(
                hasStory: false,
                hasUnseenStory: false,
                storyCount: 0,
                storyViewedStatus: [],
                storyAudiences: []
            )
            return
        }

        StoryRingResolverService.shared.resolve(
            viewerId: currentUserId,
            authorId: currentUserId,
            privacyService: privacyService
        ) { resolvedSnapshot in
            self.snapshot = resolvedSnapshot
        }
    }
}

private struct StoryAddGlyphSegment: View {
    let index: Int
    let totalSegments: Int
    let gapAngle: Double
    let lineWidth: CGFloat

    private var startTrim: CGFloat {
        let segmentAngle = 360.0 / Double(totalSegments)
        return CGFloat((Double(index) * segmentAngle + gapAngle / 2) / 360.0)
    }

    private var endTrim: CGFloat {
        let segmentAngle = 360.0 / Double(totalSegments)
        let visibleAngle = max(segmentAngle - gapAngle, 1)
        return CGFloat((Double(index) * segmentAngle + gapAngle / 2 + visibleAngle) / 360.0)
    }

    var body: some View {
        Circle()
            .trim(from: startTrim, to: endTrim)
            .stroke(
                LinearGradient(
                    colors: [Color.blue, Color.purple, Color.pink],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )
    }
}

// MARK: - Picker de destinatarios reutilizable (share / reenviar)

struct ShareRecipientsPickerSheet: View {
    let titleKey: String
    var subtitle: String? = nil
    var showsBackButton: Bool = true
    var onBack: (() -> Void)? = nil
    var flexibleListHeight: Bool = false
    let onDismiss: () -> Void
    let onSend: (Set<String>, [Conversation]) -> Void

    @State private var searchText = ""
    @State private var selectedUsers: Set<String> = []
    @State private var conversations: [Conversation] = []
    @State private var globalSearchResults: [AppUser] = []
    @State private var isLoading = true
    @State private var isSearchingGlobal = false
    @State private var activeFilter: ShareRecipientsFilter = .none

    @StateObject private var chatService = ChatService.shared

    enum ShareRecipientsFilter {
        case none, favorites, recents
    }

    private var filteredConversations: [Conversation] {
        var base = conversations
        switch activeFilter {
        case .favorites:
            base = conversations.filter { $0.isPinned == true }
        case .recents, .none:
            break
        }
        if searchText.isEmpty { return base }
        return base.filter {
            $0.otherParticipantUsername?.localizedCaseInsensitiveContains(searchText) ?? false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                recipientsListContent
            }
            .momentsSheetScrollHeader(maximumContentHeight: flexibleListHeight ? nil : 350) {
                recipientsHeader
            }

            SendActionBottomBar(
                selectedCount: selectedUsers.count,
                onSend: {
                    onSend(selectedUsers, conversations)
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: flexibleListHeight ? .infinity : nil, alignment: .top)
        .onAppear(perform: loadConversations)
        .onReceive(GroupInboxMerge.published.receive(on: DispatchQueue.main)) { value in
            guard let value, value.userId == Auth.auth().currentUser?.uid else { return }
            conversations = value.conversations
            isLoading = false
        }
    }

    private var recipientsHeader: some View {
        VStack(spacing: 0) {
            header

            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 16))

                TextField(NSLocalizedString("share.search.placeholder", comment: ""), text: $searchText)
                    .foregroundStyle(.primary)
                    .font(.system(size: legacyPoppinsSize(16)))
                    .textFieldStyle(PlainTextFieldStyle())
                    .autocorrectionDisabled()
                    .onChange(of: searchText) { _, newValue in
                        performGlobalSearch(query: newValue)
                    }
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .momentsChromeGlass(in: Capsule(), interactive: true)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    FilterChip(
                        icon: "star.fill",
                        title: NSLocalizedString("share.favorites", comment: ""),
                        color: Color.shareAccent,
                        isSelected: activeFilter == .favorites
                    ) {
                        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
                            activeFilter = activeFilter == .favorites ? .none : .favorites
                        }
                    }

                    FilterChip(
                        icon: "clock.fill",
                        title: NSLocalizedString("share.recents", comment: ""),
                        color: .blue,
                        isSelected: activeFilter == .recents
                    ) {
                        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
                            activeFilter = activeFilter == .recents ? .none : .recents
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 16)

        }
    }

    @ViewBuilder
    private var recipientsListContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            if isLoading {
                PeopleSkeletonGrid()
            } else {
                if !filteredConversations.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 104), spacing: 12)], spacing: 16) {
                        ForEach(Array(filteredConversations.enumerated()), id: \.element.otherParticipantId) { index, conversation in
                            PersonCell(
                                conversation: conversation,
                                isSelected: selectedUsers.contains(conversation.otherParticipantId),
                                animationDelay: Double(index) * 0.05,
                                onTap: { toggleUserSelection(conversation.otherParticipantId) }
                            )
                        }
                    }
                }

                if !globalSearchResults.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("share.search.globalResults")
                            .font(.system(size: legacyPoppinsSize(14), weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 104), spacing: 12)], spacing: 16) {
                            ForEach(globalSearchResults) { user in
                                GlobalUserCell(
                                    user: user,
                                    isSelected: selectedUsers.contains(user.id),
                                    onTap: { toggleUserSelection(user.id) }
                                )
                            }
                        }
                    }
                }

                if filteredConversations.isEmpty && globalSearchResults.isEmpty && !searchText.isEmpty {
                    EmptySearchState()
                }

                if filteredConversations.isEmpty && searchText.isEmpty && activeFilter == .favorites {
                    VStack(spacing: 12) {
                        Image(systemName: "star.slash")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("share.favorites.empty")
                            .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 12) {
            if showsBackButton, let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.white.opacity(0.1)))
                }
            } else {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.white.opacity(0.1)))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(titleKey))
                    .font(.system(size: legacyPoppinsSize(18), weight: .semibold))
                    .foregroundStyle(.primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: legacyPoppinsSize(14)))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 20)
    }

    private func loadConversations() {
        guard let currentUserId = Auth.auth().currentUser?.uid else { return }
        chatService.fetchConversations(for: currentUserId) { result in
            DispatchQueue.main.async {
                if case .success(let fetched) = result {
                    withAnimation(.easeInOut) {
                        self.conversations = fetched
                        self.isLoading = false
                    }
                }
            }
        }
    }

    private func performGlobalSearch(query: String) {
        guard query.count >= 3 else {
            globalSearchResults = []
            return
        }

        isSearchingGlobal = true
        FirestoreService.shared.searchUsers(query: query) { result in
            DispatchQueue.main.async {
                isSearchingGlobal = false
                if case .success(let users) = result {
                    let localIds = Set(conversations.map(\.otherParticipantId))
                    globalSearchResults = users.filter { !localIds.contains($0.id) }
                }
            }
        }
    }

    private func toggleUserSelection(_ userId: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            if selectedUsers.contains(userId) {
                selectedUsers.remove(userId)
            } else {
                selectedUsers.insert(userId)
            }
        }
        HapticManager.shared.lightImpact()
    }
}

private extension View {
    @ViewBuilder
    func applyRecipientsListHeight(flexible: Bool) -> some View {
        if flexible {
            frame(maxHeight: .infinity)
        } else {
            frame(maxHeight: 350)
        }
    }
}

// MARK: - ✅ Modern Share Sheet (Overlay Style)
struct ModernShareSheet: View {
    let moment: Moment
    let onBack: () -> Void
    let onDismiss: () -> Void

    @StateObject private var chatService = ChatService.shared
    @State private var isSending = false
    @State private var deliveryFeedback: String?
    @State private var dismissAfterFeedback = false
    @State private var showSuccessFeedback = false

    var body: some View {
        ShareRecipientsPickerSheet(
            titleKey: "share.sendTo",
            subtitle: String(
                format: NSLocalizedString("share.moment.by", comment: ""),
                UserCacheService.shared.getCachedUser(userId: moment.authorId)?.username ?? moment.username
            ),
            showsBackButton: true,
            onBack: onBack,
            onDismiss: onDismiss,
            onSend: sendToSelectedUsers
        )
        .alert(
            NSLocalizedString("common.error", comment: ""),
            isPresented: Binding(
                get: { deliveryFeedback != nil },
                set: { if !$0 { deliveryFeedback = nil } }
            )
        ) {
            Button(NSLocalizedString("common.ok", comment: ""), role: .cancel) {
                deliveryFeedback = nil
                if dismissAfterFeedback { onDismiss() }
                dismissAfterFeedback = false
            }
        } message: {
            Text(deliveryFeedback ?? "")
        }
        .alert(
            NSLocalizedString("share.send.success.title", comment: ""),
            isPresented: $showSuccessFeedback
        ) {
            Button(NSLocalizedString("common.ok", comment: ""), role: .cancel) {
                onDismiss()
            }
        } message: {
            Text(NSLocalizedString("share.send.success.message", comment: ""))
        }
    }

    private func sendToSelectedUsers(selectedUsers: Set<String>, conversations: [Conversation]) {
        guard let currentUserId = Auth.auth().currentUser?.uid,
              moment.id != nil,
              !isSending else { return }

        let recipientIds = selectedUsers.sorted()
        guard !recipientIds.isEmpty else { return }
        isSending = true

        let freshUsername = UserCacheService.shared.getCachedUser(userId: moment.authorId)?.username ?? moment.username
        let shareText = String(format: NSLocalizedString("share.moment.by", comment: ""), freshUsername)
        let momentUrl = buildMomentShareURLString(moment)

        Task { @MainActor in
            let coordinator = MessageRequestService()
            var results: [DirectRecipientSendResult] = []
            for userId in recipientIds {
                guard !userId.isEmpty else {
                    results.append(.init(id: userId, outcome: .denied, errorDescription: nil))
                    continue
                }
                do {
                    let context = MessageRequestInteractionContext(
                        kind: .shareMoment,
                        sharedContentId: moment.id,
                        sharedContentOwnerId: moment.authorId
                    )
                    let route = try await coordinator.resolveRoute(to: userId, interaction: context)
                    switch route {
                    case .conversation(let conversationId):
                        try await sendSharedMoment(
                            conversationId: conversationId,
                            senderId: currentUserId,
                            shareText: shareText,
                            momentUrl: momentUrl
                        )
                        results.append(.init(id: userId, outcome: .conversation, errorDescription: nil))
                    case .conversationDraft(let threadId):
                        let conversationId = try await coordinator.activateConversationDraft(
                            to: userId,
                            threadId: threadId
                        )
                        try await sendSharedMoment(
                            conversationId: conversationId,
                            senderId: currentUserId,
                            shareText: shareText,
                            momentUrl: momentUrl
                        )
                        results.append(.init(id: userId, outcome: .conversation, errorDescription: nil))
                    case .outgoingRequest:
                        _ = try await coordinator.appendRequestMessage(
                            to: userId,
                            text: shareText,
                            messageType: .sharedMoment,
                            interaction: context
                        )
                        results.append(.init(id: userId, outcome: .request, errorDescription: nil))
                    case .incomingRequest(let threadId, _):
                        let accepted = try await coordinator.acceptIncomingThread(threadId: threadId)
                        try await sendSharedMoment(
                            conversationId: accepted.conversationId,
                            senderId: currentUserId,
                            shareText: shareText,
                            momentUrl: momentUrl
                        )
                        results.append(.init(id: userId, outcome: .conversation, errorDescription: nil))
                    }
                } catch {
                    results.append(.init(
                        id: userId,
                        outcome: (error as NSError).code == 403 ? .denied : .failed,
                        errorDescription: error.localizedDescription
                    ))
                }
            }
            isSending = false
            let failures = results.filter { $0.outcome == .failed || $0.outcome == .denied }
            if !results.isEmpty, failures.isEmpty {
                HapticManager.shared.success()
                showSuccessFeedback = true
                return
            }

            HapticManager.shared.error()
            if results.count == 1, let message = failures.first?.errorDescription, !message.isEmpty {
                deliveryFeedback = message
            } else {
                deliveryFeedback = String(
                    format: NSLocalizedString("messaging.forward.partialFailure", comment: ""),
                    failures.count,
                    results.count
                )
            }
            dismissAfterFeedback = failures.count < results.count
        }
    }

    private func sendSharedMoment(
        conversationId: String,
        senderId: String,
        shareText: String,
        momentUrl: String
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            chatService.sendSharedMomentMessage(
                conversationId: conversationId,
                senderId: senderId,
                moment: moment,
                shareText: shareText,
                momentUrl: momentUrl
            ) { result in
                continuation.resume(with: result.map { _ in () })
            }
        }
    }
}



// MARK: - ✅ Quick Action Button (Rediseñado)
struct QuickActionButton: View {
    let icon: String
    let title: String
    let iconColor: Color
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        VStack(spacing: 10) {
            Button(action: action) {
                ZStack {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 64, height: 64)
                        .overlay(
                            Circle()
                                .stroke(
                                    isSelected ?
                                    iconColor.opacity(0.6) :
                                    Color.white.opacity(0.1),
                                    lineWidth: isSelected ? 2 : 1
                                )
                        )
                        .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
                    
                    Image(systemName: icon)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(iconColor)
                }
            }
            
            Text(title)
                .font(.system(size: legacyPoppinsSize(12), weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .lineLimit(1)
        }
        .frame(width: 80)
    }
}

// MARK: - ✅ Person Cell (Mejorado)
struct PersonCell: View {
    let conversation: Conversation
    let isSelected: Bool
    let animationDelay: Double
    let onTap: () -> Void
    
    @State private var isVisible = false
    @State private var isPressed = false
    
    var body: some View {
        VStack(spacing: 10) {
            Button(action: onTap) {
                ZStack {
                    // ✅ Profile image mejorada
                    if let profileImagePath = conversation.otherParticipantProfileImagePath,
                       let url = URL(string: profileImagePath) {
                        KFImage(url)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 68, height: 68)
                            .clipShape(Circle())
                            .overlay(
                                Circle()
                                    .stroke(
                                        isSelected ?
                                        LinearGradient(
                                            colors: [Color.shareAccent, Color.shareAccent.opacity(0.7)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ) :
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.1)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: isSelected ? 3 : 1
                                    )
                            )
                            .shadow(
                                color: isSelected ? Color.shareAccent.opacity(0.3) : Color.black.opacity(0.2),
                                radius: isSelected ? 8 : 4,
                                x: 0,
                                y: isSelected ? 4 : 2
                            )
                    } else {
                        Circle()
                            .fill(.ultraThinMaterial)
                            .frame(width: 68, height: 68)
                            .overlay(
                                Image(systemName: "person.fill")
                                    .font(.system(size: 28))
                                    .foregroundStyle(.white.opacity(0.6))
                            )
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
                            )
                    }
                    
                    // ✅ Checkmark animado mejorado
                    if isSelected {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.shareAccent, Color.shareAccent.opacity(0.8)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 24, height: 24)
                            .overlay(
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Color.shareOnAccent)
                            )
                            .shadow(color: Color.shareAccent.opacity(0.4), radius: 4, x: 0, y: 2)
                            .offset(x: 24, y: -24)
                            .scaleEffect(isSelected ? 1.0 : 0.1)
                            .animation(MotionPolicy.animation(MotionPolicy.Spring.delight, value: isSelected), value: isSelected)
                    }
                }
            }
            .scaleEffect(isPressed ? 0.95 : 1.0)
            .accessibilityLabel(Text(conversation.otherParticipantUsername ?? NSLocalizedString("nova.user", comment: "Default user name")))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .onLongPressGesture(minimumDuration: 0, maximumDistance: .infinity, perform: {}, onPressingChanged: { pressing in
                withAnimation(.easeInOut(duration: 0.1)) {
                    isPressed = pressing
                }
            })
            
            Text(conversation.otherParticipantUsername ?? "Usuario")
                .font(.system(size: legacyPoppinsSize(12), weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .scaleEffect(isVisible ? 1.0 : 0.8)
        .opacity(isVisible ? 1.0 : 0)
        .animation(
            .spring(response: 0.6, dampingFraction: 0.8)
            .delay(animationDelay),
            value: isVisible
        )
        .onAppear {
            isVisible = true
        }
    }
}

// MARK: - ✅ Person Skeleton Cell (Loading)
struct PersonSkeletonCell: View {
    @State private var isAnimating = false
    
    var body: some View {
        VStack(spacing: 10) {
            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: 68, height: 68)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
                .shimmer(isAnimating: isAnimating)
            
            RoundedRectangle(cornerRadius: 6)
                .fill(.ultraThinMaterial)
                .frame(width: 60, height: 12)
                .shimmer(isAnimating: isAnimating)
        }
        .onAppear {
            isAnimating = true
        }
    }
}
// MARK: - ✅ Empty State View
struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    
    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.shareAccent.opacity(0.2), Color.clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 60
                        )
                    )
                    .frame(width: 120, height: 120)
                
                Image(systemName: icon)
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(Color.shareAccent)
            }
            
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: legacyPoppinsSize(18), weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                
                Text(subtitle)
                    .font(.system(size: legacyPoppinsSize(14)))
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 40)
    }
}


// MARK: - ✅ Supporting Views (Mantener las existentes)

// MARK: - Add to Story View
struct AddToStoryView: View {
    let moment: Moment
    @Environment(\.dismiss) var dismiss
    @State private var showCreatorView = false
    @State private var createdSticker: StickerItem?
    @State private var backgroundMedia: [CreatorMedia]? = nil
    @State private var isPreparing = true
    @State private var errorMessage: String?
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            VStack(spacing: 20) {
                if let error = errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(.yellow)
                    
                    Text(error)
                        .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    
                    Button("share.cancel") {
                        dismiss()
                    }
                    .padding()
                    .background(Color.white.opacity(0.1))
                    .clipShape(Capsule())
                } else {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.5)
                    
                    Text("share.preparing") // Assume this exists or add to Localizable
                        .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
        .fullScreenCover(isPresented: $showCreatorView, onDismiss: { dismiss() }) {
            if let sticker = createdSticker {
                CreatorView(
                    isCreatingStory: .constant(true),
                    showCreatorView: $showCreatorView,
                    initialSticker: sticker,
                    initialMedia: backgroundMedia,
                    openInStoryMode: false
                )
                .id(sticker.id) // ✅ Force recreation when sticker changes
            } else {
                Color.black.ignoresSafeArea()
                    .onAppear {
                        print("❌ CreatorView presented but createdSticker is nil")
                    }
            }
        }
        .onAppear {
            preFetchAndRender()
        }
    }
    
    private func preFetchAndRender() {
        guard let imageUrlString = moment.storyShareImageURLString,
              let contentUrl = URL(string: imageUrlString) else {
            errorMessage = NSLocalizedString("errors.momentImageUnavailable", comment: "Moment image unavailable")
            return
        }
        
        // 1. Obtener la ruta de la foto de perfil desde Firestore
        let db = Firestore.firestore()
        db.collection("users").document(moment.authorId).getDocument { snapshot, error in
            if let error = error {
                print("❌ Error fetching profile path: \(error.localizedDescription)")
                // Continuamos aunque falle la de perfil, usará placeholder
                renderSticker(
                    contentURL: contentUrl,
                    profileURL: URL(string: moment.profileImagePath ?? ""),
                    resolvedProfilePath: moment.profileImagePath
                )
                return
            }

            let resolvedProfilePath = (snapshot?.data()?["profileImagePath"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 }
                ?? moment.profileImagePath
            renderSticker(
                contentURL: contentUrl,
                profileURL: resolvedProfilePath.flatMap(URL.init(string:)),
                resolvedProfilePath: resolvedProfilePath
            )
        }
    }
    
    private func retrieveImageAsync(url: URL) async -> UIImage? {
        await withCheckedContinuation { continuation in
            KingfisherManager.shared.retrieveImage(with: url) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value.image)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }
    
    private func renderSticker(
        contentURL: URL,
        profileURL: URL?,
        resolvedProfilePath: String?
    ) {
        // 2. Pre-fetch todas las imágenes para tenerlas en caché
        ImagePrefetchManager.shared.prefetch(urls: [contentURL] + [profileURL].compactMap { $0 })
        
        // 3. Obtener las imágenes reales de Kingfisher caché
        Task { @MainActor in
            var contentImg: UIImage? = nil
            
            if let profileURL {
                _ = await retrieveImageAsync(url: profileURL)
            }
            contentImg = await retrieveImageAsync(url: contentURL)
            if contentImg == nil, let videoURLString = moment.previewVideoURLString {
                contentImg = await VideoThumbnailCache.shared.thumbnail(for: videoURLString)
            }
            
            self.performFinalRender(
                content: contentImg,
                resolvedProfilePath: resolvedProfilePath
            )
        }
    }
    
    private func performFinalRender(
        content: UIImage?,
        resolvedProfilePath: String?
    ) {
        guard let content else {
            errorMessage = NSLocalizedString("errors.momentImageUnavailable", comment: "Moment image unavailable")
            return
        }
        let primaryCrop = moment.primaryVisibleMediaItem?.feedCrop
        let displayedContent = primaryCrop.map {
            content.momentsOrientedUp().cropped(to: $0.rect(in: content.momentsOrientedUp().size))
        } ?? content
        let naturalSize = sharedMomentStoryCardSize(
            aspectRatio: primaryCrop?.cardAspect
                ?? moment.primaryVisibleMediaItem?.aspectRatio
                ?? moment.aspectRatio,
            image: displayedContent
        )
        let stickerView = SharedMomentStorySnapshotView(image: displayedContent, size: naturalSize)
            .environment(\.colorScheme, .dark)
            .frame(width: naturalSize.width, height: naturalSize.height)
        
        let renderer = ImageRenderer(content: stickerView)
        // StickerData usa el contrato 1 px = 1 pt en ambas plataformas.
        renderer.scale = 1
        
        if let uiImage = renderer.uiImage {
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            let viewportSize = window?.bounds.size ?? CGSize(width: 393, height: 852)
            let safeAreaInsets = window?.safeAreaInsets ?? .zero
            let canvasRect = creatorMomentsCaptureRect(
                in: viewportSize,
                topInset: safeAreaInsets.top,
                bottomInset: safeAreaInsets.bottom
            )
            let position = CGPoint(x: canvasRect.width / 2, y: canvasRect.height / 2)
            
            let interactionData = StickerItem.StickerInteractionData(
                username: moment.username,
                userId: moment.authorId,
                hashtag: nil,
                location: nil,
                locationCoordinate: nil,
                styleVariant: 0,
                cardLayoutVariant: 0,
                pollData: nil,
                questionText: nil,
                weatherSymbol: nil,
                caption: moment.content.isEmpty ? nil : moment.content,
                profileImagePath: resolvedProfilePath,
                sharedMediaPath: moment.storyShareOriginalPhotoURLString,
                momentId: moment.id, // ✅ NUEVO: Para navegación al detalle
                mediaCount: max(moment.visibleMediaCount, 1)
            )
            
            let sticker = StickerItem(
                image: uiImage,
                position: position,
                type: .shareMoment, // ✅ NUEVO: Tipo específico para renderizado correcto
                interactionData: interactionData,
                videoURL: moment.previewVideoURLString.flatMap(URL.init(string:))
            )
            
            print("🎨 Sticker created: \(sticker.id), Image size: \(sticker.image.size), Video: \(String(describing: sticker.videoURL))")
            self.createdSticker = sticker
            
            // ✅ FIX: No ponemos el media del momento como fondo.
            // Al dejar backgroundMedia = nil, CreatorView generará el degradado elegante
            // que el usuario prefiere, manteniendo el contenido solo dentro del sticker.
            self.backgroundMedia = nil
            print("🎨 Moment background cleared to use default gradient")
            self.isPreparing = false
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.showCreatorView = true
            }
        } else {
            errorMessage = NSLocalizedString("errors.stickerGenerationFailed", comment: "Sticker generation failed")
        }
    }
}



// MARK: - Shared DM preview card (historia + momento)

enum SharedDMMediaCardMetrics {
    static let width: CGFloat = 200
    static let height: CGFloat = 280
    static let cornerRadius: CGFloat = 12
}

// MARK: - Tarjeta compartida (cabecera arriba · media limpia · caption debajo)

enum SharedDMPostCardMetrics {
    static let width: CGFloat = 272
    static let mediaInset: CGFloat = 6
    static let mediaVerticalInset: CGFloat = 4
    static let mediaWidth: CGFloat = width - mediaInset * 2
    static let defaultMediaHeight: CGFloat = 240
    static let minimumMediaHeight: CGFloat = 145
    /// Mantiene la tarjeta completa dentro de la huella que ya admite bien
    /// el menú contextual del chat, incluso para fotos 9:16.
    static let maximumMediaHeight: CGFloat = 240
    static let cornerRadius: CGFloat = 18
    static let mediaCornerRadius: CGFloat = 10
    static let headerHeight: CGFloat = 48
    static let captionBlockHeight: CGFloat = 40

    static func mediaHeight(aspectRatio: CGFloat) -> CGFloat {
        guard aspectRatio > 0.01 else { return defaultMediaHeight }
        let naturalHeight = mediaWidth / aspectRatio
        return min(max(naturalHeight, minimumMediaHeight), maximumMediaHeight)
    }

    static func cardHeight(aspectRatio: CGFloat, hasCaption: Bool) -> CGFloat {
        var height = headerHeight + mediaVerticalInset * 2 + mediaHeight(aspectRatio: aspectRatio)
        if hasCaption { height += captionBlockHeight }
        return height
    }
}

/// Convierte una cadena de proporción ("9:16", "4:5", "1.0") en width/height.
func parseSharedAspectRatio(_ raw: String?) -> CGFloat {
    guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return 1.0 }
    if raw.contains(":") {
        let parts = raw.split(separator: ":")
        if parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]), h > 0 {
            return CGFloat(w / h)
        }
    }
    if let value = Double(raw), value > 0 { return CGFloat(value) }
    return 1.0
}

/// Tarjeta de POST compartido: contenedor gris, cabecera
/// con autor arriba, la media respetando su proporción, y el caption ("usuario
/// texto") debajo.
struct SharedDMPostCard<Media: View>: View {
    let authorId: String?
    let authorName: String?
    var useStoryRing: Bool = false
    let isVideo: Bool
    var mediaCount: Int = 1
    var aspectRatio: CGFloat = 1.0
    var captionAuthor: String? = nil
    let caption: String?
    @ViewBuilder var media: () -> Media

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatListContainerWidth) private var chatListContainerWidth
    @Environment(\.chatCardIsOutgoing) private var isOutgoing
    @Environment(\.chatOutgoingBubbleColor) private var chatOutgoingBubbleColor

    private var cardWidth: CGFloat {
        ChatBubbleLayoutWidth.capped(SharedDMPostCardMetrics.width, chatListWidth: chatListContainerWidth)
    }

    private var mediaWidth: CGFloat {
        cardWidth - SharedDMPostCardMetrics.mediaInset * 2
    }

    /// Propias: cabecera y pie con el color de burbuja del chat; la media queda intacta.
    private var cardBackground: Color {
        if isOutgoing { return chatOutgoingBubbleColor }
        return AdaptiveColors(colorScheme: colorScheme).chatCardBackground
    }

    private var primaryText: Color {
        if isOutgoing { return chatBubbleTextColor(for: chatOutgoingBubbleColor) }
        return colorScheme == .dark ? Color(hex: "FAF9F6") : Color(hex: "0B1215")
    }

    private var cardStroke: Color {
        if isOutgoing { return .clear }
        return colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.09)
    }

    private var resolvedMediaHeight: CGFloat {
        guard aspectRatio > 0.01 else { return SharedDMPostCardMetrics.defaultMediaHeight }
        // El ratio decide la altura natural. Los extremos se recortan en
        // aspect-fill para conservar una tarjeta compacta, nunca con bandas.
        let naturalHeight = mediaWidth / aspectRatio
        return min(
            max(naturalHeight, SharedDMPostCardMetrics.minimumMediaHeight),
            SharedDMPostCardMetrics.maximumMediaHeight
        )
    }

    private var hasCaption: Bool {
        !(caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var reservedCardHeight: CGFloat {
        SharedDMPostCardMetrics.headerHeight
            + SharedDMPostCardMetrics.mediaVerticalInset * 2
            + resolvedMediaHeight
            + (hasCaption ? SharedDMPostCardMetrics.captionBlockHeight : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            mediaSection
            captionSection
        }
        .frame(width: cardWidth)
        .frame(minHeight: reservedCardHeight)
        .background(cardBackground)
        .compositingGroup()
        .clipShape(RoundedRectangle(cornerRadius: SharedDMPostCardMetrics.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SharedDMPostCardMetrics.cornerRadius, style: .continuous)
                .stroke(cardStroke, lineWidth: 0.75)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            avatar
            if let authorName, !authorName.isEmpty {
                Text(authorName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(primaryText)
                    .lineLimit(1)
            }
            if let authorId {
                VerifiedBadgeView(userId: authorId, size: 13)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var avatar: some View {
        if let authorId {
            if useStoryRing {
                StoryRingAvatarView(
                    userId: authorId,
                    size: 28,
                    lineWidth: 1.8,
                    showBaseStroke: true,
                    baseStrokeColor: cardBackground,
                    baseStrokeWidth: 1.5
                )
            } else {
                GlassmorphicAvatar(userId: authorId)
                    .frame(width: 28, height: 28)
            }
        }
    }

    private var mediaSection: some View {
        ZStack {
            media()
                .frame(width: mediaWidth, height: resolvedMediaHeight)
                .clipped()

            if isVideo {
                SharedDMCenteredPlayOverlay()
            }
        }
        .frame(width: mediaWidth, height: resolvedMediaHeight)
        .overlay(alignment: .topTrailing) {
            if mediaCount > 1 {
                MomentCarouselIndicatorIcon(size: 20)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .padding(9)
            }
        }
        .compositingGroup()
        .clipShape(
            RoundedRectangle(
                cornerRadius: SharedDMPostCardMetrics.mediaCornerRadius,
                style: .continuous
            )
        )
        .padding(.horizontal, SharedDMPostCardMetrics.mediaInset)
        .padding(.vertical, SharedDMPostCardMetrics.mediaVerticalInset)
        .clipped()
    }

    @ViewBuilder
    private var captionSection: some View {
        if let caption, !caption.isEmpty {
            captionText
                .font(.system(size: 13))
                .foregroundStyle(primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
    }

    private var captionText: Text {
        if let captionAuthor, !captionAuthor.isEmpty {
            return Text(captionAuthor).font(.system(size: 13, weight: .semibold))
                + Text(" ")
                + Text(caption ?? "")
        }
        return Text(caption ?? "")
    }
}

private struct SharedDMPreviewCardStroke: ViewModifier {
    func body(content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: SharedDMMediaCardMetrics.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SharedDMMediaCardMetrics.cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.2), lineWidth: 0.5)
            )
    }
}

extension View {
    func sharedDMPreviewCardChrome() -> some View {
        modifier(SharedDMPreviewCardStroke())
    }
}

struct SharedDMPreviewCardSkeleton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatListContainerWidth) private var chatListContainerWidth
    @Environment(\.chatCardIsOutgoing) private var isOutgoing
    @Environment(\.chatOutgoingBubbleColor) private var chatOutgoingBubbleColor

    private var cardWidth: CGFloat {
        ChatBubbleLayoutWidth.capped(SharedDMPostCardMetrics.width, chatListWidth: chatListContainerWidth)
    }

    private var mediaWidth: CGFloat {
        cardWidth - SharedDMPostCardMetrics.mediaInset * 2
    }

    private var cardBackground: Color {
        if isOutgoing { return chatOutgoingBubbleColor }
        return AdaptiveColors(colorScheme: colorScheme).chatCardBackground
    }

    private var placeholderFill: Color {
        if isOutgoing { return chatBubbleTextColor(for: chatOutgoingBubbleColor).opacity(0.14) }
        return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07)
    }

    private var cardStroke: Color {
        if isOutgoing { return .clear }
        return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(placeholderFill)
                    .frame(width: 26, height: 26)
                RoundedRectangle(cornerRadius: 4)
                    .fill(placeholderFill)
                    .frame(width: 90, height: 11)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            ZStack {
                placeholderFill
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: .gray.opacity(0.7)))
            }
            .frame(
                width: mediaWidth,
                height: SharedDMPostCardMetrics.defaultMediaHeight
            )
            .clipShape(
                RoundedRectangle(
                    cornerRadius: SharedDMPostCardMetrics.mediaCornerRadius,
                    style: .continuous
                )
            )
            .padding(.horizontal, SharedDMPostCardMetrics.mediaInset)
            .padding(.vertical, SharedDMPostCardMetrics.mediaVerticalInset)

            Color.clear
                .frame(height: SharedDMPostCardMetrics.captionBlockHeight)
        }
        .frame(width: cardWidth)
        .frame(minHeight: SharedDMPostCardMetrics.cardHeight(aspectRatio: 1, hasCaption: true))
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: SharedDMPostCardMetrics.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SharedDMPostCardMetrics.cornerRadius, style: .continuous)
                .stroke(cardStroke, lineWidth: 0.5)
        )
    }
}

struct SharedDMPreviewAuthorRow: View {
    let authorId: String?
    let authorName: String?
    var useStoryRing: Bool = true

    var body: some View {
        HStack(spacing: 8) {
            if let authorId {
                if useStoryRing {
                    StoryRingAvatarView(
                        userId: authorId,
                        size: 24,
                        lineWidth: 1.8,
                        showBaseStroke: false
                    )
                } else {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 24, height: 24)
                        .overlay(
                            Image(systemName: "person.fill")
                                .font(.caption)
                                .foregroundStyle(.white)
                        )
                }
            }

            if let authorName, !authorName.isEmpty {
                Text(authorName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            if let authorId {
                VerifiedBadgeView(userId: authorId, size: 12)
            }

            Spacer(minLength: 0)
        }
    }
}

struct SharedDMPreviewBottomGradient: View {
    var body: some View {
        LinearGradient(
            colors: [.black.opacity(0.8), .black.opacity(0.4), .clear],
            startPoint: .bottom,
            endPoint: .center
        )
    }
}

struct SharedDMCenteredPlayOverlay: View {
    var body: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .frame(width: 44, height: 44)
            .overlay(
                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: 2)
            )
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
    }
}

/// Vídeo vertical ~9:16 → preview tipo historia (no tarjeta de post).
func sharedMomentLooksLikeReel(isVideo: Bool, aspectRatio: CGFloat) -> Bool {
    guard isVideo else { return false }
    let target = CGFloat(9.0 / 16.0)
    return abs(aspectRatio - target) <= 0.05
}

struct SharedDMUnavailablePreviewCard: View {
    let titleKey: String
    var messageKey: String? = nil
    let iconName: String
    let previewImageURL: String?
    let authorId: String?
    let authorName: String?
    var useStoryRing: Bool = true

    var body: some View {
        SharedDMPostCard(
            authorId: authorId,
            authorName: authorName,
            useStoryRing: useStoryRing,
            isVideo: false,
            caption: messageKey.flatMap { NSLocalizedString($0, comment: "") }
        ) {
            ZStack {
                Group {
                    if let previewImageURL,
                       !previewImageURL.isEmpty,
                       let url = URL(string: previewImageURL) {
                        KFImage(url)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.14), Color.white.opacity(0.06)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    }
                }
                .blur(radius: previewImageURL == nil ? 0 : 22)
                .saturation(previewImageURL == nil ? 1 : 0.35)

                Color.black.opacity(0.5)

                VStack(spacing: 8) {
                    Image(systemName: iconName)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))

                    Text(LocalizedStringKey(titleKey))
                        .font(.system(size: legacyPoppinsSize(13), weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                }
            }
        }
    }
}

// MARK: - ✅ Shared Moment Message Bubble (Actualizado)
struct SharedMomentMessageBubble: View {
    let message: EnhancedMessage
    let isCurrentUser: Bool
    var zoomNamespace: Namespace.ID? = nil
    var zoomSourceID: String? = nil
    
    private let privacyService = PrivacyService.shared
    @State private var canViewMoment: Bool? = nil
    @State private var isLoading: Bool = true
    @State private var resolvedSharedMomentData: [String: String]?

    private var displayedSharedMomentData: [String: String]? {
        resolvedSharedMomentData ?? message.sharedMomentData
    }
    
    var body: some View {
        Group {
            if isLoading {
                SharedDMPreviewCardSkeleton()
                    .padding(.vertical, 4)
            } else if canViewMoment == true, let sharedMomentData = displayedSharedMomentData {
                // Tarjeta con preview si tiene acceso
                MomentBubbleContent(
                    content: nil,
                    sharedMomentData: sharedMomentData,
                    isCurrentUser: isCurrentUser
                )
            } else {
                BlockedMomentBubble(sharedMomentData: displayedSharedMomentData)
                    .padding(.vertical, 4)
            }
        }
        .environment(\.chatCardIsOutgoing, isCurrentUser)
        .modifier(
            ProfileMomentZoomSourceModifier(
                namespace: zoomNamespace,
                sourceID: canViewMoment == true ? zoomSourceID : nil,
                cornerRadius: SharedDMPostCardMetrics.cornerRadius
            )
        )
        .onAppear {
            validateAccess()
        }
    }
    
    private func validateAccess() {
        guard let sharedMomentData = message.sharedMomentData,
              let momentId = sharedMomentData["momentId"],
              let currentUserId = Auth.auth().currentUser?.uid else {
            self.canViewMoment = false
            self.isLoading = false
            return
        }
        
        let authorId = sharedMomentData["momentAuthorId"] ?? message.senderId
        
        FirestoreService.shared.fetchMoment(momentId: momentId, userId: authorId) { result in
            guard case .success(let moment) = result else {
                DispatchQueue.main.async {
                    self.canViewMoment = false
                    self.isLoading = false
                }
                return
            }

            if authorId == currentUserId {
                DispatchQueue.main.async {
                    self.resolvedSharedMomentData = resolvedPayload(
                        for: moment,
                        momentId: momentId,
                        base: sharedMomentData
                    )
                    self.canViewMoment = true
                    self.isLoading = false
                }
                return
            }

            self.privacyService.canUserViewMomentEnhanced(moment, viewerId: currentUserId) { canView in
                DispatchQueue.main.async {
                    if canView {
                        self.resolvedSharedMomentData = resolvedPayload(
                            for: moment,
                            momentId: momentId,
                            base: sharedMomentData
                        )
                    }
                    self.canViewMoment = canView
                    self.isLoading = false
                }
            }
        }
    }

    private func resolvedPayload(
        for moment: Moment,
        momentId: String,
        base: [String: String]
    ) -> [String: String] {
        var payload = base
        let freshAuthor = UserCacheService.shared
            .getCachedUser(userId: moment.authorId)?.username ?? moment.username
        payload["momentId"] = moment.id ?? momentId
        payload["momentAuthor"] = freshAuthor
        payload["momentAuthorId"] = moment.authorId
        payload["momentContent"] = moment.content
        // Solo en memoria: el texto nunca viaja dentro del mensaje.
        if let textMoment = moment.textMoment {
            payload["textMomentText"] = textMoment.text
            payload["textMomentFont"] = textMoment.font
            payload["textMomentColor"] = textMoment.color
            payload["textMomentHidden"] = textMoment.isHidden ? "true" : "false"
        }
        payload["momentImageUrl"] = moment.previewImageURLString ?? ""
        payload["momentAspectRatio"] = moment.primaryVisibleMediaItem?.aspectRatio
            ?? moment.aspectRatio
            ?? "1:1"
        if let crop = moment.primaryVisibleMediaItem?.feedCrop {
            payload["momentFeedCropAspect"] = crop.cardAspect
            payload["momentFeedCropX"] = String(crop.x)
            payload["momentFeedCropY"] = String(crop.y)
            payload["momentFeedCropWidth"] = String(crop.width)
            payload["momentFeedCropHeight"] = String(crop.height)
        }
        payload["momentMediaCount"] = String(max(moment.visibleMediaCount, 1))
        payload["momentVideoUrl"] = moment.previewVideoURLString ?? ""
        payload["momentTimestamp"] = String(moment.timestamp.timeIntervalSince1970)
        payload["shareUrl"] = payload["shareUrl"] ?? buildMomentShareURLString(moment)
        return payload
    }
}

struct BlockedMomentBubble: View {
    let sharedMomentData: [String: String]?

    var body: some View {
        SharedDMUnavailablePreviewCard(
            titleKey: "share.momentUnavailable",
            iconName: "lock.fill",
            previewImageURL: sharedMomentData?["momentImageUrl"],
            authorId: sharedMomentData?["momentAuthorId"],
            authorName: sharedMomentData?["momentAuthor"],
            useStoryRing: false
        )
    }
}

// MARK: - ✅ Moment Bubble Content (Actualizado)
struct MomentBubbleContent: View {
    let content: String?
    let sharedMomentData: [String: String]
    let isCurrentUser: Bool
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let content = content, !content.isEmpty {
                Text(content)
                    .font(.system(size: legacyPoppinsSize(14)))
                    .foregroundStyle(.primary)
                    .padding(.bottom, 4)
            }
            
            MomentPreviewCard(sharedMomentData: sharedMomentData)
        }
        .padding(.vertical, 4)
        .frame(alignment: isCurrentUser ? .trailing : .leading)
    }
}

// MARK: - ✅ Moment Preview Card (Actualizado)
// MARK: - ✅ Moment Preview Card (Actualizado Premium)
struct MomentPreviewCard: View {
    let sharedMomentData: [String: String]

    private var isVideo: Bool {
        if let videoUrl = sharedMomentData["momentVideoUrl"], !videoUrl.isEmpty {
            return true
        }
        return false
    }

    private var aspectRatio: CGFloat {
        parseSharedAspectRatio(sharedMomentData["momentAspectRatio"])
    }

    private var isReel: Bool {
        sharedMomentLooksLikeReel(isVideo: isVideo, aspectRatio: aspectRatio)
    }

    var body: some View {
        if isReel {
            ReelPreviewCard(sharedMomentData: sharedMomentData)
        } else {
            SharedDMPostCard(
                authorId: sharedMomentData["momentAuthorId"],
                authorName: sharedMomentData["momentAuthor"],
                useStoryRing: true,
                isVideo: isVideo,
                mediaCount: Int(sharedMomentData["momentMediaCount"] ?? "") ?? 1,
                aspectRatio: aspectRatio,
                captionAuthor: sharedMomentData["momentAuthor"],
                caption: sharedMomentData["momentContent"]
            ) {
                MomentVisualContent(sharedMomentData: sharedMomentData)
            }
        }
    }
}

/// Preview DM de reel: mismas métricas que historia; play + pill de caption.
struct ReelPreviewCard: View {
    let sharedMomentData: [String: String]

    @Environment(\.chatListContainerWidth) private var chatListContainerWidth
    @Environment(\.chatCardIsOutgoing) private var isOutgoing
    @Environment(\.chatOutgoingBubbleColor) private var chatOutgoingBubbleColor

    private var cardSize: CGSize {
        ChatBubbleLayoutWidth.cappedSize(
            width: StoryShareCardMetrics.width,
            height: StoryShareCardMetrics.height,
            chatListWidth: chatListContainerWidth
        )
    }

    private var caption: String? {
        let raw = sharedMomentData["momentContent"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    var body: some View {
        ZStack {
            MomentVisualContent(sharedMomentData: sharedMomentData)
                .frame(width: cardSize.width, height: cardSize.height)
                .clipped()

            VStack {
                ZStack(alignment: .topLeading) {
                    LinearGradient(
                        colors: [.black.opacity(0.5), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 72)

                    SharedDMPreviewAuthorRow(
                        authorId: sharedMomentData["momentAuthorId"],
                        authorName: sharedMomentData["momentAuthor"],
                        useStoryRing: true
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                }
                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 8) {
                    ChatVideoPlayBadge(size: 18, padding: 8)
                    if let caption {
                        Text(caption)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .momentsChromeGlass(in: Capsule(), interactive: false, style: .nativeTinted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.trailing, 12)
                .padding(.bottom, 4)
            }
            .frame(width: cardSize.width, height: cardSize.height)
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: StoryShareCardMetrics.cornerRadius, style: .continuous))
        .chatOutgoingCardBorder(
            isOutgoing ? chatOutgoingBubbleColor : nil,
            cornerRadius: StoryShareCardMetrics.cornerRadius
        )
    }
}

// MARK: - ✅ Moment Visual Content
struct MomentVisualContent: View {
    let sharedMomentData: [String: String]

    private var feedCrop: MediaItemFeedCrop? {
        guard let aspect = sharedMomentData["momentFeedCropAspect"],
              let x = Double(sharedMomentData["momentFeedCropX"] ?? ""),
              let y = Double(sharedMomentData["momentFeedCropY"] ?? ""),
              let width = Double(sharedMomentData["momentFeedCropWidth"] ?? ""),
              let height = Double(sharedMomentData["momentFeedCropHeight"] ?? "") else {
            return nil
        }
        return MediaItemFeedCrop(
            cardAspect: aspect,
            x: x,
            y: y,
            width: width,
            height: height
        )
    }
    
    private var textMoment: TextMomentContent? {
        guard let text = sharedMomentData["textMomentText"] else { return nil }
        return TextMomentContent(
            text: text,
            font: sharedMomentData["textMomentFont"] ?? "",
            color: sharedMomentData["textMomentColor"] ?? "",
            isHidden: sharedMomentData["textMomentHidden"] == "true"
        )
    }

    var body: some View {
        if let textMoment {
            TextMomentTile(content: textMoment)
        } else {
            mediaBody
        }
    }

    private var mediaBody: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black // Base background
            // ✅ NUEVO: Priorizar la imagen de miniatura (si existe) sobre la generación al vuelo
            if let imageUrl = sharedMomentData["momentImageUrl"],
                      !imageUrl.isEmpty,
                      let url = URL(string: imageUrl) {
                KFImage(url)
                    .placeholder { Color.gray.opacity(0.2) }
                    .applyingFeedCrop(feedCrop)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            } else if let videoUrl = sharedMomentData["momentVideoUrl"], !videoUrl.isEmpty {
                // Si no hay imagen pero hay video (legacy), generar al vuelo
                VideoThumbnailView(videoUrl: videoUrl)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            } else {
                     // Beautiful Gradient Placeholder
                     LinearGradient(
                        colors: [Color(hex: "2A3035"), Color(hex: "0B1215")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                     )
                     .overlay(
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.5))
                     )
                }
                
            }
        }
    }
}

// MARK: - ✅ Video Thumbnail View (Flexible)
struct VideoThumbnailView: View {
    let videoUrl: String
    @State private var thumbnailImage: UIImage?
    @State private var isLoading = true
    
    var body: some View {
        ZStack {
            if let thumbnail = thumbnailImage {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(0.3))
                    .overlay(
                        Group {
                            if isLoading {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            }
                        }
                    )
            }
        }
        .onAppear {
            generateThumbnail()
        }
    }
    
    private func generateThumbnail() {
        guard let url = URL(string: videoUrl) else {
            isLoading = false
            return
        }
        
        let asset = AVURLAsset(url: url)
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.maximumSize = CGSize(width: 400, height: 710) // High res vertical
        
        // Generate near start
        let time = CMTime(seconds: 0.5, preferredTimescale: 60)
        
        imageGenerator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, _, error in
            DispatchQueue.main.async {
                isLoading = false
                if let cgImage = cgImage {
                    self.thumbnailImage = UIImage(cgImage: cgImage)
                }
            }
        }
    }
}
// MARK: - Filter Chip
struct FilterChip: View {
    let icon: String
    let title: String
    let color: Color
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .bold))
                Text(title)
                    .font(.system(size: legacyPoppinsSize(13), weight: .medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(isSelected ? color.opacity(0.3) : Color.white.opacity(0.1))
                    .overlay(
                        Capsule()
                            .stroke(isSelected ? color : Color.white.opacity(0.2), lineWidth: 1)
                    )
            )
            .foregroundStyle(isSelected ? color : .primary)
        }
    }
}

// MARK: - Send Action Bottom Bar
struct SendActionBottomBar: View {
    let selectedCount: Int
    let onSend: () -> Void
    
    var body: some View {
        VStack(spacing: 0) {
            Button(action: onSend) {
                HStack(spacing: 12) {
                    Image(systemName: selectedCount > 0 ? "paperplane.fill" : "paperplane")
                    Text(selectedCount > 0 ? 
                         String(format: NSLocalizedString("share.sendToCount", comment: ""), selectedCount) : 
                         NSLocalizedString("share.selectContacts", comment: ""))
                }
                .font(.system(size: legacyPoppinsSize(16), weight: .semibold))
                .foregroundStyle(selectedCount > 0 ? Color.shareOnAccent : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 27)
                        .fill(selectedCount > 0 ? 
                              LinearGradient(colors: [Color.shareAccent, Color.shareAccent.opacity(0.8)], startPoint: .leading, endPoint: .trailing) :
                              LinearGradient(colors: [Color.primary.opacity(0.05)], startPoint: .leading, endPoint: .trailing))
                )
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .disabled(selectedCount == 0)
        }
    }
}

// MARK: - Global User Cell
struct GlobalUserCell: View {
    let user: AppUser
    let isSelected: Bool
    let onTap: () -> Void
    
    var body: some View {
        VStack(spacing: 8) {
            Button(action: onTap) {
                ZStack {
                    if let profileUrl = user.profileImagePath, let url = URL(string: profileUrl) {
                        KFImage(url)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 60)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.1))
                            .frame(width: 60, height: 60)
                            .overlay(Image(systemName: "person.fill").foregroundStyle(.white.opacity(0.6)))
                    }
                    
                    if isSelected {
                        Circle()
                            .fill(Color.shareAccent)
                            .frame(width: 20, height: 20)
                            .overlay(Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.shareOnAccent))
                            .offset(x: 20, y: -20)
                    }
                }
                .overlay(Circle().stroke(isSelected ? Color.shareAccent : Color.white.opacity(0.1), lineWidth: 2))
            }
            .accessibilityLabel(Text(user.username))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            
            Text(user.username)
                .font(.system(size: legacyPoppinsSize(11), weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}

// MARK: - People Skeleton Grid
struct PeopleSkeletonGrid: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 104), spacing: 12)], spacing: 16) {
            ForEach(0..<8, id: \.self) { _ in
                VStack(spacing: 8) {
                    Circle()
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 60, height: 60)
                    
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 40, height: 10)
                }
            }
        }
    }
}

// MARK: - Empty Search State
struct EmptySearchState: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(NSLocalizedString("share.search.noResults", comment: ""))
                .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

// MARK: - ✅ Preparing Story Overlay (Shared)
struct PreparingStoryOverlay: View {
    let errorMessage: String?
    let onCancel: () -> Void
    
    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            
            VStack(spacing: 20) {
                if let error = errorMessage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(.yellow)
                    
                    Text(error)
                        .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    
                    Button(NSLocalizedString("common.cancel", comment: "Cancel"), action: {
                        onCancel()
                    })
                    .padding()
                    .background(Color.white.opacity(0.1))
                    .clipShape(Capsule())
                } else {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.5)
                    
                    Text(NSLocalizedString("share.preparing", comment: "Preparing story..."))
                        .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                        .foregroundStyle(.white)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 32)) // ✅ Fix: Liquid Glass corners
    }
}


// MARK: - Acento de selección (tinta de marca, sin teal)
extension Color {
    /// Negro de marca en claro, blanco en oscuro.
    static let shareAccent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : UIColor(red: 11 / 255, green: 18 / 255, blue: 21 / 255, alpha: 1)
    })
    /// Contenido encima de `shareAccent`.
    static let shareOnAccent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 11 / 255, green: 18 / 255, blue: 21 / 255, alpha: 1) : .white
    })
}
