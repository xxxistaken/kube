# Agent Note: faary 的 RDS 凭据按服务拆分

Status: implemented

## Problem

`faary` 命名空间的 Secret `secrets` 原先只给一套应用库凭据：`rdsHost`（Aurora 集群 writer endpoint，不含端口）、`rdsFaaryPassword`、`rdsFaaryUri`（共享 `faary` 库的完整连接串）。四个业务负载（`account` / `message` / `tools` / `agent-worker-activities`）都连同一个 `faary` 库、用同一个用户：三个 Go 服务的迁移工具默认都写同名的 `schema_migrations` 表、版本号又各自从 1 开始，会互相覆盖版本记录；轮换密码要同时改所有使用方，权限也无法按服务收口。

2026-11-30 用户重做了这套凭据：每个服务一个库、一个登录用户，Secret 改为按服务提供完整的连接 URI（`agent_worker` 另外单列密码），旧的 `rdsHost` / `rdsFaaryPassword` / `rdsFaaryUri` 不再存在。清单如果继续引用旧键，Pod 会因 `secretKeyRef` 找不到键而起不来（init 容器 `CreateContainerConfigError`）。本 note 记录新的键布局与清单侧的消费方式，并合并、取代此前记录单一 `rdsFaaryUri` 键的那份 note。

## Decision

`faary` 命名空间 Secret `secrets` 的数据库键如下（值只在集群里，仓库不保存）：

| 键 | 内容 | 使用方 |
| --- | --- | --- |
| `rdsTemporalPassword` | 用户 `temporal` 的密码（对 `temporal` / `temporal_visibility` 两库有全部权限） | Temporal server |
| `rdsAgentWorkerPassword` | 用户 `agent_worker` 的密码（库 `agent_worker`） | `agent-worker-activities` 的 `DB_PASSWORD` |
| `rdsAgentWorkerUri` | 完整连接串 `postgres://agent_worker:<password>@<writer-endpoint>:5432/agent_worker` | `agent-worker-activities` 的 init 迁移（`-database`） |
| `rdsFaaryAccountUri` | 完整连接串，用户 `faary_account`、库 `faary_account` | `account` |
| `rdsFaaryMessageUri` | 完整连接串，用户 `faary_message`、库 `faary_message` | `message` |
| `rdsFaaryToolsUri` | 完整连接串，用户 `faary_tools`、库 `faary_tools` | `tools` |

清单侧的映射：

- `agent-worker-activities` 的 init 容器用 `-database $(RDS_AGENT_WORKER_URI) up`，`RDS_AGENT_WORKER_URI` 来自 `rdsAgentWorkerUri`；主容器的 `DB_*` 保持应用原有的变量名：`DB_USER=agent_worker`、`DB_NAME=agent_worker`、`DB_PASSWORD` 来自 `rdsAgentWorkerPassword`（`DB_SSL_MODE` 已于 2026-12-01 从主容器移除，不再显式指定）。
- **`DB_HOST` 用明文 writer endpoint**：新 Secret 没有单独的 host 键，而 `xxxistaken-agent` 的 DB 配置仍读 `DB_HOST` / `DB_*`，所以把与 Temporal values 相同的集群 writer endpoint `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com` 写进清单（endpoint 早已按用户要求明文入库，见 [faary Temporal note](2026-11-29-add-faary-temporal.md)）。
- `account` / `message` / `tools` 的 init 容器与主容器都只注入 `DATABASE_URL`，分别引用 `rdsFaaryAccountUri` / `rdsFaaryMessageUri` / `rdsFaaryToolsUri`；变量名由应用决定，这里只约定键名与来源。
- Temporal 继续用 `rdsTemporalPassword`，values 不变。
- 归属：Secret 仍由人在集群侧创建与维护，本仓库不创建、不回收它，`apply.sh` 与 `--list-prune` 都不碰它。
- 此前曾否决“每个应用各存一个自己的 URI 键”（理由：应用之间连同一个库、多副本时容易漂移）；按服务拆库后这条理由不再成立，现在正是按服务给键。

约束（沿用此前 URI 键的约定）：

- 每条 URI 的 host 必须是**集群 writer endpoint**（`prod-1.cluster-…`），不能是实例 endpoint（`prod-1-instance-1.…`）：实例 endpoint 在故障切换后会变成 reader，写入失败。
- 密码里的 `@`、`:`、`/`、`#`、`?` 等字符必须按 URL 规则百分号编码；`rdsAgentWorkerPassword` 是原始密码，`rdsAgentWorkerUri` 里那份必须是编码后的形式。
- `rdsAgentWorkerUri` 内嵌的密码与 `rdsAgentWorkerPassword` 是同一密码的两种表示，轮换时必须一起更新；四个业务 URI 各自独立轮换。
- Secret 的值不能带结尾换行（`echo | base64` 会带上），用 `printf` / `kubectl create secret --from-literal` 写入；环境变量不热更新，改完要重启（或滚动更新）消费它的工作负载。
- URI 与密码都只存在 Secret 里：不要复制进仓库、文档、日志或 Issue；本仓库只记录键名与形状。

## Alternatives considered

- **保留单一 `rdsFaaryUri` 与共享 `faary` 库**——键最少，但三个服务的迁移共用 `schema_migrations`、权限无法按服务收口；用户已按服务拆库拆用户，保留旧键会与集群里的 Secret 不一致。落选。
- **保留 `rdsHost` 供 `DB_HOST` 使用**——`agent-worker-activities` 就不必在清单里写 host，但用户重做后的 Secret 已没有这个键；为一个变量再加一个键，不如把 endpoint 明文写进清单（与 Temporal values 同一做法）。落选。
- **把 `agent-worker-activities` 也改成只读一条 URI**——能直接复用 `rdsAgentWorkerUri`，但应用侧读的是 `DB_HOST` / `DB_USER` / `DB_PASSWORD` / `DB_NAME`，改变量名属于应用配置变更，不在本仓库范围。落选。
- **继续让每个容器用拆开的 host / 密码拼串**——拼装逻辑散布在多个 Deployment 与语言里，编码、端口、库名全靠人记；换 endpoint 或轮换密码要改多处。落选（这也是原先引入 URI 键的理由）。
- **把 URI 拆成 `rdsUser` / `rdsPort` / `rdsDatabase` 等更多键，由容器组合**——键更多、仍然要拼，正是要消除的重复。落选。
- **把 URI 写进仓库管理的 Secret 清单或 ConfigMap**——凭据进入 git 历史，且与本仓库“`secrets` 由集群侧维护”的边界冲突。落选。
- **在 ConfigMap 里存不带密码的 URL 模板，只注入密码**——容器仍要做字符串替换，收益有限，还要多维护一份模板。落选。
- **四个业务负载共用一个 URI 键、按需追加库名**——库名在 URI 路径里，追加等于重新拼串；拆成四个键后每个服务只拿自己的凭据，权限与轮换边界都清楚。落选。

## Consequences

- 每个服务只拿自己的凭据，`agent_worker` / `faary_account` / `faary_message` / `faary_tools` 的权限与轮换互相独立；三个 Go 服务的迁移也不再共用 `schema_migrations`。
- 容器侧仍然只要一个 `secretKeyRef`，没有拼装代码；host、端口、库名、编码与 TLS 参数集中在 URI 里，改动只需更新 Secret 并重启工作负载。
- `agent-worker-activities` 的 `DB_HOST` 与 Temporal 的两个 `connectAddr` 是三处独立的明文 endpoint：重建/替换 Aurora 集群时要同步改 values 的两个 `connectAddr`、`agent-worker-activities` 的 `DB_HOST`，以及 Secret 里四条业务 URI 的主机部分。
- `rdsAgentWorkerUri` 与 `rdsAgentWorkerPassword` 必须成对轮换，漏一个就会出现“迁移能连、应用连不上”（或反之）。
- 该布局不做内容校验：写错 host、漏编码、带换行都只会在连接或迁移时报错（`password authentication failed`、URI 解析失败、连接超时）。排查时先看形状（下面的命令不会打印密码）：

  ```bash
  kubectl -n faary get secret secrets -o jsonpath='{.data.rdsAgentWorkerUri}' \
    | base64 -d | sed -E 's#^(postgres(ql)?://).*@#\1<redacted>@#'
  ```

- 环境变量不热更新：改 Secret 之后必须重启或滚动更新使用它的 Pod。
- 仓库与 [`SECRETS.md`](../../../../SECRETS.md) 只记录键名与形状；任何能读 Secret、或能 `kubectl exec` 进挂了它的 Pod 的人都能拿到 URI 里的明文凭据。

## Verification

2026-11-30：

- `kubectl kustomize namespaces/faary` 渲染通过：`account` / `message` / `tools` 的 init 与主容器 `DATABASE_URL` 分别指向三个 `rdsFaary*Uri` 键；`agent-worker-activities` 的 init `-database` 用 `$(RDS_AGENT_WORKER_URI)`，主容器 `DB_USER` / `DB_NAME` 为 `agent_worker`、`DB_PASSWORD` 指向 `rdsAgentWorkerPassword`、`DB_HOST` 为明文 writer endpoint；
- `kubectl create --dry-run=client -f <渲染结果>` 与 `kubectl apply --dry-run=server -n default -f <渲染结果>`（本地 OrbStack 集群，只校验 API schema，未创建对象）都通过；
- 未在线上 apply：`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只能由人确认后执行 `./namespaces/faary/apply.sh`；Secret 的键是否存在、URI 能否连上都只能在集群侧验证。
