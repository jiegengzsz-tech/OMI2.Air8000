# OMI2 - Air8000 综合演示项目

## 功能概述

OMI2 是基于 Air8000 平台构建的综合演示项目，集成了以下三大核心模块：

| 模块 | 说明 |
|------|------|
| **4G + WiFi WebSocket** | 双通道长连接通信，各自独立运行，自动重连，心跳机制，网络看门狗 |
| **LCD 显示屏** | ST7796 驱动，320x480 分辨率，4 个页面，支持 BOOT/PWR 按键 |
| **TF 卡存储** | SPI 接口，FAT32 文件系统，文件读写、目录操作 |

---

## 目录结构

```
OMI2/
├── main.lua                 # 主入口
├── drv/                    # 驱动层
│   ├── lcd_drv.lua         # LCD 驱动（ST7796）
│   └── key_drv.lua         # 按键驱动（BOOT + PWR）
├── fs/                     # 文件系统层
│   ├── ch390_manager.lua   # CH390 以太网隔离（TF 卡共用 SPI1）
│   └── tfcard_app.lua      # TF 卡挂载与操作接口
├── net/                    # 网络层
│   ├── netdrv_device.lua   # 网卡驱动选择（4G + WiFi 双驱动）
│   └── netdrv/
│       ├── netdrv_4g.lua   # 4G 网卡驱动（IP_READY/DNS 配置）
│       └── netdrv_wifi.lua # WiFi STA 驱动（连接路由器）
├── ws/                     # WebSocket 通信层
│   ├── ws_main.lua          # 4G WebSocket 主任务（连接/重连/事件调度）
│   ├── ws_sender.lua        # 4G 数据发送（队列管理/心跳）
│   ├── ws_receiver.lua      # 4G 数据接收（JSON 解析/分发）
│   ├── ws_timer.lua         # 4G 定时心跳（5 秒）
│   ├── ws_watchdog.lua      # 网络看门狗（3 分钟无活动重启）
│   ├── ws_wifi_main.lua     # WiFi WebSocket 主任务（独立于 4G 运行）
│   ├── ws_wifi_sender.lua   # WiFi 数据发送
│   ├── ws_wifi_receiver.lua # WiFi 数据接收
│   └── ws_wifi_timer.lua    # WiFi 定时心跳（5 秒）
└── ui/                     # 用户界面层
    ├── ui_main.lua         # UI 主循环（页面管理/按键分发）
    └── pages/
        ├── home_page.lua    # 主页（系统状态 + 功能入口）
        ├── net_page.lua     # 网络状态页（4G + WiFi 信息 + WS 状态）
        ├── tfcard_page.lua  # TF 卡页（容量 + 文件列表）
        └── log_page.lua     # 运行日志页（WS 接收记录）
```

---

## 硬件要求

| 硬件 | 说明 |
|------|------|
| Air8000 核心板 | 主控平台 |
| AirLCD_1000 配件板 | ST7796 显示屏（320x480） |
| TF 卡 | SPI 接口，卡容量不限 |
| SIM 卡 | 4G 模块上网必需 |

**SPI1 总线复用说明：** Air8000 上 SPI1 同时连接了 TF 卡和 CH390H 以太网芯片，`ch390_manager.lua` 在初始化时将 CH390H 的 CS（GPIO12）拉高，避免干扰 TF 卡操作。

---

## 软件架构

```
┌─────────────────────────────────────────────────────────────┐
│                         main.lua                              │
│   ch390_manager → netdrv_device → ws_wifi_main → ui_main    │
└─────────────────────────────────────────────────────────────┘
          │              │               │              │
          ▼              ▼               ▼              ▼
    ┌──────────┐  ┌────────────┐  ┌──────────┐  ┌─────────────┐
    │ tfcard   │  │ netdrv_4g  │  │ ws_wifi  │  │   ui_main   │
    │ _app     │  │ netdrv_wifi│  │ _main    │  │             │
    └────┬─────┘  └──────┬─────┘  └────┬─────┘  └──────┬──────┘
         │               │               │               │
         │          IP_READY       WIFI_IP_READY         │
         │               │               │               ▼
         │               └───────┬───────┘        ┌────────────┐
         │                       │                 │ home_page  │ BOOT/PWR
         └───────────────────────┼────────────────►├────────────┤
                                 │                 │ net_page   │
         ┌───────────────────────┘                 ├────────────┤
         │                                          │tfcard_page │
         └────────────────────────────────────────►├────────────┤
                                                     │ log_page   │
┌────────▼─────────┐                                  └────────────┘
│    ws_main        │
│  ws_sender        │◄── ws_timer（5s 心跳）
│  ws_receiver      │◄── ws_wifi_timer（5s 心跳）
│  ws_watchdog      │◄── ws_wifi_receiver
└───────────────────┘
```

---

## 页面说明

### 主页（home）
- 顶部：系统标题、版本号
- 中部：4G 网络状态、WiFi 网络状态、4G WS 连接状态、WiFi WS 连接状态、TF 卡挂载状态
- 底部：三个功能按钮（网络状态 / TF卡 / 运行日志）
- 操作：**BOOT键**选择 → **PWR键**确认进入

### 网络状态页（net）
- 4G 网络：IP 地址、信号强度（格数）、IMEI、ICCID
- WiFi 网络：IP 地址
- WebSocket：4G WS 状态 + WiFi WS 状态
- 操作：**PWR键**返回主页

### TF 卡页（tfcard）
- 挂载状态、总容量、已用空间、可用比例（含进度条）
- `/sd` 目录文件列表（最多 10 条）
- 操作：**PWR键**返回主页

### 运行日志页（log）
- 实时显示 4G WS 和 WiFi WS 收到的最新数据
- 历史接收记录（最多 12 条，自动滚动）
- 操作：**PWR键**返回主页

---

## WiFi 配置

编辑 `net/netdrv/netdrv_wifi.lua`，修改 WiFi 热点的 SSID 和密码：

```lua
local WIFI_SSID     = "你的WiFi名称"
local WIFI_PASSWORD = "你的WiFi密码"
```

**注意：** Air8000 仅支持 2.4G WiFi，不支持 5G WiFi。

---

## WebSocket 配置

默认连接测试服务器：
```
wss://echo.airtun.air32.cn/ws/echo
```

**修改方法：**
- 4G WebSocket：编辑 `ws/ws_main.lua`，修改 `SERVER_URL` 变量
- WiFi WebSocket：编辑 `ws/ws_wifi_main.lua`，修改 `SERVER_URL` 变量

---

## 烧录说明

1. 使用 Luattools 工具
2. 固件版本：Air8000 V1005 及以上
3. 将 `OMI2/` 文件夹下的所有 `.lua` 文件烧录到设备
4. 烧录完成后设备自动运行

---

## 注意事项

1. **WebSocket 服务器：** 默认使用的测试服务器会不定期维护，商用项目请替换为自建服务器
2. **WiFi 配置：** 必须修改 `net/netdrv/netdrv_wifi.lua` 中的 SSID 和密码，设备才能连接 WiFi
3. **DNS 配置：** `netdrv_4g.lua` 和 `netdrv_wifi.lua` 默认配置了阿里云 DNS（223.5.5.5）和通用 DNS（114.114.114.114），专网卡和国外网络需删除
4. **网络看门狗：** 3 分钟无收发数据自动重启，如需调整修改 `ws_watchdog.lua` 中的 180000（毫秒）
5. **TF 卡：** 使用前请确保格式化为 FAT32
6. **双通道并行：** 4G WebSocket 和 WiFi WebSocket 各自独立运行，互不影响，共用同一个看门狗
