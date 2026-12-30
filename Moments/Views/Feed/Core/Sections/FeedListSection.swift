import SwiftUI
import FirebaseAuth
import Kingfisher
import MapKit

extension Moment {
    var feedViewIdentity: String {
        if let id, !id.isEmpty {
            return "\(authorId)_\(id)"
        }
        return "\(authorId)_\(timestamp.timeIntervalSince1970)_\(content.prefix(24))"
    }
}

struct FeedListSection: View {
    @Environment(\.momentsViewportSize) private var momentsViewportSize

    @ObservedObject private var recommendations = ForYouPreferences.shared
    @Bindable var viewModel: FeedViewModel
    @Binding var isFeedHeaderHidden: Bool
    @Binding var selectedMoment: Moment?
    @Binding var selectedFeedType: FeedType
    @Binding var selectedHashtag: String
    @Binding var showExploreWithHashtag: Bool
    @Binding var selectedLocationName: String
    @Binding var selectedLocationCoordinate: CLLocationCoordinate2D?
    @Binding var selectedLocationMoment: Moment?
    @Binding var showingLocationMap: Bool
    @Binding var showGlobalContextMenu: Bool
    @Binding var selectedMomentForMenu: Moment?
    @Binding var peekImageURL: String?
    @Binding var peekAspectRatio: CGFloat
    @Binding var isPeeking: Bool
    @Binding var peekIsProtected: Bool

    @EnvironmentObject var firestoreService: FirestoreService

    let colorScheme: ColorScheme
    let feedContentTopInset: CGFloat
    let feedHeaderHeight: CGFloat
    let feedSelectorHeight: CGFloat
    let onForceRefresh: () -> Void
    let onManualRefresh: (String) async -> Void
    let onOpenUserProfile: (String) -> Void
    let onAuthorAvatarLongPress: (String, String, CGRect, CGRect) -> Void
    var hiddenMomentId: String? = nil
    let profileZoomNamespace: Namespace.ID
    /// Ancho de la pantalla del feed en Duo abierto. Nil mantiene el feed de siempre.
    var momentColumnSize: CGSize? = nil
    var onCommentTap: ((Moment) -> Void)? = nil
    var onMostVisibleMomentId: ((String) -> Void)? = nil
    /// Momento visible antes de abrir o cerrar. El scroll se recrea; esto lo devuelve.
    var restoreMomentId: String? = nil

    /// Recorrido acumulado en la dirección actual del scroll (para ocultar/mostrar la cabecera).
    @State private var headerScrollTravel: CGFloat = 0

    /// Bajar ≥ 40 pt (pasado el hueco de la cabecera) la oculta; subir ≥ 28 pt o volver arriba la muestra.
    private func updateHeaderVisibility(from oldOffset: CGFloat, to newOffset: CGFloat) {
        let delta = newOffset - oldOffset
        guard delta != 0 else { return }
        if (delta > 0) != (headerScrollTravel > 0) { headerScrollTravel = 0 }
        headerScrollTravel += delta
        let shouldHide: Bool?
        // Mientras el hueco de la cabecera sigue a la vista, la cabecera se queda.
        if newOffset <= feedContentTopInset {
            shouldHide = false
        } else if headerScrollTravel > 40 {
            shouldHide = true
        } else if headerScrollTravel < -28 {
            shouldHide = false
        } else {
            shouldHide = nil
        }
        guard let shouldHide, shouldHide != isFeedHeaderHidden else { return }
        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.header) {
            isFeedHeaderHidden = shouldHide
        }
    }

    private var displayedMoments: [Moment] {
        guard selectedFeedType == .forYou else { return viewModel.moments }
        let hidden = recommendations.hiddenKeys()
        return viewModel.moments.filter { !hidden.contains(recommendations.momentKey($0)) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                ScrollView(.vertical, showsIndicators: false) {
                    let screenHeight = momentsViewportSize.height
                    let headerHeight = feedHeaderHeight
                    let segmentedToggleHeight = feedSelectorHeight
                    let tabbarHeight = 50.0
                    let availableHeight = screenHeight - headerHeight - segmentedToggleHeight - tabbarHeight - 60
                    let adAfterIndices = FeedAdPlacement.indicesAfterWhichToShowAd(
                        momentIds: displayedMoments.map { $0.id ?? "" },
                        minGap: selectedFeedType == .forYou ? 3 : 5,
                        maxGap: selectedFeedType == .forYou ? 5 : 7
                    )

                    LazyVStack(spacing: 12) {
                        Spacer()
                            .frame(height: feedContentTopInset)
                            .id("feed-top")

                        #if DEBUG
                        HiddenTextPrototypeSection()
                        #endif

                        if viewModel.isLoading && displayedMoments.isEmpty {
                            ForEach(0..<4, id: \.self) { _ in
                                FeedPostSkeletonView(colorScheme: colorScheme)
                            }
                        } else {
                            // Reels usa VideoMomentsIndex.shared (rebuild en onChange).
                            // No pasar el array completo a cada card: invalidaba .equatable() al paginar.
                            ForEach(Array(displayedMoments.enumerated()), id: \.element.feedViewIdentity) { index, moment in
                                feedMomentRow(
                                    index: index,
                                    moment: moment,
                                    availableHeight: availableHeight,
                                    rowSpacing: 12,
                                    showAdAfter: adAfterIndices.contains(index)
                                )
                            }
                        }

                        if viewModel.isLoadingMore {
                            ModernLoadingMoreView(colorScheme: colorScheme)
                                .padding(.vertical, 15)
                        }
                    }
                    .environment(
                        \.momentsViewportSize,
                        CGSize(
                            width: min(momentColumnSize?.width ?? momentsViewportSize.width, 700),
                            height: momentColumnSize?.height ?? momentsViewportSize.height
                        )
                    )
                    .frame(maxWidth: momentColumnSize?.width ?? 700)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .feedScrollVisibilityAnchor { values in
                        viewModel.syncMomentListeners(visibilityByMomentId: values)
                        recommendations.updateVisibility(moments: displayedMoments, fractions: values, enabled: selectedFeedType == .forYou)
                        if let winner = values.max(by: { $0.value < $1.value })?.key, winner.isEmpty == false {
                            onMostVisibleMomentId?(winner)
                        }
                    }
                }
                .adoptForFloatingTabBar()
                .id(selectedFeedType)
                // Cabecera según el scroll (no un gesto de arrastre: ese capturaba los
                // deslizamientos horizontales de toda la lista y no dejaba cambiar de pestaña).
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { oldOffset, newOffset in
                    updateHeaderVisibility(from: oldOffset, to: newOffset)
                }

                if displayedMoments.isEmpty && !viewModel.isLoading {
                    ModernEmptyFeedView(feedType: selectedFeedType)
                        .zIndex(10)
                }
            }
            .onAppear {
                restoreFeedScroll(using: proxy)
            }
            .momentRefresh {
                if let userId = Auth.auth().currentUser?.uid {
                    // Un solo pipeline de refresco (antes se llamaba también onForceRefresh()
                    // que disparaba un segundo fetchMoments en paralelo).
                    await onManualRefresh(userId)
                }
            }
            .momentsScrollEdgeChrome()
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ScrollFeedToTop"))) { _ in
                MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.sheet) {
                    proxy.scrollTo("feed-top", anchor: .top)
                }
            }
            .onChange(of: selectedFeedType) { _, _ in
                recommendations.clearVisibility()
                isFeedHeaderHidden = false
                DispatchQueue.main.async { proxy.scrollTo("feed-top", anchor: .top) }
            }
            .onDisappear { recommendations.clearVisibility() }
            .onChange(of: recommendations.revision) { _, _ in
                if selectedFeedType == .forYou, displayedMoments.count < 3,
                   let userId = Auth.auth().currentUser?.uid {
                    viewModel.loadMoreMoments(userId: userId)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // IDs, no solo count: For You ↔ Following con el mismo tamaño dejaba el índice de Reels viejo.
        .onChange(of: displayedMoments.map(\.feedViewIdentity)) { _, _ in
            VideoMomentsIndex.shared.rebuild(from: displayedMoments)
            FeedFirstVideoPrewarmer.prepareFirstVideo(in: displayedMoments)
        }
        .onAppear {
            VideoMomentsIndex.shared.rebuild(from: displayedMoments)
            FeedFirstVideoPrewarmer.prepareFirstVideo(in: displayedMoments)
        }
    }

    private func restoreFeedScroll(using proxy: ScrollViewProxy) {
        guard let restoreMomentId,
              let identity = displayedMoments.first(where: { $0.id == restoreMomentId })?.feedViewIdentity
        else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(identity, anchor: .top)
        }
    }

    @ViewBuilder
    private func feedMomentRow(
        index: Int,
        moment: Moment,
        availableHeight: CGFloat,
        rowSpacing: CGFloat,
        showAdAfter: Bool
    ) -> some View {
        VStack(spacing: rowSpacing) {
            let isHiddenForPreview = !(hiddenMomentId ?? "").isEmpty && moment.id == hiddenMomentId
            feedMomentCard(
                moment: moment,
                availableHeight: availableHeight,
                index: index,
                hidesAuthorAvatar: isHiddenForPreview
            )

            if showAdAfter {
                SmartNativeAdView(slotId: "feed-\(moment.id ?? "\(index)")")
            }
        }
    }

    @ViewBuilder
    private func feedMomentCard(
        moment: Moment,
        availableHeight: CGFloat,
        index: Int,
        hidesAuthorAvatar: Bool
    ) -> some View {
        let isProtected = (moment.audience?.lowercased() ?? "") != "everyone"

        ScreenshotProtectedView(isProtected: isProtected) {
            ModernPostCardView(
                moment: moment,
                availableHeight: availableHeight,
                colorScheme: colorScheme,
                onComment: {
                    if let onCommentTap {
                        onCommentTap(moment)
                    } else {
                        selectedMoment = moment
                    }
                },
                onNearEnd: { handleFeedNearEnd(for: moment) },
                onHashtagTap: handleFeedHashtagTap,
                onLocationTap: { name, coordinate in
                    selectedLocationMoment = moment
                    handleFeedLocationTap(name, coordinate)
                },
                onContextMenu: handleFeedContextMenu,
                onTagTap: onOpenUserProfile,
                onOpenUserProfile: onOpenUserProfile,
                onAuthorAvatarLongPress: { userId, avatarFrame, postFrame in
                    onAuthorAvatarLongPress(userId, moment.id ?? "", avatarFrame, postFrame)
                },
                hidesAuthorAvatar: hidesAuthorAvatar,
                profileZoomNamespace: profileZoomNamespace,
                onPeek: { imageURL, ratio, isPressing in
                    handleFeedPeek(imageURL: imageURL, ratio: ratio, isPressing: isPressing, moment: moment)
                },
                reelsVideos: nil
            )
            .equatable()
            .onAppear { prefetchUpcomingMoments(from: index) }
            .environmentObject(firestoreService)
            .environment(viewModel)
        }
    }

    private func handleFeedNearEnd(for moment: Moment) {
        guard moment.id == displayedMoments.last?.id,
              let userId = Auth.auth().currentUser?.uid else { return }
        viewModel.loadMoreMoments(userId: userId)
    }

    private func handleFeedHashtagTap(_ hashtag: String) {
        selectedHashtag = "#\(hashtag)"
        showExploreWithHashtag = true
    }

    private func handleFeedLocationTap(_ locationName: String, _ coordinate: CLLocationCoordinate2D?) {
        selectedLocationName = locationName
        selectedLocationCoordinate = coordinate
        showingLocationMap = true
    }

    private func handleFeedContextMenu(_ moment: Moment) {
        selectedMomentForMenu = moment
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            showGlobalContextMenu = true
        }
    }

    private func handleFeedPeek(imageURL: String, ratio: CGFloat, isPressing: Bool, moment: Moment) {
        if isPressing, let url = URL(string: imageURL) {
            KingfisherManager.shared.retrieveImage(with: url) { _ in }
        }

        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if isPressing {
                peekImageURL = imageURL
                peekAspectRatio = ratio
                peekIsProtected = (moment.audience?.lowercased() ?? "") != "everyone"
                isPeeking = true
            } else {
                isPeeking = false
                peekIsProtected = false
            }
        }
    }

    private func prefetchUpcomingMoments(from index: Int) {
        let nextIndex = index + 1
        guard nextIndex < displayedMoments.count else { return }

        let endIndex = min(nextIndex + 8, displayedMoments.count)
        let upcoming = Array(displayedMoments[nextIndex..<endIndex])

        let imageURLs = VideoPlaybackSelector.shared.imagePrefetchURLs(from: upcoming, maxMoments: 8)
        if !imageURLs.isEmpty {
            ImagePrefetchManager.shared.prefetch(urls: imageURLs)
        }

        let videoURLs = VideoPlaybackSelector.shared.preloadURLStrings(from: upcoming, maxMoments: 4)
        if !videoURLs.isEmpty {
            VideoPreloader.shared.preloadAssets(urls: videoURLs)
        }
    }
}
