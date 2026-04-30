--[[
@module  uart_file_transfer
@summary UART 文件传输模块 - 将音频文件发送到 ESP32
@version 1.0
@date    2026.04.27
@usage
-- 初始化
local transfer = require "uart_file_transfer"
transfer.init(1, 921600)

-- 发送文件到 ESP32 SD卡
transfer.send_file("/sdcard/audio/test.pcm")

-- 异步发送
transfer.send_file_async("/sdcard/audio/test.pcm", function(ok)
    print("发送完成:", ok)
end)
]]

local transfer = {}

-- 模块级变量
local UART_ID = 1
local BAUD = 921600
local is_ready = false

-- 传输命令
local CMD_FILE_START = 0x01
local CMD_FILE_DATA  = 0x02
local CMD_FILE_END   = 0x03
local CMD_FILE_ABORT = 0x04

-- 同步头
local SYNC_1 = 0xAA
local SYNC_2 = 0xBB

-- 文件信息
local current_file = nil
local send_callback = nil

-- CRC16-CCITT 计算
local function calc_crc16(data)
    local crc = 0xFFFF
    for i = 1, #data do
        crc = crc ~ (data:byte(i) << 8)
        for _ = 1, 8 do
            if (crc & 0x8000) ~= 0 then
                crc = ((crc << 1) ~ 0x1021) & 0xFFFF
            else
                crc = (crc << 1) & 0xFFFF
            end
        end
    end
    return crc
end

-- 发送一帧数据
local function send_frame(cmd, data)
    data = data or ""
    local payload = string.char(cmd) .. string.char(#data >> 8 & 0xFF) .. string.char(#data & 0xFF) .. data
    
    -- 计算 CRC
    local crc = calc_crc16(payload)
    local crc_bytes = string.char(crc >> 8 & 0xFF, crc & 0xFF)
    
    -- 组帧: [0xAA][0xBB][payload][crc]
    local frame = string.char(SYNC_1, SYNC_2) .. payload .. crc_bytes
    uart.write(UART_ID, frame)
end

-- 发送文件到 ESP32
-- @param filepath 文件路径
-- @param chunk_size 每帧数据大小 (默认 1024)
-- @return true 成功, nil/false 失败
function transfer.send_file(filepath, chunk_size)
    chunk_size = chunk_size or 1024
    
    if not is_ready then
        log.error("uart_transfer", "UART 未初始化")
        return false
    end
    
    -- 获取文件名
    local filename = filepath:match("([^/]+)$")
    if not filename or #filename == 0 then
        log.error("uart_transfer", "无效文件路径:", filepath)
        return false
    end
    
    -- 打开文件
    local f = io.open(filepath, "rb")
    if not f then
        log.error("uart_transfer", "无法打开文件:", filepath)
        return false
    end
    
    -- 获取文件大小
    f:seek("end")
    local filesize = f:tell()
    f:seek("set")
    
    log.info("uart_transfer", "开始传输:", filename, filesize, "B")
    
    -- 发送开始帧 (文件名固定64字节，不足补0)
    local name_padded = filename .. string.rep("\0", 63 - #filename)
    send_frame(CMD_FILE_START, name_padded)
    sys.wait(30)  -- 等待 ESP32 打开文件
    
    -- 分块发送数据
    local sent = 0
    local last_progress_log = 0
    
    while true do
        local chunk = f:read(chunk_size)
        if not chunk or #chunk == 0 then break end
        
        send_frame(CMD_FILE_DATA, chunk)
        sent = sent + #chunk
        
        -- 每发送 50KB 打印进度
        if sent - last_progress_log >= 51200 then
            local pct = filesize > 0 and string.format("%.1f%%", sent * 100 / filesize) or "?"
            log.info("uart_transfer", string.format("进度: %d/%d (%s)", sent, filesize, pct))
            last_progress_log = sent
        end
        
        -- 控制发送速度，避免 UART 缓冲区溢出
        -- 1MHz @ 921600 波特率，约 92KB/s
        sys.wait(5)
    end
    
    f:close()
    
    -- 发送结束帧
    send_frame(CMD_FILE_END, "")
    
    log.info("uart_transfer", "传输完成:", filename, sent, "B")
    
    return true
end

-- 异步发送文件
-- @param filepath 文件路径
-- @param on_complete 完成回调 (ok)
function transfer.send_file_async(filepath, on_complete)
    send_callback = on_complete
    
    sys.taskInit(function()
        local ok = transfer.send_file(filepath)
        if send_callback then
            send_callback(ok)
            send_callback = nil
        end
    end)
end

-- 流式发送音频数据 (用于实时传输)
-- 不需要文件，直接发送数据流
function transfer.send_start(filename)
    if not is_ready then
        log.error("uart_transfer", "UART 未初始化")
        return false
    end
    
    -- 发送开始帧
    local name_padded = filename .. string.rep("\0", 63 - #filename)
    send_frame(CMD_FILE_START, name_padded)
    sys.wait(10)
    
    return true
end

function transfer.send_chunk(data)
    if not is_ready then return false end
    send_frame(CMD_FILE_DATA, data)
    return true
end

function transfer.send_end()
    if not is_ready then return false end
    send_frame(CMD_FILE_END, "")
    return true
end

-- 初始化 UART
-- @param uart_id UART ID (默认1)
-- @param baud 波特率 (默认921600)
function transfer.init(uart_id, baud)
    UART_ID = uart_id or 1
    BAUD = baud or 921600
    
    -- 设置 UART
    uart.setup(UART_ID, BAUD, 8, 1, uart.NONE)
    
    is_ready = true
    log.info("uart_transfer", "UART初始化完成", "ID:", UART_ID, "BAUD:", BAUD)
end

-- 检查是否就绪
function transfer.is_ready()
    return is_ready
end

-- 获取当前发送文件名
function transfer.get_current_file()
    return current_file
end

_G.uart_file_transfer = transfer
return transfer
