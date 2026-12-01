# Agent Note: Add faary website service

Status: implemented

## Problem

`faary` 需要一个面向公网的 Web 服务承载官网、渠道绑定页、资产短链渲染与 OAuth 回调转发，通过 Cloudflare Tunnel 对外暴露 HTTP 8000，并在集群内调用 `account`、`message`、`brain`（gRPC）和 `tools`（HTTP）。

## Decision

在 `namespaces/faary/` 新增 [website.yaml](../../../namespaces/faary/website.yaml)（`Deployment/website` + `Service/website`）并接入 Kustomize 与 NetworkPolicy：

- **镜像与无状态部署**：使用 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/website:0.0.1`，`replicas: 1`，仅暴露 `http 8000`，无数据库，不配置 `migrate` initContainer。
- **后端寻址与鉴权**：
  - `ACCOUNT_GRPC_ADDR=dns:///account-headless:50050` + `ACCOUNT_GRPC_TOKEN`（`secrets/grpcTokenFaaryAccount`）
  - `MESSAGE_GRPC_ADDR=dns:///message-headless:50050` + `MESSAGE_GRPC_TOKEN`（`secrets/grpcTokenFaaryMessage`）
  - `BRAIN_GRPC_ADDR=dns:///brain-headless:50050` + `BRAIN_GRPC_TOKEN`（`secrets/grpcTokenFaaryBrain`）
  - `TOOLS_HTTP_ADDR=http://tools:8000`
- **网络策略**：将 `website` 加入 [services-networkpolicy.yaml](../../../namespaces/faary/services-networkpolicy.yaml) 的 `podSelector`，仅允许 `cloudflare` 命名空间访问 8000 与同命名空间内部访问。
- **Kustomize**：在 [kustomization.yaml](../../../namespaces/faary/kustomization.yaml) 显式引入 `website.yaml`。

## Alternatives considered

- **单独为 `website` 建一份 NetworkPolicy**：与 `account` / `message` / `tools` 复用同一份 `services-allow-cloudflared` 规则完全一致（`cloudflare` → 8000，同命名空间 → 8000/50050），复用现有策略可避免重复维护。
- **为 `website` 创建 headless Service**：`website` 仅提供 HTTP 8000 给 Cloudflare Tunnel，不需要 gRPC 客户端 `dns:///` 发现，普通 ClusterIP Service 即可。

## Consequences

- **前提依赖**：集群内 `faary` 命名空间的 Secret `secrets` 需包含 `grpcTokenFaaryBrain` 键（`grpcTokenFaaryAccount` 与 `grpcTokenFaaryMessage` 已存在），且 `brain-headless` 服务上线后 `BRAIN_GRPC_ADDR` 方可解析。
- **上线方式**：`faary` 为线上命名空间，需人工确认后执行 `./namespaces/faary/apply.sh`。
