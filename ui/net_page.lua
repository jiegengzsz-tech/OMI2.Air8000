--[[
@module  net_page
@summary 网络状态页面
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
网络状态页面：
  1. 显示 4G 网络连接状态和 IP 地址
  2. 显示 WiFi 网络连接状态和 IP 地址
  3. 显示两个 WebSocket 连接状态（4G + WiFi）
  4. 显示信号强度、IMEI 等模组信息
  5. PWR键返回主页
]]

local net_page = {}

local back_btn = {x1 = 10, y1 = 10, x2 = 80, y2 = 50}

-- 信号强度文字
local function get_rssi_text(rssi)
    if rssi >= 31 then return "未知"
    elseif rssi >= 25 then return "极强"
    elseif rssi >= 19 then return "强"
    elseif rssi >= 13 then return "中"
    elseif rssi >= 7  then return "弱"
    else return "极弱" end
end

-- 信号格数
local function get_rssi_bars(rssi)
    if rssi >= 31 then return 0
    elseif rssi >= 25 then return 5
    elseif rssi >= 19 then return 4
    elseif rssi >= 13 then return 3
    elseif rssi >= 7  then return 2
    else return 1 end
end

-- 连接状态文字和颜色
local function ws_status_info(status)
    if status == "已连接" then
        return "已连接", 0x07E0
    elseif status == "连接中..." then
        return "连接中...", 0xF800
    else
        return status or "未连接", 0xF800
    end
end

function net_page.draw()
    lcd.clear()
    lcd.setFont(lcd.font_opposansm12_chinese)

    -- 返回按钮
    lcd.fill(back_btn.x1, back_btn.y1, back_btn.x2, back_btn.y2, 0xC618)
    lcd.setColor(0xFFFF, 0x0000)
    lcd.drawStr(30, 30, "返回", 0x0000)

    -- 标题
    lcd.setColor(0xFFFF, 0x0000)
    lcd.drawStr(110, 30, "网络状态", 0x0000)
    lcd.drawLine(10, 60, 310, 60, 0x8410)

    -- ====== 4G 网络信息 ======
    local gp_ip = socket.localIP(socket.LWIP_GP)
    local gp_ok = gp_ip and gp_ip ~= ""

    lcd.drawStr(20, 72, "--- 4G 网络 ---", 0x0000)

    if gp_ok then
        lcd.drawStr(20, 92, "网络: 已连接", 0x07E0)
        lcd.drawStr(20, 110, "IP: " .. gp_ip, 0x0000)
    else
        lcd.drawStr(20, 92, "网络: 未连接", 0xF800)
        lcd.drawStr(20, 110, "IP: --", 0x0000)
    end

    -- 信号强度
    local result = mobile.status()
    local rssi = (type(result) == "table") and result.rssi or 0
    local rssi_text = get_rssi_text(rssi)
    local rssi_bars = get_rssi_bars(rssi)
    lcd.drawStr(20, 128, "信号: " .. rssi_text .. " (" .. rssi .. ")", 0x0000)

    -- 画信号格
    local bar_x = 160
    for i = 1, 5 do
        local bar_color = (i <= rssi_bars) and 0x07E0 or 0x8410
        lcd.fill(bar_x + (i - 1) * 14, 124, bar_x + (i - 1) * 14 + 10, 138, bar_color)
    end

    -- IMEI
    local imei = mobile.imei()
    if imei then
        lcd.drawStr(20, 146, "IMEI: " .. imei, 0x0000)
    end

    -- ICCID
    local iccid = mobile.iccid()
    if iccid then
        lcd.drawStr(20, 164, "ICCID: " .. iccid, 0x0000)
    end

    lcd.drawLine(10, 182, 310, 182, 0x8410)

    -- ====== WiFi 网络信息 ======
    local sta_ip = socket.localIP(socket.LWIP_STA)
    local sta_ok = sta_ip and sta_ip ~= "" and sta_ip ~= "0.0.0.0"

    lcd.drawStr(20, 192, "--- WiFi 网络 ---", 0x0000)

    if sta_ok then
        lcd.drawStr(20, 212, "WiFi: 已连接", 0x07E0)
        lcd.drawStr(20, 230, "IP: " .. sta_ip, 0x0000)
    else
        lcd.drawStr(20, 212, "WiFi: 未连接", 0xF800)
        lcd.drawStr(20, 230, "IP: --", 0x0000)
    end

    lcd.drawLine(10, 248, 310, 248, 0x8410)

    -- ====== WebSocket 连接状态 ======
    lcd.drawStr(20, 258, "--- WebSocket ---", 0x0000)

    -- 4G WS
    local gp_ws_text, gp_ws_color = ws_status_info(ws_status or "")
    lcd.drawStr(20, 278, "[4G] " .. gp_ws_text, gp_ws_color)

    -- WiFi WS
    local wifi_ws_text, wifi_ws_color = ws_status_info(wifi_ws_status or "")
    lcd.drawStr(20, 296, "[WiFi] " .. wifi_ws_text, wifi_ws_color)

    lcd.drawLine(10, 314, 310, 314, 0x8410)

    -- 操作提示
    lcd.drawStr(20, 324, "BOOT键无功能", 0x0000)
    lcd.drawStr(20, 342, "PWR键返回主页", 0x0000)
end

function net_page.handle_key(key_type, switch_page)
    if key_type == "pwr_up" then
        switch_page("home")
        return true
    end
    return false
end

return net_page
