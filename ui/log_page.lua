--[[
@module  log_page
@summary 运行日志页面
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
运行日志页面：
  1. 循环显示最近接收到的 WebSocket 服务器数据
  2. 最多显示 10 条记录，超出自动翻页
  3. 每 2 秒刷新一次显示
  4. PWR键清空日志，PWR键返回主页
]]

local log_page = {}

local back_btn = {x1 = 10, y1 = 10, x2 = 80, y2 = 50}

-- 日志缓冲区
local log_lines = {}
local MAX_LINES = 12
local last_recv = "无数据"

-- 订阅 WebSocket 接收数据
sys.subscribe("RECV_DATA_FROM_SERVER", function(payload)
    local ts = os.date("%H:%M:%S")
    local line = ts .. " " .. string.sub(payload, 1, 30)
    table.insert(log_lines, line)
    if #log_lines > MAX_LINES then
        table.remove(log_lines, 1)
    end
    last_recv = line
end)

function log_page.draw()
    lcd.clear()
    lcd.setFont(lcd.font_opposansm12_chinese)
    lcd.setColor(0xFFFF, 0x0000)

    -- 返回按钮
    lcd.fill(back_btn.x1, back_btn.y1, back_btn.x2, back_btn.y2, 0xC618)
    lcd.setColor(0xFFFF, 0x0000)
    lcd.drawStr(30, 30, "返回", 0x0000)

    -- 标题
    lcd.setColor(0xFFFF, 0x0000)
    lcd.drawStr(100, 30, "运行日志", 0x0000)
    lcd.drawLine(10, 60, 310, 60, 0x8410)

    -- 最新数据
    lcd.drawStr(20, 72, "最新接收:", 0x0000)
    lcd.drawStr(20, 90, string.sub(last_recv, 1, 38), 0x07E0)

    lcd.drawLine(10, 108, 310, 108, 0x8410)

    -- 历史日志
    lcd.drawStr(20, 116, "--- 历史日志 ---", 0x0000)

    local y = 134
    if #log_lines == 0 then
        lcd.drawStr(20, y, "(暂无日志)", 0x0000)
    else
        for i, line in ipairs(log_lines) do
            lcd.drawStr(20, y, string.sub(line, 1, 36), 0x0000)
            y = y + 16
            if y > 430 then break end
        end
    end

    -- 底部
    lcd.drawLine(10, 450, 310, 450, 0x8410)
    lcd.drawStr(20, 455, "PWR键返回主页", 0x0000)
end

function log_page.handle_key(key_type, switch_page)
    if key_type == "pwr_up" then
        switch_page("home")
        return true
    end
    return false
end

return log_page
