# Agent Note: 升级 faary agent-assets 到 0.0.6（ReadMarkdown 支持 meta_only）

Status: implemented

## Problem

`faary` 的 `agent-assets` 此前 pin 主镜像 `0.0.5`、init 迁移镜像 `0.0.3`。上游 `service-0.0.5..service-0.0.6` 只包含一个提交 `a35b52f`（Support meta_only in ReadMarkdown），并随 `deps/proto` 子模块（`7347867` → `fa9bda7`）把 `ReadMarkdownRequest.meta_only` 带进生成代码。

调用方在列表跳转前确认资产、展示名称 / 类型 / 创建时间 / 过期时间时只需要元数据，但 0.0.5 的 `ReadMarkdown` 总是从 R2 读取完整正文：大正文带来额外带宽与延迟，R2 不可用时连元数据也读不到（返回 `Internal`）。需要判断这次升级是否连带改迁移镜像、环境变量与 Secret 键，以及调用方是否要同轮改动。

## Decision

1. **只升主镜像**：`faary/agent-assets` `0.0.5` → `0.0.6`。清单只改一处 `image`；`replicas`、探针、Service、环境变量与 Secret 引用都不变。迁移镜像保持 `faary/agent-assets-migration:0.0.3`：上游 `migration-0.0.4` 指向 `5e84de7`（与 `service-0.0.5` 同一提交），`migrations/` 仍是 `1_init` 与 `2_markdown_s3_only` 两套、内容与 `migration-0.0.3` 相同，没有可升的迁移版本。
2. **读取语义按上游约定**：`meta_only` 只在 `ReadMarkdown` 完成地址解析、`Store.Get`、markdown 类型校验与过期判断之后生效；为 true 时直接返回 `uid` / `name` / `business_type` / `create_at` / `expire_at` 并跳过 `BlobStore.Get`，`content` 保持空字符串。缺失或非法地址仍是 `InvalidArgument`，非 markdown 与已过期仍是 `NotFound`，数据库错误映射不变。默认 `false`，旧客户端不传该字段时行为完全不变。
3. **契约是追加式变更**：`meta_only` 是 `ReadMarkdownRequest` 的字段 2，`v1` 原地演进，不新增 RPC 或 `v2`；旧服务忽略未知字段并返回正文，新服务对旧客户端保持兼容，因此可以只升服务端。
4. **调用方同轮不动**：本仓库 pin 的 `agent-worker-activities` 0.0.20 的 `assets__read_markdown` 不传 `meta_only`，升级后行为不变；等 worker 需要省正文读取时再在新版本里使用该字段。`AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_SERVICE_TOKEN`、`AGENT_ASSETS_CDN_PREFIX` 与 R2 凭据都不变。
5. **登记与同步**：`IMAGE_TAG_HISTORY.md` 更新当前 tag 并追加一条历史；`README.md` 在「读取地址、CDN 前缀与 meta_only」段补充 `meta_only`、把 Gotenberg 未读取的版本事实改成 0.0.6；[初装 note](2026-12-08-add-faary-agent-assets.md) 同步 Gotenberg 版本事实并链到本 note；清单头注释写清 `meta_only` 的行为。

## Alternatives considered

**同时升级迁移镜像到 0.0.4**：`migration-0.0.4` 只是与 `service-0.0.5` 同提交的重建，`migrations/` 与 `migration-0.0.3` 完全一致；升 tag 不改变任何迁移行为，却让两条版本线的对应关系更难读。落选。

**新增独立的 `GetMarkdownMetadata` RPC 或 `v2`**：同一资源的读取变体用一个请求字段即可表达；新增 RPC / 版本会扩大鉴权规则、服务端实现与客户端分支。契约已按追加字段敲定，落选。

**让 `meta_only` 时跳过数据库查询、直接返回空元数据**：`uid` / `name` / `business_type` / `create_at` / `expire_at` 都来自 Postgres，过期判断也依赖 `expire_at`；不查库既无法返回有意义的元数据，也无法正确返回 `NotFound`。落选。

**按调用方白名单决定是否返回正文**：服务端无法可靠识别“这次读取只要元数据”的意图；把选择权放在请求字段里最直接，也不需要维护调用方名单。落选。

**等 worker 需要时才升到 0.0.6**：本次只有 tag 与只读分支变化，延迟没有运行风险；但把升级和调用方接入耦合在同一轮会让排查更难。提前对齐让 `meta_only` 的使用方基线直接是 0.0.6。落选。

## Consequences

- 只需要元数据的调用方可以避免 R2 正文 IO，降低延迟与流量，并在 R2 不可用时仍能读到元数据。
- `meta_only=true` 的空 `content` 与“正文本身为空”在契约上不可区分；服务端拒绝保存空正文，因此正常数据下空 `content` 只来自 `meta_only`。
- 旧客户端（不传 `meta_only`）行为完全不变；新客户端连到旧服务时该字段会被忽略并拿到正文，需要容忍这种回退。因此应先让服务端上线 0.0.6，再让调用方依赖 `meta_only`。
- 回滚到 0.0.5 安全：没有 schema、环境变量、Secret 键或写入路径变化，只需把 tag 改回并重新 apply。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

2026-12-08 只读校验（未 apply）：

- `kubectl kustomize namespaces/faary`：渲染出 `agent-assets:0.0.6`，init 仍是 `agent-assets-migration:0.0.3`，args 保留 `$(RDS_AGENT_ASSETS_URI)`；
- `kubectl apply --dry-run=client -f <rendered>`：Deployment / Service / headless Service 通过客户端校验；
- 清单的 env 与 `secretKeyRef` 未改动，与 [`SECRETS.md`](../../../../SECRETS.md) 一致；`AGENT_ASSETS_CDN_PREFIX` 仍为 `https://gateway.faary.ai/s/`。

生产集群的 `kubectl diff -k` 与真正 apply 由人用正确 context 执行。

## Related

- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置、Secret 键与环境变量表。
- [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)：Markdown 正文只存 S3 的 schema 迁移。
- [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)：`ReadMarkdown` 的 `cdn_address` 回退与 `AGENT_ASSETS_CDN_PREFIX` 的取值。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：主镜像与迁移镜像的当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `faary.ai/agent-assets` 仓库的提交 `a35b52f`（`Support meta_only in ReadMarkdown`）及其 note `2026-12-08-read-markdown-meta-only.md`，以及契约仓库 `deps/proto` 的提交 `fa9bda7`（`2026-12-08-read-markdown-meta-only-contract.md`）。
