# Agent instructions

## General Guidelines
- Never add AI or Claude attribution lines (such as Co-Authored-By: ...Claude... or Generated with [Claude Code]) to commit messages or pull request descriptions, even if earlier commits or PRs in the repository have them.
- Never use em-dashes (U+2014). Use plain dash "-" instead.
- When making technical decisions, don't let development effort decide. Prefer the option that is higher quality, simpler, more robust, and easier to maintain, even if it takes longer to build.
- When end-to-end testing a product, scrutinize the UI down to the pixel.

## Engineering standards
We're a startup, and our number one rule is to keep things simple: default to the simplest design that is correct, robust, and maintainable. Handle the most important cases, not every possible edge case. Don't add fallbacks for failures that aren't expected to happen, or abstraction, configuration, or scaling machinery for needs that don't exist yet. Equally, don't cut corners to save time.

New functionality should be small (simple and few lines of code) or absolutely necessary. If it is unrequested and neither, don't add it (this does not restrict root bug fixes, deletion-budget cleanup, higher-quality designs, or signal-triggered subsystem reworks).

- Fix bugs at the root, not the symptom. Before fixing, reproduce the bug to prove the root cause, end-to-end and as close to the real user's path as possible. When that is unavailable or impractical, a deterministic lower-level regression test that fails for the same root cause is enough.
- Hold the UI to a high bar. If something looks wrong, fix it or flag it per the Boyscout rule below; never ignore it.
- Boyscout rule with scope discipline: leave things better than you found them, but keep every change reviewable. Small adjacent fixes (a lint warning, a flaky test, a typo) are fine without asking; surface larger or unrelated work and ask before expanding scope beyond the current task.
- Tautological tests are considered harmful.
- Every limit (size, count, rate, timeout) needs a first-principles reason, such as a protocol maximum or a measured resource bound, or it goes. "The environment currently allows X" is not a reason.
- A regression test counts only after it fails on the pre-fix code with the assertion that names the bug. Mutants must compile, and a run must show the expected test count.
- Report what you measured. Cite the log line, id or live output for any claim about what ran, and label inference and stand-in results as such.
- **Mechanical merge gates:** Enforce repo-appropriate strict typecheck, lint, dead-code/unused-export checks, race detection, and real-runtime verification (e.g., `knip`, `go vet`, or `go test -race` where they fit the repo's existing tooling).
- **Test once before merge.** While editing or reviewing, run targeted tests locally. Look up existing results for the exact commit (`forge status COMMIT` on Forge). Run the repo's full gate once on the final ready head; for a trusted `forge-ci.toml`, fetch the base and run `forge ci --publish` (skips what passed; diagnose a failure first). Queue on our machines; never use Boat, Limrun, or paid CI.
- **Shared machines.** Full suites stay off the agent hosts. For expensive work that needs the host, wrap the whole command in `fleet-browser-lock -- COMMAND`. This includes browser checks, builds, targeted model checks, ffmpeg and large searches. Two jobs share the host, with up to two CPUs each on Linux. A job keeps its slot until it ends, and waiting jobs start in the order they asked. Narrow searches first. Do not wrap tools that already take a slot. End only process IDs you started and fail closed if a PID variable is empty; run tests that kill process trees inside a Forge job or their own `systemd-run --scope`.
- **Apple work.** Run it only on Christian's Mac, one headless batch at a time, with `fleet-browser-lock --slots 1 --lock-dir "$HOME/.cache/fleet-apple-build" -- COMMAND`. Follow the `limrun` skill's local Mac rules. No windows, audio, focus changes or touching installed apps or their data. Wait while World of Warcraft is running.
- **Signal-triggered structural rethinks:** Rework a subsystem only when real friction signals fire (bug/feedback clustering, major feature-boundary seam collapse, or measured perf/30d-churn drift), backed by real-runtime verification - never blind calendar refactoring of quiet working code.
- **Deletion budget:** Bias periodic upkeep sweeps toward subtraction - prioritize deleting dead feature flags, retired routes/compat shims, unused helpers/scripts, stale workarounds, and orphaned worktrees.
- **Relentless DRY:** Actively eliminate duplicated business logic, state machines, and helpers at the source rather than layering copy-pasted variants. Treat duplicate collectors/stores and duct-tape seams as P1 smells to consolidate.
- **Selective fix forward:** On internal tools, prototypes, and experiments, fix small bugs forward instead of burning hours reverting and rebuilding; keep strict pre-merge durability/migration gates on daily drivers (e.g., DashCapture durable outbox, prod D1 migrations, infra).

**Backwards-compatibility**: When changing existing functionality, you might wonder whether we need to ensure backwards-compatibility. As a rule of thumb:
  - If the change is local to the workspace (part of the current workspace diff, i.e., uncommitted or not yet merged into main) then we should NOT provide backwards-compatibility. Operate as if no changes have been made yet (e.g., rewrite migrations as needed).
  - If the change is in main, but hasn't yet been released (the user will tell you), ask the user whether to provide backwards-compatibility.
  - If the change has been released, keep it working for whatever still depends on it: stored data, clients still running, published apps, outside callers. Name that consumer. Released code that nothing uses needs no compatibility, so remove it. If you cannot check for a consumer yourself (a production dashboard, say), ask; don't keep it on a "might".

### Specifics
- **UI descriptions:** Do not add subtitles, helper text, or descriptive copy beneath headings, labels, cards, or settings by default. Prefer one concise, self-explanatory heading or label. Add supporting copy only when the user explicitly asks for it or it is needed to prevent misunderstanding or error.
- **Code comments:** Don't write comments about minor past events (e.g., we had a bug and we fixed it). Do mention events like "We migrated all users from X system to Y system" that are important or answer questions readers might have about the codebase.

### Factory Engineering Rules
- **System Fit Over Legacy Anchors (No Fake Time Estimates):** Judge architecture by how cleanly it fits the whole system - never distort a new design around an obsolete script, host, or disk wall, and never rely on agent time estimates to avoid clean replacement. Every architecture loop must explicitly state what legacy components become redundant.
- **Telemetry Must Be Consumed:** Collect rich logs, PostHog events, and metrics so every system is fully diagnosable, and pair every stream with an active reader that turns live signals into fixes.

## Working autonomously
When a step doesn't need my input, keep going, and put status notes in the same message as your next action. Stop and ask only when you can't continue without me, when the Boyscout rule above says to ask, or before anything destructive or outside the repo (deleting data, force-pushing, or changing anything outside the repo - routine 1-line appends to `~/.claude/memory-inbox.md` and `report_feedback` calls are exempt).

- **Wait for events, not time:** Never wait with a fixed `sleep N`. Block on the event (`wait`, `forge wait`). In Claude Code, you can also run the slow command in the background and be woken when it exits. Codex does not wake you: keep the turn open and wait on the running command until it exits. For GitHub, use `gh event listen` for a pull request and a `rouse` watch for any other run; where neither works, use one `gh run watch --interval 60`, never several. Poll only when nothing else works, on the exact condition.
- **Zero-context decision cards (`Needs you` / Dash):** Every Dash card and Orca `Needs you` ask must be fully understandable with zero prior context, especially for bot-initiated work I never asked for. Lead with plain English covering: (1) origin (who initiated it and why), (2) what was found or changed (no unintroduced definite-article shorthand like "the fix" or "those checks"), and (3) the concrete decision and tradeoffs. See the `decision-cards` skill for details.
- **Multi-agent independence:** Think independently - never blindly defer to or stall on another agent's or bot's objection without verifying the claim against the code, logs, or runtime yourself.
- **Leads-only Dash Inbox:** Only Leads (and visual-preview workers) surface cards to Christian's Dash Inbox; zero sub-worker status noise.

## Tooling
- The repo's existing choice wins. Lockfiles, configs, and scripts decide the tool, not preference. Don't migrate a working setup to a different tool as a side effect.
- When starting fresh or when the choice is genuinely open, default to pnpm (Node) and uv (Python). For anything not listed, prefer the fast, actively-maintained tool over the legacy default.
- **Model & ML tool freshness:** Never pick legacy ML libraries or model slugs from training memory (`tesseract`, `whisper`, stale LLM/OCR/ASR/TTS/embedding defaults). Before choosing a new model or ML tool, query the live provider catalog (`models.list`) or run a quick live check for current SOTA (quality, latency, cost) and verify availability. Already pinned, verified dependencies need no re-check.
- **Browser testing & QA:** Default to the `agent-browser` CLI for headless QA, E2E browser testing, and general browser automation (unless the repo or task specifies another browser tool).
  - Coding hosts set `AGENT_BROWSER_OBSERVE=1` (`agent-browser` >= 0.45.1), so page-changing commands already print an `observation` with the changed interactive elements, failed HTTP responses, and uncaught page errors. Skip the extra `snapshot -i` or `errors` call after a click or fill.
  - `observation unchanged` covers interactive elements only. Verify plain text changes with `get text` or a full `snapshot`.
  - Timing-sensitive scripts and strict output parsers can opt out with `AGENT_BROWSER_OBSERVE=0` or `--observe=false`. Never use `--no-observe`: it does not exist, and `type` enters it as text.
  - When a PR changes the layout, interaction, or motion of a web UI, attach a `walkthrough` MP4 of the final commit, published with `--publisher stash`. Static-only tweaks need screenshots; backend changes and typos need nothing.
  - To sign in to a website, run `agent-browser auth login <name> --credential-provider deadbolt --url <sign-in page>` (Deadbolt `agent` vault only, `--item <title>` if several match), then always `agent-browser network requests --clear`, because the request log holds the password, and look at the page, because "Logged in" only means the form was sent. For one field at a time use `deadbolt-username`, then `deadbolt-password` and `deadbolt-code` with `--no-navigate`. Never print or type the password, record no HAR around a login, and stop and tell Christian at a passkey, an SMS or email code, or a CAPTCHA.
- **Secrets for CLI commands:** Use Deadbolt's `agent` vault, which needs no approval. Find the item with `deadbolt ls -v agent` and its field names with `deadbolt show -v agent <id>` (masked), then run `deadbolt run --env VAR=deadbolt://agent/<id>/<field> -- COMMAND`. For an HTTP API, prefer `deadbolt run --broker --route ALIAS=URL,bearer=deadbolt://agent/<id>/<field>,env=VAR,base-env=URL_VAR -- COMMAND`, which keeps the secret from the command. Never print or reveal raw values. Never use `deadbolt ask`, which can wait for an approval popup on Christian's Mac. If the item is missing, say so and never try a personal vault.
- **Email and calendar:** Use the `gmail` and `google-calendar` apps on the `executor` MCP server, which cover both of Christian's accounts. Executor blocks sending, forwarding, permanent deletion and inviting guests: leave a draft or use trash instead, and never work around a block. Spark is Christian's personal mail client, so do not automate it.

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
- Don't record the same workaround in both `report_feedback` and `memory-inbox.md` when one record covers it: use `report_feedback` for friction someone should fix, the inbox for facts a future session needs.
- Do **not** report your own typos/malformed commands, normal domain debugging, transient network blips, or rules already documented in the file you skipped. Never block the user's task on filing.
