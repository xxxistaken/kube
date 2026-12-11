# Agent Note: facilities 内容覆盖在生产对所有会话生效（agent-worker 0.0.17）

Status: implemented

## Problem

- 0.0.9 起接入的 facilities 内容覆盖（dispatcher 指令、8 组技能的 description / instructions）与 0.0.10 起的 guest 指令都属于「用户可见内容」，一直要求双门控：`USE_FACILITIES=true` **且** uid 在 facilities 的 `config:developer-list` 里。游客 `uid=0` 被 `check_is_developer` 显式拒绝，普通登录用户也要先加名单。
- 结果是调试 prompt 时测不到真实用户与游客链路：游客路径永远用镜像内置内容，线上 prompt 变更无法预览；facilities 本身就是调试通道，再叠一层用户名单只会让「在这个环境里改 prompt」多一步，而且名单与真正想控制的维度（环境）不一致。
- 用户要求把 `faary/agent-worker` 升到 `0.0.17`，没有说明具体功能；变更内容按源码仓库 `worker-0.0.16..worker-0.0.17` 的 diff 判定，本次只做这一件事：内容覆盖取消 developer 门控，`USE_FACILITIES` 成为唯一开关。

## Decision

- **镜像**：五份 Deployment 一起从 `0.0.16` 换到 `0.0.17`（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-sub-task-demo` / `agent-bridge` 同一镜像）。
- **覆盖范围**：`USE_FACILITIES=true` 时 dispatcher 指令（`override:dispatcher-instructions`）、8 组技能的 description / instructions（`override:skill-*`）、guest 指令（`override:guest-instructions`）对所有会话生效，包括 `uid=0` 的游客。技能覆盖仍只在建了 skills provider 的进程（dispatcher）里生效，guest workflow 没有 skills provider。
- **`config:developer-list` 只剩 run 链接用途**：`InboundWorkflow.decide_final_reply` 与 `temporal__send_message` 用它决定是否在末尾追加 Temporal run 链接；`uid <= 0` 仍然直接返回 `False`，游客拿不到 run 链接。内容路径不再调用 `check_is_developer`。
- **清单改动**：只换五处 tag，并把 dispatcher / guest 里说明 developer 门控的注释改成现状；无新环境变量、无新 Secret 键、无新增 Service / NetworkPolicy，`agent_worker` schema 不变，migration 仍 `0.0.3`。
- **生产语义**：dispatcher / guest 早已注入固定值 `USE_FACILITIES=true`，因此 facilities valkey 里的这些 override 键从本版本起等价于线上 prompt，影响所有会话（含匿名游客）。

## 与在途 workflow 的关系

- 0.0.17 改变了 workflow 的命令序列：`USE_FACILITIES` 开启时 dispatcher 每个 run 的 `create_agent` 固定多 16 次技能读取（原来只有 developer 有）、指令 provider 每轮少一次 developer 判定 activity。在途 `dispatch-{uid}` / `guest-{identity_id}` 的旧 history 被新代码重放会报非确定性错误，workflow task 反复失败。
- 发布前先 drain（等在途轮次结束）或 terminate 在途 workflow，或接受这些会话重建；本仓库只交付清单，是否 drain 由人决定（与 0.0.9 接入 facilities 时的处理相同）。
- 只读查看在途 workflow（temporal chart 的 admintools 已带 `TEMPORAL_ADDRESS=temporal-frontend:7233`）：

  ```bash
  kubectl -n faary exec deploy/temporal-admintools -- \
    temporal workflow list --namespace default --query 'ExecutionStatus="Running"'
  ```

- 决定丢弃在途轮次时的 terminate 形状：

  ```bash
  kubectl -n faary exec deploy/temporal-admintools -- \
    temporal workflow terminate --namespace default \
    --workflow-id 'dispatch-<uid>' --reason 'bump agent-worker to 0.0.17'
  ```

## Alternatives considered

- **新增 `FACILITIES_CONTENT_OVERRIDE` 环境变量，只在测试 worker 设置**：生产保留 developer 门控，爆炸半径最小；但要改应用侧 `EnvNames` / `read_env` 白名单与所有部署清单，且多一个开关要记。应用侧已选择环境级开关，本仓库随之。落选。
- **只升 tag，不改注释与文档**：清单注释会继续宣称「指令 / skill 覆盖只对 developer 生效」，与运行时相反；注释正是排障时最先读到的说明，留错会误导对 facilities 键的处理。落选。
- **不升到 0.0.17，保留 0.0.16**：0.0.16 的内容门控让游客与普通用户测不到覆盖，调试链路与线上不一致；用户明确要求升级。落选。
- **在 facilities 里放 `config:content-override-scope` 之类的范围 key**：不改 worker 就能切换门控，但一次误写就会切换线上行为，且写权限与 override 本身相同。落选。
- **允许 `config:developer-list` 包含 0，把游客当 developer**：仍要维护名单，而且 run 链接也会发给游客，把「内容覆盖」和「排查链接」两种用途混在一起。落选。
- **保留门控，只在本地 dev 脚本里临时改代码**：验证不到部署后的真实链路（尤其 guest worker、activities 队列与 facilities 连接）。落选。

## Consequences

- **安全边界变化**：任何能写 facilities valkey 的人都能改该环境所有会话（含匿名游客）的系统提示词与技能；以前至少要把 uid 加进 developer 名单。facilities Valkey 无密码、无持久化，命名空间内可达的 Pod 都能读写。生产 `USE_FACILITIES=true` 已打开，`override:*` 必须视为线上生效的配置。
- 误写 `override:dispatcher-instructions` / `override:guest-instructions` / `override:skill-*` 会直接影响所有会话；删除 key 即恢复内置内容（Valkey 重启也会丢，需要重新写入）。
- `USE_FACILITIES` 开启时 dispatcher 每个 run 多 16 次技能读取（原来只有 developer 有），指令 provider 每轮多一次 facilities 读取；workflow history 与启动延迟随之增加，排障时不要把这部分 activity 当异常。
- 回滚只需把五处 tag 换回 `0.0.16`，但旧代码会重新按名单门控内容，且同样存在「旧 history 与新代码命令序列不一致」的问题；回滚前同样要处理在途 workflow。
- facilities site 的可编辑键白名单在该决策落地时为 0.0.8 的 21 个键，未随本变更调整；2026-12-08 的 site 0.0.10（0.0.9 的 `post-writing` 技能覆盖 + 0.0.10 的 worker 指令 / think 覆盖）为 25 个键，2026-12-11 的 site 0.0.11（`tiktok-live-shopping` 技能覆盖）为 27 个键。`config:developer-list` 仍可编辑，但它只影响 run 链接。

## Testing

- 只读校验：`kubectl kustomize namespaces/faary | grep -n 'faary/agent-worker'` 确认五处主容器都是 `0.0.17`、init `migrate` 仍是 `0.0.3`；`kubectl diff -k namespaces/faary -n faary` 只应看到五处 image tag（YAML 注释不进入对象内容）。
- **未执行 apply**：`faary` 是线上单元，按工作区规则只交付命令，由人确认后执行 `./namespaces/faary/apply.sh`。
- 未验证 ECR 里是否已有 `0.0.17`：本机 AWS 身份（`xxxistaken-dev`，账号 `649430652916`）没有 `783037964060` 账号的 `ecr:DescribeImages` 权限。源码仓库 `worker-0.0.17` tag 存在，`docker_build.sh` 在 push 成功后才建 tag，按此推断镜像已推送；拉取失败时 Pod 会停在 `ImagePullBackOff`。
- 发布后冒烟：facilities 站点写 `override:guest-instructions`，用新游客会话确认读到覆盖；删除该键确认回退内置指令；dispatcher 侧写 `override:dispatcher-instructions` 后新 run 生效（在途 run 不生效）。注意写的都是线上 prompt。
- 应用仓库同轮 note 记录：`uv run pyrefly check` 0 errors、`ruff check` / `ruff format --check` 通过；打桩验证 `uid=0` 使用 override、关闭开关回退 built_in；未连真实 Redis 端到端验证。

## Related

- [agent-worker Deployments note](../feature/2026-11-30-add-faary-agent-worker-deployments.md)
- [dispatcher facilities 与 AI_CLIENT note](../feature/2026-12-03-enable-facilities-and-ai-client-for-dispatcher.md)
- [think level note](../feature/2026-12-04-add-faary-agent-worker-think-level.md)
- [guest note](../feature/2026-12-04-add-faary-agent-worker-guest.md)
- [facilities site note](../feature/2026-12-02-add-facilities-site.md)
- 应用仓库：`2026-12-07-facilities-content-override-global`、`2026-12-03-facilities-developer-gating`
