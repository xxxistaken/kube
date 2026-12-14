# Agent Note: 为 faary/account 与 faary/tools 分别配置独立 RESEND_API_KEY

Status: implemented

## Problem

`faary/account` 与 `faary/tools` 均需通过 Resend 发送邮件，且两者使用各自独立的 `RESEND_API_KEY`，当前清单中该变量处于注释状态且未在 `faary/secrets` 登记。

## Decision

1. 在 `faary/secrets` 约定新增两个独立键（由人在集群侧维护）：
   - `resendApiKeyAccount`：供 `account` 注入 `RESEND_API_KEY`
   - `resendApiKeyTools`：供 `tools` 注入 `RESEND_API_KEY`
2. 在 [account.yaml](../../../../namespaces/faary/account.yaml) 与 [tools.yaml](../../../../namespaces/faary/tools.yaml) 中分别启用 `RESEND_API_KEY` 并通过 `secretKeyRef` 引用对应键。
3. 同步更新 [SECRETS.md](../../../../SECRETS.md)（`faary/secrets` 登记键数 43 → 45，第三方集成组 25 → 27）与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 两个服务共用同一个 `resendApiKey` 键：需求明确要求 `account` 与 `tools` 使用不同的 Resend API key，便于按服务隔离权限与额度，故拆成两个键。

## Impact

- 必须先在集群侧把 `resendApiKeyAccount` 与 `resendApiKeyTools` 写入 `faary/secrets`，再执行 `namespaces/faary/apply.sh`，否则对应 Pod 会卡在 `CreateContainerConfigError`。
- 轮换任一键时只需重启对应服务（`account` 或 `tools`）。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`account` 与 `tools` Deployment 分别引用 `resendApiKeyAccount` 与 `resendApiKeyTools`。
