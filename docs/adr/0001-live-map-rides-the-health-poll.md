# The live map rides the health poll

The paired iPad needs the workspace map to follow the Mac. We deliver it on the existing 3-second health exchange: each request names the map revision the iPad holds, and the reply carries the whole map only when the Mac’s current revision differs. The read-only map tolerates a lag of one poll, the transport today is one authenticated request per TLS connection, and a single exchange keeps the map on the same evidence and deadlines as health.

## Considered Options

- **A pushed stream on a long-lived connection.** The original plan said to push a snapshot when something meaningful changes. It needs a second transport mode, its own liveness rules and reconnect handling before the map shows anything. Revisit it when confirmed taps need their result sooner than a poll delivers.
- **A separate map fetch after the heartbeat reports a new revision.** It adds a round trip and a moment where the status knows of a map the panel does not hold, so **Ready** would flicker on every workspace switch.
