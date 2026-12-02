import SwiftUI
import FirebaseFirestore
import FirebaseAuth
import AVKit
import PhotosUI
import FirebaseStorage
import Kingfisher
import Photos
import MapKit
import AVFoundation
import SwiftData

// MARK: - Story Viewer Screen
struct StoryViewerScreen: View {
    let story: Story
    let storyCount: Int
    let storyIndex: Int
    let screenSize: CGSize
    let storyViewModel: StoryViewModel
    @Binding var showingReportSheet: Bool
    @Binding var showingBlockConfirmation: Bool
    let onReportStory: () -> Void
    let onBlockUser: () -> Void
    let onOpenChainStory: ([Story], Int) -> Void
    let onNext: () -> Void
    let onStoryDeleted: (() -> Void)?
    let onPrevious: () -> Void
    let onClose: () -> Void
    let onProfileTap: () -> Void
    var isDeckPageActive: Bool
    var highlightTitle: String?
    var initialElapsed: TimeInterval
    /// Salta a otra historia del mismo autor dentro del visor actual; `false` si el host no puede.
    var onJumpToStory: ((String) -> Bool)?

    init(
        story: Story,
        storyCount: Int,
        storyIndex: Int,
        screenSize: CGSize,
        storyViewModel: StoryViewModel,
        showingReportSheet: Binding<Bool>,
        showingBlockConfirmation: Binding<Bool>,
        onReportStory: @escaping () -> Void,
        onBlockUser: @escaping () -> Void,
        onOpenChainStory: @escaping ([Story], Int) -> Void = { _, _ in },
        onNext: @escaping () -> Void,
        onStoryDeleted: (() -> Void)? = nil,
        onPrevious: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onProfileTap: @escaping () -> Void,
        isDeckPageActive: Bool = true,
        highlightTitle: String? = nil,
        initialElapsed: TimeInterval = 0,
        onJumpToStory: ((String) -> Bool)? = nil
    ) {
        self.story = story
        self.storyCount = storyCount
        self.storyIndex = storyIndex
        self.screenSize = screenSize
        self.storyViewModel = storyViewModel
        self._showingReportSheet = showingReportSheet
        self._showingBlockConfirmation = showingBlockConfirmation
        self.onReportStory = onReportStory
        self.onBlockUser = onBlockUser
        self.onOpenChainStory = onOpenChainStory
        self.onNext = onNext
        self.onStoryDeleted = onStoryDeleted
        self.onPrevious = onPrevious
        self.onClose = onClose
        self.onProfileTap = onProfileTap
        self.isDeckPageActive = isDeckPageActive
        self.highlightTitle = highlightTitle
        self.initialElapsed = initialElapsed
        self.onJumpToStory = onJumpToStory
    }

    @State private var musicTrackSheet: StoryMusicTrack?
    @State private var originalAudioSheet: StoryOriginalAudioSource?
    @State private var showAIInfoSheet = false
    @State private var pendingOriginalAudioCreatorId: String?
    @State private var pendingAudioItem: (kind: StoryAudioUsage.Kind, ownerId: String, id: String)?
    @State private var audioStoryRoute: StoryUserPresentationRoute?
    @State private var showMomentDetail: Bool = false
    @State private var targetMomentId: String? = nil
    @State private var targetMomentUserId: String? = nil
    @State private var didApplyInitialElapsed = false
    @StateObject private var photosSaveGate = PermissionPrimerGate(.photosSave)
    @State private var messageText: String = ""
    @State private var showReactions: Bool = false
    @State private var showStoryReactionEmojiPicker = false
    @State private var showEphemeralPicker: Bool = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showQuickActions: Bool = false
    @State private var isSavingStoryToDevice = false
    /// En el carril vertical de Duo una respuesta empieza como un acceso
    /// compacto. Al tocarlo mostramos el compositor habitual y su teclado.
    @State private var isDuoReplyComposerPresented = false
    @State private var showViewers: Bool = false
    @State private var showStoryShareSheet = false
    @State private var activitySheetInitialTab: Int = 0
    @State private var showBestFriendsOptOutConfirmation: Bool = false
    @State private var showUnfollowConfirmation: Bool = false
    @State private var showMuteConfirmation: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    @State private var isMenuInteractionActive: Bool = false
    @State private var menuAutoResumeWorkItem: DispatchWorkItem? = nil
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging: Bool = false
    @State private var showSuccessMessage: Bool = false
    @State private var canContinueChain: Bool = false
    @State private var showChainActions: Bool = false
    @State private var successMessageText: String = ""
    @State private var successMessageIsError = false
    @State private var successMessageIsProgress = false
    @State private var successMessageHideWorkItem: DispatchWorkItem? = nil
    @FocusState private var isTextFieldFocused: Bool
    /// Vanish activo en el chat con el autor: el modo se extiende a las respuestas de historia.
    @State private var isVanishActiveWithAuthor = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.storyDeckGestureGate) private var deckGestureGate
    @Environment(\.momentsToolbarVerticalEdge) private var toolbarVerticalEdge
    @Environment(\.momentsDivisionRegions) private var divisionRegions
    @Environment(\.momentsViewportSize) private var momentsViewportSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private let gestureCoordinator = StoryGestureCoordinator()
    @State private var keyboardHeight: CGFloat = 0 // Track keyboard height
    @State private var isKeyboardVisible: Bool = false // Track keyboard state
    @State private var authorAllowsMessages: Bool = true
    @State private var authorAllowsReactions: Bool = true
    @State private var authorAllowsEphemeralPhotos: Bool = true
    @State private var storyStickers: [StickerItem] = [] // Cache de stickers
    @State private var storyStickerCache: [String: [StickerItem]] = [:]
    @State private var interactionCaptureRect: CGRect = .zero
    @State private var lastPreparedStoryId: String? = nil
    @State private var profileRoute: FeedProfileSheetRoute?
    @Namespace private var profileZoomNamespace
    @State private var floatingHearts: [FloatingHeart] = [] // ✅ FLOATING HEARTS ANIMATION
    @State private var smileyButtonCenter: CGPoint? = nil // ✅ Smiley button position for burst origin
    @State private var isUIHidden: Bool = false // ✅ IMMERSIVE MODE STATE
    @State private var gestureActionTriggered: Bool = false // ✅ UNIFIED GESTURE STATE
    @State private var isHoldingStory: Bool = false
    @State private var holdPauseWorkItem: DispatchWorkItem? = nil
    @State private var holdStartLocation: CGPoint? = nil
    @State private var suppressNavigationTapUntil: Date? = nil
    // ✅ SOLO ZOOM - Estados para pinch to zoom
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    // 🔗 STORY CHAINS - Variables para cadenas de historias
    @State private var showChainView: Bool = false
    @State private var selectedChainId: String = ""
    @State private var selectedChainTitle: String = ""
    @State private var selectedChainStoryId: String = ""
    @State private var selectedChainStoryPosition: Int = 1
    @State private var pendingChainStorySelection: (stories: [Story], index: Int)?
    @State private var pendingChainContinuation: (id: String, title: String, position: Int)?
    @State private var chainStories: [Story] = [] // Todas las historias de la cadena
    @State private var currentChainIndex: Int = 0 // Índice actual en la cadena
    @State private var isLoadingChainStories: Bool = false
    @StateObject private var playbackCoordinator = StoryPlaybackCoordinator()
    @State private var isStoryVideoReady = false
    @State private var textMotionReplayToken = 0
    @StateObject private var emojiUsageTracker = EmojiUsageTracker()

    private var reactions: [String] {
        emojiUsageTracker.orderedEmojis(from: EmojiReactionDefaults.story)
    }

    private var isOwnStory: Bool {
        story.authorId == Auth.auth().currentUser?.uid
    }

    /// El sistema comunica que el chrome se ha desplazado a un borde vertical.
    /// No usamos este dato para identificar un modelo de dispositivo o una pose.
    private var usesDuoVerticalViewerChrome: Bool {
        toolbarVerticalEdge != nil
    }

    /// Inner vertical sin carril lateral: libro (division) o abierto completo (regular width).
    /// HIG: no inferir pose por aspect ratio / umbrales fijos — size class + reserved regions.
    private var usesDuoOpenVerticalViewerChrome: Bool {
        guard !usesDuoVerticalViewerChrome else { return false }
        if !divisionRegions.isEmpty { return true }
        return horizontalSizeClass == .regular
    }

    /// Cerrado, abierto horizontal o abierto vertical: X / ellipsis / acciones en toolbar.
    private var usesDuoSystemViewerChrome: Bool {
        usesDuoVerticalViewerChrome || usesDuoOpenVerticalViewerChrome
    }

    private var isEveryoneStoryAudience: Bool {
        let normalized = story.audience?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "everyone"
        return normalized == "everyone"
    }

    private var storyViewerChromeColors: AdaptiveColors {
        AdaptiveColors(colorScheme: colorScheme)
    }

    private var vanishReplyStrokeColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.28)
    }

    private var currentStoryViewers: [StoryViewer] {
        guard let storyId = story.id else { return [] }
        return storyViewModel.storyViewers[storyId] ?? []
    }

    private var currentStoryReactions: [StoryReaction] {
        guard let storyId = story.id else { return [] }
        return storyViewModel.storyReactions[storyId] ?? []
    }

    private let firestoreService = FirestoreService()
    private let bestFriendsService = BestFriendsService()

    private func stickerCacheKey(for story: Story) -> String {
        if let storyId = story.id, !storyId.isEmpty {
            return storyId
        }
        return "\(story.authorId)_\(story.timestamp.timeIntervalSince1970)"
    }

    private func resolvedStoryStickers(for story: Story) -> [StickerItem] {
        let key = stickerCacheKey(for: story)
        if let cached = storyStickerCache[key] {
            return cached
        }

        let stickers = story.convertStickersToStickerItems(traitCollection: UITraitCollection(displayScale: displayScale))
        storyStickerCache[key] = stickers
        return stickers
    }

    private var resolvedTextOverlayZIndex: Double {
        if let explicitOrder = story.textLayerOrder {
            return Double(explicitOrder)
        }
        let maxStickerOrder = storyStickers.map(\.zIndex).max() ?? -1
        return Double(maxStickerOrder + 1)
    }

    private func refreshStoryPlaybackIfNeeded() {
        let currentId = story.id
        guard currentId != lastPreparedStoryId else { return }
        lastPreparedStoryId = currentId
        handleStoryChange()
        storyStickers = resolvedStoryStickers(for: story)
        preloadNextStory()
    }

    private var canOptOutFromAuthorBestFriends: Bool {
        guard story.authorId != Auth.auth().currentUser?.uid else { return false }
        let normalizedAudience = story.audience?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "") ?? ""
        return normalizedAudience == "bestfriends"
    }

    private enum StoryConfirmationKind {
        case delete
        case unfollow
        case mute
        case leaveBestFriends
    }

    private var activeStoryConfirmation: StoryConfirmationKind? {
        if showDeleteConfirmation { return .delete }
        if showUnfollowConfirmation { return .unfollow }
        if showMuteConfirmation { return .mute }
        if showBestFriendsOptOutConfirmation { return .leaveBestFriends }
        return nil
    }

    private func confirmationTitle(for kind: StoryConfirmationKind) -> String {
        switch kind {
        case .delete:
            return NSLocalizedString("storyContextMenu.delete.confirm.title", comment: "Delete story confirmation title")
        case .unfollow:
            let format = NSLocalizedString("storyContextMenu.unfollow.confirm.title", comment: "Unfollow confirmation title")
            return String(format: format, story.username)
        case .mute:
            let format = NSLocalizedString("storyContextMenu.mute.confirm.title", comment: "Mute confirmation title")
            return String(format: format, story.username)
        case .leaveBestFriends:
            let format = NSLocalizedString("bestFriends.optOut.confirm.title", comment: "Leave best friends title")
            return String(format: format, story.username)
        }
    }

    private func confirmationMessage(for kind: StoryConfirmationKind) -> String {
        switch kind {
        case .delete:
            return NSLocalizedString("storyContextMenu.delete.confirm.message", comment: "Delete story confirmation message")
        case .unfollow:
            return NSLocalizedString("storyContextMenu.unfollow.confirm.message", comment: "Unfollow confirmation message")
        case .mute:
            return NSLocalizedString("storyContextMenu.mute.confirm.message", comment: "Mute confirmation message")
        case .leaveBestFriends:
            return NSLocalizedString("bestFriends.optOut.confirm.message", comment: "Leave best friends message")
        }
    }

    private func confirmationConfirmTitle(for kind: StoryConfirmationKind) -> String {
        switch kind {
        case .delete:
            return NSLocalizedString("storyContextMenu.delete.confirm.action", comment: "Delete story confirm action")
        case .unfollow:
            return NSLocalizedString("storyContextMenu.unfollow.confirm.action", comment: "Unfollow action")
        case .mute:
            return NSLocalizedString("storyContextMenu.mute.confirm.action", comment: "Mute action")
        case .leaveBestFriends:
            return NSLocalizedString("bestFriends.optOut.confirm.action", comment: "Leave best friends action")
        }
    }

    private func confirmationCancelTitle(for kind: StoryConfirmationKind) -> String {
        switch kind {
        case .delete:
            return NSLocalizedString("storyContextMenu.delete.confirm.cancel", comment: "Delete story cancel")
        case .unfollow:
            return NSLocalizedString("storyContextMenu.unfollow.confirm.cancel", comment: "Unfollow cancel")
        case .mute:
            return NSLocalizedString("storyContextMenu.mute.confirm.cancel", comment: "Mute cancel")
        case .leaveBestFriends:
            return NSLocalizedString("bestFriends.optOut.confirm.cancel", comment: "Leave best friends cancel")
        }
    }

    private var quickActionTextColor: Color {
        colorScheme == .dark ? .white : .black.opacity(0.88)
    }

    private var quickActionDividerColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    private func clearAllStoryConfirmations() {
        showDeleteConfirmation = false
        showUnfollowConfirmation = false
        showMuteConfirmation = false
        showBestFriendsOptOutConfirmation = false
    }

    private func handleStoryConfirmation(_ kind: StoryConfirmationKind) {
        clearAllStoryConfirmations()
        switch kind {
        case .delete:
            deleteStory()
        case .unfollow:
            unfollowStoryAuthor()
        case .mute:
            muteStoryAuthor()
        case .leaveBestFriends:
            optOutFromBestFriends()
        }
    }

    var body: some View {
        profileAndChainBoundView
            .modifier(StoryMusicPlayback(
                selection: story.stickers?.compactMap(\.music).first,
                storyId: story.id,
                active: isDeckPageActive && !playbackCoordinator.isPaused && !isHoldingStory,
                elapsed: playbackCoordinator.progress * (story.duration > 0 ? story.duration : 15)
            ))
    }

    @ViewBuilder
    private func geometryStackView(for geometry: GeometryProxy) -> some View {
        let revealSticker = storyStickers.first { $0.type == .reveal }
        // Igual que el editor: el GeometryReader puede recibir el ancho que
        // queda tras el carril vertical. El canvas se calcula contra el
        // viewport estable de la ventana y luego aplica los insets locales.
        let windowInsets = keyWindowSafeAreaInsets()
        let viewportSize = stableViewportSize(for: geometry)
        let resolvedTopInset = windowInsets.top
        let resolvedBottomInset = windowInsets.bottom
        // Solo Duo: chrome vertical / divisiones. En iPhone el 9:16 usa el
        // viewport completo (paridad con main).
        let adaptsForDuoChrome = toolbarVerticalEdge != nil || !divisionRegions.isEmpty
        let horizontalSafeInsets = adaptsForDuoChrome
            ? (geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing)
            : 0
        let canvasViewportSize = CGSize(
            width: max(viewportSize.width - horizontalSafeInsets, 1),
            height: viewportSize.height
        )
        let baseCaptureRect = creatorMomentsCaptureRect(
            in: canvasViewportSize,
            topInset: resolvedTopInset,
            bottomInset: resolvedBottomInset
        )
        // Solo abierto vertical: canvas justo bajo el progress.
        // El chrome (X/…/reply) vive en la toolbar del sistema — no reservar
        // un letterbox enorme entre progress y canvas.
        let captureRect: CGRect = {
            let originX = baseCaptureRect.origin.x
                + (adaptsForDuoChrome ? geometry.safeAreaInsets.leading : 0)
            if usesDuoOpenVerticalViewerChrome {
                // Progress ~12pt; canvas pegado debajo. Insights propios van abajo.
                let topY = creatorMomentsCaptureTopOffset + 14
                let maxHeight = max(viewportSize.height - resolvedBottomInset - 20 - topY, 1)
                var height = min(baseCaptureRect.height, maxHeight)
                var width = height * creatorMomentsCaptureAspectRatio
                if width > canvasViewportSize.width {
                    width = canvasViewportSize.width
                    height = width / creatorMomentsCaptureAspectRatio
                }
                return CGRect(x: originX, y: topY, width: width, height: height)
            }
            return CGRect(
                x: originX,
                y: baseCaptureRect.origin.y + (adaptsForDuoChrome ? 0 : resolvedTopInset),
                width: baseCaptureRect.width,
                height: baseCaptureRect.height
            )
        }()
        let progressY = usesDuoOpenVerticalViewerChrome
            ? creatorMomentsCaptureTopOffset + 4
            : max(resolvedTopInset + 1, captureRect.minY - 26)
        let bottomChromeMidY = captureRect.maxY + (geometry.size.height - captureRect.maxY) / 2
        ZStack {
            // MARK: - 1. CONTENIDO MULTIMEDIA (Fijo en el centro - NUNCA SE MUEVE)
            contentView(canvasRect: captureRect)
                .frame(width: captureRect.width, height: captureRect.height)
                .clipShape(FeedMomentCardLayout.continuousRoundedRect)
                .position(x: captureRect.midX, y: captureRect.midY)

            StoryMediaOverlayRendererView(
                containerSize: captureRect.size,
                textOverlays: story.resolvedTextOverlays,
                stickerItems: storyStickers,
                drawingData: nil,
                storyId: story.id ?? "",
                userId: story.authorId,
                replayToken: textMotionReplayToken,
                reportsDeckInteractionExclusion: isDeckPageActive,
                allowsStickerHitTesting: true,
                onPauseStory: pauseStory,
                onResumeStory: resumeStory
            )
            .environment(\.storyAudioPlaybackClock, StoryAudioPlaybackClock(
                elapsed: playbackCoordinator.progress * (story.duration > 0 ? story.duration : 15),
                active: isDeckPageActive && !playbackCoordinator.isPaused && !isHoldingStory
            ))
            .id((story.id ?? "") + "-overlays")
            .frame(width: captureRect.width, height: captureRect.height)
            .position(x: captureRect.midX, y: captureRect.midY)

            // MARK: - 3. FLOATING HEARTS (Under UI, Over Content)
            StoryFloatingReactionLayer(
                hearts: floatingHearts,
                frameSize: screenSize,
                midX: screenSize.width / 2,
                midY: screenSize.height / 2
            )
            .allowsHitTesting(false)

            // MARK: - 3.5 REVEAL OVERLAY (sobre contenido, debajo de la UI)
            if let revealSticker = revealSticker {
                InteractiveRevealSticker(
                    storyId: story.id ?? "",
                    onPauseStory: { pauseStory() },
                    onResumeStory: { resumeStory() },
                    reportsDeckInteractionExclusion: isDeckPageActive,
                    revealType: revealSticker.interactionData?.revealType,
                    revealPattern: revealSticker.interactionData?.revealPattern,
                    revealPrimaryColor: revealSticker.interactionData?.revealPrimaryColor,
                    revealSecondaryColor: revealSticker.interactionData?.revealSecondaryColor,
                    revealEffectColor: revealSticker.interactionData?.revealEffectColor
                )
                .frame(width: captureRect.width, height: captureRect.height)
                .position(x: captureRect.midX, y: captureRect.midY)
            }

            if !isUIHidden {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.48), location: 0),
                        .init(color: .black.opacity(0.32), location: 0.4),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: min(120, captureRect.height))
                .frame(width: captureRect.width, height: captureRect.height, alignment: .top)
                .clipShape(FeedMomentCardLayout.continuousRoundedRect)
                .position(x: captureRect.midX, y: captureRect.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // MARK: - 4. PROGRESS - EN EL HUECO SUPERIOR, FUERA DEL MARCO
            if !isUIHidden {
                StorySegmentProgressChrome(
                    storyCount: storyCount,
                    storyIndex: storyIndex,
                    playbackCoordinator: playbackCoordinator,
                    audienceForSegment: audienceForSegment(index:)
                )
                .padding(.horizontal, 12)
                .position(
                    x: geometry.size.width / 2,
                    y: progressY
                )
                .zIndex(1)
            }

            // MARK: - 4. HEADER - DENTRO DEL MEDIA
            if !isUIHidden {
                glassmorphicHeader(showsViewerActions: !usesDuoSystemViewerChrome)
                    .padding(.horizontal, 16)
                    .frame(width: captureRect.width)
                    .position(
                        x: captureRect.midX,
                        y: captureRect.minY + 26
                    )
                    .zIndex(1)
            }

            if let highlightTitle, !highlightTitle.isEmpty, !isUIHidden {
                HighlightViewerTitlePill(title: highlightTitle)
                    .frame(maxWidth: max(captureRect.width - 32, 0))
                    .position(
                        x: captureRect.midX,
                        y: captureRect.maxY - 30
                    )
                    .zIndex(1)
            }

            if showQuickActions {
                storyQuickActionsOverlay(topInset: max(resolvedTopInset, 47))
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .topTrailing)))
                    .zIndex(20)
            }

            if !isUIHidden && isKeyboardVisible && !isOwnStory && authorAllowsReactions {
                Color.black.opacity(0.32)
                    .frame(
                        width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                        height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
                    )
                    .position(
                        x: geometry.size.width / 2 + (geometry.safeAreaInsets.trailing - geometry.safeAreaInsets.leading) / 2,
                        y: geometry.size.height / 2 + (geometry.safeAreaInsets.bottom - geometry.safeAreaInsets.top) / 2
                    )
                    .allowsHitTesting(false)
                    .zIndex(3)

                StoryQuickReactionsGrid(
                    reactions: Array(EmojiReactionDefaults.story.prefix(8))
                ) { reaction in
                    isTextFieldFocused = false
                    sendReaction(
                        reaction,
                        sourcePoint: CGPoint(x: captureRect.midX, y: captureRect.midY)
                    )
                }
                .position(
                    x: captureRect.midX,
                    y: captureRect.minY + max(140, (captureRect.height - keyboardHeight) * 0.62)
                )
                .zIndex(4)
            }

            // MARK: - 5. INPUT AREA
            if !isUIHidden {
                if usesDuoSystemViewerChrome {
                    // Duo: insights / reply van en systemViewerToolbar (rail/pill nativo).
                    // Composer solo si está abierto (historia ajena).
                    if !isOwnStory && (isDuoReplyComposerPresented || isKeyboardVisible) {
                        VStack {
                            Spacer()
                            glassmorphicBottomArea
                                .padding(.horizontal, 16)
                                .padding(.bottom, isKeyboardVisible ? keyboardHeight + 6 : max(8, resolvedBottomInset - 18))
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        .animation(.easeInOut(duration: 0.25), value: keyboardHeight)
                    }
                } else if isOwnStory && !isKeyboardVisible {
                    // iPhone: hueco inferior completo (barra de siempre).
                    glassmorphicBottomArea
                        .padding(.horizontal, 16)
                        .frame(width: geometry.size.width)
                        .position(x: geometry.size.width / 2, y: bottomChromeMidY)
                } else {
                    VStack {
                        Spacer()

                        glassmorphicBottomArea
                            .padding(.horizontal, 16)
                            .padding(.bottom, isKeyboardVisible ? keyboardHeight + 6 : max(8, resolvedBottomInset - 18))
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    .animation(.easeInOut(duration: 0.25), value: keyboardHeight)
                }
            }

            // MARK: - 7. Status toast — parte baja del canvas
            if showSuccessMessage {
                GlassmorphicSuccessMessage(
                    text: successMessageText,
                    isError: successMessageIsError,
                    isProgress: successMessageIsProgress
                )
                .frame(width: captureRect.width, height: captureRect.height, alignment: .bottom)
                .padding(.bottom, 18)
                .position(x: captureRect.midX, y: captureRect.midY)
                .allowsHitTesting(false)
                .transition(MotionPolicy.Transition.enterPop)
                .zIndex(10)
            }

            if let confirmationKind = activeStoryConfirmation {
                GlassmorphicStoryConfirmationDialog(
                    title: confirmationTitle(for: confirmationKind),
                    message: confirmationMessage(for: confirmationKind),
                    confirmTitle: confirmationConfirmTitle(for: confirmationKind),
                    cancelTitle: confirmationCancelTitle(for: confirmationKind),
                    isDestructive: true,
                    onConfirm: {
                        handleStoryConfirmation(confirmationKind)
                    },
                    onCancel: {
                        clearAllStoryConfirmations()
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(30)
            }
        }
        .coordinateSpace(name: "storyViewerSpace")
        .environment(\.storyEffectsActive, isDeckPageActive)
        .onAppear {
            interactionCaptureRect = captureRect
        }
        .onChange(of: captureRect) { _, newValue in
            interactionCaptureRect = newValue
        }
        .permissionPrimerGate(photosSaveGate)
        .sheet(item: $originalAudioSheet, onDismiss: finishAudioSheet) { source in
            let clip = story.stickers?.first { $0.stickerId == source.stickerId }
            StoryMusicTrackSheet(track: StoryMusicTrack(id: source.id, title: NSLocalizedString("story.audio.original", comment: "Original audio"), artist: clip?.originalAudioId == nil ? story.username : "", duration: clip?.audioDuration ?? 15), originalAudio: source, onCreatorTap: { creatorId in
                pendingOriginalAudioCreatorId = creatorId
                originalAudioSheet = nil
            }, onItemTap: { kind, ownerId, id in
                pendingAudioItem = (kind, ownerId, id)
                originalAudioSheet = nil
            })
        }
        .sheet(item: $musicTrackSheet, onDismiss: finishAudioSheet) { track in
            StoryMusicTrackSheet(track: track, currentStoryId: story.id, onItemTap: { kind, ownerId, id in
                pendingAudioItem = (kind, ownerId, id)
                musicTrackSheet = nil
            })
        }
        .fullScreenCover(item: $audioStoryRoute, onDismiss: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { resumeStory() }
        }) { route in
            StoriesView(startAtUserId: route.userId, ringNavigationUserIds: [route.userId], startStoryId: route.startStoryId)
                .environmentObject(FirestoreService.shared)
        }
        .sheet(isPresented: $showAIInfoSheet, onDismiss: { resumeStory() }) {
            AIContentInfoSheet(source: story.aiLabelSource)
        }
        .sheet(isPresented: $showMomentDetail) {
            if let momentId = targetMomentId, let userId = targetMomentUserId,
               !momentId.isEmpty, !userId.isEmpty {
                MomentDetailFromNotificationView(
                    momentId: momentId,
                    userId: userId,
                    isPresented: $showMomentDetail
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("OpenMomentFromStory"))) { notification in
            if let userInfo = notification.userInfo,
               let momentId = userInfo["momentId"] as? String,
               let userId = userInfo["userId"] as? String {
                self.targetMomentId = momentId
                self.targetMomentUserId = userId
                self.showMomentDetail = true
                self.pauseStory()
            }
        }
        .onChange(of: showMomentDetail) { oldValue, newValue in
            if !newValue {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.resumeStory()
                }
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
    }

    private var interactiveRootView: AnyView {
        let base = Group {
            if usesDuoSystemViewerChrome {
                // Carril o barra de sistema: respetar safe area (como storyeditor).
                GeometryReader { geometry in
                    geometryStackView(for: geometry)
                }
            } else {
                GeometryReader { geometry in
                    geometryStackView(for: geometry)
                }
                .ignoresSafeArea(.all)
            }
        }
        .background(colorScheme == .dark ? Color(hex: "0B1215") : Color(hex: "FAF9F6"))
        .scaleEffect(zoomScale)

        return AnyView(
            base
                .simultaneousGesture(holdToPauseGesture)
                .simultaneousGesture(unifiedDragGesture)
                .simultaneousGesture(pinchGesture)
                .simultaneousGesture(
                    TapGesture()
                        .onEnded { _ in
                            if isTextFieldFocused {
                                isTextFieldFocused = false
                            }
                        }
                )
        )
    }

    private var lifecycleBoundView: AnyView {
        AnyView(
            interactiveRootView
                .onAppear {
                    lastPreparedStoryId = story.id
                    textMotionReplayToken &+= 1
                    prepareAndStartStory()
                    setupKeyboardNotifications()
                    if storyStickers.isEmpty {
                        storyStickers = resolvedStoryStickers(for: story)
                    }
                    preloadNextStory()
                    if let chainId = story.chainId {
                        checkCanContinueChain(chainId: chainId)
                    }
                    if story.chainId != nil {
                        loadChainStories()
                    }
                    if isOwnStory {
                        prefetchOwnStoryInsights()
                    }
                }
                .onDisappear {
                    stopAndCleanupStory()
                    removeKeyboardNotifications()
                    if let storyId = story.id {
                        storyViewModel.stopObservingReactions(storyId: storyId)
                    }
                }
                .onChange(of: story.id) { oldStoryId, newStoryId in
                    if let chainId = story.chainId {
                        checkCanContinueChain(chainId: chainId)
                    }
                    if oldStoryId != newStoryId {
                        isStoryVideoReady = false
                        textMotionReplayToken &+= 1
                        DispatchQueue.main.async {
                            refreshStoryPlaybackIfNeeded()
                        }
                        if isOwnStory {
                            prefetchOwnStoryInsights()
                        }
                    }
                }
                .onChange(of: storyIndex) { oldIndex, newIndex in
                    refreshStoryPlaybackIfNeeded()
                }
                .onChange(of: isDeckPageActive) { _, isActive in
                    if isActive {
                        markStoryAsViewedIfNeeded()
                        resumeStory()
                    } else {
                        pauseStory()
                    }
                }
        )
    }

    @ViewBuilder
    private var storyViewerOverlayZStack: some View {
        ZStack {
            lifecycleBoundView
                .sheet(isPresented: $showViewers, onDismiss: {
                    resumeStory()
                }) {
                    GlassmorphicViewersSheet(
                        story: story,
                        viewers: storyViewModel.storyViewers[story.id ?? ""] ?? [],
                        reactions: storyViewModel.storyReactions[story.id ?? ""] ?? [],
                        initialTab: activitySheetInitialTab
                    )
                    .onAppear {
                        pauseStory()
                    }
                }
                .sheet(isPresented: $showStoryReactionEmojiPicker) {
                    EmojiPickerView(isPresented: $showStoryReactionEmojiPicker, onSelect: { emoji in
                        sendReaction(emoji, sourcePoint: smileyButtonCenter)
                        showStoryReactionEmojiPicker = false
                    })
                    .chatPickerSheetPresentation()
                }

            if showStoryShareSheet {
                StoryShareBottomSheet(story: story, isPresented: $showStoryShareSheet)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .bottom).combined(with: .opacity)
                        )
                    )
                    .zIndex(1001)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: showStoryShareSheet)
    }

    private var overlayBoundView: AnyView {
        AnyView(overlayBoundViewWithConfirmationHandlers)
    }

    private var overlayBoundViewWithConfirmationHandlers: some View {
        overlayBoundViewWithSheetHandlers
            .onChange(of: showingBlockConfirmation) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showDeleteConfirmation) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showUnfollowConfirmation) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showMuteConfirmation) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showBestFriendsOptOutConfirmation) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
    }

    private var overlayBoundViewWithSheetHandlers: some View {
        overlayBoundViewWithMediaHandlers
            .onChange(of: showingReportSheet) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showViewers) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showStoryShareSheet) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showStoryReactionEmojiPicker) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
    }

    private var overlayBoundViewWithMediaHandlers: some View {
        storyViewerOverlayZStack
            .onChange(of: selectedPhoto) { _, newPhoto in
                handleEphemeralPhoto(newPhoto)
            }
            .onChange(of: showReactions) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
            .onChange(of: showEphemeralPicker) { _, isOpen in
                pauseOrResumeStory(forOverlay: isOpen)
            }
    }

    /// Al cerrar la hoja de audio: perfil del creador, historia/momento elegido en la cuadrícula o reanudar.
    private func finishAudioSheet() {
        if let creatorId = pendingOriginalAudioCreatorId {
            pendingOriginalAudioCreatorId = nil
            profileRoute = FeedProfileSheetRoute(userId: creatorId)
            pauseStory()
        } else if let item = pendingAudioItem {
            pendingAudioItem = nil
            openAudioItem(kind: item.kind, ownerId: item.ownerId, id: item.id)
        } else {
            resumeStory()
        }
    }

    private func openAudioItem(kind: StoryAudioUsage.Kind, ownerId: String, id: String) {
        switch kind {
        case .moment:
            targetMomentId = id
            targetMomentUserId = ownerId
            showMomentDetail = true
            pauseStory()
        case .story:
            if id == story.id {
                resumeStory()
            } else if ownerId == story.authorId, onJumpToStory?(id) == true {
                // El cambio de `story.id` prepara y arranca la nueva historia.
            } else {
                audioStoryRoute = StoryUserPresentationRoute(userId: ownerId, startStoryId: id)
                pauseStory()
            }
        }
    }

    private func pauseOrResumeStory(forOverlay isPresented: Bool) {
        if isPresented {
            pauseStory()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                resumeStory()
            }
        }
    }

    /// ≡ Android: tap en foto/username → `profileRoute`; al volver (`profileRoute == nil`) reanuda.
    private func openAuthorProfileFromHeader() {
        guard !story.authorId.isEmpty else { return }
        profileRoute = FeedProfileSheetRoute(userId: story.authorId)
        pauseStory()
        onProfileTap()
    }

    private var profileAndChainBoundView: AnyView {
        AnyView(
            NavigationStack {
                overlayBoundView
                    .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ShowUserProfileFromStory"))) { notification in
                        if let userId = notification.object as? String, !userId.isEmpty {
                            profileRoute = FeedProfileSheetRoute(userId: userId)
                            pauseStory()
                        }
                    }
                    .userProfileNavigationDestination(
                        item: $profileRoute,
                        namespace: profileZoomNamespace
                    )
                    .onChange(of: profileRoute) { _, newValue in
                        if newValue == nil {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                resumeStory()
                            }
                        }
                    }
                    .sheet(isPresented: $showChainView, onDismiss: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            resumeStory()
                        }
                        if let continuation = pendingChainContinuation {
                            pendingChainContinuation = nil
                            // The chain sheet is now fully dismissed. Dismiss the
                            // viewer as well before asking TabBarView to present the
                            // creator, otherwise the creator is presented behind it.
                            continueStoryChain(
                                chainId: continuation.id,
                                chainTitle: continuation.title,
                                chainPosition: continuation.position
                            )
                        } else if let selection = pendingChainStorySelection {
                            pendingChainStorySelection = nil
                            onOpenChainStory(selection.stories, selection.index)
                        }
                    }) {
                        StoryChainView(
                            chainId: selectedChainId,
                            chainTitle: selectedChainTitle,
                            canContinueChain: canContinueChain,
                            initialStory: story,
                            initialStoryId: selectedChainStoryId.isEmpty ? nil : selectedChainStoryId,
                            initialChainPosition: selectedChainStoryPosition,
                            onOpenStory: { stories, index in
                                pendingChainStorySelection = (stories, index)
                            },
                            onContinueChain: { chainId, chainTitle, chainPosition in
                                pendingChainContinuation = (chainId, chainTitle, chainPosition)
                            }
                        )
                        .background(Color.clear)
                        .presentationDragIndicator(.visible)
                    }
                    .onChange(of: showChainView) { _, isOpen in
                        if isOpen {
                            pauseStory()
                        }
                    }
                    .onChange(of: profileRoute) { oldValue, newValue in
                        if newValue == nil && oldValue != nil {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                resumeStory()
                            }
                        }
                    }
                    .toolbar(usesDuoSystemViewerChrome ? .visible : .hidden, for: .navigationBar)
                    .toolbar {
                        if #available(iOS 27.1, *), usesDuoSystemViewerChrome {
                            systemViewerToolbar
                        }
                    }
            }
        )
    }

    // MARK: - Glassmorphic Components

    private func audienceForSegment(index: Int) -> String? {
        guard let storiesForAuthor = storyViewModel.stories[story.authorId],
              storiesForAuthor.indices.contains(index) else {
            return nil
        }
        return storiesForAuthor[index].audience
    }

    private func glassmorphicHeader(showsViewerActions: Bool) -> some View {
        HStack(spacing: 12) {
            Button(action: openAuthorProfileFromHeader) {
                HStack(spacing: 10) {
                    ZStack {
                        if let profileImagePath = story.profileImagePath {
                            KFImage(URL(string: profileImagePath))
                                .resizable()
                                .scaledToFill()
                                .frame(width: 38, height: 38)
                                .clipShape(Circle())
                                .userProfileZoomSource(
                                    userId: story.authorId,
                                    namespace: profileZoomNamespace,
                                    cornerRadius: 19
                                )
                                .overlay(
                                    Circle()
                                        .stroke(Color.white.opacity(0.44), lineWidth: 1)
                                )
                                .shadow(color: Color.black.opacity(0.38), radius: 10, x: 0, y: 5)
                        } else {
                            Circle()
                                .fill(Color.black.opacity(0.16))
                                .frame(width: 38, height: 38)
                                .momentsChromeGlass(in: Circle())

                            Image(systemName: "person.circle.fill")
                                .foregroundStyle(.white.opacity(0.7))
                                .font(.system(size: 28))
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(story.username)
                                .foregroundStyle(.white)
                                .font(.system(size: legacyPoppinsSize(15), weight: .bold))
                                .lineLimit(1)
                                .shadow(color: Color.black.opacity(0.60), radius: 5, x: 0, y: 2)

                            if story.authorId == Auth.auth().currentUser?.uid {
                                CurrentUserVerifiedBadge(size: 12)
                            } else {
                                VerifiedBadgeView(userId: story.authorId, size: 12)
                            }
                            Text(timeAgoString(from: story.timestamp))
                                .foregroundStyle(.white.opacity(0.85))
                                .font(.system(size: legacyPoppinsSize(11)))
                                .lineLimit(1)
                                .shadow(color: Color.black.opacity(0.55), radius: 4, x: 0, y: 2)
                        }

                        if let music = story.stickers?.compactMap(\.music).first {
                            Label("\(music.track.title) · \(music.track.artist) ›", systemImage: "music.note")
                                .font(.caption2).foregroundStyle(.white).lineLimit(1)
                                .shadow(color: .black.opacity(0.55), radius: 4)
                                .contentShape(Rectangle())
                                .highPriorityGesture(TapGesture().onEnded { pauseStory(); musicTrackSheet = music.track })
                        } else if let clip = story.stickers?.first(where: { $0.type == "audio" && $0.audioURL != nil }), let clipId = clip.stickerId, let storyId = story.id {
                            Button {
                                pauseStory()
                                originalAudioSheet = StoryOriginalAudioSource(ownerId: story.authorId, storyId: storyId, stickerId: clipId)
                            } label: {
                                Label("\(NSLocalizedString("story.audio.original", comment: "Original audio"))\(clip.originalAudioId == nil ? " · " + story.username : "") ›", systemImage: "waveform")
                                    .font(.caption2).foregroundStyle(.white).lineLimit(1)
                                    .shadow(color: .black.opacity(0.55), radius: 4)
                            }.buttonStyle(.plain)
                        }

                        // Etiqueta de contenido creado con IA
                        if story.aiGenerated {
                            AIContentBadgeLabel(foreground: .white.opacity(0.85))
                                .shadow(color: .black.opacity(0.55), radius: 4)
                                .contentShape(Rectangle())
                                .highPriorityGesture(TapGesture().onEnded { pauseStory(); showAIInfoSheet = true })
                        }
                    }
                }
            }
            .buttonStyle(PlainButtonStyle())

            Spacer()

            HStack(alignment: .top, spacing: 8) {
                if story.chainId != nil, story.chainTitle != nil, story.chainPosition != nil {
                    Button(action: {
                        let isOpeningChainActions = !showChainActions
                        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.row) {
                            showChainActions = isOpeningChainActions
                        }
                        if isOpeningChainActions {
                            pauseStory()
                        } else {
                            resumeStory()
                        }
                    }) {
                        Image(systemName: "link")
                            .foregroundStyle(MomentsChromeGlass.contentColor(for: colorScheme))
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.001))
                            .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .overlay(alignment: .topTrailing) {
                        if showChainActions,
                           let chainId = story.chainId,
                           let chainTitle = story.chainTitle,
                           let chainPosition = story.chainPosition {
                            chainActionsPanel(
                                chainId: chainId,
                                chainTitle: chainTitle,
                                chainPosition: chainPosition
                            )
                            .offset(x: 0, y: 50)
                            .transition(.liquidGlassStretch)
                            .zIndex(10)
                        }
                    }
                }

                if showsViewerActions {
                    Button(action: toggleQuickActions) {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(MomentsChromeGlass.contentColor(for: colorScheme))
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.001))
                            .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                    }
                    .buttonStyle(PlainButtonStyle())

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .foregroundStyle(MomentsChromeGlass.contentColor(for: colorScheme))
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.001))
                            .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                    }
                }
            }
        }
    }

    /// Abierto (regular / open vertical): toolbar rica. Cerrado compact: menos texto.
    private var ownStoryToolbarIsRich: Bool {
        if usesDuoVerticalViewerChrome {
            return horizontalSizeClass == .regular
        }
        return usesDuoOpenVerticalViewerChrome
    }

    private var ownStoryToolbarAudience: ContentAudience {
        ContentAudience.fromAudienceValue(story.audience)
    }

    private var ownStoryToolbarDurationHours: Int {
        story.expirationHours == 48 ? 48 : 24
    }

    private var ownStoryToolbarReactionCount: Int {
        currentStoryReactions.latestPerUser().count
    }

    @available(iOS 27.1, *)
    @ToolbarContentBuilder
    private var systemViewerToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button(action: toggleQuickActions) {
                Label("storyContextMenu.more", systemImage: "ellipsis")
            }

            Button(action: onClose) {
                Label("stories.close", systemImage: "xmark")
            }
        }
        .axisBehavior(.verticalPreferred)

        // Mantiene la navegación contextual arriba y las acciones de la
        // historia en su propio tramo del carril.
        ToolbarSpacer(.flexible, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            if isOwnStory {
                Button {
                    fetchViewersAndShow(tab: 0)
                } label: {
                    // No usar Label { } icon: — el slot de icono del toolbar
                    // escala assets custom y deja StoryActivityEmptyIcon enorme.
                    HStack(spacing: 4) {
                        StoryOwnToolbarActivityIcon(
                            viewers: currentStoryViewers,
                            isRich: ownStoryToolbarIsRich
                        )
                        if ownStoryToolbarIsRich {
                            Text(MomentsFormat.count(currentStoryViewers.count, style: .socialMetric))
                        }
                    }
                }
                .accessibilityLabel(
                    currentStoryViewers.isEmpty
                        ? NSLocalizedString("stories.ownBottom.noViews", comment: "")
                        : String(
                            format: NSLocalizedString("stories.ownBottom.viewsMany", comment: ""),
                            currentStoryViewers.count
                        )
                )

                if ownStoryToolbarIsRich {
                    Label {
                        Text("\(ownStoryToolbarDurationHours)h")
                    } icon: {
                        AudienceIconView(
                            audience: ownStoryToolbarAudience,
                            size: AudienceIconMetrics.storyBottomBarCompact,
                            tintColor: storyViewerChromeColors.messageTextColor
                        )
                    }
                    .accessibilityLabel(
                        String(
                            format: NSLocalizedString(
                                "stories.ownBottom.audienceDurationAccessibility",
                                comment: ""
                            ),
                            StoryAudienceBottomInfo.title(for: story.audience, listName: nil),
                            "\(ownStoryToolbarDurationHours)h"
                        )
                    )
                } else {
                    AudienceIconView(
                        audience: ownStoryToolbarAudience,
                        size: AudienceIconMetrics.storyBottomBarCompact,
                        tintColor: storyViewerChromeColors.messageTextColor
                    )
                    .accessibilityLabel(
                        StoryAudienceBottomInfo.title(for: story.audience, listName: nil)
                    )
                }

                if isEveryoneStoryAudience {
                    Button {
                        pauseStory()
                        showStoryShareSheet = true
                    } label: {
                        Label("stories.ownBottom.share", systemImage: "paperplane")
                    }
                }

                if ownStoryToolbarReactionCount > 0 {
                    Button {
                        fetchViewersAndShow(tab: 1)
                    } label: {
                        Label {
                            Text(MomentsFormat.count(ownStoryToolbarReactionCount, style: .socialMetric))
                        } icon: {
                            Image(systemName: "heart.fill")
                        }
                    }
                    .accessibilityLabel(
                        String(
                            format: NSLocalizedString("stories.ownBottom.reactionsCount", comment: ""),
                            ownStoryToolbarReactionCount
                        )
                    )
                }
            } else {
                if authorAllowsMessages {
                    Button {
                        isDuoReplyComposerPresented = true
                        DispatchQueue.main.async {
                            isTextFieldFocused = true
                        }
                    } label: {
                        Label("stories.sendMessagePlaceholder", systemImage: "message")
                    }
                }

                if authorAllowsReactions {
                    Button {
                        isDuoReplyComposerPresented = true
                        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
                            showReactions.toggle()
                        }
                    } label: {
                        Label("stories.reactions", systemImage: "heart")
                    }
                }

                if authorAllowsEphemeralPhotos {
                    PhotosPicker(
                        selection: $selectedPhoto,
                        matching: .images
                    ) {
                        Label {
                            Text("chat.ephemeral.title")
                        } icon: {
                            AttachmentIconView(
                                icon: .storyEphemeral,
                                size: 22,
                                tintColor: storyViewerChromeColors.messageTextColor
                            )
                        }
                    }
                }

                if isEveryoneStoryAudience {
                    Button {
                        pauseStory()
                        showStoryShareSheet = true
                    } label: {
                        Label("stories.ownBottom.share", systemImage: "paperplane")
                    }
                }
            }
        }
        .axisBehavior(.verticalPreferred)
    }

    @ViewBuilder
    private func chainActionsPanel(chainId: String, chainTitle: String, chainPosition: Int) -> some View {
        let chainPanelPrimary = colorScheme == .dark ? Color.white : Color.black
        let chainPanelSecondary = colorScheme == .dark ? Color.white.opacity(0.88) : Color.black.opacity(0.82)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(chainPanelSecondary)
                    .font(.system(size: 13, weight: .semibold))

                Text(String(format: NSLocalizedString("storyChains.part", comment: "Part"), chainPosition, chainTitle))
                    .foregroundStyle(chainPanelSecondary)
                    .font(.system(size: legacyPoppinsSize(12), weight: .medium))
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                Button(action: {
                    showChainActions = false
                    showChainView(
                        chainId: chainId,
                        chainTitle: chainTitle,
                        initialStoryId: story.id,
                        initialChainPosition: chainPosition
                    )
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 13, weight: .semibold))
                        Text(NSLocalizedString("storyChains.viewChain", comment: "View Chain"))
                            .font(.system(size: legacyPoppinsSize(13), weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(chainPanelPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.001))
                    .momentsChromeGlass(in: Capsule(), interactive: true)
                }
                .buttonStyle(PlainButtonStyle())

                if canContinueChain {
                    Button(action: {
                        showChainActions = false
                        continueStoryChain(chainId: chainId, chainTitle: chainTitle, chainPosition: chainPosition)
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Text(NSLocalizedString("storyChains.continueStory", comment: "Continue Story"))
                                .font(.system(size: legacyPoppinsSize(13), weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(chainPanelPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(Color.white.opacity(0.001))
                        .momentsChromeGlass(in: Capsule(), interactive: true)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }

            if chainStories.count > 1 {
                HStack(spacing: 10) {
                    Button(action: {
                        goToPreviousChainPart()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .semibold))
                            Text(
                                currentChainIndex > 0
                                    ? String(format: NSLocalizedString("storyChains.partShort", comment: "Part number"), currentChainIndex)
                                    : NSLocalizedString("storyChains.start", comment: "Start of chain")
                            )
                            .font(.system(size: legacyPoppinsSize(13), weight: .medium))
                            .lineLimit(1)
                        }
                        .foregroundStyle(chainPanelPrimary.opacity(currentChainIndex > 0 ? 1 : 0.45))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(Color.white.opacity(0.001))
                        .momentsChromeGlass(in: Capsule(), interactive: currentChainIndex > 0)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(currentChainIndex <= 0)

                    Button(action: {
                        goToNextChainPart()
                    }) {
                        HStack(spacing: 6) {
                            Text(
                                currentChainIndex < chainStories.count - 1
                                    ? String(format: NSLocalizedString("storyChains.partShort", comment: "Part number"), currentChainIndex + 2)
                                    : NSLocalizedString("storyChains.end", comment: "End of chain")
                            )
                            .font(.system(size: legacyPoppinsSize(13), weight: .medium))
                            .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(chainPanelPrimary.opacity(currentChainIndex < chainStories.count - 1 ? 1 : 0.45))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(Color.white.opacity(0.001))
                        .momentsChromeGlass(in: Capsule(), interactive: currentChainIndex < chainStories.count - 1)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(currentChainIndex >= chainStories.count - 1)
                }
            }
        }
        .padding(12)
        .frame(width: 270, alignment: .leading)
        .background(Color.white.opacity(0.001))
        .momentsChromeGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: false)
    }

    private func storyQuickActionsOverlay(topInset: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    dismissQuickActions()
                }

            storyQuickActionsDropdown
                .padding(.top, topInset + 74)
                .padding(.trailing, 16)
        }
    }

    private var storyQuickActionsDropdown: some View {
        StoryQuickActionsMenu(
            isOwnStory: story.authorId == Auth.auth().currentUser?.uid,
            canLeaveBestFriends: canOptOutFromAuthorBestFriends,
            textColor: quickActionTextColor,
            dividerColor: quickActionDividerColor,
            onViewActivity: {
                dismissQuickActions(resume: false)
                fetchViewersAndShow()
            },
            onSave: {
                dismissQuickActions(resume: false)
                photosSaveGate.requestAccess {
                    saveStoryToDevice()
                }
            },
            onDelete: {
                dismissQuickActions(resume: false)
                showDeleteConfirmation = true
            },
            onUnfollow: {
                dismissQuickActions(resume: false)
                showUnfollowConfirmation = true
            },
            onMute: {
                dismissQuickActions(resume: false)
                showMuteConfirmation = true
            },
            onReport: {
                dismissQuickActions(resume: false)
                onReportStory()
            },
            onLeaveBestFriends: {
                dismissQuickActions(resume: false)
                showBestFriendsOptOutConfirmation = true
            }
        )
    }


    // MARK: - Bottom Area
    private var glassmorphicBottomArea: some View {
        return VStack(spacing: 12) {
            // ✅ REACCIONES: Solo mostrar si el autor las permite
            if showReactions && authorAllowsReactions && !isKeyboardVisible {
                StoryReactionsStrip(
                    reactions: reactions,
                    showReactions: showReactions,
                    onReaction: { reaction in
                        sendReaction(reaction, sourcePoint: smileyButtonCenter)
                    },
                    onMoreReactions: {
                        showStoryReactionEmojiPicker = true
                    }
                )
            }

            // Barra de insights para historias propias (actividad, audiencia, reacciones).
            if isOwnStory {
                StoryOwnStoryBottomBar(
                    viewers: currentStoryViewers,
                    reactions: currentStoryReactions,
                    audience: story.audience,
                    customListId: story.customListId,
                    expirationHours: story.expirationHours,
                    authorId: story.authorId,
                    onViewActivity: { fetchViewersAndShow(tab: 0) },
                    onReactionsActivity: { fetchViewersAndShow(tab: 1) },
                    showsShare: isEveryoneStoryAudience,
                    onShare: {
                        pauseStory()
                        showStoryShareSheet = true
                    }
                )
            }

            // ✅ ÁREA DE INTERACCIÓN: Solo para historias de otros usuarios
            if !isOwnStory {
                if authorAllowsMessages || authorAllowsReactions || authorAllowsEphemeralPhotos || isEveryoneStoryAudience {
                    HStack(spacing: 10) {
                        let showsReplyComposer = authorAllowsMessages
                            || (!authorAllowsMessages && (authorAllowsReactions || authorAllowsEphemeralPhotos))

                        if showsReplyComposer {
                            HStack(spacing: 8) {
                                if authorAllowsMessages {
                                    TextField(storyMessagePlaceholder, text: $messageText, axis: .vertical)
                                        .foregroundStyle(storyViewerChromeColors.messageTextColor)
                                        .font(.system(size: legacyPoppinsSize(14)))
                                        .padding(.leading, 4)
                                        .lineLimit(1...3)
                                        .focused($isTextFieldFocused)
                                        .submitLabel(.send)
                                        .onSubmit {
                                            if !messageText.isEmpty {
                                                sendMessage()
                                            }
                                        }
                                        .onChange(of: isTextFieldFocused) { _, focused in
                                            if focused {
                                                pauseStory()
                                            } else {
                                                if messageText.isEmpty {
                                                    isDuoReplyComposerPresented = false
                                                }
                                                resumeStory()
                                            }
                                        }
                                } else {
                                    HStack(spacing: 8) {
                                        Image(systemName: "slash.circle")
                                            .foregroundStyle(storyViewerChromeColors.replyBarSecondaryText)
                                            .font(.system(size: 14, weight: .medium))

                                        Text(storyRepliesDisabledPlaceholder)
                                            .foregroundStyle(storyViewerChromeColors.replyBarSecondaryText)
                                            .font(.system(size: legacyPoppinsSize(14)))
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 4)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .frame(maxWidth: .infinity)
                            .background(Color.white.opacity(0.001))
                            .momentsChromeGlass(in: Capsule(), interactive: !isVanishActiveWithAuthor)
                            .overlay {
                                if isVanishActiveWithAuthor {
                                    Capsule()
                                        .stroke(
                                            vanishReplyStrokeColor,
                                            style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                                        )
                                        .allowsHitTesting(false)
                                }
                            }
                            .onAppear {
                                storyViewModel.fetchVanishState(withAuthor: story.authorId) { active in
                                    isVanishActiveWithAuthor = active
                                }
                            }
                            .onChange(of: story.authorId) { _, newAuthorId in
                                isVanishActiveWithAuthor = false
                                storyViewModel.fetchVanishState(withAuthor: newAuthorId) { active in
                                    isVanishActiveWithAuthor = active
                                }
                            }
                        } else if isEveryoneStoryAudience {
                            Spacer(minLength: 0)
                        }

                        // Iconos agrupados pegados a la derecha del input
                        HStack(spacing: 2) {
                            if !isKeyboardVisible && authorAllowsReactions && (messageText.isEmpty || !authorAllowsMessages) {
                                storyViewerReplyActionButton(
                                    systemImage: showReactions ? "heart.fill" : "heart",
                                    accessibilityLabel: NSLocalizedString("stories.reactions", comment: "")
                                ) {
                                    MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
                                        showReactions.toggle()
                                    }
                                }
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.onAppear {
                                            let frame = geo.frame(in: .named("storyViewerSpace"))
                                            smileyButtonCenter = CGPoint(x: frame.midX, y: frame.midY)
                                        }
                                        .onChange(of: geo.size) { _, _ in
                                            let frame = geo.frame(in: .named("storyViewerSpace"))
                                            smileyButtonCenter = CGPoint(x: frame.midX, y: frame.midY)
                                        }
                                    }
                                )
                                .onChange(of: showReactions) { _, isOpen in
                                    if isOpen {
                                        pauseStory()
                                    } else {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                            resumeStory()
                                        }
                                    }
                                }
                            }

                            if !isKeyboardVisible && authorAllowsEphemeralPhotos {
                                storyViewerReplyActionButton(
                                    attachmentIcon: .storyEphemeral,
                                    accessibilityLabel: NSLocalizedString("chat.ephemeral.title", comment: "")
                                ) {
                                    showEphemeralPicker = true
                                }
                                .photosPicker(isPresented: $showEphemeralPicker, selection: $selectedPhoto, matching: .images)
                                .onChange(of: showEphemeralPicker) { _, isOpen in
                                    if isOpen {
                                        pauseStory()
                                    } else {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                            resumeStory()
                                        }
                                    }
                                }
                            }

                            if !messageText.isEmpty && authorAllowsMessages {
                                storyViewerReplyActionButton(
                                    systemImage: "paperplane.fill",
                                    accessibilityLabel: NSLocalizedString("messaging.sendMessage", comment: "")
                                ) {
                                    sendMessage()
                                }
                                .transition(MotionPolicy.Transition.enterPop)
                            }

                            if isEveryoneStoryAudience && messageText.isEmpty {
                                storyViewerShareActionButton
                                    .transition(MotionPolicy.Transition.enterPop)
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: messageText.isEmpty)
                    }
                    .animation(MotionPolicy.animation(MotionPolicy.Spring.toast, value: keyboardHeight), value: keyboardHeight)
                } else {
                    StoryNoInteractionsNotice()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, isKeyboardVisible ? 0 : (isOwnStory ? 0 : 25))
        .frame(maxWidth: .infinity)
    }

    /// Acciones de una historia ajena en el carril Duo compacto.
    /// Vertical = cerrado / horizontal; horizontal = abierto vertical (hueco top).
    @ViewBuilder
    private func duoCompactReplyRail(layout: StoryOwnStoryBottomBar.Layout = .vertical) -> some View {
        let buttons = Group {
            if authorAllowsMessages {
                storyViewerReplyActionButton(
                    systemImage: "message",
                    accessibilityLabel: NSLocalizedString("stories.sendMessagePlaceholder", comment: "")
                ) {
                    isDuoReplyComposerPresented = true
                    DispatchQueue.main.async {
                        isTextFieldFocused = true
                    }
                }
            }

            if authorAllowsReactions {
                storyViewerReplyActionButton(
                    systemImage: showReactions ? "heart.fill" : "heart",
                    accessibilityLabel: NSLocalizedString("stories.reactions", comment: "")
                ) {
                    isDuoReplyComposerPresented = true
                    MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
                        showReactions.toggle()
                    }
                }
            }

            if authorAllowsEphemeralPhotos {
                storyViewerReplyActionButton(
                    attachmentIcon: .storyEphemeral,
                    accessibilityLabel: NSLocalizedString("chat.ephemeral.title", comment: "")
                ) {
                    showEphemeralPicker = true
                }
                .photosPicker(isPresented: $showEphemeralPicker, selection: $selectedPhoto, matching: .images)
            }

            if isEveryoneStoryAudience {
                storyViewerShareActionButton
            }
        }

        Group {
            if layout == .horizontal {
                HStack(spacing: 12) { buttons }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(height: 48)
            } else {
                VStack(spacing: 12) { buttons }
                    .padding(.vertical, 8)
                    .frame(width: 48)
            }
        }
        .momentsChromeGlass(in: Capsule(), interactive: true)
    }

    private var storyViewerShareActionButton: some View {
        storyViewerReplyActionButton(
            systemImage: "paperplane",
            accessibilityLabel: NSLocalizedString("stories.ownBottom.share", comment: "")
        ) {
            pauseStory()
            showStoryShareSheet = true
        }
    }

    private func storyViewerReplyActionButton(
        systemImage: String? = nil,
        attachmentIcon: AttachmentIcon? = nil,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let attachmentIcon {
                    AttachmentIconView(
                        icon: attachmentIcon,
                        preset: .storyReplyAction,
                        tintColor: storyViewerChromeColors.messageTextColor
                    )
                } else {
                    Image(systemName: systemImage ?? "questionmark")
                        .font(.system(size: 22, weight: .regular))
                }
            }
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(storyViewerChromeColors.messageTextColor)
                .frame(width: 34, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    private func contentView(canvasRect: CGRect) -> some View {
        let resolvedScreenSize = CGSize(
            width: max(canvasRect.width, 1),
            height: max(canvasRect.height, 1)
        )
        let canvasShape = FeedMomentCardLayout.continuousRoundedRect
        let mediaAspectRatio = StoryViewerScreen.parseAspectRatio(story.aspectRatio)
            ?? (resolvedScreenSize.width / resolvedScreenSize.height)
        let presentationMode = StoryMediaLayoutRules.presentationMode(
            for: mediaAspectRatio,
            canvasAspectRatio: resolvedScreenSize.width / resolvedScreenSize.height
        )

        return ScreenshotProtectedView(
            isProtected: (story.audience?.lowercased() ?? "") != "everyone",
            fillsContainer: true,
            cornerRadius: storyViewerCanvasCornerRadius
        ) {
            ZStack {
                // ✅ CONTENIDO PRINCIPAL (imagen/video)
                Group {
                    if story.mediaItem.type == .video, let url = URL(string: story.mediaItem.url) {
                        ZStack {
                            GlassmorphicStoryVideoPlayer(
                                url: url,
                                isPlaying: Binding(
                                    get: { !playbackCoordinator.isPaused },
                                    set: { playbackCoordinator.setPausedFromVideoBinding(!$0) }
                                ),
                                isReadyToPlay: $isStoryVideoReady,
                                isMutedExternally: shouldMuteVideoForReveal,
                                isHorizontalVideo: StoryViewerScreen.isHorizontalAspectRatio(story.aspectRatio),
                                videoGravity: presentationMode.videoGravity,
                                shouldLoop: false,
                                initialSeek: didApplyInitialElapsed ? 0 : initialElapsed,
                                onProgressUpdate: { newProgress in
                                    playbackCoordinator.updateVideoProgress(newProgress, for: story)
                                },
                                onVideoComplete: {
                                    if playbackCoordinator.canAdvanceAfterVideoComplete() {
                                        onNext()
                                    }
                                }
                            )

                            VideoPosterOverlay(
                                posterURLString: story.mediaItem.thumbnailUrl,
                                isReadyToPlay: isStoryVideoReady,
                                contentMode: presentationMode.swiftUIContentMode,
                                cornerRadius: storyViewerCanvasCornerRadius
                            )
                        }
                        .frame(width: canvasRect.width, height: canvasRect.height)
                        .id(story.id)
                    
                    } else if story.mediaItem.type == .image, let url = URL(string: story.mediaItem.url) {
                        ZStack {
                            KFImage(url)
                                .placeholder {
                                    ZStack {
                                        Color.black
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                            .scaleEffect(1.2)
                                    }
                                }
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: canvasRect.width, height: canvasRect.height)
                                .blur(radius: 20)
                                .scaleEffect(1.1)
                                .clipped()

                            KFImage(url)
                                .placeholder {
                                    ZStack {
                                        Color.black
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                            .scaleEffect(1.2)
                                    }
                                }
                                .resizable()
                                .aspectRatio(contentMode: presentationMode.swiftUIContentMode)
                                .frame(width: canvasRect.width, height: canvasRect.height)
                        }
                    } else {
                        ZStack {
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.black.opacity(0.85),
                                    Color.black.opacity(0.6),
                                    Color.black.opacity(0.4)
                                ]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            VStack(spacing: 12) {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.white.opacity(0.6))
                                Text("stories.contentUnavailable")
                                    .foregroundStyle(.white.opacity(0.8))
                                    .font(.system(size: legacyPoppinsSize(16), weight: .medium))
                            }
                        }
                        .frame(width: canvasRect.width, height: canvasRect.height)
                    }
                }

                if !isKeyboardVisible {
                    StoryNavigationTouchAreas(
                        canvasSize: resolvedScreenSize,
                        shouldSuppressNavigationTapAt: { localPoint in
                            shouldSuppressNavigationTap(
                                atCanvasPoint: localPoint,
                                captureRect: CGRect(origin: .zero, size: resolvedScreenSize)
                            )
                        },
                        onPrevious: onPrevious,
                        onNext: onNext
                    )
                    .allowsHitTesting(
                        !isStoryInteractionBlocked
                            && !(deckGestureGate?.suppressStoryNavigationGestures ?? false)
                            && !(deckGestureGate?.suppressViewerGestures ?? false)
                    )
                }
            }
            .clipShape(canvasShape)
            .contentShape(canvasShape)
            .compositingGroup()
        }
    }

    private func keyWindowSafeAreaInsets() -> UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
        let keyWindow = windowScene?.windows.first(where: \.isKeyWindow)
        return keyWindow?.safeAreaInsets ?? .zero
    }

    private func keyWindowBounds() -> CGRect? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive }
        let scene = activeScene ?? scenes.first
        return scene?.windows.first(where: { $0.isKeyWindow })?.bounds
    }

    private func stableViewportSize(for proxy: GeometryProxy) -> CGSize {
        guard let windowBounds = keyWindowBounds() else { return proxy.size }
        return CGSize(
            width: max(proxy.size.width, windowBounds.width),
            height: max(proxy.size.height, windowBounds.height)
        )
    }

    // MARK: - ✅ PRELOADING
    private func preloadNextStory() {
        // ✅ Obtener todas las historias del usuario actual
        let userId = story.authorId
        guard let allStories = storyViewModel.stories[userId],
              let currentStoryId = story.id else {
            return
        }

        // ✅ Precargar la siguiente historia
        storyViewModel.preloadNextStory(currentStoryId: currentStoryId, allStories: allStories)
    }

    // MARK: - Keyboard Handling
    private func setupKeyboardNotifications() {
        NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { notification in
            if let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toast) {
                    keyboardHeight = keyboardFrame.height
                    isKeyboardVisible = true
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { _ in
            MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toast) {
                keyboardHeight = 0
                isKeyboardVisible = false
            }
        }
    }

    private func removeKeyboardNotifications() {
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)

        // Clear focus and resume story smoothly
        if isTextFieldFocused {
            isTextFieldFocused = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                resumeStory()
            }
        }
    }

    // MARK: - Gestures

    private var storyMessagePlaceholder: String {
        if isVanishActiveWithAuthor {
            return NSLocalizedString("chat.input.vanish.placeholder", comment: "Vanish mode input placeholder")
        }
        let format = NSLocalizedString("stories.sendMessagePlaceholder", comment: "Send story message placeholder")
        return String(format: format, story.username)
    }

    private var storyRepliesDisabledPlaceholder: String {
        NSLocalizedString("stories.repliesDisabledPlaceholder", comment: "Story replies disabled placeholder")
    }

    private func isProtectedGestureStart(_ location: CGPoint) -> Bool {
        gestureCoordinator.isInTopOrBottomProtectedChrome(location, screenSize: screenSize)
            || gestureCoordinator.region(
                containing: location,
                in: activeInteractionRegions,
                supporting: .holdPause
            ) != nil
    }

    private func isUnrevealedRevealActive() -> Bool {
        guard storyStickers.contains(where: { $0.type == .reveal }),
              let storyId = story.id,
              !storyId.isEmpty else {
            return false
        }
        return !UserDefaults.standard.bool(forKey: "reveal_revealed_\(storyId)")
    }

    private var shouldMuteVideoForReveal: Bool {
        story.mediaItem.type == .video && isUnrevealedRevealActive()
    }

    private var isStoryInteractionBlocked: Bool {
        isMenuInteractionActive
            || showQuickActions
            || showViewers
            || showingReportSheet
            || showingBlockConfirmation
            || profileRoute != nil
            || showChainView
            || showReactions
            || showEphemeralPicker
            || showBestFriendsOptOutConfirmation
            || showDeleteConfirmation
            || showUnfollowConfirmation
            || showMuteConfirmation
    }

    private var holdToPauseGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard canStartHoldGesture(from: value.startLocation) else { return }

                if abs(value.translation.width) > 14 || abs(value.translation.height) > 14 {
                    cancelPendingHoldPause()
                    return
                }

                guard holdPauseWorkItem == nil, holdStartLocation == nil else { return }
                holdStartLocation = value.startLocation

                let workItem = DispatchWorkItem {
                    guard self.canStartHoldGesture(from: value.startLocation) else { return }
                    self.isHoldingStory = true
                    self.pauseStory()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        self.isUIHidden = true
                    }
                }

                holdPauseWorkItem = workItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: workItem)
            }
            .onEnded { _ in
                let shouldResume = isHoldingStory
                cancelPendingHoldPause()
                isHoldingStory = false

                if shouldResume {
                    suppressNavigationTapUntil = Date().addingTimeInterval(0.25)
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isUIHidden = false
                    }
                    resumeStory()
                }
            }
    }

    private func canStartHoldGesture(from location: CGPoint) -> Bool {
        gestureCoordinator.shouldAllowHoldStart(
            at: location,
            screenSize: screenSize,
            canvasRect: normalizedInteractionCanvasRect,
            regions: activeInteractionRegions,
            gate: deckGestureGate,
            isKeyboardVisible: isKeyboardVisible,
            overlaysBlocked: isStoryInteractionBlocked
        )
    }

    private var shouldSuppressNavigationTap: Bool {
        guard let suppressNavigationTapUntil else { return false }
        return Date() < suppressNavigationTapUntil
    }

    private var activeInteractionRegions: [StoryGestureRegion] {
        deckGestureGate?.interactionRegions ?? []
    }

    private var normalizedInteractionCanvasRect: CGRect {
        interactionCaptureRect.isEmpty ? CGRect(origin: .zero, size: screenSize) : interactionCaptureRect
    }

    private func shouldSuppressNavigationTap(atCanvasPoint point: CGPoint, captureRect: CGRect) -> Bool {
        let screenPoint = CGPoint(
            x: captureRect.minX + point.x,
            y: captureRect.minY + point.y
        )
        return shouldSuppressNavigationTap
            || gestureCoordinator.shouldSuppressNavigationTap(
                at: screenPoint,
                in: captureRect,
                regions: activeInteractionRegions,
                gate: deckGestureGate
            )
    }

    private func cancelPendingHoldPause() {
        holdPauseWorkItem?.cancel()
        holdPauseWorkItem = nil
        holdStartLocation = nil
    }

    // ✅ UNIFIED GESTURE: Drag + Swipe Up
    private var unifiedDragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard !isStoryInteractionBlocked else { return }

                guard gestureCoordinator.shouldAllowUnifiedViewerDragStart(
                    at: value.startLocation,
                    screenSize: screenSize,
                    canvasRect: normalizedInteractionCanvasRect,
                    regions: activeInteractionRegions,
                    gate: deckGestureGate,
                    overlaysBlocked: isStoryInteractionBlocked
                ) else {
                    return
                }

                if !playbackCoordinator.isPaused && !isHoldingStory && isDeckPageActive {
                    pauseStory()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isUIHidden = true
                    }
                }

                if gestureActionTriggered { return }

                // SWIPE UP (Quick Reply)
                if value.translation.height < -60 && abs(value.translation.width) < 50 {
                    if authorAllowsMessages {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.impactOccurred()
                        withAnimation {
                            isTextFieldFocused = true
                            isUIHidden = false
                        }
                        gestureActionTriggered = true
                    }
                }
            }
            .onEnded { value in
                guard !isStoryInteractionBlocked else { return }

                guard gestureCoordinator.shouldAllowUnifiedViewerDragStart(
                    at: value.startLocation,
                    screenSize: screenSize,
                    canvasRect: normalizedInteractionCanvasRect,
                    regions: activeInteractionRegions,
                    gate: deckGestureGate,
                    overlaysBlocked: isStoryInteractionBlocked
                ) else {
                    return
                }

                isHoldingStory = false
                cancelPendingHoldPause()
                gestureActionTriggered = false

                if isUIHidden {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isUIHidden = false
                    }
                }

                if !isTextFieldFocused && isDeckPageActive {
                    resumeStory()
                }
            }
    }

    // ✅ ZOOM: Gesto de pinch to zoom
    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !isStoryInteractionBlocked else { return }
                let newScale = lastZoomScale * value.magnification
                zoomScale = min(max(newScale, 1.0), 3.0) // Limitar zoom entre 1x y 3x
            }
            .onEnded { _ in
                guard !isStoryInteractionBlocked else { return }
                lastZoomScale = zoomScale

                // Volver a escala normal si es muy pequeña
                if zoomScale < 1.2 {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                    }
                }
            }
    }

    // MARK: - Actions

    // 🔗 STORY CHAINS: Navegar a la siguiente parte de la cadena
    private func goToNextChainPart() {
        guard currentChainIndex < chainStories.count - 1 else { return }

        let nextIndex = currentChainIndex + 1
        let nextStory = chainStories[nextIndex]

        // Actualizar el índice actual
        currentChainIndex = nextIndex

        // Notificar al padre para cambiar la historia
        NotificationCenter.default.post(
            name: NSNotification.Name("NavigateToChainStory"),
            object: nil,
            userInfo: [
                "storyId": nextStory.id ?? "",
                "chainIndex": nextIndex
            ]
        )
    }

    // 🔗 STORY CHAINS: Navegar a la parte anterior de la cadena
    private func goToPreviousChainPart() {
        guard currentChainIndex > 0 else { return }

        let previousIndex = currentChainIndex - 1
        let previousStory = chainStories[previousIndex]

        // Actualizar el índice actual
        currentChainIndex = previousIndex

        // Notificar al padre para cambiar la historia
        NotificationCenter.default.post(
            name: NSNotification.Name("NavigateToChainStory"),
            object: nil,
            userInfo: [
                "storyId": previousStory.id ?? "",
                "chainIndex": previousIndex
            ]
        )
    }

    // 🔗 STORY CHAINS: Cargar todas las historias de la cadena
    private func loadChainStories() {
        guard let chainId = story.chainId else { return }

        isLoadingChainStories = true

        Task {
            do {
                let storiesSnapshot = try await firestoreService.db
                    .collectionGroup("stories")
                    .whereField("chainId", isEqualTo: chainId)
                    .whereField("audience", isEqualTo: "everyone")
                    .order(by: "chainPosition")
                    .limit(to: StoryChainLimits.maxParts)
                    .getDocuments()

                let stories = storiesSnapshot.documents.compactMap { doc in
                    try? doc.data(as: Story.self)
                }

                await MainActor.run {
                    chainStories = stories

                    // Encontrar el índice de la historia actual
                    if let currentStoryId = story.id {
                        currentChainIndex = stories.firstIndex { $0.id == currentStoryId } ?? 0
                    }

                    isLoadingChainStories = false
                }
            } catch {
                await MainActor.run {
                    isLoadingChainStories = false
                }
            }
        }
    }

    private func sendMessage() {
        guard !messageText.isEmpty, let storyId = story.id else { return }

        let messageToSend = messageText
        messageText = "" // Clear immediately for better UX
        isTextFieldFocused = false // Dismiss keyboard
        showProgressAnimation(NSLocalizedString("stories.sendingMessage", comment: "Story message sending"))

        storyViewModel.sendMessage(
            to: story.authorId,
            storyId: storyId,
            message: messageToSend
        ) { result in
            switch result {
            case .success:
                InAppNotificationService.shared.showActionToast(
                    .plain("stories.messageSent", fallback: "Message sent", icon: "paperplane.fill")
                )
            case .failure(let error):
                // Restore message if failed
                messageText = messageToSend
                showErrorAnimation(error.localizedDescription)
            }
        }
    }

    private func sendReaction(_ reaction: String, sourcePoint: CGPoint? = nil) {
        guard let storyId = story.id else { return }

        emojiUsageTracker.increment(reaction)

        storyViewModel.sendReaction(
            to: story.authorId,
            storyId: storyId,
            reaction: reaction
        ) { result in
            switch result {
            case .success:
                InAppNotificationService.shared.showActionToast(
                    .plain("stories.reactionSent", fallback: "Reaction sent", icon: "heart.fill")
                )
            case .failure(let error):
                showErrorAnimation(error.localizedDescription)
            }
        }

        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
            showReactions = false
        }

        StoryReactionBurst.emit(
            &floatingHearts,
            emoji: reaction,
            from: sourcePoint,
            in: screenSize
        ) { heartId in
            floatingHearts.removeAll { $0.id == heartId }
        }

        // ✅ Reanudar historia inmediatamente después de enviar reacción
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            resumeStory()
        }
    }

    private func handleEphemeralPhoto(_ photo: PhotosPickerItem?) {
        guard let photo = photo else { return }

        Task {
            do {
                guard let data = try await photo.loadTransferable(type: Data.self),
                      let uiImage = UIImage(data: data),
                      let storyId = story.id else {
                    showErrorAnimation(NSLocalizedString("stories.delivery.failed", comment: "Story media could not be loaded"))
                    return
                }

                storyViewModel.sendEphemeralMoment(
                    to: story.authorId,
                    storyId: storyId,
                    image: uiImage
                ) { result in
                    switch result {
                    case .success:
                        InAppNotificationService.shared.showActionToast(
                            .plain("stories.ephemeralSent", fallback: "Ephemeral moment sent", icon: "timer")
                        )
                        // ✅ Reanudar historia después de enviar foto efímera
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            resumeStory()
                        }
                    case .failure(let error):
                        showErrorAnimation(error.localizedDescription)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            resumeStory()
                        }
                    }
                }
            } catch {
                showErrorAnimation(NSLocalizedString("stories.delivery.failed", comment: "Story media could not be loaded"))
                // ✅ Reanudar historia si hay error
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    resumeStory()
                }
            }
        }
    }

    private func deleteStory() {
        guard let storyId = story.id else { return }

        pauseStory()
        showQuickActions = false

        storyViewModel.deleteStory(userId: story.authorId, storyId: storyId) { error in
            DispatchQueue.main.async {
                if let error {
                    let fallback = NSLocalizedString("storyContextMenu.actionFailed", comment: "Generic story action failed")
                    let message = error.localizedDescription.isEmpty ? fallback : error.localizedDescription
                    self.showSuccessAnimation(message)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.resumeStory()
                    }
                    return
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    if let onStoryDeleted {
                        onStoryDeleted()
                    } else {
                        self.onNext()
                    }
                }
            }
        }
    }

    private func prefetchOwnStoryInsights() {
        guard let storyId = story.id else { return }
        storyViewModel.fetchViewers(for: story.authorId, storyId: storyId) { _ in }
        storyViewModel.fetchReactions(for: story.authorId, storyId: storyId)
    }

    private func fetchViewersAndShow(tab: Int = 0) {
        guard let storyId = story.id else { return }

        activitySheetInitialTab = tab
        pauseStory()
        storyViewModel.fetchViewers(for: story.authorId, storyId: storyId) { _ in
            storyViewModel.fetchReactions(for: story.authorId, storyId: storyId)
            showViewers = true
            showQuickActions = false
        }
    }

    private func saveStoryToDevice() {
        guard !isSavingStoryToDevice else { return }
        isSavingStoryToDevice = true
        showQuickActions = false
        showProgressAnimation(NSLocalizedString("stories.savingVideo", comment: "Saving story video"))
        let stickers = storyStickers
        let layoutSize = normalizedInteractionCanvasRect.size
        Task {
            defer {
                isSavingStoryToDevice = false
                resumeStory()
            }
            do {
                let fileURL = try await StoryDownloadComposer.exportToTemporaryVideo(
                    story: story,
                    stickers: stickers,
                    layoutSize: layoutSize,
                    colorScheme: colorScheme
                )
                defer { try? FileManager.default.removeItem(at: fileURL) }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: fileURL, options: nil)
                }
                InAppNotificationService.shared.showActionToast(
                    .plain("stories.savedVideo", fallback: "Video saved", icon: "square.and.arrow.down.fill")
                )
            } catch {
                showErrorAnimation(error.localizedDescription)
            }
        }
    }

    private func showSuccessAnimation(_ message: String) {
        showFeedbackAnimation(message, isError: false, isProgress: false, autoHide: true)
    }

    private func showProgressAnimation(_ message: String) {
        showFeedbackAnimation(message, isError: false, isProgress: true, autoHide: false)
    }

    private func showErrorAnimation(_ message: String) {
        AppLog.error("Story interaction failed: \(message)")
        showFeedbackAnimation(message, isError: true, isProgress: false, autoHide: true)
    }

    private func showFeedbackAnimation(_ message: String, isError: Bool, isProgress: Bool, autoHide: Bool) {
        successMessageHideWorkItem?.cancel()
        successMessageText = message
        successMessageIsError = isError
        successMessageIsProgress = isProgress
        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
            showSuccessMessage = true
        }

        guard autoHide else { return }
        let work = DispatchWorkItem {
            MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toggle) {
                showSuccessMessage = false
            }
        }
        successMessageHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func pauseForMenuInteraction() {
        pauseStory()
        isMenuInteractionActive = true
        menuAutoResumeWorkItem?.cancel()

        let workItem = DispatchWorkItem {
            let isAnyOverlayVisible = self.showQuickActions
                || self.showViewers
                || self.showingReportSheet
                || self.showingBlockConfirmation
                || self.profileRoute != nil
                || self.showChainView
                || self.showReactions
                || self.showEphemeralPicker
                || self.showBestFriendsOptOutConfirmation
                || self.showDeleteConfirmation
                || self.showUnfollowConfirmation
                || self.showMuteConfirmation

            if isAnyOverlayVisible {
                self.menuAutoResumeWorkItem = nil
                return
            }

            self.isMenuInteractionActive = false
            self.resumeStory()
            self.menuAutoResumeWorkItem = nil
        }

        menuAutoResumeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: workItem)
    }

    private func cancelMenuAutoResume() {
        menuAutoResumeWorkItem?.cancel()
        menuAutoResumeWorkItem = nil
        isMenuInteractionActive = false
    }

    private func toggleQuickActions() {
        if showQuickActions {
            dismissQuickActions()
        } else {
            pauseForMenuInteraction()
            withAnimation(.spring(response: 0.26, dampingFraction: 0.92)) {
                showQuickActions = true
            }
        }
    }

    private func dismissQuickActions(resume: Bool = true) {
        let shouldResume = resume
        withAnimation(.spring(response: 0.24, dampingFraction: 0.92)) {
            showQuickActions = false
        }
        cancelMenuAutoResume()

        guard shouldResume else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            self.resumeStory()
        }
    }

    private func optOutFromBestFriends() {
        pauseStory()
        bestFriendsService.optOutFromBestFriends(of: story.authorId) { error in
            DispatchQueue.main.async {
                if let error = error {
                    let fallback = NSLocalizedString("bestFriends.optOut.error", comment: "Could not leave best friends")
                    let message = error.localizedDescription.isEmpty ? fallback : error.localizedDescription
                    self.showSuccessAnimation(message)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.resumeStory()
                    }
                    return
                }

                InAppNotificationService.shared.showActionToast(.leftBestFriends(of: self.story.username))
                if let currentUserId = Auth.auth().currentUser?.uid {
                    StorySeenStateService.shared.invalidate(
                        viewerId: currentUserId,
                        authorId: self.story.authorId
                    )
                }

                // Dar tiempo a leer el mensaje y mantener flujo natural de historias.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    self.onNext()
                }
            }
        }
    }

    private func unfollowStoryAuthor() {
        guard let currentUserId = Auth.auth().currentUser?.uid, currentUserId != story.authorId else {
            return
        }

        pauseStory()
        firestoreService.unfollowUser(currentUserId: currentUserId, targetUserId: story.authorId) { error in
            DispatchQueue.main.async {
                if let error = error {
                    let fallback = NSLocalizedString("storyContextMenu.actionFailed", comment: "Generic story action failed")
                    let message = error.localizedDescription.isEmpty ? fallback : error.localizedDescription
                    self.showSuccessAnimation(message)
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.resumeStory()
                }
            }
        }
    }

    private func muteStoryAuthor() {
        guard let currentUserId = Auth.auth().currentUser?.uid, currentUserId != story.authorId else {
            return
        }

        pauseStory()
        firestoreService.db
            .collection("users")
            .document(currentUserId)
            .updateData([
                "muteSettings.mutedUsers": FieldValue.arrayUnion([story.authorId])
            ]) { error in
                DispatchQueue.main.async {
                    if let error = error {
                        let fallback = NSLocalizedString("storyContextMenu.actionFailed", comment: "Generic story action failed")
                        let message = error.localizedDescription.isEmpty ? fallback : error.localizedDescription
                        self.showSuccessAnimation(message)
                    } else {
                    InAppNotificationService.shared.showActionToast(.muted(self.story.username))
                    }

                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.resumeStory()
                    }
                }
            }
    }

    // MARK: - Story Playback

    private func prepareAndStartStory() {
        let elapsed = didApplyInitialElapsed ? 0 : initialElapsed
        didApplyInitialElapsed = true
        playbackCoordinator.prepareStory(story, initialElapsed: elapsed, onImageComplete: onNext)
        loadAuthorInteractionSettings()

        guard isDeckPageActive else {
            playbackCoordinator.pauseStory()
            return
        }

        markStoryAsViewedIfNeeded()
    }

    private func markStoryAsViewedIfNeeded() {
        guard isDeckPageActive, let storyId = story.id else { return }

        storyViewModel.markStoryAsViewed(
            userId: story.authorId,
            storyId: storyId,
            storyTimestamp: story.timestamp,
            audience: story.audience
        )
    }

    private func stopAndCleanupStory() {
        cancelMenuAutoResume()
        cancelPendingHoldPause()
        isHoldingStory = false
        playbackCoordinator.stopStory()
    }


    // ✅ SIMPLIFICADO: Solo cambiar estado
    private func pauseStory() {
        playbackCoordinator.pauseStory()
    }

    private func resumeStory() {
        // ✅ REFUERZO SEGURO: No reanudar si cualquier overlay está visible o si hay teclado/drag
        let isAnyOverlayVisible = musicTrackSheet != nil || originalAudioSheet != nil || audioStoryRoute != nil || showMomentDetail || showAIInfoSheet || showQuickActions || showViewers || showingReportSheet || showingBlockConfirmation || profileRoute != nil || showChainView || showReactions || showEphemeralPicker || showBestFriendsOptOutConfirmation || showDeleteConfirmation || showUnfollowConfirmation || showMuteConfirmation

        let canResume = !isKeyboardVisible && !isDragging && !isMenuInteractionActive && !isAnyOverlayVisible && isDeckPageActive
        playbackCoordinator.resumeStory(story, canResume: canResume, onImageComplete: onNext)
    }

    // MARK: - Helpers

    private func handleStoryChange() {
        // ✅ SIMPLIFICADO: Cleanup inmediato
        stopAndCleanupStory()

        // ✅ SIMPLIFICADO: Sin delay, transición inmediata
        prepareAndStartStory()
    }

    private func timeAgoString(from date: Date) -> String {
        MomentsFormat.relativeTime(from: date)
    }

    private func loadAuthorInteractionSettings() {
        if let settings = story.interactionSettings {
            authorAllowsMessages = settings["allowStoryMessages"] ?? true
            authorAllowsReactions = settings["allowStoryReactions"] ?? true
            authorAllowsEphemeralPhotos = settings["allowStoryEphemeralPhotos"] ?? true
            return
        }

        FirestoreService().db.collection("users").document(story.authorId).getDocument { document, error in
            DispatchQueue.main.async {
                if let document = document, document.exists,
                   let data = document.data(),
                   let visibilitySettings = data["contentVisibilitySettings"] as? [String: Any] {

                    self.authorAllowsMessages = visibilitySettings["allowStoryMessages"] as? Bool ?? true
                    self.authorAllowsReactions = visibilitySettings["allowStoryReactions"] as? Bool ?? true
                    self.authorAllowsEphemeralPhotos = visibilitySettings["allowStoryEphemeralPhotos"] as? Bool ?? true
                }
            }
        }
    }

    // 🔗 FUNCIÓN: Verificar si el usuario puede continuar la cadena
    private func checkCanContinueChain(chainId: String) {

        guard let currentUserId = Auth.auth().currentUser?.uid else {

            canContinueChain = false
            return
        }


        // 🔥 LÓGICA MEJORADA: 1. Intentar obtener configuración desde la colección global 'storyChains'
        let firestoreService = FirestoreService()
        firestoreService.db.collection("storyChains").document(chainId).getDocument { snapshot, error in
            if let document = snapshot, document.exists, let data = document.data() {

                self.processChainMetadata(data, currentUserId: currentUserId)
                return
            }

            // 2. FALLBACK: Si no existe el documento global, buscar la primera historia (legacy)

            self.fallbackToCheckFirstPart(chainId: chainId, currentUserId: currentUserId)
        }
    }

    // 🔗 AUXILIAR: Procesar metadata de la cadena (desde global o primera parte)
    private func processChainMetadata(_ data: [String: Any], currentUserId: String) {
        // El autor original de la cadena siempre puede continuarla
        let authorId = data["authorId"] as? String ?? ""
        if authorId == currentUserId {

            DispatchQueue.main.async {
                self.canContinueChain = true
            }
            return
        }

        // Verificar si se permite que otros continúen
        let allowOthersToContinue = data["allowOthersToContinue"] as? Bool ?? true


        if !allowOthersToContinue {

            DispatchQueue.main.async {
                self.canContinueChain = false
            }
            return
        }

        // Verificar audiencia de continuación
        let continuationAudience = data["continuationAudience"] as? String ?? "everyone"

        checkContinuationAudience(continuationAudience: continuationAudience, data: data, currentUserId: currentUserId)
    }

    // 🔗 FALLBACK: Buscar la primera parte de la cadena (lógica antigua)
    private func fallbackToCheckFirstPart(chainId: String, currentUserId: String) {
        let authorId = story.authorId
        let firestoreService = FirestoreService()

        firestoreService.db.collection("users").document(authorId).collection("stories")
            .whereField("chainId", isEqualTo: chainId)
            .whereField("audience", isEqualTo: "everyone") // Las cadenas son públicas; así lo pueden comprobar las reglas
            .whereField("chainPosition", isEqualTo: 1) // Primera parte
            .limit(to: 1)
            .getDocuments { snapshot, error in
                if let document = snapshot?.documents.first {
                    let data = document.data()

                    self.processChainMetadata(data, currentUserId: currentUserId)
                } else {

                    self.ultimateFallbackSearch(chainId: chainId, currentUserId: currentUserId)
                }
            }
    }

    // 🔗 ÚLTIMO RECURSO: Búsqueda global de la primera parte
    private func ultimateFallbackSearch(chainId: String, currentUserId: String) {
        let firestoreService = FirestoreService()
        firestoreService.db.collectionGroup("stories")
            .whereField("chainId", isEqualTo: chainId)
            .whereField("audience", isEqualTo: "everyone")
            .whereField("chainPosition", isEqualTo: 1)
            .limit(to: 1)
            .getDocuments { snapshot, error in
                guard let document = snapshot?.documents.first else {

                    DispatchQueue.main.async {
                        self.canContinueChain = false
                    }
                    return
                }
                let data = document.data()


                self.processChainMetadata(data, currentUserId: currentUserId)
            }
    }


    // 🔗 FUNCIÓN: Verificar audiencia de continuación
    private func checkContinuationAudience(continuationAudience: String, data: [String: Any], currentUserId: String) {
        let authorId = data["authorId"] as? String ?? ""


        switch continuationAudience {
        case "everyone":

            DispatchQueue.main.async {
                canContinueChain = true

            }

        case "mutuals":

            // Verificar conexión mutua usando PrivacyService
            let privacyService = PrivacyService()
            privacyService.checkMutualConnection(user1: currentUserId, user2: authorId) { isMutual in
                DispatchQueue.main.async {
                    canContinueChain = isMutual

                }
            }

        case "bestFriends":

            // Verificar si el autor tiene al usuario actual en sus mejores amigos
            let privacyService = PrivacyService()
            privacyService.checkIfBestFriend(userId: authorId, friendId: currentUserId) { isBestFriend in
                DispatchQueue.main.async {
                    canContinueChain = isBestFriend

                }
            }

        case "custom":

            // Verificar usuarios específicos
            let continuationCustomViewers = data["continuationCustomViewers"] as? [String] ?? []
            DispatchQueue.main.async {
                canContinueChain = continuationCustomViewers.contains(currentUserId)

            }

        case "customList":

            // Verificar lista personalizada
            let continuationCustomListId = data["continuationCustomListId"] as? String
            let authorId = data["authorId"] as? String ?? ""

            if let listId = continuationCustomListId {
                // Usar PrivacyService para obtener miembros de la lista
                let privacyService = PrivacyService()
                privacyService.getCustomListViewers(
                    listId: listId,
                    ownerId: authorId
                ) { members in
                    DispatchQueue.main.async {
                        canContinueChain = members.contains(currentUserId)

                    }
                }
            } else {

                DispatchQueue.main.async {
                    canContinueChain = false
                }
            }

        default:

            DispatchQueue.main.async {
                canContinueChain = false
            }
        }
    }

    // 🔗 FUNCIÓN: Continuar cadena de historias
    private func continueStoryChain(chainId: String, chainTitle: String, chainPosition: Int) {
        dismiss()

        // Wait until the full-screen story viewer has completed dismissal. SwiftUI
        // permits only one presentation at a time from this hierarchy.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            NotificationCenter.default.post(
                name: NSNotification.Name("OpenCreatorForChain"),
                object: nil,
                userInfo: [
                    "chainId": chainId,
                    "chainTitle": chainTitle,
                    "chainPosition": chainPosition
                ]
            )
        }
    }

    // 🔗 FUNCIÓN: Mostrar vista de cadena completa
    private func showChainView(chainId: String, chainTitle: String, initialStoryId: String? = nil, initialChainPosition: Int? = nil) {
        pauseStory()
        selectedChainId = chainId
        selectedChainTitle = chainTitle
        selectedChainStoryId = initialStoryId ?? ""
        selectedChainStoryPosition = initialChainPosition ?? 1
        showChainView = true
    }
}
