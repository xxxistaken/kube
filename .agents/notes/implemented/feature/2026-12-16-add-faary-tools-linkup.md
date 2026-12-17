# Agent Note: 为 faary/tools 增加 Linkup 配置

Status: implemented

## Problem

`faary/tools` 需要接入 Linkup 服务，但清单与 `faary/secrets` 登记表中尚未配置 `LINKUP_API_KEY` 与 `LINKUP_ZDR_CONFIRMED`。

## Decision

1. 在 `faary/secrets` 约定新增键 `linkupApiKey`（由人在集群侧维护，遵循 camelCase 规范）。
2. 在 [tools.yaml](../../../../namespaces/faary/tools.yaml) 主容器中新增：
   - `LINKUP_API_KEY`（`secretKeyRef` 引用 `secrets/linkupApiKey`）
   - `LINKUP_ZDR_CONFIRMED="true"`
3. 同步更新 [SECRETS.md](../../../../SECRETS.md)（`faary/secrets` 登记键数 50 → 51，第三方集成组 32 → 33）与 [PROJECT_STRUCTURE.md](../../../../PROJECT_STRUCTURE.md)。

## Alternatives considered

- 将 `LINKUP_API_KEY` 写入清单明文：API key 属于凭据，按仓库规则不得入库，必须走 `faary/secrets`。

## Impact

- 必须先在集群侧将 `linkupApiKey` 写入 `faary/secrets`，再执行 `namespaces/faary/apply.sh`，否则 `tools` Pod 会卡在 `CreateContainerConfigError`。
- 轮换 `linkupApiKey` 时需重启 `tools`。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`tools` Deployment 正确包含 `LINKUP_API_KEY` 与 `LINKUP_ZDR_CONFIRMED`。
