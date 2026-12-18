-- System Info — пользовательское приложение Axis OS
local id = "?"
pcall(function() id = tostring(os.getComputerID()) end)
print("Axis 1 — System Info")
print("Computer ID: " .. id)
pcall(function() print("Uptime: " .. tostring(math.floor(os.clock())) .. "s") end)
if fs and fs.getCapacity then
    pcall(function()
        local cap = fs.getCapacity("/") or 0
        local free = fs.getFreeSpace("/") or 0
        print(string.format("Disk used: %d KB / %d KB", math.floor((cap - free) / 1024), math.floor(cap / 1024)))
    end)
end
print("Done.")
