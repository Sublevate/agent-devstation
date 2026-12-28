#!/usr/bin/env bash
# Select one stable release per project for both Linux architectures.
set -euo pipefail

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
  local headers=()
  if [[ $1 == https://api.github.com/* && -n ${GH_TOKEN:-} ]]; then
    headers=(-H "Authorization: Bearer $GH_TOKEN")
  fi
  curl -fsSL --connect-timeout 15 --max-time 60 --retry 3 "${headers[@]}" "$1" -o "$2"
}

for project in kubectl helm/helm argoproj/argo-cd siderolabs/talos mikefarah/yq ahmetb/kubectx kubernetes-sigs/kustomize; do
  echo "Resolving $project" >&2
  if [[ "$project" == kubectl ]]; then
    fetch https://dl.k8s.io/release/stable.txt "$work/stable"
    tag=$(<"$work/stable")
  else
    fetch "https://api.github.com/repos/$project/releases/latest" "$work/release"
    tag=$(jq -er 'select(.draft == false and .prerelease == false) | .tag_name' "$work/release")
  fi
  version=$tag
  if [[ "$project" == kubernetes-sigs/kustomize ]]; then
    [[ "$tag" == kustomize/v* ]] || { echo "Unexpected kustomize tag: $tag" >&2; exit 1; }
    version=${tag#kustomize/}
  fi
  [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Unexpected release tag: $tag" >&2; exit 1; }

  case "$project" in
    kubectl) tools=(kubectl) ;;
    helm/helm) tools=(helm) ;;
    argoproj/argo-cd) tools=(argocd) ;;
    siderolabs/talos) tools=(talosctl) ;;
    mikefarah/yq) tools=(yq) ;;
    ahmetb/kubectx) tools=(kubectx kubens) ;;
    kubernetes-sigs/kustomize) tools=(kustomize) ;;
  esac

  for tool in "${tools[@]}"; do
    for arch in amd64 arm64; do
      member=-
      case "$tool" in
        kubectl)
          url="https://dl.k8s.io/release/$version/bin/linux/$arch/kubectl"
          fetch "$url.sha256" "$work/checksum"
          sha=$(<"$work/checksum") ;;
        helm)
          url="https://get.helm.sh/helm-$version-linux-$arch.tar.gz"
          member="linux-$arch/helm"
          fetch "$url.sha256sum" "$work/checksum"
          sha=$(awk -v file="${url##*/}" '$2 == file {print $1}' "$work/checksum") ;;
        *)
          case "$tool" in
            argocd|talosctl) asset="$tool-linux-$arch" ;;
            yq) asset="yq_linux_$arch" ;;
            kubectx|kubens|kustomize)
              cpu=$arch
              if [[ "$tool" != kustomize && "$arch" == amd64 ]]; then cpu=x86_64; fi
              asset="${tool}_${version}_linux_${cpu}.tar.gz"
              member=$tool ;;
          esac
          url="https://github.com/$project/releases/download/$tag/$asset"
          sha=$(jq -r --arg name "$asset" '.assets[] | select(.name == $name) |
            .digest // "" | select(startswith("sha256:")) | ltrimstr("sha256:")' "$work/release") ;;
      esac
      [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { echo "Missing or invalid SHA-256 for $url" >&2; exit 1; }
      printf '%s %s %s %s %s %s\n' "$arch" "$tool" "${version#v}" "$sha" "$url" "$member" >> "$work/tools"
    done
  done
done
cat "$work/tools"
