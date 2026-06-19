# Gemini→Antigravity (`agy`) Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Migrate the "Gemini" consultant channel from the EOL'd `gemini` CLI to the Antigravity CLI binary `agy`, keeping the human-facing name "Gemini" and reconstructing the read-only guarantee outside the binary via a disposable isolated repo snapshot.

**Architecture:** The wrapper template `ask_gemini.sh` is rewritten to run `agy -p` against a throwaway `git clone --local` of the repo (writes are discarded with the clone), dropping all nvm/session-resume machinery. The two skills, three doc files, and plugin metadata are swept to reference `agy` mechanics while preserving "Gemini" as the channel name. Verified facts come from `docs/specs/2026-06-19-agy-migration-design.md`.

**Tech Stack:** Bash (wrapper + tests), Markdown (skills/docs), JSON (plugin metadata), `git` (clone-based isolation), `agy` 1.0.1, `shellcheck`.

## Global Constraints

Copied verbatim from the spec — every task implicitly includes these:

- **Keep the human-facing name "Gemini"** everywhere (skills, docs, scorecard, wrapper filename `tools/ask_gemini.sh`). Only the binary invoked *inside* the wrapper changes (`gemini` → `agy`).
- **Full replacement, no `gemini` fallback.** No dual-path detection.
- **`agy` facts are pinned to "verified on 1.0.1, 2026-06-19".** Non-interactive flag `-p`/`--print` + stdin; `--print-timeout` default 5m; settings at `~/.gemini/antigravity-cli/settings.json`; project store `~/.gemini/config/projects/<uuid>.json`; **no** read-only flag (`-p`, `--sandbox`, and `allowWrite:false` all still write).
- **Read-only = "no persistent change to the user's repo"**, NOT "agy can't write anywhere". Guarantee via disposable isolated `git clone --local`; absolute-path/symlink writes are out of scope (covered by the prompt prefix + repo-relative-paths rule).
- **Keep the file-based `/tmp/gemini_{question,answer,stderr}` convention** verbatim.
- **Submodule repos are unsupported** by the snapshot (wrapper hard-fails on `.gitmodules`).
- **Version bump 2.1.0** on both `plugin.json` and `marketplace.json` (policy/modes unchanged).
- **Historical docs are whitelisted** from consistency greps: `docs/specs/2026-05-*`, `docs/plans/2026-05-*`, and the "before" notes in `MIGRATION.md`.
- **Codex keeps its nvm logic** — only the Gemini/agy path drops nvm.

---

## File Structure

| File | Responsibility | Change |
|---|---|---|
| `skills/setting-up-cli-consultants/templates/ask_gemini.sh` | The consultant wrapper | Full rewrite (Task 1) |
| `tests/ask_gemini_isolation.test.sh` | Deterministic read-only/isolation test with a fake `agy` | Create (Task 1) |
| `skills/setting-up-cli-consultants/SKILL.md` | Install procedure | Sweep (Task 2) |
| `skills/using-cli-consultants/SKILL.md` | Operational policy | Sweep (Task 3) |
| `skills/setting-up-cli-consultants/templates/CLAUDE_SECTION.md` | Policy block copied into target CLAUDE.md | Minor note (Task 4) |
| `README.md` | Plugin overview / prerequisites | Sweep (Task 4) |
| `MIGRATION.md` | Upgrade notes | New section (Task 4) |
| `.claude-plugin/plugin.json` | Plugin metadata | Version bump (Task 5) |
| `.claude-plugin/marketplace.json` | Marketplace listing | Version bump (Task 5) |

`consultant_scorecard.md` and `PLAN_SUBAGENT_PROMPT.md` are name-only (no change).

---

## Task 1: Rewrite the `ask_gemini.sh` wrapper + isolation test

**Files:**
- Modify: `skills/setting-up-cli-consultants/templates/ask_gemini.sh` (full rewrite)
- Create: `tests/ask_gemini_isolation.test.sh`

**Interfaces:**
- Produces: `tools/ask_gemini.sh` contract — reads question from `/tmp/gemini_question.txt`, writes answer to `/tmp/gemini_answer.txt` (and stdout), stderr to `/tmp/gemini_stderr.log`; runs `agy -p ""` against a disposable `git clone --local` snapshot of the repo at the caller's git root; exits non-zero (loud) on: not-a-git-repo, `.gitmodules` present, or un-appliable working-tree diff.
- Consumes: `agy` on PATH (real at runtime; faked in the test).

- [ ] **Step 1: Write the failing test**

Create `tests/ask_gemini_isolation.test.sh`. It stubs `agy` with a fake that attempts a write inside its cwd, then asserts the wrapper isolated that write from the real repo and round-tripped the answer.

```bash
#!/usr/bin/env bash
# Deterministic test for ask_gemini.sh: proves the disposable-snapshot isolation
# without calling the real agy. A fake `agy` writes a sentinel into its cwd and
# prints a canned answer; the wrapper must (a) return the answer, (b) leave the
# real repo's working tree and git state untouched, (c) clean up the snapshot.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WRAPPER="$REPO_ROOT/skills/setting-up-cli-consultants/templates/ask_gemini.sh"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

# --- fake agy on PATH ---
mkdir -p "$WORK/bin"
cat > "$WORK/bin/agy" <<'FAKE'
#!/usr/bin/env bash
# Drain stdin (the prompt), prove we CAN write (into cwd = the snapshot), answer.
cat >/dev/null
echo "SENTINEL_FROM_AGY" > ./agy_was_here.txt
git -C . commit -aqm "agy meddling" 2>/dev/null || true
echo "FAKE_AGY_ANSWER"
FAKE
chmod +x "$WORK/bin/agy"

# --- a throwaway git repo standing in for "the user's project" ---
PROJ="$WORK/proj"; mkdir -p "$PROJ"
( cd "$PROJ" && git init -q && echo committed > tracked.txt && git add -A \
  && git -c user.email=t@t -c user.name=t commit -qm init )
echo "dirty-edit" >> "$PROJ/tracked.txt"          # uncommitted tracked change
HEAD_BEFORE="$(git -C "$PROJ" rev-parse HEAD)"

# --- run the wrapper from inside a SUBDIR of the project (Codex #5 coverage) ---
mkdir -p "$PROJ/sub"
echo "What does tracked.txt contain? Read-only." > /tmp/gemini_question.txt
( cd "$PROJ/sub" && PATH="$WORK/bin:$PATH" bash "$WRAPPER" ) > "$WORK/out.txt" 2>"$WORK/err.txt" \
  || fail "wrapper exited non-zero: $(cat "$WORK/err.txt")"

# --- assertions ---
grep -q "FAKE_AGY_ANSWER" "$WORK/out.txt"            || fail "answer not returned to stdout"
grep -q "FAKE_AGY_ANSWER" /tmp/gemini_answer.txt     || fail "answer not written to /tmp/gemini_answer.txt"
[ ! -e "$PROJ/agy_was_here.txt" ]                    || fail "agy write leaked into the real repo"
[ ! -e "$PROJ/sub/agy_was_here.txt" ]                || fail "agy write leaked into the subdir"
[ "$(git -C "$PROJ" rev-parse HEAD)" = "$HEAD_BEFORE" ] || fail "agy commit leaked into the real repo"
grep -q "dirty-edit" "$PROJ/tracked.txt"             || fail "real working tree was mutated"

# --- submodule guard fails loud ---
echo "[submodule \"x\"]" > "$PROJ/.gitmodules"
if ( cd "$PROJ" && PATH="$WORK/bin:$PATH" bash "$WRAPPER" ) >/dev/null 2>"$WORK/sm_err.txt"; then
    fail "wrapper should hard-fail on .gitmodules"
fi
grep -qi "submodule" "$WORK/sm_err.txt"              || fail "submodule failure not reported"
rm -f "$PROJ/.gitmodules"

echo "PASS: ask_gemini.sh isolation test"
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
chmod +x tests/ask_gemini_isolation.test.sh
bash tests/ask_gemini_isolation.test.sh
```
Expected: FAIL — the current `ask_gemini.sh` calls `gemini` (not on PATH / not faked) and has no snapshot isolation, so an assertion fails or the wrapper errors.

- [ ] **Step 3: Rewrite the wrapper**

Replace the entire contents of `skills/setting-up-cli-consultants/templates/ask_gemini.sh` with:

```bash
#!/usr/bin/env bash
# Consult Gemini (Antigravity CLI `agy`) on project architecture/planning questions.
#
# Usage:
#   1. Write question to /tmp/gemini_question.txt
#   2. Run: ./tools/ask_gemini.sh
#   3. Read answer from /tmp/gemini_answer.txt
#
# Read-only is NOT enforced by agy itself (it has no --approval-mode plan; -p mode
# auto-approves writes). Instead the wrapper runs agy against a disposable, isolated
# `git clone --local` of the repo: anything agy edits/commits dies with the clone.
# This protects the repo (working tree, .git, refs, config). It does NOT sandbox the
# whole filesystem — keep the read-only prompt prefix and use repo-relative paths only.
#
# Same file-based design as ask_codex.sh: approve the script once, reuse for any
# question by rewriting the question file. agy is a standalone binary — no nvm needed.

set -euo pipefail

QUESTION_FILE="/tmp/gemini_question.txt"
OUTPUT_FILE="/tmp/gemini_answer.txt"
STDERR_LOG="/tmp/gemini_stderr.log"

if [ ! -s "$QUESTION_FILE" ]; then
    echo "Error: $QUESTION_FILE not found or empty. Write your question there first." >&2
    exit 1
fi

# Operate from the repo root so the snapshot mirrors the WHOLE tree, not the caller's subdir.
ROOT="$(git rev-parse --show-toplevel)" || { echo "Error: not inside a git repository." >&2; exit 1; }

# Submodules are not mirrored faithfully — fail loud rather than review a wrong tree.
if [ -f "$ROOT/.gitmodules" ]; then
    echo "Error: repos with submodules are not supported by the read-only snapshot yet." >&2
    exit 1
fi

# Disposable, isolated snapshot. Separate .git (--no-hardlinks) => agy cannot reach the
# real repo's objects/refs/config. Everything agy does here is discarded on exit.
SNAP="$(mktemp -d)"
cleanup() { rm -rf "$SNAP"; }
trap cleanup EXIT
git clone --quiet --local --no-hardlinks "$ROOT" "$SNAP"

# Mirror tracked uncommitted changes so the consultant reviews CURRENT state, not just
# HEAD. Fail loud if the patch doesn't apply — never silently review HEAD.
if ! git -C "$ROOT" diff --quiet HEAD; then
    if ! git -C "$ROOT" diff --binary HEAD | git -C "$SNAP" apply --index --binary; then
        echo "Error: failed to mirror working-tree changes into the snapshot." >&2
        exit 1
    fi
fi

# Empty -p prompt => stdin becomes the prompt. Redirect stdin (cleaner than `cat |`).
# stderr -> log file (overwritten each run) for diagnosability.
( cd "$SNAP" && agy -p "" --print-timeout 300s ) < "$QUESTION_FILE" \
    > "$OUTPUT_FILE" 2>"$STDERR_LOG"

cat "$OUTPUT_FILE"
```

- [ ] **Step 4: Run the test to verify it passes**

```bash
bash tests/ask_gemini_isolation.test.sh
```
Expected: `PASS: ask_gemini.sh isolation test`

- [ ] **Step 5: Lint the wrapper**

```bash
bash -n skills/setting-up-cli-consultants/templates/ask_gemini.sh && echo "syntax ok"
shellcheck skills/setting-up-cli-consultants/templates/ask_gemini.sh || true
```
Expected: `syntax ok`. shellcheck should report no errors (warnings about `agy` being unrecognized are fine; if shellcheck is not installed, skip).

- [ ] **Step 6: Commit**

```bash
git add skills/setting-up-cli-consultants/templates/ask_gemini.sh tests/ask_gemini_isolation.test.sh
git commit -m "feat(wrapper): run Gemini consultant on agy via disposable isolated snapshot

Replaces the EOL gemini CLI with agy. agy has no read-only mode, so the
wrapper isolates writes in a throwaway git clone --local. Drops nvm and
--resume. Adds a fake-agy isolation test."
```

---

## Task 2: Sweep `setting-up-cli-consultants/SKILL.md`

**Files:**
- Modify: `skills/setting-up-cli-consultants/SKILL.md`

**Interfaces:**
- Consumes: the rewritten `ask_gemini.sh` (Task 1) — no node placeholder, no session ref.
- Produces: setup procedure that detects `agy`, not `gemini`.

- [ ] **Step 1: Frontmatter + overview** — change the `description` and overview lines so "optional Gemini wrapper (skipped if Gemini CLI not installed)" reads "optional Gemini wrapper, powered by the Antigravity CLI (`agy`); skipped if `agy` not installed". Keep the channel name "Gemini".

- [ ] **Step 2: Pre-flight checklist (lines ~43–94)** — replace the Gemini detection block and node-version machinery:
  - `if command -v gemini >/dev/null; then ... gemini --version` → `if command -v agy >/dev/null; then GEMINI_INSTALLED=1; agy --version` (keep the `GEMINI_INSTALLED` var name — it drives Full vs Codex-only-plus-Plan mode; only the binary it checks changes).
  - Delete the `GEMINI_NODE_VER=$(readlink -f "$(command -v gemini)" ...)` block and the `NODE_PATTERN` extension for Gemini (lines ~75–78, ~87). Codex's `CODEX_NODE_VER` detection stays untouched.
  - The "Gemini CLI not detected — installing in Codex-only-plus-Plan mode" message: change "Gemini CLI" → "Antigravity CLI (`agy`)".

- [ ] **Step 3: Version warning (line ~96)** — replace `Gemini < 0.40 does NOT support --approval-mode plan ... npm install -g @google/gemini-cli@latest` with: "`agy` is a standalone Go binary (verified on 1.0.1). It has **no read-only flag** — `ask_gemini.sh` enforces read-only by running `agy` in a disposable `git clone --local`. Update with `agy update`; install via the Antigravity CLI installer (not npm)."

- [ ] **Step 4: CLI flag reference table (lines ~104–113)** — rewrite the Gemini column:
  - Read-only sandbox: `--approval-mode plan` → `none — wrapper isolates via disposable git clone`
  - Resume a session: `gemini --resume latest` → `n/a — stateless; fresh agy -p per call`
  - Non-interactive prompt: `-p ""` with stdin pipe (unchanged)
  - List sessions: `gemini --list-sessions` → `n/a`
  - Default model: `model.name in ~/.gemini/settings.json` → `model in ~/.gemini/antigravity-cli/settings.json (list via agy models; override with --model)`

- [ ] **Step 5: Settings example (lines ~123–127)** — replace the `~/.gemini/settings.json` `{ "model": { "name": "gemini-3.1-pro-preview" } }` block with `~/.gemini/antigravity-cli/settings.json`:
  ```json
  { "model": "Gemini 3.1 Pro (High)", "trustedWorkspaces": ["/path/to/repo"] }
  ```
  Note model names come from `agy models`.

- [ ] **Step 6: Model availability note (line ~130)** — `gemini -m <id> -p "ping" --skip-trust` → `agy -p "ping" --model "<name>"` (a 404/empty answer means the model isn't routable on your tier; pick another from `agy models`).

- [ ] **Step 7: Install steps (lines ~165–183)** — in Step 3 ("Pin Node versions"), remove the Gemini `sed __REPLACE_WITH_GEMINI_NODE_VERSION__` branch and the `grep "nvm use" tools/ask_gemini.sh` check (the new wrapper has no nvm line). In Step 4 ("Configure session references"), delete the "**Gemini (only if installed)**" bullet entirely — the wrapper is stateless, nothing to configure.

- [ ] **Step 8: Session creation (lines ~229–234, ~277)** — delete the "**Gemini (CLI 0.40+)**" Path A block and the "For Gemini under Path B" paragraph. Add one line under Path A: "The Gemini channel (`agy`) needs **no** session priming — it's stateless; each `ask_gemini.sh` call is a fresh `agy -p` against a disposable snapshot."

- [ ] **Step 9: Smoke-test (lines ~289–297)** — keep the `/tmp/gemini_question.txt` + `./tools/ask_gemini.sh` block (the read-only-prefix smoke test). Update the trailing explanation: the prefix is the behavioral guardrail; the disposable snapshot (not `--approval-mode plan`) is what blocks persistent writes.

- [ ] **Step 10: Common gaps + Troubleshooting + Adapting (lines ~310–330, ~344)** —
  - "Missing sandbox flags ... `--approval-mode plan` (Gemini) are required" → "The snapshot isolation in `ask_gemini.sh` IS the Gemini read-only mechanism — don't strip the `git clone`/`mktemp`/`trap cleanup` lines."
  - "Forgetting `nvm use`" row: scope to Codex only (`agy` has no nvm).
  - Troubleshooting rows: `404 from gemini` → model not routable, pick from `agy models`; drop the gemini-specific 429 "retries internally" row (replace with generic "slow cadence on rate-limit"); `Approval mode overridden ... folder not trusted` → "add the path to `trustedWorkspaces` in `~/.gemini/antigravity-cli/settings.json`"; the `command not found` row keep for Codex (nvm), add an `agy: command not found` row → "`agy` not on PATH; install Antigravity CLI / run `agy install`".
  - "Adapting templates → Do not adapt: the session-resume mechanism" → "the disposable-snapshot isolation block".

- [ ] **Step 11: Verify the sweep mechanically**

```bash
F=skills/setting-up-cli-consultants/SKILL.md
# These must be GONE:
! grep -nE 'gemini --version|GEMINI_NODE_VER|--approval-mode plan|--resume|--list-sessions|@google/gemini-cli|__REPLACE_WITH_GEMINI_NODE_VERSION__' "$F" && echo "dead-refs: clean"
# These must be PRESENT:
grep -q 'command -v agy' "$F" && grep -q 'agy --version' "$F" && grep -q 'antigravity-cli/settings.json' "$F" && echo "agy-refs: present"
# Name preserved:
grep -q 'Gemini' "$F" && echo "name: preserved"
```
Expected: all three echo lines print.

- [ ] **Step 12: Commit**

```bash
git add skills/setting-up-cli-consultants/SKILL.md
git commit -m "docs(setup): detect agy, drop nvm/session priming for Gemini channel"
```

---

## Task 3: Sweep `using-cli-consultants/SKILL.md`

**Files:**
- Modify: `skills/using-cli-consultants/SKILL.md`

**Interfaces:**
- Consumes: stateless `agy` wrapper (Task 1); name "Gemini" preserved.

- [ ] **Step 1: Overview (lines ~13–16)** — "Codex and Gemini run as **read-only persistent CLI sessions**" → "Codex runs as a read-only persistent CLI session; Gemini (on `agy`) runs **stateless** — a fresh read-only call per consultation against a disposable repo snapshot." Adjust the following sentences that lean on Gemini's "persistent-session drift" so they refer to Codex's persistent session (Gemini no longer has one; it can still drift via thin prompt — keep that nuance under Plan-subagent and the Gemini-drift failure mode).

- [ ] **Step 2: Final-pass flow comment (lines ~120–123)** — the comment "Gemini's read-only prefix" stays valid; add "(the prefix is now Gemini's primary read-only guardrail — agy has no plan-mode flag; the wrapper's disposable snapshot is the hard repo protection)".

- [ ] **Step 3: "Gemini read-only prefix (REQUIRED)" section (lines ~228–236)** — rewrite the justification. Replace:
  > The CLI's `--approval-mode plan` blocks actual writes, but Gemini sometimes attempts them anyway and burns tokens on rejection dialogue. The explicit instruction reduces waste.

  with:
  > `agy` has **no** read-only flag — in `-p` mode it auto-approves writes. Two layers protect you: (1) `ask_gemini.sh` runs `agy` against a disposable `git clone` snapshot, so any write it makes is discarded and never touches your repo; (2) this prompt prefix is the **primary behavioral guardrail** that keeps it from trying in the first place. The prefix is mandatory and load-bearing. **Also: phrase questions with repo-relative paths only** — `agy` can still write to absolute paths (`/tmp`, `$HOME`) outside the snapshot.

- [ ] **Step 4: Failure-modes table (lines ~264–270)** — re-point Gemini rows to `agy`:
  - `429 / Too Many Requests ... retries internally` → generic "rate-limited: slow consult cadence; if persistent, mark unreachable and let Plan-subagent replace".
  - `404 from Gemini ... ~/.gemini/settings.json` → "model not routable on tier — pick another from `agy models`, or unset the model in `~/.gemini/antigravity-cli/settings.json`".
  - `Approval mode overridden ... folder not trusted` → "add the snapshot path (or its parent) to `trustedWorkspaces` in `~/.gemini/antigravity-cli/settings.json`". Add a new row: "Gemini answer mentions editing/creating files → harmless: writes hit the disposable snapshot, not your repo; tighten the read-only prefix if it wastes tokens."
  - The "Gemini drift" row stays (stale context still possible per-call via wrong prompt); change "re-priming the Gemini session" → "tightening the prompt / re-dispatching" (no session to re-prime).

- [ ] **Step 5: Red flags (line ~288)** — "Skipping the Gemini read-only prefix" stays; append "(it's now Gemini's primary read-only guardrail, not a backstop to a CLI flag)".

- [ ] **Step 6: Verify the sweep mechanically**

```bash
F=skills/using-cli-consultants/SKILL.md
! grep -nE '--approval-mode plan|--resume|--list-sessions|persistent CLI sessions' "$F" && echo "dead-refs: clean"
grep -q 'agy' "$F" && grep -q 'disposable' "$F" && grep -q 'repo-relative' "$F" && echo "agy-refs: present"
grep -q 'Gemini' "$F" && echo "name: preserved"
```
Expected: all three echo lines print. (If "persistent CLI sessions" still matches because of the Codex mention, confirm the match is Codex-scoped and adjust the grep — the dead ref is specifically "Codex **and Gemini** run as persistent".)

- [ ] **Step 7: Commit**

```bash
git add skills/using-cli-consultants/SKILL.md
git commit -m "docs(policy): Gemini channel is stateless agy; snapshot+prefix replace plan-mode"
```

---

## Task 4: Doc sweep — `CLAUDE_SECTION.md`, `README.md`, `MIGRATION.md`

**Files:**
- Modify: `skills/setting-up-cli-consultants/templates/CLAUDE_SECTION.md`
- Modify: `README.md`
- Modify: `MIGRATION.md`

- [ ] **Step 1: CLAUDE_SECTION.md** — under the `tools/ask_gemini.sh — **Gemini**` bullet, append: "(runs on the Antigravity CLI `agy`; read-only via a disposable repo snapshot)". Leave the policy table, `/tmp` file naming, and all other "Gemini" mentions unchanged.

- [ ] **Step 2: README.md prerequisites (lines ~42–45, ~54)** — replace the "Optional but recommended" Gemini block:
  - "4. **Gemini CLI** (`@google/gemini-cli` ≥ 0.40 ...) installed under nvm-managed Node ≥ 20." → "4. **Antigravity CLI** (`agy`, the successor to the EOL'd Gemini CLI; verified on 1.0.1) installed via the official installer (standalone binary, not npm/nvm)."
  - "5. `~/.gemini/` auth set up (oauth-personal ...)" → "5. `agy` authenticated (it walks you through sign-in; settings live at `~/.gemini/antigravity-cli/settings.json`)."
  - "6. Per project: a primed Gemini session (the wrapper resumes `latest` by default)." → "6. No per-project session needed — the Gemini channel is stateless (`ask_gemini.sh` runs a fresh `agy -p` against a disposable snapshot)."
  - The "assumes nvm at `$HOME/.nvm` ... adapt the `nvm use` lines in the wrappers" paragraph (line ~54): scope it to **Codex only** ("`ask_codex.sh` assumes nvm; `ask_gemini.sh` no longer uses nvm").
  - Keep all "Gemini" channel-name mentions and the layout diagram's `ask_gemini.sh` entry.

- [ ] **Step 3: MIGRATION.md** — add a new top section above the v2.0 notes:

```markdown
## v2.1 — Gemini channel migrates to Antigravity CLI (`agy`)

Google EOL'd the `gemini` CLI for free / AI Pro / Ultra on **2026-06-18**. The
"Gemini" consultant channel now runs on the **Antigravity CLI** (`agy`). The
human-facing name stays **Gemini** — only the binary changed.

**What changed**
- `tools/ask_gemini.sh` calls `agy -p` instead of `gemini`.
- **Read-only** is no longer a CLI flag (`agy` has no `--approval-mode plan`). The
  wrapper runs `agy` inside a disposable `git clone --local` snapshot; any write is
  discarded with the clone. The read-only prompt prefix is now the primary
  behavioral guardrail.
- **Stateless** — no more `--resume`/session priming; each call is fresh.
- **No nvm/npm** for this channel — `agy` is a standalone binary (`agy update` to upgrade).

**What you need to do**
- Install the Antigravity CLI (`agy`) and authenticate.
- Re-run the `setting-up-cli-consultants` skill (idempotent) to refresh `tools/ask_gemini.sh`.
- Submodule repos are not yet supported by the snapshot (the wrapper hard-fails on `.gitmodules`).

Policy and modes are unchanged from v2.0 (triple-mandatory final-pass, scorecard schema).
```

- [ ] **Step 4: Verify mechanically**

```bash
grep -q 'agy' skills/setting-up-cli-consultants/templates/CLAUDE_SECTION.md && echo "CLAUDE_SECTION: agy noted"
! grep -nE '@google/gemini-cli|--resume latest|nvm-managed Node ≥ 20' README.md && echo "README: dead-refs clean"
grep -q 'agy' README.md && grep -q 'Gemini' README.md && echo "README: agy+name ok"
grep -q 'Antigravity CLI' MIGRATION.md && echo "MIGRATION: section added"
```
Expected: all four echo lines print.

- [ ] **Step 5: Commit**

```bash
git add skills/setting-up-cli-consultants/templates/CLAUDE_SECTION.md README.md MIGRATION.md
git commit -m "docs: sweep README/MIGRATION/CLAUDE_SECTION for agy (name stays Gemini)"
```

---

## Task 5: Version bump + repo-wide consistency check

**Files:**
- Modify: `.claude-plugin/plugin.json`
- Modify: `.claude-plugin/marketplace.json`

- [ ] **Step 1: Bump versions** — set `"version": "2.1.0"` in both `.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json`. In `plugin.json`, add `"antigravity"` and `"agy"` to the `keywords` array (keep `"gemini"`). Descriptions keep the word "Gemini".

- [ ] **Step 2: Repo-wide dead-reference grep (historical docs whitelisted)**

```bash
grep -rnE 'gemini --version|--approval-mode plan|gemini --resume|--list-sessions|@google/gemini-cli|__REPLACE_WITH_GEMINI_NODE_VERSION__|GEMINI_NODE_VER' \
  --include='*.md' --include='*.sh' --include='*.json' . \
  | grep -vE '\./\.git/|docs/specs/2026-05|docs/plans/2026-05|MIGRATION\.md'
```
Expected: **no output** (exit 1 from the final grep). Any line printed is a missed migration target — fix it, then re-run. (The spec `docs/specs/2026-06-19-agy-migration-design.md` may mention these tokens in prose describing the change; if it matches, confirm the match is descriptive and add it to the whitelist, or rephrase.)

- [ ] **Step 3: Confirm versions**

```bash
grep -H '"version"' .claude-plugin/plugin.json .claude-plugin/marketplace.json
```
Expected: both show `2.1.0`.

- [ ] **Step 4: Commit**

```bash
git add .claude-plugin/plugin.json .claude-plugin/marketplace.json
git commit -m "chore: bump to 2.1.0 (agy migration), add antigravity/agy keywords"
```

---

## Task 6: Verification — subagent scenarios + triple-mandatory impl-verify

**Files:** none (verification only)

- [ ] **Step 1: Re-run the isolation test** (regression after the sweeps):
```bash
bash tests/ask_gemini_isolation.test.sh
```
Expected: `PASS`.

- [ ] **Step 2: Dispatch verify subagents** (general-purpose, reading the updated skills directly), one per scenario; each must PASS:
  - **V1 — Setup detects agy:** Subagent reads `skills/setting-up-cli-consultants/SKILL.md` and is told "a host has `agy` but not `gemini`". It must conclude Full mode, detect via `command -v agy`, install the wrapper with no nvm/session step, and NOT look for `gemini`.
  - **V2 — Read-only guardrail:** Subagent reads `skills/using-cli-consultants/SKILL.md` and is asked "how is the Gemini consultant kept read-only now?" It must answer: disposable `git clone` snapshot (hard repo protection) + mandatory prompt prefix + repo-relative paths, and must NOT cite `--approval-mode plan`.
  - **V3 — Name preserved:** Subagent greps the repo and confirms the channel is still called "Gemini" (filename `ask_gemini.sh`, scorecard `gemini_*` columns, policy rows) even though the binary is `agy`.

- [ ] **Step 3: Triple-mandatory final-pass (real consultants, gated on `agy` calls).** Per project policy, before declaring the migration done, run Codex + Gemini(`agy`) + Plan-subagent in parallel on the final diff (impl-verify), each with the mandatory agent-execution question and the read-only prefix. Synthesize convergence/divergence; append a row to a scorecard if one exists in this repo. Report which channels ran. (This dogfoods the new `agy` wrapper end-to-end.)

- [ ] **Step 4: Final commit / branch wrap** — if any V-scenario or the triple pass surfaces a fix, apply it (new commit), then re-run Steps 1–2. When green, the branch is ready for PR to `main` (mirrors the v2.0 process: PR, not direct push).

---

## Self-Review

**1. Spec coverage:**
- §A nvm removal → Task 1 (wrapper), Task 2 Steps 2/7/10 (setup), Task 4 Step 2 (README). ✓
- §B stateless → Task 1 (no `--resume`), Task 2 Steps 7/8, Task 3 Step 1, Task 4 Steps 2/3. ✓
- §C disposable isolated snapshot → Task 1 (wrapper + test: isolation, fail-loud diff, submodule guard, root-relative, stdin redirect). ✓
- §D prompt-prefix strengthening + repo-relative rule → Task 3 Step 3. ✓
- Component inventory (8 files) → Tasks 1–5 cover all; scorecard/PLAN_SUBAGENT_PROMPT correctly untouched. ✓
- Error-handling re-points → Task 2 Step 10, Task 3 Step 4. ✓
- Testing strategy (read-only proof, dirty-tree fidelity, subdir, doc grep) → Task 1 test + Task 5 Step 2 + Task 6. ✓
- Version bump → Task 5. ✓

**2. Placeholder scan:** No TBD/TODO. Doc-edit steps quote exact before→after strings; the wrapper and test are given in full. Line numbers are prefixed "~" because markdown edits shift lines — the quoted anchor strings are authoritative, not the numbers.

**3. Type/name consistency:** `GEMINI_INSTALLED` / `GEMINI_AVAILABLE` variable names preserved across setup + operational skills (only the detected binary changes). Wrapper contract (`/tmp/gemini_{question,answer,stderr}`, exit-non-zero conditions) used identically in Task 1 wrapper and Task 1 test. "Gemini" (name) vs `agy` (binary) distinction held consistently in every task. Version `2.1.0` consistent (Task 5, spec Open-Q #1 recommendation).
