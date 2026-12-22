# Agent Note: 升级 faary/agent-worker 到 0.0.55（Gemini thought summary）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.54`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.55` 相对 `worker-0.0.54` 有 1 个提交（`88a6e28`）：Gemini 客户端未请求 thought summary，模型返回的思考过程不会作为 `text_reasoning` 进入 session，调试与回放时看不到推理摘要。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.54` 升到 `0.0.55`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.55` 与 `migration-0.0.8` 之间没有新的 migration 提交，无需改 init 容器镜像。
3. **清单除 tag 外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化，`facilities` 覆盖键无需改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.55 的行为（`xxx.agent`，`worker-0.0.54..worker-0.0.55`，1 个提交）

- **`88a6e28`**：`MiscActivities.create_chat_options` 为 Gemini 的 `thinking_config` 增加固定字段 `include_thoughts=True`，请求返回 thought summary；`agent_framework_gemini` 把这些 part 解析成 `text_reasoning` Content。Generative Language 的 `generate_content` 没有 `thinking_summaries` 字段（那是 Interactions API 的参数名）。其余提交内容只是源码仓库 note 与 `PROJECT_STRUCTURE.md` 的描述更新。
- 只有 `AI_CLIENT=gemini` 的进程（dispatcher / guest / worker）行为变化；openai 路径与其它入口（activities / crontab-dispatcher / video-analyse / bridge）不受影响，但同一镜像仍七份一起升。

### 发布注意

- **无需 drain / terminate**：没有 workflow 命令序列变化；Gemini options 只通过 local activity 结果进入 history，旧在途 workflow 重放使用已记录结果，新 run 才带 `include_thoughts=True`。
- **费用与 session 体积**：thought summary 按输出 token 计费并作为 `text_reasoning` 进入 session 历史；框架回放时不重新发给模型，不增加输入 token。当前没有读取 Gemini `text_reasoning` 的消费方，用户可见回复不变。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.55` 滚动完成、migration init 仍为 `0.0.8`；若线上使用 Gemini，跑一轮对话确认日志/响应中出现 thought summary 且普通回复正常。

## Alternatives considered

- **只升 dispatcher / guest / worker（实际调用模型的进程）**：同一镜像被七个进程共用，按历史约定七份清单同一 tag，避免版本漂移与后续误判。落选。
- **不升，保留 0.0.54**：Gemini thought summary 只影响可观测性与调试，但升级无清单风险、无 schema 变化，直接跟随源码最新 tag。落选。

## Consequences

- Gemini 模型调用返回包含 `text_reasoning` 的响应，session history / workflow history 与 S3 session 体积可能增大，输出 token 成本相应上升；不改变用户可见回复。
- 七份 Deployment 换 tag 后因 `imagePullPolicy: IfNotPresent` 会重新拉取镜像。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.54..worker-0.0.55` 为单个提交 `88a6e28`；diff 只涉及 `misc_activities.py`（Gemini options 加 `include_thoughts=True`）与源码仓库文档；最新 migration tag 仍为 `migration-0.0.8`。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.55`，`agent-worker-migration` 保持 `0.0.8`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过（七处 `agent-worker:0.0.55` 与一处 `agent-worker-migration:0.0.8`）；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.54（上一版本，trigger 有序内容项；已提交未部署）](2026-12-22-upgrade-faary-agent-worker-0.0.54.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.55` tag（`88a6e28`）与 note `2026-12-04-think-level-chat-options`
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
