--[[
@module  lcd_drv
@summary LCD显示驱动模块，基于lcd核心库
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on AirLCD_1000 demo)
@usage
LCD显示驱动功能模块：
  1. 初始化 AirLCD_1000 ST7796 显示屏
  2. 配置 LCD 显示参数和显示缓冲区
  3. 支持 0/90/180/270 度屏幕方向
]]
local lcd_drv = {}

function lcd_drv.init()
    local result = lcd.init("st7796",
        {
            pin_rst = 36,
            pin_pwr = 1,
            port = lcd.HWID_0,
            direction = 0,
            w = 320,
            h = 480,
            xoffset = 0,
            yoffset = 0,
            sleepcmd = 0X10,
            wakecmd = 0X11,
        })

    log.info("lcd.init", result)

    if result then
        lcd.setupBuff(nil, true)
        lcd.autoFlush(false)
    end

    return result
end

return lcd_drv
