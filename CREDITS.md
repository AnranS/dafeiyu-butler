# 致谢与第三方许可

## UI Moments · 界面图鉴

- 仓库：https://github.com/guanmo-ai/ui-moments
- 作者：guanmo-ai（观默）
- 许可：MIT License，Copyright (c) 2026 guanmo-ai

大肥鱼管家的界面风格取自 UI Moments，包括单色墨水配色、近黑页面、`#111113` 卡片、
9% 白描边、卡片的“舞台 + 标题条”结构，以及缓动曲线 `cubic-bezier(.16,1,.3,1)`、
`cubic-bezier(.3,1.45,.5,1)` 和按压 / 回弹曲线。

下列控件按原作的尺寸、令牌和动效逻辑，用 SwiftUI 重新实现，没有使用原作的 HTML、JS 代码：

| 大肥鱼管家控件 | UI Moments 原作 |
| --- | --- |
| `MomentCard` / `studioCard` | 画廊卡片 `.ui-item` |
| `LeafTabs` | Leaf Tabs |
| `CategoryTabs` | 画廊分类标签 |
| `InkSwitch` / `InkToggleStyle` | Ink Switch |
| `HoldToConfirm` | Hold to Confirm |
| `BreathOrb` / `HeroScanButton` | Breath Orb |
| `TideProgress` | Tide Progress |
| `ProgressRing`、`CleanResultView` 的对勾 | Download Ring |
| `StudioButtonStyle` | `.pill` 按钮 |

MIT 许可全文：

```
MIT License

Copyright (c) 2026 guanmo-ai

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Geist / Geist Mono 字体

- 来源：https://github.com/vercel/geist-font（随 UI Moments 分发的拉丁子集可变字体）
- 许可：SIL Open Font License 1.1，Copyright 2024 The Geist Project Authors
- 文件：`Resources/Fonts/*.woff2`，许可证全文见 `Resources/Fonts/OFL-Geist.txt`、`OFL-GeistMono.txt`
  （构建脚本会把许可证和字体一起复制进 App 包）

## Mac Mouse Fix

- 仓库：https://github.com/noah-nuebling/mac-mouse-fix
- 作者：Noah Nuebling
- 许可：MMF License（Mac Mouse Fix 3 起的自定义许可）

大肥鱼管家的“鼠标增强”参考了 Mac Mouse Fix 的功能设计：平滑滚动与“模拟触控板”、按住修饰键横向 / 精确 / 快速滚动与缩放、
按键的单击 / 双击 / 长按 / 拖动 / 滚动触发、“切换桌面与调度中心”和“拖动滚动”两种拖动手势，以及导入它的设置文件。

**代码为独立实现，没有复制 Mac Mouse Fix 的源代码**（大肥鱼管家保持 MIT 许可）。参考的是公开的事实性信息：

- 各应用“后退 / 前进”的兼容方式（三指轻扫、鼠标侧键还是 ⌘[），来自 Mac Mouse Fix 的兼容性调查笔记 *Universal Back and Forward*；
- 合成缩放、轻扫、智能缩放手势用到的未公开 `CGEvent` 字段编号（最早由 Calftrail TouchSynthesis 等社区项目分析得出）；
- 系统快捷功能（Symbolic Hot Keys）的编号，以及“没有绑定按键时临时绑定到键盘上按不到的键再触发”的思路；
- 平滑滚动的调校参考值（每格像素数、动画时长、摩擦系数的大致范围）。

设置导入只读取 `~/Library/Application Support/com.nuebling.mac-mouse-fix/config.plist`，不修改 Mac Mouse Fix 的任何文件。

## MonitorControl

- 仓库：https://github.com/MonitorControl/MonitorControl
- 许可：MIT License

“显示器”模块通过 DDC/CI 调外接显示器亮度。DDC 报文格式（长度 / 操作码 / 校验的取值）、Apple 芯片上 IOAVService 的 I2C 收发时序，
以及“在 IORegistry 里把显示管线和它后面的外接 AV 服务配对、再用 IODisplayLocation 对应到显示器”的思路参考了 MonitorControl 的 Arm64DDC 实现；
大肥鱼管家的代码为独立编写（`Sources/PomeloCore/Display/`），并在本机两台显示器上实测验证。

## Tinycast

- 许可：AGPL-3.0

启动器的这些功能设计参考了 Tinycast：打开时自动切到英文输入法、记住“用什么输入找到了什么”并按会随时间减半的使用分排序、
快捷链接（网址模板里填入输入的内容）和结果最后的网页搜索、⌘K 操作面板里直接打字筛选、关掉后短时间内再打开保留上次的搜索、
退出 / 重新打开应用、音量 / 麦克风 / 媒体播放 / 显示桌面 / 退出所有应用等系统命令、搜索系统设置的面板。

**功能设计参考了 Tinycast（AGPL-3.0），代码为独立实现，没有使用它的代码**（大肥鱼管家保持 MIT 许可）。
排序规则、使用分的换算、网址识别等都按大肥鱼管家自己的需求设计（`Sources/PomeloCore/Launcher/`），并有单元测试。

## T3 Code 与 Orca

- T3 Code：https://github.com/pingdotgg/t3code（MIT License）
- Orca：https://github.com/stablyai/orca（MIT License）

下面这些功能参考了这两个项目的思路（ideas adapted from T3 Code and Orca），代码用 Swift 独立实现，没有使用它们的代码，界面里也不出现它们的名字和标志：

- 智能体状态提醒：用 Claude Code / Codex 自己的钩子（hooks）拿到会话状态，以及哪些钩子事件对应“进行中 / 在等你 / 做完了 / 出错了”（Orca）；
  同一个会话短时间内的通知冷却（Orca）；会话状态的优先级（等你批准 > 等你回答 > 进行中 > 出错了 > 做完了）和通知的规矩
  （启动时的旧事件不发、每次等待只提醒一次、“做完了”稍等再发）（T3 Code）
- 开发环境页的“编程智能体”：按可执行文件探测命令行工具版本并缓存的做法（T3 Code）
- “项目”页的 worktree 管理与清理、任务“交给 AI”：基准分支记在 `git config branch.<分支>.base`；合没合并按祖先、`rev-list --cherry-mark`、
  `merge-tree --write-tree` 三种方式判断；删分支时带上原来的提交号；估算腾出的空间时不算有别处硬链接的文件；
  `.worktreeinclude` 列出要复制进新 worktree 的被忽略文件；交给 agent 的工作项内容放进标明“不可信”的块里并限长
  （`Sources/PomeloCore/Dev/Worktrees.swift`、`Sources/PomeloCore/Tasks/AgentHandoff.swift`）
- “终端”页：每个 worktree / 任务有自己的终端、几个智能体的终端并排看、标着进行中 / 在等你 / 做完了、点一下跳过去（Orca）；
  终端模拟交给 tmux，大肥鱼管家只做管理（`Sources/PomeloCore/Terminals/`）

## 风扇控制：macos-smc-fan、Stats，以及 Fanito

风扇控制（`Sources/DafeiyuFanKit/`、`Sources/DafeiyuFanHelper/`、`Sources/Pomelo/Features/Fans/`）的代码是独立实现的。
写 SMC 的做法参考了下面两个 MIT 许可的项目整理的事实（键名、数据格式、各芯片切手动和交还的顺序），相关文件开头有注明：

- macos-smc-fan：https://github.com/agoodkind/macos-smc-fan（MIT License）
  —— Apple 芯片的模式键大小写（M5 `F%dmd`、M1–M4 `F%dMd`）运行时探测，`Ftst` 解锁（写 1、等 0.5 秒、每 0.1 秒重试、最多 10 秒），
  交还的顺序（每台模式 0、目标 0，最后 `Ftst` 0），`F%dTg` 回 0x87 时值其实已经生效，flt 是小端
- Stats：https://github.com/exelban/stats（MIT License）
  —— AppleSMC 用户客户端的调用方式和 80 字节参数结构，Intel 的 `F%dMd` + `FS! ` 强制位、fpe2 目标，
  CPU / GPU 温度传感器的键（Apple 芯片 `Tp*` / `Te*` / `Tg*`，Intel `TC*` / `TG*`）

功能和界面的设计（几种模式、曲线编辑、定时交还、“只写整数转速、读回核对、启动时读一次自己的签名、连接被拒时每次启动重新登记一次”这些经验）
参考了 Fanito（https://github.com/Seaony/Fanito）。Fanito 是 GPL-3.0 许可的，**大肥鱼管家没有使用它的任何代码和文字**，
只读了它公开的说明和经验总结，实现全部是自己写的。

macos-smc-fan 的 MIT 许可：

```
MIT License

Copyright (c) 2026 Alexander Goodkind <alex@goodkind.io>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Stats 的 MIT 许可：

```
MIT License

Copyright (c) 2019 Serhiy Mytrovtsiy

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 温度、风扇、电源监控和菜单栏面板：Fanito 与 Stats

- Fanito：https://github.com/Seaony/Fanito（GPL-3.0）
- Stats：https://github.com/exelban/stats（MIT License，许可全文见上一节）

系统监控里温度、风扇、电源这一块的一些想法参考了 Fanito（ideas inspired by Fanito, GPL-3.0; no code used）：一小时的温度曲线配一条风扇转速、
按转速快慢转的风扇图标、温度标题旁的降频状态、整机 / 适配器 / 电池的功率、按应用合计的 CPU 占用排行、连续一段时间超过上限才发的负载提醒、
菜单栏显示风扇转速；菜单栏面板的版式（一列到底、细线分段、左右两个风扇、六个系统小块、底部的运行时长和圆钮）也参考了它的下拉面板。
**没有使用 Fanito 的任何代码、文字、图片、图标或其他素材，也没有逐行翻译它的代码**，全部用 Swift 按大肥鱼管家自己的设计重新实现
（`Sources/Pomelo/Features/Monitor/`、`Sources/PomeloCore/System/`）；电源的流向图是我们自己的设计。大肥鱼管家保持 MIT 许可。

SSD 温度（`TH*`）、风扇目标转速（`F*Tg`）、整机功耗（`PSTR`）这些 SMC 键名参考了 Stats 整理的传感器键表（sensor keys from Stats, MIT），
读取代码为独立编写（`Sources/PomeloCore/System/Sensors.swift`）。

## 奶蛙形象

“奶蛙”形象主题的头像（`Resources/Widgets/naiwa-avatar.png`、`naiwa-laugh.png`、`naiwa-angry.png`）
取自网上流行的奶蛙表情包（奶龙的网友二创变体，没有统一的官方设定），抠掉背景、裁成头像后使用；
主题色的“愤怒红 / 平静蓝”借用了表情包里换皮奶蛙的“模式”梗；
配色（奶节黑、奶条黄、蛙眼绿、奶橙）参考了奶家人二创的“奶节生态”图标风格，没有使用其中的图片。

## 壁纸来源

壁纸页的图片都不随 App 分发，只在你打开壁纸页或开了自动换时从下面这些地方下载，版权归原作者：

- **二次元：Danbooru**（https://danbooru.donmai.us）：通过它的公开接口获取，只要全年龄（rating:g）的图，
  另外滤掉漫画、设定图和不适合放在桌面上的；版权归各画师（卡片上写着画师，出处链接指向 Danbooru 的原帖，原帖里有画师的原始出处），
  只供个人当壁纸用。Danbooru 由爱好者维护：同时最多 2 个连接、接口请求之间至少隔一秒。
- **必应每日一图**：最近两周通过必应首页的 `HPImageArchive` 接口获取；更早的图片清单来自 GitHub 上的
  [niumoo/bing-wallpaper](https://github.com/niumoo/bing-wallpaper)（Apache-2.0，经 jsDelivr 或 GitHub 读取，每天记下的必应每日一图列表），
  图片本身仍从必应下载。版权归各摄影师和图片社（每张图注明了作者）；必应注明这些图只能用作壁纸，大肥鱼管家只用标了可做壁纸的图，也只拿来设为桌面。
- **维基共享资源精选图片和每日图片**（https://commons.wikimedia.org/wiki/Commons:Featured_pictures 、
  https://commons.wikimedia.org/wiki/Commons:Picture_of_the_day）：通过 MediaWiki API 按精选图片的分类搜索获取，
  每张图的作者和许可证（CC BY、CC BY-SA、公有领域等）不同，卡片上显示作者和许可证，出处页有完整署名。
- 功能设计参考了 macOS 壁纸应用 Pap.er（悬停一键设为桌面、多显示器、定时换、隐藏刘海、保存原图），代码为独立编写，没有使用它的接口或图片。
