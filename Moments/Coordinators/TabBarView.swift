import SwiftUI
import FirebaseAuth

private struct EchoInvitationRoute: Identifiable {
    let echoId: String

    var id: String { echoId }
}

private struct NovaTabGlyph: View {
    let size: CGFloat
    var color: Color = .primary

    var body: some View {
        NovaBrandIcon(size: size, color: color)
    }
}

// MARK: - Tab Selection Type (iOS 26+)
// Using an enum allows mixing Tab(value:) with Tab(role: .search, value:)
@available(iOS 26.0, *)
enum AppTab: Hashable {
    case home
    case messages
    case create
    case explore
    case profile
}

struct TabBarView: View {
    @StateObject private var authService = AuthService()
    @StateObject private var exploreViewModel = ExploreViewModel()
    @StateObject private var navigationService = NotificationNavigationService.shared
    @StateObject private var firestoreService = FirestoreService.shared
    @StateObject private var tabBarMinimize = TabBarMinimizeController()
    @StateObject private var messagingViewModel = MessagingViewModel()
    @StateObject private var sharedInbox = SharedInboxCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var groupInviteLink: GroupInviteLink?
    @State private var selectedTab: Int = 0
    @State private var previousSelectedTab: Int = 0
    @State private var showCreatorView: Bool = false
    @State private var isCreatingStory: Bool = false
    @State private var openCreatorInStoryMode: Bool = false
    @State private var hasPreloadedExplore: Bool = false
    @State private var showEchoInvitation: Bool = false
    @State private var pendingEchoId: String = ""
    @State private var echoInvitationRoute: EchoInvitationRoute?
    @State private var showEchoViewer: Bool = false
    @State private var messagesTargetConversationId: String? = nil
    @StateObject private var tabRootVisibility = MomentsTabRootVisibility()
    @StateObject private var tabSwipe = MomentsTabSwipeState()
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        ZStack {
            Group {
                if shouldShowMainApp {
                    MomentsToolbarVerticalEdgeProvider { _ in
                        MomentsTabSwipeContainer(
                            selectedTab: $selectedTab,
                            previousSelectedTab: $previousSelectedTab,
                            state: tabSwipe,
                            roots: tabRootVisibility
                        ) { close in
                            // El creador de siempre, a la izquierda de Inicio.
                            CreatorView(
                                isCreatingStory: $isCreatingStory,
                                showCreatorView: Binding(get: { true }, set: { isOpen in if !isOpen { close() } }),
                                openInStoryMode: true
                            )
                            .environmentObject(authService)
                        } content: {
                        Group {
                            if #available(iOS 26.0, *) {
                                ModernTabView(
                                    selectedTab: $selectedTab,
                                    previousSelectedTab: $previousSelectedTab,
                                    showCreatorView: $showCreatorView,
                                    isCreatingStory: $isCreatingStory,
                                    openCreatorInStoryMode: $openCreatorInStoryMode,
                                    hasPreloadedExplore: $hasPreloadedExplore,
                                    showEchoInvitation: $showEchoInvitation,
                                    pendingEchoId: $pendingEchoId,
                                    showEchoViewer: $showEchoViewer,
                                    messagesTargetConversationId: $messagesTargetConversationId,
                                    exploreViewModel: exploreViewModel,
                                    authService: authService,
                                    navigationService: navigationService,
                                    messagingViewModel: messagingViewModel,
                                    onEchoInvitationRoute: { echoId in
                                        echoInvitationRoute = EchoInvitationRoute(echoId: echoId)
                                    }
                                )
                            } else {
                                legacyTabView
                            }
                        }
                        }
                        .environment(\.momentsTabRootVisibility, tabRootVisibility)
                        .environmentObject(tabBarMinimize)
                        .environmentObject(messagingViewModel)
                        .environmentObject(firestoreService)
                        .overlay {
                            // Pill: abajo, o rail vertical si toolbarVerticalEdge ≠ nil.
                            MomentsTabBarSwipeFade(state: tabSwipe) {
                                MomentsFloatingTabBar(
                                    selectedTab: $selectedTab,
                                    showCreatorView: $showCreatorView,
                                    previousSelectedTab: $previousSelectedTab,
                                    minimize: tabBarMinimize
                                )
                            }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowMessages"))) { _ in
                            selectedTab = 1
                            tabBarMinimize.expand()
                        }
                        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("NavigateToConversation"))) { notification in
                            if let conversationId = notification.object as? String, !conversationId.isEmpty {
                                messagesTargetConversationId = conversationId
                            }
                            selectedTab = 1
                            tabBarMinimize.expand()
                        }
                    }
                } else {
                    LoginView()
                        .environmentObject(authService)
                }
            }
            .id(authRootIdentity)

            if let route = echoInvitationRoute {
                EchoInvitationView(
                    echoId: route.echoId,
                    onDismiss: {
                        echoInvitationRoute = nil
                        showEchoInvitation = false
                        pendingEchoId = ""
                    },
                    onAccept: { echoId in
                        pendingEchoId = echoId
                        showEchoViewer = true
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
                .zIndex(1000)
            }

            // Gota del pull-to-refresh (iOS 26+): una sola, por encima de todo.
            if shouldShowMainApp, #available(iOS 26.0, *) {
                MomentRefreshGota(state: .shared)
                    .zIndex(4000)
                    .allowsHitTesting(false)
            }
        }
        .offlineBannerOverlay()
        .adsConsentFlow(user: shouldShowMainApp ? authService.currentUser : nil)
        .onAppear {
            if shouldShowMainApp {
                InAppNotificationService.shared.startListing()
            }
        }
        .onChange(of: authRootIdentity) { _, _ in
            if shouldShowMainApp {
                InAppNotificationService.shared.startListing()
            } else {
                InAppNotificationService.shared.stopListening()
            }
        }
        .sheet(item: Binding(get: { shouldShowMainApp ? groupInviteLink : nil }, set: { groupInviteLink = $0 })) { link in
            GroupJoinLinkView(link: link,
                onJoined: { AppRouter.shared.navigate(to: .conversation(id: link.groupId)) },
                onViewRequests: {
                    GroupRequestsNavigation.shared.pendingSent = true
                    AppRouter.shared.navigate(to: .showMessages)
                })
        }
        .fullScreenCover(item: Binding(
            get: { shouldShowMainApp ? sharedInbox.request : nil },
            set: { if $0 == nil { sharedInbox.finish() } }
        )) { request in
            SharedInboxDestinationView(request: request) { sharedInbox.finish() }
                .environmentObject(authService)
        }
        .overlay {
            if sharedInbox.isPreparing {
                ProgressView()
                    .controlSize(.large)
                    .padding(28)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .alert(
            NSLocalizedString("sharedInbox.error", comment: ""),
            isPresented: Binding(
                get: { sharedInbox.failureMessage != nil },
                set: { if !$0 { sharedInbox.failureMessage = nil } }
            )
        ) {
            Button(NSLocalizedString("common.ok", comment: ""), role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .sharedInboxWillPresent)) { _ in
            showCreatorView = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, shouldShowMainApp { sharedInbox.checkPending() }
        }
        .onChange(of: shouldShowMainApp) { _, isReady in
            if isReady { sharedInbox.checkPending() }
        }
        .onOpenURL { url in
            if sharedInbox.handle(url: url) { return }
            IncognitoModeService.shared.handlePendingAppGroupActionIfNeeded()
            // ✅ Manejar deep links desde el widget y QR (Lógica extraída)
            handleDeepLink(url)
        }
    }

    private var shouldShowMainApp: Bool {
        authService.isLoggedIn && authService.authState == .authenticated
    }

    private var authRootIdentity: String {
        let userId = authService.currentFirebaseUser?.uid ?? "guest"

        switch authService.authState {
        case .loading, .verifyingAccount, .unauthenticated:
            // Conservar la navegación y los campos mientras se crea/verifica la sesión.
            return "authentication"
        case .authenticated:
            return "authenticated-\(userId)"
        case .deactivated:
            return "deactivated-\(userId)"
        case .suspended(let reason, let expiresAt):
            return "suspended-\(userId)-\(reason ?? "none")-\(expiresAt?.timeIntervalSince1970 ?? 0)"
        }
    }
    

// MARK: - Modern Tab View (iOS 26+ — owns @State modernTab: AppTab)
@available(iOS 26.0, *)
struct ModernTabView: View {
    @Binding var selectedTab: Int
    @Binding var previousSelectedTab: Int
    @Binding var showCreatorView: Bool
    @Binding var isCreatingStory: Bool
    @Binding var openCreatorInStoryMode: Bool
    @Binding var hasPreloadedExplore: Bool
    @Binding var showEchoInvitation: Bool
    @Binding var pendingEchoId: String
    @Binding var showEchoViewer: Bool
    @Binding var messagesTargetConversationId: String?
    @ObservedObject var exploreViewModel: ExploreViewModel
    @ObservedObject var authService: AuthService
    @ObservedObject var navigationService: NotificationNavigationService
    @ObservedObject var messagingViewModel: MessagingViewModel
    var onEchoInvitationRoute: (String) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    // This struct owns modernTab so @available is not needed on a stored property
    @State private var modernTab: AppTab = .home

    private var tabIconActiveColor: Color {
        colorScheme == .dark ? .white : Color(hex: "0B1215")
    }

    private var tabIconInactiveColor: Color {
        colorScheme == .dark ? .white.opacity(0.62) : Color(hex: "0B1215").opacity(0.62)
    }

    var body: some View {
        TabView(selection: Binding(
            get: { modernTab },
            set: { newTab in
                if newTab == .create {
                    HapticManager.shared.mediumImpact()
                    showCreatorView = true
                    isCreatingStory = true
                } else if newTab == .home && modernTab == .home {
                    HapticManager.shared.lightImpact()
                    NotificationCenter.default.post(name: NSNotification.Name("ScrollFeedToTop"), object: nil)
                } else {
                    HapticManager.shared.selection()
                    modernTab = newTab
                    selectedTab = appTabToInt(newTab)
                    previousSelectedTab = selectedTab
                }
            }
        )) {
            Tab(NSLocalizedString("tabBar.home", comment: ""), systemImage: "house", value: AppTab.home) {
                NavigationStack {
                    FeedView(showCreatorView: $showCreatorView)
                        .momentsTabSwipeRoot(0)
                }
                .environmentObject(authService)
                .hideNativeTabBar()
            }
            Tab(NSLocalizedString("messaging.title", comment: ""), systemImage: "paperplane", value: AppTab.messages) {
                MessagingView(targetConversationId: $messagesTargetConversationId)
                .environmentObject(authService)
                .environmentObject(messagingViewModel)
                .environmentObject(FirestoreService.shared)
                .hideNativeTabBar()
            }
            Tab("", systemImage: "camera.aperture", value: AppTab.create) {
                Color.clear
                    .hideNativeTabBar()
            }
            // Explore: custom floating bar (no native .search role chrome)
            Tab(NSLocalizedString("tabBar.explore", comment: ""), systemImage: "magnifyingglass", value: AppTab.explore) {
                ExploreView(isTabActive: modernTab == .explore)
                    .environmentObject(exploreViewModel)
                    .hideNativeTabBar()
            }
            Tab(NSLocalizedString("tabBar.profile", comment: ""), systemImage: "person", value: AppTab.profile) {
                NavigationStack {
                    ProfileView(selectedTab: $selectedTab)
                        .momentsTabSwipeRoot(4)
                }
                .hideNativeTabBar()
            }
        }
        .tabViewStyle(.automatic)
        .tint(.primary)
        // Native tab bar hidden — MomentsFloatingTabBar en el overlay padre.
        .toolbarVisibility(.hidden, for: .tabBar)
        .environmentObject(authService)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .fullScreenCover(isPresented: $showCreatorView) {
            CreatorView(
                isCreatingStory: $isCreatingStory,
                showCreatorView: $showCreatorView,
                initialSticker: nil,
                openInStoryMode: openCreatorInStoryMode
            )
            .onDisappear { openCreatorInStoryMode = false }
        }
        .setupTabBarHandlers(
            selectedTab: $selectedTab,
            previousSelectedTab: $previousSelectedTab,
            showCreatorView: $showCreatorView,
            isCreatingStory: $isCreatingStory,
            openCreatorInStoryMode: $openCreatorInStoryMode,
            hasPreloadedExplore: $hasPreloadedExplore,
            showEchoInvitation: $showEchoInvitation,
            pendingEchoId: $pendingEchoId,
            showEchoViewer: $showEchoViewer,
            exploreViewModel: exploreViewModel,
            navigationService: navigationService,
            onEchoInvitationRoute: onEchoInvitationRoute
        )
        // Keep modernTab in sync when navigationService changes selectedTab
        .onChange(of: selectedTab) { _, newInt in
            modernTab = intToAppTab(newInt)
        }
    }

    private func appTabToInt(_ tab: AppTab) -> Int {
        switch tab {
        case .home:     return 0
        case .messages: return 1
        case .create:   return 2
        case .explore:  return 3
        case .profile:  return 4
        }
    }

    private func intToAppTab(_ int: Int) -> AppTab {
        switch int {
        case 0: return .home
        case 1: return .messages
        case 2: return .create
        case 3: return .explore
        case 4: return .profile
        default: return .home
        }
    }
}
    // MARK: - Legacy Tab View (iOS < 26)
    private var legacyTabView: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                FeedView(showCreatorView: $showCreatorView)
                    .momentsTabSwipeRoot(0)
            }
            .hideNativeTabBar()
            .tag(0)
            MessagingView(targetConversationId: $messagesTargetConversationId)
            .environmentObject(messagingViewModel)
            .environmentObject(firestoreService)
            .hideNativeTabBar()
            .tag(1)
            Color.clear.hideNativeTabBar().tag(2)
            ExploreView(isTabActive: selectedTab == 3)
                .environmentObject(exploreViewModel)
                .hideNativeTabBar()
                .tag(3)
            NavigationStack {
                ProfileView(selectedTab: $selectedTab)
                    .momentsTabSwipeRoot(4)
            }
            .hideNativeTabBar()
            .tag(4)
        }
        .toolbar(.hidden, for: .tabBar)
        .environmentObject(authService)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .setupTabBarHandlers(
            selectedTab: $selectedTab,
            previousSelectedTab: $previousSelectedTab,
            showCreatorView: $showCreatorView,
            isCreatingStory: $isCreatingStory,
            openCreatorInStoryMode: $openCreatorInStoryMode,
            hasPreloadedExplore: $hasPreloadedExplore,
            showEchoInvitation: $showEchoInvitation,
            pendingEchoId: $pendingEchoId,
            showEchoViewer: $showEchoViewer,
            exploreViewModel: exploreViewModel,
            navigationService: navigationService,
            onEchoInvitationRoute: { echoId in
                echoInvitationRoute = EchoInvitationRoute(echoId: echoId)
            }
        )
    }

    // ✅ NUEVO: Manejador de Deep Links extraído para evitar errores de compilador
    private func handleDeepLink(_ url: URL) {
        if let link = GroupInviteLink(url) { groupInviteLink = link; return }
        // ✅ 1. Manejar esquemas personalizados (moments:// o glowsy://)
        if let scheme = url.scheme, (scheme == "moments" || scheme == "glowsy") {
            handleCustomScheme(url)
            return
        }
        
        // ✅ 2. Manejar Universal Links (https://moments.app o https://momentsapp.app)
        if let scheme = url.scheme, scheme == "https", let host = url.host {
            let normalizedHost = host.lowercased()
            let supportedHosts: Set<String> = [
                "moments.app",
                "www.moments.app",
                "momentsapp.app",
                "www.momentsapp.app"
            ]
            
            if supportedHosts.contains(normalizedHost) {
                handleUniversalLink(url)
                return
            }
        }
    }
    
    private func handleCustomScheme(_ url: URL) {
        let host = url.host
        let path = url.path
        
        if host == "moment", url.pathComponents.count > 1 {
            // glowsy://moment/ID  ·  glowsy://moment/ID?a=authorId (mismo query que el share web)
            let momentId = url.pathComponents[1]
            guard FirestoreID.isValid(momentId) else { return }
            AppRouter.shared.navigate(to: .moment(id: momentId, authorId: shareAuthorId(from: url)))
        } else if host == "story", path == "/create" {
            // Abrir creator en modo historia
            openCreatorInStoryMode = true
            showCreatorView = true
            isCreatingStory = true
        } else if url.host == "profile" {
            // Manejo de perfiles
            if url.path == "/visits" {
                // Abrir perfil propio y mostrar visitas
                selectedTab = 4
                AppRouter.shared.navigate(to: .showProfileVisits)
            } else if url.pathComponents.count > 1 {
                // Es un perfil de usuario: glowsy://profile/username
                let username = url.lastPathComponent
                
                // Resolver ID de usuario y navegar
                firestoreService.fetchUserByUsername(username) { result in
                    switch result {
                    case .success(let user):
                        DispatchQueue.main.async {
                            AppRouter.shared.navigate(to: .showUserProfile(userId: user.id))
                        }
                    case .failure(let error):
                        AppLog.debug("Error resolving username from deep link: \(error.localizedDescription)")
                    }
                }
            }
        } else if url.host == "messages" {
            // Abrir mensajes
            AppRouter.shared.navigate(to: .showMessages)
        } else if url.host == "notifications" {
            // Abrir notificaciones
            AppRouter.shared.navigate(to: .showNotifications)
        } else if host == "stories" {
            // Abrir feed y mostrar historias
            AppRouter.shared.navigate(to: .showStories)
        } else if host == "incognito", path == "/pause" {
            IncognitoModeService.shared.pauseFromLiveActivity()
        }
    }
    
    private func handleUniversalLink(_ url: URL) {
        let pathComponents = url.pathComponents
        
        // Formato esperado: https://moments.app/moment/ID o https://momentsapp.app/moment/ID
        if pathComponents.count >= 3 && pathComponents[1] == "moment" {
            let momentId = pathComponents[2]
            guard FirestoreID.isValid(momentId) else { return }
            let authorId = shareAuthorId(from: url)
            AppRouter.shared.navigate(to: .moment(id: momentId, authorId: authorId))
        }
    }

    /// Query `a` del share (`https://momentsapp.app/moment/{id}?a={authorId}`).
    private func shareAuthorId(from url: URL) -> String {
        let authorId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "a" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return FirestoreID.isValid(authorId) ? authorId : ""
    }
}

// MARK: - Custom Tab Bar según Human Interface Guidelines
struct CustomTabBar: View {
    @Binding var selectedTab: Int
    @Binding var showCreatorView: Bool
    @Binding var previousSelectedTab: Int
    @Environment(\.colorScheme) var colorScheme
    @ObservedObject private var badgeService = NotificationBadgeService.shared
    
    // Colores según HIG: activo usa el color del sistema, inactivo con opacidad
    private var activeColor: Color {
        colorScheme == .dark ? .white : Color(hex: "0B1215")
    }
    
    private var inactiveColor: Color {
        colorScheme == .dark ? .white.opacity(0.62) : Color(hex: "0B1215").opacity(0.62)
    }
    
    var body: some View {
        HStack(spacing: 0) {
            // Tab 0: Home
            TabBarItem(
                icon: "house",
                title: NSLocalizedString("tabBar.home", comment: "Home tab title"),
                isSelected: selectedTab == 0,
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                usesSystemIcon: true
            ) {
                if selectedTab == 0 {
                    // ✅ NUEVO: Si ya está en Home, scroll al inicio y refrescar
                    HapticManager.shared.lightImpact()
                    NotificationCenter.default.post(name: NSNotification.Name("ScrollFeedToTop"), object: nil)
                } else {
                    HapticManager.shared.selection()
                    selectedTab = 0
                }
            }
            
            // Tab 1: Messages
            TabBarItem(
                icon: "paperplane",
                title: NSLocalizedString("messaging.title", comment: "Messages tab title"),
                isSelected: selectedTab == 1,
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                usesSystemIcon: true,
                forceFill: badgeService.unreadMessagesCount > 0,
                unreadMessagesCount: badgeService.unreadMessagesCount
            ) {
                HapticManager.shared.selection()
                selectedTab = 1
            }
            
            // Botón central de crear integrado en la tab bar
            CreateButton(
                showCreatorView: $showCreatorView,
                selectedTab: $selectedTab,
                previousSelectedTab: $previousSelectedTab
            )
            .scaleEffect(selectedTab == 2 ? 1.1 : 1.0)
            .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: selectedTab), value: selectedTab)
            
            // Tab 3: Explore
            TabBarItem(
                icon: "magnifyingglass",
                title: NSLocalizedString("tabBar.explore", comment: "Explore tab title"),
                isSelected: selectedTab == 3,
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                usesSystemIcon: true
            ) {
                HapticManager.shared.selection()
                selectedTab = 3
            }
            
            // Tab 4: Profile
            TabBarItem(
                icon: "person",
                title: NSLocalizedString("tabBar.profile", comment: "Profile tab title"),
                isSelected: selectedTab == 4,
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                usesSystemIcon: true
            ) {
                HapticManager.shared.selection()
                selectedTab = 4
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8) // Padding vertical según HIG
    }
}

// MARK: - Tab Bar Item según Human Interface Guidelines
struct TabBarItem: View {
    let icon: String
    let title: String
    let isSelected: Bool
    let activeColor: Color
    let inactiveColor: Color
    let usesSystemIcon: Bool
    var forceFill: Bool = false
    /// Si > 0, muestra badge (resumen → puntito). Home/perfil no pasan conteo.
    var unreadMessagesCount: Int = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                // Icono: tamaño estándar según HIG
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if usesSystemIcon {
                            Image(systemName: icon)
                                .symbolVariant((isSelected || forceFill) ? .fill : .none)
                                .foregroundStyle(isSelected ? activeColor : inactiveColor)
                                .font(.system(size: 22, weight: isSelected ? .semibold : .regular))
                        } else {
                            NovaTabGlyph(
                                size: 22,
                                color: isSelected ? activeColor : inactiveColor
                            )
                        }
                    }
                    if unreadMessagesCount > 0 {
                        CollapsingMessagesUnreadBadge(count: unreadMessagesCount)
                            .offset(x: 5, y: 3)
                    }
                }

                // Etiqueta: siempre visible según HIG
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? activeColor : inactiveColor)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle()) // Área de toque completa según HIG
        }
        .buttonStyle(.momentsPress(haptic: .none))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// Badge rojo de mensajes: una sola cápsula que crece (conteo) y encoge (círculo).
/// Usado por tab bar docked y por `MomentsFloatingTabBar` (misma vista).
struct CollapsingMessagesUnreadBadge: View {
    let count: Int
    @State private var expanded = true
    @State private var collapseWork: DispatchWorkItem?

    private let collapseDelay: TimeInterval = 3
    private let compactSize: CGFloat = 8
    /// 1–9: cuadrado fijo → Capsule = círculo perfecto. 10+: píldora.
    private let expandedHeight: CGFloat = 20
    private let badgeRed = Color(red: 1, green: 59 / 255, blue: 48 / 255) // #FF3B30
    private let morphAnimation: Animation = .spring(response: 0.42, dampingFraction: 0.78)

    private var label: String {
        count >= 10 ? "10+" : "\(count)"
    }

    private var isPill: Bool { count >= 10 }

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .multilineTextAlignment(.center)
            // Sin padding en 1–9: el frame fijo centra el glifo en el círculo.
            .padding(.horizontal, (expanded && isPill) ? 5 : 0)
            .opacity(expanded ? 1 : 0)
            .scaleEffect(expanded ? 1 : 0.01)
            .frame(
                width: expanded ? (isPill ? nil : expandedHeight) : compactSize,
                height: expanded ? expandedHeight : compactSize,
                alignment: .center
            )
            .frame(
                minWidth: expanded ? expandedHeight : compactSize,
                minHeight: expanded ? expandedHeight : compactSize,
                alignment: .center
            )
            .background(Capsule().fill(badgeRed))
            .clipShape(Capsule())
            .animation(morphAnimation, value: expanded)
            .accessibilityHidden(true)
            .onAppear { presentExpanded() }
            .onChange(of: count) { oldCount, newCount in
                guard newCount > 0 else {
                    cancelCollapse()
                    expanded = false
                    return
                }
                if oldCount != newCount {
                    presentExpanded()
                }
            }
            .onDisappear { cancelCollapse() }
    }

    private func presentExpanded() {
        withAnimation(morphAnimation) {
            expanded = true
        }
        scheduleCollapse()
    }

    private func scheduleCollapse() {
        cancelCollapse()
        let work = DispatchWorkItem {
            withAnimation(morphAnimation) {
                expanded = false
            }
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + collapseDelay, execute: work)
    }

    private func cancelCollapse() {
        collapseWork?.cancel()
        collapseWork = nil
    }
}

// MARK: - Create Button (Botón central personalizado)
struct CreateButton: View {
    @Binding var showCreatorView: Bool
    @Binding var selectedTab: Int
    @Binding var previousSelectedTab: Int
    @Environment(\.colorScheme) var colorScheme
    
    private var gradientColors: [Color] {
        colorScheme == .dark ?
        [Color(hex: "6B73FF"), Color(hex: "9B59B6")] :
        [Color(hex: "007AFF"), Color(hex: "5856D6")]
    }
    
    var body: some View {
        Button(action: {
            HapticManager.shared.mediumImpact()
            showCreatorView = true
            DispatchQueue.main.async {
                selectedTab = previousSelectedTab
            }
        }) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(LinearGradient(
                        colors: gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(width: 44, height: 32)
                    .shadow(
                        color: gradientColors[0].opacity(0.3),
                        radius: 6,
                        x: 0,
                        y: 3
                    )
                
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.momentsPress(scale: 0.92, haptic: .none))
        .accessibilityLabel(Text("tabBar.create"))
    }
}

// MARK: - Extension para handlers compartidos
extension View {
    func setupTabBarHandlers(
        selectedTab: Binding<Int>,
        previousSelectedTab: Binding<Int>,
        showCreatorView: Binding<Bool>,
        isCreatingStory: Binding<Bool>,
        openCreatorInStoryMode: Binding<Bool>,
        hasPreloadedExplore: Binding<Bool>,
        showEchoInvitation: Binding<Bool>,
        pendingEchoId: Binding<String>,
        showEchoViewer: Binding<Bool>,
        exploreViewModel: ExploreViewModel,
        navigationService: NotificationNavigationService,
        onEchoInvitationRoute: @escaping (String) -> Void = { _ in }
    ) -> some View {
        let appRouter = AppRouter.shared
        return self
            .onAppear {
                previousSelectedTab.wrappedValue = selectedTab.wrappedValue
                if (Auth.auth().currentUser?.uid) != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        if !hasPreloadedExplore.wrappedValue {
                            if exploreViewModel.moments.isEmpty && !exploreViewModel.isLoading {
                                exploreViewModel.fetchMomentsByInterests()
                            }
                            hasPreloadedExplore.wrappedValue = true
                        }
                    }
                }
                
                FCMTokenService.shared.updateFCMToken()
            }
            .onChange(of: selectedTab.wrappedValue) { _, newSelection in
                if newSelection == 3 && !hasPreloadedExplore.wrappedValue {
                    if exploreViewModel.moments.isEmpty && !exploreViewModel.isLoading {
                        exploreViewModel.fetchMomentsByInterests()
                    }
                    hasPreloadedExplore.wrappedValue = true
                }
                
                if newSelection == 2 {
                    showCreatorView.wrappedValue = true
                    isCreatingStory.wrappedValue = true
                    DispatchQueue.main.async {
                        selectedTab.wrappedValue = previousSelectedTab.wrappedValue
                    }
                } else {
                    previousSelectedTab.wrappedValue = newSelection
                }
            }
            .onChange(of: appRouter.pending, initial: true) { _, pending in
                guard pending != nil else { return }
                appRouter.dispatchPending(
                    using: AppRouterTabBarContext(
                        selectedTab: selectedTab,
                        showCreatorView: showCreatorView,
                        pendingEchoId: pendingEchoId,
                        showEchoInvitation: showEchoInvitation,
                        showEchoViewer: showEchoViewer,
                        onEchoInvitationRoute: onEchoInvitationRoute
                    )
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("NavigateToUserProfile"))) { notification in
                if let userId = notification.object as? String {
                    appRouter.navigate(to: .profile(userId: userId))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("NavigateToOwnProfileTab"))) { _ in
                selectedTab.wrappedValue = 4
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowUserProfile"))) { notification in
                if let userId = notification.object as? String {
                    selectedTab.wrappedValue = 0
                    NavigationLaunchIntents.shared.feed = .profile(userId)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowStoryChain"))) { notification in
                if let userInfo = notification.userInfo,
                   let chainId = userInfo["chainId"] as? String,
                   let chainTitle = userInfo["chainTitle"] as? String {
                    selectedTab.wrappedValue = 0
                    NavigationLaunchIntents.shared.feed = .chain(chainId, chainTitle)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ReturnToFeedAfterMomentPublish"))) { _ in
                previousSelectedTab.wrappedValue = 0
                selectedTab.wrappedValue = 0
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("OpenCreatorForChain"))) { notification in
                if let userInfo = notification.userInfo,
                   let chainId = userInfo["chainId"] as? String,
                   let chainTitle = userInfo["chainTitle"] as? String,
                   let chainPosition = userInfo["chainPosition"] as? Int {
                    NavigationLaunchIntents.shared.creatorChain = .init(
                        id: chainId, title: chainTitle, position: chainPosition
                    )
                    openCreatorInStoryMode.wrappedValue = true
                    isCreatingStory.wrappedValue = true
                    showCreatorView.wrappedValue = true
                }
            }
            .fullScreenCover(isPresented: showCreatorView) {
                CreatorView(
                    isCreatingStory: isCreatingStory,
                    showCreatorView: showCreatorView,
                    initialSticker: nil,
                    openInStoryMode: openCreatorInStoryMode.wrappedValue
                )
                .onDisappear {
                    // ✅ Resetear el flag cuando se cierra el creator
                    openCreatorInStoryMode.wrappedValue = false
                }
            }
            .fullScreenCover(isPresented: showEchoViewer) {
                if !pendingEchoId.wrappedValue.isEmpty {
                    EchoViewerUI(echoId: pendingEchoId.wrappedValue)
                }
            }
    }
}

struct TabBarView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            TabBarView()
                .environmentObject(AuthService())
                .preferredColorScheme(.dark)
                .previewDisplayName("Dark Mode")
            
            TabBarView()
                .environmentObject(AuthService())
                .preferredColorScheme(.light)
                .previewDisplayName("Light Mode")
            }
    }
}
