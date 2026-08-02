-- ================================================================
-- SWITCH HUB | CHEST FARM v2 - ALL SEAS
-- Blox Fruits | Bypass Teleport | Smart Collect
-- ================================================================

local Players           = game:GetService("Players")
local Workspace         = game:GetService("Workspace")
local RunService        = game:GetService("RunService")
local TweenService      = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CoreGui           = game:GetService("CoreGui")
local UIS               = game:GetService("UserInputService")

local LP   = Players.LocalPlayer
local Mouse = LP:GetMouse()

-- ================================================================
-- STATE
-- ================================================================
local CFG = {
    Enabled         = false,
    AutoCollect     = true,
    ShowESP         = true,
    UseBypass       = true,
    StopOnDrop      = true,       -- dừng khi item rơi ra
    PauseEvery      = 5,          -- dừng mỗi N rương
    PauseDuration   = 3,          -- dừng bao lâu (giây)
    CollectRadius   = 7,
    TeleportDelay   = 0.08,
    ScanInterval    = 1.2,
    ESPColor        = Color3.fromRGB(255, 215, 0),
}

-- Màu UI
local C = {
    BG    = Color3.fromRGB(13,13,13),
    PANEL = Color3.fromRGB(20,20,20),
    ITEM  = Color3.fromRGB(24,24,24),
    RED   = Color3.fromRGB(255,40,40),
    GOLD  = Color3.fromRGB(255,215,0),
    GREEN = Color3.fromRGB(50,200,80),
    TEXT  = Color3.fromRGB(215,215,215),
    DIM   = Color3.fromRGB(120,120,120),
    OFF   = Color3.fromRGB(45,45,45),
    WHITE = Color3.fromRGB(255,255,255),
    BLUE  = Color3.fromRGB(80,140,255),
}

-- ================================================================
-- CHEST DEFINITIONS — tất cả tên rương trong mọi sea
-- ================================================================
local CHEST_WHITELIST = {
    -- Generic
    "Chest", "chest",
    "GoldChest", "Goldchest",
    "SilverChest", "Silverchest",
    "WoodenChest", "Woodenchest",
    "DiamondChest",
    "Treasure", "treasure",
    "Barrel", "barrel",
    -- Blox Fruits specific
    "ChestBlue", "ChestGreen", "ChestRed",
    "ChestPurple", "ChestYellow",
    "SeaChest", "PirateChest",
    "Box", "LootBox",
}

-- Tags mà models chest thường có
local CHEST_TAGS = {
    "Chest", "chest", "treasure", "loot",
}

-- Folders trong workspace để ưu tiên quét (theo sea)
-- Blox Fruits dùng nhiều tên khác nhau
local PRIORITY_FOLDERS = {
    -- Sea 1
    "Map", "Sea", "Islands", "Island",
    -- Sea 2
    "Map2", "Sea2", "HotAndColdIsland", "SnowIsland",
    -- Sea 3
    "Map3", "Sea3", "Elysian",
    -- Common
    "Chests", "Loot", "Items", "Objects",
    "World", "Game",
}

-- ================================================================
-- COLLECTED SET — vị trí đã nhặt, không nhặt lại
-- ================================================================
local CollectedPositions = {}   -- {x_rounded, y_rounded, z_rounded}
local COLLECT_COOLDOWN   = 300  -- giây không nhặt lại (5 phút)

local function roundPos(v3)
    -- round về 2 studs để tránh floating point
    return math.round(v3.X/2)*2,
           math.round(v3.Y/2)*2,
           math.round(v3.Z/2)*2
end

local function markCollected(pos)
    local x,y,z = roundPos(pos)
    local key = x..","..y..","..z
    CollectedPositions[key] = tick()
end

local function wasCollected(pos)
    local x,y,z = roundPos(pos)
    local key = x..","..y..","..z
    local t = CollectedPositions[key]
    if not t then return false end
    -- xóa nếu quá cooldown
    if tick() - t > COLLECT_COOLDOWN then
        CollectedPositions[key] = nil
        return false
    end
    return true
end

-- ================================================================
-- UTILITY
-- ================================================================
local function safe(f, ...) pcall(f, ...) end

local function getChar()
    return LP.Character
end
local function getHRP()
    local c = getChar()
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function dist(pos)
    local h = getHRP()
    return h and (h.Position - pos).Magnitude or math.huge
end

local function tw(obj, t, props)
    TweenService:Create(obj, TweenInfo.new(t, Enum.EasingStyle.Quad), props):Play()
end

-- Bypass teleport: lerp 4 bước + jitter kín đáo
local function bypassTP(targetCF)
    local hrp = getHRP()
    if not hrp then return end
    local startCF = hrp.CFrame
    if CFG.UseBypass then
        for i = 1, 4 do
            hrp.CFrame = startCF:Lerp(targetCF, i/4)
            task.wait(CFG.TeleportDelay)
        end
    else
        hrp.CFrame = targetCF
    end
end

-- ================================================================
-- CHEST DETECTION
-- ================================================================
local function isChestName(name)
    local lo = name:lower()
    for _, n in pairs(CHEST_WHITELIST) do
        if lo == n:lower() then return true end
        if lo:find(n:lower(), 1, true) then return true end
    end
    return false
end

local function isChest(obj)
    if not obj then return false end
    if not (obj:IsA("BasePart") or obj:IsA("Model") or obj:IsA("MeshPart")) then
        return false
    end
    return isChestName(obj.Name)
end

local function getChestCFrame(obj)
    if obj:IsA("Model") then
        if obj.PrimaryPart then return obj.PrimaryPart.CFrame end
        for _, v in pairs(obj:GetDescendants()) do
            if v:IsA("BasePart") then return v.CFrame end
        end
    elseif obj:IsA("BasePart") or obj:IsA("MeshPart") then
        return obj.CFrame
    end
    return nil
end

local function getChestPart(obj)
    if obj:IsA("Model") then
        return obj.PrimaryPart or obj:FindFirstChildWhichIsA("BasePart")
    end
    return obj
end

-- ================================================================
-- SCANNER
-- ================================================================
local ScannedChests = {}    -- {obj, cf, esp}
local ScanConnections = {}  -- workspace.DescendantAdded connections

local function alreadyScanned(obj)
    for _, d in pairs(ScannedChests) do
        if d.obj == obj then return true end
    end
    return false
end

-- ESP
local function makeESP(obj)
    if not CFG.ShowESP then return nil end
    local part = getChestPart(obj)
    if not part then return nil end
    safe(function()
        for _, v in pairs(part:GetChildren()) do
            if v.Name == "SH_ESP2" then v:Destroy() end
        end
    end)
    local bb = Instance.new("BillboardGui")
    bb.Name = "SH_ESP2"
    bb.Parent = part
    bb.AlwaysOnTop = true
    bb.Size = UDim2.new(0, 90, 0, 36)
    bb.StudsOffset = Vector3.new(0, 3.5, 0)
    local fr = Instance.new("Frame", bb)
    fr.BackgroundColor3 = Color3.fromRGB(10,10,10)
    fr.BackgroundTransparency = 0.28
    fr.Size = UDim2.new(1,0,1,0)
    fr.BorderSizePixel = 0
    local co = Instance.new("UICorner", fr); co.CornerRadius = UDim.new(0,4)
    local nl = Instance.new("TextLabel", fr)
    nl.BackgroundTransparency = 1
    nl.Size = UDim2.new(1,0,0.55,0)
    nl.Text = "💰 " .. obj.Name
    nl.TextColor3 = C.GOLD
    nl.TextSize = 11
    nl.Font = Enum.Font.GothamBold
    nl.TextXAlignment = Enum.TextXAlignment.Center
    local dl = Instance.new("TextLabel", fr)
    dl.Name = "DistL"
    dl.BackgroundTransparency = 1
    dl.Position = UDim2.new(0,0,0.55,0)
    dl.Size = UDim2.new(1,0,0.45,0)
    dl.TextColor3 = C.TEXT
    dl.TextSize = 9
    dl.Font = Enum.Font.Gotham
    dl.TextXAlignment = Enum.TextXAlignment.Center
    dl.Text = "..."
    return bb
end

local function removeESP(data)
    safe(function()
        if data.esp then data.esp:Destroy(); data.esp = nil end
    end)
end

local function addToScan(obj)
    if alreadyScanned(obj) then return end
    local cf = getChestCFrame(obj)
    if not cf then return end
    if wasCollected(cf.Position) then return end
    local esp = makeESP(obj)
    table.insert(ScannedChests, {obj=obj, cf=cf, esp=esp})
end

-- Quét toàn bộ workspace và các sea folders
local function fullScan()
    -- 1) Priority folders
    for _, fname in pairs(PRIORITY_FOLDERS) do
        local folder = Workspace:FindFirstChild(fname, true)
        if folder then
            for _, obj in pairs(folder:GetDescendants()) do
                if isChest(obj) then addToScan(obj) end
            end
        end
    end
    -- 2) Toàn bộ workspace (deep)
    for _, obj in pairs(Workspace:GetDescendants()) do
        if isChest(obj) then addToScan(obj) end
    end
end

-- Realtime: lắng nghe rương mới xuất hiện
local function hookNewDescendants()
    for _, conn in pairs(ScanConnections) do conn:Disconnect() end
    ScanConnections = {}
    local conn = Workspace.DescendantAdded:Connect(function(obj)
        task.wait(0.05) -- đợi parent gán xong
        if isChest(obj) and CFG.Enabled then
            addToScan(obj)
        end
    end)
    table.insert(ScanConnections, conn)
end

-- Cleanup chests đã biến khỏi game
local function cleanupGone()
    for i = #ScannedChests, 1, -1 do
        local d = ScannedChests[i]
        local alive = false
        safe(function()
            alive = d.obj and d.obj.Parent ~= nil
        end)
        if not alive then
            removeESP(d)
            table.remove(ScannedChests, i)
        end
    end
end

-- Sort theo distance
local function sortDist()
    local hrp = getHRP()
    if not hrp then return end
    table.sort(ScannedChests, function(a, b)
        local pa = getChestCFrame(a.obj)
        local pb = getChestCFrame(b.obj)
        local da = pa and (hrp.Position - pa.Position).Magnitude or math.huge
        local db = pb and (hrp.Position - pb.Position).Magnitude or math.huge
        return da < db
    end)
end

-- ================================================================
-- ITEM DROP DETECTION
-- ================================================================
-- Khi rương bị nhặt, Blox Fruits spawn items vào workspace
-- Phát hiện qua DescendantAdded + tên item
local DROP_ITEM_NAMES = {
    "Fragment", "Mastery", "Beli", "Money", "BossItem",
    "DragonScale", "BoneFrag", "MysteriousFragment",
    "PowerFragment", "EternalFragment", "DarkFragment",
    "Shard", "KillerShard", "EnchantedScroll",
    "Bomb", "Shield",   -- tên item trong chest reward
}

local function isDropItem(name)
    local lo = name:lower()
    for _, n in pairs(DROP_ITEM_NAMES) do
        if lo:find(n:lower(), 1, true) then return true end
    end
    return false
end

local dropDetected = false
local dropConn = nil

local function hookDropDetection()
    if dropConn then dropConn:Disconnect() end
    dropDetected = false
    dropConn = Workspace.DescendantAdded:Connect(function(obj)
        if not CFG.StopOnDrop then return end
        if isDropItem(obj.Name) then
            dropDetected = true
        end
    end)
end

-- ================================================================
-- COLLECT REMOTE
-- ================================================================
local function invokeCollect(part)
    safe(function()
        local rem = ReplicatedStorage:FindFirstChild("Remotes")
        if rem then
            local cf = rem:FindFirstChild("CommF_")
            if cf then
                cf:InvokeServer("ChestPickup", part)
                cf:InvokeServer("GetChest", part)
                cf:InvokeServer("CollectItem", part)
                cf:InvokeServer("OpenChest", part)
            end
        end
    end)
end

local function touchCollect(part)
    local hrp = getHRP()
    if not hrp then return end
    safe(function()
        hrp.CFrame = part.CFrame * CFrame.new(0, -1.5, 0)
    end)
end

-- ================================================================
-- MAIN COLLECT LOOP
-- ================================================================
local collectThread  = nil
local totalCollected = 0
local sessionPaused  = false
local statusMsg      = "OFFLINE"
local statusColor    = C.DIM

local function setStatus(msg, col)
    statusMsg = msg; statusColor = col or C.TEXT
end

local function stopFarm()
    CFG.Enabled = false
    collectThread = nil
    setStatus("OFFLINE", C.DIM)
end

local function startFarm()
    if collectThread then return end
    CFG.Enabled = true
    dropDetected = false
    hookDropDetection()
    hookNewDescendants()

    collectThread = task.spawn(function()
        local batchCount = 0   -- rương đã nhặt trong batch hiện tại

        while CFG.Enabled do
            -- 1. Kiểm tra item drop
            if dropDetected and CFG.StopOnDrop then
                setStatus("⚠ ITEM DROP — DỪNG", C.GOLD)
                task.wait(3)
                dropDetected = false
                setStatus("RUNNING", C.GREEN)
            end

            -- 2. Cleanup
            cleanupGone()

            -- 3. Scan thêm nếu list trống
            if #ScannedChests == 0 then
                setStatus("🔍 SCANNING...", C.BLUE)
                fullScan()
                task.wait(CFG.ScanInterval)
                if #ScannedChests == 0 then
                    setStatus("✅ HẾT RƯƠNG", C.GREEN)
                    task.wait(2)
                end
                continue
            end

            -- 4. Pause sau mỗi N rương
            if batchCount >= CFG.PauseEvery then
                batchCount = 0
                setStatus(string.format("⏸ NGHỈ %ds...", CFG.PauseDuration), C.GOLD)
                task.wait(CFG.PauseDuration)
                setStatus("RUNNING", C.GREEN)
            end

            -- 5. Lấy rương gần nhất
            sortDist()
            local data = nil
            for _, d in pairs(ScannedChests) do
                local cf = getChestCFrame(d.obj)
                if cf and not wasCollected(cf.Position) and d.obj.Parent then
                    data = d; break
                end
            end

            if not data then
                -- Tất cả đều đã nhặt
                setStatus("✅ ĐÃ NHẶT HẾT", C.GREEN)
                task.wait(1)
                continue
            end

            -- 6. Teleport đến rương
            local cf = getChestCFrame(data.obj)
            if not cf then
                removeESP(data)
                table.remove(ScannedChests, table.find(ScannedChests, data) or 0)
                continue
            end

            local d = dist(cf.Position)
            setStatus(string.format("🚀 TP → %s (%.0f st)", data.obj.Name, d), C.BLUE)

            if d > CFG.CollectRadius then
                bypassTP(cf * CFrame.new(0, 3.2, 0))
                task.wait(0.1)
            end

            -- 7. Nhặt
            local part = getChestPart(data.obj)
            if part and data.obj.Parent then
                invokeCollect(part)
                touchCollect(part)
                task.wait(0.12)
                -- Đánh dấu đã nhặt
                markCollected(cf.Position)
                batchCount = batchCount + 1
                totalCollected = totalCollected + 1
                setStatus(string.format("✅ Đã nhặt %d | batch %d/%d",
                    totalCollected, batchCount, CFG.PauseEvery), C.GREEN)
                -- Xóa khỏi queue
                removeESP(data)
                local idx = table.find(ScannedChests, data)
                if idx then table.remove(ScannedChests, idx) end
            else
                -- Rương đã biến mất trước khi nhặt
                removeESP(data)
                local idx = table.find(ScannedChests, data)
                if idx then table.remove(ScannedChests, idx) end
            end

            task.wait(0.05)
        end -- while

        collectThread = nil
        setStatus("OFFLINE", C.DIM)
    end) -- task.spawn
end

-- ================================================================
-- UI
-- ================================================================
for _, v in pairs(CoreGui:GetChildren()) do
    if v.Name == "SH_CF2" then v:Destroy() end
end

local Scr = Instance.new("ScreenGui")
Scr.Name = "SH_CF2"
Scr.Parent = CoreGui
Scr.ResetOnSpawn = false
Scr.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
Scr.IgnoreGuiInset = true
Scr.DisplayOrder = 100

local function mkC(p, r) local c=Instance.new("UICorner"); c.CornerRadius=UDim.new(0,r or 6); c.Parent=p; return c end
local function mkS(p, col, th) local s=Instance.new("UIStroke"); s.Color=col; s.Thickness=th or 1; s.Parent=p; return s end
local function mkL(p, txt, sz, col, font, pos, siz, xa)
    local l=Instance.new("TextLabel"); l.Parent=p; l.BackgroundTransparency=1
    l.Text=txt or ""; l.TextSize=sz or 12; l.TextColor3=col or C.TEXT
    l.Font=font or Enum.Font.Gotham
    l.Position=pos or UDim2.new(0,0,0,0); l.Size=siz or UDim2.new(1,0,1,0)
    l.TextXAlignment=xa or Enum.TextXAlignment.Left; l.TextWrapped=true; return l
end

-- Toggle button
local TBtn = Instance.new("TextButton")
TBtn.Parent = Scr
TBtn.BackgroundColor3 = C.BG
TBtn.Position = UDim2.new(0, 15, 1, -80)
TBtn.Size = UDim2.new(0, 50, 0, 50)
TBtn.Text = "💰"; TBtn.TextSize = 22
TBtn.Font = Enum.Font.GothamBold
TBtn.TextColor3 = C.GOLD
TBtn.AutoButtonColor = false
TBtn.ZIndex = 25
mkC(TBtn, 100); mkS(TBtn, C.GOLD, 2)

-- Main frame
local Main = Instance.new("Frame")
Main.Name = "SH_CFMain"
Main.Parent = Scr
Main.BackgroundColor3 = C.BG
Main.BackgroundTransparency = 0.03
Main.Position = UDim2.new(0, 80, 1, -440)
Main.Size = UDim2.new(0, 340, 0, 420)
Main.Active = true; Main.Draggable = true
mkC(Main, 10); mkS(Main, C.GOLD, 1)

-- Header
mkL(Main, "💰 CHEST FARM v2", 16, C.GOLD, Enum.Font.GothamBold,
    UDim2.new(0,12,0,8), UDim2.new(1,-14,0,22))
mkL(Main, "All Seas | Bypass | Smart Queue", 10, C.DIM, Enum.Font.Gotham,
    UDim2.new(0,12,0,28), UDim2.new(1,-14,0,14))

local HDivF = Instance.new("Frame",Main)
HDivF.BackgroundColor3=C.GOLD; HDivF.BackgroundTransparency=0.6
HDivF.Position=UDim2.new(0,0,0,46); HDivF.Size=UDim2.new(1,0,0,1)

-- Status bar
local SBar = Instance.new("Frame",Main)
SBar.BackgroundColor3=C.PANEL; SBar.BackgroundTransparency=0.15
SBar.Position=UDim2.new(0,10,0,54); SBar.Size=UDim2.new(1,-20,0,30)
mkC(SBar,6); mkS(SBar, Color3.fromRGB(40,40,40), 1)

local SDot = Instance.new("Frame",SBar)
SDot.BackgroundColor3=Color3.fromRGB(80,80,80)
SDot.AnchorPoint=Vector2.new(0,0.5); SDot.Position=UDim2.new(0,10,0.5,0)
SDot.Size=UDim2.new(0,8,0,8); mkC(SDot,100)

local STxt = mkL(SBar,"OFFLINE",11,C.DIM,Enum.Font.GothamBold,
    UDim2.new(0,26,0,0),UDim2.new(0.6,0,1,0))

local CountL = mkL(SBar,"0 rương | 0 nhặt",10,C.GOLD,Enum.Font.Gotham,
    UDim2.new(0.38,0,0,0),UDim2.new(0.62,-8,1,0),Enum.TextXAlignment.Right)

-- ================================================================
-- TOGGLE HELPER
-- ================================================================
local function addToggle(yPos, labelTxt, default, callback)
    local f = Instance.new("Frame",Main)
    f.BackgroundColor3=C.ITEM; f.BackgroundTransparency=0.18
    f.Position=UDim2.new(0,10,0,yPos); f.Size=UDim2.new(1,-20,0,28)
    mkC(f,6); mkS(f,Color3.fromRGB(35,35,35),1)
    mkL(f,labelTxt,12,C.TEXT,Enum.Font.Gotham,
        UDim2.new(0,10,0,0),UDim2.new(1,-52,1,0))
    local state=default
    local sb=Instance.new("TextButton",f)
    sb.BackgroundColor3=state and C.RED or C.OFF
    sb.AnchorPoint=Vector2.new(1,0.5); sb.Position=UDim2.new(1,-8,0.5,0)
    sb.Size=UDim2.new(0,36,0,16); sb.Text=""; sb.AutoButtonColor=false
    mkC(sb,100)
    local kn=Instance.new("Frame",sb)
    kn.BackgroundColor3=C.WHITE; kn.AnchorPoint=Vector2.new(0,0.5)
    kn.Position=state and UDim2.new(1,-14,0.5,0) or UDim2.new(0,2,0.5,0)
    kn.Size=UDim2.new(0,12,0,12); mkC(kn,100)
    sb.MouseButton1Click:Connect(function()
        state=not state
        tw(sb,0.15,{BackgroundColor3=state and C.RED or C.OFF})
        tw(kn,0.15,{Position=state and UDim2.new(1,-14,0.5,0) or UDim2.new(0,2,0.5,0)})
        callback(state)
    end)
    return sb, kn, f
end

-- ================================================================
-- TOGGLES UI
-- ================================================================
local Div2 = Instance.new("Frame",Main)
Div2.BackgroundTransparency=0.7; Div2.BackgroundColor3=C.GOLD
Div2.Position=UDim2.new(0,10,0,90); Div2.Size=UDim2.new(1,-20,0,1)

mkL(Main,"CÀI ĐẶT",10,C.GOLD,Enum.Font.GothamBold,
    UDim2.new(0,14,0,96),UDim2.new(1,0,0,14))

addToggle(114,"Auto Collect Rương",true,function(v) CFG.AutoCollect=v end)
addToggle(148,"ESP Hiện Rương",true,function(v)
    CFG.ShowESP=v
    for _,d in pairs(ScannedChests) do
        safe(function()
            if d.esp then d.esp:Destroy(); d.esp=nil end
            if v then d.esp=makeESP(d.obj) end
        end)
    end
end)
addToggle(182,"Bypass Anti-Cheat TP",true,function(v) CFG.UseBypass=v end)
addToggle(216,"Dừng Khi Item Rơi Ra",true,function(v) CFG.StopOnDrop=v end)

-- Pause every N setting
local Div3 = Instance.new("Frame",Main)
Div3.BackgroundTransparency=0.7; Div3.BackgroundColor3=C.GOLD
Div3.Position=UDim2.new(0,10,0,250); Div3.Size=UDim2.new(1,-20,0,1)

mkL(Main,"Dừng sau N rương:",12,C.TEXT,Enum.Font.Gotham,
    UDim2.new(0,14,0,258),UDim2.new(0.55,0,0,16))
local PNVal = mkL(Main,"5",13,C.GOLD,Enum.Font.GothamBold,
    UDim2.new(1,-40,0,258),UDim2.new(0,30,0,16),Enum.TextXAlignment.Right)

local PNTrack = Instance.new("Frame",Main)
PNTrack.BackgroundColor3=C.OFF; PNTrack.Position=UDim2.new(0,10,0,278)
PNTrack.Size=UDim2.new(1,-20,0,6); mkC(PNTrack,100)

local PNFill = Instance.new("Frame",PNTrack)
PNFill.BackgroundColor3=C.GOLD; PNFill.Size=UDim2.new(0.4,0,1,0); mkC(PNFill,100)

local PNKnob = Instance.new("TextButton",PNTrack)
PNKnob.BackgroundColor3=C.WHITE; PNKnob.AnchorPoint=Vector2.new(0.5,0.5)
PNKnob.Position=UDim2.new(0.4,0,0.5,0); PNKnob.Size=UDim2.new(0,14,0,14)
PNKnob.Text=""; PNKnob.AutoButtonColor=false; mkC(PNKnob,100)

mkL(Main,"Thời gian nghỉ (giây):",12,C.TEXT,Enum.Font.Gotham,
    UDim2.new(0,14,0,292),UDim2.new(0.55,0,0,16))
local PDVal = mkL(Main,"3s",13,C.GOLD,Enum.Font.GothamBold,
    UDim2.new(1,-40,0,292),UDim2.new(0,30,0,16),Enum.TextXAlignment.Right)

local PDTrack = Instance.new("Frame",Main)
PDTrack.BackgroundColor3=C.OFF; PDTrack.Position=UDim2.new(0,10,0,312)
PDTrack.Size=UDim2.new(1,-20,0,6); mkC(PDTrack,100)

local PDFill = Instance.new("Frame",PDTrack)
PDFill.BackgroundColor3=C.BLUE; PDFill.Size=UDim2.new(0.2,0,1,0); mkC(PDFill,100)

local PDKnob = Instance.new("TextButton",PDTrack)
PDKnob.BackgroundColor3=C.WHITE; PDKnob.AnchorPoint=Vector2.new(0.5,0.5)
PDKnob.Position=UDim2.new(0.2,0,0.5,0); PDKnob.Size=UDim2.new(0,14,0,14)
PDKnob.Text=""; PDKnob.AutoButtonColor=false; mkC(PDKnob,100)

-- Slider logic (1–20 rương)
local pnDrag, pdDrag = false, false
local function sliderInput(track, fill, knob, inp, minV, maxV, step, onVal)
    local rel = math.clamp((inp.Position.X - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
    local raw = minV + rel*(maxV-minV)
    local v = math.floor(raw/step+0.5)*step
    v = math.clamp(v, minV, maxV)
    local p = (v-minV)/(maxV-minV)
    fill.Size = UDim2.new(p,0,1,0); knob.Position=UDim2.new(p,0,0.5,0)
    onVal(v)
end
PNTrack.InputBegan:Connect(function(i)
    if i.UserInputType==Enum.UserInputType.MouseButton1 then
        sliderInput(PNTrack,PNFill,PNKnob,i,1,20,1,function(v)
            CFG.PauseEvery=v; PNVal.Text=tostring(v) end); pnDrag=true end end)
PNKnob.MouseButton1Down:Connect(function() pnDrag=true end)
PDTrack.InputBegan:Connect(function(i)
    if i.UserInputType==Enum.UserInputType.MouseButton1 then
        sliderInput(PDTrack,PDFill,PDKnob,i,1,15,1,function(v)
            CFG.PauseDuration=v; PDVal.Text=v.."s" end); pdDrag=true end end)
PDKnob.MouseButton1Down:Connect(function() pdDrag=true end)
UIS.InputChanged:Connect(function(i)
    if i.UserInputType==Enum.UserInputType.MouseMovement then
        if pnDrag then sliderInput(PNTrack,PNFill,PNKnob,i,1,20,1,function(v)
            CFG.PauseEvery=v; PNVal.Text=tostring(v) end) end
        if pdDrag then sliderInput(PDTrack,PDFill,PDKnob,i,1,15,1,function(v)
            CFG.PauseDuration=v; PDVal.Text=v.."s" end) end
    end end)
UIS.InputEnded:Connect(function(i)
    if i.UserInputType==Enum.UserInputType.MouseButton1 then
        pnDrag=false; pdDrag=false end end)

-- ================================================================
-- BOTTOM BUTTONS
-- ================================================================
local function mkBtn(xPos, w, txt, col, yPos, cb)
    local b = Instance.new("TextButton",Main)
    b.BackgroundColor3=col; b.BackgroundTransparency=0.38
    b.Position=UDim2.new(0,xPos,0,yPos or 388)
    b.Size=UDim2.new(0,w,0,22)
    b.Text=txt; b.TextColor3=C.WHITE; b.TextSize=11
    b.Font=Enum.Font.GothamBold; b.AutoButtonColor=false; mkC(b,5)
    b.MouseButton1Click:Connect(cb)
    b.MouseEnter:Connect(function() tw(b,0.1,{BackgroundTransparency=0.08}) end)
    b.MouseLeave:Connect(function() tw(b,0.1,{BackgroundTransparency=0.38}) end)
    return b
end

mkBtn(10, 95, "🔍 SCAN", C.GOLD, 358, function()
    task.spawn(fullScan)
end)
mkBtn(113, 95, "🗑 RESET", C.RED, 358, function()
    for _,d in pairs(ScannedChests) do removeESP(d) end
    ScannedChests = {}
    CollectedPositions = {}
    totalCollected = 0
end)
mkBtn(216, 114, "📍 TP NEAREST", C.GREEN, 358, function()
    sortDist()
    local d = ScannedChests[1]
    if d and d.obj and d.obj.Parent then
        local cf = getChestCFrame(d.obj)
        if cf then bypassTP(cf * CFrame.new(0,3.2,0)) end
    end
end)

-- START/STOP button
local startY = 384
local StartBtn = Instance.new("TextButton",Main)
StartBtn.BackgroundColor3=Color3.fromRGB(22,22,22)
StartBtn.BackgroundTransparency=0.08
StartBtn.AnchorPoint=Vector2.new(0.5,0)
StartBtn.Position=UDim2.new(0.5,0,0,startY)
StartBtn.Size=UDim2.new(1,-20,0,28)
StartBtn.Text="▶  START CHEST FARM"
StartBtn.TextColor3=C.GOLD; StartBtn.TextSize=14
StartBtn.Font=Enum.Font.GothamBold; StartBtn.AutoButtonColor=false
mkC(StartBtn,7); mkS(StartBtn,C.GOLD,1)

local farmOn = false
StartBtn.MouseButton1Click:Connect(function()
    farmOn = not farmOn
    if farmOn then
        StartBtn.Text="⏹  STOP CHEST FARM"
        StartBtn.TextColor3=C.RED
        SDot.BackgroundColor3=C.GREEN
        STxt.Text="RUNNING"; STxt.TextColor3=C.GREEN
        startFarm()
    else
        StartBtn.Text="▶  START CHEST FARM"
        StartBtn.TextColor3=C.GOLD
        SDot.BackgroundColor3=Color3.fromRGB(80,80,80)
        STxt.Text="OFFLINE"; STxt.TextColor3=C.DIM
        stopFarm()
    end
end)

-- Toggle visibility
TBtn.MouseButton1Click:Connect(function()
    Main.Visible = not Main.Visible
end)

-- ================================================================
-- UI REFRESH LOOP
-- ================================================================
task.spawn(function()
    while true do
        -- Status text
        if CFG.Enabled then
            STxt.Text = statusMsg
            STxt.TextColor3 = statusColor
            SDot.BackgroundColor3 = statusColor
        end

        -- ESP distance update
        for _, d in pairs(ScannedChests) do
            safe(function()
                if d.esp and d.obj and d.obj.Parent then
                    local cf = getChestCFrame(d.obj)
                    if cf then
                        local dst = dist(cf.Position)
                        local dl = d.esp:FindFirstChild("DistL", true)
                        if dl then dl.Text = string.format("%.0f st", dst) end
                    end
                end
            end)
        end

        CountL.Text = string.format("%d rương | %d nhặt", #ScannedChests, totalCollected)

        task.wait(0.4)
    end
end)

-- Scan lần đầu khi load
task.spawn(function()
    task.wait(1)
    fullScan()
    hookNewDescendants()
end)

-- Periodic re-scan (mỗi N giây)
task.spawn(function()
    while true do
        task.wait(CFG.ScanInterval * 5)
        if CFG.Enabled then
            safe(fullScan)
        end
    end
end)

print("[Switch Hub] Chest Farm v2 loaded! All Seas ready.")
