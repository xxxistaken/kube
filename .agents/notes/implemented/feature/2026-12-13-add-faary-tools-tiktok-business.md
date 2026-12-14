# Agent Note: 为 faary/tools 增加 TikTok Business 配置

Status: implemented

## Problem

`faary/tools` 需要接入 TikTok Business 开放平台 OAuth 授权，但清单与 `faary/secrets` 登记表中尚未配置对应环境变量与凭据键。

## Decision

参照同文件 `TIKTOK_SHOP_*` 的写法：

1. 在 `faary/secrets` 约定新增键 `tiktokBusinessClientSecret`（由人在集群侧维护）。
2. 在 [tools.yaml](../../../../namespaces/faary/tools.yaml) 主容器新增三个环境变量：
   - `TIKTOK_BUSINESS_CLIENT_ID=7719048279518314503`
   - `TIKTOK_BUSINESS_CLIENT_SECRET`（`secretKeyRef` 引用 `secrets/tiktokBusinessClientSecret`）
   - `TIKTOK_BUSINESS_REDIRECT_URI=https://api.faary.ai/v1/connectors/tiktok-business/oauth/callback`
3. 同步更新 [SECRETS.md](../../../../SECRETS.md)（`faary/secrets` 登记键数 42 → 43，第三方集成组 24 → 25）与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 将 `TIKTOK_BUSINESS_CLIENT_ID` 与 `TIKTOK_BUSINESS_REDIRECT_URI` 也放入 `secrets`：两者均为非敏感标识/回调地址，与 `TIKTOK_SHOP_*` 保持一致直接写在清单中便于审阅。

## Impact

- 必须先在集群侧将 `tiktokBusinessClientSecret` 写入 `faary/secrets`，再执行 `namespaces/faary/apply.sh`，否则 `tools` Pod 会卡在 `CreateContainerConfigError`。
- 轮换 `tiktokBusinessClientSecret` 时需重启 `tools`。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`tools` Deployment 正确包含三个 `TIKTOK_BUSINESS_*` 环境变量。
