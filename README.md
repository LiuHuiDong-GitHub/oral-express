# 口语直通车 · iPhone / iPad 原生版（SwiftUI）

CET-4 英语口语 / 听力训练 App，原生 SwiftUI 实现，替代早期的 WKWebView 版本。
本仓库只保留原生工程，webview 旧代码已移除。

## 目录结构

```
oral-express/
├── data/                          # 题库源文件（不入库，约 60MB）
│   ├── sentences.json             # 口语 20000 句
│   └── listening.json             # 听力 12000 句
├── config.local.json              # 豆包/DeepSeek/Supabase 密钥（不入库）
├── mobile/
│   ├── build-native-swiftui.js    # 构建脚本：注入 Key、同步题库、生成图标与 Xcode 工程
│   └── native-swiftui/            # 原生工程
│       ├── OralExpress.xcodeproj
│       ├── Info.plist
│       ├── tools/icon-gen.swift   # App 图标生成
│       └── Sources/OralExpress/
│           ├── AppModel*.swift    # 状态机、判题、复习调度、云同步
│           ├── Models/            # User / Sentence / Merge
│           ├── Storage/           # 本地 state.json + 题库加载
│           ├── Network/           # 豆包 TTS/ASR、DeepSeek 判题、Supabase
│           └── UI/                # ContentView / Drawer / Setup / 麦克风 / 遮罩
└── backups/                       # 历史数据快照（不入库）
```

## 构建

```bash
# 1. 准备密钥
cp config.local.example.json config.local.json   # 填入 doubao / deepseek / supabase

# 2. 同步资源并生成工程
npm run build:ios

# 3. 打开工程
open mobile/native-swiftui/OralExpress.xcodeproj
```

命令行编译：

```bash
cd mobile/native-swiftui
xcodebuild -project OralExpress.xcodeproj -scheme OralExpressApp \
  -configuration Debug -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' build
```

## 云同步

进度按用户名存于 Supabase `public.progress`（`user_name` 主键 + `state` jsonb）。

- 启动后自动拉取当前用户云端进度并合并（只在云端有更多进度时才落盘，绝不上传空进度覆盖云端）。
- 新建同名用户时会主动认领云端旧进度。
- 抽屉底部「云同步已开启」可点击手动同步（拉取 + 推送）。

## 调试入口（仅 Debug）

| 环境变量 | 作用 |
| --- | --- |
| `OE_FORCE_LISTEN=1` | 跳过 20000 句口语进度，直接进入听力阶段 |
| `OE_FAKE_FEEDBACK=1` | 预填一段纠错反馈，便于检查反馈区布局 |
| `OE_SHOW_DRAWER=1` | 启动即打开抽屉，便于检查抽屉布局 |

```bash
SIMCTL_CHILD_OE_FORCE_LISTEN=1 xcrun simctl launch booted com.oralexpress.native
```

App 内也可以从抽屉点「下一阶段（🎧 听力练习）」进入听力练习做真机调试。

## 练习规则

- **口语**：看中文说英文。练习前**不显示英文原句、也没有遮罩**，答完才揭示原句与纠正。
- **听力**：只听音频复述。练习前中英文都不显示；按 `En/中` 角标轮换复述语言，右下角按钮复播。
- 错句当场练到通过，次日进入 24 小时复习队列，全部练完后再过一遍错题。
