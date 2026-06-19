# cli-consultants — Gemini→Antigravity (`agy`) Migration Design

**Status:** Draft for review (brainstorm 2026-06-19; Codex review pass incorporated)
**Proposed bump:** 2.0.0 → 2.1.0 (wrapper-mechanism + setup change; policy/modes unchanged — lock exact number at plan stage)

## Goal

Google shut down the `gemini` CLI for free / AI Pro / Ultra tiers on **2026-06-18** (EOL). Its replacement is the **Antigravity CLI**, a standalone Go binary invoked as `agy`. Migrate the project's "Gemini" consultant channel from the `gemini` binary to `agy`, while preserving the read-only second-opinion semantics the consultant pattern depends on.

**Locked decisions (from brainstorm):**

1. **Keep the human-facing name "Gemini".** The channel stays "Gemini" in all docs, skills, scorecard, and the wrapper filename `tools/ask_gemini.sh`. Only the binary invoked *inside* the wrapper changes (`gemini` → `agy`). Rationale: minimal churn, preserves the established "Codex + Gemini + Plan-subagent" branding; `agy` runs Gemini models by default anyway.
2. **Full replacement, no `gemini` fallback.** The old CLI is dead for the plugin's audience. No dual-path detection. Enterprise users who retain `gemini` are out of scope.
3. **Read-only via a disposable, isolated snapshot of the repo** (see Architecture §C). `agy` has no in-CLI read-only mode (verified — see Probe findings); the guarantee is moved outside the binary. *(Refined from the brainstorm's "disposable git worktree" per Codex BLOCKER #1: a linked worktree shares `.git` with the real repo, so it is not a hard sandbox. We use an isolated `git clone --local` instead — same "disposable copy" idea, but with a separate `.git` so `agy` cannot mutate the user's refs/objects/config.)*

## Out of scope

- Rebranding the channel to "Antigravity" (explicitly rejected — keep "Gemini").
- Supporting both `gemini` and `agy` simultaneously.
- Changing the policy table, modes (Full / Codex-only-plus-Plan), triple-mandatory final-pass, or scorecard schema. This migration is mechanism-only.
- Model selection policy (which `agy` model the consultant uses) beyond documenting how to pin it.

## Probe findings (verified against live `agy` 1.0.1, 2026-06-19)

These ground the design; they are facts, not assumptions.

| Probe | Result |
|---|---|
| `agy models`, auth, network | ✅ works non-interactively. Models: `Gemini 3.5 Flash (Low/Medium/High)`, `Gemini 3.1 Pro (Low/High)`, `Claude Sonnet 4.6 (Thinking)`, `Claude Opus 4.6 (Thinking)`, `GPT-OSS 120B (Medium)` |
| `echo "…" \| agy -p ""` (stdin → empty prompt) | ✅ works exactly like `gemini -p ""` — stdin becomes the prompt |
| Non-interactive flag | `-p` / `--print` (alias `--prompt`); `--print-timeout` (default `5m`) |
| Settings file | `~/.gemini/antigravity-cli/settings.json` → `{ "model": "...", "trustedWorkspaces": [...] }` |
| Project store | `~/.gemini/config/projects/<uuid>.json` (symlinked from `~/.antigravitycli/<uuid>.json`); auto-created per workspace folder on first run |
| **Read-only: `agy -p` (no `--dangerously-skip-permissions`)** | ❌ **wrote the file** |
| **Read-only: `agy -p --sandbox`** | ❌ **wrote the file** |
| **Read-only: project config `allowWrite:false`** | ❌ read the config, then **wrote the file anyway** |
| Write from an untrusted `/tmp` path | ✅ wrote — print mode did **not** hit a trust gate (relevant to §C trust risk) |

**Critical conclusion:** `agy` in non-interactive `-p` mode auto-approves tool execution, including file writes to arbitrary absolute paths. There is **no flag or config equivalent to `gemini --approval-mode plan`**. The hard read-only guarantee the old wrapper relied on is gone and must be reconstructed outside `agy`.

## `gemini` → `agy` flag/behavior translation

| Concern | `gemini` (EOL) | `agy` 1.0.1 | Action |
|---|---|---|---|
| Non-interactive prompt | `-p ""` + stdin | `-p ""` + stdin (identical) | keep |
| Read-only sandbox | `--approval-mode plan` | **none** | replace with isolated-snapshot disposal (§C) + mandatory prompt prefix |
| Resume session | `--resume latest` / `<index>` | `-c`/`--continue` (global "most recent") or `--conversation <id>` | **drop — go stateless** (§B) |
| List sessions | `--list-sessions` | none | drop |
| Model pin | `-m` / `~/.gemini/settings.json` | `--model "<name>"` / `~/.gemini/antigravity-cli/settings.json` (`agy models` to list) | document new path |
| Install / update | `npm i -g @google/gemini-cli` under nvm | standalone Go binary + `agy update` | **remove all nvm/node logic** (§A) |
| Trust prompt | `GEMINI_CLI_TRUST_WORKSPACE=true` | `trustedWorkspaces` in settings.json | document new path |

## Architecture

Three coordinated changes plus a documentation sweep.

### A. Drop the npm/nvm machinery (simplification)

`agy` is a standalone binary (on this host: `~/.local/bin/agy`), not an npm package under nvm. Everything the old Gemini path carried for Node-version pinning is **deleted**:

- `ask_gemini.sh`: the `NVM_DIR` / `nvm use __REPLACE_WITH_GEMINI_NODE_VERSION__` block.
- `setting-up-cli-consultants/SKILL.md`: `GEMINI_NODE_VER` detection (`readlink -f $(command -v gemini)`), the `NODE_PATTERN` extension for Gemini, the `sed` that fills the Gemini node placeholder, and the "binary lives outside nvm" guidance *for Gemini*.

Detection collapses to `command -v agy` / `agy --version`. (Codex keeps its nvm logic — Codex is still an npm CLI.)

### B. Stateless consultant (no session priming)

The old wrapper resumed one persistent per-project session (`--resume latest`), and setup had a manual/semi-automated **session priming** step (Path A/B) to create it. `agy`'s session model is different (global "most recent" or opaque `--conversation <id>`, no `--list-sessions`), and — combined with the snapshot isolation in §C — persistent sessions don't fit. Decision: **each consultation is a fresh `agy -p` call**; the snapshot gives it project context, not a prior conversation.

Consequences:
- `ask_gemini.sh`: remove `SESSION_REF` / `--resume` entirely.
- `setting-up-cli-consultants/SKILL.md`: remove the **Gemini** branches of "Session creation" Path A and Path B, and the Gemini session-ref configuration step. Codex's session priming is unaffected (Codex still uses a primed UUID session).
- This is a net reduction in setup steps for the Gemini channel.

### C. Read-only via a disposable, isolated snapshot (the new guarantee)

Since `agy` cannot be made read-only, the wrapper runs it against a **disposable isolated copy** of the repo that is discarded after the call. A linked `git worktree` is *not* used: it shares the real repo's `.git` (objects, refs, config), so `agy` could commit, move refs, or change config and persist outside the throwaway (Codex BLOCKER #1). An isolated `git clone --local` has its own `.git`; anything `agy` does there — edits, commits, ref changes — dies with the directory.

`tools/ask_gemini.sh` flow (rewrite):

```bash
set -euo pipefail
QUESTION_FILE="/tmp/gemini_question.txt"
OUTPUT_FILE="/tmp/gemini_answer.txt"
STDERR_LOG="/tmp/gemini_stderr.log"

[ -s "$QUESTION_FILE" ] || { echo "Error: $QUESTION_FILE missing/empty" >&2; exit 1; }

# Always operate from the repo root so `git diff` mirrors the WHOLE tree, not just
# the caller's subdir (Codex #5).
ROOT="$(git rev-parse --show-toplevel)" || { echo "Error: not inside a git repo" >&2; exit 1; }

# Submodules are not mirrored faithfully — fail loud rather than review a wrong tree (Codex #4).
if [ -f "$ROOT/.gitmodules" ]; then
    echo "Error: repos with submodules are not supported by the read-only snapshot yet." >&2
    exit 1
fi

# Isolated, disposable snapshot. Separate .git => agy cannot touch the real repo's
# refs/objects/config; --no-hardlinks so object-store ops can't reach back either.
SNAP="$(mktemp -d)"
cleanup() { rm -rf "$SNAP"; }
trap cleanup EXIT
git clone --quiet --local --no-hardlinks "$ROOT" "$SNAP"

# Mirror tracked uncommitted changes so the consultant reviews CURRENT state, not just
# HEAD. FAIL LOUD if the patch doesn't apply — never silently review HEAD while the
# caller believes the dirty tree was reviewed (Codex #3).
if ! git -C "$ROOT" diff --quiet HEAD; then
    if ! git -C "$ROOT" diff --binary HEAD | git -C "$SNAP" apply --index --binary; then
        echo "Error: failed to mirror working-tree changes into the snapshot." >&2
        exit 1
    fi
fi

# Empty -p prompt => stdin becomes the prompt. Redirect (cleaner than `cat |`, avoids
# SIGPIPE ambiguity — Codex #8). Run inside the isolated snapshot.
( cd "$SNAP" && agy -p "" --print-timeout 300s ) < "$QUESTION_FILE" \
    > "$OUTPUT_FILE" 2>"$STDERR_LOG"

cat "$OUTPUT_FILE"
```

Notes / decisions for the plan stage:
- **Snapshot + applied diff** lets the consultant see committed + tracked-uncommitted state. Untracked files are intentionally not mirrored (would risk pulling in `node_modules`-class dirs); the operational skill already passes relevant content inline in the question for impl-verify passes. Flag: confirm `git diff --binary HEAD | git apply --index --binary` round-trips on a dirty tree during implementation testing.
- **Narrowed guarantee (Codex #2, #6):** the snapshot makes the *repo* safe — no persistent change to the user's working tree, `.git`, refs, or config. It does **not** sandbox the whole filesystem: `agy` can still write to absolute paths elsewhere (`/tmp`, `$HOME`), and a tracked symlink with an absolute/`..`-escaping target could let a write land outside the snapshot. Operational mitigation: the read-only prompt prefix (§D) and a rule that consultation prompts use **repo-relative paths only**. Optional hardening (plan-stage): a preflight that rejects tracked symlinks (`git ls-files -s | grep '^120000'`) whose targets resolve outside `$SNAP`.
- `--print-timeout 300s` matches the operational skill's "calls take 2–5 min, set Bash timeout 300000" guidance.
- The wrapper keeps the **file-based `/tmp/gemini_{question,answer,stderr}` convention** verbatim — one Bash approval, reused per question. Unchanged.
- `agy` auto-registers a project entry for the snapshot path under `~/.gemini/config/projects/`; these accumulate as throwaway UUID metadata files. Plan-stage: prune them in `cleanup()` or accept the litter (tiny files). 
- **Trust (Codex #7):** probes showed print-mode writes succeed from an untrusted `/tmp` path with no trust gate, so random `mktemp` snapshots likely work. Still an explicit plan-stage verification: if `agy` ever refuses an untrusted snapshot path, the wrapper must add the path (or its parent) to `trustedWorkspaces` or use a stable trusted location.

### D. Strengthen the prompt-prefix guardrail

The "Gemini read-only prefix (REQUIRED)" section currently justifies itself as a complement to `--approval-mode plan`. With `agy` there is no flag — the snapshot is the hard guarantee for the repo and the prefix is now the **primary behavioral** guardrail (defense-in-depth, and the main protection against the absolute-path/symlink escape in §C). Reword the section: the prefix is mandatory and load-bearing; the wrapper's snapshot isolation is what prevents persistent repo damage; prompts must use repo-relative paths.

## Components — file change inventory

| File | Change | Category |
|---|---|---|
| `templates/ask_gemini.sh` | Full rewrite per §A/§B/§C: drop nvm + `--resume`/`SESSION_REF`; add isolated-snapshot isolation around `agy -p ""` (root-relative, fail-loud diff, submodule guard, redirect stdin); keep filename, `/tmp` convention, and "Gemini" in comments/header | code |
| `setting-up-cli-consultants/SKILL.md` | Pre-flight: `gemini`→`agy` detection, drop `GEMINI_NODE_VER`/nvm-pattern; CLI flag-reference table rewrite (Gemini column); settings path `~/.gemini/settings.json`→`~/.gemini/antigravity-cli/settings.json`; model-check line uses `agy -p "ping" --model`; install steps drop Gemini node-sed + session-ref; **remove Gemini Session-creation Path A/B**; smoke test runs through new wrapper; troubleshooting rows re-pointed to `agy`; "common gaps" sandbox-flag row → "snapshot isolation is the read-only mechanism, don't strip it"; version warning `gemini<0.40`/npm → `agy` floor + `agy update` | code-ish docs |
| `using-cli-consultants/SKILL.md` | Policy/flow `--resume`/`--list-sessions` refs removed; **"Gemini read-only prefix" section reworded** (§D); failure-mode rows (429/404/trust-workspace/"Gemini drift") re-pointed to `agy` equivalents (`trustedWorkspaces`, `agy models`); note that `agy` writes-by-default → snapshot is why it's safe + repo-relative-paths rule; invocation lines (`./tools/ask_gemini.sh …`) unchanged | docs |
| `templates/CLAUDE_SECTION.md` | Mostly name-only (stays "Gemini"). Add a one-line note that the Gemini channel runs on `agy` (Antigravity CLI) under the hood; `/tmp` file naming unchanged | docs |
| `README.md` | Prerequisites §: replace Gemini install/auth (npm/nvm/`gemini login`) with `agy` install + auth + EOL note; "assumes nvm" caveat scoped to Codex only; layout/name refs stay "Gemini" | docs |
| `MIGRATION.md` | New section: gemini→agy binary swap, EOL date, read-only-via-isolated-snapshot, stateless sessions, nvm removal, version bump, "re-run setup skill / install agy" | docs |
| `.claude-plugin/plugin.json` | `version` bump; description keeps "Gemini"; optionally add `agy`/`antigravity` keyword | meta |
| `.claude-plugin/marketplace.json` | `version` bump; description keeps "Gemini" | meta |
| `templates/consultant_scorecard.md` | No change (name-only; `gemini_*` columns stay) | none |
| `templates/PLAN_SUBAGENT_PROMPT.md` | No change (name-only example) | none |

## Error handling / failure modes (agy-specific re-points)

- **404 / model unavailable** (`gemini` row): now "model in `~/.gemini/antigravity-cli/settings.json` not routable on your tier — pick another from `agy models`."
- **Trust prompt**: `GEMINI_CLI_TRUST_WORKSPACE` → add the snapshot/project path (or its parent) to `trustedWorkspaces` in `antigravity-cli/settings.json`. Per probes this likely isn't hit in print mode; confirm during testing.
- **429**: behavior under `agy` unverified; keep a generic "retry/slow cadence" row, drop the gemini-specific "retries internally, exit 0" claim unless re-verified.
- **Snapshot/clone fails** (not a git repo, submodules present, `git apply` rejects the dirty diff): wrapper fails loudly to `$STDERR_LOG`; operational skill treats it as "Gemini unreachable" → Plan-subagent replacement, same as any consultant outage.

## Testing strategy

- **Smoke (manual, gated by user approval for `agy` calls):** run `ask_gemini.sh` against a real question; confirm answer round-trips to `/tmp/gemini_answer.txt`, the snapshot dir is removed, and the user's working tree + `.git` are unmodified (`git status` clean delta, no new refs/commits).
- **Read-only proof:** ask the consultant a prompt that *tempts* a write ("create a NOTES.md summarizing…"); confirm no file appears in the user's tree and no new commit/ref exists after the call.
- **Dirty-tree fidelity:** with uncommitted tracked edits, confirm the consultant sees them (the `git diff --binary HEAD | git apply` mirror works) — and that a deliberately un-appliable diff makes the wrapper **fail loud**, not silently review HEAD.
- **Subdir invocation:** run the wrapper from a subdirectory; confirm the whole tree (not just the subtree) is mirrored.
- **Doc-consistency grep:** repo grep for residual `--approval-mode plan`, `--resume`, `--list-sessions`, `nvm use … gemini`, `@google/gemini-cli` must be clean **except** historical records under `docs/specs/2026-05-*`, `docs/plans/2026-05-*`, and the "before" notes in `MIGRATION.md` (Codex #10 — those are dated history, explicitly whitelisted, not migration targets).

Per project convention, dispatch verify scenarios as subagents reading the updated skills directly.

## Risks

- **Soft-vs-hard read-only (narrowed).** The isolated snapshot is a hard guarantee for the *repo* (working tree, `.git`, refs, config). It is **not** a whole-filesystem sandbox: `agy` can still write absolute paths (`/tmp`, `$HOME`) or through an escaping tracked symlink. Mitigation: prompt prefix (§D) + repo-relative-paths rule. Documented, accepted; OS-sandbox (bwrap) was rejected for portability.
- **Clone latency / git dependency.** Every consultation does a `git clone --local --no-hardlinks` + `rm -rf`. Local clones are fast (hardlink-free object copy), but large repos add seconds. Requires the project to be a git repo (always true in this flow). Acceptable.
- **Untracked-file blindness.** Snapshot carries committed + tracked-uncommitted, not untracked files. Mitigation: inline relevant content in the question (operational norm). Flag if limiting.
- **Submodules unsupported (for now).** Wrapper hard-fails on `.gitmodules`. Acceptable for v1; revisit if a teammate repo needs it.
- **`agy` behavior drift.** `agy` is closed-source and pre-1.x-stable; flags/paths may change. Mitigation: pin findings to "verified on 1.0.1" in docs; `agy update` is user-driven.
- **Trust-prompt friction.** If `agy` ever demands trusting the ephemeral path, every call breaks. Probes suggest print mode doesn't gate on trust, but this is an explicit plan-stage check before finalizing.

## Open questions — surfaced for plan

1. **Exact version number** — 2.1.0 (mechanism change, policy intact) vs 3.0.0 (the read-only guarantee mechanism changed, which auditors care about). Recommend **2.1.0**; lock at plan.
2. **Throwaway project-entry pruning** — `cleanup()` removes `~/.gemini/config/projects/<uuid>.json` for the snapshot, or accept litter? Recommend accept (tiny, harmless) for v1, revisit if it accumulates.
3. **Trust-workspace handling** — one empirical check during implementation (does an untrusted snapshot path ever block?) before finalizing the wrapper.
4. **Snapshot primitive** — `git clone --local --no-hardlinks` (keeps git history for the consultant, isolated) vs `git archive | tar -x` (no `.git` at all, lightest, but consultant loses git/log/blame). Recommend **clone** for the richer context; archive is the fallback if clone proves too slow on big repos.
5. **MIGRATION loudness** — README header "BREAKING"-style banner (like v2.0) or quieter? Recommend a clear but non-alarmist note since teammate action is just "install `agy` / re-run setup skill".

## Success criteria

- `tools/ask_gemini.sh` template runs `agy` against a disposable isolated snapshot, no nvm, no `--resume`; round-trips a question and leaves the user's working tree, `.git`, refs, and config unmodified.
- `setting-up-cli-consultants` detects `agy` (not `gemini`), installs the new wrapper, and no longer walks Gemini session priming or node-version pinning.
- `using-cli-consultants` read-only-prefix section reflects the snapshot guarantee; no stale `--approval-mode plan` / `--resume` references.
- Repo grep for dead `gemini`-CLI flags/install commands is clean except historical docs (`docs/specs/2026-05-*`, `docs/plans/2026-05-*`) and `MIGRATION.md` "before" notes.
- "Gemini" survives as the channel name everywhere; only the binary changed.
- Version bumped on `plugin.json` + `marketplace.json`.

## Consultant review (Codex 0.137.0, read-only, 2026-06-19)

First call hit the documented "stale `/tmp/codex_answer.txt`" failure mode (codex hung on stdin; the leftover file was from another project). Re-ran with stdin closed and a fresh output path. Verdict: **fix-then-ship**. All 10 findings verified against the design and incorporated:

- BLOCKER #1 (worktree shares `.git`) → switched to isolated `git clone --local --no-hardlinks` (§C, locked decision #3).
- BLOCKER #2 (symlink escape) → narrowed guarantee + optional preflight (§C notes, Risks).
- IMPORTANT #3 (`|| true` masks apply failure) → fail-loud diff mirror (§C wrapper).
- IMPORTANT #4 (submodules) → hard-fail guard (§C wrapper).
- IMPORTANT #5 (cwd dependence) → `git rev-parse --show-toplevel` (§C wrapper).
- IMPORTANT #6 (absolute paths) → repo-relative-paths operational rule (§D).
- IMPORTANT #7 (trust on mktemp paths) → plan-stage verification (Open Q #3), partially de-risked by probe.
- NICE #8 (stdin redirection) → adopted (`< "$QUESTION_FILE"`).
- NICE #9 (cleanup robustness) → simplified to `rm -rf` (no linked worktree to remove).
- IMPORTANT #10 (grep whitelist) → historical docs explicitly whitelisted (Testing, Success criteria).

Per policy this is a draft-stage Codex consultation; the **triple-mandatory final-pass** (Codex + Gemini-on-`agy` + Plan-subagent) is owed on the final spec/plan before implementation.

## Spec self-review

- **Placeholder scan:** No TBD/TODO. Open questions are explicitly plan-stage decisions with recommendations, not gaps.
- **Internal consistency:** "Keep the name Gemini" + "swap the binary" + "full replacement" are consistent throughout; the only behavioral changes vs. the old design are the read-only mechanism (flag→isolated snapshot) and session model (persistent→stateless). Policy/modes untouched, matching the "mechanism-only" framing.
- **Scope check:** Single integrated cut — wrapper rewrite, setup simplification, and doc sweep all flow from the binary swap. One implementation plan carries it.
- **Ambiguity check:** "Read-only" now means "no persistent change to the user's repo," explicitly NOT "agy is prevented from writing anywhere" (Risks). "Stateless" = fresh `agy -p` per call, context via the snapshot, no resumed conversation (§B). "Disposable snapshot" = isolated `git clone --local`, not a linked `git worktree` (§C).
