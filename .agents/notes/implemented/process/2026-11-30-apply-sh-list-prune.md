# Agent Note: apply.sh 不再自动 prune，改为 --list-prune 只列候选

Status: implemented

## Problem

`namespaces/<ns>/apply.sh` 原先把集群强制同步成与配置一致：`kubectl apply --prune -l managed-by=<ns> --prune-allowlist=...`，把“配置里已经没有、但集群里仍带标签”的对象直接删掉。这有两类问题：

- 线上单元（`faary`、`cloudflare`）里存在不由本仓库创建、或与集群外资源强绑定的对象，自动删除的代价不可逆；
- kubectl 的 `--prune` 仍是 alpha，实际行为受默认 allowlist、`-n` 与 `--all` 影响。2026-11-30 在本地 OrbStack 验证其行为时，一条 `kubectl apply --prune --all` 误删了本地 `development`、`faary` 两个命名空间——`development` 的 PostgreSQL/Valkey/Temporal 数据随 PV 一起消失，无法恢复。

需要保留“知道哪些对象已经不在配置里”的能力，但不能让脚本自动删除任何东西。

## Decision

1. `apply.sh` 只执行 `kubectl apply -k ... -n <ns>`，不带 `--prune`；脚本里不再有任何删除路径。
2. 新增 `--list-prune`：只读列出候选——集群里带 `managed-by=<ns>` 标签、类型属于脚本里的 `prune_allowlist`、且不在本次 `kubectl kustomize` 渲染结果里的对象。输出后由人确认，再手工 `kubectl delete`。
3. `--` 透传参数里出现 `--prune` / `--prune-allowlist` 时直接拒绝，避免绕过。
4. `prune_allowlist` 保留，但语义变成“`--list-prune` 检查哪些类型”；漏列只少报候选，不会误删。
5. 默认流程仍是“server dry-run 预演 → 确认 → apply”，`--dry-run` 只预演。

## Verification

2026-11-30：

- 在临时单元 + 临时命名空间里放一个带 `managed-by` 标签的 Service（不在渲染结果中），`apply.sh --list-prune` 输出 `service/stale` 并以 0 退出，对象仍在；
- 三个 `apply.sh` 通过 `bash -n`，`--help`、`--list-prune` 输出正常；
- 默认应用/预演命令不再包含 `--prune`；透传 `-- --prune` 被拒绝。

## Alternatives considered

**保留原行为，只把 `--prune` 放到 `--yes` 之后**——仍存在自动删除路径，一旦被脚本化就回到原点，否决。

**默认关闭 prune，需要时再加 `--prune` 开关**——删除仍可被一次误操作触发，且需求是“不要自动清除，只把要清除的资源列出来”，否决。

**用 `kubectl diff -k` 代替**——diff 只比较已声明的对象，发现不了“从配置里删掉”的对象，覆盖不了需求。

**复用 kubectl `--prune --dry-run=server` 生成候选**——kubectl 1.32 下该组合报 `no objects passed to apply`，`--prune` 与 `--dry-run` 不兼容；改为自行比较标签集合与渲染结果。

## Consequences

- 集群里“配置已删除”的对象会一直留着，直到有人跑 `--list-prune` 并按输出手工删除；漂移需要定期检查。
- 删除 Namespace 候选仍是高危操作（级联清空），脚本只在输出里提示，不做任何保护性校验。
- `prune_allowlist` 继续按单元维护；新增资源类型时补一行，否则该类型不会出现在候选里。
- 手工删除仍需 `kubectl` 权限，删除动作从此完全由人执行，可审计。
