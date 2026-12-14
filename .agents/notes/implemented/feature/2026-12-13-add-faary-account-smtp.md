# Agent Note: 为 faary/account 增加 SMTP 邮件配置

Status: implemented

## Problem

`faary/account` 需要发送邮件，但清单里缺少 SMTP 相关环境变量配置，无法复用线上已有的邮件发信通道。

## Decision

参照 [tools.yaml](../../../../namespaces/faary/tools.yaml) 的邮件发送段，在 [account.yaml](../../../../namespaces/faary/account.yaml) 主容器 `account` 中增加同一套 SMTP 环境变量：

- `SMTP_HOST=smtp.qq.com`
- `SMTP_PORT=465`
- `SMTP_USERNAME=moerabbit@foxmail.com`
- `SMTP_PASSWORD`：复用同命名空间 Secret `secrets` 的 `smtpPassword` 键（不新增 Secret 键）
- `EMAIL_FROM=Faary <noreply@faary.ai>`（`tools` 使用 `Faary <support@faary.ai>`）

同步更新 [SECRETS.md](../../../../SECRETS.md) 中 `smtpPassword` 的消费方列表与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 为 `account` 单独签发一组 SMTP 凭据并新增 Secret 键：当前与 `tools` 共用同一个发信邮箱与授权码，无需重复维护。

## Impact

- 轮换 `faary/secrets` 的 `smtpPassword` 时，需同时重启 `tools` 与 `account`。
- `faary` 不属于 `development` 单元，按应用边界未自动 apply，由人确认后执行 `namespaces/faary/apply.sh`。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`account` Deployment 中包含全部 5 个 SMTP 环境变量。
