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
# After cloning, `origin` is immediately removed so the snapshot cannot push back to
# the real repo. Absolute symlink targets and relative targets escaping the repo are
# rejected before cloning to prevent write-escape via symlink targets.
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

# Warn if untracked files exist — they are NOT mirrored into the snapshot.
if [ -n "$(git -C "$ROOT" ls-files --others --exclude-standard)" ]; then
    echo "Note: untracked files are not mirrored into the snapshot; inline their content in the question if the consultant needs to see them." >&2
fi

# Submodules are not mirrored faithfully — fail loud rather than review a wrong tree.
if [ -f "$ROOT/.gitmodules" ]; then
    echo "Error: repos with submodules are not supported by the read-only snapshot yet." >&2
    exit 1
fi

# Reject absolute or escaping tracked symlinks (write-escape vector).
# git clone copies symlink content verbatim: an absolute target still points at
# the real repo path from inside the snapshot.  Only relative targets that stay
# within the repo are safe (they resolve identically inside $SNAP).
while IFS= read -r link; do
    [ -n "$link" ] || continue
    tgt="$(readlink "$ROOT/$link" 2>/dev/null || true)"
    case "$tgt" in
        /*)
            echo "Error: tracked symlink '$link' has an absolute target ($tgt) — refusing: in the snapshot it would still point outside the snapshot (write-escape risk)." >&2
            exit 1 ;;
    esac
    # relative target: must resolve within $ROOT
    resolved="$(cd "$ROOT/$(dirname "$link")" 2>/dev/null && cd "$(dirname "$tgt")" 2>/dev/null && pwd)/$(basename "$tgt")"
    case "$resolved" in
        "$ROOT"/*|"$ROOT") : ;;
        *) echo "Error: tracked symlink '$link' resolves outside the repo ($resolved) — refusing (write-escape risk)." >&2; exit 1 ;;
    esac
done < <(git -C "$ROOT" ls-files -s | awk '$1=="120000"{ $1=$2=$3=""; sub(/^ +/,""); print }')

# Disposable, isolated snapshot. Separate .git (--no-hardlinks) => agy cannot reach the
# real repo's objects/refs/config. Everything agy does here is discarded on exit.
SNAP="$(mktemp -d)"
cleanup() { rm -rf "$SNAP"; }
trap cleanup EXIT
git clone --quiet --local --no-hardlinks "$ROOT" "$SNAP"

# Sever the clone's back-pointer: git clone --local leaves origin pointing at the real
# repo; removing it prevents any auto-approved push from the snapshot from mutating
# real refs (including via agy's write-approval).
git -C "$SNAP" remote remove origin 2>/dev/null || true

# Mirror tracked uncommitted changes so the consultant reviews CURRENT state, not just
# HEAD. Fail loud if the patch doesn't apply — never silently review HEAD.
if ! git -C "$ROOT" diff --quiet HEAD; then
    if ! git -C "$ROOT" diff --binary HEAD | git -C "$SNAP" apply --index --binary; then
        echo "Error: failed to mirror working-tree changes into the snapshot." >&2
        exit 1
    fi
fi

# Run agy, capturing raw output separately so we can sanitize without losing the real
# exit status (pipefail would attribute a tr/sed failure as agy failure).
RAW="$SNAP/.agy_raw_output"
( cd "$SNAP" && agy -p "" --print-timeout 300s ) < "$QUESTION_FILE" > "$RAW" 2>"$STDERR_LOG"
# Strip NUL bytes and ANSI/CSI escape sequences; normalize CRs.
tr -d '\000' < "$RAW" | sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\x1b\][^\x07]*\x07//g; s/\r$//' > "$OUTPUT_FILE"

cat "$OUTPUT_FILE"
