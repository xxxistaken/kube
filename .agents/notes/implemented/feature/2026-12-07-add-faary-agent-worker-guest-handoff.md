# Agent Note: agent-worker 0.0.18——游客注册成功后向主对话 handoff

Status: implemented

## Problem

线上 `faary` 的五个 worker 部署当时 pin 在 `faary/agent-worker:0.0.17`。源码仓库 `xxxistaken-agent` 的 `worker-0.0.18`（guest-handoff 分支合并后打的 tag）改变了游客链路的收尾方式：游客在 guest 会话里注册或绑定账号成功后，guest 不再给用户发确认，而是静默生成一份对话摘要，写一条 `dispatcher` trigger 并唤醒 `dispatch-{uid}`，让主对话接着聊；随后把 guest 会话的持久化对象改名备份，避免用户注销后重新注册时从 S3 读回旧对话。

这是部署侧需要跟进的行为变化：五份 Deployment 共用同一镜像、必须一起换 tag；同时它第一次实际使用「通用 S3 桶上的 copy + delete 改名」，对集群侧的 IAM 策略提出新要求。清单本身没有新增环境变量、Secret 键或数据库迁移。

## Decision

1. **镜像**：五份 Deployment（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-sub-task-demo` / `agent-bridge`）一起从 `0.0.17` 换到 `0.0.18`；init 迁移镜像仍是 `agent-worker-migration:0.0.3`。五个进程必须同版本：guest 写的 trigger 与 signal 的目标正是 dispatcher 的 workflow，0.0.18 的 dispatcher 指令要求先读 trigger 再回复。
2. **清单只换 tag，没有配置变化**：handoff 复用已有依赖——`ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN`（`check_registration_status` 工具背后的 channel identity activity，0.0.10 起就在 activities）、`trigger_message` 表（migration `0.0.3`，2026-12-06 起就在）、Temporal 客户端（activities 里已有的 signal-with-start）。`S3_BUCKET` 等公共变量不变，`agent-worker-guest` 仍然只注 `AI_*` / `THINK_LEVEL` / `USE_FACILITIES`。
3. **注释同步**：`agent-worker-guest-deployment.yaml` 的文件头补 handoff 流程与 rename 的 IAM 前提（2026-12-07 权限已补），`agent-worker-dispatcher-deployment.yaml` 补「0.0.18 起会收到 guest 的 handoff trigger」。
4. **IAM 前置条件已补齐**：通用桶的 rename 是 `CopyObject` + `DeleteObject`，需要 `s3:DeleteObject`（桶开版本控制时还需 `s3:DeleteObjectVersion`）。本仓库 [SA note](../architecture/2026-11-30-add-faary-agent-worker-service-account.md) 记录的原策略只有 `s3:ListBucket` / `s3:GetObject` / `s3:PutObject`；2026-12-07 已把这两个删除权限补进 `AgentWorker` 角色（用户确认）。IAM 仍由集群外维护，清单不表达。

## handoff 链路（部署视角）

- **注册轮静默**：模型被要求不回复、不调 `temporal__send_message`，以 `done` 结束；workflow 侧 `decide_final_reply` 在 `generating_handoff` 之外照常回复。源码 note 里的取舍是让主对话直接接上第一句，代价是注册轮用户看不到 guest 的确认。
- **`(!handoff)` 合成轮**：`run()` 在 `run_agent()` 之后读一次 channel identity，发现 `user_id > 0` 且 session 没有 `guest_handoff_done` 时置 `need_handoff`，再 continue-as-new；下一轮 `process_next_batch` 合成一条内容为 `(!handoff)` 的用户消息，模型必须先 `check_registration_status` 确认已注册，再按固定形状输出摘要；`decide_final_reply` 对这一轮返回 `None`，摘要不会发给用户。
- **写 trigger 再 signal**：`send_handoff` 写 trigger 前再查一次 uid，查不到就记 error 并放弃（同时置位避免反复重试）；查到则先 `ActivityCreateTriggerMessage`（`target=dispatcher`，正文以 `event_type: guest.onboarding_handoff` 开头并带 `channel` 与摘要），再 `ActivitySignalDispatcherTrigger` 以 signal-with-start 唤醒 `dispatch-{uid}`。dispatcher 侧读 `temporal__get_trigger` 后才消费该行。
- **会话备份改名**：handoff 完成后 `run()` 把 `session/{workflow_id}.json` 改名到 `session/{workflow_id}.json.backup.<UTC 时间戳>`。这样同一 `guest-{identity_id}` 之后重新注册不会读回旧对话；备份本身没有清理策略。
- **未覆盖的路径**：纯 `FAARY-...` 码由 message 服务直接核销、不进 agent dispatch，不会触发本 handoff；这条仍是空白。

## 发布顺序与在途 workflow

- 五个 Deployment 同一镜像，`kubectl apply -k` 后逐个滚动；guest 先于 dispatcher 就绪也没关系——trigger 会留在 `trigger_message` 表里，dispatcher 下一轮读取（写库在 signal 之前）。但反过来，只有 dispatcher 升级而 guest 没升时不会产生 handoff。
- 0.0.18 新增的命令都在 `GuestWorkflow.run()` 里 `run_agent()` **返回之后**（identity 读取、handoff 分支）以及 handoff 流程里（trigger / rename activity）。正常在途的 guest workflow 都停在一轮对话中间，重放在 `run_agent()` 内部就结束，命令序列与 0.0.17 一致，**不需要**像 0.0.17 那样全量 drain / terminate。
- 唯一的例外是恰好停在最后一轮之后、`run()` 收尾（最后的 storage write / continue-as-new）边界的 workflow：新代码在这里多出的 activity 与旧 history 不匹配，workflow task 会报非确定性错误。窗口很短；发布后若在 `agent-worker-guest` 日志或 Temporal UI 看到这类 `guest-{identity_id}`，terminate 让它按新代码重来即可（只影响那个刚好空闲的会话）。
- dispatcher 的命令序列没有变化，不需要处理它的在途 workflow。
- 数据库 schema 不变（migration 仍 `0.0.3`），不需要先跑迁移；rename 只写 S3。

## Alternatives considered

**只换五处 tag、不写 note / 注释**——按工作区规则，这是行为变化（游客注册轮静默、跨 workflow 交接、S3 对象改名），未来排障需要知道是谁写的 trigger 和为什么对象被改名；落选。

**把 `s3:DeleteObject` 写进 kustomize 清单**——IAM 角色、策略与 Pod Identity 关联都不在仓库里（见 [SA note](../architecture/2026-11-30-add-faary-agent-worker-service-account.md)），清单无法表达；只能在 note / README 里记录前置条件，权限本身在集群外人工补（2026-12-07 已补）。

**先只升 guest / dispatcher，activities 留旧版**——handoff 用到的 activity（trigger 写入、signal、rename）在 0.0.17 的 activities 里都已注册，技术上可行；但五份清单维护同一 tag 是现状，拆开会让版本漂移、且触发 `trigger_message` 的唯一性问题更难排查。落选。

**handoff 后保留原 guest session**——用户注销再注册时同一 `guest-{identity_id}` 会读回旧对话与状态，正是源码要避免的；保留 `.backup` 已足够排查。落选。

**等游客链路端到端联调通过再升级**——用户明确要求先发镜像；部署后没有真实注册链路仍然验证不到 handoff 的端到端行为，先 pin 住版本、联调时再排障更实际。落选（风险见下）。

## Consequences

- 注册成功后用户看到的第一条回复来自主对话，guest 注册轮没有确认；若 `send_handoff` 查不到 uid，用户什么也收不到，只能看 `agent-worker-guest` 的 error 日志。
- **（已解决）** `AgentWorker` 角色原本只有 List / Get / Put；2026-12-07 补 `s3:DeleteObject` / `s3:DeleteObjectVersion` 后 rename 可以完成。若以后换回缺少删除权限的策略：trigger 仍会发出（用户侧 handoff 生效），但 rename 在 delete 阶段 `AccessDenied` 并被 Temporal 无限重试，guest workflow 卡在收尾、备份对象被反复覆盖；补回权限后重试会自行恢复。升级或重建 IAM 时要保留这两个动作。
- `.backup.<timestamp>` 对象没有生命周期规则，会随注册量累积；需要时用 S3 lifecycle 或手工清理。
- `trigger_message` 没有唯一键，activity 重试的极端情况下可能重复插入同一份摘要；dispatcher 可能看到两条相同的 handoff trigger。
- 交接完成后若还有注册前入库的 uid=0 消息被 recover 回 `guest-{identity_id}`，会以全新 session 再跑一轮、可能再 handoff 一次——用「干净 session」换来的边界。
- guest session 改名后，Temporal workflow 本身仍按 `guest-{identity_id}` 保留历史；下次同 identity 的游客消息会由 bridge 以同一 workflow id 启动新的 run（Temporal Python SDK 默认 `ALLOW_DUPLICATE`），但 session state 是空的，符合预期。
- 纯 `FAARY-...` 码路径仍不产生 handoff，主对话接不到游客对话内容。
- 未在线上 apply：本仓库对 `faary` 只做只读校验，实际发布由人确认后执行。

## Testing

- `kubectl kustomize namespaces/faary | grep -n 'faary/agent-worker'`：五处主容器都是 `0.0.18`，init `migrate` 仍是 `0.0.3`。
- `kubectl diff -k namespaces/faary -n faary`：预期只显示五处 image tag 变化（YAML 注释不进入对象内容）。
- 无法从本机确认 ECR 里已有 `0.0.18`：本机 AWS 身份（`xxxistaken-dev`，账号 `649430652916`）没有 `783037964060` 账号的 `ecr:DescribeImages` 权限。源码仓库 `worker-0.0.18` tag 存在且指向 `f2b5639`，`docker_build.sh` 只在 push 成功后才建 tag，按此推断镜像已推送；拉不到时 Pod 会停在 `ImagePullBackOff`。
- IAM 权限由用户确认：2026-12-07 已给 `AgentWorker` 角色加 `s3:DeleteObject` / `s3:DeleteObjectVersion`；本机没有该角色的调用权限，未实际跑过 rename。
- 未在真实集群 + 账号服务上验证 handoff 端到端（需要游客注册/绑定账号）；上线后按 `kubectl -n faary logs deploy/agent-worker-guest | grep handoff` 与 Temporal 里 `guest.onboarding_handoff` 的 trigger 行核对。

## Related

- [guest worker 的部署侧变更（0.0.10）](2026-12-04-add-faary-agent-worker-guest.md)
- [思考深度 THINK_LEVEL 与 0.0.11–0.0.13 升级](2026-12-04-add-faary-agent-worker-think-level.md)
- [trigger 唤醒与 OAuth 完成事件（0.0.14 / 0.0.15）](2026-12-06-add-faary-agent-worker-trigger-oauth.md)
- [facilities 内容覆盖对所有会话生效（0.0.17）](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 的 Pod Identity 身份](../architecture/2026-11-30-add-faary-agent-worker-service-account.md)
- 应用侧设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/architecture/2026-12-06-guest-onboarding-handoff.md`（跨仓库，无法用相对链接）。
