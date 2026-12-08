# faary 新增 shortlink 短链服务

Status: implemented
Date: 2026-12-08
Owner: faary

## 背景

新增业务服务 `faary-shortlink`（短链服务），与既有的 `account` / `message` / `tools` 同构：提供 HTTP `:8000` 与 gRPC `:50050`，镜像内自带 `/usr/local/bin/shortlink-server` 与 `/usr/local/bin/migrate`（`MIGRATIONS_DIR=/app/migrations`），使用独立数据库 `faary_shortlink`。

## 决策

1. **新增 `namespaces/faary/shortlink.yaml`**：
   - 单副本 `Deployment`（镜像见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)），采用与 `tools` 相同的 `migrate` init 容器（`/usr/local/bin/migrate -direction up`）和探针（`/readyz`、`/healthz`）。
   - 注入 `DATABASE_URL`（取自 `faary/secrets` 的 `rdsFaaryShortlinkUri`）、`GRPC_AUTH_TOKEN`（取自 `faary/secrets` 的 `grpcTokenFaaryShortlink`）、`HTTP_ADDR=:8000`、`GRPC_ADDR=:50050`、`APP_ENV=production`。
   - 同步创建 ClusterIP `Service` `shortlink`（`http 8000` / `grpc 50050`），并纳入 `namespaces/faary/kustomization.yaml`。
2. **补充 headless Service 与 NetworkPolicy**：
   - 在 `namespaces/faary/headless-services.yaml` 新增 `shortlink-headless`（`clusterIP: None`），供后续 gRPC 客户端通过 `dns:///shortlink-headless:50050` 做客户端负载均衡。
   - 在 `namespaces/faary/services-networkpolicy.yaml` 中加入 `shortlink`，放行 `cloudflare` 的 `:8000` 与 `faary` 内部的 `:8000` / `:50050`。
3. **Secret 登记**：
   - 在 [`SECRETS.md`](../../../../SECRETS.md) 中登记 `rdsFaaryShortlinkUri` 与 `grpcTokenFaaryShortlink`（值由人在集群侧维护，不入库）。

## 验证

- 只读校验：`kubectl kustomize namespaces/faary` 正常渲染 `shortlink` Deployment / Service、`shortlink-headless` Service 及 `services-allow-cloudflared` NetworkPolicy。
- 集群侧操作由人确认后执行：先在 Aurora 创建 `faary_shortlink` 库/用户并在 `faary/secrets` 中写入 `rdsFaaryShortlinkUri`（以及确认 `grpcTokenFaaryShortlink` 已存在），再执行 `namespaces/faary/apply.sh`。

## Related

- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
