local frame, last, id, created = 0, 0, nil, 0
local result = assert(io.open("macbottle-scene.txt", "w"))
local function report(line)
    result:write(line, "\n")
    result:flush()
end
report("start")
event.register(event.TICK, function()
    frame = frame + 1
    if frame == 1 then
        tpt.fpsCap(60)
        sim.paused(false)
        sim.ensureDeterminism(true)
        sim.randomSeed(725, 13, 1024, 91)
        sim.edgeMode(1)
        for x = 8, 603 do
            sim.partCreate(-1, x, 368, elem.DEFAULT_PT_DMND)
            if x >= 80 and x < 264 then
                sim.partCreate(-1, x, 160 + math.floor((x - 80) / 3), elem.DEFAULT_PT_DMND)
            elseif x >= 348 and x < 532 then
                sim.partCreate(-1, x, 160 + math.floor((531 - x) / 3), elem.DEFAULT_PT_DMND)
            end
        end
        for x = 70, 540, 2 do
            for y = 12, 108, 2 do
                local particle = sim.partCreate(-1, x, y, elem.DEFAULT_PT_DUST)
                if particle >= 0 then
                    created = created + 1
                    id = particle
                end
            end
        end
        report("particles=" .. created)
    end
    local now = os.clock()
    if frame > 60 then
        local ms = (now - last) * 1000
        result:write(string.format("%.3f\n", ms))
    end
    last = now
    if frame == 481 then
        local x, y = sim.partPosition(id)
        local pass = created == 11564 and y and y > 108
        report("frames=" .. frame .. " y=" .. tostring(y))
        report("scene=" .. tostring(tpt.screenshot(0, 0)))
        result:close()
        os.exit(pass and 0 or 7)
    end
end)
