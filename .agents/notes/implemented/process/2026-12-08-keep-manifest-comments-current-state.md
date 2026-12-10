# Agent Note: 清单注释只写现状，版本历史进 IMAGE_TAG_HISTORY

Status: implemented

## Problem

`namespaces/**/*.yaml` 的注释里积累了大量按版本递增的历史叙述：agent-assets 的 init 迁移注释写到了 0.0.1 / 0.0.2 / 0.0.3，worker 的 facilities、guest handoff、OAuth 事件注释按 0.0.9 → 0.0.19 逐版解释，facilities 的 site / gotenberg 注释带迁移日期，Temporal values 里还留着安装时的 revision 与 Pod 数。

这些内容与 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 的更新历史和 `.agents/notes/` 的决策记录重复：每次升级都要在 YAML 里再补一段，容易漏改；清单 diff 被历史叙述淹没，读者也很难判断哪一句描述的是当前配置。

## Decision

1. **清单注释只描述当前生效的配置**：当前值是什么、为什么这样设、前提与失败模式、需要同步改哪里。不写“哪个版本引入 / 改掉了什么”，也不写变更日期。
2. **版本历史进台账**：tag 的当前值与“旧 tag → 新 tag、原因”写进 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)；行为与结构决策写进 `.agents/notes/`。
3. **需要解释来历时用链接**：清单里可以指向 `IMAGE_TAG_HISTORY.md` 或 note，但不复制历史段落。
4. **本次清理的范围**：
   - `namespaces/faary/agent-assets.yaml`：删除 0.0.x 迁移历史，保留当前存储模型、迁移前置条件与 dirty 版本处理；
   - `agent-worker-{activities,dispatcher,guest}-deployment.yaml` 与 `agent-bridge-deployment.yaml`：删除按版本累积的 facilities / handoff / OAuth / tiktok_shop / run 链接 / 用量日志历史，保留当前行为与前提；
   - `namespaces/faary/headless-services.yaml`、`kustomization.yaml`、`message.yaml`：删除调用方切换日期与“某镜像新增”叙述；
   - `namespaces/facilities/{site-deployment,kustomization,gotenberg}.yaml`：删除站点版本与迁移日期，保留当前键集、访问路径与依赖；
   - `namespaces/faary/temporal-values.yaml`：删除安装日期 / revision / Pod 数，UI pin 只留当前 pin 与原因指针。
5. **保留的注释**：Secret 键前提、NetworkPolicy 语义、镜像 ENTRYPOINT / 端口契约、探针、副本数、迁移失败模式等改清单时必须知道的现状约束。

## Alternatives considered

**保留历史注释，同时在 HISTORY 里再写一份**：仍然重复，升级时要同步两处，且清单 review 仍被历史段落干扰。落选。

**把所有注释删到最少**：会丢掉当前行为的原因与失败模式（例如迁移失败留下 dirty 版本、headless 需要客户端配 `round_robin`、facilities override 在生产即线上 prompt），更容易误改。落选。

**把历史注释移到单独的 YAML 注释文件**：Kubernetes 清单不能引用外部注释文件，读者也不会跳转过去。落选。

**只清理 agent-assets，不动 worker / facilities**：这次的触发点是 agent-assets，但同样的版本叙述在其它清单里更多；只修一处会让规则看起来只对单个文件生效。落选。

## Consequences

- 清单更短、diff 更聚焦；升级时只改 tag 与当前行为，历史追加到 `IMAGE_TAG_HISTORY.md`。
- 查“某行为从哪个版本开始 / 为什么改”需要跳转 HISTORY 或 note，清单不再自带时间线。
- 仍需人工保证改 tag 时同步 HISTORY，与 [集中维护镜像 tag 历史与 Secret 键表](2026-12-01-centralize-image-tags-and-secrets.md) 的约定一致。
- 本次只改注释，不改任何对象字段；但注释变化会让清单文件的 diff 变大，review 时以渲染结果为准。

## Testing

2026-12-08 只读校验：

- `kubectl kustomize namespaces/faary`、`namespaces/cloudflare`、`namespaces/facilities`、`namespaces/development` 均渲染通过；
- `kubectl apply --dry-run=client` 对渲染结果通过；
- `grep` 检查 `namespaces/**/*.yaml` 的注释中不再有 `0.0.x 起` 这类版本叙述或变更日期；note 路径里的日期除外；
- 未 apply：`faary` / `cloudflare` / `facilities` 都是非 development 单元，只由人确认后执行各自的 `apply.sh`。

2026-12-10 复查（agent-worker `0.0.21` 升级后）：

- 发现规则被后来的升级改回去的版本叙述，改写为现状而不改任何字段：`agent-worker-activities` 的「迁移 0.0.3 起 …；0.0.4 再 …」与「0.0.20 起 agent assets …」、`agent-worker-worker` 的「迁移 0.0.4 的 …」、`agent-worker-dispatcher` 的「migration 0.0.4 已加 `worker` 枚举」、`agent-assets` 的「0.0.7 起 …」「0.0.6 及以前 …」「2026-12-09 起，此前 …」「0.0.5 依次应用 …」「0.0.7 的代码与 0.0.6 及以前 …」与「2026-12-09 探测 …」；
- 改写后 `kubectl kustomize namespaces/faary` 的输出与改写前逐字节相同（`diff -q` 无差异），说明只动了注释；
- 重新 `grep`：`namespaces/**/*.yaml` 里不再有 `X.Y.Z 起` / `及以前` / `此前的` / `原先` 这类版本叙述，剩下的日期只在 note 路径里。

## Related

- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：镜像与 chart 的当前值与更新历史。
- [集中维护镜像 tag 历史与 Secret 键表](2026-12-01-centralize-image-tags-and-secrets.md)：台账的单一记录处与文档边界。
- [agent-assets 0.0.4 升级 note](../feature/2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)：被清理的迁移历史对应的决策记录。
