# Agent Note: 升级 faary/agent-worker 到 0.0.61 与 facilities/site 到 0.0.16（video-analysis 内置技能与覆盖键）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.60`、migration 为 `0.0.8`；`facilities` 的 `site` pin 在 `facilities/site:0.0.15`。上游 `xxx.agent` 的 `worker-0.0.61` 相对 `worker-0.0.60` 有 2 个提交（`ebe4824` add gemini api skills、`327e778` feat: add video-analysis facility skill），`xxx.facilities-site` 的 `v0.0.16` 相对 `v0.0.15` 有 1 个提交（`fc41adb` sync facilities redis keys with FacilitiesKey）：

- 运营提供的「视频分析」文案需要作为第 12 个内置技能 `video-analysis` 接入 `SkillsProvider`，并支持 facilities 覆盖。
- 新技能的两个覆盖键 `override:skill-video-analysis-description` / `override:skill-video-analysis-instructions` 需要同步进 `site` 的可编辑白名单，否则运维无法在编辑器里查看和修改。
- 需要判断是否涉及 migration、环境变量 / Secret / IAM、在途 workflow，以及发布顺序与回滚。

## Decision

1. **七份主容器一起从 `faary/agent-worker:0.0.60` 升到 `0.0.61`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.60..worker-0.0.61` 的 `migrations/` 无变化，最新 migration tag 仍为 `migration-0.0.8`。
3. **`facilities/site` 从 `0.0.15` 升到 `0.0.16`**：只换 tag 并把清单注释与文档里的白名单从 31 个键 / 11 组技能更新为 33 个键 / 12 组技能；环境变量、探针、资源、安全上下文不变。
4. **无新环境变量 / Secret / IAM**：两个上游提交只涉及技能注册、技能文案、facilities 键常量与开发用 `.agents/skills`；七份 worker 清单除 tag 外不变。
5. **上游 0.0.61 的行为**（`xxx.agent`，`worker-0.0.60..worker-0.0.61`）：
   - `harness/skills/facilities_skill.py` 的 `_FACILITY_SKILLS` 在 `creator-analysis` 之后追加 `video-analysis`，内置描述来自 `video-analysis-description.md`（116 字符）、正文来自 `video-analysis-instructions.md`（6428 字符）；`_BUILTIN_DESCRIPTIONS` / `_BUILTIN_INSTRUCTIONS` 自动读取这两份新文件，技能总数为 12。
   - `harness/__init__.py` 的 `FacilitiesKey` 新增 `skill_video_analysis_description = "override:skill-video-analysis-description"` 与 `skill_video_analysis_instructions = "override:skill-video-analysis-instructions"`；覆盖规则与其它技能一致：`USE_FACILITIES` 开启且覆盖内容非空时生效，否则回退内置文案，读取方是 dispatcher / worker 的 skills provider（guest 没有 skills provider，不生效）。
   - 提交 `ebe4824` 只在 `xxx.agent` 仓库内新增 `.agents/skills/gemini-api-dev` 与 `skills-lock.json` 条目，属于开发侧技能，不会进入运行时 `SkillsProvider`。
6. **上游 site 0.0.16 的行为**（`xxx.facilities-site`，`v0.0.15..v0.0.16` 指向 `fc41adb`）：`backend/redis_config_manipulate.ts` 新增 `override:skill-video-analysis-description`（`size_type: short-chunk`）与 `override:skill-video-analysis-instructions`（`size_type: article`）两条白名单，均不配置 `zod_type`（按任意文本放行），位置在所有既有键之后；白名单总数 31 → 33、技能 11 组 → 12 组。
7. **在途 workflow**：技能内容属于 skills provider、不改变 workflow 的命令序列，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `video-analyse` / `CrontabDispatcherWorkflow` 都不需要 drain / terminate。技能在 workflow 启动时构建一次，已有会话要等 `continue-as-new` 或新建才会看到 `video-analysis`；`override:skill-*` 在 `continue-as-new` 时重新读取。
8. **部署顺序**：`site` 0.0.16 先应用也不会出错（worker 0.0.61 之前没人读这两个新键）；worker 0.0.61 即使先于 site 0.0.16 应用，也只会因为没有覆盖而使用内置文案。两个镜像的 tag 已在上游仓库本地创建（`docker_build.sh` 推送成功后建 tag），本次只交付清单变更，两个单元都不是 `development`，由人确认后执行 `apply.sh`。
9. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 修正上一轮遗漏的当前 tag 并追加两条历史；`PROJECT_STRUCTURE.md`、`README.md`、`namespaces/facilities/site-deployment.yaml` 注释与 [`facilities site note`](2026-12-02-add-facilities-site.md) 同步 0.0.61 / 0.0.16 的事实与白名单数量。

## Alternatives considered

- **只升 worker 或只升 site**：两者配套的是同一对 facilities 覆盖键；分开升级不会出错，但会让运维在站点上暂时看不到新键（worker 先）或多出没人读取的键（site 先）。按历史约定同轮升级，落选。
- **同轮升 migration**：`worker-0.0.60..worker-0.0.61` 没有 migration 改动，最新 tag 仍 `migration-0.0.8`；保持 `0.0.8`。落选。
- **把 `video-analysis` 文案拼进 dispatcher 基础指令**：运营文案以独立技能提供，按场景由 `load_skill` 加载；拼进基础指令会每轮占用 system prompt 上下文。落选，沿用 `FACILITY_SKILLS` 注册表机制。
- **用 dev 依赖或把 `.agents/skills/gemini-api-dev` 同步进站点**：`gemini-api-dev` 是源码仓库的开发技能，不是 agent 运行时内置技能，也不属于 facilities 白名单。落选。

## Consequences

- 第 12 个内置技能 `video-analysis` 对所有 workflow 重新启动后的 dispatcher / worker 可见，每轮 system prompt 多一条 116 字符的技能描述；正文 6428 字符只在 `load_skill` 时读取。
- 运维可以在 site 编辑器里查看和修改这两个新覆盖键；未保存覆盖时使用内置文案。`USE_FACILITIES` 关闭或 Redis 不可达时回退内置文案。
- workflow 命令序列不变，发布不需 drain；已有会话在 continue-as-new 前仍用旧技能列表。
- 回滚只需把七处 worker tag 换回 `0.0.60`、site tag 换回 `0.0.15`；无 schema / 数据变更，回滚后 site 上已保存的两个新键会留在 Valkey 里但旧 worker 不读取，无副作用。

## Testing

- 源码核对：`git log --oneline worker-0.0.60..worker-0.0.61` 为 `ebe4824`、`327e778`；`git diff --stat` 涉及 `harness/__init__.py`、`harness/skills/facilities_skill.py`、两份新技能 Markdown、`skills-lock.json`、`.agents/skills/gemini-api-dev/**` 与 note；`git diff worker-0.0.60..worker-0.0.61 -- migrations` 为空；`git diff` 没有环境变量 / CLI 参数改动。
- site 源码核对：`git log --oneline v0.0.15..v0.0.16` 为 `fc41adb`；`backend/redis_config_manipulate.ts` 只新增上述两条白名单；脚本对比 `FacilitiesKey` 与 `facilityRedisKeys` 为 33 对 33、无缺失无多余。
- 清单核对：`grep` 确认七处 `faary/agent-worker:0.0.61`、一处 `agent-worker-migration:0.0.8`、一处 `facilities/site:0.0.16`；`kubectl kustomize namespaces/faary` 与 `kubectl kustomize namespaces/facilities` 渲染通过；`git diff --check` 通过。
- 只读校验，未对集群执行 apply；`faary` 与 `facilities` 都不是 `development` 单元，真正 apply 由人执行。

## Related

- [agent-worker 0.0.60（上一版本）](2026-12-22-upgrade-faary-agent-worker-0.0.60.md)：资产工具改用 `markdown_address`、读取只传 key。
- [facilities site 说明](2026-12-02-add-facilities-site.md)：白名单与站点行为，已同步 0.0.16。
- [account-launch 技能与 site 0.0.15 同批升级](2026-12-21-upgrade-faary-agent-worker-0.0.48-and-site-0.0.15.md)：上一次技能覆盖键同步的先例。
- 上游 `xxx.agent` 的 `worker-0.0.61` tag（`327e778`）与其 note `.agents/notes/implemented/feature/2026-12-23-video-analysis-skill.md`、`.agents/notes/implemented/feature/2026-12-03-facility-skills.md`。
- 上游 `xxx.facilities-site` 的 `v0.0.16` tag（`fc41adb`）与其 note `.agents/notes/implemented/feature/2026-12-21-sync-facilities-redis-keys.md`。
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
