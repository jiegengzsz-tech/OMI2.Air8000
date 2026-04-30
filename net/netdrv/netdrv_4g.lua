--[[
@module  netdrv_4g
@summary 4G网卡驱动模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on websocket demo)
@usage
4G网卡驱动模块：
  1. 监听 IP_READY / IP_LOSE 消息
  2. 配置自定义 DNS（阿里云 + 通用DNS）增强稳定性
  3. 默认网卡为 socket.LWIP_GP
]]
local function ip_ready_func(ip, adapter)
    if adapter == socket.LWIP_GP then
        socket.setDNS(adapter, 1, "223.5.5.5")
        socket.setDNS(adapter, 2, "114.114.114.114")
        log.info("netdrv_4g", "IP_READY", socket.localIP(socket.LWIP_GP))
    end
end

local function ip_lose_func(adapter)
    if adapter == socket.LWIP_GP then
        log.warn("netdrv_4g", "IP_LOSE")
    end
end

sys.subscribe("IP_READY",  ip_ready_func)
sys.subscribe("IP_LOSE",  ip_lose_func)
