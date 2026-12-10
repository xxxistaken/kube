# Agent Note: dispatcher 接入 facilities 覆盖与 AI_CLIENT（agent-worker 0.0.9）

Status: implemented

## Problem

应用 0.0.9 给 `dispatcher` 增加了两组接线：

- `AI_CLIENT`（`click.Choice(["openai", "gemini"])`，默认 `openai`）选择 chat client；`AI_BASE` 退为可选项，只在 openai 分支使用。
- facilities 覆盖（dispatcher 指令、技能正文、developer 名单）改为 `USE_FACILITIES` + `config:developer-list` 双门控；此前这些覆盖无条件生效，0.0.9 起未开启 `USE_FACILITIES` 时全部关闭。0.0.17 起内容覆盖取消 `config:developer-list` 门控，`USE_FACILITIES` 成为唯一开关（见 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)），本 note 中「内容只对 developer 生效」的结论仅对 0.0.9–0.0.16 成立。

清单若不同步：dispatcher 只能用默认 openai，无法切到 Gemini；facilities 覆盖对所有用户关闭，facilities 里的调试配置无法生效。

一个容易搞混的点：facilities 的 Redis 地址已经在 `agent-worker-activities`（`FACILITIES_REDIS_HOST=valkey.facilities`），而 dispatcher 新加的 `USE_FACILITIES` 只是开关，不是地址。

## Decision

- 四个 `agent-worker` Deployment 一起升到 `faary/agent-worker:0.0.9`（同一镜像、不同入口的历史规则；`agent-worker-migration` 仍 `0.0.1`）。
- `agent-worker-dispatcher` 新增两个环境变量：
  - `AI_CLIENT` ← `secretKeyRef secrets/aiClient`；
  - `USE_FACILITIES=true`（固定值）。
- **不**给 dispatcher 加 `FACILITIES_REDIS_HOST` / `FACILITIES_REDIS_PORT`。
- `AI_BASE` 仍按现有 `secrets/aiBase` 必填注入（本次不改 `optional`）；它只在 openai 分支使用，gemini 分支忽略。
- `SECRETS.md` 登记 `aiClient`，`faary/secrets` 从 29 键变为 30 键。

## 为什么开关在 dispatcher、地址在 activities

- `USE_FACILITIES` 由 local activity `read_env`（`ActivityReadEnv`，`USE_LOCAL=True`，白名单只有这一个名字）读取；`DispatcherWorkflow` 在 `dispatcher` 任务队列上执行，local activity 跑在 dispatcher worker 进程里，所以变量必须注入 dispatcher。
- facilities 配置读写是 `ActivityReadFacilitiesConfig` / `ActivityWriteFacilitiesConfig`，`TASK_QUEUE` 是 `activities`；真正连 Redis 的是 activities worker，所以地址只留在 activities 一处。0.0.6 曾在 dispatcher 加过 `FACILITIES_REDIS_HOST` 又撤回，结论相同。
- 0.0.9 时 `USE_FACILITIES=true` 不等于对所有用户打开调试配置：`check_is_developer` 还要求 uid 在 facilities 的 `config:developer-list`（JSON 整数数组）里；读取失败或名单缺失都按非 developer 处理。0.0.17 起内容覆盖只受 `USE_FACILITIES` 控制、对所有会话（含 `uid=0` 游客）生效，`config:developer-list` 只决定是否追加 Temporal run 链接（见 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)）。

## 前提与升级注意

- **先加 Secret 键**：apply 前在 `faary/secrets` 写入 `aiClient`，值只能是 `openai` 或 `gemini`。键缺失时 dispatcher 会停在 `CreateContainerConfigError`；值非法时容器启动即退出（`click.Choice`）。本仓库无法校验集群侧是否已有该键（本地 context 没有 `faary` 命名空间）。
- **facilities 侧准备**：0.0.9–0.0.16 的 developer 判定依赖 facilities 里的 `config:developer-list`；0.0.17 起内容覆盖不再需要名单，但 `override:*` 键本身变为对所有会话生效。Valkey 在 2026-12-10 起改为持久化 StatefulSet（AOF + PVC，见 [stateful note](2026-12-10-add-facilities-stateful-valkey.md)），Pod 重建后名单与覆盖内容仍在；此前需要重写。
- **in-flight workflow 的 replay**：应用 note 记载 0.0.9 引入的 local activity 会写 `MarkerRecorded`；升级前已在跑的 `dispatch-{uid}` 旧 history 没有该 marker，replay 会报非确定性错误，需要先 drain 或接受重建。本仓库只交付清单，是否 drain 由人决定。
- **未 apply**：`faary` 是线上单元，只交付 `apply.sh` 命令，由人确认执行。

## Verification

- `kubectl kustomize namespaces/faary`：四处主容器镜像为 `agent-worker:0.0.9`，migration init 仍 `agent-worker-migration:0.0.1`；`AI_CLIENT` 与 `USE_FACILITIES` 各一处且只在 dispatcher；`FACILITIES_REDIS_HOST` 仍只在 activities。
- 渲染结果通过 `kubectl apply --dry-run=client -f -`；server dry-run 在本地 `default` 命名空间只校验 schema（本地 OrbStack 没有 `faary` 命名空间）。
- 未验证 ECR 镜像是否存在/可拉取：本地 AWS 身份没有 `783037964060` 账号的 ECR 读取权限。

## Alternatives considered

- **`aiClient` 用 ConfigMap / 清单固定值**：模型选择与 provider 接入绑定，用户要求走 Secret；Secret 让切换不改清单。落选。
- **`secretKeyRef` 加 `optional: true`，缺键回退 openai**：更抗缺键，但会掩盖配置缺失，也偏离“引用 `secrets.aiClient`”的要求。落选。
- **把 `FACILITIES_REDIS_HOST` 也加到 dispatcher**：dispatcher 不直连 Redis，只会多一个误导性依赖。落选。
- **只升 dispatcher**：四个 Deployment 共用同一镜像，版本会漂移，dispatcher 与 activities 还必须同版本。落选。

## Consequences

- dispatcher 的启动前置多了一个 Secret 键；缺 `aiClient` 时故障表现为 Pod 卡在 `CreateContainerConfigError`，看 `kubectl -n faary describe pod` 的 event 即可定位。
- `USE_FACILITIES=true` 后，facilities 读取会在每轮/每次工具消息上增加 activity 往返；facilities 不可达时按关闭回退，不会阻塞回复。
- 镜像 0.0.9 同时包含 Gemini 客户端依赖；即使 `aiClient=openai`，镜像里也会带上 `google-genai` 等依赖。
- 旧 tag `0.0.8` 不再被任何清单引用；回滚时四个 Deployment 一起改回，0.0.8 不认 `AI_CLIENT` / `USE_FACILITIES`，行为回到旧版。

## Related

- [agent-worker Deployments note](2026-11-30-add-faary-agent-worker-deployments.md)
- [模型接入键 note](2026-11-30-add-faary-ai-credentials.md)
- [facilities 内容覆盖对所有会话生效（0.0.17）](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- [facilities Valkey note](2026-12-01-add-facilities-valkey.md)
- 应用仓库：`2026-12-03-ai-client-selection`、`2026-12-03-facilities-developer-gating`、`2026-12-03-facility-skills`
