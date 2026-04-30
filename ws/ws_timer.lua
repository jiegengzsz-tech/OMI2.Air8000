--[[
@module  ws_timer
@summary WebSocket 定时心跳模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on websocket demo)
@usage
WebSocket 定时心跳模块：
  1. 每 5 秒通过 SEND_DATA_REQ 发送一个自增数字作为心跳
  2. 心跳数据用于维持 WebSocket 长连接
  3. 与 UI 层共享系统状态（网络就绪、连接状态）
]]
local counter = 1

local function send_heartbeat()
    sys.publish("SEND_DATA_REQ", "timer", tostring(counter), {
        func = function(result, para)
            log.info("心跳回调", result, para)
            sys.timerStart(send_heartbeat, 5000)
        end,
        para = "heartbeat_" .. counter
    })
    counter = counter + 1
end

sys.timerStart(send_heartbeat, 5000)
