# Antigravity Desktop Buddy · 通用多模型桌面伴侣

> 零内置大模型 · 自动扫描适配任意已接入 MCP · Windows 透明多角色桌宠插件

一款为 **Antigravity** 打造的轻量级多模型可视化桌面伴侣插件。插件本身**不内置任何第三方大模型接口或 API Key**，打开 Antigravity 时自动扫描用户已接入的所有大模型 MCP，为每个模型动态创建独立的透明悬浮桌宠，实时展示**空闲睡眠、工作狂敲键盘/握笔狂写、彩色纸飞机多模型协作、悬停中文遥测、点击切换模型、近距离歪头贴贴与拖拽文件喂食**。

<details>
<summary>🎬 <b>点击展开观看：30 秒 1080P 全功能演示视频（含轻音乐 BGM）</b></summary>

<br/>

👉 [点击直接查看 / 下载演示视频 (`桌面伴侣-功能演示视频.mp4`)](./桌面伴侣-功能演示视频.mp4)

> 视频涵盖：自动扫描与星光蹦出出场 · 自由拖拽与歪头贴贴 · 点击切换模型 · 悬停中文遥测 · 敲键盘/写字工作态与纸飞机多模型协作 · 拖拽文件吃纸/吃米饭喂食。

</details>

---

## ✨ 核心特性

- **🔍 零内置大模型 & 自动热扫描**
  - 自动读取 `~/.gemini/config/mcp_config.json`，智能过滤非大模型工具，按用户实际接入的模型数量动态渲染（支持无限个模型热增减）。
- **🌟 依次「星光蹦出」出场 & 柔和退场**
  - 随 Antigravity 启动自动唤醒，主形象带头、其余间隔 `0.15s` 依次展开双层品牌色星光圆环弹性出场；关闭 Antigravity 时所有形象优雅缩小淡出，后台零残留。
- **💤 真实空闲睡眠 vs 💻 工作态动效**
  - **空闲态**：趴在云朵枕头上呼吸睡眠，飘动 `z / Z` 与呼吸泡泡；
  - **工作态**：主形象身前亮起发光机械键盘双爪狂敲；外部模型身前铺开笔记本握笔低头狂写。
- **✈️ N 对 N 彩色纸飞机实时协作**
  - 通过 Hook 自动监听跨模型调度，触发带抛物线虚线尾迹、机头转向与落点星光爆裂的点击穿透纸飞机，直观呈现多模型任务派发与回传。
- **🎛️ 点击切换调用模型 & 悬停中文遥测**
  - 点击形象弹出 Antigravity 同款暗黑选择器一键切换外部模型；
  - 悬停查看上下文窗口、缓存命中率、实时账户余额（如 DeepSeek）及本地 7日/5小时滚动配额分布（0 额外 Token 消耗）。
- **🧲 自由独立拖拽 & 防重叠近距离贴贴**
  - 每个形象独立拖拽并记忆绝对屏幕坐标，不随客户端窗口拖动乱跑；靠近到一定距离自动肩并肩防重叠，并触发歪头贴贴、冒爱心与 `♪ → ♫` 呼应。
- **📄🍚 拖拽文件喂食**
  - 拖给 **Antigravity 主形象**：触发吃纸动画并将文件自动贴入对话框；
  - 拖给 **任意 OpenAI 兼容外部模型**：触发吃米饭动画并弹出暗黑可滚动中文总结卡片。
- **🎨 高度可定制形象**
  - 默认自带内置纯矢量品牌形象，也支持在 [`avatars/`](./avatars/README.md) 放入透明 PNG 一键替换定制立绘。

---

## 🚀 快速安装（Windows 10 / 11）

### 前置条件
- Windows 10 / 11（内置 PowerShell 5.1 与 WPF）
- 已安装 Python 3.8+（或使用 Antigravity 内置运行时）
- 已安装 Antigravity 客户端

### 一键安装步骤
1. 下载或克隆本仓库到本地任意固定目录（安装后请勿随意移动该目录）。
2. 在项目根目录打开 PowerShell，执行：
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```
3. 脚本会自动备份并无损注册到 `~/.gemini/config/mcp_config.json` 与 `~/.gemini/config/hooks.json`。
4. **重启 Antigravity 客户端**，桌面伴侣即会随软件自动星光出场！

### 一键卸载
```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

---

## 📁 目录结构

```text
桌面伴侣/
├── install.ps1                 # 一键自动安装脚本
├── uninstall.ps1               # 一键干净卸载脚本
├── core/
│   ├── host.py                 # 零大模型生命周期宿主 MCP（desktop-buddy）
│   ├── scanner.py              # 自动扫描 mcp_config.json 与实时余额刷新
│   └── analyze-file.py         # 通用外部模型文件总结器
├── hooks/
│   └── buddy-hook.py           # Antigravity 状态同步与纸飞机触发钩子
├── overlay/
│   └── buddy-overlay.ps1       # 动态 N 角色透明 WPF 渲染引擎
├── config/
│   ├── provider-registry.json  # 大模型品牌识别与过滤规则
│   └── quota-config.json       # 本地 7日/5小时滚动配额参考上限
├── avatars/                    # 自定义透明 PNG 立绘目录（见 avatars/README.md）
├── scripts/
│   └── render_demo_video.py    # 1080P 功能演示视频生成脚本
├── LICENSE                     # MIT 开源协议
└── README.md
```

---

## 📄 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
