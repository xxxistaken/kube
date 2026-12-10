# Agent Note: 升级 faary agent-assets 到 0.0.5（ReadMarkdown 接受 cdn_address 回退）

Status: implemented

## Problem

`faary` 的 `agent-assets` 当前 pin 主镜像 `0.0.4`、init 迁移镜像 `0.0.3`。上游 `service-0.0.4..service-0.0.5` 只包含一个提交 `5e84de7`（Support cdn_address fallback in ReadMarkdown）。

`SaveMarkdown` / `CreateExternalLink` 返回的 `AssetAddress` 同时带 `key` 与 `<AGENT_ASSETS_CDN_PREFIX>/<key>` 形式的 `cdn_address`（`key` 0.0.7 起是 12 位 base62，0.0.6 及以前是 22 位 base64url 编码的 UUID，见 [0.0.7 升级 note](2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)）；下游常只保存或展示后者，因为它可以直接放进 Markdown 链接或消息。但在 0.0.4 及以前，`ReadMarkdown` 只认 `address.key`，空 key 一律返回 `InvalidArgument: address.key is required`，调用方必须自己知道前缀并做字符串切分。0.0.5 让服务端在 key 为空时从 `cdn_address` 推导 key。

需要判断这次升级是否连带改迁移镜像、环境变量与 Secret 键，以及该回退在当前清单下是否真的会生效。

## Decision

1. **只升主镜像**：`faary/agent-assets` `0.0.4` → `0.0.5`。迁移镜像保持 `faary/agent-assets-migration:0.0.3`：上游 `migration-0.0.3` 已指向 `789ad8d`（与 `service-0.0.4` 同一提交），`service-0.0.4..service-0.0.5` 没有改 `migrations/`，没有可升的迁移版本。清单只改一处 `image` 并新增一个环境变量，`replicas`、探针、NetworkPolicy、Service 与 Secret 引用都不变。
2. **读取语义按上游约定**：`address.key` 优先；仅当它为空时，把 `address.cdn_address` 去掉首尾空白、剥掉归一化的 `AGENT_ASSETS_CDN_PREFIX`（末尾带一个 `/`）前缀，剩余部分当作 key。前缀为空或不匹配时行为与以前一致（`InvalidArgument: address.key is required`）。推导出的 key 走与 `address.key` 相同的 `decodeAssetKey` 校验：格式非法返回 `InvalidArgument`，格式合法但不存在返回 `NotFound`；两者都传时只看 `key`，不校验一致性。protobuf 契约不变，没有重新生成代码。
3. **同轮在清单里配置 `AGENT_ASSETS_CDN_PREFIX`**：这个前缀同时用于生成 `cdn_address` 与回退时剥离（同一个归一化值），因此配置后 0.0.5 的回退在现网生效：客户端可以原样保存并回传 `cdn_address`，也可以继续只传 `key`。值末尾带 `/`，应用的 `normalizeCDNPrefix` 会去掉尾部斜杠再补一个；`cdn_address` 形如 `<前缀><资产 key>`。前缀值自 2026-12-09 起是 `https://faary.ai/s/`（本 note 交付时为 `https://gateway.faary.ai/s/`，切换过程见 [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)）。该路径的路由由 Cloudflare 侧提供，不在本仓库；集群侧只负责生成地址，能否真正取到内容取决于该路由的配置。
4. **无 Secret 键与 schema 变化**：前缀是普通环境变量（不是 Secret），`SECRETS.md` 与集群侧 `faary/secrets` 不需要改；没有新迁移，init 容器不重新跑任何版本。
5. **登记与同步**：`IMAGE_TAG_HISTORY.md` 更新当前 tag 并追加一条历史（含新增环境变量）；`README.md` 增加「读取地址与 CDN 前缀」说明、把 Gotenberg 未读取的版本事实改成 0.0.5；[初装 note](2026-12-08-add-faary-agent-assets.md) 同步环境变量表与 Gotenberg 版本事实并链到本 note；清单头注释写清前缀、`cdn_address` 形状与回退条件。

## Alternatives considered

**同时升级迁移镜像**：`migration-0.0.3` 已是最新，`0.0.4..0.0.5` 没有迁移文件变更；改一个不存在的版本没有意义，强行重发同名 tag 还会让两条版本线失去与上游提交的对应关系。落选。

**保持前缀为空，客户端只用 `key`**：清单原本没有设置 `AGENT_ASSETS_CDN_PREFIX`，服务返回的 `cdn_address` 恒为空，回退也就没有意义；但资产地址对外展示需要可引用的 URL，用户也明确要求配置前缀。落选。

**把前缀做成 Secret 或额外配置项**：前缀是公开地址，不是凭据；做成 Secret 只会增加轮换与排查成本，应用也只从普通环境变量读取。落选。

**等有调用方接入时再升到 0.0.5**：本次只有 tag 变化，延迟没有运行风险；但后续接入 `agent-worker-activities` 时会把「升级」和「接入」耦合在同一轮，排查更难。提前对齐让接入基线直接是 0.0.5。落选。

**只改主镜像 tag、不写注释**：清单注释目前没有提到读取地址，客户端作者只看 YAML 会以为 `cdn_address` 可用。注释补上条件与现状，代价只有几行。落选。

## Consequences

- apply 后 Pod 换成 0.0.5，`SaveMarkdown` / `CreateExternalLink` 返回的 `cdn_address` 从空变成 `<前缀><资产 key>`（当前前缀 `https://faary.ai/s/`，本 note 交付时为 `https://gateway.faary.ai/s/`）；`ReadMarkdown` 的 `cdn_address` 回退同时生效。地址能否实际访问取决于 website 侧该前缀路径的路由，本仓库不配置它；该路由现已提供（`/s/<key>` 经 locale 跳转后渲染 Markdown 资产），见 [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)。
- 客户端可以原样保存并回传 `cdn_address`，不必知道前缀；但换前缀后旧前缀的地址不再能作为回退输入，需要改用 key 或改写地址（上游约定的环境级限制）。这一点在 2026-12-09 换前缀时实际发生：`https://gateway.faary.ai/s/<key>` 形式的存量地址需要改用 `key`，见 [CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md)。
- 回退不做 key 与 `cdn_address` 的交叉校验；`cdn_address` 不匹配时错误信息仍是 `address.key is required`，没有新增错误码，调用方需要知道回退规则才能理解。
- 回滚到 0.0.4 安全：没有 schema 变化，migration 仍是 0.0.3，也没有新增写入路径；只需把 tag 改回并重新 apply。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

2026-12-08 只读校验（本地 OrbStack 集群，未 apply）：

- `kubectl kustomize namespaces/faary`：渲染出 `agent-assets:0.0.5`，init 仍是 `agent-assets-migration:0.0.3`，args 保留 `$(RDS_AGENT_ASSETS_URI)`；
- `kubectl diff -k namespaces/faary -n faary`：只读执行成功（本地集群没有 faary 业务对象，diff 全为新增）；
- 清单新增 `AGENT_ASSETS_CDN_PREFIX`（普通值，无 Secret 引用；当时为 `https://gateway.faary.ai/s/`，2026-12-09 改为 `https://faary.ai/s/`）；其余 env 与 Secret 键不变，与 `SECRETS.md` 一致；

生产集群的 `kubectl diff -k` 与真正 apply 由人用正确 context 执行。

## Related

- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务在 faary 的部署配置、Secret 键与 NetworkPolicy。
- [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)：Markdown 正文只存 S3 的 schema 迁移与存量数据检查。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：主镜像与迁移镜像的当前 tag 与升级历史。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- 上游 `faary.ai/agent-assets` 仓库的提交 `5e84de7`（`Support cdn_address fallback in ReadMarkdown`）及其 note `2026-12-08-read-markdown-cdn-address-fallback.md`。
