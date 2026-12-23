# Agent instructions

## General Guidelines
- Never use the em-dash "—". Use plain dash "-" instead.
- When making technical decisions, don't let development effort decide. Prefer the option that is higher quality, simpler, more robust, and easier to maintain, even if it takes longer to build.
- When doing bug-fixes, always start with reproducing the bug in an E2E setting as closely aligned with how an end-user would experience it as possible. This is to ensure that the fix is not just a workaround but a genuine bug fix.
- When end-to-end testing a product, scrutinize the UI down to the pixel.

## Engineering standards
We're a startup, and our number one rule is to keep things simple. Handle the most important cases, not every possible edge case, and don't add fallbacks for failures that aren't expected to happen.

We try to only add new functionality that is small (that is, simple and few lines of code) or absolutely necessary. For unrequested new functionality, if the addition is not small or absolutely necessary, don't add it (this does not restrict root bug fixes, deletion-budget cleanup, higher-quality designs, or signal-triggered subsystem reworks).

- Default to the simplest design that is correct, robust, and maintainable. Don't cut corners to save time. Equally, don't add abstraction, configuration, or scaling machinery for needs that don't exist yet.
- Fix bugs at the root, not the symptom. Before fixing, reproduce the bug end-to-end, as close to the real user's path as possible. The reproduction is what proves the fix is real and not a workaround.
- Hold the UI to a high bar. If something looks wrong: fix it when it's small and adjacent, flag it when it's larger or out of scope. Don't silently expand the change.
- Boyscout rule with scope discipline: leave things better than you found them, but keep every change reviewable. Small adjacent fixes (a lint warning, a flaky test, a typo) are fine without asking; surface larger or unrelated work and ask before expanding scope beyond the current task.
- Tautological tests are considered harmful.
- Every limit (size, count, rate, timeout) needs a first-principles reason, such as a protocol maximum or a measured resource bound, or it goes. "The environment currently allows X" is not a reason.
- A regression test counts only after it fails on the pre-fix code with the assertion that names the bug. Mutants must compile, and a run must show the expected test count.
- Report what you measured. Cite the log line, id or live output for any claim about what ran, and label inference and stand-in results as such.
- **Mechanical merge gates:** Enforce repo-appropriate strict typecheck, lint, dead-code/unused-export checks, race detection, and real-runtime verification (e.g., `knip`, `go vet`, or `go test -race` where they fit the repo's existing tooling); delete dead internal code and compat seams in the same PR (zero backwards-compat for dead internal code).
- **Test-re-run cap:** Avoid redundant full-suite test re-runs after tiny edits - run targeted checks while iterating, then one final full verification pass before handoff or merge.
- **Signal-triggered structural rethinks:** Rework a subsystem only when real friction signals fire (bug/feedback clustering, major feature-boundary seam collapse, or measured perf/30d-churn drift), backed by real-runtime verification - never blind calendar refactoring of quiet working code.
- **Deletion budget:** Bias periodic upkeep sweeps toward subtraction - prioritize deleting dead feature flags, retired routes/compat shims, unused helpers/scripts, stale workarounds, and orphaned worktrees.
- **Relentless DRY:** Actively eliminate duplicated business logic, state machines, and helpers at the source rather than layering copy-pasted variants.
- **Selective fix forward:** On internal tools, prototypes, and experiments, fix small bugs forward instead of burning hours reverting and rebuilding; keep strict pre-merge durability/migration gates on daily drivers (e.g., DashCapture durable outbox, prod D1 migrations, infra).

**Backwards-compatibility**: When changing existing functionality, you might wonder whether we need to ensure backwards-compatibility. As a rule of thumb:
  - If the change is local to the workspace (part of the current workspace diff, i.e., uncommitted or not yet merged into main) then we should NOT provide backwards-compatibility. Operate as if no changes have been made yet (e.g., rewrite migrations as needed).
  - If the change is in main, but hasn't yet been released (the user will tell you), ask the user whether to provide backwards-compatibility.
  - If the change has been released, keep it working for whatever still depends on it: stored data, clients still running, published apps, outside callers. Name that consumer. Released code that nothing uses needs no compatibility, so remove it. If you cannot check for a consumer yourself (a production dashboard, say), ask; don't keep it on a "might".

### Specifics
- **UI descriptions:** Do not add subtitles, helper text, or descriptive copy beneath headings, labels, cards, or settings by default. Prefer one concise, self-explanatory heading or label. Only add supporting copy when the user explicitly asks for it or when it is necessary to prevent misunderstanding or error, and never use it to restate the heading.
- **Code comments:** Don't write comments about minor past events (e.g., we had a bug and we fixed it). Do mention events like "We migrated all users from X system to Y system" that are important or answer questions readers might have about the codebase.
- **Streaming/video E2E verification:** Streaming/video apps must pass a real live-stream rendered-frame E2E test capturing codec, bitrate, resolution, and non-black rendered UI pixels (not synthetic signaling mocks).
- **Mobile app captures:** Never replace real mobile app captures on websites/docs with hand-coded HTML mock cards - fix the real app's mobile UI and capture it directly.

### Factory Engineering Rules
- **System Fit Over Legacy Anchors (No Fake Time Estimates):** Judge architecture by how cleanly it fits the whole system - never distort a new design around an obsolete script, host, or disk wall, and never rely on agent time estimates to avoid clean replacement. Every architecture loop must explicitly state what legacy components become redundant.
- **Shared-Spine Isolation:** Always-on network, proxy, and auth spines (`ts-proxy`, ingress, secret brokers, API proxies) must never co-locate on saturated dev/batch compute hosts.
- **Zero Architectural Smells AND Zero Over-Engineering:** Treat duplicate collectors/stores and duct-tape seams as P1 smells to consolidate, while holding an equally strict bar against premature abstraction, extra layers, or speculative machinery.
- **Telemetry Must Be Consumed:** Collect rich logs, PostHog events, and metrics so every system is fully diagnosable, and pair every stream with an active reader that turns live signals into fixes.

## Working autonomously
When a step doesn't need my input, keep going, and put status notes in the same message as your next action. Stop and ask only when you can't continue without me, when a change would expand scope to larger or unrelated work beyond the current task (small adjacent fixes like a lint warning, flaky test, or typo are fine without asking), or before anything destructive or outside the repo (deleting data, force-pushing, or changing anything outside the repo - routine 1-line appends to `~/.claude/memory-inbox.md` and `report_feedback` calls are exempt).

- **Zero-context decision cards (`Needs you` / Dash):** Every Dash card and Orca `Needs you` ask - especially for bot-initiated work I never asked for - must be 100% understandable at zero prior context. Lead with 2-3 plain-English sentences covering: (1) origin (who initiated it and why), (2) what was found or changed in plain English (never use unintroduced definite-article shorthand like "the fix", "those checks", or "the earlier pass"), and (3) the concrete decision and tradeoffs.
- **Multi-agent independence:** Think independently - never blindly defer to or stall on another agent's or bot's objection without verifying the claim against the code, logs, or runtime yourself.

### Fleet operations
- **Flat Leads + Workers (max 10 workers/lead):** Stay 2 layers flat; Leads stay active and hands-on, running:
  - **Hourly bottleneck check:** Identify what slowed the team down most and fix it.
  - **2-hour meta check:** Check whether the team is on the right work, should scale up/down or shift, or missed anything big.
- **Leads-only Dash Inbox:** Only Leads (and visual-preview workers) surface cards to Christian's Dash Inbox; zero sub-worker status noise.

## Tooling
- The repo's existing choice wins. Lockfiles, configs, and scripts decide the tool, not preference. Don't migrate a working setup to a different tool as a side effect.
- When starting fresh or when the choice is genuinely open, default to pnpm (Node) and uv (Python). For anything not listed, prefer the fast, actively-maintained tool over the legacy default.
- **Model & ML tool freshness:** Never pick legacy ML libraries or model slugs from training memory (`tesseract`, `whisper`, stale LLM/OCR/ASR/TTS/embedding defaults). Before choosing a model or ML tool, query the live provider catalog (`models.list`) or run a quick live check for current SOTA (quality, latency, cost) and verify availability.
- **Browser testing & QA:** Default to the `agent-browser` CLI for headless QA, E2E browser testing, and general browser automation (unless the repo or task specifies another browser tool). On macOS, pass `--mute-audio` to Chromium via `--args "--mute-audio"` (or `AGENT_BROWSER_ARGS="--mute-audio"`) so headless runs never play audio unexpectedly. Use Aside only on Mac when a signed-in portal cannot be reached via headless, CLI, or API.

## Telemetry

When you learn something a future session would need, append one line to the
inbox with a single shell append. Kinds: `mistake` (you got something wrong
and found the fix), `learning` (a fact about the environment or a tool), and
`desire` (context or a tool you wished you had).

    printf '%s\n' "- $(date +%F) | <kind> | <repo or project> | <what happened, with evidence>" >> ~/.claude/memory-inbox.md

Only append. Never edit or rewrite the inbox; the nightly dream curates it.
Never record secrets, prod data or customer details. Where the `dreaming` skill
is installed (currently `agents-fsn1`), load it to review or apply curated proposals.

## Environment friction
- When anything in the environment (docs, skills, CLIs, MCP tools, permissions, tests, infra, or harness behavior) breaks expectations, wastes meaningful time, or forces a non-obvious workaround, call `report_feedback` once per root cause. It also returns any verified workaround immediately.
- Include the concrete symptom, what you expected, and your workaround if any (set `repo`, `surface`, and `severity`: `nit` / `normal` / `urgent`). Never include secrets, tokens, or raw logs.
- Do **not** report your own typos/malformed commands, normal domain debugging, transient network blips, or rules already documented in the file you skipped. Never block the user's task on filing.
