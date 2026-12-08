# An ask is answered through a hook that waits beside the terminal’s own prompt

An **agent** that needs permission stops at a prompt in its terminal. To answer from the iPad, the agent’s permission hook runs `spacetap ask`, which hands the request to the Mac companion and waits up to 120 seconds. Measured on Claude Code 2.1.339: the terminal’s prompt appears as the hook starts and stays usable while the hook waits; an answer at the terminal takes effect at once and leaves the hook running; a hook that allows closes the prompt; a hook that says nothing leaves the prompt in charge. So the iPad is a second place to answer and never the only one. Whichever answers first wins, an **ask** nobody answers is still a prompt at the terminal, and `spacetap ask` exits on its own once its ask is moot, because the agent does not stop a hook it no longer needs. Allow covers that one request. It is offered only when the whole request is on screen, and the buttons wake 0.6 seconds after the ask appears.

## Considered Options

- **Typing the answer into the terminal.** A source can send keys to a pane. Which key means yes depends on the prompt on screen at that instant, so a late keystroke could answer a different question.
- **Making the iPad the only prompt.** A hook can decide alone. An agent would then hang whenever the iPad is asleep or out of the room.
- **Allow always.** A hook can return a lasting rule. One touch on a small screen should not widen what an agent may do from then on.
