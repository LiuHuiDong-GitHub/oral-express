# oral-express
口语直通车。一款让人连续练习15天可以流畅说英语口语、面试、雅思7.5口语的AI口语软件，神经网络设计模式分布大脑知识。让人脑高效、全面速会英语

## 原生版（iPhone / iPad · SwiftUI）

CET-4 英语口语 / 听力训练 App，原生 SwiftUI 实现，替代早期的 WKWebView 版本
本仓库只保留原生工程，webview 旧代码已移除

## 目录结构

```
oral-express/
├── data/                          # 题库源文件（不入库，约 60MB）
│   ├── sentences.json             # 口语 15000 句
│   └── listening.json             # 听力 10000 句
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

进度按用户名存于 Supabase `public.progress`（`user_name` 主键 + `state` jsonb）

- **退出即提交**：练习进度先暂存在 App 目录（`state.json` + `cloud-sync.json` 脏标记），App 进入 `.inactive/.background`（用户退出软件）时自动把暂存进度提交到云端
- **打开即拉取**：下次启动后在后台立即同步云端到本地，并更新本地暂存
- **启动并行**：题库索引与云端同步同时开始（互不依赖），首屏不等同步；只同步当前登录用户，切换用户时再同步目标用户
- **题库按需加载**：启动只建「句子 id → 文件字节偏移」索引（不解析内容），内存里只保留今日复习/错句 + 从当前进度往后约 120 句，练到边界时增量补载；句本导出等操作用全量读取
- **阶段衔接**：口语阶段需要「15000 句全部通过 **且** 错句二次复习全部完成」才自动进入听力阶段；未复习完会停在错句复习
- **状态提示**：顶部居中弹出「已云同步 / 未云同步」，3 秒后自动淡出（不常驻）；以本地是否仍有未提交数据为准
- **添加用户**：新建用户后立即同步一次该用户的线上进度（云端有则认领合并，无则上传占据用户名）
- **链路优化**：先只查 `updated_at`（极小响应）判断是否需要拉取，未变化的用户跳过 state 下载；多用户一次批量请求；固定短超时 + 连接复用
- 抽屉按钮自上而下：添加用户 → 下载句本 → 删除当前用户 → 下一阶段
- 双端仅支持竖屏（iPhone / iPad 均锁定 Portrait）
- 听力播放语速由 TTS 模型 speech_rate 参数控制（-18 ≈ 0.82x，不做播放变速以保证吐词清晰），口语复播为 -3

### 防错设计（数据安全相关）

| 风险 | 处理 |
| --- | --- |
| 多设备用旧快照覆盖云端 | **提交前先拉取并合并云端**，合并结果再上传；拉不到云端就不提交 |
| 提交 1~2 秒窗口内又练了新句 | 提交后比较内存最新进度，有变化就保留脏标记并补推（最多 3 轮） |
| 弱网拉取失败却记下"已同步时间戳" | 只有真正取回 state 才记录 stamp，否则下次启动重试 |
| 删除用户后残留脏标记 | 删除时清理脏标记；提交前也会过滤掉不存在的用户 id |
| 上滑强杀只发 `.inactive` | `.inactive` 与 `.background` 都触发提交 |
| 云端/本地时间格式不同（`Z` vs `+00:00`） | 时间戳一律按 `Date` 比较，不再比字符串 |
| 回到前台同步时打断正在作答的句子 | 录音/等待结果时不换句，只更新数据，下次渲染自然生效 |
| 启动与回前台重复触发同步 | 串行闸门 + 3 秒去抖，请求排队不丢失也不重复 |
| 设备时钟不准导致"谁更新"判断出错 | 提交后用响应回读服务端 `updated_at` 作为基准；配合 `supabase/updated_at_server_time.sql` 让列值完全由数据库 `now()` 生成 |

## 题库与句本

- 句子存放在 **MessagePack 二进制文件**（`Resources/sentences.msgpack` / `listening.msgpack`），由 `node mobile/build-native-swiftui.js` 从 `data/*.json` 编译生成，App 运行时直接解码 MessagePack
- 不再用 .md 存储句子；点「下载句本」时才把题库导出为 **.docx** 下载

## 调试入口（仅 Debug）

| 环境变量 | 作用 |
| --- | --- |
| `OE_FORCE_LISTEN=1` | 跳过 15000 句口语进度，直接进入听力阶段 |
| `OE_FAKE_FEEDBACK=1` | 模拟听力答错后的展示（不揭示原句，仅提示重试） |
| `OE_FAKE_ORAL_WRONG=1` | 模拟口语第 2 次说错（中文 + 英文原句同时显示） |
| `OE_SHOW_DRAWER=1` | 启动即打开抽屉，便于检查抽屉布局 |
| `OE_EXPORT_MD=1` | 启动时把句本 .docx 写到 Documents，便于核对导出格式 |

```bash
SIMCTL_CHILD_OE_FORCE_LISTEN=1 xcrun simctl launch booted com.oralexpress.native
```

App 内也可以从抽屉点「下一阶段」切换口语 / 听力做真机调试

## 练习规则

- **口语**：看中文说英文，界面只给中文（主字号，句尾「。」不显示）。说错时反馈区显示彩色批改句（错词标红加删除线、正确词标绿），不显示英文原句；说对后反馈区才显示英文原句（沿用原句样式）
- **听力**：只听音频复述。未通过前中英文原句（含纠正与标记）全部不显示，答对后揭示并自动进入下一句；按 `En/中` 角标轮换复述语言，句子区整片点击可复播
- 错句当场练到通过，次日进入 24 小时复习队列，全部练完后再过一遍错题
