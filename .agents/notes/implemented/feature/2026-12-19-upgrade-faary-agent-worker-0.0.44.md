# Agent Note: 升级 faary/agent-worker 到 0.0.44（storage_cache 修复视频分析 payload 超限、精简 VideoAnalyseResult）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.43`，migration 为 `0.0.6`。0.0.43 的 `StorageActivities.read` 在命中 `local_path` 时会把本地缓存内容作为 activity 返回值交给 workflow；`VideoAnalyseWorkflow` 只需要确保本地文件存在，却用 `ActivityStorageRead(local_path=...)`，10MB 级别的输入视频被写入 Temporal local activity marker，实测触发 `WORKFLOW_TASK_FAILED_CAUSE_PAYLOADS_TOO_LARGE`、workflow task 反复重试。另外 `VideoAnalyseResult` 返回了 markdown 正文、本地路径、`json_path`、`output_dir`、`video_storage_key` 等调用方不需要的字段。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.43` 升到 `0.0.44`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。上游 `worker-0.0.44` 指向 `febf102`，相对 `worker-0.0.43` 有 `c9a2b37`、`828aa72`、`febf102` 三个提交。
2. **migration 不变，仍为 `0.0.6`**：0.0.44 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：只新增存储 activity 并精简视频分析结果模型；清单除七处 tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.44 的行为（`xxx.agent`）

- **新增 `storage_cache` local activity**：`ActivityStorageCache`（`storage_cache`）把 `key` 对应对象读到必填 `local_path`，本地已存在时跳过；不返回内容，支持可选 `bucket` 与 `quiet_fail`（key 不存在默认抛 `FileNotFoundError`）。`VideoAnalyseWorkflow._ensure_video` / `_ensure_artifact` 改用 `storage_cache`，不再通过 `storage_read(local_path=...)` 把视频/产物字节带入 workflow marker。
- **精简 `VideoAnalyseResult`**：只保留 `bucket` / `uuid` / `intermediate_key`（`intermediate/...` 存储前缀）/ `markdown_key`（`output/<uuid>.md`）；`report` activity 通过 `build_output_markdown_key(uuid)` 计算 `markdown_key`，不再返回 markdown 正文、本地路径、`json_path`、`output_dir` 或 `video_storage_key`。
- **VLM 调用链验证**：用真实 Temporal + S3 + 预签名 URL 跑通 `dev/demo.mp4` 的 `VideoAnalyseWorkflow`，`analysis.vlm` 为 `status=ok`、`ok_shots=1`、`asked_shots=1`、`whole_ok=true`、`errors=[]`；同时确认 workflow 返回新结果字段、`output/<uuid>.md` 可读、`intermediate/` 产物完整。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 需先 drain / terminate**：0.0.44 改变 `video_analyse` 队列上 workflow 的命令序列（`storage_read` 换成新增的 `storage_cache`）与返回结果结构；其它队列（dispatcher / guest / worker / crontab-dispatcher）的 workflow 命令序列不变，无需 drain。
- **0.0.43 不应直接 apply**：0.0.43 的视频分析 workflow 会稳定触发 `PAYLOADS_TOO_LARGE`；本次直接跳到 0.0.44。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout，重点看一次带 VLM 的视频分析在 Temporal UI 中能看到 model activity 的输入输出且 workflow 返回 `bucket` / `uuid` / `intermediate_key` / `markdown_key`。

## Alternatives considered

**只升 `agent-worker-video-analyse` 一份清单**——七份清单是同一个镜像、七个进程共用同一份代码；只改 video-analyse 会让共享的存储 activity 与结果模型出现版本漂移。落选。

**保留 `VideoAnalyseResult` 的旧字段并只新增 `storage_cache`**——调用方不需要 markdown 正文与本地路径，返回正文还会把报告内容放进 workflow payload；按上游精简结果模型。落选。

**把 `migration` 顺手也改个 tag**——0.0.44 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线。落选。

## Consequences

- 视频分析 workflow 不再因本地缓存内容进入 local activity marker 触发 payload 超限；需要确保本地文件存在的调用统一使用 `storage_cache`，`storage_read` 保留返回内容的语义。
- `VideoAnalyseResult` 只含 `bucket` / `uuid` / `intermediate_key` / `markdown_key`，调用方按 key 读取最终报告与中间产物。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- `video_analyse` 队列在途 workflow 需要先 drain / terminate，否则滚动更新后重放失败。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.43..worker-0.0.44`（`c9a2b37`、`828aa72`、`febf102`），`worker-0.0.44` tag 指向 `febf102`。
- 清单侧核对 `grep -rn 'agent-worker:0.0.44' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`kubectl create --dry-run=client` 与 `git diff --check` 通过。

## Related

- [agent-worker 0.0.43（上一版本，VLM 回到 workflow 与存储 activity 固定 S3）](2026-12-19-upgrade-faary-agent-worker-0.0.43.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.44` tag（`febf102`）
- 上游 note `.agents/notes/implemented/bug-fix/2026-12-19-storage-cache-activity.md`（跨仓库，无法用相对链接）
- [agent-worker 0.0.46（stage activity 自行恢复本地输入，移除 workflow 侧 storage_cache / storage_write 调度）](2026-12-19-upgrade-faary-agent-worker-0.0.46.md)（部分取代本 note 中 workflow 依赖 `storage_cache` 准备本地文件的做法）
