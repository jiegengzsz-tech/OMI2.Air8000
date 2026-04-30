--[[
@module  ch390_manager
@summary CH390以太网芯片控制模块
@version 1.1
@date    2026.04.09
@usage
Air8000 开发板上，SPI1 同时外挂了 TF 卡和 CH390H 以太网芯片两种 SPI 从设备。
如果使用 AirMICROSD_1010 配件板（CS=GPIO12），则无需隔离 CH390。
如果使用整机开发板（TF卡CS=GPIO20，CH390 CS=GPIO12），需取消下方注释。
]]

-- 整机开发板：打开 CH390 供电并拉高 CS，避免干扰 TF 卡（CS=GPIO20）
-- gpio.setup(140, 1, gpio.PULLUP)
-- gpio.setup(12, 1)
