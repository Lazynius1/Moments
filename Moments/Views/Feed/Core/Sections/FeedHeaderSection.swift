import SwiftUI
import FirebaseAuth

struct FeedRefreshIndicator: View {
    let colorScheme: ColorScheme

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: colorScheme == .dark ? .white : .black))
                .scaleEffect(0.72)

            Text("feed.refreshing")
                .font(.system(size: legacyPoppinsSize(12), weight: .medium))
                .foregroundStyle(colorScheme == .dark ? .white.opacity(0.74) : .black.opacity(0.62))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .momentsChromeGlass(in: Capsule(), interactive: false)
    }
}

struct FeedHeaderBar: View {
    @Binding var showCreatorView: Bool
    @Binding var showNotifications: Bool
    @Binding var showNova: Bool
    @Binding var showEchoHistory: Bool
    @Binding var showPendingEchoInvitation: Bool
    @Binding var selectedPendingEchoId: String
    @Binding var pendingEchoInvitationRoute: FeedEchoInvitationRoute?

    @ObservedObject var storyRingCoordinator: FeedStoryRingCoordinator
    @ObservedObject var storyUploadService: BackgroundStoryUploadService
    @ObservedObject var badgeService: NotificationBadgeService

    let colorScheme: ColorScheme
    let pendingEchoes: [Echo]
    let storyZoomNamespace: Namespace.ID
    let onOpenStory: (String) -> Void
    let onPreviewStory: (String, CGRect) -> Void
    /// Resumen anual: primera burbuja de la fila mientras esté disponible.
    var onOpenYearRecap: () -> Void = {}

    /// Ancho medido de los iconos. La fila pasa por debajo; el fundido los tapa.
    @State private var chromeWidth: CGFloat = 160
    private let storyFadeWidth: CGFloat = 32

    var body: some View {
        ZStack(alignment: .trailing) {
            storyTray
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask { storyUnderChromeMask }

            headerChrome
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { chromeWidth = $0 }
        }
        .padding(.top, 16)
        .padding(.bottom, 4)
        .background(
            Rectangle()
                .fill(headerCanvas)
                .ignoresSafeArea(edges: .top)
        )
    }

    private var storyTray: some View {
        Group {
            if storyRingCoordinator.isLoadingStories && storyRingCoordinator.storyUsers.isEmpty {
                StoryRingTraySkeletonRow(colorScheme: colorScheme)
                    .padding(.trailing, chromeWidth)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        YearRecapTrayBubble(action: onOpenYearRecap)

                        YourStoryCircleWithProgress(
                            hasStory: storyRingCoordinator.storyUsers.first?.userId == Auth.auth().currentUser?.uid
                                ? (storyRingCoordinator.storyUsers.first?.hasStory ?? false) : false,
                            storyCount: storyRingCoordinator.storyUsers.first?.userId == Auth.auth().currentUser?.uid
                                ? (storyRingCoordinator.storyUsers.first?.storyCount ?? 0) : 0,
                            storyAudiences: storyRingCoordinator.storyUsers.first?.userId == Auth.auth().currentUser?.uid
                                ? (storyRingCoordinator.storyUsers.first?.storyAudiences ?? []) : [],
                            colorScheme: colorScheme,
                            storyUploadService: storyUploadService,
                            zoomNamespace: storyZoomNamespace,
                            zoomSourceID: (Auth.auth().currentUser?.uid).map { "story-ring-\($0)" }
                        ) {
                            if let currentUserId = Auth.auth().currentUser?.uid,
                               storyRingCoordinator.storyUsers.first?.hasStory == true,
                               storyRingCoordinator.storyUsers.first?.userId == currentUserId {
                                onOpenStory(currentUserId)
                            } else {
                                showCreatorView = true
                            }
                        }

                        ForEach(Array(storyRingCoordinator.storyUsers.dropFirst().enumerated()), id: \.element.userId) { index, storyUser in
                            RealStoryCircle(
                                userId: storyUser.userId,
                                fallbackUsername: "",
                                hasStory: storyUser.hasStory,
                                hasUnseenStory: storyUser.hasUnseenStory,
                                storyCount: storyUser.storyCount,
                                storyViewedStatus: storyUser.storyViewedStatus,
                                storyAudiences: storyUser.storyAudiences,
                                isOwnStory: false,
                                colorScheme: colorScheme,
                                zoomNamespace: storyZoomNamespace,
                                zoomSourceID: "story-ring-\(storyUser.userId)",
                                onLongPress: { frame in
                                    guard !storyUser.userId.isEmpty else { return }
                                    onPreviewStory(storyUser.userId, frame)
                                }
                            ) {
                                guard !storyUser.userId.isEmpty else { return }
                                onOpenStory(storyUser.userId)
                            }
                            .onAppear {
                                if let currentUserId = Auth.auth().currentUser?.uid {
                                    storyRingCoordinator.loadMoreRingUsersIfNeeded(
                                        visibleIndex: index + 1,
                                        currentUserId: currentUserId
                                    )
                                }
                            }
                        }

                        if storyRingCoordinator.isLoadingMoreRing {
                            StoryRingTrayLoadingTail(colorScheme: colorScheme)
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, chromeWidth + storyFadeWidth)
                    .background(FeedStoryRingScrollTouchFix())
                }
            }
        }
    }

    /// Opaco a la izquierda, fundido justo antes de los iconos, transparente debajo de ellos.
    private var storyUnderChromeMask: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                Color.black
                LinearGradient(
                    colors: [.black, .black.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: storyFadeWidth)
                Color.clear
                    .frame(width: chromeWidth)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
        }
    }

    private var headerChrome: some View {
        HStack(spacing: 20) {
                if !pendingEchoes.isEmpty {
                    Menu {
                        Button(NSLocalizedString("feed.echo.actions.viewInvitations", comment: "View pending invitations")) {
                            if let firstPending = pendingEchoes.first, let echoId = firstPending.id {
                                selectedPendingEchoId = echoId
                                showPendingEchoInvitation = true
                                pendingEchoInvitationRoute = FeedEchoInvitationRoute(echoId: echoId)
                            }
                        }
                        Button(NSLocalizedString("feed.echo.actions.viewHistory", comment: "View echo history")) {
                            showEchoHistory = true
                        }
                    } label: {
                        echoApertureIcon
                    }
                    .buttonStyle(.momentsPressIcon)
                } else {
                    Button(action: { showEchoHistory = true }) {
                        echoApertureIcon
                    }
                    .buttonStyle(.momentsPressIcon)
                }

                ModernNotificationButton(
                    hasNotification: badgeService.unreadNotificationsCount > 0,
                    colorScheme: colorScheme,
                    action: {
                        NotificationService.shared.markAllAsRead()
                        NotificationBadgeService.shared.clearNotificationBadge()
                        showNotifications = true
                    }
                )

                // Nova (antes mensajes): Mensajes vive en la tab bar.
                Button(action: { showNova = true }) {
                    NovaBrandIcon(
                        size: 22,
                        color: colorScheme == .dark
                            ? Color.white.opacity(0.9)
                            : Color.black.opacity(0.8)
                    )
                    .frame(width: 36, height: 36)
                }
                .buttonStyle(.momentsPressIcon)
                .accessibilityLabel(NSLocalizedString("tabBar.nova", comment: "Nova"))
        }
        .padding(.trailing, 12)
    }

    private var headerCanvas: Color {
        colorScheme == .dark ? Color(hex: "0B1215") : Color(hex: "FAF9F6")
    }

    private var echoApertureIcon: some View {
        ZStack(alignment: .topTrailing) {
            EchoesIconView(
                size: EchoesIconMetrics.feedToolbar,
                gradient: EchoesIconView.echoesBrandGradientHorizontal
            )
            .frame(width: 36, height: 36, alignment: .center)

            if !pendingEchoes.isEmpty {
                Text("\(pendingEchoes.count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color.orange)
                    .clipShape(Circle())
                    .offset(x: 5, y: -5)
                    .transition(MotionPolicy.Transition.badgePop)
            }
        }
    }
}

struct FeedFloatingSelector: View {
    @Binding var selectedFeedType: FeedType
    @Binding var isManualRefreshing: Bool

    @Bindable var viewModel: FeedViewModel

    let colorScheme: ColorScheme
    let floatingSelectorTopInset: CGFloat
    let isFeedHeaderHidden: Bool
    let pendingEchoesCount: Int

    var body: some View {
        VStack {
            Spacer()
                .frame(height: floatingSelectorTopInset)

            FloatingGlassFeedToggle(selectedFeedType: $selectedFeedType)

            // En iOS 26+ el refresco lo indica la gota Liquid Glass; el chip solo en versiones anteriores.
            if isManualRefreshing, #unavailable(iOS 26.0) {
                FeedRefreshIndicator(colorScheme: colorScheme)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .offset(y: isFeedHeaderHidden ? -(floatingSelectorTopInset + 20) : 0)
        .opacity(isFeedHeaderHidden ? 0 : 1)
        .allowsHitTesting(!isFeedHeaderHidden)
        .animation(MotionPolicy.animation(MotionPolicy.Spring.header, value: isFeedHeaderHidden), value: isFeedHeaderHidden)
        .onChange(of: selectedFeedType) { _, newFeedType in
            UserDefaults.standard.selectedFeedType = newFeedType
            if let userId = Auth.auth().currentUser?.uid {
                viewModel.switchFeedType(to: newFeedType, userId: userId)
            }
        }
        .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: pendingEchoesCount), value: pendingEchoesCount)
        .zIndex(998)
    }
}
