import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        // The panel is always dark, whatever the iPad's appearance setting.
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = WorkspaceViewController()
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        workspaceViewController?.panelBecameActive()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        workspaceViewController?.panelWillResignActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        workspaceViewController?.panelEnteredBackground()
    }

    private var workspaceViewController: WorkspaceViewController? {
        window?.rootViewController as? WorkspaceViewController
    }
}
