--[[
@module  ble_bind
@summary BLE 设备绑定模块（基于 Air8000 BLE peripheral 例程）
@version 2.0
@date    2026.04.21
@usage
通过 BLE peripheral 模式接收手机 APP 下发的 WiFi 配网信息，完成设备绑定。
协议：手机 → 设备 [0x7E][0x01][SSID_LEN][SSID][PWD_LEN][PWD]
回复：设备 → 手机 AI-{"status":N}
  0=配网成功  1=配网中  2=失败  3=未找到SSID  4=密码错误
  5=WiFi连接成功  8=当前WiFi状态查询

依赖 Air8000 的 bluetooth + ble 库（非 nimble）
]]

local bind = {}

-- 配置
local BLE_NAME = "AIWB-8888(BLE)"
local SERVICE_UUID = "AE80"       -- 主配网服务
local CHAR_WRITE_UUID = "AE81"   -- APP 写入（配网数据）
local CHAR_NOTIFY_UUID = "AE82"  -- 设备 Notify（状态回复）
local SERVICE2_UUID = "AE00"     -- 第二服务
local CHAR_SN_UUID = "AE03"      -- SN Notify

-- 持久化
local BIND_FILE = "/sd/bind_info.json"
local bind_info = { is_bound = false, phone_mac = "", ssid = "" }

-- 设备 SN（与 WS 连接的 UUID 一致）
local DEVICE_SN = "H11NR25788888888"

-- 运行时状态
local bluetooth_device = nil
local ble_device = nil
local is_connected = false
local pair_mode = false
local rx_buf = ""

-- ========== 持久化 ==========
local function load_bind_info()
    local f = io.open(BIND_FILE, "rb")
    if not f then return end
    local txt = f:read("*a")
    f:close()
    local ok, t = pcall(json.decode, txt)
    if ok and type(t) == "table" then
        bind_info.is_bound = t.is_bound == true
        bind_info.phone_mac = tostring(t.phone_mac or "")
        bind_info.ssid = tostring(t.ssid or "")
    end
end

local function save_bind_info()
    local f = io.open(BIND_FILE, "wb")
    if not f then
        log.warn("ble_bind", "save bind info failed", BIND_FILE)
        return false
    end
    f:write(json.encode(bind_info))
    f:close()
    return true
end

-- ========== BLE 回复 ==========
local function send_notify(data)
    if not ble_device or not is_connected then return end
    local params = {
        uuid_service = string.fromHex(SERVICE_UUID),
        uuid_characteristic = string.fromHex(CHAR_NOTIFY_UUID),
    }
    ble_device:write_notify(params, data)
end

local function send_status(status, extra)
    local msg = string.format('AI-{"status":%d}', status)
    if extra then msg = msg .. "-" .. extra end
    send_notify(msg)
    log.info("ble_bind", "回复状态:", status)
end

-- ========== 配网数据解析 ==========
local function parse_pair_data(data)
    rx_buf = rx_buf .. data
    if #rx_buf < 3 then return nil end
    if rx_buf:byte(1) ~= 0x7E or rx_buf:byte(2) ~= 0x01 then
        rx_buf = ""
        return nil
    end
    local ssid_len = rx_buf:byte(3)
    if #rx_buf < 3 + ssid_len + 1 then return nil end
    local pwd_len = rx_buf:byte(3 + ssid_len + 1)
    local total = 3 + ssid_len + 1 + pwd_len
    if #rx_buf < total then return nil end
    local ssid = rx_buf:sub(4, 3 + ssid_len)
    local pwd = rx_buf:sub(3 + ssid_len + 2, total)
    rx_buf = ""
    return ssid, pwd
end

-- ========== WiFi 连接（通过消息通知 netdrv_wifi）==========
local function connect_wifi(ssid, pwd)
    log.info("ble_bind", "配网WiFi:", ssid)
    send_status(1)  -- 配网中

    -- 通知 WiFi 模块切换连接
    sys.publish("WIFI_PAIR", ssid, pwd)

    -- 等待结果
    local ok, result = sys.waitUntil("WIFI_PAIR_RESULT", 25000)
    log.info("ble_bind", "配网结果: ok=", tostring(ok), "result=", tostring(result))
    if ok then
        log.info("ble_bind", "配网成功")
        send_status(5)  -- WiFi连接成功

        -- 发送完整绑定回复：AI-{"status":0}-SN-版本号
        sys.wait(200)
        local sn = DEVICE_SN
        local version = VERSION or "001.000.000"
        local bind_reply = string.format('AI-{"status":0}-%s-%s-%s', sn, sn, version)
        send_notify(bind_reply)
        log.info("ble_bind", "发送绑定回复:", bind_reply)

        bind_info.is_bound = true
        bind_info.ssid = ssid
        save_bind_info()
        sys.publish("DEVICE_BOUND")
    else
        log.warn("ble_bind", "配网失败")
        send_status(2)  -- 失败
    end
end

-- ========== BLE 写入处理 ==========
local ccc_handled = false

local function on_write(service_uuid, char_uuid, data)
    if not data or #data == 0 then return end
    log.info("ble_bind", "收到写入:", #data, "字节, char:", char_uuid, "hex:", data:toHex())

    local cmd = data:byte(1)
    local sub = #data >= 2 and data:byte(2) or 0

    if cmd == 0x7E and sub == 0x01 then
        -- 配网数据
        rx_buf = ""
        local ssid, pwd = parse_pair_data(data)
        if ssid and pwd then
            sys.taskInit(function() connect_wifi(ssid, pwd) end)
        end
    elseif cmd == 0x7E and sub == 0x03 then
        -- 设备类型
        local dev_type = data:byte(3)
        log.info("ble_bind", "连接设备:", dev_type == 1 and "Android" or "iOS")
        -- 收到设备类型后回复 WiFi 状态
        sys.taskInit(function()
            sys.wait(100)
            local wifi_ok = socket.adapter(socket.LWIP_STA) and "1" or "0"
            send_status(8, wifi_ok)
        end)
    elseif cmd == 0x7E and sub == 0x00 and #data >= 3 and data:byte(3) == 0x02 then
        -- 心跳包
        log.info("ble_bind", "BLE 心跳")
    elseif cmd ~= 0x7E then
        -- 非协议数据（可能是 CCC 写入或分包数据）
        if not ccc_handled then
            -- 首次非协议写入视为 CCC 启用，回复 SN 和 WiFi 状态
            ccc_handled = true
            log.info("ble_bind", "CCC/订阅已启用，发送 SN 和状态")
            sys.taskInit(function()
                sys.wait(100)
                -- 发送 SN
                local sn = DEVICE_SN
                local sn_params = {
                    uuid_service = string.fromHex(SERVICE_UUID),
                    uuid_characteristic = string.fromHex(CHAR_SN_UUID),
                }
                ble_device:write_value(sn_params, sn)
                -- 发送 WiFi 状态（未充电）
                local wifi_ok = socket.adapter(socket.LWIP_STA) and "1" or "0"
                send_status(8, wifi_ok)
            end)
        else
            -- 分包数据
            local ssid, pwd = parse_pair_data(data)
            if ssid and pwd then
                sys.taskInit(function() connect_wifi(ssid, pwd) end)
            end
        end
    end
end

-- ========== BLE 事件回调 ==========
local function ble_event_cb(dev, event, param)
    if event == ble.EVENT_CONN then
        is_connected = true
        ccc_handled = false
        bind_info.phone_mac = param.addr and param.addr:toHex() or ""
        log.info("ble_bind", "BLE 已连接, MAC:", bind_info.phone_mac)
        sys.publish("BLE_CONNECTED")
        -- 连接后立即更新特征值，让 APP 读取时能拿到数据
        sys.taskInit(function()
            sys.wait(200)
            if not is_connected or not ble_device then return end
            local sn = DEVICE_SN
            -- 更新 SN 特征值
            ble_device:write_value({
                uuid_service = string.fromHex(SERVICE2_UUID),
                uuid_characteristic = string.fromHex(CHAR_SN_UUID),
            }, sn)
            -- 更新 Notify 特征值为 WiFi 状态
            local wifi_ok = socket.adapter(socket.LWIP_STA) and "1" or "0"
            local status_msg = string.format('AI-{"status":8}-%s', wifi_ok)
            ble_device:write_value({
                uuid_service = string.fromHex(SERVICE_UUID),
                uuid_characteristic = string.fromHex(CHAR_NOTIFY_UUID),
            }, status_msg)
            log.info("ble_bind", "已更新特征值, SN:", sn, "WiFi:", wifi_ok)
            -- 同时尝试 Notify（如果 CCC 已启用会成功）
            send_notify(status_msg)
        end)
    elseif event == ble.EVENT_DISCONN then
        is_connected = false
        ccc_handled = false
        log.info("ble_bind", "BLE 已断开, 原因:", param.reason)
        sys.publish("BLE_DISCONNECTED")
        -- 断开后重新广播
        if ble_device then
            ble_device:adv_start()
        end
    elseif event == ble.EVENT_WRITE then
        on_write(
            param.uuid_service and param.uuid_service:toHex() or "",
            param.uuid_characteristic and param.uuid_characteristic:toHex() or "",
            param.data
        )
    elseif event == ble.EVENT_ADV_START then
        log.info("ble_bind", "BLE 广播已启动")
    elseif event == ble.EVENT_ADV_STOP then
        log.info("ble_bind", "BLE 广播已停止")
    end
end

-- ========== GATT 数据库（延迟构建，等 ble 库就绪）==========
local att_db = nil

-- ========== 初始化 ==========
function bind.init()
    load_bind_info()
    log.info("ble_bind", "初始化, 已绑定:", tostring(bind_info.is_bound))

    -- 检查 bluetooth 库是否可用
    if not bluetooth then
        log.warn("ble_bind", "bluetooth 库不可用，BLE 功能禁用")
        return false
    end

    -- 在独立任务中初始化 BLE，等待协处理器就绪
    sys.taskInit(function()
        -- 等待 airlink 协处理器就绪
        sys.wait(2000)

        local sn = DEVICE_SN
        local name = BLE_NAME

        -- 初始化蓝牙
        bluetooth_device = bluetooth.init()
        if not bluetooth_device then
            log.error("ble_bind", "蓝牙初始化失败")
            return
        end

        log.info("ble_bind", "bluetooth.init 成功")

        -- 初始化 BLE
        ble_device = bluetooth_device:ble(ble_event_cb)
        if not ble_device then
            log.error("ble_bind", "BLE 初始化失败")
            return
        end
        log.info("ble_bind", "ble 初始化成功")

        -- 构建 GATT 数据库（与参考工程完全一致）
        -- 服务1: AE80（主配网服务）
        --   AE81: WRITE_WITHOUT_RESPONSE（APP写入配网数据）
        --   AE82: NOTIFY（设备回复状态）+ CCC
        -- 服务2: AE00
        --   AE01: WRITE_WITHOUT_RESPONSE
        --   AE03: NOTIFY（SN发送）+ CCC
        att_db = {
            -- 服务1
            string.fromHex("AE80"),
            {string.fromHex("AE81"), ble.WRITE_CMD},
            {string.fromHex("AE82"), ble.NOTIFY},
            -- 服务2
            string.fromHex("AE00"),
            {string.fromHex("AE01"), ble.WRITE_CMD},
            {string.fromHex("AE03"), ble.NOTIFY},
        }

        -- 创建 GATT
        local gatt_ok = ble_device:gatt_create(att_db)
        log.info("ble_bind", "gatt_create:", tostring(gatt_ok))

        -- 写入 SN 到 AE03 特征值
        ble_device:write_value({
            uuid_service = string.fromHex(SERVICE2_UUID),
            uuid_characteristic = string.fromHex(CHAR_SN_UUID),
        }, sn)

        -- 创建广播（手动构造包含 0xAF00 Service UUID 的广播数据）
        -- BLE 广播数据格式：[len][type][data...]
        -- Flags: 02 01 06
        -- Complete 16-bit Service UUIDs: 03 03 00AF (0xAF00 little-endian)
        -- Complete Local Name: (len+1) 09 name...
        local name_bytes = name
        local adv_raw = string.char(0x02, 0x01, 0x06)  -- Flags
                      .. string.char(0x03, 0x03, 0x00, 0xAF)  -- 16-bit Service UUID 0xAF00 (little-endian)
                      .. string.char(#name_bytes + 1, 0x09) .. name_bytes  -- Complete Local Name

        local adv_ok = ble_device:adv_create({
            addr_mode = ble.PUBLIC,
            channel_map = ble.CHNLS_ALL,
            intv_min = 120,
            intv_max = 120,
            adv_data = adv_raw,
        })
        log.info("ble_bind", "adv_create:", tostring(adv_ok))
        if not adv_ok then
            log.error("ble_bind", "广播创建失败")
            return
        end

        -- 开始广播
        ble_device:adv_start()
        log.info("ble_bind", "BLE 已启动, 名称:", name)
    end)

    return true
end

-- ========== 查询接口 ==========
function bind.is_bound() return bind_info.is_bound end
function bind.is_connected() return is_connected end
function bind.get_phone_mac() return bind_info.phone_mac end

_G.ble_bind = bind
return bind
