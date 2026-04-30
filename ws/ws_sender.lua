--[[
@module  ws_sender
@summary WebSocket 数据发送模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on websocket demo)
@usage
WebSocket 数据发送模块：
  1. 订阅 SEND_DATA_REQ 消息，将数据压入发送队列
  2. 维护发送队列，按序发送数据到服务器
  3. 连接断开时丢弃未发送数据并通知回调
  4. 心跳数据（纯数字）发送成功时喂狗
]]
local ws_sender = {}

local send_queue = {}

ws_sender.TASK_NAME_PREFIX = "ws_"
ws_sender.TASK_NAME = ws_sender.TASK_NAME_PREFIX .. "sender"

local function send_item(ws_client)
    while #send_queue > 0 do
        local item = table.remove(send_queue, 1)

        if not ws_client or not ws_client:ready() then
            log.warn("WS发送", "连接未就绪")
            if item.cb and item.cb.func then
                item.cb.func(false, item.cb.para)
            end
            sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "DISCONNECTED")
            return nil
        end

        local ok = ws_client:send(item.data)
        if ok then
            log.info("WS发送", "成功 长度", #item.data)
            if item.cb and item.cb.func then
                item.cb.func(true, item.cb.para)
            end
            -- 心跳（纯数字）发送成功，喂狗
            if item.data:match("^%d+$") then
                sys.publish("FEED_NETWORK_WATCHDOG")
            end
            return item
        else
            log.warn("WS发送", "失败")
            if item.cb and item.cb.func then
                item.cb.func(false, item.cb.para)
            end
            sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "DISCONNECTED")
            return nil
        end
    end
    return nil
end

local function send_req_handler(tag, data, cb)
    local s = (type(data) == "string") and data or tostring(data)
    log.info("WS发送请求", tag, "长度", #s)
    table.insert(send_queue, {data = s, cb = cb})
    sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "SEND_REQ")
end

sys.subscribe("SEND_DATA_REQ", send_req_handler)

sys.taskInit(function()
    local ws_client = nil

    while true do
        local event = sys.waitUntil(ws_sender.TASK_NAME)
        log.info("WS发送任务", event[1], event[2])

        if event[1] == "WS_EVENT" and event[2] == "CONNECT_OK" then
            ws_client = event[3]
            while #send_queue > 0 do
                if not send_item(ws_client) then break end
            end

        elseif event[1] == "WS_EVENT" and event[2] == "SEND_REQ" then
            if ws_client then
                send_item(ws_client)
            end

        elseif event[1] == "WS_EVENT" and event[2] == "SEND_OK" then
            if ws_client then
                send_item(ws_client)
            end

        elseif event[1] == "WS_EVENT" and event[2] == "DISCONNECTED" then
            ws_client = nil
            while #send_queue > 0 do
                local item = table.remove(send_queue, 1)
                if item.cb and item.cb.func then
                    item.cb.func(false, item.cb.para)
                end
            end
        end
    end
end)

return ws_sender
