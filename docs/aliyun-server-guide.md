# RemoteDesk 阿里云自建节点保姆级教程（学生 300 元券领取、购买、配置与部署全流程）

本指南面向持有（或准备领取）**阿里云高校学生「云工开物」300 元无门槛优惠券** 的用户，从零开始一步步带你完成 **学生认证领券 -> 服务器选型下单 -> 控制台安全组与终端/CLI 配置 -> 服务器内部环境与一键部署 -> 后续账户余额充值（流量扣费）与费用防坑 -> 客户端接入** 的完整流程。

部署完成后，你将拥有一套完全属于自己的私有组网与账号同步节点：
- **EasyTier P2P 引导与私有中继**：同校园网、同局域网或支持 NAT 打洞时，设备间自动建立 **P2P 加密直连**，音视频画面与键鼠流量完全不经过阿里云，支持 1080p120 / 2K60 高刷串流，**几乎零流量费**；遇到严格对称型 NAT 无法打洞时，自动回退到你的阿里云高带宽节点进行私有中继兜底，并通过白名单机制彻底防蹭网。
- **HTTPS 账号与设备云同步服务**：支持邀请码注册、独立虚拟子网密钥下发、固定虚拟 IP（`10.126.126.x`）自动分配与多设备在线状态同步（可选兼容传统 RustDesk `hbbs`/`hbbr` 中继）。

---

## 目录

- [全流程一览](#全流程一览)
- [一、阿里云高校学生认证与 300 元无门槛券领取](#一阿里云高校学生认证与-300-元无门槛券领取)
- [二、服务器选型与购买详细步骤](#二服务器选型与购买详细步骤)
- [三、服务器控制台配置与终端 CLI 连接配置](#三服务器控制台配置与终端-cli-连接配置)
- [四、服务器内部操作与一键部署配置](#四服务器内部操作与一键部署配置)
- [五、后续必做：存入少量账户余额与费用防坑设置](#五后续必做存入少量账户余额与费用防坑设置)
- [六、在 RemoteDesk 客户端接入自建节点](#六在-remotedesk-客户端接入自建节点)
- [七、常见问题排查（FAQ）](#七常见问题排查faq)

---

## 全流程一览

全程约需 **15~20 分钟**，按顺序执行即可一次成功：

| 阶段 | 核心操作 | 预计耗时 | 费用说明 |
| --- | --- | --- | --- |
| **1. 学生认证领券** | 阿里云个人实名 + 支付宝联动学信网认证 + 领取 300 元券 | 3~5 分钟 | 免费 |
| **2. 选型与下单** | 选 2C2G（轻量高带宽 / ECS 经济型 e 按量流量），勾选 300 元券下单 | 3~5 分钟 | 优惠券全额/大部抵扣 |
| **3. 控制台与连接** | 获取公网 IP、放行安全组/防火墙端口、配置 SSH 免密或 `aliyun` CLI | 3~5 分钟 | 免费 |
| **4. 服务端部署** | 安装 Docker、配镜像加速、运行 `bash server/deploy.sh` 并验通 | 3~5 分钟 | 免费 |
| **5. 余额与防坑** | 存入 **¥20~¥50** 现金余额用于后付费流量扣费，设余额与预算告警 | 2 分钟 | 按实际中继出流量扣费 |
| **6. 客户端接入** | RemoteDesk 填同步地址与邀请码注册/登录，开启后台守护服务 | 1~2 分钟 | 免费 |

---

## 一、阿里云高校学生认证与 300 元无门槛券领取

### 1. 领取前提与准备材料

1. **身份要求**：中国大陆正规高等院校（含专科、本科、硕士、博士等）**全日制在校生**，学信网可查到有效在籍学籍；通常要求年龄在 **18~28 周岁**（具体以活动页实时规则为准）。
2. **提前准备**：
   - 可正常接收短信的**本人手机号**（用于注册阿里云账号）；
   - **本人身份证**（用于阿里云个人实名认证）；
   - **本人实名认证的支付宝 App**（用于一键授权联动学信网核验学籍）。

### 2. 注册账号并完成个人实名认证

1. 在电脑浏览器打开阿里云官网：`https://www.aliyun.com`，点击右上角 **「注册」** 或 **「登录」**，完成账号注册并登录。
2. 将鼠标移至右上角头像，进入 **「账号中心」 -> 「实名认证」**（如未实名，控制台顶部通常也会直接弹出提示）。
3. 选择 **「个人实名认证」**，推荐使用 **「支付宝实名认证」**（扫码授权最快）或 **「身份证 + 人脸核验」**，按页面引导完成后通常 **1~3 分钟内** 生效。

> **注意**：阿里云账号的实名信息必须与后续学信网核验的本人身份信息保持一致，否则学生认证会失败。

### 3. 进入「云工开物」高校计划完成学生认证

1. 登录已实名的阿里云账号后，直接访问阿里云高校计划官方页面：`https://university.aliyun.com`（或在阿里云官网顶部搜索框搜索 **「云工开物」** 或 **「高校计划」**）。
2. 在页面中找到 **「学生认证」**、**「我是学生」** 或 **「学生权益」** 入口，点击 **「立即认证」 / 「立即申请」**。
3. 在弹出的核验窗口中，选择通过 **支付宝授权验证**：
   - 打开手机支付宝扫描屏幕二维码，确认授权读取学籍信息；
   - 系统会自动连接学信网比对你的姓名、身份证号与在籍学籍状态，一般 **几秒钟内** 页面即会提示「学生认证成功」。

### 4. 领取并核对 300 元无门槛优惠券

1. 学生认证通过后，返回「云工开物」高校计划活动主页面，找到 **300 元无门槛优惠券（代金券）** 领取卡片，点击 **「立即领取」**。
2. 领取成功后，务必前往控制台核对卡券详情：
   - 点击控制台顶部菜单 **「费用与成本」 -> 「卡券管理」 -> 「优惠券」**（或「代金券」）；
   - 找到刚刚到账的 **300 元优惠券**，点击 **「详情」** 重点确认以下三点：
     1. **有效期**：通常为自领取之日起 **1 年（365 天）**，过期作废；
     2. **适用产品范围**：确认是否支持 **云服务器 ECS**、**轻量应用服务器** 等；
     3. **适用订单类型（重点）**：看清写的是 **仅限预付费（包年包月）** 还是 **同时支持按量付费**——绝大多数学生 300 元券仅限抵扣预付费（包年包月）实例，**无法抵扣后付费公网流量**，这也是[第五章](#五后续必做存入少量账户余额与费用防坑设置)需要单独存入少量现金余额的原因。

> **续期与叠加提示**：
> - 在校期间保持有效学籍，通常满 12 个月后可回到高校计划页面复审并再次领取新年度学生权益；
> - 部分合作高校认证后还可能看到额外学生折扣，下单时以结算页实际可勾选优惠为准。

---

## 二、服务器选型与购买详细步骤

### 1. 选型核心原则：2C2G 足矣，P2P 直连几乎零流量费

EasyTier 在服务端仅运行无虚拟网卡模式（`--no-tun`），内存占用通常只有 **20~50 MB**；`remotedesk-sync` 同步服务内存上限仅 **128 MB**（见 [`server/docker-compose.yml`](../server/docker-compose.yml)）。即使额外启用可选的 RustDesk（`hbbs` + `hbbr`），整机内存占用也不到 **300 MB**。

因此 **CPU 与内存选择 2 核 2G（2C2G）已经完全绰绰有余**，真正决定远控体验的是 **「公网峰值带宽」** 和 **「地域延迟」**：
- **P2P 打洞成功时（日常绝大多数场景）**：阿里云节点只负责「让两台设备互相发现」与「辅助 NAT 握手」，每次仅消耗几 KB 信令流量。打洞成功后画面、声音与键鼠流在你的电脑之间直连传输（RemoteDesk 状态栏显示绿色 **直连 (P2P)**），**流量完全不经过阿里云**。
- **遇到严格对称型 NAT 无法打洞时**：自动切换为橙色 **中继 (Relay)** 走阿里云节点转发。此时峰值带宽越高（50~200 Mbps），高刷桌面与 1080p 办公越流畅。

### 2. 两种最优方案对比

| 对比维度 | 方案 A：轻量应用服务器（2C2G 高峰值带宽） | 方案 B：ECS 经济型 e（2C2G + 按使用流量计费） |
| --- | --- | --- |
| **典型网络配置** | 套餐自带高峰值带宽（如 200 Mbps 峰值）+ 大额月流量包 | 实例包年用券抵扣；公网带宽计费选 **按使用流量**，**带宽峰值拉到 50~100 Mbps** |
| **适合人群** | **最省心首选**：不担心偶发长时间走中继产生额外流量费 | 经常 P2P 直连成功，想把 300 元券最大化买长周期或灵活配带宽 |
| **计费特点** | 套餐内流量一般足够个人远控，无需频繁盯流量账单 | 按实际公网出流量计费（国内地域约 **¥0.8/GB**，入方向免费）；P2P 成功时月费常不足 ¥1 |
| **控制台难度** | 自带直观防火墙面板，最适合零基础新手 | 标准安全组与监控体系，可精细调整、支持配 `aliyun` CLI |
| **系统镜像建议** | **Ubuntu 22.04 / 24.04 LTS** 或 **Alibaba Cloud Linux 3** | **Ubuntu 22.04 / 24.04 LTS** 或 **Alibaba Cloud Linux 3** |

> **一句话选型建议**：
> - 如果 300 元券支持且当前有 **2C2G 高峰值带宽轻量应用服务器**，优先选它，省心不怕偶发大流量中继；
> - 如果购买 **ECS 经济型 e（2C2G）**，实例付费选 **包年包月**，公网带宽计费务必选 **「按使用流量」** 并把 **「峰值带宽」拉高到 50~100 Mbps**。

### 3. 下单页面逐项参数填写对照表

在商品购买页配置实例时，请严格对照下表核对每一项（特别是网络带宽与操作系统）：

| 配置项 | 推荐选项 | 防坑与原因说明 |
| --- | --- | --- |
| **付费类型** | **包年包月** | 选 1 年（或券可覆盖周期），直接用 300 元券抵扣整台实例费用 |
| **地域及可用区** | **离学校和家里最近的国内地域** | 华东选上海/杭州、华北选北京/张家口、华南选广州/深圳、西南选成都；可用区默认随机分配即可 |
| **实例规格** | **2 vCPU 2 GiB**（如轻量 2C2G / ECS `ecs.e-c1m1.large`） | 足够跑满 EasyTier + Sync + 可选 RustDesk，无需花冤枉钱买 4G/8G |
| **镜像（操作系统）** | **Ubuntu 22.04 LTS / 24.04 LTS（64位）** 或 **Alibaba Cloud Linux 3** | **切勿选 Windows Server**（Windows 占用内存高且不适配 `deploy.sh` Linux 一键脚本） |
| **系统盘** | 默认 **40 GiB ESSD Entry / 云盘** | 足够存放系统、Docker 镜像与数据库，无需额外购买数据盘 |
| **公网 IP** | **务必勾选「分配公网 IPv4 地址」** | 没公网 IP 客户端无法连接！ECS 下注意不要取消勾选公网 IP |
| **公网带宽（关键）** | ECS 选 **「按使用流量」+ 峰值 50~100 Mbps**；轻量选高带宽套餐 | **严禁选择 1~3 Mbps 固定小水管！** 1~3 Mbps 实际下载上限只有 `128~375 KB/s`，一旦走中继远控会严重卡顿糊屏 |
| **安全组** | 保持默认安全组即可 | 下一步在[第三章](#三服务器控制台配置与终端-cli-连接配置)统一添加放行规则 |
| **登录凭证** | **推荐在下单页选「自定义密码」** | 设置并牢记 `root` 密码（需包含大小写字母+数字/符号），省去后续重置密码重启的麻烦；也可在下单后改用 SSH 密钥 |

### 4. 结算页防坑清单

点击「确认订单 / 立即购买」进入结算页后，付款前务必检查：
1. **确认勾选优惠券**：在「优惠券 / 代金券」栏勾选 **300 元学生无门槛券**，确认抵扣后应付金额符合预期；
2. **关闭自动续费**：取消勾选 **「到期自动续费」**，防止一年后忘记续领或不想用时自动从余额扣费；
3. **取消多余增值服务**：不需要额外勾选付费版云安全中心、备份套餐等，保持基础配置即可；
4. 提交订单并完成支付（若抵扣后为 0 元直接 0 元下单），等待 1~2 分钟，在控制台看到实例状态变为绿色 **「运行中」** 即可进入下一章。

---

## 三、服务器控制台配置与终端 CLI 连接配置

服务器买好后，先在阿里云网页控制台完成 **获取公网 IP** 和 **端口放行**，然后配置 **终端 / CLI 连接方式**。

### 1. 查看服务器公网 IP 与确认登录密码

- **如果你买的是 ECS 云服务器**：
  1. 登录阿里云控制台，顶部搜索并进入 **「云服务器 ECS」**；
  2. 点击左侧 **「实例与镜像」 -> 「实例」**；
  3. **重点**：在页面左上角把地域切换到你购买时选择的地域（例如「华东2（上海）」），否则列表会显示为空；
  4. 找到你的实例，记下它的 **公网 IP**（形如 `47.100.xx.xx`，注意旁边还有一个 `172.xx.xx.xx` 的「私网 IP」，**千万别看错成私网 IP**）。
- **如果你买的是轻量应用服务器**：
  1. 进入 **「轻量应用服务器」** 控制台 -> **「服务器」**；
  2. 服务器卡片上直接标明了 **公网 IP**，复制保存即可。
- **若购买时未设置登录密码**：
  - **ECS**：在实例右侧点击 **「更多」 -> 「密码/密钥」 -> 「重置实例密码」**，设置新密码并按提示勾选 **「立即重启」** 使密码生效；
  - **轻量应用服务器**：点击服务器进入详情页，点击 **「重置密码」** 并重启生效。

### 2. 在控制台安全组 / 防火墙放行必需端口

阿里云出于安全默认拦截除 `22`（SSH）之外的大多数入站端口。必须按下方表格添加 **入方向（Ingress）** 放行规则，否则客户端无法登录同步或建立中继：

| 服务模块 | 端口 | 协议 | 是否必开 | 用途说明 |
| --- | --- | --- | --- | --- |
| **SSH 远程管理** | `22` | TCP | 运维必开 | 用于终端 SSH 连接服务器（通常默认已放行） |
| **账号同步服务** | `11020` | **TCP** | **必开** | RemoteDesk HTTPS 登录、邀请码注册、密钥下发与设备云同步 |
| **EasyTier 主节点** | `11010` | **TCP + UDP** | **必开** | P2P 节点发现、NAT 打洞辅助与私有中继主端口（**TCP 和 UDP 都要开**） |
| **EasyTier 备用 WS** | `11011` | **TCP** | **强烈建议** | WebSocket 备用通道（`ws://`），校园网封锁 UDP 或 `11010` 时切换使用 |
| RustDesk `hbbs` | `21115` | TCP | 可选 | 仅开启 `--with-rustdesk` 时需要：NAT 类型探测 |
| RustDesk `hbbs` | `21116` | **TCP + UDP** | 可选 | 仅开启 `--with-rustdesk` 时需要：ID 注册与心跳（**TCP 和 UDP 都要开**） |
| RustDesk `hbbr` | `21117` | TCP | 可选 | 仅开启 `--with-rustdesk` 时需要：RustDesk 加密中继转发 |
| RustDesk Web | `21118`、`21119` | TCP | 可选 | 仅开启 `--with-rustdesk` 且使用网页端时需要（纯桌面端可不开） |

#### 路径 A：ECS 云服务器安全组放行操作步骤

1. 在 ECS 实例列表中点击你的 **实例 ID** 进入详情页，切换到 **「安全组」** 标签页；
2. 点击关联的安全组 ID（或右侧 **「配置规则」**）；
3. 确保处于 **「入方向」** 标签页，点击 **「手动添加」**，逐条添加以下规则（其余字段默认即可）：
   - **规则 1（同步服务）**：授权策略 `允许` ｜ 协议类型 `自定义 TCP` ｜ 目的端口范围 `11020/11020` ｜ 授权对象（源）`0.0.0.0/0` ｜ 描述 `RemoteDesk Sync`
   - **规则 2（EasyTier TCP）**：授权策略 `允许` ｜ 协议类型 `自定义 TCP` ｜ 目的端口范围 `11010/11010` ｜ 授权对象 `0.0.0.0/0` ｜ 描述 `EasyTier TCP`
   - **规则 3（EasyTier UDP）**：授权策略 `允许` ｜ 协议类型 `自定义 UDP` ｜ 目的端口范围 `11010/11010` ｜ 授权对象 `0.0.0.0/0` ｜ 描述 `EasyTier UDP`
   - **规则 4（EasyTier WS 备用）**：授权策略 `允许` ｜ 协议类型 `自定义 TCP` ｜ 目的端口范围 `11011/11011` ｜ 授权对象 `0.0.0.0/0` ｜ 描述 `EasyTier WS`
4. 点击 **「保存」**，安全组规则**立即生效**，无需重启服务器。

#### 路径 B：轻量应用服务器防火墙放行操作步骤

1. 点击进入轻量应用服务器详情页，在左侧菜单找到 **「安全」 -> 「防火墙」**；
2. 点击右上角 **「添加规则」**，应用类型选择 **「自定义」**，依次添加以下 4 条规则并确定：
   - 协议 `TCP`，端口 `11020`，备注 `RemoteDesk Sync`
   - 协议 `TCP`，端口 `11010`，备注 `EasyTier TCP`
   - 协议 `UDP`，端口 `11010`，备注 `EasyTier UDP`
   - 协议 `TCP`，端口 `11011`，备注 `EasyTier WS`

---

### 3. 终端与 CLI 连接配置（三种方式按需选择）

以下三种连接/管理工具任选其一即可：新手直接用 **方式 A** 零配置最快；日常推荐配好 **方式 B（本地 SSH 免密 + 快捷别名）**；习惯命令行自动化运维的用户可额外配置 **方式 C（阿里云官方 `aliyun` CLI）**。

#### 方式 A：阿里云控制台 Workbench 网页终端（零本地配置，最适合新手）

1. **ECS**：在实例列表点击右侧 **「远程连接」 -> 「通过 Workbench 远程连接」 -> 「立即登录」**；
   **轻量**：在服务器详情页右上角直接点击 **「远程连接」**。
2. 认证方式选择 **「密码认证」**，输入用户名 `root` 与你设置的登录密码（若绑定了密钥则选择对应私钥），点击确定即可在浏览器直接打开命令行终端。
3. Workbench 顶部工具栏还自带 **「文件管理 / 文件树」**，可以直接通过浏览器向服务器上传或下载文件。

#### 方式 B：本地终端 SSH 连接与免密快捷配置（日常运维推荐）

Windows 10/11（PowerShell 或 Windows Terminal）、macOS（终端）与 Linux 均已内置 OpenSSH 客户端，无需额外装软件。

1. **快速密码登录测试**：
   在本地电脑打开终端，执行（将 `<你的公网IP>` 替换为真实 IP）：
   ```bash
   ssh root@<你的公网IP>
   ```
   - 首次连接会提示 `Are you sure you want to continue connecting (yes/no/[fingerprint])?`，输入 `yes` 后回车；
   - 接着输入 `root` 密码（**Linux 终端输入密码时屏幕上不会显示任何 `*` 或字符，属于正常安全机制**，输完直接回车即可）。

2. **配置 SSH 密钥免密登录 + 快捷别名（强烈推荐，一劳永逸）**：
   - **第 1 步（本机）生成 ED25519 密钥对**（若本机 `~/.ssh/id_ed25519.pub` 已存在可跳过）：
     ```bash
     ssh-keygen -t ed25519 -C "remotedesk-aliyun"
     ```
     连续按三次回车即可（默认保存在用户目录 `.ssh` 下，不设私钥口令）。
   - **第 2 步 将公钥一键上传到服务器**：
     - **Windows PowerShell**：
       ```powershell
       type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh root@<你的公网IP> "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
       ```
     - **macOS / Linux / Git Bash**：
       ```bash
       ssh-copy-id -i ~/.ssh/id_ed25519.pub root@<你的公网IP>
       ```
   - **第 3 步（本机）配置 SSH 快捷别名与防断连保活**：
     编辑本地 `~/.ssh/config`（Windows 路径为 `C:\Users\<你的用户名>\.ssh\config`，不存在则新建），写入以下内容：
     ```sshconfig
     Host aliyun-rd
         HostName <你的公网IP>
         User root
         Port 22
         IdentityFile ~/.ssh/id_ed25519
         ServerAliveInterval 60
         ServerAliveCountMax 3
     ```
   - 以后无论在哪个终端，只需输入 `ssh aliyun-rd` 即可**免输 IP、免输密码秒连服务器**，且长时间不操作也不易被网关断开。

#### 方式 C：配置阿里云官方 CLI（`aliyun` CLI，进阶自动化可选）

如果你想在本地命令行直接查询实例、管理安全组规则或做脚本化运维，可以配置阿里云官方 CLI（`aliyun`）：

1. **安装 `aliyun` CLI**：
   - **Windows (PowerShell)**：
     ```powershell
     winget install Alibaba.AlibabaCloudCLI
     ```
     （若提示找不到命令，重启终端或前往 [aliyun-cli Releases](https://github.com/aliyun/aliyun-cli/releases) 下载压缩包并将 `aliyun.exe` 所在目录加入系统 `PATH`）
   - **macOS (Homebrew)**：
     ```bash
     brew install aliyun-cli
     ```
   - **Linux (amd64)**：
     ```bash
     curl -fsSL https://aliyuncli.alicdn.com/aliyun-cli-linux-latest-amd64.tgz -o aliyun-cli.tgz
     tar -xzf aliyun-cli.tgz && sudo mv aliyun /usr/local/bin/ && rm aliyun-cli.tgz
     ```
   验证安装：`aliyun version`

2. **创建最小权限 RAM 子账号 AccessKey（安全最佳实践）**：
   - 登录阿里云控制台 -> 搜索进入 **「RAM 访问控制」** -> 左侧 **「身份管理」 -> 「用户」 -> 「创建用户」**；
   - 填写登录名称（如 `remotedesk-cli`），访问方式勾选 **「OpenAPI 调用访问」**（会自动生成一对 `AccessKey ID` 和 `AccessKey Secret`，**请立即复制保存，页面关闭后 Secret 不可再查看**）；
   - 点击新用户的 **「添加权限」**，为安全起见仅授予必要权限（如仅在命令行管理 ECS 安全组时可先临时授权 `AliyunECSFullAccess` 或自定义最小策略；切勿使用主账号 AccessKey，也绝对不要把 AccessKey 提交到 Git 仓库）。

3. **初始化配置 `aliyun configure`**：
   ```bash
   aliyun configure
   ```
   按交互提示依次输入：
   ```text
   Configuring profile 'default' in 'AK' authenticate mode...
   Access Key Id []: <粘贴你的 AccessKey ID>
   Access Key Secret []: <粘贴你的 AccessKey Secret>
   Default Region Id []: cn-hangzhou       # 填你购买服务器的地域 ID，如 cn-shanghai / cn-beijing / cn-shenzhen
   Default Output Format [json]: json     # 直接回车默认 json
   Default Language [zh|en]: zh
   ```

4. **常用 `aliyun` CLI 验证与安全组操作示例（以 ECS 为例）**：
   ```bash
   # 1. 查看当前地域的 ECS 实例列表、公网 IP 与运行状态
   aliyun ecs DescribeInstances --RegionId cn-hangzhou --output cols=InstanceId,InstanceName,Status,PublicIpAddress.IpAddress rows=Instances.Instance

   # 2. 查看实例所属的安全组 ID
   aliyun ecs DescribeSecurityGroups --RegionId cn-hangzhou

   # 3. 通过命令行放行入方向端口（以 11020/TCP、11010/TCP+UDP、11011/TCP 为例）
   SG_ID="<你的安全组ID>"
   REGION="cn-hangzhou"
   aliyun ecs AuthorizeSecurityGroup --RegionId $REGION --SecurityGroupId $SG_ID --IpProtocol tcp --PortRange 11020/11020 --SourceCidrIp 0.0.0.0/0 --Description "RemoteDesk Sync"
   aliyun ecs AuthorizeSecurityGroup --RegionId $REGION --SecurityGroupId $SG_ID --IpProtocol tcp --PortRange 11010/11010 --SourceCidrIp 0.0.0.0/0 --Description "EasyTier TCP"
   aliyun ecs AuthorizeSecurityGroup --RegionId $REGION --SecurityGroupId $SG_ID --IpProtocol udp --PortRange 11010/11010 --SourceCidrIp 0.0.0.0/0 --Description "EasyTier UDP"
   aliyun ecs AuthorizeSecurityGroup --RegionId $REGION --SecurityGroupId $SG_ID --IpProtocol tcp --PortRange 11011/11011 --SourceCidrIp 0.0.0.0/0 --Description "EasyTier WS"
   ```

---

## 四、服务器内部操作与一键部署配置

现在通过 Workbench 或本地 `ssh aliyun-rd` 登录进入服务器内部，按以下 7 步完成系统准备与一键开服。

### 第 1 步：确认系统版本并安装基础工具

登录后先检查当前系统发行版：
```bash
cat /etc/os-release
```

确保已安装 `git`、`curl` 与 `openssl`（`deploy.sh` 会使用 `openssl` 自动生成 32 位高强度随机密钥与 10 年期自签名 TLS 证书）：

- **Ubuntu 22.04 / 24.04 LTS**：
  ```bash
  sudo apt-get update && sudo apt-get install -y git curl openssl ca-certificates
  ```
- **Alibaba Cloud Linux 3**：
  ```bash
  sudo dnf install -y git curl openssl ca-certificates
  ```

### 第 2 步：安装 Docker Engine 与 Docker Compose 插件

若服务器尚未安装 Docker（执行 `docker --version` 提示 command not found），按你的系统选择下方命令安装（直接使用阿里云镜像源，速度最快）：

- **Ubuntu / Debian（阿里云镜像源一键安装）**：
  ```bash
  curl -fsSL https://get.docker.com | sudo sh -s -- --mirror Aliyun
  sudo systemctl enable --now docker
  ```
- **Alibaba Cloud Linux 3**：
  ```bash
  sudo dnf -y install dnf-plugins-core
  sudo dnf config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
  sudo dnf -y install docker-ce docker-ce-cli containerd.io docker-compose-plugin
  sudo systemctl enable --now docker
  ```

安装完成后验证版本（确认两个命令均有正常版本号输出）：
```bash
docker --version && docker compose version
```

### 第 3 步：配置 Docker 国内镜像加速器（强烈建议提前配置）

`deploy.sh` 需要拉取 `easytier/easytier:latest` 镜像以及构建同步服务端所需的 `python:3.12-alpine` 基础镜像。国内阿里云服务器直连海外 Docker Hub 经常出现超时，强烈建议先配置镜像加速源：

```bash
sudo mkdir -p /etc/docker
sudo tee /etc/docker/daemon.json <<'EOF'
{
  "registry-mirrors": [
    "https://docker.1ms.run",
    "https://docker.xuanyuan.me"
  ]
}
EOF
sudo systemctl daemon-reload
sudo systemctl restart docker
```

> **提示**：你也可以登录阿里云控制台 **「容器镜像服务 ACR」 -> 「镜像工具」 -> 「镜像加速器」**，复制属于你当前账号的专属 `https://xxxxxx.mirror.aliyuncs.com` 地址添加到 `registry-mirrors` 列表第一行，速度通常更稳定。

### 第 4 步：检查与放行系统内部防火墙（如已启用）

阿里云官方纯净镜像默认**未启用**系统内部防火墙；如果你自己开启过 `ufw`（Ubuntu）或 `firewalld`（Alibaba Cloud Linux），必须同步放行对应端口（否则安全组放行了依然连不上）：

- **Ubuntu（检查状态，仅当显示 `Status: active` 时才需要放行）**：
  ```bash
  sudo ufw status
  # 若为 active，依次放行（务必先确认 22/tcp 已放行，避免把自己锁在 SSH 外）：
  sudo ufw allow 22/tcp
  sudo ufw allow 11020/tcp
  sudo ufw allow 11010/tcp
  sudo ufw allow 11010/udp
  sudo ufw allow 11011/tcp
  sudo ufw reload
  ```
- **Alibaba Cloud Linux 3（检查状态，仅当显示 `running` 时需要放行）**：
  ```bash
  sudo firewall-cmd --state
  # 若为 running，永久放行并重载：
  sudo firewall-cmd --permanent --add-port=11020/tcp
  sudo firewall-cmd --permanent --add-port=11010/tcp
  sudo firewall-cmd --permanent --add-port=11010/udp
  sudo firewall-cmd --permanent --add-port=11011/tcp
  sudo firewall-cmd --reload
  ```

### 第 5 步：获取部署代码（克隆仓库或上传 `server/`）

在服务器执行以下命令克隆本仓库并进入目录：
```bash
git clone https://github.com/zhengbaiyang/remote-desk.git
cd remote-desk
```

> **若服务器直连 GitHub 较慢或超时**：可以在自己本地电脑下载仓库 ZIP 或克隆后，在本地终端用 `scp` 把 `server` 目录传上服务器（或通过 Workbench 网页端文件管理直接上传）：
> ```bash
> # 在本地电脑的仓库根目录执行：
> ssh aliyun-rd "mkdir -p ~/remote-desk"
> scp -r server aliyun-rd:~/remote-desk/
> ```
> 上传后在服务器上执行 `cd ~/remote-desk` 即可继续下一步。

### 第 6 步：执行一键部署脚本（交互与原理详解）

**模式 A：部署 EasyTier + 账号与设备云同步服务（推荐，v2.x 默认方案）**
```bash
bash server/deploy.sh
```

**模式 B：额外启用旧版可选 RustDesk 中继（仅需兼容旧 RustDesk 客户端时使用）**
```bash
bash server/deploy.sh --with-rustdesk
```

运行过程中脚本会自动完成以下工作（全程约 1~2 分钟）：
1. 检查本机 `docker` 与 `docker compose` 是否可用；
2. 首次运行时自动复制 [`server/.env.example`](../server/.env.example) 生成 `server/.env`（权限自动设为 `600`），并使用 `openssl` 自动生成随机 `EASYTIER_NETWORK_PREFIX`（如 `rd-a1b2c3d4e5f6`）、32 位高强度随机 `EASYTIER_NETWORK_SECRET` 与邀请码 `SYNC_INVITE_CODE`（形如 `RD-XXXX-XXXX`）；
3. 自动探测当前服务器公网 IPv4，并在终端暂停询问：
   ```text
   [信息] 自动探测到当前服务器公网 IPv4：47.100.xx.xx
   请确认公网 IP 或域名（直接回车使用 47.100.xx.xx）:
   ```
   - 核对它与你在阿里云控制台看到的公网 IP 一致后，**直接按回车确认**（如果你绑定了自己的域名，也可以在此输入域名）；
4. 自动签发 10 年期自签名 TLS 证书（存放在 `server/data/sync/tls.crt` 与 `tls.key`）；
5. 拉取基础镜像、构建 `remotedesk-sync` 并启动容器，同时在 EasyTier 中自动注入 `--relay-network-whitelist` 防盗刷白名单参数；
6. 部署成功后，终端会打印完整的 **开服结果卡片**（包含同步服务器地址 `https://<你的公网IP>:11020`、注册邀请码 `RD-XXXX-XXXX`、TLS 证书指纹以及备用手动参数）。**请立即复制保存这张输出卡片！**

### 第 7 步：部署验证与常用运维命令

部署完成后，建议按以下两步验证服务是否真正在公网畅通：

1. **在阿里云服务器本机检查容器与健康接口**：
   ```bash
   # 查看容器状态，STATUS 均应为 Up
   docker compose -f server/docker-compose.yml ps

   # 验证同步服务 HTTPS 健康检查
   curl -k https://127.0.0.1:11020/api/v1/health
   ```
   正常应返回：
   ```json
   {"ok": true, "version": "1.0.0", "registrationMode": "invite"}
   ```

2. **在你自己的本地电脑验证公网穿透是否放行成功（关键）**：
   在自己电脑的 PowerShell / 终端执行：
   ```bash
   curl -k https://<你的阿里云公网IP>:11020/api/v1/health
   ```
   - 如果立刻返回 `{"ok": true, "version": "1.0.0", "registrationMode": "invite"}`，说明 **容器服务 + 阿里云安全组 + 系统防火墙** 已全部打通！
   - 如果超时无响应，请对照[第七章第 3 节](#3-curl--k-https公网ip11020apiv1health-超时或连不上同步服务器怎么办)逐层排查。

3. **常用日常运维命令（在 `~/remote-desk` 仓库根目录执行）**：
   ```bash
   # 查看容器实时日志（排错最常用）
   docker compose -f server/docker-compose.yml logs -f --tail=50

   # 查看之前生成的同步地址、邀请码或密钥配置
   cat server/.env

   # 修改 server/.env（例如更换邀请码、修改 WS 端口）后平滑重载（不重新拉取镜像）
   bash server/deploy.sh --no-pull

   # 停止全部服务
   docker compose -f server/docker-compose.yml down

   # 若启用了 --with-rustdesk，查看 RustDesk 客户端所需的公钥
   cat server/data/rustdesk/id_ed25519.pub
   ```

> **重要数据备份提示**：`server/.env` 和 `server/data/sync/` 目录保存了你的账号数据库、设备列表、邀请码与 TLS 证书。未来如需重装系统或迁移新服务器，打包备份这两个路径即可无缝迁移。

---

## 五、后续必做：存入少量账户余额与费用防坑设置

很多同学以为领了 300 元学生券买完服务器就可以彻底不管账户了，这是**最容易导致服务器突然失联停机**的隐形坑！

### 1. 为什么领了 300 元券，后续仍要存少量现金余额？

1. **学生券通常不能抵扣后付费「按使用流量」账单**：
   阿里云高校计划发放的 300 元无门槛券大多属于**预付费产品代金券**（用于在下单购买包年包月轻量服务器 / ECS 实例时抵扣），一般**不支持直接抵扣按量付费（后付费）的公网出流量账单**；或者当 300 元券额度在购机时用完后，也没有多余券可抵扣。
2. **「按使用流量」ECS 是按小时出账，零余额会直接触发欠费停机**：
   - 选择「按使用流量」计费的 ECS，公网入方向免费，出方向约 **¥0.8 / GB**，系统**每小时**结算一次账单。
   - 即使你平时几乎全是 P2P 直连，一个月信令消耗只有几十到几百 MB（账单可能只有 **¥0.01 ~ ¥0.50**），但只要你账户里的 **现金可用余额为 ¥0.00** 且没有可抵扣后付费的代金券，哪怕只产生了 **1 分钱** 流量费，系统也会立刻发送欠费告警；若宽限期内未补交，实例会被 **自动停机断网，长期欠费甚至会被彻底释放删机**。
3. **关于开通校验保证金与轻量应用服务器**：
   - 部分账号在下单或切换「按使用流量」公网带宽时，阿里云风控可能会要求账户拥有一定现金余额（例如提示需充值 ¥100 才可开通按量资源）；未消费的现金余额在以后不再使用时支持在控制台提现（代金券不可提现）。
   - 如果你买的是自带大额月流量包的**轻量应用服务器**，虽然套餐内流量不额外扣费，但同样建议账户里留 **¥10~¥20** 现金兜底，防止极端情况下流量超额引发欠费锁定。

### 2. 建议充值金额与控制台充值步骤

- **推荐充值金额**：
  - 个人日常 P2P 为主：存入 **¥20 ~ ¥50** 现金余额即可（在正常 P2P 直连为主的使用习惯下，足够支撑半年到一年以上；若下单页面提示需满足特定现金门槛则按页面提示充值）。
- **充值操作路径**：
  1. 登录阿里云控制台，点击右上角 **「费用」 / 「费用与成本」 -> 「账户总览」**；
  2. 在「现金余额」卡片点击 **「充值」**；
  3. 输入充值金额（如 `20` 或 `50`），选择支付宝或微信支付完成付款，通常**秒级到账**。

### 3. 强烈建议同时开启两道「费用安全锁」

充值完成后，花 1 分钟在控制台配置好以下两项提醒，彻底告别「忘记续费 / 异常跑流量破产」：

1. **开启账户余额预警（防欠费停机）**：
   - 路径：**费用与成本 -> 账户总览 -> 余额预警**；
   - 开启余额预警，将阈值设为 **¥10**（或根据自身习惯设置）；
   - 当账户现金低于 ¥10 时，阿里云会自动发送短信与邮件通知你，提前补几块钱即可。
2. **创建月度预算告警（防中继异常跑流量）**：
   - 路径：**费用与成本 -> 预算管理 -> 创建预算**；
   - 预算类型选「费用预算」，周期选 **「按月」**，覆盖全部云产品，月度预算金额设为 **¥10 ~ ¥20**；
   - 设置在达到预算 **50% / 80% / 100%** 时发送短信/站内信告警。这样即使某段时间宿舍网络变化导致一直走中继传输大文件，也能第一时间收到通知。
3. **日常查看流量与账单路径**：
   - 查看每小时/每日流量扣费明细：**费用与成本 -> 账单管理 -> 账单详情**；
   - 查看服务器实时公网出带宽曲线：进入 **ECS 实例详情 -> 监控** 标签页（轻量服务器在详情页 **监控** 面板查看流量包剩余与带宽曲线）。

### 4. 到期与续领提醒

- 再次确认控制台 **「费用与成本 -> 续费管理」** 中该服务器处于 **「手动续费 / 不自动续费」** 状态；
- 若需长期继续使用，在校期间满 1 年后记得回到 `https://university.aliyun.com` 查看学生身份复审与新一轮学生优惠；如果不续费原机器，记得在到期前备份 `server/.env` 与 `server/data/sync/`。

---

## 六、在 RemoteDesk 客户端接入自建节点

### 1. Windows 客户端快速登录（免手动填组网密钥）

在你的 **控制端电脑** 与 **被控端电脑**（如宿舍台式机、实验室主机、家里电脑）上分别安装最新版 RemoteDesk 并操作：

1. **打开「网络节点」并注册账号**：
   - 打开 RemoteDesk，进入左侧 **「网络节点」**；
   - 在 **同步服务器地址** 填入第四步开服卡片输出的地址：`https://<你的阿里云公网IP>:11020`；
   - 首次使用点击 **「注册账号」**，依次输入自定义用户名、密码以及开服卡片输出的 **注册邀请码（`SYNC_INVITE_CODE`）**；
   - 首次连接自签名 HTTPS 服务时，界面会提示校验 **TLS 证书指纹**（TOFU 信任机制），核对与部署卡片打印的指纹一致后确认信任即可。
2. **其他电脑直接登录**：
   - 在其他电脑打开 RemoteDesk，输入同一同步服务器地址并使用**同一账号密码登录**，即可自动获取专属的隔离 EasyTier 虚拟子网、密钥与唯一固定虚拟 IP（`10.126.126.2..254`），完全无需手动填写组网名称或密钥。
3. **启用后台守护服务与一键免密连接**：
   - 登录后客户端会自动在后台补齐 EasyTier 与 Sunshine；
   - 在 **「网络节点」** 或 **「本机被控」** 页面点击一次 **「启用后台守护服务」**（仅首次授权一次系统 UAC），之后 EasyTier 虚拟网卡、锁屏/开机未登录在线、零 PIN 自动配对均全自动完成；
   - 在被控电脑打开 **「本机被控 -> 允许本机被控」**（可选开启独立安全密码），随后在控制端左侧 **「我的设备」** 选中在线设备点击 **「发起高刷连接」** 即可流畅远控。

### 2. Ubuntu 22.04 / 24.04 与移动端扩展

这套自建节点支持跨平台统一接入同一个私有虚拟局域网：

- **Ubuntu 22.04 / 24.04 LTS 桌面 / 无头服务器**：
  - **推荐方案**：直接安装 RemoteDesk Linux `.deb` 安装包（支持桌面 GUI、无桌面 `remotedesk-agent` systemd 守护与 VA-API/CUDA 硬解），用同一账号密码登录即可与 Windows 双向互控，安装指南见 [Ubuntu 支持与使用指南](ubuntu-support-guide.md)。
  - **轻量手动组网**：若仅需把 Ubuntu 主机拉入虚拟局域网做 SSH 访问，可下载 [EasyTier Linux 发行包](https://github.com/EasyTier/EasyTier/releases)，使用开服卡片第 3 项输出的网络名称与密钥启动：
    ```bash
    sudo ./easytier-core -d \
      --network-name <开服卡片第3项的网络名称> \
      --network-secret <开服卡片第3项的网络密钥> \
      -p tcp://<你的阿里云公网IP>:11010
    ```
- **Android / iOS 手机与平板**：
  - 安装 EasyTier 官方移动端 App，新建网络并填入开服卡片第 3 项（或本账号对应的）**节点地址 / 网络名称 / 网络密钥**后开启组网开关；
  - 随后打开移动端 **Moonlight** App 添加被控电脑的 `10.126.126.x` 虚拟 IP，外出用 4G/5G 或咖啡厅 Wi-Fi 也能远程连接宿舍或家里电脑。

---

## 七、常见问题排查（FAQ）

### 1. 连接一直显示「中继 (Relay)」，无法变成「直连 (P2P)」怎么办？

这通常是因为通信双方至少有一端位于**严格对称型 NAT（Symmetric NAT）**环境（例如部分高校认证校园网、运营商 CGNAT 或手机热点）。可按顺序尝试：
1. **启用校园网 IPv6**：国内高校校园网普遍分配了公网 IPv6 地址。确保 Windows/Linux 网卡的 IPv6 已启用，EasyTier 会优先尝试 IPv6 直连，成功率远高于 IPv4 NAT 打洞；
2. **放行本机 Windows 防火墙**：首次运行 `easytier-core.exe` 时务必允许其访问专用与公用网络，不要拦截 UDP 出入站；
3. **家里路由器开启 UPnP / Full-Cone NAT**：家里路由器开启 UPnP 或 NAT1（全锥形 NAT）后，即使另一端位于校园网对称 NAT 下也通常可以打洞成功；
4. 如果两端均处于严格对称 NAT 且无 IPv6，走阿里云 **50~200 Mbps 私有中继** 属于正常兜底行为，依然可以流畅办公。

### 2. 校园网封锁 UDP 或 `11010` 端口，连不上阿里云节点怎么办？

1. 直接在 RemoteDesk **「网络节点」** 中把连接协议/节点地址从：
   `tcp://<你的阿里云公网IP>:11010`
   切换为 WebSocket 备用通道：
   `ws://<你的阿里云公网IP>:11011`
2. 如果所在网络极度严格、只允许常见 Web 端口出站，可编辑服务器上的 `server/.env`，将 `EASYTIER_WS_PORT` 修改为 `443` 或 `8443`（需同步在阿里云安全组/防火墙放行该 TCP 端口，并确认服务器上没有 Nginx 等程序占用该端口），然后重新执行 `bash server/deploy.sh --no-pull` 即可。

### 3. `curl -k https://<公网IP>:11020/api/v1/health` 超时或连不上同步服务器怎么办？

请按从内到外 4 层顺序快速定位：
1. **查容器是否在运行**：在服务器执行 `docker compose -f server/docker-compose.yml ps`，确保 `remotedesk-sync` 和 `remotedesk-easytier` 状态均为 `Up`；若重启报错，执行 `docker compose -f server/docker-compose.yml logs --tail=50` 查看原因；
2. **查本机是否通**：在服务器执行 `curl -k https://127.0.0.1:11020/api/v1/health`，本机不通说明容器端口映射或服务启动异常；
3. **查系统防火墙**：如 Ubuntu 开了 `ufw` 或 Alibaba Cloud Linux 开了 `firewalld`，确认已放行 `11020/tcp`、`11010/tcp`、`11010/udp`、`11011/tcp`；
4. **查阿里云安全组与 IP**：确认阿里云控制台已放行入方向端口（注意不要选错成「出方向」），且客户端输入的是 **公网 IP**（不是 `172.x.x.x` 私网 IP），协议前缀务必写 `https://` 而非 `http://`。

### 4. 公网开放端口会被扫描器蹭流量 / 盗刷阿里云费用吗？

本部署套件默认内置了**三层防盗刷保护**，开箱即生效：
- **邀请码注册隔离**：同步服务强制要求填写 `SYNC_INVITE_CODE` 才能注册账号，陌生人无法注册进入你的同步服务；
- **EasyTier 白名单隔离**：[`server/docker-compose.yml`](../server/docker-compose.yml) 强制启用了 `--relay-network-whitelist ${EASYTIER_NETWORK_PREFIX}-*`，阿里云节点**只允许为本服注册账号分配的私有网络提供中继转发**；叠加高强度随机网络密钥端到端加密认证，公网扫描器既无法加入你的组网，也无法借你的节点中继流量；
- **RustDesk 强制公钥鉴权**：若启用 `--with-rustdesk`，`hbbs` 与 `hbbr` 均带有 `-k _` 参数，强制验证服务器自动生成的 Ed25519 公钥（`server/data/rustdesk/id_ed25519.pub`），未配置正确公钥的任何陌生客户端都会被立即拒绝。

### 5. 国内阿里云服务器执行 `deploy.sh` 时拉取镜像超时怎么办？

国内部分地域直连 Docker Hub 会超时，请按[第四章第 3 步](#第-3-步配置-docker-国内镜像加速器强烈建议提前配置)配置 `/etc/docker/daemon.json` 镜像加速器并重启 Docker 后，重新执行 `bash server/deploy.sh` 即可。

### 6. 忘记邀请码、想更换邀请码或服务器更换了公网 IP 怎么办？

- **查看或修改邀请码**：在服务器执行 `cat server/.env` 查看 `SYNC_INVITE_CODE`；若想更换新邀请码，编辑 `server/.env` 修改 `SYNC_INVITE_CODE` 的值后执行 `bash server/deploy.sh --no-pull` 即可生效。
- **服务器更换了公网 IP**：
  1. 编辑 `server/.env`，将 `PUBLIC_HOST` 改为新的公网 IP；
  2. 删除旧的自签名证书，让脚本按新 IP 自动重签 SAN 证书：
     ```bash
     rm -f server/data/sync/tls.crt server/data/sync/tls.key
     bash server/deploy.sh --no-pull
     ```
  3. 在客户端重新连接新地址并确认新的证书指纹。

### 7. 开启 `--with-rustdesk` 后 RustDesk 客户端提示连不上或 Key 错误？

1. 检查阿里云安全组是否已同时放行 `21116` 的 **TCP 和 UDP**（仅放行 TCP 会导致心跳与打洞异常）；
2. 检查 `server/.env` 中的 `PUBLIC_HOST` 是否填入了阿里云**公网 IP**（切勿填 `172.x.x.x` 这类 ECS 内网 IP）；
3. 重新核对公钥内容（避免末尾多复制换行或空格）：
   ```bash
   cat server/data/rustdesk/id_ed25519.pub
   ```
