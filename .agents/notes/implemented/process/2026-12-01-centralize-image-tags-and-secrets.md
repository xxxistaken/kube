# Agent Note: 集中维护镜像 tag 历史与 Secret 键表

Status: implemented

## Problem

镜像 tag 与 Secret 键名是两类会持续变化的“台账”信息，此前没有固定的落点，散落在 `README.md`、`PROJECT_STRUCTURE.md` 与多份 note 里，重复且互相矛盾：

- **Secret 键表重复三次以上**：README 的「`faary` 的 Secret `secrets` 与业务容器」一节先列数据库 / 模型接入 / gRPC / 哈希键，再在「第三方集成凭据」小节列 16 个键；`PROJECT_STRUCTURE.md` 的 `namespaces/faary/` 行把同样的键按分组再叙述一遍；四份 note 的「文档落点」又各自描述“README 某节列出这些键”。加一个键要同步改四处，漏一处就出现两个版本的键表。
- **镜像 tag 没有历史**：当前值分散在 README 的服务表、worker 的「镜像」条目、init 迁移条目与 `PROJECT_STRUCTURE.md` 的叙述里，没有任何地方记录“哪个 tag 什么时候换成了哪个、为什么”。`agent-worker` 从 0.0.1 到 0.0.4 的四次升级只在校验时留在 git 里，`message` 从 0.0.1 升到 0.0.2 后 README 表格仍写 0.0.1——这正是重复维护导致漂移的实例（本次一并修正）。
- **归属与来源不集中**：要回答“这个键归谁维护、值从哪来、改完要不要重启、轮换时要不要成对改”，读者得在 README 的多个段落、note 与 values 注释之间拼。
- **两类信息都在增长**：镜像会继续升级，Secret 会继续加键；继续放在叙述性文档里，每次变更都要在多处做同样的编辑。

## Decision

新增两个根目录文档，各自作为对应信息的**唯一记录处**，README 与 `PROJECT_STRUCTURE.md` 只保留指针与清单侧的使用约定：

- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：
  - 「当前版本」表：单元、工作负载 / 位置、容器、镜像、当前 tag、备注；覆盖 ECR 业务镜像（`agent-worker` / `agent-worker-migration` / `account` / `message` / `tools`）、第三方镜像（`postgres` / `valkey` / `cloudflared`）与 Temporal 的 chart 1.8.0 / appVersion 1.32.2 / UI pin 2.58.1。
  - 「更新历史」表：日期、镜像、旧 tag、新 tag、原因、记录（commit 或 note）。按 git 历史回填到首次入库；提交信息里没有原因的（`message` 0.0.2、`agent-worker` 0.0.3 / 0.0.4）明确写「未记录」，不猜。
  - 记录规则：改 tag 同一变更里同时改「当前版本」与「更新历史」；同一镜像的多处出现一起改（init 与主容器、全部 worker Deployment）；init 迁移镜像独立于主镜像；历史只追加。
  - 操作注意：`IfNotPresent` + 可变 tag 要 `rollout restart`；`postgres` 大版本不能复用旧 PVC；升级 Temporal chart 时复核 UI pin 与 `numHistoryShards`。
- [`SECRETS.md`](../../../../SECRETS.md)：
  - 总览：三个 Secret——`faary/secrets`（29 键）、`cloudflare/secrets`（1 键）、`development/secrets`（2 键），逐项写明键数、维护方（均为集群侧的人，非本 repo）、值来源（Aurora / provider / 平台后台 / Cloudflare 控制台 / 本地自定）。
  - 通用约定：值不入库、改完重启、不带结尾换行、camelCase 键名、谁能读到；附只列键名与脱敏 URI 的核对命令。
  - 逐 Secret 分组的键表：键、含义、是否凭据、消费方 → 注入的环境变量；数据库组另记 writer endpoint、百分号编码、`rdsAgentWorkerUri` 与 `rdsAgentWorkerPassword` 成对轮换；gRPC 组另记服务端与客户端共用同一个键；第三方组另记 `instagram*` 拼写历史与平台侧一致性要求。
  - 键集变更历史（从 2026-11-14 的 `dbPassword` 到 2026-11-30 的 gRPC token 与哈希键）与轮换 / 排障清单。

README 保留的是**清单侧行为**：URI 必须用集群 writer endpoint、密码百分号编码、URI 与密码成对轮换、环境变量不热更新、值不入库——这些是改清单时要知道的约束，不是键表本身。`PROJECT_STRUCTURE.md` 的条目只给指针；四份记录 Secret 键的 note 的「文档落点」同步改为指向 `SECRETS.md`。

## 文档边界

| 文档 | 负责 | 不负责 |
| --- | --- | --- |
| `README.md` | 仓库用途、应用 / 回滚流程、单元说明、清单侧约定 | 键表、tag 历史 |
| `PROJECT_STRUCTURE.md` | 目录与单元的现状概要 | 键表、tag 历史 |
| `SECRETS.md` | 所有 Secret 的键名、含义、消费方、归属、轮换、键集变更 | Secret 的值；清单语法 |
| `IMAGE_TAG_HISTORY.md` | 所有镜像 / chart / UI pin 的当前值与更新历史 | 镜像构建流水线；应用版本语义 |
| `.agents/notes/` | 决策、备选方案与后果 | 会随时间增长的台账（键表、tag 列表） |

## 与其他分支合并时（2026-12-01）

`PROJECT_STRUCTURE.md` 与 `README.md` 已改成指针写法，但其他分支仍可能按旧习惯直接内联 tag 或键表，合并时同一行会冲突。约定：

- **保留本主线的指针写法**，不为了少冲突回退成内联表格；冲突块一律按“本主线版本 + 把对方的事实折进台账”解决。
- **对方的 tag 变更折进 `IMAGE_TAG_HISTORY.md`**：改「当前版本」对应行，并为每个 tag 迁移在「更新历史」补一行（旧 tag → 新 tag、提交号、能从提交信息读到的原因，读不到就写「未记录」）。
- **对方的 Secret 键变更折进 `SECRETS.md`**：键表与键集变更历史各补一处。
- **对方的非 tag 事实（环境变量取值、地址、开关）**：写进 `PROJECT_STRUCTURE.md` / `README.md` 与相关 note 的现状段落；带日期的 Verification 历史条目保留原样，不追改。
- 本次合并 `origin/main` 的 4 个提交（`218d0aa`、`a40ced2`、`c06889c`、`0f76ab2`）即按此处理：tag 折进 `IMAGE_TAG_HISTORY.md`；`message` 的 `ACCOUNT_GRPC_ADDR=dns:///account-headless:50050` 与 `ACCOUNT_STUB_ENABLED=false` 写进 `PROJECT_STRUCTURE.md` / `README.md` / 相关 note 的现状，旧的 inline 写法不入库。

## 台账一致性校对（2026-12-17）

后续升级与合并又造成了几处漂移，本次按同一约定补齐（只改文档与注释，不改清单对象）：

- **`IMAGE_TAG_HISTORY.md`**：`agent-worker` `0.0.6` → `0.0.7`（2026-12-02，提交 `9ea5f6e`）的更新历史行在合并中丢失，按原提交信息补回；按 git 历史逐次比对镜像 tag 迁移后，其余 tag 均有对应行，当前版本表与清单 / values 的现行值一致。
- **`SECRETS.md`**：`r2SecretAccessKey` 已在 2026-12-14 从 `tools` 移除、`tiktokShopAppSecret` 已被 `tiktokShopVideoAppSecret` / `tiktokShopCreatorAppSecret` 取代，对应消费方与 R2 说明改为现状（两个旧键仍登记、计入 51）；「确认键数」里的旧值 41 改为 51；键集变更历史补上 2026-12-11 至 2026-12-16 的增键与消费方变化（OAuth state / Resend / TikTok Business / 飞书 / TikTok Shop Video / Creator / Linkup，以及 `agentAssetsR2*` 被 `gateway-site` / `tools` / `message` 复用）。
- **`README.md` 与 `PROJECT_STRUCTURE.md`**：README 的 `faary/secrets` 键数从 41 更新为 51（第三方集成 23 → 33），并补齐 `tools` 与 `message` 的现有接入项；PROJECT_STRUCTURE 删除 `tools` 仍消费 `R2_SECRET_ACCESS_KEY` 的旧叙述，改为 `agentAssetsR2*`。
- **`namespaces/faary/temporal-values.yaml` 注释**：删掉“Secret 里有 25 个键，分四组”的过期键表，改为指向 `SECRETS.md` 并只保留 Temporal 实际使用的 `rdsTemporalPassword`。

## Alternatives considered

- **继续留在 README**：读者不用跳转；但 README 已 334 行，键表与 tag 罗列占了近三分之一，而且同一事实仍要在 PROJECT_STRUCTURE 与 note 里重复，本次修正的 tag 漂移就是重复的代价。落选。
- **每个命名空间一份 `SECRETS.md`**：归属更贴近单元；但只有三个 Secret，跨命名空间对照（如 `faary` 与 `cloudflare` 各自的 `secrets`）反而要开多个文件，键总数也小到不需要分片。落选。
- **以清单 / 集群为唯一来源，脚本生成文档**：可以彻底消除手写漂移；但 Secret 的键集不在仓库里（值只存在集群），生成脚本必须连线上集群，而本仓库没有 CI 门禁与凭据，生成结果也无法在 PR 里 review。落选；以后若引入只读校验脚本，可作为补充而不是替代。
- **把更新历史放进 Agent Note**：note 是决策记录，不是随时间增长的台账；把每次 tag 升级写成 note 会产生大量低价值记录，也让“当前是什么”更难找。落选。
- **只记当前 tag，不留历史**：文档更短；但用户明确要“更新历史 + 原因”，且排查线上 Pod 跑的是哪个版本时，历史与 commit 的对应关系是主要线索。落选。
- **把镜像与 Secret 合并成一份 `INFRA_ASSETS.md`**：文件更少；但两类信息读者与变更时机不同（改 tag 的人未必改 Secret），合在一起会让每次变更都触碰同一文件、增加冲突。落选。

## Consequences

- 加键或改 tag 现在只需改一处（对应文档），README 与 PROJECT_STRUCTURE 不再重复；`message` 表格写 0.0.1、清单是 0.0.2 这类漂移有了可检查的单一来源。
- 代价是两类文档都要靠人同步：改 `image:` 或 Secret 键的 PR 必须同时更新 `IMAGE_TAG_HISTORY.md` / `SECRETS.md`，没有自动化门禁；`git diff` review 时要盯这一点。
- 历史中 `message` 0.0.2、`agent-worker` 0.0.3 / 0.0.4 的原因仍是「未记录」——这是对事实的如实记录，不补猜；以后升级请在提交信息里写原因。
- README 从 334 行降到约 230 行；键表与 tag 不再出现在叙述性段落里，读者按链接进入台账文档。
- 两份文档放在根目录，与 `README.md`、`PROJECT_STRUCTURE.md` 并列，便于新会话与人类直接发现；`PROJECT_STRUCTURE.md` 的路径表已登记它们。
- 文档与清单的一致性仍靠 review；`SECRETS.md` 的键数（29 / 1 / 2）是登记值，集群里可能有未登记的键，核对命令已写进该文档。
- 清单注释只写现状，版本历史进本台账；见 [清单注释规则](2026-12-08-keep-manifest-comments-current-state.md)。

## Verification

2026-12-01：

- `kubectl kustomize namespaces/faary` 渲染出的 image 行与 `IMAGE_TAG_HISTORY.md`「当前版本」一致：`account:0.0.3`、`agent-worker:0.0.6`、`agent-worker-migration:0.0.1`、`message:0.0.6`、`tools:0.0.2`；
- `kubectl kustomize namespaces/development` 为 `postgres:18.7-trixie`、`valkey/valkey:9-trixie`，`kubectl kustomize namespaces/cloudflare` 为 `cloudflare/cloudflared:2026.11.2`，均与文档一致；
- 按表格首列统计 `SECRETS.md` 的键行：`faary/secrets` 29、`cloudflare/secrets` 1、`development/secrets` 2；
- 两个新文档与改动过的 README / PROJECT_STRUCTURE / note 的相对链接检查通过（指向文件均存在）；
- 本次只改文档，未改任何清单或 values，因此不需要 apply，也不涉及线上操作。
