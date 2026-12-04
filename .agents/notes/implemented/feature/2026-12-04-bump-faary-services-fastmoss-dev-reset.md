# Agent Note: faary 服务镜像 bump 与 FastMoss / dev-reset 变量（整合上游提交）

Status: implemented

## Problem

`origin/main` 的 commit `03c2814`（作者 biyunzhang，`Co-authored-by: Antigravity`）在一次提交里做了两件事：

- 把四个服务镜像升到 `account:0.0.4` / `message:0.0.7` / `tools:0.0.4` / `website:0.0.3`；
- 给 `tools` 加 FastMoss 接入（`FASTMOSS_API_KEY` ← `secrets/fastmossApiKey`，`FASTMOSS_CACHE_TTL=1m`），给 `message` 加 `DEV_RESET_COMMAND_ENABLED=true`。

该提交只改了四份清单，没有同步本仓库的单一记录文件：`IMAGE_TAG_HISTORY.md` 的当前版本与更新历史、`SECRETS.md` 的键集（仍是 30 个键）、`README.md` / `PROJECT_STRUCTURE.md` 的变量说明，以及 Agent Note 都没有更新。直接 merge 会让这些文件与清单不一致，`fastmossApiKey` 也会成为未登记键。

## Decision

- 合入上游提交（merge commit `c4aaf55`），清单保持上游取值；本仓库补齐全套记录。
- `IMAGE_TAG_HISTORY.md` 更新四个当前 tag，并追加四条更新历史（account / message / tools / website）。上游没有写每个服务 bump 的原因，历史按规则记「未记录」并注明同轮新增的变量。
- `SECRETS.md` 登记 `fastmossApiKey`：`faary/secrets` 从 30 键变为 31（第三方集成 16 → 17），含义按用户确认为 FastMoss 开放平台（TikTok 电商数据）的 API key，消费方仅 `tools` → `FASTMOSS_API_KEY`，凭据=是；`FASTMOSS_CACHE_TTL` 是清单固定值，不是 Secret。
- `README.md` / `PROJECT_STRUCTURE.md` 补 FastMoss 与 `DEV_RESET_COMMAND_ENABLED` 的说明，并改 Secret 键数；两处新增变量在清单里补注释（上游只加了裸变量）。
- 四个服务的 tag 不单独新建 note：它们仍在既有 [account / message / tools note](2026-11-30-add-faary-account-message-tools-services.md) 与 [website note](2026-12-01-add-faary-website-service.md) 的范围内，在那两份 note 里同步当前事实；本 note 只记录这次整合补了什么。

## 新 Secret 键的确认

- `fastmossApiKey`：FastMoss 开放平台（TikTok 电商数据）的 API key；凭据语义=是；只注入 `tools`。2026-12-04 由用户确认用途。
- 值仍由人在集群侧写入，本仓库只登记键名与消费方；键缺失会让 `tools` 卡在 `CreateContainerConfigError`（与其它 `secretKeyRef` 相同）。
- `FASTMOSS_CACHE_TTL=1m` 不是凭据：它是 FastMoss 接口结果的进程内缓存时长，调低会增加对 FastMoss 的请求量。

## DEV_RESET_COMMAND_ENABLED 在生产开启

- `message` 的 `DEV_RESET_COMMAND_ENABLED=true` 是开发用 reset 命令的开关；`faary` 是 production 命名空间，生产也开启是用户 2026-12-04 确认的决定，不是漏配。
- 它不是凭据，不进 Secret；关掉后该命令不可用。风险是生产环境多了一条可改变状态的操作路径，排障与审计要按「生产可写」对待。

## Alternatives considered

**只 merge，不同步文档**——最省事，但 `IMAGE_TAG_HISTORY.md` 会与清单不一致，`fastmossApiKey` 变成未登记键，`SECRETS.md` 的键数仍是 30，违反本仓库「单一记录处」的约定。落选。

**把 `fastmossApiKey` 从清单移除、等集群侧准备好再加**——`tools` 新版本若在启动时读取该键会直接失败，且用户已确认用途；保留并登记更符合现状。落选。

**把 `FASTMOSS_CACHE_TTL` 也放进 Secret**——它不是凭据、也不按环境变化；固定值写清单更直观。落选。

**生产关掉 `DEV_RESET_COMMAND_ENABLED`**——用户明确确认生产也开启；关掉会改变上游预期行为，也会让线上调试流程失效。落选。

**给四个服务各自新建一份 note**——它们仍是三个服务的既有 note 与 website note 的范围，新增四份只会重复；更新既有 note 即可。落选。

## Consequences

- `faary/secrets` 登记键数 30 → 31；集群里的 Secret 若没有 `fastmossApiKey`，`tools` 会停在 `CreateContainerConfigError`，apply 前先补键。
- 四个服务的 tag 变了，`migrate` init 容器与主容器共用同一镜像（本仓库保持该形状）；这些 0.0.x bump 是否含 schema 变更未记录，apply 后仍要先看 init 日志。
- `tools` 新依赖 FastMoss 开放平台：key 错或过期时表现为 FastMoss 相关功能失败，不影响其它服务；`FASTMOSS_CACHE_TTL=1m` 最多带来 1 分钟的旧数据。
- 生产 `message` 可执行 dev reset 命令；需要把它当成生产可写能力纳入审计。
- 上游没有提供每个服务 bump 的原因；历史里保留「未记录」，不要事后反推。
- 仍未 apply：`faary` 是线上单元，只交付 `apply.sh` 命令，由人确认后执行。

## Testing

2026-12-04 只读校验：

- `kubectl kustomize namespaces/faary`：`account` 两处 `0.0.4`、`message` 两处 `0.0.7`、`tools` 两处 `0.0.4`、`website` 一处 `0.0.3`；`FASTMOSS_API_KEY` / `FASTMOSS_CACHE_TTL` 只在 `tools`，`DEV_RESET_COMMAND_ENABLED` 只在 `message`；
- 把渲染结果里的 `secretKeyRef` 键与 `SECRETS.md` 登记的键对比：登记 `fastmossApiKey` 后没有未登记键（`rdsTemporalPassword` 走 Temporal values，`cfTunnelToken` / `development` 的键属于其它单元）；
- `kubectl apply --dry-run=client` 与 `--dry-run=server -n default` 都通过，`bash -n namespaces/faary/apply.sh` 通过；
- 本仓库无法校验 ECR 里四个新 tag 是否存在，也无法校验集群 Secret 里是否已有 `fastmossApiKey`。

## Related

- [account / message / tools note](2026-11-30-add-faary-account-message-tools-services.md)
- [website note](2026-12-01-add-faary-website-service.md)
- [Secret 键表](../../../../SECRETS.md)
- 上游 commit `03c2814`（`Bump faary service images and add FastMoss/dev-reset env vars`）
