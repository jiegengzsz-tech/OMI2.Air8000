--[[
@module  netdrv_wifi
@summary WiFi STA driver with BLE provisioning support
]]

local JSON = json or cjson

local CFG_FILE = "/sd/omi2_wifi.json"
local DEFAULT_WIFI_SSID = "baoliang"
local DEFAULT_WIFI_PASSWORD = "baoliang0804"
local WIFI_EVENT = "WIFI_MGR"
local WIFI_CONNECT_TIMEOUT_MS = 15000
local WIFI_RETRY_DELAY_MS = 5000

local wifi_cfg = {
    ssid = DEFAULT_WIFI_SSID,
    password = DEFAULT_WIFI_PASSWORD,
}

local function load_cfg()
    local f = io.open(CFG_FILE, "rb")
    if not f then
        return
    end

    local txt = f:read("*a")
    f:close()

    local ok, data = pcall(JSON and JSON.decode or function() return nil end, txt)
    if ok and type(data) == "table" then
        wifi_cfg.ssid = tostring(data.ssid or wifi_cfg.ssid or "")
        wifi_cfg.password = tostring(data.password or wifi_cfg.password or "")
    end
end

local function save_cfg()
    local f = io.open(CFG_FILE, "wb")
    if not f then
        log.warn("netdrv_wifi", "save cfg failed", CFG_FILE)
        return false
    end

    local payload = JSON and JSON.encode and JSON.encode(wifi_cfg) or "{}"
    f:write(payload)
    f:close()
    return true
end

local function set_dns(adapter)
    socket.setDNS(adapter, 1, "223.5.5.5")
    socket.setDNS(adapter, 2, "114.114.114.114")
end

local function publish_pair_result(ok, reason)
    sys.publish("WIFI_PAIR_RESULT", ok, reason or "")
end

local function publish_wifi_status()
    local ip = socket.localIP(socket.LWIP_STA)
    local connected = ip and ip ~= "" and ip ~= "0.0.0.0"
    sys.publish("WIFI_STATUS_CHANGED", connected, ip or "")
end

sys.subscribe("IP_READY", function(ip, adapter)
    if adapter == socket.LWIP_STA then
        set_dns(adapter)
        log.info("netdrv_wifi", "WiFi IP_READY", ip)
        sys.publish(WIFI_EVENT, "STA_READY", ip or "")
        publish_wifi_status()
    end
end)

sys.subscribe("IP_LOSE", function(adapter)
    if adapter == socket.LWIP_STA then
        log.warn("netdrv_wifi", "WiFi IP_LOSE")
        sys.publish(WIFI_EVENT, "STA_LOSE")
        publish_wifi_status()
    end
end)

sys.subscribe("WIFI_PAIR", function(ssid, password)
    sys.publish(WIFI_EVENT, "PAIR_REQ", ssid or "", password or "")
end)

sys.subscribe("WIFI_RECONNECT", function()
    sys.publish(WIFI_EVENT, "RECONNECT")
end)

load_cfg()

sys.taskInit(function()
    local pair_in_progress = false

    local function apply_pair_request(ssid, password)
        ssid = tostring(ssid or "")
        password = tostring(password or "")

        if ssid == "" then
            publish_pair_result(false, "empty_ssid")
            return false
        end

        wifi_cfg.ssid = ssid
        wifi_cfg.password = password
        save_cfg()
        pair_in_progress = true
        return true
    end

    local function connect_current_wifi()
        if not wifi_cfg.ssid or wifi_cfg.ssid == "" then
            return false, "no_config"
        end

        log.info("netdrv_wifi", "connect WiFi", wifi_cfg.ssid)
        wlan.disconnect()
        sys.wait(300)
        wlan.connect(wifi_cfg.ssid, wifi_cfg.password)

        while true do
            local ok, action, a1, a2 = sys.waitUntil(WIFI_EVENT, WIFI_CONNECT_TIMEOUT_MS)
            if not ok then
                log.warn("netdrv_wifi", "WiFi connect timeout", wifi_cfg.ssid)
                wlan.disconnect()
                return false, "timeout"
            end

            if action == "STA_READY" then
                log.info("netdrv_wifi", "WiFi connected", a1 or "")
                return true, a1 or ""
            end

            if action == "PAIR_REQ" then
                if apply_pair_request(a1, a2) then
                    log.info("netdrv_wifi", "replace WiFi target", wifi_cfg.ssid)
                end
                wlan.disconnect()
                sys.wait(300)
                wlan.connect(wifi_cfg.ssid, wifi_cfg.password)
            elseif action == "RECONNECT" then
                wlan.disconnect()
                sys.wait(300)
                wlan.connect(wifi_cfg.ssid, wifi_cfg.password)
            end
        end
    end

    sys.wait(3000)
    wlan.init()
    log.info("netdrv_wifi", "wlan.init done")

    while true do
        local ok, result = connect_current_wifi()
        if pair_in_progress then
            publish_pair_result(ok, result)
            pair_in_progress = false
        end

        if ok then
            while true do
                local got, action, a1, a2 = sys.waitUntil(WIFI_EVENT, 60000)
                if not got then
                    publish_wifi_status()
                elseif action == "STA_LOSE" then
                    log.warn("netdrv_wifi", "WiFi lost, retry later")
                    break
                elseif action == "PAIR_REQ" then
                    if apply_pair_request(a1, a2) then
                        log.info("netdrv_wifi", "BLE reprovision", wifi_cfg.ssid)
                        break
                    end
                elseif action == "RECONNECT" then
                    log.info("netdrv_wifi", "manual reconnect")
                    break
                elseif action == "STA_READY" then
                    publish_wifi_status()
                end
            end
        else
            if result == "no_config" then
                log.warn("netdrv_wifi", "WiFi config missing, wait pair request")
                local got, action, a1, a2 = sys.waitUntil(WIFI_EVENT, 60000)
                if got and action == "PAIR_REQ" then
                    apply_pair_request(a1, a2)
                end
            else
                sys.wait(WIFI_RETRY_DELAY_MS)
            end
        end
    end
end)
