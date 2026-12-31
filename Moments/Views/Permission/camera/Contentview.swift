import SwiftUI

struct ContentView: View {
    var body: some View {
        CameraPermissionsview(
            title: NSLocalizedString("permission.camera.primer.title", comment: "Camera primer title"),
            description: NSLocalizedString("permission.camera.primer.subtitle", comment: "Camera primer subtitle"),
            primaryActionTitle: NSLocalizedString("permission.primer.continue", comment: "Continue"),
            showsShutterUI: true
        ) {

        } panorama: {
            return Image(.pic1)
                .resizable()
            
        }
    }
}
