# Orca Dual Review · 双 AI 审查

在 Orca 输入框旁选择审查模式，让 Codex 和 Antigravity（反重力）协作，或各自出稿后交换意见。当前聊天里的助手负责核实结论并答复。

**macOS · Windows 公开测试 · Orca ≥ 1.4.300 · 中文界面 · MIT**

[Mac 稳定版 v1.2.6](https://github.com/an298510-cmd/orca-dual-review/releases/tag/v1.2.6) · [Windows 公测版 v1.3.0-beta.2](https://github.com/an298510-cmd/orca-dual-review/releases/tag/v1.3.0-beta.2) · [安装](#安装) · [权限与隐私](#权限与隐私)

![双审模式选择与交叉会审流程，使用虚构的订单重复提交案例](assets/overview.png)

## 先看流程，再选模式

在「双审」菜单中将鼠标停在任一模式上，约 0.2 秒后会出现流程预览。移开就收起。预览不会更改草稿、启动审查或使用模型额度。交叉会审中，蓝线表示 Codex 的稿件，青绿线表示反重力的稿件，沿箭头即可看到由谁复核。

| 模式 | 工作顺序 | 适合什么任务 | 额外模型调用 |
| --- | --- | --- | --- |
| 普通模式 | 仅当前助手 | 日常聊天，取消本轮审查 | 0 |
| 双人协作 | 当前助手完成任务，另一方检查结果 | 复查一份答案或改动 | 1 次 |
| 深度会审 | 另一方先分析，当前助手读完拟方案，另一方再复核 | 先识别风险，再检查执行结果 | 2 次 |
| 交叉会审 | 两边分别出稿，两份齐备后匿名交换互审，当前助手汇总 | 比较独立方案、寻找盲点 | 双方各 2 次 |

次数按一轮完整流程计算，不含当前聊天。两家模型分别使用你的登录信息及额度。插件本身免费。

## 后台模型设置（macOS）

从 **双审 → 模型设置** 打开面板。后台 Codex 默认请求 **Fast**，模型和推理强度默认跟随各自的命令行。主聊天沿用 Orca 输入框中的设置。

- **切换速度**。在 Codex 的「运行速度」选「普通」或「Fast」，点「保存」。无需先指定模型。「恢复默认」并保存会重新开启 Fast。
- **指定模型和推理强度**。首次选择时先点「刷新列表」，再分别选择 Codex 和反重力的模型及可用强度。部分模型只有固定档。刷新会调用本机 CLI 查询模型列表，可能联网，查询不附带聊天内容。
- **查看本轮选择**。新一轮开始时固定设置，中途修改从下一轮生效。双人协作和深度会审只启动另一方，交叉会审会把两边的选择分别用于初稿和互审。流程图和历史记录展示请求的设置，旧记录保留原样。

Fast 可能增加额度消耗。实际速度和可用档位由 CLI、模型和账号决定。若提示速度选项不可用，请改选「普通」并保存，或更新 CLI。

<details>
<summary>查看模式菜单和模型设置界面</summary>

<img src="assets/model-menu.png" alt="双审菜单右上角的模型设置入口" width="316"> <img src="assets/model-settings.png" alt="后台 Codex 默认开启 Fast，反重力单独设置" width="374">

</details>

## 安装

使用本机 Orca 桌面版，在同一系统用户下安装并登录 Codex CLI 和 [Antigravity CLI](https://antigravity.google/docs/cli/troubleshooting/)（`agy`）。仅安装网页或桌面聊天应用可能不够。

| 系统 | 启动条件 |
| --- | --- |
| Windows 测试版 | 建议使用已更新的 Windows 11 x64、.NET Framework 4.8、[Python 3.10 或更高版本](https://www.python.org/downloads/windows/) 和 PowerShell 7。Python 请选默认用户安装路径。首次启用使用系统自带 C# 编译器，无需 Visual Studio。 |
| macOS | 需要 Apple Command Line Tools、Swift 和系统 Python 3.9 或更新版本。缺少开发工具时可运行 `xcode-select --install`。首次启用在本机编译 Swift 界面。 |

**macOS** 请使用 [v1.2.6 稳定版](https://github.com/an298510-cmd/orca-dual-review/releases/tag/v1.2.6)。在已安装 Orca CLI 的终端运行以下命令。

```sh
orca plugin install an298510-cmd/orca-dual-review@v1.2.6
```

**Windows** 请使用 [v1.3.0-beta.2 公测版](https://github.com/an298510-cmd/orca-dual-review/releases/tag/v1.3.0-beta.2)。该版本保留原有命令行默认设置。

```sh
orca plugin install an298510-cmd/orca-dual-review@v1.3.0-beta.2
```

也可在对应的发布页下载 ZIP，解压后在 **Orca → 设置 → 插件 → 添加插件** 选择包含 `orca-plugin.json` 的文件夹。

启用前核对仓库与插件权限。首次安装会要求你批准本机代码执行。文件夹安装时发布者显示为 local。Mac 用户若看到「双审权限」，请在 **系统设置 → 隐私与安全性 → 辅助功能** 核对 Orca 授权。

### Windows 使用提示

1. 使用 **Windows 原生** 聊天和 CLI，先点击 Orca 聊天输入框。插件通过 UI Automation 查找编辑器、附件按钮和模型选择器。仅在能确认目标、工具栏留有空位时显示「双审」。目前不支持 WSL、SSH 会话或手机端。
2. 点击模式后，核对草稿开头是否出现相应的 PowerShell 命令标记。富文本、多行、含附件的草稿或无法安全写入的输入框需要手动操作。
3. **没看到按钮也能使用**。点底部「双审」→「选择模式」→ 点击要复制的模式。将标记粘贴到问题最前面，确保只有一个标记，再手动发送。手动模式下要取消，直接删除标记。只有点击明确标为复制的选项时才会写入剪贴板。
4. Windows 版通过 GitHub Windows 运行器完成离线检查，包含本机编译、模式识别、流程图、历史记录、启动器、管道和进程清理。仍需在真实 Windows Orca 聊天中验证不同版本的输入框定位和两家模型的在线调用。

Windows 会从已知本机位置查找 `codex.exe` 和 `agy.exe`，包括 Codex 官方用户安装目录、默认 npm 全局安装中的原生程序、`%LOCALAPPDATA%\agy\bin` 和 `%USERPROFILE%\.local\bin`。不执行项目路径或任意 PATH 上的脚本。Mac 支持 ChatGPT.app 或 Codex.app 内置的 Codex，以及 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 中权限合规的 CLI。

## 查看实时进度

打开本机 Codex 或反重力聊天，点击输入框旁的 **双审**。选好模式后，检查标记和问题，自己发送。第一次可以用不含私人信息的问题试试，例如「订单提交超时后用户再次点击，如何避免重复下单？请给出方案和一个反例。」

- 从 **双审 → 审查流程** 或底部状态栏打开进度。点图钉固定面板，点击节点展开详情。
- 交叉会审左列为 Codex，右列为反重力。上排是各自的初稿，下排是对另一份稿件的点评。每个阶段分别计时。
- 主助手运行命令后才有记录。只有确认该轮成功结束并找到复核后的最终答复才标为「已完成」。已复核不表示意见已被采纳。
- 面板可查看最近 15 轮，时间按北京时间显示。切出 Orca 后面板暂时隐藏。

## 权限与隐私

这是独立社区插件。Orca 的 `trusted-worker` 允许插件以当前系统用户权限在本机运行代码。请先审阅源码。插件不会修改 Orca 本体，也不会代按发送键。

| 阶段 | 会处理哪些数据 |
| --- | --- |
| 显示按钮 | 用 macOS 辅助功能或 Windows UI Automation 定位 Orca 的编辑器、模型和草稿标记。切换模式时核验当前草稿与目标输入框。 |
| 定位审查 | 只读查询 Orca 本地会话数据库，匹配当前已送达的带标记消息和对应轮次。显示历史记录时也会核对相应的旧轮次。 |
| 双人协作、深度会审 | 另一方收到本轮文字与主助手交付的精简材料。深度会审第一轮只收到本轮文字。 |
| 交叉会审 | 两边先分别收到相同的文字问题。双方初稿齐备后，各自的新进程收到原问题和对方的稿件，不带作者标签。正文中的信息仍可能识别作者。 |
| 模型设置（Mac） | 模型列表和选择保存在 `~/.local/share/orca-duo/` 下的 `model-catalog.json` 与 `model-settings.json`，不会修改全局 CLI 配置。 |
| 本地存储 | Windows 在 `%LOCALAPPDATA%\OrcaDualReview`，Mac 在 `~/.local/share/orca-duo/` 保存编译缓存、命令入口与审查记录。记录含时间、轮次定位信息、方案和复核结果。界面只列最近 15 轮，旧文件不会自动删除。 |

两家模型服务会处理发送的文本。插件不自动转发整段旧聊天、原始附件或工具日志。敏感字段检测可能漏报，**请勿提交凭据、个人隐私或未经许可的项目资料**。模型 CLI 在临时目录运行，限制工具使用并检查响应事件。它们仍会联网，可能读取自己的配置或保留会话。Windows 的工具禁用规则和进程清理不能保证操作系统级隔离，[反重力的终端沙盒](https://antigravity.google/docs/sandbox/?tab=cli) 还取决于系统版本和更新。复核意见基于提供的文字，实际执行与测试由主助手负责。

## 故障排查

| 现象 | 处理方法 |
| --- | --- |
| 看不到按钮 | 点击本机 Codex 或反重力输入框，展开聊天区。Mac 检查辅助功能权限。Windows 可用底部「双审」手动复制。 |
| 提示「双审环境」或「缺少 Python」 | Windows 检查 64 位 .NET Framework、Python 用户安装目录和安全软件提示。Mac 检查 `xcrun swiftc --version` 和 `/usr/bin/python3 --version`。再点状态栏重试。 |
| 没有进度 | 核对标记是否随文字发送，主助手是否允许运行本机命令。只选择模式或查看进度不会调用模型。 |
| 轮次无法确认 | Orca 更改会话表或输入框结构后可能不兼容。插件会停止处理，避免把错误轮次发给另一方。 |
| 超时或一方失败 | 每次模型调用通常限时 160 秒。Mac 上显式选择高或更高的推理强度时，该次调用限时 480 秒。检查 CLI 登录、版本和额度。不会自动重发同一轮，也不会把单方回答标为会审成功。 |

停用前请完成正在进行的审查并移除未发送草稿中的标记。然后在 Orca 设置中停用或卸载。卸载后本地工作目录仍保留，如需彻底清理，可先备份后移除上表中的双审目录。这不会清理模型服务自身的记录。

## 开发验证

以下检查使用离线测试数据，无需发送真实聊天。Windows 使用 `python` 代替 `python3`。

```sh
orca plugin validate .
orca plugin inspect .
orca plugin check .
orca plugin test .
python3 -IB -X utf8 tests/test_review.py
python3 -IB -X utf8 tests/test_cross.py
python3 -IB -X utf8 tests/test_engines.py
python3 -IB -X utf8 tests/test_model_settings.py
python3 -IB -X utf8 tests/test_pin_models.py
python3 -IB -X utf8 tests/test_win_engines.py
python3 -IB -X utf8 tests/test_progress.py
```

入口为 [worker.mjs](worker.mjs)。[runtime.mjs](runtime.mjs) 和 [windows.mjs](windows.mjs) 负责编译界面，Python 负责轮次校验和模型调用。[Windows 离线检查](.github/workflows/windows.yml) 还会编译并执行原生测试。仓库不含编译好的程序、模型凭据或真实聊天。欢迎在 [Issues](https://github.com/an298510-cmd/orca-dual-review/issues) 中提交已去敏的复现步骤。

[MIT License](LICENSE) · 非 Orca、OpenAI 或 Google 官方产品
