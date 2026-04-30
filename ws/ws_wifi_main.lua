--[[
@module  ws_wifi_main
@summary WiFi WebSocket 主逻辑模块
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
WiFi WebSocket 长连接核心模块（与 ws_main.lua 并行运行）：
  1. 等待 WiFi IP_READY，确保网络就绪
  2. 创建 WebSocket 客户端并连接服务器
  3. 处理连接/断开/异常事件，自动重连
  4. 事件通过消息分发到 wifi_sender 和 wifi_receiver
]]
local ws_wifi_receiver = require "ws_wifi_receiver"
local ws_wifi_sender   = require "ws_wifi_sender"

-- 全局 WiFi WebSocket 状态，供 UI 层读取
wifi_ws_status = "初始化"

local SERVER_HOST = "ws://192.168.7.31:9009/ws?uuid="

local TASK_NAME = "ws_wifi_main"

-- 获取设备唯一标识
local function get_device_uuid()
    return mobile.imei() or "unknown"
end

local function ws_wifi_event_cb(ws, event, data, fin, opcode)
    log.info("WiFi-WS事件", event, data, fin, opcode)

    if event == "conack" then
        wifi_ws_status = "已连接"
        sys.publish("WIFI_WS_STATUS_CHANGED")
        sys.publish(TASK_NAME, "WIFI_WS_EVENT", "CONNECT", true)
        sys.publish("FEED_NETWORK_WATCHDOG")

    elseif event == "recv" then
        ws_wifi_receiver.proc(data, fin, opcode)

    elseif event == "sent" then
        sys.publish(ws_wifi_sender.TASK_NAME, "WIFI_WS_EVENT", "SEND_OK", data)

    elseif event == "disconnect" then
        wifi_ws_status = "已断开"
        sys.publish("WIFI_WS_STATUS_CHANGED")
        sys.publish(TASK_NAME, "WIFI_WS_EVENT", "DISCONNECTED", false)

    elseif event == "error" then
        log.error("WiFi-WS错误", data)
        if data == "connect" then
            sys.publish(TASK_NAME, "WIFI_WS_EVENT", "CONNECT", false)
        else
            sys.publish(TASK_NAME, "WIFI_WS_EVENT", "ERROR")
        end
    end
end

sys.taskInit(function()
    local ws_client = nil

    while true do
        -- 等待 WiFi 网络就绪
        wifi_ws_status = "等待WiFi..."
        sys.publish("WIFI_WS_STATUS_CHANGED")
        while not socket.adapter(socket.LWIP_STA) do
            log.warn("WiFi-WS主任务", "等待WiFi就绪")
            sys.waitUntil("IP_READY")
        end
        log.info("WiFi-WS主任务", "WiFi就绪", socket.localIP(socket.LWIP_STA))

        sys.cleanMsg(TASK_NAME)

        ::reconnect::
        sys.publish(ws_wifi_sender.TASK_NAME, "WIFI_WS_EVENT", "DISCONNECTED")

        if ws_client then
            ws_client:close()
            ws_client = nil
        end

        -- 创建 WebSocket 客户端
        wifi_ws_status = "连接中..."
        sys.publish("WIFI_WS_STATUS_CHANGED")
        local uuid = get_device_uuid()
        local server_url = SERVER_HOST .. uuid
        log.info("WiFi-WS主任务", "连接", server_url)
        ws_client = websocket.create(socket.LWIP_STA, server_url)
        if not ws_client then
            wifi_ws_status = "连接失败"
            sys.publish("WIFI_WS_STATUS_CHANGED")
            log.error("WiFi-WS主任务", "创建失败")
            sys.wait(5000)
            goto reconnect
        end

        -- 尝试设置额外的headers
        if ws_client.headers then
            ws_client:headers({["X-UUID"] = uuid})
        end

        ws_client:on(ws_wifi_event_cb)

        local ok = ws_client:connect()
        if not ok then
            wifi_ws_status = "连接失败"
            sys.publish("WIFI_WS_STATUS_CHANGED")
            log.error("WiFi-WS主任务", "连接失败")
            goto reconnect
        end

        -- 事件循环
        while true do
            local result, event, param1, param2 = sys.waitUntil(TASK_NAME, 30000)
            if not result then
                -- 超时，继续等待
            else
                log.info("WiFi-WS主任务收到", event, param1)
                if event == "WIFI_WS_EVENT" and param1 == "CONNECT" then
                    if param2 then
                        log.info("WiFi-WS主任务", "连接成功")
                        sys.publish(ws_wifi_sender.TASK_NAME, "WIFI_WS_EVENT", "CONNECT_OK", ws_client)
                    else
                        break
                    end
                elseif event == "WIFI_WS_EVENT" and (param1 == "DISCONNECTED" or param1 == "ERROR") then
                    break
                end
            end
        end

        log.info("WiFi-WS主任务", "5秒后重连...")
        sys.wait(5000)
    end
end)
