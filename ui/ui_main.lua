--[[
@module  ui_main
@summary UI主循环模块
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
UI主循环模块：
  1. 初始化 LCD 显示驱动和按键驱动
  2. 管理页面切换和事件分发
  3. 处理按键事件并调用对应页面处理函数
  4. 协调各页面之间的状态转移
  5. 监听系统事件（IP_READY、TFCARD_READY等），更新页面显示
]]
local home_page    = require "home_page"
local net_page     = require "net_page"
local tfcard_page  = require "tfcard_page"
local log_page     = require "log_page"
local gnss_page    = require "gnss_page"
local audio_page   = require "audio_page"
local lcd_drv      = require "lcd_drv"
local key_drv      = require "key_drv"

-- 当前页面
local current_page = "home"

-- 页面切换
local function switch_page(new_page)
    log.info("UI", "切换页面", current_page, "->", new_page)
    current_page = new_page
    sys.publish("UI_REFRESH")
end

-- 按键处理
local function handle_key_event(key_event)
    log.info("UI按键", key_event, "当前页面:", current_page)

    if key_event == "boot_up" then
        if current_page == "home" then
            return home_page.handle_key("next", switch_page)
        elseif current_page == "gnss" then
            return gnss_page.handle_key("boot_up", switch_page)
        elseif current_page == "audio" then
            return audio_page.handle_key("boot_up", switch_page)
        end
        return false
    elseif key_event == "boot_down" then
        if current_page == "audio" then
            -- 长按 BOOT 无特殊功能
        end
        return false
    elseif key_event == "pwr_up" then
        if current_page == "home" then
            return home_page.handle_key("confirm", switch_page)
        elseif current_page == "net" then
            return net_page.handle_key("pwr_up", switch_page)
        elseif current_page == "tfcard" then
            return tfcard_page.handle_key("pwr_up", switch_page)
        elseif current_page == "log" then
            return log_page.handle_key("pwr_up", switch_page)
        elseif current_page == "gnss" then
            gnss_page.on_enter()
            return gnss_page.handle_key("pwr_up", switch_page)
        elseif current_page == "audio" then
            return audio_page.handle_key("pwr_up", switch_page)
        end
    elseif key_event == "pwr_long" then
        if current_page == "audio" then
            return audio_page.handle_key("pwr_long", switch_page)
        end
    elseif key_event == "pwr_down" then
        -- pwr_down 不做任何操作，避免误触发页面切换
    end
    return false
end

-- UI 主任务
local function ui_main_task()
    if not lcd_drv.init() then
        log.error("UI", "LCD初始化失败")
        return
    end

    if not key_drv.init() then
        log.error("UI", "按键初始化失败")
        return
    end

    -- 默认字体
    lcd.setFont(lcd.font_opposansm12_chinese)
    home_page.on_enter()

    -- 初始刷新
    sys.publish("UI_REFRESH")

    -- 初始化 GNSS 页面
    gnss_page.init(gnss_app)

    -- 初始化音频页面
    audio_page.init(audio_drv)

    while true do
        -- 绘制当前页面
        if current_page == "home" then
            home_page.draw()
        elseif current_page == "net" then
            net_page.draw()
        elseif current_page == "tfcard" then
            tfcard_page.draw()
        elseif current_page == "log" then
            log_page.draw()
        elseif current_page == "gnss" then
            gnss_page.draw()
        elseif current_page == "audio" then
            audio_page.draw()
        end

        lcd.flush()

        -- 每2秒定时刷新 + 等待 UI_REFRESH 事件
        -- 注意：sys.waitUntil 带超时参数时，收到消息立即返回，超时后返回 false
        sys.waitUntil("UI_REFRESH", 2000)
    end
end

-- 按键任务（含长按检测）
local function key_task()
    local pwr_down_time = 0
    local LONG_PRESS_MS = 1500  -- 1.5秒算长按

    while true do
        local _, key_event = sys.waitUntil("KEY_EVENT")

        if key_event == "pwr_down" then
            pwr_down_time = mcu.ticks()
        elseif key_event == "pwr_up" then
            local duration = mcu.ticks() - pwr_down_time
            if duration >= LONG_PRESS_MS then
                key_event = "pwr_long"
            end
            pwr_down_time = 0
        end

        local handled = handle_key_event(key_event)
        if handled then
            sys.publish("UI_REFRESH")
        end
    end
end

-- 订阅系统事件，触发UI刷新
sys.subscribe("IP_READY",           function() sys.publish("WS_STATUS_CHANGED") end)
sys.subscribe("IP_LOSE",            function() sys.publish("WS_STATUS_CHANGED") end)
sys.subscribe("WS_STATUS_CHANGED",   function() sys.publish("UI_REFRESH") end)
sys.subscribe("WIFI_WS_STATUS_CHANGED", function() sys.publish("UI_REFRESH") end)
sys.subscribe("TFCARD_READY",       function() sys.publish("UI_REFRESH") end)
sys.subscribe("GNSS_FIXED",         function() sys.publish("UI_REFRESH") end)
sys.subscribe("GNSS_LOSE",          function() sys.publish("UI_REFRESH") end)
sys.subscribe("GNSS_REFRESH",       function() sys.publish("UI_REFRESH") end)
sys.subscribe("AUDIO_STATE_CHANGED", function() sys.publish("UI_REFRESH") end)

sys.taskInit(ui_main_task)
sys.taskInit(key_task)
