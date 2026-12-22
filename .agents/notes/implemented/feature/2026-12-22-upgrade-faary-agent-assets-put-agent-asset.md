# Agent Note: 升级 faary agent-assets 到 0.0.9（PutAgentImage 更名 PutAgentAsset、MIME 大类前缀）

Status: implemented

## Problem

`faary` 的 `agent-assets` 此前 pin 主镜像 `0.0.8`、init 迁移镜像 `0.0.5`。上游 `service-0.0.8..service-0.0.9` 只有一个提交 `90a198a`（feat: rename PutAgentImage to PutAgentAsset with MIME type prefix，同时把 `deps/proto` 子模块从 `c642a8e` 更新到 `b50d063` 的契约改名）：把 0.0.8 新增的 `PutAgentImage` RPC 更名为 `PutAgentAsset`，并把对象 key 从 `agent-images/<hash>` 改为带 MIME 大类前缀的 `agent-assets/<mime 大类>/<hash>`。

需要判断：清单要改哪些 tag、是否涉及 schema / 环境变量 / Secret / IAM、新 RPC 是否与 0.0.8 滚动兼容、是否有调用方需要同轮跟进，以及 `cdn_address` 路由现状。

## Decision

1. **只升主镜像 tag**：`faary/agent-assets` `0.0.8` → `0.0.9`；init 迁移镜像保持 `0.0.5`（`service-0.0.8..service-0.0.9` 的 `migrations/` 无变化，没有新迁移可升）。清单只改一处 `image` 与头注释，`replicas`、探针、Service、环境变量与 Secret 引用都不变。
2. **RPC 更名**：`PutAgentImage` → `PutAgentAsset`，请求 / 响应类型、gRPC 方法名与生成的 Go 代码一起改名；0.0.9 不再注册 `PutAgentImage` 方法，0.0.8 客户端调用旧方法名会得到 `Unimplemented`，**与 0.0.8 无滚动兼容**。
3. **对象 key 带 MIME 大类前缀**：请求的 `mime_type` 先经 `mime.ParseMediaType` 解析校验，空白或非法（如缺少 `/`）返回 `InvalidArgument`；取解析后的顶层类型（大小写与参数归一化，如 `Image/PNG; foo=bar` → `image`）作为路径段，与内容 SHA-256 的无填充 URL-safe base64（43 字符）组成对象 key `agent-assets/<mime 大类>/<hash>`（再叠加环境级 `S3_PREFIX`）。原始 `mime_type` 仍作为对象 `Content-Type`；nil 请求 / 空 `content` / 空 `mime_type` 仍返回 `InvalidArgument`，上传失败返回 `Internal`。
4. **响应与存储语义**：只写 R2/S3、不写数据库，也不分配 `assets.key`；响应的 `AssetAddress.key` 是完整逻辑路径 `agent-assets/<mime 大类>/<hash>`，`cdn_address = AGENT_ASSETS_CDN_PREFIX + key`；相同内容且相同 MIME 大类重复上传覆盖同一对象，同大类下不同具体类型（如 `image/png` 与 `image/jpeg`）但相同字节仍共享对象、后写入的 `Content-Type` 生效。
5. **无清单其它改动**：不新增环境变量 / Secret 键 / schema / IAM 权限（仍沿用 `S3_BUCKET=faary-assets` 与同一组 `agentAssetsR2*` 凭据的 `PutObject`），服务无 workflow 影响。
6. **调用方**：升级 0.0.9 时 `agent-worker` 0.0.58 与 `gateway-site` 0.0.3 都没有调用 `PutAgentImage` / `PutAgentAsset`；随后 [agent-worker 0.0.59 升级 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md) 通过 activities 的 `put_agent_asset`（入站消息媒体与视频关键帧转存）调用 `PutAgentAsset`，`gateway-site` 0.0.3 仍未调用；`agent-assets` 的 gRPC token 与地址不变。
7. **CDN 读路径现状不变**：`gateway-site` 0.0.3 的 `/s/<key>` 仍只接受 12 位 base62 并固定读取 `markdown/<key>`，0.0.9 返回的资产 `cdn_address`（`/s/agent-assets/<mime 大类>/<hash>`）**暂不能经 `faary.ai/s/` 渲染**；后续接入调用方时需同步让 CDN/gateway 支持该 key 布局（或调用方改用 presigned URL / key）。
8. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新当前版本行并追加一条历史；`PROJECT_STRUCTURE.md` 的 agent-assets 条款补充 0.0.9 事实；`README.md` 把「图片写入（0.0.8 起）」改为 0.0.9 的 `PutAgentAsset` 说明并更新 Gotenberg 段中的当前镜像版本与 note 链接；清单头注释写清 `PutAgentAsset` 的 key 布局、校验与路由现状。

## 发布步骤

- 本次只改主镜像 tag，无迁移、无 schema 变更；本次升级当时无调用方，RPC 改名不影响线上；随后 worker 0.0.59 起依赖 `PutAgentAsset`，必须先部署 `agent-assets` 0.0.9 并 Ready 再切 worker 0.0.59（见 [0.0.59 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)）。
- **apply**（人执行）：`./namespaces/faary/apply.sh`；滚动更新后新 Pod 直接 Ready。
- **验证**（只读 / 人工）：`kubectl -n faary get deploy agent-assets -o jsonpath='{..image}'` 显示 `agent-assets:0.0.9` 且 init 仍 `agent-assets-migration:0.0.5`；Pod Ready；gRPC 健康检查正常。
- **回滚**：把清单 tag 改回 `0.0.8` 再 apply 即可（无 schema 变化；0.0.8 的 `PutAgentImage` 与 0.0.9 的 `PutAgentAsset` 写入不同 key 前缀，互不影响已有 Markdown 读取）。

## Alternatives considered

**同轮升迁移镜像**：`migration-0.0.5` 与当前 pin 相同，上游 `service-0.0.9` 未改 `migrations/`，没有可升的迁移；保持 `0.0.5` 落选。

**先在 0.0.8 上兼容 `PutAgentImage` 再切调用方**：上游单仓库只有一个提交完成改名，0.0.9 已移除旧方法名；当前没有任何调用方，兼容层没有意义。本仓库跟随上游落选。

**同轮推动 gateway-site 支持 `/s/agent-assets/<mime 大类>/<hash>`**：属于另一个镜像与发布节奏，且当前没有调用方使用 `PutAgentAsset`；落选，记为后续项。

## Consequences

- 语义化 key 从 key / CDN 路径即可看出资产 MIME 大类，即使对象被 lifecycle 删除后仍可判断类型；相同内容且同大类天然去重，调用方可复现地址。
- 0.0.9 与 0.0.8 的 gRPC 服务方法不兼容：若之后有调用方，必须使用与 `agent-assets` 版本匹配的 proto 生成代码（`PutAgentImage` 在 0.0.9 上不可用）。
- 资产对象不会被自动删除，需要 S3 lifecycle 或后续清理策略；服务端没有资产读取 RPC，调用方依赖 `cdn_address` 或自行按 key 读取对象。
- 当前 `gateway-site` 还不支持 `/s/agent-assets/<mime 大类>/<hash>`，资产 `cdn_address` 在打通 CDN 路由前不能直接访问；worker 0.0.59 起把入站媒体与视频关键帧的 `cdn_address` 交给模型使用，该缺口会影响这些新媒体的读取，需后续补 gateway-site 路由或调整地址交付方式（见 [0.0.59 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)）。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

只读校验（2026-12-22，本机）：

- 上游 tag 核对：`service-0.0.9` 指向 `90a198a`（`service-0.0.8` → `4957017`），`git diff --stat service-0.0.8..service-0.0.9 -- migrations` 为空；`migration-0.0.5` 仍指向 `5e6fbdf`，与当前 pin 一致。
- `git diff service-0.0.8..service-0.0.9` 确认改动仅在 `agent_assets/implementation/server.go`、测试、生成的 proto 代码、`deps/proto` 与文档；`PutAgentAsset` 只调用 `s.blobs.Put`，未触碰数据库。
- `kubectl kustomize namespaces/faary` 成功渲染，`agent-assets` 主容器为 `faary/agent-assets:0.0.9`，init 仍 `faary/agent-assets-migration:0.0.5`，其余字段与原来一致。
- 上游测试（`TestPutAgentAsset` / `TestPutAgentAssetMimeTypePrefix` / `TestPutAgentAssetErrors` 覆盖 key 派生、对象内容与 `Content-Type`、`cdn_address`、重复写入、MIME 大类前缀与参数 / 大小写归一化、空 / 非法 `mime_type` 与上传失败）在其仓库内执行；本仓库没有集成测试设施。

生产集群的 `kubectl diff -k namespaces/faary -n faary` 与真正 apply 由人用正确 context 执行。

## Related

- [0.0.8 升级 note](2026-12-22-upgrade-faary-agent-assets-put-agent-image.md)：上一版新增 `PutAgentImage`。
- [agent-worker 0.0.59 升级 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)：worker 0.0.59 起经 activities 的 `put_agent_asset` 调用 `PutAgentAsset`，入站媒体与视频关键帧转存依赖本服务的 0.0.9。
- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置、Secret 键与环境变量表。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：主镜像与迁移镜像的当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `agent-assets` 仓库的提交 `90a198a` 及其 note `2026-12-22-put-agent-asset.md`。
