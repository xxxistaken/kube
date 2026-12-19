# Agent Note: 升级 faary/agent-worker 到 0.0.47（视频分析统一 output key）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.46`，migration 为 `0.0.6`。上游 0.0.46 的视频分析 `build_output_key()` 按输入源分别拼接存储 key（url 源 `intermediate/video_analyse/<uuid>`，s3 源 `intermediate/<key>_analyse_<uuid>`，path 源 `intermediate/<path>_analyse_<uuid>`），key 长度和字符受输入 key/路径影响，同一运行因输入源不同而布局不同，不利于定位产物和清理。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.46` 升到 `0.0.47`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。上游 `worker-0.0.47` 指向 `31c5c7c`，相对 `worker-0.0.46` 只有这一个提交。
2. **migration 不变，仍为 `0.0.6`**：0.0.47 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：只调整视频分析 workflow 计算 output_key 的逻辑；清单除七处 tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.47 的行为（`xxx.agent`）

- **`build_output_key()` 统一布局**：对 url / s3 / path 所有输入源都返回 `intermediate/video_analyse/<run_uuid>`，函数签名保留 `source` 参数以兼容调用；删除不再使用的 `ANALYSE_KEY_TAG` 常量，保留 `INTERMEDIATE_PREFIX` 与 `OUTPUT_PREFIX`。
- **产物布局**：阶段产物在 `<output_key>/<相对路径>`（如 `.stages/*.json`、`keyframes/`、`packaging/`、`analysis.md`、`analysis.json`）；path 源视频为 `intermediate/video_analyse/<uuid>/input.mp4`；url 源视频为 `intermediate/video_analyse/<uuid>.mp4`；s3 源继续直接引用原始 key；最终报告备份仍是 `output/<uuid>.md`。
- **不做旧 key 迁移**：旧运行的历史产物保持原 key，新运行全部使用新布局。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 需先 drain / terminate**：`build_output_key()` 在 workflow 代码中运行，新 worker 重放旧 history 时可能计算出新的 `output_key`，与 history 中旧的 activity 输入不一致，不能与旧 worker 混跑同一 workflow 的重放。其它队列（dispatcher / guest / worker / crontab-dispatcher）的 workflow 命令序列不变，无需 drain。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout，重点确认一次视频分析在新布局下完成（产物写入 `intermediate/video_analyse/<uuid>/...`，报告备份仍写 `output/<uuid>.md`）。

## Alternatives considered

- **去掉 `intermediate/` 前缀、把中间产物与 `output/` 合并到同一根**：保留 `intermediate/` 可明确区分运行产物与其它输出，沿用现有存储分层。落选。
- **把 Markdown 备份并入 `<output_key>/analysis.md` 并移除 `output/<uuid>.md`**：本次只改 output_key 生成逻辑，保留 `markdown_key` 返回契约。落选。
- **保留按输入源的旧 key 并在线迁移历史产物**：旧 key 布局正是问题来源，且历史产物保留即可定位，无需迁移。落选。

## Consequences

- 视频分析存储 key 不再受输入路径/key 影响，长度固定、层级清晰；`VideoAnalyseResult.intermediate_key` 现在恒为 `intermediate/video_analyse/<uuid>`。
- `video_analyse` 队列在途 workflow 需要先 drain / terminate，否则滚动更新后重放失败。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- 部分取代 0.0.46 及更早版本 note 中“output_key 按输入源拼接”的描述；`ANALYSE_KEY_TAG` 已删除，旧运行产物 key 保留。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.46..worker-0.0.47`（仅 `31c5c7c`），`worker-0.0.47` tag 指向 `31c5c7c`；上游 note `.agents/notes/implemented/simplification/2026-12-19-video-analyse-output-key.md` 记录设计取舍。
- 清单侧核对 `grep -rn 'agent-worker:0.0.47' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 0.0.46（上一版本，视频分析 stage activity 自行恢复本地输入）](2026-12-19-upgrade-faary-agent-worker-0.0.46.md)
- [agent-worker 0.0.44（storage_cache 修复视频分析 payload 超限、精简 VideoAnalyseResult）](2026-12-19-upgrade-faary-agent-worker-0.0.44.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.47` tag（`31c5c7c`）
- 上游 note `.agents/notes/implemented/simplification/2026-12-19-video-analyse-output-key.md`（跨仓库，无法用相对链接）
