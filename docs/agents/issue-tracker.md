# Issue tracker

Use GitHub Issues in `harrisrobin/spacetap` for tickets and specs. Pass
`--repo harrisrobin/spacetap` to `gh` issue commands so they target Space Tap
even when researching the vendored Spaceman code.

Read tickets with `gh issue view`. For new tickets, use `gh issue create`
with `--body-file` for multiline descriptions. Link child tickets as GitHub
sub-issues and record blockers using native issue dependencies. A ticket is
unblocked when all its blockers are closed.

PRs as a request surface: no.
