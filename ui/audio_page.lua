-- Audio page for ESP32 TF-card file list and playback control.

local audio_page = {}

local mode = "main"
local selected = 1
local list_selected = 1
local list_scroll = 0
local LIST_VISIBLE = 8
local esp_files = {}
local list_status = "No list"
local playing_name = ""

local buttons = {
    { name = "list", text = "ESP TF List" },
    { name = "stop", text = "Stop ESP Play" },
    { name = "refresh", text = "Refresh List" },
    { name = "back", text = "Back Home" },
}

local function get_bridge()
    return _G.uart_bridge
end

local function request_list()
    list_status = "Requesting..."
    local br = get_bridge()
    if br and br.request_esp_file_list then
        br.request_esp_file_list()
    else
        list_status = "UART not ready"
    end
end

local function draw_header(title)
    lcd.clear()
    lcd.setColor(0xFFFF, 0x0000)
    lcd.setFont(lcd.font_opposansm12_chinese)
    lcd.drawStr(20, 10, title, 0x0000)
    lcd.drawLine(10, 32, 310, 32, 0x8410)
end

local function draw_main()
    draw_header("ESP TF Audio")

    local br = get_bridge()
    local ready = br and br.is_ready and br.is_ready()
    lcd.drawStr(20, 44, ready and "UART: ready" or "UART: waiting", ready and 0x07E0 or 0xF800)
    lcd.drawStr(20, 64, "Files: " .. tostring(#esp_files), 0x0000)
    lcd.drawStr(20, 84, "Status: " .. list_status, 0x0000)
    if playing_name ~= "" then
        lcd.drawStr(20, 104, "Playing: " .. playing_name, 0x001F)
    end

    lcd.drawStr(20, 130, "BOOT: select   PWR: enter", 0x0000)

    local row_h = 56
    local start_y = 160
    for i, btn in ipairs(buttons) do
        local y1 = start_y + (i - 1) * (row_h + 8)
        local y2 = y1 + row_h
        local bg = (i == selected) and 0x001F or 0x8410
        if btn.name == "list" or btn.name == "refresh" then bg = (i == selected) and 0x03FF or 0x07E0 end
        if btn.name == "stop" then bg = (i == selected) and 0xFBE0 or 0xFD20 end
        if btn.name == "back" then bg = (i == selected) and 0xC618 or 0x8410 end
        lcd.fill(20, y1, 300, y2, bg)
        lcd.drawStr(46, y1 + 34, btn.text, 0xFFFF)
        if i == selected then
            lcd.drawRectangle(18, y1 - 2, 302, y2 + 2, 0x0000)
        end
    end

    lcd.drawLine(10, 460, 310, 460, 0x8410)
    lcd.drawStr(70, 462, "PWR long: stop playback", 0x0000)
end

local function draw_list()
    draw_header("ESP TF Files")
    lcd.drawStr(20, 38, "BOOT: next   PWR: play   Long: back", 0x0000)
    lcd.drawStr(20, 58, "Count: " .. tostring(#esp_files) .. "  " .. list_status, 0x0000)
    lcd.drawLine(10, 78, 310, 78, 0x8410)

    if #esp_files == 0 then
        lcd.drawStr(60, 130, "No audio files", 0x8888)
        lcd.drawStr(35, 160, "Press PWR to request list", 0x8888)
    else
        local y = 88
        local start_i = list_scroll + 1
        local end_i = math.min(list_scroll + LIST_VISIBLE, #esp_files)
        for i = start_i, end_i do
            local f = esp_files[i]
            local is_sel = (i == list_selected)
            if is_sel then lcd.fill(10, y - 2, 310, y + 38, 0x0841) end
            local color = is_sel and 0xFFFF or 0x0000
            lcd.drawStr(16, y + 20, string.format("%02d.", i), color)
            lcd.drawStr(58, y + 20, f.name or "", color)
            if is_sel then lcd.drawStr(292, y + 20, ">", 0xFFFF) end
            y = y + 44
        end
    end

    lcd.drawLine(10, 440, 310, 440, 0x8410)
    lcd.drawStr(20, 446, "Refresh from main page", 0x0000)
end

local function handle_main_key(key_type, switch_page)
    if key_type == "boot_up" then
        selected = selected % #buttons + 1
        return true
    end

    if key_type == "pwr_long" then
        local br = get_bridge()
        if br and br.stop_esp_playback then br.stop_esp_playback() end
        playing_name = ""
        return true
    end

    if key_type ~= "pwr_up" then return false end

    local btn = buttons[selected]
    local br = get_bridge()
    if btn.name == "list" then
        mode = "list"
        list_selected = 1
        list_scroll = 0
        if #esp_files == 0 then request_list() end
    elseif btn.name == "refresh" then
        request_list()
    elseif btn.name == "stop" then
        if br and br.stop_esp_playback then br.stop_esp_playback() end
        playing_name = ""
        list_status = "Stopped"
    elseif btn.name == "back" then
        switch_page("home")
    end
    return true
end

local function handle_list_key(key_type)
    local br = get_bridge()

    if key_type == "pwr_up" then
        if #esp_files == 0 then
            request_list()
        elseif esp_files[list_selected] and br and br.play_esp_file then
            playing_name = esp_files[list_selected].name
            list_status = "Play: " .. playing_name
            br.play_esp_file(playing_name)
        end
        return true
    elseif key_type == "pwr_long" then
        mode = "main"
        return true
    elseif key_type == "boot_up" then
        if #esp_files == 0 then
            mode = "main"
        elseif list_selected >= #esp_files then
            mode = "main"
        else
            list_selected = list_selected + 1
            if list_selected > list_scroll + LIST_VISIBLE then
                list_scroll = list_selected - LIST_VISIBLE
            end
        end
        return true
    end

    return false
end

function audio_page.init()
end

function audio_page.draw()
    if mode == "list" then
        draw_list()
    else
        draw_main()
    end
end

function audio_page.handle_key(key_type, switch_page)
    if mode == "list" then
        return handle_list_key(key_type)
    end
    return handle_main_key(key_type, switch_page)
end

function audio_page.on_enter()
    mode = "main"
    selected = 1
    sys.publish("UI_REFRESH")
end

sys.subscribe("ESP_TF_FILE_LIST", function(files)
    esp_files = files or {}
    list_selected = (#esp_files > 0) and 1 or 0
    list_scroll = 0
    list_status = "Updated"
    mode = "list"
    log.info("audio_page", "ESP TF files", #esp_files)
    sys.publish("UI_REFRESH")
end)

return audio_page
