import UIKit

final class WorkspaceViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Workspaces"
        view.backgroundColor = .systemBackground

        var state = UIContentUnavailableConfiguration.empty()
        state.image = UIImage(systemName: "desktopcomputer")
        state.text = "No Mac connected"
        contentUnavailableConfiguration = state
    }
}
