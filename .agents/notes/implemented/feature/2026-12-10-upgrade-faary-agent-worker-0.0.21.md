# Agent Note: agent-worker 0.0.21——run 链接包裹与断开连接 deadline

Status: implemented

## Problem

线上 `faary` 的 agent-worker 部署 pin 在 `faary/agent-worker:0.0.20`。源码仓库 tag `worker-0.0.21` 指向 `a1692f9`，相对 `worker-0.0.20` 只有两个 commit：

- `b92e9e5` chore(deps): bump proto submodule and raise disconnect timeout——`deps/proto` 子模块从 `7347867` 升到 `fa9bda7`（agent-assets 契约新增 `ReadMarkdownRequest.meta_only`，字段 2，追加式），并把 `UserActivities` 调 tools 的 `ActivityDisconnectAccount` 客户端 deadline 从 8s 提到 15s。
- `a1692f9` avoid send pure url trace in 'caption'——`_append_run_id()` 的后缀从纯 URL 改成 `Trace: <URL> here`。

纯 URL 后缀的问题是：模型用 `temporal__send_message` 发媒体消息时，若 caption 与 content 都为空，0.0.19 起会把 Temporal run 链接写进 caption，于是 caption 就是一条裸 URL；包一层固定文本后 caption 里始终有可见文字，不再是「只有链接」的正文。

用户的要求是：把 `faary/agent-worker` 升到 `0.0.21`。

## Decision

1. **镜像**：五份主容器清单（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-bridge`）一起从 `0.0.20` 换到 `0.0.21`。五份清单必须同版本：同一个镜像被五个进程共用，且 dispatcher / guest / worker 互相写 `trigger_message`。
2. **迁移不变**：`worker-0.0.21` 没有 schema 变更，`agent-worker-migration` 保持 `0.0.4`；不要因为主镜像升级就顺手改迁移 tag。
3. **run 链接格式**：`config:developer-list` 命中的会话在 `temporal__send_message` 侧追加 `Trace: <链接> here`；workflow 的最终回复（`InboundWorkflow` 的 `output()`）仍把纯 URL 追加到正文末尾，两条路径的格式不同是有意的——正文里的裸链接是给人点的，媒体 caption 只是可展示文字。
4. **断开连接 deadline**：`ActivityDisconnectAccount` 的客户端超时 8s → 15s，覆盖 tools 服务在删本地凭据前 best-effort 撤销上游 OAuth 授权的耗时（上游预算 4s，配对的工具 spec 允许 10s）。这只是放宽超时，不改变两步确认流程与 `maximum_attempts=1`。
5. **清单注释同步现状**：dispatcher 清单里「run 链接」那段改成当前行为（最终回复补链接、`temporal__send_message` 侧包 `Trace: … here`、媒体消息写进实际展示的字段），仍只写现状、不写版本历史。

## 上游 0.0.21 的行为边界

- **`meta_only` 契约**：`deps/proto` 的新字段进入 worker 生成的 `assets_pb2`，但 `assets__read_markdown` 不传该字段，读 Markdown 仍返回正文；要利用「只读元数据、跳过 S3 正文」需后续改动。
- **媒体消息只改格式**：caption / content 的取值优先级不变（有 caption 就追加到 caption，否则 content，都为空写 caption），只是追加内容从 URL 变成 `Trace: <URL> here`。`template` 等其它类型仍不追加链接。
- **断开连接**：只有当 tools 服务真的执行上游撤销时，15s 才有意义；撤销失败按上游约定是 best-effort，不影响本地断开结果。

## Alternatives considered

**只升 dispatcher / guest / worker，把 activities / bridge 留在 0.0.20**——本目录的约定是同一个镜像的所有出现一起改，只改一部分会让同一 Pod 跑两个 tag、五个进程版本漂移，排障时分不清行为差异来自哪个进程。落选。

**同轮把 `agent-worker-migration` 也升一版**——0.0.21 没有 schema 变更，迁移镜像各自一条版本线；为「版本号看着整齐」而升会让 init 容器多跑一次无意义的 `up`，也破坏「只有 schema 需要时才同轮改迁移」的规则。落选。

**让 workflow 的最终回复也包 `Trace: … here`**——本次上游只改了 `_append_run_id()`，最终回复走 `InboundWorkflow.output()`；统一格式要改上游代码，超出「只改清单」的范围，且正文里的裸 URL 本来就不会被当成纯链接消息投递。落选，保持两条路径不同。

**把 `_append_run_id` 改成不追加链接（只写日志）**——run 链接是 developer 排查用的入口，直接删掉会让 `config:developer-list` 失去意义；本次只解决「纯 URL caption」，不改变「是否追加」的判定。落选。

**等 tools 升级后再一起发**——deadline 放宽对旧 tools 无副作用（只是等得更久），不需要与 tools 同轮；反过来先发 worker 也不会让断开变慢以外的问题出现。落选。

## Consequences

- 媒体消息的 caption 里多出 `Trace: ` 前缀与 ` here` 后缀，占用 caption 字符预算（WhatsApp 上限 1024 字符）；已有 caption 的消息同样会被加这两个词。
- 断开账号在 tools 侧走撤销时最多等 15s 才返回；用户在对话里看到的仍是工具结果，感知是“慢了一点”，不会再被误报为断开失败。
- 清单只换 tag，没有新环境变量、Secret 键，也没有新 workflow 命令；在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 不需要 drain。
- 未在线上 apply：`faary` 不是 `development` 单元；发布由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

2026-12-10 只读校验：

- `kubectl kustomize namespaces/faary` 渲染通过，五处主容器都是 `faary/agent-worker:0.0.21`，init `migrate` 仍是 `faary/agent-worker-migration:0.0.4`；
- 没跑到 client / server dry-run：本地集群（orbstack `k8s.orb.local:26443`）当时不可达，`kubectl create --dry-run=client` 卡在 API discovery（`couldn't get current server API group list … EOF`），`--validate=false` 也一样；改用 `git diff` 逐处核对，确认清单只改了五个 `image:` 行与 dispatcher 的 run 链接注释；
- 源码侧：`git diff --stat worker-0.0.20..worker-0.0.21` 只涉及 `harness/temporal.py`、`schedule/activities/user_activities.py`、生成的 agent-assets proto 与 note，没有 CLI 参数 / 环境变量 / activity 注册变化；
- 未跑 `kubectl apply --dry-run=server`：`faary` 是线上单元，且本机集群当时不可达；
- 无法从本机确认 ECR 里已有 `0.0.21`（本机 AWS 身份没有 `783037964060` 账号的 `ecr:DescribeImages` 权限，同前几版）；`worker-0.0.21` tag 存在，`docker_build.sh` 只在 push 成功后才建 tag，按此推断镜像已推送；
- tools 侧是否已含 `f479144`（上游 OAuth 撤销，2026-12-09）未确认：`faary-tools` 仓库没有本地 tag，而本仓库 pin 的 `0.0.7` 是 2026-12-09 升的。若尚未包含，本次只是 deadline 更宽，无副作用。

## Related

- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.20](2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)
- [0.0.19 的 run 链接与 TikTok Shop](2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md)
- [facilities 内容覆盖与 developer 门控](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- [清单注释只写现状](../process/2026-12-08-keep-manifest-comments-current-state.md)
- 上游设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/feature/2026-12-05-account-management-tools.md`（断开连接的撤销与 deadline，跨仓库，无法用相对链接）。
