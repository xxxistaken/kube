# Agent Note: 升级 faary/agent-worker 到 0.0.45（VideoAnalyseResult 加回 markdown 原文）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.44`，migration 为 `0.0.6`。0.0.44 精简 `VideoAnalyseResult` 时去掉了 markdown 正文，调用方只能拿到 `markdown_key` 再去存储读最终报告；上游 0.0.45 将最终 Markdown 原文重新放回结果模型。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.44` 升到 `0.0.45`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。上游 `worker-0.0.45` 指向 `a13e1b8`，相对 `worker-0.0.44` 只有这一个提交。
2. **migration 不变，仍为 `0.0.6`**：0.0.45 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：只给结果模型追加字段；清单除七处 tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.45 的行为（`xxx.agent`）

- **`VideoAnalyseResult` 新增 `markdown` 字段**（默认空串）：最终 Markdown 原文，与 `analysis.md` / `output/<uuid>.md` 内容一致；其余字段仍为 `bucket` / `uuid` / `intermediate_key` / `markdown_key`。
- **`video_analyse_report` activity 填充 `markdown`**：`stages.render_report` 的返回值赋给 `analysis` 后，`VideoAnalyseResult.markdown=analysis.markdown`；workflow 代码未改，仍把结果原样返回给调用方。
- 其余与 0.0.44 相同：`storage_cache` local activity 保留，`VideoAnalyseWorkflow` 命令序列与存储布局不变。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 无需 drain / terminate**：workflow 命令序列未变，结果模型只是追加带默认值的字段（pydantic 默认忽略多余字段），新旧版本互相可读。
- **已在 0.0.44 下跑过 report activity 的在途实例**：该 activity 的结果已在历史中且没有 `markdown`，升级后 workflow 返回的 `markdown` 为空串；其它字段不受影响。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout，重点看一次视频分析的 workflow 结果包含非空 `markdown`。

## Alternatives considered

**只升 `agent-worker-video-analyse` 一份清单**——七份清单是同一个镜像、七个进程共用同一份代码；只改 video-analyse 会让共享的存储 activity 与结果模型出现版本漂移。落选。

**停留在 0.0.44，让调用方按 `markdown_key` 自行读取报告**——上游已把正文放回结果模型以简化调用方，跟随上游。落选。

**把 `migration` 顺手也改个 tag**——0.0.45 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线。落选。

## Consequences

- `VideoAnalyseWorkflow` 的结果重新包含 `markdown` 正文，调用方无需再按 `markdown_key` 读一次存储即可拿到报告原文；`output/<uuid>.md` 备份仍写入。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- 升级前已在 0.0.44 下完成 report activity 的在途视频分析 workflow 返回的 `markdown` 为空串，需要正文时按 `markdown_key` 读取。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.44..worker-0.0.45`（仅 `a13e1b8`），`worker-0.0.45` tag 指向 `a13e1b8`。
- 清单侧核对 `grep -rn 'agent-worker:0.0.45' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 0.0.44（上一版本，storage_cache 修复视频分析 payload 超限与精简 VideoAnalyseResult）](2026-12-19-upgrade-faary-agent-worker-0.0.44.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.45` tag（`a13e1b8`）
