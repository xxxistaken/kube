# Agent Note: 为 faary/tools 增加 TIKTOK_SHOP_VIDEO_APP_SECRET

Status: implemented

## Problem

`faary/tools` 需要使用 TikTok Shop Video 的 App Secret（`TIKTOK_SHOP_VIDEO_APP_SECRET`），但当前清单与 `faary/secrets` 登记表中尚未配置该键。

## Decision

1. 在 `faary/secrets` 约定新增键 `tiktokShopVideoAppSecret` 与 `tiktokShopCreatorAppSecret`（由人在集群侧维护，遵循 camelCase 规范）。
2. 在 [tools.yaml](../../../../namespaces/faary/tools.yaml) 主容器中新增 `TIKTOK_SHOP_VIDEO_APP_KEY=6m5d8uuh80c9c`、`TIKTOK_SHOP_CREATOR_APP_KEY=6m1mq3419uokn`，并通过 `secretKeyRef` 注入 `TIKTOK_SHOP_VIDEO_APP_SECRET` 与 `TIKTOK_SHOP_CREATOR_APP_SECRET`。
3. 同步更新 [SECRETS.md](../../../../SECRETS.md)（`faary/secrets` 登记键数 48 → 50，第三方集成组 30 → 32）与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 在清单里写明文环境变量：App Secret 属于凭据，按仓库规则不得入库，必须走 `faary/secrets`。

## Impact

- 必须先在集群侧将 `tiktokShopVideoAppSecret` 写入 `faary/secrets`，再执行 `namespaces/faary/apply.sh`，否则 `tools` Pod 会卡在 `CreateContainerConfigError`。
- 轮换 `tiktokShopVideoAppSecret` 时需重启 `tools`。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`tools` Deployment 正确引用 `secrets/tiktokShopVideoAppSecret`。
