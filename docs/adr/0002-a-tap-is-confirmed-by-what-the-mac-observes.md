# A tap is confirmed by what the Mac observes, inside the tap’s own reply

Spaceman answers a switch command as soon as it is queued, before anything moves, and a switch that then fails is not in that answer. So the Mac sends a **tap**’s command once, then reads Spaceman’s state until it shows the requested workspace on screen on its display, and for a tile that tile focused, or until 2 seconds pass. Only then does it answer the iPad. That one reply carries the outcome, the same evidence a health reply carries, and the new map, so the panel changes in one step. An error Spaceman reports in `ctl status` while the Mac waits is **Switch failed**. Neither device sends a tap twice: an answer that never arrives is **Switch unconfirmed**, and the next health check shows what happened. From Spaceman v0.3.10 a `ctl debug` read waits for a command queued before it; on older builds it may return an earlier snapshot. Rereading until the result shows or 2 seconds pass is right for both, and the Mac keeps those reads one at a time because Spaceman's control socket serves at most four clients.

## Considered Options

- **Answer “queued” at once and let the 3-second health poll show the result.** A tap would look ignored for up to 3 seconds, and “confirmed” would mean only that Spaceman accepted the request.
- **Answer at once and have the iPad poll faster for a moment.** The iPad would need a second cadence, and would have to decide for itself whether what it sees is the result of its tap. The Mac can judge that with window identities the iPad never receives.
- **Retry a tap that got no answer.** Unsafe. Returning to the **previous workspace** is a toggle, so a repeat would undo the switch.
