--[[
@module  tfcard_app
@summary TF卡文件系统管理模块
@version 1.0
@date    2026.03.27
@author  AI Assistant (based on tf_card demo)
@usage
TF卡文件系统管理模块：
  1. SPI 初始化（spi1, CS=GPIO20）
  2. FAT32 文件系统挂载到 /sd
  3. 提供文件系统就绪事件和空间查询接口

对外接口：
  tfcard_app.mount()     - 挂载文件系统
  tfcard_app.unmount()   - 卸载文件系统
  tfcard_app.get_info()  - 获取TF卡信息
  tfcard_app.is_mounted() - 返回挂载状态
]]
local tfcard_app = {}

local SPI_ID   = 1
local PIN_CS    = 12   -- AirMICROSD_1010 配件板 CS 为 GPIO12
local MOUNT_PATH = "/sd"

local mount_ok = false
local card_info = nil

function tfcard_app.is_mounted()
    return mount_ok
end

function tfcard_app.get_info()
    return card_info
end

function tfcard_app.mount()
    -- 初始化 SPI，频率 400kHz（低速初始化）
    spi.setup(SPI_ID, nil, 0, 0, 400 * 1000)
    -- CS 初始化为高
    gpio.setup(PIN_CS, 1)

    -- 挂载 FAT32 文件系统（带重试）
    local ok, err
    for i = 1, 3 do
        ok, err = fatfs.mount(fatfs.SPI, MOUNT_PATH, SPI_ID, PIN_CS, 24 * 1000 * 1000)
        if ok then
            break
        end
        log.warn("tfcard.mount", "第" .. i .. "次挂载失败", err, "重试中...")
        sys.wait(500)
    end

    if ok then
        log.info("tfcard.mount", "挂载成功")
        mount_ok = true
    else
        log.error("tfcard.mount", "挂载失败", err)
        mount_ok = false
        return false, err
    end

    -- 获取剩余空间
    local data, err2 = fatfs.getfree(MOUNT_PATH)
    if data then
        card_info = data
        log.info("tfcard.getfree", json.encode(data))
    else
        log.warn("tfcard.getfree", "获取空间失败", err2)
    end

    return true
end

function tfcard_app.unmount()
    if mount_ok then
        local ok, err = fatfs.unmount(MOUNT_PATH)
        if ok then
            log.info("tfcard.unmount", "卸载成功")
        else
            log.error("tfcard.unmount", "卸载失败", err)
        end
        mount_ok = false
        spi.close(SPI_ID)
        return ok, err
    end
    return true
end

-- 启动时自动挂载
sys.taskInit(function()
    -- 等待系统稳定（CH390 供电拉高后需要足够时间稳定）
    sys.wait(1000)
    tfcard_app.mount()
    sys.publish("TFCARD_READY")
end)

return tfcard_app
