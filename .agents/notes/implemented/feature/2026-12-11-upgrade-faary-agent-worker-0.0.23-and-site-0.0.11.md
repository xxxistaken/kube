# Agent Note: agent-worker 0.0.23 与 facilities site 0.0.11——tiktok-live-shopping 技能

Status: implemented

## Problem

线上 `faary` 的五个 agent-worker Deployment 仍 pin 在 `faary/agent-worker:0.0.22`，`facilities` 的运维站点 `site` 仍 pin 在 `facilities/site:0.0.10`。两个源码仓库同一天先后各有一个提交，是同一个功能的两半：

- `xxx.agent` 的 tag `worker-0.0.23` 指向 `44cd117`（feat(skills): add tiktok-live-shopping facility skill）：新增第 10 个内置技能 `tiktok-live-shopping`（美区 TikTok Shop 直播带货），正文是两个 Markdown（`tiktok-live-shopping-description.md` / `-instructions.md`），`FACILITY_SKILLS` 表加一项（排在 `tiktok-shop-product-recommendation` 之后、`creator-analysis` 之前），`FacilitiesKey` 加一对覆盖键 `override:skill-tiktok-live-shopping-description` / `-instructions`；`PROJECT_STRUCTURE.md` 的技能数从 9 改成 10、正文合计约 43 KB → 46 KB。
- `xxx.facilities-site` 的 tag `v0.0.11` 指向 `43aee3e`（add facilities keys for skill tiktok-live-shopping）：`backend/redis_config_manipulate.ts` 的白名单加同两个键（`short-chunk` / `article`，不登记 zod schema），排在 `post-writing` 那对键之后；站点 note 的技能数从 9 改成 10。

用户的要求是：把 `faary/agent-worker` 升到 `0.0.23`、`facilities/site` 升到 `0.0.11`。

## Decision

1. **worker 五份清单一起升**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-bridge` 的主容器全部 `0.0.22` → `0.0.23`。同一个镜像被五个进程共用，只改一部分会让同一 Pod 跑两个 tag、五个进程版本漂移。
2. **site 只换 tag**：`site-deployment.yaml` 的镜像 `0.0.10` → `0.0.11`；环境变量（`REDIS_URL` / `PORT`）、探针、资源、安全上下文、Service、访问路径都不变。
3. **迁移不动**：`worker-0.0.22..worker-0.0.23` 没有 `migrations/` 改动，`agent-worker-migration` 保持 `0.0.4`；不要为版本号整齐而升迁移镜像。
4. **不需要 drain**：新增技能只改 skills provider 的内容（技能表与正文在模块导入期读入，随 system prompt 进入模型请求），不新增 workflow 命令、不新增 activity 调用，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 的旧 history 重放不会遇到新命令。
5. **技能内容的生效时机与命令无关**：技能内容在 workflow 启动时构建一次，所以已有会话要到下一次 `continue-as-new` 或新建会话才看到新技能（`override:skill-tiktok-live-shopping-*` 的覆盖同理）。这是既有的技能加载机制，不是本次引入。
6. **两个单元可以任意先后应用，且都安全**：worker 0.0.22 不读这两个新键，站点先升级只是多出两个暂时没人读的可编辑项；worker 先升级、站点后升级时，这两个键暂时无法从站点覆盖，回落到镜像内置内容。两个镜像来自同一天的同一批功能，本次一起交付。
7. **注释只写现状**：`site-deployment.yaml` 与 `namespaces/facilities/kustomization.yaml` 的键数改成 27、技能组数改成 10 并列出新技能名；`agent-worker-worker` 的注释把技能正文覆盖的例子补上 `tiktok-live-shopping`。版本历史只写在 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)，不复制进 YAML。
8. **未 apply**：`faary` 与 `facilities` 都不是 `development` 单元，按[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)只交付配置与只读校验，发布由人确认后执行。

## 上游行为边界

- **技能内容**：`description` 是一行（进 system prompt 的技能目录，供模型决定是否 `load_skill`）；`instructions` 是一份直播带货操作稿，分播前准备与预热、整场排品与商品顺序、单品讲法与演示、开场 / 互动 / 换品 / 收尾四段，正文里有 TikTok 官方开播说明与美区联盟 / LIVE Giveaway 文档链接，并提醒“门槛按当期政策及本人账号状态核对”。
- **覆盖键没有 schema**：两键都未登记 zod schema，站点按任意文本放行；`description` 用 `short-chunk`、`instructions` 用 `article`。沿既有限制，纯空白或超过 1024 字符的覆盖会在 workflow 侧抛 `ValueError`，让该 workflow task 反复失败。
- **两个进程都读**：dispatcher 与 worker 各有 skills provider，`USE_FACILITIES=true` 时读取 `override:skill-{name}-description|instructions`；guest 没有 skills provider，这些键在 guest 侧不生效。
- **正文体积**：新增正文 48 行，10 个技能正文合计约 46 KB（应用仓库 `PROJECT_STRUCTURE.md` 的记录）；dispatcher 的 system prompt 只多一行 description。
- **不涉及**：无新 CLI 选项、无新环境变量、无新 Secret 键、无 IAM 权限变化、无 protobuf / schema 变更。

## Alternatives considered

**只升 worker、不升 site**——技能能用，但运营没法从站点改稿，只能 `redis-cli` 手写键；两个仓库本来就是同一批提交，没有理由拆开。落选。

**只升 site、不升 worker**——白名单里多出两个没人读的键，界面上“可编辑但无效”，反而误导运营；真要分先后，worker 先行更不容易误判。落选。

**给两个新键自建 zod schema（如限长度、限语言）**——上游没有为技能覆盖登记 schema，站点的 schema 集合要与应用侧保持一致；单方面加校验会在上游下一次发布时冲突，也会让人以为键有格式契约。落选。

**同轮把 `agent-worker-migration` 升一版**——该区间没有 `migrations/` 变更，升了只会让 init 容器多跑一次无意义的 `up`。落选。

**发布前 drain 在途 workflow**——本次没有新增 activity / 命令，drain 只是让服务短暂停摆，收益为零。落选。

**先确认 ECR 已有两个镜像再改清单**——本机 AWS 身份没有 `ecr:DescribeImages` 权限，无法核对；`docker_build.sh` 只在 `docker push` 成功后才创建本地 git tag，两个 tag 都存在，据此推断已推送。落选，保持配置先行的顺序。

## Consequences

- 站点可编辑键 25 → 27、技能组 9 → 10；能访问 Cloudflare Access 的人可以改这两个键，而内容覆盖对**所有**会话生效（0.0.17 起），所以等同改线上 prompt。
- worker 侧多一个内置技能，`load_skill` 的候选从 9 个变 10 个；技能正文不计入每轮上下文，只多一行 description。
- 发布动作只是新 image tag：不需要迁移、不需要改 Secret、不需要动 IAM；`imagePullPolicy: IfNotPresent` 下换 tag 会重拉，复用旧 tag 则要 `kubectl -n <ns> rollout restart`。
- 已有会话在下一次 `continue-as-new` 或新建前看不到新技能与新覆盖；想立刻生效要让对应 workflow 结束或 CAN。
- 未在集群里验证（集群不可达），也没有验证模型是否会 `load_skill` 该技能、覆盖键读写是否正常。

## Testing

2026-12-11 只读校验：

- `kubectl kustomize namespaces/faary` 渲染通过：五处主容器都是 `faary/agent-worker:0.0.23`，init `migrate` 仍是 `faary/agent-worker-migration:0.0.4`。
- `kubectl kustomize namespaces/facilities` 渲染通过：`site` 为 `facilities/site:0.0.11`，`gotenberg/gotenberg:8` 与 `valkey/valkey:9-trixie` 不变。
- 仓库内 grep 确认没有遗留 `faary/agent-worker:0.0.22` 与 `facilities/site:0.0.10` 的引用；文档里的键数 / 技能数已同步为 27 / 10。
- 没跑成 `kubectl apply --dry-run=client` / `--dry-run=server` 与 `kubectl diff -k`：本机 orbstack 集群（`k8s.orb.local:26443`）不可达，`--validate=false` 的 client dry-run 在 discovery 阶段超时后报 `unable to recognize "namespaces/faary": Get "https://k8s.orb.local:26443/api?timeout=32s": EOF`，`--dry-run=server` 与 `diff` 同样不可用；没有创建或修改任何集群对象。
- 源码侧用 `git log/diff worker-0.0.22..worker-0.0.23` 与 `git diff v0.0.10..v0.0.11` 核对：各只有一个 commit，且就是上面列出的改动，没有 migrations、CLI 参数或环境变量的变化。
- 无法从本机确认 ECR 里已有 `0.0.23` / `0.0.11`：本机 AWS 身份没有 `ecr:DescribeImages` 权限；依据是 `docker_build.sh` 只在 push 成功后建 tag。

## Related

- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.22（用量日志 / LOG_STREAM）](2026-12-10-upgrade-faary-agent-worker-0.0.22.md)
- [facilities 内部运维站点 site](2026-12-02-add-facilities-site.md)
- [facilities 内容覆盖对所有会话生效](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- [清单注释只写现状](../process/2026-12-08-keep-manifest-comments-current-state.md)
- 镜像 tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 上游设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/feature/2026-12-11-tiktok-live-shopping-skill.md` 与 `xxx.facilities-site` 的 `.agents/notes/implemented/feature/2026-12-02-redis-config-editor.md`（跨仓库，无法用相对链接）。
