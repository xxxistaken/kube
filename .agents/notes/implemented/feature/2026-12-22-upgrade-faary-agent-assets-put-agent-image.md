# Agent Note: 升级 faary agent-assets 到 0.0.8（新增 PutAgentImage）

Status: implemented

## Problem

`faary` 的 `agent-assets` 此前 pin 主镜像 `0.0.7`、init 迁移镜像 `0.0.5`。上游 `service-0.0.7..service-0.0.8` 包含两个提交：`91b6f47` 更新 `deps/proto` 子模块到 `c642a8e`，`4957017` 新增 `PutAgentImage` RPC，让 agent 把图片字节交给服务写入 R2 并返回可供 AI provider 读取的地址。

需要判断：清单要改哪些 tag、是否涉及 schema / 环境变量 / Secret / IAM、新 RPC 是否与 0.0.7 滚动兼容、调用方是否要同轮改动，以及图片地址经现有 CDN 路由是否可读。

## Decision

1. **只升主镜像 tag**：`faary/agent-assets` `0.0.7` → `0.0.8`；init 迁移镜像保持 `0.0.5`（`service-0.0.8` 的 `migrations/` 与 `service-0.0.7` 完全相同，没有新迁移可升）。清单只改一处 `image` 与注释，`replicas`、探针、Service、环境变量与 Secret 引用都不变。
2. **`PutAgentImage` 只写 R2/S3、不写数据库**：请求 `content` 按 SHA-256 摘要做无填充 URL-safe base64（43 字符），对象 key 固定为 `agent-images/<hash>`（再叠加环境级 `S3_PREFIX`）；请求的 `mime_type` 作为对象 `Content-Type`（`BlobStore.Put` 新增 `contentType` 参数，Markdown 上传继续传 `text/markdown; charset=utf-8`）。响应 `AssetAddress.key` 是完整逻辑路径 `agent-images/<hash>`，`cdn_address` 仍由 `AGENT_ASSETS_CDN_PREFIX` + key 生成，即 `https://faary.ai/s/agent-images/<hash>`。相同内容重复上传是覆盖写入，同一 key 复用；不同 MIME、相同字节共享同一对象，后写入的 `Content-Type` 生效。
3. **请求校验**：nil 请求、空 `content`、空白 `mime_type` 返回 `InvalidArgument`；上传失败返回 `Internal`，不返回部分地址。
4. **无清单其它改动**：不新增环境变量 / Secret 键 / schema / IAM 权限（沿用 `S3_BUCKET=faary-assets` 与同一组 `agentAssetsR2*` 凭据的 `PutObject`）；proto 变更是追加式 RPC，旧客户端与旧服务端互不影响，**与 0.0.7 滚动兼容**，不需要先停旧实例，也没有 migrate 前置检查。
5. **调用方暂不动**：`agent-worker` 0.0.58 的源码里没有调用 `PutAgentImage`（只在其 `deps/proto` 生成代码中有该 RPC），`gateway-site` 0.0.3 也未调用；`agent-assets` 升级后网关 gRPC token 与地址不变。
6. **CDN 读路径的现状**：`gateway-site` 0.0.3 的 `/s/<key>` 页面只接受 12 位 base62 并固定读取 `markdown/<key>`，因此 0.0.8 返回的图片 `cdn_address`（`/s/agent-images/<hash>`）**暂不能经 `faary.ai/s/` 渲染**。后续调用图片 RPC 时需要同步让 CDN/gateway 能按 `agent-images/<hash>` 读 R2 对象（或调用方直接用 presigned URL / key）。这是上游设计已知的后续项，不阻塞本次对 0.0.8 的升级。
7. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新当前版本行并追加一条历史；`PROJECT_STRUCTURE.md` 的 agent-assets 条款补充 0.0.8 事实；`README.md` 增加 `PutAgentImage` 说明并更新 Gotenberg 段中的当前镜像版本与 note 链接；清单头注释写清新 RPC 的约定、校验与 `cdn_address` 路由现状。

## 发布步骤

- 本次只改主镜像 tag，无迁移、无 schema 变更、无滚动兼容问题。
- **apply**（人执行）：`./namespaces/faary/apply.sh`；滚动更新后新 Pod 直接 Ready。
- **验证**（只读 / 人工）：`kubectl -n faary get deploy agent-assets -o jsonpath='{..image}'` 显示 `agent-assets:0.0.8` 与 init 仍 `agent-assets-migration:0.0.5`；Pod Ready；gRPC 健康检查正常。
- **回滚**：把清单 tag 改回 `0.0.7` 再 apply 即可（无 schema 变化；0.0.8 写入的 `agent-images/` 对象不影响 0.0.7 读取 Markdown 的逻辑）。

## Alternatives considered

**同轮升迁移镜像**：`migration-0.0.5` 与当前 pin 相同，上游 `service-0.0.8` 未改 `migrations/`，没有可升的迁移；保持 `0.0.5` 落选。

**同轮推动 gateway-site 支持 `/s/agent-images/<hash>`**：`gateway-site` 的改动属于另一个镜像与发布节奏，且当前没有任何调用方使用 `PutAgentImage`；把两件事耦合同轮会把简单的服务升级变成跨服务发布。落选，记为后续项。

**把图片写入改成有数据库元数据的 Markdown 资产**：上游已评估并否决（图片只需按内容读回，不需要过期 / 列表 / 生命周期元数据）；本仓库沿用上游设计。落选。

## Consequences

- 图片地址由内容唯一确定，天然去重、调用方可复现地址；代价是不同 MIME 类型但相同字节的图片共享同一对象，后写入的 `Content-Type` 覆盖前者。
- 图片对象不会被自动删除，需要 S3 lifecycle 或后续清理策略；服务端没有图片读取 RPC，调用方依赖 `cdn_address` 或自行按 key 读取对象。
- 当前 `gateway-site` 还不支持 `/s/agent-images/<hash>`，所以图片的 `cdn_address` 在打通 CDN 路由前不能直接访问；0.0.8 未上线且当时没有调用方（后续 0.0.9 与 worker 0.0.59 的资产调用与路由现状见 [0.0.9 note](2026-12-22-upgrade-faary-agent-assets-put-agent-asset.md) 与 [0.0.59 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)）。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

只读校验（2026-12-22，本机）：

- 上游 tag 核对：`service-0.0.8` 指向 `4957017`（`service-0.0.7` → `5e6fbdf`），`git diff --stat service-0.0.7..service-0.0.8 -- migrations` 为空；`migration-0.0.5` 仍指向 `5e6fbdf`，与当前 pin 一致。
- `git diff service-0.0.7..service-0.0.8` 确认改动仅在 `agent_assets/implementation/{server,blob,s3}.go`、生成的 proto 代码、测试、`deps/proto` 与文档；`PutAgentImage` 只调用 `s.blobs.Put`，未触碰数据库。
- `kubectl kustomize namespaces/faary` 成功渲染，`agent-assets` 主容器为 `faary/agent-assets:0.0.8`，init 仍 `faary/agent-assets-migration:0.0.5`，其余字段与原来一致。
- 上游测试（`TestPutAgentImage` / `TestPutAgentImageErrors` 覆盖 key 派生、对象内容与 `Content-Type`、`cdn_address`、重复写入与错误校验）在其仓库内执行；本仓库没有集成测试设施。

生产集群的 `kubectl diff -k namespaces/faary -n faary` 与真正 apply 由人用正确 context 执行。

## Related

- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置、Secret 键与环境变量表。
- [0.0.7 升级 note](2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)：12 位 base62 资产 key 与迁移 `0.0.5`。
- [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)：`AGENT_ASSETS_CDN_PREFIX` 与 `/s/<key>` 路由现状。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：主镜像与迁移镜像的当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `agent-assets` 仓库的提交 `91b6f47`（update proto）与 `4957017`（feat: add PutAgentImage storing images in S3 by content hash）及其 note `2026-12-22-put-agent-image.md`。
- [0.0.9 升级 note](2026-12-22-upgrade-faary-agent-assets-put-agent-asset.md)：`PutAgentImage` 更名为 `PutAgentAsset`、key 增加 MIME 大类前缀（部分取代本 note 的 RPC 名称与 key 布局）。
