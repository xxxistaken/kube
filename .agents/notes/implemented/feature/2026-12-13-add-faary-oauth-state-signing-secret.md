# Agent Note: 为 faary/tools 与 faary/website 增加 OAUTH_STATE_SIGNING_SECRET

Status: implemented

## Problem

`faary/tools` 与 `faary/website` 在处理 OAuth 流程与回调转发时需要共享同一个 state 签名密钥 `OAUTH_STATE_SIGNING_SECRET`，但当前清单与 `faary/secrets` 登记表中尚未配置该项。

## Decision

1. 在 `faary/secrets` 约定新增键 `oauthStateSigningSecret`（由人在集群侧维护，遵循 camelCase 键名规范）。
2. 在 [tools.yaml](../../../../namespaces/faary/tools.yaml) 与 [website.yaml](../../../../namespaces/faary/website.yaml) 主容器中同时通过 `secretKeyRef` 注入 `OAUTH_STATE_SIGNING_SECRET`；同时在 [website.yaml](../../../../namespaces/faary/website.yaml) 中注入 `OAUTH_ENV_CALLBACK_ORIGINS=staging=https://faary.speakkey.online`。
3. 同步更新 [SECRETS.md](../../../../SECRETS.md)（`faary/secrets` 登记键数 41 → 42，第三方集成组 23 → 24）与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 在清单里写明文环境变量：签名密钥属于凭据，按仓库规则不得入库，必须走 `faary/secrets`。

## Impact

- 必须先在集群侧把 `oauthStateSigningSecret` 写入 `faary/secrets`，再执行 `namespaces/faary/apply.sh`，否则 `tools` 与 `website` Pod 会因缺少 Secret 键而卡在 `CreateContainerConfigError`。
- 轮换 `oauthStateSigningSecret` 时需同时重启 `tools` 与 `website`。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`tools` 与 `website` Deployment 均正确引用 `secrets/oauthStateSigningSecret`。
