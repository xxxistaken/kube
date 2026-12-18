# Agent Note: 升级 faary/agent-worker 到 0.0.46（视频分析 stage activity 自行恢复本地输入）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.45`，migration 为 `0.0.6`。0.0.42–0.0.45 的 `VideoAnalyseWorkflow` 依赖 local activity `storage_cache` / `storage_write` 在阶段之间准备和上传本地文件；workflow task 在另一个 worker 上重放时，历史中已完成的 local activity 不会重新执行，新 worker 的 `/tmp/video_analyse/<uuid>` 为空，后续 stage 会因缺少本地输入失败（0.0.44/0.0.45 线上实测 `video_analyse_audio` 读取 `.stages/visual.json` 报 `FileNotFoundError`）。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.45` 升到 `0.0.46`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。上游 `worker-0.0.46` 指向 `c3210cf`，相对 `worker-0.0.45` 只有这一个提交。
2. **migration 不变，仍为 `0.0.6`**：0.0.46 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：只调整视频分析 workflow 与 stage activity 的本地文件恢复、上传逻辑；清单除七处 tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.46 的行为（`xxx.agent`）

- **stage activity 自行恢复输入并上传产物**：`StorageActivities` 新增 `ensure_local` / `upload_file`；`video_analyse_acquire`、`probe`、`visual`、`audio`、`speech`、`ocr`、`classify`、`video_analyse_vlm_inputs`、`video_analyse_report` 运行前按需从 S3 恢复视频、stage JSON 与关键帧联系表，运行后上传本次产物（key 仍为 `<output_key>/<相对路径>`，`report` activity 另写 `output/<uuid>.md`）。
- **workflow 不再调度 `storage_cache` / `storage_write`**：`VideoAnalyseWorkflow` 删除 `_ensure_video` / `_ensure_artifact` / `_upload_artifacts` 及 workflow 侧存储步骤，只保留 `storage_target`、`storage_pre_sign`、模型 activity、`put_log` 与 `cleanup`；`storage_cache` activity 保留但当前无 workflow 调用方。
- **VLM 调用方式不变**：`storage_pre_sign` 生成关键帧预签名 URL，`NamedTemporalChatClient(AgentClientNames.video_analyse)` 发起 model activity，usage 上报不变。
- 修复后 stage activity 可在任意 worker 上重跑（从 S3 恢复输入、幂等覆盖产物），支持 worker 重启、容器迁移与滚动更新期间的恢复。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 需先 drain / terminate**：0.0.46 改变 `video_analyse` 队列上 workflow 的命令序列（移除 workflow 侧 `storage_cache` / `storage_write` local activity），旧 history 用新代码重放会报非确定性错误。其它队列（dispatcher / guest / worker / crontab-dispatcher）的 workflow 命令序列不变，无需 drain。
- **在途 `VideoAnalyseWorkflow` 不再依赖本地共享目录**：升级后跑过旧 workflow 的在途实例若要保留，需在旧 worker 上收尾或 terminate 后重跑；新实例在各 stage activity 上自给自足。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout，重点看一次视频分析在 worker 重启/滚动更新后能恢复并完成（`video_analyse_audio` 不再因本地输入缺失失败）。

## Alternatives considered

**只在 workflow 里重新调用 `storage_cache` / `storage_write`**——历史里已完成的 local activity marker 在重放时不会重新调度，新 worker 上仍没有本地文件。落选。

**把 stage 改为普通（远端）activity，仍由 workflow 准备本地文件**——本地文件随 worker 丢失的问题不变，只是换成跨进程的 activity 重试。落选。

**把上一阶段产物作为 activity 参数传给下一阶段**——`visual.json` / `ocr.json` / `breakdown.json` 可达数百 KB，长视频更大，会把大 JSON 带入 workflow history 与 payload。落选。

**使用共享卷让所有 worker 共享 `work_dir`**——需要额外共享存储与部署约束，且本地 `/tmp` 路径语义仍依赖节点挂载。落选。

## Consequences

- 视频分析不再依赖某个 worker 的本地目录跨阶段一直存在；stage activity 在任意 worker 上重跑都会从 S3 恢复输入并覆盖写入产物。
- `VideoAnalyseWorkflow` 命令序列改变，`video_analyse` 队列在途 workflow 需要先 drain / terminate，否则滚动更新后重放失败。
- `storage_cache` activity 保留（兼容、当前无 workflow 调用方），`storage_read.local_path` / `storage_write` 的既有契约不变；每次 stage 重跑会重复上传同一批 key，幂等。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- 本变更部分取代 0.0.44 中「workflow 侧用 `storage_cache` 准备本地文件」的做法，跨阶段的本地文件恢复改由各 stage activity 负责。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.45..worker-0.0.46`（仅 `c3210cf`），`worker-0.0.46` tag 指向 `c3210cf`；上游 note `.agents/notes/implemented/bug-fix/2026-12-19-video-analyse-local-file-replay.md` 记录本地 Temporal + 真实 S3 验证及 `kill -9` 恢复测试。
- 清单侧核对 `grep -rn 'agent-worker:0.0.46' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 0.0.45（上一版本，VideoAnalyseResult 加回 markdown 原文）](2026-12-19-upgrade-faary-agent-worker-0.0.45.md)
- [agent-worker 0.0.44（storage_cache 修复视频分析 payload 超限、精简 VideoAnalyseResult）](2026-12-19-upgrade-faary-agent-worker-0.0.44.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.46` tag（`c3210cf`）
- 上游 note `.agents/notes/implemented/bug-fix/2026-12-19-video-analyse-local-file-replay.md`（跨仓库，无法用相对链接）
