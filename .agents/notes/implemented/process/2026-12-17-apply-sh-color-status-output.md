# Agent Note: apply.sh 的状态列对齐与上色

Status: implemented

## Problem

`kubectl apply` 的输出（dry-run 预演与真实 apply 两个阶段都是）每个对象一行：资源名加一个状态词。资源名长短不一，状态列因此参差不齐；而且全是终端默认的白色，`unchanged` 与 `configured` 要逐词阅读才能分辨。资源一多（faary 有二十多个对象），一眼看不出哪些对象真的被改动，「先预演、再确认」的流程失去重点。

## Decision

四个 `namespaces/<ns>/apply.sh` 各自加入两个相同的函数（脚本按单元自包含是既有约定，见「曾考虑的替代方案」）：

- `format_apply_output`：从 stdin 读 kubectl apply 的输出，先取最长资源名，把所有资源名补齐到同一宽度，状态列因此对齐；再按状态词上色——`unchanged` 绿色、`configured` / `replaced` 红色、`created` 黄色，其余行（空行、意外输出、不认识的状态词）原样透传、不上色，也不输出多余的 ANSI 码。预演输出末尾的 `(server dry run)` 后缀原样保留。
- `run_kubectl_apply`：把 `kubectl apply`（参数原样传入）的 stdout 捕获到变量、经 `format_apply_output` 处理后打印；stderr 不捕获，错误照常直接进终端；失败时返回原退出码，`set -e` 照常退出。对齐需要先知道最长资源名，所以 stdout 缓冲到命令结束，不能流式。

dry-run 预演与真实 apply 两个调用点都改走 `run_kubectl_apply`，两个阶段同一套对齐与上色。上色只在 stdout 是终端（`[ -t 1 ]`）且未设置 `NO_COLOR` 时启用；管道进文件或 CI 时只对齐、不带 ANSI 码，下游按空白切分的解析不受影响。

## Alternatives considered

**抽一个公共脚本供四个 `apply.sh` source。** 否决：本仓库的约定是每个单元的 `apply.sh` 自包含、可整目录复制（README「新增命名空间」一节明确目录里的 `apply.sh` 不用改、只需按新单元补 `prune_allowlist`）；引入共享 source 会改变脚本的分发形态，复制单元目录时会带上隐藏依赖。两个函数在四份脚本里重复的代价可以接受。

**改用 `kubectl -o json` 或 `kubectl diff` 自行渲染状态。** 否决：过重，且会丢掉 kubectl 自身的输出格式与告警信息；`kubectl diff` 的语义也不同（列出所有可 diff 的对象，而不是 apply 的结果）。

**只给 dry-run 上色，真实 apply 阶段保持原样。** 否决：两个阶段都需要快速分辨改动；且两阶段走同一函数，拆开反而增加分叉。

## Consequences

- 收益：状态列对齐，改动对象按颜色一眼可辨（绿=没动、红=被改、黄=新建），预演与确认更有重点。
- 代价：stdout 缓冲到 kubectl 结束才打印——每个单元最多几十个资源、apply 秒级完成，感知不到；stderr 与缓冲的 stdout 顺序可能交错（错误先于格式化输出出现）。
- 函数体在四份 `apply.sh` 中重复，日后改上色规则要四处同步。
- 若 shell 环境带有 `NO_COLOR=1`，即使在终端里也会退化为只对齐不上色；这是 `NO_COLOR` 约定的预期行为。

## Related

- [list-prune note](2026-11-30-apply-sh-list-prune.md) 与 [context note](2026-12-02-apply-sh-context-option.md)：apply.sh 其它特性的决策；本次改动不涉及它们的行为。

