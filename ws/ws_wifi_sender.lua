--[[
@module  ws_wifi_sender
@summary WiFi WebSocket 数据发送模块
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
WiFi WebSocket 数据发送模块：
  1. 订阅 WIFI_SEND_DATA_REQ 消息，将数据压入发送队列
  2. 维护发送队列，按序发送数据到服务器
  3. 连接断开时丢弃未发送数据并通知回调
  4. 心跳数据（纯数字）发送成功时喂狗
]]
local ws_wifi_sender = {}

local send_queue = {}

ws_wifi_sender.TASK_NAME_PREFIX = "wifi_"
ws_wifi_sender.TASK_NAME = ws_wifi_sender.TASK_NAME_PREFIX .. "sender"

local function send_item(ws_client)
    while #send_queue > 0 do
        local item = table.remove(send_queue, 1)

        if not ws_client or not ws_client:ready() then
            log.warn("WiFi-WS发送", "连接未就绪")
            if item.cb and item.cb.func then
                item.cb.func(false, item.cb.para)
            end
            sys.publish(ws_wifi_sender.TASK_NAME, "WIFI_WS_EVENT", "DISCONNECTED")
            return nil
        end

        local ok = ws_client:send(item.data)
        if ok then
            log.info("WiFi-WS发送", "成功 长度", #item.data)
            if item.cb and item.cb.func then
                item.cb.func(true, item.cb.para)
            end
            if item.data:match("^%d+$") then
                sys.publish("FEED_NETWORK_WATCHDOG")
            end
            return item
        else
            log.warn("WiFi-WS发送", "失败")
            if item.cb and item.cb.func then
                item.cb.func(false, item.cb.para)
            end
            sys.publish(ws_wifi_sender.TASK_NAME, "WIFI_WS_EVENT", "DISCONNECTED")
            return nil
        end
    end
    return nil
end

local function send_req_handler(tag, data, cb)
    local s = (type(data) == "string") and data or tostring(data)
    log.info("WiFi-WS发送请求", tag, "长度", #s)
    table.insert(send_queue, {data = s, cb = cb})
    sys.publish(ws_wifi_sender.TASK_NAME, "WIFI_WS_EVENT", "SEND_REQ")
end

sys.subscribe("WIFI_SEND_DATA_REQ", send_req_handler)

sys.taskInit(function()
    local ws_client = nil

    while true do
        local result, event, param1, param2 = sys.waitUntil(ws_wifi_sender.TASK_NAME)
        if result then
            log.info("WiFi-WS发送任务", event, param1)

            if event == "WIFI_WS_EVENT" and param1 == "CONNECT_OK" then
                ws_client = param2
                while #send_queue > 0 do
                    if not send_item(ws_client) then break end
                end

            elseif event == "WIFI_WS_EVENT" and param1 == "SEND_REQ" then
                if ws_client then
                    send_item(ws_client)
                end

            elseif event == "WIFI_WS_EVENT" and param1 == "SEND_OK" then
                if ws_client then
                    send_item(ws_client)
                end

            elseif event == "WIFI_WS_EVENT" and param1 == "DISCONNECTED" then
                ws_client = nil
                while #send_queue > 0 do
                    local item = table.remove(send_queue, 1)
                    if item.cb and item.cb.func then
                        item.cb.func(false, item.cb.para)
                    end
                end
            end
        end
    end
end)

return ws_wifi_sender
