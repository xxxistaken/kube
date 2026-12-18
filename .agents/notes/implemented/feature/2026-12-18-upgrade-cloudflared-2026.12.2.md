# Agent Note: 升级 cloudflare/cloudflared 到 2026.12.2（边缘 TLS 1.3 下限、bootstrap 灰度）

Status: implemented

## Problem

`namespaces/cloudflare` 的 `cloudflared` connector 仍 pin 在 `2026.12.0`。上游 `2026.12.2`（相对 `2026.12.0` 共 24 个 commit，GitHub compare `2026.12.0...2026.12.2`）带来两项与线上行为相关的变更：

- **破坏性变更**：到 Cloudflare 边缘的 TLS 连接（QUIC、HTTP/2 与启动预检）最低要求 TLS 1.3（TUN-11733）；同时移除已废弃的 draft 混合曲线 `P256Kyber768Draft00`，后量子密钥交换只用 X25519MLKEM768（TUN-11734）。
- **默认灰度**：`support_tunnel_bootstrap` 通过 DNS 特性记录与账号 bucketing 在启动时决定，首次连接边缘前拉取 QUIC/HTTP2 server name 与区域化 CF1 根 CA；启用 `--post-quantum` 时总是强制开启 bootstrap（TUN-11524 / TUN-11525 / TUN-11510 / TUN-11732）。

## Decision

1. **`cloudflared` Deployment 从 `cloudflare/cloudflared:2026.12.0` 升到 `2026.12.2`**：只改 `namespaces/cloudflare/cloudflared-deployment.yaml` 的 `image:` 一行。
2. **清单其它部分不变**：参数 `tunnel --no-autoupdate --metrics 0.0.0.0:2000 run`、`TUNNEL_TOKEN`（`secrets/cfTunnelToken`）、`/ready` 探针、2 副本、ServiceAccount、PDB 与跨 AZ 约束均保持现状；没有新增环境变量、Secret 键或配置项。
3. **不主动设置 `--post-quantum` / `--features`**：bootstrap 开关继续由 Cloudflare 侧 DNS 灰度（启动时读取，重启后生效）决定；与之前版本的差异是上游默认行为，不在清单里硬编码。
4. **不自动 apply**：`cloudflare` 非 `development` 单元，由人确认后执行 `./namespaces/cloudflare/apply.sh`。

## 上游行为与兼容性

- **TLS 1.3 下限**：TLS 配置在 `tlsconfig.CreateTunnelConfig` 统一把 `MinVersion` 设为 `tls.VersionTLS13`，覆盖 QUIC、HTTP/2 与启动预检；origin（回源）TLS 配置不变。Cloudflare 边缘已支持 TLS 1.3，预期滚动升级无需清单改动；若边缘协商失败，`/ready` 不会返回 200，旧 Pod 会保持就绪直到新 Pod 通过（滚动更新默认行为）。
- **曲线偏好**：默认 `PostQuantumPrefer` 为 `[X25519MLKEM768, CurveP256]`；`--post-quantum`（`PostQuantumStrict`）只保留 `X25519MLKEM768`。依赖 Go 1.27 的 X25519MLKEM768 支持（本次构建 Go 升至 1.27.5，并给外部构建打 `crypto/tls` 的 `signature_algorithms_cert` 补丁，TUN-11701）。
- **bootstrap**：首次连接前经 Tunnel Bootstrap Worker 拉取 `/v1/root-ca` 等元数据；重试退避上限 1 分钟（TUN-11526），启动预检使用 bootstrap 的 TLS 设置并响应取消（TUN-11642），新增协商后边缘 TLS 算法指标（TUN-11565）。未显式开启特性时，灰度由 DNS 特性记录决定。
- **token 解析**：tunnel token / credentials 的 endpoint 归一化为小写（TUN-11629）；现有 token 来自 Cloudflare 控制台，无需清单改动。
- **构建**：改用 Cloudflare 的 quic-go fork（基于 v0.66.0，TUN-11518），更新 distroless 基础镜像 digest；Docker 镜像 tag 与运行参数不变。

## Alternatives considered

**在清单里显式加 `--post-quantum` 或 `--features support_tunnel_bootstrap`**——上游已默认按 DNS 灰度，硬编码会绕过 Cloudflare 的灰度节奏，也增加清单与上游默认值的漂移；需要时再显式开启。落选。

**在滚动期间临时设置 `minReadySeconds` / 调整副本数来配合 TLS 1.3 切换**——本次只是 connector 到边缘的 TLS 版本下限，Cloudflare 边缘已支持；滚动更新本来就等新 Pod `/ready` 通过，无需改滚动策略。落选。

**继续停在 `2026.12.0`**——会错过安全补丁（Go 1.27.5、x/net）与 TLS 1.3 下限；新版本仍需在人工 apply 后验证。落选。

## Consequences

- **边缘连接要求 TLS 1.3**：任何不支持 TLS 1.3 的中间代理 / 出口拦截都会导致 connector 无法注册；Cloudflare 边缘本身支持，预期无影响。
- **bootstrap 增加启动阶段外部依赖**：灰度命中的账号在启动时先访问 bootstrap API，重试退避上限 1 分钟；API 不可达时 connector 会持续重试而不是回退旧连接流程。
- **升级需要人工 apply 并验证**：滚动后应检查 2 个 Pod `Running`、`/ready` 正常、日志出现 `Registered tunnel connection` 与边缘位置；网关与访问链路不变。
- **镜像 tag 仍在两处维护**：清单与 `IMAGE_TAG_HISTORY.md`；本次已同步更新。

## Testing

- `kubectl kustomize namespaces/cloudflare` 渲染通过，镜像为 `cloudflare/cloudflared:2026.12.2`，其余字段与升级前一致。
- `git diff --check` 通过。
- 未 apply（`cloudflare` 非 `development` 单元，由人确认后执行 `./namespaces/cloudflare/apply.sh`）。

## Related

- [cloudflare 单元（Cloudflare Tunnel + Access）](2026-11-29-add-cloudflare-tunnel.md)
- [IMAGE_TAG_HISTORY.md](../../../../IMAGE_TAG_HISTORY.md)
- 上游对比 `https://github.com/cloudflare/cloudflared/compare/2026.12.0...2026.12.2`
