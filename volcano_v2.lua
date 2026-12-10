--[[
  VOLCANO V2 | Blox Fruits | Fluent UI | MrDon

  MODES
    Automatic (ONE CLICK VOL): one task ("Auto") runs the whole pipeline. Manual movement features pause
                               while it is ON (their toggles are NOT changed) and resume when it is OFF.
    Manual                   : Fast Attack / Ember / Find / Complete / Magnet / Boat / Free Fly,
                               each an independent feature with its own task.

  ENGINE
    Features  -> name = { prio, run }.  One ctx (task context) per running feature.
    ctx       -> alive flag, cancellable sleep/waitUntil, onStop() cleanups.
    Mover     -> movement arbitration by priority (Ember 3 > Find/Complete/Magnet/Auto 2 > Boat 1).
    stopFeature(name) -> alive=false, cleanups run, movement claim released, velocity zeroed, BodyVelocity removed.
    Nothing uses a fixed wait for game logic: waits are Heartbeat-based and cancel the moment a feature stops.

  Game data (from Redz): PrehistoricIsland, volcanorock (red = active), Lava Golem, RE/CollectedDragonEgg,
  DinoBone, BuyBoat/PirateBrigade, CraftItem/Volcanic Magnet, RF/DragonHunter, EmberTemplate.Part.
  Fast Attack: RE/RegisterAttack + RegisterHit (Net module).
]]

if getgenv and getgenv().__VolcanoMrDon then pcall(getgenv().__VolcanoMrDon) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local VIM = game:GetService("VirtualInputManager")
local VirtualUser = game:GetService("VirtualUser")
local Heartbeat = RunService.Heartbeat
local LP = Players.LocalPlayer
local CommF = RS:WaitForChild("Remotes"):WaitForChild("CommF_")

local function root() local c = LP.Character return c and c:FindFirstChild("HumanoidRootPart") end
local function hum() local c = LP.Character return c and c:FindFirstChildOfClass("Humanoid") end
local function posOf(i)
	if not i then return nil end
	if i:IsA("PVInstance") then return i:GetPivot().Position end
	local p = i:FindFirstChildWhichIsA("BasePart", true)
	return p and p.Position
end
local function has(name, list)
	name = name:lower()
	for _, p in ipairs(list) do if name:find(p:lower(), 1, true) then return true end end
	return false
end

---------------------------------------------------------------------
-- CONFIG
---------------------------------------------------------------------
local Config = {
	-- fast attack
	AttackDelay = 0.14, AttackRange = 60, AutoFastAttack = true,
	-- ember (fire) chase
	ChaseSpeed = 450, EmberLead = 0.12, EmberSnap = 6,
	-- boat
	BoatNPCPos = Vector3.new(-16218.683, 9.086, 445.618),
	BoatNPCNames = { "boat", "dealer" },
	BoatName = "PirateBrigade", BuyRetries = 4,
	BoatHeight = 150, BoatSpeed = 300, SeaLevel = 0,
	BoatRamp = 6, ReuseBoatMax = 1500,
	TravelSpeed = 400, ResetTimeout = 30, RespawnSettle = 2.5, SweepTime = 30,
	PickupTries = 3, EggNames = { "dragonegg", "dragon egg", "egg" },
	BoatTurn = 5,
	QuestNPCNames = { "dragon", "hunter" }, QuestRetries = 5, QuestCooldown = 10,
	StallLimit = 60,
	TreeScanRange = 700, TreeRange = 35, TreeStand = 20, TreeDirectHit = true,
	Route = { Vector3.new(-37813.7, 0, 6105.2), Vector3.new(-42250.2, 0, 9247.1) },
	Sweep = { MinX = -45000, MaxX = -17000, MinZ = 0, MaxZ = 14000, RowStep = 3500 },
	-- island
	IslandName = "PrehistoricIsland",
	RockColors = { Color3.fromRGB(185, 53, 56), Color3.fromRGB(185, 53, 57) },
	GolemName = "Lava Golem", RemoveLava = true,
	EnemyRadius = 2500, EventDuration = 20 * 60, IdleLimit = 8, RockTimeout = 12,
	AttackHeight = 6, PickupReach = 40, PickupMoveMax = 800,
	-- magnet
	MagnetName = "Volcanic Magnet",
	Fire = { inv = "Blaze Ember", need = 10 },
	Iron = { inv = "Scrap Metal", need = 10, mob = "Pirate Millionaire", pos = Vector3.new(-289.63, 43.82, 5583.66) },
	TryCraftEvery = 3,
	Dragon = {
		Entrance = Vector3.new(5661.53, 1013.09, -334.96), Dojo = Vector3.new(5841.29, 1208.32, 884.31),
		Hub = Vector3.new(5864.88, 1209.43, 806.50), Hydra = Vector3.new(4620.61, 1002.29, 399.08),
	},
}

local State = {
	FlySpeed = 250, Noclip = true, Target = nil,
	CombatWeapon = "Melee", LavaWeapon = "Melee", TreeWeapon = "Melee",
	Skills = { Combat = { Z = true, X = true, C = true, V = false }, Lava = { Z = true, X = true, C = true } },
}
local Flags = { Auto = false, AutoIsland = false, FastAttack = false, Ember = false, Find = false, Complete = false, Magnet = false, Boat = false, FreeFly = false }
local Conns, UI = {}, {}
local Finished = setmetatable({}, { __mode = "k" })
local Fluent, Window
local Unloaded = false

local Status = { text = "Sẵn sàng", at = os.clock() }     -- what the engine is doing right now (shown on the HUD)
function Status.set(t)
	if Status.text == t then return end
	Status.text, Status.at = t, os.clock()
	if Status.label then pcall(function() Status.label.Text = "🌋 " .. t end) end
end

local function notify(t, c)
	if Fluent then pcall(function() Fluent:Notify({ Title = t, Content = c, Duration = 5 }) end) end
end

---------------------------------------------------------------------
-- ENGINE: movement (Fly / Mover)
---------------------------------------------------------------------
local Fly = { active = false, free = false }
local Mover = { claims = {} }
local bv

function Fly.enable()
	local hrp = root()
	if not hrp then return end
	if not bv or bv.Parent ~= hrp then
		if bv then bv:Destroy() end
		bv = Instance.new("BodyVelocity")
		bv.MaxForce = Vector3.new(1e9, 1e9, 1e9)
		bv.Velocity = Vector3.zero
		bv.Parent = hrp
	end
	Fly.active = true
end
function Fly.stop()                       -- hard stop: no BodyVelocity, no residual velocity
	Fly.active = false
	if bv then bv:Destroy(); bv = nil end
	local hrp = root()
	if hrp then hrp.AssemblyLinearVelocity = Vector3.zero end
end

function Mover.claim(ctx) Mover.claims[ctx] = ctx.prio end
function Mover.blocked(ctx)
	for c, p in pairs(Mover.claims) do
		if c ~= ctx and p > ctx.prio then return true end
	end
	return false
end
function Mover.drop(ctx)
	Mover.claims[ctx] = nil
	if next(Mover.claims) == nil then Fly.stop() end
end

-- NOCLIP ENGINE: one lock per model (boat / character).
-- Locked parts get CanCollide=false immediately, are forced back to false the instant anything (game scripts,
-- Humanoid) flips them, are re-checked every Stepped AND Heartbeat, and parts added later are locked too.
local Clip = { locks = {} }
function Clip.lock(model)
	if not model or Clip.locks[model] then return end
	local L = { orig = {}, conns = {} }
	Clip.locks[model] = L
	local n = 0
	local function hook(p)
		if not p:IsA("BasePart") or L.orig[p] ~= nil then return end
		L.orig[p] = p.CanCollide
		p.CanCollide = false
		n += 1
		L.conns[p] = p:GetPropertyChangedSignal("CanCollide"):Connect(function()
			if p.CanCollide then p.CanCollide = false end
		end)
	end
	for _, d in ipairs(model:GetDescendants()) do hook(d) end
	L.add = model.DescendantAdded:Connect(hook)
	if model ~= LP.Character then warn("[Volcano] noclip locked " .. n .. " parts of " .. model.Name) end
end
function Clip.unlock(model)
	local L = Clip.locks[model]
	if not L then return end
	Clip.locks[model] = nil
	if L.add then L.add:Disconnect() end
	for _, c in pairs(L.conns) do c:Disconnect() end
	for p, v in pairs(L.orig) do if p.Parent then p.CanCollide = v end end
end
local function clipStep()
	local c, bm = LP.Character, Fly.boatModel
	if bm and not bm.Parent then Fly.boatModel = nil; bm = nil end
	for m in pairs(Clip.locks) do                         -- drop locks of models that are no longer wanted
		if m ~= bm and m ~= c then Clip.unlock(m) end
	end
	if bm then Clip.lock(bm) end                          -- boat flight ALWAYS clips boat + rider
	if c then
		if bm or ((Fly.active or Fly.free) and State.Noclip) then Clip.lock(c) else Clip.unlock(c) end
	end
	for _, L in pairs(Clip.locks) do                      -- belt and braces
		for p in pairs(L.orig) do
			if p.Parent and p.CanCollide then p.CanCollide = false end
		end
	end
end
Conns.noclip = RunService.Stepped:Connect(clipStep)       -- before physics
Conns.noclipHB = Heartbeat:Connect(clipStep)              -- after our CFrame writes

-- Smooth stepped flight. Returns true on arrival, false if the feature was stopped.
function Fly.to(pos, ctx, tol, spd)
	tol = tol or 4
	Mover.claim(ctx)
	local h = hum()
	if h and h.SeatPart then h.Sit = false; h.Jump = true end
	local safe
	while ctx._alive do
		local dt = math.min(Heartbeat:Wait(), 0.1)
		if not ctx._alive then break end
		local hrp = root()
		if hrp and not Mover.blocked(ctx) then
			Fly.enable()
			if hrp.Position.Y < -400 and safe then hrp.CFrame = CFrame.new(safe) end     -- fell out of the map
			local delta = pos - hrp.Position
			local d = delta.Magnitude
			if d <= tol then
				hrp.AssemblyLinearVelocity = Vector3.zero
				safe = hrp.Position
				return true
			end
			local np = hrp.Position + delta.Unit * math.min(d, (spd or State.FlySpeed) * dt)
			local flat = Vector3.new(delta.X, 0, delta.Z)
			if flat.Magnitude > 1 then hrp.CFrame = CFrame.lookAt(np, np + flat)
			else hrp.CFrame = CFrame.new(np) * hrp.CFrame.Rotation end
			hrp.AssemblyLinearVelocity = Vector3.zero
		end
	end
	return false
end

---------------------------------------------------------------------
-- ENGINE: features / tasks
---------------------------------------------------------------------
local Features, Running = {}, {}

local function newCtx(name, prio)
	local ctx = { name = name, prio = prio, _alive = true, _cleanups = {}, stopped = Instance.new("BindableEvent") }
	function ctx.onStop(fn) table.insert(ctx._cleanups, fn) end
	function ctx.sleep(t)
		local t0 = os.clock()
		while ctx._alive and os.clock() - t0 < t do Heartbeat:Wait() end
		return ctx._alive
	end
	function ctx.waitUntil(cond, timeout)
		local t0 = os.clock()
		while ctx._alive do
			local v = cond()
			if v then return v end
			if timeout and os.clock() - t0 >= timeout then return nil end
			Heartbeat:Wait()
		end
		return nil
	end
	function ctx.park() if ctx._alive then ctx.stopped.Event:Wait() end end
	return ctx
end

local function teardown(ctx)
	ctx._alive = false
	for i = #ctx._cleanups, 1, -1 do pcall(ctx._cleanups[i]) end
	ctx._cleanups = {}
	Mover.drop(ctx)
	ctx.stopped:Fire()
end

local function syncUI(name)
	local t = UI[name]
	if t and t.Value ~= Flags[name] then pcall(function() t:SetValue(Flags[name]) end) end
end

local function stopFeature(name)
	local ctx = Running[name]
	if not ctx then return end
	Running[name] = nil
	teardown(ctx)
end

local applyAll
local restarts = {}
local function startFeature(name)
	if Running[name] then return end
	local f = Features[name]
	local ctx = newCtx(name, f.prio)
	Running[name] = ctx
	task.spawn(function()
		local ok, err = pcall(f.run, ctx)
		if not ok then
			warn("[Volcano] " .. name .. ": " .. tostring(err)); notify(name, "Lỗi: " .. tostring(err))
			local r = restarts[name] or { n = 0, t = os.clock() }
			if os.clock() - r.t > 60 then r.n, r.t = 0, os.clock() end
			r.n += 1; restarts[name] = r
			if r.n <= 3 and Running[name] == ctx then          -- self-heal: tear down, start again if still wanted
				Running[name] = nil
				teardown(ctx)
				task.delay(1, function() if not Unloaded then applyAll() end end)
				return
			end
		end
		if Running[name] == ctx then            -- ended on its own: make the UI tell the truth
			Running[name] = nil
			teardown(ctx)
			if Flags[name] then Flags[name] = false; syncUI(name) end
		end
	end)
end

local function desired()
	local auto, cyc = Flags.Auto, Flags.AutoIsland
	local busy = auto or cyc
	return {
		Auto = auto,
		AutoIsland = cyc and not auto,
		FastAttack = Flags.FastAttack or (busy and Config.AutoFastAttack),
		FreeFly = Flags.FreeFly,
		Ember = (not busy) and Flags.Ember,
		Find = (not busy) and Flags.Find,
		Complete = (not busy) and Flags.Complete,
		Magnet = (not busy) and Flags.Magnet,
		Boat = (not busy) and Flags.Boat,
	}
end

function applyAll()
	local d = desired()
	for name in pairs(Features) do if Running[name] and not d[name] then stopFeature(name) end end
	for name in pairs(Features) do if d[name] and not Running[name] then startFeature(name) end end
end

local function setFlag(name, v)
	v = v and true or false
	if Flags[name] == v then return end
	Flags[name] = v
	if v and name == "Auto" and Flags.AutoIsland then Flags.AutoIsland = false; syncUI("AutoIsland") end
	if v and name == "AutoIsland" and Flags.Auto then Flags.Auto = false; syncUI("Auto") end
	applyAll()
end

-- "Stop Tween": every feature OFF, every movement cancelled, UI synced.
local function StopTween()
	for name in pairs(Flags) do Flags[name] = false end
	applyAll()
	Mover.claims = {}
	Fly.stop()
	for name in pairs(UI) do syncUI(name) end
end

local softRecover = function(reason) end             -- real body assigned once Boat exists
local function loop(ctx, step)
	local errs = 0
	while ctx._alive do
		local ok, err = pcall(step)
		if ok then
			errs = 0
		else
			errs += 1
			warn("[Volcano] " .. ctx.name .. ": " .. tostring(err))
			if errs >= 5 then softRecover(ctx.name .. " x" .. errs); errs = 0 end
			ctx.sleep(math.min(0.5 * 2 ^ math.max(errs - 1, 0), 4))
		end
		if ctx._alive then Heartbeat:Wait() end
	end
end

---------------------------------------------------------------------
-- Inventory (non-blocking cache)
---------------------------------------------------------------------
local Inv = { data = nil, at = 0, busy = false }
local function refreshInv()
	if Inv.busy then return end
	Inv.busy = true
	task.spawn(function()
		local ok, inv = pcall(function() return CommF:InvokeServer("getInventory") end)
		if ok and type(inv) == "table" then Inv.data = inv; Inv.at = os.clock() end
		Inv.busy = false
	end)
end
local function invCount(name)
	if os.clock() - Inv.at > 3 then refreshInv() end
	local n = 0
	for _, it in ipairs(Inv.data or {}) do
		if type(it) == "table" and it.Name and it.Name:lower() == name:lower() then n += tonumber(it.Count) or 1 end
	end
	return n
end
local function syncInv(ctx)
	local before = Inv.at
	Inv.at = 0
	refreshInv()
	ctx.waitUntil(function() return Inv.at > before end, 3)
end
local function hasMagnet() return invCount(Config.MagnetName) > 0 end
refreshInv()   -- pre-warm so ONE CLICK never waits for the first inventory call

local function findNPC(patterns)
	local f = workspace:FindFirstChild("NPCs")
	if not f then return nil end
	for _, n in ipairs(f:GetChildren()) do if has(n.Name, patterns) then return n end end
end

---------------------------------------------------------------------
-- Combat helpers (weapon + skills)
---------------------------------------------------------------------
local function pressKey(k)
	local code = Enum.KeyCode[k]
	VIM:SendKeyEvent(true, code, false, game)
	Heartbeat:Wait()
	VIM:SendKeyEvent(false, code, false, game)
end
local function click()
	local v = workspace.CurrentCamera.ViewportSize / 2
	VIM:SendMouseButtonEvent(v.X, v.Y, 0, true, game, 0)
	VIM:SendMouseButtonEvent(v.X, v.Y, 0, false, game, 0)
end
local function autoHaki()
	local c = LP.Character
	if c and not c:FindFirstChild("HasBuso") then pcall(function() CommF:InvokeServer("Buso") end) end
end
local function findTool(kind)
	for _, cont in ipairs({ LP.Character, LP.Backpack }) do
		if cont then
			for _, t in ipairs(cont:GetChildren()) do
				if t:IsA("Tool") and t.ToolTip == kind then return t end
			end
		end
	end
end
local function equip(kind)
	local t = findTool(kind)
	if not t then return nil end
	if t.Parent ~= LP.Character then
		local h = hum()
		if h then
			h:EquipTool(t)
			local t0 = os.clock()
			while t.Parent ~= LP.Character and os.clock() - t0 < 0.5 do Heartbeat:Wait() end
		end
	end
	return t
end
local function hasSkill(tool, k)
	local ok, g = pcall(function() return LP.PlayerGui.Main.Skills:FindFirstChild(tool.Name) end)
	if not ok or not g then return true end
	return g:FindFirstChild(k) ~= nil
end
local function skillReady(tool, k)
	local ok, f = pcall(function() return LP.PlayerGui.Main.Skills[tool.Name][k] end)
	if not ok or not f then return true end
	local cd = f:FindFirstChild("Cooldown")
	return not (cd and cd:IsA("GuiObject") and cd.Size.X.Scale > 0.02)
end
local function fastAttackOn() return Running.FastAttack ~= nil end

-- Skills follow the selection; M1 is left to Fast Attack when it is running (no double hits).
local function useWeapon(kind, skills)
	local tool = equip(kind)
	if not tool then return false end
	for _, k in ipairs({ "Z", "X", "C", "V" }) do
		if skills[k] and hasSkill(tool, k) and skillReady(tool, k) then pressKey(k) end
	end
	if not fastAttackOn() then click() end
	return true
end

local function scanLoadout()
	local lines = {}
	for _, cont in ipairs({ LP.Character, LP.Backpack }) do
		if cont then
			for _, t in ipairs(cont:GetChildren()) do
				if t:IsA("Tool") then
					local ks = {}
					for _, k in ipairs({ "Z", "X", "C", "V" }) do if hasSkill(t, k) then table.insert(ks, k) end end
					table.insert(lines, t.Name .. " [" .. tostring(t.ToolTip) .. "]: " .. table.concat(ks, "/"))
				end
			end
		end
	end
	notify("Loadout", #lines > 0 and table.concat(lines, "\n") or "Không thấy vũ khí")
end

local function alive_(m)
	if not m or not m.Parent then return false end
	local h = m:FindFirstChildOfClass("Humanoid")
	return h ~= nil and h.Health > 0 and m:FindFirstChild("HumanoidRootPart") ~= nil
end
local function enemies(center, radius, names)
	local out, f = {}, workspace:FindFirstChild("Enemies")
	if not f then return out end
	for _, m in ipairs(f:GetChildren()) do
		if alive_(m) and (not names or table.find(names, m.Name))
			and (m.HumanoidRootPart.Position - center).Magnitude <= radius then
			table.insert(out, m)
		end
	end
	return out
end

---------------------------------------------------------------------
-- FAST ATTACK (RegisterAttack / RegisterHit) - independent feature
---------------------------------------------------------------------
local AttackRE, HitRE
local function resolveAttackRemotes()
	local mods = RS:FindFirstChild("Modules")
	local net = mods and mods:FindFirstChild("Net")
	if not net then return end
	AttackRE = AttackRE or net:FindFirstChild("RE/RegisterAttack")
	if not HitRE then
		pcall(function()
			local m = require(net)
			if m and m.RemoteEvent then HitRE = m:RemoteEvent("RegisterHit", true) end
		end)
	end
end

local function fastHit(target)
	local char = LP.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local tRoot = target:FindFirstChild("HumanoidRootPart")
	local tool = char and char:FindFirstChildOfClass("Tool")
	if not (hrp and tRoot and tool and alive_(target)) then return false end
	if (hrp.Position - tRoot.Position).Magnitude > Config.AttackRange then return false end
	local wt = tool:GetAttribute("WeaponType")
	if wt ~= "Melee" and wt ~= "Sword" then return false end
	pcall(tool.Activate, tool)
	if AttackRE then pcall(AttackRE.FireServer, AttackRE) end
	if HitRE then
		local part = target:FindFirstChild("Head") or tRoot
		pcall(HitRE.FireServer, HitRE, part, { { target, part } }, {},
			tostring(LP.UserId):sub(2, 4) .. tostring(math.floor(os.clock() * 1000)))
	end
	return true
end

local function pickAttackTarget()
	local hrp = root()
	if not hrp then return nil end
	local t = State.Target
	if t and alive_(t) and (t.HumanoidRootPart.Position - hrp.Position).Magnitude <= Config.AttackRange then return t end
	local f = workspace:FindFirstChild("Enemies")
	if not f then return nil end
	local best, bd = nil, Config.AttackRange
	for _, m in ipairs(f:GetChildren()) do
		if alive_(m) then
			local d = (m.HumanoidRootPart.Position - hrp.Position).Magnitude
			if d < bd then best, bd = m, d end
		end
	end
	return best
end

Features.FastAttack = { prio = 0, run = function(ctx)
	resolveAttackRemotes()
	if not (AttackRE and HitRE) then notify("Fast Attack", "Không thấy RegisterAttack/RegisterHit, chỉ dùng Tool:Activate") end
	local last = 0
	local conn = Heartbeat:Connect(function()
		local now = os.clock()
		if now - last < Config.AttackDelay then return end
		local t = pickAttackTarget()
		if t and fastHit(t) then last = now else last = now - Config.AttackDelay + 0.05 end
	end)
	ctx.onStop(function() conn:Disconnect() end)
	ctx.park()
end }

---------------------------------------------------------------------
-- EMBER (fire) tracking: event driven, position re-read every frame
---------------------------------------------------------------------
local Ember = { changed = Instance.new("BindableEvent") }
function Ember.part()
	local et = workspace:FindFirstChild("EmberTemplate")
	local p = et and et:FindFirstChild("Part")
	if p and p:IsA("BasePart") and p.Parent then return p end
end
local function watchEmber(c)
	if c.Name ~= "EmberTemplate" then return end
	if Conns.emberKid then Conns.emberKid:Disconnect() end
	Conns.emberKid = c.ChildAdded:Connect(function() Ember.changed:Fire() end)
	Ember.changed:Fire()
end
Conns.emberAdd = workspace.ChildAdded:Connect(watchEmber)
Conns.emberDel = workspace.ChildRemoved:Connect(function(c) if c.Name == "EmberTemplate" then Ember.changed:Fire() end end)
do local e = workspace:FindFirstChild("EmberTemplate") if e then watchEmber(e) end end

-- Chases the live position (with velocity lead). Never aims at an old position.
local function chaseEmber(ctx)
	Mover.claim(ctx)
	local h = hum()
	if h and h.SeatPart then h.Sit = false; h.Jump = true end
	local last, vel = nil, Vector3.zero
	while ctx._alive do
		local dt = Heartbeat:Wait()
		local part, hrp = Ember.part(), root()
		if not part then break end
		if hrp then
			Fly.enable()
			local pos = part.Position
			if last then vel = vel:Lerp((pos - last) / math.max(dt, 1e-3), 0.6) end
			last = pos
			local delta = (pos + vel * Config.EmberLead) - hrp.Position
			local d = delta.Magnitude
			if d <= Config.EmberSnap then
				hrp.CFrame = CFrame.new(pos)                                       -- land on it
			else
				local sp = Config.ChaseSpeed + vel.Magnitude                       -- never slower than the target
				hrp.CFrame = CFrame.new(hrp.Position + delta.Unit * math.min(d, sp * dt))
			end
			hrp.AssemblyLinearVelocity = Vector3.zero
		end
	end
	Mover.drop(ctx)
end

Features.Ember = { prio = 3, run = function(ctx)
	ctx.onStop(function() Ember.changed:Fire() end)       -- wakes the wait below
	while ctx._alive do
		if Ember.part() then chaseEmber(ctx) else Ember.changed.Event:Wait() end
	end
end }

---------------------------------------------------------------------
-- Pickups (DinoBone + egg remote)
---------------------------------------------------------------------
local boneCache, boneAt, eggAt = {}, 0, 0
local function scanBones()
	if os.clock() - boneAt < 3 then return boneCache end
	boneAt, boneCache = os.clock(), {}
	for _, d in ipairs(workspace:GetDescendants()) do
		if d:IsA("BasePart") and d.Name == "DinoBone" then table.insert(boneCache, d) end
	end
	return boneCache
end
local function touch(part)
	local hrp = root()
	if not hrp or not part.Parent then return end
	if firetouchinterest then pcall(function() firetouchinterest(hrp, part, 0); firetouchinterest(hrp, part, 1) end) end
	local pp = part:FindFirstChildWhichIsA("ProximityPrompt", true)
	if pp and fireproximityprompt then pcall(fireproximityprompt, pp) end
end
local function collect(move, ctx)
	if os.clock() - eggAt > 1 then
		eggAt = os.clock()
		pcall(function() RS.Modules.Net["RE/CollectedDragonEgg"]:FireServer() end)
	end
	local hrp = root()
	if not hrp then return end
	for _, b in ipairs(scanBones()) do
		if b.Parent then
			local d = (b.Position - hrp.Position).Magnitude
			if d <= Config.PickupReach then touch(b)
			elseif move and ctx and ctx._alive and d <= Config.PickupMoveMax then
				Fly.to(b.Position, ctx, 4); touch(b)
			end
		end
	end
end

-- Eggs: any Model/BasePart whose name matches Config.EggNames (name is a best guess: adjust if your island uses another).
local eggCache, eggScanAt = {}, 0
local function scanEggs()
	if os.clock() - eggScanAt < 0.7 then return eggCache end
	eggScanAt, eggCache = os.clock(), {}
	local enemiesF = workspace:FindFirstChild("Enemies")
	for _, d in ipairs(workspace:GetDescendants()) do
		if (d:IsA("Model") or d:IsA("BasePart")) and has(d.Name, Config.EggNames)
			and not (LP.Character and d:IsDescendantOf(LP.Character))
			and not (enemiesF and d:IsDescendantOf(enemiesF))
			and not (d.Parent and d.Parent:IsA("Model") and has(d.Parent.Name, Config.EggNames)) then
			table.insert(eggCache, d)
		end
	end
	return eggCache
end

-- One attempt at one egg: fly to it, touch / prompt / remote, success = the egg is gone.
local function tryEgg(ctx, egg)
	local pos = posOf(egg)
	if not pos then return not egg.Parent end
	if not Fly.to(pos + Vector3.new(0, 3, 0), ctx, 4) then return false end
	local part = egg:IsA("BasePart") and egg or egg:FindFirstChildWhichIsA("BasePart", true)
	if part then touch(part) end
	eggAt = 0
	pcall(function() RS.Modules.Net["RE/CollectedDragonEgg"]:FireServer() end)
	ctx.waitUntil(function() return not egg.Parent end, 1.5)
	return not egg.Parent
end

-- Phase 1 eggs (max PickupTries per egg, then skipped), phase 2 bones (same rule). Phase 2 ALWAYS runs,
-- and nothing in here can throw out of the function or block the cycle.
local function sweepLoot(ctx, maxTime)
	local tries = {}
	-- phase 1: eggs
	pcall(function()
		local t0, found = os.clock(), false
		while ctx._alive and os.clock() - t0 < maxTime do
			local hrp, best, bd = root(), nil, math.huge
			if hrp then
				eggScanAt = 0
				for _, egg in ipairs(scanEggs()) do
					if egg.Parent and (tries[egg] or 0) < Config.PickupTries then
						local pos = posOf(egg)
						local d = pos and (pos - hrp.Position).Magnitude or math.huge
						if d <= Config.PickupMoveMax and d < bd then best, bd = egg, d end
					end
				end
			end
			if not best then break end                  -- none left (or every remaining one was given up on)
			found = true
			tries[best] = (tries[best] or 0) + 1
			local ok = false
			pcall(function() ok = tryEgg(ctx, best) end)
			if ok then
				tries[best] = nil
			elseif tries[best] >= Config.PickupTries then
				warn("[Volcano] egg skipped after " .. Config.PickupTries .. " failed tries: " .. best.Name)
			end
		end
		if not found and ctx._alive then                -- no egg object seen: still fire the remote (old behaviour)
			eggAt = 0
			collect(false, ctx)
		end
	end)
	-- phase 2: bones
	pcall(function()
		local t0, misses = os.clock(), 0
		while ctx._alive and os.clock() - t0 < maxTime do
			local hrp, best, bd = root(), nil, math.huge
			boneAt = 0
			if hrp then
				for _, b in ipairs(scanBones()) do
					if b.Parent and (tries[b] or 0) < Config.PickupTries then
						local d = (b.Position - hrp.Position).Magnitude
						if d <= Config.PickupMoveMax and d < bd then best, bd = b, d end
					end
				end
			end
			if best then
				misses = 0
				tries[best] = (tries[best] or 0) + 1
				pcall(function() Fly.to(best.Position, ctx, 4); touch(best) end)
				ctx.sleep(0.15)
			else
				misses += 1
				if misses >= 3 then break end
				ctx.sleep(0.4)
			end
		end
	end)
end

local function fight(ctx, mob, kind, skills, maxT)
	local t0 = os.clock()
	State.Target = mob
	while ctx._alive and alive_(mob) and os.clock() - t0 < maxT do
		if ctx.auto and Ember.part() then break end
		Fly.to(mob.HumanoidRootPart.Position + Vector3.new(0, Config.AttackHeight, 0), ctx, 3)
		autoHaki()
		useWeapon(kind, skills)
		collect(false, ctx)
	end
	State.Target = nil
end

---------------------------------------------------------------------
-- Boat
---------------------------------------------------------------------
local Boat = { waterY = nil, bv = nil, cur = 0, reached = false, snaps = 0, yaw = nil, target = nil, arrived = false,
	ctx = nil, conn = nil, stash = {}, lastSit = 0, lastNeut = 0 }
local Cycle = { fresh = false, phase = "idle" }
local function seatOf(b) return b and b:FindFirstChild("VehicleSeat") end
local function myBoat()
	local boats = workspace:FindFirstChild("Boats")
	if not boats then return nil end
	for _, b in ipairs(boats:GetChildren()) do
		if seatOf(b) then
			local o = b:FindFirstChild("Owner")
			if o then
				if o.Value == LP or o.Value == LP.Name then return b end
			elseif b.Name == Config.BoatName then
				return b
			end
		end
	end
end
local function setWaterY(b)
	if Boat.waterY then return end
	local y = seatOf(b).Position.Y
	Boat.waterY = (y < 30) and y or Config.SeaLevel
end

local function sitOn(ctx, b)
	local seat, h, hrp = seatOf(b), hum(), root()
	if seat and h and hrp and h.SeatPart ~= seat then
		Fly.stop()
		hrp.CFrame = seat.CFrame * CFrame.new(0, 2, 0)
		pcall(function() seat:Sit(h) end)
		ctx.waitUntil(function() return h.SeatPart == seat end, 1)
	end
end

local function ensureBoat(ctx, fresh)
	local old = myBoat()
	if old and not fresh then setWaterY(old) return old end
	if old then                                     -- fresh requested: keep the old boat only if it is still near Tiki
		local s = seatOf(old)
		if s and (s.Position - Config.BoatNPCPos).Magnitude <= Config.ReuseBoatMax then setWaterY(old) return old end
	end
	local h = hum()
	if h and h.SeatPart then h.Sit = false; h.Jump = true end
	if not Fly.to(Config.BoatNPCPos + Vector3.new(0, 3, 0), ctx, 6) then return nil end
	local npc = findNPC(Config.BoatNPCNames)
	local p = npc and posOf(npc)
	if p then Fly.to(p + Vector3.new(0, 3, 6), ctx, 8) end
	local b
	for _ = 1, Config.BuyRetries do
		if not ctx._alive then break end
		pcall(function() CommF:InvokeServer("BuyBoat", Config.BoatName) end)
		b = ctx.waitUntil(function()
			local nb = myBoat()
			if nb and nb ~= old then return nb end
		end, 3)
		if b then break end
	end
	Mover.drop(ctx)
	if not b and old then b = old end               -- could not buy a new one: reuse the old
	if not b then notify("Boat", "Mua thuyền thất bại (đủ tiền? đang ở Sea 3?)") return nil end
	setWaterY(b)
	return b
end

-- BOAT FLIGHT = ONE controller (Heartbeat). boatTo / Features.Boat only set Boat.target; nobody else writes the boat.
--  * the game's own movers inside the boat (Body*/LinearVelocity/Align*...) are removed/disabled: they were fighting
--    our CFrame (shaking, turning, falling) and are restored on detach
--  * heading = smoothed yaw toward the target, no per-frame lookAt flips; height = smooth clamp to the target Y
--  * a zero BodyVelocity of ours cancels gravity/drift; noclip is locked by Clip before the first move
local MOVER_CLASSES = { "LinearVelocity", "AngularVelocity", "VectorForce", "Torque", "AlignPosition", "AlignOrientation", "LineForce" }
function Boat.neutralize(b)
	for _, d in ipairs(b:GetDescendants()) do
		if d ~= Boat.bv then
			if d:IsA("BodyMover") then
				Boat.stash[d] = { parent = d.Parent }
				d.Parent = nil
			else
				for _, cn in ipairs(MOVER_CLASSES) do
					if d:IsA(cn) then
						if d.Enabled then Boat.stash[d] = { enabled = true }; d.Enabled = false end
						break
					end
				end
			end
		end
	end
end

function Boat.step(dt)
	dt = math.min(dt, 0.1)
	local b, ctx = Fly.boatModel, Boat.ctx
	if not (b and b.Parent and ctx and ctx._alive) then return end
	local seat = seatOf(b)
	if not seat then return end
	if Mover.blocked(ctx) then return end              -- a higher-priority feature owns movement right now
	if not Boat.waterY then setWaterY(b) end
	if not Boat.bv or Boat.bv.Parent ~= seat then Boat.attach(ctx, b) end
	local now = os.clock()
	if now - Boat.lastNeut > 0.25 then Boat.lastNeut = now; Boat.neutralize(b) end
	-- keep the rider seated (rarely needed; 1.5 s cooldown so it can never spam)
	local h, hrp = hum(), root()
	if h and hrp and h.Health > 0 and h.SeatPart ~= seat and now - Boat.lastSit > 1.5 then
		Boat.lastSit = now
		hrp.CFrame = seat.CFrame * CFrame.new(0, 2, 0)
		pcall(function() seat:Sit(h) end)
	end
	local cf = seat.CFrame
	local p = cf.Position
	local ty = Boat.waterY + Config.BoatHeight
	local yaw = Boat.yaw or select(2, cf:ToEulerAnglesYXZ())
	local nx, ny, nz = p.X, p.Y, p.Z
	if p.Y >= ty - 3 then Boat.reached = true end
	Boat.arrived = false
	local moving = false
	local tgt = Boat.target
	if tgt and (Boat.reached or p.Y >= ty - 8) then          -- horizontal travel only once at height
		local dx, dz = tgt.X - p.X, tgt.Z - p.Z
		local dist = math.sqrt(dx * dx + dz * dz)
		if dist < 30 then
			Boat.arrived = true
		else
			moving = true
			Boat.cur += (Config.BoatSpeed - Boat.cur) * math.min(1, dt * Config.BoatRamp)
			local s = math.min(dist, Boat.cur * dt)
			nx, nz = p.X + dx / dist * s, p.Z + dz / dist * s
			if dist > 60 then                                -- near the target the heading is frozen (no flip-flopping)
				local want = math.atan2(-dx, -dz)
				local diff = (want - yaw + math.pi) % (2 * math.pi) - math.pi
				yaw += diff * math.min(1, dt * Config.BoatTurn)
			end
		end
	end
	if not moving and not Boat.arrived then Boat.cur *= math.max(0, 1 - dt * 4) end
	-- height: one smooth clamp toward ty (no climb/hold mode switching)
	if Boat.reached and p.Y < ty - 25 then
		Boat.snaps += 1
		warn("[Volcano] boat dropped, height restored (#" .. Boat.snaps .. ")")
		ny = ty
	else
		local vmax = math.max(Config.BoatSpeed, 150)
		ny = p.Y + math.clamp(ty - p.Y, -vmax * dt, vmax * dt)
	end
	Boat.yaw = yaw
	seat.CFrame = CFrame.new(nx, ny, nz) * CFrame.Angles(0, yaw, 0)
	seat.AssemblyLinearVelocity = Vector3.zero
	seat.AssemblyAngularVelocity = Vector3.zero
end

function Boat.attach(ctx, b)
	local seat = seatOf(b)
	if not seat then return end
	if Fly.boatModel and Fly.boatModel ~= b then Boat.detach() end
	Boat.ctx = ctx
	Fly.boatModel = b
	Clip.lock(b)                                       -- noclip is on BEFORE the first move
	if LP.Character then Clip.lock(LP.Character) end
	if not Boat.bv or Boat.bv.Parent ~= seat then
		if Boat.bv then Boat.bv:Destroy() end
		local v = Instance.new("BodyVelocity")
		v.MaxForce = Vector3.new(1e10, 1e10, 1e10)
		v.Velocity = Vector3.zero
		v.Parent = seat
		Boat.bv = v
	end
	if not Boat.conn then
		Boat.conn = Heartbeat:Connect(function(dt)
			local ok, err = pcall(Boat.step, dt)
			if not ok then warn("[Volcano] boat controller: " .. tostring(err)) end
		end)
	end
	if not ctx._boatHook then ctx._boatHook = true; ctx.onStop(function() Boat.detach() end) end
end

function Boat.detach()
	if Boat.conn then Boat.conn:Disconnect(); Boat.conn = nil end
	if Boat.bv then Boat.bv:Destroy(); Boat.bv = nil end
	for d, info in pairs(Boat.stash) do                -- give the game its movers back
		pcall(function()
			if info.parent then d.Parent = info.parent elseif info.enabled then d.Enabled = true end
		end)
	end
	Boat.stash = {}
	if Fly.boatModel then Clip.unlock(Fly.boatModel) end
	Fly.boatModel = nil
	Boat.target, Boat.ctx = nil, nil
	Boat.cur, Boat.reached, Boat.yaw, Boat.arrived = 0, false, nil, false
end
softRecover = function(reason)
	warn("[Volcano] recover: " .. tostring(reason))
	Mover.claims = {}
	Fly.stop()
	pcall(Boat.detach)
end

-- Fly the boat to target (x/z; height is automatic). Returns stopIf() result (boat halted on the spot), or nil on arrival/stop.
local function boatTo(ctx, b, target, stopIf)
	if not Boat.waterY then setWaterY(b) end
	Mover.claim(ctx)
	Boat.attach(ctx, b)
	Boat.target, Boat.arrived = target, false
	while ctx._alive and b.Parent do
		Heartbeat:Wait()
		local found = stopIf and stopIf()
		if found then                                  -- island seen: stop dead, right now
			Boat.target, Boat.cur = nil, 0
			local s = seatOf(b)
			if s then s.AssemblyLinearVelocity = Vector3.zero; s.AssemblyAngularVelocity = Vector3.zero end
			return found
		end
		if not seatOf(b) then return nil end
		if Boat.arrived then return nil end            -- keep the target: the controller just holds until the next leg
	end
	return nil
end

---------------------------------------------------------------------
-- Island
---------------------------------------------------------------------
local function getIsland()
	local map = workspace:FindFirstChild("Map")
	local i = map and map:FindFirstChild(Config.IslandName)
	if i and not Finished[i] then return i end
end
local function islandCenter(island)
	local core = island:FindFirstChild("Core")
	local relic = core and core:FindFirstChild("PrehistoricRelic")
	local skull = relic and relic:FindFirstChild("Skull")
	return (skull and skull.Position) or posOf(island)
end

local Patrol = { idx = 1, pts = nil }
local function patrolPoints()
	local pts = {}
	for _, p in ipairs(Config.Route) do table.insert(pts, p) end
	local s, flip = Config.Sweep, false
	for z = s.MinZ, s.MaxZ, s.RowStep do
		local a, b = s.MinX, s.MaxX
		if flip then a, b = b, a end
		table.insert(pts, Vector3.new(a, 0, z)); table.insert(pts, Vector3.new(b, 0, z))
		flip = not flip
	end
	return pts
end

-- One patrol leg (keeps its index, so an interruption resumes where it stopped).
local function searchIsland(ctx)
	local b = ensureBoat(ctx, Cycle.fresh)
	if not b then ctx.sleep(1) return nil end
	Cycle.fresh = false
	sitOn(ctx, b)
	local mg = LP.Backpack:FindFirstChild(Config.MagnetName)      -- best effort, usage unverified
	local h = hum()
	if mg and h then pcall(function() h:EquipTool(mg) end) end
	Patrol.pts = Patrol.pts or patrolPoints()
	local r = boatTo(ctx, b, Patrol.pts[Patrol.idx], function()
		local isl = getIsland()
		if isl then return isl end
		if ctx.auto and Ember.part() then return "EMBER" end
	end)
	if r == nil and ctx._alive then Patrol.idx = Patrol.idx % #Patrol.pts + 1 end
	return r
end

local function rockActive(mp)
	if not mp or not mp.Parent then return false end
	for _, c in ipairs(Config.RockColors) do if mp.Color == c then return true end end
	return false
end
local function activeRocks(island)
	local out = {}
	local core = island:FindFirstChild("Core")
	local vr = core and core:FindFirstChild("VolcanoRocks")
	if not vr then return out end
	for _, m in ipairs(vr:GetChildren()) do
		if m:IsA("Model") then
			local mp = m:FindFirstChild("volcanorock")
			if mp and mp:IsA("MeshPart") and rockActive(mp) then table.insert(out, mp) end
		end
	end
	return out
end
local function removeLava(island)
	pcall(function()
		local core = island:FindFirstChild("Core")
		local il = core and core:FindFirstChild("InteriorLava")
		if il and il:IsA("Model") then il:Destroy() end
		for _, d in ipairs(island:GetDescendants()) do
			if (d:IsA("Part") or d:IsA("MeshPart")) and d.Name:lower():find("lava") then d:Destroy() end
		end
	end)
end

local function patchRock(ctx, mp, done)
	local t0 = os.clock()
	while ctx._alive and rockActive(mp) and os.clock() - t0 < Config.RockTimeout do
		if ctx.auto and Ember.part() then chaseEmber(ctx) end
		Fly.to(mp.Position, ctx, 1.5)
		autoHaki()
		useWeapon(State.LavaWeapon, State.Skills.Lava)
		collect(false, ctx)
	end
	done[mp] = true     -- never hit this rock again
end

local function pickGolem(ctx, center)
	local list = enemies(center, Config.EnemyRadius, { Config.GolemName })
	if #list == 0 then list = enemies(center, Config.EnemyRadius) end
	if #list == 0 then
		local tpl = RS:FindFirstChild(Config.GolemName)           -- template present = golem about to spawn
		local r = tpl and tpl:FindFirstChild("HumanoidRootPart")
		if r then Fly.to(r.Position + Vector3.new(2, 20, 2), ctx, 10) end
		return nil
	end
	local hrp = root()
	table.sort(list, function(a, b)
		if not hrp then return false end
		return (a.HumanoidRootPart.Position - hrp.Position).Magnitude < (b.HumanoidRootPart.Position - hrp.Position).Magnitude
	end)
	return list[1]
end

local function completeIsland(ctx, island)
	local h = hum()
	if h and h.SeatPart then h.Sit = false; h.Jump = true end
	local center = islandCenter(island)
	if not center then return end
	if Config.RemoveLava then removeLava(island) end
	Fly.to(center + Vector3.new(0, 80, 0), ctx, 20)

	local done, idle = {}, 0
	local deadline = os.clock() + Config.EventDuration
	local function nextRock()
		for _, mp in ipairs(activeRocks(island)) do if not done[mp] then return mp end end
	end
	while ctx._alive and island.Parent and os.clock() < deadline do
		if ctx.auto and Ember.part() then chaseEmber(ctx) end
		collect(true, ctx)
		local rock = nextRock()
		if rock then patchRock(ctx, rock, done) end
		local mob = pickGolem(ctx, center)
		if mob then fight(ctx, mob, State.CombatWeapon, State.Skills.Combat, 25) end
		if not rock and not mob then
			idle += 1
			if idle >= Config.IdleLimit then break end
			ctx.waitUntil(function() return nextRock() or #enemies(center, Config.EnemyRadius) > 0 end, 1)
		else
			idle = 0
		end
	end
	if ctx._alive then pcall(sweepLoot, ctx, Config.SweepTime) end     -- every egg + bone in reach before moving on
	Mover.drop(ctx)
end

local function charReady()
	local c, h, r = LP.Character, hum(), root()
	return c ~= nil and h ~= nil and r ~= nil and h.Health > 0 and c.Parent ~= nil
end

-- Reset the character, wait for the respawn to settle, fly back to Tiki. Returns true when back at Tiki.
local function resetToTiki(ctx)
	Cycle.phase = "reset"
	Status.set("Reset + về Tiki")
	local h = hum()
	if h and h.SeatPart then h.Sit = false end
	Boat.detach()
	Mover.drop(ctx)                                  -- stops flight + velocity
	local old = LP.Character
	if h and h.Health > 0 then pcall(function() h.Health = 0 end) end
	local function respawned() return LP.Character ~= old and charReady() end
	local ok = ctx.waitUntil(respawned, Config.ResetTimeout)
	if not ok and ctx._alive then
		pcall(function() if old then old:BreakJoints() end end)
		ok = ctx.waitUntil(respawned, Config.ResetTimeout)
	end
	if not ctx._alive then return false end
	if not ok then warn("[Volcano] reset: no respawn detected") return false end
	ctx.sleep(Config.RespawnSettle)                  -- let spawn/loading settle
	local hrp = root()
	if hrp and (hrp.Position - Config.BoatNPCPos).Magnitude > 60 then
		if not Fly.to(Config.BoatNPCPos + Vector3.new(0, 3, 0), ctx, 8, Config.TravelSpeed) then return false end
	end
	Mover.drop(ctx)
	Cycle.fresh = true                               -- next boat: a new one at Tiki
	return true
end

local function cycleStep(ctx)
	if not ctx.waitUntil(charReady, 30) then return end
	local isl = getIsland()
	if not isl then
		Cycle.phase = "search"
		Status.set("Tìm đảo (Boat Fly)")
		searchIsland(ctx)                            -- Boat Fly; returns the moment an island appears
		return
	end
	Cycle.phase = "island"
	Status.set("Xử lý đảo núi lửa")
	notify("Auto Island", "Phát hiện đảo: dừng thuyền, xử lý đảo")
	local h = hum()
	if h and h.SeatPart then h.Sit = false; h.Jump = true end
	Boat.detach()                                    -- only Boat Fly pauses; Auto Island itself stays ON
	completeIsland(ctx, isl)
	if not ctx._alive then return end
	Finished[isl] = true
	if resetToTiki(ctx) then notify("Auto Island", "Đã reset về Tiki, tiếp tục tìm đảo mới") end
end

---------------------------------------------------------------------
-- Magnet: Fire (Dragon Hunter) + Iron + craft
---------------------------------------------------------------------
local function backToDojo()
	local ok, res = pcall(function()
		for _, v in ipairs(LP.PlayerGui.Notifications:GetChildren()) do
			if v.Name == "NotificationTemplate" and v.Text and v.Text:find("Head back to the Dojo", 1, true) then return true end
		end
		return false
	end)
	return ok and res
end

---------------------------------------------------------------------
-- QUEST (Dragon Hunter): go to the giver, interact, request, VERIFY with Check, retry with back-off
---------------------------------------------------------------------
local Quest = { kind = nil, mob = nil, lastCheck = 0, failedAt = -1e9, turnedAt = -1e9, lastRaw = "-" }

local function dh(context)
	return pcall(function() return RS.Modules.Net["RF/DragonHunter"]:InvokeServer({ Context = context }) end)
end
local function parseQuest(res)
	if type(res) ~= "table" or type(res.Text) ~= "string" then return nil end
	local txt = res.Text
	if txt:find("Defeat") then
		for _, n in ipairs({ "Hydra Enforcer", "Venomous Assailant" }) do
			if txt:find(n) then return 1, n end
		end
		return 1, nil
	elseif txt:find("Destroy") then
		return 2, nil
	end
end
function Quest.check()
	local ok, res = dh("Check")
	if not ok then Quest.lastRaw = "error: " .. tostring(res) return nil end
	Quest.lastRaw = type(res) == "table" and tostring(res.Text) or tostring(res)
	return parseQuest(res)
end
local function questNPC()                         -- nearest matching NPC to the hub (nil when not streamed in)
	local f = workspace:FindFirstChild("NPCs")
	local best, bd
	if f then
		for _, n in ipairs(f:GetChildren()) do
			if has(n.Name, Config.QuestNPCNames) then
				local pp = posOf(n)
				local d = pp and (pp - Config.Dragon.Hub).Magnitude
				if d and d < 400 and (not bd or d < bd) then best, bd = n, d end
			end
		end
	end
	return best
end
local function interact(npc)
	if not npc then return end
	for _, d in ipairs(npc:GetDescendants()) do
		if d:IsA("ProximityPrompt") and fireproximityprompt then pcall(fireproximityprompt, d)
		elseif d:IsA("ClickDetector") and fireclickdetector then pcall(fireclickdetector, d) end
	end
end
-- one round: stand next to the giver, interact, request. Returns when done (caller verifies).
local function talkToGiver(ctx)
	local npc = questNPC()
	local spot = (npc and posOf(npc)) or Config.Dragon.Hub
	if not Fly.to(spot + Vector3.new(0, 3, 4), ctx, 6) then return false end
	interact(npc)
	dh("RequestQuest")
	return true
end
function Quest.accept(ctx)
	Status.set("Nhận nhiệm vụ Dragon Hunter")
	for attempt = 1, Config.QuestRetries do
		if not ctx._alive then return false end
		if not talkToGiver(ctx) then return false end
		ctx.sleep(0.8)
		local kind, mob = Quest.check()
		if kind then                               -- confirmed: only now does the real task start
			Quest.kind, Quest.mob = kind, mob
			notify("Quest", "Đã nhận nhiệm vụ: " .. (kind == 1 and "Defeat" or "Destroy") .. (mob and (" " .. mob) or ""))
			return true
		end
		Status.set("Nhận nhiệm vụ: thử lại " .. attempt .. "/" .. Config.QuestRetries)
		ctx.sleep(0.7 * attempt)                   -- back-off
	end
	Quest.failedAt = os.clock()
	warn("[Volcano] quest NOT accepted after " .. Config.QuestRetries .. " tries. Last Check text: " .. tostring(Quest.lastRaw))
	notify("Quest", "Nhận nhiệm vụ thất bại, thử lại sau " .. Config.QuestCooldown .. "s")
	return false
end
function Quest.turnIn(ctx)
	Status.set("Trả nhiệm vụ")
	for _ = 1, Config.QuestRetries do
		if not ctx._alive or not backToDojo() then return end
		if not talkToGiver(ctx) then return end
		ctx.sleep(1)
	end
end
-- Returns kind, mob once a quest is CONFIRMED active; otherwise handles acceptance and returns nil.
function Quest.ensure(ctx)
	if Quest.kind and os.clock() - Quest.lastCheck < 1 then return Quest.kind, Quest.mob end
	Quest.lastCheck = os.clock()
	local kind, mob = Quest.check()
	if kind then Quest.kind, Quest.mob = kind, mob return kind, mob end
	Quest.kind, Quest.mob = nil, nil
	if os.clock() - Quest.failedAt < Config.QuestCooldown then
		Status.set("Chờ thử nhận nhiệm vụ lại")
		ctx.sleep(1)
		return nil
	end
	if Quest.accept(ctx) then return Quest.kind, Quest.mob end
	return nil
end

-- Bamboo trees: nearest tree within TreeScanRange, attacked from up to TreeRange away (Melee or Sword).
local treeCache, treeAt = {}, 0
local function scanTrees()
	if os.clock() - treeAt < 2 then return treeCache end
	treeAt, treeCache = os.clock(), {}
	local ok, isl = pcall(function() return workspace.Map.Waterfall.IslandModel end)
	if ok and isl then
		for _, d in ipairs(isl:GetDescendants()) do
			if d.Name == "Meshes/bambootree" and d:IsA("BasePart") then table.insert(treeCache, d) end
		end
	end
	return treeCache
end
local function nearestTree(from)
	local best, bd
	for _, t in ipairs(scanTrees()) do
		if t.Parent then
			local d = (t.Position - from).Magnitude
			if d <= Config.TreeScanRange and (not bd or d < bd) then best, bd = t, d end
		end
	end
	return best, bd
end
-- best effort: send the hit straight to the tree (server may ignore it; skills/M1 still run alongside)
local function hitTree(tree)
	local tool = LP.Character and LP.Character:FindFirstChildOfClass("Tool")
	if not tool then return end
	local wt = tool:GetAttribute("WeaponType")
	if wt ~= "Melee" and wt ~= "Sword" then return end
	if AttackRE then pcall(AttackRE.FireServer, AttackRE) end
	if HitRE then
		pcall(HitRE.FireServer, HitRE, tree, { { tree.Parent or tree, tree } }, {},
			tostring(LP.UserId):sub(2, 4) .. tostring(math.floor(os.clock() * 1000)))
	end
end
local function breakTrees(ctx)
	resolveAttackRemotes()
	local t0, lastHit = os.clock(), 0
	while ctx._alive and os.clock() - t0 < 30 and not backToDojo() do
		if Ember.part() then chaseEmber(ctx) end
		local hrp = root()
		if not hrp then ctx.sleep(0.3) break end
		local tree, d = nearestTree(hrp.Position)
		if not tree then break end
		if d > Config.TreeRange then                  -- only move when out of range, and stop at TreeStand
			local dir = hrp.Position - tree.Position
			dir = dir.Magnitude > 1 and dir.Unit or Vector3.new(1, 0, 0)
			Fly.to(tree.Position + dir * Config.TreeStand, ctx, 4)
		else
			Mover.claim(ctx); Fly.enable()            -- hold position and hit every tree in range
			if Config.TreeDirectHit and os.clock() - lastHit >= Config.AttackDelay then
				lastHit = os.clock(); hitTree(tree)
			end
			autoHaki()
			useWeapon(State.TreeWeapon, State.Skills.Combat)
			Heartbeat:Wait()
		end
	end
end

local function farmFire(ctx)
	local hrp = root()
	if not hrp then ctx.sleep(0.3) return end
	if Ember.part() then Status.set("Nhặt lửa (Ember)"); chaseEmber(ctx) return end
	local D = Config.Dragon
	if (hrp.Position - D.Dojo).Magnitude > 2500 then
		Status.set("Vào Dragon Dojo")
		pcall(function() CommF:InvokeServer("requestEntrance", D.Entrance) end)
		Fly.to(D.Dojo, ctx, 15)
		return
	end
	if backToDojo() and os.clock() - Quest.turnedAt > 8 then
		Quest.turnedAt = os.clock()
		Quest.turnIn(ctx)
		return
	end
	local kind, mob = Quest.ensure(ctx)               -- nothing below runs until the quest is confirmed
	if not kind then return end
	if kind == 1 then
		Status.set("Nhiệm vụ: đánh " .. (mob or "quái"))
		local list = enemies(D.Hydra, 800, mob and { mob } or nil)
		if list[1] then fight(ctx, list[1], State.CombatWeapon, State.Skills.Combat, 25)
		else Fly.to(D.Hydra, ctx, 15) end
	elseif kind == 2 then
		Status.set("Nhiệm vụ: phá cây")
		breakTrees(ctx)
	end
end

local function farmIron(ctx)
	local I = Config.Iron
	local hrp = root()
	if not hrp then ctx.sleep(0.3) return end
	local list = enemies(hrp.Position, 1500, { I.mob })
	if list[1] then fight(ctx, list[1], State.CombatWeapon, State.Skills.Combat, 25)
	else Fly.to(I.pos, ctx, 15); ctx.waitUntil(function() return #enemies(I.pos, 1500, { I.mob }) > 0 end, 2) end
end

local function magnetStep(ctx)
	local fire, iron = invCount(Config.Fire.inv), invCount(Config.Iron.inv)
	ctx.cycles = (ctx.cycles or 0) + 1
	local enough = fire >= Config.Fire.need and iron >= Config.Iron.need
	local due = enough or ctx.cycles % Config.TryCraftEvery == 0
	if due and os.clock() - (ctx.lastCraft or 0) > 5 then
		ctx.lastCraft = os.clock()
		pcall(function() CommF:InvokeServer("CraftItem", "Craft", Config.MagnetName) end)
		syncInv(ctx)
		if hasMagnet() then notify("Magnet", "Đã chế tạo Volcanic Magnet"); Mover.drop(ctx) return true end
	end
	if fire < Config.Fire.need then farmFire(ctx) else farmIron(ctx) end
	refreshInv()
end

---------------------------------------------------------------------
-- Features (manual) + Automatic mode
---------------------------------------------------------------------
Features.Find = { prio = 2, run = function(ctx)
	loop(ctx, function()
		local isl = getIsland()
		if isl then
			Mover.drop(ctx)
			notify("Volcano", "Đã tìm thấy đảo")
			ctx.waitUntil(function() return getIsland() ~= isl end)
		else
			searchIsland(ctx)
		end
	end)
end }

Features.Complete = { prio = 2, run = function(ctx)
	loop(ctx, function()
		local isl = getIsland()
		if isl then
			completeIsland(ctx, isl)
			if ctx._alive then Finished[isl] = true end
		else
			Mover.drop(ctx)
			ctx.waitUntil(getIsland)
		end
	end)
end }

Features.Magnet = { prio = 2, run = function(ctx)
	loop(ctx, function()
		if hasMagnet() then Mover.drop(ctx); ctx.sleep(3) else magnetStep(ctx) end
	end)
end }

Features.Boat = { prio = 1, run = function(ctx)       -- buy a boat and keep it flying at BoatHeight
	loop(ctx, function()
		local b = ensureBoat(ctx)
		if not b then ctx.sleep(1) return end
		sitOn(ctx, b)
		boatTo(ctx, b, seatOf(b).Position)             -- rise to height (controller attaches noclip + hold)
		Boat.target = nil                              -- then just hold: the controller keeps height + seat
		while ctx._alive and b.Parent and seatOf(b) do
			if not Boat.conn then Mover.claim(ctx); Boat.attach(ctx, b) end     -- re-arm after a recovery
			Heartbeat:Wait()
		end
	end)
end }

Features.FreeFly = { prio = 0, run = function(ctx)    -- works with keyboard and mobile joystick
	local fb = Instance.new("BodyVelocity")
	fb.MaxForce = Vector3.zero
	fb.Velocity = Vector3.zero
	local conn = Heartbeat:Connect(function()
		local hrp, h = root(), hum()
		if not (hrp and h) then return end
		if next(Mover.claims) then fb.MaxForce = Vector3.zero; fb.Parent = nil; Fly.free = false return end
		Fly.free = true
		fb.Parent = hrp
		fb.MaxForce = Vector3.new(1e9, 1e9, 1e9)
		local md = h.MoveDirection
		if md.Magnitude > 0 then
			local look = workspace.CurrentCamera.CFrame.LookVector
			local fwd = md:Dot(Vector3.new(look.X, 0, look.Z).Unit)
			fb.Velocity = (md + Vector3.new(0, look.Y * fwd, 0)) * State.FlySpeed
		else
			fb.Velocity = Vector3.zero
		end
	end)
	ctx.onStop(function() conn:Disconnect(); fb:Destroy(); Fly.free = false end)
	ctx.park()
end }

-- Tiki -> Boat Fly -> island found -> boat stops -> complete island + loot -> Reset -> Tiki -> repeat.
-- Never turns itself off; only Stop / the toggle ends it.
Features.AutoIsland = { prio = 2, run = function(ctx)
	Cycle.fresh = true                                 -- start from Tiki with a boat from Tiki
	loop(ctx, function() cycleStep(ctx) end)
end }

Features.Auto = { prio = 2, run = function(ctx)
	ctx.auto = true
	loop(ctx, function()
		if Ember.part() then Status.set("Nhặt lửa (Ember)"); chaseEmber(ctx) return end
		local isl = getIsland()
		if isl then
			Status.set("Xử lý đảo núi lửa")
			completeIsland(ctx, isl)
			if ctx._alive then Finished[isl] = true end
			return
		end
		if not hasMagnet() then Status.set("Farm Volcanic Magnet"); magnetStep(ctx) return end
		Status.set("Tìm đảo (Boat Fly)")
		searchIsland(ctx)
	end)
end }

---------------------------------------------------------------------
-- WATCHDOG: Auto / Auto Island must make progress (moving, or the status changing) - otherwise soft-reset + restart
---------------------------------------------------------------------
task.spawn(function()
	local lastPos, lastAt, lastStatusAt = nil, os.clock(), Status.at
	while not Unloaded do
		task.wait(2)
		local watched = Running.Auto and "Auto" or (Running.AutoIsland and "AutoIsland") or nil
		local hrp = root()
		if not watched or not hrp then
			lastPos, lastAt, lastStatusAt = hrp and hrp.Position, os.clock(), Status.at
		else
			if not lastPos or (hrp.Position - lastPos).Magnitude > 3 or Status.at ~= lastStatusAt then
				lastPos, lastAt, lastStatusAt = hrp.Position, os.clock(), Status.at
			elseif os.clock() - lastAt > Config.StallLimit then
				warn("[Volcano] watchdog: no progress for " .. Config.StallLimit .. "s, restarting " .. watched)
				notify("Watchdog", "Phát hiện kẹt, đang khôi phục " .. watched)
				softRecover("watchdog")
				stopFeature(watched)
				task.wait(0.5)
				applyAll()
				lastAt = os.clock()
			end
		end
	end
end)

---------------------------------------------------------------------
-- UI (Fluent) - VOLCANO V2
---------------------------------------------------------------------
local okF, lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/dawid-scripts/Fluent/releases/latest/download/main.lua"))()
end)
if not okF or not lib then
	warn("[Volcano] Không tải được Fluent UI: " .. tostring(lib))
	return
end
Fluent = lib
Window = Fluent:CreateWindow({
	Title = "🌋 VOLCANO V2", SubTitle = "Blox Fruits | Volcano Event",
	TabWidth = 150, Size = UDim2.fromOffset(560, 480),
	Acrylic = false, Theme = "Dark", MinimizeKey = Enum.KeyCode.RightControl,
})
local Tabs = {
	Home   = Window:AddTab({ Title = "Home",   Icon = "flame" }),
	Farm   = Window:AddTab({ Title = "Farm",   Icon = "toggle-left" }),
	Combat = Window:AddTab({ Title = "Combat", Icon = "sword" }),
	Tuning = Window:AddTab({ Title = "Tuning", Icon = "sliders-horizontal" }),
}

local function addToggle(tab, name, title, desc)
	local t = tab:AddToggle(name, { Title = title, Description = desc, Default = false })
	UI[name] = t
	t:OnChanged(function(v) setFlag(name, v) end)
end

-- HOME
Tabs.Home:AddSection("ONE CLICK")
Tabs.Home:AddParagraph({
	Title = "🌋 VOLCANO V2",
	Content = "ONE CLICK: nhặt lửa → nhận nhiệm vụ Dragon Hunter (xác nhận) → farm Fire/Iron → chế Magnet → mua thuyền → tìm đảo → vá Lava, đánh Golem, nhặt trứng/xương → lặp lại.",
})
addToggle(Tabs.Home, "Auto", "ONE CLICK VOL", "Chạy toàn bộ quy trình. Nút Manual tạm dừng khi bật.")
Tabs.Home:AddSection("AUTO ISLAND")
Tabs.Home:AddParagraph({
	Title = "Vòng lặp đảo",
	Content = "Tiki → Boat Fly tìm đảo → dừng thuyền → xử lý đảo, nhặt trứng + xương → Reset → về Tiki → lặp tới khi bấm STOP.",
})
addToggle(Tabs.Home, "AutoIsland", "AUTO ISLAND", "Không tự tắt sau mỗi đảo.")
Tabs.Home:AddSlider("BoatSpeed", { Title = "Boat Speed", Default = Config.BoatSpeed, Min = 50, Max = 800, Rounding = 0,
	Callback = function(v) Config.BoatSpeed = v end })
Tabs.Home:AddSection("ĐIỀU KHIỂN")
Tabs.Home:AddButton({ Title = "⛔ STOP", Description = "Tắt mọi chức năng, Boat Fly, Noclip và vòng lặp", Callback = StopTween })
Tabs.Home:AddButton({ Title = "Xem trạng thái", Description = "Việc đang làm + phản hồi nhiệm vụ cuối", Callback = function()
	notify("Trạng thái", Status.text .. "\nQuest: " .. tostring(Quest.lastRaw))
end })

-- FARM (manual features, each independent)
Tabs.Farm:AddSection("Volcano")
addToggle(Tabs.Farm, "Find", "Find Volcano Island")
addToggle(Tabs.Farm, "Complete", "Auto Complete")
addToggle(Tabs.Farm, "Ember", "Auto Collect Ember (nhặt lửa)")
addToggle(Tabs.Farm, "Magnet", "Farm Fire/Iron + Craft Magnet")
addToggle(Tabs.Farm, "Boat", "Buy Boat & Hold Height")
Tabs.Farm:AddSection("Khác")
addToggle(Tabs.Farm, "FastAttack", "Fast Attack")
addToggle(Tabs.Farm, "FreeFly", "Free Fly")
Tabs.Farm:AddToggle("Noclip", { Title = "Noclip khi bay bộ (Boat Fly luôn noclip)", Default = true }):OnChanged(function(v) State.Noclip = v end)
Tabs.Farm:AddButton({ Title = "⛔ STOP", Callback = StopTween })

-- COMBAT
Tabs.Combat:AddSection("Chiến đấu")
Tabs.Combat:AddDropdown("CombatWeapon", { Title = "Vũ khí chiến đấu", Values = { "Melee", "Sword", "Gun", "Blox Fruit" }, Default = "Melee" })
	:OnChanged(function(v) State.CombatWeapon = v end)
for _, k in ipairs({ "Z", "X", "C", "V" }) do
	Tabs.Combat:AddToggle("Combat" .. k, { Title = "Chiến đấu: skill " .. k, Default = State.Skills.Combat[k] })
		:OnChanged(function(v) State.Skills.Combat[k] = v end)
end
Tabs.Combat:AddSection("Vá Lava")
Tabs.Combat:AddDropdown("LavaWeapon", { Title = "Vũ khí vá Lava", Values = { "Melee", "Sword" }, Default = "Melee" })
	:OnChanged(function(v) State.LavaWeapon = v end)
for _, k in ipairs({ "Z", "X", "C" }) do
	Tabs.Combat:AddToggle("Lava" .. k, { Title = "Vá Lava: skill " .. k, Default = State.Skills.Lava[k] })
		:OnChanged(function(v) State.Skills.Lava[k] = v end)
end
Tabs.Combat:AddSection("Phá cây (farm lửa)")
Tabs.Combat:AddDropdown("TreeWeapon", { Title = "Vũ khí phá cây", Values = { "Melee", "Sword" }, Default = "Melee" })
	:OnChanged(function(v) State.TreeWeapon = v end)
Tabs.Combat:AddButton({ Title = "Quét vũ khí / kỹ năng hiện có", Callback = scanLoadout })

-- TUNING
local function slider(name, title, def, min, max, cb)
	Tabs.Tuning:AddSlider(name, { Title = title, Default = def, Min = min, Max = max, Rounding = 2, Callback = cb })
end
slider("FlySpeed", "Fly Speed", State.FlySpeed, 50, 700, function(v) State.FlySpeed = v end)
slider("TreeRange", "Tree Range (phá cây từ xa)", Config.TreeRange, 10, 80, function(v) Config.TreeRange = v end)
slider("ChaseSpeed", "Ember Chase Speed", Config.ChaseSpeed, 150, 900, function(v) Config.ChaseSpeed = v end)
slider("BoatHeight", "Boat Height (studs)", Config.BoatHeight, 50, 300, function(v) Config.BoatHeight = v end)
slider("AttackDelay", "Fast Attack Delay (s)", Config.AttackDelay, 0.05, 0.4, function(v) Config.AttackDelay = v end)
slider("QuestRetries", "Số lần thử nhận nhiệm vụ", Config.QuestRetries, 1, 10, function(v) Config.QuestRetries = math.floor(v) end)
Window:SelectTab(1)

-- Floating avatar (🌋) + live status line
local gui = Instance.new("ScreenGui")
gui.Name = "VolcanoV2Toggle"; gui.ResetOnSpawn = false
gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
local btn = Instance.new("TextButton")
btn.Size = UDim2.fromOffset(52, 52); btn.Position = UDim2.new(0, 12, 0.5, -26)
btn.BackgroundColor3 = Color3.fromRGB(38, 20, 16); btn.Text = "🌋"; btn.TextSize = 28
btn.Parent = gui
Instance.new("UICorner", btn).CornerRadius = UDim.new(1, 0)
local st = Instance.new("UIStroke", btn); st.Color = Color3.fromRGB(255, 96, 24); st.Thickness = 2
local lbl = Instance.new("TextLabel")
lbl.Size = UDim2.fromOffset(230, 26); lbl.Position = UDim2.new(0, 70, 0.5, -13)
lbl.BackgroundColor3 = Color3.fromRGB(30, 30, 36); lbl.BackgroundTransparency = 0.15
lbl.TextColor3 = Color3.fromRGB(255, 190, 140); lbl.TextSize = 13; lbl.Font = Enum.Font.GothamMedium
lbl.TextXAlignment = Enum.TextXAlignment.Left; lbl.Text = "🌋 " .. Status.text
lbl.Parent = gui
Instance.new("UICorner", lbl).CornerRadius = UDim.new(0, 8)
Instance.new("UIPadding", lbl).PaddingLeft = UDim.new(0, 8)
Status.label = lbl
btn.MouseButton1Click:Connect(function() Window:Minimize() end)

Conns.idle = LP.Idled:Connect(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)

getgenv().__VolcanoMrDon = function()
	Unloaded = true
	for name in pairs(Flags) do Flags[name] = false end
	applyAll()
	Fly.stop()
	pcall(Boat.detach)
	for m in pairs(Clip.locks) do Clip.unlock(m) end
	for _, c in pairs(Conns) do pcall(function() c:Disconnect() end) end
	Status.label = nil
	pcall(function() gui:Destroy() end)
	pcall(function() Fluent:Destroy() end)
end
notify("VOLCANO V2", "Đã tải xong.")
