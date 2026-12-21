# Agent Note: 升级 faary/agent-worker 到 0.0.51（视频分析 activity 结果按模型校验、child workflow id 带 uid）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.50`，migration 为 `0.0.6`。上游 `xxx.agent` 的 `worker-0.0.51` 相对 `worker-0.0.50` 有两个提交，其中 `28029a7` 修复了 0.0.50 的一个功能缺陷：视频分析 worker 使用 `pydantic_data_converter`，但 `ActivityInvoke.invoke()` 没有传 `result_type`，activity 返回的结果被还原成普通 `dict`；`ActivityInvoke.validate_ret()` 默认直接返回原值，`VideoAnalyseWorkflow` 拿到 `acquired` 后访问 `acquired.work_dir` 抛出 `'dict' object has no attribute 'work_dir'`，子 workflow 以 `success=False` 返回，视频分析在 acquire 之后立刻失败。另一个提交 `402c196` 把 `video_analyse__run` 启动的 child workflow id 从 `video-analyse-<workflow.uuid4()>` 改为 `video-analyse-<uid>-<workflow.uuid4()>`，把当前会话 uid 写进 id 以便区分用户、便于按 uid 定位。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.50` 升到 `0.0.51`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **清单只换 tag**：没有新的 CLI 参数、环境变量、Secret 键或 IAM 权限变化。
3. **migration 不变，仍为 `0.0.6`**：0.0.51 没有 schema 变更，最新 migration tag 仍是 `migration-0.0.6`。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.51 的行为（`xxx.agent`，`worker-0.0.50..worker-0.0.51`，2 个提交）

- **视频分析 activity 结果按 pydantic 模型校验**（`28029a7`）：`harness/video_analyse/schedule/activity_models.py` 中所有返回模型结果的 `ActivityInvoke` 子类（`ActivityVideoAnalyseAcquire`、`Probe`、`Visual`、`Audio`、`Speech`、`Ocr`、`Classify`、`VlmInputs`、`Report`、`Cleanup`）覆盖 `validate_ret(data)`，用各自返回类型的 `model_validate(data)` 转成 pydantic 模型；返回 `None` 的 `Fetch` / `Restore` / `Publish` 无需处理。与 `schedule/activities/__init__.py` 里其它 `ActivityInvoke` 保持同一约定。修复后 `VideoAnalyseWorkflow` 拿到的 `acquired`、各 stage result、`vlm_inputs`、`report` 等均为对应模型，0.0.50 中「acquire 之后立刻失败」的问题消失。
- **child workflow id 带 uid**（`402c196`）：`harness/video_analyse_task.py` 的 `_analyse_video` 注入 `ctx: FunctionInvocationContext`，用 `get_context_uid(ctx)` 取当前会话 uid，child workflow id 由 `video-analyse-<workflow.uuid4()>` 改为 `video-analyse-<uid>-<workflow.uuid4()>`；工具参数与返回不变。

### 发布注意

- **在途 workflow**：`video_analyse__run` 的 child workflow id 是 workflow 命令的一部分，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 若已调用过该工具，旧 history 重放到新代码会因 id 变化报非确定性错误，发布前先 drain / terminate 这些 workflow（未调用过视频分析工具的无需）。`video-analyse` 队列在途 `VideoAnalyseWorkflow` 的命令序列没有变化，且 `validate_ret` 只影响返回值的客户端解析，无需 drain；0.0.50 下已因 dict 错误失败关闭的实例不会因此恢复。
- **视频分析恢复可用**：0.0.50 中 acquire 后立刻失败的视频分析在 0.0.51 修复；不需要改清单或配置即可生效。
- 未 apply：需由人执行 `./namespaces/faary/apply.sh`，apply 前先在 Temporal 处理调用过 `video_analyse__run` 的在途 workflow；apply 后验证七份 Deployment 都以 0.0.51 启动（activities 的 init 迁移仍是 0.0.6）。

## Alternatives considered

- **只升 video-analyse 或 dispatcher / worker**：同一镜像被七个 Deployment 共用，且 child workflow id 的生成方（dispatcher / worker 的 `video_analyse__run`）与执行方（video-analyse）版本需要一致；按仓库约定七份一起升。落选。
- **同轮升级 migration 或修改清单**：0.0.51 没有 schema、CLI、环境变量、Secret 或 IAM 变化，无需改清单其它内容。落选。

## Consequences

- 视频分析在 0.0.50 中 acquire 后即失败的问题由 0.0.51 修复；`VideoAnalyseWorkflow` 拿到的 activity 结果都是 pydantic 模型。
- 以后为视频分析新增返回模型的 activity 时，必须同时覆盖 `validate_ret`，否则仍会拿到 `dict`。
- 在途调用过 `video_analyse__run` 的 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 在滚动窗口内若未 drain，旧 history 重放到新代码会报非确定性错误；`video-analyse` 队列的 `VideoAnalyseWorkflow` 无需 drain。
- 七份 `agent-worker` Deployment 的 tag 需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.50..worker-0.0.51` 为 `402c196` 与 `28029a7` 两个提交；`git diff --stat` 只涉及 `video_analyse/schedule/activity_models.py`、`harness/video_analyse_task.py` 与 `.agents/notes/` 文档；`migration-0.0.6` 与 `worker-0.0.51` 之间 `migrations/` 无改动，最新 migration tag 仍为 `migration-0.0.6`。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.51`，`agent-worker-migration` 仍 `0.0.6`；环境变量、Secret、探针与资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.50（上一版本，存储桶参数拆分与视频分析工具）](2026-12-21-upgrade-faary-agent-worker-0.0.50.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.51` tag（`402c196`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
