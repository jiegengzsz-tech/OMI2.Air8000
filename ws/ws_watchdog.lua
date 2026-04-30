--[[
@module  ws_watchdog
@summary WebSocket 网络看门狗模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on websocket demo)
@usage
WebSocket 网络看门狗模块：
  1. 等待外部喂狗（FEED_NETWORK_WATCHDOG 消息）
  2. 超时时间 3 分钟（180秒）
  3. 超时后重启系统（rtos.reboot）
  4. 喂狗时机：
       - 收到服务器数据时
       - 心跳发送成功时
       - WebSocket 连接成功时
]]
sys.taskInit(function()
    while true do
        if not sys.waitUntil("FEED_NETWORK_WATCHDOG", 180000) then
            log.error("网络看门狗", "超时，准备重启...")
            sys.wait(3000)
            rtos.reboot()
        end
    end
end)
