
if typeof(_G.VyrHubCleanup) == "function" then
	pcall(_G.VyrHubCleanup)
end

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")

local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera

local WindUI = loadstring(game:HttpGet("https://github.com/Footagesus/WindUI/releases/latest/download/main.lua"))()

local Window = WindUI:CreateWindow({
	Title = "VyrHub",
	Icon = "flame",
	Author = "ММ2",
	Folder = "VyrHub_MM2",
	Size = UDim2.fromOffset(600, 460),
	Theme = "Dark",
})

-- State
local State = {
	Destroyed = false,
	-- Farm
	CoinFarm = false,
	FarmSpeed = 23, -- studs/sec (safe against MM2 anti-tp kick)
	AutoGun = false,
	AutoDodge = false,
	DodgeDist = 18,
	AntiAFK = true,
	CoinsCollected = 0,
	-- Aimbot & Visuals
	Aimbot = false,
	AimTargetRole = "Murderer",
	AimSmoothness = 3,
	AimFOV = 160,
	ShowFOV = false,
	RoleESP = false,
	-- Trolling
	TouchFling = false,
	SelectedTarget = "",
	Godmode = false,
	WalkSpeed = 16,
	JumpPower = 50,
}

local Connections: { RBXScriptConnection } = {}
local ActiveTween: Tween? = nil
local CoinCooldown: { [Instance]: number } = {}
local RoleCache: { [string]: string } = {}
local ESPHighlights: { [Player]: Highlight } = {}
local FlingingNow = false

-- Safe Drawing FOV Circle
local FOVCircle: any = nil
if typeof(Drawing) == "table" or typeof(Drawing) == "function" then
	pcall(function()
		FOVCircle = Drawing.new("Circle")
		FOVCircle.Thickness = 1.5
		FOVCircle.NumSides = 64
		FOVCircle.Radius = State.AimFOV
		FOVCircle.Filled = false
		FOVCircle.Color = Color3.fromRGB(255, 85, 85)
		FOVCircle.Transparency = 0.85
		FOVCircle.Visible = false
	end)
end

-- Helpers
local function addConn(conn: RBXScriptConnection)
	table.insert(Connections, conn)
	return conn
end

local function notify(title: string, content: string, duration: number?)
	pcall(function()
		WindUI:Notify({
			Title = title,
			Content = content,
			Duration = duration or 3,
		})
	end)
end

local function getCharParts(player: Player?): (Model?, BasePart?, Humanoid?)
	local plr = player or LocalPlayer
	if not plr then
		return nil, nil, nil
	end
	local char = plr.Character
	if not char then
		return nil, nil, nil
	end
	local hrp = char:FindFirstChild("HumanoidRootPart")
	local hum = char:FindFirstChildOfClass("Humanoid")
	if hrp and hrp:IsA("BasePart") and hum and hum.Health > 0 then
		return char, hrp, hum
	end
	return nil, nil, nil
end

local function refreshRoleCache()
	local ok, data = pcall(function()
		local remotes = ReplicatedStorage:FindFirstChild("Remotes")
		local gameplay = remotes and remotes:FindFirstChild("Gameplay")
		local fn = gameplay and gameplay:FindFirstChild("GetCurrentPlayerData")
		if fn and fn:IsA("RemoteFunction") then
			return fn:InvokeServer()
		end
		return nil
	end)
	if ok and typeof(data) == "table" then
		table.clear(RoleCache)
		for plrName, info in pairs(data) do
			if typeof(info) == "table" and typeof(info.Role) == "string" then
				RoleCache[plrName] = info.Role
			end
		end
	end
end

local function getPlayerRole(plr: Player): string
	if RoleCache[plr.Name] then
		return RoleCache[plr.Name]
	end
	local function hasTool(container: Instance?, name: string): boolean
		return container ~= nil and container:FindFirstChild(name) ~= nil
	end
	if hasTool(plr.Backpack, "Knife") or hasTool(plr.Character, "Knife") then
		return "Murderer"
	end
	if hasTool(plr.Backpack, "Gun") or hasTool(plr.Character, "Gun") then
		return "Sheriff"
	end
	return "Innocent"
end

local function findPlayerByRole(role: string): Player?
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer and getPlayerRole(plr) == role then
			local _, hrp = getCharParts(plr)
			if hrp then
				return plr
			end
		end
	end
	return nil
end

local function cancelTween()
	if ActiveTween then
		pcall(function()
			ActiveTween:Cancel()
		end)
		ActiveTween = nil
	end
end

local function setCharacterNoclip(char: Model, noclip: boolean)
	for _, part in ipairs(char:GetDescendants()) do
		if part:IsA("BasePart") then
			part.CanCollide = not noclip
		end
	end
end

local function tweenToCFrame(hrp: BasePart, targetCF: CFrame, speed: number): boolean
	cancelTween()
	local dist = (hrp.Position - targetCF.Position).Magnitude
	if dist < 2 then
		hrp.CFrame = targetCF
		return true
	end
	local duration = math.clamp(dist / math.max(speed, 10), 0.05, 8)
	local info = TweenInfo.new(duration, Enum.EasingStyle.Linear, Enum.EasingDirection.Out)
	local tween = TweenService:Create(hrp, info, { CFrame = targetCF })
	ActiveTween = tween

	local finished = false
	local conn = tween.Completed:Connect(function()
		finished = true
	end)
	tween:Play()

	while not finished and not State.Destroyed and State.CoinFarm do
		if not hrp.Parent then
			break
		end
		hrp.AssemblyLinearVelocity = Vector3.zero
		hrp.AssemblyAngularVelocity = Vector3.zero
		task.wait(0.03)
	end

	conn:Disconnect()
	if ActiveTween == tween then
		ActiveTween = nil
	end
	return finished
end

-- Coin helpers
local function isCoinValid(coin: Instance, now: number): boolean
	if not coin or not coin.Parent or not coin:IsA("BasePart") then
		return false
	end
	if not coin:IsDescendantOf(Workspace) then
		return false
	end
	if coin:GetAttribute("Collected") == true then
		return false
	end
	local touch = coin:FindFirstChild("TouchInterest") or coin:FindFirstChildOfClass("TouchTransmitter")
	if not touch then
		return false
	end
	local cd = CoinCooldown[coin]
	if cd and cd > now then
		return false
	end
	return true
end

local function getNearestCoin(origin: Vector3): BasePart?
	local now = os.clock()
	for inst, exp in pairs(CoinCooldown) do
		if exp <= now or not inst.Parent then
			CoinCooldown[inst] = nil
		end
	end

	local bestCoin: BasePart? = nil
	local bestDist = math.huge

	for _, coin in ipairs(CollectionService:GetTagged("ServerCoinPart")) do
		if isCoinValid(coin, now) then
			local p = coin :: BasePart
			local d = (p.Position - origin).Magnitude
			if d < bestDist then
				bestDist = d
				bestCoin = p
			end
		end
	end

	if bestCoin then
		return bestCoin
	end

	local container = Workspace:FindFirstChild("CoinContainer", true)
	if container then
		for _, child in ipairs(container:GetChildren()) do
			if child.Name == "Coin_Server" and isCoinValid(child, now) then
				local p = child :: BasePart
				local d = (p.Position - origin).Magnitude
				if d < bestDist then
					bestDist = d
					bestCoin = p
				end
			end
		end
	end
	return bestCoin
end

-- Listen to role & coin updates
pcall(function()
	local gameplay = ReplicatedStorage:WaitForChild("Remotes", 3):WaitForChild("Gameplay", 3)
	local roleRemote = gameplay:FindFirstChild("PlayerDataChanged")
	if roleRemote and roleRemote:IsA("RemoteEvent") then
		addConn(roleRemote.OnClientEvent:Connect(function(data)
			if typeof(data) == "table" then
				table.clear(RoleCache)
				for plrName, info in pairs(data) do
					if typeof(info) == "table" and typeof(info.Role) == "string" then
						RoleCache[plrName] = info.Role
					end
				end
			end
		end))
	end
	local coinRemote = gameplay:FindFirstChild("CoinCollected")
	if coinRemote and coinRemote:IsA("RemoteEvent") then
		addConn(coinRemote.OnClientEvent:Connect(function(_, currentCoins)
			if typeof(currentCoins) == "number" then
				State.CoinsCollected = currentCoins
			end
		end))
	end
end)
task.spawn(refreshRoleCache)

-- ==========================================
-- TABS
-- ==========================================
local TabFarm = Window:Tab({ Title = "Фарм", Icon = "coins" })
local TabAimbot = Window:Tab({ Title = "Аимбот", Icon = "crosshair" })
local TabTroll = Window:Tab({ Title = "Троллинг", Icon = "skull" })
local TabHell = Window:Tab({ Title = "Hell", Icon = "flame" })

-- ==========================================
-- TAB: ФАРМ
-- ==========================================
TabFarm:Toggle({
	Title = "Авто-фарм коинов",
	Desc = "Плавный Tween + Noclip",
	Value = false,
	Callback = function(v)
		State.CoinFarm = v
		if not v then
			cancelTween()
			local char = LocalPlayer.Character
			if char then
				setCharacterNoclip(char, false)
			end
		end
	end,
})

TabFarm:Slider({
	Title = "Скорость фарма",
	Desc = "20-25 безопасно",
	Value = { Min = 14, Max = 34, Default = 23 },
	Step = 1,
	Callback = function(v)
		State.FarmSpeed = v
	end,
})

TabFarm:Toggle({
	Title = "Авто-подбор пистолета",
	Desc = "Автоматически забирает выпавший пистолет шерифа",
	Value = false,
	Callback = function(v)
		State.AutoGun = v
	end,
})

TabFarm:Toggle({
	Title = "Уклонение от убийцы во время фарма",
	Desc = "Отлетает в сторону, если убийца ближе 18 студов",
	Value = false,
	Callback = function(v)
		State.AutoDodge = v
	end,
})

TabFarm:Toggle({
	Title = "Anti-AFK",
	Desc = "Защита от кика за бездействие",
	Value = true,
	Callback = function(v)
		State.AntiAFK = v
	end,
})

-- ==========================================
-- TAB: АИМБОТ
-- ==========================================
TabAimbot:Toggle({
	Title = "Включить Аимбот",
	Desc = "Зажми правую кнопку мыши для наведения",
	Value = false,
	Callback = function(v)
		State.Aimbot = v
	end,
})

TabAimbot:Dropdown({
	Title = "Приоритет цели",
	Values = { "Murderer", "Sheriff", "Ближайший" },
	Value = "Murderer",
	Callback = function(v)
		State.AimTargetRole = v
	end,
})

TabAimbot:Slider({
	Title = "Плавность",
	Desc = "1 = мгновенно, 10 = очень плавно",
	Value = { Min = 1, Max = 10, Default = 3 },
	Step = 1,
	Callback = function(v)
		State.AimSmoothness = v
	end,
})

TabAimbot:Slider({
	Title = "Радиус FOV",
	Value = { Min = 50, Max = 400, Default = 160 },
	Step = 5,
	Callback = function(v)
		State.AimFOV = v
		if FOVCircle then
			FOVCircle.Radius = v
		end
	end,
})

TabAimbot:Toggle({
	Title = "Показывать круг FOV",
	Value = false,
	Callback = function(v)
		State.ShowFOV = v
		if FOVCircle then
			FOVCircle.Visible = v
		end
	end,
})

TabAimbot:Toggle({
	Title = "ESP по ролям",
	Desc = "Красный = Убийца, Синий = Шериф, Зелёный = Невинный",
	Value = false,
	Callback = function(v)
		State.RoleESP = v
		if not v then
			for _, hl in pairs(ESPHighlights) do
				pcall(function() hl:Destroy() end)
			end
			table.clear(ESPHighlights)
		end
	end,
})

-- ==========================================
-- TAB: ТРОЛЛИНГ
-- ==========================================
local function getPlayerNames(): { string }
	local list = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer then
			table.insert(list, plr.Name)
		end
	end
	if #list == 0 then
		table.insert(list, "Нет игроков")
	end
	return list
end

local TargetDropdown = TabTroll:Dropdown({
	Title = "Выбор игрока",
	Values = getPlayerNames(),
	Value = getPlayerNames()[1],
	Callback = function(v)
		State.SelectedTarget = v
	end,
})

TabTroll:Button({
	Title = "Обновить список игроков",
	Callback = function()
		local names = getPlayerNames()
		if TargetDropdown and typeof(TargetDropdown.Refresh) == "function" then
			TargetDropdown:Refresh(names)
		end
		State.SelectedTarget = names[1]
	end,
})

TabTroll:Toggle({
	Title = "Touch Fling",
	Desc = "Откидывает любого игрока",
	Value = false,
	Callback = function(v)
		State.TouchFling = v
	end,
})

TabTroll:Button({
	Title = "Откинуть выбранного игрока",
	Desc = "Подлетает к цели с fling и возвращает назад",
	Callback = function()
		if FlingingNow then
			return
		end
		local target = Players:FindFirstChild(State.SelectedTarget)
		if not target or not target:IsA("Player") then
			notify("Троллинг", "Выбери игрока")
			return
		end
		local _, myHrp = getCharParts(LocalPlayer)
		local _, tHrp = getCharParts(target)
		if not myHrp or not tHrp then
			notify("Троллинг", "Персонаж не найден")
			return
		end

		FlingingNow = true
		local savedCF = myHrp.CFrame
		local oldTouch = State.TouchFling
		State.TouchFling = true

		task.spawn(function()
			local tEnd = os.clock() + 1.4
			while os.clock() < tEnd and not State.Destroyed do
				local _, curMy = getCharParts(LocalPlayer)
				local _, curT = getCharParts(target)
				if not curMy or not curT then
					break
				end
				curMy.CFrame = curT.CFrame
				RunService.Heartbeat:Wait()
			end
			State.TouchFling = oldTouch
			local _, curMy = getCharParts(LocalPlayer)
			if curMy then
				curMy.AssemblyLinearVelocity = Vector3.zero
				curMy.AssemblyAngularVelocity = Vector3.zero
				curMy.CFrame = savedCF
			end
			FlingingNow = false
		end)
	end,
})

TabTroll:Toggle({
	Title = "Godmode",
	Desc = "Уводит персонажа от удара ножа и блокирует урон",
	Value = false,
	Callback = function(v)
		State.Godmode = v
	end,
})

TabTroll:Slider({
	Title = "Скорость бега",
	Value = { Min = 16, Max = 80, Default = 16 },
	Step = 1,
	Callback = function(v)
		State.WalkSpeed = v
		local _, _, hum = getCharParts(LocalPlayer)
		if hum then
			hum.WalkSpeed = v
		end
	end,
})

TabTroll:Slider({
	Title = "Сила прыжка",
	Value = { Min = 50, Max = 150, Default = 50 },
	Step = 5,
	Callback = function(v)
		State.JumpPower = v
		local _, _, hum = getCharParts(LocalPlayer)
		if hum then
			hum.UseJumpPower = true
			hum.JumpPower = v
		end
	end,
})

-- ==========================================
-- TAB: HELL
-- ==========================================
local function equipTool(toolName: string): Tool?
	local char, _, hum = getCharParts(LocalPlayer)
	if not char or not hum then
		return nil
	end
	local equipped = char:FindFirstChild(toolName)
	if equipped and equipped:IsA("Tool") then
		return equipped
	end
	local bp = LocalPlayer:FindFirstChild("Backpack")
	local tool = bp and bp:FindFirstChild(toolName)
	if tool and tool:IsA("Tool") then
		hum:EquipTool(tool)
		task.wait(0.08)
		return tool
	end
	return nil
end

local function fireGunAt(targetPos: Vector3, gun: Tool)
	local knifeLocal = gun:FindFirstChild("KnifeLocal")
	local createBeam = knifeLocal and knifeLocal:FindFirstChild("CreateBeam")
	if createBeam and createBeam:IsA("RemoteFunction") then
		pcall(function()
			createBeam:InvokeServer(1, targetPos, "AH2")
		end)
	end
	pcall(function()
		gun:Activate()
	end)
end

TabHell:Button({
	Title = "Insta Kill Murderer",
	Desc = "Наводится на убийцу и стреляет",
	Callback = function()
		refreshRoleCache()
		local gun = equipTool("Gun")
		if not gun then
			notify("Hell", "У тебя нет пистолета")
			return
		end
		local murderer = findPlayerByRole("Murderer")
		if not murderer then
			notify("Hell", "Убийца не найден")
			return
		end
		local _, myHrp = getCharParts(LocalPlayer)
		local _, mHrp = getCharParts(murderer)
		if not myHrp or not mHrp then
			return
		end

		local savedCF = myHrp.CFrame
		local behindCF = mHrp.CFrame * CFrame.new(0, 0, 5)
		myHrp.CFrame = CFrame.lookAt(behindCF.Position, mHrp.Position)
		Camera.CFrame = CFrame.lookAt(Camera.CFrame.Position, mHrp.Position)
		task.wait(0.06)
		fireGunAt(mHrp.Position, gun)
		task.wait(0.12)
		if myHrp.Parent then
			myHrp.CFrame = savedCF
		end
		notify("Hell", "Выстрел по убийце: " .. murderer.Name)
	end,
})

TabHell:Button({
	Title = "Insta Kill All",
	Desc = "Берет нож и убивает всех на сервере",
	Callback = function()
		refreshRoleCache()
		local knife = equipTool("Knife")
		if not knife then
			notify("Hell", "У тебя нет ножа")
			return
		end
		local char, myHrp = getCharParts(LocalPlayer)
		if not char or not myHrp then
			return
		end

		local savedCF = myHrp.CFrame
		local handle = knife:FindFirstChild("Handle")
		local killed = 0

		task.spawn(function()
			for _, plr in ipairs(Players:GetPlayers()) do
				if plr ~= LocalPlayer and not State.Destroyed then
					local _, tHrp = getCharParts(plr)
					if tHrp then
						myHrp.AssemblyLinearVelocity = Vector3.zero
						myHrp.CFrame = tHrp.CFrame * CFrame.new(0, 0, 1.5)
						pcall(function()
							knife:Activate()
						end)
						if handle and handle:IsA("BasePart") and typeof(firetouchinterest) == "function" then
							pcall(firetouchinterest, tHrp, handle, 0)
							pcall(firetouchinterest, tHrp, handle, 1)
						end
						killed += 1
						task.wait(0.09)
					end
				end
			end
			if myHrp.Parent then
				myHrp.AssemblyLinearVelocity = Vector3.zero
				myHrp.CFrame = savedCF
			end
			notify("Hell", "Атаковано игроков: " .. tostring(killed))
		end)
	end,
})

-- ==========================================
-- LOOPS
-- ==========================================

-- Anti-AFK
addConn(LocalPlayer.Idled:Connect(function()
	if State.AntiAFK and not State.Destroyed then
		pcall(function()
			VirtualUser:CaptureController()
			VirtualUser:ClickButton2(Vector2.new())
		end)
	end
end))

-- Noclip & WalkSpeed/Godmode Stepped
addConn(RunService.Stepped:Connect(function()
	if State.Destroyed then
		return
	end
	local char, hrp, hum = getCharParts(LocalPlayer)
	if not char or not hrp or not hum then
		return
	end

	if State.CoinFarm then
		setCharacterNoclip(char, true)
	end

	if State.WalkSpeed ~= 16 then
		hum.WalkSpeed = State.WalkSpeed
	end
	if State.JumpPower ~= 50 then
		hum.UseJumpPower = true
		hum.JumpPower = State.JumpPower
	end

	if State.Godmode then
		hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
		hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
		local murderer = findPlayerByRole("Murderer")
		if murderer then
			local _, mHrp = getCharParts(murderer)
			if mHrp and (mHrp.Position - hrp.Position).Magnitude < 14 then
				local away = (hrp.Position - mHrp.Position).Unit
				hrp.CFrame = hrp.CFrame + away * 12 + Vector3.new(0, 6, 0)
			end
		end
	end
end))

-- Touch Fling Heartbeat
addConn(RunService.Heartbeat:Connect(function()
	if State.Destroyed or not State.TouchFling then
		return
	end
	local _, hrp = getCharParts(LocalPlayer)
	if not hrp then
		return
	end
	local vel = hrp.Velocity
	hrp.Velocity = vel * 10000 + Vector3.new(0, 10000, 0)
	RunService.RenderStepped:Wait()
	if hrp.Parent then
		hrp.Velocity = vel
	end
	RunService.Stepped:Wait()
	if hrp.Parent then
		hrp.Velocity = vel + Vector3.new(0, 0.1, 0)
	end
end))

-- Aimbot & FOV RenderStepped
addConn(RunService.RenderStepped:Connect(function()
	if State.Destroyed then
		return
	end
	local mousePos = UserInputService:GetMouseLocation()
	if FOVCircle then
		FOVCircle.Position = mousePos
		FOVCircle.Visible = State.ShowFOV and State.Aimbot
	end

	if not State.Aimbot then
		return
	end
	if not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
		return
	end

	local bestPos: Vector3? = nil
	local bestDist = State.AimFOV

	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer then
			local role = getPlayerRole(plr)
			if State.AimTargetRole == "Ближайший" or role == State.AimTargetRole then
				local char = plr.Character
				local head = char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))
				local hum = char and char:FindFirstChildOfClass("Humanoid")
				if head and head:IsA("BasePart") and hum and hum.Health > 0 then
					local screenPos, onScreen = Camera:WorldToViewportPoint(head.Position)
					if onScreen then
						local mag = (Vector2.new(screenPos.X, screenPos.Y) - mousePos).Magnitude
						if mag < bestDist then
							bestDist = mag
							bestPos = head.Position
						end
					end
				end
			end
		end
	end

	if bestPos then
		local targetCF = CFrame.lookAt(Camera.CFrame.Position, bestPos)
		local alpha = math.clamp(1 / math.max(State.AimSmoothness, 1), 0.08, 1)
		Camera.CFrame = Camera.CFrame:Lerp(targetCF, alpha)
	end
end))

-- Role ESP & AutoGun loop
task.spawn(function()
	while not State.Destroyed do
		if State.RoleESP then
			for _, plr in ipairs(Players:GetPlayers()) do
				if plr ~= LocalPlayer and plr.Character then
					local role = getPlayerRole(plr)
					local color = Color3.fromRGB(46, 204, 113)
					if role == "Murderer" then
						color = Color3.fromRGB(239, 68, 68)
					elseif role == "Sheriff" then
						color = Color3.fromRGB(59, 130, 246)
					end
					local hl = ESPHighlights[plr]
					if not hl or hl.Parent ~= plr.Character then
						if hl then pcall(function() hl:Destroy() end) end
						hl = Instance.new("Highlight")
						hl.Name = "VyrHubESP"
						hl.FillTransparency = 0.55
						hl.OutlineTransparency = 0.1
						hl.Parent = plr.Character
						ESPHighlights[plr] = hl
					end
					hl.FillColor = color
					hl.OutlineColor = color
				end
			end
		end

		if State.AutoGun then
			local gunDrop = Workspace:FindFirstChild("GunDrop", true)
			if gunDrop and gunDrop:IsA("BasePart") then
				local _, hrp = getCharParts(LocalPlayer)
				if hrp then
					local savedCF = hrp.CFrame
					tweenToCFrame(hrp, gunDrop.CFrame, math.max(State.FarmSpeed, 25))
					task.wait(0.1)
					if hrp.Parent then
						hrp.CFrame = savedCF
					end
				end
			end
		end

		task.wait(0.3)
	end
end)

-- Safe Tween Coin Farm loop
task.spawn(function()
	while not State.Destroyed do
		if not State.CoinFarm then
			task.wait(0.2)
			continue
		end

		local char, hrp = getCharParts(LocalPlayer)
		if not char or not hrp then
			task.wait(0.3)
			continue
		end

		-- Auto-Dodge Murderer if enabled
		if State.AutoDodge then
			local murderer = findPlayerByRole("Murderer")
			if murderer then
				local _, mHrp = getCharParts(murderer)
				if mHrp and (mHrp.Position - hrp.Position).Magnitude < State.DodgeDist then
					cancelTween()
					local escapeDir = (hrp.Position - mHrp.Position).Unit
					local safeCF = CFrame.new(hrp.Position + escapeDir * 24 + Vector3.new(0, 8, 0))
					tweenToCFrame(hrp, safeCF, State.FarmSpeed + 4)
					task.wait(0.15)
					continue
				end
			end
		end

		local coin = getNearestCoin(hrp.Position)
		if not coin then
			task.wait(0.3)
			continue
		end

		CoinCooldown[coin] = os.clock() + 1.5
		tweenToCFrame(hrp, coin.CFrame, State.FarmSpeed)

		if coin.Parent and typeof(firetouchinterest) == "function" and hrp.Parent then
			pcall(firetouchinterest, hrp, coin, 0)
			pcall(firetouchinterest, hrp, coin, 1)
		end

		task.wait(0.05)
	end
end)

-- Cleanup
_G.VyrHubCleanup = function()
	if State.Destroyed then
		return
	end
	State.Destroyed = true
	State.CoinFarm = false
	State.Aimbot = false
	State.TouchFling = false
	State.Godmode = false
	cancelTween()
	local char = LocalPlayer.Character
	if char then
		setCharacterNoclip(char, false)
	end
	for _, conn in ipairs(Connections) do
		pcall(function() conn:Disconnect() end)
	end
	table.clear(Connections)
	for _, hl in pairs(ESPHighlights) do
		pcall(function() hl:Destroy() end)
	end
	table.clear(ESPHighlights)
	if FOVCircle then
		pcall(function() FOVCircle:Remove() end)
		FOVCircle = nil
	end
	pcall(function()
		Window:Destroy()
	end)
end

notify("VyrHub", "Создатель: 0x109", 4)
