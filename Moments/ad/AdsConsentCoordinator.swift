import SwiftUI
import UIKit

/// Pide el permiso de seguimiento nada más entrar en la app, antes de cargar ningún anuncio.
/// Las cuentas Plus no ven anuncios: ni se les pregunta ni arranca el SDK.
@MainActor
final class AdsConsentCoordinator: ObservableObject {
    static let shared = AdsConsentCoordinator()

    @Published var isPresentingPrimer = false
    /// Ya se puede enseñar otra cosa (novedades, permiso de notificaciones…).
    private(set) var isResolved = false

    private var didStart = false
    private var isSplashFinished = false
    private var user: AppUser?

    private init() {}

    func splashFinished() {
        isSplashFinished = true
        startIfPossible()
    }

    /// `nil` mientras no haya sesión iniciada con el perfil cargado.
    func userChanged(_ user: AppUser?) {
        self.user = user
        startIfPossible()
    }

    func primerAccepted() {
        isPresentingPrimer = false
        Task {
            // El formulario y el aviso necesitan que la pantalla previa haya terminado de cerrarse.
            try? await Task.sleep(nanoseconds: 600_000_000)
            await finish()
        }
    }

    private func startIfPossible() {
        #if DEBUG
        if ScreenshotMode.isActive { return }
        #endif
        guard isSplashFinished, !didStart, let user else { return }
        guard !user.shouldHideAds else {
            isResolved = true
            return
        }
        didStart = true
        isResolved = false

        Task {
            guard AdMobConfiguration.shared.shouldAskForTracking else {
                await finish()
                return
            }
            // Si se abrió desde un enlace o «Compartir», espera a que esa pantalla se cierre.
            while UIApplication.shared.isPresentingModal {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            isPresentingPrimer = true
        }
    }

    private func finish() async {
        await AdMobConfiguration.shared.startConsentFlow()
        isResolved = true
        FeedNativeAdPool.shared.pump()
    }
}

private extension UIApplication {
    var isPresentingModal: Bool {
        connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .contains { $0.presentedViewController != nil }
    }
}

private struct AdsConsentModifier: ViewModifier {
    let user: AppUser?
    @ObservedObject private var coordinator = AdsConsentCoordinator.shared

    private var identity: String? {
        user.map { "\($0.id ?? "")-\($0.shouldHideAds)" }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: identity, initial: true) { _, _ in
                coordinator.userChanged(user)
            }
            .fullScreenCover(isPresented: $coordinator.isPresentingPrimer) {
                TrackingPermissionView(stage: .primer) {
                    coordinator.primerAccepted()
                }
            }
    }
}

extension View {
    func adsConsentFlow(user: AppUser?) -> some View {
        modifier(AdsConsentModifier(user: user))
    }
}
