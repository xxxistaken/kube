# Agent Note: Add faary website service

Status: implemented

## Problem

`faary` 需要一个面向公网的 Web 服务承载官网、渠道绑定页、资产短链渲染与 OAuth 回调转发，通过 Cloudflare Tunnel 对外暴露 HTTP 8000，并在集群内调用 `account`、`message`、`brain`（gRPC）和 `tools`（HTTP）。（2026-12-11 起官网与 `/s/<key>` 分享页已迁到 `gateway-site`，本服务只剩渠道绑定页与 OAuth 回调转发。）

## Decision

2026-12-11 更新：官网页面与 `/s/<key>` 分享页已迁到 `gateway-site`（[note](2026-12-11-move-faary-gateway-to-eks.md)），本服务的职责是渠道绑定页与 OAuth 回调转发；下文与「官网」「资产短链渲染」相关的描述是 2026-12-01 交付时的状态，现不再由本服务提供。

在 `namespaces/faary/` 新增 [website.yaml](../../../../namespaces/faary/website.yaml)（`Deployment/website` + `Service/website`）并接入 Kustomize 与 NetworkPolicy：

- **镜像与无状态部署**：使用 ECR 镜像 `faary/website`（当前 tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)，不在本 note 重复），`replicas: 1`，仅暴露 `http 8000`，无数据库，不配置 `migrate` initContainer，探针为 `GET /healthz`。
- **后端寻址与鉴权**：
  - `ACCOUNT_GRPC_ADDR=dns:///account-headless:50050` + `ACCOUNT_GRPC_TOKEN`（`secrets/grpcTokenFaaryAccount`）
  - `MESSAGE_GRPC_ADDR=dns:///message-headless:50050` + `MESSAGE_GRPC_TOKEN`（`secrets/grpcTokenFaaryMessage`）
  - `TOOLS_HTTP_ADDR=tools:8000`
  - 线上暂未部署 `brain`，`BRAIN_GRPC_ADDR` / `BRAIN_GRPC_TOKEN` 暂不注入（留空即关闭资产短链与 Skill 管理），待 `brain` 上线后再启用。
- **网络策略**：将 `website` 加入 [services-networkpolicy.yaml](../../../../namespaces/faary/services-networkpolicy.yaml) 的 `podSelector`（该策略因此选中 `account` / `message` / `tools` / `website` 四个服务），仅允许 `cloudflare` 命名空间访问 8000 与同命名空间内部访问。
- **Kustomize**：在 [kustomization.yaml](../../../../namespaces/faary/kustomization.yaml) 显式引入 `website.yaml`。

## Alternatives considered

- **单独为 `website` 建一份 NetworkPolicy**：与 `account` / `message` / `tools` 复用同一份 `services-allow-cloudflared` 规则完全一致（`cloudflare` → 8000，同命名空间 → 8000/50050），复用现有策略可避免重复维护。
- **为 `website` 创建 headless Service**：`website` 仅提供 HTTP 8000 给 Cloudflare Tunnel，不需要 gRPC 客户端 `dns:///` 发现，普通 ClusterIP Service 即可。

## Consequences

- **前提依赖**：复用已有的 `secrets/grpcTokenFaaryAccount` 与 `secrets/grpcTokenFaaryMessage`；`brain` 尚未上线，当前不依赖 `grpcTokenFaaryBrain` 与 `brain-headless`。`brain` 上线时要在 `website.yaml` 补 `BRAIN_GRPC_ADDR` / `BRAIN_GRPC_TOKEN`，并在 [`SECRETS.md`](../../../../SECRETS.md) 补登 `grpcTokenFaaryBrain` 与 `website` 这个消费方（该键当前不在 30 个已登记键里）。
- **文档落点**：镜像 tag 只记在 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)，Secret 键与消费方只记在 [`SECRETS.md`](../../../../SECRETS.md)（`ACCOUNT_GRPC_TOKEN` / `MESSAGE_GRPC_TOKEN`）；本 note 不重复这两类会持续变化的台账。
- **没有 `/readyz`**：`website` 不连数据库，只配 `GET /healthz` 的 readiness / liveness——与 `account` / `message` / `tools` 的 `/readyz` 查库探针不同，不要照抄。
- **网络策略只放行入站**：`website` 出站不受限，它要连 `account-headless` / `message-headless` 与 `tools:8000`；同命名空间规则里的 `50050` 端口对 `website` 没有意义（它只监听 8000），保留是为了与其它三个服务共用同一份策略。
- **上线方式**：`faary` 为线上命名空间，需人工确认后执行 `./namespaces/faary/apply.sh`。

## Related

- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
- 官网与 `/s/<key>` 分享页迁到 `gateway-site`（2026-12-11）：[note](2026-12-11-move-faary-gateway-to-eks.md)。
