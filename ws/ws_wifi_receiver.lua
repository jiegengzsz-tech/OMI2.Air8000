--[[
@module  ws_wifi_receiver
@summary WiFi WebSocket 数据接收模块
@version 1.0
@date    2026.03.27
@author  AI Assistant
@usage
WiFi WebSocket 数据接收模块：
  1. 接收服务器下发数据（支持分片）
  2. 组包完成后尝试 JSON 解析
  3. 通过 WIFI_RECV_DATA_FROM_SERVER 消息分发到 UI 层
  4. 收到数据时喂狗
]]
local ws_wifi_receiver = {}

local recv_buf = ""

function ws_wifi_receiver.proc(data, fin, opcode)
    log.info("WiFi-WS接收", "收到数据", data, "fin=" .. fin, "opcode=" .. opcode)

    sys.publish("FEED_NETWORK_WATCHDOG")
    recv_buf = recv_buf .. data

    if fin == 1 and #recv_buf > 0 then
        local payload = recv_buf
        recv_buf = ""

        local json_data, ok = json.decode(payload)
        if ok and type(json_data) == "table" then
            log.info("WiFi-WS接收", "JSON数据", json.encode(json_data))
        else
            log.info("WiFi-WS接收", "原始数据", payload)
        end

        sys.publish("WIFI_RECV_DATA_FROM_SERVER", payload)
    end
end

return ws_wifi_receiver
