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
