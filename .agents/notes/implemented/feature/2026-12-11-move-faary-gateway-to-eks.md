# Agent Note: 官网从 Cloudflare Worker 迁到 EKS（gateway-site）

Status: implemented

## Problem

产品官网 `faary.ai` 由 `xxx.gateway` 提供，此前部署在 Cloudflare Workers（`faary-gateway`），通过 `cloudflare.config.ts` 声明 VPC service、R2、response cache 与 Images 绑定。这条路径有三个限制（应用仓库 `xxx.gateway` 的 `.agents/notes/implemented/feature/2026-12-11-deploy-gateway-to-eks.md` 记录了完整动机）：

1. Workers 没有出站 gRPC，`agent-assets` 的 `ReadMarkdown` 无法调用（它的 VPC service 是 tcp 类型，`fetch()` 也打不到）；
2. 任何新的服务端能力都要先做一次协议转译（gRPC-Web 代理 / REST 网关）；
3. 本地开发依赖 Cloudflare remote preview session 与 VPC 权限，R2 本地桶与线上不一致。

官网本身是无状态的 SSR 站点，只读一个 S3 兼容桶，没有任何理由绑定在 Workers 上。集群已经有成熟的镜像 → ECR → EKS → Cloudflare Tunnel 路径（`website`、`facilities/site` 都用它）。

## Decision

在 `faary` 单元新增 `gateway-site`（`namespaces/faary/gateway-site.yaml`：`Deployment` + `ClusterIP Service`），承载 `faary.ai` 的营销页、`/s/<key>` 分享报告页与（0.0.4 起）`/v/<key>` 视频预览页；应用改为 Docker 镜像 `faary/gateway-site`（vinext standalone，`node server.js`，HTTP `:3000`）。

- **工作负载**：`replicas: 1`、`automountServiceAccountToken: false`、`runAsNonRoot` + `seccompProfile: RuntimeDefault`、drop 全部 capabilities、TCP 探针（镜像没有 `/healthz`，避免探针触发 SSR）。资源 requests `100m/128Mi`、limit `512Mi`。
- **R2（只用读；凭据与 `agent-assets` 共用）**：`S3_BUCKET=faary-assets`，不设置 `S3_PREFIX`（未设置即空前缀；不要显式写 `value: ""`，否则 apply 永不收敛，见 [空环境变量 note](../bug-fix/2026-12-17-gateway-site-empty-env-perpetual-configured.md)），凭据 / region / endpoint 交给 Node 的 AWS SDK 默认链：`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_ENDPOINT_URL_S3` 复用 `secrets` 的 `agentAssetsR2KeyId` / `agentAssetsR2AccessKey` / `agentAssetsR2Endpoint`，`AWS_REGION=auto`。**不新增 Secret 键**；注意 Node SDK 读 `AWS_REGION`，Go 的 `agent-assets` 读 `AWS_DEFAULT_REGION`。复用这套凭据意味着 `gateway-site` 拿到的能力与 `agent-assets` 相同（可写）：应用代码只调用 `GetObject`，文档里的“只读”指调用面，不是权限；要真正最小权限需要另外签发只读 R2 token。
- **gRPC（0.0.4 起由 `/v/<key>` 使用）**：`AGENT_ASSETS_SERVICE=agent-assets-headless:50050`、`AGENT_ASSETS_GRPC_TOKEN`（`secrets/grpcTokenAgentAssets`）。`/v/<key>` 预览页调 `FindVideoPreview` 查询预览记录（非法/不存在 key 404，服务不可用 500），mp4 播放地址用返回的 `video_key` 拼 `AGENT_ASSETS_CDN_PREFIX`（清单未设置，应用默认 `https://assets.faary.ai/`），不经 gateway 代理视频流；`/s/<key>` 分享页仍只读 R2。该 token 现为运行时依赖，轮换需重启 `gateway-site`。
- **入口与切换前置条件**：Cloudflare Tunnel 的 Public Hostname `faary.ai` → `http://gateway-site.faary:3000`。切换是人工操作，顺序是：① 从 `website` 代码拿到它对外暴露的路径清单（渠道绑定页、OAuth 回调转发）——本仓库没有登记；② 核对 `secrets` 里 `tiktokRedirectUri` / `instagramRedirectUri` 的实际值（值不在仓库、不要打印）是否落在 `faary.ai` 上，如果是，整域切换会打断 OAuth，必须先给这些路径配 Tunnel 路径级规则指向 `website.faary:8000`，或同步改平台后台与 Secret；③ 摘掉 `faary.ai` 上原有的 Worker 路由 / 自定义域（同一主机名不能同时指向 Worker 与 Tunnel）；④ 切换前用 `kubectl -n faary port-forward svc/gateway-site 8080:3000` 验证 `/en`、`/es` 与一个真实 `/s/<key>`。
- **不动 `website`**：旧服务仍承载渠道绑定页与 OAuth 回调转发。在拿到上一条①的路径清单前不要把整域只交给 `gateway-site`，否则这些入口会断；`message` 的 `WEBSITE_URL=https://faary.ai` 也依赖同一个域名，链接类功能同样受影响。

## Alternatives considered

**继续用 Workers，另外在集群里跑一个 gRPC-Web 代理（Envoy sidecar 或 Go 的 vanguard/connect）**：能打通 `ReadMarkdown`，但多一个协议转译层要维护，而且下一项服务端能力还会再撞 Workers 的边界；站点本来就能直接跑在 Node 上，不如换运行时。
**把官网和 `website` 合并成一个服务**：两个代码库、两套路由与构建链（Go + vinext），合并的成本远高于各自部署一个 Deployment。
**在集群里加 Ingress Controller 暴露官网**：集群刻意不用 Ingress / 公网 IP，入口统一走 Cloudflare Tunnel；新增 Ingress 会引入第二条对外路径与证书管理。
**给 `gateway-site` 单独一套 R2 凭据**：同一个桶、同样只用读，复制一份凭据只会增加轮换面；复用 `agentAssetsR2*` 让“桶 + 凭据”只有一处事实来源。
**`replicas: 2` 起步**：内部测试阶段所有业务服务都是 1 副本，官网无状态、流量很低；扩容时只改这一行。
**先不注入 `AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_GRPC_TOKEN`，等真正调用时再加**：能少注入一个 Secret 键，但 Node 运行时的 gRPC 路径刚打通，地址与 token 的注入没有行为副作用（镜像里没有调用方），保留以后接入 `ReadMarkdown` 时只需改应用代码。落选（按用户要求保留）。

## Consequences

- **Cloudflare 侧需要人工切换**：Public Hostname、Worker 路由、Access（如果需要）都在控制台；仓库只声明集群资源。切换前官网仍在 Worker 上，切换后旧 Worker 与它的 R2 缓存桶、VPC service 需要另行清理。
- **镜像在应用仓库构建**：`./docker_build.sh <version>` 推 ECR `faary/gateway-site` 并打 `v<version>` tag；本单元只引用 tag，改 tag 要同步 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
- **分享页依赖 R2 配置**：缺 `S3_BUCKET` 或凭据时 `/s/<key>` 返回 500（应用刻意不伪装成 404）；`faary.ai` 自身页面不受影响。
- **轮换 `agentAssetsR2*` 要重启 `gateway-site`**：Secret 以环境变量注入，Pod 不会自动拾取；[`SECRETS.md`](../../../../SECRETS.md) 的消费方与轮换说明已同步。`grpcTokenAgentAssets` 已被 `/v/<key>` 使用，轮换它会影响预览页并需重启 `gateway-site`。
- **切换顺序与回滚**：Cloudflare 侧的改动（摘 Worker 路由、加 Public Hostname、路径规则）不在本仓库；回滚方式是把 `faary.ai` 指回 Worker，集群里的 `gateway-site` 可以保留不动。
- **没有就绪门控健康检查**：TCP 探针只能证明端口在监听；SSR 渲染错误会在请求时暴露，而不是让 Pod 退出。

## Verification

- `kubectl kustomize namespaces/faary` 通过，渲染出 `gateway-site` 的 `Deployment` + `Service` 与全部 env（Secret 引用名与键正确）。
- 应用仓库：`pnpm build` 生成 `dist/standalone`；`PORT=3011 node dist/standalone/server.js` 下 `/en`、`/es`、`/en/product`、`/robots.txt` 200，`/zh-CN` 301 `/en`；`pnpm lint`、`tsc --noEmit`、`pnpm grpc:smoke` 通过。
- 镜像构建与上线验证由人执行（`./docker_build.sh` + `./namespaces/faary/apply.sh`）；本单元未接入任何自动 apply。
- 镜像存在性未在本机验证：当前 AWS 凭据属于另一个账号（`649430652916`），对 `783037964060` 的 `faary/gateway-site` 没有 `ecr:DescribeImages` 权限；apply 前由人确认 `faary/gateway-site:0.0.1` 已推送。

## Related

- [官网 website 服务](2026-12-01-add-faary-website-service.md)（仍保留的渠道绑定 / OAuth 回调服务）
- [agent-assets](2026-12-08-add-faary-agent-assets.md)（R2 桶与凭据的来源）
- [worker 0.0.67 / agent-assets 0.0.12 / gateway-site 0.0.4 note](2026-12-25-upgrade-faary-agent-worker-0.0.67-assets-0.0.12-gateway-0.0.4.md)（`/v/<key>` 预览页接入）
- [Cloudflare Tunnel](../feature/2026-11-29-add-cloudflare-tunnel.md)（`faary.ai` 的入口方式）