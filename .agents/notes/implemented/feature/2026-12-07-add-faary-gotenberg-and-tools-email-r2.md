# faary 新增独立无状态 Gotenberg 渲染服务与 tools 邮件/R2 配置

Status: implemented
Date: 2026-12-07
Owner: faary

## 背景

`faary/tools` 与 `faary/website` 对齐升级到 `0.0.5`：
- `tools` 新增数据表（由既有 `migrate` init 容器随同镜像自动迁移），并新增邮件发送（Resend / SMTP）、Cloudflare R2 对象存储与 Gotenberg 文档渲染配置；
- `website` 同样需要调用 Gotenberg 渲染器。

## 决策

1. **在 `faary` 命名空间独立部署无状态 `gotenberg`**：
   - 新增 `namespaces/faary/gotenberg.yaml`，包含单副本 `Deployment`（镜像见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)，探针 `GET /health:3000`）与 ClusterIP `Service` `gotenberg:3000`，并纳入 `namespaces/faary/kustomization.yaml`。
   - 不纳入 `services-networkpolicy.yaml` 的 `cloudflare` 入站放行列表，仅作为 `faary` 内部渲染服务使用；`tools` 与 `website` 通过 `GOTENBERG_URL=http://gotenberg:3000` 调用。
2. **凭据走 `faary/secrets`，非敏感配置直接写进清单**：
   - `SMTP_PASSWORD` 与 `R2_SECRET_ACCESS_KEY` 属于凭据，经 `secretKeyRef` 引用 `faary/secrets` 中的 `smtpPassword` 与 `r2SecretAccessKey`（键名登记见 [`SECRETS.md`](../../../../SECRETS.md)），不入库明文。
   - `RESEND_API_KEY`（当前留空）、`SMTP_HOST`、`SMTP_PORT`、`SMTP_USERNAME`、`EMAIL_FROM`、`R2_ACCESS_KEY_ID`、`R2_ACCOUNT_ID`、`R2_BUCKET`、`GOTENBERG_URL` 直接写在清单环境变量中。

## 备选方案与取舍

- **将 Gotenberg 作为 sidecar 塞进 `tools` / `website` Pod**：放弃。`tools` 与 `website` 都需要调用 Gotenberg，sidecar 会导致两份 Chromium/LibreOffice 内存开销，且与业务容器生命周期耦合；独立无状态 Deployment + Service 更省资源、便于单独扩缩容与排查。
- **把所有新增变量全部放进 Secret**：放弃。仅把密码/密钥（`SMTP_PASSWORD`、`R2_SECRET_ACCESS_KEY`）放进 Secret，其余非敏感标识留在清单中，便于 review 与 diff。

## 验证

- 只读校验：`kubectl kustomize namespaces/faary` 正常渲染 `gotenberg` Deployment/Service 及 `tools`/`website` 新环境变量。
- 集群侧操作由人确认后执行：先在 `faary/secrets` 中补充 `smtpPassword` 与 `r2SecretAccessKey`，再执行 `namespaces/faary/apply.sh`。
