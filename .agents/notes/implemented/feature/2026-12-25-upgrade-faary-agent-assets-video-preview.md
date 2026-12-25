# Agent Note: 升级 faary agent-assets 到 0.0.11（视频预览存储与查询）

Status: implemented

## Problem

`faary` 的 `agent-assets` 此前 pin 主镜像 `0.0.10`、init 迁移镜像 `0.0.5`。上游 `service-0.0.10..service-0.0.11` 有两个提交：`6e98d7e` 让 `docker_build.sh` 在省略 version 时按同类镜像已有 tag 自动 patch+1（运行时不变）；`6d74e39`（feat: add video preview storage and lookup，同步 `deps/proto` 子模块从 `8d4fb1b` 到 `1818d88`）为视频生成结果新增存储与查询能力——`AssetAddress` 追加 `video_preview_address = 4`，新增 `PutVideoPreview(uid, job_id, video_key)` 与 `FindVideoPreview(key)` 两个 RPC，迁移镜像同日产出 `migration-0.0.6`（新增 `migrations/4_video_preview`）。

需要判断：清单要改哪些 tag、是否涉及 schema / 环境变量 / Secret / IAM、新字段与 RPC 是否与 0.0.10 滚动兼容、是否有调用方需要同轮跟进，以及新增的视频预览地址前缀取值与页面路由现状。

## Decision

1. **主镜像与迁移镜像同轮升级**：`faary/agent-assets` `0.0.10` → `0.0.11`，init 迁移镜像 `faary/agent-assets-migration` `0.0.5` → `0.0.6`（上游 `service-0.0.11` 与 `migration-0.0.6` 指向同一提交 `6d74e39`，`migrations/` 只新增 `4_video_preview.up.sql` / `.down.sql`）。
2. **契约追加字段、向后兼容**：`AssetAddress` 追加 `string video_preview_address = 4`，保留字段 1–3；新增 RPC 与已有 RPC 互不影响。旧客户端忽略新字段与未知 RPC，0.0.11 与 0.0.10 可滚动共存。
3. **数据库迁移 `4_video_preview` 只新增表**：创建 `video_previews` 表（`id bigint generated always as identity primary key`、`key text not null` 配唯一索引 `uk_video_previews_key` 与约束 `ck_video_previews_key_format` `^[0-9A-Za-z]{12}$`、`uid bigint`、`job_id bigint`、`video_key text`），`down` 删表。不改存量 `assets` 数据、不要求 `assets` 表为空，也没有 `2_markdown_s3_only` / `3_short_asset_key` 那样的存量数据前提。新服务启动时不检查该表；调用 `PutVideoPreview` / `FindVideoPreview` 前需完成迁移，否则返回 `Internal`。
4. **两个新 RPC 的语义**：`PutVideoPreview` 只写数据库、不写 R2；校验 `uid > 0`、`video_key` 非空且无首尾空白，`job_id` 原样保存（允许 0）；每次生成新的 12 位 base62 随机 key（复用资产 key 的生成 / 校验规则），不按 `(uid, job_id)` 去重，也不校验 `video_key` 是否存在于对象存储。响应的 `AssetAddress` 中 `key = video_key`、`cdn_address = AGENT_ASSETS_CDN_PREFIX + video_key`、`video_preview_address = AGENT_ASSETS_VIDEO_PREFIX + 随机 key`、`markdown_address` 为空。`FindVideoPreview(key)` 按随机 key 查询，返回 `uid` 与同样构造的地址；key 为空或格式非法返回 `InvalidArgument`，格式合法但不存在返回 `NotFound`（`video preview not found`）。
5. **新增 `AGENT_ASSETS_VIDEO_PREFIX` 并设为 `https://faary.ai/v/`**：普通环境变量（非 Secret），末尾斜杠由应用归一化；经用户确认取值。`video_preview_address` 形如 `https://faary.ai/v/<12 位 base62 随机 key>`。当前仓库里还没有 `/v/<key>` 的页面路由（`gateway-site` 0.0.3 只渲染 `/s/<key>`），需后续在 `gateway-site` / Cloudflare 侧实现；前缀为空时服务仍可记录与查询，只是 `video_preview_address` 返回空字符串。
6. **无其它清单改动**：不新增 Secret 键、IAM 权限或其余环境变量；R2 仍是 `S3_BUCKET=faary-assets` 与同一组 `agentAssetsR2*` 凭据；探针、资源、Service、headless Service 不变。
7. **调用方不变**：当前没有任何调用方调用 `PutVideoPreview` / `FindVideoPreview`（`agent-worker` 0.0.66 与 `gateway-site` 0.0.3 都未调用），本次不新增调用方；`agent-worker` 现有的 `PutAgentAsset` / `ReadMarkdown` / `SaveMarkdown` 行为不受影响。
8. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新两行当前版本并追加两条历史；`README.md` 的 agent-assets 迁移列表、前缀说明、视频预览与 apply 前提同步到 0.0.11 / 0.0.6；`PROJECT_STRUCTURE.md` 的 agent-assets 环境变量与版本事实同步；初装 note 的环境变量表补上 `AGENT_ASSETS_VIDEO_PREFIX` 并链接本 note；清单头注释写清两个新 RPC、`4_video_preview` 无数据前提与 `/v/` 路由现状。

## 发布步骤

- **apply**（人执行）：`./namespaces/faary/apply.sh`（`faary` 是线上单元，按应用边界只由人确认后执行）。新 Pod 的 init 容器先跑 `migrate up` 应用 `4_video_preview`，成功后就绪接流量；0.0.11 与 0.0.10 滚动兼容，可直接滚动。
- **验证**（只读 / 人工）：`kubectl -n faary get deploy agent-assets -o jsonpath='{..image}'` 显示 `agent-assets:0.0.11` 与 `agent-assets-migration:0.0.6`；Pod Ready；gRPC 健康检查正常；数据库里已有 `video_previews` 表（`\dt video_previews` 或 `select to_regclass('public.video_previews');`）。
- **回滚**：把主镜像 tag 改回 `0.0.10`、迁移镜像改回 `0.0.5` 再 apply 即可，不必回退 schema（0.0.10 不读 `video_previews` 表，新表留着无副作用；要彻底回退可先 `migrate ... down 1` 删表，会丢视频预览记录）。删除 `AGENT_ASSETS_VIDEO_PREFIX` 后 `video_preview_address` 变空，不影响 0.0.11 的写入与查询。

## Alternatives considered

**把 `AGENT_ASSETS_VIDEO_PREFIX` 留空，等 `/v/` 路由实现后再配**：否决。用户已确认前缀取 `https://faary.ai/v/`；现在配好，后续实现路由时无需再改清单，且当前无调用方，不会产生实际 404 流量。
**复用 `https://faary.ai/s/` 作为视频预览前缀**：否决。`/s/<key>` 只按 12 位 base62 读 R2 `markdown/<key>` 渲染 Markdown 报告，`video_previews.key` 与 `assets.key` 是两套独立 key 空间，复用会让 `/s/<key>` 语义含混；且需扩展 gateway-site 按 key 查视频预览，属于另一个镜像的改动。
**同时升级 gateway-site 支持 `/v/<key>` 预览页**：否决。当前没有调用方写入视频预览记录，且属于另一个镜像 / 发布节奏；本次只做 agent-assets 升级，路由留作后续项。
**只升主镜像、保持迁移镜像 `0.0.5`**：否决。`service-0.0.11` 新增 `PutVideoPreview` / `FindVideoPreview` 依赖 `video_previews` 表；不升迁移镜像则 init 不会建表，调用新 RPC 会返回 `Internal`。
**用 RPC 参数或数据库按 `(uid, job_id)` 去重**：否决。上游语义是每次调用生成新随机 key、保留多条预览记录（同一任务可能产生多个产物）；本仓库跟随上游，不自行加唯一约束。

## Consequences

- 视频生成结果有了独立的持久化记录与用户可见的随机预览地址；`AssetAddress` 新增 `video_preview_address`，旧客户端忽略它，行为不变。
- `/v/<key>` 页面路由尚未实现，当前生成的 `video_preview_address` 在浏览器里会 404；后续需在 `gateway-site` 或 Cloudflare 侧补齐（类似 `/s/<key>` 的处理）。
- 预览记录不会自动过期或删除，重复调用 `PutVideoPreview` 会产生多条记录与不同 key；清理策略后续再定。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

只读校验（2026-12-25，本机）：

- 上游 tag 核对：`service-0.0.10` 指向 `a50eff2`、`service-0.0.11` 指向 `6d74e39`；`migration-0.0.5` 指向 `5e6fbdf`、`migration-0.0.6` 指向 `6d74e39`；`git diff --stat migration-0.0.5..migration-0.0.6 -- migrations` 只有 `4_video_preview.up.sql` / `.down.sql`；`service-0.0.10..service-0.0.11` 为 `6e98d7e`、`6d74e39` 两个提交。
- `git diff service-0.0.10..service-0.0.11` 确认改动在 `agent_assets/implementation/{server,postgres,store}.go`、测试、生成的 proto 代码、`deps/proto`、`service/main.go` / `config_test.go` / `main_test.go`、`migrations/4_video_preview.*` 与文档；`AGENT_ASSETS_VIDEO_PREFIX` 由 `service/main.go` 读取；新 RPC 不调用 R2。
- `kubectl kustomize namespaces/faary` 渲染成功：主容器镜像为 `faary/agent-assets:0.0.11`、init 为 `faary/agent-assets-migration:0.0.6`，环境变量含 `AGENT_ASSETS_VIDEO_PREFIX=https://faary.ai/v/`，其余字段不变；`kubectl apply --dry-run=client --validate=false -f <rendered>` 通过。
- 上游测试（`TestPutVideoPreview`、`TestVideoPreviewStoresAllFields`、`TestVideoPreviewWithoutPrefixes`、`TestPutVideoPreviewErrors`、`TestFindVideoPreviewErrors`、`TestMemoryStoreSaveVideoPreviewKeyCollision` 等，以及 PostgreSQL 集成子测试）在其仓库内执行；本仓库没有集成测试设施。

生产集群的 `kubectl diff -k namespaces/faary -n faary` 与真正 apply 由人用正确 context 执行。

## Related

- [0.0.10 升级 note](2026-12-22-upgrade-faary-agent-assets-split-address.md)：上一版把 `AssetAddress` 拆成 `cdn_address` 与 `markdown_address`，新增 `AGENT_ASSETS_MARKDOWN_PREFIX`。
- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置、Secret 键与环境变量表。
- [worker 0.0.67 / agent-assets 0.0.12 / gateway-site 0.0.4 note](2026-12-25-upgrade-faary-agent-worker-0.0.67-assets-0.0.12-gateway-0.0.4.md)：0.0.12 把视频预览契约改为独立 `VideoPreview` 消息（移除 `AssetAddress.video_preview_address`），并接入 worker 与 gateway-site；本 note 记录 0.0.11 的初始契约决策。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：主镜像与迁移镜像的当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `agent-assets` 仓库的提交 `6d74e39` 及其 note `2026-12-25-video-preview.md`。
