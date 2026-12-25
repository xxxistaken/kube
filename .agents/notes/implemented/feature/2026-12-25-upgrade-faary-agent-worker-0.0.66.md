# Agent Note: 升级 faary agent-worker 到 0.0.66

Status: implemented

## Problem

`xxx.agent` 在 `worker-0.0.65` 之后合入了 2 个提交：给 `run_worker()` 增加可选的 `max_concurrent_workflow_tasks` 参数，以及把视频分析原 11 个 local activity 改为 3 个普通 activity：9 个耗时阶段合并为 `video_analyse_prepare`，`video_analyse_vlm_inputs` 与 `video_analyse_report` 也改为普通 activity 且只读 S3。这次改动改变了 `video_analyse` 队列上 workflow 的命令序列与 activity 输入模型，在途 `VideoAnalyseWorkflow` 不能直接用新代码重放；清单里关于视频分析「全部是 local activity」的注释与文档也随之过时。

## Decision

将七份 `faary` 的 `agent-worker` Deployment（activities / dispatcher / guest / worker / crontab-dispatcher / video-analyse / bridge）从 `0.0.65` 升到 `0.0.66`，`agent-worker-migration` 保持 `0.0.10`（上游这一版没有新增迁移，`migrations/` 与 `migration-0.0.10` 相同）。清单只换 tag，并把 `agent-worker-video-analyse` 头部与优雅关闭注释从 local activity 改为普通 activity 的现状描述；无环境变量、Secret、探针、资源或安全上下文变更。同步更新 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)、[`README.md`](../../../../README.md) 与 [`PROJECT_STRUCTURE.md`](../../../../PROJECT_STRUCTURE.md) 中关于视频分析的现状描述。

### `agent-worker` 0.0.66

上游 2 个提交：

- `14e9545`（`max_concurrent_workflow_tasks` param in `run_worker`）：`run_worker()` 新增可选参数并透传给 Temporal `Worker`；各 worker CLI 未暴露该参数，当前运行行为不变。
- `ea5a981`（refactor: run video analysis stages as regular activities）：把视频分析的下载 + 全部 CPU 阶段（ffmpeg/OpenCV/ASR/OCR）+ 确定性分类合并为一个普通 activity `video_analyse_prepare`（单次超时 60 分钟、`maximum_attempts=2`，`VideoTooLongError` / `VideoTooLargeError` 不重试；完成后一次性把 `.stages/*.json` / `keyframes/*` / `packaging/*` / 字幕上传到 `{output_key}/...`，`finally` 清理本地 `work_dir`）。`video_analyse_vlm_inputs` 与 `video_analyse_report` 也改为普通 activity，只依赖 S3 上的 JSON 产物；VLM 图片引用改为存储 key，由 workflow 生成预签名 URL。移除 acquire / fetch / probe / visual / audio / speech / ocr / classify / cleanup 9 个 local activity 及其模型、移除跨 worker 的本地文件恢复与路径锁逻辑。共享的毫秒级 local activity（`read_config` / `storage_pre_sign` / `put_log`）和 `VIDEO_ANALYSE_WORKFLOW_TASK_TIMEOUT`（5 分钟，保留以兼容在途父 workflow 的 child start 属性）不变。

### 外部依赖与发布注意

- **`video-analyse` 队列需 drain / terminate 在途 `VideoAnalyseWorkflow`**：命令序列发生破坏性变化（local activity marker → `ActivityTaskScheduled`、activity 模型字段改变），旧 history 用新代码重放会报非确定性错误。`dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `crontab-dispatcher-*` 队列的命令序列未变，无需 drain。
- 七份 Deployment 同一镜像一起升；无新环境变量 / Secret 键 / IAM；migration 仍 `0.0.10`，无需等待迁移。
- `faary` 不是 `development` 单元，按[非 development 不自动 apply](process/2026-11-29-no-auto-apply-non-development.md)只交付配置与只读校验，不执行 apply。

## Alternatives considered

**保持 11 个 local activity，只升 tag 不做重构。** 上游已把耗时阶段改成普通 activity，继续用旧结构会在视频分析重试与换机重放时遇到 workspace 本地文件丢失与 workflow task timeout 问题；跟随上游重构。落选。

**只换 tag、不改注释与文档。** `agent-worker-video-analyse` 注释、README 与 PROJECT_STRUCTURE 仍写「全部是本进程 local activity」，会误导排障与容量评估；本次一并改到现状。落选。

**顺手升 migration 到新版本。** 上游这一版没有新的迁移文件，`migration-0.0.10` 仍是正确 pin；无必要改动 init 镜像。落选。

## Consequences

- 视频分析的 workflow task 不再承载长计算，prepare / vlm_inputs / report 可在 Temporal UI 单独观测与重试；失败重试会重做 prepare 的本地计算（url 输入可复用上一次 attempt 上传的视频）。
- 本地临时目录只存在于 prepare 期间；worker 被强杀时残留的 `/tmp/video_analyse/<uuid>` 由容器重启清理。
- 发布前必须先处理 `video_analyse` 队列的在途 workflow；滚动窗口内旧 `video-analyse` Pod 与新 Pod 混跑时，旧 history 可能被新代码重放失败。
- 目标 tag 已存在（`worker-0.0.66`），本次未构建或推送镜像；`faary` 未 apply，需由人确认后执行。

## Testing

- `kubectl kustomize namespaces/faary` 渲染出的七份 `agent-worker` 镜像均为 `0.0.66`，`agent-worker-activities` 的 init 迁移镜像仍为 `0.0.10`。
- `git diff --check` 通过；未对集群执行 apply 或 diff，未创建或修改任何集群对象。

## Related

- [worker 部署与维护 note](2026-11-30-add-faary-agent-worker-deployments.md)
- [同批 0.0.65 升级 note](2026-12-25-upgrade-faary-agent-worker-0.0.65-and-site-0.0.19.md)
- 镜像 tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
