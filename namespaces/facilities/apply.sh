#!/usr/bin/env bash
# 应用本命名空间单元（本脚本所在目录）：
#   kubectl apply -k <本目录> -n <ns>
#
# 默认只 apply，不删除任何对象：不再使用 kubectl 的 --prune。--prune 会把
# “配置里已经没有、但集群里仍带 managed-by=<ns> 标签”的对象直接删掉，对线上
# 资源、以及手工在集群里创建的资源都过于激进。
#
# 需要确认“哪些对象已经不在配置里”时用 --list-prune：只列出候选（按
# managed-by=<ns> 标签与脚本里的 prune_allowlist 圈定类型），不应用、不删除；
# 删不删、删哪个由人确认后手工 kubectl delete。
#
# 默认先跑一次 server dry-run 预演（只读），确认后才真正 apply。
#
# 注意：本单元不是 development 单元（它是开发期工具，但独立于本地开发环境），
# 按「非 development 不自动 apply」的规则不要在自动流程里执行——
# 见 .agents/notes/implemented/process/2026-11-29-no-auto-apply-non-development.md。

set -euo pipefail

usage() {
  cat <<'EOF'
用法: ./namespaces/<ns>/apply.sh [选项] [-- <额外的 kubectl apply 参数>]

应用本目录的 Kustomization 到命名空间 <ns>（由脚本所在目录决定）。脚本只做
apply，不删除任何对象。

选项:
  -y, --yes       不做确认，直接应用（脚本 / CI 用）
      --dry-run   只做 server dry-run 预演，不修改任何对象
      --context <name>
                  指定 kubectl context；预演、apply 与 --list-prune 的集群
                  访问都用它。默认用 kubectl 当前 context
      --list-prune
                  只列出「不在本次渲染结果里、但集群里仍带 managed-by=<ns>
                  标签」的对象（类型限于脚本里的 prune_allowlist），不应用、
                  不删除
  -h, --help      显示本帮助

示例:
  ./namespaces/facilities/apply.sh
  ./namespaces/facilities/apply.sh --dry-run
  ./namespaces/facilities/apply.sh --context orbstack --dry-run
  ./namespaces/facilities/apply.sh --list-prune
  ./namespaces/facilities/apply.sh --yes -- --force-conflicts
EOF
}

die() {
  printf '%s: %s\n' "${0##*/}" "$*" >&2
  exit 1
}

# 访问集群的 kubectl 统一走这里：--list-prune 的 get 与 apply 必须落在同一个
# context 上，否则会从 A 集群读候选、往 B 集群写配置。kustomize 渲染是纯本地
# 操作，不经过这个函数。
kubectl_cluster() {
  if [ -n "$kube_context" ]; then
    kubectl --context "$kube_context" "$@"
  else
    kubectl "$@"
  fi
}

# 是否给 apply 输出上色：仅当 stdout 是终端、且没有设置 NO_COLOR 时。
# 管道进文件或 CI 时只对齐、不上色，下游解析不会看到 ANSI 码。
color_apply=0
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  color_apply=1
fi

# 给 kubectl apply 的输出对齐并上色（dry-run 预演与真实 apply 共用）：
# 资源名补齐到同一宽度，状态列因此对齐、改动一眼可见；状态颜色：
# unchanged 绿色、configured / replaced 红色、created 黄色。
# 其它行（空行、意外输出）原样透传，不上色。
format_apply_output() {
  awk -v color="$color_apply" '
    BEGIN {
      if (color == "1") {
        green = "\033[32m"; red = "\033[31m"; yellow = "\033[33m"; reset = "\033[0m"
      } else {
        green = red = yellow = reset = ""
      }
    }
    {
      lines[NR] = $0
      nf[NR] = NF
      names[NR] = $1
      status[NR] = $2
      if (NF >= 2 && length($1) > width) width = length($1)
    }
    END {
      for (i = 1; i <= NR; i++) {
        if (nf[i] < 2) { print lines[i]; continue }
        tail = lines[i]
        sub(/^[^[:space:]]+[[:space:]]+/, "", tail) # 去掉资源名与其后的空白
        sub(/^[^[:space:]]+/, "", tail)             # 去掉状态词
        c = ""
        if (status[i] == "unchanged") c = green
        else if (status[i] == "configured" || status[i] == "replaced") c = red
        else if (status[i] == "created") c = yellow
        pad = ""
        n = length(names[i])
        while (n < width) { pad = pad " "; n++ }
        printf "%s%s ", names[i], pad
        if (c != "") printf "%s%s%s", c, status[i], reset
        else printf "%s", status[i]
        print tail
      }
    }
  '
}

# 跑 kubectl apply（参数原样传入），stdout 经 format_apply_output 对齐上色后
# 再打印；对齐需要先知道最长资源名，所以输出缓冲到命令结束。stderr 不捕获，
# 错误照常直接进终端；失败时返回原退出码，由 set -e 照常退出。
run_kubectl_apply() {
  local rc=0
  local out
  out=$(kubectl_cluster "${kubectl_args[@]}" "$@") || rc=$?
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | format_apply_output
  fi
  return "$rc"
}

# 列出回收候选：带 managed-by 标签、类型在 prune_allowlist 内、但不在本次
# kustomize 渲染结果里的对象。只读，不删除。
list_prune_candidates() {
  local kind_list=""
  local kind
  local resource

  # 本次渲染结果里的对象名（kubectl -o name 格式，如 deployment.apps/foo）。
  if [ -n "$(kubectl kustomize "$unit_dir")" ]; then
    kubectl kustomize "$unit_dir" |
      kubectl create --dry-run=client -f - -o name >"$list_prune_tmpdir/rendered"
  else
    : >"$list_prune_tmpdir/rendered"
  fi

  # 集群里带标签、类型在 allowlist 内的对象。Namespace 是集群级，-n 对它无效。
  for resource in "${prune_allowlist[@]}"; do
    kind="${resource##*/}"
    kind_list="${kind_list:+$kind_list,}$kind"
  done
  # 多个类型必须用逗号合成一个参数；分开传会被 kubectl 当成“类型 + 名字”。
  kubectl_cluster get "$kind_list" -n "$ns" -l "$selector" -o name >"$list_prune_tmpdir/existing"

  LC_ALL=C sort -u "$list_prune_tmpdir/rendered" -o "$list_prune_tmpdir/rendered"
  LC_ALL=C sort -u "$list_prune_tmpdir/existing" -o "$list_prune_tmpdir/existing"
  comm -13 "$list_prune_tmpdir/rendered" "$list_prune_tmpdir/existing" >"$list_prune_tmpdir/candidates"

  printf '\n== 回收候选（仅列出，不删除）==\n'
  printf '条件: 带 %s 标签、类型在 prune_allowlist 内、且不在本次渲染结果中。\n\n' "$selector"
  if [ ! -s "$list_prune_tmpdir/candidates" ]; then
    printf '没有候选。\n'
    return 0
  fi
  sed 's/^/  /' "$list_prune_tmpdir/candidates"
  printf '\n以上对象本脚本不会删除。确认不再需要后手工删除，例如：\n'
  printf '  kubectl%s -n %s delete <上面列出的对象>\n' \
    "${kube_context:+ --context $kube_context}" "$ns"
  printf '（Namespace 是集群级对象，删除时去掉 -n。）\n'
}

assume_yes=false
preview_only=false
list_prune=false
kube_context="" # --context 的值；空 = 用 kubectl 当前 context
extra=()

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -y|--yes)
      assume_yes=true
      shift
      ;;
    --dry-run)
      preview_only=true
      shift
      ;;
    --context)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        printf '%s: --context 需要一个 context 名\n' "${0##*/}" >&2
        usage >&2
        exit 2
      fi
      kube_context=$2
      shift 2
      ;;
    --context=*)
      kube_context=${1#*=}
      if [ -z "$kube_context" ]; then
        printf '%s: --context 需要一个 context 名\n' "${0##*/}" >&2
        usage >&2
        exit 2
      fi
      shift
      ;;
    --list-prune)
      list_prune=true
      shift
      ;;
    --)
      shift
      extra=("$@")
      break
      ;;
    -*)
      printf '%s: 未知选项 %s\n' "${0##*/}" "$1" >&2
      usage >&2
      exit 2
      ;;
    *)
      printf '%s: 不接受位置参数，命名空间由脚本所在目录决定: %s\n' "${0##*/}" "$1" >&2
      exit 2
      ;;
  esac
done

command -v kubectl >/dev/null 2>&1 || die "找不到 kubectl"

# 命名空间名 = 本脚本所在目录名，路径与 -n 都由此推出，不提供覆盖入口。
unit_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ns=$(basename -- "$unit_dir")

case "$ns" in
  *[!a-z0-9-]* | -* | *-) die "目录名不是合法的命名空间名: $ns" ;;
esac

[ -f "$unit_dir/kustomization.yaml" ] ||
  die "$ns 目录里没有 kustomization.yaml"

# 目录名、标签值必须一致，否则 -l managed-by=<ns> 匹配不到本目录的对象。
label_value=$(sed -n 's/^[[:space:]]*managed-by:[[:space:]]*\([^[:space:]#]*\).*$/\1/p' \
  "$unit_dir/kustomization.yaml" | head -n1)
[ -n "$label_value" ] ||
  die "$ns/kustomization.yaml 里没有 labels 转换器声明的 managed-by 标签"
[ "$label_value" = "$ns" ] ||
  die "managed-by 值是 $label_value，与目录名 $ns 不一致：--list-prune 会匹配不到本目录的对象"

# --list-prune 检查的类型：本单元可能声明过的类型。
# 它只影响 --list-prune 能报出哪些类型，漏列只会少报候选，不会删除任何东西。
# 新增资源类型时记得补一行。
# 当前目录声明了 Namespace、两个 Deployment、一个 StatefulSet 与四个 Service。
# StatefulSet stateful-valkey 的 PVC 由 volumeClaimTemplates 动态创建、不带
# managed-by 标签，故意不进 allowlist：删除 StatefulSet 不删数据，回收候选里
# 也不该出现它。NetworkPolicy 已不再是本单元的清单对象，类型仍保留在 allowlist
# 里，是为了让 --list-prune 能列出集群里残留的旧策略，供人确认后手工删除。
prune_allowlist=(
  core/v1/Namespace
  core/v1/Service
  apps/v1/Deployment
  apps/v1/StatefulSet
  networking.k8s.io/v1/NetworkPolicy
)

printf '命名空间:   %s\n' "$ns"
printf '目录:       %s\n' "$unit_dir"
if [ -n "$kube_context" ]; then
  # 只做客户端校验：名字写错时在预演之前失败，而不是让 --list-prune 和
  # apply 各自报错；get-contexts 只读 kubeconfig，不连集群。
  kubectl config get-contexts "$kube_context" -o name >/dev/null 2>&1 ||
    die "kubectl 里没有 context: $kube_context（用 kubectl config get-contexts 查看可用的 context）"
  printf '集群上下文: %s（--context 指定）\n' "$kube_context"
else
  current_context=$(kubectl config current-context 2>/dev/null || true)
  printf '集群上下文: %s\n' "${current_context:-<未设置，由 kubectl 默认规则决定>}"
fi
printf '提示:       本单元不是 development 单元，只能由人确认后应用（非 development 不自动 apply）。\n'

selector="managed-by=$ns"

if [ "$list_prune" = true ]; then
  list_prune_tmpdir=$(mktemp -d)
  trap 'rm -rf "$list_prune_tmpdir"' EXIT
  list_prune_candidates
  exit 0
fi

kubectl_args=(apply -k "$unit_dir" --namespace "$ns")
if [ ${#extra[@]} -gt 0 ]; then
  for arg in "${extra[@]}"; do
    case "$arg" in
      --prune|--prune=*|--prune-allowlist|--prune-allowlist=*)
        die "本脚本不再执行 --prune；要看回收候选请用 --list-prune"
        ;;
      --context|--context=*)
        die "--context 是脚本自己的选项，请写在 -- 之前：--context <name>"
        ;;
    esac
  done
  kubectl_args+=("${extra[@]}")
fi

printf '\n== 预演 (server dry-run) ==\n'
printf 'kubectl apply -k %s -n %s%s --dry-run=server\n\n' \
  "$unit_dir" "$ns" "${kube_context:+ --context $kube_context}"
run_kubectl_apply --dry-run=server

if [ "$preview_only" = true ]; then
  printf '\n仅预演，未修改任何对象。\n'
  exit 0
fi

if [ "$assume_yes" != true ]; then
  printf '\n确认应用上面的改动? [y/N] '
  if ! read -r reply; then
    printf '\n已取消。\n'
    exit 1
  fi
  case "$reply" in
    y | Y | yes | YES) ;;
    *)
      printf '已取消。\n'
      exit 1
      ;;
  esac
fi

printf '\n== 应用 ==\n'
run_kubectl_apply
