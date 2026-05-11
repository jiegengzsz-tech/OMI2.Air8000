PROJECT = "OMI2"
VERSION = "001.000.000"

log.info("OMI2", PROJECT, VERSION)

require "ch390_manager"
require "netdrv_device"

_G.omi2_agps_enabled = false
_G.omi2_excel_config_url = "http://192.168.7.31:9009/getExcelConfig"

_G.exgnss = require "exgnss"
_G.gnss_app = require "gnss_app"
_G.mpu6050 = require "mpu6050_drv"
local behavior_engine = require "behavior_engine"
_G.behavior_engine = behavior_engine

local ble_bind = require "ble_bind"
_G.ble_bind = ble_bind

-- Disable 4G WS path. Business WebSocket uses WiFi only.
ws_status = "disabled"

require "ws_audio_sender"

local audio_dl = require "audio_downloader"
_G.audio_downloader = audio_dl
local http_lock = require "http_lock"
_G.http_lock = http_lock
local excel_cfg = require "excel_config_fetcher"
_G.excel_config_fetcher = excel_cfg

require "uart_pcm_bridge"

local audio_pl = require "audio_player"
_G.audio_player = audio_pl

require "ui_main"

gnss_app.init()
behavior_engine.init()
ble_bind.init()

sys.run()
