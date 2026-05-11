local lock = {}

local OWNER = nil

local function release_internal(owner)
    if OWNER == owner then
        OWNER = nil
        sys.publish("HTTP_LOCK_RELEASED", owner)
        return true
    end
    return false
end

function lock.acquire(owner, timeout_ms)
    owner = tostring(owner or "unknown")
    timeout_ms = tonumber(timeout_ms) or 30000

    if OWNER == nil then
        OWNER = owner
        return true
    end

    if OWNER == owner then
        return true
    end

    local deadline = mcu and mcu.ticks and (mcu.ticks() + timeout_ms) or nil
    while OWNER ~= nil and OWNER ~= owner do
        local wait_ms = 1000
        if deadline and mcu and mcu.ticks then
            local remain = deadline - mcu.ticks()
            if remain <= 0 then
                return false
            end
            if remain < wait_ms then
                wait_ms = remain
            end
        end
        sys.waitUntil("HTTP_LOCK_RELEASED", wait_ms)
    end

    if OWNER == nil or OWNER == owner then
        OWNER = owner
        return true
    end
    return false
end

function lock.release(owner)
    return release_internal(tostring(owner or "unknown"))
end

function lock.owner()
    return OWNER
end

_G.http_lock = lock
return lock
