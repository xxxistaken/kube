# Agent Note: 升级 faary/agent-worker 到 0.0.56（Temporal workflow sandbox 导入修复）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.55`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.56` 相对 `worker-0.0.55` 有 1 个提交（`6ee103a`，`fix temporal sandbox`）：0.0.54 引入 trigger 有序内容项时，`guest.py` 在 `workflow.unsafe.imports_passed_through()` 之外新增了模块顶层的 `from xxxistaken_agent.schedule.activities.activity_models import TriggerContent`。Temporal Python workflow sandbox 重新加载 guest workflow 模块时，这个顶层 import 不在 pass-through 白名单内，且会先导入父包 `xxxistaken_agent.schedule.activities`（其 `__init__` 拉起全部 activity 及依赖），触发沙箱的受限导入校验，导致 guest workflow 无法在沙箱内加载。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.55` 升到 `0.0.56`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.56` 与 `migration-0.0.8` 之间没有新的 migration 提交，无需改 init 容器镜像。
3. **清单除 tag 外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化，`facilities` 覆盖键无需改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.56 的行为（`xxx.agent`，`worker-0.0.55..worker-0.0.56`，1 个提交）

- **`6ee103a`**：`guest.py` 删除顶层的 `TriggerContent` import，把它移进已有的 `with workflow.unsafe.imports_passed_through():` 块，与 `TriggerImageContent` / `TriggerTextContent` 等 activity 模型导入放在一起。运行时逻辑、workflow 命令序列、activity 输入输出均未变，只修正 import 的位置。
- 该顶层 import 只存在于 `guest.py`（0.0.53/0.0.54 引入）；其它 workflow 没有同类顶层 import，因此受影响的是 guest workflow 的沙箱加载。

### 发布注意

- **无需 drain / terminate**：workflow 命令序列、activity 输入输出与 session 结构均未变化；只是 import 位置修正，在途 workflow 可被新 worker 继续处理。
- **7 份 Deployment 同镜像一起滚动**：`imagePullPolicy: IfNotPresent`，新 tag 会重新拉取镜像。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.56` 滚动完成、migration init 仍为 `0.0.8`；跑一次游客对话确认 guest workflow 正常执行且 worker 日志没有 Temporal sandbox/受限导入报错。

## Alternatives considered

- **只升 `agent-worker-guest`**：同一镜像被七个进程共用，按历史约定七份清单同一 tag，避免版本漂移与后续误判。落选。
- **不升，保留 0.0.55**：0.0.56 修正 guest workflow 的沙箱导入失败，无清单风险、无 schema 变化，直接跟随源码最新 tag。落选。

## Consequences

- 七份 Deployment 换 tag 后因 `imagePullPolicy: IfNotPresent` 会重新拉取镜像。
- guest workflow 不再因顶层 import 触发 Temporal sandbox 导入校验；其它进程行为不变。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.55..worker-0.0.56` 为单个提交 `6ee103a`；`git diff --stat` 只涉及 `guest.py`（1 行 import 移位）；最新 migration tag 仍为 `migration-0.0.8`；在 `worker-0.0.55` 上只有 `guest.py` 存在顶层 `activity_models` import。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.56`，`agent-worker-migration` 保持 `0.0.8`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过（七处 `agent-worker:0.0.56` 与一处 `agent-worker-migration:0.0.8`）；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.55（上一版本，Gemini thought summary）](2026-12-22-upgrade-faary-agent-worker-0.0.55.md)
- [agent-worker 0.0.54（trigger 有序内容项，guest.py 顶层 import 的来源）](2026-12-22-upgrade-faary-agent-worker-0.0.54.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.56` tag（`6ee103a`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
