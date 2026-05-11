--[[
@module  ws_main
@summary 4G WebSocket main loop
]]

local ws_receiver = require "ws_receiver"
local ws_sender = require "ws_sender"

ws_status = "init"

local SERVER_URL = "wss://echo.airtun.air32.cn/ws/echo"
local TASK_NAME = "ws_main"

local function ws_event_cb(ws, event, data, fin, opcode)
    log.info("ws_main", "event", event, data, fin, opcode)

    if event == "conack" then
        ws_status = "connected"
        sys.publish("WS_STATUS_CHANGED")
        sys.sendMsg(TASK_NAME, "WS_EVENT", "CONNECT", true)
        sys.publish("FEED_NETWORK_WATCHDOG")
    elseif event == "recv" then
        ws_receiver.proc(data, fin, opcode)
    elseif event == "sent" then
        sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "SEND_OK", data)
    elseif event == "disconnect" then
        ws_status = "disconnected"
        sys.publish("WS_STATUS_CHANGED")
        sys.sendMsg(TASK_NAME, "WS_EVENT", "DISCONNECTED", false)
    elseif event == "error" then
        log.error("ws_main", "error", data)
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
        ws_status = "wait_network"
        sys.publish("WS_STATUS_CHANGED")
        while not socket.adapter(socket.dft()) do
            log.warn("ws_main", "wait network ready", socket.dft())
            sys.waitUntil("IP_READY")
        end
        log.info("ws_main", "network ready", socket.dft())

        sys.cleanMsg(TASK_NAME)

        ::reconnect::
        sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "DISCONNECTED")

        if ws_client then
            ws_client:close()
            ws_client = nil
        end

        ws_status = "connecting"
        sys.publish("WS_STATUS_CHANGED")
        ws_client = websocket.create(nil, SERVER_URL)
        if not ws_client then
            ws_status = "create_failed"
            sys.publish("WS_STATUS_CHANGED")
            log.error("ws_main", "create failed")
            sys.wait(5000)
            goto reconnect
        end

        ws_client:on(ws_event_cb)

        local ok = ws_client:connect()
        if not ok then
            ws_status = "connect_failed"
            sys.publish("WS_STATUS_CHANGED")
            log.error("ws_main", "connect failed")
            goto reconnect
        end

        while true do
            local result, event, param1, param2 = sys.waitUntil(TASK_NAME, 30000)
            if result then
                log.info("ws_main", "message", event, param1)

                if event == "WS_EVENT" and param1 == "CONNECT" then
                    if param2 then
                        log.info("ws_main", "connect ok")
                        sys.sendMsg(ws_sender.TASK_NAME, "WS_EVENT", "CONNECT_OK", ws_client)
                    else
                        break
                    end
                elseif event == "WS_EVENT" and (param1 == "DISCONNECTED" or param1 == "ERROR") then
                    break
                end
            end
        end

        log.info("ws_main", "reconnect in 5s")
        sys.wait(5000)
    end
end)
