--[[
@module  main
@summary OMI2 主入口
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
OMI2 - Air8000 综合演示项目
功能模块：
  1. 4G WebSocket 通信（长连接，自动重连，心跳）
  2. LCD 显示屏（无触控，按键切换页面）
  3. TF 卡文件存储

目录结构：
  drv/      - 驱动层（LCD驱动、按键驱动）
  fs/       - 文件系统层（CH390管理、TF卡操作）
  net/      - 网络层（4G网卡驱动）
  ws/       - WebSocket通信层
  ui/       - 用户界面层
  gnss_app  - GNSS 定位应用模块
]]

PROJECT = "OMI2"
VERSION = "001.000.000"

log.info("OMI2", PROJECT, VERSION)

-- CH390 管理（TF卡和CH390共用SPI1，需隔离）
require "ch390_manager"

-- Air8000 has no TF card in this design. ESP32 owns the TF card.
-- MP3 files are downloaded over WiFi and forwarded to ESP32 over UART.
-- _G.tfcard_app = require "tfcard_app"

-- 4G + WiFi 双网卡驱动
require "netdrv_device"

-- exgnss 扩展库（GNSS 定位）
_G.exgnss = require "exgnss"

-- GNSS 应用模块（设为全局，供各模块使用）
_G.gnss_app = require "gnss_app"

-- 音频驱动（ES8311 编解码芯片）-- Air8000 无 ES8311，已屏蔽
-- _G.audio_drv = require "audio_drv"

-- 4G WebSocket 通信
require "ws_main"

-- 录音音频 WiFi WebSocket 发送（按需连接）
require "ws_audio_sender"

-- 音频下载 + UART 文件传输
local audio_dl = require "audio_downloader"
_G.audio_downloader = audio_dl

-- UART1 PCM 桥接（Air8000 ↔ ESP32 双向通信）
require "uart_pcm_bridge"

-- TF 卡音频 UART 流式播放
local audio_pl = require "audio_player"
_G.audio_player = audio_pl

-- 加载 UI 主循环
require "ui_main"

-- GNSS 初始化（在 UI 之前）
gnss_app.init()

sys.run()
