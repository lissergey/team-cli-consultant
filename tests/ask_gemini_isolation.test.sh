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

# NOTE: the "un-appliable-diff" hard-fail branch (wrapper clones HEAD then
# applies `git diff HEAD`) is a defensive guard that is not deterministically
# reproducible here without mocking git itself: a fresh clone of the same HEAD
# will always accept that diff cleanly.  A mock-based test would verify the
# mock rather than real wrapper behavior, so that path is intentionally left
# uncovered by this suite.

# --- not-a-git-repo guard fails loud ---
NOTREPO="$WORK/notrepo"; mkdir -p "$NOTREPO"
if ( cd "$NOTREPO" && PATH="$WORK/bin:$PATH" bash "$WRAPPER" ) >/dev/null 2>"$WORK/nr_err.txt"; then
    fail "wrapper should hard-fail outside a git repo"
fi
grep -qi "git repository" "$WORK/nr_err.txt" || fail "not-a-git-repo failure not reported"

echo "PASS: ask_gemini.sh isolation test"
