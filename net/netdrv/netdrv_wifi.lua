--[[
@module  netdrv_wifi
@summary WiFi STA 网卡驱动模块
@version 1.1
@date    2026.04.10
@usage
WiFi STA 网卡驱动模块：
  1. 使用 wlan 库手动初始化并连接 WiFi
  2. 监听 IP_READY / IP_LOSE 消息（仅 socket.LWIP_STA）
  3. 配置自定义 DNS
  4. 支持 2.4G WiFi（不支持 5G）
  5. 断线自动重连
]]

-- WiFi 配置
local WIFI_SSID     = "baoliang"
local WIFI_PASSWORD = "baoliang0804"

local function ip_ready_func(ip, adapter)
    if adapter == socket.LWIP_STA then
        socket.setDNS(adapter, 1, "223.5.5.5")
        socket.setDNS(adapter, 2, "114.114.114.114")
        log.info("netdrv_wifi", "WiFi IP_READY", ip)
    end
end

local function ip_lose_func(adapter)
    if adapter == socket.LWIP_STA then
        log.warn("netdrv_wifi", "WiFi IP_LOSE")
    end
end

sys.subscribe("IP_READY", ip_ready_func)
sys.subscribe("IP_LOSE",  ip_lose_func)

-- WiFi 连接任务
sys.taskInit(function()
    sys.wait(3000)  -- 等待系统稳定

    -- 初始化 WiFi
    wlan.init()
    log.info("netdrv_wifi", "wlan.init 完成")

    while true do
        -- 连接 WiFi
        log.info("netdrv_wifi", "连接WiFi", WIFI_SSID)
        wlan.connect(WIFI_SSID, WIFI_PASSWORD)

        -- 等待获取 IP，超时 15 秒
        local ok = sys.waitUntil("IP_READY", 15000)
        if ok then
            local ip = socket.localIP(socket.LWIP_STA)
            log.info("netdrv_wifi", "WiFi连接成功", ip)
            -- 等待断线事件
            sys.waitUntil("IP_LOSE")
            log.warn("netdrv_wifi", "WiFi断线，5秒后重连")
        else
            log.warn("netdrv_wifi", "WiFi连接超时，5秒后重试")
            wlan.disconnect()
        end

        sys.wait(5000)
    end
end)
