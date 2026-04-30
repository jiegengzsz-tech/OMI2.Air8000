--[[
@module  ws_main
@summary WebSocket 主逻辑模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on websocket demo)
@usage
WebSocket 长连接核心模块：
  1. 等待 IP_READY，确保 4G 网络就绪
  2. 创建 WebSocket 客户端并连接服务器
  3. 处理连接/断开/异常事件，自动重连
  4. 事件通过消息分发到 sender 和 receiver
]]
local ws_receiver = require "ws_receiver"
local ws_sender   = require "ws_sender"

-- 全局 WebSocket 状态，供 UI 层读取
ws_status = "初始化"

local SERVER_URL = "wss://echo.airtun.air32.cn/ws/echo"

local TASK_NAME = "ws_main"

local function ws_event_cb(ws, event, data, fin, opcode)
    log.info("WS事件", event, data, fin, opcode)

    if event == "conack" then
        ws_status = "已连接"
        sys.publish("WS_STATUS_CHANGED")
        sys.sendMsg(TASK_NAME, "WS_EVENT", "CONNECT", true)
        sys.publish("FEED_NETWORK_WATCHDOG")

    elseif event == "recv" then
        ws_receiver.proc(data, fin, opcode)

    elseif event == "sent" then
        sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "SEND_OK", data)

    elseif event == "disconnect" then
        ws_status = "已断开"
        sys.publish("WS_STATUS_CHANGED")
        sys.sendMsg(TASK_NAME, "WS_EVENT", "DISCONNECTED", false)

    elseif event == "error" then
        log.error("WS错误", data)
        if data == "connect" then
            sys.sendMsg(TASK_NAME, "WS_EVENT", "CONNECT", false)
        else
            sys.sendMsg(TASK_NAME, "WS_EVENT", "ERROR")
        end
    end
end

sys.taskInit(function()
    local ws_client = nil

    while true do
        -- 等待 4G 网络就绪
        ws_status = "等待网络..."
        sys.publish("WS_STATUS_CHANGED")
        while not socket.adapter(socket.dft()) do
            log.warn("WS主任务", "等待网络就绪", socket.dft())
            sys.waitUntil("IP_READY")
        end
        log.info("WS主任务", "网络就绪", socket.dft())

        sys.cleanMsg(TASK_NAME)

        ::reconnect::
        sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "DISCONNECTED")

        if ws_client then
            ws_client:close()
            ws_client = nil
        end

        -- 创建 WebSocket 客户端
        ws_status = "连接中..."
        sys.publish("WS_STATUS_CHANGED")
        ws_client = websocket.create(nil, SERVER_URL)
        if not ws_client then
            ws_status = "连接失败"
            sys.publish("WS_STATUS_CHANGED")
            log.error("WS主任务", "创建失败")
            sys.wait(5000)
            goto reconnect
        end

        ws_client:on(ws_event_cb)

        local ok = ws_client:connect()
        if not ok then
            ws_status = "连接失败"
            sys.publish("WS_STATUS_CHANGED")
            log.error("WS主任务", "连接失败")
            goto reconnect
        end

        -- 事件循环
        while true do
            local ev = sys.waitUntil(TASK_NAME)
            log.info("WS主任务收到", ev[1], ev[2])

            if ev[1] == "WS_EVENT" and ev[2] == "CONNECT" then
                if ev[3] then
                    log.info("WS主任务", "连接成功")
                    sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "CONNECT_OK", ws_client)
                else
                    break
                end
            elseif ev[1] == "WS_EVENT" and (ev[2] == "DISCONNECTED" or ev[2] == "ERROR") then
                break
            end
        end

        log.info("WS主任务", "5秒后重连...")
        sys.wait(5000)
    end
end)
