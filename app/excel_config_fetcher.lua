local fetcher = {}

local httpplus = require "httpplus"
local http_lock = require "http_lock"
local JSON = json or cjson

local DEFAULT_HOST = "192.168.7.31:9009"
local DEFAULT_PATH = "/getExcelConfig"
local FETCH_TIMEOUT = 30
local ESP_CONFIG_FILENAME = "CONFIG/EXCELCFG.JSN"

local in_progress = false
local fetched_once = false
local last_synced_signature = nil

local FIELD_SPECS = {
    {
        key = "emotion_random_def",
        aliases = { "emotion_random_def", "emotionRandomDef", "EmotionRandomDef" },
    },
    {
        key = "pad_control_def",
        aliases = { "pad_control_def", "padControlDef", "PadControlDef" },
    },
    {
        key = "emotion_control_def",
        aliases = { "emotion_control_def", "emotionControlDef", "EmotionControlDef" },
    },
    {
        key = "emotion_strength_def",
        aliases = { "emotion_strength_def", "emotionStrengthDef", "EmotionStrengthDef" },
    },
    {
        key = "emotion_change_value_def",
        aliases = { "emotion_change_value_def", "emotionChangeValueDef", "EmotionChangeValueDef" },
    },
}

local function body_to_string(body)
    if not body then
        return nil
    end
    if type(body) == "string" then
        return body
    end
    if body.query then
        return body:query()
    end
    if body.toStr and body.used then
        return body:toStr(0, body:used())
    end
    return nil
end

local function current_url()
    local custom = _G.omi2_excel_config_url
    if type(custom) == "string" and custom ~= "" then
        return custom
    end
    return string.format("http://%s%s", DEFAULT_HOST, DEFAULT_PATH)
end

local function build_request_options(url)
    local headers = {
        ["Connection"] = "close",
        ["Content-Type"] = "application/json",
        ["Content-Length"] = "0",
    }

    local opts = {
        adapter = socket and socket.LWIP_STA or nil,
        url = url,
        method = "GET",
        body = "",
        timeout = FETCH_TIMEOUT,
        headers = headers,
    }

    local custom_headers = _G.omi2_excel_config_headers
    if type(custom_headers) == "table" then
        for k, v in pairs(custom_headers) do
            headers[k] = v
        end
    end

    local custom_method = _G.omi2_excel_config_method
    if type(custom_method) == "string" and custom_method ~= "" then
        opts.method = string.upper(custom_method)
    end

    local custom_body = _G.omi2_excel_config_body
    if custom_body ~= nil then
        opts.body = tostring(custom_body)
        headers["Content-Length"] = tostring(#opts.body)
    end

    return opts
end

local function table_keys_summary(t)
    if type(t) ~= "table" then
        return "not_table"
    end
    local keys = {}
    for k, _ in pairs(t) do
        keys[#keys + 1] = tostring(k)
        if #keys >= 12 then
            break
        end
    end
    table.sort(keys)
    return table.concat(keys, ",")
end

local function first_present(tbl, aliases)
    if type(tbl) ~= "table" then
        return nil
    end
    for _, alias in ipairs(aliases or {}) do
        local value = tbl[alias]
        if value ~= nil then
            return value
        end
    end
    return nil
end

local function payload_candidates(decoded)
    local candidates = { decoded }

    local direct_keys = {
        "data", "result", "payload", "content",
        "excelConfig", "excel_config", "config",
    }
    for _, key in ipairs(direct_keys) do
        local value = type(decoded) == "table" and decoded[key] or nil
        if type(value) == "table" then
            candidates[#candidates + 1] = value
        end
    end

    return candidates
end

local function normalize_payload(decoded)
    if type(decoded) ~= "table" then
        return nil
    end

    local result = {}
    for _, spec in ipairs(FIELD_SPECS) do
        local value = nil
        for _, candidate in ipairs(payload_candidates(decoded)) do
            value = first_present(candidate, spec.aliases)
            if value ~= nil then
                break
            end
        end
        if type(value) == "table" then
            value = JSON and JSON.encode and JSON.encode(value) or nil
        elseif value ~= nil then
            value = tostring(value)
        end
        result[spec.key] = value or ""
    end

    if result.emotion_random_def == "" then
        return nil
    end
    return result
end

local function decode_json_maybe(raw)
    if type(raw) ~= "string" or raw == "" or not JSON or not JSON.decode then
        return nil
    end
    local ok, decoded = pcall(JSON.decode, raw)
    if ok then
        return decoded
    end
    return nil
end

local function build_esp_config_json(payload)
    if not JSON or not JSON.encode or type(payload) ~= "table" then
        return nil
    end
    return JSON.encode({
        emotion_random_def = decode_json_maybe(payload.emotion_random_def) or payload.emotion_random_def,
        pad_control_def = decode_json_maybe(payload.pad_control_def) or payload.pad_control_def,
        emotion_control_def = decode_json_maybe(payload.emotion_control_def) or payload.emotion_control_def,
        emotion_strength_def = decode_json_maybe(payload.emotion_strength_def) or payload.emotion_strength_def,
        emotion_change_value_def = decode_json_maybe(payload.emotion_change_value_def) or payload.emotion_change_value_def,
        updated_at = os.time() or 0,
        source = "http_getExcelConfig",
    })
end

local function payload_signature(payload)
    if type(payload) ~= "table" then
        return nil
    end
    return table.concat({
        payload.emotion_random_def or "",
        payload.pad_control_def or "",
        payload.emotion_control_def or "",
        payload.emotion_strength_def or "",
        payload.emotion_change_value_def or "",
    }, "#")
end

local function sync_config_to_esp(payload)
    if not (_G.audio_downloader and _G.audio_downloader.send_text_content) then
        log.warn("excel_cfg", "audio_downloader not ready for ESP config sync")
        return false
    end

    local signature = payload_signature(payload)
    if signature ~= nil and signature == last_synced_signature then
        log.info("excel_cfg", "skip ESP config sync, unchanged")
        return true
    end

    local content = build_esp_config_json(payload)
    if not content or content == "" then
        log.warn("excel_cfg", "build ESP config json failed")
        return false
    end

    _G.audio_downloader.send_text_content(ESP_CONFIG_FILENAME, content, "EXCEL_CONFIG_ESP_SENT")

    local deadline = mcu.ticks() + 45000
    while mcu.ticks() < deadline do
        local ok, ready_name = sys.waitUntil("ESP_FILE_READY", 2000)
        if ok and ready_name == ESP_CONFIG_FILENAME then
            last_synced_signature = signature
            log.info("excel_cfg", "ESP config synced", ready_name, #content)
            sys.publish("EXCEL_CONFIG_ESP_SYNCED", true, ready_name)
            return true
        elseif ok then
            log.info("excel_cfg", "ignore ESP file ready", ready_name or "")
        end
    end

    log.warn("excel_cfg", "ESP config sync timeout")
    sys.publish("EXCEL_CONFIG_ESP_SYNCED", false, "")
    return false
end

function fetcher.request(force)
    if in_progress then
        log.warn("excel_cfg", "request ignored, fetch in progress")
        return false
    end

    local sta_ip = socket and socket.localIP and socket.localIP(socket.LWIP_STA)
    if not sta_ip or sta_ip == "" or sta_ip == "0.0.0.0" then
        log.warn("excel_cfg", "skip fetch, WiFi STA IP not ready")
        return false
    end

    if not force then
        if fetched_once then
            log.info("excel_cfg", "skip fetch, already loaded this boot")
            return true
        end
        if _G.behavior_engine and _G.behavior_engine.hasEmotionConfig and _G.behavior_engine.hasEmotionConfig() then
            fetched_once = true
            log.info("excel_cfg", "skip fetch, behavior config already ready")
            return true
        end
    end

    in_progress = true
    sys.taskInit(function()
        local url = current_url()
        local owner = "excel_config_fetcher"
        log.info("excel_cfg", "http fetch", url, force and 1 or 0)

        if not http_lock.acquire(owner, 60000) then
            log.error("excel_cfg", "http lock timeout")
            in_progress = false
            sys.publish("EXCEL_CONFIG_HTTP_DONE", false, "lock")
            return
        end

        local code, response = httpplus.request(build_request_options(url))
        http_lock.release(owner)

        local body = response and body_to_string(response.body) or nil
        if code ~= 200 or not body or body == "" then
            log.error("excel_cfg", "http fetch failed", code or -1, body and #body or 0)
            in_progress = false
            sys.publish("EXCEL_CONFIG_HTTP_DONE", false, code or -1)
            return
        end

        local ok, decoded = pcall(JSON and JSON.decode or function() return nil end, body)
        if not ok or type(decoded) ~= "table" then
            log.error("excel_cfg", "json decode failed", #body)
            in_progress = false
            sys.publish("EXCEL_CONFIG_HTTP_DONE", false, "decode")
            return
        end

        local payload = normalize_payload(decoded)
        if not payload then
            log.error("excel_cfg", "json payload missing emotion_random_def", "root", table_keys_summary(decoded))
            if type(decoded.data) == "table" then
                log.warn("excel_cfg", "json data keys", table_keys_summary(decoded.data))
            end
            if type(decoded.result) == "table" then
                log.warn("excel_cfg", "json result keys", table_keys_summary(decoded.result))
            end
            if type(decoded.payload) == "table" then
                log.warn("excel_cfg", "json payload keys", table_keys_summary(decoded.payload))
            end
            in_progress = false
            sys.publish("EXCEL_CONFIG_HTTP_DONE", false, "payload")
            return
        end

        log.info(
            "excel_cfg",
            "json lens",
            #payload.emotion_random_def,
            #payload.pad_control_def,
            #payload.emotion_control_def,
            #payload.emotion_strength_def,
            #payload.emotion_change_value_def
        )

        local handled = false
        if _G.behavior_engine and _G.behavior_engine.triggerEmotionDef then
            local pass, ret = pcall(
                _G.behavior_engine.triggerEmotionDef,
                payload.emotion_random_def,
                payload.pad_control_def,
                payload.emotion_control_def,
                payload.emotion_strength_def,
                payload.emotion_change_value_def
            )
            handled = pass and ret and true or false
            if not pass then
                log.error("excel_cfg", "triggerEmotionDef failed", tostring(ret))
            end
        end

        if handled then
            sync_config_to_esp(payload)
        end

        fetched_once = handled
        in_progress = false
        sys.publish("EXCEL_CONFIG_HTTP_DONE", handled, code)
    end)
    return true
end

_G.excel_config_fetcher = fetcher
return fetcher
