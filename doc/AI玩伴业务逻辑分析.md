# AI 智能玩伴业务逻辑分析

基于参考工程 `ai-intelligent-playmate-2` 的 Lua (`main.lua`) 和 C 层代码分析。

## 1. 核心状态机

玩伴的行为由一个多状态有限状态机驱动，状态码定义如下：

| 状态码 | 名称 | 含义 |
|--------|------|------|
| 1000 | Online | 在线（联网，云端 AI 可用） |
| 1001 | LowPower | 低电量（进入省电模式） |
| 2000 | Offline | 离线（蓝灯，断网后的基础状态） |
| 2001 | OfflineStandby | 离线待机（长时间无交互） |
| 2002 | OfflineExchange | 离线交流（粉灯，站立姿态触发） |
| 2003 | OfflineLowPower | 离线低电量 |
| 2004 | OfflineEmotion | 离线情绪（云端下发情绪表演） |
| 2005 | OfflineMemory | 离线记忆 |
| 2006 | OfflineContract | 离线契约 |
| 2007 | OfflineSchedule | 离线重要日程 |
| 2100 | OfflineRun | 离线运动模式 |
| 3000 | NoneWork | 无网状态（联网但 WS 断开） |
| 4000 | Schedule | 重要日程 |

### 状态转换规则

状态转换由 `stateDef` 表驱动（从云端下发的 JSON 配置），每条规则包含：
- `FontState` → `ToState`：源状态 → 目标状态
- `FuncName`：触发条件函数名（Lua 全局函数）
- `ActionIds`：触发转换的动作 ID 列表
- `EmotionIds`：该状态下允许播放的情绪动画 ID
- `ShieldIds`：该状态下屏蔽的动作 ID
- `ResetIds`：重置计时器的动作 ID

关键转换逻辑：

```
联网 → Online(1000)
断网 → Online(1000) → 等待 → Offline(2000)
Offline + 站立10秒 → OfflineExchange(2002)（蓝灯变粉灯）
OfflineExchange + 无交互120秒 → Offline(2000)（粉灯变蓝灯）
Offline + 6分钟无交互 → OfflineStandby(2001)
任意状态 + 充电插入 → Online(1000)
任意状态 + 电量≤30% → 关机
Online + 10分钟无操作 → LowPower(1001)
```

## 2. 灵魂状态（Soul State）

`generalStateTable.soul` 控制玩伴的"灵魂"是否激活：

| 值 | 含义 |
|----|------|
| 0 | 灵魂未激活（限制状态切换，不允许进入 Offline/NoneWork/OfflineExchange） |
| 1 | 灵魂已激活（正常运行） |

### 灵魂状态的作用

- 当 `soul == 0` 时，`stateDefDoSomething()` 会阻止切换到 Offline(2000)、NoneWork(3000)、OfflineExchange(2002)
- 断网时自动将 `soul` 设为 1（`triggerNetworking` 中）
- 灵魂状态由云端通过 `triggerState` 下发，存储在 `generalStateTable` 中
- 如果云端下发 `soul = 0`，会强制切回 Online 状态

### 灵魂状态上报

- `ai_module.dev_net_soul_status_report_event(state)` 向云端上报当前设备状态码
- 触发时机：联网时、状态切换时、关机前
- `reportSoulStateInterval()` 原设计为每 10 秒定期上报（当前已注释掉）

## 3. 孵化状态（Hatch）

`generalStateTable.hatch` 控制"孵蛋"阶段：

| 值 | 含义 |
|----|------|
| 0 | 未孵化（限制状态切换和事件上报） |
| 1 | 已孵化（正常运行） |

- 未孵化时屏蔽 actionId 189 和 173 的上报
- 未孵化时不允许切换到 Offline/NoneWork/OfflineExchange
- 由云端通过 `triggerState` 下发，持久化到本地存储

## 4. Omi 状态（OmiState）

`generalStateTable.omiState` 控制玩伴的"进化形态"：

- 影响情绪动画的选择（`EmotionRandomIdsTable` 按 omiState 索引）
- 影响 PAD 情绪模型的参数（衰减值、中心值、变化比例）
- 断网时重置为 1
- 由云端通过 `triggerState` 下发

## 5. PAD 情绪模型

玩伴使用 PAD（Pleasure-Arousal-Dominance）三维情绪模型：

| 轴 | 含义 | 范围 |
|----|------|------|
| P (Pleasure) | 愉悦度 | 由 padControlDef 定义 min/max |
| A (Arousal) | 唤醒度 | 同上 |
| D (Dominance) | 支配度 | 同上 |

### PAD 运作机制

1. 初始值由 `padControlDef` 的 `Origin` 字段定义
2. 每秒自动衰减，向中心值回归：`value += decay * (center - value)`
3. 用户交互（触摸、摇晃等）触发 `padAction`，根据 `emotionChangeValueDef` 表偏移 PAD 值
4. 根据当前 PAD 坐标，计算与 `emotionControlDef` 中各情绪坐标的欧氏距离，找到最近的情绪
5. 情绪强度分三级：非常/比较/有点（根据距离与 MinStrength/MaxStrength 比较）
6. 匹配到情绪后，从 `emotionDef` 中随机选择对应的音频+舵机+灯光动作执行

### PAD 与灵魂状态的关联

`emotionControlDef` 中每个情绪定义包含 `Radius`、`Soul`、`Prob` 字段：
- 当 PAD 坐标落入某情绪的 `Radius` 范围内
- 以 `Prob`% 的概率触发 `Soul` 对应的事件（`ai_module.action_update_event(emotionCtlDef.Soul)`）
- 仅在非 OfflineExchange 状态下触发

## 6. 亲密度系统（Intimacy）

### 触发条件

特定 actionId 触发亲密度计数：`{117, 118, 140, 119, 121, 142}`（对应触摸、抚摸等交互动作）

### 计算规则

- 每 30 秒检查一次（`Intimacy_Interval`）
- 在 30 秒窗口内，累计触发 ≥5 次（`Intimacy_CountThreshold`）才算一次有效亲密度交互
- 经验值公式：`exp = 20 * (0.9 ^ (当日累计次数 - 1))`（递减收益）
- 每日上限 200 点（`Intimacy_Limit`）
- 联网时实时上报，离线时累积到本地，联网后补报
- 跨天时重置当日计数，离线累积值转入历史累积

### 亲密度等级

- `hardwareData.intimacyLv` 由云端下发（`triggerIntimacyLevel`）
- 影响情绪动画的筛选（`emotionDef` 中 `FamiliarityStandby` 字段）
- 亲密度越高，可触发的情绪动画越多

## 7. 动作引擎（ActionDef）

`actionDef` 是从云端下发的"硬件行为规则表"，每条规则包含：

| 字段 | 含义 |
|------|------|
| Id | 动作 ID |
| FuncName | 触发条件函数名（如 `checkShake`、`checkTap`） |
| TouchMap | 触摸区域映射（0=非触摸触发） |
| AudioId / AudioState | 音频 ID 和允许播放的状态列表 |
| Motor / MotorState | 舵机动作组和允许执行的状态列表 |
| Light / OfflineLight | 在线/离线灯光效果 |
| EmotionRandomIds | 按 omiState 分组的情绪随机 ID |
| Sort | 动作优先级（负数清空队列） |
| StateId | 限制在哪些状态下生效 |
| CommandWordsIds | 语音命令词 ID |

### 执行流程

```
update(interval) 每50ms调用一次
  → foreachActionDef(interval)
    → 遍历 actionDef，调用每条规则的 Func
    → 条件满足 → doSomething(actionData)
      → 上报事件到云端
      → 播放音频（从 EmotionRandomIds 随机选择）
      → 执行灯光效果
      → 添加舵机动作到队列
      → 触发状态切换检查
      → 累计亲密度
      → 更新 PAD 值
```

## 8. 情绪动画系统（EmotionDef）

`emotionDef` 定义情绪动画序列：

| 字段 | 含义 |
|------|------|
| Id | 情绪 ID |
| AudioId / AudioIds | 音频 ID（多个时随机选择） |
| MotorGroup | 舵机动作组 |
| LightType / Light | 灯光效果 |
| NextId | 下一个情绪 ID（链式播放） |
| Delay | 到下一个情绪的延迟(ms) |
| NameBlue / NamePink | 蓝灯/粉灯状态下的情绪名称（用于 PAD 匹配） |
| FamiliarityStandby | 需要的最低亲密度等级 |

### 链式播放

情绪动画支持链式播放：`emotionA → (delay) → emotionB → (delay) → emotionC`
- `nextEmotionId` 指向下一个要播放的情绪
- `emotionDelayTime` 控制间隔
- 状态切换时通过 `setEmotionData` 设置起始情绪 ID

## 9. 传感器交互检测

main.lua 中实现了丰富的传感器交互检测：

| 检测类型 | 函数名 | 参数 |
|----------|--------|------|
| 摇晃 | checkShake | 高通滤波 + 动态阈值 + 连续帧检测 |
| 拍打 | checkTap | 瞬时加速度 > 30g |
| 抛起 | checkThrow | 窗口内加速度变化模式 |
| 坠落 | checkDrop | 加速度 < 0.5g 持续检测 |
| 静止 | checkStill | 加速度标准差 < 0.3 持续 10 秒 |
| 翻滚 | checkFlip | 陀螺仪幅度 > 50 |
| 倒立 | checkInvert | pitch -105°~-75°, roll ±50° |
| 反转 | checkReverse | pitch绝对值 > 170°, roll绝对值 < 20° |
| 站立 | checkStand | pitch 50°~130°, roll绝对值 < 50° |
| 光感明暗变化 | checkLightChange | 亮度阈值 50 |

## 10. 灯光状态语义

| 灯光颜色 | 含义 |
|----------|------|
| 蓝灯 | 离线状态（Offline） |
| 粉灯 | 离线交流状态（OfflineExchange，站立触发） |
| 蓝灯闪烁 | 离线且无网络，每 10 秒闪一次 |
| 充电红灯 | 充电中 |
| 充电绿灯 | 充满 |

蓝灯→粉灯：站立姿态持续 10 秒
粉灯→蓝灯：无交互 120 秒 或 无语音 180 秒

## 11. 云端交互协议

### 云端 → 设备

| 接口 | Lua 函数 | 作用 |
|------|----------|------|
| 灵魂状态切换 | `triggerSoulState(state, isSoul)` | 切换设备状态 |
| 通用状态下发 | `triggerState(ids, values)` | 设置孵化/灵魂/AR方向/omiState/睡眠 |
| 音频+动作下发 | `triggerData(audio, motor, light, emotionId)` | 播放指定音频和动作 |
| 音频+动作简化 | `triggerAudioAndMotor(audioStr, motorStr)` | 简化版 |
| 疲劳和体力 | `triggerTiredAndPower(isTired, stamina)` | 设置疲劳状态 |
| 网络状态 | `triggerNetworking(state, connType)` | 联网/断网通知 |
| PAD 值下发 | `triggerPadReport(p, a, d, version)` | 同步 PAD 情绪值 |
| PAD 动作触发 | `triggerPAD(str, id)` | 触发 PAD 情绪动作 |
| 亲密度等级 | `triggerIntimacyLevel(level)` | 设置亲密度等级 |
| 屏蔽音乐家 | `triggerSongs(ids)` | 屏蔽指定情绪动画 |
| 规则引擎数据 | `checkUpdateActionDef()` | 加载 actionDef 表 |
| 状态表数据 | `triggerStateDef(txt)` | 加载 stateDef 表 |
| 情绪表数据 | `triggerEmotionDef(txt1-5)` | 加载 emotionDef + PAD 配置表 |

### 设备 → 云端

| C 接口 | 作用 |
|--------|------|
| `action_update_event(id)` | 上报触发的 actionDef ID |
| `dev_net_soul_status_report_event(state)` | 上报灵魂/设备状态 |
| `app_task_device_exp_data(exp)` | 上报亲密度经验值 |
| `app_task_device_level(1)` | 请求亲密度等级 |
| `app_task_emotion_push(id, intensity)` | 上报当前情绪和强度 |
| `app_task_device_pad_report(P, A, D, ver)` | 上报 PAD 值 |
| `app_task_general_status_info(1)` | 请求通用状态信息 |
| `app_task_stone_id_push(0)` | 上报 NFC 宝石 ID |
| `app_task_power_off()` | 触发关机 |

## 12. 数据持久化

通过 `ai_module.app_task_write_file / read_file` 持久化到本地：

| Key | 含义 |
|-----|------|
| 1 | 当日亲密度累计次数 |
| 2 | 上次亲密度计算时间戳 |
| 3 | 亲密度等级 |
| 4 | 离线累积经验值 |
| 5 | 当日已上报经验值 |
| 6 | 历史累积经验值（跨天未上报） |
| 7 | 孵化状态 |
| 8 | PAD 版本号 |
