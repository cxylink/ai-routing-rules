# AI Routing Rules (`ai-routing-rules`)

[![Validate Rules](https://github.com/cxylink/ai-routing-rules/actions/workflows/validate-rules.yml/badge.svg)](https://github.com/cxylink/ai-routing-rules/actions/workflows/validate-rules.yml)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)
![Clients](https://img.shields.io/badge/Clients-Clash%20%7C%20Mihomo%20%7C%20Shadowrocket-0f766e.svg)
![Domains](https://img.shields.io/badge/Domains-76-informational.svg)

面向开发者与重度 AI 用户的开源分流规则集、出口连通性体检脚本与报错排查手册。  
Open-source AI domain routing rules, outbound exit health check scripts, and practical troubleshooting notes for developers and power users.

- 单一域名真源 `rules/ai-domains.txt` 自动生成 Mihomo / Clash Meta YAML 与 Shadowrocket / Surge / Quantumult X 通用列表
- 零第三方依赖构建校验器（仅 Python 3 标准库），严格杜绝重复、非法域名与父子域冲突
- 内置 macOS / Linux / Windows 一行命令出口体检脚本，快速定位地区限制、403/1020 与 Cloudflare 质询
- 附完整 [AI 账号注册、支付与网络分流排错手册](./docs/troubleshooting.md)

## 目录 | Table of Contents

- [1. 规则集概览 | Rule Set Overview](#1-规则集概览--rule-set-overview)
- [2. 一键接入 AI 分流规则 | Quick Start](#2-一键接入-ai-分流规则--quick-start)
- [3. AI 工具防风控与报错排查速查表 | Troubleshooting Cheat Sheet](#3-ai-工具防风控与报错排查速查表--troubleshooting-cheat-sheet)
- [4. 本地 AI 出口一键体检脚本 | Exit Health Check Scripts](#4-本地-ai-出口一键体检脚本--exit-health-check-scripts)
- [5. 本地构建与校验 | Local Build & Validation](#5-本地构建与校验--local-build--validation)
- [6. 参与贡献 | Contributing](#6-参与贡献--contributing)
- [7. 实测稳定环境参考 | Reference Environment](#7-实测稳定环境参考--reference-environment)

---

## 1. 规则集概览 | Rule Set Overview

所有规则由 `rules/ai-domains.txt` 统一维护，经 `scripts/build_and_validate_rules.py` 排序、去重、重叠检测后生成两个标准产物：

| 文件 | 格式 | 适用客户端 |
| --- | --- | --- |
| `rules/ai-domains.txt` | 分类纯文本单一真源 | 人工审阅与 PR 变更 |
| `rules/ai-services.yaml` | `classical` payload (`DOMAIN-SUFFIX`) | Mihomo / Clash Meta / Clash Verge Rev |
| `rules/ai-services.list` | 通用 `DOMAIN-SUFFIX` 列表 | Shadowrocket / Surge / Quantumult X |

当前收录 **76** 条纯净公开域名，按 5 大类别维护：

| 类别 | 数量 | 代表域名 |
| --- | ---: | --- |
| OpenAI / ChatGPT | 8 | `openai.com`, `chatgpt.com`, `oaistatic.com`, `oaiusercontent.com`, `sora.com` |
| Anthropic / Claude | 5 | `anthropic.com`, `claude.ai`, `claude.com`, `claudeusercontent.com`, `clau.de` |
| Google Gemini / AI Studio | 21 | `gemini.google.com`, `aistudio.google.com`, `generativelanguage.googleapis.com`, `notebooklm.google.com` |
| Cursor / Codex / AI Coding | 20 | `cursor.com`, `cursor.sh`, `cursorapi.com`, `windsurf.com`, `githubcopilot.com`, `openrouter.ai` |
| Perplexity / xAI / Grok & Frontier AI | 22 | `perplexity.ai`, `grok.com`, `x.ai`, `huggingface.co`, `mistral.ai`, `midjourney.com` |

> 设计原则：不收录泛用 CDN 或大型基础域名（如 `googleapis.com`、`cloudflare.com`、`github.com`），避免误伤常规开发流量。

---

## 2. 一键接入 AI 分流规则 | Quick Start

推库或 Fork 后，请将以下配置中的 `cxylink` 替换为对应 GitHub 用户名或组织名。

### 2.1 Mihomo / Clash Meta (`rule-providers`)

将以下片段合并到现有配置中，并把策略组 `AI-Services` 指向地区受支持且出口稳定的节点：

```yaml
proxy-groups:
  - name: AI-Services
    type: select
    proxies:
      - US-Node
      - UK-Node
      - SG-Node
      - JP-Node

rule-providers:
  ai-services:
    type: http
    behavior: classical
    format: yaml
    url: https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/rules/ai-services.yaml
    path: ./ruleset/ai-services.yaml
    interval: 86400

rules:
  - RULE-SET,ai-services,AI-Services
```

接入提示：
- 将 `RULE-SET,ai-services,AI-Services` 放在宽泛的 `GEOSITE` 或 `GEOIP` 兜底规则之前。
- 避免将 AI 策略组设置为按延迟自动切换的 `url-test`，防止会话期间频繁更换出口 IP 触发风控。
- 对 `api.openai.com`、`claude.ai` 与 `cursor.sh` 建议开启 Fake-IP 或确保远端解析，防止 DNS 与实际出口地区不一致。

### 2.2 Shadowrocket / Surge / Quantumult X

**Shadowrocket (`[Rule]`)**

```ini
[Rule]
RULE-SET,https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/rules/ai-services.list,AI-Services
```

**Surge (`[Rule]`)**

```ini
[Rule]
RULE-SET,https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/rules/ai-services.list,AI-Services,update-interval=86400
```

**Quantumult X (`[filter_remote]`)**

```ini
[filter_remote]
https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/rules/ai-services.list, tag=AI-Services, force-policy=AI-Services, update-interval=86400, opt-parser=true, enabled=true
```

---

## 3. AI 工具防风控与报错排查速查表 | Troubleshooting Cheat Sheet

以下汇总高频报错的定位入口与实操处理顺序。深入步骤见 [docs/troubleshooting.md](./docs/troubleshooting.md)。

| 平台 | 高频报错 / 现象 | 常见根因 | 实操解决步骤 |
| --- | --- | --- | --- |
| ChatGPT / OpenAI | `unsupported_country` / `403` | 出口 IP 落在未支持地区、WebSocket 或 DNS 走错分流 | 用体检脚本确认 `chatgpt.com/cdn-cgi/trace` 与 `api.openai.com` 均在受支持地区；清除站点 Cookie 后固定同一节点重登 |
| ChatGPT / OpenAI | Cloudflare 无限验证 / `1020` | 出口 IP 信誉偏低、IPv4/IPv6 出口不一致、浏览器插件篡改指纹 | 关闭浏览器多余脚本并切至无痕窗口测试；关闭本地 IPv6 泄漏或切到信誉更干净的地区出口 |
| ChatGPT / OpenAI | 订阅绑卡被拒 (`card_declined`) | 发卡行地区、账单地址与出口 IP 跨区，或高风险虚拟卡段 | 网页端失败时改用 iOS 美区 Apple ID + 官方礼品卡充值内购，降低跨境卡风控拒付率 |
| Claude / Anthropic | 登录后秒封 / `App unavailable` | 注册与日常使用出口地区频繁跳变、数据中心 IP 集中度过高 | 固定单一受支持地区（美/英/日/新等）出口；关闭多端同时异地切换；核对 `claude.ai/cdn-cgi/trace` 地区稳定 |
| Claude / Anthropic | 绑卡失败 / 需二次验证 | 账单国家与登录出口国家不匹配 | 尽量保持账号国家、网络出口与支付方式一致；或通过官方支持地区的 iOS 内购渠道订阅 |
| Gemini / Google AI | `not supported in your country` / `FAILED_PRECONDITION` | Google 账号归属地、Play 地区与当前出口地区冲突 | 先核对 Google 账号关联地区与 `gemini.google.com` 实际出口；API 调用须确保 `generativelanguage.googleapis.com` 命中相同策略组 |
| Cursor / Codex / Windsurf | 请求超时、鉴权失败或补全断流 | 桌面端/CLI 未接管系统代理，或终端环境变量未设置 | 启用 TUN 模式接管子进程流量，或在终端显式设置 `HTTPS_PROXY`；确认 `cursor.com`、`cursor.sh`、`cursorapi.com` 同组 |
| Perplexity | 频繁人机验证 / `403` | 共享出口短时间请求密度过高，触发 Cloudflare 质询 | 切换至更安静的出口节点并保留会话 Cookie；避免同一出口并发运行批量爬虫脚本 |
| Grok (xAI) | 无法加载或地区不可用 | `grok.com` / `x.ai` 未覆盖同一出口，或登录态 Cookie 与出口地区冲突 | 确认 `grok.com` 与 `x.ai` 命中同一 AI 策略组；清除对应站点缓存后重新登录 |

---

## 4. 本地 AI 出口一键体检脚本 | Exit Health Check Scripts

脚本仅依赖系统自带工具（`curl` 或 PowerShell），检测当前出口 IP、国家、Cloudflare POP、ASN，以及 Cloudflare / OpenAI / ChatGPT / Claude / Anthropic / Gemini / Cursor / Perplexity / Grok 的连通状态与地区信号。

### 4.1 macOS / Linux

```bash
curl -fsSL https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/scripts/check-ai-exit.sh | bash
```

指定本地代理与超时时间（示例端口）：

```bash
curl -fsSL https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/scripts/check-ai-exit.sh | bash -s -- --proxy http://127.0.0.1:7890 --timeout 10
```

### 4.2 Windows (PowerShell 5.1 / 7+)

```powershell
irm https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/scripts/check-ai-exit.ps1 | iex
```

若需指定本地代理参数，建议先下载后执行：

```powershell
Invoke-WebRequest -UseBasicParsing https://raw.githubusercontent.com/cxylink/ai-routing-rules/main/scripts/check-ai-exit.ps1 -OutFile check-ai-exit.ps1
.\check-ai-exit.ps1 -Proxy http://127.0.0.1:7890 -TimeoutSec 10
```

### 4.3 脱敏输出示例

```text
AI Exit Health Check
Proxy   : http://127.0.0.1:7890
Timeout : 8s per endpoint
Time    : 2026-12-28 15:00:00 UTC

Outbound Summary
  Exit IP : <EXIT_IP>
  Country : US (ipinfo: US, city: <CITY>)
  CF POP  : <POP> (warp: off)
  ASN/Org : <ASN_ORG>

Service            Endpoint                               HTTP  Latency  Status             Detail
------------------------------------------------------------------------------------------------------------
Cloudflare Edge    www.cloudflare.com/cdn-cgi/trace       200   182ms    OK                 loc=US colo=<POP>
OpenAI API         api.openai.com/v1/models               401   241ms    OK (API Reachable) auth/method required as expected
ChatGPT Web        chatgpt.com/                           200   315ms    OK                 loc=US
Claude Web         claude.ai/                             200   294ms    OK                 loc=US
Anthropic API      api.anthropic.com/v1/messages          405   228ms    OK (API Reachable) auth/method required as expected
Google Gemini      gemini.google.com/                     200   360ms    OK                 reachable
Gemini API         generativelanguage.googleapis.com/     404   205ms    OK (API Reachable) root endpoint responded
Cursor             api2.cursor.sh/                        404   219ms    OK (Reachable)     edge responded
Perplexity         www.perplexity.ai/                     200   332ms    OK                 reachable
xAI Grok           grok.com/                              200   308ms    OK                 reachable

Summary: 10 OK, 0 Warning, 0 Blocked/Unreachable
```

> 说明：未登录态 HTTP 探测仅能识别网络连通、Cloudflare 质询与显式地区限制；实际对话与订阅行为仍建议在登录态复核。

---

## 5. 本地构建与校验 | Local Build & Validation

仓库仅依赖 Python 3 标准库，无需安装第三方包（若本地已安装 `PyYAML`，脚本会自动附加 `yaml.safe_load()` 校验）：

```bash
# 重新生成 rules/ai-services.yaml 与 rules/ai-services.list
python3 scripts/build_and_validate_rules.py

# 校验排序、无重复、无父子域冲突、LF 换行及产物同步（CI 使用）
python3 scripts/build_and_validate_rules.py --check

# 运行规则构建器单元测试
python3 -m unittest discover -s tests -v

# Shell 语法检查
bash -n scripts/check-ai-exit.sh
```

仓库内置 `.github/workflows/validate-rules.yml`，会在 Push、PR 与每日定时任务中自动运行校验与单测（只读检查，不生成多余提交）。

---

## 6. 参与贡献 | Contributing

1. 仅编辑单一真源 `rules/ai-domains.txt`（保持小写、无通配符、无重复、不添加宽泛主域）。
2. 运行 `python3 scripts/build_and_validate_rules.py` 更新生成的 `.yaml` 与 `.list` 文件。
3. 运行 `python3 -m unittest discover -s tests -v` 确认校验通过。
4. 提交 PR 并简述新增或移除域名的官方依据。

---

## 7. 实测稳定环境参考 | Reference Environment

如果希望省去反复筛选出口地区与排查规则的维护时间，可以参考我们日常测试这套规则与脚本时使用的 **橙星云（[https://cxylink.com](https://cxylink.com)）**：提供极简设计的桌面端与移动端客户端，以及美英住宅与日、新、美、德等优化线路，适合长期固定单一地区使用主流 AI 工具与开发辅助服务。

<!-- 截图展示位：放入 docs/assets/windows-client-v0.4.84.png 后取消下方注释即可显示 -->
<!-- ![橙星云 Windows v0.4.84 客户端界面预览](./docs/assets/windows-client-v0.4.84.png) -->

- 官方网站：[https://cxylink.com](https://cxylink.com)
- 官方频道：[https://t.me/cxaiulove](https://t.me/cxaiulove)
- 官方小助手：[https://t.me/cxyvpn_bot](https://t.me/cxyvpn_bot)（`@cxyvpn`）

## License

[MIT](./LICENSE)
