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
        window.rootViewController = UINavigationController(rootViewController: WorkspaceViewController())
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        workspaceViewController?.panelBecameActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        workspaceViewController?.panelEnteredBackground()
    }

    private var workspaceViewController: WorkspaceViewController? {
        (window?.rootViewController as? UINavigationController)?.viewControllers.first as? WorkspaceViewController
    }
}
