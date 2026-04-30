--[[
@module  mpu6050_drv
@summary MPU-6050 六轴姿态传感器驱动（I2C1）
@version 1.0
@date    2026.04.11
@usage
通过 I2C1 与 MPU-6050 通讯，采集加速度和陀螺仪数据。

对外接口：
  mpu6050.init()       - 初始化
  mpu6050.read()       - 读取六轴数据，返回 ax,ay,az,gx,gy,gz,temp
  mpu6050.is_ready()   - 是否初始化成功
]]

local mpu6050 = {}

local I2C_ID = 1
local MPU_ADDR = 0x68

-- 寄存器地址
local REG_PWR_MGMT_1   = 0x6B
local REG_SMPLRT_DIV   = 0x19
local REG_CONFIG        = 0x1A
local REG_GYRO_CONFIG   = 0x1B
local REG_ACCEL_CONFIG  = 0x1C
local REG_WHO_AM_I      = 0x75
local REG_ACCEL_XOUT_H  = 0x3B

local ready = false

-- 写寄存器
local function write_reg(reg, val)
    i2c.send(I2C_ID, MPU_ADDR, string.char(reg, val))
end

-- 读寄存器
local function read_reg(reg, len)
    i2c.send(I2C_ID, MPU_ADDR, string.char(reg))
    return i2c.recv(I2C_ID, MPU_ADDR, len)
end

-- 将两个字节转为有符号 16 位整数
local function to_int16(h, l)
    local val = (h << 8) | l
    if val >= 0x8000 then val = val - 0x10000 end
    return val
end

-- 尝试两个地址
local function find_device()
    for _, addr in ipairs({0x68, 0x69}) do
        i2c.send(I2C_ID, addr, string.char(REG_WHO_AM_I))
        local who = i2c.recv(I2C_ID, addr, 1)
        if who and #who == 1 and who:byte(1) ~= 0xFF then
            log.info("mpu6050", "找到设备", string.format("addr=0x%02X, WHO_AM_I=0x%02X", addr, who:byte(1)))
            return addr
        end
    end
    return nil
end

function mpu6050.init()
    if ready then return true end

    -- 初始化 I2C1
    local ok = i2c.setup(I2C_ID, i2c.FAST)
    log.info("mpu6050", "I2C1 setup", ok)

    -- 扫描设备地址
    local addr = find_device()
    if not addr then
        -- 尝试降速
        i2c.close(I2C_ID)
        i2c.setup(I2C_ID, i2c.SLOW)
        log.info("mpu6050", "降速重试 I2C SLOW")
        addr = find_device()
    end

    if not addr then
        log.error("mpu6050", "未找到MPU-6050设备，检查接线和供电")
        return false
    end

    MPU_ADDR = addr

    -- 唤醒（清除 sleep 位），使用内部 8MHz 时钟
    write_reg(REG_PWR_MGMT_1, 0x00)
    sys.wait(100)

    -- 采样率分频：1kHz / (1+9) = 100Hz
    write_reg(REG_SMPLRT_DIV, 0x09)

    -- 低通滤波器：带宽 44Hz
    write_reg(REG_CONFIG, 0x03)

    -- 陀螺仪量程：±500°/s
    write_reg(REG_GYRO_CONFIG, 0x08)

    -- 加速度量程：±4g
    write_reg(REG_ACCEL_CONFIG, 0x08)

    ready = true
    log.info("mpu6050", "初始化成功 (100Hz, ±4g, ±500°/s)")
    return true
end

function mpu6050.is_ready()
    return ready
end

-- 读取六轴数据 + 温度
-- 返回: ax, ay, az (加速度原始值)
--       gx, gy, gz (陀螺仪原始值)
--       temp (温度 ℃)
function mpu6050.read()
    if not ready then return nil end

    -- 从 0x3B 连续读 14 字节
    -- ACCEL_X[2] ACCEL_Y[2] ACCEL_Z[2] TEMP[2] GYRO_X[2] GYRO_Y[2] GYRO_Z[2]
    local data = read_reg(REG_ACCEL_XOUT_H, 14)
    if not data or #data ~= 14 then
        log.warn("mpu6050", "读取失败")
        return nil
    end

    local ax = to_int16(data:byte(1), data:byte(2))
    local ay = to_int16(data:byte(3), data:byte(4))
    local az = to_int16(data:byte(5), data:byte(6))
    local raw_temp = to_int16(data:byte(7), data:byte(8))
    local gx = to_int16(data:byte(9), data:byte(10))
    local gy = to_int16(data:byte(11), data:byte(12))
    local gz = to_int16(data:byte(13), data:byte(14))

    -- 温度换算: temp = raw / 340 + 36.53
    local temp = raw_temp / 340 + 36.53

    return ax, ay, az, gx, gy, gz, temp
end

-- 读取并转换为物理单位
-- 返回: ax,ay,az (单位 g), gx,gy,gz (单位 °/s), temp (℃)
function mpu6050.read_scaled()
    local ax, ay, az, gx, gy, gz, temp = mpu6050.read()
    if not ax then return nil end

    -- ±4g 量程: 灵敏度 8192 LSB/g
    -- ±500°/s 量程: 灵敏度 65.5 LSB/(°/s)
    return ax / 8192, ay / 8192, az / 8192,
           gx / 65.5, gy / 65.5, gz / 65.5,
           temp
end

-- ========== 姿态解析 & 晃动检测 ==========

local sqrt = math.sqrt
local atan2 = math.atan
local abs = math.abs
local deg = math.deg
local PI = 3.14159265

-- 上一次加速度（用于晃动检测）
local last_ax, last_ay, last_az = 0, 0, 0
local shake_count = 0

-- 从加速度计算俯仰角(pitch)和横滚角(roll)
-- pitch: 绕Y轴旋转（前后倾斜）
-- roll:  绕X轴旋转（左右倾斜）
function mpu6050.get_attitude(ax, ay, az)
    if not ax then
        ax, ay, az = mpu6050.read_scaled()
    end
    if not ax then return nil end

    local pitch = deg(atan2(-ax, sqrt(ay * ay + az * az)))
    local roll  = deg(atan2(ay, az))

    return pitch, roll
end

-- 获取姿态描述文字
-- MPU-6050 坐标系（芯片正面朝上看）：
--   X轴: 芯片丝印文字方向（右）
--   Y轴: 芯片丝印文字上方（前）
--   Z轴: 垂直芯片正面（上）
-- 根据实际安装方向修改描述
function mpu6050.get_posture()
    local ax, ay, az, gx, gy, gz, temp = mpu6050.read_scaled()
    if not ax then return "未知" end

    local pitch = deg(atan2(-ax, sqrt(ay * ay + az * az)))
    local roll  = deg(atan2(ay, az))

    local posture = ""

    -- Z轴主导：芯片正面/背面朝上
    if az > 0.7 then
        posture = "水平(Z轴朝上)"
    elseif az < -0.7 then
        posture = "翻转(Z轴朝下)"
    -- X轴主导：左右倾倒
    elseif ax > 0.7 then
        posture = "右倾(X轴朝下)"
    elseif ax < -0.7 then
        posture = "左倾(X轴朝上)"
    -- Y轴主导：前后倾倒
    elseif ay > 0.7 then
        posture = "前倾(Y轴朝下)"
    elseif ay < -0.7 then
        posture = "后仰(Y轴朝上)"
    else
        posture = "倾斜"
    end

    return posture, pitch, roll
end

-- 晃动检测
-- 返回: is_shaking(bool), intensity(晃动强度)
-- threshold: 晃动阈值(g)，默认 1.2
function mpu6050.detect_shake(threshold)
    threshold = threshold or 1.2

    local ax, ay, az = mpu6050.read_scaled()
    if not ax then return false, 0 end

    -- 计算加速度变化量
    local dx = abs(ax - last_ax)
    local dy = abs(ay - last_ay)
    local dz = abs(az - last_az)
    local delta = sqrt(dx * dx + dy * dy + dz * dz)

    last_ax, last_ay, last_az = ax, ay, az

    local is_shaking = delta > threshold
    if is_shaking then
        shake_count = shake_count + 1
    end

    return is_shaking, delta
end

-- 获取总加速度幅值（用于判断自由落体或剧烈运动）
function mpu6050.get_accel_magnitude()
    local ax, ay, az = mpu6050.read_scaled()
    if not ax then return nil end
    return sqrt(ax * ax + ay * ay + az * az)
end

-- 获取总角速度幅值（用于判断旋转强度）
function mpu6050.get_gyro_magnitude()
    local _, _, _, gx, gy, gz = mpu6050.read_scaled()
    if not gx then return nil end
    return sqrt(gx * gx + gy * gy + gz * gz)
end

-- 获取晃动次数（累计）
function mpu6050.get_shake_count()
    return shake_count
end

-- 重置晃动计数
function mpu6050.reset_shake_count()
    shake_count = 0
end

return mpu6050
