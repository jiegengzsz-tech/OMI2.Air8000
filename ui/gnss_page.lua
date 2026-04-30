--[[
@module  gnss_page
@summary GNSS 定位信息页面
@version 1.0
@date    2026.03.29
@usage
显示 GNSS 定位状态、经纬度、速度、航向等信息。
PWR键返回主页。
]]

local gnss_page = {}

local gnss_app = nil   -- 由 ui_main 在加载时注入

function gnss_page.init(app)
    gnss_app = app
end

-- 将 NMEA 度分格式转换为十进制度
local function nmea_to_dec(deg_str)
    if not deg_str then return nil end
    local d, m = string.match(deg_str, "(%d+).(%d+)")
    if not d then return tonumber(deg_str) end
    return tonumber(d) + tonumber("0." .. m)
end

function gnss_page.draw()
    lcd.clear()
    lcd.setColor(0xFFFF, 0x0000)
    lcd.setFont(lcd.font_opposansm12_chinese)

    lcd.drawStr(80, 10, "GNSS 定位信息", 0x0000)
    lcd.drawLine(10, 30, 310, 30, 0x8410)

    local fixed = gnss_app and gnss_app.is_fixed()
    if fixed then
        lcd.drawStr(20, 40, "定位状态: 已定位", 0x07E0)
    else
        lcd.drawStr(20, 40, "定位状态: 未定位", 0xF800)
    end

    local loc = gnss_app and gnss_app.get_location()
    if loc then
        local lat = nmea_to_dec(loc.lat)
        local lng = nmea_to_dec(loc.lng)
        if lat and lng then
            local lat_dir = loc.lat_dir == "N" and "N" or "S"
            local lng_dir = loc.lng_dir == "E" and "E" or "W"
            lcd.drawStr(20, 60, "纬度: " .. string.format("%.6f", lat) .. " " .. lat_dir, 0x0000)
            lcd.drawStr(20, 78, "经度: " .. string.format("%.6f", lng) .. " " .. lng_dir, 0x0000)
        else
            lcd.drawStr(20, 60, "纬度: " .. (loc.lat or "N/A"), 0x0000)
            lcd.drawStr(20, 78, "经度: " .. (loc.lng or "N/A"), 0x0000)
        end

        local speed = loc.speed
        if speed then
            lcd.drawStr(20, 96, "速度: " .. string.format("%.1f", speed) .. " km/h", 0x0000)
        end

        local course = loc.course
        if course then
            lcd.drawStr(20, 114, "航向: " .. string.format("%.1f", course) .. " 度", 0x0000)
        end

        local date_str = loc.date or ""
        local time_str = loc.time or ""
        if date_str ~= "" or time_str ~= "" then
            lcd.drawStr(20, 132, "时间: " .. date_str .. " " .. time_str, 0x0000)
        end

        -- 显示星数（如果可用）
        if loc.satellites_in_view then
            lcd.drawStr(20, 150, "可见星数: " .. loc.satellites_in_view, 0x0000)
        end
    else
        lcd.drawStr(20, 60, "纬度: N/A", 0x8888)
        lcd.drawStr(20, 78, "经度: N/A", 0x8888)
        lcd.drawStr(20, 96, "速度: N/A", 0x8888)
        lcd.drawStr(20, 114, "航向: N/A", 0x8888)
        lcd.drawStr(20, 132, "等待定位数据...", 0x8888)
    end

    lcd.drawLine(10, 200, 310, 200, 0x8410)
    lcd.drawStr(20, 210, "操作说明:", 0x0000)
    lcd.drawStr(20, 228, "PWR键 - 返回主页", 0x0000)
    lcd.drawStr(20, 246, "BOOT键 - 刷新定位", 0x0000)

    -- 底部提示
    lcd.drawLine(10, 460, 310, 460, 0x8410)
    lcd.drawStr(90, 462, "Air8000 OMI2", 0x0000)
end

function gnss_page.handle_key(key_type, switch_page)
    if key_type == "pwr_up" then
        switch_page("home")
        return true
    elseif key_type == "boot_up" then
        sys.publish("GNSS_REFRESH")
        return true
    end
    return false
end

function gnss_page.on_enter()
    sys.publish("UI_REFRESH")
end

return gnss_page
