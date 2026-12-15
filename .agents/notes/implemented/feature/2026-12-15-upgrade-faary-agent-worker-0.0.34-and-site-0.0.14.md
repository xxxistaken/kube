# Agent Note: 升级 faary/agent-worker 到 0.0.34 与 facilities/site 到 0.0.14（MemoryCard 指令覆盖）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.33`。上游 `worker-0.0.34`（提交 `cf2cc01`，含 `6b5f046`、`b2bafef`、`37ab0c1`）带来以下变化：

- 运营需要不发版就调整 `MemoryCardContext` 注入的 `memory_card_instructions.md`。此前只有 dispatcher / guest / crontab 指令和技能文案支持 facilities 覆盖，MemoryCard 指令固定在镜像里。
- MemoryCard 指令补充一条引导：保存 `profile.timezone` 时若 `account.timezone` 为空，还要调用 `temporal__update_account_timezone` 一并填上账号时区。
- `worker.dockerfile` 改用 `docker_prepare.py` 把 `.venv` 中易变文件移入 `.venv-volatile/` 再分层复制，以改善构建层缓存（运行时不变）。

同时 `facilities/site` 仍 pin 在 `0.0.13`，白名单为 28 个键，运维只能通过 `redis-cli` 改新的 `override:memory-card-instructions`；`facilities-site` 的 `v0.0.14` 把它加入了白名单。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.33` 升到 `0.0.34`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **`facilities` 的 `site` 从 `facilities/site:0.0.13` 升到 `0.0.14`**：只换 tag；同轮把清单与文档里的白名单数量与键说明从 28 个更新为 29 个，并点出新增的 `override:memory-card-instructions`。
3. **migration 保持 `0.0.5`**：`worker-0.0.33..worker-0.0.34` 不含 `migrations/` 变更，schema 不变。
4. **不新增环境变量 / Secret / IAM**：MemoryCard 覆盖沿用 `USE_FACILITIES` 开关与既有的 facilities 读取 activity；清单的镜像之外无变动。
5. **同步文档与 note**：`IMAGE_TAG_HISTORY.md` 的当前版本行与更新历史、`PROJECT_STRUCTURE.md`、`README.md`、facilities 清单注释、dispatcher / worker 清单注释，以及 site note 的 0.0.14 段落。

### 上游 0.0.34 的行为（`xxx.agent`）

- `harness/__init__.py`：`FacilitiesKey` 新增 `memory_card_instruction_override = "override:memory-card-instructions"`。
- `harness/memory_card.py`：`MemoryCardContext.before_run` 在 `check_use_facilities()` 为真时每轮调用 `ActivityReadFacilitiesConfig(name="override:memory-card-instructions")`；结果 strip 后非空则替换内置指令并记 INFO 日志；未配置、空白或读取抛 `ActivityError` 时回退内置 `memory_card_instructions.md`。`MemoryCardContext` 只挂在 `DispatcherWorkflow` 与 `WorkerWorkflow`，不挂在 guest；覆盖对所有会话生效，不按 uid 或 developer 名单过滤。
- `harness/memory_card_instructions.md`：新增「若 `account.timezone` 为空或缺失，保存 `profile.timezone` 时同时调用 `temporal__update_account_timezone`」的说明。
- `worker.dockerfile` + 新增 `docker_prepare.py`：构建阶段把 site-packages 里的 `RECORD`、`*.pyc`、`uv_*.json`、`xxxistaken_agent*` 和 `bin/python*` 符号链接移出，再整份复制 `.venv` 并覆盖 `.venv-volatile`；运行时与 0.0.33 相同。
- 上游 note：`.agents/notes/implemented/feature/2026-12-15-memory-card-instructions-override.md` 等。

### 上游 0.0.14 的行为（`xxx.facilities-site`）

单个提交 `8da215d`：在 `backend/redis_config_manipulate.ts` 的键注册表末尾追加 `{ key: "override:memory-card-instructions", name: "memory-card-instructions", description: "agent 会话内记忆存储的 instructions 覆盖", size_type: "article" }`，不配置 `zod_type`，按任意文本放行；白名单总数 28 → 29。同 tag 另含一份上游 note 文档提交，不影响构建产物与运行时。

### 发布注意

- **无 migration 变更**：migration 仍为 `0.0.5`。
- **dispatcher / worker 在途 workflow 需要 drain / terminate**：`MemoryCardContext.before_run` 每轮多出一次 `read_facilities_config` activity 命令，旧 history 重放到该点会报非确定性错误；发布前先 drain / terminate 在途 `dispatch-{uid}` 与 `subtask-*`。guest / crontab-dispatcher / activities / bridge 的 workflow 命令序列不受影响。
- **覆盖即线上 prompt**：`USE_FACILITIES=true` 的部署里，写完 `override:memory-card-instructions` 后下一轮所有挂载 MemoryCard 的会话（dispatcher / worker）立即使用新指令；删除键回退内置文案。
- **不自动 apply**：`faary` 与 `facilities` 都不是 `development` 单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh` 与 `./namespaces/facilities/apply.sh`（或先 `kubectl diff -k`）。

## Alternatives considered

**只升 worker、不升 site**——worker 0.0.34 已能读取覆盖键，但运维无法在站点编辑，仍需 `redis-cli`；两个镜像同批发布、成本低，一起交付。落选。
**只升 site、不升 worker**——站点可先暴露键（先升不会出错，只是没人读），但 MemoryCard 指令仍固定在镜像里且缺少 account timezone 引导。落选。
**同轮升级 migration 镜像**——`worker-0.0.33..worker-0.0.34` 没有 `migrations/` 变更，最新仍是 `0.0.5`；升级无变更的 migration 只会制造版本漂移。落选。
**给 site 的新键配置 zod schema**——MemoryCard 指令是自由文本，读取方按原文使用；与其它 instructions 键一致不配置 schema。落选。
**改用通用的 `FacilitiesInstructionProvider` 读取 MemoryCard 覆盖**——会改变 `SessionContext` 的 source 归属与历史过滤行为；上游在 `MemoryCardContext` 内联读取，与 `CrontabContext` 一致。落选。

## Consequences

- 运维可在站点编辑 `override:memory-card-instructions`，保存后 dispatcher / worker 逐轮读取并立即影响全部会话（含游客），删除键即回退镜像内置文案；白名单是唯一权限边界，未登记 schema，任意文本都会写入 Valkey。
- MemoryCard 指令在 workflow 启动时注入的内容改为每轮动态读取，`USE_FACILITIES=true` 的 dispatcher / worker 每轮多一次 facilities activity 调用（与 crontab 指令覆盖的额外开销相同）。
- 用户在保存对话时区且账号没有时区时，模型会按新引导同时更新 `account.timezone`；`account.timezone` 已有值时不改。
- 六份 `agent-worker` Deployment 的镜像 tag 仍需一起维护；两个镜像继续用 `IfNotPresent`，换 tag 才会重拉。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary rollout status` 各 Deployment、`kubectl -n facilities rollout status deploy/site`，并用站点确认新键出现）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.33..worker-0.0.34`（4 个提交：`cf2cc01`、`6b5f046`、`b2bafef`、`37ab0c1`）与 `git diff --stat`（无 `migrations/`）；核对 `git log --oneline v0.0.13..v0.0.14`（单个提交 `8da215d`，只有 `backend/redis_config_manipulate.ts` 与一份 note）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.34' namespaces/faary` 为六处、`agent-worker-migration` 仍一处 `0.0.5`、`facilities/site:0.0.14` 一处。
- `kubectl kustomize namespaces/faary` 与 `kubectl kustomize namespaces/facilities` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.33 升级（数据库时间戳 UTC 与优雅停机）](2026-12-15-upgrade-faary-agent-worker-0.0.33.md)
- [facilities 内部运维站点 site](2026-12-02-add-facilities-site.md)
- [faary facilities 内容覆盖全局生效](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.34` tag（`cf2cc01`）与 `xxx.facilities-site` 的 `v0.0.14` tag（`8da215d`）
- [agent-worker 0.0.35（TikTok Shop 平台改名与账号时区上报契约）](2026-12-15-upgrade-faary-agent-worker-0.0.35.md)
- 上游 note `.agents/notes/implemented/feature/2026-12-15-memory-card-instructions-override.md`
