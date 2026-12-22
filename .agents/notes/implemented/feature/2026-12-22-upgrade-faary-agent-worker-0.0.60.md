# Agent Note: 升级 faary/agent-worker 到 0.0.60（资产工具改用 markdown_address、read 只传 key）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 此前 pin 在 `faary/agent-worker:0.0.59`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.60` 相对 `worker-0.0.59` 只有一个提交 `a4e8678`（feat: adapt agent assets markdown address），把 `deps/proto` 子模块从 `b50d063` 升到 `8d4fb1b`（agent-assets 0.0.10 的 `AssetAddress.markdown_address` 契约），以适配上一轮 [agent-assets 0.0.10 升级](2026-12-22-upgrade-faary-agent-assets-split-address.md) 把地址拆成原始内容 `cdn_address` 与网页渲染 `markdown_address` 的变更：

- 发给用户的 Markdown 保存链接应当使用渲染页面 `markdown_address`，而不是原始内容地址 `cdn_address`。
- `assets__read_markdown` 不再接收用户粘贴的整条链接交给服务端解析，而是只传资产 `key`，由模型从 Markdown 资产链接中提取 key。

需要判断：哪些 tag 要改、是否涉及 schema / 环境变量 / Secret / IAM、与 agent-assets 的版本依赖和发布顺序、是否影响在途 workflow，以及清单 / 文档如何同步。

## Decision

1. **七份主容器一起从 `faary/agent-worker:0.0.59` 升到 `0.0.60`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.59..worker-0.0.60` 的 `migrations/` 无变化，最新 migration tag 仍为 `migration-0.0.8`。
3. **清单除 tag 外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化。`activities` 早已注入 `AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_SERVICE_TOKEN`，资产工具与 media 转存复用同一套配置。
4. **依赖 agent-assets 0.0.10**：`AssetAddress.markdown_address` 从 agent-assets 0.0.10 起返回。本仓库上一变更已把 agent-assets pin 在 0.0.10，但尚未 apply；发布前必须先确认集群 `agent-assets` 已升到 0.0.10 且 Ready，否则 worker 0.0.60 的 `assets__save_markdown` 拿不到 `markdown_address`，只能返回 `key` 与 warning，用户拿不到可点击的 Markdown 链接。
5. **上游 0.0.60 的行为**（`xxx.agent`，`worker-0.0.59..worker-0.0.60`）：
   - `schedule/activities/activity_models.py` 的 `AssetAddress` 增加 `markdown_address: str = ""`；`agent_assets_activities.py` 的 `_asset_address` 同时映射 `key` / `cdn_address` / `markdown_address`，`read_markdown` 只把 `key` 写入请求的 `address.key`，不再传 `cdn_address`；`ActivityReadMarkdown` 去掉 `cdn_address` 字段。
   - `harness/assets.py` 的 `assets__save_markdown` 返回给用户的 `url` 改为 `address.markdown_address`，空时仍只给 `key` 与 warning；`assets__read_markdown` 移除 `url` 参数与 URL 校验，只接收 `key`，`NOT_FOUND` 提示改为按 key 的 not-found 文本，返回 JSON 只含 `key`（不再带 `url`）。
   - `harness/assets_instructions.md` 说明 Markdown 资产链接形态为 `https://faary.ai/s/<key>` 或 `https://faary.ai/<lang>/s/<key>`，要求模型从链接中提取 key 再调用 `assets__read_markdown`。
   - `proto/agent_assets/assets_pb2.py` / `.pyi` 随 `deps/proto` 重新生成，新增 `markdown_address` 字段；`put_agent_asset` 仍返回 `key` / `cdn_address` / `mime_type`，媒体与关键帧转存继续使用原始内容 `cdn_address`（现在指向 `https://assets.faary.ai/...`，见 agent-assets 0.0.10 note）。
6. **在途 workflow**：`assets__read_markdown` 的工具签名与 `ActivityReadMarkdown` 活动输入都改变了。`dispatch-{uid}` / `subtask-*` 的 history 若已调用过旧的 `assets__read_markdown(url=...)`（或旧 `save_markdown` 结果），新代码重放时可能因工具参数 / activity 输入不同报非确定性错误，发布前需 drain / terminate 这类 workflow；未用过资产相关工具的 workflow 无需处理。`video-analyse` 队列与 `CrontabDispatcherWorkflow` 不受影响。
7. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新当前行并追加历史；`README.md` 与 `PROJECT_STRUCTURE.md` 补充 0.0.60 的资产工具行为与 agent-assets 0.0.10 依赖；0.0.20 已实施 note 的资产工具描述同步为 `assets__read_markdown(key)` 与 `markdown_address` 链接事实。

## 发布步骤

- 只改七处主容器镜像 tag，无迁移、schema、环境变量或 Secret 变更。
- **先部署 agent-assets 0.0.10** 并确认 Ready，再 apply `faary` worker（`./namespaces/faary/apply.sh`，由人执行）；`agent-worker-activities` 等七份 Deployment 滚动更新时同一镜像一起切换。
- **验证**（只读 / 人工）：`kubectl -n faary get deploy -o wide` / jsonpath 确认七个 Deployment 都是 `faary/agent-worker:0.0.60`，`agent-worker-activities` 的 init 仍是 `faary/agent-worker-migration:0.0.8`；Pod Ready；gRPC 健康检查正常；人工验证一次 `assets__save_markdown` 返回的链接为 `https://faary.ai/s/<key>`，以及用户发来的该链接可由模型提取 key 后 `assets__read_markdown` 读回。
- **回滚**：把七份清单 tag 改回 `0.0.59` 再 apply；无 schema 变化，但回滚后 `assets__save_markdown` 会重新使用旧 `cdn_address` 链接，`assets__read_markdown` 旧参数行为也随之恢复。

## Alternatives considered

**只升 `agent-worker-activities` 或 dispatcher / worker**：同一镜像七个进程共用，按历史约定七份清单同一 tag，避免版本漂移；落选。
**同轮升 migration**：`worker-0.0.59..worker-0.0.60` 没有 migration 改动，最新 tag 仍 `migration-0.0.8`；保持 `0.0.8`。落选。
**等 agent-assets 0.0.10 先线上验证后再升 worker**：本仓库只交付清单变更，发布顺序已在步骤中明确；worker 0.0.60 对 0.0.10 有硬依赖（否则保存链接为空），因此要求先 apply agent-assets 0.0.10。落选把顺序留给运维临场判断。
**让 worker 继续把用户粘贴的整条链接交给服务端解析**：上游 0.0.60 已把工具参数收敛为 `key`，服务端仍保留 `cdn_address` / `markdown_address` 回退兼容旧调用方，但 worker 侧跟随上游只传 key；落选保留旧参数。

## Consequences

- `assets__save_markdown` 返回给用户的链接变为 Markdown 渲染页面（`https://faary.ai/s/<key>`），与 `gateway-site` 的分享页路由一致；原始媒体与关键帧仍通过 `cdn_address` 访问 `https://assets.faary.ai/...`。
- 模型读取用户分享的 Markdown 链接时需要先提取 key；指令已明确链接形态，但模型偶发传整条链接时工具会按 key 校验/查询失败并返回错误文本，不会伪造内容。
- 已保存的旧 `https://faary.ai/s/<key>` 链接仍由 gateway-site 渲染，ReadMarkdown 服务端也保留地址回退；只是 worker 工具不再使用 `url` 参数。
- 在途调用过旧资产工具的 `dispatch-{uid}` / `subtask-*` 需要 drain / terminate；其它在途 workflow 不受影响。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

只读校验（2026-12-22，本机）：

- 上游 tag 核对：`worker-0.0.60` 指向 `a4e8678`（`worker-0.0.59` → `5502667`），`git diff --stat worker-0.0.59..worker-0.0.60 -- migrations` 为空；`migration-0.0.8` 与当前 pin 一致。
- `git diff worker-0.0.59..worker-0.0.60` 确认改动仅在 `assets.py` / `assets_instructions.md`、`agent_assets_activities.py`、`activity_models.py`、`activities/__init__.py`、生成的 proto、`deps/proto` 与文档；没有 `migrations/`、CLI 或环境变量改动。
- 清单核对：七处 `faary/agent-worker:0.0.60`、一处 `agent-worker-migration:0.0.8`；`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。
- 上游提交附带的验证记录：`uv run pyrefly check` 0 errors，fake stub 冒烟验证 `_asset_address` 映射两个地址、`read_markdown` 只写 `address.key`、`save_markdown` 返回地址包含 `markdown_address`；本仓库本次未连接集群或运行应用测试。

生产集群的 `kubectl diff -k namespaces/faary -n faary` 与真正 apply 由人用正确 context 执行。

## Related

- [agent-assets 0.0.10 升级 note](2026-12-22-upgrade-faary-agent-assets-split-address.md)：提供 `markdown_address` 与原始内容 CDN `https://assets.faary.ai/`，是本版本的前置依赖。
- [agent-worker 0.0.59（上一版本）](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)：入站媒体与关键帧转存 agent-assets CDN。
- [0.0.20 升级 note](2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)：长文档 assets 工具最初接入。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：镜像当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：前置依赖服务的清单。
- 上游 `xxx.agent` 仓库的提交 `a4e8678` 与其 note `2026-12-08-assets-harness-tools.md`、`2026-12-08-agent-assets-markdown-service.md` 的同步修订。
