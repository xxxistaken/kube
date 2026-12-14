# Agent Note: 为 faary/message 增加飞书渠道凭据配置

Status: implemented

## Problem

`faary/message` 需要接入飞书消息渠道，但清单与 `faary/secrets` 登记表中尚未配置飞书事件订阅与调用所需的三个敏感凭据。

## Decision

1. 在 `faary/secrets` 约定新增三个键（由人在集群侧维护，遵循 camelCase 规范）：
   - `feishuAppSecret` → `FEISHU_APP_SECRET`
   - `feishuVerificationToken` → `FEISHU_VERIFICATION_TOKEN`
   - `feishuEncryptKey` → `FEISHU_ENCRYPT_KEY`
2. 在 [message.yaml](../../../../namespaces/faary/message.yaml) 主容器中新增明文 `FEISHU_ENABLED=true`、`FEISHU_APP_ID=cli_ab9576884e799d03`，并通过 `secretKeyRef` 注入上述三个环境变量。
3. 同步更新 [SECRETS.md](../../../../SECRETS.md)（`faary/secrets` 登记键数 45 → 48，第三方集成组 27 → 30）与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 将三项配置拆成独立 Secret 对象：本单元所有业务凭据统一收口在 `faary/secrets`，按现有约定追加键即可。

## Impact

- 必须先在集群侧把这三个键写入 `faary/secrets`，再执行 `namespaces/faary/apply.sh`，否则 `message` Pod 会卡在 `CreateContainerConfigError`。
- 轮换任一键时需重启 `message`。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`message` Deployment 正确引用 `feishuAppSecret`、`feishuVerificationToken` 与 `feishuEncryptKey`。
