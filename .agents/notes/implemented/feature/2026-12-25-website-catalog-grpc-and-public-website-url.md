# Agent Note: website 接入 catalog gRPC 与 catalog 的 PUBLIC_WEBSITE_URL 改指 api.faary.ai

Status: implemented

## Problem

catalog 的商家免登供片上传（MerchantUploadService）按 [2026-12-23 的设计](2026-12-23-add-faary-media-and-catalog.md)约定经 `faary-website` 反代公网，[`SECRETS.md`](../../../../SECRETS.md) 里 `grpcTokenFaaryCatalog` 的登记也预留了「website 反代 MerchantUploadService 上线后另由它消费」。website 侧一直没有注入 catalog 的 gRPC 地址与 token；同时 catalog 的 `PUBLIC_WEBSITE_URL` 原来指向 `https://faary.ai`（官网前端域），实际需要指向对外 API 域 `https://api.faary.ai`。

## Decision

随 `website` 0.0.16 / `catalog` 0.0.3 升级：

1. `website.yaml` 新增 `CATALOG_GRPC_ADDR=dns:///catalog-headless:50057` 与 `CATALOG_GRPC_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryCatalog`），形状与既有的 `SHORTLINK_GRPC_ADDR` / `SHORTLINK_GRPC_TOKEN` 一致（`dns:///`，headless Service，round_robin 分摊）。
2. `catalog.yaml` 的 `PUBLIC_WEBSITE_URL` 从 `https://faary.ai` 改为 `https://api.faary.ai`，注释同步为「对外 API 基址」。`PUBLIC_CATALOG_UPLOAD_URL=https://catalog.faary.ai` 不变，Cloudflare Public Hostname 仍由人在集群外配置。
3. [`SECRETS.md`](../../../../SECRETS.md)：`grpcTokenFaaryCatalog` 消费方补上 `website` → `CATALOG_GRPC_TOKEN`（兑现 2026-12-23 登记的预留），轮换说明补上 website；[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新两个当前 tag 并追加两条记录。

`faary` 非 development 单元，只交付配置与只读校验，由人确认后 apply；`grpcTokenFaaryCatalog` 键自 catalog 入库起已在 Secret 中登记，无新键。

## Alternatives considered

- **website 直连常规 Service `catalog:50057`**：与既有 gRPC 调用方（account / message / shortlink）统一走 headless 的惯例不一致，放弃。
- **`PUBLIC_WEBSITE_URL` 保持 faary.ai、另加变量**：用户明确要求改该值，且单一「对外 API 基址」语义更清晰，不引入第二个变量。

## Consequences

轮换 `grpcTokenFaaryCatalog` 现在要同时重启 `catalog`、`agent-worker-activities` 与 `website`（SECRETS.md 轮换说明已更新）。website 0.0.16 之前的镜像不读 `CATALOG_GRPC_*`，先 apply 清单再切镜像或同轮 apply 均可；反代路径对公网生效还依赖 Cloudflare Public Hostname（catalog.faary.ai）由人配置完成。
