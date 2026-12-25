# Agent Note: 升级 faary agent-worker 0.0.67、agent-assets 0.0.12 与 gateway-site 0.0.4（视频预览）

Status: implemented

## Problem

`faary` 当前 pin 的是 `agent-worker` `0.0.66`（迁移镜像 `0.0.10`）、`agent-assets` `0.0.11`（迁移镜像 `0.0.6`）与 `gateway-site` `0.0.3`。上游随后产出了 `worker-0.0.67`、`service-0.0.12`、`v0.0.4` 三个 tag，共同补完带货视频的预览链路：agent-assets 提供视频预览记录与查询，worker/bridge 在渲染完成时创建预览并把预览地址透传给模型，gateway-site 提供用户可见的 `/v/<key>` 预览页。

关键风险在契约：agent-assets `0.0.11` 把 `video_preview_address` 挂在共享的 `AssetAddress` 上，`0.0.12` 改为独立的 `VideoPreview(uid, job_id, video_key)` 消息，`PutVideoPreview` / `FindVideoPreview` 的请求与响应在线格式都不兼容。worker `0.0.67` 与 gateway-site `0.0.4` 按 `0.0.12` 的契约生成代码，因此必须明确升级顺序、schema 依赖与回滚边界。

## Decision

1. **agent-worker `0.0.66` → `0.0.67`，迁移镜像同轮 `0.0.10` → `0.0.11`**：七份 `agent-worker` Deployment（activities / dispatcher / guest / worker / crontab-dispatcher / video-analyse / bridge）一起换 tag；迁移镜像 `migration-0.0.11` 新增 `00013_shoppable_video_job_preview`，由 activities 的 init 容器自动 `up`。
2. **agent-assets `0.0.11` → `0.0.12`**：主镜像换 tag，迁移镜像保持 `0.0.6`（`migrations/` 没有新文件）。契约改为独立 `VideoPreview` 消息：`PutVideoPreviewRequest` 携带 `preview`、响应返回 `key` + `preview_address`；`FindVideoPreviewResponse` 返回 `preview`（不再返回地址）；`AssetAddress` 移除 `video_preview_address`。
3. **gateway-site `0.0.3` → `0.0.4`**：新增 `/v/<key>` 视频预览页，按 12 位 base62 随机 key 调 `FindVideoPreview`，再用返回的 `video_key` 拼 `AGENT_ASSETS_CDN_PREFIX`（未设置时默认 `https://assets.faary.ai/`）地址播放 mp4，不经 gateway 代理视频流。现有 `AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_GRPC_TOKEN` 从预留变为实际使用，清单不新增环境变量。
4. **发布顺序**：先让 `agent-assets:0.0.12` Ready（无迁移变更），再升 `agent-worker:0.0.67`（activities init 先应用 `00013`），最后升 `gateway-site:0.0.4`。若同一次 `apply -k` 一起滚动，旧 agent-assets Pod 仍在线期间 bridge 的 `put_video_preview` 可能因契约不兼容失败；该调用是 best-effort（只记日志、不阻塞 trigger），但这一小窗口内的完成事件不会生成预览。gateway-site 在 agent-assets 0.0.12 Ready 前访问 `/v/<key>` 会返回 500。
5. **无新环境变量 / Secret / IAM**：三处清单只换 tag、迁移镜像与头注释；`AGENT_ASSETS_VIDEO_PREFIX=https://faary.ai/v/` 已在前一版注入。`faary` 是线上单元，只交付配置与只读校验，不自动 apply。
6. **同步文档与注释**：清单注释改到 `0.0.12` / `/v/<key>` 的现状；`IMAGE_TAG_HISTORY.md` 更新当前版本并追加四条历史；`README.md`、`PROJECT_STRUCTURE.md`、`SECRETS.md` 更新调用方、迁移与预览契约；本 note 与上游相关 note 互链。

### agent-worker 0.0.67

上游 4 个提交（`3e3f3b0` update proto、`f726f9d` add agent-assets video preview activities、`e38f302` adapt agent-assets video preview to VideoPreview message、`eca3cfd` store and share shoppable video preview；`deps/proto` 更新到独立 `VideoPreview` 契约）：

- `AgentAssetsActivities` 新增 `put_video_preview` / `find_video_preview`（`activities` 队列，8s gRPC 超时；`find_video_preview` 把 `NOT_FOUND` 转 `None`，其它错误上抛）；新增 activity 模型 `VideoPreview` / `PutVideoPreviewResult`。
- migration `00013_shoppable_video_job_preview` 给 `shoppable_video_job` 增加 `preview_key` / `preview_address`（`text not null default ''`）；`ShoppableVideoJob`、`ActivityUpdateShoppableVideoJob` 与 SQL 字段同步。
- bridge 在 `record_shoppable_video_job_event` 之后、生成 trigger 之前处理预览：当任务 `status=completed`、`preview_key` 为空且 `output_r2_key` 非空时调用 `put_video_preview(uid, job_id=0, video_key=output_r2_key)`，再把返回的 `key` / `preview_address` 经 `update_shoppable_video_job` 写回任务；`job_id` 传 0 是因为本地 `job_id` 是 UUID 字符串。预览创建与写库都是 best-effort，失败只记日志、不阻塞 trigger 与 dispatcher 唤醒；重试时已有 `preview_key` 就复用。
- 完成事件 trigger 正文追加 `job_id` / `preview_address`；`shoppable_video_instructions.md` 说明分享 `preview_address`（`https://faary.ai/v/<key>` 或 `https://faary.ai/<lang>/v/<key>`，`<key>` 是末段路径）。
- 无新环境变量 / Secret / IAM；无 workflow 命令序列变化，在途 workflow 无需 drain。

### agent-assets 0.0.12

上游单个提交 `e4c67c0`（feat: use dedicated VideoPreview message for video previews，`deps/proto` 更新）：`AssetAddress.video_preview_address` 移除，新增 `VideoPreview` 消息（`uid = 1` / `job_id = 2` / `video_key = 3`）；`PutVideoPreviewRequest.preview` 与 `PutVideoPreviewResponse{key, preview_address}`、`FindVideoPreviewResponse.preview` 同步调整；存储层、`video_previews` 表与 migration 不变（仍 `0.0.6`）。与 `0.0.11` 在线格式不兼容，`0.0.12` 之前没有已上线调用方依赖该契约。

### gateway-site 0.0.4

上游两个提交（`410ae94` add video preview page for /v/<key>、`f8f4fba` auto bump patch version in docker_build.sh when no tag is given）：新增 `/[lang]/v/[key]` Server Component 预览页，key 形状非法或 RPC `NOT_FOUND` / `INVALID_ARGUMENT` 返回 404，其它 gRPC 错误抛出为 500；mp4 地址由 `video_key` 与 `AGENT_ASSETS_CDN_PREFIX`（未设置时默认生产值 `https://assets.faary.ai/`）拼出，`video_key` 按 `/` 分段编码并拒绝空段、`.`、`..`；页面输出 `noindex, nofollow` 与 `no-referrer`。`docker_build.sh` 的自动 patch+1 不改变运行时行为。

## Alternatives considered

**先升 worker/gateway，再升 agent-assets。** 否决：worker 0.0.67 的 `PutVideoPreviewRequest.preview` 与 gateway 0.0.4 的 `FindVideoPreviewResponse.preview` 都是新契约；在旧 agent-assets 0.0.11 上调用会解析失败或返回错误，预览功能不可用。必须先让 agent-assets 0.0.12 Ready。
**保持 agent-worker-migration 在 0.0.10。** 否决：0.0.67 的 bridge 写回 `preview_key` / `preview_address`、`shoppable_video__get_job` 读这两列，缺 `00013` 会直接报列不存在。
**把 `AGENT_ASSETS_CDN_PREFIX` 也写进 gateway-site 清单。** 否决：清单当前没有该变量，应用默认值就是生产值 `https://assets.faary.ai/`；需要覆盖时再加，避免不必要的清单差异。
**只换 tag 不改注释与文档。** 否决：yaml / README / SECRETS 里仍写‘gRPC 为预留’‘/v 路由尚未实现’‘AssetAddress 带 video_preview_address’，会误导排障与后续升级；本次一并改到现状。
**给升级加自动 apply / 混在自动流程里。** 否决：`faary` 不是 `development` 单元，按[应用边界](../process/2026-11-29-no-auto-apply-non-development.md)只由人确认后执行。

## Consequences

- 带货视频完成事件会多一次 `put_video_preview` 与一次 `update_shoppable_video_job` 调用，并保存随机预览 key 与预览地址；`/v/<key>` 能播放最终 mp4，未知/非法 key 404、agent-assets 不可用 500。
- 预览记录与视频对象都不自动过期，重复调用 `PutVideoPreview` 会产生多条记录与不同 key；清理策略后续再定。
- 发布需要人工保证顺序：agent-assets 0.0.12 → agent-worker 0.0.67（init 自动跑 `00013`）→ gateway-site 0.0.4；整单元一次性滚动时普通事件不受影响，但旧 agent-assets 在线窗口内的完成事件可能没有预览。
- 回滚：worker 换回 `0.0.66`、迁移镜像换回 `0.0.10`（schema 多出的两列旧 worker 不读，`migrate` 只 `up` 不回退）、gateway 换回 `0.0.3`、agent-assets 换回 `0.0.11` 即可；0.0.12 与 0.0.11 的 schema 相同，不必回退 `video_previews` 表。
- 目标 tag 已存在（`worker-0.0.67`、`service-0.0.12`、`v0.0.4`），本次未构建或推送镜像；`faary` 未 apply。

## Testing

- 上游 tag 核对：`worker-0.0.67` 指向 `eca3cfd`、`migration-0.0.11` 指向同一提交；`service-0.0.12` 指向 `e4c67c0`、`migration-0.0.6` 不变；`v0.0.4` 指向 `f8f4fba`；三者工作区干净。
- `kubectl kustomize namespaces/faary` 渲染成功：七份 agent-worker 镜像均为 `faary/agent-worker:0.0.67`，activities init 为 `faary/agent-worker-migration:0.0.11`；`faary/agent-assets:0.0.12`、init 仍 `faary/agent-assets-migration:0.0.6`；`faary/gateway-site:0.0.4`。
- `git diff --check` 通过；未对集群执行 apply 或 diff，未创建或修改任何集群对象。
- 上线时由人执行（本仓库无自动流程）：先 `kubectl --context faary-production diff -k namespaces/faary -n faary` 只读核对；随后按上述顺序 `./namespaces/faary/apply.sh`，并确认 `agent-assets` 0.0.12 Ready 后再滚 worker 与 gateway。

## Related

- [agent-worker 0.0.66 note](2026-12-25-upgrade-faary-agent-worker-0.0.66.md)
- [agent-assets 0.0.11 note](2026-12-25-upgrade-faary-agent-assets-video-preview.md)（0.0.12 取代其视频预览契约决策）
- [官网 gateway-site 迁移 note](2026-12-11-move-faary-gateway-to-eks.md)
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)、[`agent-worker-activities-deployment.yaml`](../../../../namespaces/faary/agent-worker-activities-deployment.yaml)、[`gateway-site.yaml`](../../../../namespaces/faary/gateway-site.yaml)
