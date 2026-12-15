# Agent Note: 升级 faary/gateway-site 到 0.0.2（法律页文案更新）

Status: implemented

## Problem

`faary` 的 `gateway-site` Deployment 仍 pin 在 `faary/gateway-site:0.0.1`。应用仓库 `xxx.gateway` 的 `v0.0.2`（提交 `dc6fc1e`）按 2026-12-09 生效的新版法律文本更新了官网的 Privacy Policy 与 Terms of Service 文案；`v0.0.2` 与 `v0.0.1` 只差这一处文案和一份上游 note。

## Decision

1. **`faary/gateway-site` 从 `0.0.1` 升到 `0.0.2`**：只改 `namespaces/faary/gateway-site.yaml` 的镜像 tag。
2. **清单其余部分不变**：变更只在 `lib/i18n/en.json` 与 `lib/i18n/es.json` 的字典型数据里，页面组件、路由、R2 / gRPC 配置与运行时行为都没有变化；环境变量、Secret 引用、探针、资源与安全上下文保持原样。无数据库，无 init 迁移。
3. **同步文档**：`IMAGE_TAG_HISTORY.md` 的当前版本与更新历史同步为 `0.0.2`。

### 上游 0.0.2 的内容（`xxx.gateway`）

- `lib/i18n/en.json` / `lib/i18n/es.json`：`privacy` 与 `terms` 更新为 2026-12-09 版本，日期字段同步；新增 Gmail 只读接入（`gmail.readonly`）与 Google API 数据使用披露，把旧的 app 注册 / 登录 / 账号删除表述改为聊天方式断开连接与申请删除，英文保持原文、西语同步翻译。
- 上游 note `.agents/notes/implemented/feature/2026-12-15-update-legal-pages.md` 记录文案来源与取舍（源 Markdown 在 `.gitignore` 覆盖的 `dev-docs/`，运行时唯一来源仍是两份 locale 字典）。

### 发布注意

- **只换 tag**：无需配合新环境变量、Secret 键、IAM 或迁移镜像，也不影响 `/s/<key>` 分享页与 R2 读取。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。

## Alternatives considered

**同时修改页面组件或数据格式**——上游本次只改 locale 字典，现有 `LegalPage` / `LegalBlock` / `RichTextPart` 已能渲染新文本（含 `mailto:` 与站内 `/privacy` 链接）；改清单或组件没有收益。落选。
**只升英文文案**——会让西语页面停在旧版账号模型且缺少 Gmail 披露；两份 locale 需保持一致，上游已同步更新。落选。

## Consequences

- 官网英/西双语 Privacy 与 Terms 页面显示 2026-12-09 版本的新法律文本，包含 Gmail 只读接入说明。
- 清单与运行时配置无改名、无新增变量，回滚只需把 tag 改回 `0.0.1`。
- 本次未 apply；集群需由人执行 apply 后确认 `gateway-site` Pod 拉起，并抽查 `/en/privacy`、`/es/privacy`、`/en/terms`、`/es/terms` 内容。

## Testing

- 源码侧核对 `git log --oneline v0.0.1..v0.0.2`（只有 `dc6fc1e`）与 `git diff --stat v0.0.1..v0.0.2`（只涉及 locale 字典与上游 note）。
- 清单侧核对 `grep -n 'gateway-site:0.0.2' namespaces/faary/gateway-site.yaml` 一处；`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [官网从 Cloudflare Worker 迁到 EKS（gateway-site）](2026-12-11-move-faary-gateway-to-eks.md)
- 上游源码仓库 `xxx.gateway` 的 `v0.0.2` tag（`dc6fc1e`）
- 上游 note `.agents/notes/implemented/feature/2026-12-15-update-legal-pages.md`
