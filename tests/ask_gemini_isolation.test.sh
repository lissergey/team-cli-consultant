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
# Stage + commit (real git ops) and attempt a push back to origin (exercises push-escape path).
git -C . add -A >/dev/null 2>&1 || true
git -C . commit -qm "agy meddling" >/dev/null 2>&1 || true
git -C . push -q origin HEAD:agy-escape >/dev/null 2>&1 || true
# Emit NUL byte and ANSI escape to exercise sanitization.
printf 'FAKE_AGY_ANSWER\nclean line\n'
printf '\000\033[2J'
FAKE
chmod +x "$WORK/bin/agy"

# --- a throwaway git repo standing in for "the user's project" ---
PROJ="$WORK/proj"; mkdir -p "$PROJ"
( cd "$PROJ" && git init -q && echo committed > tracked.txt && git add -A \
  && git -c user.email=t@t -c user.name=t commit -qm init )
# Add a relative in-repo symlink; the happy-path run below must still succeed,
# proving relative symlinks resolving within $ROOT are allowed.
ln -s tracked.txt "$PROJ/rel_link"
( cd "$PROJ" && git add rel_link \
  && git -c user.email=t@t -c user.name=t commit -qm "add relative in-repo symlink" )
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

# --- push-escape assertion: no agy-escape ref must exist in the real repo ---
git -C "$PROJ" rev-parse --verify --quiet refs/heads/agy-escape >/dev/null \
  && fail "agy push escaped into the real repo" || true

# --- sanitization assertion: answer file must contain no NUL bytes ---
if tr -d '\000' < /tmp/gemini_answer.txt | cmp -s - /tmp/gemini_answer.txt; then
    : # no NUL bytes — good
else
    fail "answer file still contains NUL bytes (sanitization failed)"
fi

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

# --- symlink-escape guard test ---
# Create a tracked symlink pointing outside the repo; wrapper must exit non-zero.
ln -s /tmp/outside_target "$PROJ/escape_link"
( cd "$PROJ" && git add escape_link \
  && git -c user.email=t@t -c user.name=t commit -qm "add escaping symlink" )
SYML_OUT="$WORK/syml_out.txt"
SYML_ERR="$WORK/syml_err.txt"
if ( cd "$PROJ" && PATH="$WORK/bin:$PATH" bash "$WRAPPER" ) >"$SYML_OUT" 2>"$SYML_ERR"; then
    fail "wrapper should hard-fail on a tracked symlink escaping the repo"
fi
grep -qi "symlink" "$SYML_ERR" || fail "symlink-escape failure not reported on stderr"
# Cleanup: remove the escaping symlink and revert to pre-symlink state.
( cd "$PROJ" && git rm -qf escape_link \
  && git -c user.email=t@t -c user.name=t commit -qm "remove escaping symlink" )

# --- absolute-in-repo symlink guard test ---
# An absolute symlink whose target is inside $ROOT must also be rejected:
# git clone copies symlink content verbatim, so inside the snapshot it still
# points at the REAL repo path (write-escape risk).
ABS_IN_REPO_ERR="$WORK/abs_in_repo_err.txt"
ln -s "$PROJ/tracked.txt" "$PROJ/abs_in_repo_link"
( cd "$PROJ" && git add abs_in_repo_link \
  && git -c user.email=t@t -c user.name=t commit -qm "add absolute-in-repo symlink" )
if ( cd "$PROJ" && PATH="$WORK/bin:$PATH" bash "$WRAPPER" ) >/dev/null 2>"$ABS_IN_REPO_ERR"; then
    fail "wrapper should hard-fail on an absolute tracked symlink (even if inside repo)"
fi
grep -qi "symlink" "$ABS_IN_REPO_ERR" || fail "absolute-in-repo symlink failure not reported on stderr"
# Cleanup.
( cd "$PROJ" && git rm -qf abs_in_repo_link \
  && git -c user.email=t@t -c user.name=t commit -qm "remove absolute-in-repo symlink" )

echo "PASS: ask_gemini.sh isolation test"
