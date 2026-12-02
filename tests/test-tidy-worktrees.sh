#!/usr/bin/env bash
# tidy and linked worktrees (Kamino item 354): a merged branch held by a
# linked worktree used to be skipped for good - the branch stayed, and the
# worktree folder with it. Now the two go together, and only when nothing in
# the worktree would be lost.
#
#   clean      merged, nothing modified or untracked   -> worktree + branch go
#   gone       merged, folder deleted by hand          -> record pruned + branch goes
#   dirty      merged, a tracked file modified         -> kept, named in a note
#   untracked  merged, a new file                      -> kept, named in a note
#   locked     merged, `git worktree lock`ed           -> kept, named in a note
#   merging    merged, a merge in progress there       -> kept, named in a note
#   sub        merged, clean, holds a submodule        -> git refuses: REFUSED, both kept
#   open       NOT merged                              -> untouched, not listed
#   home       merged, checked out in the main worktree-> untouched (as before)
#
# No network: file:// remotes only.
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AM="${ASTROMECH:-${TEST_DIR}/../astromech.sh}"
[[ -f "$AM" ]] || { echo "astromech.sh not found at $AM" >&2; exit 1; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export ASTROMECH_CONFIG="$T/cfg/astromech.conf"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export HOME="$T/home" TMPDIR="$T/tmp"; mkdir -p "$HOME" "$TMPDIR"; unset XDG_RUNTIME_DIR

FAILS=0
check() { local d="$1"; shift; if "$@"; then echo "   ok   - $d"; else echo "   FAIL - $d"; FAILS=$((FAILS + 1)); fi; }
has()   { case "$2" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
lacks() { ! has "$@"; }
have()  { git -C "$1" show-ref --verify -q "refs/heads/$2"; }
gone()  { ! git -C "$1" show-ref --verify -q "refs/heads/$2"; }
OUT="" ERR="" RC=0
run() { OUT="$(bash "$AM" "$@" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; }

R="$T/code"; mkdir -p "$R"
# mk <name> — a bare origin on main, cloned, one commit, origin/HEAD set.
mk() {
    local bare="$T/remotes/$1.git" c="$R/$1"
    git init -q --bare -b main "$bare"
    git clone -q "$bare" "$c" 2>/dev/null
    git -C "$c" symbolic-ref HEAD refs/heads/main
    echo base > "$c/f"; git -C "$c" add f; git -C "$c" commit -qm base
    git -C "$c" push -q -u origin main
    git -C "$c" remote set-head origin main
}
# br <repo> <branch> [merge] — one commit on a new branch, back to main, and
# with "merge" merged into main and pushed, so origin/main holds it.
br() {
    git -C "$1" checkout -q -b "$2"
    printf '%s\n' "$2" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -qm "$2"
    git -C "$1" checkout -q main
    if [[ "${3:-}" == merge ]]; then
        git -C "$1" merge -q --no-ff -m "merge $2" "$2"; git -C "$1" push -q origin main
    fi
}

W="$T/wts"; mkdir -p "$W"     # worktrees outside the root: not walked as repos
mk r
for b in clean gone dirty untracked locked merging; do br "$R/r" "$b" merge; done
br "$R/r" open
for b in clean gone dirty untracked locked merging open; do git -C "$R/r" worktree add -q "$W/$b" "$b"; done
echo changed >> "$W/dirty/f"
echo new > "$W/untracked/new-file"
git -C "$R/r" worktree lock "$W/locked"
rm -rf "$W/gone"
gd="$(git -C "$W/merging" rev-parse --absolute-git-dir)"; git -C "$W/merging" rev-parse HEAD > "$gd/MERGE_HEAD"

# sub: a clean worktree holding a submodule - git worktree remove refuses
# those without --force, which tidy never passes.
mk s
git -C "$R/s" checkout -q -b sub
git -C "$R/s" -c protocol.file.allow=always submodule add -q "$T/remotes/r.git" lib 2>/dev/null
git -C "$R/s" commit -qm "sub"
git -C "$R/s" checkout -q main
git -C "$R/s" merge -q --no-ff -m "merge sub" sub; git -C "$R/s" push -q origin main
git -C "$R/s" -c protocol.file.allow=always submodule update -q --init 2>/dev/null
git -C "$R/s" worktree add -q "$W/sub" sub
git -C "$W/sub" -c protocol.file.allow=always submodule update -q --init 2>/dev/null

# home: a merged branch checked out in the main worktree.
mk h; br "$R/h" home merge; git -C "$R/h" checkout -q home

bash "$AM" add-root "$R" >/dev/null 2>&1
bash "$AM" mark-onboarded >/dev/null 2>&1

echo "## 1. the plan"
run tidy --dry-run
check "a clean worktree's merged branch is listed"           bash -c 'grep -qE "^ +clean +[0-9a-f]{7}" <<<"$0"' "$OUT"
check "  with its worktree, on the branch's own line"        bash -c 'grep -qE "^ +clean +[0-9a-f]{7}  \+ its worktree $1\$" <<<"$0"' "$OUT" "$W/clean"
check "  every plan line is a branch line"                   bash -c '! grep -qE "^ +\+" <<<"$0"' "$OUT"
check "a worktree whose folder is gone: listed, record only" has "+ its worktree record (folder gone: $W/gone)" "$OUT"
check "the count says how many go with a worktree"           has "3 with its worktree." "$OUT"   # clean, gone, sub
for b in dirty untracked locked merging open; do
    check "$b: not listed"                                   bash -c '! grep -qE "^ +$1 +[0-9a-f]{7}" <<<"$0"' "$OUT" "$b"
done
check "the checked-out branch is not listed"                 bash -c '! grep -qE "^ +home " <<<"$0"' "$OUT"
check "dirty: kept, and said why"                            has "$W/dirty holds merged branch dirty with uncommitted or untracked files — kept" "$ERR"
check "untracked: kept, and said why"                        has "$W/untracked holds merged branch untracked with uncommitted or untracked files — kept" "$ERR"
check "locked: kept, and said why"                           has "$W/locked holds merged branch locked but is locked — kept" "$ERR"
check "merging: kept, and said why"                          has "$W/merging holds merged branch merging with a merge in progress — kept" "$ERR"
check "an unmerged worktree is not even mentioned"           lacks "$W/open" "$ERR"
check "a dry run removes nothing"                            test -d "$W/clean"

echo "## 2. status shows the same"
run status
check "status lists the branch with its worktree"            has "+ worktree $W/clean" "$OUT"
check "  and the pruned record"                              has "+ worktree record (folder gone)" "$OUT"

echo "## 3. tidy --yes"
run tidy --yes
check "the clean worktree is removed"                        test ! -d "$W/clean"
check "  and its branch deleted"                             gone "$R/r" clean
check "  in one line, with the sha to get it back"           bash -c 'grep -qE "deleted clean \(was [0-9a-f]{7}\) and its worktree" <<<"$0"' "$ERR"
check "the gone worktree's record is pruned"                 bash -c '! git -C "$0" worktree list | grep -q "/wts/gone"' "$R/r"
check "  and its branch deleted"                             gone "$R/r" gone
for b in dirty untracked locked merging; do
    check "$b: worktree and branch kept"                     bash -c '[ -d "$0" ] && git -C "$1" show-ref --verify -q "refs/heads/$2"' "$W/$b" "$R/r" "$b"
done
check "the dirty worktree's change is still there"           grep -q changed "$W/dirty/f"
check "the untracked file is still there"                    test -f "$W/untracked/new-file"
check "the unmerged worktree and branch are untouched"       bash -c '[ -d "$0" ] && git -C "$1" show-ref --verify -q refs/heads/open' "$W/open" "$R/r"
check "the checked-out branch is untouched"                  have "$R/h" home

echo "## 4. git's refusal is reported, never forced"
check "the submodule worktree was planned"                   has "+ its worktree $W/sub" "$OUT"
check "git refused it: REFUSED, with the command"            has "REFUSED  " "$ERR"
check "  naming the worktree"                                bash -c 'grep -q "worktree .*/wts/sub (holds sub, [0-9a-f]\{7\}) not removed" <<<"$0"' "$ERR"
check "  the worktree is kept"                               test -d "$W/sub"
check "  and its branch with it"                             have "$R/s" sub
check "  and the run exits non-zero"                         test "$RC" -ne 0

echo "## 5. maintain --tidy does the same"
br "$R/r" later merge; git -C "$R/r" worktree add -q "$W/later" later
run maintain --repo "$R/r" --tidy --yes
check "maintain --tidy removes a clean merged worktree"      test ! -d "$W/later"
check "  and its branch"                                     gone "$R/r" later

echo
if (( FAILS )); then echo "${FAILS} check(s) failed"; exit 1; fi
echo "all checks passed"
