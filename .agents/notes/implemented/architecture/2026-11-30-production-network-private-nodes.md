# Agent Note: 生产集群网络——私有节点 + NAT 出网

Status: implemented

## Problem

`faary-production`（EKS Auto Mode，VPC `vpc-0bd24ea7b699e908c`，`172.31.0.0/16`）的节点最初没有任何出网能力：

- 集群登记的 4 个 `subnetIds` 全是 `RDS-Pvt-subnet-1/2/3/5`（Aurora 用的 `/25` 私有子网，路由表 `RDS-Pvt-rt` 只有 `local` 路由）；
- Auto Mode 的默认 `NodeClass default` 按 ID 继承了这 4 个子网，节点也就落在 RDS 子网里；
- VPC 里没有 NAT Gateway、没有 VPC Endpoint，6 个非 RDS 子网虽然走主路由表（有 IGW），但 `mapPublicIpOnLaunch=true` 的只是“可公网”，节点并不在其中。

结果：kubelet 拉 Docker Hub / ECR 镜像全部 `i/o timeout`，Temporal 无法部署；同时节点与 Aurora 抢 RDS 子网的少量 IP。

目标（用户明确）：**节点可以访问外网，但外部不能直接访问节点；所有 ingress 只经过 ingress controller（ALB）**。

## Decision

按 AWS 文档的 “public + private subnets” 拓扑改造，节点全部进私有子网、出网走 NAT，公网只留给负载均衡器：

1. **新建 4 个私有节点子网**（覆盖集群原 AZ 集合 `us-east-1b/1c/1d/1f`，EKS 要求换子网时保持同一组 AZ）：

   | AZ | 子网 | CIDR |
   |---|---|---|
   | 1b | `subnet-09098df49a646f130` | `172.31.100.0/24` |
   | 1c | `subnet-09f5f377b98e4a8c2` | `172.31.101.0/24` |
   | 1d | `subnet-0689393d0cfd046dd` | `172.31.102.0/24` |
   | 1f | `subnet-067e306291e16c39c` | `172.31.103.0/24` |

   标签：`kubernetes.io/role/internal-elb=1`、`kubernetes.io/cluster/production=owned`；`mapPublicIpOnLaunch` 保持 false。

2. **一个 NAT Gateway**（AZ 1b 的 public 子网 `subnet-07076b732e9562164`）：`nat-0b23b512514241944` + EIP `eipalloc-053d1ba5fa9329a27`；新建路由表 `eks-private-rt`（`rtb-004d3d18f18767a6c`），`0.0.0.0/0 → NAT`，关联上面 4 个私有子网。
3. **public 子网打 ALB 标签**：1b/1c/1d/1f 的 4 个 public 子网加 `kubernetes.io/role/elb=1`，供 Auto Mode 的 ALB 使用；1a/1e 不打，避免 ALB 用到没有节点的 AZ。
4. **集群换子网**：`aws eks update-cluster-config` 只传 `subnetIds`（EKS 一次只允许一类更新，混入 endpoint 字段会报 “Only one type of update can be allowed”），结果 `VpcConfigUpdate` → `Successful`；endpoint 保持 `public=true`、`private=true`、`publicAccessCidrs=0.0.0.0/0`。
5. **自定义 NodeClass + NodePool**（不编辑 EKS 托管的 `default` NodeClass）：`NodeClass workload` 选这 4 个私有子网、`role: EKSNodeRole`、SG `sg-06ff08e1c8af80e34`、`snatPolicy: Random`；`NodePool workload` `weight: 100`、`kubernetes.io/arch=amd64`、`capacity-type=on-demand`、`c/m/r` 且 generation > 4、`limits` cpu 16 / memory 64Gi。

   > 实施后观察：`update-cluster-config` 完成后，EKS 也把默认 `NodeClass default` 的 `subnetSelectorTerms` 同步成了这 4 个新私有子网（因此 `system` 池节点也落在私有子网）。这与社区 issue 中“默认 NodeClass 不跟随集群子网变化”的反馈不同，可能和 EKS 版本/操作方式有关；默认资源由 EKS 托管，无法保证这个行为，自定义 `workload` NodeClass/NodePool 仍显式指定子网，不依赖它。
6. **安全组**：节点 SG 保持 EKS 默认（入站仅 Self、出站全通）；Aurora SG `sg-0cdc79e1705485af4` 增加 5432 入站，来源为节点 SG 与 `172.31.100.0/22`。`RDS-Pvt-rt` 保持只有 local 路由，不动。
7. **ingress 方向**（尚未创建）：面向公众的服务通过 Auto Mode 的 ALB 暴露——`IngressClassParams`（`scheme: internet-facing`）+ `IngressClass`（`controller: eks.amazonaws.com/alb`）+ `Ingress`，ALB 只落在打了 `role/elb` 标签的 public 子网；节点不接收公网入站。Temporal UI 是例外，走 Cloudflare Tunnel（出站-only），见 [cloudflare note](../feature/2026-11-29-add-cloudflare-tunnel.md)。

## Verification

2026-11-30：

- `aws eks describe-cluster` 的 `subnetIds` 已是 4 个 `eks-private-*`，endpoint 设置未变；
- `kubectl get nodes -o wide`：3 个节点 `EXTERNAL-IP` 全部 `<none>`；`describe-instances` 中对应实例 `PublicIpAddress` 均为 `None`，子网分别是 `eks-private-1b/1f`；
- 出网：`kubectl run egress-check --image=curlimages/curl -- -s https://ifconfig.me` 返回 `50.17.129.138`，与 `eipalloc-053d1ba5fa9329a27` 的 EIP 一致；Docker Hub 镜像拉取成功，Temporal schema Job 完成；
- Auto Mode 先创建 `workload` 池的 `c6a.large`（amd64）节点；EKS 托管的 `system` 池节点（`c6g.large`，arm64）也在私有子网（`nodeclaims` 显示 `NODECLASS default`、ZONE 1b/1f）。查证默认 NodeClass：`kubectl get nodeclass default -o jsonpath='{.spec.subnetSelectorTerms}'` 返回的正是这 4 个新私有子网（EKS 在集群子网更新后同步了它）；自定义 `workload` NodeClass 仍显式指定子网，不依赖该同步行为。

## Alternatives considered

- **每个 AZ 一个 NAT（4 个）**——出网高可用最好，但约 $128/月；内部测试阶段先用单 NAT（约 $32/月），以后按 AZ 拆路由表逐个替换即可，不需要重建节点。
- **把节点放进现有 public 子网 + 公网 IP**——改动最小、成本最低（公网 IPv4 约 $3.6/月/节点），但节点有公网 IP，与“外部不能访问节点”的目标相悖，落选。
- **只用 VPC Endpoint（ECR/S3）不加 NAT**——能拉镜像，但 worker 还要访问外部 AI API 等公网服务，仍需要 NAT 或代理，落选作为唯一方案。
- **继续用 RDS 子网跑节点**——省事但不可行：没有出网路由，且 `/25` 地址会被节点/ENI 吃光，影响 Aurora 维护。
- **重建集群**——能拿到一套干净的默认 NodeClass，但代价远大于建子网 + 自定义 NodePool，落选。

## Consequences

- **单 NAT 是出网的单点**：NAT 所在 AZ 故障时，所有节点出网中断（入站不受影响）。对外测试前建议按 AZ 补 NAT 并拆分私有路由表（路由表与 NAT 都可在线改，无需重建子网/节点）。
- **跨 AZ 流量费**：单 NAT 时，非 1b 的节点出网会跨 AZ，产生少量数据传输费；拆成每 AZ NAT 后消失。
- **成本**：NAT 约 $32/月 + 流量处理费，EIP 可能另计公网 IPv4；相比 ALB（$25~30/月）更贵，但它提供的是整集群的出网能力。
- **RDS 子网不再承载节点**（除系统池观察到的历史节点）：Aurora 的 IP 压力解除；但系统池仍是 arm64 `c6g`，任何要在系统池运行的镜像必须支持 arm64。
- **工作负载池固定 amd64**：Temporal/cloudflared 镜像都是多架构，之所以固定 amd64 是为了避免以后自建的 Python worker 镜像（大概率 x86-only）跑到 arm64 节点上报 `exec format error`；要换 Graviton 需要把 worker 镜像改成多架构构建。
- **ingress controller 还没有落地**：目前没有面向公众的业务 Service，ALB 的 `IngressClassParams`/`IngressClass` 尚未创建；Temporal UI 走 Cloudflare Tunnel（出站-only）。等有公开服务时按 Decision 第 7 条补 ALB，并把节点 SG 的入站限制为“只允许 ALB SG”。
- **NetworkPolicy 默认放行**：`NodeClass` 的 `networkPolicy: DefaultAllow`，`faary` 里只加了一条限制 `temporal-web` 入站的策略；其余命名空间之间的流量仍未隔离。
