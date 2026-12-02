#!/usr/bin/env bash
# ship_release.sh -- the release kit `goh ship` drives (.gatesrc GOH_SHIP_RELEASE, MRA.RELEASEKIT).
#
#   tools/ship_release.sh 0.2.0 [--dry-run] [goh release-kit args...]
#
# goh ship pushes the hand-off, then hands its kit ONE argument, `{version}`. Releases are tags on
# `main` (ROADMAP Rulings) and VERSION is the one version source, so only this lives here: VERSION
# is written and committed as `chore: version X` (through the pre-commit hook), then goh's
# tools/release-kit/release.sh runs the sequencing every repo shares -- HEAD declares the version,
# gate of record (tools/gate.sh --full), annotated tag, push of main and the tag, GitHub release on
# origin (ztomer's fork, never upstream). This repo keeps no CHANGELOG.md, so the changelog step is
# skipped and the tag message is the tag name. ZoneWM pins an exact version, so a new tag reaches
# it only when ZoneWM moves its pin: a release here is a deliberate bump, never a side effect.
#
#   1. a tree that still declares the newest tag's version is bumped to ship's; one that already
#      declares ship's is left alone; one declaring ANOTHER new version is refused, naming
#      `goh ship --version` (the number was decided in a commit; ship must not override it);
#   2. --dry-run plans the bump and asks goh's kit to plan the rest: nothing is committed,
#      tagged, pushed or published;
#   3. a release that fails before its tag leaves no bumped, untagged commit behind: the bump
#      commit this run made, still on top of where it started and on no remote branch, is dropped
#      (`git reset --keep`, which refuses to touch any other change).
# Pinned by tools/test_ship_release.sh.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GOH="${GOH_DIR:-${GOH:-$HOME/Projects/gates_of_heck}}"
# shellcheck disable=SC1091
. "$GOH/tui/lib.sh"
cd "$ROOT" || exit 1

V="${1:-}"
V="${V#v}"
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: tools/ship_release.sh X.Y.Z [--dry-run] (got '${1:-}')"
shift
DRY_RUN=0
for _arg in "$@"; do [ "$_arg" = "--dry-run" ] && DRY_RUN=1; done
unset _arg
[ -z "$(GIT_OPTIONAL_LOCKS=0 git status --porcelain --untracked-files=no)" ] || die "the tree has uncommitted changes; a release names a commit"

TAG_V="$(git tag --list 'v*' --sort=-v:refname | grep -E -m 1 '^v[0-9]+\.[0-9]+\.[0-9]+$' || true)"
TAG_V="${TAG_V#v}"
TREE_V="$(tr -d '[:space:]' <VERSION)"
START="$(git rev-parse HEAD)"
BUMPED=0

if [ "$TREE_V" != "$V" ]; then
    [ "$TREE_V" = "$TAG_V" ] \
        || die "VERSION already declares $TREE_V (newest tag v${TAG_V:-none}), not ship's $V: goh ship --version $TREE_V"
    if [ "$DRY_RUN" = 1 ]; then
        info "[dry-run] would write VERSION $TREE_V -> $V and commit 'chore: version $V'"
    else
        section "VERSION $TREE_V -> $V"
        printf '%s\n' "$V" >VERSION
        git add VERSION
        if ! git commit -q -m "chore: version $V" \
            -m "Written by tools/ship_release.sh from goh ship's {version}; goh's release kit checks, tags and pushes it."; then
            git checkout -q -- VERSION
            die "the version commit was refused; VERSION is back at $TREE_V"
        fi
        BUMPED=1
        ok "version commit $(git rev-parse --short HEAD)"
    fi
fi

restore() {
    [ "$BUMPED" = 1 ] || return 0
    if git rev-parse -q --verify "refs/tags/v$V" >/dev/null; then
        warn "v$V is tagged; nothing is restored"
        return 0
    fi
    local head
    head="$(git rev-parse HEAD)"
    if [ "$(git rev-parse -q --verify "$head^")" = "$START" ] \
        && [ "$(git log -1 --format=%s)" = "chore: version $V" ] \
        && [ -z "$(git branch -r --contains "$head" 2>/dev/null)" ]; then
        if git reset -q --keep "$START"; then
            ok "dropped the unpushed version commit; HEAD is back at $(git rev-parse --short HEAD)"
        else
            err "could not drop the version commit $(git rev-parse --short "$head")"
        fi
    else
        warn "HEAD $(git rev-parse --short "$head") is not this run's unpushed version commit; nothing is restored"
    fi
}

"$GOH/tools/release-kit/release.sh" --version "$V" --branch main --gate "tools/gate.sh --full" \
    --no-changelog-check "$@"
rc=$?
if [ "$rc" -ne 0 ]; then
    restore
    die "goh's release kit failed (exit $rc); v$V is not released"
fi
if [ "$DRY_RUN" = 1 ]; then
    ok "v$V planned (dry run: nothing committed, tagged, pushed or published)"
else
    ok "v$V released"
fi
