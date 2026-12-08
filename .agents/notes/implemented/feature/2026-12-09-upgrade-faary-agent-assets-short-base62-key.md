# Agent Note: 升级 faary agent-assets 到 0.0.7（对外 key 改为 12 位 base62）

Status: implemented

## Problem

`faary` 的 `agent-assets` 此前 pin 主镜像 `0.0.6`、init 迁移镜像 `0.0.3`。上游 `service-0.0.6..service-0.0.7` 只包含一个提交 `5e6fbdf`（Use 12-character base62 asset keys），`migration-0.0.3..migration-0.0.5` 也由这个提交引入新的 schema 迁移 `3_short_asset_key`。对外 key 从「内部 UUID 的 22 位 base64url 编码」改为「12 位 base62 随机串」，并作为永久标识同时充当数据库主键与 S3 对象名后缀。

需要判断：清单要改哪些 tag、schema 迁移有什么前提、新旧版本能否滚动共存、调用方（worker 的 assets 工具、Cloudflare 侧的 `/s/<key>` 读取）是否要同轮改，以及发布顺序与回滚路径。

## Decision

1. **同时升两个 tag**：主镜像 `0.0.6` → `0.0.7`，init 迁移镜像 `0.0.3` → `0.0.5`（跨过 `0.0.4`：它与 `service-0.0.5` 是同一提交 `5e84de7`，`migrations/` 与 `0.0.3` 完全相同）。清单只改两处 `image` 与相关注释；`replicas`、探针、Service、环境变量与 Secret 引用都不变。
2. **key 语义按上游约定**：12 位 base62（字符集 `0-9A-Za-z`，`62^12 ≈ 2^71`），由 Go 侧 `crypto/rand` + 拒绝采样生成；`assets.key` 从 `uuid` 改为 `text`、删除 `uuid_generate_v4()` 默认值、加 `ck_assets_key_format`（`^[0-9A-Za-z]{12}$`），`uk_assets_key` 随列类型重建。它不是可逆编码：读路径不解码、不存映射列。
3. **迁移要求 `assets` 表为空**：`3_short_asset_key` 先 `drop default`、再把列改成 `text`、最后加格式 CHECK。已有 uuid 行会让 CHECK 失败，整个迁移事务回滚，版本停在 dirty `3`——不会静默改写 key，也不会留下无法解析的旧链接。修完数据（清空表或另做迁移）后先 `migrate force 2` 再重试。
4. **新旧版本没有滚动兼容窗口**：0.0.6 的代码按 `uuid` 比较列（`key = $1::uuid`、`$5::uuid`），在 `text` 列上直接报类型错误；0.0.7 的代码在 `uuid` 列上也不能工作。发布顺序是停旧实例（`kubectl -n faary scale deploy/agent-assets --replicas=0`）→ `./namespaces/faary/apply.sh`（新 Pod 的 init 先跑迁移）→ 新 Pod Ready 后由 Service endpoints 接流量。单副本、空表时即使不先 scale 也只会有一段很短的错误窗口，但按上面的顺序做没有额外成本。
5. **调用方同轮不动**：`agent-worker-activities` 0.0.20 的 `assets__save_markdown` / `assets__read_markdown` / `assets__list_markdown` 把 key 当不透明字符串透传，12 位 key 照常可用；`AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_SERVICE_TOKEN`、`AGENT_ASSETS_CDN_PREFIX` 与 R2 凭据都不变。`ReadMarkdown` 的 `cdn_address` 回退仍按同一前缀剥离，返回与接受的 key 都是 12 位 base62。
6. **CDN 读路径不需要同轮改动**：`xxx.gateway` 的 `/s/[key]` 页面（提交 `aea9e0b`）已按 `^[0-9A-Za-z]{12}$` 校验并把 key 原样拼成 `markdown/<key>` 读 R2，本来就要求 key「不解码、不归一化」；0.0.7 只是让服务端开始产生这种 key。`faary.ai/s/` 的路由仍未就绪，属于既有缺口，见 [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)。
7. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新两行当前版本并追加两条历史；`README.md` 更新「数据库与迁移」「读取地址、CDN 前缀与 meta_only」「apply 前提」；`PROJECT_STRUCTURE.md` 更新 agent-assets 条款；清单头注释与 init 注释写清 key 格式、迁移前提与发布顺序；[初装 note](2026-12-08-add-faary-agent-assets.md) 同步迁移镜像与 Gotenberg 的版本事实。

## 迁移与发布步骤

- **前置检查**（只读）：`select count(*) from assets;` 必须为 0。
- **停旧实例**：`kubectl -n faary scale deploy/agent-assets --replicas=0`，等旧 Pod 退出。
- **apply**（人执行）：`./namespaces/faary/apply.sh`；init 容器用 `agent-assets-migration:0.0.5` 依次应用 `1_init` → `2_markdown_s3_only` → `3_short_asset_key`。
- **验证**：init 日志无 dirty 版本（`schema_migrations` 中 version `3`、`dirty = false`）；Pod Ready；保存一条 Markdown，返回的 `key` 是 12 位 base62，R2 中对象在 `markdown/<key>` 下，`ReadMarkdown` 能按 key 与 `cdn_address` 读回。
- **回滚**：`3_short_asset_key.down` 只有在库中 key 全是 UUID 文本时才能成功（新代码写出的 12 位 key 无法 `::uuid`），所以实际回滚要先清空 `assets` 或另做数据迁移，再用 `migrate ... down 1`，最后把两个 tag 改回 `0.0.6` / `0.0.3` 并 apply。

## Alternatives considered

**只升主镜像、不动迁移镜像**：0.0.7 的代码按 `text` 列查询，在旧 `uuid` 列上直接报错；`3_short_asset_key` 只存在于迁移 `0.0.5`，必须同轮升。落选。

**分两轮升（先迁移、后服务）**：中间窗口里 0.0.6 的代码在 `text` 列上不可用，等于人为制造一段不可用期；同轮发布 + 停旧实例的窗口更短、更可控。落选。

**把 Deployment 改成 `strategy: Recreate`**：这会永久消除「新 Pod init 迁移、旧 Pod 仍服务」的空档，但让此后每次发布都有停机。空表 + 单副本下这个空档的实际影响可以接受，发布顺序写进文档即可；策略保持默认。落选。

**保留 `uuid`、另加 `short_key` 列做双格式兼容**：上游已确认表为空、链接尚未分发，兼容层没有收益，还会让对外标识与对象名多一层映射（上游 note 已否决该方案）。落选。

**等有真实数据时再做一次性迁移**：key 是永久标识且同时是对象名，S3 没有 rename，越晚迁移越贵（要把所有对象复制到新 key）；现在表为空，改列类型的成本是零。落选。

**同轮把 `AGENT_ASSETS_CDN_PREFIX` 改到 `gateway.faary.ai` 以复用现成页面**：前缀取值属于 [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md) 的决策（品牌域名 `faary.ai` 优先），且 `/s/<key>` 路由在 Cloudflare / website 侧的就绪情况与本升级无关；把两件事耦合会让回滚更复杂。落选。

## Consequences

- key 从 22 字符降到 12 字符，`cdn_address` 接近短链形态；CDN 侧只凭 key 就能读对象，读路径不再依赖服务或数据库。
- 破坏性变更：0.0.6 及以前分发的 22 位 key、旧 `cdn_address` 以及客户端传入的 UUID 文本都会收到 `InvalidArgument`。上线时表为空、链接尚未分发，接受该风险；若发现存量数据，必须在 apply 前处理。
- 大小写敏感：base62 与 S3 key 都区分大小写，URL 若被中间环节整体小写会 404。
- 数据库不再有 key 默认值：任何绕过服务直接 `INSERT INTO assets` 的路径必须自带合法 key，否则被 `ck_assets_key_format` 拒绝。
- `expire_at` 只对服务端读取与列表生效；CDN 直读对象无法判断过期，对象清理仍需 S3 lifecycle 或定时任务。
- 回滚成本高于此前几次升级：必须先把库里的 key 还原成 UUID 文本（新代码没有这种数据，实质等于清空表）才能 `down 1`。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

只读校验（2026-12-09，本机）：

- `kubectl kustomize namespaces/faary`：渲染 `agent-assets:0.0.7`、init `agent-assets-migration:0.0.5`，args 保留 `$(RDS_AGENT_ASSETS_URI)`；env 与 `secretKeyRef` 未改动，与 [`SECRETS.md`](../../../../SECRETS.md) 一致。
- `kubectl apply --dry-run=client -f <rendered>` 本次没能完成：本机只有一个 OrbStack context，且其 API server 不可达（`kubectl get ns` 一直挂起、openapi 下载 EOF），`apply` 的客户端 dry-run 仍要做 discovery。改动只涉及两处 `image` 字符串与注释，`kubectl kustomize` 已证明 YAML 可解析、对象字段未变；schema 校验留给人在能连生产集群时用 `kubectl diff -k` 完成。
- 上游 tag 核对：`service-0.0.7` 与 `migration-0.0.5` 都指向提交 `5e6fbdf`；`migrations/` 在该 tag 含 `1_init`、`2_markdown_s3_only`、`3_short_asset_key`。`docker_build.sh` 只在推送到 ECR 成功后才打本地 tag，说明两个镜像已推送。
- 上游单测（`asset_key_test.go` 的长度 / 字符集 / 拒绝旧 base64 与 UUID、`postgres_test.go` 的 `assets.key` 类型与 CHECK 断言）在其仓库内覆盖；本仓库没有 schema 集成测试设施。

生产集群的 `kubectl diff -k` 与真正 apply 由人用正确 context 执行。

## Related

- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置、Secret 键与环境变量表。
- [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)：Markdown 正文只存 S3 的 schema 迁移。
- [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)：`ReadMarkdown` 的 `cdn_address` 回退与 `AGENT_ASSETS_CDN_PREFIX` 的取值。
- [0.0.6 升级 note](2026-12-08-upgrade-faary-agent-assets-meta-only.md)：`ReadMarkdownRequest.meta_only` 只读元数据、跳过 R2 正文读取。
- [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)：`AGENT_ASSETS_CDN_PREFIX` 改为 `https://faary.ai/s/` 与路由尚未就绪的现状。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：主镜像与迁移镜像的当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `faary.ai/agent-assets` 仓库的提交 `5e6fbdf`（Use 12-character base62 asset keys）及其 note `2026-12-09-short-base62-asset-key.md`；`xxx.gateway` 仓库的提交 `aea9e0b`（`/[lang]/s/[key]` 共享 Markdown 页面，已按 12 位 base62 与 `markdown/<key>` 读取）。
