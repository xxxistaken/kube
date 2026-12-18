# Agent Note: cloudflare 单元（Cloudflare Tunnel + Access 暴露 Temporal UI）

Status: implemented

## Problem

`faary` 里的 Temporal Web UI 需要给 2~5 个开发者用：快速看 workflow 现状、打开失败执行的 history。它原来只有 ClusterIP，只能 `kubectl port-forward`；要发一个链接给同事就得有公网入口和一层登录。

做成公网入口的常规做法是 ALB 或 ingress-nginx，但两者都不便宜也不轻：ALB 约 $25~30/月（$0.0225/小时 + LCU + 公网 IPv4），ingress-nginx 还要一个 NLB 与一套证书；而 ALB 原生只支持 Cognito/OIDC，做不了共享密码。这个 UI 是内部管理面，不值得为它引入一个 Ingress Controller。

同时 `temporal-frontend:7233`（gRPC）不应该对外：worker 都在集群内，Cloudflare Tunnel 的公网 hostname 也不支持 gRPC，Access 对 gRPC 流量不生效。

## Decision

新增独立单元 `namespaces/cloudflare/`（`managed-by: cloudflare`、独立 `apply.sh`），只跑 Cloudflare Tunnel 的 connector；2026-11-30 已部署并验证：

- `cloudflared` Deployment **2 副本**，remotely-managed tunnel：`TUNNEL_TOKEN` 取自同命名空间 Secret **`secrets`** 的 **`cfTunnelToken`** 键。Secret 名只能是 DNS-1123 小写形式，所以 token 放在 key 里；`cloudflare/secrets` 与 `faary/secrets` 是两个命名空间各自独立的 Secret。它由人在集群侧创建，不归本单元创建或回收，也不进 `prune_allowlist`。
- 镜像固定为 `cloudflare/cloudflared` 的已发布 tag（当前值与升级历史见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)）；参数 `tunnel --no-autoupdate --metrics 0.0.0.0:2000 run`；`/ready`（2000 端口）用作 liveness/readiness——只有连上边缘才返回 200。
- ServiceAccount `cloudflared` 且 `automountServiceAccountToken: false`；PodDisruptionBudget `minAvailable: 1`；跨 AZ 软约束；容器 `readOnlyRootFilesystem: true`、drop all capabilities、`runAsNonRoot`。
- 集群侧**不需要** Ingress Controller、公网 IP，也不改入站安全组：唯一的出站目标是 Cloudflare 边缘（TCP/UDP 7844、TCP 443 回退），要求节点有 NAT 出网。
- Cloudflare 侧（目前人工，控制台）：Zero Trust → Networks → Tunnels 建 tunnel → Public Hostname `temporal.faary.ai` → `HTTP http://temporal-web.faary.svc.cluster.local:8080` → Access 建 Self-hosted 应用 + Allow 策略（开发者邮箱）+ 登录方式启用 One-time PIN。
- `faary` 侧新增 NetworkPolicy `temporal-web-allow-cloudflared`：只允许 `cloudflare` 命名空间的 Pod 访问 `temporal-web:8080`，随 `./namespaces/faary/apply.sh` 应用。
- `temporal-values.yaml` **不配** `web.ingress`、也**不配** `TEMPORAL_AUTH_*`：登录交给 Access，避免“先过 Access 再跳一遍 IdP”的两层登录。

## 网络与安全

- 访问链：浏览器 → Cloudflare（Access 登录）→ cloudflared → `temporal-web` ClusterIP。origin 在集群内用明文 HTTP，TLS 在 Cloudflare 边缘终结。
- 流量在 Cloudflare 边缘解密：UI 展示的 workflow history 里包含 activity 结果（会话内容），也就是这部分数据会经过第三方。这是选型时必须接受的前提。
- 节点在私有子网（见 [生产网络 note](../architecture/2026-11-30-production-network-private-nodes.md)），cloudflared 经 NAT 出站；节点没有公网 IP，外部无法直接访问它。
- NetworkPolicy 的生效取决于 CNI/Auto Mode 的 network policy 能力；本次只应用了策略，没有单独构造跨命名空间访问来验证拦截。节点发起的流量（kubelet 探针、`kubectl port-forward`）按 Kubernetes 语义始终允许。
- token 轮换：Cloudflare 控制台刷新 token → 更新 Secret → `kubectl -n cloudflare rollout restart deploy/cloudflared`。

## Alternatives considered

- **ALB + Cognito/OIDC**——AWS 原生、审计顺，但固定成本约 $25~30/月，还要装 AWS Load Balancer Controller；对 2~5 人的内部 UI 过重，落选（以后若有面向公众的服务，仍会按这个方向建 ALB Ingress）。
- **ingress-nginx + Basic Auth**——最贴近“一个固定密码”，全部在 AWS 内；但要维护 controller + 证书（或再加 NLB），而且共享密码无法按人吊销/审计，落选。
- **不对外，只 `kubectl port-forward`**——零成本最安全，但没法发链接给同事；作为兜底保留，落选作为主方案。
- **locally-managed tunnel（把路由写进集群里的 config + credentials JSON）**——路由可入 Git，但多一份长期凭证要管；当前只有一条 hostname，remotely-managed + token 更简单，落选。
- **Cloudflare Access + UI 自带 OIDC 两层都开**——双登录、配置面翻倍，落选（保留 Access 一层）。
- **用 Cloudflare Tunnel 暴露 frontend gRPC**——公网 hostname 不支持 gRPC、Access 也不覆盖 gRPC，落选；worker 必须留在集群内。

## 验证记录

2026-11-30：

- `./namespaces/cloudflare/apply.sh --dry-run` 预演列出 Namespace / ServiceAccount / Deployment / PodDisruptionBudget，不涉及 Secret；随后正式 apply 成功。
- `kubectl -n cloudflare get pods`：2 个 connector `Running`（都调度到 `workload` 池的 amd64 节点）。
- `kubectl -n cloudflare logs deploy/cloudflared`：4 条 `Registered tunnel connection`（QUIC，边缘位置 `iad02` / `iad21`）。
- Cloudflare 控制台：tunnel Healthy；Public Hostname `temporal.faary.ai` → `http://temporal-web.faary.svc.cluster.local:8080`。
- 浏览器打开 `https://temporal.faary.ai` → 跳转 Access 登录 → 一次性邮箱验证码 → 正常加载 Temporal UI（没有二次登录）。

## Consequences

- **Cloudflare 成为 UI 的唯一入口**：Cloudflare 故障或 tunnel 断开时 UI 不可达。作为内部管理面可接受，但不能让任何业务关键路径依赖它。
- **数据过第三方**：workflow history 含会话内容，选型前提是与 Cloudflare 的信任/合规关系。
- **没有 IaC**：tunnel/Access/DNS 目前只能在 Cloudflare 控制台手工创建，存在漂移；以后可引入 Terraform（`cloudflare_zero_trust_tunnel_cloudflared*`、`cloudflare_record`、`cloudflare_zero_trust_access_*`）。
- **`secrets/cfTunnelToken` 是硬依赖**：Secret 或 key 缺失时 connector CrashLoop（只影响 UI，不影响 Temporal server 与 worker）。值里不能带结尾换行（用 `printf` / `--from-literal` 写入），否则 cloudflared 会认证失败。
- **Cloudflare 的 100 秒请求超时与大小限制**：Temporal UI 正常使用远低于；超大 history 页面可能受限，用 API 分页兜底。
- **NetworkPolicy 未单独验证**：拦截效果依赖集群的 network policy 实现；安全边界主要还是 ClusterIP + Access。
- **该入口不经过 ALB/Ingress**：这是有意的例外（出站-only，不暴露节点）。将来若要求“所有入口都经 ingress controller”，需要把 UI 改挂到 ALB Ingress（同时用 Cognito/OIDC 或前置代理做登录）。

## Related

- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
- 镜像升级：[cloudflared 2026.12.2 升级](2026-12-18-upgrade-cloudflared-2026.12.2.md)。
