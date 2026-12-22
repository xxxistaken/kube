# Agent Note: 升级 faary/agent-worker 到 0.0.58（S3 Content-Type 推断、视频分析 stage activity 自包含）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.57`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.58` 相对 `worker-0.0.57` 有 2 个提交（`434fbcc`、`20afc00`）：

- `434fbcc`（Set inferred Content-Type when uploading to S3）：`StorageActivities` 上传对象时不设置 `ContentType`，关键帧等图片被存成 `binary/octet-stream`，预签名 URL 与 `storage_head_object` 拿不到正确图片类型。
- `20afc00`（fix: make video analyse stage activities self-sufficient）：0.0.57 线把视频分析 stage 拆成 restore → compute → publish 三个 local activity。已完成的 local activity marker 在换机重放时不会重新执行，导致新 worker 的 `/tmp/video_analyse/<uuid>` 为空、stage 读取上一阶段文件报 `FileNotFoundError`（与 0.0.44/0.0.45 的问题同类）。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.57` 升到 `0.0.58`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.58` 与 `migration-0.0.8` 之间没有新的 migration 提交，无需改 init 容器镜像。
3. **清单除 tag 外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化，`facilities` 覆盖键无需改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.58 的行为（`xxx.agent`，`worker-0.0.57..worker-0.0.58`，2 个提交）

- **`434fbcc`**：`schedule/activities/storage_activities.py` 新增 `_guess_content_type()`，`_write()` 新增可选 `content_type` 参数，未显式传入时按 key 扩展名用 `mimetypes.guess_type` 推断并写入 `put_object(ContentType=...)`，推断失败则保持不传；`upload_file()` 新增可选 `content_type` 透传。`storage_write` / `storage_read` 等所有经 `_write` 的上传都按扩展名自动带类型（`.jpg` → `image/jpeg`、`.json` → `application/json` 等）。`ActivityStorageWrite` schema 不变。已有 S3 对象不会被回填，需要重新上传或分析。
- **`20afc00`**：每个视频分析 stage 改回单个自包含 async local activity，内部按需 `StorageActivities.ensure_local` 恢复视频与上一阶段 `.stages/*.json`，用 `loop.run_in_executor(executor, ...)` 把 ffmpeg/ASR/OCR 等阻塞计算交给注入的 `activity_executor`，完成后直接 `upload_file` 上传产物；删除 `ActivityVideoAnalyseRestore` / `ActivityVideoAnalysePublish` / `VideoAnalyseUpload` 与对应 local activity（activity 数 13 → 11），`cleanup` 仍为 sync activity。`run_worker()` 新增 `create_activity_executor()` 与可选 `activity_executor` 参数；`worker/video_analyse.py` 创建同一个线程池并同时传给 `run_worker()` 与 `VideoAnalyseActivities(executor=...)`。`VideoAnalyseActivities._ensure_local` 按本地路径加 `asyncio.Lock`，避免并行启动的 audio / speech 在新 worker 上同时下载同一视频产生写入竞争。
- 两个提交都不改 CLI 参数、环境变量、Secret 或 IAM；`migration` 最新 tag 仍为 `migration-0.0.8`。

### 发布注意

- **`video-analyse` 队列需 drain / terminate 在途 `VideoAnalyseWorkflow`**：0.0.58 改变了该 workflow 的 activity 调用序列与 activity 参数（移除 restore / publish，stage model 增加 `bucket` / `output_key` / `video_storage_key` 等字段），旧 history 用新代码重放会报非确定性错误。其它队列（`dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `crontab-dispatcher-*`）的 workflow 命令序列未变，无需 drain。
- **7 份 Deployment 同镜像一起滚动**：`imagePullPolicy: IfNotPresent`，新 tag 会重新拉取镜像。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.58` 滚动完成、migration init 仍为 `0.0.8`；用一次视频分析确认 stage 能在任意 worker 重放并完成，关键帧对象在 S3 上的 `Content-Type` 为 `image/jpeg`。

## Alternatives considered

- **只升 `agent-worker-video-analyse`**：Content-Type 推断影响所有用 `StorageActivities` 上传的进程，且同一镜像被七个进程共用，按历史约定七份清单同一 tag，避免版本漂移。落选。
- **不升，保留 0.0.57**：0.0.58 修复了换机重放本地文件丢失与图片 Content-Type 两个线上可见问题，无 schema 变化，直接跟随源码最新 tag。落选。

## Consequences

- 七份 Deployment 换 tag 后因 `imagePullPolicy: IfNotPresent` 会重新拉取镜像。
- 所有经 `StorageActivities` 上传的新对象带按扩展名推断的 Content-Type；旧对象保持原样。
- 视频分析 stage 可在 worker 重启 / 容器迁移 / 滚动更新后于任意 worker 重试，不依赖旧 worker 的 `/tmp`；每次重试会重新恢复并幂等覆盖同一批 S3 key。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.57..worker-0.0.58` 为 `434fbcc` 与 `20afc00` 两个提交；`git diff --stat` 涉及视频分析 stage / workflow / activity models、`storage_activities.py`、`worker/__init__.py`、`worker/video_analyse.py` 及文档；最新 migration tag 仍为 `migration-0.0.8`。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.58`，`agent-worker-migration` 保持 `0.0.8`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过（七处 `agent-worker:0.0.58` 与一处 `agent-worker-migration:0.0.8`）；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.57（上一版本，图片 MIME 回退）](2026-12-22-upgrade-faary-agent-worker-0.0.57.md)
- [agent-worker 0.0.50（引入 video_analyse 工具与存储桶拆分）](2026-12-21-upgrade-faary-agent-worker-0.0.50.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.58` tag（`20afc00`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
