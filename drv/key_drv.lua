--[[
@module  key_drv
@summary 按键驱动模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on AirLCD_1000 demo)
@usage
按键驱动功能模块：
  1. 初始化 BOOT 键（GPIO0）和 PWR 键
  2. 配置按键中断处理函数（含防抖）
  3. 对外发布 KEY_EVENT 消息

对外接口：
  key_drv.init() - 初始化按键驱动
]]
local key_drv = {}

local key_boot  = 0
local key_pwr   = gpio.PWR_KEY

local function handle_boot_key(val)
    if val == 1 then
        sys.publish("KEY_EVENT", "boot_down")
    else
        sys.publish("KEY_EVENT", "boot_up")
    end
end

local function handle_pwr_key(val)
    if val == 1 then
        sys.publish("KEY_EVENT", "pwr_up")
    else
        sys.publish("KEY_EVENT", "pwr_down")
    end
end

function key_drv.init()
    gpio.setup(key_boot, handle_boot_key, gpio.PULLDOWN, gpio.BOTH)
    gpio.debounce(key_boot, 50, 0)

    gpio.setup(key_pwr, handle_pwr_key, gpio.PULLUP, gpio.BOTH)
    gpio.debounce(key_pwr, 50, 0)

    log.info("key_drv", "按键初始化完成")
    return true
end

return key_drv
