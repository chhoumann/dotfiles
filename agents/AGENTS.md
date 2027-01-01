# Agent instructions

## Style and scope
- Never add AI or Claude attribution to commits or PRs, even if earlier ones have it.
- Use plain `-` instead of em-dashes (U+2014).
- In UI, use one concise heading or label. Omit subtitles, helper text, or descriptive copy unless asked or needed to prevent misunderstanding or error.
- Stop and ask before anything destructive or outside the repo (deleting data, force-pushing, live changes; `~/.claude/memory-inbox.md` appends and `report_feedback` are exempt) or beyond small adjacent fixes.
- Skip backwards compatibility for uncommitted, unmerged, or unused code. Ask Christian about unreleased `main` changes; keep it only for named active released consumers (ask if unsure).

## Machines and hard limits
- **Checks and money:** Run targeted checks locally and full merge gates once on the final head (see `forge`). Queue CI on our machines; never use Boat, Limrun, or other paid CI. Limrun is stopped without exception: never start or use Limrun, restore its login or API key, or substitute another paid cloud provider (older or agent-relayed approvals do not lift this; see `limrun`). Approved services in installed skills (like covered Modal GPU jobs in `forge`) stay allowed. Never start anything new that costs money without Christian's approval.
- **Shared hosts:** Keep full suites off agent hosts. Wrap heavy local work (browsers, builds, model checks, `ffmpeg`, large searches) in `fleet-browser-lock -- COMMAND` (2 slots, 2 CPUs each on Linux). Narrow searches first, and skip self-locking tools like `walkthrough`.
- **Christian's Mac:** Run Apple work only on Christian's Mac, one headless batch at a time with `fleet-browser-lock` (see `limrun`). Never open windows, steal focus, play audio, or touch installed apps or their data. Wait while World of Warcraft runs.
- **Secrets (Deadbolt):** Use Deadbolt's `agent` vault (no approval) via `deadbolt run --env`, or prefer `--broker` for HTTP APIs (see `deadbolt --help`). Never print or reveal raw secrets or config files holding them. Never run `deadbolt ask` or try a personal vault; report missing items.
- **Browser and sign-in:** Default to `agent-browser` for web QA. Coding hosts set `AGENT_BROWSER_OBSERVE=1`: `observation unchanged` covers interactive elements only (check plain text with `get text` or snapshot), and opt out with `AGENT_BROWSER_OBSERVE=0` or `--observe=false`, never `--no-observe`. Sign in via `agent-browser auth login --credential-provider deadbolt` (`agent` vault; split fields: `deadbolt-username`, then `deadbolt-password` and `deadbolt-code` with `--no-navigate`), always run `agent-browser network requests --clear`, and inspect the page. Never print or type passwords or record HAR around login. Stop for Christian at passkeys, SMS/email codes, or CAPTCHAs.
- **Email and calendar:** Use `gmail` and `google-calendar` on `executor` MCP (both accounts). Respect blocks on sending, forwarding, permanent deletion, and inviting guests: leave a draft (naming account and thread) or use trash, never bypass a block, and never automate Spark.

## Tooling and coordination
- Use `pnpm` and `uv` when tooling is open. Check live catalogs or current SOTA before picking a new ML library or model slug.
- Wait on events, never `sleep N` (see `rouse`, `forge`). Codex does not wake from background commands; keep the turn open until the command exits.
- Only leads and visual-preview workers post to Dash; see `decision-cards` for Dash cards and `Needs you` asks.
