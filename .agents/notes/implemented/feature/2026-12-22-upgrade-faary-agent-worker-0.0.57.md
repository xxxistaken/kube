# Agent Note: 升级 faary/agent-worker 到 0.0.57（video_analyse__read_keyframe 图片 MIME 回退）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.56`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.57` 相对 `worker-0.0.56` 有 1 个提交（`013276b`，「fix s3 image content type binary/octet-stream」）：`agent-worker` 的 `VideoAnalyseContext` 提供 `video_analyse__read_keyframe` 工具，读取关键帧时先对 S3 对象做 `HeadObject`，再以 `head.content_type or "image/jpeg"` 作为 `Content.from_uri` 的 `media_type`。若上传时对象被标成 `binary/octet-stream` 等非图片类型，工具会把关键帧以非图片 MIME 交给模型，模型侧无法按图片处理（或直接拒绝）。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.56` 升到 `0.0.57`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.57` 与 `migration-0.0.8` 之间没有新的 migration 提交，无需改 init 容器镜像。
3. **清单除 tag 外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化，`facilities` 覆盖键无需改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.57 的行为（`xxx.agent`，`worker-0.0.56..worker-0.0.57`，1 个提交）

- **`013276b`**：`src/xxxistaken_agent/harness/video_analyse_task.py` 的 `_read_keyframe` 改为仅在 `head.content_type is not None and head.content_type.startswith("image/")` 时透传该类型，否则回退 `image/jpeg`。
- 只改 `video_analyse__read_keyframe` 返回的 `Content` 的 `media_type` 选取逻辑，工具参数、S3 读写、activity 与 workflow 命令序列均未变；`VideoAnalyseContext` 由 dispatcher 与 worker workflow 使用（`src/xxxistaken_agent/schedule/workflows/dispatcher.py` / `worker.py`），但都是 workflow 内确定性的纯计算变更，不改变 history。
- 升级基于 `worker-0.0.56..worker-0.0.57` 的 tag 差异；源码工作区当时有未提交的其它修改（`schedule/activities/storage_activities.py`），不属于该 tag，也不随镜像发布。

### 发布注意

- **无需 drain / terminate**：workflow 命令序列、activity 输入输出与 session 结构均未变化，在途 workflow 可被新 worker 继续处理。
- **7 份 Deployment 同镜像一起滚动**：`imagePullPolicy: IfNotPresent`，新 tag 会重新拉取镜像。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.57` 滚动完成、migration init 仍为 `0.0.8`；用一次视频分析让模型调用 `video_analyse__read_keyframe`，确认关键帧图片能被模型正常读取。

## Alternatives considered

- **只升 `agent-worker-dispatcher` / `agent-worker-worker`**：使用该工具的 workflow 只有这两个，但同一镜像被七个进程共用，按历史约定七份清单同一 tag，避免版本漂移与后续误判。落选。
- **不升，保留 0.0.56**：0.0.57 是单行 MIME 回退修复，无清单风险、无 schema 变化，直接跟随源码最新 tag。落选。

## Consequences

- 七份 Deployment 换 tag 后因 `imagePullPolicy: IfNotPresent` 会重新拉取镜像。
- 关键帧对象即使被标为 `binary/octet-stream`，也会按 `image/jpeg` 交给模型；已是 `image/*` 的对象行为不变。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.56..worker-0.0.57` 为单个提交 `013276b`；`git diff --stat` 只涉及 `video_analyse_task.py`（6 行增 1 行删）；最新 migration tag 仍为 `migration-0.0.8`。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.57`，`agent-worker-migration` 保持 `0.0.8`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过（七处 `agent-worker:0.0.57` 与一处 `agent-worker-migration:0.0.8`）；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.56（上一版本，Temporal workflow sandbox 导入修复）](2026-12-22-upgrade-faary-agent-worker-0.0.56.md)
- [agent-worker 0.0.50（引入 video_analyse 工具与存储桶拆分）](2026-12-21-upgrade-faary-agent-worker-0.0.50.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.57` tag（`013276b`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
