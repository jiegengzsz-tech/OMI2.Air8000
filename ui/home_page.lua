--[[
@module  home_page
@summary 主页模块，提供应用入口和导航功能
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
主页模块：
  1. 显示系统标题、版本信息
  2. 实时显示 4G 网络状态、TF卡状态、连接状态
  3. 提供三个功能入口：网络状态、TF卡、日志
  4. BOOT键选择，PWR键确认

页面尺寸：320x480（ST7796）
]]

local home_page = {}

-- 按钮区域定义
local buttons = {
    {name = "net",    text = "网络状态",  x1 = 10,  y1 = 280, x2 = 100, y2 = 330, color = 0x001F},
    {name = "tfcard", text = "TF卡",      x1 = 110, y1 = 280, x2 = 200, y2 = 330, color = 0x07E0},
    {name = "audio",  text = "音频",      x1 = 210, y1 = 280, x2 = 310, y2 = 330, color = 0xFC00},
    {name = "gnss",   text = "GPS定位",   x1 = 10,  y1 = 345, x2 = 150, y2 = 395, color = 0x07E0},
    {name = "log",    text = "运行日志",  x1 = 170, y1 = 345, x2 = 310, y2 = 395, color = 0xF800},
}

local selected_index = 1

local function draw_cursor()
    local btn = buttons[selected_index]
    lcd.drawRectangle(btn.x1 - 2, btn.y1 - 2, btn.x2 + 2, btn.y2 + 2, 0x3186)
    lcd.drawRectangle(btn.x1 - 1, btn.y1 - 1, btn.x2 + 1, btn.y2 + 1, 0x0000)
end

function home_page.draw()
    lcd.clear()
    lcd.setColor(0xFFFF, 0x0000)
    lcd.setFont(lcd.font_opposansm12_chinese)

    -- 系统标题
    lcd.drawStr(90, 20, "OMI2 系统", 0x0000)
    lcd.drawLine(10, 42, 310, 42, 0x8410)

    -- 版本信息
    lcd.drawStr(20, 52, "版本: 001.000.000", 0x0000)

    -- ====== 状态显示区域 ======
    lcd.drawStr(20, 72, "----- 系统状态 -----", 0x0000)
    lcd.drawLine(10, 90, 310, 90, 0x8410)

    -- 4G 网络状态
    local ip = socket.localIP(socket.LWIP_GP)
    if ip and ip ~= "" then
        lcd.drawStr(20, 100, "[4G] 已连接  IP:" .. ip, 0x07E0)
    else
        lcd.drawStr(20, 100, "[4G] 未连接", 0xF800)
    end

    -- WiFi 网络状态
    local sta_ip = socket.localIP(socket.LWIP_STA)
    if sta_ip and sta_ip ~= "" then
        lcd.drawStr(20, 118, "[WiFi] 已连接  IP:" .. sta_ip, 0x07E0)
    else
        lcd.drawStr(20, 118, "[WiFi] 未连接", 0xF800)
    end

    -- 连接状态（4G + WiFi WS）
    local function ws_disp(s)
        if s == "已连接" then return "已连接", 0x07E0
        elseif s == "连接中..." then return "连接中...", 0xF800
        else return s or "未连接", 0xF800 end
    end
    local ws4g_txt, ws4g_clr = ws_disp(ws_status)
    local wswifi_txt, wswifi_clr = ws_disp(wifi_ws_status)
    lcd.drawStr(20, 136, "[WS-4G] " .. ws4g_txt, ws4g_clr)
    lcd.drawStr(20, 154, "[WS-WiFi] " .. wswifi_txt, wswifi_clr)

    -- TF卡状态
    local tf_ok = false
    if tfcard_app and tfcard_app.is_mounted() then
        tf_ok = true
    end
    if tf_ok then
        lcd.drawStr(20, 172, "[TF] 已挂载", 0x07E0)
        local info = tfcard_app and tfcard_app.get_info() or {}
        if info then
            lcd.drawStr(20, 190, "剩余: " .. math.floor(info.free_kb / 1024) .. " MB", 0x0000)
        end
    else
        lcd.drawStr(20, 172, "[TF] 未挂载", 0xF800)
    end

    -- GNSS 定位状态
    if gnss_app and gnss_app.is_fixed() then
        lcd.drawStr(20, 208, "[GNSS] 已定位", 0x07E0)
    else
        lcd.drawStr(20, 208, "[GNSS] 未定位", 0xF800)
    end

    -- 音频状态
    if audio_drv and audio_drv.is_ready() then
        local ast = audio_drv.get_state()
        local atxt = "就绪"
        local aclr = 0x07E0
        if ast == "playing" then atxt, aclr = "播放中", 0x07E0
        elseif ast == "recording" then atxt, aclr = "录音中", 0xF800 end
        lcd.drawStr(20, 226, "[音频] " .. atxt .. "  音量:" .. audio_drv.get_vol(), aclr)
    else
        lcd.drawStr(20, 226, "[音频] 未就绪", 0xF800)
    end

    lcd.drawLine(10, 244, 310, 244, 0x8410)

    -- ====== 功能按钮 ======
    lcd.drawStr(20, 252, "----- 功能菜单 -----", 0x0000)
    lcd.drawStr(20, 268, "BOOT键: 选择    PWR键: 确认", 0x0000)

    for i, btn in ipairs(buttons) do
        local color = btn.color
        if i == selected_index then
            color = color + 0x0842
        end
        lcd.fill(btn.x1, btn.y1, btn.x2, btn.y2, color)

        local text_x = btn.x1 + (btn.x2 - btn.x1) / 2 - 24
        local text_y = btn.y1 + 25
        lcd.drawStr(text_x, text_y, btn.text, 0xFFFF)
    end

    draw_cursor()

    -- 底部
    lcd.drawLine(10, 460, 310, 460, 0x8410)
    lcd.drawStr(90, 462, "Air8000 OMI2", 0x0000)
end

function home_page.handle_key(key_type, switch_page)
    if key_type == "confirm" then
        local btn = buttons[selected_index]
        switch_page(btn.name)
        return true
    elseif key_type == "next" or key_type == "right" then
        selected_index = selected_index % #buttons + 1
        return true
    elseif key_type == "prev" or key_type == "left" then
        selected_index = (selected_index - 2) % #buttons + 1
        return true
    end
    return false
end

function home_page.on_enter()
    selected_index = 1
end

return home_page
