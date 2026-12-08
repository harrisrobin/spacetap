# The live map rides the health poll

The paired iPad needs the workspace map to follow the Mac. We deliver it on the existing 3-second health exchange: each request names the map version the iPad holds, a companion session and revision, and the reply carries the whole map only when the Mac’s current version differs. The read-only map tolerates a lag of one poll, the transport today is one authenticated request per TLS connection, and a single exchange keeps the map on the same evidence and deadlines as health.

Replies from the Mac may now be up to 512 KiB so that a whole map fits; requests from the iPad keep the 16 KiB limit. App icons are not part of the map. The iPad asks for each missing icon on its own request, beside the poll, so a slow icon can never delay or replace a health reply.

**Amended 2026-12-08: the request is held.** A lag of one poll stopped being tolerable once **agents** and **moves** rode the same exchange. The exchange keeps its shape and loses its wait. The iPad says how long the Mac may hold its request, at most 2 seconds, and the Mac answers the moment its reply would differ in anything the panel shows, or when the wait ends. The iPad asks again 100 ms after each reply. It is still one authenticated request per TLS connection on the same evidence, and every 6-second rule holds, measured when the reply is sent. A Mac says in its reply that it holds requests; with a Mac or an iPad from before the change, the 3-second poll goes on as before. The Mac learns of a change by watching the folder where Spaceman rewrites its state file, with a check every 3 seconds as a safety net.

## Considered Options

- **A pushed stream on a long-lived connection.** The original plan said to push a snapshot when something meaningful changes. It needs a second transport mode, its own liveness rules and reconnect handling before the map shows anything. Revisit it when confirmed taps need their result sooner than a poll delivers.
- **A separate map fetch after the heartbeat reports a new revision.** It adds a round trip and a moment where the status knows of a map the panel does not hold, so **Ready** would flicker on every workspace switch.
- **A pushed stream, considered again with the held request.** Holding one request gives the panel a change as soon as a stream would, without a second transport mode, a second set of liveness rules or reconnect handling. Each reply costs a new connection, which the half-second target leaves room for.
