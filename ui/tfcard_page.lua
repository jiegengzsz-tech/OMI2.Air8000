--[[
@module  tfcard_page
@summary TF卡信息页面
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
TF卡信息页面：
  1. 显示 TF卡挂载状态
  2. 显示总容量、剩余空间
  3. 列出 /sd 目录下的文件
  4. PWR键返回主页
]]

local tfcard_page = {}

local back_btn = {x1 = 10, y1 = 10, x2 = 80, y2 = 50}

function tfcard_page.draw()
    lcd.clear()
    lcd.setFont(lcd.font_opposansm12_chinese)
    lcd.setColor(0xFFFF, 0x0000)

    -- 返回按钮
    lcd.fill(back_btn.x1, back_btn.y1, back_btn.x2, back_btn.y2, 0xC618)
    lcd.setColor(0xFFFF, 0x0000)
    lcd.drawStr(30, 30, "返回", 0x0000)

    -- 标题
    lcd.setColor(0xFFFF, 0x0000)
    lcd.drawStr(110, 30, "TF卡信息", 0x0000)
    lcd.drawLine(10, 60, 310, 60, 0x8410)

    -- 挂载状态
    local mounted = tfcard_app and tfcard_app.is_mounted()
    if mounted then
        lcd.drawStr(20, 72, "状态: 已挂载", 0x07E0)
    else
        lcd.drawStr(20, 72, "状态: 未挂载", 0xF800)
    end

    -- 容量信息
    if mounted then
        local info = tfcard_app and tfcard_app.get_info()
        if info then
            local total_mb = math.floor(info.total_kb / 1024)
            local free_mb  = math.floor(info.free_kb / 1024)
            local used_mb  = total_mb - free_mb
            local pct = (total_mb > 0) and math.floor(free_mb * 100 / total_mb) or 0

            lcd.drawStr(20, 90, "总容量: " .. total_mb .. " MB", 0x0000)
            lcd.drawStr(20, 108, "已  用: " .. used_mb  .. " MB", 0x0000)
            lcd.drawStr(20, 126, "剩余空间: " .. free_mb .. " MB", 0x0000)
            lcd.drawStr(20, 144, "可用比例: " .. pct .. "%", 0x0000)

            -- 进度条
            lcd.drawLine(20, 162, 290, 162, 0x8410)
            lcd.fill(20, 168, 290, 180, 0x8410)
            local used_w = math.floor((total_mb - free_mb) * 270 / total_mb)
            lcd.fill(20, 168, 20 + used_w, 180, 0x07E0)
        end
    end

    lcd.drawLine(10, 192, 310, 192, 0x8410)

    -- 文件列表
    lcd.drawStr(20, 200, "--- 文件列表 ---", 0x0000)

    if mounted then
        local ret, files = io.lsdir("/sd", 10, 0)
        if ret and files then
            local y = 218
            for i, f in ipairs(files) do
                if y > 440 then break end
                local name = f.name
                local t = f.type == 1 and "[DIR] " or "[FILE]"
                local size_str = ""
                if f.type ~= 1 and f.size then
                    size_str = " (" .. f.size .. "B)"
                end
                lcd.drawStr(20, y, t .. name .. size_str, 0x0000)
                y = y + 16
            end
            if #files == 0 then
                lcd.drawStr(20, y, "(空目录)", 0x0000)
            end
        else
            lcd.drawStr(20, 218, "读取目录失败", 0xF800)
        end
    end

    -- 操作提示
    lcd.drawLine(10, 455, 310, 455, 0x8410)
    lcd.drawStr(20, 458, "PWR键返回主页", 0x0000)
end

function tfcard_page.handle_key(key_type, switch_page)
    if key_type == "pwr_up" then
        switch_page("home")
        return true
    end
    return false
end

return tfcard_page
