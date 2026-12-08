import Foundation
import SpaceTapCommand
import SpaceTapCore

extension SpacemanHealthPresentation {
    /// A permission hook's request. Until answering is built, every ask
    /// leaves the terminal's own prompt in charge at once.
    func askArrived(_ request: AgentAskRequest, connection: CommandConnection) {
        connection.reply(CommandReply(decision: nil))
    }
}
