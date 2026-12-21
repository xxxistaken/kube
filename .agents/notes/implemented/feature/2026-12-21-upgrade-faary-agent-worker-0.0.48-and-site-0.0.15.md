# Agent Note: 升级 faary/agent-worker 到 0.0.48 与 facilities/site 到 0.0.15（account-launch 技能、视频分析分享链接下载）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.47`，migration 为 `0.0.6`；`facilities` 的 `site` pin 在 `facilities/site:0.0.14`。上游 `xxx.agent` 的 `worker-0.0.48` 相对 `worker-0.0.47` 有 7 个提交，包含视频分析下载分享链接、工具结果图片支持、`source_system` 契约对齐以及新增第 11 个内置技能 `account-launch`；`xxx.facilities-site` 的 `v0.0.15` 同步补上了该技能的 facilities 覆盖键，站点白名单不再与 `FacilitiesKey` 漂移。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.47` 升到 `0.0.48`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **`facilities` 的 `site` 从 `facilities/site:0.0.14` 升到 `0.0.15`**：只换 tag，并把清单注释里的白名单数量与技能组数改成现状；环境变量、探针、资源、安全上下文不变。
3. **migration 不变，仍为 `0.0.6`**：0.0.48 没有 schema 变更，也没有新的 migration tag。
4. **不新增环境变量 / Secret / IAM**：依赖变化（`yt-dlp`、`curl-cffi`）只进入镜像本身；视频分析下载需要能出网访问对应站点，沿用现有 NAT 出网，无清单变更。
5. **不自动 apply**：`faary` 与 `facilities` 都不是 `development` 单元，由人确认后分别执行 `./namespaces/faary/apply.sh` 与 `./namespaces/facilities/apply.sh`。

### 上游 0.0.48 的行为（`xxx.agent`，`worker-0.0.47..worker-0.0.48` 指向 `69865e3`）

- **视频分析支持分享链接解析下载**（`69865e3`）：`rea_video/util.py` 的 `fetch` 新增 `extract_media` 开关，只有 `VideoAnalyseActivities.acquire` 的 `url` 源传 `True`；先用 yt-dlp 解析 TikTok / YouTube 等分享链接，只选同时含视频轨与音频轨的完整格式（优先 mp4、短边 ≤ 720 中选长边最大且码率最高），解析失败回退为直接下载原 URL；实际下载改用 curl-cffi（`impersonate="chrome"`）流式写入 `.part` 临时文件后原子替换，HTTP 4xx/5xx 抛错。主依赖新增 `yt-dlp` 与 `curl-cffi`，`uv.lock` 同步；OCR / ASR 模型与素材下载保持直接下载（0.0.49 起下载统一改为 yt-dlp，见 [0.0.49 note](2026-12-21-upgrade-faary-agent-worker-0.0.49.md)）。
- **视频分析预签名图片过期时间改为 1 小时**（`ecbb326`）：`VideoAnalyseWorkflow` 调用 `ActivityStoragePreSign` 时显式传 `expire=timedelta(hours=1)`，避免失败重放后 15 分钟过期。
- **新增 `storage_head_object` local activity**（`27e21a8`）：输入 `key` 与可选 `bucket`，返回 `StorageItemHead`（`content_length`、可选 `content_type`），key 不存在返回 `None`，其它 S3 错误上抛；已注册进 `StorageActivities.activities`，目前没有 workflow 调用方。
- **工具结果图片支持与 AI 客户端重构**（`81d9f7d`、`1e296e8`）：新增 `worker/client_factory.py` 的 `create_ai_client_factory` 供 dispatcher / guest / worker / video-analyse 四个入口共用；Gemini 原生客户端改用 `ImageToolGeminiChatClient` 子类，把工具结果里 `uri` / `data` 图片转成 `FunctionResponse.parts`；OpenAI 的 `create_chat_options` 固定 `store=False`，避免 DeepSeek 的 `/responses` 端点因 `previous_response_id` 续写失败；无新环境变量。
- **消息 `source_system` 改为 `ai-agent`**（`b7c1e9c`）：`FixedExternalNames.source_system` 从 `agent_worker` 改为 `ai-agent`，对齐上游 message 服务按 `source_system='ai-agent'` 过滤 `ListAgentChatMessages` 的契约；`oauth_consumer_group` 仍为 `agent-worker`，历史 `agent_worker` 记录不迁移，幂等键命名空间随新值区分。
- **新增第 11 个内置技能 `account-launch`（从零起号）**（`abd863b`）：排在 `onboarding` 与 `account-diagnosis` 之间，新增 facilities 覆盖键 `override:skill-account-launch-description` / `override:skill-account-launch-instructions`（`FacilitiesKey.skill_account_launch_description` / `_instructions`）；技能在 workflow 启动时构建，已有会话要等 continue-as-new 或新建才看到。

### 上游 site 0.0.15 的行为（`xxx.facilities-site`，`v0.0.14..v0.0.15` 指向 `db05e8f`）

- 白名单按 `FacilitiesKey` 补齐 `override:skill-account-launch-description`（`short-chunk`）与 `override:skill-account-launch-instructions`（`article`），总数 29 → 31、技能 10 组 → 11 组；两键都未登记 zod schema，按任意文本放行，位置在 onboarding 技能键之后、account-diagnosis 之前。
- 同 tag 另含上游 note 文档提交；读取方是 worker 0.0.48 的 `account-launch` 内置技能，两个镜像同批发布（站点先应用也不会出错，worker 升级前只是没人读这两个键）。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 需先 drain / terminate**：workflow 侧 `ActivityStoragePreSign` 的输入新增了 `expire` 字段，滚动更新后旧 history 重放会与旧 worker 记录的命令不一致；其它队列（dispatcher / guest / worker / crontab-dispatcher / bridge）命令序列不变，无需 drain。`create_chat_options` 的输出变化只影响新 run，旧 history 仍使用记录结果。
- **新增技能需等 workflow 重启**：`account-launch` 在 workflow 启动时构建，已有会话要等下次 continue-as-new 或新建才可见。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout 与 `site` rollout，重点确认一次视频分析 `url` 源分享链接可下载完成、dispatcher 发送的消息 `source_system=ai-agent`。

## Alternatives considered

- **只升 worker、不升 site**：worker 0.0.48 新增的 `account-launch` 覆盖键会一直无法在站点编辑，白名单继续漂移；两个镜像同批发布且站点先应用无副作用。落选。
- **给 `site` 加自动同步白名单的构建步骤**：跨仓库路径不固定、描述文案与 schema 需人工判断，沿用上游的一次性补齐。落选。
- **把 migration 顺手升到同轮最新 tag**：0.0.48 没有 schema 变更，无新 migration tag；迁移只 `up`，没有理由改。落选。

## Consequences

- 视频分析可下载 TikTok / YouTube 等分享链接；依赖 yt-dlp 需随平台变化定期升级；只做本地 fixture / HTTP 服务验证，未用真实链接在线验证。
- 消息出站以 `source_system="ai-agent"` 落库，可被按 Agent 来源筛选的查询纳入；历史 `agent_worker` 记录仍不出现。
- 技能数从 10 个变为 11 个，每轮 system prompt 多一条描述；站点可编辑键变成 31 个。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.47..worker-0.0.48` 为 7 个提交，`worker-0.0.48` 指向 `69865e3`；`v0.0.14..v0.0.15` 为单个提交 `db05e8f`。
- 清单侧核对 `grep -rn 'agent-worker:0.0.48' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处、`facilities/site:0.0.15` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 与 `kubectl kustomize namespaces/facilities` 渲染通过；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.47（上一版本，视频分析统一 output key）](2026-12-19-upgrade-faary-agent-worker-0.0.47.md)
- [facilities 内部运维站点 site](2026-12-02-add-facilities-site.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.48` tag（`69865e3`）与 `xxx.facilities-site` 的 `v0.0.15` tag（`db05e8f`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)