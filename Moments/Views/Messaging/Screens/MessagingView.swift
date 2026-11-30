import SwiftUI
import FirebaseAuth
import FirebaseStorage
import Kingfisher
import Combine
import WidgetKit

private struct MessagingStoryRoute: Identifiable {
    let id: String
    var ringUserIds: [String] = []
}

private struct MessagingProfileRoute: Identifiable, Hashable {
    let id: String
}

enum NewConversationRoute {
    case conversation(Conversation)
    case pending(PendingChatContext)
}

private struct MessagingPreferredCompactColumnKey: EnvironmentKey {
    static let defaultValue: Binding<NavigationSplitViewColumn>? = nil
}

extension EnvironmentValues {
    /// Binding a la columna compacta del inbox. El back del chat la pone en
    /// `.sidebar` sin recrear el hilo (Apple: `preferredCompactColumn`).
    var messagingPreferredCompactColumn: Binding<NavigationSplitViewColumn>? {
        get { self[MessagingPreferredCompactColumnKey.self] }
        set { self[MessagingPreferredCompactColumnKey.self] = newValue }
    }
}

// MARK: - Glassmorphic Components
struct GlassmorphicBackground: View {
    let adaptiveColors: AdaptiveColors

    var body: some View {
        if adaptiveColors.colorScheme == .dark {
            Color(hex: "0B1215")
                .ignoresSafeArea()
        } else {
            Color(hex: "FAF9F6")
                .ignoresSafeArea()
        }
    }
}

struct GlasssmorphicCard: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .momentsChromeGlass(in: RoundedRectangle(cornerRadius: 20))
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: 20)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 20)
                                .stroke(Color.white.opacity(0.3), lineWidth: 1)
                        )
                )
                .shadow(color: Color.black.opacity(0.1), radius: 10, x: 0, y: 5)
        }
    }
}

extension View {
    func glasssmorphic() -> some View {
        self.modifier(GlasssmorphicCard())
    }
}

// MARK: - Main MessagingView
struct MessagingView: View {
    @EnvironmentObject var authService: AuthService
    @EnvironmentObject var viewModel: MessagingViewModel
    @EnvironmentObject var messageRequestService: MessageRequestService
    @Environment(\.colorScheme) var colorScheme
    /// Compacto (Duo cerrado / iPhone): qué columna se ve. El hilo vive
    /// siempre en `detail`; no se recrea al plegar o desplegar.
    @State private var preferredCompactColumn = NavigationSplitViewColumn.sidebar
    @State private var isShowingNewConversation = false
    @StateObject private var groupRequests = GroupRequestsStore()
    @State private var showingGroupRequests = false
    @State private var groupRequestsStartSent = false
    @State private var selectedConversation: Conversation?
    @State private var pendingChatContext: PendingChatContext?
    /// Ver una vez lanzado desde el botón de la fila: preparación, visor y cámara pendiente.
    @State private var viewOncePreparation: InboxViewOncePreparation?
    @State private var inboxViewOncePresentation: InboxViewOncePresentation?
    @State private var pendingViewOnceCameraConversation: Conversation?
    @Binding var targetConversationId: String?
    var onDismiss: (() -> Void)? = nil

    @State private var searchText: String = ""
    @State private var isSearching: Bool = false
    @FocusState private var isSearchFocused: Bool
    @StateObject private var navigationService = NotificationNavigationService.shared
    @State private var showingMessageRequests = false
    @State private var pendingRequestCount = 0
    @ObservedObject private var onlineStatusService = OnlineStatusService.shared
    @State private var showingStatusSelector = false
    @State private var conversationMenuSelection: ConversationMenuSelection?
    @State private var conversationRowFrames: [String: CGRect] = [:]
    @State private var showingArchivedConversations = false
    @Namespace private var profileZoomNamespace
    @State private var profileRoute: MessagingProfileRoute?
    @ObservedObject private var groupDirectory = GroupDirectory.shared

    private var adaptiveColors: AdaptiveColors {
        AdaptiveColors(colorScheme: colorScheme)
    }

    private let privacyService = PrivacyService()
    @State private var pendingConversationResolveTask: Task<Void, Never>? = nil

    private var conversationIds: [String] {
        viewModel.conversations.compactMap(\.id)
    }

    var body: some View {
        ChatRecoveryGateView(onCancel: onDismiss) {
            NavigationSplitView(preferredCompactColumn: $preferredCompactColumn) {
                messagingLifecycleContent
            } detail: {
                NavigationStack {
                    messagingSplitDetail
                }
            }
            .environment(\.messagingPreferredCompactColumn, $preferredCompactColumn)
            .onChange(of: selectedConversation?.id) { _, conversationId in
                if conversationId != nil {
                    preferredCompactColumn = .detail
                    viewOncePreparation = nil
                }
            }
            .fullScreenCover(item: $inboxViewOncePresentation, onDismiss: handleInboxViewOnceDismiss) { presentation in
                inboxViewOnceViewer(presentation)
            }
            .onChange(of: pendingChatContext?.id) { _, contextId in
                if contextId != nil {
                    preferredCompactColumn = .detail
                }
            }
        }
    }

    @ViewBuilder
    private var messagingSplitDetail: some View {
        if let conversation = selectedConversation {
            chatDestination(for: conversation)
                .id(conversation.id)
        } else if let context = pendingChatContext {
            pendingChatDestination(for: context)
                .id(context.id)
        } else {
            splitDetailPlaceholder
        }
    }

    private var splitDetailPlaceholder: some View {
        ContentUnavailableView(
            "messaging.title",
            systemImage: "paperplane",
            description: Text(
                NSLocalizedString(
                    "messaging.selectConversation",
                    value: "Select a conversation",
                    comment: "Empty detail column in Messages"
                )
            )
        )
        .background(GlassmorphicBackground(adaptiveColors: adaptiveColors))
    }

    private var messagingLifecycleContent: some View {
        applyMessagingForegroundObservers(
            to: applyMessagingCoreObservers(to: messagingNavigationShell)
        )
    }

    private func applyMessagingCoreObservers<V: View>(to content: V) -> some View {
        content
            .onAppear(perform: handleMessagingAppear)
            .onChange(of: conversationIds) { _, _ in
                handleConversationIdsChange()
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatDraftDidChange)) { notification in
                viewModel.refreshDraftOrdering(conversationId: notification.userInfo?["conversationId"] as? String)
            }
            .onReceive(NotificationCenter.default.publisher(for: .conversationVanishModeDidChange)) { notification in
                guard let conversationId = notification.userInfo?["conversationId"] as? String,
                      let active = notification.userInfo?["vanishModeActive"] as? Bool else { return }
                viewModel.updateVanishMode(conversationId: conversationId, active: active)
            }
            .onReceive(NotificationCenter.default.publisher(for: .messagingParticipantStateDidChange)) { notification in
                guard let userId = notification.userInfo?["userId"] as? String else { return }
                viewModel.invalidateParticipantState(userId: userId)
            }
            .onChange(of: authService.currentUser) { _, _ in
                handleAuthUserChange()
            }
            .onChange(of: targetConversationId) { _, newTargetId in
                handleTargetConversationIdChange(newTargetId)
            }
            .onChange(of: viewModel.conversations) { _, newConversations in
                resolvePendingTargetConversation(in: newConversations)
            }
            .onChange(of: viewModel.presentationRoute) { _, route in
                guard route != nil else { return }
                consumePresentationRouteIfNeeded()
            }
    }

    private func applyMessagingForegroundObservers<V: View>(to content: V) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                viewModel.refreshVisibleUsers()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ConversationMuteStateChanged"))) { systemNotification in
                handleConversationMuteStateChanged(systemNotification)
            }
            .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { _ in
                handlePeriodicUserRefresh()
            }
            .onReceive(navigationService.$pendingNavigation) { navigation in
                handlePendingNavigation(navigation)
            }
            .onReceive(GroupRequestsNavigation.shared.$pendingSent) { pending in
                guard pending else { return }
                Task { @MainActor in
                    guard GroupRequestsNavigation.shared.pendingSent else { return }
                    GroupRequestsNavigation.shared.pendingSent = false
                    groupRequestsStartSent = true
                    showingGroupRequests = true
                }
            }
            .onDisappear(perform: handleMessagingDisappear)
    }

    private var messagingNavigationShell: some View {
        applyMessagingDestinations(to: applyMessagingChrome(to: messagingMainStack))
    }

    private func applyMessagingChrome<V: View>(to content: V) -> some View {
        content
            .coordinateSpace(name: "messagingRoot")
            .navigationTitle("messaging.title")
            .toolbarRole(.browser)
            .modifier(MessagingInboxTitleDisplayMode())
            .toolbar { messagingToolbarContent }
            .momentsScrollEdgeChrome()
            .messagingTitleStatusAccessory(
                status: onlineStatusService.currentUserStatus,
                secondary: adaptiveColors.secondary,
                onTap: { showingStatusSelector = true }
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if !viewModel.conversations.isEmpty || !viewModel.archivedConversations.isEmpty {
                        searchBar
                    }
                    ChatVoiceOutsideChatHost(onOpen: openVoiceNoteConversation)
                }
            }
            .sheet(isPresented: $showingStatusSelector) {
                statusSelectorSheet
            }
            .toolbar(.visible, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .chatInteractivePopEnabled()
            .toolbar(.hidden, for: .tabBar)
    }

    private func applyMessagingDestinations<V: View>(to content: V) -> some View {
        content
            .navigationDestination(isPresented: $isShowingNewConversation) {
                newConversationDestination
            }
            .navigationDestination(isPresented: $showingArchivedConversations) {
                archivedConversationsDestination
            }
            .navigationDestination(isPresented: $showingGroupRequests) {
                GroupRequestsView(store: groupRequests, initialSentTab: groupRequestsStartSent) { conversation in
                    showingGroupRequests = false
                    selectedConversation = conversation
                }.id(groupRequestsStartSent)
            }
            .navigationDestination(isPresented: $showingMessageRequests) {
                messageRequestsDestination
            }
            .navigationDestination(item: $profileRoute) { route in
                profileDestination(for: route)
            }
    }

    private var statusSelectorSheet: some View {
        OnlineStatusSelectorView(
            currentStatus: onlineStatusService.currentUserStatus,
            onStatusSelected: { newStatus in
                onlineStatusService.setGlobalStatus(newStatus)
                showingStatusSelector = false
            }
        )
    }

    private var messageRequestsDestination: some View {
        MessageRequestsView { request in
            showingMessageRequests = false
            pendingChatContext = PendingChatContext(incoming: request)
        }
    }

    private var messagingMainStack: some View {
        ZStack {
            GlassmorphicBackground(adaptiveColors: adaptiveColors)

            conversationList
                .task { groupRequests.start() }
                .momentsTabSwipeRoot(1)

            GeometryReader { proxy in
                ConversationContextMenuOverlay(
                    selection: $conversationMenuSelection,
                    containerSize: proxy.size,
                    safeAreaInsets: proxy.safeAreaInsets,
                    colorScheme: colorScheme,
                    onMarkUnread: markConversationUnread,
                    onPin: pinConversation,
                    onMute: muteConversation,
                    onArchive: archiveConversation,
                    onUnarchive: unarchiveConversation,
                    onDelete: deleteConversation
                )
            }
            .ignoresSafeArea()
            .allowsHitTesting(conversationMenuSelection != nil)
        }
    }

    private var newConversationDestination: some View {
        GlassmorphicNewConversationView(viewModel: viewModel) { route in
            isShowingNewConversation = false
            switch route {
            case .some(.conversation(let conversation)):
                selectedConversation = conversation
            case .some(.pending(let context)):
                pendingChatContext = context
            case .none:
                break
            }
        }
    }

    private var archivedConversationsDestination: some View {
        ArchivedConversationsView(
            viewModel: viewModel,
            selectedConversation: $selectedConversation,
            onMarkUnread: markConversationUnread,
            onPin: pinConversation,
            onMute: muteConversation,
            onUnarchive: unarchiveConversation,
            onDelete: deleteConversation
        )
    }

    private func chatDestination(for conversation: Conversation) -> some View {
        GlassmorphicChatView(
            conversation: conversation,
            session: ChatSessionEngine.shared.session(for: conversation)
        )
    }

    private func pendingChatDestination(for context: PendingChatContext) -> some View {
        let conversation = context.syntheticConversation(currentUserId: Auth.auth().currentUser?.uid ?? "")
        return GlassmorphicChatView(
            conversation: conversation,
            session: ChatSessionEngine.shared.session(for: conversation),
            pendingChatContext: context,
            onPendingChatAccepted: { conversationId in
                openAcceptedRequestConversation(conversationId: conversationId, context: context)
            },
            onPendingChatDismissed: {
                pendingChatContext = nil
            }
        )
    }

    private func openAcceptedRequestConversation(conversationId: String, context: PendingChatContext) {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            pendingChatContext = nil
            return
        }

        let conversation = Conversation(
            id: conversationId,
            participants: [currentUserId, context.otherUserId].sorted(),
            lastMessage: context.initialText,
            timestamp: Date(),
            readStatus: [currentUserId: true, context.otherUserId: true],
            otherParticipantId: context.otherUserId,
            otherParticipantUsername: context.otherUsername,
            otherParticipantProfileImagePath: context.otherProfileImagePath
        )

        pendingChatContext = nil
        selectedConversation = conversation
        viewModel.fetchConversations(for: currentUserId)
    }

    private func profileDestination(for route: MessagingProfileRoute) -> some View {
        UserProfileView(userId: route.id)
            .userProfileZoomDestination(userId: route.id, namespace: profileZoomNamespace)
    }

    private func handleMessagingAppear() {
        if let userId = Auth.auth().currentUser?.uid {
            viewModel.fetchConversations(for: userId)
            messageRequestService.listenToPendingRequests(for: userId)
            messageRequestService.listenToOutgoingPendingRequests(for: userId)
            updatePendingRequestCount(for: userId)
        }

        preloadRecentChatSessions()

        if let targetId = targetConversationId {
            navigateToConversation(id: targetId)
        }

        consumePresentationRouteIfNeeded()

        triggerCatchUpIfNeeded()
    }

    private func consumePresentationRouteIfNeeded() {
        guard let route = viewModel.presentationRoute else { return }
        viewModel.presentationRoute = nil
        switch route {
        case .conversation(let conversation):
            selectedConversation = conversation
        case .pendingChat(let context):
            pendingChatContext = context
        }
    }

    private func handleConversationIdsChange() {
        triggerCatchUpIfNeeded()
        preloadRecentChatSessions()
    }

    private func handleAuthUserChange() {
        if let userId = Auth.auth().currentUser?.uid {
            viewModel.errorMessage = nil
            viewModel.fetchConversations(for: userId)
            messageRequestService.listenToPendingRequests(for: userId)
            messageRequestService.listenToOutgoingPendingRequests(for: userId)
            updatePendingRequestCount(for: userId)
        } else {
            viewModel.stopListening()
            viewModel.errorMessage = nil
            viewModel.conversations = []
            viewModel.archivedConversations = []
            viewModel.filteredConversations = []
            viewModel.hasUnreadMessages = false
            messageRequestService.removeAllListeners()
            messageRequestService.pendingRequests = []
            messageRequestService.outgoingPendingRequests = []
            messageRequestService.errorMessage = nil
            ChatAccessCoordinator.shared.invalidate()
            ChatSessionEngine.shared.invalidateAll()
            selectedConversation = nil
        }
    }

    private func handleTargetConversationIdChange(_ newTargetId: String?) {
        guard let targetId = newTargetId else { return }
        navigateToConversation(id: targetId)
    }

    private func resolvePendingTargetConversation(in conversations: [Conversation]) {
        guard let targetId = targetConversationId else { return }
        guard let conversation = conversations.first(where: { $0.id == targetId }) else { return }
        selectedConversation = conversation
        targetConversationId = nil
        pendingConversationResolveTask?.cancel()
        pendingConversationResolveTask = nil
    }

    private func handleConversationMuteStateChanged(_ systemNotification: Foundation.Notification) {
        let userInfo = systemNotification.userInfo
        let conversationId = userInfo?["conversationId"] as? String
        let isMuted = userInfo?["isMuted"] as? Bool
        guard let conversationId, let isMuted else { return }
        viewModel.applyLocalConversationState(conversationId: conversationId, isMuted: isMuted)
    }

    private func handlePeriodicUserRefresh() {
        guard !viewModel.conversations.isEmpty else { return }
        viewModel.refreshVisibleUsers()
    }

    private func handlePendingNavigation(_ navigation: NotificationNavigationService.PendingNavigation?) {
        guard let navigation else { return }
        guard case .conversation(let conversationId) = navigation else { return }
        targetConversationId = conversationId
        navigationService.clearPendingNavigation()
    }

    private func handleMessagingDisappear() {
    }

    private func triggerCatchUpIfNeeded() {
        guard LocalFirstMessagingSettings.isEnabled else { return }
        MessageCatchUpService.shared.syncRecent(conversations: viewModel.conversations)
    }

    private func preloadRecentChatSessions() {
        guard LocalFirstMessagingSettings.isEnabled,
              let userId = Auth.auth().currentUser?.uid else { return }
        Task { @MainActor in
            let cached = await LocalPersistenceService.shared.loadConversationsInBackground()
                .filter { $0.participants.contains(userId) }
            guard Auth.auth().currentUser?.uid == userId, !cached.isEmpty else { return }
            let sorted = cached.sorted { lhs, rhs in
                let lhsUnread = !(lhs.readStatus[userId] ?? true)
                let rhsUnread = !(rhs.readStatus[userId] ?? true)
                if lhsUnread != rhsUnread { return lhsUnread && !rhsUnread }
                return lhs.timestamp > rhs.timestamp
            }
            ChatSessionEngine.shared.preloadRecentSessions(from: sorted, limit: 5)
        }
    }

    /// Barra de la nota de voz fuera del chat: abre el chat en esa nota.
    private func openVoiceNoteConversation(conversationId: String, messageId: String) {
        ChatNavigationIntentStore.enqueueHighlight(conversationId: conversationId, messageId: messageId)
        // Al volver a la lista el chat sigue seleccionado (no se recrea), así que hay que pasar
        // también a la columna del chat, igual que al tocar su fila.
        if let conversation = (viewModel.conversations + viewModel.archivedConversations)
            .first(where: { $0.id == conversationId }) {
            openConversationFromList(conversation)
        } else {
            navigateToConversation(id: conversationId)
        }
    }

    private func navigateToConversation(id: String) {
        pendingConversationResolveTask?.cancel()

        if let conversation = (viewModel.conversations + viewModel.archivedConversations).first(where: { $0.id == id }) {
            selectedConversation = conversation
            targetConversationId = nil
        } else {
            // Configurar una tarea de timeout por si no se resuelve en 3 segundos
            pendingConversationResolveTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if targetConversationId == id {
                        targetConversationId = nil
                    }
                    pendingConversationResolveTask = nil
                }
            }
        }
    }

    private func openConversationProfile(userId: String) {
        let trimmed = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        profileRoute = MessagingProfileRoute(id: trimmed)
    }

    /// Abre un chat como borrador (sin crear el documento). Si no hay follow mutuo,
    /// redirige al flujo de solicitud de mensaje.
    private func startDraftConversation(with user: AppUser) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        viewModel.startConversation(with: user, from: userId, initialMessage: nil) { conversation in
            Task { @MainActor in
                if let presentation = await viewModel.consumeProfileMessagePresentation(
                    conversation: conversation,
                    for: user,
                    from: userId
                ) {
                    switch presentation.destination {
                    case .conversation(let resolvedConversation):
                        selectedConversation = resolvedConversation
                    case .pendingChat(let context):
                        pendingChatContext = context
                    }
                }
            }
        }
    }

    // ✅ SOLICITUDES: Función para actualizar el conteo de solicitudes pendientes
    private func updatePendingRequestCount(for userId: String) {
        messageRequestService.getPendingRequestCount(for: userId) { count in
            DispatchQueue.main.async {
                self.pendingRequestCount = count

                // ✅ Widget: Guardar conteo de solicitudes de mensaje pendientes
                let widgetDefaults = UserDefaults(suiteName: "group.com.glowsyapp")
                widgetDefaults?.set(count, forKey: "widget_pending_message_requests")
                WidgetCenter.shared.reloadTimelines(ofKind: "GlowsyWidgetExtension")
            }
        }
    }

    // MARK: - Toolbar nativo (scroll edge blur del sistema en iOS 26)

    @ToolbarContentBuilder
    private var messagingToolbarContent: some ToolbarContent {
        if onDismiss != nil {
            ToolbarItem(placement: .topBarLeading) {
                messagingToolbarBackButton
            }
            .chatHideSharedBackgroundIfAvailable()
        }

        if #unavailable(iOS 26.0) {
            ToolbarItem(placement: .principal) {
                messagingToolbarTitleStack(compact: true)
            }
            .chatHideSharedBackgroundIfAvailable()
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            messagingToolbarComposeButton
            messagingToolbarFilterMenu
        }
    }

    private var messagingToolbarBackButton: some View {
        ProfileChromeIconButton(
            systemName: "chevron.left",
            foregroundColor: adaptiveColors.primary,
            preset: .navigationBack,
            action: { onDismiss?() }
        )
    }

    private var messagingToolbarComposeButton: some View {
        Button(action: { isShowingNewConversation = true }) {
            AttachmentIconView(icon: .compose, preset: .settingsRow, tintColor: adaptiveColors.primary)
        }
        .accessibilityLabel(NSLocalizedString("messaging.newConversation", comment: "New conversation"))
    }

    private var messagingInboxFilterBadgeCount: Int {
        pendingRequestCount + groupRequests.count
    }

    private var messagingToolbarFilterMenu: some View {
        Menu {
            Button {
                showingMessageRequests = true
            } label: {
                Label("messageRequests.title", systemImage: "envelope")
            }
            Button {
                groupRequestsStartSent = false
                showingGroupRequests = true
            } label: {
                Label("groups.requestsTitle", systemImage: "person.3")
            }
            Button {
                showingArchivedConversations = true
            } label: {
                Label("messaging.section.archived", systemImage: "archivebox")
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(adaptiveColors.primary)
                .overlay(alignment: .topTrailing) {
                    if messagingInboxFilterBadgeCount > 0 {
                        Text("\(messagingInboxFilterBadgeCount)")
                            .font(.caption2)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color(hex: "FF3B30")))
                            .offset(x: 8, y: -8)
                    }
                }
        }
        .accessibilityLabel(NSLocalizedString("savedMoments.filters.button", comment: "Filters"))
    }

    private func messagingToolbarTitleStack(compact: Bool) -> some View {
        let status = onlineStatusService.currentUserStatus
        return Button(action: { showingStatusSelector = true }) {
            HStack(spacing: compact ? 5 : 8) {
                Text("messaging.title")
                    .font(compact ? .headline.weight(.semibold) : .largeTitle.weight(.bold))
                    .foregroundStyle(adaptiveColors.primary)
                    .lineLimit(1)

                Image(systemName: status.icon)
                    .font(.system(size: compact ? 9 : 12, weight: .medium))
                    .foregroundStyle(status.color)

                Image(systemName: "chevron.down")
                    .font(.system(size: compact ? 8 : 11, weight: .semibold))
                    .foregroundStyle(adaptiveColors.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text("messaging.title") + Text(", ") + Text(status.displayName)
        )
        .fixedSize(horizontal: true, vertical: true)
    }

    // ✅ Barra de búsqueda
    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(adaptiveColors.secondary)
                    .font(.system(size: 16))

                TextField(NSLocalizedString("messaging.search.placeholder", comment: "Search conversations placeholder"), text: $searchText)
                    .font(.system(size: legacyPoppinsSize(15)))
                    .foregroundStyle(adaptiveColors.primary)
                    .focused($isSearchFocused)
                    .onChange(of: searchText) { _, newValue in
                        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toast) {
                            isSearching = !newValue.isEmpty
                        }
                        if !newValue.isEmpty {
                            viewModel.searchConversationsAndUsers(query: newValue)
                        }
                    }

                if !searchText.isEmpty {
                    Button(action: {
                        searchText = ""
                        isSearching = false
                        isSearchFocused = false
                        viewModel.clearSearch()
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(adaptiveColors.secondary)
                            .font(.system(size: 16))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .momentsChromeGlass(in: Capsule())

            if isSearchFocused {
                Button(NSLocalizedString("common.cancel", comment: "Cancel")) {
                    searchText = ""
                    isSearching = false
                    isSearchFocused = false
                    viewModel.clearSearch()
                }
                .font(.system(size: legacyPoppinsSize(14), weight: .medium))
                .foregroundStyle(adaptiveColors.primary)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: isSearchFocused), value: isSearchFocused)
    }

    @ViewBuilder
     private var conversationList: some View {
         if let errorMessage = viewModel.errorMessage {
             VStack(spacing: 22) {
                 Image(systemName: "exclamationmark.triangle")
                     .font(.system(size: 31, weight: .medium))
                     .foregroundStyle(adaptiveColors.primary)
                     .frame(width: 76, height: 76)
                     .background {
                         Color.clear
                             .momentsChromeGlass(in: Circle())
                     }

                 VStack(spacing: 8) {
                     Text(errorMessage)
                         .font(.system(size: legacyPoppinsSize(16)))
                         .foregroundStyle(adaptiveColors.secondary)
                         .multilineTextAlignment(.center)
                         .padding(.horizontal, 24)
                 }

                 Button(action: {
                     if let userId = Auth.auth().currentUser?.uid {
                         viewModel.fetchConversations(for: userId)
                     }
                 }) {
                     Text("messaging.retry")
                         .font(.system(size: legacyPoppinsSize(15), weight: .semibold))
                         .foregroundStyle(adaptiveColors.primary)
                         .frame(height: 50)
                         .padding(.horizontal, 22)
                         .contentShape(Capsule())
                 }
                 .buttonStyle(.momentsPress)
                 .background {
                     Color.clear
                         .momentsChromeGlass(in: Capsule(), interactive: true)
                 }
                 .padding(.top, 4)
             }
             .frame(maxWidth: .infinity, maxHeight: .infinity)
             .padding(.horizontal, 28)
             .momentsEmptyStateAppear()
         } else if !viewModel.hasLoadedConversations && viewModel.conversations.isEmpty && viewModel.archivedConversations.isEmpty && messageRequestService.outgoingPendingRequests.isEmpty && !isSearching {
             ProgressView()
                 .tint(adaptiveColors.primary)
                 .frame(maxWidth: .infinity, maxHeight: .infinity)
         } else if viewModel.conversations.isEmpty && viewModel.archivedConversations.isEmpty && messageRequestService.outgoingPendingRequests.isEmpty && !isSearching && !viewModel.canLoadMoreConversations {
             VStack(spacing: 22) {
                 Image(systemName: "bubble.left.and.bubble.right")
                     .font(.system(size: 31, weight: .medium))
                     .foregroundStyle(adaptiveColors.primary)
                     .frame(width: 76, height: 76)
                     .background {
                         Color.clear
                             .momentsChromeGlass(in: Circle())
                     }

                 VStack(spacing: 8) {
                     Text("messaging.noConversations.title")
                         .font(.system(size: legacyPoppinsSize(22), weight: .semibold))
                         .foregroundStyle(adaptiveColors.primary)
                         .multilineTextAlignment(.center)

                     Text("messaging.noConversations.subtitle")
                         .font(.system(size: legacyPoppinsSize(14)))
                         .foregroundStyle(adaptiveColors.secondary)
                         .multilineTextAlignment(.center)
                         .lineLimit(3)
                         .fixedSize(horizontal: false, vertical: true)
                         .padding(.horizontal, 24)
                 }

                 Button(action: {
                     isShowingNewConversation = true
                 }) {
                     HStack(spacing: 10) {
                         Text("messaging.newConversation")
                             .font(.system(size: legacyPoppinsSize(15), weight: .semibold))

                         Image(systemName: "plus")
                             .font(.system(size: 14, weight: .semibold))
                     }
                     .foregroundStyle(adaptiveColors.primary)
                     .frame(height: 50)
                     .padding(.horizontal, 22)
                     .contentShape(Capsule())
                 }
                 .buttonStyle(.momentsPress)
                 .background {
                     Color.clear
                         .momentsChromeGlass(in: Capsule(), interactive: true)
                 }
                 .padding(.top, 4)
             }
             .frame(maxWidth: .infinity, maxHeight: .infinity)
             .padding(.horizontal, 28)
             .momentsEmptyStateAppear(appearedOffsetY: -28, initialOffsetY: -14)
         } else if isSearching {
             List {
                 searchResultsListContent
             }
             .listStyle(.plain)
             .scrollContentBackground(.hidden)
             .messagingListEdgeToEdge()
             .chatScrollEdgeEffect()
         } else {
             List {
                 conversationsSection
             }
             .listStyle(.plain)
             .scrollContentBackground(.hidden)
             .chatScrollEdgeEffect()
             .scrollDisabled(conversationMenuSelection != nil)
             .onPreferenceChange(ConversationRowFrameKey.self) { conversationRowFrames = $0 }
             .momentRefresh {
                 if let userId = Auth.auth().currentUser?.uid {
                     viewModel.fetchConversations(for: userId)
                 }
             }
         }
     }

    @ViewBuilder
    private var searchResultsListContent: some View {
        if !viewModel.filteredConversations.isEmpty {
            Section {
                ForEach(viewModel.filteredConversations) { conversation in
                    searchResultConversationRow(conversation)
                }
            } header: {
                messagingSearchSectionHeader("messaging.conversations")
            }
        }

        if !viewModel.searchedUsers.isEmpty {
            Section {
                ForEach(viewModel.searchedUsers) { user in
                    SearchUserRow(user: user) { selectedUser in
                        searchText = ""
                        isSearching = false
                        isSearchFocused = false
                        viewModel.clearSearch()
                        startDraftConversation(with: selectedUser)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            } header: {
                messagingSearchSectionHeader("messaging.users")
            }
        }

        if !viewModel.searchedMessages.isEmpty {
            Section {
                ForEach(viewModel.searchedMessages) { result in
                    SearchMessageResultRow(result: result) {
                        openMessageSearchResult(result)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            } header: {
                messagingSearchSectionHeader("messaging.messages")
            }
        }

        if viewModel.filteredConversations.isEmpty && viewModel.searchedUsers.isEmpty && viewModel.searchedMessages.isEmpty && !searchText.isEmpty {
            Section {
                messagingSearchEmptyState
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
    }

    /// Abre el chat saltando directo al mensaje encontrado (mismo mecanismo
    /// que el highlight desde una notificación).
    private func openMessageSearchResult(_ result: GlobalMessageSearchResult) {
        if let conversationId = result.conversation.id {
            ChatNavigationIntentStore.enqueueHighlight(
                conversationId: conversationId,
                messageId: result.message.id
            )
        }
        selectedConversation = result.conversation
        searchText = ""
        isSearching = false
        isSearchFocused = false
        viewModel.clearSearch()
    }

    private func searchResultConversationRow(_ conversation: Conversation) -> some View {
        GlassmorphicConversationRow(
            conversation: conversation,
            participantState: viewModel.participantStates[conversation.otherParticipantId],
            draftText: conversation.id.map { viewModel.draftText(for: $0) } ?? "",
            groupMemberIds: resolvedGroupMemberIds(for: conversation),
            profileZoomNamespace: profileZoomNamespace,
            onOpenProfile: { openConversationProfile(userId: conversation.otherParticipantId) },
            onTap: {
                selectedConversation = conversation
                searchText = ""
                isSearching = false
                isSearchFocused = false
                viewModel.clearSearch()
            },
            onNeedsParticipantState: { viewModel.loadParticipantState(for: conversation) }
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private func messagingSearchSectionHeader(_ title: LocalizedStringKey) -> some View {
        MessagingSectionHeader(title: title, adaptiveColors: adaptiveColors)
    }

    private var messagingSearchEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(adaptiveColors.secondary.opacity(0.6))

            Text("messaging.noResults")
                .font(.system(size: legacyPoppinsSize(16), weight: .semibold))
                .foregroundStyle(adaptiveColors.primary)

            Text("messaging.noResults.description")
                .font(.system(size: legacyPoppinsSize(14)))
                .foregroundStyle(adaptiveColors.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 16)
    }

    // Acciones de swipe / menú → banner in-app global
    private func deleteConversation(_ conversation: Conversation) {
        viewModel.deleteConversation(conversation)
        InAppNotificationService.shared.showActionToast(.chatDeleted)
    }

    private func pinConversation(_ conversation: Conversation) {
        guard let conversationId = conversation.id,
              let currentUserId = Auth.auth().currentUser?.uid else { return }

        let chatService = ChatService.shared
        if conversation.isPinned == true {
            viewModel.applyLocalConversationState(conversationId: conversationId, isPinned: false)
            chatService.unpinConversation(conversationId, for: currentUserId) { _ in }
            InAppNotificationService.shared.showActionToast(.chatUnpinned)
        } else {
            viewModel.applyLocalConversationState(conversationId: conversationId, isPinned: true)
            InAppNotificationService.shared.showActionToast(
                .chatPinned(
                    undo: {
                        viewModel.applyLocalConversationState(conversationId: conversationId, isPinned: false)
                    },
                    onExpire: {
                        chatService.pinConversation(conversationId, for: currentUserId) { _ in }
                    }
                )
            )
        }
    }

    private func markConversationUnread(_ conversation: Conversation) {
        HapticManager.shared.lightImpact()
        viewModel.markConversationAsUnread(conversation)
    }

    private func muteConversation(_ conversation: Conversation) {
        guard let conversationId = conversation.id,
              let currentUserId = Auth.auth().currentUser?.uid else { return }

        let chatService = ChatService.shared
        if conversation.isMuted(for: Auth.auth().currentUser?.uid) {
            viewModel.applyLocalConversationState(conversationId: conversationId, isMuted: false)
            chatService.unmuteConversation(conversationId, for: currentUserId) { _ in }
            InAppNotificationService.shared.showActionToast(.chatUnmuted)
        } else {
            viewModel.applyLocalConversationState(conversationId: conversationId, isMuted: true)
            InAppNotificationService.shared.showActionToast(
                .chatMuted(
                    undo: {
                        viewModel.applyLocalConversationState(conversationId: conversationId, isMuted: false)
                    },
                    onExpire: {
                        chatService.muteConversation(conversationId, for: currentUserId) { _ in }
                    }
                )
            )
        }
    }

    private func archiveConversation(_ conversation: Conversation) {
        HapticManager.shared.lightImpact()
        guard let conversationId = conversation.id,
              let currentUserId = Auth.auth().currentUser?.uid else { return }
        viewModel.applyLocalConversationState(conversationId: conversationId, isArchived: true)
        InAppNotificationService.shared.showActionToast(
            .chatArchived(
                undo: {
                    viewModel.applyLocalConversationState(conversationId: conversationId, isArchived: false)
                },
                onExpire: {
                    ChatService.shared.archiveConversation(conversationId, for: currentUserId) { _ in }
                }
            )
        )
    }

    private func unarchiveConversation(_ conversation: Conversation) {
        HapticManager.shared.lightImpact()
        viewModel.unarchiveConversation(conversation)
        InAppNotificationService.shared.showActionToast(.chatUnarchived)
    }

    private enum MergedListRow: Identifiable {
        case conversation(Conversation)
        case outgoingRequest(MessageRequest)

        var id: String {
            switch self {
            case .conversation(let conversation): return "conversation:\(conversation.id ?? "")"
            case .outgoingRequest(let request): return "outgoingRequest:\(request.id ?? request.receiverId)"
            }
        }

        var timestamp: Date {
            switch self {
            case .conversation(let conversation): return conversation.timestamp
            case .outgoingRequest(let request): return request.timestamp
            }
        }
    }

    private var mergedConversationRows: [MergedListRow] {
        let conversationRows = viewModel.conversations
            .filter { ($0.id?.isEmpty == false) }
            .map { MergedListRow.conversation($0) }
        let requestRows = messageRequestService.outgoingPendingRequests
            .map { MergedListRow.outgoingRequest($0) }
        return (conversationRows + requestRows).sorted { $0.timestamp > $1.timestamp }
    }

    @ViewBuilder
    private var conversationsSection: some View {
        let rows = mergedConversationRows
        // Las últimas filas piden la siguiente página antes de llegar al final.
        let prefetchRowIds: Set<String> = viewModel.canLoadMoreConversations ? Set(rows.suffix(5).map(\.id)) : []
        ForEach(rows) { row in
            Group {
                switch row {
                case .conversation(let conversation):
                    conversationRow(conversation)
                case .outgoingRequest(let request):
                    OutgoingSentRequestRow(request: request) { user in
                        openOutgoingPendingChat(for: user)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .onAppear {
                if prefetchRowIds.contains(row.id) {
                    viewModel.loadMoreConversationsIfNeeded()
                }
            }
        }
        if viewModel.canLoadMoreConversations {
            InboxLoadMoreRow(viewModel: viewModel)
        }
    }

    private func openOutgoingPendingChat(for user: AppUser) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        Task { @MainActor in
            pendingChatContext = await PendingChatContextFactory.outgoing(to: user, from: userId)
        }
    }

    @ViewBuilder
    private func conversationRow(_ conversation: Conversation) -> some View {
        let isMenuSelected = conversationMenuSelection?.conversation.id == conversation.id

        ConversationPressableRow(
            conversation: conversation,
            participantState: viewModel.participantStates[conversation.otherParticipantId],
            draftText: conversation.id.map { viewModel.draftText(for: $0) } ?? "",
            groupMemberIds: resolvedGroupMemberIds(for: conversation),
            isMenuSelected: isMenuSelected,
            colorScheme: colorScheme,
            profileZoomNamespace: profileZoomNamespace,
            onOpenProfile: { openConversationProfile(userId: conversation.otherParticipantId) },
            onTap: {
                openConversationFromList(conversation)
            },
            onLongPress: {
                guard let conversationId = conversation.id,
                      let frame = conversationRowFrames[conversationId],
                      frame.width > 0, frame.height > 0 else { return }
                conversationMenuSelection = ConversationMenuSelection(
                    conversation: conversation,
                    rowFrame: frame
                )
            },
            onPlayViewOnce: { playInboxViewOnce(conversation) },
            isPreparingViewOnce: viewOncePreparation?.conversationId == conversation.id,
            onNeedsParticipantState: { viewModel.loadParticipantState(for: conversation) }
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .zIndex(isMenuSelected ? 1 : 0)
    }

    private func openConversationFromList(_ conversation: Conversation) {
        selectedConversation = conversation
        preferredCompactColumn = .detail
    }

    /// "Reproducir" de la fila: prepara el ver una vez y lo abre sobre la lista;
    /// si no hay pendiente, falla o tarda demasiado, abre el chat.
    private func playInboxViewOnce(_ conversation: Conversation) {
        guard viewOncePreparation == nil,
              inboxViewOncePresentation == nil,
              let conversationId = conversation.id, !conversationId.isEmpty else { return }
        let preparation = InboxViewOncePreparation(conversationId: conversationId)
        viewOncePreparation = preparation

        DispatchQueue.main.asyncAfter(deadline: .now() + InboxViewOncePlayback.preparationTimeout) {
            guard viewOncePreparation == preparation else { return }
            viewOncePreparation = nil
            openConversationFromList(conversation)
        }

        Task { @MainActor in
            let message = await InboxViewOncePlayback.prepare(conversationId: conversationId)
            // Cancelada (timeout o el usuario abrió otro chat): se descarta el resultado.
            guard viewOncePreparation == preparation else { return }
            viewOncePreparation = nil
            guard let message else {
                openConversationFromList(conversation)
                return
            }
            inboxViewOncePresentation = InboxViewOncePresentation(
                conversation: conversation,
                message: message,
                authorName: inboxViewOnceAuthorName(for: message, in: conversation)
            )
        }
    }

    private func inboxViewOnceAuthorName(for message: EnhancedMessage, in conversation: Conversation) -> String {
        let fallback = NSLocalizedString("messaging.user.default", comment: "Default user name")
        if conversation.isGroup {
            return UserCacheService.shared.getCachedUser(userId: message.senderId)?.username
                ?? groupDirectory.groups[conversation.id ?? ""]?.allMemberNames[message.senderId]
                ?? fallback
        }
        let live = viewModel.participantStates[conversation.otherParticipantId]?.username
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !live.isEmpty { return live }
        return conversation.otherParticipantUsername ?? fallback
    }

    private func inboxViewOnceViewer(_ presentation: InboxViewOncePresentation) -> some View {
        ViewOnceImmersiveViewer(
            message: presentation.message,
            authorName: presentation.authorName,
            onViewed: {
                InboxViewOncePlayback.markViewed(presentation.message)
                if let conversationId = presentation.conversation.id {
                    viewModel.clearViewOncePending(conversationId: conversationId)
                }
            },
            onSendReply: { text in
                InboxViewOncePlayback.sendReply(text, to: presentation)
            },
            onSendReaction: { emoji in
                InboxViewOncePlayback.sendReply(emoji, to: presentation)
            },
            onOpenCameraReply: {
                // La cámara de respuesta vive en el chat: al cerrar el visor se abre la conversación.
                pendingViewOnceCameraConversation = presentation.conversation
            }
        )
        .interactiveDismissDisabled(true)
        .onDisappear {
            InboxViewOncePlayback.finishSession(presentation.message)
        }
    }

    private func handleInboxViewOnceDismiss() {
        guard let conversation = pendingViewOnceCameraConversation else { return }
        pendingViewOnceCameraConversation = nil
        openConversationFromList(conversation)
    }

    private func resolvedGroupMemberIds(for conversation: Conversation) -> [String] {
        if !conversation.participants.isEmpty { return conversation.participants }
        guard let id = conversation.id else { return [] }
        return groupDirectory.groups[id]?.members.map(\.id) ?? []
    }

}

// MARK: - Inbox load more row

/// Fila final del inbox: al aparecer pide la siguiente página antigua y muestra un
/// indicador mientras llega. `task(id:)` vuelve a pedir si sigue visible tras una página
/// sin filas nuevas visibles (p. ej. todas archivadas).
struct InboxLoadMoreRow: View {
    @ObservedObject var viewModel: MessagingViewModel

    var body: some View {
        ZStack {
            if viewModel.isLoadingMoreConversations {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .task(id: viewModel.loadedConversationPages) {
            viewModel.loadMoreConversationsIfNeeded()
        }
    }
}

// MARK: - Outgoing sent request row

struct OutgoingSentRequestRow: View {
    let request: MessageRequest
    let onOpen: (AppUser) -> Void

    @State private var receiver: AppUser?
    @Environment(\.colorScheme) var colorScheme

    private var adaptiveColors: AdaptiveColors {
        AdaptiveColors(colorScheme: colorScheme)
    }

    var body: some View {
        Button {
            if let receiver {
                onOpen(receiver)
            }
        } label: {
            HStack(spacing: 12) {
                AsyncProfileImageView(userId: request.receiverId)
                    .frame(width: 48, height: 48)
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(receiver?.username ?? " ")
                        .font(.system(size: legacyPoppinsSize(15), weight: .semibold))
                        .foregroundStyle(adaptiveColors.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Image(systemName: "paperplane")
                            .font(.system(size: 11, weight: .semibold))
                        Text("messaging.sentRequest.badge")
                            .font(.system(size: legacyPoppinsSize(13), weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(adaptiveColors.secondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(adaptiveColors.secondary.opacity(0.6))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .opacity(0.78)
            .contentShape(Rectangle())
        }
        .buttonStyle(.momentsPressSubtle)
        .disabled(receiver == nil)
        .onAppear(perform: loadReceiverIfNeeded)
    }

    private func loadReceiverIfNeeded() {
        guard receiver == nil else { return }
        UserCacheService.shared.getUser(userId: request.receiverId) { user in
            if let user {
                DispatchQueue.main.async { receiver = user }
            }
        }
    }
}

// MARK: - Pressable row wrapper (scale feedback)

struct ConversationPressableRow: View {
    let conversation: Conversation
    let participantState: InboxParticipantState?
    let draftText: String
    let groupMemberIds: [String]
    let isMenuSelected: Bool
    let colorScheme: ColorScheme
    let profileZoomNamespace: Namespace.ID
    let onOpenProfile: () -> Void
    let onTap: () -> Void
    let onLongPress: () -> Void
    /// Botón "Reproducir" del ver una vez; nil → abre el chat como la fila.
    var onPlayViewOnce: (() -> Void)? = nil
    var isPreparingViewOnce = false
    let onNeedsParticipantState: () -> Void

    @State private var isPressing = false

    var body: some View {
        GlassmorphicConversationRow(
            conversation: conversation,
            participantState: participantState,
            draftText: draftText,
            groupMemberIds: groupMemberIds,
            profileZoomNamespace: profileZoomNamespace,
            onOpenProfile: onOpenProfile,
            onTap: onTap,
            listInteraction: ConversationListInteraction(
                onTap: onTap,
                onLongPress: {
                    // No reseteamos isPressing aquí — el gesture .ended lo hace
                    // via onPressingChanged(false), manteniendo el scale visible
                    onLongPress()
                },
                onPressingChanged: { pressing in
                    MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.press) {
                        isPressing = pressing
                    }
                }
            ),
            onPlayViewOnce: onPlayViewOnce,
            isPreparingViewOnce: isPreparingViewOnce,
            onNeedsParticipantState: onNeedsParticipantState
        )
        .background {
            // Frame capturado en espacio global para alinearse con el overlay ignoresSafeArea
            GeometryReader { geo in
                let frame = geo.frame(in: .global)
                Color.clear
                    .preference(
                        key: ConversationRowFrameKey.self,
                        value: [conversation.id ?? "": frame] as [String: CGRect]
                    )
            }
        }
        .modifier(ConversationRowMenuHighlight(
            isSelected: isMenuSelected,
            colorScheme: colorScheme
        ))
        .scaleEffect((isPressing || isMenuSelected) ? 0.96 : 1.0)
        .animation(MotionPolicy.animation(MotionPolicy.Spring.press, value: isPressing || isMenuSelected), value: isPressing || isMenuSelected)
    }
}

// ✅ COMPONENTE para usuarios encontrados en búsqueda
struct SearchMessageResultRow: View {
    let result: GlobalMessageSearchResult
    let onTap: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                AsyncProfileImageView(userId: result.conversation.otherParticipantId)
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(result.conversation.otherParticipantUsername ?? NSLocalizedString("messaging.user.default", comment: "Default user name"))
                            .font(.system(size: legacyPoppinsSize(16), weight: .semibold))
                            .foregroundStyle(colorScheme == .dark ? .white : .black)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(MomentsFormat.relativeTime(from: result.message.timestamp, style: .compact))
                            .font(.system(size: legacyPoppinsSize(13)))
                            .foregroundStyle(colorScheme == .dark ? .white.opacity(0.5) : .black.opacity(0.4))
                    }

                    Text(
                        ChatTextMarkup.plainText(
                            from: result.message.content ?? "",
                            hidesSpoilers: true
                        )
                    )
                        .font(.system(size: legacyPoppinsSize(14)))
                        .foregroundStyle(colorScheme == .dark ? .white.opacity(0.7) : .black.opacity(0.6))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.momentsPressSubtle)
    }
}

struct SearchUserRow: View {
    let user: AppUser
    let onSelect: (AppUser) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: {
            // No se crea nada aquí: el chat se abre como borrador y solo se
            // persiste cuando el usuario envía el primer mensaje.
            onSelect(user)
        }) {
            HStack(spacing: 14) {
                AsyncProfileImageView(userId: user.id)
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 2) {
                    Text(user.username)
                        .font(.system(size: legacyPoppinsSize(16), weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? .white : .black)

                    Text("messaging.tapToStartConversation")
                        .font(.system(size: legacyPoppinsSize(14)))
                        .foregroundStyle(colorScheme == .dark ? .white.opacity(0.8) : .black.opacity(0.7))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "plus.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Color(hex: "007AFF"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.momentsPressSubtle)
    }
}

// MARK: - Glassmorphic Conversation Row
struct GlassmorphicConversationRow: View {
    let conversation: Conversation
    let participantState: InboxParticipantState?
    let draftText: String
    let groupMemberIds: [String]
    let profileZoomNamespace: Namespace.ID
    let onOpenProfile: () -> Void
    let onTap: () -> Void
    var listInteraction: ConversationListInteraction? = nil
    /// Botón "Reproducir" del ver una vez; nil → abre el chat como la fila.
    var onPlayViewOnce: (() -> Void)? = nil
    var isPreparingViewOnce = false
    let onNeedsParticipantState: () -> Void
    @Environment(\.colorScheme) var colorScheme

    @State private var storyRoute: MessagingStoryRoute?

    private var isOtherParticipantUnavailable: Bool { participantState?.isUnavailable ?? false }
    private var isOtherParticipantBlockedByCurrentUser: Bool { participantState?.isBlockedByCurrentUser ?? false }

    private var displayUsername: String {
        let fallback = conversation.otherParticipantUsername ?? NSLocalizedString("messaging.user.default", comment: "Default user name")
        let resolved = participantState?.username.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return resolved.isEmpty ? fallback : resolved
    }

    /// Miembros del grupo excepto el visor. Bloqueos/audiencia los filtra el resolver (como 1:1).
    private var groupStoryMemberIds: [String] {
        let uid = Auth.auth().currentUser?.uid
        return groupMemberIds.filter { !$0.isEmpty && $0 != uid }
    }

    var body: some View {
        HStack(spacing: 12) {
            conversationAvatar

            rowContent
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onAppear {
            onNeedsParticipantState()
        }
        .onChange(of: conversation.otherParticipantId) { _, _ in
            onNeedsParticipantState()
        }
        .onChange(of: participantState?.isUnavailable) { _, unavailable in
            if unavailable == true { storyRoute = nil }
        }
        .fullScreenCover(item: $storyRoute) { route in
            // ≡ FeedPresentationModifier: StoriesView exige FirestoreService (+ Auth) en el environment.
            Group {
                if route.ringUserIds.count > 1 {
                    StoriesView(startAtUserId: route.id, ringNavigationUserIds: route.ringUserIds)
                } else {
                    StoriesView(startWithUserId: .constant(route.id))
                }
            }
            .environmentObject(FirestoreService.shared)
            .ignoresSafeArea(.keyboard)
        }
    }

    @ViewBuilder
    private var conversationAvatar: some View {
        if conversation.isGroup {
            GroupStoryRingAvatarView(
                memberUserIds: groupStoryMemberIds,
                groupName: conversation.otherParticipantUsername ?? "",
                groupImage: conversation.otherParticipantProfileImagePath ?? "",
                size: 56,
                lineWidth: 2.5,
                hapticsEnabled: true
            ) { hasStory, startUserId, ringUserIds in
                if hasStory, let startUserId, !startUserId.isEmpty {
                    storyRoute = MessagingStoryRoute(id: startUserId, ringUserIds: ringUserIds)
                } else {
                    onTap()
                }
            }
        } else if isOtherParticipantUnavailable && !isOtherParticipantBlockedByCurrentUser {
            // Sin historia → abrir conversación (no perfil)
            Button(action: onTap) {
                ProfileUnavailableAvatar(size: 56)
                    .userProfileZoomSource(
                        userId: conversation.otherParticipantId,
                        namespace: profileZoomNamespace,
                        cornerRadius: 28
                    )
            }
            .buttonStyle(PlainButtonStyle())
        } else {
            StoryRingAvatarView(
                userId: conversation.otherParticipantId,
                size: 56,
                lineWidth: 2.5,
                isOwnStory: false,
                hapticsEnabled: true,
                profileZoomNamespace: profileZoomNamespace
            ) { hasStory in
                if hasStory && !isOtherParticipantBlockedByCurrentUser {
                    storyRoute = MessagingStoryRoute(id: conversation.otherParticipantId)
                } else {
                    // Sin historia (o bloqueado) → abrir el chat
                    onTap()
                }
            }
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        // La capa de gestos de la fila tapa todo el contenido: el botón de ver una vez
        // se dibuja por encima de ella para recibir su propio toque (el hueco reserva su sitio).
        let liftsViewOnceAction = listInteraction != nil
            && conversation.showsViewOnceInboxPlayButton(for: Auth.auth().currentUser?.uid ?? "")
        let content = HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                usernameRow
                messagePreviewRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if liftsViewOnceAction {
                conversationTrailingIndicator.hidden()
            } else {
                conversationTrailingIndicator
            }
        }

        if let listInteraction {
            ZStack(alignment: .trailing) {
                content
                ProfileMomentThumbnailGestureOverlay(
                    onTap: listInteraction.onTap,
                    onLongPress: listInteraction.onLongPress,
                    onPressingChanged: listInteraction.onPressingChanged
                )
                if liftsViewOnceAction {
                    conversationTrailingIndicator
                }
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private var usernameRow: some View {
        let label = HStack(spacing: 4) {
            Text(displayUsername)
                .font(.system(size: 16, weight: .semibold))
                .strikethrough(!conversation.isGroup && isOtherParticipantUnavailable && !isOtherParticipantBlockedByCurrentUser, color: colorScheme == .dark ? .white.opacity(0.55) : .black.opacity(0.45))
                .foregroundStyle((colorScheme == .dark ? Color.white : Color.black).opacity(!conversation.isGroup && isOtherParticipantUnavailable ? 0.72 : 1.0))

            if !conversation.isGroup && !isOtherParticipantUnavailable {
                VerifiedBadgeView(userId: conversation.otherParticipantId, size: 14)
            }

            if conversation.isPinned == true {
                Image(systemName: "pin.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.blue)
            }

            let muteUserId = Auth.auth().currentUser?.uid
            let muteDeadline = muteUserId.flatMap { conversation.mutedUntil?[$0] }
            TimelineView(.explicit(([Date()] + (muteDeadline.map { [$0] } ?? [])).sorted())) { timeline in
                if conversation.isMuted(for: muteUserId, at: timeline.date) {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                }
            }
        }

        if listInteraction == nil {
            // Tap en nombre abre el chat (el avatar con historia abre story)
            Button(action: onTap) {
                label
            }
            .buttonStyle(PlainButtonStyle())
        } else {
            label
        }
    }

    @ViewBuilder
    private var messagePreviewRow: some View {
        let cleanDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsUnavailablePreview = isOtherParticipantUnavailable && !isOtherParticipantBlockedByCurrentUser
        let currentUserId = Auth.auth().currentUser?.uid ?? ""
        let isUnread = !(conversation.readStatus[currentUserId] ?? true)
        let isOwnLastMessage = conversation.isOwnLastMessage(for: currentUserId)
        // Borrador no tapa mensajes recibidos ni no leídos: solo si el último es tuyo (o aún no hay sender).
        let showsDraftPreview = !showsUnavailablePreview
            && !cleanDraft.isEmpty
            && !isUnread
            && (isOwnLastMessage || conversation.lastMessageSenderId == nil)

        let resolvedPreview: String = {
            if showsDraftPreview {
                return String(
                    format: NSLocalizedString("chat.draft.preview", comment: "Draft conversation preview"),
                    cleanDraft
                )
            } else if let reaction = conversation.lastMessageReaction,
                      isOwnLastMessage {
                return "\(reaction.emoji) " + NSLocalizedString("chat.preview.reacted", comment: "Reacted to your message")
            } else if conversation.unreadCount >= 2 {
                let format = NSLocalizedString("chat.unreadCount.preview", comment: "X new messages preview")
                if format == "chat.unreadCount.preview" {
                    return String(format: "%d mensajes nuevos", conversation.unreadCount)
                }
                return String(format: format, conversation.unreadCount)
            } else if isOwnLastMessage,
                      let seenAt = conversation.lastMessageSeenAt?[conversation.otherParticipantId] {
                // «Visto hace 5 min» como una sola frase; «Visto ahora» si aún no ha pasado un minuto.
                if MomentsFormat.isJustNow(seenAt) {
                    return NSLocalizedString("chat.seen.justNow", comment: "Seen just now")
                }
                return String(
                    format: NSLocalizedString("chat.seen.ago", comment: "Seen %@ ago, short elapsed time"),
                    MomentsFormat.relativeTime(from: seenAt, style: .compact)
                )
            } else if isOwnLastMessage {
                return NSLocalizedString("chat.status.sent", comment: "Sent")
            } else {
                return conversation.inboxMessagePreview(for: currentUserId)
            }
        }()

        let previewColor: Color = {
            if showsDraftPreview { return Color(hex: "3F6F8F") }
            if isUnread { return colorScheme == .dark ? .white : .black }
            return colorScheme == .dark ? .white.opacity(0.6) : .black.opacity(0.5)
        }()

        let secondaryColor = colorScheme == .dark ? Color.white.opacity(0.45) : Color.black.opacity(0.38)
        // La fila «Visto hace…» ya lleva el tiempo dentro de la frase: sin hora relativa suelta al lado.
        let showsSeenPhrase = !showsUnavailablePreview
            && !showsDraftPreview
            && !(conversation.lastMessageReaction != nil && isOwnLastMessage)
            && conversation.unreadCount < 2
            && isOwnLastMessage
            && conversation.lastMessageSeenAt?[conversation.otherParticipantId] != nil
        let relativeTime = MomentsFormat.relativeTime(from: conversation.timestamp, style: .compact)

        // Ver una vez recibido sin abrir: "Ver foto"/"Ver vídeo" destacado, como un no leído.
        let emphasizesViewOnce = !showsDraftPreview && conversation.showsViewOnceInboxPlayButton(for: currentUserId)

        let row = HStack(spacing: 6) {
            Text(
                showsUnavailablePreview
                    ? NSLocalizedString("messaging.profileUnavailable.preview", comment: "Unavailable profile preview")
                    : resolvedPreview
            )
            .font(.system(size: 14, weight: ((isUnread || emphasizesViewOnce) && !showsDraftPreview) ? .semibold : .regular))
            .foregroundStyle(emphasizesViewOnce ? (colorScheme == .dark ? .white : .black) : previewColor)
            .lineLimit(1)
            .layoutPriority(-1)

            if !showsSeenPhrase {
                Text(relativeTime)
                    .font(.system(size: 14))
                    .foregroundStyle(secondaryColor)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }

        if listInteraction == nil {
            Button(action: onTap) {
                row
            }
            .buttonStyle(PlainButtonStyle())
        } else {
            row
        }
    }

    @ViewBuilder
    private var conversationTrailingIndicator: some View {
        let currentUserId = Auth.auth().currentUser?.uid ?? ""
        let isUnread = !(conversation.readStatus[currentUserId] ?? true)

        if conversation.showsViewOnceInboxPlayButton(for: currentUserId) {
            ChatViewOnceInboxAction(
                isVideo: conversation.lastMessageType == .viewOnceVideo,
                tintColor: ChatWallpaper.cachedBubbleColor(conversationId: conversation.id ?? ""),
                isLoading: isPreparingViewOnce,
                action: onPlayViewOnce ?? onTap
            )
        } else if conversation.vanishModeActive == true {
            ChatVanishInboxIndicator(isUnread: isUnread)
        } else if isUnread {
            Circle()
                .fill(Color(hex: "007AFF"))
                .frame(width: 10, height: 10)
                .overlay(
                    Circle()
                        .stroke(colorScheme == .dark ? Color.black : Color.white, lineWidth: 2)
                )
        }
    }

}

// Nueva conversación — pantalla completa
struct GlassmorphicNewConversationView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: MessagingViewModel
    @FocusState private var isSearchFocused: Bool
    @Namespace private var profileZoomNamespace
    @State private var searchText = ""
    @State private var showingUserProfile: AppUser?
    @State private var showingGroupCreation = false
    let onConversationCreated: (NewConversationRoute?) -> Void

    private var adaptiveColors: AdaptiveColors {
        AdaptiveColors(colorScheme: colorScheme)
    }

    var body: some View {
        ZStack {
            GlassmorphicBackground(adaptiveColors: adaptiveColors)

            VStack(spacing: 0) {
                Button { showingGroupCreation = true } label: {
                    Label(NSLocalizedString("groups.create", comment: ""), systemImage: "person.3.fill")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 14)
                }.buttonStyle(.plain)
                newConversationToField
                newConversationUserList
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .chatInteractivePopEnabled()
        .toolbar(.hidden, for: .tabBar)
        .momentsFloatingTabBarHidden()
        .toolbar { newConversationToolbarContent }
        .navigationDestination(isPresented: $showingGroupCreation) {
            NewGroupView { conversation in onConversationCreated(.conversation(conversation)) }
        }
        .navigationDestination(item: $showingUserProfile) { user in
            UserProfileView(userId: user.id)
                .userProfileZoomDestination(userId: user.id, namespace: profileZoomNamespace)
        }
        .onAppear {
            viewModel.searchUsers(query: "")
        }
        .onChange(of: searchText) { _, newValue in
            viewModel.searchUsers(query: newValue)
        }
    }

    @ToolbarContentBuilder
    private var newConversationToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            ProfileChromeIconButton(
                systemName: "chevron.left",
                foregroundColor: adaptiveColors.primary,
                preset: .navigationBack,
                action: { dismiss() }
            )
        }
        .chatHideSharedBackgroundIfAvailable()

        ToolbarItem(placement: .principal) {
            Text("messaging.new.title")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(adaptiveColors.primary)
        }
    }

    private var newConversationToField: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("messaging.new.to")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(adaptiveColors.primary)

                TextField("messaging.new.searchPlaceholder", text: $searchText)
                    .font(.system(size: 16))
                    .foregroundStyle(adaptiveColors.primary)
                    .focused($isSearchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        viewModel.searchUsers(query: "")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(adaptiveColors.secondary)
                    }
                    .buttonStyle(.momentsPressSubtle)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
                .overlay(adaptiveColors.secondary.opacity(0.2))
        }
    }

    @ViewBuilder
    private var newConversationUserList: some View {
        if let errorMessage = viewModel.errorMessage {
            Text(errorMessage)
                .font(.system(size: 14))
                .foregroundStyle(.red.opacity(0.9))
                .padding(.horizontal, 16)
                .padding(.top, 12)
        }

        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            MessagingSectionHeader(title: "messaging.new.suggestions", adaptiveColors: adaptiveColors)
        }

        List {
            Section {
                if viewModel.suggestedUsers.isEmpty && searchText.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView()
                            .padding(.vertical, 24)
                        Spacer()
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else if viewModel.suggestedUsers.isEmpty && !searchText.isEmpty {
                    newConversationEmptyResults
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(viewModel.suggestedUsers) { user in
                        NewConversationUserRow(
                            user: user,
                            profileZoomNamespace: profileZoomNamespace,
                            onOpenProfile: { showingUserProfile = user },
                            onSelect: { openConversation(with: user) }
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .messagingListEdgeToEdge()
        .chatScrollEdgeEffect()
        .scrollDismissesKeyboard(.interactively)
    }

    private var newConversationEmptyResults: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.slash")
                .font(.system(size: 32))
                .foregroundStyle(adaptiveColors.secondary.opacity(0.5))

            Text("messaging.noResults")
                .font(.system(size: legacyPoppinsSize(15), weight: .semibold))
                .foregroundStyle(adaptiveColors.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private func openConversation(with user: AppUser) {
        guard let userId = Auth.auth().currentUser?.uid else { return }

        viewModel.startConversation(with: user, from: userId, initialMessage: nil) { conversation in
            Task { @MainActor in
                if let presentation = await viewModel.consumeProfileMessagePresentation(
                    conversation: conversation,
                    for: user,
                    from: userId
                ) {
                    switch presentation.destination {
                    case .conversation(let resolvedConversation):
                        onConversationCreated(.conversation(resolvedConversation))
                    case .pendingChat(let context):
                        onConversationCreated(.pending(context))
                    }
                }
            }
        }
    }
}

private struct NewConversationUserRow: View {
    let user: AppUser
    let profileZoomNamespace: Namespace.ID
    let onOpenProfile: () -> Void
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onOpenProfile) {
                AsyncProfileImageView(userId: user.id)
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                    .userProfileZoomSource(
                        userId: user.id,
                        namespace: profileZoomNamespace,
                        cornerRadius: 28
                    )
            }
            .buttonStyle(.momentsPressSubtle)

            Button(action: onSelect) {
                Text(user.username)
                    .font(.system(size: legacyPoppinsSize(16), weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? .white : .black)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momentsPressSubtle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct MessagingInboxTitleDisplayMode: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .navigationBarTitleDisplayMode(.large)
                .toolbarTitleDisplayMode(.large)
        } else {
            content.navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Message Composer View
struct MessagingView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            MessagingView(targetConversationId: .constant(nil))
                .environmentObject(AuthService())
                .environmentObject(MessagingViewModel())
        }
    }
}
