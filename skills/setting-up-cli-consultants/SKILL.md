---
name: setting-up-cli-consultants
description: Use when the user wants to install or replicate the Codex (and optionally Gemini) CLI consultant flow in a project (wrapper scripts, CLAUDE.md policy section, scorecard), or when `tools/ask_codex.sh` / `tools/ask_gemini.sh` are missing but the project's CLAUDE.md references the consultant flow. Codex is required; Gemini is optional but recommended, powered by the Antigravity CLI (`agy`). Pairs with using-cli-consultants (the operational skill).
---

# Setting up CLI Consultants

## Overview

This skill installs the file-based Codex (+ optional Gemini) consultant flow in a project, plus references to the Plan-subagent prompt template for in-session reviews. After setup, the project has:

- `tools/ask_codex.sh` — required Codex wrapper
- `tools/ask_gemini.sh` — optional Gemini wrapper, powered by the Antigravity CLI (`agy`); skipped if `agy` not installed
- A "CLI Consultants" section in `CLAUDE.md` declaring the policy (with Plan-subagent as a third channel)
- `.agent/consultant_scorecard.md` for tracking multi-consultant calls

Plan-subagent itself requires **no install** — it's invoked via Claude Code's `Agent` tool at consultation time. The prompt template lives in this skill's `templates/PLAN_SUBAGENT_PROMPT.md`; the operational skill (`using-cli-consultants`) references it.

The runtime state (questions, answers) lives in `/tmp/{codex,gemini}_{question,answer}.txt`.

**Modes the install can produce:**

| Mode | Result | Operational consequence |
|---|---|---|
| **Full** | Both wrappers installed | **Triple-mandatory final-pass** (Codex + Gemini + Plan-subagent in parallel) per operational policy v2.0 |
| **Codex-only-plus-Plan** | Only `tools/ask_codex.sh` | **Codex + Plan-subagent quasi-dual** final-pass with mandatory `Gemini SKIPPED (not configured on this host); Plan-subagent compensating as second voice` disclosure in every report |

The operational counterpart is the `using-cli-consultants` skill — it tells the agent **when** and **how** to use the flow once it's installed, and how to operate in either mode.

## When to use this skill

- User says "set up consultant flow", "install Codex+Gemini consultants", or similar
- User wants to replicate the flow from another project ("same setup as in X")
- Project's `CLAUDE.md` references the flow but `tools/ask_*.sh` are missing
- Partial setup detected: scorecard or CLAUDE.md section missing

Do NOT run this if the project already has the wrappers installed — check first.

## Pre-flight checklist

Before installing, verify the host. Check each — if any fail, ask the user before proceeding (don't auto-install binaries):

```bash
# 1. Codex CLI on PATH — REQUIRED (need >= 0.117; tested on 0.125)
if ! command -v codex >/dev/null; then
    echo "ERROR: codex not found. Codex is required — install via npm before continuing."
    exit 1
fi
codex --version

# 2. Antigravity CLI (`agy`) on PATH — OPTIONAL
#    Absence is fine and expected on hosts where the teammate doesn't use Gemini.
#    The install will produce Codex-only-plus-Plan mode in that case.
if command -v agy >/dev/null; then
    GEMINI_INSTALLED=1
    agy --version
else
    GEMINI_INSTALLED=0
    echo "Antigravity CLI (`agy`) not detected — installing in Codex-only-plus-Plan mode."
    echo "(Operational consequence: every consultation report carries the line"
    echo " 'Gemini SKIPPED (not configured on this host)'. See using-cli-consultants.)"
fi

# 3. nvm available (wrapper scripts use it to switch Node versions)
[ -s "$HOME/.nvm/nvm.sh" ] && echo "nvm: ok"

# 4. Detect the ACTUAL Node version each binary lives under.
#    This is NOT the same as "is Node 22 installed". The binaries may sit under
#    23.x or some other major. Pinning the wrong version in the wrapper makes
#    `nvm use` "succeed" but PATH stays on the system Node, and the script
#    falls through to "command not found" *after* the user already approved.
CODEX_NODE_VER=$(readlink -f "$(command -v codex)" | grep -oE 'node/v[0-9]+\.[0-9]+\.[0-9]+' | cut -d/ -f2 | sed 's/^v//')
echo "Codex lives under Node: ${CODEX_NODE_VER:-UNKNOWN}"

# If UNKNOWN: the binary is not under nvm (system install, brew, etc.) — the
# wrapper's `nvm use` line should be removed for that CLI, OR the user should
# reinstall the CLI under nvm. Surface this to the user before continuing.
# Note: `agy` is a standalone binary (no nvm needed for the Gemini channel).

# 5. Verify the Codex Node version is present (not just "any 22").
#    Match by major.minor.patch — a host may have v22.13 / v22.22 / v23.6 etc.
. "$HOME/.nvm/nvm.sh"
NODE_PATTERN="v${CODEX_NODE_VER}\b"
nvm ls | grep -E "$NODE_PATTERN"

# 6. /tmp is writable
touch /tmp/__consultant_setup_probe && rm /tmp/__consultant_setup_probe && echo "/tmp: ok"
```

The detected `CODEX_NODE_VER` gets sed'd into the Codex wrapper template at install time (see Step 3 below). **Do not hardcode versions** — that's how silent failures happen on hosts where the user only has Node 23.x. The Gemini channel (`agy`) is a standalone binary with no Node dependency.

**Version note (if `agy` is installed):** `agy` is a standalone Go binary (verified on 1.0.1). It has **no read-only flag** — `ask_gemini.sh` enforces read-only by running `agy` in a disposable `git clone --local`. Update with `agy update`; install via the Antigravity CLI installer (not npm).

**If `codex` is missing:** stop and tell the user. Don't `npm install -g` without permission — the CLI is user-owned. Codex is required.

**If `agy` is missing:** proceed with Codex-only-plus-Plan install. Surface to the user that the result is **Codex-only-plus-Plan mode** (operational consequence: triple-mandatory final-pass downgrades to Codex + Plan-subagent quasi-dual pass with a mandatory `Gemini SKIPPED (not configured on this host); Plan-subagent compensating as second voice` disclosure line in every report). If they later install `agy`, they can re-run this skill — it's idempotent and will add the missing wrapper, upgrading the project to Full mode.

**If nvm is missing OR a binary lives outside nvm:** surface this; the user decides between (a) reinstalling the CLI under nvm, or (b) removing the `nvm use` line from that wrapper.

## CLI flag reference (current as of Codex 0.125 / agy 1.0.1)

| Concern | Codex | Gemini (`agy`) |
|---|---|---|
| Read-only sandbox | `-s read-only` | none — wrapper isolates via disposable git clone |
| Resume a session | `codex exec -s read-only resume <UUID>` (or `--last`) | n/a — stateless; fresh `agy -p` per call |
| Output to file | `-o, --output-last-message <FILE>` | redirect stdout (`> file`) |
| Non-interactive prompt | positional or stdin | `-p ""` with stdin pipe |
| List sessions | `codex resume --all` (interactive picker) | n/a |
| Default model | `model` in `~/.codex/config.toml` (override with `-m`) | `model` in `~/.gemini/antigravity-cli/settings.json` (list via `agy models`; override with `--model`) |

The `-m` / `--model` flag on either side overrides the configured default. If reproducibility matters, pin the model explicitly — either in the wrapper script via `-m`, or globally:

**Codex** (`~/.codex/config.toml`):
```toml
model = "gpt-5.5"
model_reasoning_effort = "xhigh"
```

**Gemini** (`~/.gemini/antigravity-cli/settings.json`):
```json
{ "model": "Gemini 3.1 Pro (High)", "trustedWorkspaces": ["/path/to/repo"] }
```
Note: model names come from `agy models`.

Note: model availability depends on the user's auth tier. With `oauth-personal`, free Code Assist may restrict which models are routable. Verify with `agy -p "ping" --model "<name>"` — a 404 or empty answer means the model isn't routable on your tier; pick another from `agy models`.

## Installation

The skill ships four templates in `templates/`:

| Template file | Destination in project | Conditional |
|---|---|---|
| `ask_codex.sh` | `tools/ask_codex.sh` | always |
| `ask_gemini.sh` | `tools/ask_gemini.sh` | only if `$GEMINI_INSTALLED=1` |
| `CLAUDE_SECTION.md` | append/merge into project `CLAUDE.md` | always |
| `consultant_scorecard.md` | `.agent/consultant_scorecard.md` | always |
| `PLAN_SUBAGENT_PROMPT.md` | reference-only, NOT copied to project | always available at `${CLAUDE_PLUGIN_ROOT}/skills/setting-up-cli-consultants/templates/PLAN_SUBAGENT_PROMPT.md`; the operational skill points there |

### Steps

1. **Find the skill's template directory.** When invoked through the plugin, templates live under `${CLAUDE_PLUGIN_ROOT}/skills/setting-up-cli-consultants/templates`. As a fallback for personal install:
   ```bash
   SKILL_DIR="${CLAUDE_PLUGIN_ROOT:-$HOME/.claude/skills}/setting-up-cli-consultants/templates"
   [ -d "$SKILL_DIR" ] || SKILL_DIR="$HOME/.claude/plugins/cache/team-cli-consultant/cli-consultants/skills/setting-up-cli-consultants/templates"
   ls "$SKILL_DIR"
   ```

2. **Copy wrapper scripts and make them executable** (Gemini conditionally):
   ```bash
   mkdir -p tools
   cp "$SKILL_DIR/ask_codex.sh" tools/ask_codex.sh
   chmod +x tools/ask_codex.sh

   if [ "$GEMINI_INSTALLED" = 1 ]; then
       cp "$SKILL_DIR/ask_gemini.sh" tools/ask_gemini.sh
       chmod +x tools/ask_gemini.sh
   fi
   ```

3. **Pin Node version in the Codex wrapper** (required — see pre-flight #4):
   ```bash
   sed -i "s|__REPLACE_WITH_CODEX_NODE_VERSION__|$CODEX_NODE_VER|" tools/ask_codex.sh
   ```
   Verify the substitution:
   ```bash
   grep "nvm use" tools/ask_codex.sh
   # Should print a real version, not the __REPLACE_WITH_CODEX_NODE_VERSION__ placeholder.
   ```
   If the Codex binary lives outside nvm (Step 4 above returned `UNKNOWN`): delete the `nvm use` line from the wrapper instead of running the sed. The Gemini wrapper (`ask_gemini.sh`) uses `agy`, a standalone binary — no nvm needed there.

4. **Configure session references.**
   - **Codex:** the template has `SESSION_ID="__REPLACE_WITH_CODEX_SESSION_ID__"`. After creating the session (see "Session creation" below), `sed -i` the UUID in.
   - **Gemini (`agy`):** the wrapper is stateless — no session reference to configure. Each `ask_gemini.sh` call is a fresh `agy -p` against a disposable snapshot.

5. **Install the scorecard:**
   ```bash
   mkdir -p .agent
   if [ -f .agent/consultant_scorecard.md ] && grep -q "winner" .agent/consultant_scorecard.md && ! grep -q "plan_subagent" .agent/consultant_scorecard.md; then
       echo "Detected v1.x-schema scorecard at .agent/consultant_scorecard.md — leaving it in place."
       echo "v2.0 entries will append with the new columns; mixed-schema history is acceptable."
   else
       cp "$SKILL_DIR/consultant_scorecard.md" .agent/consultant_scorecard.md
   fi
   ```

6. **Add the policy section to CLAUDE.md.** The `CLAUDE_SECTION.md` template is body-only (no instruction comments), so a plain append is safe:
   ```bash
   # If CLAUDE.md exists: append (with separator).
   { echo ""; echo "---"; echo ""; cat "$SKILL_DIR/CLAUDE_SECTION.md"; } >> CLAUDE.md
   # If it doesn't exist: create.
   [ -f CLAUDE.md ] || cp "$SKILL_DIR/CLAUDE_SECTION.md" CLAUDE.md
   ```
   Adjust voice/wording afterwards to match the project's style — but keep the policy table intact.

7. **Verify:**
   ```bash
   ls -la tools/ask_codex.sh .agent/consultant_scorecard.md
   [ -f tools/ask_gemini.sh ] && echo "gemini wrapper: present (Full mode)" \
                              || echo "gemini wrapper: absent (Codex-only-plus-Plan mode)"
   grep -q "CLI Consultants" CLAUDE.md && echo "CLAUDE.md: ok"
   # Smoke test (only if sessions are already created — otherwise expect an error):
   echo "ping" > /tmp/codex_question.txt && ./tools/ask_codex.sh
   ```

## Session creation

Each wrapper resumes a **persistent CLI session** preloaded with project context. The session must be created before the wrapper works. Two paths:

### Path A — manual (recommended for first-time setup)

The user runs the CLI interactively, primes it with project docs, exits, and captures the session ID. Steps to give the user:

**Codex:**
1. From the project root: `codex` (interactive shell).
2. Inside, ask Codex to read the most important orienting docs — typical examples: `cat ARCHITECTURE.md` (or whatever exists), then a directory tree (`tree -L 3 src/` or `ls -R src/ | head -200`), then any other top-level docs that establish architecture conventions.
3. Exit. Codex prints/persists the session ID (location depends on CLI version — usually shown on exit or stored in `~/.codex/sessions/`).
4. User pastes the session ID into `tools/ask_codex.sh`, replacing `__REPLACE_WITH_CODEX_SESSION_ID__`.

**Gemini channel (`agy`):** needs **no** session priming — it's stateless; each `ask_gemini.sh` call is a fresh `agy -p` against a disposable snapshot. Skip this block entirely; no action required for the Gemini channel.

### Path B — semi-automated

If the user explicitly approves, the agent can prime a session non-interactively and capture the new session ID by snapshotting `~/.codex/sessions/` before/after. Working pattern (verified on Codex 0.125):

```bash
# 1. Compose the priming prompt. Pick orienting docs that exist in the repo —
#    ARCHITECTURE.md / README.md / a few key src files / a directory listing.
#    The agent decides what counts as "project context" here, hence Path B
#    needs explicit user approval.
PRIME=$(cat <<'EOF'
Read the following files and produce a 3-5 bullet summary of the project's
architecture. After that, you are this project's read-only architecture
consultant: future questions will resume this session and ask you about
design decisions, spec reviews, and implementation verification.

Files to read:
- README.md
- ARCHITECTURE.md   (if present)
- package.json
- A directory listing of src/ depth 2
EOF
)

# 2. Snapshot the moment before the call so we can find the new session file.
T0=$(date -u +%s)

# 3. Run codex non-interactively in read-only sandbox. -o captures the answer
#    (also useful as a sanity-check that the priming actually happened).
codex exec -s read-only "$PRIME" -o /tmp/codex_prime_answer.txt 2>/tmp/codex_prime_stderr.log

# 4. Find the rollout file created during the call and extract the UUID from
#    its filename: rollout-YYYY-MM-DDTHH-MM-SS-<UUID>.jsonl
SESSION_ID=$(find ~/.codex/sessions/ -name 'rollout-*.jsonl' -newermt "@$T0" \
    | head -1 \
    | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
echo "Captured Codex session: $SESSION_ID"

# 5. Sed it into the wrapper.
sed -i "s|__REPLACE_WITH_CODEX_SESSION_ID__|$SESSION_ID|" tools/ask_codex.sh
```

For the Gemini channel under Path B: no action needed — `agy` is stateless; `ask_gemini.sh` will work immediately after installation with no priming step.

### Smoke-test

After either path, verify the wrappers actually round-trip a question:

```bash
# Codex
echo "List the top 3 architectural risks in this codebase, briefly." > /tmp/codex_question.txt
./tools/ask_codex.sh

# Gemini — note the read-only prefix from the operational policy
cat > /tmp/gemini_question.txt <<'EOF'
Read-only consultation. Do not edit any files — analysis only.

List the top 3 architectural risks in this codebase, briefly.
EOF
./tools/ask_gemini.sh
```

Expected: a paragraph or two of architectural commentary in each `_answer.txt`. The Gemini smoke test mirrors the operational skill's required prefix on purpose — the read-only prefix is the behavioral guardrail; the disposable snapshot (the `git clone --local` + `mktemp` + `trap cleanup` in `ask_gemini.sh`) is what blocks persistent writes, not a CLI flag.

In **Codex-only-plus-Plan mode** (`tools/ask_gemini.sh` not installed), skip the second smoke test block — it has nothing to call. The Codex one is sufficient.

Empty output or session-not-found errors → check `/tmp/{codex,gemini}_stderr.log` (see Troubleshooting).

## Common gaps to watch for

Based on what agents miss without this skill:

| Gap | Mitigation |
|---|---|
| Inventing a different file layout (`tools/consult-codex.sh`, `tools/dual-review.sh`, `tools/consults/` etc.) | Use the canonical names verbatim: `tools/ask_codex.sh`, `tools/ask_gemini.sh`. Don't add a `dual-review.sh` — the operational skill runs them in parallel via shell `&` instead. |
| Missing sandbox flags | `-s read-only` (Codex) is required, not optional — it's already in the template, don't strip it. The snapshot isolation in `ask_gemini.sh` IS the Gemini read-only mechanism — don't strip the `git clone`/`mktemp`/`trap cleanup` lines. |
| Forgetting `nvm use` | The Codex wrapper sources nvm and pins a Node version. Without this, the script silently fails on hosts whose default Node is older than Codex requires. (`agy` has no nvm dependency — this gap is Codex-only.) |
| Skipping the `/tmp` file convention | The wrappers are deliberately file-based so the agent only needs one Bash approval per script, not per question. Don't change the question/answer file paths. |
| Skipping the Gemini read-only prefix in the operational policy | This belongs in the operational skill (`using-cli-consultants`), not the wrappers — the prefix is in the prompt text, not the script. Make sure the user knows about it. |

## Troubleshooting

The wrappers redirect stderr to log files instead of `/dev/null` so failures are diagnosable. When a call returns empty output or unexpected content, read the logs:

```bash
cat /tmp/codex_stderr.log
cat /tmp/gemini_stderr.log
```

| Symptom | Likely cause | Action |
|---|---|---|
| `tools/ask_codex.sh: line N: codex: command not found` | The wrapper's pinned Node version has no codex installed under it. Almost always: `nvm use` switched away from the version that hosts codex. | Re-run pre-flight Step 4 (`readlink -f $(command -v codex)`); ensure the wrapper's `nvm use <X>` matches the binary's actual Node version. |
| `agy: command not found` | `agy` not on PATH | Install Antigravity CLI / run `agy install` to add it to PATH. |
| Empty `/tmp/codex_answer.txt` | Bad / expired session UUID, or codex auth issue | `cat /tmp/codex_stderr.log`; if "session not found" → re-prime (Path A or B); if auth → `codex login`. |
| `404` or empty answer from `agy` | Model in `~/.gemini/antigravity-cli/settings.json` not routable on your tier | Pick another model from `agy models`. |
| Rate-limit errors from `agy` | Too many requests in a short window | Slow down the consult cadence. |
| `Approval mode overridden` / folder not trusted | `agy` refuses to run in untrusted workspace | Add the path to `trustedWorkspaces` in `~/.gemini/antigravity-cli/settings.json`. |
| Codex returns the previous answer | Output file wasn't rewritten (silent rejection upstream) | `stat /tmp/codex_answer.txt` — if mtime is stale, check `/tmp/codex_stderr.log` and re-run. |
| Both consultants disagree confidently | Genuine non-falsifiable design choice | Per operational skill: iterate up to 4 rounds, escalate to user if no convergence. Don't pick a side without a tie-break. |

## Adapting templates

The templates are starting points. Reasonable adaptations:

- Wording in the CLAUDE.md section (project voice, formatting style)
- Adding extra columns to the scorecard (e.g., `severity`, `pr_link`)
- Adjusting Node version pins if the user runs different versions

Do **not** adapt:

- The sandbox flags
- The disposable-snapshot isolation block (the `git clone`/`mktemp`/`trap cleanup` in `ask_gemini.sh`)
- The `/tmp/{codex,gemini}_{question,answer}.txt` file convention
- The policy table's mandatory rows

These are load-bearing for the operational skill to work.

## Reporting back

After installation, tell the user:

1. **Mode chosen** — `Full` (Codex + Gemini wrappers; v2.0 triple-mandatory final-pass applies) or `Codex-only-plus-Plan` (only `tools/ask_codex.sh`; Plan-subagent compensates with `Gemini SKIPPED ...; Plan-subagent compensating as second voice` disclosure). In either mode, Plan-subagent is mandatory on final-pass per v2.0 policy. If a teammate later installs Gemini, re-running this skill upgrades the project to Full mode.
2. Files created/modified (paths)
3. Pre-flight checklist results (binaries found, Node versions OK)
4. Session creation status — done, or pending user action (per applicable wrapper)
5. Smoke test result, if sessions were created
6. Next step — typically: "Sessions need to be primed manually. Walk me through it when ready, or grant me Bash autonomy to do Path B." In Codex-only-plus-Plan mode, mention that re-running this skill after installing Gemini will upgrade the project to Full mode (the install is idempotent).
