import Darwin
import SpaceTapCommand

// `spacetap`: how an agent or its hook reaches the Space Tap companion.
// `signal` and `ask` exit 0 whatever happens, so a hook never breaks its agent.
signal(SIGPIPE, SIG_IGN)
exit(SpaceTapCommandLine(context: .process).run(Array(CommandLine.arguments.dropFirst())))
