#!/usr/bin/env bash
set -euo pipefail

root=$HOME/workspaces
state=$HOME/.local/state/devstation
umask 077
mkdir -p "$state"
usage() {
  echo 'Run devstation --help for available commands and arguments.'
}

case ${1:-help} in
  help|-h|--help) usage; exit ;;
  worktree)
    [[ $# == 3 ]] || { usage >&2; exit 2; }
    [[ "$3" != -* && "$3" != @* ]] || exit 2
    git check-ref-format --branch "$3" >/dev/null
    repo=$(git -C "$2" rev-parse --show-toplevel)
    root=$(realpath -m "$root")
    project=${repo##*/}
    if [[ "$repo" == "$root/"* ]]; then
      project=${repo#"$root"/}
    fi
    git -C "$repo" fetch origin HEAD
    git -C "$repo" worktree add -b "$3" "$root/.worktrees/$project/$3" FETCH_HEAD
    exit ;;
  validate)
    [[ $# -ge 2 ]] || { usage >&2; exit 2; }
    shift
    helm lint "$@"
    helm template "$@" | kubectl apply --dry-run=client --validate=strict -f -
    exit ;;
  resume)
    if [[ $# == 1 ]]; then
      find "$state" -name '*.json' -type f -exec jq -r '[.updated,.project,.summary] | @tsv' {} + | sort -r
      exit
    fi ;;
  checkpoint|verify|retry) ;;
  *) usage >&2; exit 2 ;;
esac
project=${2:?Project name required}
if [[ "$project" =~ [[:cntrl:]] || ! "$project" =~ [^[:space:]] || "/$project/" =~ /(\.{1,2})?/ ]]; then
  echo 'Use a relative project name as listed by devstation projects.' >&2
  exit 2
fi
# Keep existing records and locks. Encode other checkout names as a single
# filename so nested paths, linked worktrees and spaces cannot collide.
key=$project
if [[ ! "$project" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,249}$ ]]; then
  digest=$(printf '%s' "$project" | sha256sum)
  key=".project-${digest%% *}"
fi
record=$state/$key.json
if [[ $1 == resume ]]; then jq . "$record"; exit; fi
exec 8>>"$state/$key.lock"
flock -n 8 || { echo 'Project checkpoint busy' >&2; exit 1; }
scratch=$(mktemp "$state/.checkpoint.XXXXXXXX")
trap 'rm -f -- "$scratch"' EXIT
delivery=null
save() {
  jq -n --arg name "$project" --arg summary "$1" --argjson delivery "$delivery" \
    '{updated:(now|todate),project:$name,summary:$summary,delivery:$delivery}' > "$scratch"
  mv -f "$scratch" "$record"
}
if [[ $1 == checkpoint ]]; then
  if [[ -f "$record" ]]; then delivery=$(jq -c .delivery "$record"); fi
  save "${3:?Summary required}"
  exit
fi
if [[ $1 == retry ]]; then
  delivery=$(jq -ce '.delivery | select(type=="array" and length==6)' "$record")
  mapfile -t args < <(jq -r '.[]' <<< "$delivery")
  set -- verify "$project" "${args[@]}"
fi
[[ $# == 8 ]] || { usage >&2; exit 2; }
shift 2
repo=$1 pr=$2 app=$3 namespace=$4 deployment=$5 url=$6
[[ "$repo" =~ ^[[:alnum:]_.-]+/[[:alnum:]_.-]+$ && "$pr" =~ ^[0-9]+$ ]] || exit 2
[[ "$url" =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?(/[a-zA-Z0-9_./%-]*)?$ ]] || exit 2
for name in "$app" "$namespace" "$deployment"; do
  [[ "$name" =~ ^[a-z0-9][a-z0-9.-]*$ ]] || exit 2
done
delivery=$(jq -cn '$ARGS.positional' --args "$@")
save "Waiting for PR checks"
timeout 20m gh pr checks "$pr" -R "$repo" --watch --interval 20 --fail-fast
save "Waiting for merge"
revision=$(gh pr view "$pr" -R "$repo" --json mergeCommit --jq '.mergeCommit.oid // empty')
[[ "$revision" =~ ^[a-f0-9]{40}$ ]] || { printf 'PR awaiting merge. Run devstation retry %q after merge.\n' "$project"; exit 1; }
save "Waiting for Argo CD to deploy $revision"
for attempt in {1..60}; do
  info=$(kubectl --request-timeout=10s get applications.argoproj.io "$app" -n argocd -o json)
  synced=$(jq -r '.status.sync.revision' <<< "$info")
  if jq -e '.status.sync.status=="Synced" and .status.health.status=="Healthy"' <<< "$info" >/dev/null; then
    if [[ "$synced" == "$revision" ]]; then break; fi
    if [[ "$synced" =~ ^[a-f0-9]{40}$ ]] && gh api "repos/$repo/compare/$revision...$synced" --jq .status | grep -qx ahead; then break; fi
  fi
  (( attempt < 60 )) || exit 1
  sleep 10
done
save "Checking deployment rollout"
kubectl -n "$namespace" rollout status "deployment/$deployment" --timeout=10m
save "Checking HTTPS endpoint"
curl --fail --silent --show-error --max-time 20 --retry 3 -o /dev/null -w '%{response_code}' "$url" | grep -Eq '^2[0-9]{2}$'
save "Verified $deployment at $synced"
echo "Verified $deployment at $synced"
