# Agent Note: faary 线上 MemoryDB 接入登记

Status: implemented

## Problem

faary 线上新建了 Amazon MemoryDB 集群 `production`。仓库此前没有该集群的网络、认证与凭据接入记录；endpoint、ACL 用户名、安全组来源只存在于个人操作记录中，后续服务接入和轮换都缺少可查依据。该集群目前只具备基础设施与 Secret 键，清单里还没有消费方。

## Decision

- 集群：账号 `783037964060`、`us-east-1`、名字 `production`、ARN `arn:aws:memorydb:us-east-1:783037964060:cluster/production`，引擎 Valkey 7.3、节点类型 `db.t4g.small`、1 个 shard。
- 集群地址：`clustercfg.production.nxidw2.memorydb.us-east-1.amazonaws.com:6379`（集群配置 endpoint，位于 VPC 内，无公网 endpoint）。
- 网络：VPC `vpc-0bd24ea7b699e908c`，子网组 `memory-db` 复用 4 个 EKS 私有子网（1b `subnet-09098df49a646f130`、1c `subnet-09f5f377b98e4a8c2`、1d `subnet-0689393d0cfd046dd`、1f `subnet-067e306291e16c39c`）；安全组 `sg-0affd4e03bc980740` 只放行来自 EKS 安全组 `sg-06ff08e1c8af80e34` 的 TCP 6379，原 `default` 安全组已解绑。同 VPC，无需改路由表、NACL 或 NAT。
- 认证：TLS 开启（创建后不可修改），ACL `faary-memorydb-acl`，用户 `faary-app`；密码存放于 `faary/secrets` 的 `memoryDbPassword` 键，仓库只登记键名与用途，不保存值。集群地址与用户名不在 Secret 中。
- 2026-12-23 时集群状态为 `SingleAZ`、快照保留 1 天；加副本改 MultiAZ、延长保留期属于后续生产加固，尚未执行。

## Alternatives considered

- 保持默认 ACL `open-access`：已在创建后切到自定义 ACL，生产环境不保留无密码访问。
- 继续使用 `default` 安全组：改为专用安全组，避免默认安全组被同组资源隐式访问。
- 为 MemoryDB 新建专用子网：未新建，复用 EKS 私有子网即可满足同 VPC 访问；代价是共享各个 `/24` 的 IP 空间，节点规模增大时再评估拆分。
- 使用单机模式客户端：不采用；MemoryDB 是分片集群，客户端需支持 Redis Cluster 协议。

## Consequences

- EKS Pod 可通过 VPC 内路由访问集群；Pod 若通过 SecurityGroupPolicy 绑定其他安全组，需同步在 `sg-0affd4e03bc980740` 上放行 6379。
- 消费方必须使用 TLS、信任 Amazon Trust Services CA（精简镜像需自备 CA bundle）、从 `faary/secrets` 注入 `memoryDbPassword`；客户端以 ACL 用户 `faary-app` 认证（应用读 `REDIS_USERNAME`，清单固定值 `faary-app`；早期版本无 username 字段、按 default 用户认证会报 `WRONGPASS`，message / tools 已加 `REDIS_USERNAME` 支持）。消费方：`tools`（`REDIS_ADDR` / `REDIS_USERNAME` / `REDIS_PASSWORD` / `REDIS_TLS_ENABLED`，限流与 L2 缓存共用该集群；`RATE_LIMIT_REDIS_*` 未配置时回退到 `REDIS_*`）与 `message`（同一组 `REDIS_*`，入站限流 `INBOUND_RATE_LIMIT_ENABLED` 默认 true、production 下 `REDIS_ADDR` 必填）。
- 轮换密码需先用 `aws memorydb update-user` 更新用户密码，再更新 Secret 并重启消费方。
- 集群当前为 SingleAZ，AZ 或主节点故障时无副本自动切换；该风险在加副本前持续存在。
