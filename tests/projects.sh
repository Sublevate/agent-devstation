#!/usr/bin/env bash
# Exercise the installed CLI in an isolated home, including offline GitHub shorthand.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home"
root="$HOME/workspaces"
mkdir -p "$root/empty" "$root/notes"
cd "$work"
touch "$root/notes/keep"
echo 'gitdir: /nonexistent' > "$root/notes/.git"
mkdir -p "$root/broken/.git"
devstation help repos | grep -F 'List checkout names'
devstation repos | grep -F 'No repositories yet'
test -z "$(devstation repos --paths)"

git init -q "$work/source"
git -C "$work/source" -c user.email=test@example.org -c user.name=Example commit --allow-empty -qm initial
git clone -q --bare "$work/source" "$work/sample.git"
git config --global "url.file://$work/.insteadOf" https://github.com/example/
test "$(devstation repos clone example/sample)" = "$root/sample"
test "$(devstation projects clone "$work/sample.git" 'Second project')" = "$root/Second project"
test "$(git -C "$root/sample" rev-parse HEAD)" = "$(git -C "$root/Second project" rev-parse HEAD)"
git clone -q "$work/sample.git" "$root/team/sample"
git init -q "$root/node_modules/ignored"
git -C "$root/sample" worktree add -q -b feature "$root/.worktrees/sample/feature"
ln -s "$work/source" "$root/linked"

listing=$(devstation repos)
test "$listing" = "$(devstation projects)"
test "$listing" = "$(devstation repos list)"
test "$(devstation repos --paths)" = "$(devstation repos list --paths)"
test "$(printf '%s\n' "$listing" | wc -l)" = 5
for name in sample 'Second project' team/sample .worktrees/sample/feature; do
  printf '%s\n' "$listing" | grep -Fx "$(printf '%-25s  %s' "$name" "$root/$name")"
  devstation repos --paths | grep -Fx "$root/$name"
  test "$(devstation repos path "$name")" = "$root/$name"
  test "$(devstation repos open "$name" pwd)" = "$root/$name"
  devstation checkpoint "$name" "Working on $name"
done
for name in sample 'Second project' team/sample .worktrees/sample/feature; do
  devstation resume "$name" | jq -e --arg name "$name" '.project == $name and .summary == ("Working on " + $name)' >/dev/null
done
test "$(devstation projects open 'Second project' bash -c 'echo "$PWD"')" = "$root/Second project"
test "$(devstation repos open sample bash -c 'echo "$1"' test --help)" = --help

reject() {
  if devstation repos "$@" 2>/dev/null; then
    echo "Unexpected success: $*" >&2
    exit 1
  fi
}
reject clone "$work/sample.git" ../escape
reject clone "$work/sample.git" "$work/escape"
reject clone "$work/sample.git" empty
reject clone "$work/sample.git" notes
reject clone "$work/sample.git" sample
reject clone "$work/missing.git" failed
reject path missing
reject path notes
reject open linked pwd
reject open ../source pwd
test ! -e "$root/failed"
test ! -e "$root/empty/.git"
test -f "$root/notes/keep"

# Two projects can share both the checkout basename and the new branch name.
git clone -q "$work/sample.git" "$root/another team/sample"
for name in sample team/sample 'another team/sample'; do
  devstation worktree "$root/$name" fix/rollout
  target=".worktrees/$name/fix/rollout"
  test "$(devstation projects path "$target")" = "$root/$target"
  test "$(git -C "$root/$target" branch --show-current)" = fix/rollout
done
