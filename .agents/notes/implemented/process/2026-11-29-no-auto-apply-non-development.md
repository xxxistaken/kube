# Agent Note: 非 development 单元不做自动 apply

Status: implemented

## Problem

本仓库的单元分两类：`development` 的依赖（PostgreSQL、Valkey、Temporal）全部在单元内部，从零 apply 就能在本地集群跑起来；`faary` 与新增的 `cloudflare` 则是**线上环境的一部分**，依赖集群外的东西——Aurora 连接与 Secret `secrets`、Cloudflare tunnel token、域名与证书。

agent 在本地集群反复 apply `development` 并做验证是安全的；但如果把同样的习惯带到 `faary`/`cloudflare`，就会在依赖未就绪时把半成品写进线上集群（例如 schema Job 连不上 Aurora、connector 因为没有 token 而 CrashLoop），或者让人误以为线上状态与仓库一致。用户要求把这条边界写成规则。

## Decision

- **只有 `development` 单元允许在自动流程（agent 会话、脚本、CI）中 apply。**
- **任何涉及非 `development` 命名空间的对象都不得自动 apply**：当前是 `faary`、`cloudflare` 与 `facilities`，以后新增的单元同样适用。规则按单元判定，不按依赖是否自包含判定：`facilities` 只依赖单元内资源，但它不是 `development` 单元，同样不自动 apply。具体做法：不执行 `kubectl apply -k namespaces/<ns>`，不执行 `namespaces/<ns>/apply.sh --yes`，不把这类单元接进任何自动化流程；只交付可渲染、可 diff 的配置与待人工执行的命令。
- **只读校验不受限**：`kubectl diff -k`、`apply.sh --dry-run`、`helm template`、`kubectl kustomize` 随时可以跑，用来确认配置正确。
- **Helm 也按同一规则**：给 `faary` 安装/升级 Temporal 的 `helm upgrade --install` 属于线上操作，只给命令、由人确认后执行。
- 规则写在 [AGENTS.md](../../../../AGENTS.md)（agent 入口）与 [README](../../../../README.md)（人入口）；`namespaces/faary/apply.sh`、`namespaces/cloudflare/apply.sh` 与 `namespaces/facilities/apply.sh` 运行时会打印这条提示。

## 为什么 development 是例外

`development` 单元自包含：PostgreSQL、Valkey、Temporal 都在同一目录里，数据也复用本地 PVC，不需要任何线上 Secret、数据库或域名。其他单元的依赖是外部且线上唯一的，一旦 apply 失败会留下**部分写入**的集群状态（例如 Namespace、PodDisruptionBudget 已经建了，Deployment 却因为 Secret 缺失起不来），而 agent 无法自行补齐这些依赖。

## Alternatives considered

- **让 `apply.sh` 在非 development 目录拒绝 `--yes`**——能挡住 agent，也会挡住人主动跑 CI/批量的合理场景，而且脚本分不清“是人还是 agent”；边界应当由文档与 review 保证，而不是藏进脚本行为，落选。
- **只在 README 记录**——agent 的入口是 `AGENTS.md`，只写 README 等于规则对 agent 不可见，落选。
- **加一个仓库级 CI 检查（`git grep` 拒绝非 development 的 apply）**——本仓库目前没有 CI 基建，现阶段成本高于收益；以后引入 CI 时再补，落选。
- **完全禁止非 development 单元的 `apply.sh`**——这些脚本本来就是给人用的，禁掉等于把线上部署流程藏到仓库之外，落选。

## Consequences

- 改动 `faary`/`cloudflare` 后，agent 只能交付“可渲染 + 可 diff”的配置；集群状态可能落后于仓库，需要人按 README 里的命令跟进。
- 线上不会出现“依赖未就绪的半成品”，代价是每次线上变更都需要一次人工确认。
- 这条规则没有自动强制：以后加 CI 时，要在 CI 里显式拒绝非 `development` 单元的 apply；新增命名空间单元时也要在 README 的应用边界一节确认它属于哪一类。
