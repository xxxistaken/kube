# Agent Note: 升级 faary/agent-worker 到 0.0.31 与 facilities/site 到 0.0.12

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.30`，它是一次性定时任务（0.0.27 引入）刚上线后的一版：`crontab_instructions.md` 与工具描述允许模型用「短 interval + 围绕目标时刻的 `start_at` / `end_at` 窗口」表达一次性任务，而 interval 触发点基于 epoch 固定边界、且相对延迟要模型自己做日期与时区换算，容易把一次性任务写成周期性或错过目标时刻。上游 `worker-0.0.31` 修正了这一引导：一次性任务一律使用带显式日历字段的 calendar schedule，interval 与 `start_at` / `end_at` 只用于周期性任务。

同时 `facilities/site` 仍 pin 在 `0.0.11`，可编辑键白名单为 27 个，不包含 `override:crontab-instructions`（定时任务指令覆盖）。读取方 `faary` 的 `agent-worker` 从 `0.0.25` 起就已有 `FacilitiesKey.crontab_instruction_override`，但运维只能 `kubectl exec` 进 Pod 用 `redis-cli` 改这个键；`facilities/site` 的 `0.0.12` 把它加入白名单。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.30` 升到 `0.0.31`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **`facilities` 的 `site` 从 `facilities/site:0.0.11` 升到 `0.0.12`**：只换 tag；同轮把清单与文档里的白名单数量与键说明从 27 个更新为 28 个，并点出新增的 `override:crontab-instructions`。
3. **migration 保持 `0.0.5`**：`worker-0.0.30..worker-0.0.31` 不含 `migrations/` 变更，schema 不变。
4. **不新增环境变量 / Secret / IAM**：worker 0.0.31 只改提示词与字段描述，site 0.0.12 只在应用侧白名单数组末尾追加一项；清单的环境变量、探针、资源、安全上下文与 SA 权限都不变。
5. **同步文档与 note**：`IMAGE_TAG_HISTORY.md` 的当前版本行与更新历史、`PROJECT_STRUCTURE.md`、`README.md` 的 crontab / site 两节、facilities 清单注释、site note 的 0.0.12 段落，以及 0.0.27 note 中被 0.0.31 更正的一次性任务写法事实。

### 上游 0.0.31 的行为（`xxx.agent`）

单个提交 `ac7ccc4`（Use calendar schedules for one-time crontab jobs）：

- `crontab_instructions.md`：一次性任务（含「in two minutes」「30 minutes later」这类相对延迟）一律使用 calendar schedule，必须显式给出 `year` / `month` / `day_of_month` / `hour` / `minute` / `second` 并留空 `day_of_week`；步骤是先把目标时刻从 `TimeAwareness` 的 UTC 当前时间加上延迟（或取用户本地时间）换算到用户 IANA 时区，再填日历字段，跨天 / 月 / 年边界用换算后的本地日期；`interval` 只用于周期性任务（`every_seconds` 至少 60），其触发点是固定 epoch 边界；`start_at` / `end_at` 只用于周期性任务，不再用来拼一次性任务。
- `crontab.py` 的 `create_job` 工具描述与 `activity_models.py` 的 `every_seconds` / `start_at` / `end_at` 字段描述同步说明上述限制（一次性任务用带显式年月日时分秒的 calendar schedule；interval 与窗口只用于周期性任务）。
- 时区说明改为：能从对话或上下文（例如用户 profile / memory card）确定用户时区时直接使用，不确定才询问。
- 没有新增 workflow 命令或 activity，也没有改 crontab 表结构；一次性任务触发后的 `schedule_has_next_action` / `finish_crontab_job` 收尾逻辑沿用 0.0.27。

### 上游 0.0.12 的行为（`xxx.facilities-site`）

`v0.0.11..v0.0.12` 共三个提交：

- `b296712`（add facility key override:crontab-instructions）：在 `backend/redis_config_manipulate.ts` 的键注册表末尾追加 `{ key: "override:crontab-instructions", name: "crontab-instructions", description: "定时任务相关的 instructions 覆盖", size_type: "article" }`，不配置 `zod_type`，按任意文本放行；白名单总数 27 → 28，追加位置只影响界面列表顺序。语义上它不是 `skill-*` 键，但新增键按既有做法放在末尾。
- `1f213e0`（docs: record why the Workers migration is deferred）与 `9364ce3`（add cloudflare skills）：只改 `.agents` 下的文档与技能资料，不影响构建产物与运行时。

## Alternatives considered

**只升 worker、不升 site**——worker 0.0.31 的提示词修正立即生效，但 `override:crontab-instructions` 仍无法在站点上编辑，运维要继续 `redis-cli`；两个变更互不依赖、同轮升级成本低，一起交付并互相链接。落选。
**只升 site、不升 worker**——站点可以先暴露键（worker 0.0.25 起已读取，先升不会出错），但一次性定时任务的引导仍停留在容易出错的 interval 窗口写法。落选。
**保留旧的「短 interval + start_at/end_at 窗口」一次性任务写法**——上游在 0.0.31 明确把它限定为周期性任务用法：interval 触发点固定在 epoch 边界、窗口宽度与时间精度耦合，且相对延迟换算容易出错；跟随上游改用 calendar schedule。落选。
**同轮升级 migration 镜像**——`worker-0.0.30..worker-0.0.31` 没有 `migrations/` 变更，最新仍是 `0.0.5`；升级无变更的 migration 只会制造版本漂移。落选。
**给 site 的新键配置 zod schema**——instructions 是自由文本，读取方按原文使用；与其它 instructions 键一致不配置 schema。落选。

## Consequences

- 用户的一次性定时任务（无论绝对时间还是相对延迟）由模型写成明确的 calendar schedule，减少误用 interval 造成重复触发或错过目标；`start_at` / `end_at` 只用于给周期性任务限定起止区间。
- `crontab_instructions.md` 与工具描述在 workflow 启动时构建一次，已有 dispatcher 会话要等下次 continue-as-new 或新建会话才看到新引导；`CrontabDispatcherWorkflow` 的收尾逻辑不受影响。将相对延迟换算到用户时区依赖模型看到 `TimeAwareness`（UTC）与用户时区 profile。
- `facilities/site` 0.0.12 起运维可在站点编辑 `override:crontab-instructions`，保存后 `USE_FACILITIES=true` 的 dispatcher 逐轮读取（内容对所有会话生效）；白名单是唯一权限边界，能访问站点的人都能改线上定时任务指令。未登记 schema，保存任意文本都会写入 Valkey，写错键名之外没有内容校验。
- 六份 `agent-worker` Deployment 的镜像 tag 仍需一起维护；两个镜像继续用 `IfNotPresent`，换 tag 才会重拉，不要复用旧 tag。
- 本次未 apply：`faary` 与 `facilities` 都不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh` 与 `./namespaces/facilities/apply.sh`（或先 `kubectl diff -k`）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.30..worker-0.0.31`（单个提交 `ac7ccc4`）与 `git diff --stat worker-0.0.30..worker-0.0.31`（只改指令 / 工具与字段描述、上游 note 与 PROJECT_STRUCTURE，无 `migrations/`）；核对 `git log --oneline v0.0.11..v0.0.12`（三个提交，只有 `b296712` 改运行时白名单）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.31' namespaces/faary` 为六处、`agent-worker-migration` 仍一处 `0.0.5`、`facilities/site:0.0.12` 一处。
- `kubectl kustomize namespaces/faary` 与 `kubectl kustomize namespaces/facilities` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.25 升级与 crontab-dispatcher](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)
- [agent-worker 0.0.27 升级（一次性定时任务与 schedule 时间窗口）](2026-12-14-upgrade-faary-agent-worker-0.0.27.md)
- [agent-worker 0.0.30 升级（镜像构建修复）](2026-12-14-upgrade-faary-agent-worker-0.0.30.md)
- [facilities 内部运维站点 site](2026-12-02-add-facilities-site.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.31` tag（`ac7ccc4`）与 `xxx.facilities-site` 的 `v0.0.12` tag（`b296712`）
