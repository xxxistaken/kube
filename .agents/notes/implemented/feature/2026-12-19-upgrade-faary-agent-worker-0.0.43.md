# Agent Note: 升级 faary/agent-worker 到 0.0.43（视频分析 VLM 回到 workflow、存储 activity 固定 S3）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 仍 pin 在 `agent-worker:0.0.42`，migration 为 `0.0.6`。上游 `worker-0.0.43`（tag 指向 `e9d17fc`，相对 `worker-0.0.42` 有 `f725654`、`e9d17fc` 两个提交）有两组变化：

- 0.0.42 把视频分析的 VLM 调用放进 local activity `video_analyse_vlm`，但在 activity 内无法使用只在 workflow 内可用的 `NamedTemporalChatClient`，模型调用的输入输出也不进入 Temporal history / model activity，难以排查。图片字节当时是为了避开 Temporal payload 上限才不放进 workflow；关键帧改用 S3 预签名 URL 引用后，payload 里只有 URL，可以恢复标准的模型 activity。
- 存储经 `StorageDriver` 抽象后只剩 `S3StorageDriver` 一个实现，`FSStorageDriver` 只用于本地验证却留在提交代码里；`s3_read` / `s3_write` 与 `storage_read` / `storage_write` 语义重复，且 video analyse 不能为常规读写指定 bucket。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.42` 升到 `0.0.43`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.43 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：0.0.43 只改 worker 内部装配与视频分析 workflow，复用现有 `S3_BUCKET` 与 `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`；清单除七处 tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.43 的行为（`xxx.agent`）

- **VLM 调用回到 workflow**：删除 local activity `video_analyse_vlm`（`ActivityVideoAnalyseVlm`）与参数模型 `VideoAnalyseVlmResult`，`VideoAnalyseActivities.activities` 不再包含 `vlm`。`VideoAnalyseWorkflow` 在 `vlm=True` 时先为每个关键帧调用新增 local activity `ActivityStoragePreSign` 生成 S3 GET 预签名 URL（默认 15 分钟），再用 `Content.from_uri(url, media_type="image/jpeg")` 构造消息，直接通过 `NamedTemporalChatClient(AgentClientNames.video_analyse)` 发起 Temporal model activity；图片字节不再进入 workflow history / model activity payload，模型输入输出可在 Temporal UI 查看，重试沿用默认的 `MODEL_CALL_MAX_ATTEMPTS = 10`。`video_analyse_vlm_inputs` 仍返回请求元数据与相对图片路径，调用前仍用 `ActivityStorageRead(local_path=...)` 确保本地文件存在；单请求失败仍只记 error、不使整个分析失败，usage 上报不变。
- **存储 activity 固定 S3**：移除 `StorageDriver` 抽象与 `FSStorageDriver` / `S3StorageDriver`，`StorageActivities` 直接持有 aioboto3 S3 客户端与默认 `bucket`；删除 `s3_read` / `s3_write`（`ActivityS3Read` / `ActivityS3Write`）。`ActivityStorageRead` / `ActivityStorageWrite` / `ActivityStorageRename` 新增可选 `bucket`（不传用 worker 默认 bucket），`storage_read` 的 `dest_path` 被本地缓存字段 `local_path` 取代（读取优先命中本地并回写、写入与 S3 双写），新增 `storage_pre_sign`；`storage_read` / `storage_write` / `storage_rename` 的重试策略改为 `maximum_attempts=1`。
- **worker 装配**：使用存储的 `activities` / `dispatcher` / `guest` / `worker` / `video_analyse` 改为直接 `StorageActivities(s3_client=..., bucket=...)`；`crontab-dispatcher` 与 `bridge` 本就不使用存储 activity。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 需先 drain / terminate**：0.0.43 改变了 `video_analyse` 队列上 workflow 的命令序列（移除 local activity `video_analyse_vlm`，新增 `storage_pre_sign` 与模型 activity，`storage_read` 入参由 `dest_path` 改为 `local_path`），旧 history 用新代码重放会报非确定性错误。`dest_path` 只有 0.0.42 的 `VideoAnalyseWorkflow` 使用；dispatcher / guest / worker / crontab-dispatcher 的 workflow 只传 `key` 等未变字段，命令序列不变，无需 drain。
- **VLM provider 必须能访问 S3 endpoint**：关键帧只以预签名 GET URL 交给模型 provider，worker 侧不再把图片字节编码后发给模型。provider 需能访问该 S3 endpoint，且调用需在预签名 URL 有效期（默认 15 分钟）内完成；不可达或过期会使该请求失败并写入 `analysis.vlm.errors`，不会让整个分析失败。S3 仍用 SA `agent-worker` 的 Pod Identity，规则不变。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout，重点看一次带 VLM 的视频分析在 Temporal UI 中能看到 `video_analyse` model activity 的输入（预签名 URL）与输出。

## Alternatives considered

**只升 `agent-worker-video-analyse` 一份清单**——七份清单是同一个镜像、七个进程共用同一份代码；只改 video-analyse 会让共享的存储 activity 模型与 worker 装配出现版本漂移。落选。

**把 `migration` 顺手也改个 tag**——0.0.43 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线。落选。

**保留 `video_analyse_vlm` 同时再加预签名 URL 路径**——同一个模型调用存在两套入口，且上游已删除 local activity 与 `VideoAnalyseVlmResult`，跟随上游删除即可。落选。

**在清单里为预签名 URL 增加 endpoint / 公网配置**——`StorageActivities` 仍走 aioboto3 默认凭据链与 region，没有暴露 endpoint 配置；S3_BUCKET 与 SA 权限保持不变。落选。

## Consequences

- 视频分析 VLM 调用重新成为 Temporal model activity，输入输出可在 history / Temporal UI 查看；关键帧只以预签名 URL 进入 payload，不再有 `PAYLOADS_TOO_LARGE` 风险，但 provider 需能访问 S3 endpoint 且 URL 不能过期。
- `FSStorageDriver` / `StorageDriver` 与 `s3_read` / `s3_write` 从 worker 中移除；所有存储 activity 固定走 S3，`storage_read` / `storage_write` / `storage_rename` 可选 `bucket`，`storage_pre_sign` 生成 GET 预签名 URL。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- `video_analyse` 队列在途 workflow 需要先 drain / terminate，否则滚动更新后重放失败；其它队列无需 drain。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.42..worker-0.0.43`（`f725654`、`e9d17fc`）与 `git diff --stat worker-0.0.42..worker-0.0.43`。
- 清单侧核对 `grep -rn 'agent-worker:0.0.43' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`kubectl create --dry-run=client` 与 `git diff --check` 通过。

## Related

- [agent-worker 0.0.42（上一版本，视频分析存储分层与内置 ffmpeg）](2026-12-19-upgrade-faary-agent-worker-0.0.42.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.43` tag（`e9d17fc`）
- 上游 note `.agents/notes/implemented/architecture/2026-12-19-video-analyse-vlm-in-workflow.md` 与 `.agents/notes/implemented/simplification/2026-12-19-storage-activities-s3-only.md`（跨仓库，无法用相对链接）
