# Agent Note: apply.sh 的 apply 输出逐行上色

Status: implemented

## Problem

`kubectl apply` 的输出（dry-run 预演与真实 apply 两个阶段都是）每个对象一行：资源名加一个状态词，全是终端默认的白色，`unchanged` 与 `configured` 要逐词阅读才能分辨。资源一多（faary 有二十多个对象），一眼看不出哪些对象真的被改动，「先预演、再确认」的流程失去重点。

## Decision

四个 `namespaces/<ns>/apply.sh` 各自加入两个相同的函数（脚本按单元自包含是既有约定，见「曾考虑的替代方案」）：

- `format_apply_output`：从 stdin 读 kubectl apply 的输出，逐行着色——`unchanged` 绿色、`configured` / `replaced` 红色、`created` 黄色；其它行（空行、意外输出、不认识的状态词）原样透传、不上色，也不输出多余的 ANSI 码。预演输出末尾的 `(server dry run)` 后缀原样保留。每行处理完立即 `fflush()`，不缓冲，输出实时逐行出现。
- `run_kubectl_apply`：`kubectl apply`（参数原样传入）的 stdout 直接管道给 `format_apply_output`；stderr 不捕获，错误照常直接进终端；`pipefail` 下 kubectl 失败时脚本照常由 `set -e` 退出。

dry-run 预演与真实 apply 两个调用点都走 `run_kubectl_apply`，两个阶段同一套上色。上色只在 stdout 是终端（`[ -t 1 ]`）且未设置 `NO_COLOR` 时启用；管道进文件或 CI 时没有 ANSI 码，输出与 kubectl 原生输出逐字节一致，下游解析不受影响。

## Alternatives considered

**对齐资源名、输出缓冲到命令结束再打印。**（初版实现，随后放弃。）对齐需要先知道最长资源名，只能把全部输出缓冲到 kubectl 命令结束才打印；apply 运行期间输出一片空白、结束后才一次涌出，丢掉实时反馈。实时性比状态列整齐更重要，故放弃对齐、改流式逐行上色。

**抽一个公共脚本供四个 `apply.sh` source。** 否决：本仓库的约定是每个单元的 `apply.sh` 自包含、可整目录复制（README「新增命名空间」一节明确目录里的 `apply.sh` 不用改、只需按新单元补 `prune_allowlist`）；引入共享 source 会改变脚本的分发形态，复制单元目录时会带上隐藏依赖。两个函数在四份脚本里重复的代价可以接受。

**改用 `kubectl -o json` 或 `kubectl diff` 自行渲染状态。** 否决：过重，且会丢掉 kubectl 自身的输出格式与告警信息；`kubectl diff` 的语义也不同（列出所有可 diff 的对象，而不是 apply 的结果）。

**只给 dry-run 上色，真实 apply 阶段保持原样。** 否决：两个阶段都需要快速分辨改动；且两阶段走同一函数，拆开反而增加分叉。

## Consequences

- 收益：改动对象按颜色一眼可辨（绿=没动、红=被改、黄=新建），输出实时逐行显示，预演与确认更有重点。
- 代价：状态列不对齐（kubectl 原生输出的资源名长短本来就不一，见「曾考虑的替代方案」）。
- 函数体在四份 `apply.sh` 中重复，日后改上色规则要四处同步。
- 若 shell 环境带有 `NO_COLOR=1`，即使在终端里也会退化为不上色（输出仍与 kubectl 原生一致）；这是 `NO_COLOR` 约定的预期行为。

## Related

- [list-prune note](2026-11-30-apply-sh-list-prune.md) 与 [context note](2026-12-02-apply-sh-context-option.md)：apply.sh 其它特性的决策；本次改动不涉及它们的行为。
