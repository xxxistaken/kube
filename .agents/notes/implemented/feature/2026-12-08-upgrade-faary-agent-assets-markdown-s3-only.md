# Agent Note: 升级 faary agent-assets 到 0.0.4 / migration 0.0.3（Markdown 正文只存 S3）

Status: implemented

## Problem

`faary` 的 `agent-assets` 当前 pin 主镜像 `0.0.3`、init 迁移镜像 `0.0.2`。上游 `service-0.0.3..service-0.0.4` 与 `migration-0.0.2..migration-0.0.3` 只包含一个提交 `789ad8d`（Store markdown content only in S3），同时改了三件事：

- 服务把 Markdown 正文从“阈值内联在 `assets.content`、超阈值写 R2 并用 `content_s3_key` 记录对象 key”改成“一律先写 R2（对象 key `markdown/<资产 key>`），数据库只存元数据”；`assets.content` 只保留外部链接 URL。
- 新增增量迁移 `2_markdown_s3_only`：检测到存量 Markdown 行 `content` 非空时直接 `raise exception`，否则删除 `content_s3_key` 并增加 `ck_assets_content_by_type`；`down` 恢复列并按 `markdown/<key>` 回填。
- 环境变量 `AGENT_ASSETS_INLINE_CONTENT_LIMIT` 改名为 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES`（只限制外部链接 URL），旧变量保留为 deprecated 回退，新变量优先，默认仍是 4096。

本仓库的迁移是 init 容器、在主容器之前执行；上游注记建议“先上线不再读 `content_s3_key` 的新服务，再执行 migration”。滚动更新期间旧 Pod 会在新 Pod 的 init 执行迁移后、新 Pod Ready 前继续服务，需要判断这个顺序、存量数据不满足条件时的失败模式，以及是否要补环境变量。

## Decision

1. **同轮升两个 tag**：主镜像 `0.0.3` → `0.0.4`，init 迁移镜像 `0.0.2` → `0.0.3`；两者来自上游同一提交 `789ad8d`。清单只改两处 `image`，`replicas`、探针、NetworkPolicy、Secret 引用都不变。
2. **环境变量不变**：清单原本没有设置 `AGENT_ASSETS_INLINE_CONTENT_LIMIT`，现在也不设置 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES`；应用默认值仍是 4096 字节，外部链接 URL 上限行为不变。`SECRETS.md` 与集群侧 Secret 键都不需要改。
3. **保留 init 容器迁移**：新 Pod 启动前由 `migrate ... up` 应用 `2_markdown_s3_only`。存量 Markdown 行有内联正文时迁移会失败，init 容器不通过、新 Pod 不会 Ready；Deployment 保持旧 Pod 服务（rollout 停住但不是全挂）。这比在 SQL 里静默清空正文安全，也是上游有意的保护。golang-migrate 在运行迁移前置 `dirty`，失败后会留下 `version = 2, dirty = true`，修完数据要先用同一镜像 `migrate force 1` 再重试。
4. **接受滚动更新期间的旧 Pod 报错窗口**：迁移删列后到旧 Pod 退出前，`0.0.3` 的 `assetColumns` 仍会查询 `content_s3_key`，旧 Pod 的 Markdown 读取与保存会短暂报错。当前清单里没有任何调用方（见 README「尚无调用方」），窗口内没有业务流量；`replicas: 1`，窗口从迁移执行持续到新 Pod Ready、旧 Pod 退出（含拉镜像与启动时间）。
5. **后续出现调用方时的发布顺序**：一旦 `agent-worker-activities` 等开始调用 agent-assets，再遇到删列/改列这类破坏性迁移，应改成“先上线新代码、再由人单独执行迁移”（独立 Job 或手工 `migrate`）；`strategy: Recreate` 只在能接受停机时使用。本次的 init 顺序不应被当作通用做法。
6. **登记与同步**：`IMAGE_TAG_HISTORY.md` 更新两个当前 tag 并追加两条历史；`README.md` 的对象存储、迁移与 apply 前提改成 0.0.4 的现状；[初装 note](2026-12-08-add-faary-agent-assets.md) 同步 tag、迁移与 Gotenberg 事实并链到本 note。

## 发布前检查

- 确认没有内联 Markdown 存量：

  ```sql
  select count(*)
  from assets
  where content_type = 'markdown'::asset_content_type
    and content is not null;
  ```

  结果必须为 0。0.0.3 会把不超过 4096 字节的 Markdown 直接写进 `assets.content`，所以只要该服务实际用过，就可能存在这类行。若结果非 0，先把正文搬到 R2 的 `markdown/<资产 key>`（再加上环境级 `S3_PREFIX`）、把 `content` 置 NULL，再 apply；否则 `2_markdown_s3_only` 失败、init 容器不通过。
- 如果 agent-assets 从未 apply、库里还没有 `assets` 表，跳过上面的检查；首次 apply 会依次执行 `1_init` 与 `2_markdown_s3_only`，没有存量行。
- `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES` 不需要注入；确认清单里确实没有旧的 `AGENT_ASSETS_INLINE_CONTENT_LIMIT`，否则它会作为回退参与解析。
- 迁移失败会留下 `dirty` 版本；修完存量数据后先跑 `migrate -path /migrations -database <uri> force 1`（上一版本），再重新 apply 让 `up` 重试 `2_markdown_s3_only`。
- `faary` 是线上单元，只由人确认后执行 `./namespaces/faary/apply.sh`；apply 后先看 init 日志确认 `2_markdown_s3_only` 已应用成功。

## Alternatives considered

**只升主镜像、不升迁移镜像**：0.0.4 兼容旧 schema（多出的 `content_s3_key` 不影响新查询），能启动；但 Markdown 已全部写 R2，数据库还保留无用的列，`ck_assets_content_by_type` 也不生效，schema 与代码长期不一致。落选。

**只升迁移镜像、不升主镜像**：旧 `0.0.3` 查询 `assetColumns` 时会引用被删除的 `content_s3_key`，迁移后服务不可用。落选。

**把 Deployment 改成 `strategy: Recreate`，保证旧 Pod 先退出再迁移**：能严格满足上游建议的顺序，但迁移因存量数据失败时会先杀掉唯一旧 Pod，从“rollout 停住但可用”变成“直接不可用”；当前没有调用方，收益不抵代价。落选。

**拆成独立 migration Job，先 deploy 新代码再跑迁移**：顺序最正确，但要新增 Job 或手工步骤，并依赖人控制 apply 顺序；当前没有调用方，留作后续破坏性迁移的选项。本次落选。

**在清单里显式写 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES=4096`**：与默认值相同，只是多一处要维护的常量，还会掩盖“默认值就是 4096”这一事实。落选。

**把旧的 `AGENT_ASSETS_INLINE_CONTENT_LIMIT` 改名写进清单**：清单原本没设它，改名没有实际效果；旧变量还会继续作为 deprecated 回退被读取。落选。

## Consequences

- Markdown 的每次保存与读取都依赖 R2；小正文不再从 Postgres 直读，R2 故障会放大到所有 Markdown 读写。
- 数据库行、备份与列表查询不再携带 Markdown 正文；`assets.content` 只存外部链接 URL，由 `ck_assets_content_by_type` 约束。
- `2_markdown_s3_only` 一旦 `up`，`schema_migrations` 记录版本 2。回滚镜像到 `0.0.3` 前必须先执行 `migrate ... down 1` 恢复 `content_s3_key`（down 会按 `markdown/<key>` 回填），否则旧代码查询缺列。
- 迁移失败会留下 `dirty` 版本 2，重试前必须 `force 1`；这不是无损的自动化流程，发布时应先做上面的存量检查。
- 本次未 apply；发布后如需确认，init 日志里应看到 `2_markdown_s3_only` 应用成功。

## Testing

2026-12-08 只读校验（本地 OrbStack 集群，未 apply）：

- `kubectl kustomize namespaces/faary`：渲染出 `agent-assets:0.0.4` 与 `agent-assets-migration:0.0.3`，init args 保留 `$(RDS_AGENT_ASSETS_URI)`；
- `kubectl apply --dry-run=client -f <rendered>`：全部对象通过客户端校验；
- `kubectl diff -k namespaces/faary -n faary`：只读执行成功（本地集群没有 faary 业务对象，diff 全为新增）；
- 清单 env 与 Secret 键未变，与 `SECRETS.md` 一致；没有新增 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES` / `AGENT_ASSETS_INLINE_CONTENT_LIMIT`。

生产集群的 `kubectl diff -k` 与真正 apply 由人用正确 context 执行。

## Related

- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置与 Secret 键。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：两个镜像的当前 tag 与升级历史。
- 上游 `faary.ai/agent-assets` 仓库的提交 `789ad8d`（`Store markdown content only in S3`）及其 note `2026-12-08-markdown-content-only-in-s3.md`。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
