--[[
@module  uart_recv_demo
@summary UART1 串口接收 Demo
@version 1.4
@date    2026.04.15
@author  AI Assistant
@usage
UART1 接收 Demo：
  波特率 921600，8N1
  延迟 10 秒后初始化，避免 RX 悬空死机
  初始化后主动发送测试数据，验证 TX 通路
  Air8000 UART1: TXD=pin16, RXD=pin17
]]

local UART_ID = 1
local BAUD = 921600

sys.taskInit(function()
    log.info("uart_demo", "等待 10 秒后初始化 UART1...")
    sys.wait(10000)

    local result = uart.setup(UART_ID, BAUD, 8, 1, uart.NONE)
    log.info("uart_demo", "UART1 setup", result, "baud:", BAUD)

    if result ~= 0 then
        log.error("uart_demo", "UART1 初始化失败")
        return
    end

    -- 发送测试数据，验证 TX 是否正常
    uart.write(UART_ID, "Hello from Air8000 UART1\r\n")
    log.info("uart_demo", "已发送测试数据")

    uart.on(UART_ID, "receive", function(id, len)
        sys.publish("UART1_RX")
    end)

    log.info("uart_demo", "UART1 接收就绪, 等待数据...")

    -- 每 5 秒发一次数据
    local tx_count = 0
    while true do
        local ok = sys.waitUntil("UART1_RX", 5000)
        if ok then
            while true do
                local data = uart.read(UART_ID, 512)
                if not data or #data == 0 then break end
                log.info("uart_demo", "收到", #data, "字节")
                if #data > 64 then
                    log.info("uart_demo", "HEX(前64):", data:sub(1,64):toHex())
                else
                    log.info("uart_demo", "HEX:", data:toHex())
                    log.info("uart_demo", "TXT:", data)
                end
            end
        else
            tx_count = tx_count + 1
            local msg = "Air8000 hello " .. tx_count .. "\r\n"
            uart.write(UART_ID, msg)
            log.info("uart_demo", "TX:", msg:sub(1, -3))
        end
    end
end)
