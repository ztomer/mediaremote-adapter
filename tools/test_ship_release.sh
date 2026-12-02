#!/usr/bin/env bash
# Pins tools/ship_release.sh, the release kit `goh ship` drives (.gatesrc GOH_SHIP_RELEASE,
# MRA.RELEASEKIT). Each case runs the kit inside a throwaway git repo (a git repo is this test's
# subject) whose GOH_DIR is a stub: goh's real tui/lib.sh, and a tools/release-kit/release.sh that
# records its arguments and exits with $STUB_RC. Asserted per case: what the kit hands goh's
# release kit, what it commits to VERSION, and that a failed or planned release leaves nothing
# behind (no bump commit, no tag).
#
#   tools/test_ship_release.sh     (run by tools/repo_gates.sh, the --full gate)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOH="${GOH_DIR:-${GOH:-$HOME/Projects/gates_of_heck}}"
# shellcheck disable=SC1091
. "$GOH/tui/lib.sh"
KIT="${MRA_SHIP_KIT:-$HERE/ship_release.sh}"
[ -x "$KIT" ] || die "no release kit at $KIT"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mra-ship-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
fails=0
check() { # check NAME CONDITION-RESULT(0|1) DETAIL
    if [ "$2" = 0 ]; then ok "$1"; else err "$1: $3"; fails=$((fails + 1)); fi
}

STUB="$WORK/goh"
mkdir -p "$STUB/tui" "$STUB/tools/release-kit"
ln -s "$GOH/tui/lib.sh" "$STUB/tui/lib.sh"
cat >"$STUB/tools/release-kit/release.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_LOG"
exit "${STUB_RC:-0}"
EOF
chmod +x "$STUB/tools/release-kit/release.sh"

# fresh_repo VERSION-IN-TREE -> a repo at $WORK/r<N> tagged v0.1.0, with VERSION as given
n=0
fresh_repo() {
    n=$((n + 1))
    R="$WORK/r$n"
    mkdir -p "$R/tools"
    cp "$KIT" "$R/tools/ship_release.sh"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@example.invalid
    git -C "$R" config user.name t
    git -C "$R" config core.hooksPath /dev/null
    printf '0.1.0\n' >"$R/VERSION"
    git -C "$R" add -A && git -C "$R" commit -q -m init && git -C "$R" tag -a v0.1.0 -m v0.1.0
    if [ "$1" != 0.1.0 ]; then
        printf '%s\n' "$1" >"$R/VERSION"
        git -C "$R" commit -q -am "bump $1"
    fi
    START="$(git -C "$R" rev-parse HEAD)"
}
run_kit() { # run_kit RC ARGS... -> $OUT, $RC, $LOG
    LOG="$WORK/log$n"
    : >"$LOG"
    local stub_rc="$1"
    shift
    OUT="$(cd "$R" && GOH_DIR="$STUB" STUB_LOG="$LOG" STUB_RC="$stub_rc" tools/ship_release.sh "$@" 2>&1)"
    RC=$?
}
logged() { grep -qxF -- "$1" "$LOG"; }

section "ship_release.sh: the release kit goh ship drives"

# 1. A planned release (--dry-run): goh's kit is asked to plan, nothing is committed or tagged.
fresh_repo 0.1.0
run_kit 0 0.2.0 --dry-run
check "dry run exits 0" "$([ "$RC" = 0 ]; echo $?)" "rc $RC: $OUT"
check "dry run commits nothing" "$([ "$(git -C "$R" rev-parse HEAD)" = "$START" ]; echo $?)" "HEAD moved"
check "dry run leaves VERSION alone" "$([ "$(cat "$R/VERSION")" = 0.1.0 ]; echo $?)" "VERSION $(cat "$R/VERSION")"
check "dry run plans the bump" "$(grep -q 'would write VERSION 0.1.0 -> 0.2.0' <<<"$OUT"; echo $?)" "$OUT"
check "dry run passes --dry-run to goh's kit" "$(logged --dry-run; echo $?)" "$(cat "$LOG")"
check "dry run never says released" "$(grep -q 'v0.2.0 released' <<<"$OUT"; [ $? = 1 ]; echo $?)" "$OUT"
check "dry run says planned" "$(grep -q 'v0.2.0 planned' <<<"$OUT"; echo $?)" "$OUT"
check "dry run tags nothing" "$(git -C "$R" rev-parse -q --verify refs/tags/v0.2.0 >/dev/null; [ $? = 1 ]; echo $?)" "v0.2.0 exists"

# 2. A release: VERSION is bumped in a `chore: version X` commit, then goh's kit tags main.
fresh_repo 0.1.0
run_kit 0 v0.2.0
check "release exits 0" "$([ "$RC" = 0 ]; echo $?)" "rc $RC: $OUT"
check "VERSION is bumped" "$([ "$(git -C "$R" show HEAD:VERSION)" = 0.2.0 ]; echo $?)" "HEAD:VERSION $(git -C "$R" show HEAD:VERSION)"
check "bump commit subject" "$([ "$(git -C "$R" log -1 --format=%s)" = 'chore: version 0.2.0' ]; echo $?)" "$(git -C "$R" log -1 --format=%s)"
check "bump commit is one on top" "$([ "$(git -C "$R" rev-parse HEAD^)" = "$START" ]; echo $?)" "parent is not the start"
check "goh's kit gets --version" "$(logged 0.2.0 && grep -qxF -- --version "$LOG"; echo $?)" "$(cat "$LOG")"
check "goh's kit tags main" "$(grep -A1 -xF -- --branch "$LOG" | grep -qxF main; echo $?)" "$(cat "$LOG")"
check "goh's kit runs the full gate" "$(grep -A1 -xF -- --gate "$LOG" | grep -qxF 'tools/gate.sh --full'; echo $?)" "$(cat "$LOG")"
check "a release says released" "$(grep -q 'v0.2.0 released' <<<"$OUT"; echo $?)" "$OUT"
check "a release passes no --dry-run" "$(logged --dry-run; [ $? = 1 ]; echo $?)" "$(cat "$LOG")"

# 3. A tree that already declares ship's version is not bumped again.
fresh_repo 0.2.0
run_kit 0 0.2.0
check "declared version: exits 0" "$([ "$RC" = 0 ]; echo $?)" "rc $RC: $OUT"
check "declared version: no second commit" "$([ "$(git -C "$R" rev-parse HEAD)" = "$START" ]; echo $?)" "HEAD moved"

# 4. A tree declaring ANOTHER new version is refused: the number was decided in a commit.
fresh_repo 0.3.0
run_kit 0 0.2.0
check "other declared version is refused" "$([ "$RC" != 0 ]; echo $?)" "rc 0: $OUT"
check "refusal names goh ship --version" "$(grep -q 'goh ship --version 0.3.0' <<<"$OUT"; echo $?)" "$OUT"
check "refusal never reaches goh's kit" "$([ ! -s "$LOG" ]; echo $?)" "$(cat "$LOG")"

# 5. goh's kit fails before tagging: the unpushed bump commit is dropped, VERSION is back.
fresh_repo 0.1.0
run_kit 1 0.2.0
check "failed release exits nonzero" "$([ "$RC" != 0 ]; echo $?)" "rc 0: $OUT"
check "failed release drops its bump commit" "$([ "$(git -C "$R" rev-parse HEAD)" = "$START" ]; echo $?)" "HEAD $(git -C "$R" log -1 --format=%s)"
check "failed release leaves VERSION at 0.1.0" "$([ "$(cat "$R/VERSION")" = 0.1.0 ]; echo $?)" "VERSION $(cat "$R/VERSION")"

# 6. Not a version: refused before anything runs.
fresh_repo 0.1.0
run_kit 0 next
check "a non-version is refused" "$([ "$RC" != 0 ]; echo $?)" "rc 0: $OUT"
check "a non-version never reaches goh's kit" "$([ ! -s "$LOG" ]; echo $?)" "$(cat "$LOG")"

# 7. A dirty tree is refused: a release names a commit.
fresh_repo 0.1.0
printf 'x\n' >>"$R/VERSION"
run_kit 0 0.2.0
check "a dirty tree is refused" "$([ "$RC" != 0 ]; echo $?)" "rc 0: $OUT"

[ "$fails" = 0 ] || die "ship_release.sh: $(counted "$fails" check) failed"
ok "ship_release.sh: every case holds"
