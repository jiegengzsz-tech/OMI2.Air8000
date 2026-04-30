--[[
@module  ws_wifi_timer
@summary WiFi WebSocket 定时心跳模块
@version 1.4
@date    2026.04.10
]]

sys.taskInit(function()
    local counter = 1
    log.info("WiFi心跳", "task启动")
    while true do
        -- 等待 WiFi WS 连接成功
        log.info("WiFi心跳", "等待连接", wifi_ws_status)
        while wifi_ws_status ~= "已连接" do
            sys.wait(2000)
        end
        log.info("WiFi心跳", "检测到已连接，3秒后开始心跳")
        sys.wait(3000)

        while wifi_ws_status == "已连接" do
            local ping_data = json.encode({
                type = "ping",
                timestamp = os.time(),
                seq = counter,
            })
            log.info("WiFi心跳", "发送", counter, #ping_data)
            sys.publish("WIFI_SEND_DATA_REQ", "wifi_timer", ping_data)
            counter = counter + 1
            sys.wait(10000)
        end

        log.info("WiFi心跳", "连接断开，停止心跳")
    end
end)
