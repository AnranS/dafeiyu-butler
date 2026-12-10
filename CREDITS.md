# 致谢与第三方许可

## UI Moments · 界面图鉴

- 仓库：https://github.com/guanmo-ai/ui-moments
- 作者：guanmo-ai（观默）
- 许可：MIT License，Copyright (c) 2026 guanmo-ai

Pomelo 的界面风格取自 UI Moments，包括单色墨水配色、近黑页面、`#111113` 卡片、
9% 白描边、卡片的“舞台 + 标题条”结构，以及缓动曲线 `cubic-bezier(.16,1,.3,1)`、
`cubic-bezier(.3,1.45,.5,1)` 和按压 / 回弹曲线。

下列控件按原作的尺寸、令牌和动效逻辑，用 SwiftUI 重新实现，没有使用原作的 HTML、JS 代码：

| Pomelo 控件 | UI Moments 原作 |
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
