# Agent Note: 为 faary/tools 接入 agent-assets 的 Cloudflare R2 配置

Status: implemented

## Problem

`faary/tools` 需要通过 S3 兼容接口访问 `faary-assets` 桶，但当前清单只配置了原有的 `R2_*`（`faary` 桶），缺少指向 `faary-assets` 的 `S3_BUCKET` 与 `AWS_*` 环境变量。

## Decision

参照 [agent-assets.yaml](../../../../namespaces/faary/agent-assets.yaml)，在 [tools.yaml](../../../../namespaces/faary/tools.yaml) 主容器中增加：

- `S3_BUCKET=faary-assets`
- `AWS_ACCESS_KEY_ID` → `secrets/agentAssetsR2KeyId`
- `AWS_SECRET_ACCESS_KEY` → `secrets/agentAssetsR2AccessKey`
- `AWS_DEFAULT_REGION=auto`
- `AWS_ENDPOINT_URL_S3` → `secrets/agentAssetsR2Endpoint`

同步更新 [SECRETS.md](../../../../SECRETS.md) 中 `agentAssetsR2*` 的消费方列表（新增 `tools`），不新增 Secret 键。

## Alternatives considered

- 为 `tools` 单独签发一套访问 `faary-assets` 的 R2 凭据：当前与 `agent-assets`、`gateway-site` 复用同一套 `agentAssetsR2*` 凭据，后续如需最小权限隔离再拆分。

## Impact

- 轮换 `agentAssetsR2*` 时，需同时重启 `agent-assets`、`gateway-site` 与 `tools`。
- 原有 `R2_*`（`faary` 桶）配置已于 2026-12-14 从 `tools.yaml` 移除，`faary/secrets` 中的 `r2SecretAccessKey` 不再被清单消费（集群侧可按需清理）。

## Verification

- `kubectl kustomize namespaces/faary` 渲染无报错，`tools` Deployment 正确包含 `S3_BUCKET` 与 `AWS_*` 环境变量。
