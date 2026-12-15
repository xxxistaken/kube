# Agent Note: 升级 faary/gateway-site 到 0.0.3（法律页再更新）

Status: implemented

## Problem

`faary` 的 `gateway-site` Deployment 仍 pin 在 `faary/gateway-site:0.0.2`。应用仓库 `xxx.gateway` 的 `v0.0.3`（提交 `f4e1088`）把官网 Privacy Policy 与 Terms of Service 更新为 2026-12-14 生效的新版文本；`v0.0.2..v0.0.3` 只差这一处文案与上游 note 同步。

## Decision

1. **`faary/gateway-site` 从 `0.0.2` 升到 `0.0.3`**：只改 `namespaces/faary/gateway-site.yaml` 的镜像 tag。
2. **清单其余部分不变**：变更只在 `lib/i18n/en.json` 与 `lib/i18n/es.json` 的字典数据里，页面组件、路由、R2 / gRPC 配置与运行时行为都没有变化；环境变量、Secret 引用、探针、资源与安全上下文保持原样。无数据库，无 init 迁移。
3. **同步文档**：`IMAGE_TAG_HISTORY.md` 的当前版本与更新历史同步为 `0.0.3`。

### 上游 0.0.3 的内容（`xxx.gateway`）

- `lib/i18n/en.json` / `lib/i18n/es.json`：`privacy` 与 `terms` 更新为 2026-12-14 版本，日期字段同步；明确账号可在网站或聊天中创建、用于注册与账号管理，登录凭据与账号责任；新增 TikTok Shop 创作者接入披露（访问联盟信息与创作者合作数据、仅在用户在聊天中审阅并批准内容后经授权发布带商品链接的 shoppable videos、读取发布状态与视频表现指标、可随时撤销授权）。
- 上游 note `.agents/notes/implemented/feature/2026-12-15-update-legal-pages.md` 同步更新文案来源与结论。

### 发布注意

- **只换 tag**：无需配合新环境变量、Secret 键、IAM 或迁移镜像，也不影响 `/s/<key>` 分享页与 R2 读取。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。

## Alternatives considered

**跳过 0.0.3、等待更多变更一起发**——0.0.3 只有法律文案更新且是独立可发布的版本；按用户要求直接再升一个版本。落选。
**回改 0.0.2 的 note 当作 0.0.3 的记录**——0.0.2 与 0.0.3 是两次不同的文案版本，各自保留记录便于追溯。落选。

## Consequences

- 官网英/西双语 Privacy 与 Terms 页面显示 2026-12-14 版本的新法律文本，包含账号注册/管理与 TikTok Shop 发布披露。
- 清单与运行时配置无改名、无新增变量，回滚只需把 tag 改回 `0.0.2`。
- 本次未 apply；集群需由人执行 apply 后确认 `gateway-site` Pod 拉起，并抽查 `/en/privacy`、`/es/privacy`、`/en/terms`、`/es/terms` 内容。

## Testing

- 源码侧核对 `git log --oneline v0.0.2..v0.0.3`（只有 `f4e1088`）与 `git diff --stat v0.0.2..v0.0.3`（只涉及 locale 字典与上游 note）。
- 清单侧核对 `grep -n 'gateway-site:0.0.3' namespaces/faary/gateway-site.yaml` 一处；`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [官网从 Cloudflare Worker 迁到 EKS（gateway-site）](2026-12-11-move-faary-gateway-to-eks.md)
- [gateway-site 0.0.2 升级（法律页 2026-12-09 版）](2026-12-15-upgrade-faary-gateway-site-0.0.2.md)
- 上游源码仓库 `xxx.gateway` 的 `v0.0.3` tag（`f4e1088`）
- 上游 note `.agents/notes/implemented/feature/2026-12-15-update-legal-pages.md`
