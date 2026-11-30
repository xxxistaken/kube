# Agent Note: faary 的应用库连接串 `rdsFaaryUri`

Status: implemented

## Problem

线上业务（`xxxistaken-agent`）的容器要连 `faary` 应用库（Aurora Serverless v2 PostgreSQL 上的 `faary` 库）。此前 `faary` 命名空间的 Secret `secrets` 只提供拆开的部件：`rdsHost`（集群 writer endpoint，不含端口）与 `rdsFaaryPassword`（应用库密码），于是每个容器、每种语言都要各自拼 `postgres://user:pass@host:5432/faary`。拼装本身不难，但重复散布在多个 Deployment 的环境变量里：密码含特殊字符时要记得 URL 编码、端口与库名写错时没人校验、换 writer endpoint 时多处同步。Temporal 用的是同一 Secret 里的另外两个键（`rdsTemporalPassword`），见 [faary Temporal note](2026-11-29-add-faary-temporal.md)。

## Decision

`faary` 命名空间 Secret `secrets` 含键 **`rdsFaaryUri`**，值是一条完整的 PostgreSQL 连接 URI：

```text
postgres://<user>:<password>@<writer-endpoint>:5432/faary
```

实际值只存在集群 Secret 里，**不入库**：用户名、查询参数（例如 `sslmode`）以集群里的值为准，本仓库只记录键名、形状与用法。

- **归属**：Secret 仍由人在集群侧创建与维护，不由本仓库创建或回收；`apply.sh` 既不创建也不删除它，`--list-prune` 也不会报告它（不在 `prune_allowlist` 里）。
- **消费方式**：业务容器把整个键作为环境变量注入，不再拼装：

  ```yaml
  env:
    - name: DATABASE_URL
      valueFrom:
        secretKeyRef:
          name: secrets
          key: rdsFaaryUri
  ```

  变量名由应用决定（示例为 `DATABASE_URL`）；这里只约定键名与来源。
- **约束**：
  - host 必须是**集群 writer endpoint**（`prod-1.cluster-…`），不能是实例 endpoint `prod-1-instance-1.…`：实例 endpoint 在故障切换后会变成 reader，写入失败。与 Temporal 的两个 `connectAddr` 同一规则。
  - 密码里的 `@`、`:`、`/`、`#`、`?` 等字符必须按 URL 规则百分号编码，否则驱动会在错误的字符处截断 URI。
  - Secret 的值不能带结尾换行（`echo | base64` 会带上）；用 `printf` / `kubectl create secret --from-literal` 写入。
  - `rdsFaaryUri` 与 `rdsFaaryPassword` 表达同一个密码：轮换时必须一起更新，否则会出现“URI 能连、拆开拼的连不上”（或反之）。
- **文档落点**：README 的「`faary` 的 Secret `secrets` 与业务容器」一节列出全部已知键与注入示例；`namespaces/faary/temporal-values.yaml` 的前提注释同步列出该键（Temporal 不使用它）；PROJECT_STRUCTURE 的 `namespaces/faary/` 行提到它。

## Alternatives considered

- **继续让每个容器用 `rdsHost` + `rdsFaaryPassword` 拼串**——少一个键，但拼装逻辑散布在多个 Deployment 与语言里，编码、端口、库名全靠人记；换 endpoint 或轮换密码要改多处。落选。
- **把 URI 拆成 `rdsUser` / `rdsPort` / `rdsDatabase` 等更多键，由容器组合**——键更多、仍然要拼，正是要消除的重复。落选。
- **把 URI 写进仓库管理的 Secret 清单或 ConfigMap**——凭据进入 git 历史，且与本仓库“`secrets` 由集群侧维护”的边界冲突。落选。
- **在 ConfigMap 里存不带密码的 URL 模板，只注入密码**——容器仍要做字符串替换，收益有限，还要多维护一份模板。落选。
- **每个应用各存一个自己的 URI 键（如 `workerDatabaseUrl`）**——多个副本时容易漂移，且应用之间连的是同一个库。落选；需要不同连接参数时由应用读取后自行追加（如连接池参数）。

## Consequences

- 容器侧只要一个 `secretKeyRef`，没有拼装代码；host、端口、库名、编码与 TLS 参数集中在一处，改动只需更新 Secret 并重启工作负载。
- `rdsFaaryUri` 含明文凭据：任何能读该 Secret（或能 `kubectl exec` 进挂了它的 Pod）的人都能拿到密码。仓库、日志、文档里都不得出现其值；本 note 与 README 只记录键名与形状。
- 环境变量不热更新：改 Secret 之后必须重启或滚动更新使用它的容器才会生效。
- `rdsHost` 与 `rdsFaaryPassword` 仍然保留：旧组件或尚未改用 URI 的部署模板还会用它们，轮换时两套表示要一起更新。
- 该键不做内容校验：写错 host、漏编码、带换行都只会在应用连接时报错（`password authentication failed`、URI 解析失败或连接超时）。排查时先看形状（下面的命令不会打印密码）：

  ```bash
  kubectl -n faary get secret secrets -o jsonpath='{.data.rdsFaaryUri}' \
    | base64 -d | sed -E 's#^(postgres(ql)?://).*@#\1<redacted>@#'
  ```
