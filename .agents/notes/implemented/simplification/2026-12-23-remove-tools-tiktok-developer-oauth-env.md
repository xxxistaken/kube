# Agent Note: tools 下掉 TikTok Developer 授权配置

Status: implemented

## Problem

`tools` 服务从 [2026-11-30 起](../feature/2026-11-30-add-faary-account-message-tools-services.md)注入了 TikTok 开放平台（TikTok Developer，即 Content Posting / 用户授权那套 OAuth）的 `TIKTOK_CLIENT_KEY` / `TIKTOK_CLIENT_SECRET` / `TIKTOK_REDIRECT_URI`。该授权链路已决定下线，继续注入这三个环境变量会让清理不彻底，且 Secret 键的文档描述与清单不一致。

## Decision

从 `namespaces/faary/tools.yaml` 移除 `TIKTOK_CLIENT_KEY` / `TIKTOK_CLIENT_SECRET` / `TIKTOK_REDIRECT_URI` 三个 `secretKeyRef` 注入；同步从 `SECRETS.md` 删除 `tiktokClientKey` / `tiktokClientSecret` / `tiktokRedirectUri` 三个键的条目，并把 `README.md` 中「`tools` 额外的 8 项」改为 5 项（`CREDENTIAL_ENCRYPTION_KEY` 与 4 项 Instagram）。

以下配置**有意保留**：

- `CREDENTIAL_ENCRYPTION_KEY`（`tiktokCredentialEncryptionKey`）：仍用于加密已存的 TikTok 凭据（refresh token 等），TikTok Shop 授权链路还在使用。
- TikTok Shop Video / Creator、TikTok Business：是独立的开放平台应用，不属于 TikTok Developer 授权，继续保留。
- `secrets` Secret 中已存在的 `tiktokClientKey` / `tiktokClientSecret` / `tiktokRedirectUri` 三个键不在本次变更中删除（Secret 属线上对象，`faary` 单元的线上操作需人工确认）；仅停止注入。

`faary` 是非 `development` 单元，本变更只交付配置与命令，由人确认后执行 apply。

## Alternatives considered

- **保留环境变量但置空/注释**：不如直接删除清晰，且残留配置容易被误读为仍在线上使用。
- **连带从 Secret 删除三个键**：Secret 是集群内已存在的线上对象，本次只清理 Deployment 注入，Secret 键的删除留给人工执行线上操作时一并处理。

## Consequences

`tools` 应用不能再从环境变量读到 TikTok Developer 凭据；如果应用侧仍有代码强依赖这三个变量（启动即失败），需配合应用代码一起发版下线。已授权用户的 refresh token 仍用 `CREDENTIAL_ENCRYPTION_KEY` 加密存在数据库里，授权下线的数据清理不在本仓库范围。
