# AI 账号注册、支付风控与网络分流深度排错手册

本文档是 [README.md](../README.md) 速查表的进阶补充，面向开发者与重度 AI 用户，按「由底层网络到账号与支付」的顺序拆解常见故障。

---

## 一、四层排错定位顺序

遇到 AI 服务报错时，按以下顺序逐层排查，通常 3 分钟内即可定位根因：

1. **规则命中层**：目标域名与子域名（尤其是 API、静态资源与登录域名）是否都走到了同一个 AI 策略组。
2. **协议泄漏层**：是否存在 DNS 分流不一致、IPv6 直连绕过、WebRTC 暴露本地地址，或 QUIC (UDP 443) 丢包导致回退异常。
3. **出口信誉层**：当前出口 IP 的地理定位、Cloudflare `loc`、IP 类型与风控评分是否满足目标平台要求。
4. **账号与支付层**：浏览器历史 Cookie、账号注册地、发卡行国家、账单地址与当前登录出口是否互相冲突。

建议在排查前先运行本仓库的出口体检脚本留存基线：

```bash
bash scripts/check-ai-exit.sh --proxy http://127.0.0.1:7890
```

```powershell
.\scripts\check-ai-exit.ps1 -Proxy http://127.0.0.1:7890
```

---

## 二、客户端网络与开发工具配置

### 2.1 Fake-IP 与 DNS 解析一致性

- **现象**：网页端正常打开，但接口报 `unsupported_country` 或首屏加载极慢。
- **原因**：客户端在本地直接用国内 DNS 解析 AI 域名，返回的边缘节点与实际代理出口地区错位。
- **处理**：
  - Mihomo / Clash Meta 推荐使用 `enhanced-mode: fake-ip`，或确保 `nameserver-policy` 中 AI 域名交由远端 DNS 解析。
  - 将 `RULE-SET,ai-services,AI-Services` 置于 `GEOIP` / `GEOSITE` 宽泛规则之上，避免被其它分类规则截胡。

### 2.2 IPv6 与 QUIC (HTTP/3)

- **IPv6 旁路**：本地宽带分配公网 IPv6 时，部分系统会优先走 IPv6 直连访问 Google 或 Cloudflare，导致明明开了代理仍返回本地地区。排查时可先在客户端或网卡临时关闭 IPv6 复测。
- **QUIC 抖动**：某些网络对 UDP 443 限制较严，浏览器尝试 HTTP/3 时会出现间歇性卡死或断流。排查时可在浏览器设置中暂时禁用 QUIC，或核对客户端规则是否正常接管 UDP 443。

### 2.3 WebRTC 与浏览器会话隔离

- 长时间登录多个 AI 账号或切换不同地区出口后，旧 Cookie / IndexedDB 中残留的区域标记可能继续触发拒绝页面。
- 复测步骤：使用无痕窗口打开目标站点 -> 登录前先访问 `https://chatgpt.com/cdn-cgi/trace` 或 `https://claude.ai/cdn-cgi/trace` 核对 `loc=` -> 确认一致后再登录。

### 2.4 开发工具（Cursor / Codex / Claude Code / Windsurf）

桌面 IDE 与命令行 Agent 经常不读取系统 HTTP 代理，或者只让主界面走了代理而子进程直连：

- **方案 A（推荐）**：在桌面客户端开启 TUN 虚拟网卡模式，统一接管编辑器、语言服务器与终端子进程流量。
- **方案 B（终端显式代理）**：按当前终端环境临时注入代理变量（示例端口按实际客户端调整）：

```bash
# macOS / Linux (Bash / Zsh)
export HTTPS_PROXY=http://127.0.0.1:7890
export HTTP_PROXY=http://127.0.0.1:7890
export NO_PROXY=localhost,127.0.0.1
```

```powershell
# Windows PowerShell
$env:HTTPS_PROXY = "http://127.0.0.1:7890"
$env:HTTP_PROXY  = "http://127.0.0.1:7890"
$env:NO_PROXY    = "localhost,127.0.0.1"
```

- **排查要点**：若编辑器登录正常但流式对话中断，确认 `cursor.com`、`cursor.sh`、`cursorapi.com`、`openai.com`、`anthropic.com`、`openrouter.ai` 均命中同一稳定出口，且没有触发 `url-test` 自动跳线。

---

## 三、分平台深度排查

### 3.1 OpenAI / ChatGPT

- **`unsupported_country`**：检查 `chatgpt.com/cdn-cgi/trace` 与 `api.openai.com/v1/models` 的出口是否一致；部分机房 IP 段虽显示支持国家，但可能被 OpenAI 标记为不支持区域。
- **Cloudflare 无限验证 / Error 1020**：常见于同一出口短时间高频触发人机验证，或系统时间偏差过大。先校准系统时钟（误差建议 < 30 秒），禁用干扰请求头的扩展，必要时切换更干净的住宅或低拥挤出口。
- **API 报 403 / 401**：无 Key 探测返回 `401` 表示网络层已经顺利到达 OpenAI API；若带正确 Key 仍返回 `403`，重点核对响应体是否含 `unsupported_country_code`。

### 3.2 Anthropic / Claude

- **风控敏感度较高**：Claude 对出口地区频繁变化、短时间多地登录以及高密度数据中心 IP 更为敏感。
- **实用习惯**：
  - 选定一个受支持地区（如美、英、日、新）后尽量长期固定，不在一次会话中途切国家。
  - 注册时使用的邮箱、手机号所在区与出口地区尽量保持合理逻辑。
  - 避免多个设备在同一分钟内通过不同国家 IP 访问同一个账号。

### 3.3 Google Gemini / AI Studio

- **三重地区校验**：Google 会综合参考账号关联国家、Play/付款资料地区以及当前请求出口 IP。
- **常见误区**：只让 `gemini.google.com` 走了代理，但漏掉了 `generativelanguage.googleapis.com`、`aistudio.google.com` 或 `alkalimakersuite-pa.clients6.google.com`。本仓库 `rules/ai-domains.txt` 已覆盖主要端点，直接引入整组即可。
- **API `FAILED_PRECONDITION`**：说明 Google 判定请求来源位置不受支持，需核对调用脚本或服务器是否走到了对应出口。

### 3.4 Perplexity 与 Grok (xAI)

- **Perplexity**：频繁出现 Cloudflare 质询时，先减少同一出口下的并发自动化请求，保持常规浏览器指纹与 Cookie。
- **Grok**：将 `grok.com` 与 `x.ai` 归入同一 AI 策略组；若网页一直转圈，检查是否开启了过度激进的广告拦截器阻断前端脚本。

---

## 四、订阅绑卡失败与 iOS 礼品卡内购稳妥方案

海外 AI 平台多采用 Stripe 或同类风控严格的收单通道，跨境信用卡常见拒付原因包括：

- 发卡行国家、账单地址国家与当前出口 IP 所在国家不一致。
- 使用被大量重复注册或风控标记的预付卡/虚拟卡段。
- 短时间内连续重试多次触发临时冷却（通常建议间隔 24 小时后再试）。

### 稳妥替代方案：美区 Apple ID + 官方礼品卡内购

如果网页端多次拒付，iOS 官方应用内购通常是兼容性更高的路径：

1. 准备一个已完成邮箱与安全校验的美区 Apple ID，并仅在 App Store 中切换登录该账号。
2. 通过 Apple 官网或正规授权渠道购买美区 Apple Gift Card（礼品卡），将余额充值至该美区 Apple ID。
3. 在 App Store 下载目标平台的官方 iOS 客户端（如 ChatGPT、Claude 等），登录自己的 AI 账号。
4. 在 App 内发起订阅，优先使用 Apple ID 余额完成扣款与续费管理。
5. 订阅金额请提前留出所在州可能产生的消费税余量；不要频繁在网页端与移动端重复提交订单。

---

## 五、复核闭环清单

完成调整后，按以下 4 项做最终复核：

- [ ] 体检脚本输出 `loc` 与所选策略组地区一致，无显式 `Blocked (Region)`。
- [ ] `OpenAI API`、`Anthropic API`、`Gemini API` 均能直达 API 边界（返回 `400/401/404/405` 属正常未鉴权可达）。
- [ ] 无痕窗口打开目标站点，可正常加载登录页且无无限验证循环。
- [ ] 确认策略组为手动固定节点，而非频繁漂移的自动测速切换模式。
