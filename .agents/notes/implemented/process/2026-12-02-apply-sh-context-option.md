# Agent Note: apply.sh 增加 --context 选项

Status: implemented

## Problem

`namespaces/<ns>/apply.sh` 原来只认 kubectl 的当前 context。同一份 kubeconfig 里同时有本地集群（例如 OrbStack）和线上集群时，切换只能靠 `kubectl config use-context`（全局，会影响同一台机器上的其他终端与工具）或按次把 `KUBECONFIG` 指向不同文件。前者容易忘记切回，后者要求人为维护多份 kubeconfig。

更关键的是，一次 `apply.sh` 调用里，“`--list-prune` 读候选”和“真正 apply”是两个独立的 kubectl 调用。任何让它们落到不同集群的错配，都会让候选列表失去意义——最坏的情况是从本地集群读到“没有候选”，却把配置写进线上集群。

需要一种**单次调用内**显式选择 context 的方式，并保证脚本里所有访问集群的 kubectl 调用都使用同一个 context。

## Decision

- 四个 `namespaces/<ns>/apply.sh` 都支持 `--context <name>`，也接受 `--context=<name>`。缺值或空值按用法错误处理：打印 usage，退出码 2。
- 不指定时行为不变：仍由 kubectl 的默认规则决定 context（当前 context、`KUBECONFIG` 等），头部照旧打印当前 context。
- 指定时先做**客户端**校验：`kubectl config get-contexts <name> -o name`（只读 kubeconfig，不连集群）；名字不存在就在预演之前以退出码 1 结束，错误信息提示用 `kubectl config get-contexts` 查看可用 context。
- 脚本内新增 `kubectl_cluster()` 包装函数：apply、server dry-run、`--list-prune` 里的 `kubectl get` 都经过它，由它决定是否加 `--context <name>`。`kubectl kustomize` 与 `kubectl create --dry-run=client` 是纯本地渲染，不经过该函数。
- 头部显示 `集群上下文: <name>（--context 指定）`；预演打印的命令行，以及 `--list-prune` 结尾的手工删除示例，都带上 `--context <name>`，避免人拿候选列表去另一个集群里删。
- `--` 之后的透传参数里出现 `--context` 会被拒绝（与 `--prune` 的处理一致），要求写在 `--` 之前；否则只有 apply 带上它，`--list-prune` 仍读默认 context。

## Verification

2026-12-02，本地 OrbStack：

- 四个脚本 `bash -n` 通过；`--help` 列出 `--context <name>` 与新示例。
- `--context`（缺值）与 `--context=`（空值）都退出码 2；`--context nope --list-prune` 在打印命名空间/目录后报“没有 context”，退出码 1。
- 用临时 kubeconfig 建了一个指向同一集群的别名 context 和一个指向 `https://127.0.0.1:1` 的不可达 context：`--context <别名> --list-prune` 正常输出；`--context <不可达> --list-prune` 在 `kubectl get` 处连接失败，`--context <不可达> --dry-run` 在预演处连接失败——两者都证明参数确实传到了访问集群的调用。
- `./namespaces/development/apply.sh --context orbstack --dry-run` 预演通过（只读，未修改对象）；`--context=orbstack --list-prune` 正常。
- `--yes -- --context orbstack` 被拒绝，并提示写在 `--` 之前。
- 未对任何非 `development` 单元执行 apply；只跑了本地 `development` 的 server dry-run 与 `--list-prune`。

## Alternatives considered

**每次调用前 `kubectl config use-context`**——修改的是全局 kubeconfig 状态，会影响同一台机器上的其他终端与工具；忘了切回就会在下一次操作里落到错误的集群，否决。

**只通过 `--` 透传 `--context` 给 `kubectl apply`**——脚本内部 `--list-prune` 的 `kubectl get` 不会带上它，候选与实际 apply 可能来自两个集群，正是要防的错配，否决。

**用不同 `KUBECONFIG` 文件按次切换**——kubectl 原生支持，也能达到目的，但要求人为维护多份文件并在每条命令前设置环境变量；`--context` 是 kubectl 的等价选择器，且能与 `KUBECONFIG` 组合，否决。

**交互式选 context（列出菜单再读输入）**——CI 与脚本场景需要非交互；`kubectl config get-contexts` 已经能列出现有 context，交互只增加代码，否决。

**按命名空间是否存在自动推断 context**——多个 context 可能有同名命名空间，推断不可靠；线上单元误判的代价不可逆，否决。

## Consequences

- 选择 context 仍是人的显式动作，脚本不判断哪个 context 是线上；非 `development` 单元“只能由人确认后 apply”的规则不变（见 [no-auto-apply note](2026-11-29-no-auto-apply-non-development.md)）。
- context 校验只检查 kubeconfig 里有这个条目，不检查集群可达；连接问题仍要到预演时才会暴露。
- 以后在 `apply.sh` 里新增任何访问集群的 kubectl 调用，都必须走 `kubectl_cluster()`，否则 `--context` 只覆盖一部分调用。
- 四个脚本仍各自维护（共享段靠复制）；这次改动同步应用到四个文件，新增单元时要一并复制。
