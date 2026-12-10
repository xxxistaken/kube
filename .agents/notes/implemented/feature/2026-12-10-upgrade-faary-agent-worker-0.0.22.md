# Agent Note: agent-worker 0.0.22——用量日志上报与 LOG_STREAM

Status: implemented

## Problem

线上 `faary` 的五个 agent-worker Deployment 仍 pin 在 `faary/agent-worker:0.0.21`。源码仓库 tag `worker-0.0.22` 指向 merge `75ed831`（`feat/firehose`），相对 `worker-0.0.21` 有两个 commit：

- `414c66c` feat(logging): report structured logs to Firehose——每轮 agent 结束把 token 用量构造成 `AgentUsageLog`，交给 local activity `put_log`，由 worker 内的内存队列批量写 Firehose；`put_log` / `put_log_batch` 同时注册为通用日志入口。
- `ccfa6dd` refactor(activity): return an aware datetime from utc_now——`ActivityUtcNow` 的返回类型从 epoch `float` 改为 aware `datetime`（`validate_ret` 里从 epoch 转换），`TimeAwarenessContext` 的展示文本与 epoch 用同一个结果派生。

四个 worker CLI（`dispatcher` / `activities` / `worker` / `guest`）都新增了 `--log-stream` 选项，且 `required=True`、`envvar="LOG_STREAM"`。不注入的话，0.0.22 的 Pod 会在 click 解析参数时退出（CrashLoop），不是只在写日志时才失败。`bridge` 的 CLI 没有这个选项，也不写 Firehose。

用户的要求是：功能已开发完，把 `faary/agent-worker` 升到 `0.0.22`（上一轮已先把 `LOG_STREAM` 加进四个清单、未提交）。

## Decision

1. **镜像**：五份主容器清单（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-bridge`）一起从 `0.0.21` 换到 `0.0.22`。同一个镜像被五个进程共用，只改一部分会让同一 Pod 跑两个 tag、五个进程版本漂移。
2. **`LOG_STREAM` 只注入四个 worker**：`dispatcher` / `activities` / `worker` / `guest` 的主容器都加固定值 `LOG_STREAM=AgentLogs`；`agent-bridge` 不加，因为它不读这个变量、也不写 Firehose，加了只会让注释与事实不符。
3. **值固定，不使用 Secret**：它是 Firehose delivery stream 的名字，与 S3 桶名一样属于部署侧固定配置，不随环境变化；流名或权限不对时只影响日志投递（best-effort），不会让 agent 轮次失败。
4. **`activities` 也要注入**：`put_log` 是 local activity，只会在 workflow 所在进程（dispatcher / guest / worker）执行；`activities` 不跑 workflow，这个配置对它是多余的，但它的 CLI 同样 `required=True`，不注入就起不来。
5. **IAM 前提在集群侧**：写入走 SA `agent-worker` 的 EKS Pod Identity，对应 IAM 角色需要 `firehose:PutRecord` / `firehose:PutRecordBatch`；IAM 由人在集群外维护，不在本仓库，清单只注入流名。
6. **迁移不变**：`worker-0.0.22` 没有 schema 变更，`agent-worker-migration` 保持 `0.0.4`。
7. **注释只写现状**：`LOG_STREAM` 的注释说明用途、四个注入进程、`bridge` 例外与 IAM 前提，不写版本历史。
8. **发布前 drain 在途 workflow**：`put_log` 是每轮新增的 local activity 命令，workflow 的命令序列因此改变；旧 history 重放到该点会报非确定性错误。发布前先 drain / terminate 在途的 `dispatch-{uid}`、`guest-{identity_id}`、`subtask-*`。

## 上游 0.0.22 的行为边界

- **投递是 best-effort**：`put_log` / `put_log_batch` 只把记录放进 `MiscActivities` 的内存队列（上限 10000 条，溢出丢最旧并 warning），后台每 256 条一批调用 `put_record_batch`；失败只记 worker 日志，不重试失败记录。worker 退出时 `flush_logs` 排空，但被 SIGKILL 或 flush 超时（每次 15s、最多 3 轮）时仍会丢。
- **`put_log` 返回只代表入队**：workflow 侧用 5s timeout、`maximum_attempts=1` 调用并捕获 `ActivityError`，写日志失败不会阻塞回复；真实投递失败只出现在 worker 日志里。
- **`service` 是按进程覆盖的**：各 worker 构造 `MiscActivities` 时传 `firehose_service_override`（`dispatcher` / `guest` / `worker` / `activities`），记录里的 `service` 表示「哪个进程写的」，不是固定服务名；Athena 建表/分区要按这个含义使用。
- **`timestamp` 由 activity 侧生成**：workflow 不产生 wall clock；`round_index` 与五项 token 计数来自该轮 usage。
- **`ActivityUtcNow` 的类型变化对清单无影响**：纯代码调整，不需要新环境变量。

## Alternatives considered

**五份清单都加 `LOG_STREAM`（含 `agent-bridge`）**——`bridge` 的 CLI 没有这个选项、也不写 Firehose，注入后用不到，还让人误以为 bridge 也上报日志。落选。

**每个进程写独立的 delivery stream（如 `agent-worker-dispatcher`）**——需要在集群外多建 4 条流与对应 IAM，当前用单流 + 记录里的 `service` 字段已能区分进程；上游也是单流设计。落选。

**把 `LOG_STREAM` 放进 Secret 或 ConfigMap**——它是固定值，没有按环境或按 Secret 轮换的需求；与 `S3_BUCKET` 一样用普通环境变量更直观，也少一个需要人工维护的键。落选。

**跳过 `activities` 的注入，只给三个跑 workflow 的进程加**——`activities` 的 CLI 同样 `required=True`，缺变量会启动即退出，整个 activities 队列停摆。落选。

**同轮把 `agent-worker-migration` 也升一版**——0.0.22 没有 schema 变更，迁移镜像各自一条版本线；为版本号整齐而升会让 init 容器多跑一次无意义的 `up`。落选。

**先确认 Firehose 流与 IAM 都已就绪再升清单**——本轮只交付声明式配置，Firehose 不通时仅丢用量日志、不影响对话；流/IAM 的存在性与 Athena 表属于运维侧，未在本次变更中验证。落选，保持配置先行的顺序。

## Consequences

- 发布后每轮 agent 多一个 local activity 命令（timeout 5s），但 `put_log` 只入队，正常路径的额外延迟很小；真正调用 Firehose 的是后台线程，不占用 workflow 的关键等待。
- 用量日志是 best-effort：队列满、SIGKILL、关停 flush 超时都会丢记录，失败不重试；需要严格对账时要另加 metric 或改成远端 activity。
- `put_log` 改变了 workflow 命令序列，在途 workflow 必须 drain / terminate 后再滚动，否则重放报非确定性错误。
- 需要 Firehose delivery stream `AgentLogs` 与 SA `agent-worker` 角色上的 `firehose:PutRecord` / `firehose:PutRecordBatch`；两者都在集群外维护，本次未验证。
- 清单只换 tag 并新增 `LOG_STREAM`，无新 Secret 键、无 schema 变更；未在线上 apply：`faary` 不是 `development` 单元，发布由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

2026-12-10 只读校验：

- `kubectl kustomize namespaces/faary` 渲染通过：五处主容器都是 `faary/agent-worker:0.0.22`，init `migrate` 仍是 `faary/agent-worker-migration:0.0.4`；`LOG_STREAM` 恰好出现在 4 个主容器（dispatcher / activities / worker / guest），`agent-bridge` 没有。
- 没跑到 `kubectl diff -k`：本地集群（orbstack `k8s.orb.local:26443`）不可达，API discovery 直接 EOF，与上一版相同。
- 没跑 `kubectl apply --dry-run=server`：`faary` 是线上单元，且本机集群不可达。
- 无法从本机确认 ECR 里已有 `0.0.22`：本机 AWS 身份（`arn:aws:iam::649430652916:user/xxxistaken-dev`）没有 `ecr:DescribeImages` 权限，调用被 `AccessDeniedException` 拒绝；`worker-0.0.22` tag 存在，`docker_build.sh` 只在 push 成功后才建 tag，按此推断镜像已推送。
- 源码侧用 `git log/diff worker-0.0.21..worker-0.0.22` 核对：只有上面两个 commit，CLI 新增的必填项是 `LOG_STREAM`，`bridge` 没有；没有 schema / Secret 键 / activity 注册之外的清单相关变化。
- 未在集群里验证 Firehose 投递、IAM 权限与 Athena 侧表结构。

## Related

- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.21](2026-12-10-upgrade-faary-agent-worker-0.0.21.md)
- [agent-worker 0.0.20 与 worker 子任务](2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)
- [清单注释只写现状](../process/2026-12-08-keep-manifest-comments-current-state.md)
- 镜像 tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 上游设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/feature/2026-12-10-agent-usage-log-firehose.md`（跨仓库，无法用相对链接）。
