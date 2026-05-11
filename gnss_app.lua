--[[
@module  gnss_app
@summary GNSS 应用模块（适配 OMI2 项目）
@version 1.0
@date    2026.03.29
@usage
使用 exgnss 扩展库管理 GNSS，订阅 GNSS_STATE 消息，
配合 ui/gnss_page.lua 在屏幕上显示定位信息。
]]

local gnss_app = {}

local exgnss = nil
local AGPS_ENABLED = _G.omi2_agps_enabled == true

-- 定位结果缓存，供 UI 页面读取
gnss_app.location = nil
gnss_app.fixed = false

local function setup()
    local opts = {
        gnssmode   = 1,        -- 1=全星座定位，2=单北斗
        agps_enable = true,    -- AGPS 辅助定位，开启后定位更快
        debug      = false,
    }
    opts.agps_enable = AGPS_ENABLED
    log.info("GNSS", "setup agps", AGPS_ENABLED and 1 or 0)
    exgnss.setup(opts)
end

function gnss_app.start()
    -- 以 DEFAULT 模式打开 GNSS，持续运行直到手动关闭
    exgnss.open(exgnss.DEFAULT, {tag = "omizz_gnss", cb = function(tag)
        log.info("GNSS", "定位成功", tag)
    end})
    log.info("GNSS", "已启动 DEFAULT 模式")
end

function gnss_app.stop()
    exgnss.close(exgnss.DEFAULT, {tag = "omizz_gnss"})
    log.info("GNSS", "已关闭")
end

-- 供 UI 调用的查询接口
function gnss_app.get_location()
    return gnss_app.location
end

function gnss_app.is_fixed()
    return gnss_app.fixed
end

function gnss_app.init()
    -- exgnss 由 main.lua 在 gnss_app 之前 require
    exgnss = _G.exgnss
    setup()

    -- 订阅 GNSS 状态事件，实时更新缓存
    sys.subscribe("GNSS_STATE", function(event, ticks)
        if event == "FIXED" then
            gnss_app.fixed = true
            gnss_app.location = exgnss.rmc(2)
            sys.publish("GNSS_FIXED")
        elseif event == "LOSE" then
            gnss_app.fixed = false
            sys.publish("GNSS_LOSE")
        elseif event == "CLOSE" then
            gnss_app.fixed = false
            sys.publish("GNSS_CLOSED")
        end
    end)

    gnss_app.start()
end

return gnss_app
