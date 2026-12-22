# Agent Note: 升级 faary agent-assets 到 0.0.10（地址拆分为 cdn_address 与 markdown_address）

Status: implemented

## Problem

`faary` 的 `agent-assets` 此前 pin 主镜像 `0.0.9`、init 迁移镜像 `0.0.5`。上游 `service-0.0.9..service-0.0.10` 只有一个提交 `a50eff2`（feat: split asset address into cdn_address and markdown_address，同时把 `deps/proto` 子模块从 `b50d063` 更新到 `8d4fb1b`）：`AssetAddress` 追加 `markdown_address = 3`，把原先单一的 `cdn_address` 拆成「原始内容地址」与「网页渲染地址」两种用途，并新增配置项 `AGENT_ASSETS_MARKDOWN_PREFIX`。

清单此前把 `AGENT_ASSETS_CDN_PREFIX` 设为渲染页前缀 `https://faary.ai/s/`，导致 `PutAgentAsset` 返回给 agent-worker 媒体转存/关键帧的 `cdn_address` 指向只支持 12 位 Markdown key 的渲染路由，实际取不到对象。本次需要同时升级主镜像并拆分两个前缀：原始内容 CDN 为 `https://assets.faary.ai/`，网页渲染页前缀继续为 `https://faary.ai/s/`。

需要判断：清单要改哪些 tag、是否涉及 schema / Secret / IAM、新字段是否与 0.0.9 滚动兼容、已有调用方与已发出的旧链接是否受影响。

## Decision

1. **只升主镜像 tag**：`faary/agent-assets` `0.0.9` → `0.0.10`；init 迁移镜像保持 `0.0.5`（`service-0.0.9..service-0.0.10` 的 `migrations/` 无变化，没有新迁移可升）。
2. **契约追加字段、向后兼容**：`AssetAddress` 追加 `string markdown_address = 3`，保留 `key = 1` 与 `cdn_address = 2`；`CreateExternalLink`、`SaveMarkdown`、`PutAgentAsset` 都同时返回 `cdn_address`（`AGENT_ASSETS_CDN_PREFIX` + key，原始内容地址）与 `markdown_address`（`AGENT_ASSETS_MARKDOWN_PREFIX` + key，网页渲染地址）。旧客户端忽略新字段，行为不变。
3. **清单拆分两个环境变量**：`AGENT_ASSETS_CDN_PREFIX=https://assets.faary.ai/`（用户给出的原始内容 CDN 域名）与 `AGENT_ASSETS_MARKDOWN_PREFIX=https://faary.ai/s/`（原有网页渲染前缀，从旧 `AGENT_ASSETS_CDN_PREFIX` 拆出来）；两个值都是普通环境变量，末尾斜杠由应用归一化。
4. **`ReadMarkdown` 地址回退**：优先级 `key` > `cdn_address`（按 `AGENT_ASSETS_CDN_PREFIX` 剥离）> `markdown_address`（按 `AGENT_ASSETS_MARKDOWN_PREFIX` 剥离）；两个前缀都不匹配仍返回 `InvalidArgument: address.key is required`，推导出的 key 走同一套 12 位 base62 校验。旧的 `https://faary.ai/s/<key>` 链接现在可按 `markdown_address` 前缀继续读回。
5. **调用方不变**：`agent-worker` 0.0.59 的 `put_agent_asset` 只读 `cdn_address`，现在拿到的是原始内容地址 `https://assets.faary.ai/agent-assets/<mime 大类>/<hash>`；`gateway-site` 0.0.3 没有调用 agent-assets 的 gRPC，仍按 12 位 base62 从 R2 读 `markdown/<key>` 渲染 `/s/<key>`；`AssetsContext` 等已保存的 Markdown 链接继续可用。`gateway-site` 仍不能渲染资产的 `/s/agent-assets/<mime 大类>/<hash>` 路径（key 不是 12 位 base62），本次不改 gateway-site。
6. **无其它清单改动**：不新增 Secret 键 / schema / IAM 权限 / workflow 影响；R2 仍是 `S3_BUCKET=faary-assets` 与同一组 `agentAssetsR2*` 凭据。
7. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新当前版本行并追加历史；`README.md` 的 agent-assets 读写地址与资产写入说明、`PROJECT_STRUCTURE.md` 的 agent-assets 环境变量与版本事实同步到 0.0.10；初装 note 的环境变量表补上 `AGENT_ASSETS_MARKDOWN_PREFIX`。

## 发布步骤

- 只改主镜像 tag 与两个普通环境变量，无迁移与 schema 变更；旧客户端忽略 `markdown_address`，可滚动替换。
- **apply**（人执行）：`./namespaces/faary/apply.sh`；滚动更新后新 Pod 直接 Ready。
- **验证**（只读 / 人工）：`kubectl -n faary get deploy agent-assets -o jsonpath='{..image}'` 显示 `agent-assets:0.0.10` 且 init 仍 `agent-assets-migration:0.0.5`；Pod Ready；gRPC 健康检查正常；可抽样调用 `SaveMarkdown` 验证 `cdn_address = https://assets.faary.ai/<key>`、`markdown_address = https://faary.ai/s/<key>`，以及用旧 `https://faary.ai/s/<key>` 作为地址调用 `ReadMarkdown` 仍能读回。
- **回滚**：把清单 tag 改回 `0.0.9` 并恢复原单一 `AGENT_ASSETS_CDN_PREFIX=https://faary.ai/s/`（删除 `AGENT_ASSETS_MARKDOWN_PREFIX`）再 apply；无 schema 变化。

## Alternatives considered

**保留单一前缀，或让两个变量都配成 `https://faary.ai/s/`**：否决。`assets.faary.ai` 是原始内容 CDN，`faary.ai/s/` 只渲染 12 位 Markdown 报告页；继续用渲染页前缀生成 `cdn_address` 会让 worker 0.0.59 的媒体/关键帧地址继续 404，拆分后原始内容才有可用入口。
**把 `AGENT_ASSETS_CDN_PREFIX` 留空，只配 `AGENT_ASSETS_MARKDOWN_PREFIX`**：否决。空前缀会让 `PutAgentAsset` 返回空 `cdn_address`，bridge 在 `persist_message` 前会因 `put agent asset returned no cdn address` 直接失败，入站媒体消息无法落库；且用户已提供原始内容 CDN 域名。
**同轮升迁移镜像**：`migration-0.0.5` 与当前 pin 相同，上游 `service-0.0.10` 未改 `migrations/`，没有可升的迁移；保持 `0.0.5` 落选。
**同轮改 agent-worker / gateway-site 去读 `markdown_address`**：worker 0.0.59 的媒体转存与关键帧本来就需要原始内容 `cdn_address`，拆分后已正确；gateway-site 0.0.3 不调用 gRPC 且只支持 12 位 key，属于另一个镜像与发布节奏，落选并保留为后续项。

## Consequences

- `https://assets.faary.ai/` 成为原始内容资产的对外入口；`PutAgentAsset` 返回的媒体/关键帧地址不再指向 `/s/` 渲染页，修复了 0.0.9 依赖 worker 0.0.59 后 `cdn_address` 无法访问的问题。
- `SaveMarkdown` 新生成的 `cdn_address` 变为 `https://assets.faary.ai/<12位key>`、`markdown_address` 为 `https://faary.ai/s/<12位key>`；旧客户端仍按 `cdn_address` 保存链接，链接域名会变化；旧 `https://faary.ai/s/<key>` 链接因 `markdown_address` 回退仍可被 `ReadMarkdown` 解析。
- 前缀是环境级配置：再次更换前缀后，旧前缀地址不再作为回退输入，需改用 `key`。
- 契约追加字段兼容 0.0.9 客户端，但消费方需更新 proto 生成代码后才能读取 `markdown_address`；`gateway-site` 仍不能渲染资产的 `/s/agent-assets/<mime 大类>/<hash>` 路径。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

只读校验（2026-12-22，本机）：

- 上游 tag 核对：`service-0.0.10` 指向 `a50eff2`（`service-0.0.9` → `90a198a`），`git diff --stat service-0.0.9..service-0.0.10 -- migrations` 为空；`migration-0.0.5` 与当前 pin 一致。
- `git diff service-0.0.9..service-0.0.10` 确认改动在 `agent_assets/implementation/server.go`、测试、生成 proto 代码、`deps/proto`、`service/main.go` / `config_test.go` 与文档；新增 `AGENT_ASSETS_MARKDOWN_PREFIX` 读取，`ReadMarkdown` 增加 `markdown_address` 回退，`PutAgentAsset` 复用 `assetAddress`。
- `kubectl kustomize namespaces/faary` 渲染成功；渲染结果中主容器镜像为 `faary/agent-assets:0.0.10`、init 仍 `faary/agent-assets-migration:0.0.5`，`AGENT_ASSETS_CDN_PREFIX=https://assets.faary.ai/`、`AGENT_ASSETS_MARKDOWN_PREFIX=https://faary.ai/s/`。
- 上游测试（`TestReadMarkdownFromMarkdownAddress` / `TestReadMarkdownCDNAddressTakesPrecedenceOverMarkdownAddress` / `TestReadMarkdownRejectsUnmatchedMarkdownAddress` / `TestAssetAddressWithoutPrefixes` / `TestNormalizePrefix` 等）在其仓库内执行；本仓库没有集成测试设施。

生产集群的 `kubectl diff -k namespaces/faary -n faary` 与真正 apply 由人用正确 context 执行。

## Related

- [0.0.9 升级 note](2026-12-22-upgrade-faary-agent-assets-put-agent-asset.md)：上一版 `PutAgentImage` 更名 `PutAgentAsset` 与 MIME 大类路径。
- [agent-worker 0.0.59 升级 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)：入站媒体与视频关键帧通过 `put_agent_asset` 使用 `cdn_address`。
- [agent-worker 0.0.60 升级 note](2026-12-22-upgrade-faary-agent-worker-0.0.60.md)：长文档资产保存改用 `markdown_address`、读取只传 `key`，媒体转存继续用原始内容 `cdn_address`。
- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务部署配置、Secret 键与环境变量表。
- [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)：`ReadMarkdown` 的 `cdn_address` 回退与旧 CDN 前缀取值。
- [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)：此前把渲染前缀切到 `https://faary.ai/s/` 的背景。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：镜像当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `agent-assets` 仓库的提交 `a50eff2` 及其 note `2026-12-22-split-cdn-and-markdown-address.md`。
