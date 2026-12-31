--[[
    Yokatta Panel v4.7 (светлая, розовая, с мультяшными кошкой и мечом)
    Открытие/закрытие: M
    made by Hohoruno

    v4.7:
    - Повторный запуск теперь правда выгружает прошлую копию (API.Unload): раньше
      старые копии продолжали работать, кликать и прыгать параллельно с новой.
    - Мяч ищется один раз на весь скрипт (Life.getBalls) и всегда по модели Football.
    - Авто-клик не попадает по кнопкам игры / панели (Life.click).
    - Перевод HUD кэшируется по шаблону без чисел.

    v6:
    - Фикс «вечного Shift Lock»: панель, Free Cam и колесо эмоутов больше не
      записывают/не «восстанавливают» LockCenter. Мышь освобождает Modal-кнопка.
      + страховка: если после выключения Shift Lock (Ctrl / клавиша игры) мышь
      осталась в центре — она освобождается (Settings → «Фикс залипшего Shift Lock»).
    - Перевод: встроенный словарь на все строки панели (9 языков, без интернета),
      шаблоны для string.format, перевод склеенных фрагментов, TextBox-подсказки,
      кэш переводов. Онлайн-перевод остался только запасным вариантом.
    - Скорость: HUD не перезаписывает текст каждый кадр при включённом переводе,
      обработчики workspace.DescendantAdded больше не создают поток на каждый объект.
]]
local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

------------------------------------------------------------
-- УЧЁТ ПОДПИСОК (для чистого перезапуска)
-- Всё, что переживает удаление окон (RunService, UIS, Players, workspace…),
-- регистрируется здесь. При повторном запуске старая копия выгружается целиком,
-- а не продолжает невидимо работать параллельно с новой.
------------------------------------------------------------
local Life = { conns = {}, n = 0, rs = {}, cas = {}, alive = true }

local function track(conn)
	Life.conns[conn] = true
	Life.n += 1
	if Life.n >= 200 then -- изредка выкидываем уже отключённые
		Life.n = 0
		for c in pairs(Life.conns) do
			if not c.Connected then
				Life.conns[c] = nil
			end
		end
	end
	return conn
end

local function bindRS(name, priority, fn)
	Life.rs[name] = true
	RunService["BindToRenderStep"](RunService, name, priority, fn)
end

local function casBindAtPriority(name, ...)
	Life.cas[name] = true
	return game:GetService("ContextActionService"):BindActionAtPriority(name, ...)
end

Life.track, Life.bindRS, Life.casBind = track, bindRS, casBindAtPriority
Life.trOrig = setmetatable({}, { __mode = "k" }) -- [надпись] = русский оригинал
Life.trLast = setmetatable({}, { __mode = "k" }) -- [надпись] = последний перевод
Life.casting = {} -- функции «идёт ли сейчас каст»: Lock-On на это время уступает поворот

function Life.isCasting()
	for _, fn in ipairs(Life.casting) do
		if fn() then
			return true
		end
	end
	return false
end

------------------------------------------------------------
-- ПИНГ: одно чтение на 0.1 с вместо десятка чтений за кадр
------------------------------------------------------------
do
	local item, value, readAt = nil, 0, -1
	function Life.dataPing()
		local now = os.clock()
		if now - readAt >= 0.1 then
			readAt = now
			item = item or game:GetService("Stats").Network.ServerStatsItem["Data Ping"]
			value = item:GetValue()
		end
		return value
	end
end

------------------------------------------------------------
-- AutoRotate: на время каста выключаем, после — всегда включаем (как в v4.6).
-- Запоминать старое значение нельзя: если Shift Lock переключили во время каста,
-- вернулось бы устаревшее, и персонаж переставал поворачиваться.
------------------------------------------------------------
function Life.lockRot(hum)
	hum.AutoRotate = false
end
function Life.unlockRot(hum)
	hum.AutoRotate = true
end

------------------------------------------------------------
-- МЯЧИ: одна таблица на весь скрипт.
-- Точка прицела — всегда модель «Football». Collider (хитбокс) не используется,
-- поэтому Magnet и размер хитбокса на прицел больше не влияют.
------------------------------------------------------------
do
	local NAMES = { ["Football"] = true, ["/e ball"] = true }
	local set = {}
	local list, dirty, builtAt = {}, true, -1
	Life.ballSet = set

	local function volume(p)
		return p.Size.X * p.Size.Y * p.Size.Z
	end

	-- самая крупная видимая деталь, кроме Collider
	local function visualPart(root)
		local best, bestVol, anyPart
		for _, d in ipairs(root:GetDescendants()) do
			if d:IsA("BasePart") then
				anyPart = anyPart or d
				if d.Name ~= "Collider" then
					local v = volume(d) * (d.Transparency < 1 and 1000 or 1)
					if not best or v > bestVol then
						best, bestVol = d, v
					end
				end
			end
		end
		return best, anyPart
	end

	function Life.ballPart(root)
		local f = root
		if root.Name ~= "Football" then
			f = root:FindFirstChild("Football") or root:FindFirstChild("Football", true)
		end
		if f then
			if f:IsA("BasePart") then
				return f
			end
			local p = visualPart(f)
			if p then
				return p
			end
		end
		if root:IsA("BasePart") then
			return root
		end
		local p, any = visualPart(root)
		return p or any
	end

	function Life.ballRadius(part)
		local s = part.Size
		return math.max(s.X, s.Y, s.Z) / 2
	end

	function Life.isBallRoot(inst)
		return set[inst] == true
	end

	local function add(obj)
		if NAMES[obj.Name] and (obj:IsA("BasePart") or obj:IsA("Model")) and not obj:FindFirstAncestor("lagghost") then
			set[obj] = true
			dirty = true
		end
	end

	local function rebuild()
		local fresh, seen = {}, {}
		for pass = 1, 2 do -- сначала целые мячи «/e ball» (у них InstanceValue), потом одиночные Football
			for obj in pairs(set) do
				if not obj.Parent then
					set[obj] = nil
				elseif (obj.Name == "/e ball") == (pass == 1) then
					local part = Life.ballPart(obj)
					if part and not seen[part] then
						seen[part] = true
						fresh[#fresh + 1] = { inst = obj, part = part, iv = obj:FindFirstChild("InstanceValue") }
					end
				end
			end
		end
		list = fresh
	end

	-- { { inst = мяч, part = Football, iv = InstanceValue }, ... }
	function Life.getBalls()
		local now = os.clock()
		if not dirty then
			for _, e in ipairs(list) do
				if not e.part.Parent then
					dirty = true
					break
				end
			end
		end
		if dirty or now - builtAt > 0.5 then
			dirty = false
			builtAt = now
			rebuild()
		end
		return list
	end

	function Life.nearestBall()
		local balls = Life.getBalls()
		if #balls <= 1 then
			return balls[1]
		end
		local char = Players.LocalPlayer.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		if not root then
			return balls[1]
		end
		local best, bestD
		for _, e in ipairs(balls) do
			local d = (e.part.Position - root.Position).Magnitude
			if not best or d < bestD then
				best, bestD = e, d
			end
		end
		return best
	end

	function Life.startBalls()
		for _, obj in ipairs(workspace:GetDescendants()) do
			add(obj)
		end
		track(workspace.DescendantAdded:Connect(add))
		track(workspace.DescendantRemoving:Connect(function(obj)
			if set[obj] then
				set[obj] = nil
				dirty = true
			end
		end))
	end
end

------------------------------------------------------------
-- АВТО-КЛИК M1
-- Виртуальный клик приходит в точку курсора. Если там кнопка игры (Shift Lock, прыжок…)
-- или сама панель, нажмётся она, а не удар. Поэтому ищем свободную точку экрана.
------------------------------------------------------------
do
	local GuiService = game:GetService("GuiService")
	local SPOTS = { { 0.5, 0.5 }, { 0.5, 0.3 }, { 0.3, 0.5 }, { 0.7, 0.5 }, { 0.5, 0.75 }, { 0.12, 0.5 }, { 0.88, 0.5 } }

	local function busyPoint(x, y)
		local main = Life.panelRect -- панель открыта и курсор свободен
		if main then
			local a, s = main.AbsolutePosition, main.AbsoluteSize
			local inset = GuiService:GetGuiInset()
			for _, yy in ipairs({ y, y - inset.Y }) do
				if x >= a.X - 8 and x <= a.X + s.X + 8 and yy >= a.Y - 8 and yy <= a.Y + s.Y + 8 then
					return true
				end
			end
		end
		local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if not pg then
			return false
		end
		local ok, objs = pcall(function()
			return pg:GetGuiObjectsAtPosition(x, y - GuiService:GetGuiInset().Y)
		end)
		if ok and objs then
			for _, o in ipairs(objs) do
				if o:IsA("GuiButton") then
					return true
				end
			end
		end
		return false
	end

	local function clickPoint()
		local m = UIS:GetMouseLocation()
		if not busyPoint(m.X, m.Y) then
			return m.X, m.Y
		end
		local cam = workspace.CurrentCamera
		if cam then
			local vp = cam.ViewportSize
			for _, p in ipairs(SPOTS) do
				local x, y = vp.X * p[1], vp.Y * p[2]
				if not busyPoint(x, y) then
					return x, y
				end
			end
		end
		-- кнопка на весь экран: в игре через неё и ловят M1, кликаем как есть
		if not Life.panelRect then
			return m.X, m.Y
		end
		return nil
	end

	local token = 0
	-- hold = 0: нажать и отпустить сразу (когда M1 уже зажата самим игроком)
	function Life.click(VIM, hold)
		if not VIM or Life.clickDown then
			return false
		end
		local x, y = clickPoint()
		if not x then
			return false
		end
		token += 1
		local my = token
		Life.synthetic = true -- наши клики не считаем зажатием M1 игроком
		Life.clickDown = true
		local function release()
			VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
			Life.clickDown = false
			task.delay(0.05, function()
				if token == my then
					Life.synthetic = false
				end
			end)
		end
		VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
		if hold and hold > 0 then
			task.delay(hold, release)
		else
			release()
		end
		return true
	end
end


-- выгружаем предыдущую копию панели, если она ещё работает
do
	local env = getgenv and getgenv() or shared
	local prev = env and env.Yokatta
	if type(prev) == "table" and type(prev.Unload) == "function" then
		pcall(prev.Unload)
	end
end

local ALLOWED = {
	[3548844166] = true,   -- твой UserId
	[1884221246] = true,   -- друг 1
	[1508151580] = true, 
    [3027495927] = true,
    [352395] = true,
	[11562911574] = true, -- друг 2
	[11899925754] = true,
	[635341031] = true,
	[2254443496] = true, -- новый друг
    [4691507565] = true,
	[2673151061] = true
}

if not ALLOWED[Players.LocalPlayer.UserId] then
	warn("[Yokatta] Нет доступа. Твой UserId: " .. tostring(Players.LocalPlayer.UserId))
	return
end
Life.startBalls()
------------------------------------------------------------
-- КОНФИГ
------------------------------------------------------------
local CONFIG = {
	Title = "Yokatta",
	Credits = "made by Hohoruno",
	ToggleKey = Enum.KeyCode.M,
	CursorKey = Enum.KeyCode.LeftAlt, -- переключает «свободный курсор» / «камера у игры»
	TackleKey = Enum.KeyCode.F, -- клавиша Tackle Power (вкладка Utilities)
	LagGhostVisibleKey = nil, -- показать / скрыть призрака (убери строку, если не нужна)
    Tabs = { "Stats", "Utilities", "Esp", "AutoUse", "Troll", "Custom", "Settings" },
	Size = Vector2.new(620, 400),

	-- Если захочешь свои картинки: вставь сюда "rbxassetid://ЧИСЛО".
	-- Пока пусто — кошка и меч рисуются прямо из UI-элементов (ничего грузить не нужно).
	CatImage = "",
	SwordImage = "",
}

-- Розовая палитра
local C = {
	Bg = Color3.fromRGB(255, 241, 246),
	Sidebar = Color3.fromRGB(255, 228, 238),
	Header = Color3.fromRGB(250, 204, 224),
	HeaderLine = Color3.fromRGB(221, 132, 174),
	Accent = Color3.fromRGB(234, 150, 185),
	AccentStrong = Color3.fromRGB(200, 103, 159),
	TextDark = Color3.fromRGB(105, 32, 102),
	TextMid = Color3.fromRGB(173, 74, 141),
	Outline = Color3.fromRGB(105, 32, 102),
	Fur = Color3.fromRGB(255, 249, 243),
	Blush = Color3.fromRGB(255, 150, 185),
	Gold = Color3.fromRGB(255, 205, 100),
	-- ниже ключи для смены темы
	Card = Color3.fromRGB(255, 250, 252),
	TrackOff = Color3.fromRGB(232, 205, 220),
	Off = Color3.fromRGB(205, 170, 190),
	Close = Color3.fromRGB(226, 90, 130),
	Dot = Color3.fromRGB(226, 60, 120),
}

------------------------------------------------------------
-- УТИЛИТЫ
------------------------------------------------------------
local function tween(obj, props, time, style, dir)
	local t = TweenService:Create(
		obj,
		TweenInfo.new(time or 0.25, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out),
		props
	)
	t:Play()
	return t
end

local function create(class, props, children)
	local inst = Instance.new(class)
	for k, v in pairs(props or {}) do
		inst[k] = v
	end
	for _, c in ipairs(children or {}) do
		c.Parent = inst
	end
	return inst
end

local function corner(r)
	return create("UICorner", { CornerRadius = r or UDim.new(0, 8) })
end

local function round()
	return corner(UDim.new(0.5, 0))
end

local function stroke(thickness, color)
	return create("UIStroke", {
		Thickness = thickness or 2,
		Color = color or C.Outline,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

-- исходный (русский) текст надписи, даже если сейчас показан перевод
local function sourceText(lbl)
	local orig = Life.trOrig[lbl]
	if orig ~= nil and lbl.Text == Life.trLast[lbl] then
		return orig
	end
	return lbl.Text
end

local function getGuiParent()
	local ok, ui = pcall(function()
		return (gethui and gethui()) or game:GetService("CoreGui")
	end)
	if ok and ui then
		return ui
	end
	return Players.LocalPlayer:WaitForChild("PlayerGui")
end

------------------------------------------------------------
-- МУЛЬТЯШНАЯ КОШКА (рисуется из Frame'ов)
------------------------------------------------------------
local function makeCat(parent, px, position, anchor)
	local root = create("Frame", {
		Name = "Cat",
		AnchorPoint = anchor or Vector2.new(0, 0),
		Position = position or UDim2.new(),
		Size = UDim2.fromOffset(px, px),
		BackgroundTransparency = 1,
	})
	root.Parent = parent

	if CONFIG.CatImage ~= "" then
		create("ImageLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Image = CONFIG.CatImage,
			ScaleType = Enum.ScaleType.Fit,
		}).Parent = root
		return root
	end

	-- уши
	for _, side in ipairs({ -1, 1 }) do
		local x = 0.5 + side * 0.28
		local ear = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(x, 0.25),
			Size = UDim2.fromScale(0.3, 0.3),
			Rotation = 45,
			BackgroundColor3 = C.Fur,
			ZIndex = 1,
		}, { corner(UDim.new(0, math.max(2, px * 0.04))), stroke(2) })
		ear.Parent = root

		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(x, 0.27),
			Size = UDim2.fromScale(0.15, 0.15),
			Rotation = 45,
			BackgroundColor3 = C.Blush,
			ZIndex = 2,
		}, { corner(UDim.new(0, 2)) }).Parent = root
	end

	-- голова
	local head = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.6),
		Size = UDim2.fromScale(0.88, 0.72),
		BackgroundColor3 = C.Fur,
		ZIndex = 3,
	}, { round(), stroke(2) })
	head.Parent = root

	-- полоски на лбу
	for i = -1, 1 do
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(0.5 + i * 0.09, 0.03),
			Size = UDim2.new(0.035, 0, 0.12, 0),
			BackgroundColor3 = C.Accent,
			BorderSizePixel = 0,
			ZIndex = 4,
		}, { round() }).Parent = head
	end

	-- глаза
	for _, x in ipairs({ 0.3, 0.7 }) do
		local eye = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(x, 0.5),
			Size = UDim2.fromScale(0.13, 0.28),
			BackgroundColor3 = Color3.fromRGB(60, 20, 70),
			ZIndex = 4,
		}, { round() })
		eye.Parent = head
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.62, 0.3),
			Size = UDim2.fromScale(0.45, 0.28),
			BackgroundColor3 = Color3.new(1, 1, 1),
			ZIndex = 5,
		}, { round() }).Parent = eye
	end

	-- щёчки
	for _, x in ipairs({ 0.15, 0.85 }) do
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(x, 0.7),
			Size = UDim2.fromScale(0.14, 0.2),
			BackgroundColor3 = C.Blush,
			BackgroundTransparency = 0.35,
			ZIndex = 4,
		}, { round() }).Parent = head
	end

	-- носик
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.66),
		Size = UDim2.fromScale(0.08, 0.1),
		BackgroundColor3 = Color3.fromRGB(233, 110, 150),
		ZIndex = 5,
	}, { round() }).Parent = head

	-- ротик
	create("TextLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.8),
		Size = UDim2.fromScale(0.22, 0.2),
		BackgroundTransparency = 1,
		Text = "w",
		TextScaled = true,
		TextColor3 = Color3.fromRGB(60, 20, 70),
		Font = Enum.Font.GothamBold,
		ZIndex = 5,
	}).Parent = head

	-- усики
	for _, side in ipairs({ -1, 1 }) do
		for k = -1, 1 do
			create("Frame", {
				AnchorPoint = Vector2.new(side == -1 and 1 or 0, 0.5),
				Position = UDim2.fromScale(side == -1 and 0.1 or 0.9, 0.68 + k * 0.07),
				Size = UDim2.new(0.17, 0, 0, 2),
				Rotation = side * k * 12,
				BackgroundColor3 = C.Outline,
				BorderSizePixel = 0,
				ZIndex = 4,
			}).Parent = head
		end
	end

	return root
end

------------------------------------------------------------
-- МУЛЬТЯШНЫЙ МЕЧ (рисуется из Frame'ов)
------------------------------------------------------------
local function makeSword(parent, px, rotation, position, anchor)
	local root = create("Frame", {
		Name = "Sword",
		AnchorPoint = anchor or Vector2.new(0, 0),
		Position = position or UDim2.new(),
		Size = UDim2.fromOffset(px, px),
		Rotation = rotation or 0,
		BackgroundTransparency = 1,
	})
	root.Parent = parent

	if CONFIG.SwordImage ~= "" then
		create("ImageLabel", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			Image = CONFIG.SwordImage,
			ScaleType = Enum.ScaleType.Fit,
		}).Parent = root
		return root
	end

	-- рукоять
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.68),
		Size = UDim2.fromScale(0.1, 0.2),
		BackgroundColor3 = C.AccentStrong,
		ZIndex = 1,
	}, { corner(UDim.new(0, 3)), stroke(2) }).Parent = root

	-- навершие
	create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.92),
		Size = UDim2.fromScale(0.15, 0.15),
		BackgroundColor3 = C.Gold,
		ZIndex = 2,
	}, { round(), stroke(2) }).Parent = root

	-- клинок
	local blade = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.03),
		Size = UDim2.fromScale(0.17, 0.62),
		BackgroundColor3 = Color3.fromRGB(240, 246, 255),
		ZIndex = 2,
	}, { round(), stroke(2) })
	blade.Parent = root

	create("Frame", { -- блик
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.3, 0.12),
		Size = UDim2.fromScale(0.16, 0.6),
		BackgroundColor3 = Color3.fromRGB(195, 215, 248),
		BorderSizePixel = 0,
		ZIndex = 3,
	}, { round() }).Parent = blade

	-- гарда
	local guard = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.67),
		Size = UDim2.fromScale(0.5, 0.09),
		BackgroundColor3 = C.Gold,
		ZIndex = 4,
	}, { round(), stroke(2) })
	guard.Parent = root

	create("Frame", { -- камушек
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(0.16, 0.7),
		BackgroundColor3 = Color3.fromRGB(233, 110, 150),
		ZIndex = 5,
	}, { round() }).Parent = guard

	-- искорки
	for _, s in ipairs({ { 0.78, 0.12, 0.09 }, { 0.2, 0.3, 0.06 } }) do
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(s[1], s[2]),
			Size = UDim2.fromScale(s[3], s[3]),
			Rotation = 45,
			BackgroundColor3 = C.Gold,
			ZIndex = 6,
		}, { corner(UDim.new(0, 1)) }).Parent = root
	end

	return root
end

------------------------------------------------------------
-- ОЧИСТКА СТАРОЙ ВЕРСИИ
------------------------------------------------------------
local parent = getGuiParent()
local old = parent:FindFirstChild("YokattaUI")
if old then
	old:Destroy()
end
local oldCursor = parent:FindFirstChild("YokattaCursor")
if oldCursor then
	oldCursor:Destroy()
end

------------------------------------------------------------
-- GUI
------------------------------------------------------------
local Gui = create("ScreenGui", {
	Name = "YokattaUI",
	ResetOnSpawn = false,
	IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	DisplayOrder = 999,
})
Gui.Parent = parent

local Main = create("CanvasGroup", {
	Name = "Main",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(CONFIG.Size.X, CONFIG.Size.Y),
	BackgroundColor3 = C.Bg,
	BorderSizePixel = 0,
	GroupTransparency = 1,
	Visible = false,
}, {
	corner(UDim.new(0, 16)),
	create("UIStroke", { Color = C.HeaderLine, Thickness = 2, Transparency = 0.1 }),
})
local Scale = create("UIScale", { Scale = 0.85 })
Scale.Parent = Main
Main.Parent = Gui

------------------------------------------------------------
-- ШАПКА
------------------------------------------------------------
local HEADER_H = 54

local Header = create("Frame", {
	Name = "Header",
	Size = UDim2.new(1, 0, 0, HEADER_H),
	BackgroundColor3 = C.Header,
	BorderSizePixel = 0,
	ZIndex = 2,
})
Header.Parent = Main

create("Frame", {
	Size = UDim2.new(1, 0, 0, 2),
	Position = UDim2.new(0, 0, 1, -2),
	BackgroundColor3 = C.HeaderLine,
	BorderSizePixel = 0,
	ZIndex = 3,
}).Parent = Header

makeCat(Header, 42, UDim2.fromOffset(12, 6))

create("TextLabel", {
	Name = "Title",
	Position = UDim2.fromOffset(64, 0),
	Size = UDim2.new(0, 110, 1, 0),
	BackgroundTransparency = 1,
	Text = CONFIG.Title,
	TextColor3 = C.TextDark,
	Font = Enum.Font.GothamBold,
	TextSize = 22,
	TextXAlignment = Enum.TextXAlignment.Left,
	ZIndex = 3,
}).Parent = Header

makeSword(Header, 38, 35, UDim2.fromOffset(176, 8))

local CloseBtn = create("TextButton", {
	Name = "Close",
	AnchorPoint = Vector2.new(1, 0.5),
	Position = UDim2.new(1, -14, 0.5, 0),
	Size = UDim2.fromOffset(30, 30),
	BackgroundColor3 = C.Accent,
	Text = "✕",
	TextColor3 = Color3.new(1, 1, 1),
	Font = Enum.Font.GothamBold,
	TextSize = 14,
	AutoButtonColor = false,
	ZIndex = 4,
}, { corner(UDim.new(0, 9)) })
CloseBtn.Parent = Header

CloseBtn.MouseEnter:Connect(function()
	tween(CloseBtn, { BackgroundColor3 = C.Close }, 0.15)
end)
CloseBtn.MouseLeave:Connect(function()
	tween(CloseBtn, { BackgroundColor3 = C.Accent }, 0.15)
end)

------------------------------------------------------------
-- САЙДБАР
------------------------------------------------------------
local SIDEBAR_W = 152
local TAB_H = 36
local TAB_GAP = 4
local TAB_TOP = 14

local Sidebar = create("Frame", {
	Name = "Sidebar",
	Position = UDim2.fromOffset(0, HEADER_H),
	Size = UDim2.new(0, SIDEBAR_W, 1, -HEADER_H),
	BackgroundColor3 = C.Sidebar,
	BorderSizePixel = 0,
})
Sidebar.Parent = Main

local Indicator = create("Frame", {
	Name = "Indicator",
	Size = UDim2.fromOffset(4, TAB_H - 12),
	Position = UDim2.fromOffset(0, TAB_TOP + 6),
	BackgroundColor3 = C.TextMid,
	BorderSizePixel = 0,
}, { corner(UDim.new(0, 2)) })
Indicator.Parent = Sidebar

create("TextLabel", {
	Name = "Credits",
	AnchorPoint = Vector2.new(0, 1),
	Position = UDim2.new(0, 0, 1, -8),
	Size = UDim2.new(1, 0, 0, 20),
	BackgroundTransparency = 1,
	Text = CONFIG.Credits,
	TextColor3 = C.TextMid,
	Font = Enum.Font.GothamMedium,
	TextSize = 12,
}).Parent = Sidebar

------------------------------------------------------------
-- КОНТЕНТ / СТРАНИЦЫ
------------------------------------------------------------
local Content = create("Frame", {
	Name = "Content",
	Position = UDim2.fromOffset(SIDEBAR_W, HEADER_H),
	Size = UDim2.new(1, -SIDEBAR_W, 1, -HEADER_H),
	BackgroundTransparency = 1,
	ClipsDescendants = true,
})
Content.Parent = Main

-- декор в углу: кошка + меч (полупрозрачно, под страницами)
local Deco = create("CanvasGroup", {
	Name = "Deco",
	AnchorPoint = Vector2.new(1, 1),
	Position = UDim2.new(1, -8, 1, -8),
	Size = UDim2.fromOffset(170, 170),
	BackgroundTransparency = 1,
	GroupTransparency = 0.45,
	ZIndex = 0,
})
Deco.Parent = Content
makeSword(Deco, 150, 30, UDim2.fromScale(0.5, 0.45), Vector2.new(0.5, 0.5))
makeCat(Deco, 105, UDim2.fromScale(0.42, 0.72), Vector2.new(0.5, 0.5))

local Pages = {}
local Holders = {}
local TabButtons = {}
local currentTab

local function createPage(name)
	local page = create("CanvasGroup", {
		Name = name,
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		GroupTransparency = 1,
		Visible = false,
		ZIndex = 2,
	})
	page.Parent = Content

	local scroll = create("ScrollingFrame", {
		Name = "Holder",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 4,
		ScrollBarImageColor3 = C.Accent,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
	}, {
		create("UIPadding", {
			PaddingTop = UDim.new(0, 14),
			PaddingLeft = UDim.new(0, 16),
			PaddingRight = UDim.new(0, 16),
			PaddingBottom = UDim.new(0, 14),
		}),
		create("UIListLayout", {
			Padding = UDim.new(0, 8),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	scroll.Parent = page

	create("TextLabel", {
		Name = "PageTitle",
		LayoutOrder = 0,
		Size = UDim2.new(1, 0, 0, 26),
		BackgroundTransparency = 1,
		Text = name,
		TextColor3 = C.TextDark,
		Font = Enum.Font.GothamBold,
		TextSize = 18,
		TextXAlignment = Enum.TextXAlignment.Left,
	}).Parent = scroll

	create("TextLabel", {
		Name = "Placeholder",
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 20),
		BackgroundTransparency = 1,
		Text = "Здесь пока пусто — скоро добавим функции",
		TextColor3 = C.TextMid,
		Font = Enum.Font.Gotham,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Left,
	}).Parent = scroll

	Pages[name] = page
	Holders[name] = scroll
end

local tabToken = 0
local function selectTab(name)
	if currentTab == name then
		return
	end
	local prev = currentTab
	currentTab = name
	tabToken += 1
	local myToken = tabToken

	for tabName, btn in pairs(TabButtons) do
		local active = tabName == name
		tween(btn, {
			BackgroundTransparency = active and 0.1 or 1,
			TextColor3 = active and C.TextDark or C.TextMid,
		}, 0.2)
	end

	local btn = TabButtons[name]
	tween(Indicator, { Position = UDim2.fromOffset(0, btn.Position.Y.Offset + 6) }, 0.3, Enum.EasingStyle.Back)

	for pageName, page in pairs(Pages) do
		if pageName ~= prev and pageName ~= name then
			page.Visible = false
			page.GroupTransparency = 1
		end
	end

	if prev then
		local oldPage = Pages[prev]
		local t = tween(oldPage, { GroupTransparency = 1 }, 0.12)
		t.Completed:Connect(function()
			if currentTab ~= prev then
				oldPage.Visible = false
			end
		end)
	end

	local page = Pages[name]
	page.Position = UDim2.fromOffset(14, 0)
	page.GroupTransparency = 1
	page.Visible = true
	task.delay(prev and 0.08 or 0, function()
		if tabToken ~= myToken then
			return
		end
		tween(page, { GroupTransparency = 0, Position = UDim2.fromOffset(0, 0) }, 0.3, Enum.EasingStyle.Quint)
	end)
end

for i, name in ipairs(CONFIG.Tabs) do
	createPage(name)

	local btn = create("TextButton", {
		Name = name,
		Position = UDim2.fromOffset(12, TAB_TOP + (i - 1) * (TAB_H + TAB_GAP)),
		Size = UDim2.new(1, -24, 0, TAB_H),
		BackgroundColor3 = C.Accent,
		BackgroundTransparency = 1,
		Text = name,
		TextColor3 = C.TextMid,
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		AutoButtonColor = false,
	}, { corner(UDim.new(0, 9)) })
	btn.Parent = Sidebar
	TabButtons[name] = btn

	btn.MouseEnter:Connect(function()
		if currentTab ~= name then
			tween(btn, { BackgroundTransparency = 0.6, TextColor3 = C.TextDark }, 0.15)
		end
	end)
	btn.MouseLeave:Connect(function()
		if currentTab ~= name then
			tween(btn, { BackgroundTransparency = 1, TextColor3 = C.TextMid }, 0.15)
		end
	end)
	btn.MouseButton1Click:Connect(function()
		selectTab(name)
	end)
end

------------------------------------------------------------
-- ВКЛ / ВЫКЛ ВКЛАДОК (переключатели лежат в Settings)
------------------------------------------------------------
local TabEnabled = {}
for _, n in ipairs(CONFIG.Tabs) do
	TabEnabled[n] = true
end
local TabHooks = {} -- [имя вкладки] = функция, вызывается при отключении

local function layoutTabs()
	local idx = 0
	for _, name in ipairs(CONFIG.Tabs) do
		local btn = TabButtons[name]
		if btn then
			if TabEnabled[name] then
				btn.Visible = true
				btn.Position = UDim2.fromOffset(12, TAB_TOP + idx * (TAB_H + TAB_GAP))
				idx += 1
			else
				btn.Visible = false
			end
		end
	end
	local cb = currentTab and TabButtons[currentTab]
	if cb and TabEnabled[currentTab] then
		tween(Indicator, { Position = UDim2.fromOffset(0, cb.Position.Y.Offset + 6) }, 0.25)
	end
end

local function setTabEnabled(name, on)
	on = on and true or false
	if TabEnabled[name] == on then
		return
	end
	TabEnabled[name] = on
	if not on and TabHooks[name] then
		pcall(TabHooks[name])
	end
	layoutTabs()
	if not on and currentTab == name then
		for _, n in ipairs(CONFIG.Tabs) do
			if TabEnabled[n] then
				selectTab(n)
				break
			end
		end
	end
end

------------------------------------------------------------
-- ОТКРЫТИЕ / ЗАКРЫТИЕ
------------------------------------------------------------
local isOpen = false
local animToken = 0
local PanelScale = 1

-- СВОЙ КУРСОР: мордочка кошки, которая следует за мышью поверх всего.
-- Работает, даже если игра прячет или подменяет системный курсор.
local CursorGui = create("ScreenGui", {
	Name = "YokattaCursor",
	ResetOnSpawn = false,
	IgnoreGuiInset = true,
	DisplayOrder = 2147483647,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	Enabled = false,
})
CursorGui.Parent = parent

local CursorHolder = create("Frame", {
	Name = "Cursor",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Size = UDim2.fromOffset(28, 28),
	BackgroundTransparency = 1,
	Active = false,
})
CursorHolder.Parent = CursorGui
makeCat(CursorHolder, 28, UDim2.new())

-- маленькая точка в центре — это и есть точка клика
create("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromOffset(4, 4),
	BackgroundColor3 = C.Dot,
	ZIndex = 20,
}, { round() }).Parent = CursorHolder

local cursorConn
local cursorMode = true -- true = свободный курсор (кликаем по панели), false = камера у игры
local applied = nil -- что сейчас применено: "cursor" / "game"

-- подсказка в сайдбаре
local ModeHint = create("TextLabel", {
	Name = "ModeHint",
	AnchorPoint = Vector2.new(0, 1),
	Position = UDim2.new(0, 0, 1, -30),
	Size = UDim2.new(1, 0, 0, 18),
	BackgroundTransparency = 1,
	Text = "",
	TextColor3 = C.TextMid,
	Font = Enum.Font.Gotham,
	TextSize = 11,
})
ModeHint.Parent = Sidebar

local function updateHint()
	local keyName = CONFIG.CursorKey.Name
	if cursorMode then
		ModeHint.Text = keyName .. " — вернуть камеру"
	else
		ModeHint.Text = keyName .. " — включить курсор"
	end
end

-- ВАЖНО (фикс «вечного Shift Lock»):
-- Раньше панель запоминала UIS.MouseBehavior (LockCenter, пока включён Shift Lock)
-- и при закрытии силой возвращала его. Камера Roblox (CameraUtils) после этого
-- считала LockCenter «обычным» состоянием и уже не могла его снять: прицел
-- оставался в центре навсегда, даже после выключения Shift Lock.
-- Теперь панель НИКОГДА не пишет LockCenter / LockCurrentPosition и ничего не
-- «восстанавливает». Мышь освобождает невидимая Modal-кнопка (штатный способ
-- Roblox), а в крайнем случае ставится Default — это безопасно: если Shift Lock
-- включён, камера игры сама вернёт блокировку в следующем кадре.
local ModalBtn = create("TextButton", {
	Name = "YokattaModal",
	BackgroundTransparency = 1,
	Text = "",
	Size = UDim2.fromOffset(1, 1),
	Position = UDim2.fromOffset(-10, -10),
	Modal = true,
	Visible = false,
	AutoButtonColor = false,
	Selectable = false,
})
ModalBtn.Parent = CursorGui

local savedIcon = nil -- MouseIconEnabled до того, как мы спрятали системный курсор

local function applyGameControl()
	-- отдаём мышь и камеру игре: просто перестаём вмешиваться
	if applied ~= "game" then
		applied = "game"
		Life.panelRect = nil
		CursorGui.Enabled = false
		ModalBtn.Visible = false
		if savedIcon ~= nil then
			UIS.MouseIconEnabled = savedIcon
			savedIcon = nil
		end
	end
end

local function applyFreeCursor()
	if applied ~= "cursor" then
		applied = "cursor"
		Life.panelRect = Main
		if savedIcon == nil then
			savedIcon = UIS.MouseIconEnabled
		end
		CursorGui.Enabled = true
		ModalBtn.Visible = true
	end
	if UIS.MouseIconEnabled then
		UIS.MouseIconEnabled = false -- прячем системный, рисуем свой
	end
	-- запасной вариант для игр со своей камерой: только Default (безопасно)
	if UIS.MouseBehavior ~= Enum.MouseBehavior.Default then
		UIS.MouseBehavior = Enum.MouseBehavior.Default
	end
	local pos = UIS:GetMouseLocation()
	CursorHolder.Position = UDim2.fromOffset(pos.X, pos.Y)
end

local function setCursorMode(on)
	cursorMode = on
	updateHint()
end

local function freeCursor()
	applied = nil
	if cursorConn then
		cursorConn:Disconnect()
	end
	updateHint()
	cursorConn = Life.track(RunService.RenderStepped:Connect(function()
		-- пока зажата ПКМ — камера у игры (можно крутить мышью как обычно)
		if cursorMode and not UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
			applyFreeCursor()
		else
			applyGameControl()
		end
	end))
end

local function restoreCursor()
	if cursorConn then
		cursorConn:Disconnect()
		cursorConn = nil
	end
	-- возвращаем только видимость системного курсора; MouseBehavior не трогаем —
	-- камера игры сама выставит нужный режим (Shift Lock, ПКМ и т.д.)
	applyGameControl()
	applied = nil
end

------------------------------------------------------------
-- СТРАХОВКА ОТ ЗАЛИПШЕГО SHIFT LOCK
-- Нажал клавишу Shift Lock игры (Ctrl / Shift — берётся из BoundKeys игры), чтобы
-- ВЫКЛЮЧИТЬ его, а мышь через 0.15 с всё ещё заблокирована в центре — значит камера
-- «застряла» (например, после старой версии панели в этой же сессии). Тогда один раз
-- ставим Default. Если игра на самом деле держит Shift Lock, она вернёт блокировку
-- в следующем кадре, так что это ничего не ломает. Выключается в Settings.
------------------------------------------------------------
local ShiftLockFix = { Enabled = true }
do
	local lockKeys = {}
	local keysRead = false

	local function readKeys()
		keysRead = true
		table.clear(lockKeys)
		pcall(function()
			local ps = Players.LocalPlayer:FindFirstChildOfClass("PlayerScripts")
			local bk = ps and ps:FindFirstChild("BoundKeys", true)
			if bk and bk:IsA("StringValue") then
				for name in string.gmatch(bk.Value, "[^%s,]+") do
					local ok, kc = pcall(function()
						return Enum.KeyCode[name]
					end)
					if ok and kc then
						lockKeys[kc] = true
					end
				end
			end
		end)
	end
	-- Ctrl проверяем всегда: во многих футбольных играх Shift Lock именно на нём
	local function isLockKey(kc)
		if not keysRead then
			readKeys()
		end
		return lockKeys[kc] or kc == Enum.KeyCode.LeftControl or kc == Enum.KeyCode.RightControl
	end
	task.delay(3, readKeys)
	Life.track(Players.LocalPlayer.CharacterAdded:Connect(function()
		task.delay(1, readKeys)
	end))

	local function inFirstPerson()
		local cam = workspace.CurrentCamera
		return cam ~= nil and (cam.CFrame.Position - cam.Focus.Position).Magnitude < 1
	end

	Life.track(UIS.InputBegan:Connect(function(input)
		if not ShiftLockFix.Enabled or input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		if not isLockKey(input.KeyCode) or UIS:GetFocusedTextBox() then
			return
		end
		Life.lockKeyAt = os.clock()
		-- до нажатия мышь НЕ была в центре -> Shift Lock включают, не мешаем
		if UIS.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
			return
		end
		task.delay(0.15, function()
			if
				UIS.MouseBehavior == Enum.MouseBehavior.LockCenter
				and not UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
				and not inFirstPerson()
			then
				UIS.MouseBehavior = Enum.MouseBehavior.Default
			end
		end)
	end))
end

-- переключение «курсор / камера» клавишей
Life.track(UIS.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed or Gui:GetAttribute("BindListening") then
		return
	end
	if isOpen and input.KeyCode == CONFIG.CursorKey then
		setCursorMode(not cursorMode)
	end
end))

local function openPanel()
	if isOpen then
		return
	end
	isOpen = true
	animToken += 1
	freeCursor()
	Main.Visible = true
	tween(Scale, { Scale = PanelScale }, 0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
	tween(Main, { GroupTransparency = 0 }, 0.25)
end

local function closePanel()
	if not isOpen then
		return
	end
	isOpen = false
	animToken += 1
	restoreCursor()
	local my = animToken
	tween(Scale, { Scale = 0.88 * PanelScale }, 0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	local t = tween(Main, { GroupTransparency = 1 }, 0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	t.Completed:Connect(function()
		if animToken == my and not isOpen then
			Main.Visible = false
		end
	end)
end

local function togglePanel()
	if isOpen then
		closePanel()
	else
		openPanel()
	end
end

local function setPanelScale(v)
	PanelScale = math.clamp(v, 0.5, 1.6)
	if isOpen then
		tween(Scale, { Scale = PanelScale }, 0.15)
	end
end

CloseBtn.MouseButton1Click:Connect(closePanel)

Life.track(UIS.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed or Gui:GetAttribute("BindListening") then
		return
	end
	if input.KeyCode == CONFIG.ToggleKey then
		togglePanel()
	end
end))

------------------------------------------------------------
-- ПЕРЕТАСКИВАНИЕ (за шапку)
------------------------------------------------------------
do
	local dragging, dragStart, startPos

	Header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = Main.Position
			input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
				end
			end)
		end
	end)

	Life.track(UIS.InputChanged:Connect(function(input)
		if
			dragging
			and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch)
		then
			local delta = input.Position - dragStart
			Main.Position = UDim2.new(
				startPos.X.Scale,
				startPos.X.Offset + delta.X,
				startPos.Y.Scale,
				startPos.Y.Offset + delta.Y
			)
		end
	end))
end

------------------------------------------------------------
-- СОХРАНЕНИЕ НАСТРОЕК
------------------------------------------------------------
local HttpService = game:GetService("HttpService")

local Persist = {
	File = "Yokatta_" .. tostring(Players.LocalPlayer.UserId) .. ".json",
	AutoSave = true,
	RestoreSwitches = false, -- восстанавливать ли вкл/выкл функций при запуске
	Loading = false,
	List = {},
	Counter = {},
	SectionOf = {},
	LastJson = nil,
	-- эти переключатели НЕ восстанавливаются, пока не включено «Запоминать вкл/выкл»
	SwitchLabels = {},
	SwitchSections = { ["МНОЖИТЕЛИ"] = true, ["TROLL PACK: РЕЖИМЫ"] = true },
}
for _, n in ipairs({
	"M1 Speed", "Удалять выбранные кулдауны", "Tackle Power", "Magnet (коллайдер мяча)", "Lock-On",
	"Esp (подсветка + скиллы)", "Предикция мяча", "Метка LastVector3 (сфера)", "Свой FOV и зум",
	"Кошка над выбранными игроками",
	"Auto Dribble", "Auto M1 Tackle", "Auto Slide Tackle", "Auto Shot", "Auto ES / BHT",
	"Auto Defence Skills", "Auto Goal", "Auto Call Pass", "Auto Dive",
	"Anti-Flash",
	"Spin (крутиться)", "Эмоуты по кругу", "Своя анимация (по ID)", "Следовать за игроком",
	"Мяч крутится вокруг тебя", "Free Cam", "Spectate",
}) do
	Persist.SwitchLabels[n] = true
end

local function pageHolderOf(holder)
	local cur = holder
	while cur do
		if cur:IsA("ScrollingFrame") and cur.Name == "Holder" then
			return cur
		end
		cur = cur.Parent
	end
end

-- стабильный id: вкладка / секция / названия фолдаутов / секция группы / подпись (+#n при повторе)
function Persist.idFor(holder, label)
	local root = pageHolderOf(holder)
	local parts = { root and root.Parent and root.Parent.Name or "?" }
	if root then
		parts[#parts + 1] = Persist.SectionOf[root] or ""
	end
	local chain = {}
	local cur = holder
	while cur and cur ~= root do
		local name = cur:GetAttribute("PName")
		if not name and cur:IsA("Frame") and cur.Parent then
			for _, sib in ipairs(cur.Parent:GetChildren()) do
				if sib:IsA("TextButton") and sib.LayoutOrder == cur.LayoutOrder - 1 then
					local sTxt = sourceText(sib)
					name = sTxt:match("^%S+%s+(.+)$") -- «▸ Название» -> «Название»
					break
				end
			end
		end
		if name then
			table.insert(chain, 1, name)
		end
		cur = cur.Parent
	end
	for _, n in ipairs(chain) do
		parts[#parts + 1] = n
	end
	if holder ~= root then
		parts[#parts + 1] = Persist.SectionOf[holder] or ""
	end
	parts[#parts + 1] = label
	local base = table.concat(parts, "/")
	local n = (Persist.Counter[base] or 0) + 1
	Persist.Counter[base] = n
	return n > 1 and (base .. "#" .. n) or base
end

-- kind: "toggle" | "slider" | "choice" | "text" | "bind" | "data"
function Persist.addId(id, kind, get, set, label, section)
	table.insert(Persist.List, { id = id, kind = kind, get = get, set = set, label = label, section = section })
end

function Persist.add(holder, label, kind, get, set)
	Persist.addId(Persist.idFor(holder, label), kind, get, set, label, Persist.SectionOf[holder])
end

function Persist.snapshot()
	local values = {}
	for _, rec in ipairs(Persist.List) do
		local ok, v = pcall(rec.get)
		if ok then
			if rec.kind == "bind" then
				values[rec.id] = v and v.Name or false
			elseif v ~= nil then
				values[rec.id] = v
			end
		end
	end
	return { version = 1, meta = { restoreSwitches = Persist.RestoreSwitches }, values = values }
end

function Persist.save(force)
	if Persist.Loading or not writefile then
		return
	end
	if not force and not Persist.AutoSave then
		return
	end
	local ok, json = pcall(function()
		return HttpService:JSONEncode(Persist.snapshot())
	end)
	if not ok or (json == Persist.LastJson and not force) then
		return
	end
	Persist.LastJson = json
	pcall(writefile, Persist.File, json)
end

function Persist.load()
	if not (isfile and readfile) then
		return
	end
	local ok, data = pcall(function()
		if isfile(Persist.File) then
			return HttpService:JSONDecode(readfile(Persist.File))
		end
	end)
	if not ok or type(data) ~= "table" or type(data.values) ~= "table" then
		return
	end
	Persist.RestoreSwitches = type(data.meta) == "table" and data.meta.restoreSwitches == true
	Persist.Loading = true
	for _, rec in ipairs(Persist.List) do
		local v = data.values[rec.id]
		local skip = not Persist.RestoreSwitches
			and ((rec.kind == "toggle" and Persist.SwitchLabels[rec.label])
				or (rec.section and Persist.SwitchSections[rec.section]))
		if v ~= nil and not skip then
			pcall(function()
				if rec.kind == "bind" then
					local key = type(v) == "string" and Enum.KeyCode[v] or nil
					if rec.get() ~= key then
						rec.set(key)
					end
				elseif rec.kind == "data" then
					rec.set(v)
				elseif (rec.kind == "toggle" and type(v) == "boolean")
					or (rec.kind == "slider" and type(v) == "number")
					or (rec.kind == "text" and type(v) == "string")
					or rec.kind == "choice" then
					if rec.get() ~= v then
						rec.set(v)
					end
				end
			end)
		end
	end
	Persist.Loading = false
end

------------------------------------------------------------
-- КОМПОНЕНТЫ ДЛЯ ВКЛАДОК (Section / Note / Toggle / Choice / Slider / Button)
------------------------------------------------------------
local UI = {}

do
	local orderOf = {}

	local function nextOrder(holder)
		orderOf[holder] = (orderOf[holder] or 10) + 1
		return orderOf[holder]
	end

	local function card(holder, height)
		local f = create("Frame", {
			LayoutOrder = nextOrder(holder),
			Size = UDim2.new(1, 0, 0, height),
			BackgroundColor3 = C.Card,
			BorderSizePixel = 0,
		}, {
			corner(UDim.new(0, 10)),
			create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
		})
		f.Parent = holder
		return f
	end

	UI.Card = card

	local function clearPlaceholder(holder)
		local ph = holder:FindFirstChild("Placeholder")
		if ph then
			ph:Destroy()
		end
	end
	UI.ClearPlaceholder = clearPlaceholder

	function UI.Section(holder, text)
		Persist.SectionOf[holder] = text
		local l = create("TextLabel", {
			LayoutOrder = nextOrder(holder),
			Size = UDim2.new(1, 0, 0, 22),
			BackgroundTransparency = 1,
			Text = text,
			TextColor3 = C.TextMid,
			Font = Enum.Font.GothamBold,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
		})
		l.Parent = holder
		return l
	end

	function UI.Note(holder, text)
		local l = create("TextLabel", {
			LayoutOrder = nextOrder(holder),
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			Text = text,
			TextWrapped = true,
			TextColor3 = C.TextMid,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
		})
		l.Parent = holder
		return l
	end

	function UI.Toggle(holder, text, default, callback)
		local row = card(holder, 40)
		create("TextLabel", {
			Position = UDim2.fromOffset(14, 0),
			Size = UDim2.new(1, -80, 1, 0),
			BackgroundTransparency = 1,
			Text = text,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = row

		local track = create("TextButton", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -12, 0.5, 0),
			Size = UDim2.fromOffset(44, 22),
			BackgroundColor3 = C.TrackOff,
			Text = "",
			AutoButtonColor = false,
		}, { round() })
		track.Parent = row

		local knob = create("Frame", {
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 3, 0.5, 0),
			Size = UDim2.fromOffset(16, 16),
			BackgroundColor3 = Color3.new(1, 1, 1),
		}, { round() })
		knob.Parent = track

		local state = default and true or false
		local function render(animate)
			local pos = state and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 3, 0.5, 0)
			local col = state and C.AccentStrong or C.TrackOff
			if animate then
				tween(knob, { Position = pos }, 0.18)
				tween(track, { BackgroundColor3 = col }, 0.18)
			else
				knob.Position = pos
				track.BackgroundColor3 = col
			end
		end
		render(false)

		track.MouseButton1Click:Connect(function()
			state = not state
			render(true)
			if callback then
				callback(state)
			end
		end)

		local obj = {}
		function obj.Set(v, silent)
			state = v and true or false
			render(true)
			if not silent and callback then
				callback(state)
			end
		end
		function obj.Get()
			return state
		end
        		Persist.add(holder, text, "toggle", obj.Get, function(v) obj.Set(v) end)
		return obj
	end

	-- options = { {значение, "Подпись"}, ... }
	function UI.Choice(holder, text, options, default, callback)
		local row = card(holder, 44)
		local boxW = #options * 88 - 4
		create("TextLabel", {
			Position = UDim2.fromOffset(14, 0),
			Size = UDim2.new(1, -(boxW + 30), 1, 0),
			BackgroundTransparency = 1,
			Text = text,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = row

		local box = create("Frame", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -10, 0.5, 0),
			Size = UDim2.fromOffset(boxW, 28),
			BackgroundTransparency = 1,
		}, {
			create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal,
				Padding = UDim.new(0, 4),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		})
		box.Parent = row

		local current = default
		local buttons = {}
		local function render()
			for value, btn in pairs(buttons) do
				local on = value == current
				tween(btn, {
					BackgroundColor3 = on and C.AccentStrong or C.Sidebar,
					TextColor3 = on and Color3.new(1, 1, 1) or C.TextMid,
				}, 0.15)
			end
		end

		for i, opt in ipairs(options) do
			local btn = create("TextButton", {
				LayoutOrder = i,
				Size = UDim2.fromOffset(84, 28),
				BackgroundColor3 = C.Sidebar,
				Text = opt[2],
				TextColor3 = C.TextMid,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = box
			buttons[opt[1]] = btn
			btn.MouseButton1Click:Connect(function()
				if current == opt[1] then
					return
				end
				current = opt[1]
				render()
				if callback then
					callback(current)
				end
			end)
		end
		render()

		local obj = {}
		function obj.Set(v, silent)
			current = v
			render()
			if not silent and callback then
				callback(current)
			end
		end
		function obj.Get()
			return current
		end
        		Persist.add(holder, text, "choice", obj.Get, function(v) obj.Set(v) end)
		return obj
	end

	-- слайдер + поле для точного числа (в поле можно ввести значение выше максимума слайдера)
	function UI.Slider(holder, text, min, max, default, decimals, callback)
		local row = card(holder, 62)
		create("TextLabel", {
			Position = UDim2.fromOffset(14, 6),
			Size = UDim2.new(1, -110, 0, 24),
			BackgroundTransparency = 1,
			Text = text,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = row

		local box = create("TextBox", {
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -12, 0, 6),
			Size = UDim2.fromOffset(72, 24),
			BackgroundColor3 = C.Sidebar,
			Text = "",
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			ClearTextOnFocus = false,
		}, { corner(UDim.new(0, 7)) })
		box.Parent = row

		local track = create("Frame", {
			Position = UDim2.new(0, 14, 0, 45),
			Size = UDim2.new(1, -28, 0, 6),
			BackgroundColor3 = C.TrackOff,
		}, { round() })
		track.Parent = row

		local fill = create("Frame", {
			Size = UDim2.fromScale(0, 1),
			BackgroundColor3 = C.AccentStrong,
		}, { round() })
		fill.Parent = track

		local knob = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0, 0.5),
			Size = UDim2.fromOffset(16, 16),
			BackgroundColor3 = Color3.new(1, 1, 1),
			ZIndex = 2,
		}, { round(), stroke(2, C.AccentStrong) })
		knob.Parent = track

		local hit = create("TextButton", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.new(1, 16, 0, 28),
			BackgroundTransparency = 1,
			Text = "",
			ZIndex = 3,
		})
		hit.Parent = track

		local mult = 10 ^ (decimals or 2)
		local function roundv(v)
			return math.floor(v * mult + 0.5) / mult
		end

		local value = roundv(default)
		local function render()
			local a = math.clamp((value - min) / (max - min), 0, 1)
			fill.Size = UDim2.fromScale(a, 1)
			knob.Position = UDim2.fromScale(a, 0.5)
			box.Text = tostring(roundv(value))
		end
		render()

		local function set(v, silent)
			value = roundv(v)
			render()
			if not silent and callback then
				callback(value)
			end
		end

		local dragging = false
		local function fromInput(input)
			local a = math.clamp((input.Position.X - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
			set(min + (max - min) * a)
		end

		hit.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = true
				fromInput(input)
			end
		end)
		Life.track(UIS.InputChanged:Connect(function(input)
			if
				dragging
				and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch)
			then
				fromInput(input)
			end
		end))
		Life.track(UIS.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = false
			end
		end))

		box.FocusLost:Connect(function()
			local n = tonumber(box.Text)
			if n then
				set(math.max(min, n))
			else
				render()
			end
		end)

		local obj = {}
		function obj.Set(v, silent)
			set(v, silent)
		end
		function obj.Get()
			return value
		end
        		Persist.add(holder, text, "slider", obj.Get, function(v) obj.Set(v) end)
		return obj
	end

	-- группа: контейнер, в который можно добавлять строки позже (порядок сохраняется)
	function UI.Group(holder)
		local g = create("Frame", {
			LayoutOrder = nextOrder(holder),
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
		}, {
			create("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }),
		})
		g.Parent = holder
		return g
	end

	-- поле ввода текста. callback(text, enterPressed): если вернёт true — поле очищается
	function UI.TextInput(holder, text, default, placeholder, callback)
		local row = card(holder, 44)
		create("TextLabel", {
			Position = UDim2.fromOffset(14, 0),
			Size = UDim2.new(1, -190, 1, 0),
			BackgroundTransparency = 1,
			Text = text,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = row

		local box = create("TextBox", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -10, 0.5, 0),
			Size = UDim2.fromOffset(160, 28),
			BackgroundColor3 = C.Sidebar,
			Text = default or "",
			PlaceholderText = placeholder or "",
			PlaceholderColor3 = C.TextMid,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			ClearTextOnFocus = false,
		}, { corner(UDim.new(0, 8)) })
		box.Parent = row

		box.FocusLost:Connect(function(enterPressed)
			if callback and callback(box.Text, enterPressed) == true then
				box.Text = ""
			end
		end)

		local obj = {}
		function obj.Set(v, silent)
			box.Text = v
			if not silent and callback then
				callback(box.Text, false)
			end
		end
		function obj.Get()
			return box.Text
		end
		Persist.add(holder, text, "text", obj.Get, function(v) obj.Set(v) end)
		return obj
	end

	function UI.Button(holder, text, callback)
		local b = create("TextButton", {
			LayoutOrder = nextOrder(holder),
			Size = UDim2.new(1, 0, 0, 36),
			BackgroundColor3 = C.Accent,
			Text = text,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			AutoButtonColor = false,
		}, { corner(UDim.new(0, 10)) })
		b.Parent = holder
		b.MouseEnter:Connect(function()
			tween(b, { BackgroundColor3 = C.AccentStrong }, 0.15)
		end)
		b.MouseLeave:Connect(function()
			tween(b, { BackgroundColor3 = C.Accent }, 0.15)
		end)
		b.MouseButton1Click:Connect(function()
			if callback then
				callback()
			end
		end)
		return b
	end
    	-- строка выбора клавиши: get() -> KeyCode|nil, set(KeyCode|nil). opts.noClear = нельзя очистить
	local bindListening
	Life.track(UIS.InputBegan:Connect(function(input)
		local l = bindListening
		if not l or input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		bindListening = nil
		local key = input.KeyCode
		if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
			if not l.noClear then
				l.set(nil)
			end
		elseif key ~= Enum.KeyCode.Unknown then
			l.set(key)
		end
		l.render()
		task.delay(0.1, function()
			if not bindListening then
				Gui:SetAttribute("BindListening", nil)
			end
		end)
	end))

	function UI.BindRow(holder, text, get, set, opts)
		opts = opts or {}
		local row = card(holder, 40)
		create("TextLabel", {
			Position = UDim2.fromOffset(14, 0),
			Size = UDim2.new(1, -140, 1, 0),
			BackgroundTransparency = 1,
			Text = text,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = row

		local btn = create("TextButton", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -10, 0.5, 0),
			Size = UDim2.fromOffset(110, 28),
			BackgroundColor3 = C.Sidebar,
			Text = "",
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamBold,
			TextSize = 12,
			AutoButtonColor = false,
		}, { corner(UDim.new(0, 8)) })
		btn.Parent = row

		local function render()
			local k = get()
			btn.Text = k and k.Name or "—"
		end
		render()

		btn.MouseButton1Click:Connect(function()
			if bindListening then
				bindListening.render()
			end
			bindListening = { set = set, render = render, noClear = opts.noClear }
			Gui:SetAttribute("BindListening", true)
			btn.Text = "Нажми клавишу…"
		end)

		Persist.add(holder, text, "bind", get, function(k)
			set(k)
			render()
		end)
		return render
	end
end

------------------------------------------------------------
-- LAG GHOST (ядро; включён всегда, без GUI)
--   режим "server"  - где тебя видит сервер (задержка = пинг/2)
--   режим "players" - где тебя видят другие игроки (пинг + интерполяция на их стороне)
-- Настройки — во вкладке Settings. Для других скриптов: shared.LagGhost.CFrame
------------------------------------------------------------
local LagGhost = {}

do
	local LocalPlayer = Players.LocalPlayer
	local StatsService = game:GetService("Stats")

	local GHOST_NAME = "lagghost"
	local GHOST_TRANSPARENCY = 0.5
	local GHOST_COLOR = Color3.fromRGB(80, 170, 255)
	local GHOST_MATERIAL = Enum.Material.ForceField

	-- "none" | "movement" | "character"
	local ROTATION_MODE = "character"

	-- пинг
	local PING_SOURCE = "auto" -- "auto" | "data" | "network"
	local PING_FALLBACK = 0.12
	local PING_MEDIAN = 7
	local PING_SMOOTH = 0.15
	local PING_MIN, PING_MAX = 0.0, 1.0

	-- ручные поправки (сек)
	local SERVER_OFFSET = 0
	local PLAYERS_OFFSET = 0

	-- состояние (меняется из Settings)
	local mode = "players" -- по умолчанию: как видят игроки
	local visible = false -- по умолчанию: невидим
	local interp = 0.1 -- задержка интерполяции чужих персонажей

	local character = LocalPlayer.Character
	local ghost = nil
	local ghostParts = {}
	local ghostRoot = nil
	local ghostOffsets, ghostMove = {}, {} -- смещения частей от корня (для видимого призрака)
	local lastPos = nil
	local lastYaw = 0
	local lastTarget = 0

	local function fireChange()
		if LagGhost.OnChange then
			LagGhost.OnChange()
		end
	end

	---------------------------------------------------------------------
	-- пинг
	---------------------------------------------------------------------
	local pingSec = PING_FALLBACK
	local pingReady = false
	local window = {}
	local lastDelay = 0
	local pingAt = 0

	local function readData()
		local ok, ms = pcall(function()
			return Life.dataPing()
		end)
		if ok and type(ms) == "number" and ms > 0 then
			return ms / 1000
		end
		return nil
	end

	local function readNetwork()
		local ok, s = pcall(function()
			return LocalPlayer:GetNetworkPing()
		end)
		if ok and type(s) == "number" and s > 0 then
			return s * 2
		end
		return nil
	end

	local function sampleRTT()
		if PING_SOURCE == "network" then
			return readNetwork() or readData()
		end
		return readData() or readNetwork()
	end

	local function median(list)
		local copy = table.clone(list)
		table.sort(copy)
		return copy[math.ceil(#copy / 2)]
	end

	local function updatePing()
		local s = sampleRTT()
		if not s then
			return
		end
		s = math.clamp(s, PING_MIN, PING_MAX)

		window[#window + 1] = s
		if #window > PING_MEDIAN then
			table.remove(window, 1)
		end

		local m = median(window)
		if not pingReady then
			pingSec = m
			pingReady = true
		else
			pingSec = pingSec + (m - pingSec) * PING_SMOOTH
		end
	end

	local function currentDelay()
		local d
		if mode == "server" then
			d = pingSec * 0.5 + SERVER_OFFSET
		else
			d = pingSec + interp + PLAYERS_OFFSET
		end
		return math.max(0, d)
	end

	---------------------------------------------------------------------
	-- история позиций
	---------------------------------------------------------------------
	local history = {}
	local first, last = 1, 0
	local KEEP = 2.5 -- сек истории (с запасом на макс. пинг + интерполяцию)

	local function clearHistory()
		history = {}
		first, last = 1, 0
	end

	local function record(t, cf)
		last += 1
		history[last] = { t = t, cf = cf }

		while first < last and history[first + 1].t < t - KEEP do
			history[first] = nil
			first += 1
		end

		if first > 512 then
			local fresh = {}
			for i = first, last do
				fresh[#fresh + 1] = history[i]
			end
			history = fresh
			first, last = 1, #fresh
		end
	end

	local function sampleHistory(target)
		if last < first then
			return nil
		end
		if target >= history[last].t then
			return history[last].cf
		end
		if target <= history[first].t then
			return history[first].cf
		end

		for i = last - 1, first, -1 do
			local a = history[i]
			if a.t <= target then
				local b = history[i + 1]
				local span = b.t - a.t
				if span <= 1e-6 then
					return b.cf
				end
				return a.cf:Lerp(b.cf, (target - a.t) / span)
			end
		end
		return history[first].cf
	end

	---------------------------------------------------------------------
	-- призрак
	---------------------------------------------------------------------
	local function getGhostCFrame(cf)
		local pos = cf.Position

		if ROTATION_MODE == "character" then
			local look = cf.LookVector
			if Vector3.new(look.X, 0, look.Z).Magnitude > 0.05 then
				lastYaw = math.atan2(-look.X, -look.Z)
			end
		elseif ROTATION_MODE == "movement" then
			if lastPos then
				local delta = Vector3.new(pos.X - lastPos.X, 0, pos.Z - lastPos.Z)
				if delta.Magnitude > 0.05 then
					lastYaw = math.atan2(-delta.X, -delta.Z)
				end
			end
		else
			lastYaw = 0
		end

		lastPos = pos
		return CFrame.new(pos) * CFrame.Angles(0, lastYaw, 0)
	end

	local function setNeutralPose(model)
		local root = model.PrimaryPart or model:FindFirstChild("HumanoidRootPart")
		if not root then
			return
		end

		local joints = {}
		for _, inst in ipairs(model:GetDescendants()) do
			if inst:IsA("JointInstance") and inst.Part0 and inst.Part1 then
				if inst:IsA("Motor6D") then
					inst.Transform = CFrame.new()
				end
				joints[inst.Part0] = joints[inst.Part0] or {}
				table.insert(joints[inst.Part0], inst)
			end
		end

		local visited = { [root] = true }
		local function build(part0)
			for _, joint in ipairs(joints[part0] or {}) do
				local part1 = joint.Part1
				if not visited[part1] then
					visited[part1] = true
					part1.CFrame = part0.CFrame * joint.C0 * joint.C1:Inverse()
					build(part1)
				end
			end
		end
		build(root)
	end

	local function applyVisibility()
		for _, part in ipairs(ghostParts) do
			if part.Parent then
				part.Transparency = visible and GHOST_TRANSPARENCY or 1
			end
		end
	end

	local JUNK = {
		"Script", "LocalScript", "ModuleScript", "Animator", "Humanoid",
		"BillboardGui", "SurfaceGui", "ParticleEmitter", "Trail", "Beam",
		"PointLight", "SpotLight", "SurfaceLight", "Sound", "Decal", "Texture",
		"Fire", "Smoke", "Sparkles", "ForceField", "Highlight",
		"Shirt", "Pants", "ShirtGraphic", "BodyColors", "CharacterMesh",
	}

	local function createGhost()
		if ghost then
			ghost:Destroy()
			ghost = nil
		end
		ghostParts = {}

		if not character then
			return
		end

		local oldArchivable = character.Archivable
		character.Archivable = true
		local clone = character:Clone()
		character.Archivable = oldArchivable
		if not clone then
			return
		end

		clone.Name = GHOST_NAME

		for _, inst in ipairs(clone:GetDescendants()) do
			for _, className in ipairs(JUNK) do
				if inst:IsA(className) then
					inst:Destroy()
					break
				end
			end
		end

		for _, inst in ipairs(clone:GetDescendants()) do
			if inst:IsA("BasePart") then
				inst.Anchored = true
				inst.CanCollide = false
				inst.CanTouch = false
				inst.CanQuery = false
				inst.CastShadow = false
				if inst.Name == "HumanoidRootPart" then
					inst.Transparency = 1
				else
					inst.Color = GHOST_COLOR
					inst.Material = GHOST_MATERIAL
					if inst:IsA("MeshPart") then
						inst.TextureID = ""
					end
					table.insert(ghostParts, inst)
				end
			elseif inst:IsA("SpecialMesh") then
				inst.TextureId = ""
			end
		end

		local root = clone:FindFirstChild("HumanoidRootPart")
		if not root then
			clone:Destroy()
			return
		end
		clone.PrimaryPart = root

		setNeutralPose(clone)
		applyVisibility()

		ghostRoot = root
		ghostMove, ghostOffsets = {}, {}
		for _, inst in ipairs(clone:GetDescendants()) do
			if inst:IsA("BasePart") and inst ~= root then
				ghostMove[#ghostMove + 1] = inst
				ghostOffsets[#ghostOffsets + 1] = root.CFrame:ToObjectSpace(inst.CFrame)
			end
		end

		clone.Parent = workspace
		ghost = clone
	end

	if character then
		createGhost()
	end

	---------------------------------------------------------------------
	-- запись и обновление
	---------------------------------------------------------------------
	Life.track(RunService.Heartbeat:Connect(function()
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root then
			record(os.clock(), root.CFrame)
		end
	end))

	local pub = {} -- shared.LagGhost (одна и та же таблица, поля обновляются)
	shared.LagGhost = pub

	Life.track(RunService.RenderStepped:Connect(function()
		local now = os.clock()
		if now - pingAt >= 0.05 then
			pingAt = now
			updatePing()
		end

		if not ghost or not ghostRoot or not ghostRoot.Parent then
			return
		end

		local delay = currentDelay()
		lastDelay = delay
		local target = math.max(now - delay, lastTarget)
		lastTarget = target

		local cf = sampleHistory(target)
		if not cf then
			return
		end

		local ghostCF = getGhostCFrame(cf)
		-- скриптам нужен только корень; остальные 20-60 деталей двигаем, лишь когда призрака видно
		ghostRoot.CFrame = ghostCF
		if visible then
			for i, part in ipairs(ghostMove) do
				part.CFrame = ghostCF * ghostOffsets[i]
			end
		end

		pub.Mode = mode
		pub.Delay = delay
		pub.Ping = pingSec
		pub.CFrame = ghostCF
	end))

	Life.track(LocalPlayer.CharacterAdded:Connect(function(newChar)
		character = newChar
		clearHistory()
		lastTarget = 0
		lastPos = nil
		lastYaw = 0
		task.spawn(function()
			newChar:WaitForChild("HumanoidRootPart", 10)
			if character == newChar then
				createGhost()
			end
		end)
	end))

	-- горячие клавиши (необязательные, см. CONFIG)
	Life.track(UIS.InputBegan:Connect(function(input, gp)
		if gp then
			return
		end
		if CONFIG.LagGhostVisibleKey and input.KeyCode == CONFIG.LagGhostVisibleKey then
			LagGhost.SetVisible(not visible)
		end
	end))

	---------------------------------------------------------------------
	-- API для вкладки Settings
	---------------------------------------------------------------------
	function LagGhost.SetMode(m)
		if m ~= "server" and m ~= "players" then
			return
		end
		mode = m
		lastTarget = 0
		fireChange()
	end
	function LagGhost.GetMode()
		return mode
	end

	function LagGhost.SetVisible(v)
		visible = v and true or false
		applyVisibility()
		fireChange()
	end
	function LagGhost.GetVisible()
		return visible
	end

	function LagGhost.SetInterp(v)
		interp = math.clamp(v, 0, 1)
		lastTarget = 0
		fireChange()
	end
	function LagGhost.GetInterp()
		return interp
	end

	-- возвращает: пинг (сек), текущая задержка призрака (сек)
	function LagGhost.GetInfo()
		return pingSec, lastDelay
	end
end

local StatsAPI = { values = {}, touched = {} } -- общее состояние Stats (используют другие вкладки)

------------------------------------------------------------
-- ВКЛАДКА STATS
------------------------------------------------------------
do
	local LocalPlayer = Players.LocalPlayer
	local h = Holders.Stats

	if h then
		UI.ClearPlaceholder(h)

		local STATS = {
			{ key = "SpeedMultiplier", label = "Speed", max = 10 },
			{ key = "JumpMultiplier", label = "Jump", max = 10 },
			{ key = "FlowMultiplier", label = "Flow", max = 100 },
			{ key = "PowerMultiplier", label = "Power", max = 50 },
		}

		local function setPlayerInfoValue(valueName, newValue)
			local char = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
			local folder = char:WaitForChild("PlayerInfo", 5)
			if not folder then
				warn("PlayerInfo not found")
				return
			end

			local value = folder:FindFirstChild(valueName)
			if value then
				value.Value = newValue
			else
				warn("Value not found:", valueName)
			end
		end

		local values = StatsAPI.values
		local touched = StatsAPI.touched -- что менял пользователь (только это применяем заново после респауна)
		local sliders = {}

		UI.Section(h, "МНОЖИТЕЛИ")

		for _, st in ipairs(STATS) do
			values[st.key] = 1
			sliders[st.key] = UI.Slider(h, st.label, 0, st.max, 1, 2, function(v)
				values[st.key] = v
				touched[st.key] = true
				task.spawn(setPlayerInfoValue, st.key, v)
			end)
		end

		UI.Button(h, "Сбросить всё на 1", function()
			for _, st in ipairs(STATS) do
				sliders[st.key].Set(1, true)
				values[st.key] = 1
				touched[st.key] = true
				task.spawn(setPlayerInfoValue, st.key, 1)
			end
		end)

		UI.Note(
			h,
			"Значение применяется сразу при изменении. Точное число можно ввести в поле справа (можно больше максимума слайдера). После респауна заново применяются только те значения, которые ты менял."
		)

		Life.track(LocalPlayer.CharacterAdded:Connect(function()
			for key in pairs(touched) do
				task.spawn(setPlayerInfoValue, key, values[key])
			end
		end))
	end
end

------------------------------------------------------------
-- ВНЕШНИЙ ВИД: ТЕМЫ, РАЗМЕР, ЯЗЫКИ, CREDITS
------------------------------------------------------------
local Look = { Theme = "pink", Lang = "ru" }
do
	local function rgb(r, g, b)
		return Color3.fromRGB(r, g, b)
	end

	--------------------------------------------------------
	-- ТЕМЫ
	--------------------------------------------------------
	local THEME_ORDER = { "pink", "black", "yellow", "red", "white", "gray", "purple" }
	local KEYS = { "Bg", "Sidebar", "Header", "HeaderLine", "Accent", "AccentStrong", "TextDark", "TextMid", "Card", "TrackOff", "Off", "Close", "Dot" }
	local THEMES = {
		pink = { name = "Розовая", swatch = rgb(234, 150, 185),
			Bg = rgb(255, 241, 246), Sidebar = rgb(255, 228, 238), Header = rgb(250, 204, 224), HeaderLine = rgb(221, 132, 174),
			Accent = rgb(234, 150, 185), AccentStrong = rgb(200, 103, 159), TextDark = rgb(105, 32, 102), TextMid = rgb(173, 74, 141),
			Card = rgb(255, 250, 252), TrackOff = rgb(232, 205, 220), Off = rgb(205, 170, 190), Close = rgb(226, 90, 130), Dot = rgb(226, 60, 120) },
		black = { name = "Чёрная", swatch = rgb(28, 28, 34),
			Bg = rgb(18, 18, 22), Sidebar = rgb(27, 27, 33), Header = rgb(36, 36, 44), HeaderLine = rgb(92, 92, 112),
			Accent = rgb(66, 66, 84), AccentStrong = rgb(112, 112, 156), TextDark = rgb(238, 238, 244), TextMid = rgb(158, 158, 176),
			Card = rgb(34, 34, 41), TrackOff = rgb(58, 58, 70), Off = rgb(88, 88, 100), Close = rgb(170, 60, 75), Dot = rgb(255, 90, 130) },
		yellow = { name = "Жёлтая", swatch = rgb(244, 201, 60),
			Bg = rgb(255, 250, 224), Sidebar = rgb(255, 242, 186), Header = rgb(252, 226, 120), HeaderLine = rgb(204, 160, 24),
			Accent = rgb(244, 201, 60), AccentStrong = rgb(186, 132, 0), TextDark = rgb(74, 54, 0), TextMid = rgb(135, 100, 10),
			Card = rgb(255, 254, 244), TrackOff = rgb(236, 224, 176), Off = rgb(204, 190, 140), Close = rgb(214, 120, 20), Dot = rgb(230, 90, 20) },
		red = { name = "Красная", swatch = rgb(214, 50, 50),
			Bg = rgb(255, 238, 238), Sidebar = rgb(255, 222, 222), Header = rgb(246, 176, 176), HeaderLine = rgb(204, 62, 62),
			Accent = rgb(236, 112, 112), AccentStrong = rgb(186, 32, 32), TextDark = rgb(96, 14, 14), TextMid = rgb(166, 48, 48),
			Card = rgb(255, 250, 250), TrackOff = rgb(240, 208, 208), Off = rgb(205, 165, 165), Close = rgb(150, 20, 20), Dot = rgb(255, 50, 50) },
		white = { name = "Белая", swatch = rgb(250, 250, 252),
			Bg = rgb(255, 255, 255), Sidebar = rgb(242, 244, 248), Header = rgb(230, 233, 240), HeaderLine = rgb(186, 192, 208),
			Accent = rgb(200, 206, 224), AccentStrong = rgb(78, 90, 128), TextDark = rgb(28, 30, 40), TextMid = rgb(98, 104, 124),
			Card = rgb(250, 251, 253), TrackOff = rgb(214, 218, 228), Off = rgb(176, 182, 196), Close = rgb(220, 80, 90), Dot = rgb(230, 60, 80) },
		gray = { name = "Серая", swatch = rgb(140, 144, 152),
			Bg = rgb(222, 223, 227), Sidebar = rgb(204, 206, 212), Header = rgb(184, 187, 195), HeaderLine = rgb(118, 122, 134),
			Accent = rgb(150, 154, 166), AccentStrong = rgb(82, 86, 100), TextDark = rgb(32, 34, 42), TextMid = rgb(76, 80, 94),
			Card = rgb(236, 237, 240), TrackOff = rgb(176, 179, 188), Off = rgb(150, 153, 162), Close = rgb(176, 70, 80), Dot = rgb(214, 60, 80) },
		purple = { name = "Пурпурная", swatch = rgb(145, 90, 215),
			Bg = rgb(244, 236, 255), Sidebar = rgb(231, 217, 252), Header = rgb(206, 182, 246), HeaderLine = rgb(130, 86, 202),
			Accent = rgb(170, 130, 232), AccentStrong = rgb(118, 68, 190), TextDark = rgb(48, 20, 92), TextMid = rgb(104, 64, 166),
			Card = rgb(251, 247, 255), TrackOff = rgb(218, 205, 240), Off = rgb(184, 168, 210), Close = rgb(190, 70, 150), Dot = rgb(220, 60, 170) },
	}

	local PROPS = {
		Frame = { "BackgroundColor3" },
		CanvasGroup = { "BackgroundColor3" },
		TextLabel = { "BackgroundColor3", "TextColor3" },
		TextButton = { "BackgroundColor3", "TextColor3" },
		TextBox = { "BackgroundColor3", "TextColor3", "PlaceholderColor3" },
		ScrollingFrame = { "BackgroundColor3", "ScrollBarImageColor3" },
		ImageLabel = { "BackgroundColor3", "ImageColor3" },
		ImageButton = { "BackgroundColor3", "ImageColor3" },
		UIStroke = { "Color" },
	}
	-- эти объекты не перекрашиваются (кошка, меч, образцы цветов тем)
	local SKIP = { Cat = true, Sword = true, Swatch = true }

	local function ckey(c)
		return math.floor(c.R * 255 + 0.5) * 65536 + math.floor(c.G * 255 + 0.5) * 256 + math.floor(c.B * 255 + 0.5)
	end

	local function skipped(inst, root)
		local p = inst
		while p and p ~= root do
			if SKIP[p.Name] then
				return true
			end
			p = p.Parent
		end
		return false
	end

	local function recolor(root, map)
		for _, inst in ipairs(root:GetDescendants()) do
			local props = PROPS[inst.ClassName]
			if props and not skipped(inst, root) then
				for _, p in ipairs(props) do
					local nv = map[ckey(inst[p])]
					if nv then
						inst[p] = nv
					end
				end
			end
		end
	end

	function Look.SetTheme(code)
		local t = THEMES[code]
		if not t or code == Look.Theme then
			return
		end
		local map = {}
		for _, k in ipairs(KEYS) do
			local o, n = C[k], t[k]
			if o ~= n then
				local key = ckey(o)
				if map[key] == nil then
					map[key] = n
				end
			end
		end
		for _, k in ipairs(KEYS) do
			C[k] = t[k]
		end
		C.Outline = t.TextDark
		Look.Theme = code
		recolor(Gui, map)
		recolor(CursorGui, map)
		if Look.OnTheme then
			Look.OnTheme()
		end
	end

	--------------------------------------------------------
	-- ПЕРЕВОДЫ (порядок колонок: en zh ja ko es fr de pt it; ru — оригинал)
	--------------------------------------------------------
	local CODES = { "ru", "en", "zh", "ja", "ko", "es", "fr", "de", "pt", "it" }
	local DICT, PFX, PAT = {}, {}, {}
	for _, c in ipairs(CODES) do
		DICT[c] = {}
	end

	-- R: ключ = русский оригинал, дальше 9 переводов
	local function R(key, ...)
		local v = { ... }
		DICT.ru[key] = key
		for i = 1, 9 do
			DICT[CODES[i + 1]][key] = v[i]
		end
	end
	-- E: ключ любой (напр. английский), дальше 10 значений, включая русский
	local function E(key, ...)
		local v = { ... }
		for i = 1, 10 do
			DICT[CODES[i]][key] = v[i]
		end
	end
	-- P: префикс (текст, к которому в коде дописывают имя)
	local function P(key, ...)
		local v = { ... }
		local e = { key = key, ru = key }
		for i = 1, 9 do
			e[CODES[i + 1]] = v[i]
		end
		PFX[#PFX + 1] = e
	end
	-- T: шаблон (Lua-pattern), перевод — строка для string.format
	local function T(pat, ...)
		local v = { ... }
		local e = { pat = pat }
		for i = 1, 9 do
			e[CODES[i + 1]] = v[i]
		end
		PAT[#PAT + 1] = e
	end

	-- вкладки
	E("Stats", "Статистика", "Stats", "统计", "統計", "통계", "Estadísticas", "Statistiques", "Statistiken", "Estatísticas", "Statistiche")
	E("Utilities", "Утилиты", "Utilities", "工具", "ユーティリティ", "유틸리티", "Utilidades", "Utilitaires", "Werkzeuge", "Utilitários", "Utilità")
	E("AutoUse", "Авто-действия", "Auto Use", "自动使用", "オート使用", "자동 사용", "Uso automático", "Utilisation auto", "Auto-Nutzung", "Uso automático", "Uso automatico")
	E("Troll", "Тролль", "Troll", "恶搞", "いたずら", "장난", "Bromas", "Farces", "Scherz", "Zoeira", "Scherzi")
	E("Custom", "Свои", "Custom", "自定义", "カスタム", "커스텀", "Personalizado", "Personnalisé", "Benutzerdef.", "Personalizado", "Personalizzato")
	E("Settings", "Настройки", "Settings", "设置", "設定", "설정", "Ajustes", "Paramètres", "Einstellungen", "Configurações", "Impostazioni")

	-- префиксы и шаблоны
	P("Вкладка ", "Tab ", "标签 ", "タブ ", "탭 ", "Pestaña ", "Onglet ", "Tab ", "Aba ", "Scheda ")
	P("Клавиша ", "Key ", "按键 ", "キー ", "키 ", "Tecla ", "Touche ", "Taste ", "Tecla ", "Tasto ")
	P("Цель: ", "Target: ", "目标：", "ターゲット: ", "대상: ", "Objetivo: ", "Cible : ", "Ziel: ", "Alvo: ", "Bersaglio: ")
	P("Режим: ", "Mode: ", "模式：", "モード: ", "모드: ", "Modo: ", "Mode : ", "Modus: ", "Modo: ", "Modalità: ")
	P("Файл: ", "File: ", "文件：", "ファイル: ", "파일: ", "Archivo: ", "Fichier : ", "Datei: ", "Arquivo: ", "File: ")
	T("^Пинг: (%d+) мс | задержка призрака: (%d+) мс$", "Ping: %s ms | ghost delay: %s ms", "延迟：%s 毫秒 | 幽灵延迟：%s 毫秒", "Ping: %s ms | ゴースト遅延: %s ms", "핑: %s ms | 고스트 지연: %s ms", "Ping: %s ms | retraso del fantasma: %s ms", "Ping : %s ms | délai du fantôme : %s ms", "Ping: %s ms | Geisterverzögerung: %s ms", "Ping: %s ms | atraso do fantasma: %s ms", "Ping: %s ms | ritardo del fantasma: %s ms")
	T("^(.+) — вернуть камеру$", "%s — return camera", "%s — 恢复相机", "%s — カメラに戻す", "%s — 카메라 복귀", "%s — devolver cámara", "%s — rendre la caméra", "%s — Kamera zurückgeben", "%s — devolver câmera", "%s — restituisci telecamera")
	T("^(.+) — включить курсор$", "%s — enable cursor", "%s — 启用光标", "%s — カーソルを有効化", "%s — 커서 켜기", "%s — activar cursor", "%s — activer le curseur", "%s — Cursor aktivieren", "%s — ativar cursor", "%s — attiva cursore")

	-- Settings
	R("LAG GHOST (работает всегда)", "LAG GHOST (always on)", "LAG GHOST（始终运行）", "LAG GHOST（常時動作）", "LAG GHOST (항상 작동)", "LAG GHOST (siempre activo)", "LAG GHOST (toujours actif)", "LAG GHOST (immer aktiv)", "LAG GHOST (sempre ativo)", "LAG GHOST (sempre attivo)")
	R("Режим призрака", "Ghost mode", "幽灵模式", "ゴーストモード", "고스트 모드", "Modo fantasma", "Mode fantôme", "Geistermodus", "Modo fantasma", "Modalità fantasma")
	R("Игроки", "Players", "玩家", "プレイヤー", "플레이어", "Jugadores", "Joueurs", "Spieler", "Jogadores", "Giocatori")
	R("Сервер", "Server", "服务器", "サーバー", "서버", "Servidor", "Serveur", "Server", "Servidor", "Server")
	R("Показывать призрака", "Show ghost", "显示幽灵", "ゴーストを表示", "고스트 표시", "Mostrar fantasma", "Afficher le fantôme", "Geist anzeigen", "Mostrar fantasma", "Mostra fantasma")
	R("Интерполяция игроков (сек)", "Player interpolation (sec)", "玩家插值（秒）", "プレイヤー補間（秒）", "플레이어 보간 (초)", "Interpolación de jugadores (s)", "Interpolation des joueurs (s)", "Spieler-Interpolation (Sek.)", "Interpolação de jogadores (s)", "Interpolazione giocatori (s)")
	R("ВКЛАДКИ", "TABS", "标签页", "タブ", "탭", "PESTAÑAS", "ONGLETS", "TABS", "ABAS", "SCHEDE")
	R("Отключённая вкладка только скрывается. Включённые в ней функции продолжают работать.", "A disabled tab is only hidden. Functions enabled in it keep working.", "停用的标签页仅被隐藏，其中已开启的功能仍会继续运行。", "無効にしたタブは非表示になるだけです。その中で有効な機能は動作し続けます。", "비활성화한 탭은 숨겨질 뿐이며, 그 안에서 켜 둔 기능은 계속 작동합니다.", "Una pestaña desactivada solo se oculta. Las funciones activadas en ella siguen funcionando.", "Un onglet désactivé est seulement masqué. Les fonctions qui y sont activées continuent de fonctionner.", "Ein deaktivierter Tab wird nur ausgeblendet. Darin aktivierte Funktionen laufen weiter.", "Uma aba desativada apenas fica oculta. As funções ativadas nela continuam funcionando.", "Una scheda disattivata viene solo nascosta. Le funzioni attivate al suo interno continuano a funzionare.")
	R("КЛАВИШИ ПАНЕЛИ", "PANEL KEYS", "面板按键", "パネルのキー", "패널 키", "TECLAS DEL PANEL", "TOUCHES DU PANNEAU", "PANEL-TASTEN", "TECLAS DO PAINEL", "TASTI DEL PANNELLO")
	R("Открыть / закрыть панель", "Open / close panel", "打开 / 关闭面板", "パネルを開く / 閉じる", "패널 열기 / 닫기", "Abrir / cerrar panel", "Ouvrir / fermer le panneau", "Panel öffnen / schließen", "Abrir / fechar painel", "Apri / chiudi pannello")
	R("Курсор / камера (пока панель открыта)", "Cursor / camera (while panel is open)", "光标 / 相机（面板打开时）", "カーソル / カメラ（パネル表示中）", "커서 / 카메라 (패널이 열려 있는 동안)", "Cursor / cámara (con el panel abierto)", "Curseur / caméra (panneau ouvert)", "Cursor / Kamera (solange das Panel offen ist)", "Cursor / câmera (com o painel aberto)", "Cursore / telecamera (a pannello aperto)")
	R("Показать / скрыть призрака", "Show / hide ghost", "显示 / 隐藏幽灵", "ゴーストの表示 / 非表示", "고스트 표시 / 숨기기", "Mostrar / ocultar fantasma", "Afficher / masquer le fantôme", "Geist ein- / ausblenden", "Mostrar / ocultar fantasma", "Mostra / nascondi fantasma")
	R("Клавиша Tackle Power", "Tackle Power key", "Tackle Power 按键", "Tackle Power のキー", "Tackle Power 키", "Tecla de Tackle Power", "Touche Tackle Power", "Taste für Tackle Power", "Tecla do Tackle Power", "Tasto Tackle Power")
	R("Все остальные бинды по умолчанию пустые. Они настраиваются в своих вкладках.", "All other binds are empty by default. They are set up in their own tabs.", "其他所有按键绑定默认为空，请在各自的标签页中设置。", "その他のキー割り当てはデフォルトで空です。各タブで設定してください。", "그 밖의 모든 키 바인드는 기본적으로 비어 있습니다. 각자의 탭에서 설정하세요.", "Todos los demás atajos están vacíos por defecto. Se configuran en sus propias pestañas.", "Tous les autres raccourcis sont vides par défaut. Ils se configurent dans leurs onglets respectifs.", "Alle anderen Tastenbelegungen sind standardmäßig leer. Sie werden in den jeweiligen Tabs eingestellt.", "Todos os outros atalhos ficam vazios por padrão. Eles são configurados nas respectivas abas.", "Tutte le altre combinazioni sono vuote per impostazione predefinita. Si configurano nelle rispettive schede.")
	R("СОХРАНЕНИЕ НАСТРОЕК", "SAVING SETTINGS", "保存设置", "設定の保存", "설정 저장", "GUARDADO DE AJUSTES", "SAUVEGARDE DES PARAMÈTRES", "EINSTELLUNGEN SPEICHERN", "SALVAR CONFIGURAÇÕES", "SALVATAGGIO IMPOSTAZIONI")
	R("Автосохранение", "Autosave", "自动保存", "自動保存", "자동 저장", "Autoguardado", "Sauvegarde auto", "Automatisch speichern", "Salvamento automático", "Salvataggio automatico")
	R("Запоминать вкл/выкл функций и множители", "Remember function on/off states and multipliers", "记住功能开关状态和倍率", "機能のオン/オフと倍率を記憶する", "기능 켜기/끄기 및 배수 기억", "Recordar estado de funciones y multiplicadores", "Mémoriser l'état des fonctions et les multiplicateurs", "Funktionsstatus und Multiplikatoren merken", "Lembrar estado das funções e multiplicadores", "Ricorda stato delle funzioni e moltiplicatori")
	R("Сохранить сейчас", "Save now", "立即保存", "今すぐ保存", "지금 저장", "Guardar ahora", "Enregistrer maintenant", "Jetzt speichern", "Salvar agora", "Salva ora")
	R("Удалить файл настроек (нажми дважды)", "Delete settings file (press twice)", "删除设置文件（点击两次）", "設定ファイルを削除（2回押す）", "설정 파일 삭제 (두 번 누르기)", "Eliminar archivo de ajustes (pulsa dos veces)", "Supprimer le fichier de paramètres (appuyer deux fois)", "Einstellungsdatei löschen (zweimal drücken)", "Excluir arquivo de configurações (pressione duas vezes)", "Elimina file impostazioni (premi due volte)")
	R("Точно? Нажми ещё раз", "Sure? Press again", "确定吗？再点一次", "本当に？もう一度押してください", "확실합니까? 다시 누르세요", "¿Seguro? Pulsa otra vez", "Sûr ? Appuyez encore", "Sicher? Noch einmal drücken", "Certeza? Pressione de novo", "Sicuro? Premi ancora")
	R("Файл удалён, автосохранение выключено", "File deleted, autosave turned off", "文件已删除，自动保存已关闭", "ファイルを削除しました。自動保存はオフです", "파일이 삭제되었고 자동 저장이 꺼졌습니다", "Archivo eliminado, autoguardado desactivado", "Fichier supprimé, sauvegarde auto désactivée", "Datei gelöscht, automatisches Speichern ausgeschaltet", "Arquivo excluído, salvamento automático desligado", "File eliminato, salvataggio automatico disattivato")
	R("Папка workspace экзекьютора. Сохраняется каждые 3 сек при изменениях. Вкл/выкл функций и множители Stats при запуске остаются выключенными, пока не включишь «Запоминать вкл/выкл».", "Executor workspace folder. Saved every 3 seconds when something changes. Function on/off states and Stats multipliers stay off at startup until you enable “Remember function on/off states and multipliers”.", "执行器的 workspace 文件夹。有变化时每 3 秒保存一次。启动时功能开关和 Stats 倍率保持关闭，直到你开启“记住功能开关状态和倍率”。", "エグゼキューターの workspace フォルダ。変更があると3秒ごとに保存されます。起動時、機能のオン/オフと Stats の倍率は「機能のオン/オフと倍率を記憶する」を有効にするまでオフのままです。", "익스큐터의 workspace 폴더입니다. 변경 사항이 있으면 3초마다 저장됩니다. 시작 시 기능 켜기/끄기와 Stats 배수는 ‘기능 켜기/끄기 및 배수 기억’을 켜기 전까지 꺼진 상태로 유지됩니다.", "Carpeta workspace del ejecutor. Se guarda cada 3 s si hay cambios. Al iniciar, el estado de las funciones y los multiplicadores de Stats permanecen desactivados hasta que actives «Recordar estado de funciones y multiplicadores».", "Dossier workspace de l'exécuteur. Enregistré toutes les 3 s en cas de modification. Au démarrage, l'état des fonctions et les multiplicateurs Stats restent désactivés tant que vous n'activez pas « Mémoriser l'état des fonctions et les multiplicateurs ».", "Workspace-Ordner des Executors. Wird bei Änderungen alle 3 Sek. gespeichert. Funktionsstatus und Stats-Multiplikatoren bleiben beim Start aus, bis du „Funktionsstatus und Multiplikatoren merken“ aktivierst.", "Pasta workspace do executor. Salva a cada 3 s quando há alterações. Ao iniciar, o estado das funções e os multiplicadores de Stats ficam desligados até você ativar «Lembrar estado das funções e multiplicadores».", "Cartella workspace dell'executor. Salva ogni 3 s quando ci sono modifiche. All'avvio, lo stato delle funzioni e i moltiplicatori di Stats restano disattivati finché non abiliti «Ricorda stato delle funzioni e moltiplicatori».")
	R("Нажми клавишу…", "Press a key…", "请按下按键…", "キーを押してください…", "키를 누르세요…", "Pulsa una tecla…", "Appuyez sur une touche…", "Taste drücken…", "Pressione uma tecla…", "Premi un tasto…")

	-- Внешний вид / язык / credits
	R("ВНЕШНИЙ ВИД", "APPEARANCE", "外观", "外観", "외관", "APARIENCIA", "APPARENCE", "DARSTELLUNG", "APARÊNCIA", "ASPETTO")
	R("Размер панели (%)", "Panel size (%)", "面板大小（%）", "パネルサイズ（%）", "패널 크기 (%)", "Tamaño del panel (%)", "Taille du panneau (%)", "Panelgröße (%)", "Tamanho do painel (%)", "Dimensione pannello (%)")
	R("Тема оформления", "Theme", "主题", "テーマ", "테마", "Tema", "Thème", "Design", "Tema", "Tema")
	R("Розовая", "Pink", "粉色", "ピンク", "핑크", "Rosa", "Rose", "Rosa", "Rosa", "Rosa")
	R("Чёрная", "Black", "黑色", "ブラック", "블랙", "Negro", "Noir", "Schwarz", "Preto", "Nero")
	R("Жёлтая", "Yellow", "黄色", "イエロー", "옐로", "Amarillo", "Jaune", "Gelb", "Amarelo", "Giallo")
	R("Красная", "Red", "红色", "レッド", "레드", "Rojo", "Rouge", "Rot", "Vermelho", "Rosso")
	R("Белая", "White", "白色", "ホワイト", "화이트", "Blanco", "Blanc", "Weiß", "Branco", "Bianco")
	R("Серая", "Gray", "灰色", "グレー", "그레이", "Gris", "Gris", "Grau", "Cinza", "Grigio")
	R("Пурпурная", "Purple", "紫色", "パープル", "퍼플", "Púrpura", "Violet", "Violett", "Roxo", "Viola")
	R("ЯЗЫК", "LANGUAGE", "语言", "言語", "언어", "IDIOMA", "LANGUE", "SPRACHE", "IDIOMA", "LINGUA")
	R("Переведены основные подписи панели. Тексты, которых нет в словаре, остаются на русском.", "The main panel labels are translated. Texts missing from the dictionary stay in Russian.", "已翻译面板的主要文字。词典中没有的文本仍显示为俄语。", "パネルの主なラベルを翻訳しています。辞書にないテキストはロシア語のままです。", "패널의 주요 문구가 번역되어 있습니다. 사전에 없는 텍스트는 러시아어로 남습니다.", "Se traducen las etiquetas principales del panel. Los textos que no están en el diccionario siguen en ruso.", "Les libellés principaux du panneau sont traduits. Les textes absents du dictionnaire restent en russe.", "Die wichtigsten Beschriftungen des Panels sind übersetzt. Texte ohne Wörterbucheintrag bleiben auf Russisch.", "Os principais rótulos do painel estão traduzidos. Textos que não estão no dicionário permanecem em russo.", "Le etichette principali del pannello sono tradotte. I testi non presenti nel dizionario restano in russo.")
	E("CREDITS", "БЛАГОДАРНОСТИ", "CREDITS", "致谢", "クレジット", "크레딧", "CRÉDITOS", "REMERCIEMENTS", "DANKSAGUNGEN", "CRÉDITOS", "RINGRAZIAMENTI")
	E("made by Hohoruno", "сделал Hohoruno", "made by Hohoruno", "作者：Hohoruno", "制作: Hohoruno", "제작: Hohoruno", "hecho por Hohoruno", "créé par Hohoruno", "erstellt von Hohoruno", "feito por Hohoruno", "creato da Hohoruno")
	E("CrossGamer for moral support", "CrossGamer — за моральную поддержку", "CrossGamer for moral support", "CrossGamer —— 感谢精神上的支持", "CrossGamer — 精神的な支えに感謝", "CrossGamer — 정신적 응원에 감사", "CrossGamer por el apoyo moral", "CrossGamer pour le soutien moral", "CrossGamer für die moralische Unterstützung", "CrossGamer pelo apoio moral", "CrossGamer per il supporto morale")
	E("Saphire for helping me with ideas and motivation", "Saphire — за помощь с идеями и мотивацией", "Saphire for helping me with ideas and motivation", "Saphire —— 感谢在创意和动力上的帮助", "Saphire — アイデアとモチベーションの手助けに感謝", "Saphire — 아이디어와 동기부여에 도움 준 것에 감사", "Saphire por ayudarme con ideas y motivación", "Saphire pour son aide en idées et en motivation", "Saphire für die Hilfe mit Ideen und Motivation", "Saphire por me ajudar com ideias e motivação", "Saphire per l'aiuto con idee e motivazione")
	E("Aviddr for supporting project", "Aviddr — за поддержку проекта", "Aviddr for supporting project", "Aviddr —— 感谢对项目的支持", "Aviddr — プロジェクトの支援に感謝", "Aviddr — 프로젝트를 지원해 준 것에 감사", "Aviddr por apoyar el proyecto", "Aviddr pour son soutien au projet", "Aviddr für die Unterstützung des Projekts", "Aviddr por apoiar o projeto", "Aviddr per il sostegno al progetto")
	E("Veluni and Meltdowfrost for fun", "Veluni и Meltdowfrost — за веселье", "Veluni and Meltdowfrost for fun", "Veluni 和 Meltdowfrost —— 感谢带来的乐趣", "Veluni と Meltdowfrost — 楽しさをありがとう", "Veluni와 Meltdowfrost — 즐거움을 줘서 감사", "Veluni y Meltdowfrost por la diversión", "Veluni et Meltdowfrost pour le fun", "Veluni und Meltdowfrost für den Spaß", "Veluni e Meltdowfrost pela diversão", "Veluni e Meltdowfrost per il divertimento")

	-- частые подписи из других вкладок
	R("МНОЖИТЕЛИ", "MULTIPLIERS", "倍率", "倍率", "배수", "MULTIPLICADORES", "MULTIPLICATEURS", "MULTIPLIKATOREN", "MULTIPLICADORES", "MOLTIPLICATORI")
	R("КУЛДАУНЫ", "COOLDOWNS", "冷却时间", "クールダウン", "쿨다운", "ENFRIAMIENTOS", "TEMPS DE RECHARGE", "ABKLINGZEITEN", "RECARGAS", "RICARICHE")
	R("Сбросить всё на 1", "Reset all to 1", "全部重置为 1", "すべて1にリセット", "모두 1로 초기화", "Restablecer todo a 1", "Tout remettre à 1", "Alles auf 1 zurücksetzen", "Redefinir tudo para 1", "Reimposta tutto a 1")
	R("Сила", "Power", "力度", "パワー", "파워", "Fuerza", "Puissance", "Stärke", "Força", "Potenza")
	R("Мяч", "Ball", "球", "ボール", "공", "Balón", "Ballon", "Ball", "Bola", "Palla")
	R("Игрок", "Player", "玩家", "プレイヤー", "플레이어", "Jugador", "Joueur", "Spieler", "Jogador", "Giocatore")
	R("Курсор", "Cursor", "光标", "カーソル", "커서", "Cursor", "Curseur", "Cursor", "Cursor", "Cursore")
	R("Скорость", "Speed", "速度", "速度", "속도", "Velocidad", "Vitesse", "Geschwindigkeit", "Velocidade", "Velocità")
	R("Высота", "Height", "高度", "高さ", "높이", "Altura", "Hauteur", "Höhe", "Altura", "Altezza")
	R("Громкость", "Volume", "音量", "音量", "볼륨", "Volumen", "Volume", "Lautstärke", "Volume", "Volume")
	R("Размер коллайдера", "Collider size", "碰撞体大小", "コライダーサイズ", "콜라이더 크기", "Tamaño del colisionador", "Taille du collider", "Collider-Größe", "Tamanho do colisor", "Dimensione del collider")
	R("Режим цели", "Target mode", "目标模式", "ターゲットモード", "대상 모드", "Modo de objetivo", "Mode de cible", "Zielmodus", "Modo de alvo", "Modalità bersaglio")
	R("Свой хитбокс (X Y Z)", "Custom hitbox (X Y Z)", "自定义判定框 (X Y Z)", "カスタムヒットボックス (X Y Z)", "사용자 히트박스 (X Y Z)", "Hitbox propia (X Y Z)", "Hitbox perso (X Y Z)", "Eigene Hitbox (X Y Z)", "Hitbox própria (X Y Z)", "Hitbox personalizzata (X Y Z)")
	R("Время рывка (сек)", "Dash time (sec)", "冲刺时间（秒）", "ダッシュ時間（秒）", "돌진 시간 (초)", "Tiempo de impulso (s)", "Durée de l'élan (s)", "Sprintzeit (Sek.)", "Tempo de arrancada (s)", "Tempo di scatto (s)")
	R("Показать/скрыть GUI", "Show/hide GUI", "显示/隐藏 GUI", "GUIの表示/非表示", "GUI 표시/숨기기", "Mostrar/ocultar GUI", "Afficher/masquer l'interface", "GUI ein-/ausblenden", "Mostrar/ocultar GUI", "Mostra/nascondi GUI")
	R("ПОВЕДЕНИЕ", "BEHAVIOR", "行为", "動作", "동작", "COMPORTAMIENTO", "COMPORTEMENT", "VERHALTEN", "COMPORTAMENTO", "COMPORTAMENTO")
	R("Поворачивать персонажа", "Rotate character", "旋转角色", "キャラクターを回転", "캐릭터 회전", "Girar personaje", "Faire pivoter le personnage", "Charakter drehen", "Girar personagem", "Ruota personaggio")
	R("Захват камеры", "Camera capture", "相机锁定", "カメラ固定", "카메라 고정", "Captura de cámara", "Capture de caméra", "Kamerafixierung", "Captura de câmera", "Cattura telecamera")
	R("Плавность камеры", "Camera smoothness", "相机平滑度", "カメラの滑らかさ", "카메라 부드러움", "Suavidad de cámara", "Fluidité de la caméra", "Kameraglättung", "Suavidade da câmera", "Fluidità telecamera")
	R("Показывать GUI", "Show GUI", "显示 GUI", "GUIを表示", "GUI 표시", "Mostrar GUI", "Afficher l'interface", "GUI anzeigen", "Mostrar GUI", "Mostra GUI")
	R("Размер GUI", "GUI size", "GUI 大小", "GUIサイズ", "GUI 크기", "Tamaño de GUI", "Taille de l'interface", "GUI-Größe", "Tamanho da GUI", "Dimensione GUI")
	R("Позиция X (%)", "Position X (%)", "X 位置（%）", "X位置（%）", "X 위치 (%)", "Posición X (%)", "Position X (%)", "Position X (%)", "Posição X (%)", "Posizione X (%)")
	R("Позиция Y (%)", "Position Y (%)", "Y 位置（%）", "Y位置（%）", "Y 위치 (%)", "Posición Y (%)", "Position Y (%)", "Position Y (%)", "Posição Y (%)", "Posizione Y (%)")
	R("Сбросить позицию GUI", "Reset GUI position", "重置 GUI 位置", "GUI位置をリセット", "GUI 위치 초기화", "Restablecer posición de GUI", "Réinitialiser la position", "GUI-Position zurücksetzen", "Redefinir posição da GUI", "Reimposta posizione GUI")
	R("R (красный)", "R (red)", "R（红）", "R（赤）", "R (빨강)", "R (rojo)", "R (rouge)", "R (Rot)", "R (vermelho)", "R (rosso)")
	R("G (зелёный)", "G (green)", "G（绿）", "G（緑）", "G (초록)", "G (verde)", "G (vert)", "G (Grün)", "G (verde)", "G (verde)")
	R("B (синий)", "B (blue)", "B（蓝）", "B（青）", "B (파랑)", "B (azul)", "B (bleu)", "B (Blau)", "B (azul)", "B (blu)")
	R("Подсветка игроков", "Player highlight", "玩家高亮", "プレイヤーのハイライト", "플레이어 강조", "Resaltado de jugadores", "Surbrillance des joueurs", "Spielerhervorhebung", "Destaque de jogadores", "Evidenziazione giocatori")
	R("Прозрачность заливки", "Fill transparency", "填充透明度", "塗りの透明度", "채우기 투명도", "Transparencia del relleno", "Transparence du remplissage", "Füllungstransparenz", "Transparência do preenchimento", "Trasparenza riempimento")
	R("Цвет красной команды", "Red team color", "红队颜色", "赤チームの色", "레드 팀 색상", "Color del equipo rojo", "Couleur de l'équipe rouge", "Farbe des roten Teams", "Cor da equipe vermelha", "Colore squadra rossa")
	R("Цвет синей команды", "Blue team color", "蓝队颜色", "青チームの色", "블루 팀 색상", "Color del equipo azul", "Couleur de l'équipe bleue", "Farbe des blauen Teams", "Cor da equipe azul", "Colore squadra blu")
	R("Цвет выбранных игроков", "Selected players color", "所选玩家颜色", "選択したプレイヤーの色", "선택한 플레이어 색상", "Color de jugadores seleccionados", "Couleur des joueurs sélectionnés", "Farbe ausgewählter Spieler", "Cor dos jogadores selecionados", "Colore giocatori selezionati")
	R("ИГРОКИ", "PLAYERS", "玩家", "プレイヤー", "플레이어", "JUGADORES", "JOUEURS", "SPIELER", "JOGADORES", "GIOCATORI")
	R("Снять все метки", "Clear all marks", "清除所有标记", "すべてのマークを解除", "모든 표시 해제", "Quitar todas las marcas", "Retirer toutes les marques", "Alle Markierungen entfernen", "Remover todas as marcas", "Rimuovi tutti i segni")
	R("Цвет кошки", "Cat color", "猫咪颜色", "ネコの色", "고양이 색상", "Color del gato", "Couleur du chat", "Katzenfarbe", "Cor do gato", "Colore del gatto")
	R("Размер кошки (px)", "Cat size (px)", "猫咪大小（px）", "ネコのサイズ（px）", "고양이 크기 (px)", "Tamaño del gato (px)", "Taille du chat (px)", "Katzengröße (px)", "Tamanho do gato (px)", "Dimensione gatto (px)")
	R("Высота над головой (студы)", "Height above head (studs)", "头顶高度（studs）", "頭上の高さ（スタッド）", "머리 위 높이 (스터드)", "Altura sobre la cabeza (studs)", "Hauteur au-dessus de la tête (studs)", "Höhe über dem Kopf (Studs)", "Altura acima da cabeça (studs)", "Altezza sopra la testa (stud)")
	R("Показывать скиллы", "Show skills", "显示技能", "スキルを表示", "스킬 표시", "Mostrar habilidades", "Afficher les compétences", "Skills anzeigen", "Mostrar habilidades", "Mostra abilità")
	R("Дистанция показа (студы)", "Display distance (studs)", "显示距离（studs）", "表示距離（スタッド）", "표시 거리 (스터드)", "Distancia de visualización (studs)", "Distance d'affichage (studs)", "Anzeigedistanz (Studs)", "Distância de exibição (studs)", "Distanza di visualizzazione (stud)")
	R("Режим предикции", "Prediction mode", "预测模式", "予測モード", "예측 모드", "Modo de predicción", "Mode de prédiction", "Vorhersagemodus", "Modo de previsão", "Modalità di previsione")
	R("Время предикции (сек)", "Prediction time (sec)", "预测时间（秒）", "予測時間（秒）", "예측 시간 (초)", "Tiempo de predicción (s)", "Durée de prédiction (s)", "Vorhersagezeit (Sek.)", "Tempo de previsão (s)", "Tempo di previsione (s)")
	R("Толщина линии", "Line thickness", "线条粗细", "線の太さ", "선 두께", "Grosor de línea", "Épaisseur de ligne", "Linienstärke", "Espessura da linha", "Spessore linea")
	R("УВЕДОМЛЕНИЯ И ЗВУКИ", "NOTIFICATIONS AND SOUNDS", "通知与声音", "通知とサウンド", "알림 및 소리", "NOTIFICACIONES Y SONIDOS", "NOTIFICATIONS ET SONS", "BENACHRICHTIGUNGEN UND SOUNDS", "NOTIFICAÇÕES E SONS", "NOTIFICHE E SUONI")
	R("Всплывающие уведомления", "Pop-up notifications", "弹出通知", "ポップアップ通知", "팝업 알림", "Notificaciones emergentes", "Notifications contextuelles", "Pop-up-Benachrichtigungen", "Notificações pop-up", "Notifiche popup")
	R("Звук уведомлений", "Notification sound", "通知声音", "通知音", "알림 소리", "Sonido de notificaciones", "Son des notifications", "Benachrichtigungston", "Som de notificações", "Suono notifiche")
	R("Тест уведомления", "Test notification", "测试通知", "通知をテスト", "알림 테스트", "Probar notificación", "Tester la notification", "Benachrichtigung testen", "Testar notificação", "Prova notifica")
	R("Эмоуты", "Emotes", "表情动作", "エモート", "이모트", "Emotes", "Emotes", "Emotes", "Emotes", "Emote")
	R("Скорость полёта", "Flight speed", "飞行速度", "飛行速度", "비행 속도", "Velocidad de vuelo", "Vitesse de vol", "Fluggeschwindigkeit", "Velocidade de voo", "Velocità di volo")
	R("Чувствительность мыши", "Mouse sensitivity", "鼠标灵敏度", "マウス感度", "마우스 감도", "Sensibilidad del ratón", "Sensibilité de la souris", "Mausempfindlichkeit", "Sensibilidade do mouse", "Sensibilità del mouse")
	R("◀ Предыдущий игрок", "◀ Previous player", "◀ 上一位玩家", "◀ 前のプレイヤー", "◀ 이전 플레이어", "◀ Jugador anterior", "◀ Joueur précédent", "◀ Vorheriger Spieler", "◀ Jogador anterior", "◀ Giocatore precedente")
	R("Следующий игрок ▶", "Next player ▶", "下一位玩家 ▶", "次のプレイヤー ▶", "다음 플레이어 ▶", "Siguiente jugador ▶", "Joueur suivant ▶", "Nächster Spieler ▶", "Próximo jogador ▶", "Giocatore successivo ▶")
	R("Обновить список игроков", "Refresh player list", "刷新玩家列表", "プレイヤー一覧を更新", "플레이어 목록 새로고침", "Actualizar lista de jugadores", "Actualiser la liste des joueurs", "Spielerliste aktualisieren", "Atualizar lista de jogadores", "Aggiorna elenco giocatori")
	R("Бинд вкл/выкл", "On/off bind", "开/关按键", "オン/オフ キー", "켜기/끄기 키", "Atajo activar/desactivar", "Raccourci activer/désactiver", "Ein/Aus-Taste", "Atalho ligar/desligar", "Tasto attiva/disattiva")
	R("Макс. дистанция (студы)", "Max distance (studs)", "最大距离（studs）", "最大距離（スタッド）", "최대 거리 (스터드)", "Distancia máx. (studs)", "Distance max. (studs)", "Max. Distanz (Studs)", "Distância máx. (studs)", "Distanza max. (stud)")
	R("Следующий игрок", "Next player", "下一位玩家", "次のプレイヤー", "다음 플레이어", "Siguiente jugador", "Joueur suivant", "Nächster Spieler", "Próximo jogador", "Giocatore successivo")
	R("Предыдущий игрок", "Previous player", "上一位玩家", "前のプレイヤー", "이전 플레이어", "Jugador anterior", "Joueur précédent", "Vorheriger Spieler", "Jogador anterior", "Giocatore precedente")
	R("Радиус (студы)", "Radius (studs)", "半径（studs）", "半径（スタッド）", "반경 (스터드)", "Radio (studs)", "Rayon (studs)", "Radius (Studs)", "Raio (studs)", "Raggio (stud)")
	R("Дистанция (студы)", "Distance (studs)", "距离（studs）", "距離（スタッド）", "거리 (스터드)", "Distancia (studs)", "Distance (studs)", "Distanz (Studs)", "Distância (studs)", "Distanza (stud)")

	-- новые строки v6
	R("Весь интерфейс переведён встроенным словарём (интернет не нужен). Новые строки без перевода переводятся онлайн, если executor поддерживает HTTP.", "The whole interface is translated with a built-in dictionary (no internet needed). New untranslated lines are translated online if your executor supports HTTP.", "整个界面均由内置词典翻译（无需联网）。没有翻译的新文本会在执行器支持 HTTP 时在线翻译。", "インターフェース全体を内蔵辞書で翻訳しています（ネット不要）。未翻訳の新しい文は、エグゼキューターが HTTP に対応していればオンラインで翻訳されます。", "전체 인터페이스가 내장 사전으로 번역됩니다(인터넷 불필요). 번역이 없는 새 문구는 익스큐터가 HTTP를 지원하면 온라인으로 번역됩니다.", "Toda la interfaz se traduce con un diccionario integrado (no hace falta internet). Los textos nuevos sin traducción se traducen en línea si tu ejecutor admite HTTP.", "Toute l'interface est traduite par un dictionnaire intégré (pas besoin d'internet). Les nouveaux textes non traduits sont traduits en ligne si votre exécuteur prend en charge HTTP.", "Die gesamte Oberfläche wird mit einem eingebauten Wörterbuch übersetzt (kein Internet nötig). Neue unübersetzte Texte werden online übersetzt, wenn dein Executor HTTP unterstützt.", "Toda a interface é traduzida por um dicionário embutido (não precisa de internet). Textos novos sem tradução são traduzidos online se o seu executor suportar HTTP.", "L'intera interfaccia è tradotta con un dizionario integrato (non serve internet). I nuovi testi non tradotti vengono tradotti online se il tuo executor supporta HTTP.")
	R("Фикс залипшего Shift Lock", "Stuck Shift Lock fix", "修复 Shift Lock 卡住", "Shift Lock の固まり修正", "Shift Lock 고정 버그 수정", "Arreglo de Shift Lock atascado", "Correctif Shift Lock bloqué", "Fix für hängenden Shift Lock", "Correção de Shift Lock travado", "Fix Shift Lock bloccato")
	R("Если после выключения Shift Lock (Ctrl / Shift) прицел остаётся в центре экрана, мышь сама освобождается. Если игре нужна блокировка, она сразу вернёт её.", "If the crosshair stays in the center after you turn off Shift Lock (Ctrl / Shift), the mouse is released automatically. If the game needs the lock, it puts it back right away.", "关闭 Shift Lock（Ctrl / Shift）后如果准星仍停在屏幕中央，鼠标会自动释放。如果游戏需要锁定，它会立即恢复。", "Shift Lock（Ctrl / Shift）をオフにしても照準が画面中央に残る場合、マウスを自動で解放します。ゲームがロックを必要とする場合はすぐに戻ります。", "Shift Lock(Ctrl / Shift)을 끈 뒤에도 조준점이 화면 중앙에 남아 있으면 마우스가 자동으로 풀립니다. 게임에 잠금이 필요하면 바로 다시 적용됩니다.", "Si tras desactivar el Shift Lock (Ctrl / Shift) la mira se queda en el centro, el ratón se libera solo. Si el juego necesita el bloqueo, lo vuelve a poner enseguida.", "Si le viseur reste au centre après avoir désactivé le Shift Lock (Ctrl / Shift), la souris est libérée automatiquement. Si le jeu a besoin du verrouillage, il le remet aussitôt.", "Bleibt das Fadenkreuz nach dem Ausschalten von Shift Lock (Ctrl / Shift) in der Bildschirmmitte, wird die Maus automatisch freigegeben. Braucht das Spiel die Sperre, setzt es sie sofort wieder.", "Se a mira continuar no centro depois de desligar o Shift Lock (Ctrl / Shift), o mouse é liberado automaticamente. Se o jogo precisar do bloqueio, ele volta na hora.", "Se il mirino resta al centro dopo aver disattivato lo Shift Lock (Ctrl / Shift), il mouse viene liberato automaticamente. Se il gioco ha bisogno del blocco, lo rimette subito.")
	R("Русский", "Русский", "Русский", "Русский", "Русский", "Русский", "Русский", "Русский", "Русский", "Русский") -- название языка не переводим

	-- ===== ПОЛНЫЙ СЛОВАРЬ: все остальные строки панели (761 шт.) =====
	-- колонки: ru, en, zh, ja, ko, es, fr, de, pt, it; {1}, {2}… — значения %s / %d из кода
	local FULL = {
		{ "Удалять только окна на весь экран", "Remove only full-screen windows", "仅移除全屏窗口", "全画面のウィンドウのみ削除", "전체 화면 창만 제거", "Eliminar solo ventanas a pantalla completa", "Supprimer uniquement les fenêtres plein écran", "Nur Vollbildfenster entfernen", "Remover só janelas em tela cheia", "Rimuovi solo finestre a schermo intero" },
		{ "Удаляет новые окна на экране (ослепление). Окна, которые были открыты при включении, и интерфейс игры не трогает. Если пропадают нужные меню, включи «только окна на весь экран».", "Removes new on-screen windows (blinding flash). Windows open when you turn it on and the game's interface are left alone. If menus you need disappear, turn on “only full-screen windows”.", "移除屏幕上新出现的窗口（致盲闪光）。开启时已存在的窗口和游戏界面不受影响。如果需要的菜单消失，请开启“仅全屏窗口”。", "画面に新しく出るウィンドウ (目くらまし) を削除します。ONにした時に開いていたものとゲームのUIには触れません。必要なメニューが消える場合は「全画面のみ」をONにしてください。", "화면에 새로 뜨는 창(실명 효과)을 제거합니다. 켤 때 열려 있던 창과 게임 UI는 건드리지 않습니다. 필요한 메뉴가 사라지면 '전체 화면 창만'을 켜세요.", "Elimina las ventanas nuevas en pantalla (cegador). No toca las que estaban abiertas al activarlo ni la interfaz del juego. Si desaparecen menús que necesitas, activa «solo pantalla completa».", "Supprime les nouvelles fenêtres à l'écran (aveuglement). Celles déjà ouvertes à l'activation et l'interface du jeu ne sont pas touchées. Si des menus utiles disparaissent, active « uniquement plein écran ».", "Entfernt neue Fenster auf dem Bildschirm (Blendung). Beim Einschalten offene Fenster und die Spieloberfläche bleiben unberührt. Wenn benötigte Menüs verschwinden, aktiviere „nur Vollbildfenster“.", "Remove janelas novas na tela (cegueira). Não mexe nas que estavam abertas ao ligar nem na interface do jogo. Se menus necessários sumirem, ligue “só tela cheia”.", "Rimuove le nuove finestre sullo schermo (accecamento). Non tocca quelle aperte all'attivazione né l'interfaccia del gioco. Se spariscono menu utili, attiva «solo schermo intero»." },
		{ "Скорость при зажатой M1", "Speed while M1 is held", "按住 M1 时的速度", "M1 長押し中の速度", "M1을 누르는 동안의 속도", "Velocidad con M1 mantenido", "Vitesse avec M1 maintenu", "Tempo bei gehaltener M1", "Velocidade com M1 segurado", "Velocità con M1 premuto" },
		{ "Обычная скорость (M1 не зажата)", "Normal speed (M1 not held)", "普通速度（未按 M1）", "通常の速度 (M1 を押していない)", "기본 속도 (M1을 누르지 않음)", "Velocidad normal (sin M1)", "Vitesse normale (sans M1)", "Normales Tempo (M1 nicht gehalten)", "Velocidade normal (sem M1)", "Velocità normale (senza M1)" },
		{ "Скорость с Flow", "Speed with Flow", "Flow 时的速度", "Flow 中の速度", "Flow 상태의 속도", "Velocidad con Flow", "Vitesse avec Flow", "Tempo mit Flow", "Velocidade com Flow", "Velocità con Flow" },
		{ "Скорость со SpeedBurst", "Speed with SpeedBurst", "SpeedBurst 时的速度", "SpeedBurst 中の速度", "SpeedBurst 상태의 속도", "Velocidad con SpeedBurst", "Vitesse avec SpeedBurst", "Tempo mit SpeedBurst", "Velocidade com SpeedBurst", "Velocità con SpeedBurst" },
		{ "Скорость с Flow + SpeedBurst", "Speed with Flow + SpeedBurst", "Flow + SpeedBurst 时的速度", "Flow + SpeedBurst 中の速度", "Flow + SpeedBurst 상태의 속도", "Velocidad con Flow + SpeedBurst", "Vitesse avec Flow + SpeedBurst", "Tempo mit Flow + SpeedBurst", "Velocidade com Flow + SpeedBurst", "Velocità con Flow + SpeedBurst" },
		{ "Удержание M1 при ударе (сек)", "M1 hold time per shot (s)", "射门时按住 M1 的时间（s）", "シュート時の M1 保持 (秒)", "슛할 때 M1 유지 시간 (초)", "Duración de M1 al tirar (s)", "Durée de M1 au tir (s)", "M1-Haltedauer beim Schuss (s)", "Tempo de M1 no chute (s)", "Durata di M1 al tiro (s)" },
		{ "Снимать Shift Lock после авто-удара", "Release Shift Lock after auto shot", "自动射门后解除 Shift Lock", "オートシュート後に Shift Lock を解除", "자동 슛 후 Shift Lock 해제", "Quitar Shift Lock tras el tiro automático", "Retirer Shift Lock après le tir auto", "Shift Lock nach Auto-Schuss lösen", "Soltar Shift Lock após o chute automático", "Rilascia Shift Lock dopo il tiro automatico" },
		{ "Выключен = не прыгать совсем", "Off = never jump", "关闭 = 完全不跳", "OFF = 一切ジャンプしない", "꺼짐 = 절대 점프하지 않음", "Desactivado = no saltar nunca", "Désactivé = ne jamais sauter", "Aus = gar nicht springen", "Desligado = nunca pular", "Disattivato = non saltare mai" },
		{ "выкл", "off", "关", "OFF", "꺼짐", "desact.", "désactivé", "aus", "desl.", "disatt." },
		{ "Общее", "General", "通用", "全般", "일반", "General", "Général", "Allgemein", "Geral", "Generale" },
		{ "ПРЕДИКЦИЯ МЯЧА", "BALL PREDICTION", "球预判", "ボール予測", "공 예측", "PREDICCIÓN DEL BALÓN", "PRÉDICTION DU BALLON", "BALLVORHERSAGE", "PREVISÃO DA BOLA", "PREDIZIONE DELLA PALLA" },
		{ "Угол ", "Corner ", "角 ", "角 ", "모서리 ", "Esquina ", "Coin ", "Ecke ", "Canto ", "Angolo " },
		{ "мяч", "ball", "球", "ボール", "공", "balón", "ballon", "Ball", "bola", "palla" },
		{ "нет персонажа", "no character", "没有角色", "キャラクターなし", "캐릭터 없음", "sin personaje", "pas de personnage", "kein Charakter", "sem personagem", "nessun personaggio" },
		{ "Заблокирован: ", "Blocked: ", "已被阻止: ", "ブロック中: ", "차단됨: ", "Bloqueado: ", "Bloqué : ", "Blockiert: ", "Bloqueado: ", "Bloccato: " },
		{ "Здесь пока пусто — скоро добавим функции", "Nothing here yet — features coming soon", "这里暂时还是空的——功能即将添加", "ここはまだ空です — 近日中に機能を追加します", "아직 비어 있습니다 — 곧 기능이 추가됩니다", "Aquí no hay nada todavía — pronto añadiremos funciones", "C'est vide pour l'instant — des fonctions arrivent bientôt", "Hier ist noch nichts — bald kommen neue Funktionen", "Aqui ainda está vazio — em breve vamos adicionar funções", "Qui non c'è ancora nulla — aggiungeremo presto delle funzioni" },
		{ " — вернуть камеру", " — restore camera", " — 恢复镜头", " — カメラを戻す", " — 카메라 복귀", " — devolver la cámara", " — rétablir la caméra", " — Kamera zurücksetzen", " — devolver a câmera", " — ripristina la telecamera" },
		{ " — включить курсор", " — enable cursor", " — 启用光标", " — カーソルを有効化", " — 커서 켜기", " — activar el cursor", " — activer le curseur", " — Cursor aktivieren", " — ativar o cursor", " — attiva il cursore" },
		{ "Удалять выбранные кулдауны", "Remove selected cooldowns", "自动移除所选冷却", "選択したクールダウンを削除", "선택한 쿨다운 제거", "Eliminar cooldowns seleccionados", "Supprimer les cooldowns sélectionnés", "Ausgewählte Cooldowns entfernen", "Remover cooldowns selecionados", "Rimuovi i cooldown selezionati" },
		{ "Предикция мяча", "Ball prediction", "球预判", "ボール予測", "공 예측", "Predicción del balón", "Prédiction du ballon", "Ballvorhersage", "Previsão da bola", "Predizione della palla" },
		{ "Свой FOV и зум", "Custom FOV and zoom", "自定义 FOV 与缩放", "独自のFOVとズーム", "커스텀 FOV 및 줌", "FOV y zoom propios", "FOV et zoom personnalisés", "Eigenes FOV & Zoom", "FOV e zoom próprios", "FOV e zoom personalizzati" },
		{ "Кошка над выбранными игроками", "Cat above selected players", "所选玩家头顶显示猫", "選択したプレイヤーの頭上に猫", "선택한 플레이어 위에 고양이", "Gato sobre los jugadores seleccionados", "Chat au-dessus des joueurs sélectionnés", "Katze über ausgewählten Spielern", "Gato sobre os jogadores selecionados", "Gatto sopra i giocatori selezionati" },
		{ "Эмоуты по кругу", "Cycle emotes", "循环表情动作", "エモートを順番に再生", "이모트 순환", "Emotes en bucle", "Emotes en boucle", "Emotes im Kreis", "Emotes em sequência", "Emote a rotazione" },
		{ "Spin (крутиться)", "Spin (rotate)", "Spin（旋转）", "Spin (回転)", "Spin (회전)", "Spin (girar)", "Spin (tourner sur soi)", "Spin (drehen)", "Spin (girar)", "Spin (rotazione)" },
		{ "Мяч крутится вокруг тебя", "Ball orbits around you", "球绕你旋转", "ボールが自分の周りを回る", "공이 내 주위를 돈다", "El balón gira a tu alrededor", "Le ballon tourne autour de toi", "Ball kreist um dich", "A bola gira ao seu redor", "La palla ti gira intorno" },
		{ "Значение применяется сразу при изменении. Точное число можно ввести в поле справа (можно больше максимума слайдера). После респауна заново применяются только те значения, которые ты менял.", "The value applies instantly when changed. You can type an exact number in the box on the right (it can exceed the slider maximum). After a respawn, only the values you changed are re-applied.", "数值修改后立即生效。可在右侧输入框填写精确数值（可超过滑块最大值）。重生后只会重新应用你修改过的数值。", "値は変更するとすぐ反映されます。右の欄に正確な数値を入力できます (スライダーの最大値を超えてもOK)。リスポーン後は、自分で変更した値だけが再適用されます。", "값은 변경 즉시 적용됩니다. 정확한 숫자는 오른쪽 입력란에 입력할 수 있습니다(슬라이더 최댓값보다 커도 됩니다). 리스폰 후에는 직접 변경한 값만 다시 적용됩니다.", "El valor se aplica al instante al cambiarlo. Puedes escribir el número exacto en el campo de la derecha (incluso mayor que el máximo del slider). Tras reaparecer solo se reaplican los valores que hayas cambiado.", "La valeur s'applique immédiatement. Tu peux saisir un nombre exact dans le champ à droite (même au-dessus du maximum du curseur). Après un respawn, seules les valeurs que tu as modifiées sont réappliquées.", "Der Wert wird sofort beim Ändern angewendet. Die genaue Zahl kannst du rechts im Feld eingeben (auch über dem Slider-Maximum). Nach dem Respawn werden nur die Werte erneut angewendet, die du geändert hast.", "O valor é aplicado na hora ao alterar. Você pode digitar o número exato no campo à direita (pode ser maior que o máximo do slider). Após o respawn, só são reaplicados os valores que você alterou.", "Il valore viene applicato subito alla modifica. Puoi inserire il numero esatto nel campo a destra (anche oltre il massimo dello slider). Dopo il respawn vengono riapplicati solo i valori che hai modificato." },
		{ "Пинг: %d мс | задержка призрака: %d мс", "Ping: {1} ms | ghost delay: {2} ms", "Ping：{1} ms | 幽灵延迟：{2} ms", "Ping: {1} ms | ゴースト遅延: {2} ms", "핑: {1} ms | 고스트 지연: {2} ms", "Ping: {1} ms | retraso del fantasma: {2} ms", "Ping : {1} ms | délai du fantôme : {2} ms", "Ping: {1} ms | Ghost-Verzögerung: {2} ms", "Ping: {1} ms | atraso do fantasma: {2} ms", "Ping: {1} ms | ritardo del fantasma: {2} ms" },
		{ "Вкладка ", "Tab ", "标签页 ", "タブ ", "탭 ", "Pestaña ", "Onglet ", "Tab ", "Aba ", "Scheda " },
		{ "Файл: ", "File: ", "文件: ", "ファイル: ", "파일: ", "Archivo: ", "Fichier : ", "Datei: ", "Arquivo: ", "File: " },
		{ "Название Flow (его значение)", "Flow name (its value)", "Flow 名称（其值）", "Flowの名前 (その値)", "Flow 이름 (해당 값)", "Nombre del Flow (su valor)", "Nom du Flow (sa valeur)", "Flow-Name (sein Wert)", "Nome do Flow (seu valor)", "Nome del Flow (il suo valore)" },
		{ "Пока M1 Speed включён, он сам управляет SpeedMultiplier (слайдер Speed в Stats не действует). При выключении вернётся значение из Stats, если ты его менял, иначе 1.", "While M1 Speed is on, it controls SpeedMultiplier itself (the Speed slider in Stats has no effect). When turned off, the value from Stats is restored if you changed it, otherwise 1.", "M1 Speed 开启时会自行控制 SpeedMultiplier（Stats 中的 Speed 滑块不生效）。关闭后会恢复 Stats 中的值（若你改过），否则为 1。", "M1 Speed が有効な間は SpeedMultiplier を自動で制御します (Stats の Speed スライダーは効きません)。無効にすると、変更していれば Stats の値に戻り、そうでなければ 1 に戻ります。", "M1 Speed가 켜져 있는 동안 SpeedMultiplier를 직접 제어합니다(Stats의 Speed 슬라이더는 적용되지 않음). 끄면 Stats에서 변경한 값으로 돌아가고, 변경하지 않았다면 1이 됩니다.", "Mientras M1 Speed está activo, controla SpeedMultiplier por sí mismo (el slider Speed de Stats no tiene efecto). Al desactivarlo, vuelve el valor de Stats si lo cambiaste; si no, 1.", "Tant que M1 Speed est activé, il contrôle lui-même SpeedMultiplier (le curseur Speed dans Stats n'a aucun effet). À la désactivation, la valeur de Stats est restaurée si tu l'avais modifiée, sinon 1.", "Solange M1 Speed aktiv ist, steuert es SpeedMultiplier selbst (der Speed-Slider in Stats wirkt nicht). Beim Ausschalten kehrt der Wert aus Stats zurück, falls du ihn geändert hast, sonst 1.", "Enquanto o M1 Speed está ativo, ele controla o SpeedMultiplier sozinho (o slider Speed em Stats não funciona). Ao desativar, volta o valor de Stats, se você o alterou; senão, 1.", "Finché M1 Speed è attivo, controlla lui SpeedMultiplier (lo slider Speed in Stats non ha effetto). Alla disattivazione torna il valore di Stats se lo hai modificato, altrimenti 1." },
		{ "Добавить своё значение", "Add custom value", "添加自定义值", "独自の値を追加", "직접 값 추가", "Añadir valor propio", "Ajouter ta propre valeur", "Eigenen Wert hinzufügen", "Adicionar valor próprio", "Aggiungi un valore personalizzato" },
		{ "Имя + Enter", "Name + Enter", "名称 + Enter", "名前 + Enter", "이름 + Enter", "Nombre + Enter", "Nom + Enter", "Name + Enter", "Nome + Enter", "Nome + Enter" },
		{ "Отмеченные значения удаляются из InstanceValue, как только появляются. Свои названия впиши в поле и нажми Enter.", "Checked values are removed from InstanceValue as soon as they appear. Type your own names into the box and press Enter.", "勾选的值一出现就会从 InstanceValue 中删除。自定义名称请填入输入框并按 Enter。", "チェックした値は、InstanceValue に出現した時点で削除されます。独自の名前は入力欄に書いて Enter を押してください。", "체크한 값은 나타나는 즉시 InstanceValue에서 삭제됩니다. 원하는 이름은 입력란에 적고 Enter를 누르세요.", "Los valores marcados se eliminan de InstanceValue en cuanto aparecen. Escribe tus propios nombres en el campo y pulsa Enter.", "Les valeurs cochées sont supprimées d'InstanceValue dès qu'elles apparaissent. Saisis tes propres noms dans le champ et appuie sur Enter.", "Markierte Werte werden aus InstanceValue entfernt, sobald sie auftauchen. Trage eigene Namen ins Feld ein und drücke Enter.", "Os valores marcados são removidos do InstanceValue assim que aparecem. Digite seus próprios nomes no campo e pressione Enter.", "I valori spuntati vengono rimossi da InstanceValue appena compaiono. Scrivi i tuoi nomi nel campo e premi Enter." },
		{ "TACKLE POWER (клавиша F)", "TACKLE POWER (F key)", "TACKLE POWER（按键 F）", "TACKLE POWER (Fキー)", "TACKLE POWER (F 키)", "TACKLE POWER (tecla F)", "TACKLE POWER (touche F)", "TACKLE POWER (Taste F)", "TACKLE POWER (tecla F)", "TACKLE POWER (tasto F)" },
		{ "Блокировать поворот во время тэкла", "Lock rotation during tackle", "铲球时锁定转向", "タックル中は向きを固定", "태클 중 회전 잠금", "Bloquear el giro durante el tackle", "Bloquer la rotation pendant le tacle", "Drehung während des Tackles sperren", "Travar rotação durante o tackle", "Blocca la rotazione durante il contrasto" },
		{ "Рывок не сработает, если в InstanceValue уже есть SlideTackleCooldown, Kick, SlideTackle, ChargingKick или Possession. Блокировка поворота действует с момента нажатия F (после проверок) и до конца тэкла.", "The dash will not trigger if InstanceValue already contains SlideTackleCooldown, Kick, SlideTackle, ChargingKick or Possession. Rotation lock is active from the moment F is pressed (after the checks) until the tackle ends.", "如果 InstanceValue 中已有 SlideTackleCooldown、Kick、SlideTackle、ChargingKick 或 Possession，冲刺不会触发。转向锁定从按下 F 的瞬间（通过检查后）持续到铲球结束。", "InstanceValue に SlideTackleCooldown、Kick、SlideTackle、ChargingKick、Possession のいずれかがあると、ダッシュは発動しません。向きの固定は F を押した時点 (チェック後) からタックル終了まで有効です。", "InstanceValue에 이미 SlideTackleCooldown, Kick, SlideTackle, ChargingKick 또는 Possession이 있으면 돌진이 작동하지 않습니다. 회전 잠금은 F를 누른 순간(조건 확인 후)부터 태클이 끝날 때까지 적용됩니다.", "El impulso no funcionará si en InstanceValue ya hay SlideTackleCooldown, Kick, SlideTackle, ChargingKick o Possession. El bloqueo del giro actúa desde que pulsas F (tras las comprobaciones) hasta el final del tackle.", "L'élan ne se déclenche pas si InstanceValue contient déjà SlideTackleCooldown, Kick, SlideTackle, ChargingKick ou Possession. Le blocage de la rotation agit dès l'appui sur F (après les vérifications) jusqu'à la fin du tacle.", "Der Dash funktioniert nicht, wenn in InstanceValue bereits SlideTackleCooldown, Kick, SlideTackle, ChargingKick oder Possession vorhanden ist. Die Drehsperre gilt ab dem Drücken von F (nach den Prüfungen) bis zum Ende des Tackles.", "O arranque não funciona se o InstanceValue já tiver SlideTackleCooldown, Kick, SlideTackle, ChargingKick ou Possession. A trava de rotação vale desde o aperto de F (após as verificações) até o fim do tackle.", "Lo scatto non parte se in InstanceValue ci sono già SlideTackleCooldown, Kick, SlideTackle, ChargingKick o Possession. Il blocco della rotazione vale dalla pressione di F (dopo i controlli) fino alla fine del contrasto." },
		{ "Прямо", "Straight", "正对", "正面", "정면", "Directo", "Droit", "Gerade", "Reto", "Dritto" },
		{ "Цель: выкл", "Target: off", "目标：关", "ターゲット: OFF", "목표: 꺼짐", "Objetivo: desact.", "Cible : désactivée", "Ziel: aus", "Alvo: desl.", "Bersaglio: off" },
		{ "нет", "none", "无", "なし", "없음", "ninguno", "aucune", "keins", "nenhum", "nessuno" },
		{ "Угол %s x %s x %s", "Corner {1} x {2} x {3}", "角 {1} x {2} x {3}", "角 {1} x {2} x {3}", "모서리 {1} x {2} x {3}", "Ángulo {1} x {2} x {3}", "Angle {1} x {2} x {3}", "Ecke {1} x {2} x {3}", "Ângulo {1} x {2} x {3}", "Angolo {1} x {2} x {3}" },
		{ "Magnet (коллайдер мяча)", "Magnet (ball collider)", "Magnet（球碰撞体）", "Magnet (ボールのコライダー)", "Magnet (공 콜라이더)", "Magnet (collider del balón)", "Magnet (collider du ballon)", "Magnet (Ball-Collider)", "Magnet (collider da bola)", "Magnet (collider della palla)" },
		{ "Увеличивает «Collider» у мячей. Работает на событиях: если мяча нет или их несколько — ничего не лагает. При выключении возвращает исходный размер.", "Enlarges the “Collider” of balls. Event-driven: if there is no ball or there are several, nothing lags. When turned off, it restores the original size.", "放大球的“Collider”。基于事件运行：没有球或有多个球时都不会卡顿。关闭后恢复原始大小。", "ボールの「Collider」を拡大します。イベントベースで動作するので、ボールがない時や複数ある時でも重くなりません。無効にすると元のサイズに戻ります。", "공의 'Collider'를 키웁니다. 이벤트 기반으로 작동하므로 공이 없거나 여러 개여도 렉이 없습니다. 끄면 원래 크기로 돌아갑니다.", "Aumenta el «Collider» de los balones. Funciona por eventos: si no hay balón o hay varios, no provoca lag. Al desactivarlo restaura el tamaño original.", "Agrandit le « Collider » des ballons. Fonctionne sur événements : s'il n'y a pas de ballon ou s'il y en a plusieurs, aucun lag. À la désactivation, la taille d'origine est restaurée.", "Vergrößert den „Collider“ der Bälle. Arbeitet ereignisbasiert: Ist kein Ball da oder mehrere, gibt es keine Lags. Beim Ausschalten wird die ursprüngliche Größe wiederhergestellt.", "Aumenta o «Collider» das bolas. Funciona por eventos: se não houver bola ou houver várias, nada trava. Ao desativar, volta ao tamanho original.", "Ingrandisce il «Collider» delle palle. Funziona a eventi: se non c'è nessuna palla o ce ne sono più di una, non causa lag. Alla disattivazione ripristina la dimensione originale." },
		{ "ХИТБОКС LOCK-ON (смотрит углом)", "LOCK-ON HITBOX (faces with its corner)", "LOCK-ON 碰撞盒（以角朝向）", "LOCK-ON ヒットボックス (角を向ける)", "LOCK-ON 히트박스 (모서리가 향함)", "HITBOX DE LOCK-ON (apunta con la esquina)", "HITBOX LOCK-ON (orientée par l'angle)", "LOCK-ON-HITBOX (zeigt mit der Ecke)", "HITBOX DO LOCK-ON (olha pelo canto)", "HITBOX LOCK-ON (guarda con l'angolo)" },
		{ "Удалить последний свой хитбокс", "Delete last custom hitbox", "删除最后一个自定义碰撞盒", "最後に追加した自分のヒットボックスを削除", "마지막 커스텀 히트박스 삭제", "Eliminar mi último hitbox", "Supprimer ta dernière hitbox perso", "Letzte eigene Hitbox löschen", "Remover meu último hitbox", "Elimina l'ultimo hitbox personalizzato" },
		{ "Выбери хитбокс из списка или впиши свой размер (например «5.75 7.15 7.15») и нажми Enter. Персонаж повернётся так, что на цель будет смотреть угол этого хитбокса. «Прямо» — обычный поворот лицом к цели.", "Pick a hitbox from the list or type your own size (e.g. “5.75 7.15 7.15”) and press Enter. The character turns so that the corner of this hitbox faces the target. “Straight” is the normal turn to face the target.", "从列表选择碰撞盒，或输入自定义尺寸（例如“5.75 7.15 7.15”）后按 Enter。角色会转向，使该碰撞盒的角对准目标。“正对”为普通的面向目标转向。", "リストからヒットボックスを選ぶか、サイズを入力 (例: 「5.75 7.15 7.15」) して Enter を押してください。キャラクターは、このヒットボックスの角がターゲットを向くように回転します。「正面」は通常どおりターゲットの方を向きます。", "목록에서 히트박스를 고르거나 직접 크기(예: '5.75 7.15 7.15')를 입력하고 Enter를 누르세요. 캐릭터는 이 히트박스의 모서리가 목표를 향하도록 회전합니다. '정면'은 목표를 바라보는 일반 회전입니다.", "Elige un hitbox de la lista o escribe tu propio tamaño (p. ej. «5.75 7.15 7.15») y pulsa Enter. El personaje girará de modo que la esquina de ese hitbox mire al objetivo. «Directo» es el giro normal de cara al objetivo.", "Choisis une hitbox dans la liste ou saisis ta propre taille (par ex. « 5.75 7.15 7.15 ») puis appuie sur Enter. Le personnage se tourne de façon que l'angle de cette hitbox soit face à la cible. « Droit » : rotation normale face à la cible.", "Wähle eine Hitbox aus der Liste oder gib eine eigene Größe ein (z. B. „5.75 7.15 7.15“) und drücke Enter. Der Charakter dreht sich so, dass die Ecke dieser Hitbox zum Ziel zeigt. „Gerade“ ist die normale Drehung mit dem Gesicht zum Ziel.", "Escolha um hitbox da lista ou digite um tamanho próprio (por exemplo «5.75 7.15 7.15») e pressione Enter. O personagem vira de modo que o canto desse hitbox fique voltado para o alvo. «Reto» — giro normal de frente para o alvo.", "Scegli un hitbox dalla lista o scrivi la tua dimensione (ad esempio «5.75 7.15 7.15») e premi Enter. Il personaggio ruota in modo che verso il bersaglio punti l'angolo di questo hitbox. «Dritto» — normale rotazione frontale verso il bersaglio." },
		{ "⚙ Настройки Lock-On (скрыть)", "⚙ Lock-On settings (hide)", "⚙ Lock-On 设置（收起）", "⚙ Lock-On設定 (隠す)", "⚙ Lock-On 설정 (숨기기)", "⚙ Ajustes de Lock-On (ocultar)", "⚙ Réglages Lock-On (masquer)", "⚙ Lock-On-Einstellungen (ausblenden)", "⚙ Configurações do Lock-On (ocultar)", "⚙ Impostazioni Lock-On (nascondi)" },
		{ "⚙ Настройки Lock-On", "⚙ Lock-On settings", "⚙ Lock-On 设置", "⚙ Lock-On設定", "⚙ Lock-On 설정", "⚙ Ajustes de Lock-On", "⚙ Réglages Lock-On", "⚙ Lock-On-Einstellungen", "⚙ Configurações do Lock-On", "⚙ Impostazioni Lock-On" },
		{ "Lock-On вкл/выкл", "Lock-On on/off", "Lock-On 开/关", "Lock-On ON/OFF", "Lock-On 켜기/끄기", "Lock-On sí/no", "Lock-On ON/OFF", "Lock-On an/aus", "Lock-On lig./desl.", "Lock-On on/off" },
		{ "Сменить режим", "Change mode", "切换模式", "モード切替", "모드 변경", "Cambiar modo", "Changer de mode", "Modus wechseln", "Trocar modo", "Cambia modalità" },
		{ "Сменить хитбокс", "Change hitbox", "切换碰撞盒", "ヒットボックス切替", "히트박스 변경", "Cambiar hitbox", "Changer de hitbox", "Hitbox wechseln", "Trocar hitbox", "Cambia hitbox" },
		{ "Следующая цель", "Next target", "下一个目标", "次のターゲット", "다음 목표", "Siguiente objetivo", "Cible suivante", "Nächstes Ziel", "Próximo alvo", "Bersaglio successivo" },
		{ "Magnet вкл/выкл", "Magnet on/off", "Magnet 开/关", "Magnet ON/OFF", "Magnet 켜기/끄기", "Magnet sí/no", "Magnet ON/OFF", "Magnet an/aus", "Magnet lig./desl.", "Magnet on/off" },
		{ "− Скрыть доп. бинды", "− Hide extra binds", "− 收起更多按键", "− 追加バインドを隠す", "− 추가 바인드 숨기기", "− Ocultar binds extra", "− Masquer les binds suppl.", "− Zusatz-Binds ausblenden", "− Ocultar binds extras", "− Nascondi bind extra" },
		{ "+ Доп. бинды", "+ Extra binds", "+ 更多按键", "+ 追加バインド", "+ 추가 바인드", "+ Binds extra", "+ Binds suppl.", "+ Zusatz-Binds", "+ Binds extras", "+ Bind extra" },
		{ "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора. Режим «Курсор» берёт игрока, ближайшего к курсору на экране.", "The GUI can be dragged with the mouse while the panel (M) is open and cursor mode is on. “Cursor” mode picks the player closest to the cursor on screen.", "面板（M）打开且光标模式开启时，可用鼠标拖动 GUI。“光标”模式会选取屏幕上离光标最近的玩家。", "パネル (M) が開いていてカーソルモードが有効な間は、GUIをマウスでドラッグできます。「カーソル」モードは画面上でカーソルに最も近いプレイヤーを選びます。", "패널(M)이 열려 있고 커서 모드가 켜져 있으면 GUI를 마우스로 끌어 옮길 수 있습니다. '커서' 모드는 화면에서 커서와 가장 가까운 플레이어를 선택합니다.", "Puedes arrastrar la GUI con el ratón mientras el panel (M) está abierto y el modo cursor activado. El modo «Cursor» elige al jugador más cercano al cursor en pantalla.", "Tu peux déplacer le GUI à la souris tant que le panneau (M) est ouvert et que le mode curseur est activé. Le mode « Curseur » choisit le joueur le plus proche du curseur à l'écran.", "Die GUI lässt sich mit der Maus verschieben, solange das Panel (M) offen und der Cursor-Modus aktiv ist. Der Modus „Cursor“ wählt den Spieler, der dem Cursor auf dem Bildschirm am nächsten ist.", "Dá para arrastar a GUI com o mouse enquanto o painel (M) está aberto e o modo cursor está ativo. O modo «Cursor» pega o jogador mais próximo do cursor na tela.", "Puoi trascinare la GUI con il mouse mentre il pannello (M) è aperto e la modalità cursore è attiva. La modalità «Cursore» sceglie il giocatore più vicino al cursore sullo schermo." },
		{ "Lock-On: «Мяч» — ближайший мяч, «Игрок» — ближайший игрок, «Курсор» — игрок ближе всего к курсору. Персонаж разворачивается к цели (по желанию — и камера). Если цели нет, Lock-On просто ждёт.", "Lock-On: “Ball” — nearest ball, “Player” — nearest player, “Cursor” — player closest to the cursor. The character turns toward the target (optionally the camera too). If there is no target, Lock-On just waits.", "Lock-On：“球”为最近的球，“玩家”为最近的玩家，“光标”为离光标最近的玩家。角色会转向目标（可选同时转动镜头）。没有目标时 Lock-On 只会等待。", "Lock-On: 「ボール」は最寄りのボール、「プレイヤー」は最寄りのプレイヤー、「カーソル」はカーソルに最も近いプレイヤーが対象です。キャラクターはターゲットの方を向きます (設定でカメラも可)。ターゲットがない時は Lock-On は待機します。", "Lock-On: '공'은 가장 가까운 공, '플레이어'는 가장 가까운 플레이어, '커서'는 커서에 가장 가까운 플레이어입니다. 캐릭터가 목표를 향해 돌아섭니다(원하면 카메라도). 목표가 없으면 Lock-On은 그냥 대기합니다.", "Lock-On: «Balón» — el balón más cercano, «Jugador» — el jugador más cercano, «Cursor» — el jugador más cercano al cursor. El personaje se gira hacia el objetivo (y opcionalmente la cámara). Si no hay objetivo, Lock-On simplemente espera.", "Lock-On : « Ballon » — le ballon le plus proche, « Joueur » — le joueur le plus proche, « Curseur » — le joueur le plus proche du curseur. Le personnage se tourne vers la cible (et la caméra aussi, si tu veux). Sans cible, Lock-On attend simplement.", "Lock-On: „Ball“ – nächster Ball, „Spieler“ – nächster Spieler, „Cursor“ – Spieler, der dem Cursor am nächsten ist. Der Charakter dreht sich zum Ziel (auf Wunsch auch die Kamera). Ist kein Ziel da, wartet Lock-On einfach.", "Lock-On: «Bola» — a bola mais próxima, «Jogador» — o jogador mais próximo, «Cursor» — o jogador mais perto do cursor. O personagem vira para o alvo (e, se quiser, a câmera também). Se não houver alvo, o Lock-On só espera.", "Lock-On: «Palla» — la palla più vicina, «Giocatore» — il giocatore più vicino, «Cursore» — il giocatore più vicino al cursore. Il personaggio si gira verso il bersaglio (se vuoi, anche la telecamera). Se non c'è un bersaglio, Lock-On resta in attesa." },
		{ "%.2f с", "{1} s", "{1} s", "{1}秒", "{1}초", "{1} s", "{1} s", "{1} s", "{1} s", "{1} s" },
		{ "Esp (подсветка + скиллы)", "Esp (highlight + skills)", "Esp（高亮 + 技能）", "Esp (ハイライト + スキル)", "Esp (하이라이트 + 스킬)", "Esp (resaltado + skills)", "Esp (surbrillance + skills)", "Esp (Hervorhebung + Skills)", "Esp (destaque + skills)", "Esp (evidenziazione + skill)" },
		{ "Включи игрока — он подсветится цветом выбранных игроков и над ним появится кошка. Под именем видны команда и скиллы (● — в руках).", "Toggle a player on — they get highlighted in the selected players' color and a cat appears above them. Team and skills are shown under the name (● — equipped).", "开启某位玩家后，他会以所选玩家的颜色高亮，头顶出现猫。名字下方显示队伍和技能（● — 手持中）。", "プレイヤーをONにすると、選択したプレイヤー用の色でハイライトされ、頭上に猫が表示されます。名前の下にチーム名とスキルが表示されます (● = 手持ち)。", "플레이어를 켜면 선택한 플레이어 색으로 강조되고 머리 위에 고양이가 나타납니다. 이름 아래에 팀과 스킬이 표시됩니다(● — 손에 든 스킬).", "Activa a un jugador: se resaltará con el color de los jugadores seleccionados y aparecerá un gato sobre él. Bajo el nombre se ven el equipo y las skills (● — en la mano).", "Active un joueur : il sera surligné de la couleur des joueurs sélectionnés et un chat apparaîtra au-dessus de lui. Sous le nom, on voit l'équipe et les skills (● — en main).", "Aktiviere einen Spieler – er wird in der Farbe der ausgewählten Spieler hervorgehoben und eine Katze erscheint über ihm. Unter dem Namen siehst du Team und Skills (● – in der Hand).", "Ative um jogador — ele será destacado com a cor dos jogadores selecionados e um gato aparecerá sobre ele. Abaixo do nome aparecem a equipe e as skills (● — na mão).", "Attiva un giocatore: verrà evidenziato con il colore dei giocatori selezionati e sopra di lui apparirà un gatto. Sotto il nome si vedono squadra e skill (● — in mano)." },
		{ "Команда: —", "Team: —", "队伍：—", "チーム: —", "팀: —", "Equipo: —", "Équipe : —", "Team: —", "Equipe: —", "Squadra: —" },
		{ "Команда: ", "Team: ", "队伍: ", "チーム: ", "팀: ", "Equipo: ", "Équipe : ", "Team: ", "Equipe: ", "Squadra: " },
		{ "Скиллы: —", "Skills: —", "技能：—", "スキル: —", "스킬: —", "Skills: —", "Skills : —", "Skills: —", "Skills: —", "Skill: —" },
		{ "Скиллы: ", "Skills: ", "技能: ", "スキル: ", "스킬: ", "Skills: ", "Skills : ", "Skills: ", "Skills: ", "Skill: " },
		{ "КОШКА НАД ВЫБРАННЫМИ", "CAT ABOVE SELECTED", "所选玩家头顶的猫", "選択したプレイヤーの頭上に猫", "선택한 플레이어 위 고양이", "GATO SOBRE LOS SELECCIONADOS", "CHAT AU-DESSUS DES SÉLECTIONNÉS", "KATZE ÜBER AUSGEWÄHLTEN", "GATO SOBRE OS SELECIONADOS", "GATTO SOPRA I SELEZIONATI" },
		{ "СКИЛЛЫ НАД ГОЛОВОЙ", "SKILLS ABOVE HEAD", "头顶技能", "頭上にスキル表示", "머리 위 스킬", "SKILLS SOBRE LA CABEZA", "SKILLS AU-DESSUS DE LA TÊTE", "SKILLS ÜBER DEM KOPF", "SKILLS SOBRE A CABEÇA", "SKILL SOPRA LA TESTA" },
		{ "Вблизи показывать ВСЕ скиллы", "Show ALL skills when nearby", "近距离时显示全部技能", "近くにいる時は全スキルを表示", "근처에서 모든 스킬 표시", "Mostrar TODAS las skills de cerca", "Afficher TOUS les skills à proximité", "In der Nähe ALLE Skills anzeigen", "Mostrar TODAS as skills de perto", "Mostra TUTTE le skill da vicino" },
		{ "Дистанция «вблизи» (студы)", "“Nearby” distance (studs)", "“近距离”范围（格）", "「近く」の距離 (スタッド)", "'근처' 거리 (스터드)", "Distancia de «cerca» (studs)", "Distance « proximité » (studs)", "Distanz „in der Nähe“ (Studs)", "Distância de «perto» (studs)", "Distanza «da vicino» (studs)" },
		{ "«Вблизи» только для врагов", "“Nearby” for enemies only", "“近距离”仅限敌人", "「近く」は敵のみ", "'근처'는 적에게만", "«Cerca» solo para enemigos", "« Proximité » uniquement pour les ennemis", "„In der Nähe“ nur für Gegner", "«Perto» só para inimigos", "«Da vicino» solo per i nemici" },
		{ "Всегда показываются опасные скиллы (⚠) и заряженные удары (◆ / ✦).", "Dangerous skills (⚠) and charged shots (◆ / ✦) are always shown.", "危险技能（⚠）和蓄力射门（◆ / ✦）始终显示。", "危険なスキル (⚠) とチャージ中のシュート (◆ / ✦) は常に表示されます。", "위험한 스킬(⚠)과 충전된 슛(◆ / ✦)은 항상 표시됩니다.", "Siempre se muestran las skills peligrosas (⚠) y los tiros cargados (◆ / ✦).", "Les skills dangereux (⚠) et les tirs chargés (◆ / ✦) sont toujours affichés.", "Gefährliche Skills (⚠) und geladene Schüsse (◆ / ✦) werden immer angezeigt.", "Skills perigosas (⚠) e chutes carregados (◆ / ✦) são sempre mostrados.", "Le skill pericolose (⚠) e i tiri caricati (◆ / ✦) vengono sempre mostrati." },
		{ "Сегментов линии", "Line segments", "线段数", "ラインの分割数", "선 구간 수", "Segmentos de la línea", "Segments de la ligne", "Linien-Segmente", "Segmentos da linha", "Segmenti della linea" },
		{ "Цвет линии (прямая)", "Line color (straight)", "线条颜色（直线）", "ラインの色 (直線)", "선 색상 (직선)", "Color de la línea (recta)", "Couleur de la ligne (droite)", "Linienfarbe (gerade)", "Cor da linha (reta)", "Colore della linea (dritta)" },
		{ "Цвет линии (кручёная)", "Line color (curved)", "线条颜色（弧线）", "ラインの色 (カーブ)", "선 색상 (커브)", "Color de la línea (curva)", "Couleur de la ligne (avec effet)", "Linienfarbe (Curve)", "Cor da linha (com curva)", "Colore della linea (a effetto)" },
		{ "НАСТРОЙКИ CURVED PRED", "CURVED PRED SETTINGS", "CURVED PRED 设置", "CURVED PRED 設定", "CURVED PRED 설정", "AJUSTES DE CURVED PRED", "RÉGLAGES CURVED PRED", "CURVED-PRED-EINSTELLUNGEN", "CONFIGURAÇÕES DO CURVED PRED", "IMPOSTAZIONI CURVED PRED" },
		{ "Мин. кручение (рад/с)", "Min. curve (rad/s)", "最小旋转（rad/s）", "最小カーブ量 (rad/s)", "최소 회전 (rad/s)", "Giro mín. (rad/s)", "Effet min. (rad/s)", "Min. Drall (rad/s)", "Giro mín. (rad/s)", "Effetto min. (rad/s)" },
		{ "Макс. кручение (рад/с)", "Max. curve (rad/s)", "最大旋转（rad/s）", "最大カーブ量 (rad/s)", "최대 회전 (rad/s)", "Giro máx. (rad/s)", "Effet max. (rad/s)", "Max. Drall (rad/s)", "Giro máx. (rad/s)", "Effetto max. (rad/s)" },
		{ "Сглаживание кручения", "Curve smoothing", "旋转平滑", "カーブの平滑化", "회전 스무딩", "Suavizado del giro", "Lissage de l'effet", "Drall-Glättung", "Suavização do giro", "Smussatura dell'effetto" },
		{ "Затухание кручения (1/с)", "Curve decay (1/s)", "旋转衰减（1/s）", "カーブの減衰 (1/s)", "회전 감쇠 (1/s)", "Amortiguación del giro (1/s)", "Amortissement de l'effet (1/s)", "Drall-Abklingen (1/s)", "Amortecimento do giro (1/s)", "Decadimento dell'effetto (1/s)" },
		{ "Отскок от земли", "Ground bounce", "地面反弹", "地面でのバウンド", "지면 바운스", "Rebote en el suelo", "Rebond au sol", "Abprall vom Boden", "Quique no chão", "Rimbalzo dal terreno" },
		{ "Lined — прямая линия по скорости мяча + гравитация. Curved — по истории позиций гнёт линию по дуге (кручёные удары), учитывает землю и отскок. Мин. кручение: чем меньше, тем чувствительнее.", "Lined — a straight line based on ball velocity + gravity. Curved — bends the line into an arc from position history (curved shots), accounting for ground and bounce. Min. curve: the lower, the more sensitive.", "Lined——按球速加重力画直线。Curved——根据位置历史将线弯成弧形（弧线球），并考虑地面与反弹。最小旋转：越小越灵敏。", "Lined — ボールの速度と重力による直線。Curved — 位置の履歴から弧を描いてラインを曲げます (カーブシュート)。地面とバウンドも考慮します。最小カーブ量: 小さいほど敏感になります。", "Lined — 공 속도와 중력에 따른 직선입니다. Curved — 위치 기록을 바탕으로 선을 호로 휘게 하며(커브 슛) 지면과 바운스를 고려합니다. 최소 회전: 작을수록 더 민감합니다.", "Lined — línea recta según la velocidad del balón + gravedad. Curved — curva la línea en arco según el historial de posiciones (tiros con efecto), teniendo en cuenta el suelo y el rebote. Giro mín.: cuanto menor, más sensible.", "Lined — ligne droite selon la vitesse du ballon + gravité. Curved — courbe la ligne en arc d'après l'historique des positions (tirs avec effet), en tenant compte du sol et du rebond. Effet min. : plus c'est bas, plus c'est sensible.", "Lined – gerade Linie nach Ballgeschwindigkeit + Schwerkraft. Curved – krümmt die Linie anhand der Positionshistorie zum Bogen (Curve-Schüsse), berücksichtigt Boden und Abprall. Min. Drall: je kleiner, desto empfindlicher.", "Lined — linha reta pela velocidade da bola + gravidade. Curved — dobra a linha em arco pelo histórico de posições (chutes com curva), considerando o chão e o quique. Giro mín.: quanto menor, mais sensível.", "Lined — linea retta secondo la velocità della palla + gravità. Curved — piega la linea ad arco in base allo storico delle posizioni (tiri a effetto), tenendo conto di terreno e rimbalzo. Effetto min.: più è basso, più è sensibile." },
		{ "КРАСНАЯ ЗОНА ЛИНИИ", "RED ZONE OF THE LINE", "线条红色区域", "ラインの赤ゾーン", "선의 레드 존", "ZONA ROJA DE LA LÍNEA", "ZONE ROUGE DE LA LIGNE", "ROTE ZONE DER LINIE", "ZONA VERMELHA DA LINHA", "ZONA ROSSA DELLA LINEA" },
		{ "Красная зона + таймер", "Red zone + timer", "红色区域 + 计时器", "赤ゾーン + タイマー", "레드 존 + 타이머", "Zona roja + temporizador", "Zone rouge + minuteur", "Rote Zone + Timer", "Zona vermelha + timer", "Zona rossa + timer" },
		{ "Показывать таймер", "Show timer", "显示计时器", "タイマーを表示", "타이머 표시", "Mostrar temporizador", "Afficher le minuteur", "Timer anzeigen", "Mostrar timer", "Mostra il timer" },
		{ "Высота зоны (студы)", "Zone height (studs)", "区域高度（格）", "ゾーンの高さ (スタッド)", "존 높이 (스터드)", "Altura de la zona (studs)", "Hauteur de la zone (studs)", "Höhe der Zone (Studs)", "Altura da zona (studs)", "Altezza della zona (studs)" },
		{ "Высота от земли (выкл = абсолютная Y)", "Height from ground (off = absolute Y)", "距地面高度（关 = 绝对 Y）", "地面からの高さ (OFF = 絶対Y)", "지면 기준 높이 (끄면 절대 Y)", "Altura desde el suelo (desact. = Y absoluta)", "Hauteur depuis le sol (OFF = Y absolu)", "Höhe über Boden (aus = absolutes Y)", "Altura em relação ao chão (desl. = Y absoluto)", "Altezza dal terreno (off = Y assoluta)" },
		{ "Цвет красной зоны", "Red zone color", "红色区域颜色", "赤ゾーンの色", "레드 존 색상", "Color de la zona roja", "Couleur de la zone rouge", "Farbe der roten Zone", "Cor da zona vermelha", "Colore della zona rossa" },
		{ "Часть линии ниже заданной высоты красится в цвет зоны, а рядом с её началом показывается таймер. Если мяч уже в зоне, таймер скрыт.", "The part of the line below the set height is painted in the zone color, and a timer is shown near its start. If the ball is already in the zone, the timer is hidden.", "线条低于设定高度的部分会染成区域颜色，起点附近显示计时器。若球已在区域内，则隐藏计时器。", "指定した高さより下のライン部分がゾーンの色に染まり、その始点の近くにタイマーが表示されます。ボールがすでにゾーン内にある場合、タイマーは非表示です。", "지정한 높이보다 낮은 선 구간이 존 색으로 칠해지고, 시작 지점 옆에 타이머가 표시됩니다. 공이 이미 존 안에 있으면 타이머는 숨겨집니다.", "La parte de la línea por debajo de la altura indicada se pinta del color de la zona y junto a su inicio se muestra un temporizador. Si el balón ya está en la zona, el temporizador se oculta.", "La partie de la ligne sous la hauteur définie prend la couleur de la zone, et un minuteur s'affiche près de son début. Si le ballon est déjà dans la zone, le minuteur est masqué.", "Der Teil der Linie unter der eingestellten Höhe wird in der Zonenfarbe gefärbt, und am Anfang davon erscheint ein Timer. Ist der Ball schon in der Zone, wird der Timer ausgeblendet.", "A parte da linha abaixo da altura definida é pintada com a cor da zona, e perto do início dela aparece um timer. Se a bola já estiver na zona, o timer fica oculto.", "La parte della linea sotto l'altezza impostata viene colorata col colore della zona e vicino al suo inizio compare un timer. Se la palla è già nella zona, il timer è nascosto." },
		{ "МЕТКА LastVector3", "LastVector3 MARKER", "LastVector3 标记", "LastVector3 マーカー", "LastVector3 마커", "MARCA LastVector3", "MARQUEUR LastVector3", "LastVector3-MARKIERUNG", "MARCA LastVector3", "MARCATORE LastVector3" },
		{ "Метка LastVector3 (сфера)", "LastVector3 marker (sphere)", "LastVector3 标记（球体）", "LastVector3 マーカー (球)", "LastVector3 마커 (구체)", "Marca LastVector3 (esfera)", "Marqueur LastVector3 (sphère)", "LastVector3-Markierung (Kugel)", "Marca LastVector3 (esfera)", "Marcatore LastVector3 (sfera)" },
		{ "Радиус метки", "Marker radius", "标记半径", "マーカーの半径", "마커 반경", "Radio de la marca", "Rayon du marqueur", "Radius der Markierung", "Raio da marca", "Raggio del marcatore" },
		{ "Цвет метки", "Marker color", "标记颜色", "マーカーの色", "마커 색상", "Color de la marca", "Couleur du marqueur", "Farbe der Markierung", "Cor da marca", "Colore del marcatore" },
		{ "КАМЕРА / FOV", "CAMERA / FOV", "镜头 / FOV", "カメラ / FOV", "카메라 / FOV", "CÁMARA / FOV", "CAMÉRA / FOV", "KAMERA / FOV", "CÂMERA / FOV", "TELECAMERA / FOV" },
		{ "FOV (макс. 120)", "FOV (max 120)", "FOV（最大 120）", "FOV (最大120)", "FOV (최대 120)", "FOV (máx. 120)", "FOV (max. 120)", "FOV (max. 120)", "FOV (máx. 120)", "FOV (max. 120)" },
		{ "Макс. дистанция камеры", "Max camera distance", "镜头最大距离", "カメラの最大距離", "최대 카메라 거리", "Distancia máx. de la cámara", "Distance max. de la caméra", "Max. Kameradistanz", "Distância máx. da câmera", "Distanza max. telecamera" },
		{ "Мин. дистанция камеры", "Min camera distance", "镜头最小距离", "カメラの最小距離", "최소 카메라 거리", "Distancia mín. de la cámara", "Distance min. de la caméra", "Min. Kameradistanz", "Distância mín. da câmera", "Distanza min. telecamera" },
		{ "Esp вкл/выкл", "Esp on/off", "Esp 开/关", "Esp ON/OFF", "Esp 켜기/끄기", "Esp sí/no", "Esp ON/OFF", "Esp an/aus", "Esp lig./desl.", "Esp on/off" },
		{ "Скиллы вкл/выкл", "Skills on/off", "技能 开/关", "スキル ON/OFF", "스킬 켜기/끄기", "Skills sí/no", "Skills ON/OFF", "Skills an/aus", "Skills lig./desl.", "Skill on/off" },
		{ "Предикция вкл/выкл", "Prediction on/off", "预判 开/关", "予測 ON/OFF", "예측 켜기/끄기", "Predicción sí/no", "Prédiction ON/OFF", "Vorhersage an/aus", "Previsão lig./desl.", "Predizione on/off" },
		{ "Метка LastVector3 вкл/выкл", "LastVector3 marker on/off", "LastVector3 标记 开/关", "LastVector3 マーカー ON/OFF", "LastVector3 마커 켜기/끄기", "Marca LastVector3 sí/no", "Marqueur LastVector3 ON/OFF", "LastVector3-Markierung an/aus", "Marca LastVector3 lig./desl.", "Marcatore LastVector3 on/off" },
		{ "Клавиши панели (M и переключатель курсора) занять нельзя. Если одна клавиша занята под другое действие здесь, оно очистится.", "Panel keys (M and the cursor toggle) cannot be taken. If a key is taken for another action here, that action is cleared.", "面板按键（M 和光标切换键）无法占用。若某个按键被此处的其他操作占用，该操作会被清除。", "パネルのキー (Mとカーソル切替) は割り当てできません。ここで他の操作に使われているキーを割り当てると、その操作はクリアされます。", "패널 키(M과 커서 전환 키)는 지정할 수 없습니다. 다른 동작에 쓰이던 키를 여기에 지정하면 그 동작의 바인드는 해제됩니다.", "Las teclas del panel (M y el interruptor del cursor) no se pueden asignar. Si una tecla ya está asignada a otra acción aquí, esa acción se borrará.", "Les touches du panneau (M et le basculement du curseur) ne peuvent pas être assignées. Si une touche est déjà prise par une autre action ici, celle-ci sera effacée.", "Die Panel-Tasten (M und Cursor-Umschalter) können nicht belegt werden. Wird eine Taste hier für eine andere Aktion belegt, wird die alte Belegung gelöscht.", "As teclas do painel (M e o alternador de cursor) não podem ser usadas. Se uma tecla for usada aqui para outra ação, a anterior será limpa.", "I tasti del pannello (M e l'interruttore del cursore) non possono essere assegnati. Se un tasto viene assegnato qui a un'altra azione, quella precedente viene azzerata." },
		{ "Скорость (рад/с)", "Speed (rad/s)", "速度（rad/s）", "速度 (rad/s)", "속도 (rad/s)", "Velocidad (rad/s)", "Vitesse (rad/s)", "Geschwindigkeit (rad/s)", "Velocidade (rad/s)", "Velocità (rad/s)" },
		{ "Пока Spin включён, он перехватывает поворот персонажа (конфликтует с Lock-On и режимами Troll Pack).", "While Spin is on, it overrides the character's rotation (conflicts with Lock-On and Troll Pack modes).", "Spin 开启时会接管角色转向（与 Lock-On 及 Troll Pack 模式冲突）。", "Spin が有効な間はキャラクターの回転を乗っ取ります (Lock-On や Troll Pack のモードと競合します)。", "Spin이 켜져 있는 동안 캐릭터의 회전을 가로챕니다(Lock-On 및 Troll Pack 모드와 충돌).", "Mientras Spin está activo, intercepta el giro del personaje (entra en conflicto con Lock-On y los modos de Troll Pack).", "Tant que Spin est activé, il prend le contrôle de la rotation du personnage (conflit avec Lock-On et les modes Troll Pack).", "Solange Spin aktiv ist, übernimmt es die Drehung des Charakters (Konflikt mit Lock-On und den Troll-Pack-Modi).", "Enquanto o Spin está ativo, ele intercepta a rotação do personagem (conflita com o Lock-On e os modos do Troll Pack).", "Finché Spin è attivo, prende il controllo della rotazione del personaggio (è in conflitto con Lock-On e le modalità Troll Pack)." },
		{ "DANCE / АНИМАЦИЯ", "DANCE / ANIMATION", "DANCE / 动画", "DANCE / アニメーション", "DANCE / 애니메이션", "DANCE / ANIMACIÓN", "DANCE / ANIMATION", "DANCE / ANIMATION", "DANCE / ANIMAÇÃO", "DANCE / ANIMAZIONE" },
		{ "Пауза между эмоутами (сек)", "Pause between emotes (s)", "表情动作间隔（s）", "エモート間の間隔 (秒)", "이모트 간격 (초)", "Pausa entre emotes (s)", "Pause entre les emotes (s)", "Pause zwischen Emotes (s)", "Pausa entre emotes (s)", "Pausa tra le emote (s)" },
		{ "Своя анимация (по ID)", "Custom animation (by ID)", "自定义动画（按 ID）", "独自アニメーション (ID指定)", "커스텀 애니메이션 (ID로)", "Animación propia (por ID)", "Animation perso (par ID)", "Eigene Animation (per ID)", "Animação própria (por ID)", "Animazione personalizzata (per ID)" },
		{ "число", "number", "数字", "数値", "숫자", "número", "nombre", "Zahl", "número", "numero" },
		{ "ID анимации", "Animation ID", "动画 ID", "アニメーションID", "애니메이션 ID", "ID de animación", "ID de l'animation", "Animations-ID", "ID da animação", "ID animazione" },
		{ "Скорость анимации", "Animation speed", "动画速度", "アニメーション速度", "애니메이션 속도", "Velocidad de animación", "Vitesse de l'animation", "Animationsgeschwindigkeit", "Velocidade da animação", "Velocità animazione" },
		{ "Эмоуты работают только если в игре стоит стандартный Animate и персонаж стоит на месте. Своя анимация загрузится, только если ID доступен этой игре (обычно анимации от Roblox).", "Emotes only work if the game uses the standard Animate and the character is standing still. A custom animation will load only if the ID is available to this game (usually Roblox animations).", "表情动作仅在游戏使用默认 Animate 且角色站立不动时有效。自定义动画只有在该游戏可使用此 ID 时才会加载（通常是 Roblox 官方动画）。", "エモートは、ゲームに標準の Animate があり、キャラクターが立ち止まっている時だけ動作します。独自アニメーションは、そのIDがこのゲームで使える場合のみ読み込まれます (通常は Roblox 公式のアニメーション)。", "이모트는 게임에 기본 Animate가 있고 캐릭터가 서 있을 때만 작동합니다. 커스텀 애니메이션은 이 게임에서 ID를 사용할 수 있을 때만 로드됩니다(보통 Roblox 제공 애니메이션).", "Los emotes solo funcionan si el juego tiene el Animate estándar y el personaje está quieto. La animación propia solo se cargará si el ID está disponible en este juego (normalmente animaciones de Roblox).", "Les emotes ne fonctionnent que si le jeu utilise l'Animate standard et que le personnage reste immobile. Une animation perso ne se charge que si l'ID est accessible à ce jeu (en général les animations Roblox).", "Emotes funktionieren nur, wenn im Spiel das Standard-Animate vorhanden ist und der Charakter stillsteht. Die eigene Animation lädt nur, wenn die ID in diesem Spiel verfügbar ist (meist Animationen von Roblox).", "Os emotes só funcionam se o jogo tiver o Animate padrão e o personagem estiver parado. A animação própria só carrega se o ID estiver disponível neste jogo (geralmente animações da Roblox).", "Le emote funzionano solo se nel gioco c'è l'Animate standard e il personaggio sta fermo. L'animazione personalizzata si carica solo se l'ID è disponibile per questo gioco (di solito animazioni di Roblox)." },
		{ "Следовать за игроком", "Follow player", "跟随玩家", "プレイヤーを追従", "플레이어 따라가기", "Seguir a un jugador", "Suivre un joueur", "Spieler folgen", "Seguir jogador", "Segui il giocatore" },
		{ "ник + Enter", "name + Enter", "昵称 + Enter", "ニックネーム + Enter", "닉네임 + Enter", "nick + Enter", "pseudo + Enter", "Name + Enter", "nick + Enter", "nick + Enter" },
		{ "Ник игрока", "Player name", "玩家昵称", "プレイヤーのニックネーム", "플레이어 닉네임", "Nick del jugador", "Pseudo du joueur", "Spielername", "Nick do jogador", "Nick del giocatore" },
		{ "Цель: нет", "Target: none", "目标：无", "ターゲット: なし", "목표: 없음", "Objetivo: ninguno", "Cible : aucune", "Ziel: keins", "Alvo: nenhum", "Bersaglio: nessuno" },
		{ "Взять ближайшего игрока", "Pick nearest player", "选取最近的玩家", "最寄りのプレイヤーを選ぶ", "가장 가까운 플레이어 선택", "Elegir al jugador más cercano", "Prendre le joueur le plus proche", "Nächsten Spieler wählen", "Pegar o jogador mais próximo", "Prendi il giocatore più vicino" },
		{ "Другие увидят орбиту, только если сервер отдал тебе физику мяча (обычно когда ты рядом с ним). Иначе мяч двигается только у тебя на экране.", "Others will see the orbit only if the server gave you ball physics ownership (usually when you are near it). Otherwise the ball moves only on your screen.", "只有服务器把球的物理权限交给你（通常是你在球附近时），其他人才能看到环绕轨道。否则球只在你的屏幕上移动。", "他のプレイヤーに軌道が見えるのは、サーバーがボールの物理演算をあなたに渡している時 (通常はボールの近くにいる時) だけです。そうでない場合、ボールはあなたの画面上でのみ動きます。", "서버가 공의 물리 권한을 넘겨준 경우(보통 공 근처에 있을 때)에만 다른 플레이어에게 궤도가 보입니다. 아니면 공은 내 화면에서만 움직입니다.", "Los demás verán la órbita solo si el servidor te ha dado la física del balón (normalmente cuando estás cerca de él). Si no, el balón se mueve solo en tu pantalla.", "Les autres ne verront l'orbite que si le serveur t'a donné la physique du ballon (en général quand tu es près de lui). Sinon, le ballon ne bouge que sur ton écran.", "Andere sehen die Umlaufbahn nur, wenn der Server dir die Ballphysik übergeben hat (meist wenn du in der Nähe bist). Sonst bewegt sich der Ball nur auf deinem Bildschirm.", "Os outros só verão a órbita se o servidor tiver dado a você a física da bola (geralmente quando você está perto dela). Caso contrário, a bola só se move na sua tela.", "Gli altri vedranno l'orbita solo se il server ti ha ceduto la fisica della palla (di solito quando le sei vicino). Altrimenti la palla si muove solo sul tuo schermo." },
		{ " зашёл", " joined", " 进入了游戏", " が参加", " 입장", " se unió", " est arrivé", " ist beigetreten", " entrou", " è entrato" },
		{ " вышел", " left", " 离开了游戏", " が退出", " 퇴장", " salió", " est parti", " hat verlassen", " saiu", " è uscito" },
		{ " рядом", " is nearby", " 在附近", " が近くにいます", " 근처에 있음", " está cerca", " est proche", " ist in der Nähe", " está perto", " è vicino" },
		{ "число или rbxassetid://…", "number or rbxassetid://…", "数字或 rbxassetid://…", "数値 または rbxassetid://…", "숫자 또는 rbxassetid://…", "número o rbxassetid://…", "nombre ou rbxassetid://…", "Zahl oder rbxassetid://…", "número ou rbxassetid://…", "numero o rbxassetid://…" },
		{ "Свой звук (ID или путь)", "Custom sound (ID or path)", "自定义声音（ID 或路径）", "独自サウンド (IDまたはパス)", "커스텀 사운드 (ID 또는 경로)", "Sonido propio (ID o ruta)", "Son perso (ID ou chemin)", "Eigener Sound (ID oder Pfad)", "Som próprio (ID ou caminho)", "Suono personalizzato (ID o percorso)" },
		{ "Вход / выход игроков", "Players joining / leaving", "玩家进入 / 离开", "プレイヤーの入退出", "플레이어 입장 / 퇴장", "Entrada / salida de jugadores", "Arrivées / départs des joueurs", "Beitritt / Verlassen von Spielern", "Entrada / saída de jogadores", "Entrata / uscita dei giocatori" },
		{ "Игрок подошёл близко", "Player came close", "玩家靠近", "プレイヤーが近づいた", "플레이어가 가까이 옴", "Un jugador se acercó", "Un joueur s'est approché", "Spieler ist nah herangekommen", "Jogador chegou perto", "Un giocatore si è avvicinato" },
		{ "Радиус «близко» (студы)", "“Close” radius (studs)", "“靠近”半径（格）", "「近く」の半径 (スタッド)", "'가까이' 반경 (스터드)", "Radio de «cerca» (studs)", "Rayon « proche » (studs)", "Radius „in der Nähe“ (Studs)", "Raio de «perto» (studs)", "Raggio «vicino» (studs)" },
		{ "Пустое поле звука возвращает стандартный сигнал. Пользовательский звук должен быть доступен в этой игре, иначе он не проиграется.", "An empty sound field restores the default alert. A custom sound must be available in this game, otherwise it will not play.", "声音输入框留空则恢复默认提示音。自定义声音必须在该游戏中可用，否则无法播放。", "サウンド欄を空にすると標準の通知音に戻ります。独自サウンドはこのゲームで使用可能である必要があり、そうでないと再生されません。", "사운드 입력란을 비우면 기본 알림음으로 돌아갑니다. 커스텀 사운드는 이 게임에서 사용할 수 있어야 하며, 아니면 재생되지 않습니다.", "Si dejas el campo de sonido vacío, vuelve la señal estándar. El sonido personalizado debe estar disponible en este juego; si no, no se reproducirá.", "Si le champ du son est vide, le signal standard est rétabli. Un son personnalisé doit être accessible dans ce jeu, sinon il ne sera pas joué.", "Ein leeres Soundfeld stellt das Standardsignal wieder her. Ein eigener Sound muss in diesem Spiel verfügbar sein, sonst wird er nicht abgespielt.", "Com o campo de som vazio, volta o sinal padrão. O som personalizado precisa estar disponível neste jogo, senão não toca.", "Con il campo del suono vuoto viene ripristinato il segnale standard. Il suono personalizzato deve essere disponibile in questo gioco, altrimenti non verrà riprodotto." },
		{ "Glider (планер)", "Glider (glide)", "Glider（滑翔）", "Glider (グライダー)", "Glider (글라이더)", "Glider (planeador)", "Glider (planeur)", "Glider (Gleiter)", "Glider (planador)", "Glider (aliante)" },
		{ "Mingle (карусель)", "Mingle (carousel)", "Mingle（旋转木马）", "Mingle (メリーゴーランド)", "Mingle (회전목마)", "Mingle (carrusel)", "Mingle (carrousel)", "Mingle (Karussell)", "Mingle (carrossel)", "Mingle (giostra)" },
		{ "Lift Up (вверх)", "Lift Up (upward)", "Lift Up（上升）", "Lift Up (上昇)", "Lift Up (위로)", "Lift Up (hacia arriba)", "Lift Up (vers le haut)", "Lift Up (nach oben)", "Lift Up (para cima)", "Lift Up (verso l'alto)" },
		{ "Spin Lift (вверх + кручение)", "Spin Lift (upward + spin)", "Spin Lift（上升 + 旋转）", "Spin Lift (上昇 + 回転)", "Spin Lift (위로 + 회전)", "Spin Lift (arriba + giro)", "Spin Lift (haut + rotation)", "Spin Lift (nach oben + Drehung)", "Spin Lift (para cima + giro)", "Spin Lift (su + rotazione)" },
		{ "Immovable (статуя)", "Immovable (statue)", "Immovable（雕像）", "Immovable (彫像)", "Immovable (조각상)", "Immovable (estatua)", "Immovable (statue)", "Immovable (Statue)", "Immovable (estátua)", "Immovable (statua)" },
		{ "Random Wander (носит по карте)", "Random Wander (drifts around the map)", "Random Wander（在地图上乱逛）", "Random Wander (マップ中を連れ回す)", "Random Wander (맵을 떠돌기)", "Random Wander (te pasea por el mapa)", "Random Wander (balade sur la map)", "Random Wander (treibt über die Karte)", "Random Wander (leva pelo mapa)", "Random Wander (ti porta in giro per la mappa)" },
		{ "Noclip (сквозь объекты)", "Noclip (through objects)", "Noclip（穿墙）", "Noclip (オブジェクトをすり抜け)", "Noclip (물체 통과)", "Noclip (atravesar objetos)", "Noclip (à travers les objets)", "Noclip (durch Objekte)", "Noclip (atravessar objetos)", "Noclip (attraverso gli oggetti)" },
		{ "Клик = телепорт в точку", "Click = teleport to point", "点击 = 传送到该点", "クリックでその地点にテレポート", "클릭 = 해당 지점으로 순간이동", "Clic = teletransporte al punto", "Clic = téléportation au point", "Klick = Teleport zum Punkt", "Clique = teleporte até o ponto", "Clic = teletrasporto al punto" },
		{ "Враг не найден", "Enemy not found", "未找到敌人", "敵が見つかりません", "적을 찾을 수 없음", "Enemigo no encontrado", "Ennemi introuvable", "Gegner nicht gefunden", "Inimigo não encontrado", "Nemico non trovato" },
		{ "Выключи Bankai, чтобы сменить Anchor", "Turn off Bankai to change Anchor", "请先关闭 Bankai，再更换 Anchor", "Anchor を変更するには Bankai をOFFにしてください", "Anchor를 바꾸려면 Bankai를 끄세요", "Desactiva Bankai para cambiar Anchor", "Désactive Bankai pour changer Anchor", "Schalte Bankai aus, um Anchor zu wechseln", "Desative o Bankai para trocar o Anchor", "Disattiva Bankai per cambiare Anchor" },
		{ "ТП", "TP", "TP", "TP", "TP", "TP", "TP", "TP", "TP", "TP" },
		{ "ТП: точка сохранена", "TP: point saved", "TP：已保存位置", "TP: 地点を保存しました", "TP: 지점 저장됨", "TP: punto guardado", "TP : point enregistré", "TP: Punkt gespeichert", "TP: ponto salvo", "TP: punto salvato" },
		{ "ТП: сначала сохрани точку", "TP: save a point first", "TP：请先保存位置", "TP: 先に地点を保存してください", "TP: 먼저 지점을 저장하세요", "TP: guarda primero un punto", "TP : enregistre d'abord un point", "TP: Speichere zuerst einen Punkt", "TP: salve um ponto primeiro", "TP: salva prima un punto" },
		{ "Это чужой внешний скрипт. Нажми ещё раз за 5 сек, чтобы загрузить", "This is someone else's external script. Press again within 5 s to load it", "这是他人的外部脚本。5 秒内再按一次即可加载", "これは他人の外部スクリプトです。読み込むには5秒以内にもう一度押してください", "외부 스크립트입니다. 불러오려면 5초 안에 한 번 더 누르세요", "Es un script externo de terceros. Vuelve a pulsar en 5 s para cargarlo", "Ceci est un script externe tiers. Appuie encore une fois dans les 5 s pour le charger", "Das ist ein fremdes externes Skript. Drücke innerhalb von 5 s erneut, um es zu laden", "Este é um script externo de terceiros. Pressione de novo em 5 s para carregar", "Questo è uno script esterno di terzi. Premi di nuovo entro 5 s per caricarlo" },
		{ "Загружаю Universal Troll…", "Loading Universal Troll…", "正在加载 Universal Troll…", "Universal Troll を読み込み中…", "Universal Troll 불러오는 중…", "Cargando Universal Troll…", "Chargement de Universal Troll…", "Lade Universal Troll…", "Carregando Universal Troll…", "Caricamento di Universal Troll…" },
		{ "Не загрузился (нужен executor с loadstring / HttpGet)", "Failed to load (needs an executor with loadstring / HttpGet)", "加载失败（需要支持 loadstring / HttpGet 的 executor）", "読み込めませんでした (loadstring / HttpGet 対応の executor が必要です)", "불러오지 못함 (loadstring / HttpGet을 지원하는 executor 필요)", "No se cargó (hace falta un executor con loadstring / HttpGet)", "Échec du chargement (il faut un executor avec loadstring / HttpGet)", "Laden fehlgeschlagen (benötigt einen Executor mit loadstring / HttpGet)", "Falha ao carregar (precisa de executor com loadstring / HttpGet)", "Caricamento non riuscito (serve un executor con loadstring / HttpGet)" },
		{ "TROLL PACK: НАСТРОЙКИ", "TROLL PACK: SETTINGS", "TROLL PACK：设置", "TROLL PACK: 設定", "TROLL PACK: 설정", "TROLL PACK: AJUSTES", "TROLL PACK : RÉGLAGES", "TROLL PACK: EINSTELLUNGEN", "TROLL PACK: CONFIGURAÇÕES", "TROLL PACK: IMPOSTAZIONI" },
		{ "Скорость (полёты / Flash / Wander)", "Speed (flights / Flash / Wander)", "速度（飞行 / Flash / Wander）", "速度 (飛行 / Flash / Wander)", "속도 (비행 / Flash / Wander)", "Velocidad (vuelos / Flash / Wander)", "Vitesse (vols / Flash / Wander)", "Geschwindigkeit (Flüge / Flash / Wander)", "Velocidade (voos / Flash / Wander)", "Velocità (voli / Flash / Wander)" },
		{ "Loong: высота блока", "Loong: block height", "Loong：方块高度", "Loong: ブロックの高さ", "Loong: 블록 높이", "Loong: altura del bloque", "Loong : hauteur du bloc", "Loong: Blockhöhe", "Loong: altura do bloco", "Loong: altezza del blocco" },
		{ "Mingle: радиус", "Mingle: radius", "Mingle：半径", "Mingle: 半径", "Mingle: 반경", "Mingle: radio", "Mingle : rayon", "Mingle: Radius", "Mingle: raio", "Mingle: raggio" },
		{ "Mingle: скорость", "Mingle: speed", "Mingle：速度", "Mingle: 速度", "Mingle: 속도", "Mingle: velocidad", "Mingle : vitesse", "Mingle: Geschwindigkeit", "Mingle: velocidade", "Mingle: velocità" },
		{ "Bankai: радиус", "Bankai: radius", "Bankai：半径", "Bankai: 半径", "Bankai: 반경", "Bankai: radio", "Bankai : rayon", "Bankai: Radius", "Bankai: raio", "Bankai: raggio" },
		{ "Bankai: задержка (сек)", "Bankai: delay (s)", "Bankai：延迟（s）", "Bankai: 遅延 (秒)", "Bankai: 지연 (초)", "Bankai: retraso (s)", "Bankai : délai (s)", "Bankai: Verzögerung (s)", "Bankai: atraso (s)", "Bankai: ritardo (s)" },
		{ "Lift: скорость", "Lift: speed", "Lift：速度", "Lift: 速度", "Lift: 속도", "Lift: velocidad", "Lift : vitesse", "Lift: Geschwindigkeit", "Lift: velocidade", "Lift: velocità" },
		{ "Dash: сила", "Dash: power", "Dash：力度", "Dash: 強さ", "Dash: 힘", "Dash: fuerza", "Dash : puissance", "Dash: Stärke", "Dash: força", "Dash: potenza" },
		{ "TROLL PACK: РЕЖИМЫ", "TROLL PACK: MODES", "TROLL PACK：模式", "TROLL PACK: モード", "TROLL PACK: 모드", "TROLL PACK: MODOS", "TROLL PACK : MODES", "TROLL PACK: MODI", "TROLL PACK: MODOS", "TROLL PACK: MODALITÀ" },
		{ "Полёты, Loong, Mingle, Bankai, Lift, Immovable и Wander выключают друг друга. Noclip, Double Jump, TP Tool, Lag Switch и Flash работают вместе с чем угодно. Полёт: WASD + Space (вверх), LeftCtrl / LeftShift (вниз). Для Wander лучше включить Noclip.", "Flights, Loong, Mingle, Bankai, Lift, Immovable and Wander turn each other off. Noclip, Double Jump, TP Tool, Lag Switch and Flash work together with anything. Flight: WASD + Space (up), LeftCtrl / LeftShift (down). For Wander it is better to enable Noclip.", "飞行、Loong、Mingle、Bankai、Lift、Immovable 和 Wander 互斥。Noclip、Double Jump、TP Tool、Lag Switch 和 Flash 可与任意模式同时使用。飞行：WASD + Space（上升），LeftCtrl / LeftShift（下降）。使用 Wander 时建议开启 Noclip。", "飛行、Loong、Mingle、Bankai、Lift、Immovable、Wander は互いに排他です。Noclip、Double Jump、TP Tool、Lag Switch、Flash は他のどれとも併用できます。飛行: WASD + Space (上昇)、LeftCtrl / LeftShift (下降)。Wander は Noclip をONにするのがおすすめです。", "비행, Loong, Mingle, Bankai, Lift, Immovable, Wander는 서로 동시에 켤 수 없습니다. Noclip, Double Jump, TP Tool, Lag Switch, Flash는 무엇과도 함께 작동합니다. 비행: WASD + Space(위), LeftCtrl / LeftShift(아래). Wander에는 Noclip을 켜는 것이 좋습니다.", "Los vuelos, Loong, Mingle, Bankai, Lift, Immovable y Wander se desactivan entre sí. Noclip, Double Jump, TP Tool, Lag Switch y Flash funcionan junto con cualquier otro. Vuelo: WASD + Space (subir), LeftCtrl / LeftShift (bajar). Para Wander es mejor activar Noclip.", "Les vols, Loong, Mingle, Bankai, Lift, Immovable et Wander se désactivent mutuellement. Noclip, Double Jump, TP Tool, Lag Switch et Flash fonctionnent avec n'importe quoi. Vol : WASD + Space (monter), LeftCtrl / LeftShift (descendre). Pour Wander, mieux vaut activer Noclip.", "Flüge, Loong, Mingle, Bankai, Lift, Immovable und Wander schalten sich gegenseitig aus. Noclip, Double Jump, TP Tool, Lag Switch und Flash funktionieren mit allem zusammen. Flug: WASD + Space (hoch), LeftCtrl / LeftShift (runter). Für Wander am besten Noclip aktivieren.", "Voos, Loong, Mingle, Bankai, Lift, Immovable e Wander se desativam mutuamente. Noclip, Double Jump, TP Tool, Lag Switch e Flash funcionam junto com qualquer coisa. Voo: WASD + Space (subir), LeftCtrl / LeftShift (descer). Para o Wander, é melhor ativar o Noclip.", "Voli, Loong, Mingle, Bankai, Lift, Immovable e Wander si disattivano a vicenda. Noclip, Double Jump, TP Tool, Lag Switch e Flash funzionano insieme a qualsiasi altra cosa. Volo: WASD + Space (su), LeftCtrl / LeftShift (giù). Per Wander è meglio attivare Noclip." },
		{ "TROLL PACK: ДЕЙСТВИЯ", "TROLL PACK: ACTIONS", "TROLL PACK：操作", "TROLL PACK: アクション", "TROLL PACK: 동작", "TROLL PACK: ACCIONES", "TROLL PACK : ACTIONS", "TROLL PACK: AKTIONEN", "TROLL PACK: AÇÕES", "TROLL PACK: AZIONI" },
		{ "Anchor (точка для Bankai)", "Anchor (point for Bankai)", "Anchor（Bankai 的定位点）", "Anchor (Bankai用の地点)", "Anchor (Bankai 기준점)", "Anchor (punto para Bankai)", "Anchor (point pour Bankai)", "Anchor (Punkt für Bankai)", "Anchor (ponto para o Bankai)", "Anchor (punto per Bankai)" },
		{ "Explosion (взрыв)", "Explosion (blast)", "Explosion（爆炸）", "Explosion (爆発)", "Explosion (폭발)", "Explosion (explosión)", "Explosion (souffle)", "Explosion (Sprengung)", "Explosion (explosão)", "Explosion (esplosione)" },
		{ "Wind (сдуло ветром)", "Wind (blown away)", "Wind（被风吹飞）", "Wind (風で吹き飛ばす)", "Wind (바람에 날려감)", "Wind (te lleva el viento)", "Wind (emporté par le vent)", "Wind (vom Wind weggeweht)", "Wind (levado pelo vento)", "Wind (spazzato via dal vento)" },
		{ "Goku Dodge (за спину врага)", "Goku Dodge (behind the enemy)", "Goku Dodge（闪到敌人背后）", "Goku Dodge (敵の背後へ)", "Goku Dodge (적 뒤로)", "Goku Dodge (a la espalda del enemigo)", "Goku Dodge (dans le dos de l'ennemi)", "Goku Dodge (hinter den Gegner)", "Goku Dodge (atrás do inimigo)", "Goku Dodge (dietro al nemico)" },
		{ "Air Jump (прыжок в воздухе)", "Air Jump (mid-air jump)", "Air Jump（空中跳跃）", "Air Jump (空中ジャンプ)", "Air Jump (공중 점프)", "Air Jump (salto en el aire)", "Air Jump (saut en l'air)", "Air Jump (Sprung in der Luft)", "Air Jump (pulo no ar)", "Air Jump (salto in aria)" },
		{ "ТП: сохранить точку", "TP: save point", "TP：保存位置", "TP: 地点を保存", "TP: 지점 저장", "TP: guardar punto", "TP : enregistrer le point", "TP: Punkt speichern", "TP: salvar ponto", "TP: salva punto" },
		{ "ТП: телепорт на точку", "TP: teleport to point", "TP：传送到位置", "TP: 保存地点へテレポート", "TP: 지점으로 순간이동", "TP: teletransportar al punto", "TP : se téléporter au point", "TP: zum Punkt teleportieren", "TP: teleportar ao ponto", "TP: teletrasporto al punto" },
		{ "ВНЕШНИЕ СКРИПТЫ", "EXTERNAL SCRIPTS", "外部脚本", "外部スクリプト", "외부 스크립트", "SCRIPTS EXTERNOS", "SCRIPTS EXTERNES", "EXTERNE SKRIPTE", "SCRIPTS EXTERNOS", "SCRIPT ESTERNI" },
		{ "Universal Troll (внешний, 2 клика)", "Universal Troll (external, 2 clicks)", "Universal Troll（外部，点击 2 次）", "Universal Troll (外部、2クリック)", "Universal Troll (외부, 2클릭)", "Universal Troll (externo, 2 clics)", "Universal Troll (externe, 2 clics)", "Universal Troll (extern, 2 Klicks)", "Universal Troll (externo, 2 cliques)", "Universal Troll (esterno, 2 clic)" },
		{ "Universal Troll грузит чужой код с GitHub и запускает его с твоими правами. Автор может изменить файл в любой момент.", "Universal Troll loads someone else's code from GitHub and runs it with your permissions. The author can change the file at any time.", "Universal Troll 会从 GitHub 加载他人的代码，并以你的权限运行。作者随时可能修改该文件。", "Universal Troll は GitHub から他人のコードを読み込み、あなたの権限で実行します。作者はいつでもファイルを変更できます。", "Universal Troll은 GitHub에서 타인의 코드를 불러와 내 권한으로 실행합니다. 작성자가 언제든 파일을 바꿀 수 있습니다.", "Universal Troll carga código de terceros desde GitHub y lo ejecuta con tus permisos. El autor puede cambiar el archivo en cualquier momento.", "Universal Troll charge du code tiers depuis GitHub et l'exécute avec tes droits. L'auteur peut modifier le fichier à tout moment.", "Universal Troll lädt fremden Code von GitHub und führt ihn mit deinen Rechten aus. Der Autor kann die Datei jederzeit ändern.", "O Universal Troll carrega código de terceiros do GitHub e o executa com as suas permissões. O autor pode alterar o arquivo a qualquer momento.", "Universal Troll carica codice di terzi da GitHub e lo esegue con i tuoi permessi. L'autore può modificare il file in qualsiasi momento." },
		{ "Клавиша Dash", "Dash key", "Dash 按键", "Dash キー", "Dash 키", "Tecla de Dash", "Touche Dash", "Dash-Taste", "Tecla Dash", "Tasto Dash" },
		{ "Клавиша Goku Dodge", "Goku Dodge key", "Goku Dodge 按键", "Goku Dodge キー", "Goku Dodge 키", "Tecla de Goku Dodge", "Touche Goku Dodge", "Goku-Dodge-Taste", "Tecla Goku Dodge", "Tasto Goku Dodge" },
		{ "Клавиша Frontflip", "Frontflip key", "Frontflip 按键", "Frontflip キー", "Frontflip 키", "Tecla de Frontflip", "Touche Frontflip", "Frontflip-Taste", "Tecla Frontflip", "Tasto Frontflip" },
		{ "Клавиша Backflip", "Backflip key", "Backflip 按键", "Backflip キー", "Backflip 키", "Tecla de Backflip", "Touche Backflip", "Backflip-Taste", "Tecla Backflip", "Tasto Backflip" },
		{ "Клавиша Air Jump", "Air Jump key", "Air Jump 按键", "Air Jump キー", "Air Jump 키", "Tecla de Air Jump", "Touche Air Jump", "Air-Jump-Taste", "Tecla Air Jump", "Tasto Air Jump" },
		{ "Клавиша ТП: сохранить", "TP key: save", "TP：保存按键", "TP: 保存キー", "TP 키: 저장", "Tecla de TP: guardar", "Touche TP : enregistrer", "Taste TP: speichern", "Tecla TP: salvar", "Tasto TP: salva" },
		{ "Клавиша ТП: телепорт", "TP key: teleport", "TP：传送按键", "TP: テレポートキー", "TP 키: 순간이동", "Tecla de TP: teletransportar", "Touche TP : téléporter", "Taste TP: teleportieren", "Tecla TP: teleportar", "Tasto TP: teletrasporto" },
		{ "Клик по кнопке, потом клавиша. Esc / Backspace — очистить.", "Click the button, then press a key. Esc / Backspace — clear.", "先点击按钮，再按键。Esc / Backspace — 清除。", "ボタンをクリックしてからキーを押します。Esc / Backspace でクリア。", "버튼을 클릭한 뒤 키를 누르세요. Esc / Backspace — 해제.", "Clic en el botón y luego una tecla. Esc / Backspace — borrar.", "Clique sur le bouton, puis appuie sur une touche. Esc / Backspace — effacer.", "Auf die Schaltfläche klicken, dann die Taste drücken. Esc / Backspace – löschen.", "Clique no botão e depois pressione a tecla. Esc / Backspace — limpar.", "Clicca sul pulsante, poi premi un tasto. Esc / Backspace — cancella." },
		{ "Смотрю: ", "Spectating: ", "观战中: ", "観戦中: ", "관전 중: ", "Observando: ", "Je regarde : ", "Beobachte: ", "Observando: ", "Osservo: " },
		{ "Не наблюдаю", "Not spectating", "未在观战", "観戦していません", "관전 안 함", "Sin observar", "Pas de spectate", "Keine Beobachtung", "Não está observando", "Nessuna osservazione" },
		{ "Анимация остановлена (обычные эмоуты заканчиваются, когда ты двигаешься).", "Animation stopped (regular emotes end when you move).", "动画已停止（普通表情动作会在你移动时结束）。", "アニメーションを停止しました (通常のエモートは移動すると終了します)。", "애니메이션이 중지되었습니다(일반 이모트는 움직이면 끝납니다).", "Animación detenida (los emotes normales terminan cuando te mueves).", "Animation arrêtée (les emotes normales s'arrêtent quand tu bouges).", "Animation gestoppt (normale Emotes enden, wenn du dich bewegst).", "Animação parada (emotes comuns terminam quando você se move).", "Animazione fermata (le emote normali terminano quando ti muovi)." },
		{ " (ID недоступен в этой игре?)", " (ID unavailable in this game?)", " (该游戏中 ID 不可用？)", " を読み込めませんでした (このゲームでIDが使用不可?)", " 로드 실패 (이 게임에서 ID를 사용할 수 없나요?)", " (¿ID no disponible en este juego?)", " (ID indisponible dans ce jeu ?)", " (ID in diesem Spiel nicht verfügbar?)", " (ID indisponível neste jogo?)", " (ID non disponibile in questo gioco?)" },
		{ "Не удалось загрузить анимацию ", "Failed to load animation ", "无法加载动画 ", "アニメーション ", "애니메이션 ", "No se pudo cargar la animación ", "Impossible de charger l'animation ", "Animation konnte nicht geladen werden: ", "Falha ao carregar a animação ", "Impossibile caricare l'animazione " },
		{ "» недоступен в этой игре.", "” is unavailable in this game.", "” 在该游戏中不可用。", "」はこのゲームでは使えません。", "' — 이 게임에서 사용할 수 없습니다.", "» no está disponible en este juego.", " » indisponible dans ce jeu.", "“ ist in diesem Spiel nicht verfügbar.", "» indisponível neste jogo.", "» non è disponibile in questo gioco." },
		{ "Эмоут «", "Emote “", "表情动作 “", "エモート「", "이모트 '", "Emote «", "Emote « ", "Emote „", "Emote «", "Emote «" },
		{ "Играет: ", "Playing: ", "播放中: ", "再生中: ", "재생 중: ", "Reproduciendo: ", "En cours : ", "Spielt: ", "Tocando: ", "In riproduzione: " },
		{ "Ускорение на Shift (×)", "Shift speed boost (×)", "Shift 加速（×）", "Shift加速 (×)", "Shift 가속 (×)", "Aceleración con Shift (×)", "Accélération avec Shift (×)", "Beschleunigung mit Shift (×)", "Aceleração com Shift (×)", "Accelerazione con Shift (×)" },
		{ "Плавное движение", "Smooth movement", "平滑移动", "スムーズな移動", "부드러운 이동", "Movimiento suave", "Mouvement fluide", "Sanfte Bewegung", "Movimento suave", "Movimento fluido" },
		{ "Блокировать движение моего персонажа", "Freeze my character's movement", "锁定我角色的移动", "自分のキャラクターの移動をブロック", "내 캐릭터 이동 잠금", "Bloquear el movimiento de mi personaje", "Bloquer les mouvements de mon personnage", "Bewegung meines Charakters sperren", "Travar o movimento do meu personagem", "Blocca il movimento del mio personaggio" },
		{ "WASD — лететь, Space / Ctrl — вверх / вниз, Shift — быстрее, ПКМ + мышь — смотреть, колёсико — скорость. FOV для Free Cam берётся из вкладки Esp («Камера / FOV»). Free Cam и Spectate включаются по одному (одно выключает другое).", "WASD — fly, Space / Ctrl — up / down, Shift — faster, RMB + mouse — look, scroll wheel — speed. FOV for Free Cam is taken from the Esp tab (“Camera / FOV”). Free Cam and Spectate can only be on one at a time (one turns the other off).", "WASD — 飞行，Space / Ctrl — 上升 / 下降，Shift — 加速，右键 + 鼠标 — 环视，滚轮 — 调速。Free Cam 的 FOV 取自 Esp 标签页（“镜头 / FOV”）。Free Cam 与 Spectate 只能开启一个（开启一个会关闭另一个）。", "WASD — 移動、Space / Ctrl — 上昇 / 下降、Shift — 加速、右クリック + マウス — 視点操作、ホイール — 速度。Free Cam の FOV は Esp タブ (「カメラ / FOV」) の設定が使われます。Free Cam と Spectate は同時にはONにできません (片方をONにするともう片方はOFFになります)。", "WASD — 이동, Space / Ctrl — 위 / 아래, Shift — 더 빠르게, RMB + 마우스 — 둘러보기, 휠 — 속도. Free Cam의 FOV는 Esp 탭('카메라 / FOV')에서 가져옵니다. Free Cam과 Spectate는 하나씩만 켤 수 있습니다(하나를 켜면 다른 하나가 꺼집니다).", "WASD — volar, Space / Ctrl — subir / bajar, Shift — más rápido, RMB + ratón — mirar, rueda — velocidad. El FOV de Free Cam se toma de la pestaña Esp («Cámara / FOV»). Free Cam y Spectate se activan de uno en uno (uno desactiva el otro).", "WASD — voler, Space / Ctrl — monter / descendre, Shift — plus vite, RMB + souris — regarder, molette — vitesse. Le FOV de Free Cam est pris dans l'onglet Esp (« Caméra / FOV »). Free Cam et Spectate s'activent un à la fois (l'un désactive l'autre).", "WASD – fliegen, Space / Ctrl – hoch / runter, Shift – schneller, RMB + Maus – umsehen, Mausrad – Geschwindigkeit. Das FOV für Free Cam kommt aus dem Tab Esp („Kamera / FOV“). Free Cam und Spectate lassen sich nur einzeln aktivieren (das eine schaltet das andere aus).", "WASD — voar, Space / Ctrl — subir / descer, Shift — mais rápido, RMB + mouse — olhar, roda — velocidade. O FOV do Free Cam vem da aba Esp («Câmera / FOV»). Free Cam e Spectate são ativados um de cada vez (um desativa o outro).", "WASD — vola, Space / Ctrl — su / giù, Shift — più veloce, RMB + mouse — guarda, rotellina — velocità. Il FOV per Free Cam viene preso dalla scheda Esp («Telecamera / FOV»). Free Cam e Spectate si attivano uno alla volta (uno disattiva l'altro)." },
		{ "SPECTATE (только камера)", "SPECTATE (camera only)", "SPECTATE（仅镜头）", "SPECTATE (カメラのみ)", "SPECTATE (카메라만)", "SPECTATE (solo cámara)", "SPECTATE (caméra uniquement)", "SPECTATE (nur Kamera)", "SPECTATE (só câmera)", "SPECTATE (solo telecamera)" },
		{ "Камера следует за выбранным игроком, твой персонаж не двигается. Нажми на игрока в списке, чтобы смотреть за ним; повторное нажатие — выключить. Колёсико и ПКМ крутят камеру как обычно.", "The camera follows the selected player while your character stays still. Click a player in the list to watch them; click again to turn off. Scroll wheel and RMB rotate the camera as usual.", "镜头跟随所选玩家，你的角色不会移动。点击列表中的玩家即可观战，再次点击则关闭。滚轮和右键照常旋转镜头。", "カメラが選択したプレイヤーを追従し、自分のキャラクターは動きません。リストのプレイヤーをクリックして観戦、もう一度クリックでOFF。ホイールと右クリックで通常どおりカメラを回せます。", "카메라가 선택한 플레이어를 따라가며 내 캐릭터는 움직이지 않습니다. 목록에서 플레이어를 누르면 관전하고, 다시 누르면 끕니다. 휠과 RMB로 평소처럼 카메라를 돌릴 수 있습니다.", "La cámara sigue al jugador elegido y tu personaje no se mueve. Pulsa un jugador de la lista para observarlo; al pulsar de nuevo se desactiva. La rueda y RMB giran la cámara como de costumbre.", "La caméra suit le joueur sélectionné, ton personnage ne bouge pas. Clique sur un joueur dans la liste pour le suivre ; un nouveau clic désactive. La molette et RMB font tourner la caméra comme d'habitude.", "Die Kamera folgt dem ausgewählten Spieler, dein Charakter bewegt sich nicht. Klicke in der Liste auf einen Spieler, um ihm zuzuschauen; erneutes Klicken schaltet aus. Mausrad und RMB drehen die Kamera wie gewohnt.", "A câmera segue o jogador escolhido e seu personagem não se move. Clique em um jogador da lista para observá-lo; clique de novo para desativar. A roda e o RMB giram a câmera normalmente.", "La telecamera segue il giocatore selezionato, il tuo personaggio non si muove. Clicca su un giocatore nella lista per guardarlo; un secondo clic — disattiva. Rotellina e RMB ruotano la telecamera come al solito." },
		{ "Прерывать анимацию при движении", "Interrupt animation on movement", "移动时中断动画", "移動したらアニメーションを中断", "움직이면 애니메이션 중단", "Interrumpir la animación al moverse", "Interrompre l'animation en bougeant", "Animation bei Bewegung abbrechen", "Interromper animação ao se mover", "Interrompi l'animazione quando ti muovi" },
		{ "Зацикливать анимации по ID", "Loop animations by ID", "循环播放按 ID 的动画", "IDアニメーションをループ", "ID 애니메이션 반복 재생", "Repetir animaciones por ID en bucle", "Boucler les animations par ID", "Animationen per ID wiederholen", "Repetir animações por ID", "Ripeti in loop le animazioni per ID" },
		{ "Мёртвая зона в центре (px)", "Center deadzone (px)", "中心死区（px）", "中央のデッドゾーン (px)", "중앙 데드존 (px)", "Zona muerta en el centro (px)", "Zone morte au centre (px)", "Tote Zone in der Mitte (px)", "Zona morta no centro (px)", "Zona morta al centro (px)" },
		{ "СЛОТЫ КОЛЕСА", "WHEEL SLOTS", "轮盘槽位", "ホイールのスロット", "휠 슬롯", "SLOTS DE LA RUEDA", "SLOTS DE LA ROUE", "RAD-SLOTS", "SLOTS DA RODA", "SLOT DELLA RUOTA" },
		{ "эмоут / ID / Имя=ID", "emote / ID / Name=ID", "表情动作 / ID / 名称=ID", "エモート / ID / 名前=ID", "이모트 / ID / 이름=ID", "emote / ID / Nombre=ID", "emote / ID / Nom=ID", "Emote / ID / Name=ID", "emote / ID / Nome=ID", "emote / ID / Nome=ID" },
		{ "Слот ", "Slot ", "槽位 ", "スロット ", "슬롯 ", "Slot ", "Slot ", "Slot ", "Slot ", "Slot " },
		{ "Колесо: зажми клавишу (по умолчанию N), двигай мышь в сторону слота и отпусти клавишу. Отпустить в центре — отмена. В слот можно вписать: название обычного эмоута (wave, dance…), ID анимации, «Имя=ID» или stop. Пустой слот отключён.", "Wheel: hold the key (default N), move the mouse toward a slot and release the key. Releasing in the center cancels. A slot accepts: a regular emote name (wave, dance…), an animation ID, “Name=ID” or stop. An empty slot is disabled.", "轮盘：按住按键（默认 N），向槽位方向移动鼠标，然后松开按键。在中心松开则取消。槽位可填写：普通表情动作名称（wave、dance…）、动画 ID、“名称=ID”或 stop。空槽位为禁用。", "ホイール: キー (デフォルトは N) を押したままスロットの方向へマウスを動かし、キーを離します。中央で離すとキャンセル。スロットには、通常のエモート名 (wave、dance…)、アニメーションID、「名前=ID」、または stop を入力できます。空のスロットは無効です。", "휠: 키(기본값 N)를 누른 채 슬롯 방향으로 마우스를 움직이고 키를 놓으세요. 중앙에서 놓으면 취소됩니다. 슬롯에는 일반 이모트 이름(wave, dance…), 애니메이션 ID, '이름=ID' 또는 stop을 입력할 수 있습니다. 빈 슬롯은 비활성입니다.", "Rueda: mantén la tecla (por defecto N), mueve el ratón hacia el slot y suelta la tecla. Soltar en el centro cancela. En un slot puedes escribir: el nombre de un emote normal (wave, dance…), un ID de animación, «Nombre=ID» o stop. Un slot vacío está desactivado.", "Roue : maintiens la touche (N par défaut), déplace la souris vers le slot et relâche la touche. Relâcher au centre annule. Dans un slot, tu peux saisir : le nom d'une emote normale (wave, dance…), un ID d'animation, « Nom=ID » ou stop. Un slot vide est désactivé.", "Rad: Halte die Taste (standardmäßig N), bewege die Maus in Richtung des Slots und lass die Taste los. Loslassen in der Mitte bricht ab. In den Slot kannst du eintragen: den Namen eines normalen Emotes (wave, dance…), eine Animations-ID, „Name=ID“ oder stop. Ein leerer Slot ist deaktiviert.", "Roda: segure a tecla (padrão N), mova o mouse na direção do slot e solte a tecla. Soltar no centro cancela. No slot você pode digitar: o nome de um emote comum (wave, dance…), o ID de uma animação, «Nome=ID» ou stop. Slot vazio fica desativado.", "Ruota: tieni premuto il tasto (predefinito N), sposta il mouse verso lo slot e rilascia il tasto. Rilasciare al centro — annulla. In uno slot puoi scrivere: il nome di un'emote normale (wave, dance…), l'ID di un'animazione, «Nome=ID» oppure stop. Uno slot vuoto è disattivato." },
		{ "БИНДЫ (нажми на кнопку, затем клавишу; Esc/Backspace — очистить)", "BINDS (click a button, then press a key; Esc/Backspace — clear)", "按键绑定（点击按钮后按键；Esc/Backspace — 清除）", "キーバインド (ボタンをクリックしてからキーを押す。Esc/Backspace でクリア)", "바인드 (버튼을 누른 뒤 키 입력; Esc/Backspace — 해제)", "BINDS (pulsa el botón y luego una tecla; Esc/Backspace — borrar)", "BINDS (clique sur le bouton, puis sur une touche ; Esc/Backspace — effacer)", "BINDS (auf die Schaltfläche klicken, dann Taste drücken; Esc/Backspace – löschen)", "BINDS (clique no botão e depois na tecla; Esc/Backspace — limpar)", "BIND (clicca il pulsante, poi premi un tasto; Esc/Backspace — cancella)" },
		{ "Free Cam вкл/выкл", "Free Cam on/off", "Free Cam 开/关", "Free Cam ON/OFF", "Free Cam 켜기/끄기", "Free Cam sí/no", "Free Cam ON/OFF", "Free Cam an/aus", "Free Cam lig./desl.", "Free Cam on/off" },
		{ "Spectate вкл/выкл", "Spectate on/off", "Spectate 开/关", "Spectate ON/OFF", "Spectate 켜기/끄기", "Spectate sí/no", "Spectate ON/OFF", "Spectate an/aus", "Spectate lig./desl.", "Spectate on/off" },
		{ "Emote Wheel (держать)", "Emote Wheel (hold)", "Emote Wheel（按住）", "Emote Wheel (押し続ける)", "Emote Wheel (누르고 있기)", "Emote Wheel (mantener)", "Emote Wheel (maintenir)", "Emote Wheel (halten)", "Emote Wheel (segurar)", "Emote Wheel (tieni premuto)" },
		{ "Auto Dribble: ВЫКЛ", "Auto Dribble: OFF", "Auto Dribble：关", "Auto Dribble: OFF", "Auto Dribble: 꺼짐", "Auto Dribble: OFF", "Auto Dribble : OFF", "Auto Dribble: AUS", "Auto Dribble: OFF", "Auto Dribble: OFF" },
		{ "Стамина: -", "Stamina: -", "体力：-", "スタミナ: -", "스태미나: -", "Estamina: -", "Endurance : -", "Ausdauer: -", "Stamina: -", "Stamina: -" },
		{ "Слайд: нет", "Slide: none", "铲球：无", "スライディング: なし", "슬라이드: 없음", "Slide: ninguno", "Slide : aucun", "Slide: keiner", "Slide: nenhum", "Scivolata: nessuna" },
		{ "Стамина: ", "Stamina: ", "体力: ", "スタミナ: ", "스태미나: ", "Estamina: ", "Endurance : ", "Ausdauer: ", "Stamina: ", "Stamina: " },
		{ "  (буст x2)", "  (boost x2)", "  (加速 x2)", "  (ブースト x2)", "  (부스트 x2)", "  (boost x2)", "  (boost x2)", "  (Boost x2)", "  (boost x2)", "  (boost x2)" },
		{ "короткий", "short", "短", "短い", "짧음", "corto", "court", "kurz", "curto", "corta" },
		{ "длинный", "long", "长", "長い", "김", "largo", "long", "lang", "longo", "lunga" },
		{ "средний", "medium", "中", "中間", "중간", "medio", "moyen", "mittel", "médio", "media" },
		{ "Ждёт мяч (нет Possession)", "Waiting for ball (no Possession)", "等待球（无 Possession）", "ボール待ち (Possession なし)", "공 대기 중 (Possession 없음)", "Esperando balón (sin Possession)", "Attend le ballon (pas de Possession)", "Wartet auf Ball (kein Possession)", "Esperando a bola (sem Possession)", "In attesa della palla (nessun Possession)" },
		{ "СКИЛЛ %s: %s, дист. %.1f / %.1f", "SKILL {1}: {2}, dist. {3} / {4}", "技能 {1}：{2}，距离 {3} / {4}", "スキル {1}: {2}、距離 {3} / {4}", "스킬 {1}: {2}, 거리 {3} / {4}", "SKILL {1}: {2}, dist. {3} / {4}", "SKILL {1} : {2}, dist. {3} / {4}", "SKILL {1}: {2}, Dist. {3} / {4}", "SKILL {1}: {2}, dist. {3} / {4}", "SKILL {1}: {2}, dist. {3} / {4}" },
		{ "ЗАРЯД %s: контакт %.2f с (упреждение %.2f) | %d мс", "CHARGE {1}: contact {2} s (lead {3}) | {4} ms", "蓄力 {1}：接触 {2} s（提前量 {3}）| {4} ms", "チャージ {1}: 接触 {2}秒 (先読み {3}) | {4} ms", "충전 {1}: 접촉 {2}초 (리드 {3}) | {4} ms", "CARGA {1}: contacto {2} s (anticipación {3}) | {4} ms", "CHARGE {1} : contact {2} s (anticipation {3}) | {4} ms", "LADUNG {1}: Kontakt {2} s (Vorhalt {3}) | {4} ms", "CARGA {1}: contato {2} s (antecipação {3}) | {4} ms", "CARICA {1}: contatto {2} s (anticipo {3}) | {4} ms" },
		{ "%s: %.0f ст/с, %s (%.0f ст), дист. %.1f", "{1}: {2} studs/s, {3} ({4} studs), dist. {5}", "{1}：{2} 格/s，{3}（{4} 格），距离 {5}", "{1}: {2} スタッド/秒、{3} ({4} スタッド)、距離 {5}", "{1}: {2} 스터드/s, {3} ({4} 스터드), 거리 {5}", "{1}: {2} studs/s, {3} ({4} studs), dist. {5}", "{1} : {2} studs/s, {3} ({4} studs), dist. {5}", "{1}: {2} Studs/s, {3} ({4} Studs), Dist. {5}", "{1}: {2} studs/s, {3} ({4} studs), dist. {5}", "{1}: {2} studs/s, {3} ({4} studs), dist. {5}" },
		{ "МЯЧ: касание через %.2f с | %d мс", "BALL: touch in {1} s | {2} ms", "球：{1} s 后触球 | {2} ms", "ボール: {1}秒後に接触 | {2} ms", "공: {1}초 후 터치 | {2} ms", "BALÓN: toque en {1} s | {2} ms", "BALLON : contact dans {1} s | {2} ms", "BALL: Berührung in {1} s | {2} ms", "BOLA: toque em {1} s | {2} ms", "PALLA: tocco tra {1} s | {2} ms" },
		{ "%s: контакт %.2f с | остаток %.0f ст | %d мс", "{1}: contact {2} s | remaining {3} studs | {4} ms", "{1}：接触 {2} s | 剩余 {3} 格 | {4} ms", "{1}: 接触 {2}秒 | 残り {3} スタッド | {4} ms", "{1}: 접촉 {2}초 | 남은 거리 {3} 스터드 | {4} ms", "{1}: contacto {2} s | restan {3} studs | {4} ms", "{1} : contact {2} s | reste {3} studs | {4} ms", "{1}: Kontakt {2} s | Rest {3} Studs | {4} ms", "{1}: contato {2} s | restam {3} studs | {4} ms", "{1}: contatto {2} s | restano {3} studs | {4} ms" },
		{ "МГНОВЕННО", "INSTANT", "瞬间", "即時", "즉시", "INSTANTÁNEA", "INSTANTANÉ", "SOFORT", "INSTANTÂNEO", "ISTANTANEA" },
		{ "Дальняя", "Far", "远", "遠い", "먼 거리", "Lejana", "Lointaine", "Fern", "Longa", "Lontana" },
		{ "БЛИЖНЯЯ", "CLOSE", "近", "近い", "근거리", "CERCANA", "PROCHE", "NAH", "CURTA", "VICINA" },
		{ "УГРОЗА", "THREAT", "威胁", "脅威", "위협", "AMENAZA", "MENACE", "BEDROHUNG", "AMEAÇA", "MINACCIA" },
		{ "УГРОЗА: нет действий", "THREAT: no actions", "威胁：无动作", "脅威: 行動なし", "위협: 동작 없음", "AMENAZA: sin acciones", "MENACE : aucune action", "BEDROHUNG: keine Aktionen", "AMEAÇA: sem ações", "MINACCIA: nessuna azione" },
		{ "УГРОЗА: мяч!", "THREAT: ball!", "威胁：球！", "脅威: ボール!", "위협: 공!", "AMENAZA: ¡balón!", "MENACE : ballon !", "BEDROHUNG: Ball!", "AMEAÇA: bola!", "MINACCIA: palla!" },
		{ "УГРОЗА: скилл!", "THREAT: skill!", "威胁：技能！", "脅威: スキル!", "위협: 스킬!", "AMENAZA: ¡skill!", "MENACE : skill !", "BEDROHUNG: Skill!", "AMEAÇA: skill!", "MINACCIA: skill!" },
		{ "УГРОЗА: удар заранее!", "THREAT: early shot!", "威胁：提前射门！", "脅威: 先行シュート!", "위협: 선제 슛!", "AMENAZA: ¡tiro anticipado!", "MENACE : tir chargé !", "BEDROHUNG: Früher Schuss!", "AMEAÇA: chute antecipado!", "MINACCIA: tiro anticipato!" },
		{ "УГРОЗА: подкат!", "THREAT: slide tackle!", "威胁：铲球！", "脅威: スライディング!", "위협: 슬라이드 태클!", "AMENAZA: ¡tackle!", "MENACE : tacle !", "BEDROHUNG: Slide-Tackle!", "AMEAÇA: carrinho!", "MINACCIA: scivolata!" },
		{ "Auto Dribble: ВКЛ", "Auto Dribble: ON", "Auto Dribble：开", "Auto Dribble: ON", "Auto Dribble: 켜짐", "Auto Dribble: ON", "Auto Dribble : ON", "Auto Dribble: AN", "Auto Dribble: ON", "Auto Dribble: ON" },
		{ "Работает только пока у тебя в InstanceValue есть Possession и существует призрак LagGhost (workspace.lagghost). Защищает дриблингом от слайдов, скиллов врага, хитбокса врага с мячом и заряда удара. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить).", "Works only while you have Possession in InstanceValue and the LagGhost ghost exists (workspace.lagghost). Protects with dribbling against slides, enemy skills, the hitbox of an enemy with the ball, and shot charging. Bind: click the button on the right, then press a key (Esc/Backspace — clear).", "仅当你的 InstanceValue 中有 Possession 且存在幽灵 LagGhost（workspace.lagghost）时才工作。用盘带防御滑铲、敌人技能、持球敌人的碰撞盒和蓄力射门。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。", "InstanceValue に Possession があり、ゴースト LagGhost (workspace.lagghost) が存在する間のみ動作します。スライディング、敵のスキル、ボールを持つ敵のヒットボックス、シュートのチャージをドリブルで回避します。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。", "InstanceValue에 Possession이 있고 LagGhost 고스트(workspace.lagghost)가 존재할 때만 작동합니다. 드리블로 슬라이드, 적의 스킬, 공을 가진 적의 히트박스, 슛 충전을 막아냅니다. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제).", "Funciona solo mientras tengas Possession en InstanceValue y exista el fantasma LagGhost (workspace.lagghost). Te protege con dribble de slides, skills del enemigo, el hitbox del enemigo con balón y la carga de tiro. Bind: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar).", "Ne fonctionne que si ton InstanceValue contient Possession et que le fantôme LagGhost (workspace.lagghost) existe. Te protège par le dribble contre les tacles glissés, les skills ennemis, la hitbox de l'ennemi avec le ballon et les tirs chargés. Bind : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer).", "Funktioniert nur, solange du Possession in InstanceValue hast und der Ghost LagGhost (workspace.lagghost) existiert. Schützt per Dribbling vor Slides, Gegner-Skills, der Hitbox eines Gegners mit Ball und aufgeladenen Schüssen. Bind: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen).", "Só funciona enquanto você tiver Possession no InstanceValue e existir o fantasma LagGhost (workspace.lagghost). Protege com dribles contra slides, skills do inimigo, hitbox do inimigo com a bola e carga de chute. Bind: clique no botão à direita e depois na tecla (Esc/Backspace — limpar).", "Funziona solo finché in InstanceValue hai Possession ed esiste il fantasma LagGhost (workspace.lagghost). Ti protegge col dribbling da scivolate, skill nemiche, hitbox del nemico con la palla e carica del tiro. Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella)." },
		{ "Дистанции и слайд-тэкл", "Distances and slide tackle", "距离与滑铲", "距離とスライディングタックル", "거리 및 슬라이드 태클", "Distancias y slide tackle", "Distances et tacle glissé", "Distanzen und Slide-Tackle", "Distâncias e slide tackle", "Distanze e scivolata" },
		{ "Мгновенная дистанция", "Instant distance", "瞬间距离", "即時の距離", "즉시 거리", "Distancia instantánea", "Distance instantanée", "Sofort-Distanz", "Distância instantânea", "Distanza istantanea" },
		{ "Дистанция «сразу» (FAST)", "“Immediate” distance (FAST)", "“立即”距离（FAST）", "「即時」の距離 (FAST)", "'즉시' 거리 (FAST)", "Distancia «inmediata» (FAST)", "Distance « immédiate » (FAST)", "Distanz „sofort“ (FAST)", "Distância «imediata» (FAST)", "Distanza «immediata» (FAST)" },
		{ "Старт: короткий слайд", "Start: short slide", "起始：短滑铲", "開始: 短いスライディング", "시작: 짧은 슬라이드", "Inicio: slide corto", "Départ : slide court", "Start: kurzer Slide", "Início: slide curto", "Inizio: scivolata corta" },
		{ "Старт: длинный слайд", "Start: long slide", "起始：长滑铲", "開始: 長いスライディング", "시작: 긴 슬라이드", "Inicio: slide largo", "Départ : slide long", "Start: langer Slide", "Início: slide longo", "Inizio: scivolata lunga" },
		{ "Скорость «короткого» слайда", "“Short” slide speed", "“短”滑铲速度", "「短い」スライディングの速度", "'짧은' 슬라이드 속도", "Velocidad del slide «corto»", "Vitesse du slide « court »", "Tempo des „kurzen“ Slides", "Velocidade do slide «curto»", "Velocità della scivolata «corta»" },
		{ "Скорость «длинного» слайда", "“Long” slide speed", "“长”滑铲速度", "「長い」スライディングの速度", "'긴' 슬라이드 속도", "Velocidad del slide «largo»", "Vitesse du slide « long »", "Tempo des „langen“ Slides", "Velocidade do slide «longo»", "Velocità della scivolata «lunga»" },
		{ "Путь короткого: мин", "Short travel: min", "短滑铲路程：最小", "短い距離: 最小", "짧은 슬라이드 이동거리: 최소", "Recorrido corto: mín.", "Trajet court : min", "Weg kurz: min", "Trajeto do curto: mín.", "Percorso corta: min" },
		{ "Путь короткого: макс", "Short travel: max", "短滑铲路程：最大", "短い距離: 最大", "짧은 슬라이드 이동거리: 최대", "Recorrido corto: máx.", "Trajet court : max", "Weg kurz: max", "Trajeto do curto: máx.", "Percorso corta: max" },
		{ "Путь длинного: мин", "Long travel: min", "长滑铲路程：最小", "長い距離: 最小", "긴 슬라이드 이동거리: 최소", "Recorrido largo: mín.", "Trajet long : min", "Weg lang: min", "Trajeto do longo: mín.", "Percorso lunga: min" },
		{ "Путь длинного: макс", "Long travel: max", "长滑铲路程：最大", "長い距離: 最大", "긴 슬라이드 이동거리: 최대", "Recorrido largo: máx.", "Trajet long : max", "Weg lang: max", "Trajeto do longo: máx.", "Percorso lunga: max" },
		{ "Брать максимальный путь слайда", "Use max slide travel", "取滑铲最大路程", "スライディングの最大距離を使う", "슬라이드 최대 이동거리 사용", "Usar el recorrido máximo del slide", "Prendre le trajet de slide maximal", "Maximalen Slide-Weg nehmen", "Usar o trajeto máximo do slide", "Usa il percorso massimo della scivolata" },
		{ "Радиус тэкла врага", "Enemy tackle reach", "敌人铲球范围", "敵のタックル半径", "적 태클 반경", "Radio de tackle del enemigo", "Portée du tacle ennemi", "Tackle-Reichweite des Gegners", "Alcance do tackle inimigo", "Raggio del contrasto nemico" },
		{ "Допуск по высоте", "Height tolerance", "高度容差", "高さの許容範囲", "높이 허용 오차", "Tolerancia de altura", "Tolérance en hauteur", "Höhentoleranz", "Tolerância de altura", "Tolleranza in altezza" },
		{ "Мин. скорость слайда", "Min. slide speed", "最小滑铲速度", "スライディング最小速度", "최소 슬라이드 속도", "Velocidad mín. del slide", "Vitesse min. du slide", "Min. Slide-Tempo", "Vel. mín. do slide", "Velocità min. della scivolata" },
		{ "Хитбокс врага и мяч", "Enemy hitbox and ball", "敌人碰撞盒与球", "敵のヒットボックスとボール", "적 히트박스와 공", "Hitbox del enemigo y balón", "Hitbox ennemie et ballon", "Gegner-Hitbox und Ball", "Hitbox do inimigo e bola", "Hitbox del nemico e palla" },
		{ "Хитбокс X", "Hitbox X", "碰撞盒 X", "ヒットボックス X", "히트박스 X", "Hitbox X", "Hitbox X", "Hitbox X", "Hitbox X", "Hitbox X" },
		{ "Хитбокс Y", "Hitbox Y", "碰撞盒 Y", "ヒットボックス Y", "히트박스 Y", "Hitbox Y", "Hitbox Y", "Hitbox Y", "Hitbox Y", "Hitbox Y" },
		{ "Хитбокс Z", "Hitbox Z", "碰撞盒 Z", "ヒットボックス Z", "히트박스 Z", "Hitbox Z", "Hitbox Z", "Hitbox Z", "Hitbox Z", "Hitbox Z" },
		{ "Дистанция проверки хитбокса", "Hitbox check distance", "碰撞盒检测距离", "ヒットボックスのチェック距離", "히트박스 검사 거리", "Distancia de comprobación del hitbox", "Distance de vérification de la hitbox", "Prüfdistanz der Hitbox", "Distância de checagem do hitbox", "Distanza di controllo dell'hitbox" },
		{ "Радиус мяча", "Ball radius", "球半径", "ボールの半径", "공 반경", "Radio del balón", "Rayon du ballon", "Ballradius", "Raio da bola", "Raggio della palla" },
		{ "Мяч вперёд от призрака", "Ball forward from ghost", "球相对幽灵前移", "ゴーストからのボールの前方オフセット", "고스트 기준 공 앞쪽 오프셋", "Balón adelantado respecto al fantasma", "Ballon en avant du fantôme", "Ball vor dem Ghost", "Bola à frente do fantasma", "Palla in avanti rispetto al fantasma" },
		{ "Мяч по высоте (Y)", "Ball height (Y)", "球高度（Y）", "ボールの高さ (Y)", "공 높이 (Y)", "Altura del balón (Y)", "Hauteur du ballon (Y)", "Ball-Höhe (Y)", "Altura da bola (Y)", "Palla in altezza (Y)" },
		{ "Учитывать вращение (призрак и враги)", "Account for rotation (ghost and enemies)", "考虑旋转（幽灵和敌人）", "回転を考慮 (ゴーストと敵)", "회전 반영 (고스트와 적)", "Tener en cuenta la rotación (fantasma y enemigos)", "Prendre en compte la rotation (fantôme et ennemis)", "Rotation berücksichtigen (Ghost und Gegner)", "Considerar rotação (fantasma e inimigos)", "Considera la rotazione (fantasma e nemici)" },
		{ "Макс. скорость вращения (рад/с)", "Max rotation speed (rad/s)", "最大旋转速度（rad/s）", "最大回転速度 (rad/s)", "최대 회전 속도 (rad/s)", "Velocidad máx. de rotación (rad/s)", "Vitesse de rotation max. (rad/s)", "Max. Drehgeschwindigkeit (rad/s)", "Vel. máx. de rotação (rad/s)", "Velocità di rotazione max. (rad/s)" },
		{ "СЛАЙД", "SLIDE", "滑铲", "スライディング", "슬라이드", "SLIDE", "SLIDE", "SLIDE", "SLIDE", "SCIVOLATA" },
		{ "Задержка «вижу» (× пинг)", "“See” delay (× ping)", "“看见”延迟（× Ping）", "「視認」遅延 (× ping)", "'감지' 지연 (× 핑)", "Retraso de «veo» (× ping)", "Délai « je vois » (× ping)", "Verzögerung „sehe“ (× Ping)", "Atraso de «visão» (× ping)", "Ritardo «vedo» (× ping)" },
		{ "Задержка нажатия (сек)", "Key press delay (s)", "按键延迟（s）", "入力遅延 (秒)", "키 입력 지연 (초)", "Retraso de pulsación (s)", "Délai d'appui (s)", "Tastenverzögerung (s)", "Atraso do aperto (s)", "Ritardo pressione (s)" },
		{ "МЯЧ / ХИТБОКС", "BALL / HITBOX", "球 / 碰撞盒", "ボール / ヒットボックス", "공 / 히트박스", "BALÓN / HITBOX", "BALLON / HITBOX", "BALL / HITBOX", "BOLA / HITBOX", "PALLA / HITBOX" },
		{ "Множитель пинга (мяч)", "Ping multiplier (ball)", "Ping 倍率（球）", "Ping倍率 (ボール)", "핑 배수 (공)", "Multiplicador de ping (balón)", "Multiplicateur de ping (ballon)", "Ping-Multiplikator (Ball)", "Multiplicador de ping (bola)", "Moltiplicatore ping (palla)" },
		{ "Базовое упреждение (сек)", "Base lead (s)", "基础提前量（s）", "基本の先読み (秒)", "기본 리드 (초)", "Anticipación base (s)", "Anticipation de base (s)", "Basis-Vorhalt (s)", "Antecipação base (s)", "Anticipo base (s)" },
		{ "РЕАКЦИЯ", "REACTION", "反应", "リアクション", "반응", "REACCIÓN", "RÉACTION", "REAKTION", "REAÇÃO", "REAZIONE" },
		{ "Пауза между нажатиями (сек)", "Pause between presses (s)", "按键间隔（s）", "入力の間隔 (秒)", "입력 간격 (초)", "Pausa entre pulsaciones (s)", "Pause entre les appuis (s)", "Pause zwischen Tastendrücken (s)", "Pausa entre apertos (s)", "Pausa tra le pressioni (s)" },
		{ "Удержание клавиши (сек)", "Key hold time (s)", "按键保持时间（s）", "キーの押下時間 (秒)", "키 유지 시간 (초)", "Duración de la pulsación (s)", "Durée d'appui sur la touche (s)", "Tastenhaltedauer (s)", "Tempo de tecla pressionada (s)", "Durata pressione tasto (s)" },
		{ "Блок M1 после дриблинга (сек)", "M1 block after dribble (s)", "盘带后 M1 屏蔽（s）", "ドリブル後の M1 ブロック (秒)", "드리블 후 M1 차단 (초)", "Bloqueo de M1 tras dribble (s)", "Blocage M1 après dribble (s)", "M1-Sperre nach Dribbling (s)", "Bloqueio do M1 após drible (s)", "Blocco M1 dopo il dribbling (s)" },
		{ "Заряд удара (ChargingKick)", "Shot charge (ChargingKick)", "蓄力射门（ChargingKick）", "シュートのチャージ (ChargingKick)", "슛 충전 (ChargingKick)", "Carga de tiro (ChargingKick)", "Tir chargé (ChargingKick)", "Schussladung (ChargingKick)", "Carga de chute (ChargingKick)", "Carica del tiro (ChargingKick)" },
		{ "Дриблинг заранее на заряд", "Dribble early on charge", "蓄力时提前盘带", "チャージに対して先にドリブル", "충전에 대비해 미리 드리블", "Dribble anticipado ante la carga", "Dribble anticipé sur charge", "Dribbling vorzeitig bei Ladung", "Driblar antes da carga", "Dribbling anticipato sulla carica" },
		{ "Дистанция до врага", "Distance to enemy", "与敌人的距离", "敵までの距離", "적과의 거리", "Distancia al enemigo", "Distance à l'ennemi", "Distanz zum Gegner", "Distância até o inimigo", "Distanza dal nemico" },
		{ "Горизонт поиска (сек)", "Search horizon (s)", "搜索时间范围（s）", "探索の先読み時間 (秒)", "탐색 범위 (초)", "Horizonte de búsqueda (s)", "Horizon de recherche (s)", "Suchhorizont (s)", "Horizonte de busca (s)", "Orizzonte di ricerca (s)" },
		{ "Доп. запас (сек)", "Extra margin (s)", "额外余量（s）", "追加の余裕 (秒)", "추가 여유 (초)", "Margen extra (s)", "Marge suppl. (s)", "Zusätzlicher Puffer (s)", "Margem extra (s)", "Margine extra (s)" },
		{ "Макс. упреждение (сек)", "Max lead (s)", "最大提前量（s）", "最大先読み (秒)", "최대 리드 (초)", "Anticipación máx. (s)", "Anticipation max. (s)", "Max. Vorhalt (s)", "Antecipação máx. (s)", "Anticipo max. (s)" },
		{ "Кулдаун на заряд (сек)", "Charge cooldown (s)", "蓄力冷却（s）", "チャージのクールダウン (秒)", "충전 쿨다운 (초)", "Cooldown de la carga (s)", "Cooldown de charge (s)", "Cooldown für Ladung (s)", "Cooldown da carga (s)", "Cooldown sulla carica (s)" },
		{ "Скиллы врага (угрозы)", "Enemy skills (threats)", "敌人技能（威胁）", "敵のスキル (脅威)", "적 스킬 (위협)", "Skills del enemigo (amenazas)", "Skills ennemis (menaces)", "Gegner-Skills (Bedrohungen)", "Skills do inimigo (ameaças)", "Skill nemiche (minacce)" },
		{ "Реагировать на скиллы врага", "React to enemy skills", "对敌人技能作出反应", "敵のスキルに反応", "적 스킬에 반응", "Reaccionar a las skills del enemigo", "Réagir aux skills ennemis", "Auf Gegner-Skills reagieren", "Reagir às skills do inimigo", "Reagisci alle skill nemiche" },
		{ "Нужен флаг «Skill» у врага", "Requires the “Skill” flag on the enemy", "需要敌人带“Skill”标记", "敵の「Skill」フラグが必要", "적에게 'Skill' 플래그 필요", "Requiere la marca «Skill» en el enemigo", "Le flag « Skill » de l'ennemi est requis", "Flag „Skill“ beim Gegner nötig", "Exigir a flag «Skill» no inimigo", "Richiede il flag «Skill» sul nemico" },
		{ "Враг смотрит на призрака (dot)", "Enemy faces ghost (dot)", "敌人面向幽灵（dot）", "敵がゴーストを向いている (dot)", "적이 고스트를 바라봄 (dot)", "El enemigo mira al fantasma (dot)", "L'ennemi regarde le fantôme (dot)", "Gegner schaut auf den Ghost (dot)", "Inimigo olha para o fantasma (dot)", "Il nemico guarda il fantasma (dot)" },
		{ " — включено", " — enabled", " — 已启用", " — 有効", " — 켜짐", " — activado", " — activé", " — aktiv", " — ativado", " — attivo" },
		{ " — радиус", " — radius", " — 半径", " — 半径", " — 반경", " — radio", " — rayon", " — Radius", " — raio", " — raggio" },
		{ "Скиллы для дриблинга", "Skills for dribbling", "用于盘带的技能", "ドリブル用スキル", "드리블용 스킬", "Skills para dribble", "Skills pour le dribble", "Skills fürs Dribbling", "Skills para driblar", "Skill per il dribbling" },
		{ "Feint (M1 + Q), когда Q на кулдауне", "Feint (M1 + Q) when Q is on cooldown", "Q 冷却时使用 Feint（M1 + Q）", "Feint (M1 + Q)、Q がクールダウン中のとき", "Q가 쿨다운일 때 Feint (M1 + Q)", "Feint (M1 + Q) cuando Q está en cooldown", "Feint (M1 + Q) quand Q est en cooldown", "Feint (M1 + Q), wenn Q im Cooldown ist", "Feint (M1 + Q) quando o Q está em CD", "Feint (M1 + Q) quando Q è in cooldown" },
		{ "Включённые скиллы из инвентаря используются сверху вниз (приоритет = порядок в списке). Кнопка берётся из Slot + 1.", "Enabled skills from the inventory are used from top to bottom (priority = list order). The key is taken from Slot + 1.", "背包中已启用的技能按从上到下的顺序使用（优先级 = 列表顺序）。按键取自 Slot + 1。", "有効にしたインベントリのスキルが上から順に使われます (優先度 = リストの順番)。ボタンは Slot + 1 から取得されます。", "인벤토리의 활성화된 스킬이 위에서 아래로 사용됩니다(우선순위 = 목록 순서). 버튼은 Slot + 1에서 가져옵니다.", "Las skills activadas del inventario se usan de arriba abajo (prioridad = orden de la lista). El botón se toma de Slot + 1.", "Les skills activés de l'inventaire sont utilisés de haut en bas (priorité = ordre de la liste). La touche vient de Slot + 1.", "Aktive Skills aus dem Inventar werden von oben nach unten verwendet (Priorität = Reihenfolge in der Liste). Die Taste ergibt sich aus Slot + 1.", "As skills ativadas do inventário são usadas de cima para baixo (prioridade = ordem na lista). O botão vem de Slot + 1.", "Le skill attive dell'inventario vengono usate dall'alto verso il basso (priorità = ordine nella lista). Il tasto è preso da Slot + 1." },
		{ "Название + Enter", "Name + Enter", "名称 + Enter", "名前 + Enter", "이름 + Enter", "Nombre + Enter", "Nom + Enter", "Name + Enter", "Nome + Enter", "Nome + Enter" },
		{ "Добавить скилл", "Add skill", "添加技能", "スキルを追加", "스킬 추가", "Añadir skill", "Ajouter un skill", "Skill hinzufügen", "Adicionar skill", "Aggiungi skill" },
		{ "Удалить последний свой скилл", "Delete last custom skill", "删除最后一个自定义技能", "最後に追加した自分のスキルを削除", "마지막 커스텀 스킬 삭제", "Eliminar mi última skill", "Supprimer ton dernier skill perso", "Letzten eigenen Skill löschen", "Remover minha última skill", "Elimina l'ultima skill personalizzata" },
		{ "Стамина / буст скорости", "Stamina / speed boost", "体力 / 加速", "スタミナ / スピードブースト", "스태미나 / 속도 부스트", "Estamina / boost de velocidad", "Endurance / boost de vitesse", "Ausdauer / Speed-Boost", "Stamina / boost de velocidade", "Stamina / boost di velocità" },
		{ "Буст скорости при низкой стамине", "Speed boost at low stamina", "低体力时加速", "スタミナ低下時にスピードブースト", "스태미나 낮을 때 속도 부스트", "Boost de velocidad con estamina baja", "Boost de vitesse si endurance faible", "Speed-Boost bei niedriger Ausdauer", "Boost de velocidade com stamina baixa", "Boost di velocità con stamina bassa" },
		{ "Низкая стамина (ниже)", "Low stamina (below)", "低体力（低于）", "スタミナ低下 (これ未満)", "낮은 스태미나 (이하)", "Estamina baja (por debajo de)", "Endurance faible (en dessous de)", "Niedrige Ausdauer (unter)", "Stamina baixa (abaixo de)", "Stamina bassa (sotto)" },
		{ "Вернуть скорость (от)", "Restore speed (from)", "恢复速度（从）", "速度を戻す (これ以上)", "속도 복구 (이상)", "Restaurar velocidad (desde)", "Rétablir la vitesse (à partir de)", "Tempo zurücksetzen (ab)", "Restaurar velocidade (a partir de)", "Ripristina velocità (da)" },
		{ "Призрачный мяч", "Ghost ball", "幽灵球", "ゴーストボール", "고스트 공", "Balón fantasma", "Ballon fantôme", "Ghost-Ball", "Bola fantasma", "Palla fantasma" },
		{ "Хитбоксы врагов", "Enemy hitboxes", "敌人碰撞盒", "敵のヒットボックス", "적 히트박스", "Hitboxes de enemigos", "Hitboxes ennemies", "Gegner-Hitboxen", "Hitboxes dos inimigos", "Hitbox dei nemici" },
		{ "Сфера вокруг призрака", "Sphere around ghost", "幽灵周围的球体", "ゴースト周りの球", "고스트 주위 구체", "Esfera alrededor del fantasma", "Sphère autour du fantôme", "Kugel um den Ghost", "Esfera ao redor do fantasma", "Sfera attorno al fantasma" },
		{ "Круг на земле", "Circle on the ground", "地面圆圈", "地面の円", "지면 원", "Círculo en el suelo", "Cercle au sol", "Kreis am Boden", "Círculo no chão", "Cerchio a terra" },
		{ "Подсветка угрожающих врагов", "Highlight threatening enemies", "高亮有威胁的敌人", "脅威となる敵をハイライト", "위협적인 적 강조", "Resaltar enemigos amenazantes", "Surbrillance des ennemis menaçants", "Bedrohliche Gegner hervorheben", "Destacar inimigos ameaçadores", "Evidenzia i nemici pericolosi" },
		{ "Звук при угрозе", "Sound on threat", "威胁音效", "脅威時のサウンド", "위협 시 소리", "Sonido ante amenaza", "Son en cas de menace", "Sound bei Bedrohung", "Som ao detectar ameaça", "Suono in caso di minaccia" },
		{ "M1 Tackle: ВЫКЛ", "M1 Tackle: OFF", "M1 Tackle：关", "M1 Tackle: OFF", "M1 Tackle: 꺼짐", "M1 Tackle: OFF", "M1 Tackle : OFF", "M1 Tackle: AUS", "M1 Tackle: OFF", "M1 Tackle: OFF" },
		{ "Нет призрака (lagghost)", "No ghost (lagghost)", "没有幽灵（lagghost）", "ゴーストなし (lagghost)", "고스트 없음 (lagghost)", "Sin fantasma (lagghost)", "Pas de fantôme (lagghost)", "Kein Ghost (lagghost)", "Sem fantasma (lagghost)", "Nessun fantasma (lagghost)" },
		{ "ОБЫЧНЫЙ", "NORMAL", "普通", "通常", "일반", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMALE" },
		{ "ЗАРАНЕЕ", "EARLY", "提前", "先行", "선제", "ANTICIPADO", "ANTICIPÉ", "VORZEITIG", "ANTECIPADO", "ANTICIPATO" },
		{ "%s | упр. %d мс | пинг %d мс", "{1} | lead {2} ms | ping {3} ms", "{1} | 提前量 {2} ms | Ping {3} ms", "{1} | 先読み {2} ms | ping {3} ms", "{1} | 리드 {2} ms | 핑 {3} ms", "{1} | antic. {2} ms | ping {3} ms", "{1} | antic. {2} ms | ping {3} ms", "{1} | Vorh. {2} ms | Ping {3} ms", "{1} | antec. {2} ms | ping {3} ms", "{1} | ant. {2} ms | ping {3} ms" },
		{ "МЯЧ В ЗОНЕ!", "BALL IN ZONE!", "球进入区域！", "ボールがゾーン内!", "공이 존 안에 있음!", "¡BALÓN EN LA ZONA!", "BALLON DANS LA ZONE !", "BALL IN DER ZONE!", "BOLA NA ZONA!", "PALLA NELLA ZONA!" },
		{ "M1 Tackle: ВКЛ", "M1 Tackle: ON", "M1 Tackle：开", "M1 Tackle: ON", "M1 Tackle: 켜짐", "M1 Tackle: ON", "M1 Tackle : ON", "M1 Tackle: AN", "M1 Tackle: ON", "M1 Tackle: ON" },
		{ "Бьёт M1 (подкат), когда мяч врага с Possession окажется в кубе вокруг призрака LagGhost (workspace.lagghost) — с упреждением по пингу. Если ты сам зажал ЛКМ, используется уменьшенное упреждение (режим «ОБЫЧНЫЙ»). Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить).", "Hits M1 (slide tackle) when the enemy's ball with Possession enters the cube around the LagGhost ghost (workspace.lagghost) — with ping-based lead. If you are holding LMB yourself, a reduced lead is used (“NORMAL” mode). Bind: click the button on the right, then press a key (Esc/Backspace — clear).", "当持有 Possession 的敌方球进入幽灵 LagGhost（workspace.lagghost）周围的方块时，按 M1（铲球），并按 Ping 提前。若你自己按住了左键，则使用较小的提前量（“普通”模式）。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。", "Possession を持つ敵のボールがゴースト LagGhost (workspace.lagghost) 周りの立方体に入ったら M1 (スライディング) を打ちます。pingによる先読み付き。自分で左クリックを押し続けている場合は、先読みが小さくなります (「通常」モード)。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。", "Possession을 가진 적의 공이 LagGhost 고스트(workspace.lagghost) 주위 큐브에 들어오면 M1(슬라이드 태클)을 칩니다. 핑 기준 리드가 적용됩니다. 직접 LMB를 누르고 있으면 줄어든 리드가 사용됩니다('일반' 모드). 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제).", "Golpea con M1 (tackle) cuando el balón del enemigo con Possession entra en el cubo alrededor del fantasma LagGhost (workspace.lagghost), con anticipación según el ping. Si mantienes LMB pulsado tú mismo, se usa una anticipación reducida (modo «NORMAL»). Bind: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar).", "Frappe M1 (tacle) quand le ballon de l'ennemi avec Possession entre dans le cube autour du fantôme LagGhost (workspace.lagghost), avec anticipation du ping. Si tu maintiens toi-même LMB, une anticipation réduite est utilisée (mode « NORMAL »). Bind : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer).", "Schlägt M1 (Slide-Tackle), sobald der Ball eines Gegners mit Possession im Würfel um den Ghost LagGhost (workspace.lagghost) ist – mit Ping-Vorhalt. Hältst du selbst LMB gedrückt, wird ein reduzierter Vorhalt verwendet (Modus „NORMAL“). Bind: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen).", "Aperta M1 (carrinho) quando a bola do inimigo com Possession entrar no cubo ao redor do fantasma LagGhost (workspace.lagghost) — com antecipação pelo ping. Se você mesmo estiver segurando o LMB, usa-se a antecipação reduzida (modo «NORMAL»). Bind: clique no botão à direita e depois na tecla (Esc/Backspace — limpar).", "Colpisce con M1 (scivolata) quando la palla del nemico con Possession entra nel cubo attorno al fantasma LagGhost (workspace.lagghost), con anticipo in base al ping. Se tieni premuto LMB, viene usato un anticipo ridotto (modalità «NORMALE»). Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella)." },
		{ "Хитбокс (куб)", "Hitbox (cube)", "碰撞盒（方块）", "ヒットボックス (立方体)", "히트박스 (큐브)", "Hitbox (cubo)", "Hitbox (cube)", "Hitbox (Würfel)", "Hitbox (cubo)", "Hitbox (cubo)" },
		{ "Смещение X", "Offset X", "偏移 X", "X オフセット", "오프셋 X", "Desplazamiento X", "Décalage X", "Versatz X", "Deslocamento X", "Spostamento X" },
		{ "Смещение Y", "Offset Y", "偏移 Y", "Y オフセット", "오프셋 Y", "Desplazamiento Y", "Décalage Y", "Versatz Y", "Deslocamento Y", "Spostamento Y" },
		{ "Смещение Z (вперёд/назад)", "Offset Z (forward/back)", "偏移 Z（前/后）", "Z オフセット (前/後)", "오프셋 Z (앞/뒤)", "Desplazamiento Z (adelante/atrás)", "Décalage Z (avant/arrière)", "Versatz Z (vor/zurück)", "Deslocamento Z (frente/trás)", "Spostamento Z (avanti/indietro)" },
		{ "Высота ног (от центра призрака)", "Feet height (from ghost center)", "脚部高度（距幽灵中心）", "足の高さ (ゴーストの中心から)", "발 높이 (고스트 중심 기준)", "Altura de los pies (desde el centro del fantasma)", "Hauteur des pieds (depuis le centre du fantôme)", "Fußhöhe (ab Ghost-Mitte)", "Altura dos pés (do centro do fantasma)", "Altezza dei piedi (dal centro del fantasma)" },
		{ "Показывать куб", "Show cube", "显示方块", "立方体を表示", "큐브 표시", "Mostrar cubo", "Afficher le cube", "Würfel anzeigen", "Mostrar cubo", "Mostra il cubo" },
		{ "Упреждение (пинг)", "Lead (ping)", "提前量（Ping）", "先読み (ping)", "리드 (핑)", "Anticipación (ping)", "Anticipation (ping)", "Vorhalt (Ping)", "Antecipação (ping)", "Anticipo (ping)" },
		{ "ЛКМ НЕ ЗАЖАТА (ЗАРАНЕЕ)", "LMB NOT HELD (EARLY)", "未按住左键（提前）", "左クリック未押下 (先行)", "LMB 안 누름 (선제)", "LMB NO PULSADO (ANTICIPADO)", "LMB RELÂCHÉ (ANTICIPÉ)", "LMB NICHT GEHALTEN (VORZEITIG)", "LMB NÃO SEGURADO (ANTECIPADO)", "LMB NON PREMUTO (ANTICIPATO)" },
		{ "ЛКМ ЗАЖАТА (ОБЫЧНЫЙ)", "LMB HELD (NORMAL)", "按住左键（普通）", "左クリック押下中 (通常)", "LMB 누름 (일반)", "LMB PULSADO (NORMAL)", "LMB MAINTENU (NORMAL)", "LMB GEHALTEN (NORMAL)", "LMB SEGURADO (NORMAL)", "LMB PREMUTO (NORMALE)" },
		{ "Множитель пинга", "Ping multiplier", "Ping 倍率", "Ping倍率", "핑 배수", "Multiplicador de ping", "Multiplicateur de ping", "Ping-Multiplikator", "Multiplicador de ping", "Moltiplicatore ping" },
		{ "ОБЩЕЕ", "GENERAL", "通用", "共通", "공통", "GENERAL", "GÉNÉRAL", "ALLGEMEIN", "GERAL", "GENERALE" },
		{ "Предсказание мяча и вращение", "Ball prediction and rotation", "球预测与旋转", "ボール予測と回転", "공 예측 및 회전", "Predicción del balón y rotación", "Prédiction du ballon et rotation", "Ballvorhersage und Rotation", "Previsão da bola e rotação", "Predizione della palla e rotazione" },
		{ "Учитывать гравитацию мяча", "Account for ball gravity", "考虑球的重力", "ボールの重力を考慮", "공 중력 반영", "Tener en cuenta la gravedad del balón", "Prendre en compte la gravité du ballon", "Ballschwerkraft berücksichtigen", "Considerar a gravidade da bola", "Considera la gravità della palla" },
		{ "Порог доверия скорости мяча", "Ball speed trust threshold", "球速可信阈值", "ボール速度の信頼しきい値", "공 속도 신뢰 임계값", "Umbral de confianza de la velocidad del balón", "Seuil de confiance de la vitesse du ballon", "Vertrauensschwelle der Ballgeschwindigkeit", "Limiar de confiança da velocidade da bola", "Soglia di affidabilità della velocità della palla" },
		{ "Учитывать вращение призрака", "Account for ghost rotation", "考虑幽灵旋转", "ゴーストの回転を考慮", "고스트 회전 반영", "Tener en cuenta la rotación del fantasma", "Prendre en compte la rotation du fantôme", "Ghost-Rotation berücksichtigen", "Considerar a rotação do fantasma", "Considera la rotazione del fantasma" },
		{ "Множитель вращения", "Rotation multiplier", "旋转倍率", "回転の倍率", "회전 배수", "Multiplicador de rotación", "Multiplicateur de rotation", "Rotations-Multiplikator", "Multiplicador de rotação", "Moltiplicatore di rotazione" },
		{ "Клик и условия", "Click and conditions", "点击与条件", "クリックと条件", "클릭 및 조건", "Clic y condiciones", "Clic et conditions", "Klick und Bedingungen", "Clique e condições", "Clic e condizioni" },
		{ "Только если у врага мяч (Possession)", "Only if the enemy has the ball (Possession)", "仅当敌人持球时（Possession）", "敵がボールを持っている時のみ (Possession)", "적이 공을 가진 경우에만 (Possession)", "Solo si el enemigo tiene el balón (Possession)", "Uniquement si l'ennemi a le ballon (Possession)", "Nur wenn der Gegner den Ball hat (Possession)", "Só se o inimigo tiver a bola (Possession)", "Solo se il nemico ha la palla (Possession)" },
		{ "Не бить, если у мяча IFrames", "Don't hit if the ball has IFrames", "球有 IFrames 时不打", "ボールに IFrames がある時は打たない", "공에 IFrames가 있으면 치지 않기", "No golpear si el balón tiene IFrames", "Ne pas frapper si le ballon a IFrames", "Nicht schlagen, wenn der Ball IFrames hat", "Não bater se a bola tiver IFrames", "Non colpire se la palla ha IFrames" },
		{ "Визуал и звук", "Visuals and sound", "视觉与声音", "ビジュアルとサウンド", "비주얼 및 사운드", "Visuales y sonido", "Visuel et son", "Visuals und Sound", "Visual e som", "Grafica e suono" },
		{ "Подсветка меня при угрозе", "Highlight me on threat", "受威胁时高亮自己", "脅威時に自分をハイライト", "위협 시 나를 강조", "Resaltarme ante una amenaza", "Surbrillance de moi en cas de menace", "Mich bei Bedrohung hervorheben", "Destacar a mim em caso de ameaça", "Evidenzia me in caso di minaccia" },
		{ "Подсветка врага с мячом", "Highlight enemy with the ball", "高亮持球敌人", "ボールを持つ敵をハイライト", "공을 가진 적 강조", "Resaltar al enemigo con el balón", "Surbrillance de l'ennemi avec le ballon", "Gegner mit Ball hervorheben", "Destacar inimigo com a bola", "Evidenzia il nemico con la palla" },
		{ "1: мяч у оппонента", "1: ball with opponent", "1：球在对手脚下", "1: ボールが相手側にある", "1: 공이 상대에게 있음", "1: balón en poder del oponente", "1 : ballon chez l'adversaire", "1: Ball beim Gegner", "1: bola com o oponente", "1: palla all'avversario" },
		{ "2: у оппонента или на земле", "2: with opponent or on the ground", "2：球在对手脚下或地面上", "2: 相手側または地面にある", "2: 상대에게 있거나 땅에 있음", "2: en poder del oponente o en el suelo", "2 : chez l'adversaire ou au sol", "2: beim Gegner oder am Boden", "2: com o oponente ou no chão", "2: all'avversario o a terra" },
		{ "Режим %s | Glide: %s (%s ст/с)", "Mode {1} | Glide: {2} ({3} studs/s)", "模式 {1} | Glide：{2}（{3} 格/s）", "モード {1} | Glide: {2} ({3} スタッド/秒)", "모드 {1} | Glide: {2} ({3} 스터드/s)", "Modo {1} | Glide: {2} ({3} studs/s)", "Mode {1} | Glide : {2} ({3} studs/s)", "Modus {1} | Glide: {2} ({3} Studs/s)", "Modo {1} | Glide: {2} ({3} studs/s)", "Modalità {1} | Glide: {2} ({3} studs/s)" },
		{ "Слайд: каст!", "Slide: casting!", "铲球：施放中！", "スライディング: 発動中!", "슬라이드: 시전!", "Slide: ¡cast!", "Slide : cast !", "Slide: Cast!", "Slide: conjurando!", "Scivolata: in corso!" },
		{ "Нет VirtualInputManager", "No VirtualInputManager", "缺少 VirtualInputManager", "VirtualInputManager がありません", "VirtualInputManager 없음", "Falta VirtualInputManager", "Pas de VirtualInputManager", "Kein VirtualInputManager", "Sem VirtualInputManager", "Manca VirtualInputManager" },
		{ "Слайд: заблокирован", "Slide: blocked", "铲球：已阻止", "スライディング: ブロック中", "슬라이드: 차단됨", "Slide: bloqueado", "Slide : bloqué", "Slide: gesperrt", "Slide: bloqueado", "Scivolata: bloccata" },
		{ "Ждёт мяч (режим ", "Waiting for ball (mode ", "等待球（模式 ", "ボール待ち (モード ", "공 대기 중 (모드 ", "Esperando balón (modo ", "Attend le ballon (mode ", "Wartet auf Ball (Modus ", "Esperando a bola (modo ", "In attesa della palla (modalità " },
		{ "Slide Tackle: ВКЛ", "Slide Tackle: ON", "Slide Tackle：开", "Slide Tackle: ON", "Slide Tackle: 켜짐", "Slide Tackle: ON", "Slide Tackle : ON", "Slide Tackle: AN", "Slide Tackle: ON", "Slide Tackle: ON" },
		{ "Slide Tackle: ВЫКЛ", "Slide Tackle: OFF", "Slide Tackle：关", "Slide Tackle: OFF", "Slide Tackle: 꺼짐", "Slide Tackle: OFF", "Slide Tackle : OFF", "Slide Tackle: AUS", "Slide Tackle: OFF", "Slide Tackle: OFF" },
		{ "Клавиша такла в игре", "In-game tackle key", "游戏内铲球键", "ゲーム内のタックルキー", "게임 내 태클 키", "Tecla de tackle en el juego", "Touche de tacle en jeu", "Tackle-Taste im Spiel", "Tecla de tackle no jogo", "Tasto del tackle nel gioco" },
		{ "Режим: ", "Mode: ", "模式: ", "モード: ", "모드: ", "Modo: ", "Mode : ", "Modus: ", "Modo: ", "Modalità: " },
		{ "Glide (талант)", "Glide (talent)", "Glide（天赋）", "Glide (タレント)", "Glide (탤런트)", "Glide (talento)", "Glide (talent)", "Glide (Talent)", "Glide (talento)", "Glide (talento)" },
		{ "Целится в мяч (/e ball) и жмёт такл с упреждением по пингу, скорости мяча и твоему движению. Режим 1 — бьёт только когда мяч у оппонента, режим 2 — ещё и когда мяч свободен на земле. Режим и Glide переключаются только здесь, горячих клавиш на них нет. Бинд: нажми кнопку справа, затем клавишу.", "Aims at the ball (/e ball) and presses tackle with a lead based on ping, ball speed and your movement. Mode 1 — hits only when the opponent has the ball, mode 2 — also when the ball is loose on the ground. Mode and Glide are switched only here, there are no hotkeys for them. Bind: click the button on the right, then press a key.", "瞄准球（/e ball），按 Ping、球速和你的移动提前按下铲球。模式 1 — 仅在球在对手脚下时出脚，模式 2 — 球自由落在地面时也出脚。模式和 Glide 只能在此切换，没有快捷键。按键绑定：点击右侧按钮后按键。", "ボール (/e ball) を狙い、ping、ボール速度、自分の動きを先読みしてタックルを押します。モード1は相手がボールを持っている時のみ、モード2は地面でボールがフリーの時も打ちます。モードと Glide はここでのみ切り替えられ、ホットキーはありません。キーバインド: 右のボタンを押してからキーを押します。", "핑, 공 속도, 내 움직임을 고려한 리드로 공을 조준해 태클을 누릅니다(/e ball). 모드 1은 공이 상대에게 있을 때만, 모드 2는 공이 땅에 떨어져 있을 때도 칩니다. 모드와 Glide는 여기서만 전환하며 단축키는 없습니다. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요.", "Apunta al balón (/e ball) y pulsa el tackle con anticipación según el ping, la velocidad del balón y tu movimiento. Modo 1 — golpea solo cuando el balón está en poder del oponente, modo 2 — también cuando está libre en el suelo. El modo y Glide se cambian solo aquí, no tienen atajos. Bind: pulsa el botón de la derecha y luego una tecla.", "Vise le ballon (/e ball) et déclenche le tacle avec anticipation selon le ping, la vitesse du ballon et ton mouvement. Mode 1 — frappe uniquement quand le ballon est chez l'adversaire, mode 2 — aussi quand le ballon est libre au sol. Le mode et Glide se changent uniquement ici, sans raccourci clavier. Bind : clique sur le bouton à droite, puis sur une touche.", "Zielt auf den Ball (/e ball) und drückt Tackle mit Vorhalt nach Ping, Ballgeschwindigkeit und deiner Bewegung. Modus 1 – schlägt nur, wenn der Gegner den Ball hat, Modus 2 – auch, wenn der Ball frei am Boden liegt. Modus und Glide werden nur hier umgeschaltet, es gibt keine Hotkeys dafür. Bind: auf die Schaltfläche rechts klicken, dann Taste drücken.", "Mira na bola (/e ball) e aperta o tackle com antecipação pelo ping, pela velocidade da bola e pelo seu movimento. Modo 1 — só ataca quando a bola está com o oponente, modo 2 — também quando a bola está livre no chão. O modo e o Glide só são alternados aqui, não há teclas de atalho para eles. Bind: clique no botão à direita e depois na tecla.", "Mira alla palla (/e ball) e preme il tackle con anticipo in base a ping, velocità della palla e al tuo movimento. Modalità 1 — colpisce solo quando la palla è all'avversario, modalità 2 — anche quando la palla è libera a terra. Modalità e Glide si cambiano solo qui, non ci sono tasti rapidi. Bind: clicca il pulsante a destra, poi premi un tasto." },
		{ "Слайд и хитбокс", "Slide and hitbox", "滑铲与碰撞盒", "スライディングとヒットボックス", "슬라이드와 히트박스", "Slide y hitbox", "Slide et hitbox", "Slide und Hitbox", "Slide e hitbox", "Scivolata e hitbox" },
		{ "Скорость слайда (студ/с)", "Slide speed (studs/s)", "滑铲速度（格/s）", "スライディング速度 (スタッド/秒)", "슬라이드 속도 (스터드/s)", "Velocidad del slide (studs/s)", "Vitesse du slide (studs/s)", "Slide-Tempo (Studs/s)", "Velocidade do slide (studs/s)", "Velocità della scivolata (studs/s)" },
		{ "Скорость слайда с Glide (студ/с)", "Slide speed with Glide (studs/s)", "Glide 滑铲速度（格/s）", "Glide時のスライディング速度 (スタッド/秒)", "Glide 슬라이드 속도 (스터드/s)", "Velocidad del slide con Glide (studs/s)", "Vitesse du slide avec Glide (studs/s)", "Slide-Tempo mit Glide (Studs/s)", "Velocidade do slide com Glide (studs/s)", "Velocità della scivolata con Glide (studs/s)" },
		{ "Длительность слайда (сек)", "Slide duration (s)", "滑铲持续时间（s）", "スライディングの長さ (秒)", "슬라이드 지속 시간 (초)", "Duración del slide (s)", "Durée du slide (s)", "Slide-Dauer (s)", "Duração do slide (s)", "Durata della scivolata (s)" },
		{ "Размер хитбокса (куб)", "Hitbox size (cube)", "碰撞盒大小（方块）", "ヒットボックスのサイズ (立方体)", "히트박스 크기 (큐브)", "Tamaño del hitbox (cubo)", "Taille de la hitbox (cube)", "Hitbox-Größe (Würfel)", "Tamanho do hitbox (cubo)", "Dimensione hitbox (cubo)" },
		{ "Задержка старта слайда (сек)", "Slide start delay (s)", "滑铲起步延迟（s）", "スライディング開始の遅延 (秒)", "슬라이드 시작 지연 (초)", "Retraso de inicio del slide (s)", "Délai de départ du slide (s)", "Startverzögerung des Slides (s)", "Atraso de início do slide (s)", "Ritardo di avvio scivolata (s)" },
		{ "Высота центра над землёй", "Center height above ground", "中心离地高度", "中心の地面からの高さ", "중심의 지면 위 높이", "Altura del centro sobre el suelo", "Hauteur du centre au-dessus du sol", "Höhe der Mitte über dem Boden", "Altura do centro acima do chão", "Altezza del centro dal terreno" },
		{ "Точность прицела", "Aim accuracy", "瞄准精度", "狙いの精度", "조준 정확도", "Precisión de puntería", "Précision de visée", "Zielgenauigkeit", "Precisão da mira", "Precisione della mira" },
		{ "Запас уверенности (студы)", "Confidence margin (studs)", "置信余量（格）", "信頼の余裕 (スタッド)", "신뢰 여유 (스터드)", "Margen de confianza (studs)", "Marge de confiance (studs)", "Sicherheitspuffer (Studs)", "Margem de confiança (studs)", "Margine di sicurezza (studs)" },
		{ "Сжатие по скорости мяча", "Shrink by ball speed", "按球速压缩", "ボール速度による圧縮", "공 속도에 따른 축소", "Compresión por velocidad del balón", "Compression selon la vitesse du ballon", "Stauchung nach Ballgeschwindigkeit", "Compressão pela velocidade da bola", "Compressione in base alla velocità della palla" },
		{ "Мягкость перед нажатием (студы)", "Softness before pressing (studs)", "按键前宽容度（格）", "押す前の許容幅 (スタッド)", "입력 전 완충 (스터드)", "Holgura antes de pulsar (studs)", "Souplesse avant l'appui (studs)", "Toleranz vor dem Drücken (Studs)", "Folga antes do aperto (studs)", "Tolleranza prima della pressione (studs)" },
		{ "История позиций мяча (сек)", "Ball position history (s)", "球位置历史（s）", "ボール位置の履歴 (秒)", "공 위치 기록 (초)", "Historial de posiciones del balón (s)", "Historique des positions du ballon (s)", "Positionshistorie des Balls (s)", "Histórico de posições da bola (s)", "Storico delle posizioni della palla (s)" },
		{ "Мин. интервал скорости мяча (сек)", "Min. ball speed interval (s)", "球速最小间隔（s）", "ボール速度の最小間隔 (秒)", "공 속도 최소 간격 (초)", "Intervalo mín. de velocidad del balón (s)", "Intervalle min. de vitesse du ballon (s)", "Min. Intervall der Ballgeschwindigkeit (s)", "Intervalo mín. da velocidade da bola (s)", "Intervallo min. velocità della palla (s)" },
		{ "Сглаживание пинга (1 = нет)", "Ping smoothing (1 = none)", "Ping 平滑（1 = 无）", "pingの平滑化 (1 = なし)", "핑 스무딩 (1 = 없음)", "Suavizado del ping (1 = ninguno)", "Lissage du ping (1 = aucun)", "Ping-Glättung (1 = keine)", "Suavização do ping (1 = nenhuma)", "Smussatura del ping (1 = nessuna)" },
		{ "Доворот перед нажатием (сек)", "Pre-turn before pressing (s)", "按键前预转向（s）", "押す前の補正回転 (秒)", "입력 전 보정 회전 (초)", "Giro previo a la pulsación (s)", "Réorientation avant l'appui (s)", "Nachdrehen vor dem Drücken (s)", "Ajuste de giro antes do aperto (s)", "Correzione di rotazione prima della pressione (s)" },
		{ "Держать управление после слайда (сек)", "Hold controls after slide (s)", "滑铲后保持控制（s）", "スライディング後の操作保持 (秒)", "슬라이드 후 조작 유지 (초)", "Mantener el control tras el slide (s)", "Garder le contrôle après le slide (s)", "Steuerung nach dem Slide halten (s)", "Manter controle após o slide (s)", "Mantieni il controllo dopo la scivolata (s)" },
		{ "Подруливать к мячу во время слайда", "Steer toward ball during slide", "滑铲时向球微调方向", "スライディング中にボールへ寄せる", "슬라이드 중 공 쪽으로 조향", "Corregir rumbo hacia el balón durante el slide", "Corriger vers le ballon pendant le slide", "Während des Slides zum Ball nachsteuern", "Corrigir rumo à bola durante o slide", "Correggi verso la palla durante la scivolata" },
		{ "Пауза после отмены (сек)", "Pause after abort (s)", "取消后的间隔（s）", "キャンセル後の待機 (秒)", "취소 후 대기 (초)", "Pausa tras cancelar (s)", "Pause après annulation (s)", "Pause nach Abbruch (s)", "Pausa após cancelar (s)", "Pausa dopo l'annullamento (s)" },
		{ "Не бить, если у мяча/держателя IFrames", "Don't hit if the ball/holder has IFrames", "球/持球者有 IFrames 时不打", "ボール/保持者に IFrames がある時は打たない", "공/소유자에게 IFrames가 있으면 치지 않기", "No golpear si el balón/poseedor tiene IFrames", "Ne pas frapper si le ballon/porteur a IFrames", "Nicht schlagen, wenn Ball/Besitzer IFrames hat", "Não bater se a bola/o portador tiver IFrames", "Non colpire se la palla/chi la tiene ha IFrames" },
		{ "НЕ ЖАТЬ ТАКЛ, ЕСЛИ У МЕНЯ ЕСТЬ", "DON'T PRESS TACKLE IF I HAVE", "我有以下状态时不按铲球", "自分が以下を持っている時はタックルしない", "내게 다음이 있으면 태클 누르지 않기", "NO PULSAR TACKLE SI TENGO", "NE PAS TACLER SI J'AI", "TACKLE NICHT DRÜCKEN, WENN ICH HABE", "NÃO APERTAR TACKLE SE EU TIVER", "NON PREMERE IL TACKLE SE HO" },
		{ "Точка встречи (прицел)", "Meeting point (aim)", "交汇点（准星）", "合流ポイント (照準)", "만나는 지점 (조준점)", "Punto de encuentro (mira)", "Point de rencontre (visée)", "Treffpunkt (Zielpunkt)", "Ponto de encontro (mira)", "Punto d'incontro (mira)" },
		{ "Куб хитбокса во время каста", "Hitbox cube during cast", "施放时显示碰撞盒方块", "発動中にヒットボックスの立方体を表示", "시전 중 히트박스 큐브", "Cubo del hitbox durante el cast", "Cube de hitbox pendant le cast", "Hitbox-Würfel während des Casts", "Cubo do hitbox durante a conjuração", "Cubo dell'hitbox durante il cast" },
		{ "1: пропускать мяч с Kicked", "1: skip ball with Kicked", "1：跳过带 Kicked 的球", "1: Kicked のボールはスキップ", "1: Kicked 공은 건너뜀", "1: ignorar el balón con Kicked", "1 : ignorer le ballon avec Kicked", "1: Ball mit Kicked überspringen", "1: ignorar bola com Kicked", "1: ignora la palla con Kicked" },
		{ "2: бить только мяч с Kicked", "2: hit only ball with Kicked", "2：只打带 Kicked 的球", "2: Kicked のボールのみ打つ", "2: Kicked 공만 치기", "2: golpear solo el balón con Kicked", "2 : frapper uniquement le ballon avec Kicked", "2: nur Ball mit Kicked schlagen", "2: bater só na bola com Kicked", "2: colpisci solo la palla con Kicked" },
		{ "3: не проверять Kicked", "3: don't check Kicked", "3：不检查 Kicked", "3: Kicked をチェックしない", "3: Kicked 확인 안 함", "3: no comprobar Kicked", "3 : ne pas vérifier Kicked", "3: Kicked nicht prüfen", "3: não verificar Kicked", "3: non controllare Kicked" },
		{ "Auto Shot: ВЫКЛ", "Auto Shot: OFF", "Auto Shot：关", "Auto Shot: OFF", "Auto Shot: 꺼짐", "Auto Shot: OFF", "Auto Shot : OFF", "Auto Shot: AUS", "Auto Shot: OFF", "Auto Shot: OFF" },
		{ "ETA: %.3fс", "ETA: {1}s", "ETA：{1} s", "ETA: {1}秒", "ETA: {1}초", "ETA: {1}s", "ETA : {1} s", "ETA: {1} s", "ETA: {1} s", "ETA: {1}s" },
		{ "Jump in: %.3fс", "Jump in: {1}s", "Jump in：{1} s", "Jump in: {1}秒", "Jump in: {1}초", "Jump in: {1}s", "Jump in : {1} s", "Jump in: {1} s", "Jump in: {1} s", "Jump in: {1}s" },
		{ "Пинг: %d мс | выстрелы: %d", "Ping: {1} ms | shots: {2}", "Ping：{1} ms | 射门：{2}", "Ping: {1} ms | シュート数: {2}", "핑: {1} ms | 슛: {2}", "Ping: {1} ms | disparos: {2}", "Ping : {1} ms | tirs : {2}", "Ping: {1} ms | Schüsse: {2}", "Ping: {1} ms | chutes: {2}", "Ping: {1} ms | tiri: {2}" },
		{ "УДАР!", "SHOT!", "射门！", "シュート!", "슛!", "¡TIRO!", "TIR !", "SCHUSS!", "CHUTE!", "TIRO!" },
		{ "Auto Shot: цель найдена", "Auto Shot: target found", "Auto Shot：已找到目标", "Auto Shot: ターゲット発見", "Auto Shot: 목표 발견", "Auto Shot: objetivo encontrado", "Auto Shot : cible trouvée", "Auto Shot: Ziel gefunden", "Auto Shot: alvo encontrado", "Auto Shot: bersaglio trovato" },
		{ "Auto Shot: ВКЛ", "Auto Shot: ON", "Auto Shot：开", "Auto Shot: ON", "Auto Shot: 켜짐", "Auto Shot: ON", "Auto Shot : ON", "Auto Shot: AN", "Auto Shot: ON", "Auto Shot: ON" },
		{ "Loft (взгляд вверх перед ударом)", "Loft (look up before shooting)", "Loft（射门前视角向上）", "Loft (シュート前に上を向く)", "Loft (슛 전 위쪽 보기)", "Loft (mirar arriba antes del tiro)", "Loft (regard vers le haut avant le tir)", "Loft (Blick nach oben vor dem Schuss)", "Loft (olhar para cima antes do chute)", "Loft (sguardo in alto prima del tiro)" },
		{ "Бинд Loft", "Loft bind", "Loft 按键", "Loft キー", "Loft 바인드", "Bind de Loft", "Bind Loft", "Loft-Bind", "Bind do Loft", "Bind Loft" },
		{ "Бьёт M1 по свободному мячу (Football), когда он входит в хитбокс вокруг призрака LagGhost (workspace.lagghost), с упреждением по пингу. Сам прыгает за высокими мячами. Размеры хитбокса и режимы Flow/Inbox настраиваются ниже. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить).", "Hits M1 on a free ball (Football) when it enters the hitbox around the LagGhost ghost (workspace.lagghost), with ping-based lead. Jumps for high balls on its own. Hitbox sizes and Flow/Inbox modes are configured below. Bind: click the button on the right, then press a key (Esc/Backspace — clear).", "当自由球（Football）进入幽灵 LagGhost（workspace.lagghost）周围的碰撞盒时按 M1，并按 Ping 提前。会自动跳起去够高球。碰撞盒大小和 Flow/Inbox 模式可在下方调整。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。", "ゴースト LagGhost (workspace.lagghost) 周りのヒットボックスにフリーのボール (Football) が入ったら、pingの先読み付きで M1 を打ちます。高いボールには自分でジャンプします。ヒットボックスのサイズと Flow/Inbox モードは下で設定できます。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。", "자유로운 공(Football)이 LagGhost 고스트(workspace.lagghost) 주위 히트박스에 들어오면 핑 기준 리드로 M1을 칩니다. 높은 공은 스스로 점프해서 잡습니다. 히트박스 크기와 Flow/Inbox 모드는 아래에서 설정합니다. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제).", "Golpea con M1 el balón libre (Football) cuando entra en el hitbox alrededor del fantasma LagGhost (workspace.lagghost), con anticipación según el ping. Salta solo a por los balones altos. Los tamaños del hitbox y los modos Flow/Inbox se ajustan abajo. Bind: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar).", "Frappe M1 sur un ballon libre (Football) quand il entre dans la hitbox autour du fantôme LagGhost (workspace.lagghost), avec anticipation du ping. Saute tout seul pour les ballons hauts. Les tailles de hitbox et les modes Flow/Inbox se règlent plus bas. Bind : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer).", "Schlägt M1 auf einen freien Ball (Football), sobald er in die Hitbox um den Ghost LagGhost (workspace.lagghost) gelangt, mit Ping-Vorhalt. Springt selbst nach hohen Bällen. Hitbox-Größen und die Modi Flow/Inbox lassen sich unten einstellen. Bind: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen).", "Aperta M1 na bola livre (Football) quando ela entra no hitbox ao redor do fantasma LagGhost (workspace.lagghost), com antecipação pelo ping. Pula sozinho para bolas altas. Os tamanhos do hitbox e os modos Flow/Inbox são configurados abaixo. Bind: clique no botão à direita e depois na tecla (Esc/Backspace — limpar).", "Colpisce con M1 la palla libera (Football) quando entra nell'hitbox attorno al fantasma LagGhost (workspace.lagghost), con anticipo in base al ping. Salta da solo per le palle alte. Dimensioni dell'hitbox e modalità Flow/Inbox si regolano sotto. Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella)." },
		{ "Хитбокс (обычный)", "Hitbox (normal)", "碰撞盒（普通）", "ヒットボックス (通常)", "히트박스 (일반)", "Hitbox (normal)", "Hitbox (normale)", "Hitbox (normal)", "Hitbox (normal)", "Hitbox (normale)" },
		{ "Размер Y", "Size Y", "大小 Y", "サイズ Y", "크기 Y", "Tamaño Y", "Taille Y", "Größe Y", "Tamanho Y", "Dimensione Y" },
		{ "Высота досягаемости (Y)", "Reach height (Y)", "触及高度（Y）", "リーチの高さ (Y)", "도달 높이 (Y)", "Altura de alcance (Y)", "Hauteur de portée (Y)", "Reichweite in der Höhe (Y)", "Altura de alcance (Y)", "Altezza di raggio (Y)" },
		{ "Показывать хитбокс", "Show hitbox", "显示碰撞盒", "ヒットボックスを表示", "히트박스 표시", "Mostrar hitbox", "Afficher la hitbox", "Hitbox anzeigen", "Mostrar hitbox", "Mostra hitbox" },
		{ "Хитбокс: Flow (Galaxy)", "Hitbox: Flow (Galaxy)", "碰撞盒：Flow（Galaxy）", "ヒットボックス: Flow (Galaxy)", "히트박스: Flow (Galaxy)", "Hitbox: Flow (Galaxy)", "Hitbox : Flow (Galaxy)", "Hitbox: Flow (Galaxy)", "Hitbox: Flow (Galaxy)", "Hitbox: Flow (Galaxy)" },
		{ "Использовать режим Flow", "Use Flow mode", "使用 Flow 模式", "Flow モードを使う", "Flow 모드 사용", "Usar el modo Flow", "Utiliser le mode Flow", "Flow-Modus verwenden", "Usar o modo Flow", "Usa la modalità Flow" },
		{ "Размер Z", "Size Z", "大小 Z", "サイズ Z", "크기 Z", "Tamaño Z", "Taille Z", "Größe Z", "Tamanho Z", "Dimensione Z" },
		{ "Хитбокс: Inbox", "Hitbox: Inbox", "碰撞盒：Inbox", "ヒットボックス: Inbox", "히트박스: Inbox", "Hitbox: Inbox", "Hitbox : Inbox", "Hitbox: Inbox", "Hitbox: Inbox", "Hitbox: Inbox" },
		{ "Использовать режим Inbox", "Use Inbox mode", "使用 Inbox 模式", "Inbox モードを使う", "Inbox 모드 사용", "Usar el modo Inbox", "Utiliser le mode Inbox", "Inbox-Modus verwenden", "Usar o modo Inbox", "Usa la modalità Inbox" },
		{ "ТОЛЬКО INBOX", "INBOX ONLY", "仅 INBOX", "INBOX のみ", "INBOX 전용", "SOLO INBOX", "INBOX UNIQUEMENT", "NUR INBOX", "SÓ INBOX", "SOLO INBOX" },
		{ "Размер X", "Size X", "大小 X", "サイズ X", "크기 X", "Tamaño X", "Taille X", "Größe X", "Tamanho X", "Dimensione X" },
		{ "Уменьшение по Y при Hold M1", "Y reduction on Hold M1", "Hold M1 时 Y 缩减", "Hold M1 時の Y 縮小", "Hold M1 시 Y 축소", "Reducción en Y con Hold M1", "Réduction en Y avec Hold M1", "Y-Verkleinerung bei Hold M1", "Redução em Y com Hold M1", "Riduzione su Y con Hold M1" },
		{ "Упреждение и пинг", "Lead and ping", "提前量与 Ping", "先読みとping", "리드와 핑", "Anticipación y ping", "Anticipation et ping", "Vorhalt und Ping", "Antecipação e ping", "Anticipo e ping" },
		{ "Запасной пинг (мс)", "Fallback ping (ms)", "备用 Ping（ms）", "予備のping (ms)", "예비 핑 (ms)", "Ping de reserva (ms)", "Ping de secours (ms)", "Ersatz-Ping (ms)", "Ping reserva (ms)", "Ping di riserva (ms)" },
		{ "Сглаживание пинга", "Ping smoothing", "Ping 平滑", "pingの平滑化", "핑 스무딩", "Suavizado del ping", "Lissage du ping", "Ping-Glättung", "Suavização do ping", "Smussatura del ping" },
		{ "Макс. пинг (сек)", "Max ping (s)", "最大 Ping（s）", "最大ping (秒)", "최대 핑 (초)", "Ping máx. (s)", "Ping max. (s)", "Max. Ping (s)", "Ping máx. (s)", "Ping max. (s)" },
		{ "Поправка (сек): + раньше, - позже", "Offset (s): + earlier, - later", "修正（s）：+ 更早，- 更晚", "補正 (秒): + 早く、- 遅く", "보정 (초): + 더 일찍, - 더 늦게", "Corrección (s): + antes, - después", "Correction (s) : + plus tôt, - plus tard", "Korrektur (s): + früher, - später", "Ajuste (s): + mais cedo, - mais tarde", "Correzione (s): + prima, - dopo" },
		{ "Множитель задержки удара", "Shot delay multiplier", "出脚延迟倍率", "シュート遅延の倍率", "슛 지연 배수", "Multiplicador del retraso del tiro", "Multiplicateur du délai de frappe", "Multiplikator der Schussverzögerung", "Multiplicador do atraso do chute", "Moltiplicatore del ritardo del tiro" },
		{ "Раньше без Hold (× пинг)", "Earlier without Hold (× ping)", "无 Hold 时提前（× Ping）", "Hold なしで早める (× ping)", "Hold 없을 때 더 일찍 (× 핑)", "Antes sin Hold (× ping)", "Plus tôt sans Hold (× ping)", "Früher ohne Hold (× Ping)", "Mais cedo sem Hold (× ping)", "Prima senza Hold (× ping)" },
		{ "Предсказание мяча", "Ball prediction", "球预测", "ボール予測", "공 예측", "Predicción del balón", "Prédiction du ballon", "Ballvorhersage", "Previsão da bola", "Predizione della palla" },
		{ "Горизонт (сек)", "Horizon (s)", "预测时间范围（s）", "先読み時間 (秒)", "범위 (초)", "Horizonte (s)", "Horizon (s)", "Horizont (s)", "Horizonte (s)", "Orizzonte (s)" },
		{ "Клик", "Click", "点击", "クリック", "클릭", "Clic", "Clic", "Klick", "Clique", "Clic" },
		{ "Кулдаун клика (сек)", "Click cooldown (s)", "点击冷却（s）", "クリックのクールダウン (秒)", "클릭 쿨다운 (초)", "Cooldown del clic (s)", "Cooldown du clic (s)", "Klick-Cooldown (s)", "Cooldown do clique (s)", "Cooldown del clic (s)" },
		{ "Повтор по тому же мячу (сек)", "Repeat on same ball (s)", "同一球重复冷却（s）", "同じボールへの再実行 (秒)", "같은 공 재타격 간격 (초)", "Repetición sobre el mismo balón (s)", "Répétition sur le même ballon (s)", "Wiederholung beim selben Ball (s)", "Repetição na mesma bola (s)", "Ripetizione sulla stessa palla (s)" },
		{ "Hold M1 только с ChargingKick", "Hold M1 only with ChargingKick", "仅在 ChargingKick 时 Hold M1", "Hold M1 は ChargingKick 時のみ", "Hold M1은 ChargingKick일 때만", "Hold M1 solo con ChargingKick", "Hold M1 uniquement avec ChargingKick", "Hold M1 nur mit ChargingKick", "Hold M1 só com ChargingKick", "Hold M1 solo con ChargingKick" },
		{ "Авто-прыжок", "Auto-jump", "自动跳跃", "オートジャンプ", "자동 점프", "Salto automático", "Saut auto", "Auto-Sprung", "Pulo automático", "Salto automatico" },
		{ "Упреждение прыжка (× пинг)", "Jump lead (× ping)", "跳跃提前量（× Ping）", "ジャンプの先読み (× ping)", "점프 리드 (× 핑)", "Anticipación del salto (× ping)", "Anticipation du saut (× ping)", "Sprung-Vorhalt (× Ping)", "Antecipação do pulo (× ping)", "Anticipo del salto (× ping)" },
		{ "Мин. высота над досягаемостью", "Min. height above reach", "高于触及高度的最小值", "リーチ上の最小高さ", "도달 높이 위 최소 높이", "Altura mín. sobre el alcance", "Hauteur min. au-dessus de la portée", "Min. Höhe über der Reichweite", "Altura mín. acima do alcance", "Altezza min. sopra il raggio" },
		{ "Запас по высоте прыжка", "Jump height margin", "跳跃高度余量", "ジャンプ高さの余裕", "점프 높이 여유", "Margen de altura del salto", "Marge de hauteur du saut", "Puffer der Sprunghöhe", "Margem de altura do pulo", "Margine sull'altezza del salto" },
		{ "Горизонт прыжка (сек)", "Jump horizon (s)", "跳跃时间范围（s）", "ジャンプの先読み時間 (秒)", "점프 범위 (초)", "Horizonte del salto (s)", "Horizon du saut (s)", "Sprung-Horizont (s)", "Horizonte do pulo (s)", "Orizzonte del salto (s)" },
		{ "Кулдаун прыжка (сек)", "Jump cooldown (s)", "跳跃冷却（s）", "ジャンプのクールダウン (秒)", "점프 쿨다운 (초)", "Cooldown del salto (s)", "Cooldown du saut (s)", "Sprung-Cooldown (s)", "Cooldown do pulo (s)", "Cooldown del salto (s)" },
		{ "Пауза после удара (сек)", "Pause after shot (s)", "出脚后间隔（s）", "シュート後の待機 (秒)", "슛 후 대기 (초)", "Pausa tras el golpe (s)", "Pause après la frappe (s)", "Pause nach dem Schuss (s)", "Pausa após o chute (s)", "Pausa dopo il tiro (s)" },
		{ "Удержание Space (сек)", "Space hold time (s)", "Space 按住时间（s）", "Space の押下時間 (秒)", "Space 유지 시간 (초)", "Duración de Space (s)", "Durée d'appui sur Space (s)", "Space halten (s)", "Tempo de Space pressionado (s)", "Pressione di Space (s)" },
		{ "Допуск опоздания (сек)", "Lateness tolerance (s)", "迟到容差（s）", "遅れの許容 (秒)", "지각 허용 오차 (초)", "Tolerancia de retraso (s)", "Tolérance de retard (s)", "Verspätungstoleranz (s)", "Tolerância de atraso (s)", "Tolleranza di ritardo (s)" },
		{ "Угол вверх (градусы)", "Upward angle (degrees)", "向上角度（度）", "上向き角度 (度)", "위쪽 각도 (도)", "Ángulo hacia arriba (grados)", "Angle vers le haut (degrés)", "Winkel nach oben (Grad)", "Ângulo para cima (graus)", "Angolo verso l'alto (gradi)" },
		{ "За сколько до клика (сек)", "How long before the click (s)", "点击前多久（s）", "クリックの何秒前か (秒)", "클릭 몇 초 전 (초)", "Cuánto antes del clic (s)", "Combien avant le clic (s)", "Wie lange vor dem Klick (s)", "Quanto antes do clique (s)", "Quanto prima del clic (s)" },
		{ "Запас удержания (сек)", "Hold margin (s)", "按住余量（s）", "保持の余裕 (秒)", "유지 여유 (초)", "Margen de mantenimiento (s)", "Marge de maintien (s)", "Halte-Puffer (s)", "Margem de retenção (s)", "Margine di mantenimento (s)" },
		{ "Вернуть взгляд после удара (сек)", "Restore view after shot (s)", "出脚后恢复视角（s）", "シュート後に視点を戻す (秒)", "슛 후 시선 복구 (초)", "Devolver la mirada tras el tiro (s)", "Rétablir le regard après le tir (s)", "Blick nach dem Schuss zurücksetzen (s)", "Devolver o olhar após o chute (s)", "Ripristina lo sguardo dopo il tiro (s)" },
		{ "ES / BHT: ВЫКЛ", "ES / BHT: OFF", "ES / BHT：关", "ES / BHT: OFF", "ES / BHT: 꺼짐", "ES / BHT: OFF", "ES / BHT : OFF", "ES / BHT: AUS", "ES / BHT: OFF", "ES / BHT: OFF" },
		{ " выкл", " off", " 关", " OFF", " 꺼짐", " desact.", " off", " aus", " desl.", " off" },
		{ " КД", " CD", " CD", " CD", " CD", " CD", " CD", " CD", " CD", " CD" },
		{ "Мячей: %d | пинг %d мс", "Balls: {1} | ping {2} ms", "球数：{1} | Ping {2} ms", "ボール: {1} | ping {2} ms", "공: {1} | 핑 {2} ms", "Balones: {1} | ping {2} ms", "Ballons : {1} | ping {2} ms", "Bälle: {1} | Ping {2} ms", "Bolas: {1} | ping {2} ms", "Palle: {1} | ping {2} ms" },
		{ "Касты: ES %d | BHT %d", "Casts: ES {1} | BHT {2}", "施放：ES {1} | BHT {2}", "キャスト: ES {1} | BHT {2}", "시전: ES {1} | BHT {2}", "Casts: ES {1} | BHT {2}", "Casts : ES {1} | BHT {2}", "Casts: ES {1} | BHT {2}", "Casts: ES {1} | BHT {2}", "Cast: ES {1} | BHT {2}" },
		{ "ES / BHT: ВКЛ", "ES / BHT: ON", "ES / BHT：开", "ES / BHT: ON", "ES / BHT: 켜짐", "ES / BHT: ON", "ES / BHT : ON", "ES / BHT: AN", "ES / BHT: ON", "ES / BHT: ON" },
		{ "ES и BHT выключены в меню", "ES and BHT are turned off in the menu", "菜单中 ES 和 BHT 均已关闭", "ES と BHT はメニューでOFFになっています", "ES와 BHT가 메뉴에서 꺼져 있음", "ES y BHT están desactivados en el menú", "ES et BHT sont désactivés dans le menu", "ES und BHT sind im Menü ausgeschaltet", "ES e BHT estão desativados no menu", "ES e BHT sono disattivati nel menu" },
		{ "Нет мяча", "No ball", "没有球", "ボールなし", "공 없음", "Sin balón", "Pas de ballon", "Kein Ball", "Sem bola", "Nessuna palla" },
		{ "заблокирован: ", "blocked: ", "已阻止: ", "ブロック中: ", "차단됨: ", "bloqueado: ", "bloqué : ", "gesperrt: ", "bloqueado: ", "bloccato: " },
		{ "нет скилла / кулдаун", "no skill / cooldown", "无技能 / 冷却中", "スキルなし / クールダウン中", "스킬 없음 / 쿨다운", "sin skill / cooldown", "pas de skill / cooldown", "kein Skill / Cooldown", "sem skill / cooldown", "nessuna skill / cooldown" },
		{ "выключен в меню", "turned off in the menu", "菜单中已关闭", "メニューでOFF", "메뉴에서 꺼짐", "desactivado en el menú", "désactivé dans le menu", "im Menü ausgeschaltet", "desativado no menu", "disattivato nel menu" },
		{ "ES — телепорт к мячу с прогнозом по пингу от позиции призрака LagGhost. BHT — ловит высокие мячи хитбоксом вокруг призрака, с прыжком или без. ES и BHT включаются по отдельности только здесь, горячих клавиш на них нет. Бинд на общий вкл/выкл: нажми кнопку выше, затем клавишу (Esc/Backspace — очистить). Скиллы берутся из Backpack, кнопка = Slot + 1.", "ES — teleport to the ball with a ping-based forecast from the LagGhost ghost's position. BHT — catches high balls with a hitbox around the ghost, with or without a jump. ES and BHT are toggled separately only here, there are no hotkeys for them. Bind for the master on/off: click the button above, then press a key (Esc/Backspace — clear). Skills are taken from Backpack, key = Slot + 1.", "ES — 根据幽灵 LagGhost 的位置，按 Ping 预判后传送到球。BHT — 用幽灵周围的碰撞盒接高球，可带跳跃或不跳。ES 和 BHT 只能在此分别开关，没有快捷键。总开关按键：点击上方按钮后按键（Esc/Backspace — 清除）。技能取自 Backpack，按键 = Slot + 1。", "ES — ゴースト LagGhost の位置から ping 予測でボールへテレポートします。BHT — ゴースト周りのヒットボックスで高いボールをキャッチします (ジャンプあり/なし)。ES と BHT はここでのみ個別にON/OFFでき、ホットキーはありません。全体のON/OFFキーバインド: 上のボタンを押してからキーを押します (Esc/Backspace でクリア)。スキルは Backpack から取得され、ボタン = Slot + 1 です。", "ES — 고스트 LagGhost 위치 기준 핑 예측으로 공까지 텔레포트합니다. BHT — 고스트 주위 히트박스로 높은 공을 점프 유무와 관계없이 잡습니다. ES와 BHT는 여기서만 각각 켜며 단축키는 없습니다. 전체 켜기/끄기 바인드: 위 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제). 스킬은 Backpack에서 가져오며 버튼 = Slot + 1입니다.", "ES — teletransporte al balón con predicción por ping desde la posición del fantasma LagGhost. BHT — atrapa balones altos con un hitbox alrededor del fantasma, con salto o sin él. ES y BHT se activan por separado solo aquí, no tienen atajos. Bind del on/off general: pulsa el botón de arriba y luego una tecla (Esc/Backspace — borrar). Las skills se toman de Backpack, botón = Slot + 1.", "ES — téléportation vers le ballon avec prédiction du ping depuis la position du fantôme LagGhost. BHT — attrape les ballons hauts avec une hitbox autour du fantôme, avec ou sans saut. ES et BHT s'activent séparément uniquement ici, sans raccourci clavier. Bind pour l'ON/OFF général : clique sur le bouton au-dessus, puis sur une touche (Esc/Backspace — effacer). Les skills viennent de Backpack, touche = Slot + 1.", "ES – Teleport zum Ball mit Ping-Prognose von der Position des Ghosts LagGhost. BHT – fängt hohe Bälle mit einer Hitbox um den Ghost, mit oder ohne Sprung. ES und BHT werden nur hier einzeln eingeschaltet, es gibt keine Hotkeys dafür. Bind für das gemeinsame An/Aus: oben auf die Schaltfläche klicken, dann Taste drücken (Esc/Backspace – löschen). Skills kommen aus dem Backpack, Taste = Slot + 1.", "ES — teleporte até a bola com previsão pelo ping a partir da posição do fantasma LagGhost. BHT — pega bolas altas com o hitbox ao redor do fantasma, com pulo ou sem. ES e BHT são ativados separadamente, só aqui, não há teclas de atalho para eles. Bind do lig./desl. geral: clique no botão acima e depois na tecla (Esc/Backspace — limpar). As skills vêm do Backpack, botão = Slot + 1.", "ES — teletrasporto verso la palla con previsione del ping dalla posizione del fantasma LagGhost. BHT — intercetta le palle alte con un hitbox attorno al fantasma, con o senza salto. ES e BHT si attivano separatamente solo qui, non ci sono tasti rapidi. Bind per l'on/off generale: clicca il pulsante sopra, poi premi un tasto (Esc/Backspace — cancella). Le skill vengono prese da Backpack, tasto = Slot + 1." },
		{ "Поправка к пингу (сек)", "Ping offset (s)", "Ping 修正（s）", "pingの補正 (秒)", "핑 보정 (초)", "Corrección del ping (s)", "Correction du ping (s)", "Ping-Korrektur (s)", "Ajuste do ping (s)", "Correzione del ping (s)" },
		{ "Мин. пинг (сек)", "Min. ping (s)", "最小 Ping（s）", "最小ping (秒)", "최소 핑 (초)", "Ping mín. (s)", "Ping min. (s)", "Min. Ping (s)", "Ping mín. (s)", "Ping min. (s)" },
		{ "Макс. RTT для каста (сек)", "Max RTT for cast (s)", "施放最大 RTT（s）", "キャスト用の最大RTT (秒)", "시전 최대 RTT (초)", "RTT máx. para el cast (s)", "RTT max. pour le cast (s)", "Max. RTT für Cast (s)", "RTT máx. para o cast (s)", "RTT max. per il cast (s)" },
		{ "Задержка интерполяции (сек)", "Interpolation delay (s)", "插值延迟（s）", "補間の遅延 (秒)", "보간 지연 (초)", "Retraso de interpolación (s)", "Délai d'interpolation (s)", "Interpolationsverzögerung (s)", "Atraso de interpolação (s)", "Ritardo di interpolazione (s)" },
		{ "Доп. задержка (сек)", "Extra delay (s)", "额外延迟（s）", "追加の遅延 (秒)", "추가 지연 (초)", "Retraso extra (s)", "Délai suppl. (s)", "Zusätzliche Verzögerung (s)", "Atraso extra (s)", "Ritardo extra (s)" },
		{ "Задержка кадра (сек)", "Frame delay (s)", "帧延迟（s）", "フレーム遅延 (秒)", "프레임 지연 (초)", "Retraso de fotograma (s)", "Délai de frame (s)", "Frame-Verzögerung (s)", "Atraso de frame (s)", "Ritardo del frame (s)" },
		{ "Держать взгляд после ES (сек)", "Hold view after ES (s)", "ES 后保持视角（s）", "ES後の視点保持 (秒)", "ES 후 시선 유지 (초)", "Mantener la mirada tras ES (s)", "Garder le regard après ES (s)", "Blick nach ES halten (s)", "Manter o olhar após o ES (s)", "Mantieni lo sguardo dopo ES (s)" },
		{ "Высота центра над землёй (запас)", "Center height above ground (margin)", "中心离地高度（余量）", "中心の地面からの高さ (余裕)", "중심의 지면 위 높이 (여유)", "Altura del centro sobre el suelo (margen)", "Hauteur du centre au-dessus du sol (marge)", "Höhe der Mitte über dem Boden (Puffer)", "Altura do centro acima do chão (margem)", "Altezza del centro dal terreno (margine)" },
		{ "Не ловить мяч, если он у игрока", "Don't catch the ball if a player has it", "球在玩家脚下时不接", "プレイヤーが持っているボールは取らない", "플레이어가 가진 공은 잡지 않기", "No atrapar el balón si lo tiene un jugador", "Ne pas attraper le ballon s'il est à un joueur", "Ball nicht fangen, wenn ein Spieler ihn hat", "Não pegar a bola se ela estiver com um jogador", "Non intercettare la palla se ce l'ha un giocatore" },
		{ "Дистанция «мяч у игрока»", "“Ball with player” distance", "“球在玩家脚下”距离", "「ボールを持っている」距離", "'플레이어가 공 보유' 거리", "Distancia «balón en poder del jugador»", "Distance « ballon au joueur »", "Distanz „Ball beim Spieler“", "Distância «bola com o jogador»", "Distanza «palla al giocatore»" },
		{ "Отскок мяча", "Ball bounce", "球反弹", "ボールのバウンド", "공 바운스", "Rebote del balón", "Rebond du ballon", "Ball-Abprall", "Quique da bola", "Rimbalzo della palla" },
		{ "Сопротивление мяча", "Ball drag", "球阻力", "ボールの抵抗", "공 저항", "Resistencia del balón", "Résistance du ballon", "Ball-Widerstand", "Resistência da bola", "Resistenza della palla" },
		{ "Дальность телепорта (студы)", "Teleport range (studs)", "传送距离（格）", "テレポート距離 (スタッド)", "텔레포트 거리 (스터드)", "Alcance del teletransporte (studs)", "Portée de téléportation (studs)", "Teleport-Reichweite (Studs)", "Alcance do teleporte (studs)", "Portata del teletrasporto (studs)" },
		{ "Полуширина хитбокса", "Hitbox half-width", "碰撞盒半宽", "ヒットボックスの半幅", "히트박스 반폭", "Semianchura del hitbox", "Demi-largeur de la hitbox", "Halbe Hitbox-Breite", "Meia-largura do hitbox", "Semilarghezza dell'hitbox" },
		{ "Полувысота хитбокса", "Hitbox half-height", "碰撞盒半高", "ヒットボックスの半高", "히트박스 반높이", "Semialtura del hitbox", "Demi-hauteur de la hitbox", "Halbe Hitbox-Höhe", "Meia-altura do hitbox", "Semialtezza dell'hitbox" },
		{ "Полувысота при быстром мяче", "Half-height on fast ball", "快球时的半高", "速いボール時の半高", "빠른 공일 때 반높이", "Semialtura con balón rápido", "Demi-hauteur avec ballon rapide", "Halbe Höhe bei schnellem Ball", "Meia-altura com bola rápida", "Semialtezza con palla veloce" },
		{ "Быстрый мяч (студ/с)", "Fast ball (studs/s)", "快球（格/s）", "速いボール (スタッド/秒)", "빠른 공 (스터드/s)", "Balón rápido (studs/s)", "Ballon rapide (studs/s)", "Schneller Ball (Studs/s)", "Bola rápida (studs/s)", "Palla veloce (studs/s)" },
		{ "Быстрый я (студ/с)", "Fast me (studs/s)", "我快速移动（格/s）", "速い自分 (スタッド/秒)", "빠른 나 (스터드/s)", "Yo rápido (studs/s)", "Moi rapide (studs/s)", "Schnell ich (Studs/s)", "Eu rápido (studs/s)", "Io veloce (studs/s)" },
		{ "Досягаемость (студы)", "Reach (studs)", "触及范围（格）", "リーチ (スタッド)", "도달 거리 (스터드)", "Alcance (studs)", "Portée (studs)", "Reichweite (Studs)", "Alcance (studs)", "Portata (studs)" },
		{ "Мин. дистанция до мяча", "Min. distance to ball", "与球的最小距离", "ボールまでの最小距離", "공까지 최소 거리", "Distancia mín. al balón", "Distance min. au ballon", "Min. Distanz zum Ball", "Distância mín. até a bola", "Distanza min. dalla palla" },
		{ "Длительность ТП (× пинг)", "TP duration (× ping)", "TP 时长（× Ping）", "TPの長さ (× ping)", "TP 지속 시간 (× 핑)", "Duración del TP (× ping)", "Durée du TP (× ping)", "TP-Dauer (× Ping)", "Duração do TP (× ping)", "Durata del TP (× ping)" },
		{ "Доп. время ТП (сек)", "Extra TP time (s)", "TP 额外时间（s）", "TPの追加時間 (秒)", "TP 추가 시간 (초)", "Tiempo extra de TP (s)", "Temps suppl. du TP (s)", "Zusätzliche TP-Zeit (s)", "Tempo extra do TP (s)", "Tempo extra del TP (s)" },
		{ "Мин. время ТП (сек)", "Min. TP time (s)", "TP 最短时间（s）", "TPの最小時間 (秒)", "TP 최소 시간 (초)", "Tiempo mín. de TP (s)", "Temps min. du TP (s)", "Min. TP-Zeit (s)", "Tempo mín. do TP (s)", "Tempo min. del TP (s)" },
		{ "НЕ ЛОВИТЬ МЯЧ, ЕСЛИ У НЕГО", "DON'T CATCH THE BALL IF IT HAS", "球有以下状态时不接", "ボールが以下を持っている時は取らない", "다음이 있으면 공을 잡지 않기", "NO ATRAPAR EL BALÓN SI LO TIENE", "NE PAS ATTRAPER LE BALLON S'IL EST À", "BALL NICHT FANGEN, WENN ER HAT", "NÃO PEGAR A BOLA SE ELA ESTIVER COM", "NON INTERCETTARE LA PALLA SE LUI HA" },
		{ "Blackhole Trap: хитбокс и подъём", "Blackhole Trap: hitbox and lift", "Blackhole Trap：碰撞盒与升空", "Blackhole Trap: ヒットボックスと上昇", "Blackhole Trap: 히트박스와 상승", "Blackhole Trap: hitbox y elevación", "Blackhole Trap : hitbox et élévation", "Blackhole Trap: Hitbox und Anhebung", "Blackhole Trap: hitbox e elevação", "Blackhole Trap: hitbox e sollevamento" },
		{ "Смещение хитбокса по Y", "Hitbox Y offset", "碰撞盒 Y 偏移", "ヒットボックスの Y オフセット", "히트박스 Y 오프셋", "Desplazamiento del hitbox en Y", "Décalage Y de la hitbox", "Hitbox-Versatz in Y", "Deslocamento do hitbox em Y", "Spostamento dell'hitbox su Y" },
		{ "Высота подъёма скиллом", "Skill lift height", "技能升空高度", "スキルによる上昇の高さ", "스킬 상승 높이", "Altura de elevación con la skill", "Hauteur d'élévation du skill", "Hubhöhe durch Skill", "Altura da elevação da skill", "Altezza di sollevamento della skill" },
		{ "Время подъёма (сек)", "Lift time (s)", "升空时间（s）", "上昇時間 (秒)", "상승 시간 (초)", "Tiempo de elevación (s)", "Durée d'élévation (s)", "Hubzeit (s)", "Tempo de elevação (s)", "Tempo di sollevamento (s)" },
		{ "Время зависания (сек)", "Hover time (s)", "悬停时间（s）", "滞空時間 (秒)", "정지 시간 (초)", "Tiempo de suspensión (s)", "Durée de suspension (s)", "Schwebezeit (s)", "Tempo de suspensão (s)", "Tempo di sospensione (s)" },
		{ "Высота прыжка", "Jump height", "跳跃高度", "ジャンプの高さ", "점프 높이", "Altura del salto", "Hauteur du saut", "Sprunghöhe", "Altura do pulo", "Altezza del salto" },
		{ "Прыжок → скилл (сек)", "Jump → skill (s)", "跳跃 → 技能（s）", "ジャンプ → スキル (秒)", "점프 → 스킬 (초)", "Salto → skill (s)", "Saut → skill (s)", "Sprung → Skill (s)", "Pulo → skill (s)", "Salto → skill (s)" },
		{ "Blackhole Trap: точность", "Blackhole Trap: accuracy", "Blackhole Trap：精度", "Blackhole Trap: 精度", "Blackhole Trap: 정확도", "Blackhole Trap: precisión", "Blackhole Trap : précision", "Blackhole Trap: Genauigkeit", "Blackhole Trap: precisão", "Blackhole Trap: precisione" },
		{ "Макс. смещение поимки (сек)", "Max catch offset (s)", "最大接球偏移（s）", "最大キャッチオフセット (秒)", "최대 포획 오프셋 (초)", "Desfase máx. de captura (s)", "Décalage max. de capture (s)", "Max. Fang-Versatz (s)", "Desvio máx. da captura (s)", "Spostamento max. dell'intercettazione (s)" },
		{ "Мин. высота мяча при поимке", "Min. ball height when catching", "接球时球的最小高度", "キャッチ時のボール最小高さ", "포획 시 공 최소 높이", "Altura mín. del balón al atraparlo", "Hauteur min. du ballon à la capture", "Min. Ballhöhe beim Fangen", "Altura mín. da bola na captura", "Altezza min. della palla all'intercettazione" },
		{ "Прыгать, если мяч выше", "Jump if ball is higher than", "球高于此值时跳跃", "ボールがこれより高ければジャンプ", "공이 이보다 높으면 점프", "Saltar si el balón está más alto que", "Sauter si le ballon est plus haut que", "Springen, wenn der Ball höher ist", "Pular se a bola estiver acima de", "Salta se la palla è più in alto di" },
		{ "Запас по размеру (студы)", "Size margin (studs)", "尺寸余量（格）", "サイズの余裕 (スタッド)", "크기 여유 (스터드)", "Margen de tamaño (studs)", "Marge de taille (studs)", "Größenpuffer (Studs)", "Margem de tamanho (studs)", "Margine sulla dimensione (studs)" },
		{ "Макс. сжатие (студы)", "Max shrink (studs)", "最大压缩（格）", "最大圧縮 (スタッド)", "최대 축소 (스터드)", "Compresión máx. (studs)", "Compression max. (studs)", "Max. Stauchung (Studs)", "Compressão máx. (studs)", "Compressione max. (studs)" },
		{ "Запас по времени (сек)", "Time margin (s)", "时间余量（s）", "時間の余裕 (秒)", "시간 여유 (초)", "Margen de tiempo (s)", "Marge de temps (s)", "Zeitpuffer (s)", "Margem de tempo (s)", "Margine di tempo (s)" },
		{ "Шаг проверки (сек)", "Check step (s)", "检测步长（s）", "チェックの刻み (秒)", "검사 간격 (초)", "Paso de comprobación (s)", "Pas de vérification (s)", "Prüfschritt (s)", "Passo de verificação (s)", "Passo di controllo (s)" },
		{ "Макс. ожидание прыжка (сек)", "Max jump wait (s)", "跳跃最大等待（s）", "ジャンプ待ちの最大時間 (秒)", "점프 최대 대기 (초)", "Espera máx. del salto (s)", "Attente max. du saut (s)", "Max. Sprung-Wartezeit (s)", "Espera máx. do pulo (s)", "Attesa max. del salto (s)" },
		{ "Шаг ожидания (сек)", "Wait step (s)", "等待步长（s）", "待機の刻み (秒)", "대기 간격 (초)", "Paso de espera (s)", "Pas d'attente (s)", "Warteschritt (s)", "Passo de espera (s)", "Passo di attesa (s)" },
		{ "Стоять на месте во время BHT", "Stand still during BHT", "BHT 期间原地站立", "BHT中はその場で立ち止まる", "BHT 중 제자리 유지", "Quedarse quieto durante BHT", "Rester immobile pendant BHT", "Während BHT stehen bleiben", "Ficar parado durante o BHT", "Resta fermo durante BHT" },
		{ "НЕ ЖАТЬ ES/BHT, ЕСЛИ У МЕНЯ ЕСТЬ", "DON'T PRESS ES/BHT IF I HAVE", "我有以下状态时不按 ES/BHT", "自分が以下を持っている時は ES/BHT を押さない", "내게 다음이 있으면 ES/BHT 누르지 않기", "NO PULSAR ES/BHT SI TENGO", "NE PAS LANCER ES/BHT SI J'AI", "ES/BHT NICHT DRÜCKEN, WENN ICH HABE", "NÃO APERTAR ES/BHT SE EU TIVER", "NON PREMERE ES/BHT SE HO" },
		{ "НЕ ЖАТЬ BHT, ЕСЛИ У МЕНЯ ЕСТЬ", "DON'T PRESS BHT IF I HAVE", "我有以下状态时不按 BHT", "自分が以下を持っている時は BHT を押さない", "내게 다음이 있으면 BHT 누르지 않기", "NO PULSAR BHT SI TENGO", "NE PAS LANCER BHT SI J'AI", "BHT NICHT DRÜCKEN, WENN ICH HABE", "NÃO APERTAR BHT SE EU TIVER", "NON PREMERE BHT SE HO" },
		{ "BHT: НЕ ЛОВИТЬ МЯЧ, ЕСЛИ У НЕГО", "BHT: DON'T CATCH THE BALL IF IT HAS", "BHT：球有以下状态时不接", "BHT: ボールが以下を持っている時は取らない", "BHT: 다음이 있으면 공을 잡지 않기", "BHT: NO ATRAPAR EL BALÓN SI LO TIENE", "BHT : NE PAS ATTRAPER LE BALLON S'IL EST À", "BHT: BALL NICHT FANGEN, WENN ER HAT", "BHT: NÃO PEGAR A BOLA SE ELA ESTIVER COM", "BHT: NON INTERCETTARE LA PALLA SE LUI HA" },
		{ "Визуал", "Visuals", "视觉", "ビジュアル", "비주얼", "Visuales", "Visuel", "Visuals", "Visual", "Grafica" },
		{ "Дебаг (точка встречи и хитбоксы)", "Debug (meeting point and hitboxes)", "调试（交汇点与碰撞盒）", "デバッグ (合流ポイントとヒットボックス)", "디버그 (만나는 지점과 히트박스)", "Debug (punto de encuentro y hitboxes)", "Debug (point de rencontre et hitboxes)", "Debug (Treffpunkt und Hitboxen)", "Debug (ponto de encontro e hitboxes)", "Debug (punto d'incontro e hitbox)" },
		{ "1: Всё", "1: All", "1：全部", "1: すべて", "1: 전부", "1: Todo", "1 : Tout", "1: Alles", "1: Tudo", "1: Tutto" },
		{ "2: Без дриблинга", "2: No dribble", "2：不含盘带", "2: ドリブルなし", "2: 드리블 제외", "2: Sin dribble", "2 : Sans dribble", "2: Ohne Dribbling", "2: Sem dribles", "2: Senza dribbling" },
		{ "3: Без скиллов", "3: No skills", "3：不含技能", "3: スキルなし", "3: 스킬 제외", "3: Sin skills", "3 : Sans skills", "3: Ohne Skills", "3: Sem skills", "3: Senza skill" },
		{ "4: Без дриблинга/скиллов", "4: No dribble/skills", "4：不含盘带/技能", "4: ドリブル/スキルなし", "4: 드리블/스킬 제외", "4: Sin dribble/skills", "4 : Sans dribble/skills", "4: Ohne Dribbling/Skills", "4: Sem dribles/skills", "4: Senza dribbling/skill" },
		{ " нет", " none", " 无", " なし", " 없음", " no", " aucun", " fehlt", " nenhum", " no" },
		{ "нет призрака", "no ghost", "没有幽灵", "ゴーストなし", "고스트 없음", "sin fantasma", "pas de fantôme", "kein Ghost", "sem fantasma", "nessun fantasma" },
		{ "ВКЛ", "ON", "开", "ON", "켜짐", "ON", "ON", "AN", "ON", "ON" },
		{ "Режим %d | Jump: %s | Gate: %s", "Mode {1} | Jump: {2} | Gate: {3}", "模式 {1} | Jump：{2} | Gate：{3}", "モード {1} | Jump: {2} | Gate: {3}", "모드 {1} | Jump: {2} | Gate: {3}", "Modo {1} | Jump: {2} | Gate: {3}", "Mode {1} | Jump : {2} | Gate : {3}", "Modus {1} | Jump: {2} | Gate: {3}", "Modo {1} | Jump: {2} | Gate: {3}", "Modalità {1} | Jump: {2} | Gate: {3}" },
		{ "пинг %d мс | касты: %d", "ping {1} ms | casts: {2}", "Ping {1} ms | 施放：{2}", "ping {1} ms | キャスト: {2}", "핑 {1} ms | 시전: {2}", "ping {1} ms | casts: {2}", "ping {1} ms | casts : {2}", "Ping {1} ms | Casts: {2}", "ping {1} ms | casts: {2}", "ping {1} ms | cast: {2}" },
		{ "Последний: ", "Last: ", "最近: ", "直前: ", "마지막: ", "Último: ", "Dernier : ", "Zuletzt: ", "Último: ", "Ultimo: " },
		{ "Auto Defence: ВЫКЛ", "Auto Defence: OFF", "Auto Defence：关", "Auto Defence: OFF", "Auto Defence: 꺼짐", "Auto Defence: OFF", "Auto Defence : OFF", "Auto Defence: AUS", "Auto Defence: OFF", "Auto Defence: OFF" },
		{ "Auto Defence: ВКЛ", "Auto Defence: ON", "Auto Defence：开", "Auto Defence: ON", "Auto Defence: 켜짐", "Auto Defence: ON", "Auto Defence : ON", "Auto Defence: AN", "Auto Defence: ON", "Auto Defence: ON" },
		{ "Каст: ", "Cast: ", "施放: ", "発動: ", "시전: ", "Cast: ", "Cast : ", "Cast: ", "Cast: ", "Cast: " },
		{ "Нет персонажа", "No character", "没有角色", "キャラクターがいません", "캐릭터 없음", "Sin personaje", "Pas de personnage", "Kein Charakter", "Sem personagem", "Nessun personaggio" },
		{ "Jump-макрос (Ice Ground)", "Jump macro (Ice Ground)", "Jump 宏（Ice Ground）", "Jumpマクロ (Ice Ground)", "Jump 매크로 (Ice Ground)", "Macro de Jump (Ice Ground)", "Jump-macro (Ice Ground)", "Jump-Makro (Ice Ground)", "Macro de Jump (Ice Ground)", "Macro Jump (Ice Ground)" },
		{ "Бинд Jump-макроса", "Jump macro bind", "Jump 宏按键", "Jumpマクロのキー", "Jump 매크로 바인드", "Bind del macro de Jump", "Bind du Jump-macro", "Jump-Makro-Bind", "Bind do macro de Jump", "Bind della macro Jump" },
		{ "Режим цели: ", "Target mode: ", "目标模式: ", "ターゲットモード: ", "목표 모드: ", "Modo de objetivo: ", "Mode de cible : ", "Zielmodus: ", "Modo de alvo: ", "Modalità bersaglio: " },
		{ "Ручной каст: перехватывать управление", "Manual cast: take over controls", "手动施放：接管控制", "手動キャスト: 操作を引き継ぐ", "수동 시전: 조작 가로채기", "Cast manual: tomar el control", "Cast manuel : prendre le contrôle", "Manueller Cast: Steuerung übernehmen", "Cast manual: assumir o controle", "Cast manuale: prendi il controllo" },
		{ "Gate: ждать призрака перед нажатием", "Gate: wait for ghost before pressing", "Gate：按键前等待幽灵", "Gate: 押す前にゴーストを待つ", "Gate: 누르기 전 고스트 대기", "Gate: esperar al fantasma antes de pulsar", "Gate : attendre le fantôme avant l'appui", "Gate: auf den Ghost warten vor dem Drücken", "Gate: esperar o fantasma antes de apertar", "Gate: attendi il fantasma prima di premere" },
		{ "Защитные скиллы против соперника с мячом (Possession). Скилл жмётся с упреждением по пингу от позиции призрака LagGhost (workspace.lagghost) — сам призрак здесь не создаётся. Скиллы проверяются сверху вниз по приоритету (список ниже). Режим цели: 1 — не кастовать, если у соперника есть готовый скилл или дриблинг; 2 — только скиллы; 3 — только дриблинг; 4 — без проверок. Ручной каст: если ты сам нажал Box/Chase-скилл, скрипт берёт на себя поворот и движение. Бинды: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить).", "Defensive skills against an opponent with the ball (Possession). The skill is pressed with a ping-based lead from the LagGhost ghost's position (workspace.lagghost) — the ghost itself is not created here. Skills are checked top to bottom by priority (list below). Target mode: 1 — don't cast if the opponent has a ready skill or dribble; 2 — skills only; 3 — dribble only; 4 — no checks. Manual cast: if you press a Box/Chase skill yourself, the script takes over rotation and movement. Binds: click the button on the right, then press a key (Esc/Backspace — clear).", "对持球（Possession）的对手使用防守技能。技能按 Ping 从幽灵 LagGhost（workspace.lagghost）的位置提前释放——此处不会创建幽灵。技能按优先级从上到下检查（见下方列表）。目标模式：1 — 对手有可用技能或盘带时不施放；2 — 仅技能；3 — 仅盘带；4 — 不检查。手动施放：当你自己按下 Box/Chase 技能时，脚本会接管转向和移动。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。", "ボールを持つ相手に対する防御スキルです。スキルはゴースト LagGhost (workspace.lagghost) の位置から ping 先読みで発動されます (ここではゴーストは作成されません)。スキルは優先度順に上から (下のリスト) チェックされます。ターゲットモード: 1 — 相手に使用可能なスキルやドリブルがある時は発動しない、2 — スキルのみ、3 — ドリブルのみ、4 — チェックなし。手動キャスト: 自分で Box/Chase スキルを押した場合、スクリプトが回転と移動を引き継ぎます。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。", "공을 가진 상대(Possession)에 대한 방어 스킬입니다. 스킬은 LagGhost 고스트(workspace.lagghost) 위치 기준 핑 리드로 사용되며, 고스트 자체는 여기서 생성되지 않습니다. 스킬은 우선순위대로 위에서 아래로 확인합니다(아래 목록). 목표 모드: 1 — 상대에게 준비된 스킬이나 드리블이 있으면 시전 안 함, 2 — 스킬만, 3 — 드리블만, 4 — 확인 없음. 수동 시전: 직접 Box/Chase 스킬을 누르면 스크립트가 회전과 이동을 맡습니다. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제).", "Skills defensivas contra un rival con balón (Possession). La skill se pulsa con anticipación según el ping desde la posición del fantasma LagGhost (workspace.lagghost); aquí el fantasma no se crea. Las skills se comprueban de arriba abajo por prioridad (lista de abajo). Modo de objetivo: 1 — no lanzar si el rival tiene una skill lista o dribble; 2 — solo skills; 3 — solo dribble; 4 — sin comprobaciones. Cast manual: si pulsas tú una skill Box/Chase, el script se encarga del giro y del movimiento. Binds: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar).", "Skills défensifs contre un adversaire avec le ballon (Possession). Le skill est lancé avec anticipation du ping depuis la position du fantôme LagGhost (workspace.lagghost) — le fantôme n'est pas créé ici. Les skills sont vérifiés de haut en bas par priorité (liste ci-dessous). Mode de cible : 1 — ne pas caster si l'adversaire a un skill prêt ou un dribble ; 2 — skills uniquement ; 3 — dribble uniquement ; 4 — aucune vérification. Cast manuel : si tu lances toi-même un skill Box/Chase, le script prend en charge la rotation et le mouvement. Binds : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer).", "Defensive Skills gegen einen Gegner mit Ball (Possession). Der Skill wird mit Ping-Vorhalt von der Position des Ghosts LagGhost (workspace.lagghost) ausgelöst – der Ghost selbst wird hier nicht erzeugt. Skills werden von oben nach unten nach Priorität geprüft (Liste unten). Zielmodus: 1 – nicht casten, wenn der Gegner einen bereiten Skill oder Dribbling hat; 2 – nur Skills; 3 – nur Dribbling; 4 – keine Prüfungen. Manueller Cast: Drückst du selbst einen Box/Chase-Skill, übernimmt das Skript Drehung und Bewegung. Binds: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen).", "Skills defensivas contra o adversário com a bola (Possession). A skill é apertada com antecipação pelo ping a partir da posição do fantasma LagGhost (workspace.lagghost) — o fantasma em si não é criado aqui. As skills são verificadas de cima para baixo por prioridade (lista abaixo). Modo de alvo: 1 — não usar se o adversário tiver uma skill pronta ou drible; 2 — só skills; 3 — só drible; 4 — sem verificações. Cast manual: se você mesmo apertar uma skill Box/Chase, o script assume a rotação e o movimento. Binds: clique no botão à direita e depois na tecla (Esc/Backspace — limpar).", "Skill difensive contro l'avversario con la palla (Possession). La skill viene premuta con anticipo in base al ping dalla posizione del fantasma LagGhost (workspace.lagghost) — il fantasma qui non viene creato. Le skill vengono controllate dall'alto verso il basso per priorità (lista sotto). Modalità bersaglio: 1 — non lanciare se l'avversario ha una skill pronta o il dribbling; 2 — solo skill; 3 — solo dribbling; 4 — nessun controllo. Cast manuale: se premi tu una skill Box/Chase, lo script prende il controllo di rotazione e movimento. Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella)." },
		{ "Приоритет и список скиллов", "Skill priority and list", "技能优先级与列表", "優先度とスキルリスト", "우선순위 및 스킬 목록", "Prioridad y lista de skills", "Priorité et liste des skills", "Priorität und Skill-Liste", "Prioridade e lista de skills", "Priorità ed elenco delle skill" },
		{ "Сверху — самый высокий приоритет. ▲/▼ меняют порядок, кнопка ВКЛ/ВЫКЛ разрешает или запрещает скилл. Радиус и параметры каждого скилла — в разделах «Скилл: …» ниже.", "Top — highest priority. ▲/▼ change the order, the ON/OFF button allows or forbids a skill. Radius and parameters of each skill are in the “Skill: …” sections below.", "越靠上优先级越高。▲/▼ 调整顺序，开/关按钮允许或禁止该技能。每个技能的半径和参数见下方“技能：…”部分。", "一番上が最優先です。▲/▼ で順番を変更し、ON/OFF ボタンでスキルの許可/禁止を切り替えます。各スキルの半径とパラメータは下の「スキル: …」セクションにあります。", "위쪽이 가장 높은 우선순위입니다. ▲/▼로 순서를 바꾸고, ON/OFF 버튼으로 스킬을 허용하거나 막습니다. 각 스킬의 반경과 설정은 아래 '스킬: …' 섹션에 있습니다.", "Arriba — la prioridad más alta. ▲/▼ cambian el orden, el botón ON/OFF permite o prohíbe la skill. El radio y los parámetros de cada skill están en las secciones «Skill: …» de abajo.", "En haut — la priorité la plus élevée. ▲/▼ changent l'ordre, le bouton ON/OFF autorise ou interdit le skill. Le rayon et les paramètres de chaque skill sont dans les sections « Skill : … » plus bas.", "Oben – höchste Priorität. ▲/▼ ändern die Reihenfolge, die Schaltfläche AN/AUS erlaubt oder verbietet den Skill. Radius und Parameter jedes Skills stehen in den Abschnitten „Skill: …“ unten.", "O topo tem a maior prioridade. ▲/▼ mudam a ordem, o botão ON/OFF permite ou proíbe a skill. O raio e os parâmetros de cada skill estão nas seções «Skill: …» abaixo.", "In alto — la priorità più alta. ▲/▼ cambiano l'ordine, il pulsante ON/OFF consente o vieta la skill. Raggio e parametri di ogni skill sono nelle sezioni «Skill: …» sotto." },
		{ "ВЫКЛ", "OFF", "关", "OFF", "꺼짐", "OFF", "OFF", "AUS", "OFF", "OFF" },
		{ "Условия и блокировки", "Conditions and blocks", "条件与阻止", "条件とブロック", "조건 및 차단", "Condiciones y bloqueos", "Conditions et blocages", "Bedingungen und Sperren", "Condições e bloqueios", "Condizioni e blocchi" },
		{ "НЕ ЖАТЬ СКИЛЛЫ, ЕСЛИ У МЕНЯ ЕСТЬ", "DON'T PRESS SKILLS IF I HAVE", "我有以下状态时不按技能", "自分が以下を持っている時はスキルを押さない", "내게 다음이 있으면 스킬 누르지 않기", "NO PULSAR SKILLS SI TENGO", "NE PAS LANCER DE SKILLS SI J'AI", "SKILLS NICHT DRÜCKEN, WENN ICH HABE", "NÃO APERTAR SKILLS SE EU TIVER", "NON PREMERE LE SKILL SE HO" },
		{ "У ЦЕЛИ ГОТОВЫЙ СКИЛЛ (УЧИТЫВАЕТСЯ В РЕЖИМАХ 1 И 2)", "TARGET HAS A READY SKILL (COUNTS IN MODES 1 AND 2)", "目标有可用技能（模式 1 和 2 会检查）", "ターゲットが使用可能なスキルを持っている (モード1と2で考慮)", "목표에게 준비된 스킬 있음 (모드 1, 2에서 적용)", "EL OBJETIVO TIENE UNA SKILL LISTA (SE TIENE EN CUENTA EN LOS MODOS 1 Y 2)", "LA CIBLE A UN SKILL PRÊT (PRIS EN COMPTE DANS LES MODES 1 ET 2)", "ZIEL HAT BEREITEN SKILL (GILT IN MODI 1 UND 2)", "O ALVO TEM SKILL PRONTA (VALE NOS MODOS 1 E 2)", "IL BERSAGLIO HA UNA SKILL PRONTA (CONTA NELLE MODALITÀ 1 E 2)" },
		{ "Пинг и задержки", "Ping and delays", "Ping 与延迟", "pingと遅延", "핑 및 지연", "Ping y retrasos", "Ping et délais", "Ping und Verzögerungen", "Ping e atrasos", "Ping e ritardi" },
		{ "Доп. задержка оппонента (сек)", "Opponent extra delay (s)", "对手额外延迟（s）", "相手の追加遅延 (秒)", "상대 추가 지연 (초)", "Retraso extra del oponente (s)", "Délai suppl. de l'adversaire (s)", "Zusätzliche Gegnerverzögerung (s)", "Atraso extra do oponente (s)", "Ritardo extra dell'avversario (s)" },
		{ "Макс. RTT для box-скиллов (сек)", "Max RTT for box skills (s)", "Box 技能最大 RTT（s）", "box スキルの最大RTT (秒)", "box 스킬 최대 RTT (초)", "RTT máx. para skills box (s)", "RTT max. pour les skills box (s)", "Max. RTT für Box-Skills (s)", "RTT máx. para skills box (s)", "RTT max. per le skill box (s)" },
		{ "Удержание клавиши скилла (сек)", "Skill key hold time (s)", "技能按键保持时间（s）", "スキルキーの押下時間 (秒)", "스킬 키 유지 시간 (초)", "Duración de la tecla de skill (s)", "Durée d'appui de la touche du skill (s)", "Haltedauer der Skill-Taste (s)", "Tempo de tecla da skill pressionada (s)", "Pressione del tasto della skill (s)" },
		{ "Удержание клавиши Ice / прыжка (сек)", "Ice / jump key hold time (s)", "Ice / 跳跃按键保持时间（s）", "Ice / ジャンプのキー押下時間 (秒)", "Ice / 점프 키 유지 시간 (초)", "Duración de la tecla de Ice / salto (s)", "Durée d'appui de la touche Ice / saut (s)", "Haltedauer der Taste Ice / Sprung (s)", "Tempo de tecla Ice / pulo pressionada (s)", "Pressione del tasto Ice / salto (s)" },
		{ "Призрак и Gate", "Ghost and Gate", "幽灵与 Gate", "ゴーストと Gate", "고스트와 Gate", "Fantasma y Gate", "Fantôme et Gate", "Ghost und Gate", "Fantasma e Gate", "Fantasma e Gate" },
		{ "Gate: ждать призрака", "Gate: wait for ghost", "Gate：等待幽灵", "Gate: ゴーストを待つ", "Gate: 고스트 대기", "Gate: esperar al fantasma", "Gate : attendre le fantôme", "Gate: auf den Ghost warten", "Gate: esperar o fantasma", "Gate: attendi il fantasma" },
		{ "Совпадение взгляда (dot)", "Look match (dot)", "视线匹配（dot）", "視線の一致 (dot)", "시선 일치 (dot)", "Coincidencia de mirada (dot)", "Concordance du regard (dot)", "Blickübereinstimmung (dot)", "Coincidência do olhar (dot)", "Corrispondenza dello sguardo (dot)" },
		{ "Макс. ожидание призрака (сек)", "Max ghost wait (s)", "幽灵最大等待（s）", "ゴースト待ちの最大時間 (秒)", "고스트 최대 대기 (초)", "Espera máx. del fantasma (s)", "Attente max. du fantôme (s)", "Max. Wartezeit auf den Ghost (s)", "Espera máx. pelo fantasma (s)", "Attesa max. del fantasma (s)" },
		{ "Призрак берётся из workspace.lagghost (создаётся другим скриптом). Без призрака Gate не ждёт.", "The ghost is taken from workspace.lagghost (created by another script). Without a ghost, Gate does not wait.", "幽灵取自 workspace.lagghost（由其他脚本创建）。没有幽灵时 Gate 不会等待。", "ゴーストは workspace.lagghost から取得されます (別のスクリプトが作成します)。ゴーストがない場合、Gate は待機しません。", "고스트는 workspace.lagghost에서 가져옵니다(다른 스크립트가 생성). 고스트가 없으면 Gate는 기다리지 않습니다.", "El fantasma se toma de workspace.lagghost (lo crea otro script). Sin fantasma, Gate no espera.", "Le fantôme est pris dans workspace.lagghost (créé par un autre script). Sans fantôme, Gate n'attend pas.", "Der Ghost stammt aus workspace.lagghost (wird von einem anderen Skript erzeugt). Ohne Ghost wartet Gate nicht.", "O fantasma vem de workspace.lagghost (criado por outro script). Sem o fantasma, o Gate não espera.", "Il fantasma viene preso da workspace.lagghost (creato da un altro script). Senza fantasma Gate non attende." },
		{ "Box-скиллы: общее (хитбокс)", "Box skills: general (hitbox)", "Box 技能：通用（碰撞盒）", "Box スキル: 共通 (ヒットボックス)", "Box 스킬: 공통 (히트박스)", "Skills Box: general (hitbox)", "Skills Box : général (hitbox)", "Box-Skills: Allgemein (Hitbox)", "Skills Box: geral (hitbox)", "Skill Box: generale (hitbox)" },
		{ "Половина размера персонажа (XZ)", "Half character size (XZ)", "角色半宽（XZ）", "キャラクターの半分のサイズ (XZ)", "캐릭터 크기 절반 (XZ)", "Mitad del tamaño del personaje (XZ)", "Demi-taille du personnage (XZ)", "Halbe Charaktergröße (XZ)", "Metade do tamanho do personagem (XZ)", "Metà dimensione del personaggio (XZ)" },
		{ "Полувысота box-хитбокса", "Box hitbox half-height", "Box 碰撞盒半高", "box ヒットボックスの半高", "box 히트박스 반높이", "Semialtura del hitbox box", "Demi-hauteur de la hitbox box", "Halbe Höhe der Box-Hitbox", "Meia-altura do hitbox box", "Semialtezza dell'hitbox box" },
		{ "Полувысота персонажа", "Character half-height", "角色半高", "キャラクターの半高", "캐릭터 반높이", "Semialtura del personaje", "Demi-hauteur du personnage", "Halbe Charakterhöhe", "Meia-altura do personagem", "Semialtezza del personaggio" },
		{ "Запас безопасности (студы)", "Safety margin (studs)", "安全余量（格）", "安全マージン (スタッド)", "안전 여유 (스터드)", "Margen de seguridad (studs)", "Marge de sécurité (studs)", "Sicherheitspuffer (Studs)", "Margem de segurança (studs)", "Margine di sicurezza (studs)" },
		{ "Угол поворота (градусы)", "Turn angle (degrees)", "转向角度（度）", "回転角 (度)", "회전 각도 (도)", "Ángulo de giro (grados)", "Angle de rotation (degrés)", "Drehwinkel (Grad)", "Ângulo de giro (graus)", "Angolo di rotazione (gradi)" },
		{ "Держать управление после каста (сек)", "Hold controls after cast (s)", "施放后保持控制（s）", "キャスト後の操作保持 (秒)", "시전 후 조작 유지 (초)", "Mantener el control tras el cast (s)", "Garder le contrôle après le cast (s)", "Steuerung nach dem Cast halten (s)", "Manter controle após o cast (s)", "Mantieni il controllo dopo il cast (s)" },
		{ "Доп. радиус поиска цели (студы)", "Extra target search radius (studs)", "目标搜索额外半径（格）", "ターゲット探索の追加半径 (スタッド)", "추가 목표 탐색 반경 (스터드)", "Radio extra de búsqueda de objetivo (studs)", "Rayon de recherche de cible suppl. (studs)", "Zusätzlicher Zielsuchradius (Studs)", "Raio extra de busca do alvo (studs)", "Raggio extra di ricerca del bersaglio (studs)" },
		{ "Скольжение после остановки (сек)", "Slide after stopping (s)", "停止后滑行（s）", "停止後の滑り (秒)", "정지 후 미끄러짐 (초)", "Deslizamiento tras detenerse (s)", "Glissade après l'arrêt (s)", "Rutschen nach dem Stopp (s)", "Deslize após parar (s)", "Scivolamento dopo l'arresto (s)" },
		{ "Задержка движения Spinning Cut (сек)", "Spinning Cut movement delay (s)", "Spinning Cut 移动延迟（s）", "Spinning Cut の移動遅延 (秒)", "Spinning Cut 이동 지연 (초)", "Retraso de movimiento de Spinning Cut (s)", "Délai de mouvement de Spinning Cut (s)", "Bewegungsverzögerung Spinning Cut (s)", "Atraso do movimento do Spinning Cut (s)", "Ritardo del movimento di Spinning Cut (s)" },
		{ "Chase-скиллы: общее", "Chase skills: general", "Chase 技能：通用", "Chase スキル: 共通", "Chase 스킬: 공통", "Skills Chase: general", "Skills Chase : général", "Chase-Skills: Allgemein", "Skills Chase: geral", "Skill Chase: generale" },
		{ "Скорость сближения мяча (студ/с)", "Ball closing speed (studs/s)", "球接近速度（格/s）", "ボールの接近速度 (スタッド/秒)", "공 접근 속도 (스터드/s)", "Velocidad de aproximación del balón (studs/s)", "Vitesse de rapprochement du ballon (studs/s)", "Annäherungsgeschwindigkeit des Balls (Studs/s)", "Velocidade de aproximação da bola (studs/s)", "Velocità di avvicinamento della palla (studs/s)" },
		{ "Макс. время перехвата (сек)", "Max intercept time (s)", "最大拦截时间（s）", "最大インターセプト時間 (秒)", "최대 차단 시간 (초)", "Tiempo máx. de intercepción (s)", "Temps d'interception max. (s)", "Max. Abfangzeit (s)", "Tempo máx. de interceptação (s)", "Tempo max. di intercettazione (s)" },
		{ "Скилл: ", "Skill: ", "技能: ", "スキル: ", "스킬: ", "Skill: ", "Skill : ", "Skill: ", "Skill: ", "Skill: " },
		{ "Радиус применения (студы)", "Cast radius (studs)", "施放半径（格）", "使用半径 (スタッド)", "사용 반경 (스터드)", "Radio de uso (studs)", "Rayon d'utilisation (studs)", "Einsatzradius (Studs)", "Raio de uso (studs)", "Raggio di utilizzo (studs)" },
		{ "Мин. интервал между кастами (сек)", "Min. interval between casts (s)", "施放最小间隔（s）", "キャスト最小間隔 (秒)", "시전 최소 간격 (초)", "Intervalo mín. entre casts (s)", "Intervalle min. entre les casts (s)", "Min. Intervall zwischen Casts (s)", "Intervalo mín. entre casts (s)", "Intervallo min. tra i cast (s)" },
		{ "Скорость скилла (студ/с)", "Skill speed (studs/s)", "技能速度（格/s）", "スキル速度 (スタッド/秒)", "스킬 속도 (스터드/s)", "Velocidad de la skill (studs/s)", "Vitesse du skill (studs/s)", "Skill-Tempo (Studs/s)", "Velocidade da skill (studs/s)", "Velocità della skill (studs/s)" },
		{ "Запас по хитбоксу (студы)", "Hitbox margin (studs)", "碰撞盒余量（格）", "ヒットボックスの余裕 (スタッド)", "히트박스 여유 (스터드)", "Margen del hitbox (studs)", "Marge de hitbox (studs)", "Hitbox-Puffer (Studs)", "Margem do hitbox (studs)", "Margine dell'hitbox (studs)" },
		{ "Держать поворот после нажатия (сек)", "Hold turn after press (s)", "按键后保持转向（s）", "押した後の向き保持 (秒)", "입력 후 회전 유지 (초)", "Mantener el giro tras pulsar (s)", "Garder la rotation après l'appui (s)", "Drehung nach dem Drücken halten (s)", "Manter rotação após o aperto (s)", "Mantieni la rotazione dopo la pressione (s)" },
		{ "ХИТБОКС ЛЬДА", "ICE HITBOX", "冰面碰撞盒", "氷のヒットボックス", "얼음 히트박스", "HITBOX DEL HIELO", "HITBOX DE GLACE", "EIS-HITBOX", "HITBOX DO GELO", "HITBOX DEL GHIACCIO" },
		{ "Длина (студы)", "Length (studs)", "长度（格）", "長さ (スタッド)", "길이 (스터드)", "Longitud (studs)", "Longueur (studs)", "Länge (Studs)", "Comprimento (studs)", "Lunghezza (studs)" },
		{ "Ширина (студы)", "Width (studs)", "宽度（格）", "幅 (スタッド)", "너비 (스터드)", "Anchura (studs)", "Largeur (studs)", "Breite (Studs)", "Largura (studs)", "Larghezza (studs)" },
		{ "Начало льда от персонажа", "Ice start from character", "冰面距角色的起点", "キャラクターからの氷の開始位置", "캐릭터 기준 얼음 시작점", "Inicio del hielo desde el personaje", "Début de la glace depuis le personnage", "Eisbeginn vom Charakter", "Início do gelo a partir do personagem", "Inizio del ghiaccio dal personaggio" },
		{ "Запас по длине", "Length margin", "长度余量", "長さの余裕", "길이 여유", "Margen de longitud", "Marge en longueur", "Längenpuffer", "Margem de comprimento", "Margine in lunghezza" },
		{ "Запас по ширине", "Width margin", "宽度余量", "幅の余裕", "너비 여유", "Margen de anchura", "Marge en largeur", "Breitenpuffer", "Margem de largura", "Margine in larghezza" },
		{ "ТАЙМИНГИ", "TIMINGS", "时序", "タイミング", "타이밍", "TIEMPOS", "TIMINGS", "TIMINGS", "TEMPOS", "TEMPISTICHE" },
		{ "Задержка каста (сек)", "Cast delay (s)", "施放延迟（s）", "キャスト遅延 (秒)", "시전 지연 (초)", "Retraso del cast (s)", "Délai du cast (s)", "Cast-Verzögerung (s)", "Atraso do cast (s)", "Ritardo del cast (s)" },
		{ "Задержка каста с прыжком (сек)", "Cast delay with jump (s)", "带跳跃的施放延迟（s）", "ジャンプ付きキャスト遅延 (秒)", "점프 시전 지연 (초)", "Retraso del cast con salto (s)", "Délai du cast avec saut (s)", "Cast-Verzögerung mit Sprung (s)", "Atraso do cast com pulo (s)", "Ritardo del cast con salto (s)" },
		{ "Окно доворота (сек)", "Re-aim window (s)", "转向修正窗口（s）", "補正回転の猶予 (秒)", "보정 회전 구간 (초)", "Ventana de reajuste (s)", "Fenêtre de réorientation (s)", "Nachdreh-Fenster (s)", "Janela de ajuste de giro (s)", "Finestra di riallineamento (s)" },
		{ "Держать поворот после каста (сек)", "Hold turn after cast (s)", "施放后保持转向（s）", "キャスト後の向き保持 (秒)", "시전 후 회전 유지 (초)", "Mantener el giro tras el cast (s)", "Garder la rotation après le cast (s)", "Drehung nach dem Cast halten (s)", "Manter rotação após o cast (s)", "Mantieni la rotazione dopo il cast (s)" },
		{ "Учёт моего движения (0 = стою)", "My movement factor (0 = standing)", "计入我的移动（0 = 站立）", "自分の移動の考慮 (0 = 停止)", "내 움직임 반영 (0 = 정지)", "Tener en cuenta mi movimiento (0 = quieto)", "Prise en compte de mon mouvement (0 = immobile)", "Meine Bewegung berücksichtigen (0 = stehe)", "Considerar meu movimento (0 = parado)", "Considera il mio movimento (0 = fermo)" },
		{ "ХИТБОКС", "HITBOX", "碰撞盒", "ヒットボックス", "히트박스", "HITBOX", "HITBOX", "HITBOX", "HITBOX", "HITBOX" },
		{ "Половина стороны (студы)", "Half side (studs)", "边长一半（格）", "一辺の半分 (スタッド)", "한 변의 절반 (스터드)", "Mitad del lado (studs)", "Demi-côté (studs)", "Halbe Seitenlänge (Studs)", "Metade do lado (studs)", "Metà lato (studs)" },
		{ "Сжатие по скорости цели", "Shrink by target speed", "按目标速度压缩", "ターゲット速度による圧縮", "목표 속도에 따른 축소", "Compresión por velocidad del objetivo", "Compression selon la vitesse de la cible", "Stauchung nach Zielgeschwindigkeit", "Compressão pela velocidade do alvo", "Compressione in base alla velocità del bersaglio" },
		{ "Макс. дистанция до цели (0 = выкл)", "Max distance to target (0 = off)", "与目标最大距离（0 = 关）", "ターゲットまでの最大距離 (0 = OFF)", "목표까지 최대 거리 (0 = 끔)", "Distancia máx. al objetivo (0 = desact.)", "Distance max. à la cible (0 = OFF)", "Max. Distanz zum Ziel (0 = aus)", "Dist. máx. até o alvo (0 = desl.)", "Distanza max. dal bersaglio (0 = off)" },
		{ "Дальность рывка (студы)", "Dash range (studs)", "冲刺距离（格）", "ダッシュ距離 (スタッド)", "돌진 거리 (스터드)", "Alcance del impulso (studs)", "Portée de l'élan (studs)", "Dash-Reichweite (Studs)", "Alcance do arranque (studs)", "Portata dello scatto (studs)" },
		{ "Запас дальности рывка (студы)", "Dash range margin (studs)", "冲刺距离余量（格）", "ダッシュ距離の余裕 (スタッド)", "돌진 거리 여유 (스터드)", "Margen del alcance del impulso (studs)", "Marge de portée de l'élan (studs)", "Dash-Reichweitenpuffer (Studs)", "Margem do alcance do arranque (studs)", "Margine di portata dello scatto (studs)" },
		{ "Длительность рывка (сек)", "Dash duration (s)", "冲刺时长（s）", "ダッシュ時間 (秒)", "돌진 지속 시간 (초)", "Duración del impulso (s)", "Durée de l'élan (s)", "Dash-Dauer (s)", "Duração do arranque (s)", "Durata dello scatto (s)" },
		{ "Время действия (сек)", "Active time (s)", "作用时间（s）", "効果時間 (秒)", "효과 지속 시간 (초)", "Tiempo de acción (s)", "Durée d'effet (s)", "Wirkdauer (s)", "Tempo de ação (s)", "Durata dell'effetto (s)" },
		{ "Скорость движения (студ/с)", "Movement speed (studs/s)", "移动速度（格/s）", "移動速度 (スタッド/秒)", "이동 속도 (스터드/s)", "Velocidad de movimiento (studs/s)", "Vitesse de déplacement (studs/s)", "Bewegungstempo (Studs/s)", "Velocidade de movimento (studs/s)", "Velocità di movimento (studs/s)" },
		{ "Длительность (сек)", "Duration (s)", "持续时间（s）", "持続時間 (秒)", "지속 시간 (초)", "Duración (s)", "Durée (s)", "Dauer (s)", "Duração (s)", "Durata (s)" },
		{ "Мин. дистанция до цели", "Min. distance to target", "与目标最小距离", "ターゲットまでの最小距離", "목표까지 최소 거리", "Distancia mín. al objetivo", "Distance min. à la cible", "Min. Distanz zum Ziel", "Dist. mín. até o alvo", "Distanza min. dal bersaglio" },
		{ "Отходить, если ближе (студы)", "Back off if closer (studs)", "距离更近时后退（格）", "これより近いと後退 (スタッド)", "더 가까우면 물러나기 (스터드)", "Retroceder si está más cerca (studs)", "Reculer si plus près que (studs)", "Zurückweichen, wenn näher (Studs)", "Recuar se estiver mais perto (studs)", "Arretra se più vicino di (studs)" },
		{ "Идти вперёд, если дальше (студы)", "Move forward if farther (studs)", "距离更远时前进（格）", "これより遠いと前進 (スタッド)", "더 멀면 앞으로 가기 (스터드)", "Avanzar si está más lejos (studs)", "Avancer si plus loin que (studs)", "Vorgehen, wenn weiter (Studs)", "Avançar se estiver mais longe (studs)", "Avanza se più lontano di (studs)" },
		{ "Отходить при сближении ближе (студы)", "Back off when approached closer (studs)", "靠近到多近时撤退（格）", "接近時にこれより近いと後退 (スタッド)", "이 거리보다 가까워지면 물러나기 (스터드)", "Retroceder si se acerca más de (studs)", "Reculer en cas de rapprochement sous (studs)", "Zurückweichen bei Annäherung unter (Studs)", "Recuar ao se aproximar de (studs)", "Arretra quando ti avvicini sotto (studs)" },
		{ "Множитель скорости (0 = выкл)", "Speed multiplier (0 = off)", "速度倍率（0 = 关）", "速度倍率 (0 = OFF)", "속도 배수 (0 = 끔)", "Multiplicador de velocidad (0 = desact.)", "Multiplicateur de vitesse (0 = OFF)", "Tempo-Multiplikator (0 = aus)", "Multiplicador de velocidade (0 = desl.)", "Moltiplicatore di velocità (0 = off)" },
		{ "Визуал (хитбокс)", "Visuals (hitbox)", "视觉（碰撞盒）", "ビジュアル (ヒットボックス)", "비주얼 (히트박스)", "Visuales (hitbox)", "Visuel (hitbox)", "Visuals (Hitbox)", "Visual (hitbox)", "Grafica (hitbox)" },
		{ "Показывать хитбокс скилла и точку прицела", "Show skill hitbox and aim point", "显示技能碰撞盒和瞄准点", "スキルのヒットボックスと照準点を表示", "스킬 히트박스와 조준점 표시", "Mostrar el hitbox de la skill y el punto de mira", "Afficher la hitbox du skill et le point de visée", "Skill-Hitbox und Zielpunkt anzeigen", "Mostrar o hitbox da skill e o ponto de mira", "Mostra l'hitbox della skill e il punto di mira" },
		{ "Хитбокс и точка показываются только во время каста.", "The hitbox and point are shown only during a cast.", "碰撞盒和瞄准点只在施放期间显示。", "ヒットボックスと照準点はキャスト中のみ表示されます。", "히트박스와 점은 시전 중에만 표시됩니다.", "El hitbox y el punto solo se muestran durante el cast.", "La hitbox et le point ne s'affichent que pendant le cast.", "Hitbox und Punkt werden nur während des Casts angezeigt.", "O hitbox e o ponto só aparecem durante o cast.", "Hitbox e punto vengono mostrati solo durante il cast." },
		{ "AIM: ты заряжаешь M1, скрипт наводит", "AIM: you charge M1, the script aims", "AIM：你蓄力 M1，脚本负责瞄准", "AIM: M1 のチャージは自分、照準はスクリプト", "AIM: M1은 직접 충전하고, 스크립트는 조준만 합니다", "AIM: tú cargas M1, el script apunta", "AIM : tu charges M1, le script vise", "AIM: Du lädst M1 auf, das Skript zielt", "AIM: você carrega o M1, o script mira", "AIM: tu carichi M1, lo script mira" },
		{ "SEMI: ты зажимаешь M1, скрипт отпускает", "SEMI: you hold M1, the script releases", "SEMI：你按住 M1，脚本负责松开", "SEMI: M1 を押し続けるのは自分、離すのはスクリプト", "SEMI: M1은 직접 누르고, 스크립트가 놓습니다", "SEMI: tú mantienes M1, el script suelta", "SEMI : tu maintiens M1, le script relâche", "SEMI: Du hältst M1, das Skript lässt los", "SEMI: você segura o M1, o script solta", "SEMI: tu tieni premuto M1, lo script rilascia" },
		{ "AUTO: всё делает скрипт", "AUTO: the script does everything", "AUTO：全部由脚本完成", "AUTO: すべてスクリプトが実行", "AUTO: 모두 스크립트가 처리", "AUTO: el script hace todo", "AUTO : le script fait tout", "AUTO: Das Skript macht alles", "AUTO: o script faz tudo", "AUTO: fa tutto lo script" },
		{ "Auto Goal: ВЫКЛ", "Auto Goal: OFF", "Auto Goal：关", "Auto Goal: OFF", "Auto Goal: 꺼짐", "Auto Goal: OFF", "Auto Goal : OFF", "Auto Goal: AUS", "Auto Goal: OFF", "Auto Goal: OFF" },
		{ "Auto Goal: ВКЛ", "Auto Goal: ON", "Auto Goal：开", "Auto Goal: ON", "Auto Goal: 켜짐", "Auto Goal: ON", "Auto Goal : ON", "Auto Goal: AN", "Auto Goal: ON", "Auto Goal: ON" },
		{ "Удар: цель вне досягаемости", "Shot: target out of reach", "射门：目标超出范围", "シュート: ターゲットが範囲外", "슛: 목표가 사거리 밖", "Tiro: objetivo fuera de alcance", "Tir : cible hors de portée", "Schuss: Ziel außer Reichweite", "Chute: alvo fora de alcance", "Tiro: bersaglio fuori portata" },
		{ "Удар: цель наведена", "Shot: target aimed", "射门：已瞄准目标", "シュート: ターゲットを照準済み", "슛: 목표 조준됨", "Tiro: objetivo apuntado", "Tir : cible visée", "Schuss: Ziel anvisiert", "Chute: alvo mirado", "Tiro: bersaglio puntato" },
		{ "Цель вне досягаемости", "Target out of reach", "目标超出范围", "ターゲットが範囲外", "목표가 사거리 밖", "Objetivo fuera de alcance", "Cible hors de portée", "Ziel außer Reichweite", "Alvo fora de alcance", "Bersaglio fuori portata" },
		{ "%s | цель: %s | крутка: %s", "{1} | target: {2} | curve: {3}", "{1} | 目标：{2} | 弧线：{3}", "{1} | ターゲット: {2} | カーブ: {3}", "{1} | 목표: {2} | 커브: {3}", "{1} | objetivo: {2} | curva: {3}", "{1} | cible : {2} | effet : {3}", "{1} | Ziel: {2} | Curve: {3}", "{1} | alvo: {2} | curva: {3}", "{1} | bersaglio: {2} | effetto: {3}" },
		{ "Ворота: %s (%s) | Power %d", "Goal: {1} ({2}) | Power {3}", "球门：{1}（{2}）| Power {3}", "ゴール: {1} ({2}) | Power {3}", "골대: {1} ({2}) | Power {3}", "Portería: {1} ({2}) | Power {3}", "But : {1} ({2}) | Power {3}", "Tor: {1} ({2}) | Power {3}", "Gol: {1} ({2}) | Power {3}", "Porta: {1} ({2}) | Power {3}" },
		{ "Дист %.0f | Arc %.1f | Off %.1f%s", "Dist {1} | Arc {2} | Off {3}{4}", "距离 {1} | Arc {2} | Off {3}{4}", "距離 {1} | Arc {2} | Off {3}{4}", "거리 {1} | Arc {2} | Off {3}{4}", "Dist {1} | Arc {2} | Off {3}{4}", "Dist {1} | Arc {2} | Off {3}{4}", "Dist {1} | Arc {2} | Off {3}{4}", "Dist {1} | Arc {2} | Off {3}{4}", "Dist {1} | Arc {2} | Off {3}{4}" },
		{ "Дист: —", "Dist: —", "距离：—", "距離: —", "거리: —", "Dist: —", "Dist : —", "Dist: —", "Dist: —", "Dist: —" },
		{ "Голы %d / удары %d | выборка %d", "Goals {1} / shots {2} | samples {3}", "进球 {1} / 射门 {2} | 样本 {3}", "ゴール {1} / シュート {2} | サンプル {3}", "골 {1} / 슛 {2} | 샘플 {3}", "Goles {1} / tiros {2} | muestra {3}", "Buts {1} / tirs {2} | échantillon {3}", "Tore {1} / Schüsse {2} | Stichprobe {3}", "Gols {1} / chutes {2} | amostra {3}", "Gol {1} / tiri {2} | campione {3}" },
		{ "Бинд смены режима", "Mode switch bind", "切换模式按键", "モード切替キー", "모드 변경 바인드", "Bind de cambio de modo", "Bind de changement de mode", "Modus-Wechsel-Bind", "Bind de troca de modo", "Bind cambio modalità" },
		{ "Цель: ", "Target: ", "目标: ", "ターゲット: ", "목표: ", "Objetivo: ", "Cible : ", "Ziel: ", "Alvo: ", "Bersaglio: " },
		{ "Бинд смены цели", "Target switch bind", "切换目标按键", "ターゲット切替キー", "목표 변경 바인드", "Bind de cambio de objetivo", "Bind de changement de cible", "Ziel-Wechsel-Bind", "Bind de troca de alvo", "Bind cambio bersaglio" },
		{ "Закрутка: ", "Curve: ", "弧线: ", "カーブ: ", "커브: ", "Curva: ", "Effet : ", "Curve: ", "Curva: ", "Effetto: " },
		{ "Бинд смены закрутки", "Curve switch bind", "切换弧线按键", "カーブ切替キー", "커브 변경 바인드", "Bind de cambio de curva", "Bind de changement d'effet", "Curve-Wechsel-Bind", "Bind de troca de curva", "Bind cambio effetto" },
		{ "Бинд +1 гол", "Bind +1 goal", "+1 进球按键", "+1 ゴールキー", "+1 골 바인드", "Bind +1 gol", "Bind +1 but", "Bind +1 Tor", "Bind +1 gol", "Bind +1 gol" },
		{ "Бинд -1 гол", "Bind -1 goal", "-1 进球按键", "-1 ゴールキー", "-1 골 바인드", "Bind -1 gol", "Bind -1 but", "Bind -1 Tor", "Bind -1 gol", "Bind -1 gol" },
		{ "AIM — ты сам заряжаешь и отпускаешь M1, скрипт только наводит камеру. SEMI — ты зажимаешь M1, скрипт отпускает при нужной силе (Power). AUTO — мяч в хитбоксе -> скрипт сам зажимает M1, наводит и отпускает. Цель AUTO = ворота, противоположные твоей MatchTeam. Закрутку ставь так же, как бьёшь в игре. Бинды: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить). Режим, цель и закрутку можно менять и кнопками выше.", "AIM — you charge and release M1 yourself, the script only aims the camera. SEMI — you hold M1, the script releases at the right power (Power). AUTO — ball in the hitbox -> the script holds M1, aims and releases by itself. AUTO target = the goal opposite your MatchTeam. Set the curve the same way you shoot in game. Binds: click the button on the right, then press a key (Esc/Backspace — clear). Mode, target and curve can also be changed with the buttons above.", "AIM — 你自己蓄力并松开 M1，脚本只负责瞄准镜头。SEMI — 你按住 M1，脚本在达到所需力度（Power）时松开。AUTO — 球进入碰撞盒 -> 脚本自动按住 M1、瞄准并松开。AUTO 的目标是与你的 MatchTeam 相对的球门。弧线请按你在游戏中的踢法设置。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。模式、目标和弧线也可用上方按钮更改。", "AIM — M1 のチャージと解放は自分で行い、スクリプトはカメラを狙うだけです。SEMI — M1 を押し続けると、スクリプトが適切な強さ (Power) で離します。AUTO — ボールがヒットボックスに入ると、スクリプトが M1 を押し、照準し、離します。AUTO のターゲットは自分の MatchTeam と反対側のゴールです。カーブはゲーム内で蹴る時と同じものを設定してください。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。モード、ターゲット、カーブは上のボタンでも変更できます。", "AIM — M1은 직접 충전하고 놓으며, 스크립트는 카메라 조준만 합니다. SEMI — M1을 누르고 있으면 스크립트가 알맞은 Power에서 놓습니다. AUTO — 공이 히트박스에 들어오면 스크립트가 직접 M1을 누르고 조준하고 놓습니다. AUTO의 목표는 내 MatchTeam의 반대편 골대입니다. 커브는 게임에서 차는 방식과 똑같이 설정하세요. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제). 모드, 목표, 커브는 위 버튼으로도 바꿀 수 있습니다.", "AIM — tú cargas y sueltas M1 y el script solo apunta la cámara. SEMI — tú mantienes M1 y el script suelta con la fuerza necesaria (Power). AUTO — balón en el hitbox -> el script mantiene M1, apunta y suelta por sí solo. El objetivo de AUTO = la portería contraria a tu MatchTeam. Configura la curva igual que chutas en el juego. Binds: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar). El modo, el objetivo y la curva también se pueden cambiar con los botones de arriba.", "AIM — tu charges et relâches M1 toi-même, le script ne fait que viser la caméra. SEMI — tu maintiens M1, le script relâche à la bonne puissance (Power). AUTO — ballon dans la hitbox -> le script maintient M1, vise et relâche tout seul. Cible AUTO = le but opposé à ta MatchTeam. Règle l'effet comme tu tires en jeu. Binds : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer). Le mode, la cible et l'effet peuvent aussi se changer avec les boutons au-dessus.", "AIM – du lädst M1 selbst auf und lässt los, das Skript zielt nur mit der Kamera. SEMI – du hältst M1, das Skript lässt bei der nötigen Stärke (Power) los. AUTO – Ball in der Hitbox -> das Skript hält M1, zielt und lässt selbst los. Ziel bei AUTO = das Tor gegenüber deinem MatchTeam. Stelle die Curve so ein, wie du im Spiel schießt. Binds: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen). Modus, Ziel und Curve lassen sich auch mit den Schaltflächen oben ändern.", "AIM — você mesmo carrega e solta o M1, o script só mira a câmera. SEMI — você segura o M1, o script solta na força (Power) certa. AUTO — bola no hitbox -> o script segura o M1, mira e solta sozinho. O alvo do AUTO = o gol oposto à sua MatchTeam. Configure a curva do mesmo jeito que você chuta no jogo. Binds: clique no botão à direita e depois na tecla (Esc/Backspace — limpar). Modo, alvo e curva também podem ser trocados pelos botões acima.", "AIM — carichi e rilasci M1 tu, lo script si limita a mirare con la telecamera. SEMI — tieni premuto M1 tu, lo script rilascia alla Power giusta. AUTO — palla nell'hitbox -> lo script tiene premuto M1, mira e rilascia da solo. Il bersaglio di AUTO = la porta opposta alla tua MatchTeam. Imposta l'effetto come lo imposti nel gioco. Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella). Modalità, bersaglio ed effetto si possono cambiare anche con i pulsanti sopra." },
		{ "Удар", "Shot", "射门", "シュート", "슛", "Tiro", "Tir", "Schuss", "Chute", "Tiro" },
		{ "Сила для отпускания (Power)", "Release power (Power)", "松开所需力度（Power）", "解放する強さ (Power)", "놓을 Power (Power)", "Fuerza para soltar (Power)", "Puissance de relâchement (Power)", "Stärke zum Loslassen (Power)", "Força para soltar (Power)", "Power di rilascio (Power)" },
		{ "Макс. удержание M1 (сек)", "Max M1 hold (s)", "M1 最长按住（s）", "M1 最大保持時間 (秒)", "M1 최대 유지 (초)", "Mantenimiento máx. de M1 (s)", "Maintien max. de M1 (s)", "Max. M1-Haltedauer (s)", "Tempo máx. de M1 segurado (s)", "Pressione max. di M1 (s)" },
		{ "Кулдаун между ударами (сек)", "Cooldown between shots (s)", "射门间隔冷却（s）", "シュート間のクールダウン (秒)", "슛 사이 쿨다운 (초)", "Cooldown entre tiros (s)", "Cooldown entre les tirs (s)", "Cooldown zwischen Schüssen (s)", "Cooldown entre chutes (s)", "Cooldown tra i tiri (s)" },
		{ "Держать наводку после заряда (сек)", "Hold aim after charge (s)", "蓄力后保持瞄准（s）", "チャージ後の照準保持 (秒)", "충전 후 조준 유지 (초)", "Mantener la puntería tras la carga (s)", "Garder la visée après la charge (s)", "Zielhilfe nach dem Laden halten (s)", "Manter a mira após a carga (s)", "Mantieni la mira dopo la carica (s)" },
		{ "Наводить камеру", "Aim camera", "瞄准镜头", "カメラを照準する", "카메라 조준", "Apuntar la cámara", "Viser avec la caméra", "Kamera ausrichten", "Mirar a câmera", "Punta la telecamera" },
		{ "AUTO только с Possession", "AUTO only with Possession", "AUTO 仅在有 Possession 时", "AUTO は Possession 時のみ", "AUTO는 Possession이 있을 때만", "AUTO solo con Possession", "AUTO uniquement avec Possession", "AUTO nur mit Possession", "AUTO só com Possession", "AUTO solo con Possession" },
		{ "ХИТБОКС МЯЧА (ТРИГГЕР ДЛЯ AUTO)", "BALL HITBOX (TRIGGER FOR AUTO)", "球碰撞盒（AUTO 触发器）", "ボールのヒットボックス (AUTO のトリガー)", "공 히트박스 (AUTO 트리거)", "HITBOX DEL BALÓN (DISPARADOR PARA AUTO)", "HITBOX DU BALLON (DÉCLENCHEUR POUR AUTO)", "BALL-HITBOX (TRIGGER FÜR AUTO)", "HITBOX DA BOLA (GATILHO DO AUTO)", "HITBOX DELLA PALLA (TRIGGER PER AUTO)" },
		{ "Ворота", "Goal", "球门", "ゴール", "골대", "Portería", "Buts", "Tor", "Gol", "Porta" },
		{ "Высота центра над землёй (студы)", "Center height above ground (studs)", "中心离地高度（格）", "中心の地面からの高さ (スタッド)", "중심의 지면 위 높이 (스터드)", "Altura del centro sobre el suelo (studs)", "Hauteur du centre au-dessus du sol (studs)", "Höhe der Mitte über dem Boden (Studs)", "Altura do centro acima do chão (studs)", "Altezza del centro dal terreno (studs)" },
		{ "Ширина ворот", "Goal width", "球门宽度", "ゴールの幅", "골대 너비", "Anchura de la portería", "Largeur du but", "Torbreite", "Largura do gol", "Larghezza della porta" },
		{ "Высота ворот", "Goal height", "球门高度", "ゴールの高さ", "골대 높이", "Altura de la portería", "Hauteur du but", "Torhöhe", "Altura do gol", "Altezza della porta" },
		{ "Толщина зоны (визуал)", "Zone thickness (visual)", "区域厚度（视觉）", "ゾーンの厚み (ビジュアル)", "존 두께 (비주얼)", "Grosor de la zona (visual)", "Épaisseur de la zone (visuel)", "Zonendicke (Visual)", "Espessura da zona (visual)", "Spessore della zona (grafica)" },
		{ "Сфера-цель", "Target sphere", "目标球体", "ターゲット球", "목표 구체", "Esfera objetivo", "Sphère cible", "Zielkugel", "Esfera-alvo", "Sfera bersaglio" },
		{ "Глубина НАЗАД (от стрелка, в сторону задней стенки)", "Depth BACKWARD (from shooter, toward the back wall)", "深度向后（从射手向后墙方向）", "奥行きを反転 (シューターから奥の壁の方向へ)", "깊이 반전 (슈터 기준, 뒷벽 방향)", "Profundidad HACIA ATRÁS (desde el tirador, hacia el fondo)", "Profondeur VERS L'ARRIÈRE (du tireur, vers le fond du but)", "Tiefe NACH HINTEN (vom Schützen zur Rückwand)", "Profundidade PARA TRÁS (do atirador, rumo ao fundo do gol)", "Profondità INDIETRO (dal tiratore, verso il fondo)" },
		{ "Сдвиг по глубине при остром угле", "Depth shift at sharp angle", "锐角时的深度偏移", "鋭角時の奥行きシフト", "예각일 때 깊이 이동", "Desplazamiento de profundidad en ángulo agudo", "Décalage en profondeur à angle fermé", "Tiefenversatz bei spitzem Winkel", "Deslocamento de profundidade em ângulo fechado", "Spostamento in profondità con angolo stretto" },
		{ "Отступ от штанги (близкий)", "Inset from post (near)", "离门柱距离（近）", "ポストからの距離 (近い時)", "골포스트 간격 (가까울 때)", "Margen respecto al poste (cercano)", "Retrait par rapport au poteau (proche)", "Abstand zum Pfosten (nah)", "Distância da trave (perto)", "Distanza dal palo (vicino)" },
		{ "Доп. отступ на дальней дистанции", "Extra inset at long range", "远距离额外偏移", "遠距離時の追加距離", "먼 거리 추가 간격", "Margen extra a larga distancia", "Retrait suppl. à longue distance", "Zusätzlicher Abstand bei großer Distanz", "Distância extra da trave a longa distância", "Distanza extra dal palo a lunga distanza" },
		{ "Сдвиг у ближней штанги при угле", "Near post shift at angle", "有角度时近门柱偏移", "角度付き時のニアポスト側シフト", "각도 있을 때 가까운 골포스트 쪽 이동", "Desplazamiento en el poste cercano con ángulo", "Décalage au poteau proche selon l'angle", "Versatz am nahen Pfosten bei Winkel", "Deslocamento na trave próxima em ângulo", "Spostamento dal palo vicino con angolo" },
		{ "Отступ от перекладины (близко)", "Inset from crossbar (near)", "离横梁距离（近）", "クロスバーからの距離 (近い時)", "크로스바 간격 (가까울 때)", "Margen respecto al larguero (cerca)", "Retrait par rapport à la barre (proche)", "Abstand zur Latte (nah)", "Distância do travessão (perto)", "Distanza dalla traversa (vicino)" },
		{ "Отступ от перекладины (далеко)", "Inset from crossbar (far)", "离横梁距离（远）", "クロスバーからの距離 (遠い時)", "크로스바 간격 (멀 때)", "Margen respecto al larguero (lejos)", "Retrait par rapport à la barre (loin)", "Abstand zur Latte (weit)", "Distância do travessão (longe)", "Distanza dalla traversa (lontano)" },
		{ "Радиус блока врагами (студы)", "Enemy block radius (studs)", "敌人封堵半径（格）", "敵のブロック半径 (スタッド)", "적 블록 반경 (스터드)", "Radio de bloqueo por enemigos (studs)", "Rayon de blocage par les ennemis (studs)", "Blockradius durch Gegner (Studs)", "Raio de bloqueio por inimigos (studs)", "Raggio di blocco dei nemici (studs)" },
		{ "Запас дальности (множитель)", "Range margin (multiplier)", "射程余量（倍率）", "射程の余裕 (倍率)", "사거리 여유 (배수)", "Margen de alcance (multiplicador)", "Marge de portée (multiplicateur)", "Reichweitenpuffer (Multiplikator)", "Margem de alcance (multiplicador)", "Margine di portata (moltiplicatore)" },
		{ "Если сфера смещается не в ту сторону по глубине — переключи «Глубина НАЗАД» или поставь отрицательный сдвиг. 0 = сфера строго на линии ворот.", "If the sphere shifts the wrong way in depth — toggle “Depth BACKWARD” or set a negative shift. 0 = sphere exactly on the goal line.", "如果球体沿深度方向偏错了方向，请切换“深度向后”或设为负偏移。0 = 球体正好在球门线上。", "球が奥行き方向で逆にずれる場合は、「奥行きを反転」を切り替えるか、負のシフトを設定してください。0 = 球はゴールラインちょうどの位置です。", "구체가 깊이 방향으로 엉뚱한 쪽에 놓이면 '깊이 반전'을 바꾸거나 음수 이동값을 지정하세요. 0 = 구체가 정확히 골라인 위.", "Si la esfera se desplaza hacia el lado equivocado en profundidad, activa «Profundidad HACIA ATRÁS» o pon un desplazamiento negativo. 0 = esfera justo en la línea de gol.", "Si la sphère se décale du mauvais côté en profondeur, active « Profondeur VERS L'ARRIÈRE » ou mets un décalage négatif. 0 = sphère exactement sur la ligne de but.", "Verschiebt sich die Kugel in der Tiefe in die falsche Richtung, schalte „Tiefe NACH HINTEN“ um oder setze einen negativen Versatz. 0 = Kugel genau auf der Torlinie.", "Se a esfera se deslocar para o lado errado na profundidade, alterne «Profundidade PARA TRÁS» ou defina um deslocamento negativo. 0 = esfera exatamente na linha do gol.", "Se la sfera si sposta nel verso sbagliato in profondità, attiva «Profondità INDIETRO» o imposta uno spostamento negativo. 0 = sfera esattamente sulla linea di porta." },
		{ "Крутка", "Curve", "弧线", "カーブ", "커브", "Curva", "Effet", "Curve", "Curva", "Effetto" },
		{ "Поворот мяча на опорной дистанции (град)", "Ball turn at reference distance (deg)", "基准距离处的球转向角（度）", "基準距離でのボールの曲がり (度)", "기준 거리에서 공의 회전 (도)", "Giro del balón a la distancia de referencia (grados)", "Rotation du ballon à la distance de référence (°)", "Ballkurve auf Referenzdistanz (Grad)", "Giro da bola na distância de referência (graus)", "Curvatura della palla alla distanza di riferimento (gradi)" },
		{ "Опорная дистанция (студы)", "Reference distance (studs)", "基准距离（格）", "基準距離 (スタッド)", "기준 거리 (스터드)", "Distancia de referencia (studs)", "Distance de référence (studs)", "Referenzdistanz (Studs)", "Distância de referência (studs)", "Distanza di riferimento (studs)" },
		{ "Степень (1 = ровная дуга, >1 = в конце круче)", "Power (1 = even arc, >1 = sharper at the end)", "幂（1 = 匀速弧线，>1 = 末段更弯）", "べき乗 (1 = 均一な弧、>1 = 終盤で急に曲がる)", "지수 (1 = 균일한 호, >1 = 끝에서 더 급격)", "Potencia (1 = arco uniforme, >1 = más cerrada al final)", "Puissance (1 = arc régulier, >1 = plus serré à la fin)", "Exponent (1 = gleichmäßiger Bogen, >1 = am Ende stärker)", "Potência (1 = arco uniforme, >1 = mais fechada no final)", "Esponente (1 = arco regolare, >1 = più stretto alla fine)" },
		{ "Мин. поворот (град)", "Min. turn (deg)", "最小转向角（度）", "最小の曲がり (度)", "최소 회전 (도)", "Giro mín. (grados)", "Rotation min. (°)", "Min. Kurve (Grad)", "Giro mín. (graus)", "Curvatura min. (gradi)" },
		{ "Макс. поворот (град)", "Max. turn (deg)", "最大转向角（度）", "最大の曲がり (度)", "최대 회전 (도)", "Giro máx. (grados)", "Rotation max. (°)", "Max. Kurve (Grad)", "Giro máx. (graus)", "Curvatura max. (gradi)" },
		{ "Сила обучения крутки", "Curve learning strength", "弧线学习强度", "カーブ学習の強さ", "커브 학습 강도", "Fuerza de aprendizaje de la curva", "Force d'apprentissage de l'effet", "Lernstärke der Curve", "Força do aprendizado da curva", "Intensità dell'apprendimento dell'effetto" },
		{ "Макс. шаг обучения (град)", "Max learning step (deg)", "最大学习步长（度）", "最大学習ステップ (度)", "최대 학습 단계 (도)", "Paso máx. de aprendizaje (grados)", "Pas d'apprentissage max. (°)", "Max. Lernschritt (Grad)", "Passo máx. de aprendizado (graus)", "Passo max. di apprendimento (gradi)" },
		{ "Вес ударов с другой круткой", "Weight of shots with another curve", "其他弧线射门的权重", "別カーブのシュートの重み", "다른 커브 슛의 가중치", "Peso de los tiros con otra curva", "Poids des tirs avec un autre effet", "Gewicht von Schüssen mit anderer Curve", "Peso dos chutes com outra curva", "Peso dei tiri con un altro effetto" },
		{ "Самообучение", "Self-learning", "自学习", "自己学習", "자가 학습", "Autoaprendizaje", "Auto-apprentissage", "Selbstlernen", "Autoaprendizado", "Autoapprendimento" },
		{ "Обучаться по результатам ударов", "Learn from shot results", "根据射门结果学习", "シュート結果から学習", "슛 결과로 학습", "Aprender de los resultados de los tiros", "Apprendre d'après les résultats des tirs", "Aus den Schussergebnissen lernen", "Aprender com o resultado dos chutes", "Impara dai risultati dei tiri" },
		{ "Окно слежения за ударом (сек)", "Shot tracking window (s)", "射门追踪窗口（s）", "シュート追跡ウィンドウ (秒)", "슛 추적 구간 (초)", "Ventana de seguimiento del tiro (s)", "Fenêtre de suivi du tir (s)", "Beobachtungsfenster des Schusses (s)", "Janela de acompanhamento do chute (s)", "Finestra di monitoraggio del tiro (s)" },
		{ "Ширина по дистанции", "Distance bandwidth", "距离带宽", "距離の幅", "거리 폭", "Anchura por distancia", "Largeur en distance", "Breite nach Distanz", "Largura por distância", "Ampiezza per distanza" },
		{ "Ширина по углу", "Angle bandwidth", "角度带宽", "角度の幅", "각도 폭", "Anchura por ángulo", "Largeur en angle", "Breite nach Winkel", "Largura por ângulo", "Ampiezza per angolo" },
		{ "Вес базовой таблицы", "Base table weight", "基础表权重", "基本テーブルの重み", "기본 테이블 가중치", "Peso de la tabla base", "Poids de la table de base", "Gewicht der Basistabelle", "Peso da tabela base", "Peso della tabella di base" },
		{ "Макс. поправка высоты (град)", "Max height correction (deg)", "最大高度修正（度）", "高さの最大補正 (度)", "최대 높이 보정 (도)", "Corrección máx. de altura (grados)", "Correction de hauteur max. (°)", "Max. Höhenkorrektur (Grad)", "Correção máx. de altura (graus)", "Correzione max. dell'altezza (gradi)" },
		{ "Макс. боковая поправка (студы)", "Max lateral correction (studs)", "最大侧向修正（格）", "横方向の最大補正 (スタッド)", "최대 측면 보정 (스터드)", "Corrección lateral máx. (studs)", "Correction latérale max. (studs)", "Max. Seitenkorrektur (Studs)", "Correção lateral máx. (studs)", "Correzione laterale max. (studs)" },
		{ "Макс. записей", "Max entries", "最大记录数", "最大記録数", "최대 기록 수", "Registros máx.", "Nb max. d'entrées", "Max. Einträge", "Máx. de registros", "Max. registrazioni" },
		{ "Порог выбросов по высоте", "Height outlier threshold", "高度异常值阈值", "高さの外れ値しきい値", "높이 이상치 임계값", "Umbral de valores atípicos en altura", "Seuil des valeurs aberrantes en hauteur", "Ausreißerschwelle der Höhe", "Limiar de outliers de altura", "Soglia dei valori anomali in altezza" },
		{ "Стереть обучение (нажми дважды)", "Erase learning (press twice)", "清除学习数据（点两次）", "学習を消去 (2回押す)", "학습 초기화 (두 번 누르기)", "Borrar aprendizaje (pulsa dos veces)", "Effacer l'apprentissage (appuie deux fois)", "Gelerntes löschen (zweimal drücken)", "Apagar aprendizado (clique duas vezes)", "Cancella l'apprendimento (premi due volte)" },
		{ "Сохранить обучение сейчас", "Save learning now", "立即保存学习数据", "今すぐ学習を保存", "지금 학습 저장", "Guardar aprendizaje ahora", "Enregistrer l'apprentissage maintenant", "Gelerntes jetzt speichern", "Salvar aprendizado agora", "Salva l'apprendimento ora" },
		{ "Визуал (сферы и хитбоксы)", "Visuals (spheres and hitboxes)", "视觉（球体与碰撞盒）", "ビジュアル (球とヒットボックス)", "비주얼 (구체와 히트박스)", "Visuales (esferas y hitboxes)", "Visuel (sphères et hitboxes)", "Visuals (Kugeln und Hitboxen)", "Visual (esferas e hitboxes)", "Grafica (sfere e hitbox)" },
		{ "Сферы-цели", "Target spheres", "目标球体", "ターゲット球", "목표 구체", "Esferas objetivo", "Sphères cibles", "Zielkugeln", "Esferas-alvo", "Sfere bersaglio" },
		{ "Только лучшая сфера", "Best sphere only", "仅显示最佳球体", "最良の球のみ", "최적 구체만", "Solo la mejor esfera", "Uniquement la meilleure sphère", "Nur die beste Kugel", "Só a melhor esfera", "Solo la sfera migliore" },
		{ "Размер сфер", "Sphere size", "球体大小", "球のサイズ", "구체 크기", "Tamaño de las esferas", "Taille des sphères", "Kugelgröße", "Tamanho das esferas", "Dimensione delle sfere" },
		{ "Прозрачность сфер", "Sphere transparency", "球体透明度", "球の透明度", "구체 투명도", "Transparencia de las esferas", "Transparence des sphères", "Kugeltransparenz", "Transparência das esferas", "Trasparenza delle sfere" },
		{ "Хитбокс мяча (куб вокруг меня)", "Ball hitbox (cube around me)", "球碰撞盒（我周围的方块）", "ボールのヒットボックス (自分の周りの立方体)", "공 히트박스 (내 주위 큐브)", "Hitbox del balón (cubo a mi alrededor)", "Hitbox du ballon (cube autour de moi)", "Ball-Hitbox (Würfel um mich)", "Hitbox da bola (cubo ao meu redor)", "Hitbox della palla (cubo attorno a me)" },
		{ "Прозрачность хитбокса", "Hitbox transparency", "碰撞盒透明度", "ヒットボックスの透明度", "히트박스 투명도", "Transparencia del hitbox", "Transparence de la hitbox", "Hitbox-Transparenz", "Transparência do hitbox", "Trasparenza dell'hitbox" },
		{ "Куб ворот", "Goal cube", "球门方块", "ゴールの立方体", "골대 큐브", "Cubo de la portería", "Cube du but", "Tor-Würfel", "Cubo do gol", "Cubo della porta" },
		{ "Прозрачность куба ворот", "Goal cube transparency", "球门方块透明度", "ゴール立方体の透明度", "골대 큐브 투명도", "Transparencia del cubo de la portería", "Transparence du cube du but", "Transparenz des Tor-Würfels", "Transparência do cubo do gol", "Trasparenza del cubo della porta" },
		{ "Путь мяча при крутке (белые точки)", "Ball path on curve (white dots)", "弧线球路径（白点）", "カーブ時のボールの軌道 (白い点)", "커브 시 공 경로 (흰 점)", "Trayectoria del balón con curva (puntos blancos)", "Trajectoire du ballon avec effet (points blancs)", "Ballweg bei Curve (weiße Punkte)", "Trajetória da bola na curva (pontos brancos)", "Traiettoria della palla con effetto (punti bianchi)" },
		{ "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.", "The GUI can be dragged with the mouse while the panel (M) is open and cursor mode is on.", "面板（M）打开且光标模式开启时，可用鼠标拖动 GUI。", "パネル (M) が開いていてカーソルモードが有効な間は、GUIをマウスでドラッグできます。", "패널(M)이 열려 있고 커서 모드가 켜져 있으면 GUI를 마우스로 끌어 옮길 수 있습니다.", "Puedes arrastrar la GUI con el ratón mientras el panel (M) está abierto y el modo cursor activado.", "Tu peux déplacer le GUI à la souris tant que le panneau (M) est ouvert et que le mode curseur est activé.", "Die GUI lässt sich mit der Maus verschieben, solange das Panel (M) offen und der Cursor-Modus aktiv ist.", "Dá para arrastar a GUI com o mouse enquanto o painel (M) está aberto e o modo cursor está ativo.", "Puoi trascinare la GUI con il mouse mentre il pannello (M) è aperto e la modalità cursore è attiva." },
		{ "Call Pass: ВЫКЛ", "Call Pass: OFF", "Call Pass：关", "Call Pass: OFF", "Call Pass: 꺼짐", "Call Pass: OFF", "Call Pass : OFF", "Call Pass: AUS", "Call Pass: OFF", "Call Pass: OFF" },
		{ "Call Pass: ВКЛ", "Call Pass: ON", "Call Pass：开", "Call Pass: ON", "Call Pass: 켜짐", "Call Pass: ON", "Call Pass : ON", "Call Pass: AN", "Call Pass: ON", "Call Pass: ON" },
		{ "Скорость: %d/сек | кнопка %s", "Speed: {1}/s | key {2}", "速度：{1}/s | 按键 {2}", "速度: {1}/秒 | ボタン {2}", "속도: {1}/초 | 버튼 {2}", "Velocidad: {1}/s | botón {2}", "Vitesse : {1}/s | touche {2}", "Rate: {1}/s | Taste {2}", "Velocidade: {1}/s | botão {2}", "Velocità: {1}/s | tasto {2}" },
		{ "Нажатий всего: %d | %s", "Total presses: {1} | {2}", "总按键次数：{1} | {2}", "総押下回数: {1} | {2}", "총 입력 수: {1} | {2}", "Pulsaciones totales: {1} | {2}", "Appuis au total : {1} | {2}", "Klicks insgesamt: {1} | {2}", "Total de apertos: {1} | {2}", "Pressioni totali: {1} | {2}" },
		{ "Не выбрана кнопка спама", "No spam key selected", "未选择连点按键", "連打ボタンが未選択です", "연타 버튼이 선택되지 않음", "No se ha elegido el botón de spam", "Aucune touche de spam choisie", "Spam-Taste nicht gewählt", "Botão de spam não selecionado", "Tasto di spam non selezionato" },
		{ "Call Pass: нет персонажа", "Call Pass: no character", "Call Pass：没有角色", "Call Pass: キャラクターなし", "Call Pass: 캐릭터 없음", "Call Pass: sin personaje", "Call Pass : pas de personnage", "Call Pass: kein Charakter", "Call Pass: sem personagem", "Call Pass: nessun personaggio" },
		{ "блок: ", "blocked: ", "拦截: ", "ブロック: ", "차단: ", "bloqueo: ", "blocage : ", "Block: ", "bloqueio: ", "blocco: " },
		{ ", не спамим", ", not spamming", "，不连点", "、連打しません", ", 연타 안 함", ", sin spam", ", pas de spam", ", kein Spam", ", sem spam", ", niente spam" },
		{ "ввод текста", "text input", "正在输入文字", "テキスト入力中", "텍스트 입력 중", "entrada de texto", "saisie de texte", "Texteingabe", "digitando texto", "inserimento testo" },
		{ "Call Pass: открыт ввод текста", "Call Pass: text input open", "Call Pass：聊天输入已打开", "Call Pass: テキスト入力中", "Call Pass: 텍스트 입력 열림", "Call Pass: entrada de texto abierta", "Call Pass : saisie de texte ouverte", "Call Pass: Texteingabe offen", "Call Pass: campo de texto aberto", "Call Pass: inserimento testo aperto" },
		{ "кулдаун", "cooldown", "冷却中", "クールダウン", "쿨다운", "cooldown", "cooldown", "Cooldown", "cooldown", "cooldown" },
		{ "Call Pass: кулдаун, ждём", "Call Pass: cooldown, waiting", "Call Pass：冷却中，等待", "Call Pass: クールダウン中、待機", "Call Pass: 쿨다운, 대기 중", "Call Pass: cooldown, esperando", "Call Pass : cooldown, attente", "Call Pass: Cooldown, warte", "Call Pass: cooldown, aguardando", "Call Pass: cooldown, attendo" },
		{ "спамим", "spamming", "连点中", "連打中", "연타 중", "spameando", "spam", "spammt", "spam", "spam in corso" },
		{ "Call Pass: спамим ", "Call Pass: spamming ", "Call Pass: 连点 ", "Call Pass: 連打中 ", "Call Pass: 연타 중 ", "Call Pass: spameando ", "Call Pass : spam ", "Call Pass: spammt ", "Call Pass: spam em ", "Call Pass: spam di " },
		{ "Кнопка вызова пасса в игре", "In-game pass call key", "游戏内呼叫传球按键", "ゲーム内のパス要求ボタン", "게임 내 패스 요청 버튼", "Botón de Call Pass en el juego", "Touche d'appel de passe en jeu", "Pass-Anforderungstaste im Spiel", "Botão de chamar passe no jogo", "Tasto di richiesta passaggio nel gioco" },
		{ "Нажатий в секунду", "Presses per second", "每秒按键次数", "毎秒の押下回数", "초당 입력 수", "Pulsaciones por segundo", "Appuis par seconde", "Klicks pro Sekunde", "Apertos por segundo", "Pressioni al secondo" },
		{ "Пока включено, быстро жмёт кнопку вызова пасса (по умолчанию T), пока в InstanceValue нет CalloutCooldown. Если есть Possession — не жмёт. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить).", "While on, it rapidly presses the pass call key (default T) as long as InstanceValue has no CalloutCooldown. If you have Possession, it does not press. Bind: click the button on the right, then press a key (Esc/Backspace — clear).", "开启后会快速按下呼叫传球键（默认 T），直到 InstanceValue 中出现 CalloutCooldown。若有 Possession 则不按。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。", "ONの間、InstanceValue に CalloutCooldown がなければ、パス要求ボタン (デフォルトは T) を高速で連打します。Possession がある時は押しません。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。", "켜져 있는 동안 InstanceValue에 CalloutCooldown이 없으면 패스 요청 버튼(기본값 T)을 빠르게 누릅니다. Possession이 있으면 누르지 않습니다. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제).", "Mientras está activado, pulsa rápidamente el botón de pedir el pase (por defecto T) mientras no haya CalloutCooldown en InstanceValue. Si hay Possession, no pulsa. Bind: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar).", "Quand c'est activé, appuie rapidement sur la touche d'appel de passe (T par défaut) tant qu'InstanceValue ne contient pas CalloutCooldown. Si Possession est présent, n'appuie pas. Bind : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer).", "Solange aktiv, drückt es schnell die Pass-Anforderungstaste (standardmäßig T), solange kein CalloutCooldown in InstanceValue ist. Bei Possession drückt es nicht. Bind: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen).", "Quando ativado, aperta rapidamente o botão de chamar passe (padrão T) enquanto não houver CalloutCooldown no InstanceValue. Se houver Possession, não aperta. Bind: clique no botão à direita e depois na tecla (Esc/Backspace — limpar).", "Quando è attivo, preme rapidamente il tasto di richiesta passaggio (predefinito T) finché in InstanceValue non c'è CalloutCooldown. Se hai Possession non preme. Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella)." },
		{ "Условия и лимиты", "Conditions and limits", "条件与限制", "条件と制限", "조건 및 제한", "Condiciones y límites", "Conditions et limites", "Bedingungen und Limits", "Condições e limites", "Condizioni e limiti" },
		{ "Макс. нажатий за кадр", "Max presses per frame", "每帧最大按键数", "1フレームあたりの最大押下回数", "프레임당 최대 입력 수", "Máx. pulsaciones por fotograma", "Appuis max. par frame", "Max. Klicks pro Frame", "Máx. de apertos por frame", "Pressioni max. per frame" },
		{ "Ждать, пока есть CalloutCooldown", "Wait while CalloutCooldown is present", "等待 CalloutCooldown 出现", "CalloutCooldown がある間は待つ", "CalloutCooldown이 있는 동안 대기", "Esperar mientras haya CalloutCooldown", "Attendre tant que CalloutCooldown est présent", "Warten, solange CalloutCooldown aktiv ist", "Esperar enquanto houver CalloutCooldown", "Attendi finché c'è CalloutCooldown" },
		{ "Не жать при открытом чате", "Don't press while chat is open", "聊天打开时不按", "チャット入力中は押さない", "채팅이 열려 있으면 누르지 않기", "No pulsar con el chat abierto", "Ne pas appuyer quand le chat est ouvert", "Nicht drücken bei offenem Chat", "Não apertar com o chat aberto", "Non premere con la chat aperta" },
		{ "НЕ СПАМИТЬ, ЕСЛИ У МЕНЯ ЕСТЬ", "DON'T SPAM IF I HAVE", "我有以下状态时不连点", "自分が以下を持っている時は連打しない", "내게 다음이 있으면 연타하지 않기", "NO HACER SPAM SI TENGO", "NE PAS SPAMMER SI J'AI", "NICHT SPAMMEN, WENN ICH HABE", "NÃO FAZER SPAM SE EU TIVER", "NON FARE SPAM SE HO" },
		{ "Flick Macro: ВЫКЛ", "Flick Macro: OFF", "Flick Macro：关", "Flick Macro: OFF", "Flick Macro: 꺼짐", "Flick Macro: OFF", "Flick Macro : OFF", "Flick Macro: AUS", "Flick Macro: OFF", "Flick Macro: OFF" },
		{ "Режим: %s %d–%d | камера: %s", "Mode: {1} {2}–{3} | camera: {4}", "模式：{1} {2}–{3} | 镜头：{4}", "モード: {1} {2}–{3} | カメラ: {4}", "모드: {1} {2}–{3} | 카메라: {4}", "Modo: {1} {2}–{3} | cámara: {4}", "Mode : {1} {2}–{3} | caméra : {4}", "Modus: {1} {2}–{3} | Kamera: {4}", "Modo: {1} {2}–{3} | câmera: {4}", "Modalità: {1} {2}–{3} | telecamera: {4}" },
		{ "пусто", "empty", "空", "空", "비어 있음", "vacío", "vide", "leer", "vazio", "vuoto" },
		{ "Пинг: %d мс", "Ping: {1} ms", "Ping：{1} ms", "Ping: {1} ms", "핑: {1} ms", "Ping: {1} ms", "Ping : {1} ms", "Ping: {1} ms", "Ping: {1} ms", "Ping: {1} ms" },
		{ "нет данных персонажа", "no character data", "无角色数据", "キャラクターデータなし", "캐릭터 데이터 없음", "sin datos del personaje", "pas de données du personnage", "keine Charakterdaten", "sem dados do personagem", "nessun dato del personaggio" },
		{ "заблокировано (", "blocked (", "已阻止 (", "ブロック中 (", "차단됨 (", "bloqueado (", "bloqué (", "gesperrt (", "bloqueado (", "bloccato (" },
		{ "уже заряжен выше ", "already charged above ", "已蓄力超过 ", "すでに超過: ", "이미 더 높게 충전됨: ", "ya cargado por encima de ", "déjà chargé au-delà de ", "bereits geladen über ", "já carregado acima de ", "già caricato oltre " },
		{ "выбор закрутки", "selecting curve", "选择弧线", "カーブ選択", "커브 선택", "elección de curva", "choix de l'effet", "Curve-Auswahl", "escolhendo curva", "scelta dell'effetto" },
		{ "зарядка", "charging", "蓄力", "チャージ中", "충전", "carga", "charge", "Laden", "carregando", "carica" },
		{ "отпуск: Power %.0f -> ~%.0f", "release: Power {1} -> ~{2}", "松开：Power {1} -> ~{2}", "解放: Power {1} -> 約{2}", "놓기: Power {1} -> ~{2}", "liberación: Power {1} -> ~{2}", "relâche : Power {1} -> ~{2}", "Loslassen: Power {1} -> ~{2}", "soltando: Power {1} -> ~{2}", "rilascio: Power {1} -> ~{2}" },
		{ "смотрим на мяч", "looking at ball", "看向球", "ボールを注視", "공을 바라보는 중", "mirando al balón", "regard sur le ballon", "Blick auf den Ball", "olhando para a bola", "guardo la palla" },
		{ "готово", "done", "完成", "完了", "완료", "listo", "terminé", "fertig", "pronto", "fatto" },
		{ "Бинд запуска / отмены", "Start / cancel bind", "启动 / 取消按键", "開始 / キャンセルのキー", "시작 / 취소 바인드", "Bind de inicio / cancelación", "Bind de lancement / annulation", "Start-/Abbruch-Bind", "Bind de iniciar / cancelar", "Bind di avvio / annullamento" },
		{ "Запустить / отменить сейчас", "Start / cancel now", "立即启动 / 取消", "今すぐ開始 / キャンセル", "지금 시작 / 취소", "Iniciar / cancelar ahora", "Lancer / annuler maintenant", "Jetzt starten / abbrechen", "Iniciar / cancelar agora", "Avvia / annulla ora" },
		{ "Bolo режим (только здесь)", "Bolo mode (here only)", "Bolo 模式（仅此处）", "Bolo モード (ここのみ)", "Bolo 모드 (여기서만)", "Modo Bolo (solo aquí)", "Mode Bolo (uniquement ici)", "Bolo-Modus (nur hier)", "Modo Bolo (só aqui)", "Modalità Bolo (solo qui)" },
		{ "Зажимает M1 до нужного Power (с поправкой на пинг), опционально поднимает камеру вверх, при необходимости выбирает закрутку и после удара смотрит на мяч. Повторное нажатие бинда во время работы отменяет макрос. Режим Bolo переключается только в этой панели. Если выключить «Двигать камеру», камера не трогается вообще.", "Holds M1 until the target Power (ping-adjusted), optionally raises the camera up, selects a curve if needed, and looks at the ball after the shot. Pressing the bind again while running cancels the macro. Bolo mode is switched only in this panel. If “Move camera” is turned off, the camera is not touched at all.", "按住 M1 直到所需 Power（按 Ping 修正），可选将镜头向上抬，必要时选择弧线，出脚后看向球。运行中再次按键会取消宏。Bolo 模式只能在此面板切换。若关闭“移动镜头”，则完全不会动镜头。", "M1 を目標の Power まで押し続け (ping 補正あり)、必要に応じてカメラを上に向け、必要ならカーブを選び、シュート後にボールを見ます。実行中にバインドをもう一度押すとマクロをキャンセルします。Bolo モードはこのパネルでのみ切り替えられます。「カメラを動かす」をOFFにすると、カメラには一切触れません。", "알맞은 Power까지 M1을 누르고(핑 보정 포함), 필요하면 카메라를 위로 올리고, 필요 시 커브를 고르고, 슛 후 공을 바라봅니다. 작동 중 바인드를 다시 누르면 매크로가 취소됩니다. Bolo 모드는 이 패널에서만 전환합니다. '카메라 이동'을 끄면 카메라는 전혀 건드리지 않습니다.", "Mantiene M1 hasta el Power necesario (corrigiendo por el ping), opcionalmente sube la cámara, elige la curva si hace falta y tras el tiro mira al balón. Volver a pulsar el bind durante la ejecución cancela la macro. El modo Bolo se cambia solo en este panel. Si desactivas «Mover la cámara», la cámara no se toca en absoluto.", "Maintient M1 jusqu'au Power voulu (avec correction du ping), lève éventuellement la caméra, choisit l'effet si besoin et regarde le ballon après le tir. Rappuyer sur le bind pendant l'exécution annule la macro. Le mode Bolo se change uniquement dans ce panneau. Si tu désactives « Bouger la caméra », la caméra n'est pas touchée du tout.", "Hält M1 bis zum gewünschten Power (mit Ping-Korrektur), hebt optional die Kamera an, wählt bei Bedarf die Curve und schaut nach dem Schuss auf den Ball. Erneutes Drücken des Binds während des Ablaufs bricht das Makro ab. Der Bolo-Modus wird nur in diesem Panel umgeschaltet. Schaltest du „Kamera bewegen“ aus, wird die Kamera gar nicht angerührt.", "Segura o M1 até o Power desejado (com ajuste de ping), opcionalmente levanta a câmera, se necessário escolhe a curva e depois do chute olha para a bola. Apertar o bind de novo durante a execução cancela o macro. O modo Bolo só é alternado neste painel. Se desativar «Mover câmera», a câmera não é tocada de forma alguma.", "Tiene premuto M1 fino alla Power desiderata (con correzione del ping), se serve alza la telecamera, se necessario sceglie l'effetto e dopo il tiro guarda la palla. Premere di nuovo il bind durante l'esecuzione annulla la macro. La modalità Bolo si cambia solo in questo pannello. Se disattivi «Muovi la telecamera», la telecamera non viene toccata affatto." },
		{ "Normal: от", "Normal: from", "Normal：从", "Normal: 下限", "Normal: 최소", "Normal: desde", "Normal : de", "Normal: von", "Normal: de", "Normal: da" },
		{ "Normal: до", "Normal: to", "Normal：到", "Normal: 上限", "Normal: 최대", "Normal: hasta", "Normal : à", "Normal: bis", "Normal: até", "Normal: a" },
		{ "Bolo: от", "Bolo: from", "Bolo：从", "Bolo: 下限", "Bolo: 최소", "Bolo: desde", "Bolo : de", "Bolo: von", "Bolo: de", "Bolo: da" },
		{ "Bolo: до", "Bolo: to", "Bolo：到", "Bolo: 上限", "Bolo: 최대", "Bolo: hasta", "Bolo : à", "Bolo: bis", "Bolo: até", "Bolo: a" },
		{ "Позиция в диапазоне (0 = низ, 1 = верх)", "Position in range (0 = bottom, 1 = top)", "范围内位置（0 = 低，1 = 高）", "範囲内の位置 (0 = 下、1 = 上)", "범위 내 위치 (0 = 아래, 1 = 위)", "Posición en el rango (0 = abajo, 1 = arriba)", "Position dans la plage (0 = bas, 1 = haut)", "Position im Bereich (0 = unten, 1 = oben)", "Posição no intervalo (0 = baixo, 1 = alto)", "Posizione nell'intervallo (0 = in basso, 1 = in alto)" },
		{ "Не запускать, если Power уже выше", "Don't start if Power is already above", "Power 已高于此值时不启动", "Power がこれ以上なら開始しない", "Power가 이미 이보다 높으면 시작 안 함", "No iniciar si el Power ya es mayor que", "Ne pas lancer si Power est déjà supérieur à", "Nicht starten, wenn Power schon höher ist", "Não iniciar se o Power já estiver acima de", "Non avviare se la Power è già sopra" },
		{ "Скорость набора (запасная, ед/сек)", "Charge rate (fallback, units/s)", "蓄力速度（备用，单位/s）", "チャージ速度 (予備、単位/秒)", "충전 속도 (예비, 단위/초)", "Velocidad de carga (de reserva, ud/s)", "Vitesse de montée (secours, unités/s)", "Aufladerate (Ersatz, Einh./s)", "Velocidade de carga (reserva, un/s)", "Velocità di carica (di riserva, unità/s)" },
		{ "Мин. удержание (сек)", "Min. hold (s)", "最短按住（s）", "最小保持時間 (秒)", "최소 유지 (초)", "Mantenimiento mín. (s)", "Maintien min. (s)", "Min. Haltedauer (s)", "Tempo mín. segurado (s)", "Pressione min. (s)" },
		{ "Таймаут удержания (сек)", "Hold timeout (s)", "按住超时（s）", "保持のタイムアウト (秒)", "유지 타임아웃 (초)", "Tiempo límite de mantenimiento (s)", "Timeout du maintien (s)", "Halte-Timeout (s)", "Timeout de tempo segurado (s)", "Timeout della pressione (s)" },
		{ "Двигать камеру (выкл = не трогать)", "Move camera (off = don't touch)", "移动镜头（关 = 不动）", "カメラを動かす (OFF = 触らない)", "카메라 이동 (끄면 건드리지 않음)", "Mover la cámara (desact. = no tocar)", "Bouger la caméra (OFF = ne pas toucher)", "Kamera bewegen (aus = nicht anrühren)", "Mover câmera (desl. = não tocar)", "Muovi la telecamera (off = non toccare)" },
		{ "Держать после отпускания (сек)", "Hold after release (s)", "松开后保持（s）", "離した後の保持 (秒)", "놓은 후 유지 (초)", "Mantener tras soltar (s)", "Maintenir après le relâchement (s)", "Halten nach dem Loslassen (s)", "Manter após soltar (s)", "Mantieni dopo il rilascio (s)" },
		{ "После удара камера смотрит на мяч", "Camera looks at ball after shot", "出脚后镜头看向球", "シュート後にカメラがボールを見る", "슛 후 카메라가 공을 바라봄", "Tras el tiro la cámara mira al balón", "Après le tir, la caméra regarde le ballon", "Kamera schaut nach dem Schuss auf den Ball", "Após o chute a câmera olha para a bola", "Dopo il tiro la telecamera guarda la palla" },
		{ "Сколько смотреть на мяч (сек)", "How long to look at the ball (s)", "看向球多久（s）", "ボールを見る時間 (秒)", "공을 바라보는 시간 (초)", "Cuánto mirar al balón (s)", "Durée du regard sur le ballon (s)", "Wie lange auf den Ball schauen (s)", "Quanto tempo olhar para a bola (s)", "Quanto guardare la palla (s)" },
		{ "Взгляд персонажа", "Character gaze", "角色视线", "キャラクターの視線", "캐릭터 시선", "Mirada del personaje", "Regard du personnage", "Blick des Charakters", "Olhar do personagem", "Sguardo del personaggio" },
		{ "После удара персонаж смотрит на мяч", "Character looks at ball after shot", "出脚后角色看向球", "シュート後にキャラクターがボールを見る", "슛 후 캐릭터가 공을 바라봄", "Tras el tiro el personaje mira al balón", "Après le tir, le personnage regarde le ballon", "Charakter schaut nach dem Schuss auf den Ball", "Após o chute o personagem olha para a bola", "Dopo il tiro il personaggio guarda la palla" },
		{ "Сколько секунд смотреть", "How many seconds to look", "看多少秒", "見る秒数", "바라보는 시간 (초)", "Cuántos segundos mirar", "Combien de secondes regarder", "Wie viele Sekunden schauen", "Por quantos segundos olhar", "Per quanti secondi guardare" },
		{ "Упреждение по мячу (× rtt)", "Ball lead (× rtt)", "球提前量（× rtt）", "ボールの先読み (× rtt)", "공 리드 (× rtt)", "Anticipación sobre el balón (× rtt)", "Anticipation sur le ballon (× rtt)", "Vorhalt auf den Ball (× rtt)", "Antecipação pela bola (× rtt)", "Anticipo sulla palla (× rtt)" },
		{ "Закрутка", "Curve", "弧线", "カーブ", "커브", "Curva", "Effet", "Curve", "Curva", "Effetto" },
		{ "Авто-выбор закрутки (если Curve пустой)", "Auto-select curve (if Curve is empty)", "自动选弧线（Curve 为空时）", "カーブ自動選択 (Curve が空の時)", "커브 자동 선택 (Curve가 비었을 때)", "Elección automática de curva (si Curve está vacío)", "Choix auto de l'effet (si Curve est vide)", "Auto-Curve (wenn Curve leer ist)", "Escolha automática da curva (se Curve estiver vazio)", "Scelta automatica dell'effetto (se Curve è vuoto)" },
		{ "При равенстве: вправо (выкл = влево)", "On tie: right (off = left)", "相等时：向右（关 = 向左）", "同点時: 右 (OFF = 左)", "동률일 때: 오른쪽 (끄면 왼쪽)", "En caso de empate: derecha (desact. = izquierda)", "En cas d'égalité : droite (OFF = gauche)", "Bei Gleichstand: rechts (aus = links)", "Em caso de empate: direita (desl. = esquerda)", "In caso di parità: a destra (off = a sinistra)" },
		{ "Инвертировать стороны", "Invert sides", "反转方向", "左右を反転", "방향 반전", "Invertir lados", "Inverser les côtés", "Seiten umkehren", "Inverter os lados", "Inverti i lati" },
		{ "Макс. нажатий смены", "Max switch presses", "切换最大按键数", "最大切替回数", "최대 전환 입력 수", "Máx. pulsaciones de cambio", "Appuis max. de changement", "Max. Wechsel-Drücke", "Máx. de apertos de troca", "Pressioni max. di cambio" },
		{ "Радиус учёта оппонентов", "Opponent consideration radius", "考虑对手的半径", "相手を考慮する半径", "상대 고려 반경", "Radio de detección de oponentes", "Rayon de prise en compte des adversaires", "Berücksichtigungsradius der Gegner", "Raio de consideração dos oponentes", "Raggio di valutazione degli avversari" },
		{ "Оппонент «сзади» до (студы)", "Opponent “behind” up to (studs)", "对手“身后”距离（格）", "相手が「背後」にいる距離まで (スタッド)", "상대가 '뒤'에 있는 거리 (스터드)", "Oponente «por detrás» hasta (studs)", "Adversaire « derrière » jusqu'à (studs)", "Gegner „hinten“ bis (Studs)", "Oponente «atrás» até (studs)", "Avversario «dietro» fino a (studs)" },
		{ "Отпускать раньше на (сек)", "Release earlier by (s)", "提前松开（s）", "早めに離す (秒)", "더 일찍 놓기 (초)", "Soltar antes en (s)", "Relâcher plus tôt de (s)", "Früher loslassen um (s)", "Soltar mais cedo em (s)", "Rilascia prima di (s)" },
		{ "НЕ ЗАПУСКАТЬ, ЕСЛИ У МЕНЯ ЕСТЬ", "DON'T START IF I HAVE", "我有以下状态时不启动", "自分が以下を持っている時は開始しない", "내게 다음이 있으면 시작하지 않기", "NO INICIAR SI TENGO", "NE PAS LANCER SI J'AI", "NICHT STARTEN, WENN ICH HABE", "NÃO INICIAR SE EU TIVER", "NON AVVIARE SE HO" },
		{ "готов", "ready", "就绪", "準備完了", "준비됨", "listo", "prêt", "bereit", "pronto", "pronto" },
		{ "Head-Tap: ВЫКЛ", "Head-Tap: OFF", "Head-Tap：关", "Head-Tap: OFF", "Head-Tap: 꺼짐", "Head-Tap: OFF", "Head-Tap : OFF", "Head-Tap: AUS", "Head-Tap: OFF", "Head-Tap: OFF" },
		{ "Power1: %d | Power2: %d | прыжок +%.2fс", "Power1: {1} | Power2: {2} | jump +{3}s", "Power1：{1} | Power2：{2} | 跳跃 +{3} s", "Power1: {1} | Power2: {2} | ジャンプ +{3}秒", "Power1: {1} | Power2: {2} | 점프 +{3}초", "Power1: {1} | Power2: {2} | salto +{3}s", "Power1 : {1} | Power2 : {2} | saut +{3} s", "Power1: {1} | Power2: {2} | Sprung +{3} s", "Power1: {1} | Power2: {2} | pulo +{3} s", "Power1: {1} | Power2: {2} | salto +{3}s" },
		{ "не трогаем", "untouched", "不动", "触らない", "건드리지 않음", "sin tocar", "inchangée", "unberührt", "sem mexer", "non toccata" },
		{ "двигаем", "moving", "移动", "動かす", "이동 중", "moviendo", "déplacée", "bewegt", "movendo", "in movimento" },
		{ "Пинг: %d мс | камера: %s", "Ping: {1} ms | camera: {2}", "Ping：{1} ms | 镜头：{2}", "Ping: {1} ms | カメラ: {2}", "핑: {1} ms | 카메라: {2}", "Ping: {1} ms | cámara: {2}", "Ping : {1} ms | caméra : {2}", "Ping: {1} ms | Kamera: {2}", "Ping: {1} ms | câmera: {2}", "Ping: {1} ms | telecamera: {2}" },
		{ "сброс закрутки", "curve reset", "重置弧线", "カーブをリセット", "커브 초기화", "reinicio de la curva", "réinitialisation de l'effet", "Curve-Reset", "redefinindo curva", "azzeramento dell'effetto" },
		{ "зарядка до ", "charging to ", "蓄力至 ", "チャージ → ", "충전 목표: ", "carga hasta ", "charge jusqu'à ", "Laden bis ", "carregando até ", "carica fino a " },
		{ "Power не дошёл до ", "Power did not reach ", "Power 未达到 ", "Power が未達: ", "Power 미달, 목표: ", "Power no llegó a ", "Power n'a pas atteint ", "Power hat nicht erreicht: ", "Power não chegou a ", "Power non ha raggiunto " },
		{ "отпускание", "release", "松开", "解放", "카메라 위로, 놓기", "liberación", "relâche", "Loslassen", "soltando", "rilascio" },
		{ "камера вверх, отпускание", "camera up, release", "镜头向上，松开", "カメラを上へ、解放", "카메라 위로, 놓기", "cámara arriba, liberación", "caméra en haut, relâche", "Kamera hoch, Loslassen", "câmera para cima, soltando", "telecamera in alto, rilascio" },
		{ "ждём Kick", "waiting for Kick", "等待 Kick", "Kick 待ち", "Kick 대기", "esperando Kick", "attente de Kick", "warte auf Kick", "aguardando Kick", "attendo Kick" },
		{ "Kick не появился, второй удар отменён", "Kick did not appear, second shot canceled", "Kick 未出现，第二脚已取消", "Kick が出現せず、2発目をキャンセル", "Kick이 나타나지 않아 두 번째 슛 취소됨", "Kick no apareció, segundo tiro cancelado", "Kick n'est pas apparu, deuxième tir annulé", "Kick nicht erschienen, zweiter Schuss abgebrochen", "Kick não apareceu, segundo chute cancelado", "Kick non è apparso, secondo tiro annullato" },
		{ "Kick есть, ждём исчезновения", "Kick present, waiting for it to disappear", "Kick 存在，等待其消失", "Kick あり、消えるのを待機", "Kick 있음, 사라질 때까지 대기", "Kick presente, esperando a que desaparezca", "Kick présent, attente de sa disparition", "Kick vorhanden, warte auf Verschwinden", "Kick presente, aguardando desaparecer", "Kick presente, attendo che sparisca" },
		{ "Kick не исчез, второй удар отменён", "Kick did not disappear, second shot canceled", "Kick 未消失，第二脚已取消", "Kick が消えず、2発目をキャンセル", "Kick이 사라지지 않아 두 번째 슛 취소됨", "Kick no desapareció, segundo tiro cancelado", "Kick n'a pas disparu, deuxième tir annulé", "Kick nicht verschwunden, zweiter Schuss abgebrochen", "Kick não desapareceu, segundo chute cancelado", "Kick non è sparito, secondo tiro annullato" },
		{ "подгон под мяч", "syncing to ball", "对准球", "ボールに合わせて調整", "공에 맞춰 조정", "ajuste al balón", "ajustement au ballon", "Anpassung an den Ball", "ajustando à bola", "sincronizzazione con la palla" },
		{ "второй удар", "second shot", "第二脚", "2発目", "두 번째 슛", "segundo tiro", "deuxième tir", "zweiter Schuss", "segundo chute", "secondo tiro" },
		{ "ошибка (см. консоль)", "error (see console)", "错误（见控制台）", "エラー (コンソール参照)", "오류 (콘솔 확인)", "error (ver consola)", "erreur (voir la console)", "Fehler (siehe Konsole)", "erro (veja o console)", "errore (vedi console)" },
		{ "отменено", "canceled", "已取消", "キャンセル", "취소됨", "cancelado", "annulé", "abgebrochen", "cancelado", "annullato" },
		{ "Разрешить макрос", "Allow macro", "允许宏", "マクロを許可", "매크로 허용", "Permitir macro", "Autoriser la macro", "Makro erlauben", "Permitir macro", "Consenti la macro" },
		{ "Первый удар: зажим M1 до Power (по умолчанию 100), мяч летит вверх, макрос идёт к точке падения. Второй удар: когда исчезает Kick, через «Прыжок после Kick» прыгает и бьёт (M1 отпускается в момент прыжка или в верхней точке). Повторное нажатие бинда отменяет макрос. Если выключить «Двигать камеру», камера не трогается.", "First shot: hold M1 up to Power (default 100), the ball flies up, the macro walks to the landing point. Second shot: when Kick disappears, after “Jump after Kick” it jumps and shoots (M1 is released at the moment of the jump or at the apex). Pressing the bind again cancels the macro. If “Move camera” is turned off, the camera is not touched.", "第一脚：按住 M1 到 Power（默认 100），球飞向空中，宏走向落点。第二脚：Kick 消失后，经过“Kick 后跳跃”延迟起跳并出脚（M1 在起跳瞬间或最高点松开）。再次按键会取消宏。若关闭“移动镜头”，则不会动镜头。", "1発目: M1 を Power (デフォルト100) まで押し続け、ボールが上に飛び、マクロが落下地点へ向かいます。2発目: Kick が消えると、「Kick後のジャンプ」の後でジャンプして打ちます (M1 はジャンプ時または最高点で離します)。バインドをもう一度押すとマクロをキャンセルします。「カメラを動かす」をOFFにすると、カメラには触れません。", "첫 번째 슛: M1을 Power까지 누르고(기본값 100) 공이 위로 뜨면 매크로가 낙하 지점으로 이동합니다. 두 번째 슛: Kick이 사라지면 'Kick 후 점프' 시간이 지난 뒤 점프해서 칩니다(M1은 점프 순간이나 정점에서 놓음). 바인드를 다시 누르면 매크로가 취소됩니다. '카메라 이동'을 끄면 카메라는 건드리지 않습니다.", "Primer tiro: se mantiene M1 hasta el Power (por defecto 100), el balón sube y la macro va al punto de caída. Segundo tiro: cuando desaparece Kick, tras «Salto tras Kick» salta y golpea (M1 se suelta en el momento del salto o en el punto más alto). Volver a pulsar el bind cancela la macro. Si desactivas «Mover la cámara», la cámara no se toca.", "Premier tir : M1 maintenu jusqu'à Power (100 par défaut), le ballon monte, la macro va vers le point de chute. Deuxième tir : quand Kick disparaît, après « Saut après Kick », elle saute et frappe (M1 relâché au moment du saut ou au sommet). Rappuyer sur le bind annule la macro. Si tu désactives « Bouger la caméra », la caméra n'est pas touchée.", "Erster Schuss: M1 bis Power (standardmäßig 100) halten, der Ball fliegt nach oben, das Makro läuft zum Landepunkt. Zweiter Schuss: Wenn Kick verschwindet, springt es nach „Sprung nach Kick“ und schießt (M1 wird im Moment des Sprungs oder am höchsten Punkt losgelassen). Erneutes Drücken des Binds bricht das Makro ab. Schaltest du „Kamera bewegen“ aus, wird die Kamera nicht angerührt.", "Primeiro chute: segura o M1 até o Power (padrão 100), a bola sobe e o macro vai até o ponto de queda. Segundo chute: quando o Kick desaparece, após «Pulo após Kick» pula e chuta (o M1 é solto no momento do pulo ou no ponto mais alto). Apertar o bind de novo cancela o macro. Se desativar «Mover câmera», a câmera não é tocada.", "Primo tiro: tiene premuto M1 fino alla Power (predefinita 100), la palla sale e la macro va verso il punto di caduta. Secondo tiro: quando Kick sparisce, dopo «Salto dopo Kick» salta e colpisce (M1 viene rilasciato al momento del salto o nel punto più alto). Premere di nuovo il bind annulla la macro. Se disattivi «Muovi la telecamera», la telecamera non viene toccata." },
		{ "Сила (Power)", "Power", "力度（Power）", "強さ (Power)", "파워 (Power)", "Fuerza (Power)", "Puissance (Power)", "Stärke (Power)", "Força (Power)", "Potenza (Power)" },
		{ "Power первого удара", "First shot Power", "第一脚 Power", "1発目の Power", "첫 번째 슛 Power", "Power del primer tiro", "Power du premier tir", "Power des ersten Schusses", "Power do primeiro chute", "Power del primo tiro" },
		{ "Power второго удара", "Second shot Power", "第二脚 Power", "2発目の Power", "두 번째 슛 Power", "Power del segundo tiro", "Power du deuxième tir", "Power des zweiten Schusses", "Power do segundo chute", "Power del secondo tiro" },
		{ "Макс. ожидание Power на втором (сек)", "Max Power wait on second (s)", "第二脚 Power 最大等待（s）", "2発目の Power 最大待機 (秒)", "두 번째 슛 Power 최대 대기 (초)", "Espera máx. de Power en el segundo (s)", "Attente max. de Power au deuxième (s)", "Max. Power-Wartezeit beim zweiten (s)", "Espera máx. do Power no segundo (s)", "Attesa max. della Power sul secondo (s)" },
		{ "Запасное время зарядки (сек)", "Fallback charge time (s)", "备用蓄力时间（s）", "予備のチャージ時間 (秒)", "예비 충전 시간 (초)", "Tiempo de carga de reserva (s)", "Temps de charge de secours (s)", "Ersatz-Ladezeit (s)", "Tempo de carga reserva (s)", "Tempo di carica di riserva (s)" },
		{ "Прыжок и второй удар (тайминги)", "Jump and second shot (timings)", "跳跃与第二脚（时序）", "ジャンプと2発目 (タイミング)", "점프와 두 번째 슛 (타이밍)", "Salto y segundo tiro (tiempos)", "Saut et deuxième tir (timings)", "Sprung und zweiter Schuss (Timings)", "Pulo e segundo chute (tempos)", "Salto e secondo tiro (tempistiche)" },
		{ "Прыжок после исчезновения Kick (сек)", "Jump after Kick disappears (s)", "Kick 消失后跳跃（s）", "Kick 消失後のジャンプ (秒)", "Kick 사라진 후 점프 (초)", "Salto tras desaparecer Kick (s)", "Saut après la disparition de Kick (s)", "Sprung nach Verschwinden von Kick (s)", "Pulo após o desaparecimento do Kick (s)", "Salto dopo la scomparsa di Kick (s)" },
		{ "Начать M1 раньше на (сек)", "Start M1 earlier by (s)", "提前开始 M1（s）", "M1 開始を早める (秒)", "M1을 더 일찍 시작 (초)", "Empezar M1 antes en (s)", "Commencer M1 plus tôt de (s)", "M1 früher starten um (s)", "Começar o M1 mais cedo em (s)", "Inizia M1 prima di (s)" },
		{ "Удар в момент прыжка (выкл = в верхней точке)", "Shoot at the moment of the jump (off = at the apex)", "起跳瞬间出脚（关 = 最高点）", "ジャンプ時にシュート (OFF = 最高点)", "점프 순간에 슛 (끄면 정점에서)", "Tiro en el momento del salto (desact. = en el punto más alto)", "Tir au moment du saut (OFF = au sommet)", "Schuss im Moment des Sprungs (aus = am höchsten Punkt)", "Chute no momento do pulo (desl. = no ponto mais alto)", "Tiro al momento del salto (off = nel punto più alto)" },
		{ "Сдвиг удара от прыжка (сек)", "Shot offset from jump (s)", "出脚相对起跳偏移（s）", "ジャンプからのシュートのずれ (秒)", "점프 대비 슛 오프셋 (초)", "Desfase del tiro respecto al salto (s)", "Décalage du tir par rapport au saut (s)", "Schussversatz zum Sprung (s)", "Deslocamento do chute em relação ao pulo (s)", "Scostamento del tiro dal salto (s)" },
		{ "Поправка момента отпускания (сек, + позже)", "Release timing offset (s, + later)", "松开时机修正（s，+ 更晚）", "解放タイミングの補正 (秒、+ で遅く)", "놓는 시점 보정 (초, + 더 늦게)", "Corrección del momento de soltar (s, + más tarde)", "Correction du moment de relâche (s, + plus tard)", "Korrektur des Loslass-Moments (s, + später)", "Ajuste do momento de soltar (s, + mais tarde)", "Correzione del momento di rilascio (s, + dopo)" },
		{ "Высота прыжка (студы)", "Jump height (studs)", "跳跃高度（格）", "ジャンプの高さ (スタッド)", "점프 높이 (스터드)", "Altura del salto (studs)", "Hauteur du saut (studs)", "Sprunghöhe (Studs)", "Altura do pulo (studs)", "Altezza del salto (studs)" },
		{ "Время до верха прыжка (0 = авто)", "Time to jump apex (0 = auto)", "到跳跃最高点的时间（0 = 自动）", "ジャンプ頂点までの時間 (0 = 自動)", "점프 정점까지 시간 (0 = 자동)", "Tiempo hasta el punto más alto del salto (0 = auto)", "Temps jusqu'au sommet du saut (0 = auto)", "Zeit bis zum Sprunghöhepunkt (0 = auto)", "Tempo até o topo do pulo (0 = auto)", "Tempo fino al culmine del salto (0 = auto)" },
		{ "Лаг от пробела до отрыва (сек)", "Lag from Space to takeoff (s)", "从空格到离地的延迟（s）", "スペースから離陸までのラグ (秒)", "Space부터 이륙까지 지연 (초)", "Lag de Space hasta el despegue (s)", "Lag entre Space et le décollage (s)", "Lag von Space bis zum Abheben (s)", "Lag do Space até sair do chão (s)", "Lag dalla barra spaziatrice allo stacco (s)" },
		{ "Высота удара относительно центра", "Shot height relative to center", "出脚高度（相对中心）", "中心に対するシュートの高さ", "중심 대비 슛 높이", "Altura del golpe respecto al centro", "Hauteur du tir par rapport au centre", "Schusshöhe relativ zur Mitte", "Altura do chute em relação ao centro", "Altezza del tiro rispetto al centro" },
		{ "Подгонять верх прыжка под мяч", "Sync jump apex to the ball", "让跳跃最高点对准球", "ジャンプの頂点をボールに合わせる", "점프 정점을 공에 맞추기", "Ajustar el punto más alto del salto al balón", "Ajuster le sommet du saut au ballon", "Sprunghöhepunkt an den Ball anpassen", "Ajustar o topo do pulo à bola", "Adatta il culmine del salto alla palla" },
		{ "Макс. ожидание подгона (сек)", "Max sync wait (s)", "对准最大等待（s）", "合わせ込みの最大待機 (秒)", "맞추기 최대 대기 (초)", "Espera máx. del ajuste (s)", "Attente max. de l'ajustement (s)", "Max. Wartezeit der Anpassung (s)", "Espera máx. do ajuste (s)", "Attesa max. della sincronizzazione (s)" },
		{ "Ждать появления Kick (сек)", "Wait for Kick to appear (s)", "等待 Kick 出现（s）", "Kick の出現待ち (秒)", "Kick 등장 대기 (초)", "Esperar a que aparezca Kick (s)", "Attendre l'apparition de Kick (s)", "Auf Erscheinen von Kick warten (s)", "Esperar o Kick aparecer (s)", "Attendi la comparsa di Kick (s)" },
		{ "Ждать исчезновения Kick (сек)", "Wait for Kick to disappear (s)", "等待 Kick 消失（s）", "Kick の消失待ち (秒)", "Kick 소멸 대기 (초)", "Esperar a que desaparezca Kick (s)", "Attendre la disparition de Kick (s)", "Auf Verschwinden von Kick warten (s)", "Esperar o Kick desaparecer (s)", "Attendi la scomparsa di Kick (s)" },
		{ "Камера", "Camera", "镜头", "カメラ", "카메라", "Cámara", "Caméra", "Kamera", "Câmera", "Telecamera" },
		{ "Камера вверху за N сек до отпускания", "Camera up N s before release", "松开前 N 秒镜头到顶", "離す何秒前にカメラを上へ", "놓기 N초 전에 카메라 위로", "Cámara arriba N s antes de soltar", "Caméra en haut N s avant le relâchement", "Kamera oben N s vor dem Loslassen", "Câmera no alto N s antes de soltar", "Telecamera in alto N s prima del rilascio" },
		{ "Держать вверху после отпускания (сек)", "Hold up after release (s)", "松开后保持在上方（s）", "離した後も上を保持 (秒)", "놓은 후 위쪽 유지 (초)", "Mantener arriba tras soltar (s)", "Maintenir en haut après le relâchement (s)", "Oben halten nach dem Loslassen (s)", "Manter no alto após soltar (s)", "Mantieni in alto dopo il rilascio (s)" },
		{ "Мяч и ходьба", "Ball and walking", "球与行走", "ボールと移動", "공과 이동", "Balón y caminata", "Ballon et marche", "Ball und Laufen", "Bola e caminhada", "Palla e camminata" },
		{ "Идти к точке падения мяча", "Walk to the ball's landing point", "走向球的落点", "ボールの落下地点へ向かう", "공 낙하 지점으로 이동", "Ir al punto de caída del balón", "Aller au point de chute du ballon", "Zum Balllandepunkt laufen", "Ir até o ponto de queda da bola", "Vai verso il punto di caduta della palla" },
		{ "Показывать маркер падения", "Show landing marker", "显示落点标记", "落下マーカーを表示", "낙하 마커 표시", "Mostrar marcador de caída", "Afficher le marqueur de chute", "Landemarkierung anzeigen", "Mostrar marcador de queda", "Mostra il marcatore di caduta" },
		{ "Скорость вверх = «мяч ударен»", "Upward speed = “ball kicked”", "向上速度 = “球已被踢”", "上向き速度 = 「ボールが蹴られた」", "위쪽 속도 = '공을 참'", "Velocidad vertical = «balón golpeado»", "Vitesse vers le haut = « ballon tiré »", "Aufwärtsgeschwindigkeit = „Ball geschossen“", "Velocidade para cima = «bola chutada»", "Velocità verso l'alto = «palla colpita»" },
		{ "Радиус прибытия (студы)", "Arrival radius (studs)", "到达半径（格）", "到着半径 (スタッド)", "도착 반경 (스터드)", "Radio de llegada (studs)", "Rayon d'arrivée (studs)", "Ankunftsradius (Studs)", "Raio de chegada (studs)", "Raggio di arrivo (studs)" },
		{ "Макс. дистанция ходьбы (студы)", "Max walking distance (studs)", "最大行走距离（格）", "最大移動距離 (スタッド)", "최대 이동 거리 (스터드)", "Distancia máx. de caminata (studs)", "Distance de marche max. (studs)", "Max. Laufdistanz (Studs)", "Distância máx. de caminhada (studs)", "Distanza max. di camminata (studs)" },
		{ "Сбрасывать закрутку (жать R до пустого)", "Reset curve (press R until empty)", "重置弧线（按 R 直到为空）", "カーブをリセット (空になるまで R を押す)", "커브 초기화 (비어질 때까지 R 누르기)", "Reiniciar la curva (pulsar R hasta vaciar)", "Réinitialiser l'effet (appuyer sur R jusqu'à vide)", "Curve zurücksetzen (R bis leer drücken)", "Redefinir a curva (apertar R até esvaziar)", "Azzera l'effetto (premi R fino a vuoto)" },
		{ "Макс. нажатий", "Max presses", "最大按键数", "最大押下回数", "최대 입력 수", "Máx. pulsaciones", "Appuis max.", "Max. Drücke", "Máx. de apertos", "Pressioni max." },
		{ "Ожидание обновления Curve (сек)", "Curve update wait (s)", "等待 Curve 更新（s）", "Curve 更新の待機 (秒)", "Curve 갱신 대기 (초)", "Espera de actualización de Curve (s)", "Attente de la mise à jour de Curve (s)", "Wartezeit auf Curve-Update (s)", "Espera da atualização do Curve (s)", "Attesa dell'aggiornamento di Curve (s)" },
		{ "Кнопка закрутки в игре", "In-game curve key", "游戏内弧线按键", "ゲーム内のカーブボタン", "게임 내 커브 버튼", "Botón de curva en el juego", "Touche d'effet en jeu", "Curve-Taste im Spiel", "Botão de curva no jogo", "Tasto dell'effetto nel gioco" },
		{ "Поправка к rtt (сек)", "rtt offset (s)", "rtt 修正（s）", "rtt の補正 (秒)", "rtt 보정 (초)", "Corrección del rtt (s)", "Correction du rtt (s)", "Korrektur zu rtt (s)", "Ajuste do rtt (s)", "Correzione dell'rtt (s)" },
		{ "Auto Dive: ВЫКЛ", "Auto Dive: OFF", "Auto Dive：关", "Auto Dive: OFF", "Auto Dive: 꺼짐", "Auto Dive: OFF", "Auto Dive : OFF", "Auto Dive: AUS", "Auto Dive: OFF", "Auto Dive: OFF" },
		{ "Auto Dive: ВКЛ", "Auto Dive: ON", "Auto Dive：开", "Auto Dive: ON", "Auto Dive: 켜짐", "Auto Dive: ON", "Auto Dive : ON", "Auto Dive: AN", "Auto Dive: ON", "Auto Dive: ON" },
		{ "Пинг %d мс | упреждение %d мс", "Ping {1} ms | lead {2} ms", "Ping {1} ms | 提前量 {2} ms", "Ping {1} ms | 先読み {2} ms", "핑 {1} ms | 리드 {2} ms", "Ping {1} ms | anticipación {2} ms", "Ping {1} ms | anticipation {2} ms", "Ping {1} ms | Vorhalt {2} ms", "Ping {1} ms | antecipação {2} ms", "Ping {1} ms | anticipo {2} ms" },
		{ "Дайвов: %d | последний: %s", "Dives: {1} | last: {2}", "扑救：{1} | 最近：{2}", "ダイブ: {1} | 直前: {2}", "다이브: {1} | 마지막: {2}", "Dives: {1} | último: {2}", "Plongeons : {1} | dernier : {2}", "Dives: {1} | zuletzt: {2}", "Mergulhos: {1} | último: {2}", "Tuffi: {1} | ultimo: {2}" },
		{ "персонаж", "character", "角色", "キャラクター", "캐릭터", "personaje", "personnage", "Charakter", "personagem", "personaggio" },
		{ "Цель: %s | до мяча: %s", "Target: {1} | to ball: {2}", "目标：{1} | 到球：{2}", "ターゲット: {1} | ボールまで: {2}", "목표: {1} | 공까지: {2}", "Objetivo: {1} | hasta el balón: {2}", "Cible : {1} | jusqu'au ballon : {2}", "Ziel: {1} | bis zum Ball: {2}", "Alvo: {1} | até a bola: {2}", "Bersaglio: {1} | alla palla: {2}" },
		{ "Дайв!", "Dive!", "扑救！", "ダイブ!", "다이브!", "¡Dive!", "Plongeon !", "Dive!", "Mergulho!", "Tuffo!" },
		{ "Ныряет за быстрым мячом (Football), летящим на призрака LagGhost (workspace.lagghost), с упреждением по пингу. Высокие мячи берёт с прыжком. Если призрака нет, может брать реального персонажа. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить). Скорость реакции настраивается в «Реакция и тайминги» и «Пинг».", "Dives for a fast ball (Football) flying at the LagGhost ghost (workspace.lagghost), with ping-based lead. Takes high balls with a jump. If there is no ghost, it can target the real character. Bind: click the button on the right, then press a key (Esc/Backspace — clear). Reaction speed is configured in “Reaction and timings” and “Ping”.", "扑向飞向幽灵 LagGhost（workspace.lagghost）的快球（Football），并按 Ping 提前。高球会带跳跃去接。没有幽灵时可选择真实角色。按键绑定：点击右侧按钮后按键（Esc/Backspace — 清除）。反应速度可在“反应与时序”和“Ping”中调整。", "ゴースト LagGhost (workspace.lagghost) に向かって飛ぶ速いボール (Football) に、pingの先読み付きでダイブします。高いボールはジャンプで取ります。ゴーストがない場合は実際のキャラクターを対象にできます。キーバインド: 右のボタンを押してからキーを押します (Esc/Backspace でクリア)。反応速度は「リアクションとタイミング」と「Ping」で調整します。", "LagGhost 고스트(workspace.lagghost)로 날아오는 빠른 공(Football)에 핑 리드로 다이브합니다. 높은 공은 점프로 잡습니다. 고스트가 없으면 실제 캐릭터를 대상으로 삼을 수 있습니다. 바인드: 오른쪽 버튼을 누른 뒤 키를 누르세요(Esc/Backspace — 해제). 반응 속도는 '반응 및 타이밍'과 '핑'에서 설정합니다.", "Se lanza a por un balón rápido (Football) que va hacia el fantasma LagGhost (workspace.lagghost), con anticipación según el ping. Los balones altos los toma con salto. Si no hay fantasma, puede tomar al personaje real. Bind: pulsa el botón de la derecha y luego una tecla (Esc/Backspace — borrar). La velocidad de reacción se ajusta en «Reacción y tiempos» y «Ping».", "Plonge sur un ballon rapide (Football) qui file vers le fantôme LagGhost (workspace.lagghost), avec anticipation du ping. Prend les ballons hauts avec un saut. Sans fantôme, peut viser le vrai personnage. Bind : clique sur le bouton à droite, puis sur une touche (Esc/Backspace — effacer). La vitesse de réaction se règle dans « Réaction et timings » et « Ping ».", "Taucht nach einem schnellen Ball (Football), der auf den Ghost LagGhost (workspace.lagghost) zufliegt, mit Ping-Vorhalt. Hohe Bälle holt es mit Sprung. Ist kein Ghost da, kann es den echten Charakter nehmen. Bind: auf die Schaltfläche rechts klicken, dann Taste drücken (Esc/Backspace – löschen). Die Reaktionsgeschwindigkeit stellst du unter „Reaktion und Timings“ und „Ping“ ein.", "Mergulha na bola rápida (Football) que vai em direção ao fantasma LagGhost (workspace.lagghost), com antecipação pelo ping. Pega bolas altas com pulo. Se não houver fantasma, pode usar o personagem real. Bind: clique no botão à direita e depois na tecla (Esc/Backspace — limpar). A velocidade de reação é ajustada em «Reação e tempos» e «Ping».", "Si tuffa sulla palla veloce (Football) diretta verso il fantasma LagGhost (workspace.lagghost), con anticipo in base al ping. Le palle alte le prende con un salto. Se non c'è il fantasma, può puntare il personaggio reale. Bind: clicca il pulsante a destra, poi premi un tasto (Esc/Backspace — cancella). La velocità di reazione si regola in «Reazione e tempistiche» e «Ping»." },
		{ "Клавиши в игре", "In-game keys", "游戏内按键", "ゲーム内のキー", "게임 내 키", "Teclas en el juego", "Touches en jeu", "Tasten im Spiel", "Teclas no jogo", "Tasti nel gioco" },
		{ "Дайв", "Dive", "扑救", "ダイブ", "다이브", "Dive", "Plongeon", "Dive", "Mergulho", "Tuffo" },
		{ "Влево", "Left", "向左", "左", "왼쪽", "Izquierda", "Gauche", "Links", "Esquerda", "Sinistra" },
		{ "Вправо", "Right", "向右", "右", "오른쪽", "Derecha", "Droite", "Rechts", "Direita", "Destra" },
		{ "Прыжок", "Jump", "跳跃", "ジャンプ", "점프", "Salto", "Saut", "Sprung", "Pulo", "Salto" },
		{ "Реакция и тайминги", "Reaction and timings", "反应与时序", "リアクションとタイミング", "반응 및 타이밍", "Reacción y tiempos", "Réaction et timings", "Reaktion und Timings", "Reação e tempos", "Reazione e tempistiche" },
		{ "Мин. время до мяча (сек)", "Min. time to ball (s)", "到球最短时间（s）", "ボールまでの最小時間 (秒)", "공까지 최소 시간 (초)", "Tiempo mín. hasta el balón (s)", "Temps min. avant le ballon (s)", "Min. Zeit bis zum Ball (s)", "Tempo mín. até a bola (s)", "Tempo min. alla palla (s)" },
		{ "Макс. время до мяча (сек)", "Max. time to ball (s)", "到球最长时间（s）", "ボールまでの最大時間 (秒)", "공까지 최대 시간 (초)", "Tiempo máx. hasta el balón (s)", "Temps max. avant le ballon (s)", "Max. Zeit bis zum Ball (s)", "Tempo máx. até a bola (s)", "Tempo max. alla palla (s)" },
		{ "Пауза между дайвами (сек)", "Pause between dives (s)", "扑救间隔（s）", "ダイブ間の待機 (秒)", "다이브 간 대기 (초)", "Pausa entre dives (s)", "Pause entre les plongeons (s)", "Pause zwischen Dives (s)", "Pausa entre mergulhos (s)", "Pausa tra i tuffi (s)" },
		{ "Боковая клавиша заранее (сек)", "Side key early (s)", "侧向键提前（s）", "横キーの先行入力 (秒)", "방향 키 선입력 (초)", "Tecla lateral con antelación (s)", "Touche latérale en avance (s)", "Seitentaste vorab (s)", "Tecla lateral antecipada (s)", "Tasto laterale in anticipo (s)" },
		{ "Пауза дайв → прыжок (сек)", "Pause dive → jump (s)", "扑救 → 跳跃间隔（s）", "ダイブ → ジャンプの間隔 (秒)", "다이브 → 점프 간격 (초)", "Pausa dive → salto (s)", "Pause plongeon → saut (s)", "Pause Dive → Sprung (s)", "Pausa mergulho → pulo (s)", "Pausa tuffo → salto (s)" },
		{ "Удержание дайва (сек)", "Dive hold time (s)", "扑救按住时间（s）", "ダイブの押下時間 (秒)", "다이브 유지 시간 (초)", "Duración del dive (s)", "Durée d'appui du plongeon (s)", "Dive-Haltedauer (s)", "Tempo de mergulho pressionado (s)", "Pressione del tuffo (s)" },
		{ "Пинг", "Ping", "Ping", "Ping", "핑", "Ping", "Ping", "Ping", "Ping", "Ping" },
		{ "Реальный пинг", "Real ping", "真实 Ping", "実際のping", "실제 핑", "Ping real", "Ping réel", "Echter Ping", "Ping real", "Ping reale" },
		{ "Сглаживание (1 = нет)", "Smoothing (1 = none)", "平滑（1 = 无）", "平滑化 (1 = なし)", "스무딩 (1 = 없음)", "Suavizado (1 = ninguno)", "Lissage (1 = aucun)", "Glättung (1 = keine)", "Suavização (1 = nenhuma)", "Smussatura (1 = nessuna)" },
		{ "Детекция мяча", "Ball detection", "球检测", "ボール検出", "공 감지", "Detección del balón", "Détection du ballon", "Ballerkennung", "Detecção da bola", "Rilevamento della palla" },
		{ "Радиус поиска (студы)", "Search radius (studs)", "搜索半径（格）", "検索半径 (スタッド)", "탐색 반경 (스터드)", "Radio de búsqueda (studs)", "Rayon de recherche (studs)", "Suchradius (Studs)", "Raio de busca (studs)", "Raggio di ricerca (studs)" },
		{ "Мин. скорость мяча (студ/с)", "Min. ball speed (studs/s)", "球最小速度（格/s）", "ボールの最小速度 (スタッド/秒)", "공 최소 속도 (스터드/s)", "Velocidad mín. del balón (studs/s)", "Vitesse min. du ballon (studs/s)", "Min. Ballgeschwindigkeit (Studs/s)", "Vel. mín. da bola (studs/s)", "Velocità min. della palla (studs/s)" },
		{ "Направление на меня (dot)", "Direction toward me (dot)", "朝向我的方向（dot）", "自分への向き (dot)", "나를 향하는 방향 (dot)", "Dirección hacia mí (dot)", "Direction vers moi (dot)", "Richtung auf mich (dot)", "Direção para mim (dot)", "Direzione verso di me (dot)" },
		{ "Мин. скорость вдоль взгляда", "Min. speed along view", "沿视线方向最小速度", "視線方向の最小速度", "시선 방향 최소 속도", "Velocidad mín. a lo largo de la mirada", "Vitesse min. dans l'axe du regard", "Min. Geschwindigkeit in Blickrichtung", "Vel. mín. ao longo do olhar", "Velocità min. lungo lo sguardo" },
		{ "Макс. промах траектории (студы)", "Max trajectory miss (studs)", "轨迹最大偏差（格）", "軌道の最大ずれ (スタッド)", "궤적 최대 빗나감 (스터드)", "Fallo máx. de trayectoria (studs)", "Écart max. de trajectoire (studs)", "Max. Bahnabweichung (Studs)", "Erro máx. da trajetória (studs)", "Errore max. della traiettoria (studs)" },
		{ "Высота «высокого» мяча", "“High” ball height", "“高”球高度", "「高い」ボールの高さ", "'높은' 공의 높이", "Altura del balón «alto»", "Hauteur d'un ballon « haut »", "Höhe eines „hohen“ Balls", "Altura da bola «alta»", "Altezza della palla «alta»" },
		{ "Шагов симуляции", "Simulation steps", "模拟步数", "シミュレーションのステップ数", "시뮬레이션 단계 수", "Pasos de simulación", "Nombre de pas de simulation", "Simulationsschritte", "Passos da simulação", "Passi di simulazione" },
		{ "Шаг симуляции (сек)", "Simulation step (s)", "模拟步长（s）", "シミュレーションの刻み (秒)", "시뮬레이션 간격 (초)", "Paso de simulación (s)", "Pas de simulation (s)", "Simulationsschritt (s)", "Passo da simulação (s)", "Passo di simulazione (s)" },
		{ "Прыжок и поворот", "Jump and turn", "跳跃与转向", "ジャンプと回転", "점프와 회전", "Salto y giro", "Saut et rotation", "Sprung und Drehung", "Pulo e rotação", "Salto e rotazione" },
		{ "Прыгать за высокими мячами", "Jump for high balls", "跳起接高球", "高いボールにジャンプする", "높은 공은 점프로 잡기", "Saltar a por balones altos", "Sauter pour les ballons hauts", "Nach hohen Bällen springen", "Pular para bolas altas", "Salta per le palle alte" },
		{ "Держать поворот по камере во время дайва", "Keep camera rotation during dive", "扑救时按镜头保持转向", "ダイブ中はカメラ基準の向きを保持", "다이브 중 카메라 기준 회전 유지", "Mantener el giro según la cámara durante el dive", "Garder la rotation selon la caméra pendant le plongeon", "Drehung beim Dive an der Kamera halten", "Manter rotação pela câmera durante o mergulho", "Mantieni la rotazione della telecamera durante il tuffo" },
		{ "Время фиксации поворота (сек)", "Rotation lock time (s)", "转向锁定时间（s）", "向き固定の時間 (秒)", "회전 고정 시간 (초)", "Tiempo de fijación del giro (s)", "Durée de verrouillage de la rotation (s)", "Dauer der Drehungsfixierung (s)", "Tempo de fixação da rotação (s)", "Tempo di blocco della rotazione (s)" },
		{ "Без призрака брать реального персонажа", "Without a ghost, target the real character", "没有幽灵时选取真实角色", "ゴーストがない時は実際のキャラクターを対象にする", "고스트가 없으면 실제 캐릭터를 대상으로", "Sin fantasma, tomar al personaje real", "Sans fantôme, viser le vrai personnage", "Ohne Ghost den echten Charakter nehmen", "Sem fantasma, usar o personagem real", "Senza fantasma, punta il personaggio reale" },
	}

	--------------------------------------------------------
	-- ДВИЖОК ПЕРЕВОДА
	--------------------------------------------------------
	-- ===== Резервный автоперевод =====
	-- Если строки нет в DICT/PFX/PAT, она переводится онлайн (Google Translate) и кэшируется
	-- (в памяти + в файле Yokatta_translations.json). Числа маскируются ({1}, {2}…),
	-- поэтому динамические строки вроде «Пинг 45 мс» переводятся один раз, а не на каждое значение.
	-- Нужна поддержка HTTP в executor (request / http_request / syn.request); без неё остаётся русский.
	local MT = {}
	do
		local MT_LANG = { en = "en", zh = "zh-CN", ja = "ja", ko = "ko", es = "es", fr = "fr", de = "de", pt = "pt", it = "it" }
		local MT_FILE = "Yokatta_translations.json"
		local MT_LIMIT = 2500 -- максимум онлайн-запросов за сессию (защита от спама)
		local MT_WORKERS = 3
		local httpReq = (syn and syn.request) or (http and http.request) or http_request or request

		local cache = {}
		for code in pairs(MT_LANG) do
			cache[code] = {}
		end
		if isfile and readfile and isfile(MT_FILE) then
			local ok, data = pcall(function()
				return HttpService:JSONDecode(readfile(MT_FILE))
			end)
			if ok and type(data) == "table" then
				for code, map in pairs(data) do
					if cache[code] and type(map) == "table" then
						cache[code] = map
					end
				end
			end
		end

		local dirty = false
		if writefile then
			task.spawn(function()
				while Gui.Parent do
					task.wait(5)
					if dirty then
						dirty = false
						pcall(function()
							writefile(MT_FILE, HttpService:JSONEncode(cache))
						end)
					end
				end
			end)
		end

		-- числа заменяются на токены 99101, 99102… (цифры переводчики не трогают), потом возвращаются
		local function mask(text)
			local nums = {}
			local masked = text:gsub("%-?%d+[%.,]?%d*", function(n)
				nums[#nums + 1] = n
				return tostring(99100 + #nums)
			end)
			return masked, nums
		end

		local function unmask(text, nums)
			for i = 1, #nums do
				if not text:find(tostring(99100 + i), 1, true) then
					return nil
				end
			end
			return (text:gsub("%f[%d]99%d%d%d%f[%D]", function(t)
				return nums[tonumber(t) - 99100]
			end))
		end

		local warned = {}
		local function warnOnce(msg)
			if not warned[msg] then
				warned[msg] = true
				warn("[Yokatta] автоперевод: " .. msg)
			end
		end

		local ENDPOINTS = {
			"https://translate.googleapis.com/translate_a/single?client=gtx&dt=t&sl=ru&tl=%s",
			"https://clients5.google.com/translate_a/t?client=dict-chrome-ex&sl=ru&tl=%s",
		}

		local function parse(body)
			local ok, data = pcall(function()
				return HttpService:JSONDecode(body)
			end)
			if not ok or type(data) ~= "table" then
				return nil
			end
			local out = {}
			if type(data[1]) == "table" then
				for _, seg in ipairs(data[1]) do
					if type(seg) == "table" and type(seg[1]) == "string" then
						out[#out + 1] = seg[1]
					end
				end
			elseif type(data.sentences) == "table" then
				for _, sn in ipairs(data.sentences) do
					if type(sn) == "table" and type(sn.trans) == "string" then
						out[#out + 1] = sn.trans
					end
				end
			end
			if #out == 0 then
				return nil
			end
			return table.concat(out)
		end

		local function fetch(text, lang)
			local q = HttpService:UrlEncode(text)
			local lastErr = "?"
			for _, ep in ipairs(ENDPOINTS) do
				local url = string.format(ep, MT_LANG[lang])
				local req
				if #q > 1500 then
					req = {
						Url = url,
						Method = "POST",
						Headers = { ["Content-Type"] = "application/x-www-form-urlencoded" },
						Body = "q=" .. q,
					}
				else
					req = { Url = url .. "&q=" .. q, Method = "GET" }
				end
				local ok, res = pcall(httpReq, req)
				if not ok then
					lastErr = tostring(res)
				elseif type(res) ~= "table" then
					lastErr = "пустой ответ"
				elseif res.StatusCode ~= 200 and res.Success ~= true then
					lastErr = "HTTP " .. tostring(res.StatusCode)
				else
					local r = parse(res.Body)
					if r then
						return r
					end
					lastErr = "не удалось разобрать ответ"
				end
			end
			warnOnce("запрос не удался (" .. lastErr .. ")")
			return nil
		end

		local queue, waiting, failed = {}, {}, {}
		local active, used = 0, 0
		MT.Resync = function() end -- подставляется ниже (sync)

		local function pump()
			while active < MT_WORKERS and #queue > 0 do
				local job = table.remove(queue, 1)
				active += 1
				task.spawn(function()
					local res = fetch(job.masked, job.lang)
					if not res then
						job.tries = (job.tries or 0) + 1
						if job.tries < 4 then
							-- возможно лимит запросов: ждём и пробуем снова
							task.wait(1.5 * job.tries)
							queue[#queue + 1] = job
							active -= 1
							pump()
							return
						end
						failed[job.key] = true
					else
						cache[job.lang][job.masked] = res
						dirty = true
					end
					local set = waiting[job.key]
					waiting[job.key] = nil
					if res and set and Look.Lang == job.lang then
						for inst in pairs(set) do
							if inst.Parent then
								MT.Resync(inst)
							end
						end
					end
					task.wait(0.12) -- небольшая пауза между запросами
					active -= 1
					pump()
				end)
			end
		end

		function MT.ClearFailed()
			failed = {}
		end

		-- возвращает перевод из кэша или исходный текст (и ставит строку в очередь на перевод)
		function MT.Lookup(text, lang, inst)
			local map = cache[lang]
			if not map or not text:find("[\208\209]") then
				return text
			end
			if not httpReq then
				warnOnce("в этом executor нет request/http_request, поэтому строки вне словаря остаются русскими")
				return text
			end
			if text:find("</?%a[^>]*>") then
				return text -- RichText-теги не отдаём переводчику
			end
			local masked, nums = mask(text)
			local hit = map[masked]
			if hit then
				local r = unmask(hit, nums)
				if r then
					return r
				end
				-- числа потерялись при переводе: переводим строку целиком, вместе с числами
				masked, nums = text, {}
				hit = map[masked]
				if hit then
					return hit
				end
			end
			local key = lang .. "|" .. masked
			if failed[key] then
				return text
			end
			local set = waiting[key]
			if not set then
				if used >= MT_LIMIT then
					return text
				end
				used += 1
				set = setmetatable({}, { __mode = "k" })
				waiting[key] = set
				queue[#queue + 1] = { key = key, lang = lang, masked = masked }
				pump()
			end
			if inst then
				set[inst] = true
			end
			return text
		end
	end

	-- ===== Офлайн-перевод: полный словарь + шаблоны + перевод по частям =====
	-- 1) точное совпадение (DICT)
	-- 2) префиксы P() и шаблоны T()
	-- 3) строки из string.format: ключ с %s/%d превращается в Lua-шаблон, значения
	--    подставляются в {1}, {2}… перевода (порядок можно менять под грамматику)
	-- 4) склеенные в коде куски («Цель: » .. имя, «Эмоут «» .. x .. «» недоступен…»):
	--    известные фрагменты заменяются внутри строки, самые длинные — первыми
	-- 5) только если словарь не помог совсем — онлайн-перевод (если есть HTTP)
	-- Результаты кэшируются, поэтому HUD, который обновляется каждый кадр, почти ничего не стоит.
	local CYR = "[\208\209]"
	local FMT_SPEC = "^%%[%-%+ #0]*%d*%.?%d*[sdifgxXq]"
	local FMT, FRAG = {}, {}

	local function compileFmt(key)
		local out, n, i = { "^" }, 0, 1
		while i <= #key do
			local c = key:sub(i, i)
			if c == "%" then
				local spec = key:match(FMT_SPEC, i)
				if spec then
					n += 1
					out[#out + 1] = "(.-)"
					i += #spec
				else
					out[#out + 1] = "%%"
					i += (key:sub(i + 1, i + 1) == "%") and 2 or 1
				end
			else
				if c:find("[%^%$%(%)%.%[%]%*%+%-%?]") then
					c = "%" .. c
				end
				out[#out + 1] = c
				i += 1
			end
		end
		out[#out + 1] = "$"
		return table.concat(out), n
	end

	for _, row in ipairs(FULL) do
		local key = row[1]
		local isFmt = false
		for p in key:gmatch("%%") do
			isFmt = true
			break
		end
		if isFmt then
			local pat, n = compileFmt(key)
			if n > 0 then
				local e = { pat = pat, lit = #key }
				for i = 1, 9 do
					e[CODES[i + 1]] = row[i + 1]
				end
				FMT[#FMT + 1] = e
			else
				isFmt = false
			end
		end
		if not isFmt then
			DICT.ru[key] = key
			for i = 1, 9 do
				local code = CODES[i + 1]
				if DICT[code][key] == nil then
					DICT[code][key] = row[i + 1]
				end
			end
		end
	end
	FULL = nil
	table.sort(FMT, function(a, b)
		return a.lit > b.lit
	end)

	-- фрагменты: все русские ключи словаря, длинные первыми
	for key in pairs(DICT.ru) do
		if key:find(CYR) then
			FRAG[#FRAG + 1] = key
		end
	end
	table.sort(FRAG, function(a, b)
		return #a > #b
	end)

	local function isCyrLead(b)
		return b == 208 or b == 209
	end

	local translate

	local function fragReplace(text, lang)
		local d = DICT[lang]
		local s, hits = text, 0
		for _, k in ipairs(FRAG) do
			if #k <= #s then
				local tr = d[k]
				if tr then
					local checkL = isCyrLead(k:byte(1))
					local checkR = isCyrLead(k:byte(#k - 1) or 0)
					local from = 1
					while true do
						local a, b = s:find(k, from, true)
						if not a then
							break
						end
						-- не режем слова: слева/справа от фрагмента не должна стоять русская буква
						local okL = not checkL or a < 3 or not isCyrLead(s:byte(a - 2))
						local okR = not checkR or not isCyrLead(s:byte(b + 1) or 0)
						if okL and okR then
							s = s:sub(1, a - 1) .. tr .. s:sub(b + 1)
							hits += 1
							from = a + #tr
						else
							from = b + 1
						end
					end
					if not s:find(CYR) then
						break
					end
				end
			end
		end
		return s, hits
	end

	local function translateSlow(text, lang)
		local d = DICT[lang]
		-- сначала целые шаблоны (они точнее), потом префиксы
		for _, p in ipairs(PAT) do
			local caps = { text:match(p.pat) }
			if #caps > 0 and p[lang] then
				return string.format(p[lang], table.unpack(caps)), true
			end
		end
		for _, f in ipairs(FMT) do
			local tpl = f[lang]
			if tpl then
				local caps = { text:match(f.pat) }
				if #caps > 0 then
					local out = tpl:gsub("{(%d+)}", function(n)
						local c = caps[tonumber(n)] or ""
						if c:find(CYR) then
							c = d[c] or translate(c, lang)
						end
						return c
					end)
					return out, true
				end
			end
		end
		for _, p in ipairs(PFX) do
			local k = p.key
			if text:sub(1, #k) == k then
				return (p[lang] or k) .. translate(text:sub(#k + 1), lang), true
			end
		end
		local s, hits = fragReplace(text, lang)
		return s, hits > 0
	end

	-- Числа в HUD меняются каждый кадр («Пинг: 83 мс» -> «Пинг: 84 мс»), а разбор фразы
	-- дорогой. Поэтому числа заменяются метками, переводится только шаблон, и дальше
	-- любая фраза с другими числами собирается из готового перевода.
	local tplMemo, tplN = {}, 0
	local function maskNums(text)
		local nums = {}
		local masked = text:gsub("%d+[%.,]?%d*", function(n)
			if #nums >= 20 then
				return nil
			end
			nums[#nums + 1] = n
			return "\1" .. string.char(64 + #nums) .. "\2"
		end)
		return masked, nums
	end
	local function unmaskNums(text, nums)
		return (text:gsub("\1(.)\2", function(c)
			return nums[c:byte() - 64]
		end))
	end

	local memo, memoN = {}, 0
	translate = function(text, lang, inst)
		if lang == "ru" or text == "" or not text:find(CYR) then
			return text
		end
		local v = DICT[lang][text]
		if v then
			return v
		end
		local mk = lang .. "\0" .. text
		local m = memo[mk]
		if m then
			return m
		end
		local masked, nums = text, nil
		if text:find("%d") then
			masked, nums = maskNums(text)
			local tpl = tplMemo[lang .. "\0" .. masked]
			if tpl then
				return unmaskNums(tpl, nums)
			end
		end
		local res, found = translateSlow(text, lang)
		if found and nums then
			local tpl, ok = translateSlow(masked, lang)
			if ok and unmaskNums(tpl, nums) == res then
				if tplN >= 2000 then
					tplMemo, tplN = {}, 0
				end
				tplMemo[lang .. "\0" .. masked] = tpl
				tplN += 1
				return res
			end
		end
		if not found then
			-- словарь не знает строку вообще: пробуем онлайн (кэш + очередь), иначе оставляем как есть
			return MT.Lookup(text, lang, inst)
		end
		if memoN >= 6000 then
			memo, memoN = {}, 0
		end
		memo[mk] = res
		memoN += 1
		return res
	end
	-- для надписей вне окон панели (BillboardGui над игроками и т.п.)
	function Look.T(text)
		return translate(text, Look.Lang)
	end

	-- оригинал хранится в Life.trOrig, последний наш перевод — в Life.trLast
	-- (у TextBox переводится подсказка PlaceholderText)
	local trOrig, trLast = Life.trOrig, Life.trLast
	local function sync(inst)
		local prop = inst:IsA("TextBox") and "PlaceholderText" or "Text"
		local cur = inst[prop]
		local orig = trOrig[inst]
		if orig == nil or cur ~= trLast[inst] then
			-- текст поменял сам скрипт
			if not cur:find(CYR) then
				trOrig[inst], trLast[inst] = nil, nil
				return
			end
			orig = cur
			trOrig[inst] = orig
		end
		local new = translate(orig, Look.Lang, inst)
		trLast[inst] = new
		if new ~= cur then
			inst[prop] = new
		end
	end
	MT.Resync = sync

	local function isText(inst)
		return inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox")
	end

	local hooked = setmetatable({}, { __mode = "k" })
	local function hook(inst)
		if hooked[inst] or not isText(inst) then
			return
		end
		hooked[inst] = true
		local prop = inst:IsA("TextBox") and "PlaceholderText" or "Text"
		inst:GetPropertyChangedSignal(prop):Connect(function()
			if Look.Lang ~= "ru" then
				sync(inst)
			end
		end)
		if Look.Lang ~= "ru" then
			sync(inst)
		end
	end

	-- переводим ВСЕ окна Yokatta (панель, курсор, уведомления, HUD-виджеты авто-функций), а не только главное
	local roots = setmetatable({}, { __mode = "k" })
	local function addRoot(g)
		if not g or roots[g] then
			return
		end
		roots[g] = true
		for _, inst in ipairs(g:GetDescendants()) do
			hook(inst)
		end
		Life.track(g.DescendantAdded:Connect(hook))
	end
	Look.AddRoot = addRoot
	local function isOurs(g)
		return g:IsA("ScreenGui") and string.sub(g.Name, 1, 7) == "Yokatta"
	end
	addRoot(Gui)
	addRoot(CursorGui)
	for _, g in ipairs(parent:GetChildren()) do
		if isOurs(g) then
			addRoot(g)
		end
	end
	Life.track(parent.ChildAdded:Connect(function(g)
		if isOurs(g) then
			addRoot(g)
		end
	end))

	function Look.SetLang(code)
		if not DICT[code] or code == Look.Lang then
			return
		end
		Look.Lang = code
		MT.ClearFailed()
		for g in pairs(roots) do
			if g.Parent then
				for _, inst in ipairs(g:GetDescendants()) do
					if isText(inst) then
						hook(inst)
						sync(inst)
					end
				end
			end
		end
		if Look.OnLang then
			Look.OnLang()
		end
	end

	--------------------------------------------------------
	-- ИНТЕРФЕЙС В SETTINGS
	--------------------------------------------------------
	local LANGS = {
		{ "ru", "Русский" }, { "en", "English" }, { "zh", "中文" }, { "ja", "日本語" }, { "ko", "한국어" },
		{ "es", "Español" }, { "fr", "Français" }, { "de", "Deutsch" }, { "pt", "Português" }, { "it", "Italiano" },
	}

	local function label(parent, props)
		props.BackgroundTransparency = 1
		props.Font = props.Font or Enum.Font.GothamMedium
		props.TextSize = props.TextSize or 14
		props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
		local l = create("TextLabel", props)
		l.Parent = parent
		return l
	end

	function Look.BuildAppearance(h)
		UI.Section(h, "ВНЕШНИЙ ВИД")

		UI.Slider(h, "Размер панели (%)", 50, 150, 100, 0, function(v)
			setPanelScale(v / 100)
		end)

		-- тема
		local trow = UI.Card(h, 84)
		label(trow, { Position = UDim2.fromOffset(14, 6), Size = UDim2.new(0.5, -14, 0, 24), Text = "Тема оформления", TextColor3 = C.TextDark })
		local nameLbl = label(trow, {
			AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 6), Size = UDim2.new(0.5, -14, 0, 24),
			Text = THEMES[Look.Theme].name, TextColor3 = C.TextMid, Font = Enum.Font.GothamBold, TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Right,
		})
		local wrap = create("Frame", {
			Position = UDim2.fromOffset(14, 38), Size = UDim2.new(1, -28, 0, 36), BackgroundTransparency = 1,
		}, {
			create("UIListLayout", {
				FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 10),
				SortOrder = Enum.SortOrder.LayoutOrder, VerticalAlignment = Enum.VerticalAlignment.Center,
			}),
		})
		wrap.Parent = trow
		local swatches = {}
		for i, code in ipairs(THEME_ORDER) do
			local b = create("TextButton", {
				Name = "Swatch", LayoutOrder = i, Size = UDim2.fromOffset(32, 32), BackgroundColor3 = THEMES[code].swatch,
				Text = "", AutoButtonColor = false,
			}, { round(), create("UIStroke", { Thickness = 1, Color = rgb(150, 150, 150), ApplyStrokeMode = Enum.ApplyStrokeMode.Border }) })
			b.Parent = wrap
			swatches[code] = b
			b.MouseButton1Click:Connect(function()
				Look.SetTheme(code)
			end)
		end
		local function refreshTheme()
			for code, b in pairs(swatches) do
				local sel = code == Look.Theme
				local s = b:FindFirstChildOfClass("UIStroke")
				s.Thickness = sel and 3 or 1
				s.Color = sel and C.TextDark or rgb(150, 150, 150)
			end
			nameLbl.Text = THEMES[Look.Theme].name
			nameLbl.TextColor3 = C.TextMid
		end
		refreshTheme()

		-- язык
		UI.Section(h, "ЯЗЫК")
		local lrow = UI.Card(h, 8 + 4 * 34 + 6)
		local grid = create("Frame", {
			Position = UDim2.fromOffset(14, 8), Size = UDim2.new(1, -28, 0, 4 * 34), BackgroundTransparency = 1,
		}, {
			create("UIGridLayout", {
				CellSize = UDim2.fromOffset(128, 28), CellPadding = UDim2.fromOffset(6, 6),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		})
		grid.Parent = lrow
		local lbtns = {}
		for i, l in ipairs(LANGS) do
			local b = create("TextButton", {
				LayoutOrder = i, BackgroundColor3 = C.Sidebar, Text = l[2], TextColor3 = C.TextMid,
				Font = Enum.Font.GothamBold, TextSize = 13, AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			b.Parent = grid
			lbtns[l[1]] = b
			b.MouseButton1Click:Connect(function()
				Look.SetLang(l[1])
			end)
		end
		local function refreshLang()
			for code, b in pairs(lbtns) do
				local on = code == Look.Lang
				b.BackgroundColor3 = on and C.AccentStrong or C.Sidebar
				b.TextColor3 = on and Color3.new(1, 1, 1) or C.TextMid
			end
		end
		refreshLang()
		UI.Note(h, "Весь интерфейс переведён встроенным словарём (интернет не нужен). Новые строки без перевода переводятся онлайн, если executor поддерживает HTTP.")

		Look.OnTheme = function()
			refreshTheme()
			refreshLang()
		end
		Look.OnLang = refreshLang

		Persist.addId("Settings/Appearance/Theme", "data", function()
			return Look.Theme
		end, function(v)
			if type(v) == "string" then
				Look.SetTheme(v)
			end
		end, "Тема оформления", "ВНЕШНИЙ ВИД")
		Persist.addId("Settings/Appearance/Language", "data", function()
			return Look.Lang
		end, function(v)
			if type(v) == "string" then
				Look.SetLang(v)
			end
		end, "Язык", "ЯЗЫК")
	end

	function Look.BuildCredits(h)
		UI.Section(h, "CREDITS")
		local g = UI.Group(h)
		local lines = {
			"made by Hohoruno",
			"CrossGamer for moral support",
			"Saphire for helping me with ideas and motivation",
			"Aviddr for supporting project",
			"Veluni and Meltdowfrost for fun",
		}
		for i, text in ipairs(lines) do
			label(g, {
				LayoutOrder = i, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
				Text = text, TextWrapped = true, TextColor3 = C.TextDark, TextSize = 13,
			})
		end
	end
end

------------------------------------------------------------
-- ВКЛАДКА SETTINGS
------------------------------------------------------------
do
	local h = Holders.Settings

	if h then
		UI.ClearPlaceholder(h)

		Look.BuildAppearance(h)

		UI.Section(h, "LAG GHOST (работает всегда)")

		local modeChoice = UI.Choice(h, "Режим призрака", {
			{ "players", "Игроки" },
			{ "server", "Сервер" },
		}, LagGhost.GetMode(), function(v)
			LagGhost.SetMode(v)
		end)

		local visToggle = UI.Toggle(h, "Показывать призрака", LagGhost.GetVisible(), function(v)
			LagGhost.SetVisible(v)
		end)

		UI.Slider(h, "Интерполяция игроков (сек)", 0, 0.3, LagGhost.GetInterp(), 2, function(v)
			LagGhost.SetInterp(v)
		end)

		local info = UI.Note(h, "")

		-- если режим/видимость поменялись горячими клавишами — обновляем переключатели
		LagGhost.OnChange = function()
			modeChoice.Set(LagGhost.GetMode(), true)
			visToggle.Set(LagGhost.GetVisible(), true)
		end

		task.spawn(function()
			while Gui.Parent do
				local ping, delay = LagGhost.GetInfo()
				info.Text = string.format(
					"Пинг: %d мс | задержка призрака: %d мс",
					math.floor(ping * 1000 + 0.5),
					math.floor(delay * 1000 + 0.5)
				)
				task.wait(0.25)
			end
		end)
        		------------------------------------------------------------
		-- ВКЛАДКИ
		------------------------------------------------------------
		UI.Section(h, "ВКЛАДКИ")
		for _, name in ipairs(CONFIG.Tabs) do
			if name ~= "Settings" then
				UI.Toggle(h, "Вкладка " .. name, true, function(v)
					setTabEnabled(name, v)
				end)
			end
		end
		UI.Note(h, "Отключённая вкладка только скрывается. Включённые в ней функции продолжают работать.")

		------------------------------------------------------------
		-- КЛАВИШИ ПАНЕЛИ
		------------------------------------------------------------
		UI.Section(h, "КЛАВИШИ ПАНЕЛИ")
		UI.BindRow(h, "Открыть / закрыть панель", function() return CONFIG.ToggleKey end,
			function(k) CONFIG.ToggleKey = k end, { noClear = true })
		UI.BindRow(h, "Курсор / камера (пока панель открыта)", function() return CONFIG.CursorKey end,
			function(k) CONFIG.CursorKey = k; updateHint() end, { noClear = true })
		UI.BindRow(h, "Показать / скрыть призрака", function() return CONFIG.LagGhostVisibleKey end,
			function(k) CONFIG.LagGhostVisibleKey = k end)
		UI.BindRow(h, "Клавиша Tackle Power", function() return CONFIG.TackleKey end,
			function(k) CONFIG.TackleKey = k end)
		UI.Note(h, "Все остальные бинды по умолчанию пустые. Они настраиваются в своих вкладках.")
		UI.Toggle(h, "Фикс залипшего Shift Lock", ShiftLockFix.Enabled, function(v)
			ShiftLockFix.Enabled = v
		end)
		UI.Note(h, "Если после выключения Shift Lock (Ctrl / Shift) прицел остаётся в центре экрана, мышь сама освобождается. Если игре нужна блокировка, она сразу вернёт её.")

		------------------------------------------------------------
		-- СОХРАНЕНИЕ НАСТРОЕК
		------------------------------------------------------------
		UI.Section(h, "СОХРАНЕНИЕ НАСТРОЕК")
		local autoToggle = UI.Toggle(h, "Автосохранение", Persist.AutoSave, function(v)
			Persist.AutoSave = v
			if not v then
				Persist.save(true)
			end
		end)
		UI.Toggle(h, "Запоминать вкл/выкл функций и множители", Persist.RestoreSwitches, function(v)
			Persist.RestoreSwitches = v
		end)
		UI.Button(h, "Сохранить сейчас", function()
			Persist.save(true)
		end)
		local delAt, delBtn = -10, nil
		delBtn = UI.Button(h, "Удалить файл настроек (нажми дважды)", function()
			if os.clock() - delAt < 3 then
				delAt = -10
				Persist.AutoSave = false
				autoToggle.Set(false, true)
				pcall(function()
					if delfile and isfile and isfile(Persist.File) then
						delfile(Persist.File)
					end
				end)
				delBtn.Text = "Файл удалён, автосохранение выключено"
			else
				delAt = os.clock()
				delBtn.Text = "Точно? Нажми ещё раз"
				task.delay(3, function()
					if delAt ~= -10 and os.clock() - delAt >= 3 then
						delBtn.Text = "Удалить файл настроек (нажми дважды)"
					end
				end)
			end
		end)
		UI.Note(h, "Файл: " .. Persist.File)
		UI.Note(h, "Папка workspace экзекьютора. Сохраняется каждые 3 сек при изменениях. Вкл/выкл функций и множители Stats при запуске остаются выключенными, пока не включишь «Запоминать вкл/выкл».")

		Look.BuildCredits(h)
	end
end

------------------------------------------------------------
-- ВКЛАДКА UTILITIES: M1 Speed / Кулдауны / Tackle Power
-- (всё выключено по умолчанию, включается переключателями)
------------------------------------------------------------
do
	local LocalPlayer = Players.LocalPlayer
	local h = Holders.Utilities

	-- пока включён режим курсора, клики по панели не считаем кликами в игре
	local function panelHasMouse()
		return isOpen and applied == "cursor"
	end

	if h then
		UI.ClearPlaceholder(h)

		---------------------------------------------------------
		-- M1 SPEED
		---------------------------------------------------------
		local M1 = {
			Enabled = false,
			FlowName = "Speedster", -- значение Flow, при котором применяется бонус (регистр не важен)
			BurstAndFlow = 9.1, -- SpeedBurst + Flow
			FlowOnly = 4.55, -- только Flow
			BurstOnly = 4.55, -- только SpeedBurst
			Clicking = 1.5, -- зажата M1
			Idle = 1, -- обычное состояние
		}

		local speedValue, instanceVal

		local function bindCharacter(char)
			speedValue, instanceVal = nil, nil
			if not char then
				return
			end
			task.spawn(function()
				local info = char:WaitForChild("PlayerInfo", 10)
				local sv = info and info:WaitForChild("SpeedMultiplier", 10)
				local iv = char:WaitForChild("InstanceValue", 10)
				if LocalPlayer.Character == char then
					speedValue, instanceVal = sv, iv
				end
			end)
		end
		bindCharacter(LocalPlayer.Character)
		Life.track(LocalPlayer.CharacterAdded:Connect(bindCharacter))

		local function restoreSpeed()
			if not speedValue then
				return
			end
			if StatsAPI.touched.SpeedMultiplier then
				speedValue.Value = StatsAPI.values.SpeedMultiplier
			else
				speedValue.Value = 1
			end
		end

		local function updateSpeed()
			if not speedValue or not instanceVal then
				return
			end

			local flow = instanceVal:FindFirstChild("Flow")
			local speedBurst = instanceVal:FindFirstChild("SpeedBurst")

			local hasSpeedster = false
			if flow and flow:IsA("ValueBase") and M1.FlowName ~= "" then
				hasSpeedster = tostring(flow.Value):lower() == M1.FlowName:lower()
			end

			local target
			if speedBurst and hasSpeedster then
				target = M1.BurstAndFlow
			elseif hasSpeedster then
				target = M1.FlowOnly
			elseif speedBurst then
				target = M1.BurstOnly
			elseif not panelHasMouse() and UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then
				target = M1.Clicking
			else
				target = M1.Idle
			end

			if speedValue.Value ~= target then
				speedValue.Value = target
			end
		end

		Life.track(RunService.Heartbeat:Connect(function()
			if M1.Enabled then
				updateSpeed()
			end
		end))

		UI.Section(h, "M1 SPEED")
		UI.Toggle(h, "M1 Speed", false, function(v)
			M1.Enabled = v
			if not v then
				restoreSpeed()
			end
		end)
		UI.Slider(h, "Скорость при зажатой M1", 0.5, 10, M1.Clicking, 2, function(v)
			M1.Clicking = v
		end)
		UI.Slider(h, "Обычная скорость (M1 не зажата)", 0.5, 10, M1.Idle, 2, function(v)
			M1.Idle = v
		end)
		UI.Slider(h, "Скорость с Flow", 0.5, 20, M1.FlowOnly, 2, function(v)
			M1.FlowOnly = v
		end)
		UI.Slider(h, "Скорость со SpeedBurst", 0.5, 20, M1.BurstOnly, 2, function(v)
			M1.BurstOnly = v
		end)
		UI.Slider(h, "Скорость с Flow + SpeedBurst", 0.5, 20, M1.BurstAndFlow, 2, function(v)
			M1.BurstAndFlow = v
		end)
		UI.TextInput(h, "Название Flow (его значение)", M1.FlowName, "Speedster", function(t)
			M1.FlowName = t:match("^%s*(.-)%s*$")
			return false
		end)
		UI.Note(
			h,
			"Пока M1 Speed включён, он сам управляет SpeedMultiplier (слайдер Speed в Stats не действует). При выключении вернётся значение из Stats, если ты его менял, иначе 1."
		)

		---------------------------------------------------------
		-- КУЛДАУНЫ
		---------------------------------------------------------
		local FOLDER_NAME = "InstanceValue"
		local CD = {
			Enabled = false,
			Names = {}, -- [имя в нижнем регистре] = true для отмеченных
		}
		local cdConns = {}

		local function disconnectCD()
			for _, c in ipairs(cdConns) do
				c:Disconnect()
			end
			table.clear(cdConns)
		end

		local function isTarget(obj)
			return CD.Names[obj.Name:lower()] == true
		end

		local function sweep(folder)
			if not CD.Enabled then
				return
			end
			for _, child in ipairs(folder:GetChildren()) do
				if isTarget(child) then
					child:Destroy()
				end
			end
		end

		local function watchFolder(folder)
			sweep(folder)
			table.insert(
				cdConns,
				Life.track(folder.ChildAdded:Connect(function(child)
					if CD.Enabled and isTarget(child) then
						child:Destroy()
					end
				end))
			)
		end

		local function watchCharacter(char)
			disconnectCD()
			local existing = char:FindFirstChild(FOLDER_NAME)
			if existing then
				watchFolder(existing)
			end
			table.insert(
				cdConns,
				Life.track(char.ChildAdded:Connect(function(child)
					if child.Name == FOLDER_NAME then
						watchFolder(child)
					end
				end))
			)
		end

		Life.track(LocalPlayer.CharacterAdded:Connect(watchCharacter))
		if LocalPlayer.Character then
			watchCharacter(LocalPlayer.Character)
		end

		local function sweepNow()
			local char = LocalPlayer.Character
			local folder = char and char:FindFirstChild(FOLDER_NAME)
			if folder then
				sweep(folder)
			end
		end

		UI.Section(h, "КУЛДАУНЫ")
		UI.Toggle(h, "Удалять выбранные кулдауны", false, function(v)
			CD.Enabled = v
			if v then
				sweepNow()
			end
		end)

		local cdGroup = UI.Group(h)
		local rows = {}

		local function addCooldown(name, on)
			local key = name:lower()
			if rows[key] then
				rows[key].Set(true)
				return
			end
			CD.Names[key] = on or nil
			rows[key] = UI.Toggle(cdGroup, name, on, function(v)
				CD.Names[key] = v or nil
				if v then
					sweepNow()
				end
			end)
		end

		for _, n in ipairs({ "KickCooldown", "RunningCoodlown", "CantPossess" }) do
			addCooldown(n, true)
		end

		UI.TextInput(h, "Добавить своё значение", "", "Имя + Enter", function(t, enter)
			if not enter then
				return false
			end
			local name = t:match("^%s*(.-)%s*$")
			if name == "" then
				return false
			end
			addCooldown(name, true)
			return true
		end)
		UI.Note(h, "Отмеченные значения удаляются из InstanceValue, как только появляются. Свои названия впиши в поле и нажми Enter.")

		---------------------------------------------------------
		-- TACKLE POWER
		---------------------------------------------------------
		local TK = {
			Enabled = false,
			Force = 55,
			Duration = 0.4,
			PreDelay = 0.10,
			LockFacing = false, -- нельзя повернуться, пока идёт тэкл
			Locked = false,
		}

		-- если в character.InstanceValue есть любое из этих значений, рывок не работает
		local BLOCKERS = { "SlideTackleCooldown", "Kick", "SlideTackle", "ChargingKick", "Possession" }

		local function isBlocked(character)
			local folder = character:FindFirstChild("InstanceValue")
			if not folder then
				return false
			end
			for _, name in ipairs(BLOCKERS) do
				if folder:FindFirstChild(name) then
					return true
				end
			end
			return false
		end

		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if gp or not TK.Enabled then
				return
			end
			if input.KeyCode ~= CONFIG.TackleKey then
				return
			end

			-- проверка ТОЛЬКО в момент нажатия
			local character = LocalPlayer.Character
			if not character or isBlocked(character) then
				return
			end

			-- блокировка поворота (по желанию): с момента нажатия до конца тэкла
			local ownsLock = false
			local lockAttachment, lockAlign, lockHumanoid, prevAutoRotate

			local function unlock()
				if not ownsLock then
					return
				end
				ownsLock = false
				TK.Locked = false
				if lockAlign then
					lockAlign:Destroy()
					lockAlign = nil
				end
				if lockAttachment then
					lockAttachment:Destroy()
					lockAttachment = nil
				end
				if lockHumanoid and lockHumanoid.Parent and prevAutoRotate ~= nil then
					lockHumanoid.AutoRotate = prevAutoRotate
				end
			end

			if TK.LockFacing and not TK.Locked then
				local hrp0 = character:FindFirstChild("HumanoidRootPart")
				lockHumanoid = character:FindFirstChildOfClass("Humanoid")
				if hrp0 and lockHumanoid then
					local look = hrp0.CFrame.LookVector
					local flat0 = Vector3.new(look.X, 0, look.Z)
					if flat0.Magnitude > 0.001 then
						ownsLock = true
						TK.Locked = true
						prevAutoRotate = lockHumanoid.AutoRotate
						lockHumanoid.AutoRotate = false

						lockAttachment = Instance.new("Attachment")
						lockAttachment.Parent = hrp0

						lockAlign = Instance.new("AlignOrientation")
						lockAlign.Mode = Enum.OrientationAlignmentMode.OneAttachment
						lockAlign.Attachment0 = lockAttachment
						lockAlign.RigidityEnabled = true
						lockAlign.CFrame = CFrame.lookAt(Vector3.zero, flat0.Unit)
						lockAlign.Parent = hrp0
					end
				end
			end

			task.wait(TK.PreDelay)

			character = LocalPlayer.Character
			local hrp = character and character:FindFirstChild("HumanoidRootPart")
			local humanoid = character and character:FindFirstChild("Humanoid")
			if not hrp or not humanoid then
				unlock()
				return
			end

			-- направление только персонажа, без вертикали
			local look = hrp.CFrame.LookVector
			local flat = Vector3.new(look.X, 0, look.Z)
			if flat.Magnitude < 0.001 then
				unlock()
				return
			end
			local direction = flat.Unit

			local attachment = Instance.new("Attachment")
			attachment.Parent = hrp

			local velocity = Instance.new("LinearVelocity")
			velocity.Attachment0 = attachment
			velocity.MaxForce = math.huge
			velocity.VectorVelocity = direction * TK.Force
			velocity.Parent = hrp

			task.delay(TK.Duration, function()
				velocity:Destroy()
				attachment:Destroy()
				unlock()
			end)
		end))

		UI.Section(h, "TACKLE POWER (клавиша F)")
		UI.Toggle(h, "Tackle Power", false, function(v)
			TK.Enabled = v
		end)
		UI.Slider(h, "Сила", 0, 200, TK.Force, 0, function(v)
			TK.Force = v
		end)
		UI.Slider(h, "Время рывка (сек)", 0.05, 2, TK.Duration, 2, function(v)
			TK.Duration = v
		end)
		UI.Toggle(h, "Блокировать поворот во время тэкла", false, function(v)
			TK.LockFacing = v
		end)
		UI.Note(
			h,
			"Рывок не сработает, если в InstanceValue уже есть SlideTackleCooldown, Kick, SlideTackle, ChargingKick или Possession. Блокировка поворота действует с момента нажатия F (после проверок) и до конца тэкла."
		)

		---------------------------------------------------------
		-- ANTI-FLASH: удаляет экранные окна, которых не было в игре изначально
		---------------------------------------------------------
		do
			local AF = { Enabled = false, FullOnly = false }
			local StarterGui = game:GetService("StarterGui")
			local playerGui = LocalPlayer:WaitForChild("PlayerGui", 10)
			local known = setmetatable({}, { __mode = "k" }) -- окна, которые уже были
			-- имена своих окон: после респауна игра создаёт их заново, трогать их нельзя
			local names = { TouchGui = true, Chat = true, BubbleChat = true, ProximityPrompts = true }
			local graceUntil = 0

			local function remember(gui)
				known[gui] = true
				if gui.Name ~= "ScreenGui" then -- стандартное имя может быть и у вспышки
					names[gui.Name] = true
				end
			end

			local function snapshot()
				for _, g in ipairs(playerGui:GetChildren()) do
					if g:IsA("ScreenGui") then
						remember(g)
					end
				end
			end

			local function isOwn(gui)
				return known[gui]
					or names[gui.Name]
					or string.sub(gui.Name, 1, 7) == "Yokatta"
					or StarterGui:FindFirstChild(gui.Name) ~= nil and gui.Name ~= "ScreenGui"
			end

			local function coversScreen(gui)
				local cam = workspace.CurrentCamera
				local vp = cam and cam.ViewportSize
				if not vp then
					return false
				end
				for _, o in ipairs(gui:GetDescendants()) do
					if o:IsA("GuiObject") and o.Visible then
						local s = o.AbsoluteSize
						if s.X >= vp.X * 0.9 and s.Y >= vp.Y * 0.8 then
							return true
						end
					end
				end
				return false
			end

			local function check(gui)
				if not gui:IsA("ScreenGui") then
					return
				end
				if not AF.Enabled or os.clock() < graceUntil then
					remember(gui)
					return
				end
				if isOwn(gui) then
					return
				end
				if AF.FullOnly then
					-- содержимое и размеры появляются не сразу: смотрим полсекунды
					local t0 = os.clock()
					repeat
						task.wait()
						if not gui.Parent or not AF.Enabled then
							return
						end
					until coversScreen(gui) or os.clock() - t0 > 0.5
					if not coversScreen(gui) then
						return
					end
				else
					gui.Enabled = false -- не видно уже в этом кадре
					task.wait()
				end
				gui:Destroy()
			end

			if playerGui then
				snapshot()
				Life.track(playerGui.ChildAdded:Connect(check))
				-- на респауне игра пересоздаёт свой интерфейс
				Life.track(LocalPlayer.CharacterAdded:Connect(function()
					graceUntil = os.clock() + 2
				end))
			end

			UI.Section(h, "ANTI-FLASH")
			UI.Toggle(h, "Anti-Flash", false, function(v)
				if v and not AF.Enabled and playerGui then
					snapshot() -- всё, что открыто сейчас, считаем своим
				end
				AF.Enabled = v
			end)
			UI.Toggle(h, "Удалять только окна на весь экран", AF.FullOnly, function(v)
				AF.FullOnly = v
			end)
			UI.Note(
				h,
				"Удаляет новые окна на экране (ослепление). Окна, которые были открыты при включении, и интерфейс игры не трогает. Если пропадают нужные меню, включи «только окна на весь экран»."
			)
		end
	end
end

------------------------------------------------------------
-- UTILITIES: MAGNET + LOCK-ON
------------------------------------------------------------
do
	local LocalPlayer = Players.LocalPlayer
	local h = Holders.Utilities

	if h then
		------------------------------------------------------------
		-- НАСТРОЙКИ МЯЧА (поменяй, если в игре называется иначе)
		------------------------------------------------------------
		local FOLDER_NAME = "Messi"
		local BALL_NAME = "/e ball"
		local COLLIDER_NAME = "Collider"

		------------------------------------------------------------
		-- ОТСЛЕЖИВАНИЕ МЯЧЕЙ (общее для Magnet и Lock-On)
		-- Работает на событиях: если папки/мяча нет — скрипт просто
		-- ждёт и ничего не грузит. Если мячей много — следит за каждым.
		------------------------------------------------------------
		local balls = {} -- [ball] = { collider, orig, conns, sizeConn }
		local ballFolder = nil
		local folderConns = {}
		local Magnet = { Enabled = false, Size = 3 }

		local function enforce(rec)
			local c = rec.collider
			if not c or not c.Parent then
				return
			end
			local want = Vector3.new(Magnet.Size, Magnet.Size, Magnet.Size)
			if c.Size ~= want then
				c.Size = want
			end
		end

		local function restore(rec)
			local c = rec.collider
			if c and c.Parent and rec.orig and c.Size ~= rec.orig then
				c.Size = rec.orig
			end
		end

		local function bindCollider(rec, c)
			if rec.sizeConn then
				rec.sizeConn:Disconnect()
			end
			rec.collider = c
			rec.orig = c.Size
			-- если игра сама вернёт размер — сразу вернём наш (без цикла опроса)
			rec.sizeConn = Life.track(c:GetPropertyChangedSignal("Size"):Connect(function()
				if Magnet.Enabled then
					enforce(rec)
				end
			end))
			if Magnet.Enabled then
				enforce(rec)
			end
		end

		local function untrack(ball)
			local rec = balls[ball]
			if not rec then
				return
			end
			balls[ball] = nil
			for _, conn in ipairs(rec.conns) do
				conn:Disconnect()
			end
			if rec.sizeConn then
				rec.sizeConn:Disconnect()
			end
			restore(rec)
		end

		local function track(ball)
			if balls[ball] or ball.Name ~= BALL_NAME then
				return
			end
			if not (ball:IsA("Model") or ball:IsA("BasePart")) then
				return
			end

			local rec = { conns = {} }
			balls[ball] = rec

			local c = ball:FindFirstChild(COLLIDER_NAME)
			if c and c:IsA("BasePart") then
				bindCollider(rec, c)
			end

			-- коллайдер может появиться позже самого мяча
			table.insert(
				rec.conns,
				Life.track(ball.ChildAdded:Connect(function(child)
					if child.Name == COLLIDER_NAME and child:IsA("BasePart") and not rec.collider then
						bindCollider(rec, child)
					end
				end))
			)
			table.insert(
				rec.conns,
				Life.track(ball.ChildRemoved:Connect(function(child)
					if child == rec.collider then
						if rec.sizeConn then
							rec.sizeConn:Disconnect()
							rec.sizeConn = nil
						end
						rec.collider = nil
						rec.orig = nil
					end
				end))
			)
		end

		local function detachFolder()
			for _, conn in ipairs(folderConns) do
				conn:Disconnect()
			end
			table.clear(folderConns)
			for ball in pairs(balls) do
				untrack(ball)
			end
			ballFolder = nil
		end

		local function attachFolder(f)
			detachFolder()
			ballFolder = f
			for _, child in ipairs(f:GetChildren()) do
				track(child)
			end
			table.insert(folderConns, Life.track(f.ChildAdded:Connect(track)))
			table.insert(folderConns, Life.track(f.ChildRemoved:Connect(untrack)))
			table.insert(
				folderConns,
				Life.track(f.AncestryChanged:Connect(function()
					if not f:IsDescendantOf(workspace) then
						detachFolder()
					end
				end))
			)
		end

		do
			local f = workspace:FindFirstChild(FOLDER_NAME)
			if f then
				attachFolder(f)
			end
		end
		-- папка может появиться (или пересоздаться) позже
		Life.track(workspace.ChildAdded:Connect(function(child)
			if child.Name == FOLDER_NAME and child ~= ballFolder then
				attachFolder(child)
			end
		end))

		local function setMagnetEnabled(v)
			Magnet.Enabled = v and true or false
			for _, rec in pairs(balls) do
				if Magnet.Enabled then
					enforce(rec)
				else
					restore(rec)
				end
			end
		end

		local function setMagnetSize(s)
			Magnet.Size = math.max(0.1, s)
			if Magnet.Enabled then
				for _, rec in pairs(balls) do
					enforce(rec)
				end
			end
		end

		------------------------------------------------------------
		-- LOCK-ON: состояние
		------------------------------------------------------------
		local MODES = { "ball", "player", "cursor" }
		local MODE_LABEL = { ball = "Мяч", player = "Игрок", cursor = "Курсор" }

		local LO = {
			Enabled = false,
			Mode = "ball",
			FaceChar = true,
			FaceCam = false,
			CamSmooth = 0.3,
			Target = nil,
			Pinned = false, -- цель выбрана вручную (клавишей «следующая цель»)
			Hitboxes = {}, -- заполняется ниже
			HitboxIndex = 1,
		}

		local widgetPos = { x = 50, y = 12 } -- в процентах экрана
		local guiShown = false -- по умолчанию GUI Lock-On выключен

		-- слайдеры настроек GUI (создаются ниже, нужны для перетаскивания)
		local xSlider, ySlider

		------------------------------------------------------------
		-- LOCK-ON: GUI (маленькое окошко со статусом)
		------------------------------------------------------------
		do
			local old = parent:FindFirstChild("YokattaLockOn")
			if old then
				old:Destroy()
			end
		end

		local LockGui = create("ScreenGui", {
			Name = "YokattaLockOn",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 998,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		LockGui.Parent = parent

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(190, 62),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = guiShown,
		}, {
			corner(UDim.new(0, 12)),
			create("UIStroke", { Color = C.HeaderLine, Thickness = 2 }),
		})
		local WScale = create("UIScale", { Scale = 1 })
		WScale.Parent = Widget
		Widget.Parent = LockGui

		local dot = create("Frame", {
			Position = UDim2.fromOffset(12, 10),
			Size = UDim2.fromOffset(10, 10),
			BackgroundColor3 = C.Off,
		}, { round() })
		dot.Parent = Widget

		create("TextLabel", {
			Position = UDim2.fromOffset(30, 5),
			Size = UDim2.fromOffset(120, 20),
			BackgroundTransparency = 1,
			Text = "Lock-On",
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = Widget

		local modeLabel = create("TextLabel", {
			Position = UDim2.fromOffset(12, 26),
			Size = UDim2.fromOffset(166, 16),
			BackgroundTransparency = 1,
			Text = "",
			TextColor3 = C.TextMid,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
		})
		modeLabel.Parent = Widget

		local targetLabel = create("TextLabel", {
			Position = UDim2.fromOffset(12, 42),
			Size = UDim2.fromOffset(166, 16),
			BackgroundTransparency = 1,
			Text = "",
			TextColor3 = C.TextMid,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
		})
		targetLabel.Parent = Widget

		local function setWidgetPos(x, y, fromDrag)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
			if fromDrag then
				if xSlider then
					xSlider.Set(widgetPos.x, true)
				end
				if ySlider then
					ySlider.Set(widgetPos.y, true)
				end
			end
		end

		-- перетаскивание окошка мышью (когда панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100, true)
				end
			end))
		end

		------------------------------------------------------------
		-- LOCK-ON: цели
		------------------------------------------------------------
		local function isValid(t)
			if not t or not t.Parent or not t:IsDescendantOf(workspace) then
				return false
			end
			local hum = t:IsA("Model") and t:FindFirstChildOfClass("Humanoid")
			if hum and hum.Health <= 0 then
				return false
			end
			return true
		end

		local function getPos(t)
			-- у мяча берём саму модель Football, а не Collider и не пивот всей модели
			local bp = Life.isBallRoot(t) and Life.ballPart(t)
			if bp then
				return bp.Position
			end
			local hrp = t:IsA("Model") and t:FindFirstChild("HumanoidRootPart")
			if hrp then
				return hrp.Position
			end
			local ok, cf = pcall(t.GetPivot, t)
			if ok then
				return cf.Position
			end
			return nil
		end

		local function targetName(t)
			if not t then
				return nil
			end
			local p = t:IsA("Model") and Players:GetPlayerFromCharacter(t)
			if p then
				return p.DisplayName
			end
			return Life.isBallRoot(t) and "мяч" or t.Name
		end

		local function gatherCandidates(mode)
			local list = {}
			if mode == "ball" then
				for _, e in ipairs(Life.getBalls()) do
					if isValid(e.inst) then
						list[#list + 1] = e.inst
					end
				end
			else
				for _, p in ipairs(Players:GetPlayers()) do
					local ch = p ~= LocalPlayer and p.Character
					if ch and isValid(ch) and ch:FindFirstChild("HumanoidRootPart") then
						list[#list + 1] = ch
					end
				end
			end
			return list
		end

		local function sortedCandidates(mode)
			local list = gatherCandidates(mode)
			if #list == 0 then
				return list
			end

			local char = LocalPlayer.Character
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local cam = workspace.CurrentCamera
			local mouse = UIS:GetMouseLocation()

			local scored = {}
			for _, t in ipairs(list) do
				local pos = getPos(t)
				local score
				if pos then
					if mode == "cursor" then
						if cam then
							local v, on = cam:WorldToViewportPoint(pos)
							if on then
								score = (Vector2.new(v.X, v.Y) - mouse).Magnitude
							end
						end
					elseif root then
						score = (pos - root.Position).Magnitude
					end
				end
				if score then
					scored[#scored + 1] = { t = t, s = score }
				end
			end
			table.sort(scored, function(a, b)
				return a.s < b.s
			end)

			local out = {}
			for i, e in ipairs(scored) do
				out[i] = e.t
			end
			return out
		end

		local function pickNearest(mode)
			return sortedCandidates(mode)[1]
		end

		local function refreshGui()
			dot.BackgroundColor3 = LO.Enabled and Color3.fromRGB(110, 200, 140) or C.Off
			local hb = LO.Hitboxes[LO.HitboxIndex]
			modeLabel.Text = "Режим: " .. MODE_LABEL[LO.Mode] .. " | " .. (hb and hb.name or "Прямо")
			if not LO.Enabled then
				targetLabel.Text = "Цель: выкл"
			else
				targetLabel.Text = "Цель: " .. (targetName(LO.Target) or "нет")
			end
		end

		------------------------------------------------------------
		-- LOCK-ON: хитбоксы (поворот УГЛОМ хитбокса)
		------------------------------------------------------------
		local function fmtNum(n)
			return tostring(math.floor(n * 100 + 0.5) / 100)
		end

		local function hbName(size)
			return string.format("Угол %s x %s x %s", fmtNum(size.X), fmtNum(size.Y), fmtNum(size.Z))
		end

		LO.Hitboxes = {
			{ name = "Прямо", size = nil },
			{ name = hbName(Vector3.new(19, 40, 18.5)), size = Vector3.new(19, 40, 18.5) },
			{ name = hbName(Vector3.new(5.75, 7.15, 7.15)), size = Vector3.new(5.75, 7.15, 7.15) },
		}

		local function wrapAngle(a)
			return (a + math.pi) % (2 * math.pi) - math.pi
		end

		-- yaw в той же системе, что и CFrame.Angles(0, yaw, 0)
		local function yawOf(dx, dz)
			return math.atan2(-dx, -dz)
		end

		-- поворот, при котором ближайший к текущему взгляду УГОЛ хитбокса смотрит на цель
		local function cornerYaw(toTargetYaw, currentYaw, size)
			local hx, hz = size.X / 2, size.Z / 2
			local best, bestDiff = toTargetYaw, math.huge
			for _, sx in ipairs({ -1, 1 }) do
				for _, sz in ipairs({ -1, 1 }) do
					local phi = yawOf(sx * hx, sz * hz)
					local candidate = toTargetYaw - phi
					local diff = math.abs(wrapAngle(candidate - currentYaw))
					if diff < bestDiff then
						bestDiff = diff
						best = candidate
					end
				end
			end
			return best
		end

		local rebuildHitboxList -- объявлена ниже (в разделе UI)

		local function setHitbox(i)
			LO.HitboxIndex = math.clamp(i, 1, #LO.Hitboxes)
			if rebuildHitboxList then
				rebuildHitboxList()
			end
			refreshGui()
		end

		local function cycleHitbox()
			setHitbox(LO.HitboxIndex % #LO.Hitboxes + 1)
		end

		local function addHitbox(x, y, z)
			local size = Vector3.new(math.max(0.1, x), math.max(0.1, y), math.max(0.1, z))
			table.insert(LO.Hitboxes, { name = hbName(size), size = size, custom = true })
			setHitbox(#LO.Hitboxes)
		end

		local function removeLastCustomHitbox()
			for i = #LO.Hitboxes, 1, -1 do
				if LO.Hitboxes[i].custom then
					table.remove(LO.Hitboxes, i)
					if LO.HitboxIndex >= i then
						LO.HitboxIndex = math.max(1, LO.HitboxIndex - 1)
					end
					setHitbox(LO.HitboxIndex)
					return
				end
			end
		end

		------------------------------------------------------------
		-- LOCK-ON: поворот персонажа / камеры
		------------------------------------------------------------
		local facing = nil -- { att, align, hum }
		local ownsAuto = false

		local function releaseFacing()
			if facing then
				if facing.align then
					facing.align:Destroy()
				end
				if facing.att then
					facing.att:Destroy()
				end
				if ownsAuto and facing.hum and facing.hum.Parent then
					Life.unlockRot(facing.hum)
				end
				facing = nil
			end
			ownsAuto = false
		end

		local function setLockEnabled(v)
			LO.Enabled = v and true or false
			LO.Target = nil
			LO.Pinned = false
			if not LO.Enabled then
				LO.Yaw = nil
				releaseFacing()
			end
			refreshGui()
		end

		local retimer, guiTimer = 1, 0

		local function setMode(m)
			LO.Mode = m
			LO.Target = nil
			LO.Pinned = false
			retimer = 1
			refreshGui()
		end

		local function nextTarget()
			if not LO.Enabled then
				return
			end
			local list = sortedCandidates(LO.Mode)
			if #list == 0 then
				LO.Target = nil
				return
			end
			local idx = table.find(list, LO.Target)
			LO.Target = list[((idx or 0) % #list) + 1]
			LO.Pinned = true
			refreshGui()
		end

		local function dropAlign()
			if facing then
				if facing.align then
					facing.align:Destroy()
				end
				if facing.att then
					facing.att:Destroy()
				end
				facing.align, facing.att = nil, nil
			end
		end

		-- ставим поворот, только если он реально отличается
		local function applyYaw(r)
			local look = r.CFrame.LookVector
			if math.abs(wrapAngle(yawOf(look.X, look.Z) - LO.Yaw)) > 0.003 or math.abs(look.Y) > 0.02 then
				r.CFrame = CFrame.new(r.Position) * CFrame.Angles(0, LO.Yaw, 0)
			end
		end

		local function holdYaw()
			if not (LO.Enabled and LO.FaceChar and LO.Yaw) then
				return
			end
			local ch = LocalPlayer.Character
			local r = ch and ch:FindFirstChild("HumanoidRootPart")
			if r then
				applyYaw(r)
			end
		end

		local function iHaveBall(char)
			local iv = char:FindFirstChild("InstanceValue")
			return iv ~= nil and iv:FindFirstChild("Possession") ~= nil
		end

		Life.track(RunService.Heartbeat:Connect(function(dt)
			if not LO.Enabled then
				LO.Yaw = nil
				return
			end

			local char = LocalPlayer.Character
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not root or not hum or hum.Health <= 0 then
				LO.Yaw = nil
				releaseFacing()
				return
			end

			-- обновление текста окошка (не каждый кадр)
			guiTimer += dt
			if guiTimer >= 0.15 then
				guiTimer = 0
				if guiShown then
					refreshGui()
				end
			end

			-- пока Auto Defence / Slide / ES наводят скилл, не перебиваем их поворот
			if Life.isCasting() then
				LO.Yaw = nil
				dropAlign()
				return
			end

			-- цель пересматриваем 5 раз в секунду: раньше Lock-On навсегда прилипал
			-- к первому найденному мячу / игроку, даже если рядом был другой
			retimer += dt
			if not isValid(LO.Target) then
				LO.Target = nil
				LO.Pinned = false
			end
			if not LO.Pinned and retimer >= (LO.Mode == "cursor" and 0.1 or 0.2) then
				retimer = 0
				local best = pickNearest(LO.Mode)
				if best and best ~= LO.Target then
					local cur = LO.Target and LO.Mode ~= "cursor" and getPos(LO.Target)
					local new = getPos(best)
					-- запас 3 студа, чтобы не прыгать между двумя равными целями
					if not cur or (cur - root.Position).Magnitude > (new - root.Position).Magnitude + 3 then
						LO.Target = best
					end
				end
			end

			-- поворот персонажа
			LO.Yaw = nil
			local tp = LO.Target and getPos(LO.Target)
			if not tp or not LO.FaceChar or (LO.Mode == "ball" and iHaveBall(char)) then
				-- цели нет, поворот выключен или мяч уже у меня (иначе крутишься вокруг своего мяча)
				releaseFacing()
				return
			end

			local d = Vector3.new(tp.X - root.Position.X, 0, tp.Z - root.Position.Z)
			if d.Magnitude <= 0.5 then
				return
			end
			if facing and facing.hum ~= hum then
				releaseFacing()
			end
			facing = facing or { hum = hum }
			if not facing.align or not facing.align.Parent then
				dropAlign()
				local att = Instance.new("Attachment")
				att.Parent = root
				local align = Instance.new("AlignOrientation")
				align.Mode = Enum.OrientationAlignmentMode.OneAttachment
				align.Attachment0 = att
				align.RigidityEnabled = true
				facing.att, facing.align = att, align
			end

			-- угол поворота: прямо на цель или углом выбранного хитбокса
			local yaw = yawOf(d.X, d.Z)
			local hb = LO.Hitboxes[LO.HitboxIndex]
			if hb and hb.size then
				local look = root.CFrame.LookVector
				yaw = cornerYaw(yaw, yawOf(look.X, look.Z), hb.size)
			end
			LO.Yaw = yaw
			facing.align.CFrame = CFrame.Angles(0, yaw, 0)
			if not facing.align.Parent then
				facing.align.Parent = root
			end
			if hum.AutoRotate then
				Life.lockRot(hum)
				ownsAuto = true
			end
			applyYaw(root)
		end))

		Life.track(LocalPlayer.CharacterAdded:Connect(function()
			facing = nil
			ownsAuto = false
			LO.Yaw = nil
		end))

		-- Shift Lock и скрипты игры каждый кадр разворачивают персонажа по камере, поэтому
		-- угол задаём ещё и последним перед отрисовкой, и прямо перед физикой
		-- (физику видят сервер и другие игроки — без этого Lock-On «не работал»)
		Life.bindRS("YokattaLockOnFace", Enum.RenderPriority.Last.Value + 1, holdYaw)
		Life.track(RunService.Stepped:Connect(holdYaw))

		-- камера: после штатной камеры игры
		Life.bindRS("YokattaLockOnCam", Enum.RenderPriority.Camera.Value + 1, function()
			if not (LO.Enabled and LO.FaceCam and LO.Target) then
				return
			end
			local cam = workspace.CurrentCamera
			local tp = cam and LO.Target.Parent and getPos(LO.Target)
			if not tp then
				return
			end
			local cf = cam.CFrame
			cam.CFrame = cf:Lerp(CFrame.lookAt(cf.Position, tp), LO.CamSmooth)
		end)


		------------------------------------------------------------
		-- БИНДЫ
		------------------------------------------------------------
		local Binds = {	-- magnetToggle и guiToggle по умолчанию не назначены
		}
		local bindButtons = {}
		local listening = nil -- { id, btn }

		local function refreshBind(id)
			local btn = bindButtons[id]
			if btn then
				btn.Text = Binds[id] and Binds[id].Name or "—"
			end
		end

		local function stopListening()
			if listening then
				refreshBind(listening.id)
				listening = nil
			end
		end

		local function makeBindRow(group, order, id, label)
			local row = create("Frame", {
				LayoutOrder = order,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = group

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = label,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row
			bindButtons[id] = btn
            			refreshBind(id)
			Persist.addId("bind/LockOn/" .. id, "bind", function() return Binds[id] end,
				function(k) Binds[id] = k; refreshBind(id) end)

			btn.MouseButton1Click:Connect(function()
				stopListening()
				listening = { id = id, btn = btn }
				btn.Text = "Нажми клавишу…"
			end)
		end

		------------------------------------------------------------
		-- UI: MAGNET
		------------------------------------------------------------
		UI.Section(h, "MAGNET")
		local magnetToggle = UI.Toggle(h, "Magnet (коллайдер мяча)", false, setMagnetEnabled)
		UI.Slider(h, "Размер коллайдера", 1, 30, Magnet.Size, 1, setMagnetSize)
		UI.Note(
			h,
			"Увеличивает «Collider» у мячей. Работает на событиях: если мяча нет или их несколько — ничего не лагает. При выключении возвращает исходный размер."
		)

		------------------------------------------------------------
		-- UI: LOCK-ON
		------------------------------------------------------------
		UI.Section(h, "LOCK-ON")
		local lockToggle = UI.Toggle(h, "Lock-On", false, setLockEnabled)
		local modeChoice = UI.Choice(h, "Режим цели", {
			{ "ball", "Мяч" },
			{ "player", "Игрок" },
			{ "cursor", "Курсор" },
		}, LO.Mode, setMode)

		------------------------------------------------------------
		-- UI: ХИТБОКС LOCK-ON
		------------------------------------------------------------
		UI.Section(h, "ХИТБОКС LOCK-ON (смотрит углом)")
		local hitboxGroup = UI.Group(h)

		rebuildHitboxList = function()
			for _, c in ipairs(hitboxGroup:GetChildren()) do
				if not c:IsA("UIListLayout") then
					c:Destroy()
				end
			end
			for i, hb in ipairs(LO.Hitboxes) do
				UI.Button(hitboxGroup, (i == LO.HitboxIndex and "● " or "○ ") .. hb.name, function()
					setHitbox(i)
				end)
			end
		end
		rebuildHitboxList()

		UI.TextInput(h, "Свой хитбокс (X Y Z)", "", "5 7 7 + Enter", function(t, enter)
			if not enter then
				return false
			end
			local nums = {}
			for n in t:gmatch("%d+%.?%d*") do
				nums[#nums + 1] = tonumber(n)
			end
			if #nums < 3 then
				return false
			end
			addHitbox(nums[1], nums[2], nums[3])
			return true
		end)
		UI.Button(h, "Удалить последний свой хитбокс", removeLastCustomHitbox)
		UI.Note(
			h,
			"Выбери хитбокс из списка или впиши свой размер (например «5.75 7.15 7.15») и нажми Enter. Персонаж повернётся так, что на цель будет смотреть угол этого хитбокса. «Прямо» — обычный поворот лицом к цели."
		)

		local settingsBtn
		local settingsGroup
		settingsBtn = UI.Button(h, "⚙ Настройки Lock-On", function()
			settingsGroup.Visible = not settingsGroup.Visible
			settingsBtn.Text = settingsGroup.Visible and "⚙ Настройки Lock-On (скрыть)" or "⚙ Настройки Lock-On"
		end)

		settingsGroup = UI.Group(h)
		settingsGroup.Visible = false

		-- бинды
		UI.Section(settingsGroup, "БИНДЫ (нажми на кнопку, затем клавишу; Esc/Backspace — очистить)")
		local bindGroup = UI.Group(settingsGroup)
		makeBindRow(bindGroup, 1, "lockToggle", "Lock-On вкл/выкл")
		makeBindRow(bindGroup, 2, "modeCycle", "Сменить режим")
		makeBindRow(bindGroup, 3, "hitboxCycle", "Сменить хитбокс")

		local extraGroup = UI.Group(settingsGroup)
		extraGroup.Visible = false
		makeBindRow(extraGroup, 1, "nextTarget", "Следующая цель")
		makeBindRow(extraGroup, 2, "magnetToggle", "Magnet вкл/выкл")
		makeBindRow(extraGroup, 3, "guiToggle", "Показать/скрыть GUI")

		local extraBtn
		extraBtn = UI.Button(settingsGroup, "+ Доп. бинды", function()
			extraGroup.Visible = not extraGroup.Visible
			extraBtn.Text = extraGroup.Visible and "− Скрыть доп. бинды" or "+ Доп. бинды"
		end)

		-- поведение
		UI.Section(settingsGroup, "ПОВЕДЕНИЕ")
		UI.Toggle(settingsGroup, "Поворачивать персонажа", true, function(v)
			LO.FaceChar = v
			if not v then
				releaseFacing()
			end
		end)
		UI.Toggle(settingsGroup, "Захват камеры", false, function(v)
			LO.FaceCam = v
		end)
		UI.Slider(settingsGroup, "Плавность камеры", 0.05, 1, LO.CamSmooth, 2, function(v)
			LO.CamSmooth = v
		end)

		-- GUI
		UI.Section(settingsGroup, "GUI LOCK-ON")
		local guiToggle = UI.Toggle(settingsGroup, "Показывать GUI", guiShown, function(v)
			guiShown = v
			Widget.Visible = v
		end)
		UI.Slider(settingsGroup, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(settingsGroup, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(settingsGroup, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(settingsGroup, "Сбросить позицию GUI", function()
			setWidgetPos(50, 12, true)
		end)
		UI.Note(
			settingsGroup,
			"GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора. Режим «Курсор» берёт игрока, ближайшего к курсору на экране."
		)

		UI.Note(
			h,
			"Lock-On: «Мяч» — ближайший мяч, «Игрок» — ближайший игрок, «Курсор» — игрок ближе всего к курсору. Персонаж разворачивается к цели (по желанию — и камера). Если цели нет, Lock-On просто ждёт."
		)

		refreshGui()

		------------------------------------------------------------
		-- ДЕЙСТВИЯ БИНДОВ + ОБРАБОТКА КЛАВИШ
		------------------------------------------------------------
		local actions = {
			lockToggle = function()
				lockToggle.Set(not lockToggle.Get())
			end,
			modeCycle = function()
				local i = table.find(MODES, LO.Mode) or 1
				modeChoice.Set(MODES[i % #MODES + 1])
			end,
			nextTarget = function()
				nextTarget()
			end,
			hitboxCycle = function()
				cycleHitbox()
			end,
			magnetToggle = function()
				magnetToggle.Set(not magnetToggle.Get())
			end,
			guiToggle = function()
				guiToggle.Set(not guiToggle.Get())
			end,
		}

		Life.track(UIS.InputBegan:Connect(function(input, gp)
			-- режим «жду клавишу для бинда»
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local id = listening.id
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						Binds[id] = nil
					elseif key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
						-- клавиша занята панелью — оставляем прежний бинд
					else
						for otherId, k in pairs(Binds) do
							if k == key and otherId ~= id then
								Binds[otherId] = nil
								refreshBind(otherId)
							end
						end
						Binds[id] = key
					end
					refreshBind(id)
				end
				return
			end

			if gp then
				return
			end
			for id, key in pairs(Binds) do
				if input.KeyCode == key and actions[id] then
					actions[id]()
					break
				end
			end
		end))
	end
end

------------------------------------------------------------
-- ВКЛАДКА ESP
------------------------------------------------------------
do
	local LocalPlayer = Players.LocalPlayer
	local h = Holders.Esp

	if h then
		UI.ClearPlaceholder(h)

		------------------------------------------------------------
		-- НАСТРОЙКИ (значения по умолчанию; меняются из панели)
		------------------------------------------------------------
		local ESP = {
			Enabled = true,
			Highlight = true,
			FillTransparency = 0.5,
			TeamColors = {
				red = Color3.fromRGB(255, 0, 0),
				blue = Color3.fromRGB(0, 120, 255),
			},
			MarkColor = Color3.fromRGB(255, 220, 0),
			Skills = true,
			SkillMaxDistance = 100, -- дальше метка со скиллами не видна
			NearShowAll = true, -- вблизи показывать ВСЕ скиллы не на КД
			NearDistance = 40,
			NearEnemyOnly = true,
		}

		local PRED = {
			Enabled = false,
			Mode = "curved", -- "lined" = Lined Prediction, "curved" = Curved Pred
			Time = 2,
			Segments = 25,
			Thickness = 0.15,
			LineColor = Color3.fromRGB(0, 255, 255),
			CurvedColor = Color3.fromRGB(255, 170, 0),
			-- только для Curved Pred
			MinTurn = 0.15, -- рад/с: слабее считаем прямой линией
			MaxTurn = 8, -- рад/с: ограничение поворота
			TurnSmooth = 0.35, -- сглаживание поворота (меньше = плавнее)
			TurnDecay = 0, -- затухание кручения (1/с)
			Bounce = 0.6, -- отскок от земли
		}

		local LAST = {
			Enabled = true,
			Radius = 1.5,
			Color = Color3.fromRGB(255, 0, 0),
			Transparency = 0.15,
		}

		local CAM = { Enabled = true, FOV = 90, MaxZoom = 200, MinZoom = 0.5 }

		local marked = {} -- [player] = true (выбран в панели)
		local BALLS = Life.ballSet -- общий список мячей для предикции и метки LastVector3

		------------------------------------------------------------
		-- ПОДСВЕТКА ИГРОКОВ + СКИЛЛЫ НАД ГОЛОВОЙ
		------------------------------------------------------------
		do
			local TEAM_FLAG = "MatchTeam"
			local HIGHLIGHT_REFRESH = 0.5
			local SKILL_REFRESH = 0.1

			local WORLD_OFFSET = Vector3.new(0, 4.5, 0)
			local WORLD_LINE_HEIGHT = 18
			local WORLD_TEXT_SIZE = 14
			local WORLD_WIDTH = 220

			local VALUES_FOLDER = "InstanceValue"
			local CHARGING_NAME = "ChargingKick"
			local FLOW_SCALE = 1 -- если поток хранится как 0..1, поставь 100
			local IGNORE_TOOLS = {}

			local DANGER_SKILLS = {
				["Exploisive Speed"] = true,
				["Explosive Speed"] = true,
				["Blackhole Trap"] = true,
				["Kaiser Impact"] = true,
				["Ignited Steal"] = true,
			}

			local SHOT_SKILLS = {
				["Death Drop"] = { flow = 65, charge = false },
				["Fire Tornado"] = { flow = 65, charge = false },
				["Big Bang Drive"] = { flow = 80, charge = false },
				["Northern Impact"] = { flow = 40, charge = false },
				["Kaiser Impact"] = { flow = 80, charge = true },
				["Canon Shot"] = { charge = true },
				["Lion Shot"] = { charge = true },
				["Dragon Drive"] = { charge = true },
				["Direct Shot"] = { charge = true },
				["Shadow Shot"] = { charge = true },
				["Shine Drive"] = { charge = true },
			}
			local SHOT_REQUIRE_EQUIPPED = true

			local STATE_MARK = { equipped = "●", charge = "◆", flow = "✦" }
			local STATE_COLORS = {
				equipped = Color3.fromRGB(230, 140, 0),
				charge = Color3.fromRGB(220, 40, 40),
				flow = Color3.fromRGB(190, 0, 255),
			}
			local DANGER_MARK = "⚠"
			local DANGER_TEXT = Color3.fromRGB(255, 80, 80)

			local function norm(name)
				return ((name:gsub("%s", "")):lower())
			end

			local function esc(s)
				return ((s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")))
			end

			local DANGER_N, SHOT_N = {}, {}
			for n in pairs(DANGER_SKILLS) do
				DANGER_N[norm(n)] = true
			end
			for n, d in pairs(SHOT_SKILLS) do
				SHOT_N[norm(n)] = d
			end

			local EXTRA_KNOWN_SKILLS = {
				"Roulette", "Elastico", "Illusion Ball", "Skystep", "Flurry Dash", "Chop Dribble",
				"Tsunami Boost", "Zero Reset Turn", "Ice Ground", "Mega Quake", "Einstaz",
				"Spinning Top", "Killer Slide", "Spiral Draw", "Running Blaze", "Spinning Cut",
			}
			local KNOWN_SKILLS = {}
			for name in pairs(DANGER_SKILLS) do
				KNOWN_SKILLS[norm(name)] = name
			end
			for name in pairs(SHOT_SKILLS) do
				KNOWN_SKILLS[norm(name)] = name
			end
			for _, name in ipairs(EXTRA_KNOWN_SKILLS) do
				KNOWN_SKILLS[norm(name)] = name
			end

			local highlights, worldGuis, memory = {}, {}, {}

			-- команда
			local function getTeamName(player)
				local mt = player:FindFirstChild(TEAM_FLAG)
				if not mt then
					return nil
				end
				local v
				if mt:IsA("ValueBase") then
					v = mt.Value
				else
					v = mt:GetAttribute("Value")
				end
				if typeof(v) == "Instance" then
					v = v.Name
				end
				if v == nil then
					return nil
				end
				return string.lower(tostring(v))
			end

			local function getTeamColor(player)
				local name = getTeamName(player)
				return name and ESP.TeamColors[name] or nil
			end

			local function isEnemy(player)
				local mine = getTeamName(LocalPlayer)
				local theirs = getTeamName(player)
				return mine ~= nil and theirs ~= nil and mine ~= theirs
			end

			local function isNearTarget(player)
				if not ESP.NearShowAll then
					return false
				end
				if ESP.NearEnemyOnly and not isEnemy(player) then
					return false
				end
				local myChar = LocalPlayer.Character
				local char = player.Character
				local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
				local hrp = char and char:FindFirstChild("HumanoidRootPart")
				if not myHrp or not hrp then
					return false
				end
				return (myHrp.Position - hrp.Position).Magnitude <= ESP.NearDistance
			end

			-- подсветка
			local function removeHighlight(player)
				local hl = highlights[player]
				if hl then
					hl:Destroy()
					highlights[player] = nil
				end
			end

			local function refreshPlayer(player)
				if not ESP.Enabled or not ESP.Highlight or player == LocalPlayer then
					removeHighlight(player)
					return
				end

				local char = player.Character
				local color = marked[player] and ESP.MarkColor or getTeamColor(player)
				if not char or not color then
					removeHighlight(player)
					return
				end

				local hl = highlights[player]
				if not hl or not hl.Parent or hl.Parent ~= char then
					if hl then
						hl:Destroy()
					end
					hl = Instance.new("Highlight")
					hl.Name = "YokattaHighlight"
					hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
					hl.OutlineColor = Color3.new(1, 1, 1)
					hl.Parent = char
					highlights[player] = hl
				end
				hl.FillColor = color
				hl.FillTransparency = ESP.FillTransparency
			end

			-- данные игрока
			local function getValuesFolder(player)
				local char = player.Character
				return char and char:FindFirstChild(VALUES_FOLDER)
			end

			local function getFlow(player)
				local char = player.Character
				local info = char and char:FindFirstChild("PlayerInfo")
				local flow = info and info:FindFirstChild("Flow")
				if not flow then
					return 0
				end
				local v
				if flow:IsA("ValueBase") then
					v = flow.Value
				else
					v = flow:GetAttribute("Value")
				end
				return (tonumber(v) or 0) * FLOW_SCALE
			end

			-- скиллы игрока без КД: { {name, equipped}, ... }
			local function collectSkills(player)
				local folder = getValuesFolder(player)
				local found = {}

				local cds = {}
				if folder then
					for _, v in ipairs(folder:GetChildren()) do
						cds[v.Name:lower()] = true
					end
				end

				local bp = player:FindFirstChild("Backpack") or player:FindFirstChildOfClass("Backpack")
				local bpVisible = false
				if bp then
					for _, child in ipairs(bp:GetChildren()) do
						if not child:IsA("LuaSourceContainer") and not child:IsA("GuiBase") then
							bpVisible = true
							if not IGNORE_TOOLS[child.Name] and found[child.Name] == nil then
								found[child.Name] = false
							end
						end
					end
				end

				local char = player.Character
				if char then
					for _, child in ipairs(char:GetChildren()) do
						if child:IsA("Tool") and not IGNORE_TOOLS[child.Name] then
							found[child.Name] = true
						end
					end
				end

				local mem = memory[player]
				if not mem then
					mem = {}
					memory[player] = mem
				end

				if bpVisible then
					table.clear(mem)
				else
					for name in pairs(found) do
						mem[name] = true
					end
					for cdName in pairs(cds) do
						local base = cdName:match("^(.+)cooldown$")
						local display = base and KNOWN_SKILLS[base]
						if display and not IGNORE_TOOLS[display] then
							mem[display] = true
						end
					end
					for name in pairs(mem) do
						if found[name] == nil then
							found[name] = false
						end
					end
				end

				local list = {}
				for name, equipped in pairs(found) do
					if cds[norm(name) .. "cooldown"] ~= true then
						table.insert(list, { name = name, equipped = equipped })
					end
				end
				table.sort(list, function(a, b)
					return a.name < b.name
				end)
				return list
			end

			local function evalState(name, equipped, charging, flow)
				local def = SHOT_N[norm(name)]
				if not def then
					return nil
				end
				local present = equipped or not SHOT_REQUIRE_EQUIPPED
				local chargeOk = (not def.charge) or charging
				if def.flow and present and chargeOk and flow >= def.flow then
					return "flow"
				end
				if def.charge and present and charging then
					return "charge"
				end
				if equipped then
					return "equipped"
				end
				return nil
			end

			-- метка над головой
			local function updateWorldSkills(player, lines)
				local gui = worldGuis[player]
				local char = player.Character
				local hrp = char and char:FindFirstChild("HumanoidRootPart")

				if not ESP.Skills or #lines == 0 or not hrp then
					if gui then
						gui.Enabled = false
					end
					return
				end

				if not gui or gui.Parent ~= hrp then
					if gui then
						gui:Destroy()
					end
					gui = Instance.new("BillboardGui")
					gui.Name = "YokattaSkillAlert"
					gui.AlwaysOnTop = true
					gui.LightInfluence = 0
					gui.StudsOffset = WORLD_OFFSET
					gui.Adornee = hrp
					gui.Parent = hrp

					local lbl = Instance.new("TextLabel")
					lbl.Name = "Text"
					lbl.Size = UDim2.new(1, 0, 1, 0)
					lbl.BackgroundTransparency = 1
					lbl.RichText = true
					lbl.Font = Enum.Font.GothamBold
					lbl.TextSize = WORLD_TEXT_SIZE
					lbl.TextColor3 = Color3.new(1, 1, 1)
					lbl.TextStrokeTransparency = 0.3
					lbl.Parent = gui
					worldGuis[player] = gui
				end

				gui.MaxDistance = math.max(ESP.SkillMaxDistance, ESP.NearDistance)
				gui.Enabled = true
				gui.Size = UDim2.fromOffset(WORLD_WIDTH, WORLD_LINE_HEIGHT * #lines + 4)
				gui.Text.Text = table.concat(lines, "\n")
			end

			local function updateSkills(player)
				if player == LocalPlayer or not (ESP.Enabled and ESP.Skills) then
					updateWorldSkills(player, {})
					return
				end

				local folder = getValuesFolder(player)
				local charging = folder ~= nil and folder:FindFirstChild(CHARGING_NAME) ~= nil
				local flow = getFlow(player)
				local showAll = isNearTarget(player)
				local worldLines = {}

				for _, s in ipairs(collectSkills(player)) do
					local state = evalState(s.name, s.equipped, charging, flow)
					local danger = DANGER_N[norm(s.name)] == true
					local charged = state == "charge" or state == "flow"

					if danger or charged or showAll then
						local color
						if charged then
							color = STATE_COLORS[state]
						elseif danger then
							color = DANGER_TEXT
						else
							color = Color3.new(1, 1, 1)
						end
						local prefix = (danger and (DANGER_MARK .. " ") or "")
							.. (charged and (STATE_MARK[state] .. " ") or "")
						table.insert(
							worldLines,
							string.format('<font color="#%s">%s%s</font>', color:ToHex(), prefix, esc(s.name))
						)
					end
				end

				updateWorldSkills(player, worldLines)
			end

			function ESP.RefreshHighlights()
				for _, p in ipairs(Players:GetPlayers()) do
					refreshPlayer(p)
				end
			end

			function ESP.RefreshPlayer(p)
				refreshPlayer(p)
			end

			function ESP.RefreshAll()
				for _, p in ipairs(Players:GetPlayers()) do
					refreshPlayer(p)
					updateSkills(p)
				end
			end

			ESP.GetTeamName = getTeamName
            ESP.GetSkills = collectSkills

			-- подписки
			local function hookPlayer(player)
				if player == LocalPlayer then
					return
				end

				refreshPlayer(player)

				Life.track(player.CharacterAdded:Connect(function()
					task.wait()
					refreshPlayer(player)
					updateSkills(player)
				end))

				local function hookTeam(obj)
					if obj.Name ~= TEAM_FLAG then
						return
					end
					refreshPlayer(player)
					if obj:IsA("ValueBase") then
						obj.Changed:Connect(function()
							refreshPlayer(player)
						end)
					end
					obj.AttributeChanged:Connect(function()
						refreshPlayer(player)
					end)
				end

				Life.track(player.ChildAdded:Connect(hookTeam))
				local existing = player:FindFirstChild(TEAM_FLAG)
				if existing then
					hookTeam(existing)
				end
			end

			for _, p in ipairs(Players:GetPlayers()) do
				hookPlayer(p)
			end
			Life.track(Players.PlayerAdded:Connect(hookPlayer))

			Life.track(Players.PlayerRemoving:Connect(function(p)
				memory[p] = nil
				marked[p] = nil
				removeHighlight(p)
				local g = worldGuis[p]
				if g then
					g:Destroy()
					worldGuis[p] = nil
				end
			end))

			local skillTimer, hlTimer = 0, 0
			Life.track(RunService.Heartbeat:Connect(function(dt)
				if not ESP.Enabled then
					return
				end
				skillTimer += dt
				hlTimer += dt

				if skillTimer >= SKILL_REFRESH then
					skillTimer = 0
					if ESP.Skills then
						for _, p in ipairs(Players:GetPlayers()) do
							updateSkills(p)
						end
					end
				end

				if hlTimer >= HIGHLIGHT_REFRESH then
					hlTimer = 0
					for _, p in ipairs(Players:GetPlayers()) do
						refreshPlayer(p)
					end
				end
			end))
		end

		------------------------------------------------------------
-- ПАТЧ 1 из 2. ЗАМЕНИ целиком блок
--   "ПРЕДИКЦИЯ МЯЧА: Lined Prediction / Curved Pred"
-- (от строки `do` с `local SEARCH_INTERVAL = 0.5` и до его `end`,
--  перед блоком "МЕТКА LastVector3") на код ниже.
-- Нового: красная часть линии ниже заданной высоты + таймер до неё.
------------------------------------------------------------
do
	local SEARCH_INTERVAL = 0.5
	local SUBSTEPS = 5
	local HIST_TIME = 0.30
	local MIN_SAMPLES = 5
	local MIN_SPAN = 0.12
	local MIN_HSPEED = 10

	-- новые настройки красной зоны
	PRED.ZoneEnabled = true -- красная часть + таймер
	PRED.ZoneTimer = true -- показывать таймер
	PRED.ZoneHeight = 47.5 -- высота зоны (студы)
	PRED.ZoneFromGround = true -- true: высота от земли, false: абсолютная Y
	PRED.ZoneColor = Color3.fromRGB(255, 40, 40)

	do
		local old = workspace:FindFirstChild("YokattaPrediction")
		if old then
			old:Destroy()
		end
	end
	local folder = Instance.new("Folder")
	folder.Name = "YokattaPrediction"
	folder.Parent = workspace

	local lines = {}
	local redLines = {}
	local connection, target
	local lastSearch = 0
	local linesVisible = false
	local curvedShown = false
	local hist = setmetatable({}, { __mode = "k" })
	local turnSmooth = setmetatable({}, { __mode = "k" })

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local floorCache = { t = -1, obj = nil, y = nil }

	-- таймер у начала красной зоны
	local timerPart = Instance.new("Part")
	timerPart.Name = "ZoneTimerAnchor"
	timerPart.Size = Vector3.new(0.2, 0.2, 0.2)
	timerPart.Anchored = true
	timerPart.CanCollide = false
	timerPart.CanQuery = false
	timerPart.CanTouch = false
	timerPart.CastShadow = false
	timerPart.Transparency = 1
	timerPart.Parent = folder

	local timerGui = Instance.new("BillboardGui")
	timerGui.Size = UDim2.fromOffset(90, 24)
	timerGui.StudsOffset = Vector3.new(0, 2.5, 0)
	timerGui.AlwaysOnTop = true
	timerGui.LightInfluence = 0
	timerGui.Adornee = timerPart
	timerGui.Enabled = false
	timerGui.Parent = timerPart

	local timerLabel = Instance.new("TextLabel")
	timerLabel.Size = UDim2.fromScale(1, 1)
	timerLabel.BackgroundTransparency = 1
	timerLabel.Font = Enum.Font.GothamBold
	timerLabel.TextSize = 16
	timerLabel.TextColor3 = PRED.ZoneColor
	timerLabel.TextStrokeTransparency = 0.2
	timerLabel.Text = ""
	timerLabel.Parent = timerGui

	local function currentColor()
		return curvedShown and PRED.CurvedColor or PRED.LineColor
	end

	local function newLinePart(color)
		local line = Instance.new("Part")
		line.Anchored = true
		line.CanCollide = false
		line.CanQuery = false
		line.CanTouch = false
		line.CastShadow = false
		line.Material = Enum.Material.Neon
		line.Color = color
		line.Size = Vector3.new(PRED.Thickness, PRED.Thickness, 1)
		line.Transparency = 1
		line.Parent = folder
		return line
	end

	local function buildLines()
		for _, l in ipairs(lines) do
			l:Destroy()
		end
		for _, l in ipairs(redLines) do
			l:Destroy()
		end
		table.clear(lines)
		table.clear(redLines)
		for i = 1, PRED.Segments do
			lines[i] = newLinePart(currentColor())
			redLines[i] = newLinePart(PRED.ZoneColor)
		end
		linesVisible = false
	end
	buildLines()

	local function showLines(state)
		if linesVisible == state then
			return
		end
		linesVisible = state
		if not state then
			for _, line in ipairs(lines) do
				line.Transparency = 1
			end
			for _, line in ipairs(redLines) do
				line.Transparency = 1
			end
			timerGui.Enabled = false
		end
		-- при state = true прозрачность каждого сегмента выставляет frame()
	end

	local function setCurvedColor(curved)
		if curvedShown == curved then
			return
		end
		curvedShown = curved
		for _, line in ipairs(lines) do
			line.Color = currentColor()
		end
	end

	local function getClosestBall()
		local character = LocalPlayer.Character
		local hrp = character and character:FindFirstChild("HumanoidRootPart")
		if not hrp then
			return nil
		end
		local closest, shortest = nil, math.huge
		for _, e in ipairs(Life.getBalls()) do
			local d = (hrp.Position - e.part.Position).Magnitude
			if d < shortest then
				shortest = d
				closest = e.part
			end
		end
		return closest
	end

	-- ставит сегмент; если он нулевой длины, прячет
	local function setSeg(part, startPos, endPos)
		local distance = (startPos - endPos).Magnitude
		if distance < 0.001 then
			part.Transparency = 1
			return
		end
		part.Transparency = 0
		part.Size = Vector3.new(PRED.Thickness, PRED.Thickness, distance)
		part.CFrame = CFrame.lookAt((startPos + endPos) / 2, endPos)
	end

	-- ===== Lined Prediction =====
	local function simulateLined(obj)
		local startPos = obj.Position
		local velocity = obj.AssemblyLinearVelocity
		local gravity = workspace.Gravity
		local pts = { startPos }
		for i = 1, PRED.Segments do
			local t = (i / PRED.Segments) * PRED.Time
			pts[i + 1] = startPos + velocity * t + Vector3.new(0, -0.5 * gravity * t * t, 0)
		end
		return pts
	end

	-- ===== Curved Pred =====
	local function sampleBalls()
		local now = os.clock()
		for _, e in ipairs(Life.getBalls()) do
			local obj = e.part
			local hs = hist[obj]
			if not hs then
				hs = {}
				hist[obj] = hs
			end
			hs[#hs + 1] = { t = now, p = obj.Position }
			while #hs > 2 and now - hs[1].t > HIST_TIME do
				table.remove(hs, 1)
			end
		end
	end

	local function getFloor(obj)
		local now = os.clock()
		if floorCache.obj == obj and floorCache.y and now - floorCache.t < 0.1 then
			return floorCache.y
		end

		local ignore = { folder, obj }
		local marks = workspace:FindFirstChild("YokattaLastMarks")
		if marks then
			ignore[#ignore + 1] = marks
		end
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr.Character then
				ignore[#ignore + 1] = plr.Character
			end
		end
		rayParams.FilterDescendantsInstances = ignore

		local radius = math.max(obj.Size.X, obj.Size.Y, obj.Size.Z) / 2
		local res = workspace:Raycast(obj.Position, Vector3.new(0, -300, 0), rayParams)
		local y = (res and res.Position.Y or (obj.Position.Y - 3000)) + radius

		floorCache.t, floorCache.obj, floorCache.y = now, obj, y
		return y
	end

	local function estimate(obj, floorY)
		local gravity = workspace.Gravity
		local hs = hist[obj]
		local fallback = obj.AssemblyLinearVelocity
		if not hs or #hs < MIN_SAMPLES then
			return fallback, 0
		end

		local first, last = hs[1], hs[#hs]
		if last.t - first.t < MIN_SPAN then
			return fallback, 0
		end

		local midT = (first.t + last.t) / 2
		local mid = hs[1]
		for _, s in ipairs(hs) do
			if math.abs(s.t - midT) < math.abs(mid.t - midT) then
				mid = s
			end
		end
		local d1, d2 = mid.t - first.t, last.t - mid.t
		if d1 < 0.03 or d2 < 0.03 then
			return fallback, 0
		end

		local v1 = (mid.p - first.p) / d1
		local v2 = (last.p - mid.p) / d2
		local tc1, tc2 = (first.t + mid.t) / 2, (mid.t + last.t) / 2

		local h1 = Vector3.new(v1.X, 0, v1.Z)
		local h2 = Vector3.new(v2.X, 0, v2.Z)

		local omega = 0
		if h1.Magnitude > MIN_HSPEED and h2.Magnitude > MIN_HSPEED then
			local ang = math.atan2(h1.Z * h2.X - h1.X * h2.Z, h1.X * h2.X + h1.Z * h2.Z)
			omega = ang / (tc2 - tc1)
		end

		local prev = turnSmooth[obj] or 0
		omega = prev + (omega - prev) * PRED.TurnSmooth
		turnSmooth[obj] = omega
		if math.abs(omega) < PRED.MinTurn then
			omega = 0
		end
		omega = math.clamp(omega, -PRED.MaxTurn, PRED.MaxTurn)

		local lag = last.t - tc2
		local hv = CFrame.Angles(0, omega * lag, 0) * h2
		local vy = v2.Y - gravity * lag

		local onGround = obj.Position.Y - floorY < 0.3
		if onGround and math.abs(v2.Y) < 3 then
			vy = 0
		end

		return Vector3.new(hv.X, vy, hv.Z), omega
	end

	local function simulateCurved(obj, v, omega, floorY)
		local gravity = workspace.Gravity
		local step = (PRED.Time / PRED.Segments) / SUBSTEPS
		local pos = obj.Position
		local pts = { pos }
		local t = 0

		for i = 1, PRED.Segments do
			for _ = 1, SUBSTEPS do
				local vx, vz, vy = v.X, v.Z, v.Y

				if omega ~= 0 then
					local a = omega * math.exp(-PRED.TurnDecay * t) * step
					local c, s = math.cos(a), math.sin(a)
					vx, vz = vx * c + vz * s, -vx * s + vz * c
				end

				local airborne = pos.Y > floorY + 0.05 or vy > 1
				if airborne then
					vy -= gravity * step
				end

				v = Vector3.new(vx, vy, vz)
				pos = pos + v * step

				if pos.Y < floorY then
					pos = Vector3.new(pos.X, floorY, pos.Z)
					if v.Y < -3 then
						v = Vector3.new(v.X, -v.Y * PRED.Bounce, v.Z)
					else
						v = Vector3.new(v.X, 0, v.Z)
					end
				end
				t += step
			end
			pts[i + 1] = pos
		end
		return pts
	end

	-- ===== красная зона + таймер =====
	local function drawLines(pts)
		local zoneOn = PRED.ZoneEnabled
		local limit
		if zoneOn then
			local base = 0
			if PRED.ZoneFromGround then
				local r = math.max(target.Size.X, target.Size.Y, target.Size.Z) / 2
				base = getFloor(target) - r
			end
			limit = base + PRED.ZoneHeight
		end

		local entryPos, entryTime

		for i, line in ipairs(lines) do
			local a, b = pts[i], pts[i + 1]
			local red = redLines[i]
			if not a or not b then
				line.Transparency = 1
				red.Transparency = 1
			elseif not zoneOn then
				setSeg(line, a, b)
				red.Transparency = 1
			else
				local aBelow, bBelow = a.Y < limit, b.Y < limit
				if aBelow and bBelow then
					line.Transparency = 1
					setSeg(red, a, b)
				elseif not aBelow and not bBelow then
					setSeg(line, a, b)
					red.Transparency = 1
				else
					local t = (limit - a.Y) / (b.Y - a.Y)
					local c = a:Lerp(b, t)
					if aBelow then
						-- выходит из зоны вверх
						setSeg(red, a, c)
						setSeg(line, c, b)
					else
						-- входит в зону сверху
						setSeg(line, a, c)
						setSeg(red, c, b)
						if not entryPos then
							entryPos = c
							entryTime = ((i - 1) + t) / PRED.Segments * PRED.Time
						end
					end
				end
			end
		end

		if zoneOn and PRED.ZoneTimer and entryPos then
			timerPart.Position = entryPos
			timerLabel.Text = Look.T(string.format("%.2f с", entryTime))
			timerLabel.TextColor3 = PRED.ZoneColor
			timerGui.Enabled = true
		else
			timerGui.Enabled = false
		end
	end

	-- ===== кадр =====
	local function frame()
		local curved = PRED.Mode == "curved"
		if curved then
			sampleBalls()
		end

		if not target or not target.Parent then
			target = nil
			showLines(false)

			local now = os.clock()
			if now - lastSearch < SEARCH_INTERVAL then
				return
			end
			lastSearch = now

			target = getClosestBall()
			if not target then
				return
			end
		end

		linesVisible = true

		local pts
		if curved then
			local floorY = getFloor(target)
			local v, omega = estimate(target, floorY)
			setCurvedColor(omega ~= 0)
			pts = simulateCurved(target, v, omega, floorY)
		else
			setCurvedColor(false)
			pts = simulateLined(target)
		end

		drawLines(pts)
	end

	-- ===== API для панели =====
	function PRED.SetEnabled(v)
		PRED.Enabled = v and true or false
		if PRED.Enabled then
			if connection then
				return
			end
			target = getClosestBall()
			connection = Life.track(RunService.RenderStepped:Connect(frame))
		else
			if connection then
				connection:Disconnect()
				connection = nil
			end
			target = nil
			table.clear(turnSmooth)
			showLines(false)
		end
	end

	function PRED.Rebuild()
		buildLines()
	end

	function PRED.ApplyColors()
		for _, line in ipairs(lines) do
			line.Color = currentColor()
		end
	end

	function PRED.ApplyZone()
		for _, line in ipairs(redLines) do
			line.Color = PRED.ZoneColor
		end
		timerLabel.TextColor3 = PRED.ZoneColor
	end

	function PRED.OnModeChanged()
		table.clear(turnSmooth)
		curvedShown = false
		PRED.ApplyColors()
	end
end

		------------------------------------------------------------
		-- МЕТКА LastVector3 МЯЧА (красная сфера, видна сквозь стены)
		-- путь: <мяч> -> InstanceValue -> LastVector3 (.Value)
		------------------------------------------------------------
		do
			local LAST_FOLDER = "InstanceValue"
			local LAST_NAME = "LastVector3"

			do
				local old = workspace:FindFirstChild("YokattaLastMarks")
				if old then
					old:Destroy()
				end
			end
			local folder = Instance.new("Folder")
			folder.Name = "YokattaLastMarks"
			folder.Parent = workspace

			local marks = {} -- [ball] = { part, adorn }

			local function readLastVector(ball)
				local iv = ball:FindFirstChild(LAST_FOLDER)
				local obj = iv and iv:FindFirstChild(LAST_NAME)
				if not obj then
					return nil
				end
				local ok, v = pcall(function()
					if obj:IsA("ValueBase") then
						return obj.Value
					end
					return obj:GetAttribute("Value")
				end)
				if not ok then
					return nil
				end
				if typeof(v) == "Vector3" then
					return v
				end
				if typeof(v) == "CFrame" then
					return v.Position
				end
				return nil
			end

			local function getMark(ball)
				local m = marks[ball]
				if m and m.part.Parent then
					return m
				end

				local part = Instance.new("Part")
				part.Name = "LastVector3Mark"
				part.Shape = Enum.PartType.Ball
				part.Size = Vector3.new(LAST.Radius * 2, LAST.Radius * 2, LAST.Radius * 2)
				part.Anchored = true
				part.CanCollide = false
				part.CanQuery = false
				part.CanTouch = false
				part.CastShadow = false
				part.Material = Enum.Material.Neon
				part.Color = LAST.Color
				part.Transparency = 1
				part.Parent = folder

				local adorn = Instance.new("SphereHandleAdornment")
				adorn.Adornee = part
				adorn.Radius = LAST.Radius
				adorn.Color3 = LAST.Color
				adorn.Transparency = LAST.Transparency
				adorn.AlwaysOnTop = true
				adorn.ZIndex = 5
				adorn.Visible = false
				adorn.Parent = part

				m = { part = part, adorn = adorn }
				marks[ball] = m
				return m
			end

			function LAST.Hide()
				for _, m in pairs(marks) do
					m.part.Transparency = 1
					m.adorn.Visible = false
				end
			end

			function LAST.Restyle()
				for _, m in pairs(marks) do
					m.part.Size = Vector3.new(LAST.Radius * 2, LAST.Radius * 2, LAST.Radius * 2)
					m.part.Color = LAST.Color
					m.adorn.Radius = LAST.Radius
					m.adorn.Color3 = LAST.Color
				end
			end

			Life.track(RunService.RenderStepped:Connect(function()
				for ball, m in pairs(marks) do
					if not BALLS[ball] or not ball.Parent then
						m.part:Destroy()
						marks[ball] = nil
					end
				end

				if not LAST.Enabled then
					return
				end

				for ball in pairs(BALLS) do
					if ball.Parent then
						local pos = readLastVector(ball)
						if pos and pos.Magnitude > 0.01 then
							local m = getMark(ball)
							m.part.Position = pos
							m.part.Transparency = LAST.Transparency
							m.adorn.Visible = true
						else
							local m = marks[ball]
							if m then
								m.part.Transparency = 1
								m.adorn.Visible = false
							end
						end
					end
				end
			end))
		end

		------------------------------------------------------------
		-- КАМЕРА: FOV и дистанция зума (вкл/выкл переключателем в панели)
		------------------------------------------------------------
		do
			local camera = workspace.CurrentCamera
			local original = {
				maxZoom = LocalPlayer.CameraMaxZoomDistance,
				minZoom = LocalPlayer.CameraMinZoomDistance,
				fov = camera.FieldOfView,
			}

			local function apply()
				camera = workspace.CurrentCamera
				LocalPlayer.CameraMaxZoomDistance = CAM.MaxZoom
				LocalPlayer.CameraMinZoomDistance = math.min(CAM.MinZoom, CAM.MaxZoom)
				camera.FieldOfView = CAM.FOV
			end

			local function restore()
				camera = workspace.CurrentCamera
				LocalPlayer.CameraMaxZoomDistance = original.maxZoom
				LocalPlayer.CameraMinZoomDistance = original.minZoom
				camera.FieldOfView = original.fov
			end

			-- применяем каждый кадр: игра может сбрасывать значения
			Life.track(RunService.RenderStepped:Connect(function()
				if CAM.Enabled then
					apply()
				end
			end))

			function CAM.Set(v)
				CAM.Enabled = v and true or false
				if CAM.Enabled then
					apply()
				else
					restore()
				end
			end
		end

		------------------------------------------------------------
-- МЕТКА-КОШКА НАД ВЫБРАННЫМИ ИГРОКАМИ
------------------------------------------------------------
local CATMARK = {
	Enabled = true,
	Color = Color3.fromRGB(255, 220, 0),
	Size = 48, -- пикселей
	Height = 7.5, -- студов над HumanoidRootPart
}

do
	local guis = {} -- [player] = { gui = BillboardGui, tint = { Frame, ... } }
	local OUT = Color3.fromRGB(60, 20, 70)

	local function buildCat(root)
		local tint = {}

		for _, side in ipairs({ -1, 1 }) do
			local x = 0.5 + side * 0.3
			local ear = create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(x, 0.2),
				Size = UDim2.fromScale(0.28, 0.28),
				Rotation = 45,
				BackgroundColor3 = CATMARK.Color,
				ZIndex = 1,
			}, { corner(UDim.new(0, 3)), stroke(2, OUT) })
			ear.Parent = root
			tint[#tint + 1] = ear

			create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(x, 0.22),
				Size = UDim2.fromScale(0.14, 0.14),
				Rotation = 45,
				BackgroundColor3 = C.Blush,
				ZIndex = 2,
			}, { corner(UDim.new(0, 2)) }).Parent = root
		end

		local head = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.58),
			Size = UDim2.fromScale(0.92, 0.72),
			BackgroundColor3 = CATMARK.Color,
			ZIndex = 3,
		}, { round(), stroke(2, OUT) })
		head.Parent = root
		tint[#tint + 1] = head

		-- полоски на лбу
		for i = -1, 1 do
			create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.fromScale(0.5 + i * 0.1, 0.04),
				Size = UDim2.fromScale(0.04, 0.14),
				BackgroundColor3 = OUT,
				BackgroundTransparency = 0.35,
				BorderSizePixel = 0,
				ZIndex = 4,
			}, { round() }).Parent = head
		end

		-- глаза
		for _, x in ipairs({ 0.3, 0.7 }) do
			local eye = create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(x, 0.48),
				Size = UDim2.fromScale(0.14, 0.3),
				BackgroundColor3 = OUT,
				ZIndex = 4,
			}, { round() })
			eye.Parent = head
			create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.62, 0.3),
				Size = UDim2.fromScale(0.45, 0.28),
				BackgroundColor3 = Color3.new(1, 1, 1),
				ZIndex = 5,
			}, { round() }).Parent = eye
		end

		-- щёчки
		for _, x in ipairs({ 0.14, 0.86 }) do
			create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(x, 0.68),
				Size = UDim2.fromScale(0.14, 0.18),
				BackgroundColor3 = C.Blush,
				BackgroundTransparency = 0.35,
				ZIndex = 4,
			}, { round() }).Parent = head
		end

		-- носик
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.64),
			Size = UDim2.fromScale(0.09, 0.09),
			BackgroundColor3 = Color3.fromRGB(233, 110, 150),
			ZIndex = 5,
		}, { round() }).Parent = head

		-- ротик
		create("TextLabel", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.8),
			Size = UDim2.fromScale(0.26, 0.2),
			BackgroundTransparency = 1,
			Text = "ω",
			TextScaled = true,
			TextColor3 = OUT,
			Font = Enum.Font.GothamBold,
			ZIndex = 5,
		}).Parent = head

		-- усики
		for _, side in ipairs({ -1, 1 }) do
			for k = -1, 1 do
				create("Frame", {
					AnchorPoint = Vector2.new(side == -1 and 1 or 0, 0.5),
					Position = UDim2.fromScale(side == -1 and 0.06 or 0.94, 0.66 + k * 0.07),
					Size = UDim2.new(0.16, 0, 0, 2),
					Rotation = side * k * 12,
					BackgroundColor3 = OUT,
					BorderSizePixel = 0,
					ZIndex = 4,
				}).Parent = head
			end
		end

		-- ошейник с бубенчиком
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.92),
			Size = UDim2.fromScale(0.5, 0.08),
			BackgroundColor3 = Color3.fromRGB(226, 60, 90),
			ZIndex = 6,
		}, { round(), stroke(1, OUT) }).Parent = root
		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.96),
			Size = UDim2.fromScale(0.1, 0.1),
			BackgroundColor3 = C.Gold,
			ZIndex = 7,
		}, { round(), stroke(1, OUT) }).Parent = root

		return tint
	end

	local function createCat(hrp)
		local gui = Instance.new("BillboardGui")
		gui.Name = "YokattaCatMark"
		gui.AlwaysOnTop = true
		gui.LightInfluence = 0
		gui.Adornee = hrp
		gui.Size = UDim2.fromOffset(CATMARK.Size, CATMARK.Size)
		gui.StudsOffset = Vector3.new(0, CATMARK.Height, 0)
		gui.Parent = hrp

		local root = create("Frame", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
		})
		root.Parent = gui

		return { gui = gui, tint = buildCat(root) }
	end

	local function removeCat(p)
		local g = guis[p]
		if g then
			g.gui:Destroy()
			guis[p] = nil
		end
	end

	local function updateCat(p)
		if p == LocalPlayer or not (ESP.Enabled and CATMARK.Enabled and marked[p]) then
			removeCat(p)
			return
		end
		local char = p.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		if not hrp then
			removeCat(p)
			return
		end

		local g = guis[p]
		if not g or g.gui.Parent ~= hrp then
			removeCat(p)
			g = createCat(hrp)
			guis[p] = g
		end

		g.gui.Size = UDim2.fromOffset(CATMARK.Size, CATMARK.Size)
		g.gui.StudsOffset = Vector3.new(0, CATMARK.Height, 0)
		for _, f in ipairs(g.tint) do
			f.BackgroundColor3 = CATMARK.Color
		end
	end

	function CATMARK.RefreshPlayer(p)
		updateCat(p)
	end

	function CATMARK.RefreshAll()
		for _, p in ipairs(Players:GetPlayers()) do
			updateCat(p)
		end
	end

	Life.track(Players.PlayerRemoving:Connect(removeCat))

	-- подхватывает респауны, включение/выключение Esp и т.п.
	local timer = 0
	Life.track(RunService.Heartbeat:Connect(function(dt)
		timer += dt
		if timer >= 0.2 then
			timer = 0
			CATMARK.RefreshAll()
		end
	end))
end

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ (цвет, бинд, широкий выбор)
		------------------------------------------------------------
		local binds = {} -- [id] = { Key, render }
		local listening = nil -- { obj, render }

		-- строка-карточка внутри собственной группы (чтобы не ломать порядок в списке)
		local function customRow(holder, height)
			local g = UI.Group(holder)
			local f = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, height),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			f.Parent = g
			return f, g
		end

		local function rowLabel(row, text, rightPad)
			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -rightPad, 1, 0),
				BackgroundTransparency = 1,
				Text = text,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row
		end

		-- выбор цвета: кликни по квадрату -> три слайдера R/G/B
		local function colorRow(holder, text, default, callback)
			local wrap = UI.Group(holder)
            			wrap:SetAttribute("PName", text)
			local header = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			header.Parent = wrap
			rowLabel(header, text, 100)

			local swatch = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(64, 26),
				BackgroundColor3 = default,
				Text = "",
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)), stroke(2, C.Outline) })
			swatch.Parent = header

			local sub = UI.Group(wrap)
			sub.Visible = false

			local cur = {
				r = math.floor(default.R * 255 + 0.5),
				g = math.floor(default.G * 255 + 0.5),
				b = math.floor(default.B * 255 + 0.5),
			}
			local function apply()
				local col = Color3.fromRGB(cur.r, cur.g, cur.b)
				swatch.BackgroundColor3 = col
				if callback then
					callback(col)
				end
			end
			for _, ch in ipairs({ { "r", "R (красный)" }, { "g", "G (зелёный)" }, { "b", "B (синий)" } }) do
				UI.Slider(sub, ch[2], 0, 255, cur[ch[1]], 0, function(v)
					cur[ch[1]] = math.clamp(math.floor(v + 0.5), 0, 255)
					apply()
				end)
			end

			swatch.MouseButton1Click:Connect(function()
				sub.Visible = not sub.Visible
			end)
		end

		-- широкий выбор из нескольких вариантов (для длинных названий)
		local function wideChoice(holder, text, options, default, callback)
			local row = customRow(holder, 44)
			rowLabel(row, text, #options * 132 + 20)

			local box = create("Frame", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(#options * 132 - 4, 28),
				BackgroundTransparency = 1,
			}, {
				create("UIListLayout", {
					FillDirection = Enum.FillDirection.Horizontal,
					Padding = UDim.new(0, 4),
					SortOrder = Enum.SortOrder.LayoutOrder,
				}),
			})
			box.Parent = row

			local current = default
			local buttons = {}
			local function render()
				for value, btn in pairs(buttons) do
					local on = value == current
					tween(btn, {
						BackgroundColor3 = on and C.AccentStrong or C.Sidebar,
						TextColor3 = on and Color3.new(1, 1, 1) or C.TextMid,
					}, 0.15)
				end
			end

			for i, opt in ipairs(options) do
				local btn = create("TextButton", {
					LayoutOrder = i,
					Size = UDim2.fromOffset(128, 28),
					BackgroundColor3 = C.Sidebar,
					Text = opt[2],
					TextColor3 = C.TextMid,
					Font = Enum.Font.GothamBold,
					TextSize = 12,
					AutoButtonColor = false,
				}, { corner(UDim.new(0, 8)) })
				btn.Parent = box
				buttons[opt[1]] = btn
				btn.MouseButton1Click:Connect(function()
					if current == opt[1] then
						return
					end
					current = opt[1]
					render()
					if callback then
						callback(current)
					end
				end)
			end
			render()
            			Persist.add(holder, text, "choice", function() return current end, function(v)
				if v ~= current then
					current = v
					render()
					if callback then callback(current) end
				end
			end)
		end

		-- строка бинда: клик -> нажми клавишу (Esc/Backspace — очистить)
		local function bindRow(holder, id, text, default)
			local row = customRow(holder, 40)
			rowLabel(row, text, 140)

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row

			local obj = { Key = default }
			obj.render = function()
				btn.Text = obj.Key and obj.Key.Name or "—"
			end
			obj.render()

			btn.MouseButton1Click:Connect(function()
				if listening and listening.obj ~= obj then
					listening.render()
				end
				listening = { obj = obj, render = obj.render }
				btn.Text = "Нажми клавишу…"
			end)
            			Persist.addId("bind/Esp/" .. id, "bind", function() return obj.Key end,
				function(k) obj.Key = k; obj.render() end)
			binds[id] = obj
			return obj
		end

		------------------------------------------------------------
		-- UI: ESP / ЦВЕТА
		------------------------------------------------------------
		UI.Section(h, "ESP")
		local masterToggle = UI.Toggle(h, "Esp (подсветка + скиллы)", ESP.Enabled, function(v)
			ESP.Enabled = v
			ESP.RefreshAll()
		end)
		UI.Toggle(h, "Подсветка игроков", ESP.Highlight, function(v)
			ESP.Highlight = v
			ESP.RefreshHighlights()
		end)
		UI.Slider(h, "Прозрачность заливки", 0, 1, ESP.FillTransparency, 2, function(v)
			ESP.FillTransparency = v
			ESP.RefreshHighlights()
		end)
		colorRow(h, "Цвет красной команды", ESP.TeamColors.red, function(c)
			ESP.TeamColors.red = c
			ESP.RefreshHighlights()
		end)
		colorRow(h, "Цвет синей команды", ESP.TeamColors.blue, function(c)
			ESP.TeamColors.blue = c
			ESP.RefreshHighlights()
		end)
		colorRow(h, "Цвет выбранных игроков", ESP.MarkColor, function(c)
			ESP.MarkColor = c
			ESP.RefreshHighlights()
		end)

		------------------------------------------------------------
		-- UI: ИГРОКИ (выбор прямо в панели)
		------------------------------------------------------------
		UI.Section(h, "ИГРОКИ")
UI.Note(h, "Включи игрока — он подсветится цветом выбранных игроков и над ним появится кошка. Под именем видны команда и скиллы (● — в руках).")
local playersGroup = UI.Group(h)
local playerRows = {}

local function teamInfo(p)
	local name = ESP.GetTeamName(p)
	if not name then
		return "Команда: —", C.TextMid
	end
	return "Команда: " .. name, ESP.TeamColors[name] or C.TextMid
end

local function skillsInfo(p)
	local ok, list = pcall(ESP.GetSkills, p)
	if not ok or not list or #list == 0 then
		return "Скиллы: —"
	end
	local names = {}
	for _, s in ipairs(list) do
		names[#names + 1] = (s.equipped and "● " or "") .. s.name
	end
	return "Скиллы: " .. table.concat(names, ", ")
end

local function addPlayerRow(p)
	if p == LocalPlayer or playerRows[p] then
		return
	end
	local g = UI.Group(playersGroup)

	local row = create("Frame", {
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.Card,
		BorderSizePixel = 0,
	}, {
		corner(UDim.new(0, 10)),
		create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
	})
	row.Parent = g

	local info = create("Frame", {
		Size = UDim2.new(1, -70, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
	}, {
		create("UIPadding", {
			PaddingTop = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
			PaddingLeft = UDim.new(0, 14),
		}),
		create("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }),
	})
	info.Parent = row

	create("TextLabel", {
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 20),
		BackgroundTransparency = 1,
		Text = p.DisplayName,
		TextColor3 = C.TextDark,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
	}).Parent = info

	local teamLbl = create("TextLabel", {
		LayoutOrder = 2,
		Size = UDim2.new(1, 0, 0, 16),
		BackgroundTransparency = 1,
		Text = "",
		TextColor3 = C.TextMid,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
	})
	teamLbl.Parent = info

	local skillsLbl = create("TextLabel", {
		LayoutOrder = 3,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Text = "",
		TextWrapped = true,
		TextColor3 = C.TextMid,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
	})
	skillsLbl.Parent = info

	-- переключатель справа
	local track = create("TextButton", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 10),
		Size = UDim2.fromOffset(44, 22),
		BackgroundColor3 = C.TrackOff,
		Text = "",
		AutoButtonColor = false,
	}, { round() })
	track.Parent = row

	local knob = create("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 3, 0.5, 0),
		Size = UDim2.fromOffset(16, 16),
		BackgroundColor3 = Color3.new(1, 1, 1),
	}, { round() })
	knob.Parent = track

	local state = marked[p] == true
	local function render(animate)
		local pos = state and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 3, 0.5, 0)
		local col = state and C.AccentStrong or C.TrackOff
		if animate then
			tween(knob, { Position = pos }, 0.18)
			tween(track, { BackgroundColor3 = col }, 0.18)
		else
			knob.Position = pos
			track.BackgroundColor3 = col
		end
	end
	render(false)

	local function apply()
		marked[p] = state or nil
		ESP.RefreshPlayer(p)
		CATMARK.RefreshPlayer(p)
	end

	track.MouseButton1Click:Connect(function()
		state = not state
		render(true)
		apply()
	end)

	local toggle = {}
	function toggle.Set(v)
		state = v and true or false
		render(true)
		apply()
	end
	function toggle.Get()
		return state
	end

	local function refresh()
		local text, color = teamInfo(p)
		teamLbl.Text = text
		teamLbl.TextColor3 = color
		skillsLbl.Text = skillsInfo(p)
	end
	refresh()

	playerRows[p] = { group = g, toggle = toggle, refresh = refresh }
end

for _, p in ipairs(Players:GetPlayers()) do
	addPlayerRow(p)
end
Life.track(Players.PlayerAdded:Connect(addPlayerRow))
Life.track(Players.PlayerRemoving:Connect(function(p)
	local r = playerRows[p]
	if r then
		r.group:Destroy()
		playerRows[p] = nil
	end
end))

-- обновляем команды и скиллы, пока открыта вкладка Esp
task.spawn(function()
	while Gui.Parent do
		if isOpen and currentTab == "Esp" then
			for _, r in pairs(playerRows) do
				r.refresh()
			end
		end
		task.wait(0.5)
	end
end)

UI.Button(h, "Снять все метки", function()
	for _, r in pairs(playerRows) do
		r.toggle.Set(false)
	end
end)

------------------------------------------------------------
-- UI: КОШКА НАД ВЫБРАННЫМИ
------------------------------------------------------------
UI.Section(h, "КОШКА НАД ВЫБРАННЫМИ")
UI.Toggle(h, "Кошка над выбранными игроками", CATMARK.Enabled, function(v)
	CATMARK.Enabled = v
	CATMARK.RefreshAll()
end)
colorRow(h, "Цвет кошки", CATMARK.Color, function(c)
	CATMARK.Color = c
	CATMARK.RefreshAll()
end)
UI.Slider(h, "Размер кошки (px)", 16, 150, CATMARK.Size, 0, function(v)
	CATMARK.Size = v
	CATMARK.RefreshAll()
end)
UI.Slider(h, "Высота над головой (студы)", 3, 20, CATMARK.Height, 1, function(v)
	CATMARK.Height = v
	CATMARK.RefreshAll()
end)
		------------------------------------------------------------
		-- UI: СКИЛЛЫ НАД ГОЛОВОЙ
		------------------------------------------------------------
		UI.Section(h, "СКИЛЛЫ НАД ГОЛОВОЙ")
		local skillsToggle = UI.Toggle(h, "Показывать скиллы", ESP.Skills, function(v)
			ESP.Skills = v
			ESP.RefreshAll()
		end)
		UI.Slider(h, "Дистанция показа (студы)", 10, 300, ESP.SkillMaxDistance, 0, function(v)
			ESP.SkillMaxDistance = v
		end)
		UI.Toggle(h, "Вблизи показывать ВСЕ скиллы", ESP.NearShowAll, function(v)
			ESP.NearShowAll = v
		end)
		UI.Slider(h, "Дистанция «вблизи» (студы)", 5, 150, ESP.NearDistance, 0, function(v)
			ESP.NearDistance = v
		end)
		UI.Toggle(h, "«Вблизи» только для врагов", ESP.NearEnemyOnly, function(v)
			ESP.NearEnemyOnly = v
		end)
		UI.Note(h, "Всегда показываются опасные скиллы (⚠) и заряженные удары (◆ / ✦).")

		------------------------------------------------------------
		-- UI: ПРЕДИКЦИЯ МЯЧА
		------------------------------------------------------------
		UI.Section(h, "ПРЕДИКЦИЯ МЯЧА")
		local predToggle = UI.Toggle(h, "Предикция мяча", PRED.Enabled, function(v)
			PRED.SetEnabled(v)
		end)

		local curvedGroup
		wideChoice(h, "Режим предикции", {
			{ "lined", "Lined Prediction" },
			{ "curved", "Curved Pred" },
		}, PRED.Mode, function(v)
			PRED.Mode = v
			if curvedGroup then
				curvedGroup.Visible = v == "curved"
			end
			PRED.OnModeChanged()
		end)

		UI.Slider(h, "Время предикции (сек)", 0.5, 5, PRED.Time, 1, function(v)
			PRED.Time = v
		end)
		UI.Slider(h, "Сегментов линии", 5, 60, PRED.Segments, 0, function(v)
			PRED.Segments = math.floor(v + 0.5)
			PRED.Rebuild()
		end)
		UI.Slider(h, "Толщина линии", 0.05, 1, PRED.Thickness, 2, function(v)
			PRED.Thickness = v
		end)
		colorRow(h, "Цвет линии (прямая)", PRED.LineColor, function(c)
			PRED.LineColor = c
			PRED.ApplyColors()
		end)
		colorRow(h, "Цвет линии (кручёная)", PRED.CurvedColor, function(c)
			PRED.CurvedColor = c
			PRED.ApplyColors()
		end)

		curvedGroup = UI.Group(h)
		curvedGroup.Visible = PRED.Mode == "curved"
		UI.Section(curvedGroup, "НАСТРОЙКИ CURVED PRED")
		UI.Slider(curvedGroup, "Мин. кручение (рад/с)", 0, 2, PRED.MinTurn, 2, function(v)
			PRED.MinTurn = v
		end)
		UI.Slider(curvedGroup, "Макс. кручение (рад/с)", 1, 20, PRED.MaxTurn, 1, function(v)
			PRED.MaxTurn = v
		end)
		UI.Slider(curvedGroup, "Сглаживание кручения", 0.05, 1, PRED.TurnSmooth, 2, function(v)
			PRED.TurnSmooth = v
		end)
		UI.Slider(curvedGroup, "Затухание кручения (1/с)", 0, 3, PRED.TurnDecay, 2, function(v)
			PRED.TurnDecay = v
		end)
		UI.Slider(curvedGroup, "Отскок от земли", 0, 1, PRED.Bounce, 2, function(v)
			PRED.Bounce = v
		end)
		UI.Note(
			curvedGroup,
			"Lined — прямая линия по скорости мяча + гравитация. Curved — по истории позиций гнёт линию по дуге (кручёные удары), учитывает землю и отскок. Мин. кручение: чем меньше, тем чувствительнее."
		)

				UI.Section(h, "КРАСНАЯ ЗОНА ЛИНИИ")
		UI.Toggle(h, "Красная зона + таймер", PRED.ZoneEnabled, function(v)
			PRED.ZoneEnabled = v
		end)
		UI.Toggle(h, "Показывать таймер", PRED.ZoneTimer, function(v)
			PRED.ZoneTimer = v
		end)
		UI.Slider(h, "Высота зоны (студы)", 0, 200, PRED.ZoneHeight, 1, function(v)
			PRED.ZoneHeight = v
		end)
		UI.Toggle(h, "Высота от земли (выкл = абсолютная Y)", PRED.ZoneFromGround, function(v)
			PRED.ZoneFromGround = v
		end)
		colorRow(h, "Цвет красной зоны", PRED.ZoneColor, function(c)
			PRED.ZoneColor = c
			PRED.ApplyZone()
		end)
		UI.Note(h, "Часть линии ниже заданной высоты красится в цвет зоны, а рядом с её началом показывается таймер. Если мяч уже в зоне, таймер скрыт.")
		------------------------------------------------------------
		-- UI: МЕТКА LastVector3
		------------------------------------------------------------
		UI.Section(h, "МЕТКА LastVector3")
		local lastToggle = UI.Toggle(h, "Метка LastVector3 (сфера)", LAST.Enabled, function(v)
			LAST.Enabled = v
			if not v then
				LAST.Hide()
			end
		end)
		UI.Slider(h, "Радиус метки", 0.2, 10, LAST.Radius, 1, function(v)
			LAST.Radius = v
			LAST.Restyle()
		end)
		colorRow(h, "Цвет метки", LAST.Color, function(c)
			LAST.Color = c
			LAST.Restyle()
		end)

		------------------------------------------------------------
		-- UI: КАМЕРА / FOV
		------------------------------------------------------------
		UI.Section(h, "КАМЕРА / FOV")
		UI.Toggle(h, "Свой FOV и зум", CAM.Enabled, function(v)
			CAM.Set(v)
		end)
		UI.Slider(h, "FOV (макс. 120)", 30, 120, CAM.FOV, 0, function(v)
			CAM.FOV = math.clamp(v, 1, 120)
		end)
		UI.Slider(h, "Макс. дистанция камеры", 10, 1000, CAM.MaxZoom, 0, function(v)
			CAM.MaxZoom = v
		end)
		UI.Slider(h, "Мин. дистанция камеры", 0.5, 20, CAM.MinZoom, 1, function(v)
			CAM.MinZoom = v
		end)

		------------------------------------------------------------
		-- UI: БИНДЫ
		------------------------------------------------------------
		UI.Section(h, "БИНДЫ (нажми на кнопку, затем клавишу; Esc/Backspace — очистить)")
		bindRow(h, "master", "Esp вкл/выкл", nil)
		bindRow(h, "skills", "Скиллы вкл/выкл", nil)
		bindRow(h, "prediction", "Предикция вкл/выкл", nil)
		bindRow(h, "last", "Метка LastVector3 вкл/выкл", nil)
		UI.Note(
			h,
			"Клавиши панели (M и переключатель курсора) занять нельзя. Если одна клавиша занята под другое действие здесь, оно очистится."
		)

		local actions = {
			master = function()
				masterToggle.Set(not masterToggle.Get())
			end,
			skills = function()
				skillsToggle.Set(not skillsToggle.Get())
			end,
			prediction = function()
				predToggle.Set(not predToggle.Get())
			end,
			last = function()
				lastToggle.Set(not lastToggle.Get())
			end,
		}

		Life.track(UIS.InputBegan:Connect(function(input, gp)
			-- режим «жду клавишу для бинда»
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local obj, render = listening.obj, listening.render
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						obj.Key = nil
					elseif key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
						-- клавиша занята панелью — оставляем прежний бинд
					else
						for _, other in pairs(binds) do
							if other ~= obj and other.Key == key then
								other.Key = nil
								other.render()
							end
						end
						obj.Key = key
					end
					render()
				end
				return
			end

			if gp then
				return
			end
			for id, b in pairs(binds) do
				if b.Key and input.KeyCode == b.Key and actions[id] then
					actions[id]()
					break
				end
			end
		end))
	end
end

------------------------------------------------------------
-- ВКЛАДКА TROLL: Spin / Dance / Follow / Ball Orbit / Уведомления / TROLL PACK
------------------------------------------------------------
do
	local LocalPlayer = Players.LocalPlayer
	local SoundService = game:GetService("SoundService")
	local Debris = game:GetService("Debris")
	local h = Holders.Troll

	if h then
		UI.ClearPlaceholder(h)

		local function getChar()
			local c = LocalPlayer.Character
			return c,
				c and c:FindFirstChild("HumanoidRootPart"),
				c and c:FindFirstChildOfClass("Humanoid")
		end

		---------------------------------------------------------
		-- SPIN
		---------------------------------------------------------
		local SPIN = { Enabled = false, Speed = 12 }
		local spinHum

		local function stopSpin()
			if spinHum and spinHum.Parent then
				Life.unlockRot(spinHum)
			end
			spinHum = nil
		end

		Life.track(RunService.Heartbeat:Connect(function(dt)
			if not SPIN.Enabled then
				return
			end
			local _, root, hum = getChar()
			if not root or not hum then
				return
			end
			if hum.AutoRotate then
				Life.lockRot(hum)
				spinHum = hum
			end
			root.CFrame = root.CFrame * CFrame.Angles(0, SPIN.Speed * dt, 0)
		end))

		UI.Section(h, "SPIN")
		UI.Toggle(h, "Spin (крутиться)", false, function(v)
			SPIN.Enabled = v
			if not v then
				stopSpin()
			end
		end)
		UI.Slider(h, "Скорость (рад/с)", 1, 40, SPIN.Speed, 0, function(v)
			SPIN.Speed = v
		end)
		UI.Note(h, "Пока Spin включён, он перехватывает поворот персонажа (конфликтует с Lock-On и режимами Troll Pack).")

		---------------------------------------------------------
		-- DANCE / СВОЯ АНИМАЦИЯ
		---------------------------------------------------------
		local EMO = { Dance = false, Interval = 3, AnimOn = false, AnimId = "", AnimSpeed = 1 }
		local EMOTES = { "dance", "dance2", "dance3", "cheer", "laugh", "point", "wave" }
		local danceToken = 0

		local function startDance()
			danceToken += 1
			local my = danceToken
			task.spawn(function()
				local i = 0
				while EMO.Dance and danceToken == my do
					local _, _, hum = getChar()
					if hum then
						i = i % #EMOTES + 1
						pcall(function()
							hum:PlayEmote(EMOTES[i])
						end)
					end
					task.wait(EMO.Interval)
				end
			end)
		end

		local animTrack
		local function stopAnim()
			if animTrack then
				pcall(function()
					animTrack:Stop()
				end)
				animTrack = nil
			end
		end

		local function playAnim()
			stopAnim()
			if not EMO.AnimOn or EMO.AnimId == "" then
				return
			end
			local _, _, hum = getChar()
			local animator = hum and hum:FindFirstChildOfClass("Animator")
			if not animator then
				return
			end
			local anim = Instance.new("Animation")
			anim.AnimationId = "rbxassetid://" .. EMO.AnimId
			local ok, track = pcall(function()
				return animator:LoadAnimation(anim)
			end)
			if not ok or not track then
				return
			end
			track.Looped = true
			track.Priority = Enum.AnimationPriority.Action4
			track:Play()
			track:AdjustSpeed(EMO.AnimSpeed)
			animTrack = track
		end

		Life.track(LocalPlayer.CharacterAdded:Connect(function()
			animTrack = nil
			task.delay(1, function()
				if EMO.AnimOn then
					playAnim()
				end
			end)
		end))

		UI.Section(h, "DANCE / АНИМАЦИЯ")
		UI.Toggle(h, "Эмоуты по кругу", false, function(v)
			EMO.Dance = v
			if v then
				startDance()
			else
				danceToken += 1
			end
		end)
		UI.Slider(h, "Пауза между эмоутами (сек)", 1, 10, EMO.Interval, 1, function(v)
			EMO.Interval = v
		end)
		UI.Toggle(h, "Своя анимация (по ID)", false, function(v)
			EMO.AnimOn = v
			if v then
				playAnim()
			else
				stopAnim()
			end
		end)
		UI.TextInput(h, "ID анимации", "", "число", function(t)
			EMO.AnimId = t:match("%d+") or ""
			if EMO.AnimOn then
				playAnim()
			end
			return false
		end)
		UI.Slider(h, "Скорость анимации", 0.1, 3, EMO.AnimSpeed, 1, function(v)
			EMO.AnimSpeed = v
			if animTrack then
				animTrack:AdjustSpeed(v)
			end
		end)
		UI.Note(h, "Эмоуты работают только если в игре стоит стандартный Animate и персонаж стоит на месте. Своя анимация загрузится, только если ID доступен этой игре (обычно анимации от Roblox).")

		---------------------------------------------------------
		-- FOLLOW
		---------------------------------------------------------
		local FOL = { Enabled = false, Target = nil, Distance = 5 }
		local statusNote

		local function setTarget(p)
			FOL.Target = p
			statusNote.Text = p and ("Цель: " .. p.DisplayName) or "Цель: нет"
		end

		local function findPlayer(q)
			q = q:lower()
			if q == "" then
				return nil
			end
			local partial
			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= LocalPlayer then
					local n, d = p.Name:lower(), p.DisplayName:lower()
					if n == q or d == q then
						return p
					end
					if not partial and (n:find(q, 1, true) or d:find(q, 1, true)) then
						partial = p
					end
				end
			end
			return partial
		end

		local function nearestPlayer()
			local _, root = getChar()
			if not root then
				return nil
			end
			local best, bestD = nil, math.huge
			for _, p in ipairs(Players:GetPlayers()) do
				local ch = p ~= LocalPlayer and p.Character
				local r = ch and ch:FindFirstChild("HumanoidRootPart")
				if r then
					local d = (r.Position - root.Position).Magnitude
					if d < bestD then
						best, bestD = p, d
					end
				end
			end
			return best
		end

		local folTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			if not FOL.Enabled or not FOL.Target then
				return
			end
			folTimer += dt
			if folTimer < 0.1 then
				return
			end
			folTimer = 0

			local _, root, hum = getChar()
			local tch = FOL.Target.Character
			local troot = tch and tch:FindFirstChild("HumanoidRootPart")
			if not root or not hum or not troot then
				return
			end

			local flatDiff = Vector3.new(root.Position.X - troot.Position.X, 0, root.Position.Z - troot.Position.Z)
			if flatDiff.Magnitude <= FOL.Distance + 1 then
				hum:MoveTo(root.Position)
				return
			end
			hum:MoveTo(troot.Position + flatDiff.Unit * FOL.Distance)
		end))

		Life.track(Players.PlayerRemoving:Connect(function(p)
			if p == FOL.Target then
				setTarget(nil)
			end
		end))

		UI.Section(h, "FOLLOW")
		UI.Toggle(h, "Следовать за игроком", false, function(v)
			FOL.Enabled = v
			if not v then
				local _, root, hum = getChar()
				if root and hum then
					hum:MoveTo(root.Position)
				end
			end
		end)
		UI.TextInput(h, "Ник игрока", "", "ник + Enter", function(t, enter)
			if not enter then
				return false
			end
			local p = findPlayer(t)
			setTarget(p)
			return p ~= nil
		end)
		statusNote = UI.Note(h, "Цель: нет")
		UI.Button(h, "Взять ближайшего игрока", function()
			setTarget(nearestPlayer())
		end)
		UI.Slider(h, "Дистанция (студы)", 2, 30, FOL.Distance, 0, function(v)
			FOL.Distance = v
		end)

		---------------------------------------------------------
		-- BALL ORBIT
		---------------------------------------------------------
		local ORB = { Enabled = false, Radius = 8, Speed = 4, Height = 3 }
		local orbAngle = 0
		local function findBall()
			local e = Life.nearestBall()
			return e and e.part
		end

		Life.track(RunService.Heartbeat:Connect(function(dt)
			if not ORB.Enabled then
				return
			end
			local _, root = getChar()
			local ball = root and findBall()
			if not ball then
				return
			end
			orbAngle += ORB.Speed * dt
			local offset = Vector3.new(math.cos(orbAngle) * ORB.Radius, ORB.Height, math.sin(orbAngle) * ORB.Radius)
			ball.AssemblyLinearVelocity = Vector3.zero
			ball.AssemblyAngularVelocity = Vector3.zero
			ball.CFrame = CFrame.new(root.Position + offset)
		end))

		UI.Section(h, "BALL ORBIT")
		UI.Toggle(h, "Мяч крутится вокруг тебя", false, function(v)
			ORB.Enabled = v
		end)
		UI.Slider(h, "Радиус (студы)", 3, 30, ORB.Radius, 0, function(v)
			ORB.Radius = v
		end)
		UI.Slider(h, "Скорость", 0.5, 15, ORB.Speed, 1, function(v)
			ORB.Speed = v
		end)
		UI.Slider(h, "Высота", 0, 15, ORB.Height, 1, function(v)
			ORB.Height = v
		end)
		UI.Note(h, "Другие увидят орбиту, только если сервер отдал тебе физику мяча (обычно когда ты рядом с ним). Иначе мяч двигается только у тебя на экране.")

		---------------------------------------------------------
		-- УВЕДОМЛЕНИЯ И ЗВУКИ
		---------------------------------------------------------
		local DEFAULT_SOUND = "rbxasset://sounds/electronicpingshort.wav"
		local SND = { Enabled = true, Id = DEFAULT_SOUND, Volume = 1 }
		local NOTI = { Toasts = true, JoinLeave = true, Near = false, NearRadius = 30, Duration = 3 }

		do
			local old = parent:FindFirstChild("YokattaNotify")
			if old then
				old:Destroy()
			end
		end

		local NotifyGui = create("ScreenGui", {
			Name = "YokattaNotify",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 997,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		NotifyGui.Parent = parent

		local stack = create("Frame", {
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -16, 0, 16),
			Size = UDim2.fromOffset(250, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
		}, {
			create("UIListLayout", {
				Padding = UDim.new(0, 6),
				SortOrder = Enum.SortOrder.LayoutOrder,
				HorizontalAlignment = Enum.HorizontalAlignment.Right,
			}),
		})
		stack.Parent = NotifyGui

		local function playSound()
			if not SND.Enabled then
				return
			end
			local s = Instance.new("Sound")
			s.SoundId = SND.Id
			s.Volume = SND.Volume
			s.Parent = SoundService
			s:Play()
			Debris:AddItem(s, 6)
		end

		local toastOrder = 0
		local function notify(text, color)
			if NOTI.Toasts then
				toastOrder += 1
				local toast = create("CanvasGroup", {
					LayoutOrder = toastOrder,
					Size = UDim2.new(1, 0, 0, 34),
					BackgroundColor3 = C.Bg,
					BorderSizePixel = 0,
					GroupTransparency = 1,
				}, {
					corner(UDim.new(0, 10)),
					create("UIStroke", { Color = color or C.HeaderLine, Thickness = 2 }),
					create("TextLabel", {
						Position = UDim2.fromOffset(10, 0),
						Size = UDim2.new(1, -20, 1, 0),
						BackgroundTransparency = 1,
						Text = text,
						TextColor3 = C.TextDark,
						Font = Enum.Font.GothamMedium,
						TextSize = 13,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextTruncate = Enum.TextTruncate.AtEnd,
					}),
				})
				toast.Parent = stack
				tween(toast, { GroupTransparency = 0 }, 0.2)
				task.delay(NOTI.Duration, function()
					local t = tween(toast, { GroupTransparency = 1 }, 0.3)
					t.Completed:Connect(function()
						toast:Destroy()
					end)
				end)
			end
			playSound()
		end
		shared.YokattaNotify = notify -- можно звать из других скриптов: shared.YokattaNotify("текст")

		local GREEN = Color3.fromRGB(110, 200, 140)
		local RED = Color3.fromRGB(226, 90, 130)

		Life.track(Players.PlayerAdded:Connect(function(p)
			if NOTI.JoinLeave then
				notify(p.DisplayName .. " зашёл", GREEN)
			end
		end))

		local near = {}
		Life.track(Players.PlayerRemoving:Connect(function(p)
			near[p] = nil
			if NOTI.JoinLeave then
				notify(p.DisplayName .. " вышел", RED)
			end
		end))

		local nearTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			if not NOTI.Near then
				return
			end
			nearTimer += dt
			if nearTimer < 0.25 then
				return
			end
			nearTimer = 0

			local _, root = getChar()
			if not root then
				return
			end
			for _, p in ipairs(Players:GetPlayers()) do
				local ch = p ~= LocalPlayer and p.Character
				local r = ch and ch:FindFirstChild("HumanoidRootPart")
				if r then
					local d = (r.Position - root.Position).Magnitude
					if d <= NOTI.NearRadius and not near[p] then
						near[p] = true
						notify(p.DisplayName .. " рядом", C.Accent)
					elseif d > NOTI.NearRadius + 5 then
						near[p] = nil
					end
				end
			end
		end))

		UI.Section(h, "УВЕДОМЛЕНИЯ И ЗВУКИ")
		UI.Toggle(h, "Всплывающие уведомления", NOTI.Toasts, function(v)
			NOTI.Toasts = v
		end)
		UI.Toggle(h, "Звук уведомлений", SND.Enabled, function(v)
			SND.Enabled = v
		end)
		UI.TextInput(h, "Свой звук (ID или путь)", "", "число или rbxassetid://…", function(t)
			local s = t:match("^%s*(.-)%s*$")
			if s == "" then
				SND.Id = DEFAULT_SOUND
			elseif s:match("^%d+$") then
				SND.Id = "rbxassetid://" .. s
			else
				SND.Id = s
			end
			return false
		end)
		UI.Slider(h, "Громкость", 0, 3, SND.Volume, 1, function(v)
			SND.Volume = v
		end)
		UI.Toggle(h, "Вход / выход игроков", NOTI.JoinLeave, function(v)
			NOTI.JoinLeave = v
		end)
		UI.Toggle(h, "Игрок подошёл близко", NOTI.Near, function(v)
			NOTI.Near = v
			if not v then
				table.clear(near)
			end
		end)
		UI.Slider(h, "Радиус «близко» (студы)", 5, 100, NOTI.NearRadius, 0, function(v)
			NOTI.NearRadius = v
		end)
		UI.Button(h, "Тест уведомления", function()
			notify("Тест уведомления", C.Accent)
		end)
		UI.Note(h, "Пустое поле звука возвращает стандартный сигнал. Пользовательский звук должен быть доступен в этой игре, иначе он не проиграется.")

		------------------------------------------------------------------
		------------------------------------------------------------------
		-- TROLL PACK
		------------------------------------------------------------------
		------------------------------------------------------------------
		do
			local player = LocalPlayer
			local Workspace = workspace

			local function cam()
				return Workspace.CurrentCamera
			end

			local S = {
				Speed = 80, -- скорость полётов / Flash / Wander
				LoongHeight = 5,
				MingleRadius = 30,
				MingleSpeed = 5,
				BankaiRadius = 50,
				BankaiDelay = 0.1,
				DashPower = 120,
				LiftSpeed = 40,
				AnchorPos = nil,
			}

			---------------------------------------------------------
			-- ХЕЛПЕРЫ
			---------------------------------------------------------
			local function getAliveChar()
				local char = player.Character
				if not char then
					return
				end
				local hrp = char:FindFirstChild("HumanoidRootPart")
				local hum = char:FindFirstChildOfClass("Humanoid")
				if hrp and hum and hum.Health > 0 then
					return char, hrp, hum
				end
			end

			local function flat(v)
				local f = Vector3.new(v.X, 0, v.Z)
				if f.Magnitude < 1e-4 then
					return Vector3.new(0, 0, -1)
				end
				return f.Unit
			end

			local function lookCF(dir)
				local up = math.abs(dir.Y) > 0.98 and Vector3.xAxis or Vector3.yAxis
				return CFrame.lookAt(Vector3.zero, dir, up)
			end

			local TILT = CFrame.Angles(math.rad(-90), 0, 0) -- поза «супермена»

			-- Bin: сборщик мусора (соединения, объекты, функции очистки)
			local Bin = {}
			Bin.__index = Bin
			function Bin.new()
				return setmetatable({ items = {} }, Bin)
			end
			function Bin:add(x)
				table.insert(self.items, x)
				return x
			end
			function Bin:clear()
				for i = #self.items, 1, -1 do
					local x = self.items[i]
					local t = typeof(x)
					if t == "RBXScriptConnection" then
						x:Disconnect()
					elseif t == "Instance" then
						x:Destroy()
					elseif t == "function" then
						pcall(x)
					end
				end
				table.clear(self.items)
			end

			-- ввод (клавиатура + мобильный джойстик)
			local controls
			task.spawn(function()
				local ok, mod = pcall(function()
					return require(player:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule"))
				end)
				if ok then
					local ok2, c = pcall(function()
						return mod:GetControls()
					end)
					if ok2 then
						controls = c
					end
				end
			end)

			local function getMove()
				if controls then
					local ok, v = pcall(function()
						return controls:GetMoveVector()
					end)
					if ok and v then
						return v
					end
				end
				local x = (UIS:IsKeyDown(Enum.KeyCode.D) and 1 or 0) - (UIS:IsKeyDown(Enum.KeyCode.A) and 1 or 0)
				local z = (UIS:IsKeyDown(Enum.KeyCode.S) and 1 or 0) - (UIS:IsKeyDown(Enum.KeyCode.W) and 1 or 0)
				return Vector3.new(x, 0, z)
			end

			local function getVertical()
				local v = 0
				if UIS:IsKeyDown(Enum.KeyCode.Space) then
					v += 1
				end
				if UIS:IsKeyDown(Enum.KeyCode.LeftControl) or UIS:IsKeyDown(Enum.KeyCode.LeftShift) then
					v -= 1
				end
				return v
			end

			local function makeMover(bin, hrp, withAlign)
				local att = bin:add(Instance.new("Attachment"))
				att.Parent = hrp
				local lv = bin:add(Instance.new("LinearVelocity"))
				lv.Attachment0 = att
				lv.MaxForce = math.huge
				lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
				lv.RelativeTo = Enum.ActuatorRelativeTo.World
				lv.VectorVelocity = Vector3.zero
				lv.Parent = hrp
				local ao
				if withAlign then
					ao = bin:add(Instance.new("AlignOrientation"))
					ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
					ao.Attachment0 = att
					ao.MaxTorque = math.huge
					ao.MaxAngularVelocity = math.huge
					ao.Responsiveness = 60
					ao.CFrame = hrp.CFrame.Rotation
					ao.Parent = hrp
				end
				return lv, ao
			end

			local function platformStand(bin, hum)
				hum.PlatformStand = true
				bin:add(function()
					hum.PlatformStand = false
				end)
			end

			---------------------------------------------------------
			-- СИСТЕМА РЕЖИМОВ
			---------------------------------------------------------
			local Modes, Order = {}, {}
			local refreshUI = function() end

			local function defMode(name, label, exclusive, persist, start)
				Modes[name] = {
					label = label,
					exclusive = exclusive,
					persist = persist,
					on = false,
					bin = Bin.new(),
					start = start,
				}
				table.insert(Order, name)
			end

			local function setMode(name, on)
				local m = Modes[name]
				if m.on == on then
					return
				end
				if on and m.exclusive then
					for n, o in pairs(Modes) do
						if o.exclusive and o.on and n ~= name then
							setMode(n, false)
						end
					end
				end
				m.on = on
				if on then
					local ok, res = pcall(m.start, m.bin)
					if not ok or res == false then
						if not ok then
							warn("[Troll] " .. name .. ": " .. tostring(res))
						end
						m.bin:clear()
						m.on = false
					end
				else
					m.bin:clear()
				end
				refreshUI(name)
			end

			local function stopExclusive()
				for n, m in pairs(Modes) do
					if m.exclusive and m.on then
						setMode(n, false)
					end
				end
			end

			local function resetAll()
				for name, m in pairs(Modes) do
					if m.on then
						m.bin:clear()
						if not m.persist then
							m.on = false
						end
						refreshUI(name)
					end
				end
			end

			---------------------------------------------------------
			-- ПОЛЁТЫ: Superman / Admin Fly / Glider
			---------------------------------------------------------
			local function flyMode(style)
				return function(bin)
					local _, hrp, hum = getAliveChar()
					if not hrp then
						return false
					end
					platformStand(bin, hum)
					local lv, ao = makeMover(bin, hrp, true)
					local lastYaw = select(2, cam().CFrame:ToOrientation())
					local roll = 0

					bin:add(Life.track(RunService.RenderStepped:Connect(function(dt)
						local cf = cam().CFrame
						if style == "glider" then
							local look = cf.LookVector
							local fl = flat(look)
							local vy = look.Y * S.Speed * 0.6 - 8
							if UIS:IsKeyDown(Enum.KeyCode.Space) then
								vy += S.Speed * 0.4
							end
							local vel = Vector3.new(fl.X * S.Speed, vy, fl.Z * S.Speed)
							lv.VectorVelocity = vel

							local yaw = select(2, cf:ToOrientation())
							local d = (yaw - lastYaw + math.pi) % (2 * math.pi) - math.pi
							lastYaw = yaw
							local targetRoll = math.clamp(d / math.max(dt, 1e-3) * 0.35, -0.9, 0.9)
							roll += (targetRoll - roll) * math.min(1, dt * 6)
							ao.CFrame = lookCF(vel.Unit) * TILT * CFrame.Angles(0, roll, 0)
						else
							local m = getMove()
							local dir = cf.RightVector * m.X + cf.LookVector * (-m.Z) + Vector3.yAxis * getVertical()
							if dir.Magnitude > 0.05 then
								dir = dir.Unit
								lv.VectorVelocity = dir * S.Speed
								if style == "superman" then
									ao.CFrame = lookCF(dir) * TILT
								else
									ao.CFrame = lookCF(flat(cf.LookVector))
								end
							else
								lv.VectorVelocity = Vector3.zero
								ao.CFrame = lookCF(flat(cf.LookVector))
							end
						end
					end)))
				end
			end

			defMode("fly", "Superman Fly", true, false, flyMode("superman"))
			defMode("adminfly", "Admin Fly", true, false, flyMode("admin"))
			defMode("glider", "Glider (планер)", true, false, flyMode("glider"))

			---------------------------------------------------------
			-- LOONG STRIDES
			---------------------------------------------------------
			defMode("loong", "Loong Strides", true, false, function(bin)
				local char, hrp = getAliveChar()
				if not hrp then
					return false
				end

				local rp = RaycastParams.new()
				rp.FilterDescendantsInstances = { char }
				rp.FilterType = Enum.RaycastFilterType.Exclude
				local hit = Workspace:Raycast(hrp.Position, Vector3.new(0, -30, 0), rp)
				local groundY = hit and hit.Position.Y or (hrp.Position.Y - 3)
				local topY = groundY + S.LoongHeight

				local block = bin:add(Instance.new("Part"))
				block.Name = "LoongBlock"
				block.Size = Vector3.new(10, 1, 10)
				block.Anchored = true
				block.CanQuery = false
				block.CanTouch = false
				block.Transparency = 1
				block.CFrame = CFrame.new(hrp.Position.X, topY - 0.5, hrp.Position.Z)
				block.Parent = Workspace

				hrp.CFrame = hrp.CFrame + Vector3.new(0, S.LoongHeight, 0)
				hrp.AssemblyLinearVelocity = Vector3.zero

				bin:add(Life.track(RunService.Heartbeat:Connect(function()
					local p = hrp.Position
					block.CFrame = CFrame.new(p.X, topY - 0.5, p.Z)
					if p.Y < topY - 8 then
						hrp.CFrame = hrp.CFrame + Vector3.new(0, topY + 4 - p.Y, 0)
						hrp.AssemblyLinearVelocity = Vector3.zero
					end
				end)))
			end)

			---------------------------------------------------------
			-- MINGLE (карусель)
			---------------------------------------------------------
			defMode("mingle", "Mingle (карусель)", true, false, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				platformStand(bin, hum)
				makeMover(bin, hrp, false)

				local start = hrp.Position
				local center = start - Vector3.new(S.MingleRadius, 0, 0)
				local baseY = start.Y
				local ang = 0

				bin:add(Life.track(RunService.Heartbeat:Connect(function(dt)
					ang += S.MingleSpeed * dt
					local r = S.MingleRadius
					local pos = Vector3.new(
						center.X + math.cos(ang) * r,
						baseY + math.sin(ang * 3) * 1.5,
						center.Z + math.sin(ang) * r
					)
					local tangent = Vector3.new(-math.sin(ang), 0, math.cos(ang))
					hrp.CFrame = CFrame.lookAt(pos, pos + tangent)
				end)))
			end)

			---------------------------------------------------------
			-- BANKAI
			---------------------------------------------------------
			defMode("bankai", "Bankai", true, false, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				local camera = cam()
				local anchor = S.AnchorPos or hrp.Position
				local camCF = camera.CFrame

				camera.CameraType = Enum.CameraType.Scriptable
				camera.CFrame = camCF
				bin:add(function()
					camera.CameraType = Enum.CameraType.Custom
				end)
				bin:add(Life.track(RunService.RenderStepped:Connect(function()
					camera.CFrame = camCF
				end)))

				local ring = bin:add(Instance.new("Part"))
				ring.Shape = Enum.PartType.Cylinder
				ring.Size = Vector3.new(0.3, S.BankaiRadius * 2, S.BankaiRadius * 2)
				ring.CFrame = CFrame.new(anchor - Vector3.new(0, 3, 0)) * CFrame.Angles(0, 0, math.rad(90))
				ring.Anchored = true
				ring.CanCollide = false
				ring.CanQuery = false
				ring.CanTouch = false
				ring.Material = Enum.Material.Neon
				ring.Color = Color3.fromRGB(255, 60, 60)
				ring.Transparency = 0.85
				ring.Parent = Workspace

				platformStand(bin, hum)
				makeMover(bin, hrp, false)

				local acc = 0
				bin:add(Life.track(RunService.Heartbeat:Connect(function(dt)
					acc += dt
					if acc >= S.BankaiDelay then
						acc = 0
						local a = math.random() * math.pi * 2
						local d = math.sqrt(math.random()) * S.BankaiRadius
						local pos = anchor + Vector3.new(math.cos(a) * d, 0, math.sin(a) * d)
						hrp.CFrame = CFrame.new(pos) * CFrame.Angles(0, math.random() * math.pi * 2, 0)
					end
				end)))

				bin:add(function()
					hrp.CFrame = CFrame.new(anchor)
				end)
			end)

			---------------------------------------------------------
			-- LIFT UP / SPIN LIFT
			---------------------------------------------------------
			defMode("lift", "Lift Up (вверх)", true, false, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				local lv = makeMover(bin, hrp, false)
				bin:add(Life.track(RunService.Heartbeat:Connect(function()
					local md = hum.MoveDirection
					lv.VectorVelocity = Vector3.new(md.X * hum.WalkSpeed, S.LiftSpeed, md.Z * hum.WalkSpeed)
				end)))
			end)

			defMode("spinlift", "Spin Lift (вверх + кручение)", true, false, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				platformStand(bin, hum)
				local lv, ao = makeMover(bin, hrp, true)
				ao.Responsiveness = 200
				local ang = 0
				bin:add(Life.track(RunService.Heartbeat:Connect(function(dt)
					ang += 15 * dt
					lv.VectorVelocity = Vector3.new(0, S.LiftSpeed, 0)
					ao.CFrame = CFrame.Angles(0, ang, 0)
				end)))
			end)

			---------------------------------------------------------
			-- IMMOVABLE
			---------------------------------------------------------
			defMode("immovable", "Immovable (статуя)", true, false, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				local oldSpeed = hum.WalkSpeed
				hum.WalkSpeed = 0
				bin:add(function()
					hum.WalkSpeed = oldSpeed
				end)

				local att = bin:add(Instance.new("Attachment"))
				att.Parent = hrp

				local ap = bin:add(Instance.new("AlignPosition"))
				ap.Mode = Enum.PositionAlignmentMode.OneAttachment
				ap.Attachment0 = att
				ap.Position = hrp.Position
				ap.MaxForce = math.huge
				ap.RigidityEnabled = true
				ap.Parent = hrp

				local ao = bin:add(Instance.new("AlignOrientation"))
				ao.Mode = Enum.OrientationAlignmentMode.OneAttachment
				ao.Attachment0 = att
				ao.CFrame = hrp.CFrame.Rotation
				ao.MaxTorque = math.huge
				ao.RigidityEnabled = true
				ao.Parent = hrp
			end)

			---------------------------------------------------------
			-- RANDOM WANDER
			---------------------------------------------------------
			defMode("wander", "Random Wander (носит по карте)", true, false, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				platformStand(bin, hum)
				local lv, ao = makeMover(bin, hrp, true)
				local origin = hrp.Position
				local target = origin
				local nextPick = 0

				bin:add(Life.track(RunService.Heartbeat:Connect(function()
					local diff = target - hrp.Position
					if os.clock() > nextPick or diff.Magnitude < 8 then
						nextPick = os.clock() + 1.5
						local a = math.random() * math.pi * 2
						local d = 50 + math.random() * 250
						target = origin + Vector3.new(math.cos(a) * d, math.random() * 60, math.sin(a) * d)
						diff = target - hrp.Position
					end
					local dir = diff.Unit
					lv.VectorVelocity = dir * (S.Speed * 2)
					ao.CFrame = lookCF(dir) * TILT
				end)))
			end)

			---------------------------------------------------------
			-- WALLEY WEST (Flash)
			---------------------------------------------------------
			defMode("flash", "Walley West (Flash)", false, true, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				local old = hum.WalkSpeed
				bin:add(function()
					hum.WalkSpeed = old
				end)
				bin:add(Life.track(RunService.Heartbeat:Connect(function()
					hum.WalkSpeed = S.Speed
				end)))

				local a0 = bin:add(Instance.new("Attachment"))
				a0.Position = Vector3.new(0, 1.5, 0)
				a0.Parent = hrp
				local a1 = bin:add(Instance.new("Attachment"))
				a1.Position = Vector3.new(0, -1.5, 0)
				a1.Parent = hrp
				local tr = bin:add(Instance.new("Trail"))
				tr.Attachment0 = a0
				tr.Attachment1 = a1
				tr.Lifetime = 0.45
				tr.LightEmission = 1
				tr.Color = ColorSequence.new(Color3.fromRGB(255, 60, 30), Color3.fromRGB(255, 225, 60))
				tr.Transparency = NumberSequence.new(0, 1)
				tr.Parent = hrp
			end)

			---------------------------------------------------------
			-- NOCLIP / DOUBLE JUMP / TP TOOL / LAG SWITCH (переживают респавн)
			---------------------------------------------------------
			defMode("noclip", "Noclip (сквозь объекты)", false, true, function(bin)
				local touched = {}
				bin:add(Life.track(RunService.Stepped:Connect(function()
					local char = player.Character
					if not char then
						return
					end
					for _, p in ipairs(char:GetDescendants()) do
						if p:IsA("BasePart") and p.CanCollide then
							touched[p] = true
							p.CanCollide = false
						end
					end
				end)))
				bin:add(function()
					for p in pairs(touched) do
						if p.Parent then
							p.CanCollide = true
						end
					end
				end)
			end)

			defMode("doublejump", "Double Jump", false, true, function(bin)
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return false
				end
				local used = false
				bin:add(Life.track(hum.StateChanged:Connect(function(_, new)
					if new == Enum.HumanoidStateType.Landed or new == Enum.HumanoidStateType.Running then
						used = false
					end
				end)))
				bin:add(Life.track(UIS.JumpRequest:Connect(function()
					if hum:GetState() == Enum.HumanoidStateType.Freefall and not used then
						used = true
						hum:ChangeState(Enum.HumanoidStateType.Jumping)
						local v = hrp.AssemblyLinearVelocity
						hrp.AssemblyLinearVelocity = Vector3.new(v.X, 55, v.Z)
					end
				end)))
			end)

			defMode("tptool", "TP Tool", false, true, function(bin)
				local backpack = player:WaitForChild("Backpack")
				local tool = bin:add(Instance.new("Tool"))
				tool.Name = "TP Tool"
				tool.RequiresHandle = false
				tool.CanBeDropped = false
				tool.ToolTip = "Клик = телепорт в точку"
				tool.Activated:Connect(function()
					local _, hrp = getAliveChar()
					if not hrp then
						return
					end
					local hit = player:GetMouse().Hit
					hrp.CFrame = CFrame.new(hit.Position + Vector3.new(0, 3, 0)) * hrp.CFrame.Rotation
					hrp.AssemblyLinearVelocity = Vector3.zero
				end)
				tool.Parent = backpack
			end)

			defMode("lag", "Lag Switch", false, true, function(bin)
				local _, hrp = getAliveChar()
				if not hrp then
					return false
				end
				pcall(function()
					settings().Network.IncomingReplicationLag = 0.4
				end)
				bin:add(function()
					pcall(function()
						settings().Network.IncomingReplicationLag = 0
					end)
				end)

				local alive = true
				bin:add(function()
					alive = false
					hrp.Anchored = false
				end)
				task.spawn(function()
					while alive do
						task.wait(0.6 + math.random() * 0.8)
						if not alive then
							break
						end
						hrp.Anchored = true
						task.wait(0.25 + math.random() * 0.4)
						hrp.Anchored = false
					end
				end)
			end)

			---------------------------------------------------------
			-- ОДНОРАЗОВЫЕ ДЕЙСТВИЯ
			---------------------------------------------------------
			local busy = false

			local function effect(duration, build)
				if busy then
					return
				end
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return
				end
				stopExclusive()
				busy = true

				local bin = Bin.new()
				hum.PlatformStand = true
				bin:add(function()
					hum.PlatformStand = false
					busy = false
				end)
				local lv, ao = makeMover(bin, hrp, true)
				local step = build(hrp, lv, ao)
				local t0 = os.clock()
				bin:add(Life.track(RunService.Heartbeat:Connect(function()
					local t = os.clock() - t0
					if t >= duration or not hrp.Parent or hum.Health <= 0 then
						bin:clear()
						return
					end
					step(t, t / duration)
				end)))
			end

			local function explosionLaunch()
				effect(1.6, function(hrp, lv, ao)
					local ex = Instance.new("Explosion")
					ex.Position = hrp.Position - Vector3.new(0, 2, 0)
					ex.BlastRadius = 12
					ex.BlastPressure = 0
					ex.DestroyJointRadiusPercent = 0
					ex.Parent = Workspace

					local a = math.random() * math.pi * 2
					local dir = Vector3.new(math.cos(a), 0, math.sin(a))
					return function(t, p)
						local horiz = dir * 100 * (1 - p * 0.6)
						local vert = 90 * (1 - p * 2)
						lv.VectorVelocity = Vector3.new(horiz.X, vert, horiz.Z)
						ao.CFrame = CFrame.Angles(t * 10, t * 7, 0)
					end
				end)
			end

			local function windBlow()
				effect(3, function(hrp, lv, ao)
					local dir = flat(-cam().CFrame.LookVector)
					local side = cam().CFrame.RightVector * (math.random() - 0.5) * 0.6
					dir = (dir + flat(side) * 0.3).Unit
					return function(t, p)
						local gust = 1 + 0.4 * math.sin(t * 9)
						local power = 90 * gust * (0.4 + 0.6 * (1 - p))
						lv.VectorVelocity = dir * power + Vector3.new(0, 6 * math.sin(t * 5) + 4, 0)
						ao.CFrame = CFrame.Angles(math.sin(t * 5) * 1.2, t * 3, math.cos(t * 4) * 1.2)
					end
				end)
			end

			local dashCd = false
			local function dash()
				if dashCd then
					return
				end
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return
				end
				dashCd = true
				local dir = hum.MoveDirection.Magnitude > 0.1 and hum.MoveDirection.Unit or flat(hrp.CFrame.LookVector)
				local bin = Bin.new()
				local lv = makeMover(bin, hrp, false)
				lv.VectorVelocity = dir * S.DashPower
				task.delay(0.22, function()
					bin:clear()
				end)
				task.delay(0.7, function()
					dashCd = false
				end)
			end

			-- команда игрока (как во вкладке Esp: значение MatchTeam)
			local function getTeam(p)
				local v = p:GetAttribute("MatchTeam")
				if v == nil then
					local mt = p:FindFirstChild("MatchTeam")
					if mt then
						if mt:IsA("ValueBase") then
							v = mt.Value
						else
							v = mt:GetAttribute("Value")
						end
					end
				end
				if typeof(v) == "Instance" then
					v = v.Name
				end
				return v ~= nil and string.lower(tostring(v)) or nil
			end

			local function gokuDodge()
				local _, hrp = getAliveChar()
				if not hrp then
					return
				end
				local mine = getTeam(player)
				local best, bestDist

				for _, p in ipairs(Players:GetPlayers()) do
					if p ~= player then
						local t = getTeam(p)
						if mine == nil or t ~= mine then
							local c = p.Character
							local eh = c and c:FindFirstChild("HumanoidRootPart")
							local ehum = c and c:FindFirstChildOfClass("Humanoid")
							if eh and ehum and ehum.Health > 0 then
								local d = (eh.Position - hrp.Position).Magnitude
								if not bestDist or d < bestDist then
									best, bestDist = eh, d
								end
							end
						end
					end
				end

				if not best then
					notify("Враг не найден")
					return
				end
				local back = (best.CFrame * CFrame.new(0, 0, 3.5)).Position
				local pos = Vector3.new(back.X, best.Position.Y, back.Z)
				hrp.CFrame = CFrame.lookAt(pos, Vector3.new(best.Position.X, pos.Y, best.Position.Z))
				hrp.AssemblyLinearVelocity = Vector3.zero
			end

			local function setAnchor()
				local _, hrp = getAliveChar()
				if not hrp then
					return
				end
				if Modes.bankai.on then
					notify("Выключи Bankai, чтобы сменить Anchor")
					return
				end
				S.AnchorPos = hrp.Position
				local p = hrp.Position
				notify(string.format("Anchor: %d, %d, %d", p.X, p.Y, p.Z))
			end

			---------------------------------------------------------
			-- feFlip: фронтфлип / бэкфлип / прыжок в воздухе
			---------------------------------------------------------
			local flipBusy = false
			local function flip(dir) -- dir = -1 вперёд, 1 назад
				if flipBusy then
					return
				end
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return
				end
				flipBusy = true
				hum:ChangeState(Enum.HumanoidStateType.Jumping)
				task.wait()
				hum.Sit = true -- чтобы гуманоид не выравнивал тело во время кувырка

				local DURATION = 0.5
				local t0, last = os.clock(), 0
				local conn
				conn = Life.track(RunService.Heartbeat:Connect(function()
					if not hrp.Parent or hum.Health <= 0 then
						conn:Disconnect()
						flipBusy = false
						return
					end
					local p = math.min((os.clock() - t0) / DURATION, 1)
					hrp.CFrame = hrp.CFrame * CFrame.Angles(dir * (p - last) * math.pi * 2, 0, 0)
					last = p
					hum.Sit = true
					if p >= 1 then
						conn:Disconnect()
						hum.Sit = false
						flipBusy = false
					end
				end))
			end

			local function frontflip()
				flip(-1)
			end

			local function backflip()
				flip(1)
			end

			local function airJump()
				local _, _, hum = getAliveChar()
				if not hum then
					return
				end
				hum:ChangeState(Enum.HumanoidStateType.Seated)
				task.wait()
				hum:ChangeState(Enum.HumanoidStateType.Jumping)
			end

			---------------------------------------------------------
			-- ТП-метка: сохранить точку / вернуться на неё
			---------------------------------------------------------
			local tpSaved, tpMarker

			local function createTpMarker(position)
				if tpMarker then
					tpMarker:Destroy()
				end

				tpMarker = Instance.new("Part")
				tpMarker.Name = "TPMarker"
				tpMarker.Shape = Enum.PartType.Cylinder
				tpMarker.Size = Vector3.new(0.2, 4, 4)
				tpMarker.CFrame = CFrame.new(position) * CFrame.Angles(0, 0, math.rad(90))
				tpMarker.Anchored = true
				tpMarker.CanCollide = false
				tpMarker.CanQuery = false
				tpMarker.CanTouch = false
				tpMarker.Material = Enum.Material.Neon
				tpMarker.Color = Color3.fromRGB(0, 170, 255)
				tpMarker.Transparency = 0.3
				tpMarker.Parent = Workspace

				local billboard = Instance.new("BillboardGui")
				billboard.Size = UDim2.new(0, 80, 0, 40)
				billboard.StudsOffset = Vector3.new(0, 3, 0)
				billboard.AlwaysOnTop = true
				billboard.Parent = tpMarker

				local label = Instance.new("TextLabel")
				label.Size = UDim2.new(1, 0, 1, 0)
				label.BackgroundTransparency = 1
				label.Text = Look.T("ТП")
				label.TextColor3 = Color3.new(1, 1, 1)
				label.TextStrokeTransparency = 0
				label.TextScaled = true
				label.Font = Enum.Font.GothamBold
				label.Parent = billboard
			end

			local function saveTpPoint()
				local _, hrp, hum = getAliveChar()
				if not hrp then
					return
				end
				tpSaved = hrp.CFrame
				createTpMarker(hrp.Position - Vector3.new(0, hrp.Size.Y / 2 + hum.HipHeight - 0.1, 0))
				notify("ТП: точка сохранена", GREEN)
			end

			local function tpToSaved()
				local _, hrp = getAliveChar()
				if not hrp then
					return
				end
				if not tpSaved then
					notify("ТП: сначала сохрани точку", RED)
					return
				end
				hrp.CFrame = tpSaved
				hrp.AssemblyLinearVelocity = Vector3.zero
			end

			---------------------------------------------------------
			-- Universal Troll: внешний скрипт (грузится по кнопке)
			-- Нажать надо ДВА раза за 5 секунд, чтобы случайно не запустить.
			---------------------------------------------------------
			local UNIVERSAL_TROLL_URL = "https://raw.githubusercontent.com/yofriendfromschool1/Sky-Hub/main/FE%20Trolling%20GUI.luau"
			local utConfirmUntil = 0

			local function loadUniversalTroll()
				if os.clock() > utConfirmUntil then
					utConfirmUntil = os.clock() + 5
					notify("Это чужой внешний скрипт. Нажми ещё раз за 5 сек, чтобы загрузить", RED)
					return
				end
				utConfirmUntil = 0
				notify("Загружаю Universal Troll…", C.Accent)
				task.spawn(function()
					local ok, err = pcall(function()
						loadstring(game:HttpGet(UNIVERSAL_TROLL_URL))()
					end)
					if not ok then
						warn("[Troll] Universal Troll: " .. tostring(err))
						notify("Не загрузился (нужен executor с loadstring / HttpGet)", RED)
					end
				end)
			end

			---------------------------------------------------------
			-- UI: НАСТРОЙКИ
			---------------------------------------------------------
			UI.Section(h, "TROLL PACK: НАСТРОЙКИ")
			UI.Slider(h, "Скорость (полёты / Flash / Wander)", 1, 500, S.Speed, 0, function(v)
				S.Speed = v
			end)
			UI.Slider(h, "Loong: высота блока", 1, 100, S.LoongHeight, 0, function(v)
				S.LoongHeight = v
			end)
			UI.Slider(h, "Mingle: радиус", 5, 200, S.MingleRadius, 0, function(v)
				S.MingleRadius = v
			end)
			UI.Slider(h, "Mingle: скорость", 0.5, 30, S.MingleSpeed, 1, function(v)
				S.MingleSpeed = v
			end)
			UI.Slider(h, "Bankai: радиус", 5, 200, S.BankaiRadius, 0, function(v)
				S.BankaiRadius = v
			end)
			UI.Slider(h, "Bankai: задержка (сек)", 0.03, 2, S.BankaiDelay, 2, function(v)
				S.BankaiDelay = v
			end)
			UI.Slider(h, "Lift: скорость", 1, 300, S.LiftSpeed, 0, function(v)
				S.LiftSpeed = v
			end)
			UI.Slider(h, "Dash: сила", 20, 400, S.DashPower, 0, function(v)
				S.DashPower = v
			end)

			---------------------------------------------------------
			-- UI: РЕЖИМЫ (переключатели)
			---------------------------------------------------------
			UI.Section(h, "TROLL PACK: РЕЖИМЫ")
			local toggles = {}
			for _, name in ipairs(Order) do
				local m = Modes[name]
				toggles[name] = UI.Toggle(h, m.label, false, function(v)
					setMode(name, v)
				end)
			end
			refreshUI = function(name)
				local t = toggles[name]
				if t then
					t.Set(Modes[name].on, true)
				end
			end

			UI.Note(h, "Полёты, Loong, Mingle, Bankai, Lift, Immovable и Wander выключают друг друга. Noclip, Double Jump, TP Tool, Lag Switch и Flash работают вместе с чем угодно. Полёт: WASD + Space (вверх), LeftCtrl / LeftShift (вниз). Для Wander лучше включить Noclip.")

			---------------------------------------------------------
			-- UI: ДЕЙСТВИЯ + БИНДЫ
			---------------------------------------------------------
			UI.Section(h, "TROLL PACK: ДЕЙСТВИЯ")
			UI.Button(h, "Anchor (точка для Bankai)", setAnchor)
			UI.Button(h, "Explosion (взрыв)", explosionLaunch)
			UI.Button(h, "Wind (сдуло ветром)", windBlow)
			UI.Button(h, "Dash", dash)
			UI.Button(h, "Goku Dodge (за спину врага)", gokuDodge)
			UI.Button(h, "Frontflip", frontflip)
			UI.Button(h, "Backflip", backflip)
			UI.Button(h, "Air Jump (прыжок в воздухе)", airJump)
			UI.Button(h, "ТП: сохранить точку", saveTpPoint)
			UI.Button(h, "ТП: телепорт на точку", tpToSaved)
			UI.Section(h, "ВНЕШНИЕ СКРИПТЫ")
			UI.Button(h, "Universal Troll (внешний, 2 клика)", loadUniversalTroll)
			UI.Note(h, "Universal Troll грузит чужой код с GitHub и запускает его с твоими правами. Автор может изменить файл в любой момент.")

			local KEYS = {
			}
			local bindButtons = {}
			local listening = nil

			local function refreshBind(id)
				local btn = bindButtons[id]
				if btn then
					btn.Text = KEYS[id] and KEYS[id].Name or "—"
				end
			end

			local function bindRow(id, label)
				local g = UI.Group(h)
				local row = create("Frame", {
					LayoutOrder = 1,
					Size = UDim2.new(1, 0, 0, 40),
					BackgroundColor3 = C.Card,
					BorderSizePixel = 0,
				}, {
					corner(UDim.new(0, 10)),
					create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
				})
				row.Parent = g

				create("TextLabel", {
					Position = UDim2.fromOffset(14, 0),
					Size = UDim2.new(1, -140, 1, 0),
					BackgroundTransparency = 1,
					Text = label,
					TextColor3 = C.TextDark,
					Font = Enum.Font.GothamMedium,
					TextSize = 14,
					TextXAlignment = Enum.TextXAlignment.Left,
				}).Parent = row

				local btn = create("TextButton", {
					AnchorPoint = Vector2.new(1, 0.5),
					Position = UDim2.new(1, -10, 0.5, 0),
					Size = UDim2.fromOffset(110, 28),
					BackgroundColor3 = C.Sidebar,
					Text = "",
					TextColor3 = C.TextDark,
					Font = Enum.Font.GothamBold,
					TextSize = 12,
					AutoButtonColor = false,
				}, { corner(UDim.new(0, 8)) })
				btn.Parent = row
				bindButtons[id] = btn
				refreshBind(id)
                				Persist.addId("bind/Troll/" .. id, "bind", function() return KEYS[id] end,
					function(k) KEYS[id] = k; refreshBind(id) end)

				btn.MouseButton1Click:Connect(function()
					if listening then
						refreshBind(listening)
					end
					listening = id
					btn.Text = "Нажми клавишу…"
				end)
			end

			bindRow("dash", "Клавиша Dash")
			bindRow("goku", "Клавиша Goku Dodge")
			bindRow("frontflip", "Клавиша Frontflip")
			bindRow("backflip", "Клавиша Backflip")
			bindRow("airjump", "Клавиша Air Jump")
			bindRow("tpsave", "Клавиша ТП: сохранить")
			bindRow("tpgo", "Клавиша ТП: телепорт")
			UI.Note(h, "Клик по кнопке, потом клавиша. Esc / Backspace — очистить.")

			local actions = {
				dash = dash,
				goku = gokuDodge,
				frontflip = frontflip,
				backflip = backflip,
				airjump = airJump,
				tpsave = saveTpPoint,
				tpgo = tpToSaved,
			}

			Life.track(UIS.InputBegan:Connect(function(input, gp)
				if listening then
					if input.UserInputType == Enum.UserInputType.Keyboard then
						local id = listening
						listening = nil
						local key = input.KeyCode
						if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
							KEYS[id] = nil
						elseif key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
							-- клавиша занята панелью
						else
							for otherId, k in pairs(KEYS) do
								if k == key and otherId ~= id then
									KEYS[otherId] = nil
									refreshBind(otherId)
								end
							end
							KEYS[id] = key
						end
						refreshBind(id)
					end
					return
				end

				if gp then
					return
				end
				for id, key in pairs(KEYS) do
					if input.KeyCode == key and actions[id] then
						task.spawn(actions[id])
						break
					end
				end
			end))

			---------------------------------------------------------
			-- РЕСПАВН
			---------------------------------------------------------
			local function onChar(char)
				local hum = char:WaitForChild("Humanoid")
				char:WaitForChild("HumanoidRootPart")
				Life.track(hum.Died:Connect(resetAll))
				for _, m in pairs(Modes) do
					if m.on and m.persist then
						m.bin:clear()
						task.spawn(function()
							local ok, err = pcall(m.start, m.bin)
							if not ok then
								warn("[Troll] " .. tostring(err))
							end
						end)
					end
				end
			end

			Life.track(player.CharacterAdded:Connect(onChar))
			Life.track(player.CharacterRemoving:Connect(resetAll))
			if player.Character then
				task.spawn(function()
					local hum = player.Character:FindFirstChildOfClass("Humanoid")
					if hum then
						Life.track(hum.Died:Connect(resetAll))
					end
				end)
			end
		end
	end
end

------------------------------------------------------------
-- ВКЛАДКА CUSTOM: Free Cam / Spectate / Custom Emote Wheel
--
-- КУДА ВСТАВИТЬ: целиком ПЕРЕД блоком
--     ------------------------------------------------------------
--     -- СТАРТ
--     ------------------------------------------------------------
-- (то есть после закрывающего `end` вкладки Troll).
-- Больше ничего менять не надо: блок сам добавляет переключатель
-- «Вкладка Custom» в Settings и сам скрывает/показывает вкладку в сайдбаре.
------------------------------------------------------------
do
	local LocalPlayer = Players.LocalPlayer
	local CAS = game:GetService("ContextActionService")
	local h = Holders.Custom

	if h then
		UI.ClearPlaceholder(h)

				local stopAll = function() end -- заполняется ниже
		TabHooks.Custom = function()
			stopAll()
		end

		---------------------------------------------------------
		-- ОБЩЕЕ
		---------------------------------------------------------
		local function own()
			local c = LocalPlayer.Character
			return c, c and c:FindFirstChild("HumanoidRootPart"), c and c:FindFirstChildOfClass("Humanoid")
		end

		local function cam()
			return workspace.CurrentCamera
		end

		local function typing()
			return UIS:GetFocusedTextBox() ~= nil
		end

		local function panelHasMouse()
			return isOpen and applied == "cursor"
		end

		local function getTeamName(p)
			local v = p:GetAttribute("MatchTeam")
			if v == nil then
				local mt = p:FindFirstChild("MatchTeam")
				if mt then
					if mt:IsA("ValueBase") then
						v = mt.Value
					else
						v = mt:GetAttribute("Value")
					end
				end
			end
			if typeof(v) == "Instance" then
				v = v.Name
			end
			return v ~= nil and string.lower(tostring(v)) or nil
		end

		local CU = { Freeze = true } -- блокировать движение своего персонажа, пока камера занята
		local FC = { Enabled = false, Speed = 60, Fast = 3, Sens = 0.3, Smooth = true }
		local SP = { Enabled = false, Target = nil, Last = nil }

		local fcToggle, spToggle, speedSlider
		local stopSpectate -- объявлена ниже
		local stopFreeCam

		-- «глушилка» WASD/Space/Shift/Ctrl, чтобы свой персонаж не бегал, пока камера летает
		local SINK = "YokattaCustomSink"
		local sinkOn = false
		local function updateSink()
			local need = CU.Freeze and (FC.Enabled or SP.Enabled)
			if need and not sinkOn then
				sinkOn = true
				Life.casBind(
					SINK,
					function()
						return Enum.ContextActionResult.Sink
					end,
					false,
					Enum.ContextActionPriority.High.Value,
					Enum.KeyCode.W,
					Enum.KeyCode.A,
					Enum.KeyCode.S,
					Enum.KeyCode.D,
					Enum.KeyCode.Space,
					Enum.KeyCode.LeftShift,
					Enum.KeyCode.LeftControl,
					Enum.KeyCode.Up,
					Enum.KeyCode.Down,
					Enum.KeyCode.Left,
					Enum.KeyCode.Right
				)
			elseif not need and sinkOn then
				sinkOn = false
				CAS:UnbindAction(SINK)
			end
		end

		local function syncToggles()
			if fcToggle then
				fcToggle.Set(FC.Enabled, true)
			end
			if spToggle then
				spToggle.Set(SP.Enabled, true)
			end
		end

		---------------------------------------------------------
		-- FREE CAM
		---------------------------------------------------------
		local FC_BIND = "YokattaFreeCam"
		local fcPos, fcYaw, fcPitch, fcVel = Vector3.zero, 0, 0, Vector3.zero
		local lookBehavior = nil

		local function fcStep(dt)
			local c = cam()
			if not c then
				return
			end
			if c.CameraType ~= Enum.CameraType.Scriptable then
				c.CameraType = Enum.CameraType.Scriptable
			end

			-- взгляд: зажми ПКМ и двигай мышью
			if UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
				-- после ПКМ возвращаем только Default (никогда не LockCenter — см. фикс Shift Lock)
				lookBehavior = Enum.MouseBehavior.Default
				UIS.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
				local d = UIS:GetMouseDelta()
				fcYaw -= math.rad(d.X * FC.Sens)
				fcPitch = math.clamp(fcPitch - math.rad(d.Y * FC.Sens), -1.5, 1.5)
			elseif lookBehavior ~= nil then
				UIS.MouseBehavior = lookBehavior
				lookBehavior = nil
			end

			local rot = CFrame.fromOrientation(fcPitch, fcYaw, 0)
			local x, y, z = 0, 0, 0
			if not typing() then
				x = (UIS:IsKeyDown(Enum.KeyCode.D) and 1 or 0) - (UIS:IsKeyDown(Enum.KeyCode.A) and 1 or 0)
				z = (UIS:IsKeyDown(Enum.KeyCode.S) and 1 or 0) - (UIS:IsKeyDown(Enum.KeyCode.W) and 1 or 0)
				y = (UIS:IsKeyDown(Enum.KeyCode.Space) and 1 or 0) - (UIS:IsKeyDown(Enum.KeyCode.LeftControl) and 1 or 0)
			end

			local dir = rot:VectorToWorldSpace(Vector3.new(x, 0, z)) + Vector3.new(0, y, 0)
			local speed = FC.Speed * (UIS:IsKeyDown(Enum.KeyCode.LeftShift) and FC.Fast or 1)
			local target = dir.Magnitude > 0 and dir.Unit * speed or Vector3.zero
			if FC.Smooth then
				fcVel = fcVel:Lerp(target, 1 - math.exp(-dt * 10))
			else
				fcVel = target
			end
			fcPos += fcVel * dt

			c.CFrame = CFrame.new(fcPos) * rot
			c.Focus = c.CFrame
		end

		local function startFreeCam()
			if FC.Enabled then
				return
			end
			stopSpectate()
			local c = cam()
			local cf = c.CFrame
			fcPos = cf.Position
			fcPitch, fcYaw = cf:ToOrientation()
			fcVel = Vector3.zero
			FC.Enabled = true
			c.CameraType = Enum.CameraType.Scriptable
			pcall(function()
				RunService:UnbindFromRenderStep(FC_BIND)
			end)
			Life.bindRS(FC_BIND, Enum.RenderPriority.Camera.Value + 2, fcStep)
			updateSink()
			syncToggles()
		end

		stopFreeCam = function()
			if not FC.Enabled then
				return
			end
			FC.Enabled = false
			pcall(function()
				RunService:UnbindFromRenderStep(FC_BIND)
			end)
			if lookBehavior ~= nil then
				UIS.MouseBehavior = lookBehavior
				lookBehavior = nil
			end
			local c = cam()
			local _, _, hum = own()
			c.CameraType = Enum.CameraType.Custom
			if hum then
				c.CameraSubject = hum
			end
			updateSink()
			syncToggles()
		end

		-- колёсико мыши меняет скорость полёта
		Life.track(UIS.InputChanged:Connect(function(input)
			if FC.Enabled and input.UserInputType == Enum.UserInputType.MouseWheel and not panelHasMouse() then
				FC.Speed = math.clamp(FC.Speed * (1.15 ^ input.Position.Z), 2, 1000)
				if speedSlider then
					speedSlider.Set(FC.Speed, true)
				end
			end
		end))

		---------------------------------------------------------
		-- SPECTATE (меняется только камера, твой персонаж остаётся на месте)
		---------------------------------------------------------
		local SP_BIND = "YokattaSpectate"
		local spStatus, listGroup

		local function playersList()
			local list = {}
			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= LocalPlayer then
					list[#list + 1] = p
				end
			end
			table.sort(list, function(a, b)
				return a.DisplayName:lower() < b.DisplayName:lower()
			end)
			return list
		end

		local function updateSpStatus()
			if not spStatus then
				return
			end
			if SP.Enabled and SP.Target then
				local team = getTeamName(SP.Target)
				spStatus.Text = "Смотрю: " .. SP.Target.DisplayName .. (team and (" [" .. team .. "]") or "")
			else
				spStatus.Text = "Не наблюдаю"
			end
		end

		local function rebuildList()
			if not listGroup then
				return
			end
			for _, c in ipairs(listGroup:GetChildren()) do
				if not c:IsA("UIListLayout") then
					c:Destroy()
				end
			end
			for _, p in ipairs(playersList()) do
				local team = getTeamName(p)
				local on = SP.Enabled and SP.Target == p
				UI.Button(
					listGroup,
					(on and "● " or "○ ") .. p.DisplayName .. (team and ("  [" .. team .. "]") or ""),
					function()
						if SP.Enabled and SP.Target == p then
							stopSpectate()
						else
							startSpectate(p)
						end
					end
				)
			end
		end

		local function spStep()
			local p = SP.Target
			local ch = p and p.Character
			local hum = ch and ch:FindFirstChildOfClass("Humanoid")
			if not hum then
				return
			end
			local c = cam()
			if c.CameraType ~= Enum.CameraType.Custom then
				c.CameraType = Enum.CameraType.Custom
			end
			if c.CameraSubject ~= hum then
				c.CameraSubject = hum
			end
		end

		function startSpectate(p)
			if not p or p == LocalPlayer then
				return
			end
			stopFreeCam()
			SP.Target = p
			SP.Last = p
			SP.Enabled = true
			pcall(function()
				RunService:UnbindFromRenderStep(SP_BIND)
			end)
			-- до штатной камеры, чтобы она в этом же кадре уже смотрела на цель
			Life.bindRS(SP_BIND, Enum.RenderPriority.Camera.Value - 1, spStep)
			updateSink()
			syncToggles()
			updateSpStatus()
			rebuildList()
		end

		stopSpectate = function()
			if not SP.Enabled then
				return
			end
			SP.Enabled = false
			SP.Target = nil
			pcall(function()
				RunService:UnbindFromRenderStep(SP_BIND)
			end)
			local c = cam()
			local _, _, hum = own()
			c.CameraType = Enum.CameraType.Custom
			if hum then
				c.CameraSubject = hum
			end
			updateSink()
			syncToggles()
			updateSpStatus()
			rebuildList()
		end

		local function cycleSpectate(dir)
			local list = playersList()
			if #list == 0 then
				stopSpectate()
				return
			end
			local idx = SP.Target and table.find(list, SP.Target) or (dir > 0 and 0 or #list + 1)
			idx = ((idx - 1 + dir) % #list) + 1
			startSpectate(list[idx])
		end

		Life.track(Players.PlayerAdded:Connect(function()
			rebuildList()
		end))
		Life.track(Players.PlayerRemoving:Connect(function(p)
			if SP.Enabled and SP.Target == p then
				task.defer(function()
					cycleSpectate(1)
				end)
			end
			task.defer(rebuildList)
		end))

		---------------------------------------------------------
		-- CUSTOM EMOTE WHEEL
		---------------------------------------------------------
		local EW = { Enabled = true, StopOnMove = true, LoopAnims = true, Deadzone = 30 }
		local SLOT_COUNT = 8

		-- slot = { label, kind = "emote" | "anim" | "stop", value }
		local SLOTS = {
			{ label = "Wave", kind = "emote", value = "wave" },
			{ label = "Point", kind = "emote", value = "point" },
			{ label = "Cheer", kind = "emote", value = "cheer" },
			{ label = "Laugh", kind = "emote", value = "laugh" },
			{ label = "Dance", kind = "emote", value = "dance" },
			{ label = "Dance2", kind = "emote", value = "dance2" },
			{ label = "Dance3", kind = "emote", value = "dance3" },
			{ label = "Stop", kind = "stop" },
		}

		local function slotText(s)
			if not s then
				return ""
			end
			if s.kind == "stop" then
				return "stop"
			elseif s.kind == "anim" then
				if s.label == "ID " .. s.value then
					return s.value
				end
				return s.label .. "=" .. s.value
			end
			return s.value
		end

		-- «Название=ID», «ID», «название эмоута», «stop», пусто = слот выключен
		local function parseSlot(text)
			text = text:match("^%s*(.-)%s*$")
			if text == "" then
				return false
			end
			local label, value = text:match("^(.-)%s*=%s*(.+)$")
			if not label or label == "" then
				label, value = nil, text
			end
			if value:lower() == "stop" then
				return { label = label or "Stop", kind = "stop" }
			end
			local id = value:match("^%d+$") or value:match("rbxassetid://(%d+)")
			if id then
				return { label = label or ("ID " .. id), kind = "anim", value = id }
			end
			return {
				label = label or (value:sub(1, 1):upper() .. value:sub(2)),
				kind = "emote",
				value = value:lower(),
			}
		end

		-- проигрывание
		local trackCache = {}
		local currentTrack, trackStart = nil, 0
		local emoteNote

		local function setEmoteStatus(t)
			if emoteNote then
				emoteNote.Text = t
			end
		end

		local function stopEmote()
			if currentTrack then
				pcall(function()
					currentTrack:Stop(0.2)
				end)
				currentTrack = nil
			end
		end

		local function playAnimId(id)
			local _, _, hum = own()
			local animator = hum and hum:FindFirstChildOfClass("Animator")
			if not animator then
				return false
			end
			stopEmote()
			local track = trackCache[id]
			if not track then
				local a = Instance.new("Animation")
				a.AnimationId = "rbxassetid://" .. id
				local ok, t = pcall(function()
					return animator:LoadAnimation(a)
				end)
				if not ok or not t then
					return false
				end
				trackCache[id] = t
				track = t
			end
			track.Priority = Enum.AnimationPriority.Action4
			track.Looped = EW.LoopAnims
			track:Play(0.15)
			currentTrack = track
			trackStart = os.clock()
			return true
		end

		local function playSlot(slot)
			if not slot then
				return
			end
			if slot.kind == "stop" then
				stopEmote()
				setEmoteStatus("Анимация остановлена (обычные эмоуты заканчиваются, когда ты двигаешься).")
				return
			end
			local _, _, hum = own()
			if not hum then
				return
			end
			stopEmote()
			if slot.kind == "anim" then
				if playAnimId(slot.value) then
					setEmoteStatus("Играет: " .. slot.label)
				else
					setEmoteStatus("Не удалось загрузить анимацию " .. slot.value .. " (ID недоступен в этой игре?)")
				end
			else
				local ok, res = pcall(function()
					return hum:PlayEmote(slot.value)
				end)
				if not ok or res == false then
					setEmoteStatus("Эмоут «" .. slot.value .. "» недоступен в этой игре.")
				else
					setEmoteStatus("Играет: " .. slot.label)
				end
			end
		end

		Life.track(RunService.Heartbeat:Connect(function()
			if currentTrack and EW.StopOnMove then
				local _, _, hum = own()
				if hum and hum.MoveDirection.Magnitude > 0.1 and os.clock() - trackStart > 0.3 then
					stopEmote()
				end
			end
		end))

		Life.track(LocalPlayer.CharacterAdded:Connect(function()
			table.clear(trackCache)
			currentTrack = nil
		end))

		-- GUI колеса
		do
			local old = parent:FindFirstChild("YokattaEmoteWheel")
			if old then
				old:Destroy()
			end
		end

		local WheelGui = create("ScreenGui", {
			Name = "YokattaEmoteWheel",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 1000,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
			Enabled = false,
		})
		WheelGui.Parent = parent

		local WHEEL = 380
		local MID = WHEEL / 2
		local RADIUS = 125

		local Wheel = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromOffset(WHEEL, WHEEL),
			BackgroundTransparency = 1,
		})
		local WScale = create("UIScale", { Scale = 0.8 })
		WScale.Parent = Wheel
		Wheel.Parent = WheelGui

		create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(MID, MID),
			Size = UDim2.fromOffset(WHEEL - 20, WHEEL - 20),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.08,
		}, { round(), create("UIStroke", { Color = C.HeaderLine, Thickness = 3 }) }).Parent = Wheel

		local centerLabel
		do
			local center = create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromOffset(MID, MID),
				Size = UDim2.fromOffset(104, 104),
				BackgroundColor3 = C.Header,
			}, { round(), create("UIStroke", { Color = C.Accent, Thickness = 2 }) })
			center.Parent = Wheel
			centerLabel = create("TextLabel", {
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Text = "Эмоуты",
				TextColor3 = C.TextDark,
				TextWrapped = true,
				Font = Enum.Font.GothamBold,
				TextSize = 15,
			})
			centerLabel.Parent = center
		end

		local nodes = {}
		for i = 1, SLOT_COUNT do
			local a = -math.pi / 2 + (i - 1) * (2 * math.pi / SLOT_COUNT)
			local node = create("Frame", {
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromOffset(MID + math.cos(a) * RADIUS, MID + math.sin(a) * RADIUS),
				Size = UDim2.fromOffset(84, 84),
				BackgroundColor3 = C.Sidebar,
			}, { round(), create("UIStroke", { Color = C.Accent, Thickness = 2 }) })
			node.Parent = Wheel

			local lbl = create("TextLabel", {
				Size = UDim2.new(1, -10, 1, -10),
				Position = UDim2.fromOffset(5, 5),
				BackgroundTransparency = 1,
				Text = "",
				TextColor3 = C.TextDark,
				TextWrapped = true,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
			})
			lbl.Parent = node
			nodes[i] = { frame = node, label = lbl }
		end

		local dot = create("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(MID, MID),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = Color3.fromRGB(226, 60, 120),
			ZIndex = 5,
		}, { round() })
		dot.Parent = Wheel

		local function refreshWheel()
			for i = 1, SLOT_COUNT do
				local s = SLOTS[i]
				nodes[i].label.Text = s and s.label or "—"
				nodes[i].frame.BackgroundTransparency = s and 0 or 0.5
			end
		end
		refreshWheel()

		local wheelOpen, wheelVec, wheelSel, wheelPrevBehavior, wheelConn =
			false, Vector2.zero, nil, nil, nil

		local function showSelection(sel)
			for i, n in ipairs(nodes) do
				local on = i == sel
				tween(n.frame, {
					BackgroundColor3 = on and C.AccentStrong or C.Sidebar,
					Size = UDim2.fromOffset(on and 96 or 84, on and 96 or 84),
				}, 0.1)
				n.label.TextColor3 = on and Color3.new(1, 1, 1) or C.TextDark
			end
			centerLabel.Text = (sel and SLOTS[sel]) and SLOTS[sel].label or "Эмоуты"
		end

		local function sliceAt(v)
			if v.Magnitude < EW.Deadzone then
				return nil
			end
			local n = SLOT_COUNT
			local a = (math.atan2(v.Y, v.X) + math.pi / 2) % (2 * math.pi)
			return math.floor((a + math.pi / n) / (2 * math.pi / n)) % n + 1
		end

		local function closeWheel(select)
			if not wheelOpen then
				return
			end
			wheelOpen = false
			if wheelConn then
				wheelConn:Disconnect()
				wheelConn = nil
			end
			WheelGui.Enabled = false
			-- MouseBehavior колесо больше не меняет, поэтому и возвращать нечего
			local sel = wheelSel
			wheelSel = nil
			if select and sel then
				playSlot(SLOTS[sel])
			end
		end

		local function openWheel()
			if wheelOpen or not EW.Enabled or not TabEnabled.Custom or isOpen or typing() then
				return
			end
			wheelOpen = true
			wheelVec = Vector2.zero
			wheelSel = nil
			-- мышь не блокируем (раньше это ломало Shift Lock): если мышь свободна —
			-- берём смещение курсора от точки открытия, если заблокирована игрой — дельту
			wheelPrevBehavior = UIS:GetMouseLocation()
			dot.Position = UDim2.fromOffset(MID, MID)
			showSelection(nil)
			WScale.Scale = 0.8
			WheelGui.Enabled = true
			tween(WScale, { Scale = 1 }, 0.15, Enum.EasingStyle.Back)

			wheelConn = Life.track(RunService.RenderStepped:Connect(function()
				if UIS.MouseBehavior == Enum.MouseBehavior.Default then
					wheelVec = UIS:GetMouseLocation() - wheelPrevBehavior
				else
					wheelVec += UIS:GetMouseDelta()
				end
				if wheelVec.Magnitude > 110 then
					wheelVec = wheelVec.Unit * 110
				end
				dot.Position = UDim2.fromOffset(MID + wheelVec.X, MID + wheelVec.Y)
				local sel = sliceAt(wheelVec)
				if sel and not SLOTS[sel] then
					sel = nil
				end
				if sel ~= wheelSel then
					wheelSel = sel
					showSelection(sel)
				end
			end))
		end

		---------------------------------------------------------
		-- ОБЩАЯ ОСТАНОВКА (при выключении вкладки)
		---------------------------------------------------------
		stopAll = function()
			stopFreeCam()
			stopSpectate()
			closeWheel(false)
		end

		---------------------------------------------------------
		-- БИНДЫ
		---------------------------------------------------------
		local binds = {
			freecam = {},
			spectate = {},
			spnext = {},
			spprev = {},
			wheel = {},
		}
		local listening = nil

		local function renderBind(id)
			local obj = binds[id]
			if obj.btn then
				obj.btn.Text = obj.Key and obj.Key.Name or "—"
			end
		end

		local function bindRow(id, label)
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = label,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row
			binds[id].btn = btn
			renderBind(id)
            			Persist.addId("bind/Custom/" .. id, "bind", function() return binds[id].Key end,
				function(k) binds[id].Key = k; renderBind(id) end)
					
			btn.MouseButton1Click:Connect(function()
				if listening then
					renderBind(listening)
				end
				listening = id
				btn.Text = "Нажми клавишу…"
			end)
		end

		---------------------------------------------------------
		-- UI: FREE CAM
		---------------------------------------------------------
		UI.Section(h, "FREE CAM")
		fcToggle = UI.Toggle(h, "Free Cam", false, function(v)
			if v then
				startFreeCam()
			else
				stopFreeCam()
			end
		end)
		speedSlider = UI.Slider(h, "Скорость полёта", 2, 500, FC.Speed, 0, function(v)
			FC.Speed = v
		end)
		UI.Slider(h, "Ускорение на Shift (×)", 1, 10, FC.Fast, 1, function(v)
			FC.Fast = v
		end)
		UI.Slider(h, "Чувствительность мыши", 0.05, 1, FC.Sens, 2, function(v)
			FC.Sens = v
		end)
		UI.Toggle(h, "Плавное движение", FC.Smooth, function(v)
			FC.Smooth = v
		end)
		UI.Toggle(h, "Блокировать движение моего персонажа", CU.Freeze, function(v)
			CU.Freeze = v
			updateSink()
		end)
		UI.Note(
			h,
			"WASD — лететь, Space / Ctrl — вверх / вниз, Shift — быстрее, ПКМ + мышь — смотреть, колёсико — скорость. FOV для Free Cam берётся из вкладки Esp («Камера / FOV»). Free Cam и Spectate включаются по одному (одно выключает другое)."
		)

		---------------------------------------------------------
		-- UI: SPECTATE
		---------------------------------------------------------
		UI.Section(h, "SPECTATE (только камера)")
		spToggle = UI.Toggle(h, "Spectate", false, function(v)
			if v then
				local target = SP.Last
				if not (target and target.Parent == Players) then
					target = playersList()[1]
				end
				if target then
					startSpectate(target)
				else
					syncToggles()
				end
			else
				stopSpectate()
			end
		end)
		spStatus = UI.Note(h, "Не наблюдаю")
		UI.Button(h, "◀ Предыдущий игрок", function()
			cycleSpectate(-1)
		end)
		UI.Button(h, "Следующий игрок ▶", function()
			cycleSpectate(1)
		end)
		listGroup = UI.Group(h)
		rebuildList()
		UI.Button(h, "Обновить список игроков", rebuildList)
		UI.Note(
			h,
			"Камера следует за выбранным игроком, твой персонаж не двигается. Нажми на игрока в списке, чтобы смотреть за ним; повторное нажатие — выключить. Колёсико и ПКМ крутят камеру как обычно."
		)

		---------------------------------------------------------
		-- UI: EMOTE WHEEL
		---------------------------------------------------------
		UI.Section(h, "CUSTOM EMOTE WHEEL")
		UI.Toggle(h, "Emote Wheel", EW.Enabled, function(v)
			EW.Enabled = v
			if not v then
				closeWheel(false)
			end
		end)
		UI.Toggle(h, "Прерывать анимацию при движении", EW.StopOnMove, function(v)
			EW.StopOnMove = v
		end)
		UI.Toggle(h, "Зацикливать анимации по ID", EW.LoopAnims, function(v)
			EW.LoopAnims = v
			if currentTrack then
				currentTrack.Looped = v
			end
		end)
		UI.Slider(h, "Мёртвая зона в центре (px)", 10, 80, EW.Deadzone, 0, function(v)
			EW.Deadzone = v
		end)

		UI.Section(h, "СЛОТЫ КОЛЕСА")
		for i = 1, SLOT_COUNT do
			UI.TextInput(h, "Слот " .. i, slotText(SLOTS[i]), "эмоут / ID / Имя=ID", function(t)
				SLOTS[i] = parseSlot(t)
				refreshWheel()
				return false
			end)
		end
		emoteNote = UI.Note(
			h,
			"Колесо: зажми клавишу (по умолчанию N), двигай мышь в сторону слота и отпусти клавишу. Отпустить в центре — отмена. В слот можно вписать: название обычного эмоута (wave, dance…), ID анимации, «Имя=ID» или stop. Пустой слот отключён."
		)

		---------------------------------------------------------
		-- UI: БИНДЫ
		---------------------------------------------------------
		UI.Section(h, "БИНДЫ (нажми на кнопку, затем клавишу; Esc/Backspace — очистить)")
		bindRow("freecam", "Free Cam вкл/выкл")
		bindRow("spectate", "Spectate вкл/выкл")
		bindRow("spnext", "Следующий игрок")
		bindRow("spprev", "Предыдущий игрок")
		bindRow("wheel", "Emote Wheel (держать)")

		Life.track(UIS.InputBegan:Connect(function(input, gp)
			-- режим «жду клавишу для бинда»
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local id = listening
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						binds[id].Key = nil
					elseif key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
						-- клавиша занята панелью
					else
						for otherId, o in pairs(binds) do
							if o.Key == key and otherId ~= id then
								o.Key = nil
								renderBind(otherId)
							end
						end
						binds[id].Key = key
					end
					renderBind(id)
				end
				return
			end

			if gp or not TabEnabled.Custom then
				return
			end
			local key = input.KeyCode
			if key == Enum.KeyCode.Unknown then
				return
			end

			if key == binds.wheel.Key then
				openWheel()
			elseif key == binds.freecam.Key then
				fcToggle.Set(not FC.Enabled)
			elseif key == binds.spectate.Key then
				spToggle.Set(not SP.Enabled)
			elseif key == binds.spnext.Key then
				cycleSpectate(1)
			elseif key == binds.spprev.Key then
				cycleSpectate(-1)
			end
		end))

		Life.track(UIS.InputEnded:Connect(function(input)
			if wheelOpen and input.KeyCode == binds.wheel.Key then
				closeWheel(true)
			end
		end))

		layoutTabs()
	end
end

------------------------------------------------------------
-- ВТОРАЯ ПРАВКА (2 минуты): конфликт клавиш в Troll Pack.
-- В твоей панели Lock-On уже занимает Z, X, C, V, а в Troll Pack я
-- по умолчанию поставил Z, C, X — они срабатывали бы одновременно.
--
-- В блоке TROLL PACK найди
--     local KEYS = {
--         dash = Enum.KeyCode.Q,
--         goku = Enum.KeyCode.R,
--         frontflip = Enum.KeyCode.Z,
--         backflip = Enum.KeyCode.C,
--         airjump = Enum.KeyCode.E,
--         tpsave = Enum.KeyCode.X,
--         tpgo = Enum.KeyCode.Five,
--     }
-- и замени на:
--
--     local KEYS = {
--         dash = Enum.KeyCode.Q,
--         goku = Enum.KeyCode.R,
--         frontflip = Enum.KeyCode.J,
--         backflip = Enum.KeyCode.K,
--         airjump = Enum.KeyCode.E,
--         tpsave = Enum.KeyCode.T,
--         tpgo = Enum.KeyCode.Five,
--     }
------------------------------------------------------------
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO DRIBBLE
-- Вставь этот блок в Yokatta ПЕРЕД разделом «СТАРТ»
-- (после вкладки Esp). Отдельный скрипт Auto Dribble больше не нужен.
-- Использует призрака из LagGhost (workspace.lagghost).
------------------------------------------------------------
do
	local function initAutoDribble()
		local h = Holders.AutoUse
		if not h then
			return
		end
		UI.ClearPlaceholder(h)

		local LocalPlayer = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local CAS = game:GetService("ContextActionService")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoDribble")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaDribbleVis")
			if v then
				v:Destroy()
			end
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil,

			-- слайд-тэкл врага
			SlideDuration = 1.0,
			ShortSpeed = 30,
			LongSpeed = 45,
			ShortStartDist = 20,
			LongStartDist = 25,
			MaxDist = 25,
			InstantDist = 18,
			FastDist = 16.9,
			ShortTravelMin = 31,
			ShortTravelMax = 38,
			LongTravelMin = 38,
			LongTravelMax = 45,
			UseMaxTravel = true,
			TackleReach = 6,
			VertTol = 8,
			MinSlideSpeed = 10,

			-- угрозы от скиллов врага
			SkillThreats = true,
			SkillRequireFlag = true,
			SkillFacingDot = 0.6,

			-- хитбокс врага и мяч
			HitboxX = 6,
			HitboxY = 7.5,
			HitboxZ = 7.65,
			HitboxRange = 25,
			BallRadius = 1,
			BallForward = 2.5,
			BallY = -2,

			-- вращение
			UseRotation = true,
			RotMult = 1,
			MaxYawRate = 25,

			-- упреждение для мяча
			BallPingMult = 1.0,
			BallBaseLead = 0.05,
			BallMaxLead = 0.5,
			BallSampleStep = 0.02,

			-- упреждение для слайда
			PingMult = 3,
			ExtraLead = 0.05,
			MaxLead = 1,
			SeeDelayMult = 0.5,
			KeyLatency = 0,

			-- заряд удара (ChargingKick)
			ChargeEnabled = true,
			ChargeRange = 45,
			ChargeHorizon = 1.0,
			ChargeStep = 0.02,
			ChargePingMult = 1.0,
			ChargeExtra = 0.03,
			ChargeMaxLead = 0.7,
			ChargeCooldown = 0.35,

			-- реакция
			ReactCooldown = 0.00001,
			KeyHold = 0.03,
			M1BlockTime = 0.1,
			UseFeint = true, -- M1 + Q, когда Q на кулдауне, а Lift свободен
			SkillRescan = 0.5,

			-- стамина
			UseSpeedBoost = true,
			LowStamina = 15,
			RestoreStamina = 40,

			-- визуал / звук (как в оригинале сфера и круг выключены)
			ShowSphere = false,
			ShowCircle = false,
			ShowBall = true,
			ShowHitboxes = false,
			HighlightSelf = true,
			HighlightEnemy = true,
			Sound = true,

			-- GUI
			GuiShown = false,
		}

		local POSSESSION_FLAG = "Possession"
		local FEINT_BLOCK_FLAGS = { "Kick", "KickCooldown" }

		-- угрозы от скиллов врага (порядок важен: берётся первое совпадение)
		local THREATS = {
			{ cd = "IceGroundCooldown", label = "Ice Ground", radius = 30, enabled = true },
			{ cd = "MegaQuakeCooldown", label = "Mega Quake", radius = 27, enabled = true },
			{ cd = "EinstazCooldown", label = "Einstaz", radius = 25, enabled = true },
			{ cd = "IgnitedStealCooldown", label = "Ignited Steal", radius = 25, enabled = true },
			{ cd = "SpinningTopCooldown", label = "Spinning Top", radius = 17, enabled = true },
			{ cd = "KillerSlideCooldown", label = "Killer Slide", radius = 15, enabled = true },
			{ cd = "SpiralDrawCooldown", label = "Spiral Draw", radius = 12.5, enabled = true },
			{ cd = "RunningBlazeCooldown", label = "Running Blaze", radius = 11.5, enabled = true },
			{ cd = "SpinningCutCooldown", label = "Spinning Cut", radius = 11.5, enabled = true },
		}

		-- скиллы для дриблинга (порядок = приоритет, сверху выше)
		local SKILLS = {
			{ name = "Roulette", enabled = true },
			{ name = "Elastico", enabled = true },
			{ name = "Illusion Ball", enabled = true },
			{ name = "Skystep", enabled = true },
			{ name = "Flurry Dash", enabled = true },
			{ name = "Chop Dribble", enabled = true, hold = 0.1 },
			{ name = "Tsunami Boost", enabled = true },
			{ name = "Zero Reset Turn", enabled = true },
		}

		------------------------------------------------------------
		-- СОСТОЯНИЕ ПЕРСОНАЖА
		------------------------------------------------------------
		local Character, HRP, InstanceVal, StaminaValue, SpeedMultiplier
		local hasLift, hasDribble = false, false -- true = на кулдауне
		local speedBoostActive = false
		local canReact = true
		local instConns = {}
		local bindToken = 0
		local lastRebind = 0

		local skills, skillSignature = {}, ""
		local onSkillsChanged = function() end

		local SelfHighlight = Instance.new("Highlight")
		SelfHighlight.FillColor = Color3.fromRGB(255, 0, 255)
		SelfHighlight.OutlineColor = Color3.fromRGB(255, 255, 255)
		SelfHighlight.FillTransparency = 1
		SelfHighlight.Enabled = false

		local AlertSound = Instance.new("Sound")
		AlertSound.SoundId = "rbxassetid://9118823101"
		AlertSound.Volume = 1

		local function updateCooldowns()
			hasLift, hasDribble = false, false
			if not InstanceVal then
				return
			end
			hasLift = InstanceVal:FindFirstChild("LiftCooldown") ~= nil
			hasDribble = InstanceVal:FindFirstChild("DribbleCooldown") ~= nil
		end

		local rescanSkills -- ниже

		local function setupCharacter(char)
			bindToken += 1
			local my = bindToken
			for _, c in ipairs(instConns) do
				c:Disconnect()
			end
			table.clear(instConns)
			Character, HRP, InstanceVal, StaminaValue, SpeedMultiplier = char, nil, nil, nil, nil
			hasLift, hasDribble = false, false
			speedBoostActive = false
			if not char then
				return
			end

			task.spawn(function()
				local hrp = char:WaitForChild("HumanoidRootPart", 10)
				local iv = char:WaitForChild("InstanceValue", 10)
				local info = char:WaitForChild("PlayerInfo", 5)
				if my ~= bindToken then
					return
				end
				HRP = hrp
				InstanceVal = iv
				if info then
					StaminaValue = info:FindFirstChild("Stamina")
					SpeedMultiplier = info:FindFirstChild("SpeedMultiplier")
				end
				if iv then
					updateCooldowns()
					table.insert(instConns, Life.track(iv.ChildAdded:Connect(updateCooldowns)))
					table.insert(instConns, Life.track(iv.ChildRemoved:Connect(updateCooldowns)))
				end
				SelfHighlight.Parent = char
				if hrp then
					AlertSound.Parent = hrp
				end
				rescanSkills()
			end)
		end

		local function hasPossession()
			return InstanceVal ~= nil and InstanceVal:FindFirstChild(POSSESSION_FLAG) ~= nil
		end

		local function feintBlocked()
			if not InstanceVal then
				return false
			end
			for _, name in ipairs(FEINT_BLOCK_FLAGS) do
				if InstanceVal:FindFirstChild(name) then
					return true
				end
			end
			return false
		end

		------------------------------------------------------------
		-- СКИЛЛЫ ИЗ BACKPACK (кнопка = Slot + 1)
		------------------------------------------------------------
		local DIGITS = {
			[1] = Enum.KeyCode.One,
			[2] = Enum.KeyCode.Two,
			[3] = Enum.KeyCode.Three,
			[4] = Enum.KeyCode.Four,
			[5] = Enum.KeyCode.Five,
			[6] = Enum.KeyCode.Six,
			[7] = Enum.KeyCode.Seven,
			[8] = Enum.KeyCode.Eight,
			[9] = Enum.KeyCode.Nine,
			[0] = Enum.KeyCode.Zero,
		}

		local function readSlot(tool)
			local s = tool:FindFirstChild("Slot")
			if s and s:IsA("ValueBase") then
				return s.Value
			end
			return tool:GetAttribute("Slot")
		end

		rescanSkills = function()
			local allowed = {}
			for _, e in ipairs(SKILLS) do
				if e.enabled then
					allowed[e.name] = e
				end
			end

			local found = {}
			local function scan(container)
				if not container then
					return
				end
				for _, tool in ipairs(container:GetChildren()) do
					if tool:IsA("Tool") and allowed[tool.Name] and not found[tool.Name] then
						local slot = tonumber(readSlot(tool))
						local key = slot and DIGITS[(slot + 1) % 10]
						if key then
							found[tool.Name] = {
								name = tool.Name,
								cd = (tool.Name:gsub("%s", "")) .. "Cooldown",
								key = key,
								keyText = tostring((slot + 1) % 10),
								hold = allowed[tool.Name].hold,
							}
						end
					end
				end
			end
			scan(LocalPlayer:FindFirstChildOfClass("Backpack"))
			scan(Character)

			local list, parts = {}, {}
			for _, e in ipairs(SKILLS) do
				local s = found[e.name]
				if s then
					table.insert(list, s)
					table.insert(parts, e.name .. ":" .. s.keyText)
				end
			end
			local sig = table.concat(parts, "|")
			skills = list
			if sig ~= skillSignature then
				skillSignature = sig
				onSkillsChanged()
			end
		end

		local function skillOnCooldown(s)
			return InstanceVal ~= nil and InstanceVal:FindFirstChild(s.cd) ~= nil
		end

		local function pickSkill()
			for _, s in ipairs(skills) do
				if not skillOnCooldown(s) then
					return s
				end
			end
			return nil
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ (статус, стамина, кулдауны)
		------------------------------------------------------------
		local DGui = create("ScreenGui", {
			Name = "YokattaAutoDribble",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 997,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		DGui.Parent = parent

		local widgetPos = { x = 12, y = 78 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(340, 132),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = DGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "Auto Dribble: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local StaminaLabel = create("TextLabel", {
			Position = UDim2.fromOffset(12, 32),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "Стамина: -",
		})
		StaminaLabel.Parent = Widget

		local InfoLabel = create("TextLabel", {
			Position = UDim2.fromOffset(12, 106),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "Слайд: нет",
		})
		InfoLabel.Parent = Widget

		local READY_COLOR = Color3.fromRGB(0, 190, 95)
		local CD_COLOR = Color3.fromRGB(220, 60, 60)
		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			blocked = Color3.fromRGB(255, 170, 0),
			idle = Color3.fromRGB(90, 160, 255),
		}

		local CHIPS_PER_ROW = 6
		local chipOrder = {}
		local skillChips = {}

		local function newChip(text)
			local chip = create("TextLabel", {
				Size = UDim2.fromOffset(50, 20),
				BackgroundColor3 = READY_COLOR,
				BackgroundTransparency = 0.15,
				BorderSizePixel = 0,
				Font = Enum.Font.GothamBold,
				TextSize = 10,
				TextColor3 = Color3.new(1, 1, 1),
				Text = text,
			}, { corner(UDim.new(0, 5)) })
			chip.Parent = Widget
			return chip
		end

		local liftChip = newChip("LIFT")
		local dribChip = newChip("Q")

		local function layoutWidget()
			chipOrder = { liftChip, dribChip }
			for _, s in ipairs(skills) do
				if skillChips[s.name] then
					table.insert(chipOrder, skillChips[s.name])
				end
			end
			for i, chip in ipairs(chipOrder) do
				local col = (i - 1) % CHIPS_PER_ROW
				local row = math.floor((i - 1) / CHIPS_PER_ROW)
				chip.Position = UDim2.fromOffset(12 + col * 54, 54 + row * 24)
			end
			local rows = math.max(1, math.ceil(#chipOrder / CHIPS_PER_ROW))
			local infoY = 54 + rows * 24 + 4
			InfoLabel.Position = UDim2.fromOffset(12, infoY)
			Widget.Size = UDim2.fromOffset(340, infoY + 24)
		end

		onSkillsChanged = function()
			for _, c in pairs(skillChips) do
				c:Destroy()
			end
			table.clear(skillChips)
			for _, s in ipairs(skills) do
				local short = (s.name:gsub("%s", "")):sub(1, 4):upper()
				skillChips[s.name] = newChip(short .. " " .. s.keyText)
			end
			layoutWidget()
		end
		layoutWidget()

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local lastInfo = ""
		local function setInfo(text)
			if text == lastInfo then
				return
			end
			lastInfo = text
			InfoLabel.Text = text
		end

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local function setWidgetPos(x, y, fromDrag, xSl, ySl)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		local lastStaminaText = ""
		local function refreshPanel()
			if hasLift then
				liftChip.BackgroundColor3 = CD_COLOR
			elseif S.UseFeint and feintBlocked() then
				liftChip.BackgroundColor3 = STATUS_COLORS.blocked
			else
				liftChip.BackgroundColor3 = READY_COLOR
			end
			dribChip.BackgroundColor3 = hasDribble and CD_COLOR or READY_COLOR
			for _, s in ipairs(skills) do
				local chip = skillChips[s.name]
				if chip then
					chip.BackgroundColor3 = skillOnCooldown(s) and CD_COLOR or READY_COLOR
				end
			end

			local text, color
			if StaminaValue then
				local st = math.floor(StaminaValue.Value)
				text = "Стамина: " .. st .. (speedBoostActive and "  (буст x2)" or "")
				color = st < S.LowStamina and Color3.fromRGB(220, 60, 60) or C.TextMid
			else
				text = "Стамина: -"
				color = C.TextMid
			end
			if text ~= lastStaminaText then
				lastStaminaText = text
				StaminaLabel.Text = text
			end
			StaminaLabel.TextColor3 = color
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		local xSlider, ySlider
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		------------------------------------------------------------
		-- ВИЗУАЛ: сфера, круг, призрачный мяч, хитбоксы врагов
		------------------------------------------------------------
		local visFolder = Instance.new("Folder")
		visFolder.Name = "YokattaDribbleVis"
		visFolder.Parent = workspace

		local function visPart(shape, size, material, color)
			local p = Instance.new("Part")
			p.Shape = shape
			p.Size = size
			p.Transparency = 1
			p.Material = material
			p.Color = color
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.CastShadow = false
			p.Parent = visFolder
			return p
		end

		local BLUE = Color3.fromRGB(0, 170, 255)
		local MAGENTA = Color3.fromRGB(255, 0, 255)
		local YELLOW = Color3.fromRGB(255, 255, 0)
		local Sphere = visPart(Enum.PartType.Ball, Vector3.new(50, 50, 50), Enum.Material.ForceField, BLUE)
		local Circle = visPart(Enum.PartType.Cylinder, Vector3.new(0.15, 50, 50), Enum.Material.Neon, BLUE)
		local GhostBall = visPart(Enum.PartType.Ball, Vector3.new(2, 2, 2), Enum.Material.Neon, YELLOW)
		GhostBall.Name = "GhostBall"

		local Hitboxes = {}
		local HIT_COLOR = Color3.fromRGB(255, 60, 60)
		local HIT_TOUCH_COLOR = MAGENTA
		local EnemyHighlights = {}
		local visActive = false

		local function applyVisualStyle(active)
			local d = S.MaxDist
			Sphere.Size = Vector3.new(d * 2, d * 2, d * 2)
			Circle.Size = Vector3.new(0.15, d * 2, d * 2)
			GhostBall.Size = Vector3.new(S.BallRadius * 2, S.BallRadius * 2, S.BallRadius * 2)
			Sphere.Transparency = (active and S.ShowSphere) and 0.8 or 1
			Circle.Transparency = (active and S.ShowCircle) and 0.3 or 1
			GhostBall.Transparency = (active and S.ShowBall) and 0.45 or 1
			for _, hb in pairs(Hitboxes) do
				hb.Transparency = (active and S.ShowHitboxes) and 0.6 or 1
			end
			if not active then
				GhostBall.Position = Vector3.new(0, -5000, 0)
			end
		end
		applyVisualStyle(false)

		local function setVisualActive(on)
			if visActive == on then
				return
			end
			visActive = on
			applyVisualStyle(on)
		end

		local function restyle()
			applyVisualStyle(visActive)
		end

		local function getHitbox(player)
			local hb = Hitboxes[player]
			if hb and hb.Parent then
				return hb
			end
			hb = visPart(Enum.PartType.Block, Vector3.new(S.HitboxX, S.HitboxY, S.HitboxZ), Enum.Material.Neon, HIT_COLOR)
			hb.Name = "EnemyHitbox"
			hb.Transparency = (visActive and S.ShowHitboxes) and 0.6 or 1
			Hitboxes[player] = hb
			return hb
		end

		local function removeHitbox(player)
			local hb = Hitboxes[player]
			if hb then
				hb:Destroy()
				Hitboxes[player] = nil
			end
		end

		local function clearHitboxes()
			for p in pairs(Hitboxes) do
				removeHitbox(p)
			end
		end

		local function clearEnemyHighlights()
			for p, hl in pairs(EnemyHighlights) do
				hl:Destroy()
				EnemyHighlights[p] = nil
			end
		end

		------------------------------------------------------------
		-- ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
		------------------------------------------------------------
		local function isEnemy(player)
			local my = LocalPlayer:FindFirstChild("MatchTeam")
			local his = player:FindFirstChild("MatchTeam")
			if not my or not his then
				return true
			end
			return my.Value ~= his.Value
		end

		-- нажатые нами клавиши: чтобы собственный бинд не срабатывал от виртуального нажатия
		local injecting = {}
		local function pressKey(key, hold)
			if not VIM then
				return
			end
			injecting[key] = (injecting[key] or 0) + 1
			VIM:SendKeyEvent(true, key, false, game)
			task.delay(hold or S.KeyHold, function()
				VIM:SendKeyEvent(false, key, false, game)
				task.delay(0.15, function()
					injecting[key] = (injecting[key] or 1) - 1
					if injecting[key] <= 0 then
						injecting[key] = nil
					end
				end)
			end)
		end

		-- блок M1 после дриблинга
		local m1BlockUntil = 0
		local m1Bound = false
		local M1_ACTION = "YokattaBlockM1AfterDribble"

		local function blockM1(duration)
			m1BlockUntil = os.clock() + duration
			if m1Bound then
				return
			end
			m1Bound = true

			Life.casBind(M1_ACTION, function(_, state)
				if state == Enum.UserInputState.Begin and os.clock() < m1BlockUntil then
					return Enum.ContextActionResult.Sink
				end
				return Enum.ContextActionResult.Pass
			end, false, Enum.ContextActionPriority.High.Value + 1000, Enum.UserInputType.MouseButton1)

			task.spawn(function()
				while os.clock() < m1BlockUntil do
					task.wait()
				end
				CAS:UnbindAction(M1_ACTION)
				m1Bound = false
			end)
		end

		local function nothingToPress()
			if StaminaValue and StaminaValue.Value < S.LowStamina then
				return true
			end
			if hasDribble and not pickSkill() then
				return true
			end
			if not hasDribble and hasLift and (not S.UseFeint or feintBlocked()) then
				return true
			end
			return false
		end

		local function react()
			if hasDribble then
				local s = pickSkill()
				if s then
					pressKey(s.key, s.hold or S.KeyHold)
					blockM1(S.M1BlockTime)
				end
			elseif hasLift then
				-- Feint (M1 + Q): нельзя при Kick / KickCooldown
				if not S.UseFeint or feintBlocked() or not VIM then
					return
				end
				local pos = UIS:GetMouseLocation()
				VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 0)
				pressKey(Enum.KeyCode.Q)
				task.delay(S.KeyHold, function()
					VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 0)
				end)
			else
				pressKey(Enum.KeyCode.Q)
				blockM1(S.M1BlockTime)
			end
		end

		local function restoreSpeed()
			if not speedBoostActive then
				return
			end
			speedBoostActive = false
			if SpeedMultiplier then
				local old = SpeedMultiplier:GetAttribute("OldSpeed")
				if old ~= nil then
					SpeedMultiplier.Value = old
					SpeedMultiplier:SetAttribute("OldSpeed", nil)
				end
			end
		end

		local function updateSpeedBoost(danger)
			if not (S.UseSpeedBoost and StaminaValue and SpeedMultiplier) then
				return
			end
			if danger and StaminaValue.Value < S.LowStamina and not speedBoostActive then
				speedBoostActive = true
				SpeedMultiplier:SetAttribute("OldSpeed", SpeedMultiplier.Value)
				SpeedMultiplier.Value = 2
			elseif speedBoostActive and StaminaValue.Value >= S.RestoreStamina then
				restoreSpeed()
			end
		end

		------------------------------------------------------------
		-- ПРЕДСКАЗАНИЕ
		------------------------------------------------------------
		local function flat(v)
			return Vector3.new(v.X, 0, v.Z)
		end

		local function rotateY(v, angle)
			return CFrame.Angles(0, angle, 0):VectorToWorldSpace(v)
		end

		local function blend(speed)
			if speed <= S.ShortSpeed then
				return 0
			end
			if speed >= S.LongSpeed then
				return 1
			end
			return (speed - S.ShortSpeed) / math.max(0.001, S.LongSpeed - S.ShortSpeed)
		end

		local function getStartDist(speed)
			local d = S.ShortStartDist + (S.LongStartDist - S.ShortStartDist) * blend(speed)
			return math.min(d, S.MaxDist)
		end

		local function getTravel(speed)
			local a = blend(speed)
			local mn = S.ShortTravelMin + (S.LongTravelMin - S.ShortTravelMin) * a
			local mx = S.ShortTravelMax + (S.LongTravelMax - S.ShortTravelMax) * a
			return S.UseMaxTravel and mx or (mn + mx) / 2
		end

		local function slideType(speed)
			if speed <= S.ShortSpeed then
				return "короткий"
			end
			if speed >= S.LongSpeed then
				return "длинный"
			end
			return "средний"
		end

		local function timeToContact(r0, rv, reach, maxT)
			local c = r0:Dot(r0) - reach * reach
			if c <= 0 then
				return 0
			end
			local a = rv:Dot(rv)
			if a < 1e-4 then
				return nil
			end
			local b = 2 * r0:Dot(rv)
			local disc = b * b - 4 * a * c
			if disc < 0 then
				return nil
			end
			local t = (-b - math.sqrt(disc)) / (2 * a)
			if t < 0 or t > maxT then
				return nil
			end
			return t
		end

		local function sphereTouchesBox(center, radius, boxCF, size)
			local lp = boxCF:PointToObjectSpace(center)
			local hs = size * 0.5
			local cx = math.clamp(lp.X, -hs.X, hs.X)
			local cy = math.clamp(lp.Y, -hs.Y, hs.Y)
			local cz = math.clamp(lp.Z, -hs.Z, hs.Z)
			local dx, dy, dz = lp.X - cx, lp.Y - cy, lp.Z - cz
			return dx * dx + dy * dy + dz * dz <= radius * radius
		end

		local function getSkillThreat(folder)
			if not S.SkillThreats or not folder then
				return nil
			end
			if S.SkillRequireFlag and not folder:FindFirstChild("Skill") then
				return nil
			end
			for _, th in ipairs(THREATS) do
				if th.enabled and folder:FindFirstChild(th.cd) then
					return th.radius, th.cd
				end
			end
			return nil
		end

		local LG -- HumanoidRootPart призрака (workspace.lagghost)

		local function getLG()
			if LG and LG.Parent then
				return LG
			end
			local m = workspace:FindFirstChild("lagghost")
			LG = m and m:FindFirstChild("HumanoidRootPart") or nil
			return LG
		end

		local function isFacingLG(enemyHRP, yawAhead)
			local dir = flat(LG.Position - enemyHRP.Position)
			if dir.Magnitude < 0.001 then
				return false
			end
			local look = flat(enemyHRP.CFrame.LookVector)
			if look.Magnitude < 0.001 then
				return false
			end
			if yawAhead and yawAhead ~= 0 then
				look = rotateY(look, yawAhead)
			end
			return look.Unit:Dot(dir.Unit) > S.SkillFacingDot
		end

		local trackers, slides, yawTrackers = {}, {}, {}

		local function updateTracker(key, pos, now)
			local tr = trackers[key]
			if not tr then
				trackers[key] = { pos = pos, t = now, vel = Vector3.zero }
				return trackers[key]
			end
			local dt = now - tr.t
			if dt < 0.004 then
				return tr
			end
			local instant = (pos - tr.pos) / dt
			if instant.Magnitude > 1500 then
				tr.vel = Vector3.zero
			else
				tr.vel = tr.vel:Lerp(instant, 0.9)
			end
			tr.pos = pos
			tr.t = now
			return tr
		end

		local function updateYawRate(key, cf, now)
			local _, yaw = cf:ToOrientation()
			local tr = yawTrackers[key]
			if not tr then
				yawTrackers[key] = { yaw = yaw, t = now, rate = 0 }
				return 0
			end
			local dt = now - tr.t
			if dt < 0.004 then
				return tr.rate
			end
			local d = (yaw - tr.yaw + math.pi) % (2 * math.pi) - math.pi
			local r = d / dt
			if math.abs(r) > S.MaxYawRate then
				r = 0
			end
			tr.rate = tr.rate + (r - tr.rate) * 0.5
			tr.yaw = yaw
			tr.t = now
			return tr.rate
		end

		-- пинг
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local ping = readPing() or 0.05
		local function updatePing(dt)
			local p = readPing()
			if p then
				ping = ping + (math.clamp(p, 0, 1) - ping) * math.clamp(dt * 5, 0, 1)
			end
		end

		-- упреждающий дриблинг: время касания хитбокса врага с мячом призрака (или nil)
		local function predictContact(EnemyHRP, eVel, enemyYawRate, seeDelay, fwd, lgVel, lgYawRate, maxT, stepT, hsize)
			local enemyRot = EnemyHRP.CFrame.Rotation
			local n = math.max(1, math.ceil(maxT / math.max(0.005, stepT)))
			for i = 0, n do
				local t = maxT * i / n
				local tt = seeDelay + t
				local eCF = CFrame.new(EnemyHRP.Position + eVel * tt)
					* CFrame.Angles(0, enemyYawRate * tt, 0)
					* enemyRot
				local bPos = LG.Position
					+ lgVel * t
					+ rotateY(fwd * S.BallForward, lgYawRate * t)
					+ Vector3.new(0, S.BallY, 0)
				if sphereTouchesBox(bPos, S.BallRadius, eCF, hsize) then
					return t
				end
			end
			return nil
		end

		------------------------------------------------------------
		-- ОСНОВНОЙ ШАГ
		------------------------------------------------------------
		local panelTimer, rescanTimer, lastStep = 0, 0, 0
		local lastChargeReact = 0
		local idleDone = false

		local function cleanupIdle()
			SelfHighlight.Enabled = false
			clearEnemyHighlights()
			clearHitboxes()
			setVisualActive(false)
			Sphere.Color = BLUE
			Circle.Color = BLUE
			setInfo("Слайд: нет")
			restoreSpeed()
			table.clear(slides)
		end

		local function step(dt, force)
			local now = os.clock()
			if not force and now - lastStep < 0.004 then
				return
			end
			lastStep = now

			if not S.Enabled then
				panelTimer += dt
				if panelTimer >= 0.5 then
					panelTimer = 0
					refreshPanel()
				end
				return
			end

			updatePing(dt)
			local lead = math.clamp(ping * S.PingMult + S.ExtraLead + S.KeyLatency, 0, S.MaxLead)
			local seeDelay = ping * S.SeeDelayMult
			local ballLead = math.clamp(ping * S.BallPingMult + S.BallBaseLead + S.KeyLatency, 0, S.BallMaxLead)
			local ballSamples = math.max(1, math.ceil(ballLead / math.max(0.005, S.BallSampleStep)))
			local chargeLead = math.clamp(ping * S.ChargePingMult + S.ChargeExtra + S.KeyLatency, 0, S.ChargeMaxLead)

			panelTimer += dt
			if panelTimer >= 0.1 then
				panelTimer = 0
				refreshPanel()
			end

			rescanTimer += dt
			if rescanTimer >= S.SkillRescan then
				rescanTimer = 0
				rescanSkills()
			end

			local lgOld = LG
			if not getLG() then
				if S.Enabled then
					setStatus("idle", "Нет призрака (lagghost)")
				end
				return
			end
			if LG ~= lgOld then
				trackers["lagghost"] = nil
				yawTrackers["lagghost"] = nil
			end

			local lgTracker = updateTracker("lagghost", LG.Position, now)
			local lgVel = flat(lgTracker.vel)
			local rotK = S.UseRotation and S.RotMult or 0
			local lgYawRate = updateYawRate("lagghost", LG.CFrame, now) * rotK

			if not S.Enabled then
				return
			end

			-- на случай пересоздания InstanceValue
			if InstanceVal and not InstanceVal.Parent and now - lastRebind > 1 then
				lastRebind = now
				setupCharacter(LocalPlayer.Character)
			end

			-- работаем только при наличии Possession
			if not hasPossession() then
				if not idleDone then
					idleDone = true
					cleanupIdle()
				end
				setStatus("idle", "Ждёт мяч (нет Possession)")
				return
			end
			idleDone = false
			setVisualActive(true)

			local HSIZE = Vector3.new(S.HitboxX, S.HitboxY, S.HitboxZ)

			local fwd
			if lgVel.Magnitude > 2 then
				fwd = lgVel.Unit
			else
				fwd = flat(LG.CFrame.LookVector)
				fwd = fwd.Magnitude > 0 and fwd.Unit or Vector3.new(0, 0, -1)
			end
			local ballPos = LG.Position + fwd * S.BallForward + Vector3.new(0, S.BallY, 0)
			GhostBall.Position = ballPos

			local threatened = {}
			local danger = false
			local bestT, bestRem = nil, nil
			local bestInstant, bestFast = false, false
			local ballHit, ballT = false, nil
			local skillThreatInfo, sliderInfo = nil, nil
			local touching = {}
			local chargeT, chargeInfo = nil, nil

			for _, Player in ipairs(Players:GetPlayers()) do
				if Player ~= LocalPlayer and isEnemy(Player) then
					local EnemyCharacter = Player.Character
					local EnemyHRP = EnemyCharacter and EnemyCharacter:FindFirstChild("HumanoidRootPart")

					if EnemyHRP then
						local tr = updateTracker(Player, EnemyHRP.Position, now)
						local enemyYawRate = updateYawRate(Player, EnemyHRP.CFrame, now) * rotK

						local eVelAll = flat(EnemyHRP.AssemblyLinearVelocity)
						if eVelAll.Magnitude < 1 then
							eVelAll = flat(tr.vel)
						end

						local dist0 = flat(EnemyHRP.Position - LG.Position).Magnitude

						local folder = EnemyCharacter:FindFirstChild("InstanceValue")
						local isKicking = folder ~= nil
							and (folder:FindFirstChild("Kick") ~= nil or folder:FindFirstChild("ChargingKick") ~= nil)

						-- угроза от скилла врага
						local skillRadius, skillCd = getSkillThreat(folder)
						if skillRadius and dist0 <= skillRadius and isFacingLG(EnemyHRP, enemyYawRate * seeDelay) then
							danger = true
							threatened[Player] = EnemyCharacter
							skillThreatInfo = string.format(
								"СКИЛЛ %s: %s, дист. %.1f / %.1f",
								Player.Name,
								(skillCd:gsub("Cooldown$", "")),
								dist0,
								skillRadius
							)
						end

						-- хитбокс + мяч
						if dist0 <= S.HitboxRange then
							local hb = getHitbox(Player)
							hb.Size = HSIZE
							hb.CFrame = EnemyHRP.CFrame

							local enemyRot = EnemyHRP.CFrame.Rotation
							local touchAt = nil
							for i = 0, ballSamples do
								local t = ballLead * i / ballSamples
								local tt = seeDelay + t
								local eCF = CFrame.new(EnemyHRP.Position + eVelAll * tt)
									* CFrame.Angles(0, enemyYawRate * tt, 0)
									* enemyRot
								local bPos = LG.Position
									+ lgVel * t
									+ rotateY(fwd * S.BallForward, lgYawRate * t)
									+ Vector3.new(0, S.BallY, 0)
								if sphereTouchesBox(bPos, S.BallRadius, eCF, HSIZE) then
									touchAt = t
									break
								end
							end

							if touchAt and isKicking then
								touching[Player] = true
								danger = true
								ballHit = true
								threatened[Player] = EnemyCharacter
								if not ballT or touchAt < ballT then
									ballT = touchAt
								end
							end
						else
							removeHitbox(Player)
						end

						-- упреждающий дриблинг против ChargingKick
						local charging = folder ~= nil and folder:FindFirstChild("ChargingKick") ~= nil
						if S.ChargeEnabled and charging and dist0 <= S.ChargeRange then
							local tc = predictContact(
								EnemyHRP,
								eVelAll,
								enemyYawRate,
								seeDelay,
								fwd,
								lgVel,
								lgYawRate,
								S.ChargeHorizon,
								S.ChargeStep,
								HSIZE
							)
							if tc and tc <= chargeLead then
								threatened[Player] = EnemyCharacter
								if not chargeT or tc < chargeT then
									chargeT = tc
									chargeInfo = string.format(
										"ЗАРЯД %s: контакт %.2f с (упреждение %.2f) | %d мс",
										Player.Name,
										tc,
										chargeLead,
										math.floor(ping * 1000)
									)
								end
							end
						end

						-- слайд
						local sliding = folder and folder:FindFirstChild("SlideTackle") ~= nil
						local sl = slides[Player]

						if sliding then
							if not sl then
								sl = { start = now, pos = EnemyHRP.Position, speed0 = 0 }
								slides[Player] = sl
							end
						else
							slides[Player] = nil
							sl = nil
						end

						if sl then
							local eVel = eVelAll
							local speed = eVel.Magnitude

							if now - sl.start < 0.15 and speed > sl.speed0 then
								sl.speed0 = speed
							end
							local classSpeed = sl.speed0 > 0 and sl.speed0 or speed

							if dist0 <= S.FastDist then
								danger = true
								threatened[Player] = EnemyCharacter
								bestFast = true
								bestT, bestRem = 0, 0
								bestInstant = true
							end

							if speed >= S.MinSlideSpeed then
								local delta = EnemyHRP.Position - LG.Position
								local dist = flat(delta).Magnitude
								local startDist = getStartDist(classSpeed)
								local travel = getTravel(classSpeed)
								local r0 = flat(delta) + eVel * seeDelay

								sliderInfo = string.format(
									"%s: %.0f ст/с, %s (%.0f ст), дист. %.1f",
									Player.Name,
									classSpeed,
									slideType(classSpeed),
									travel,
									dist
								)

								if dist <= startDist and math.abs(delta.Y) <= S.VertTol then
									local elapsed = (now - sl.start) + seeDelay
									local remainingT = S.SlideDuration - elapsed
									local traveled = flat(EnemyHRP.Position - sl.pos).Magnitude + speed * seeDelay
									local remainingD = travel - traveled

									if remainingT > 0 and remainingD > 0 then
										local t = timeToContact(r0, eVel - lgVel, S.TackleReach, remainingT)
										if t and speed * t <= remainingD + 1 then
											local instant = dist <= S.InstantDist
											if instant or t <= lead then
												danger = true
												threatened[Player] = EnemyCharacter
												if not bestT or t < bestT then
													bestT, bestRem = t, remainingD
													bestInstant = instant
												end
											end
										end
									end
								end
							end
						end
					end
				end
			end

			-- 1) нажатие
			local blocked = false
			if danger then
				if nothingToPress() then
					blocked = true
				elseif canReact then
					canReact = false
					react()
					task.delay(S.ReactCooldown, function()
						canReact = true
					end)
				end
			end

			-- 1б) упреждающее нажатие по ChargingKick (одно на заряд)
			if not danger and chargeT then
				if canReact and now - lastChargeReact >= S.ChargeCooldown and not nothingToPress() then
					lastChargeReact = now
					canReact = false
					react()
					task.delay(S.ReactCooldown, function()
						canReact = true
					end)
				end
				danger = true
			end

			-- 2) визуал
			Sphere.Position = LG.Position
			Circle.CFrame = CFrame.new(LG.Position.X, LG.Position.Y - 2.9, LG.Position.Z)
				* CFrame.Angles(0, 0, math.rad(90))

			for p, hb in pairs(Hitboxes) do
				hb.Color = touching[p] and HIT_TOUCH_COLOR or HIT_COLOR
			end
			GhostBall.Color = ballHit and HIT_TOUCH_COLOR or YELLOW

			for p, char in pairs(threatened) do
				if S.HighlightEnemy and not EnemyHighlights[p] then
					local hl = Instance.new("Highlight")
					hl.FillColor = MAGENTA
					hl.OutlineColor = Color3.new(1, 1, 1)
					hl.FillTransparency = 0.3
					hl.Parent = char
					EnemyHighlights[p] = hl
				end
			end
			for p, hl in pairs(EnemyHighlights) do
				if not threatened[p] or not S.HighlightEnemy then
					hl:Destroy()
					EnemyHighlights[p] = nil
				end
			end

			if danger then
				if ballHit then
					setInfo(string.format("МЯЧ: касание через %.2f с | %d мс", ballT or 0, math.floor(ping * 1000)))
				elseif bestT then
					setInfo(string.format(
						"%s: контакт %.2f с | остаток %.0f ст | %d мс",
						bestFast and "МГНОВЕННО" or (bestInstant and "БЛИЖНЯЯ" or "Дальняя"),
						bestT,
						bestRem or 0,
						math.floor(ping * 1000)
					))
				else
					setInfo(chargeInfo or skillThreatInfo or "УГРОЗА")
				end
			else
				setInfo(sliderInfo or "Слайд: нет")
			end

			updateSpeedBoost(danger)

			if danger then
				SelfHighlight.Enabled = S.HighlightSelf
				Sphere.Color = MAGENTA
				Circle.Color = MAGENTA

				if S.Sound and not AlertSound.IsPlaying then
					AlertSound:Play()
				end

				if blocked then
					setStatus("blocked", "УГРОЗА: нет действий")
				else
					setStatus(
						"danger",
						ballHit and "УГРОЗА: мяч!"
							or (bestT and "УГРОЗА: подкат!" or (chargeT and "УГРОЗА: удар заранее!" or "УГРОЗА: скилл!"))
					)
				end
			else
				SelfHighlight.Enabled = false
				Sphere.Color = BLUE
				Circle.Color = BLUE
				setStatus("on", "Auto Dribble: ВКЛ")
			end
		end

		Life.track(RunService.PreRender:Connect(function(dt)
			step(dt, false)
		end))
		Life.track(RunService.Heartbeat:Connect(function(dt)
			step(dt, false)
		end))

		-- мгновенная реакция в момент начала чужого слайда
		local function hookPlayer(p)
			if p == LocalPlayer then
				return
			end
			local function hookChar(char)
				task.spawn(function()
					local folder = char:WaitForChild("InstanceValue", 10)
					if not folder then
						return
					end
					Life.track(folder.ChildAdded:Connect(function(child)
						if child.Name == "SlideTackle" and S.Enabled then
							step(0, true)
						end
					end))
				end)
			end
			if p.Character then
				hookChar(p.Character)
			end
			Life.track(p.CharacterAdded:Connect(hookChar))
		end
		for _, p in ipairs(Players:GetPlayers()) do
			hookPlayer(p)
		end
		Life.track(Players.PlayerAdded:Connect(hookPlayer))

		Life.track(Players.PlayerRemoving:Connect(function(p)
			if EnemyHighlights[p] then
				EnemyHighlights[p]:Destroy()
				EnemyHighlights[p] = nil
			end
			removeHitbox(p)
			trackers[p] = nil
			yawTrackers[p] = nil
			slides[p] = nil
		end))

		Life.track(LocalPlayer.CharacterAdded:Connect(setupCharacter))
		setupCharacter(LocalPlayer.Character)

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "Auto Dribble: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			idleDone = false
			if S.Enabled then
				setStatus("on", "Auto Dribble: ВКЛ")
			else
				cleanupIdle()
				refreshOffText()
			end
		end
		refreshOffText()

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		-- сворачиваемая секция настроек
		local function foldout(title)
			local btn, g
			btn = UI.Button(h, "▸ " .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = false
			return g
		end

		-- бинд (клик -> нажми клавишу; Esc/Backspace — очистить)
		local listening = nil
		local bindBtn
		do
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = "Бинд вкл/выкл",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			bindBtn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			bindBtn.Parent = row
		end

		local function renderBind()
			bindBtn.Text = S.Key and S.Key.Name or "—"
			refreshOffText()
		end
		renderBind()
        		Persist.addId("bind/AutoDribble/Key", "bind", function() return S.Key end,
			function(k) S.Key = k; renderBind() end)

		bindBtn.MouseButton1Click:Connect(function()
			listening = true
			bindBtn.Text = "Нажми клавишу…"
		end)

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO DRIBBLE")
		local mainToggle = UI.Toggle(h, "Auto Dribble", false, setEnabled)
		-- (бинд-строка создана выше, но стоит в списке первой после секции только если порядок совпал;
		-- поэтому остальные настройки идут ниже)

		UI.Note(
			h,
			"Работает только пока у тебя в InstanceValue есть Possession и существует призрак LagGhost (workspace.lagghost). Защищает дриблингом от слайдов, скиллов врага, хитбокса врага с мячом и заряда удара. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить)."
		)

		------------------------------------------------------------
		-- UI: ДИСТАНЦИИ СЛАЙДА
		------------------------------------------------------------
		local gSlide = foldout("Дистанции и слайд-тэкл")
		slider(gSlide, "Макс. дистанция (студы)", 5, 80, "MaxDist", 1, restyle)
		slider(gSlide, "Мгновенная дистанция", 0, 60, "InstantDist", 1)
		slider(gSlide, "Дистанция «сразу» (FAST)", 0, 60, "FastDist", 1)
		slider(gSlide, "Старт: короткий слайд", 0, 80, "ShortStartDist", 1)
		slider(gSlide, "Старт: длинный слайд", 0, 80, "LongStartDist", 1)
		slider(gSlide, "Скорость «короткого» слайда", 0, 100, "ShortSpeed", 1)
		slider(gSlide, "Скорость «длинного» слайда", 0, 150, "LongSpeed", 1)
		slider(gSlide, "Путь короткого: мин", 0, 100, "ShortTravelMin", 1)
		slider(gSlide, "Путь короткого: макс", 0, 100, "ShortTravelMax", 1)
		slider(gSlide, "Путь длинного: мин", 0, 120, "LongTravelMin", 1)
		slider(gSlide, "Путь длинного: макс", 0, 120, "LongTravelMax", 1)
		toggle(gSlide, "Брать максимальный путь слайда", "UseMaxTravel")
		slider(gSlide, "Длительность слайда (сек)", 0.2, 3, "SlideDuration", 2)
		slider(gSlide, "Радиус тэкла врага", 0, 20, "TackleReach", 1)
		slider(gSlide, "Допуск по высоте", 0, 30, "VertTol", 1)
		slider(gSlide, "Мин. скорость слайда", 0, 60, "MinSlideSpeed", 1)

		------------------------------------------------------------
		-- UI: ХИТБОКС И МЯЧ
		------------------------------------------------------------
		local gHit = foldout("Хитбокс врага и мяч")
		slider(gHit, "Хитбокс X", 0.5, 40, "HitboxX", 2)
		slider(gHit, "Хитбокс Y", 0.5, 40, "HitboxY", 2)
		slider(gHit, "Хитбокс Z", 0.5, 40, "HitboxZ", 2)
		slider(gHit, "Дистанция проверки хитбокса", 5, 100, "HitboxRange", 1)
		slider(gHit, "Радиус мяча", 0.2, 6, "BallRadius", 2, restyle)
		slider(gHit, "Мяч вперёд от призрака", -5, 10, "BallForward", 2)
		slider(gHit, "Мяч по высоте (Y)", -6, 4, "BallY", 2)
		toggle(gHit, "Учитывать вращение (призрак и враги)", "UseRotation")
		slider(gHit, "Множитель вращения", 0, 2, "RotMult", 2)
		slider(gHit, "Макс. скорость вращения (рад/с)", 1, 60, "MaxYawRate", 1)

		------------------------------------------------------------
		-- UI: УПРЕЖДЕНИЕ
		------------------------------------------------------------
		local gLead = foldout("Упреждение (пинг)")
		UI.Section(gLead, "СЛАЙД")
		slider(gLead, "Множитель пинга", 0, 10, "PingMult", 2)
		slider(gLead, "Доп. запас (сек)", -0.3, 1, "ExtraLead", 3)
		slider(gLead, "Макс. упреждение (сек)", 0.05, 2, "MaxLead", 2)
		slider(gLead, "Задержка «вижу» (× пинг)", 0, 2, "SeeDelayMult", 2)
		slider(gLead, "Задержка нажатия (сек)", -0.2, 0.5, "KeyLatency", 3)
		UI.Section(gLead, "МЯЧ / ХИТБОКС")
		slider(gLead, "Множитель пинга (мяч)", 0, 5, "BallPingMult", 2)
		slider(gLead, "Базовое упреждение (сек)", 0, 0.5, "BallBaseLead", 3)
		slider(gLead, "Макс. упреждение (сек)", 0.05, 1.5, "BallMaxLead", 2)
		slider(gLead, "Шаг проверки (сек)", 0.005, 0.1, "BallSampleStep", 3)
		UI.Section(gLead, "РЕАКЦИЯ")
		slider(gLead, "Пауза между нажатиями (сек)", 0, 1, "ReactCooldown", 4)
		slider(gLead, "Удержание клавиши (сек)", 0.01, 0.3, "KeyHold", 3)
		slider(gLead, "Блок M1 после дриблинга (сек)", 0, 1, "M1BlockTime", 2)

		------------------------------------------------------------
		-- UI: ЗАРЯД УДАРА
		------------------------------------------------------------
		local gCharge = foldout("Заряд удара (ChargingKick)")
		toggle(gCharge, "Дриблинг заранее на заряд", "ChargeEnabled")
		slider(gCharge, "Дистанция до врага", 5, 120, "ChargeRange", 1)
		slider(gCharge, "Горизонт поиска (сек)", 0.1, 3, "ChargeHorizon", 2)
		slider(gCharge, "Шаг проверки (сек)", 0.005, 0.1, "ChargeStep", 3)
		slider(gCharge, "Множитель пинга", 0, 5, "ChargePingMult", 2)
		slider(gCharge, "Доп. запас (сек)", -0.3, 1, "ChargeExtra", 3)
		slider(gCharge, "Макс. упреждение (сек)", 0.05, 2, "ChargeMaxLead", 2)
		slider(gCharge, "Кулдаун на заряд (сек)", 0.05, 2, "ChargeCooldown", 2)

		------------------------------------------------------------
		-- UI: СКИЛЛЫ ВРАГА
		------------------------------------------------------------
		local gThreat = foldout("Скиллы врага (угрозы)")
		toggle(gThreat, "Реагировать на скиллы врага", "SkillThreats")
		toggle(gThreat, "Нужен флаг «Skill» у врага", "SkillRequireFlag")
		slider(gThreat, "Враг смотрит на призрака (dot)", -1, 1, "SkillFacingDot", 2)
		for _, th in ipairs(THREATS) do
			UI.Section(gThreat, string.upper(th.label))
			UI.Toggle(gThreat, th.label .. " — включено", th.enabled, function(v)
				th.enabled = v
			end)
			UI.Slider(gThreat, th.label .. " — радиус", 0, 80, th.radius, 1, function(v)
				th.radius = v
			end)
		end

		------------------------------------------------------------
		-- UI: СКИЛЛЫ ДЛЯ ДРИБЛИНГА
		------------------------------------------------------------
		local gSkills = foldout("Скиллы для дриблинга")
		toggle(gSkills, "Feint (M1 + Q), когда Q на кулдауне", "UseFeint")
		UI.Note(
			gSkills,
			"Включённые скиллы из инвентаря используются сверху вниз (приоритет = порядок в списке). Кнопка берётся из Slot + 1."
		)

		local skillRows = UI.Group(gSkills)
		local customRows = {}

		local function addSkillRow(entry)
			local g = UI.Group(skillRows)
			UI.Toggle(g, entry.name, entry.enabled, function(v)
				entry.enabled = v
				rescanSkills()
			end)
			return g
		end
		for _, e in ipairs(SKILLS) do
			addSkillRow(e)
		end

		UI.TextInput(gSkills, "Добавить скилл", "", "Название + Enter", function(t, enter)
			if not enter then
				return false
			end
			local name = t:match("^%s*(.-)%s*$")
			if name == "" then
				return false
			end
			for _, e in ipairs(SKILLS) do
				if e.name:lower() == name:lower() then
					return true
				end
			end
			local entry = { name = name, enabled = true, custom = true }
			table.insert(SKILLS, entry)
			table.insert(customRows, { entry = entry, group = addSkillRow(entry) })
			rescanSkills()
			return true
		end)
		UI.Button(gSkills, "Удалить последний свой скилл", function()
			local r = table.remove(customRows)
			if not r then
				return
			end
			local i = table.find(SKILLS, r.entry)
			if i then
				table.remove(SKILLS, i)
			end
			r.group:Destroy()
			rescanSkills()
		end)

		------------------------------------------------------------
		-- UI: СТАМИНА
		------------------------------------------------------------
		local gStam = foldout("Стамина / буст скорости")
		toggle(gStam, "Буст скорости при низкой стамине", "UseSpeedBoost", function(v)
			if not v then
				restoreSpeed()
			end
		end)
		slider(gStam, "Низкая стамина (ниже)", 0, 100, "LowStamina", 0)
		slider(gStam, "Вернуть скорость (от)", 0, 100, "RestoreStamina", 0)

		------------------------------------------------------------
		-- UI: ВИЗУАЛ
		------------------------------------------------------------
		local gVis = foldout("Визуал и звук")
		toggle(gVis, "Призрачный мяч", "ShowBall", restyle)
		toggle(gVis, "Хитбоксы врагов", "ShowHitboxes", restyle)
		toggle(gVis, "Сфера вокруг призрака", "ShowSphere", restyle)
		toggle(gVis, "Круг на земле", "ShowCircle", restyle)
		toggle(gVis, "Подсветка меня при угрозе", "HighlightSelf")
		toggle(gVis, "Подсветка угрожающих врагов", "HighlightEnemy")
		toggle(gVis, "Звук при угрозе", "Sound")

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		local gGui = foldout("GUI Auto Dribble")
		UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
			S.GuiShown = v
			Widget.Visible = v
		end)
		UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(gGui, "Сбросить позицию GUI", function()
			setWidgetPos(12, 78)
			xSlider.Set(12, true)
			ySlider.Set(78, true)
		end)
		UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						S.Key = nil
					elseif key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
						-- клавиша занята панелью — оставляем прежний бинд
					else
						S.Key = key
					end
					renderBind()
				end
				return
			end

			if gp or not S.Key then
				return
			end
			-- игнорируем виртуальные нажатия самого скрипта (скиллы на цифрах)
			if injecting[input.KeyCode] then
				return
			end
			if input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			end
		end))

		-- отдаём наружу
		shared.AutoDribble = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoDribble)
	if not ok then
		warn("[Yokatta] AutoDribble: " .. tostring(err))
	end

end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO M1 TACKLE
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto Dribble
-- (и тоже ПЕРЕД разделом «СТАРТ»). Отдельный скрипт больше не нужен.
-- Использует призрака из LagGhost (workspace.lagghost).
------------------------------------------------------------
do
	local function initAutoTackle()
		local h = Holders.AutoUse
		if not h then
			return
		end
		-- UI.ClearPlaceholder(h) уже вызван блоком Auto Dribble.
		-- Если используешь этот блок БЕЗ Auto Dribble — раскомментируй:
		-- UI.ClearPlaceholder(h)

		local LocalPlayer = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoTackle")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaTackleBox")
			if v then
				v:Destroy()
			end
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil, -- не ставь цифры, на них у Auto Dribble висят скиллы

			-- куб-хитбокс вокруг призрака
			BoxX = 5.75,
			BoxY = 7.15,
			BoxZ = 7.15,
			BoxOffX = 0,
			BoxOffY = 0,
			BoxOffZ = 0,
			FeetOffset = 2.9,
			ShowBox = false,

			-- упреждение (сек = пинг * множитель + запас)
			PingMult = 1.5, -- ЛКМ НЕ зажата: бьём заранее
			HoldPingMult = 0.5, -- ЛКМ зажата: небольшое упреждение (0 = только когда мяч уже в кубе)
			ExtraLead = 0,
			MaxLead = 0.6,

			-- предсказание мяча
			PredictStep = 0.01,
			UseGravity = false,
			MinTrustSpeed = 0.5,

			-- вращение призрака
			UseRotation = true,
			RotMult = 1,
			MaxYawRate = 25,

			-- клик / условия
			ClickCooldown = 0.3,
			RequireEnemyPossession = true,
			IgnoreIFrames = true, -- не кликать, если у мяча есть IFrames

			-- визуал / звук
			HighlightSelf = true,
			HighlightEnemy = true,
			Sound = true,

			-- GUI
			GuiShown = false,
		}

		------------------------------------------------------------
		-- СОСТОЯНИЕ
		------------------------------------------------------------
		local LG, lgRef
		local canClick = true
		local userHolding = false -- реальное зажатие ЛКМ пользователем
		local lastChar

		local SelfHighlight = Instance.new("Highlight")
		SelfHighlight.FillColor = Color3.fromRGB(255, 0, 255)
		SelfHighlight.OutlineColor = Color3.fromRGB(255, 255, 255)
		SelfHighlight.FillTransparency = 1
		SelfHighlight.Enabled = false

		local AlertSound = Instance.new("Sound")
		AlertSound.SoundId = "rbxassetid://9118823101"
		AlertSound.Volume = 1

		local EnemyHighlights = {}

		local function getLG()
			if LG and LG.Parent then
				return LG
			end
			local m = workspace:FindFirstChild("lagghost")
			LG = m and m:FindFirstChild("HumanoidRootPart") or nil
			return LG
		end

		local function clearEnemyHighlights()
			for p, hl in pairs(EnemyHighlights) do
				hl:Destroy()
				EnemyHighlights[p] = nil
			end
		end

		------------------------------------------------------------
		-- ПИНГ
		------------------------------------------------------------
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local ping = readPing() or 0.05
		local function updatePing(dt)
			local p = readPing()
			if p then
				ping = ping + (math.clamp(p, 0, 1) - ping) * math.clamp(dt * 5, 0, 1)
			end
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ
		------------------------------------------------------------
		local TGui = create("ScreenGui", {
			Name = "YokattaAutoTackle",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 996,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		TGui.Parent = parent

		local widgetPos = { x = 86, y = 92 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(280, 60),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = TGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "M1 Tackle: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local InfoLabel = create("TextLabel", {
			Position = UDim2.fromOffset(12, 34),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "—",
		})
		InfoLabel.Parent = Widget

		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			idle = Color3.fromRGB(90, 160, 255),
			warn = Color3.fromRGB(255, 170, 0),
		}

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local lastInfo = ""
		local function setInfo(text)
			if text == lastInfo then
				return
			end
			lastInfo = text
			InfoLabel.Text = text
		end

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local xSlider, ySlider
		local function setWidgetPos(x, y)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		------------------------------------------------------------
		-- ВИЗУАЛ: куб
		------------------------------------------------------------
		local Box = Instance.new("Part")
		Box.Name = "YokattaTackleBox"
		Box.Size = Vector3.new(S.BoxX, S.BoxY, S.BoxZ)
		Box.Anchored = true
		Box.CanCollide = false
		Box.CanQuery = false
		Box.CanTouch = false
		Box.CastShadow = false
		Box.Material = Enum.Material.Neon
		Box.Color = Color3.fromRGB(0, 170, 255)
		Box.Transparency = 1
		Box.Parent = workspace

		local BLUE = Color3.fromRGB(0, 170, 255)
		local MAGENTA = Color3.fromRGB(255, 0, 255)

		local function restyle()
			Box.Size = Vector3.new(S.BoxX, S.BoxY, S.BoxZ)
			Box.Transparency = (S.Enabled and S.ShowBox) and 0.6 or 1
		end

		------------------------------------------------------------
		-- КЭШ МЯЧЕЙ
		------------------------------------------------------------
		-- общий список: Life.getBalls(), всегда модель Football (не Collider)
		local ballTrackers = setmetatable({}, { __mode = "k" })

		------------------------------------------------------------
		-- ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
		------------------------------------------------------------
		local function isEnemy(player)
			local my = LocalPlayer:FindFirstChild("MatchTeam")
			local his = player:FindFirstChild("MatchTeam")
			if not my or not his then
				return true
			end
			return my.Value ~= his.Value
		end

		local function hasBall(char)
			local folder = char:FindFirstChild("InstanceValue")
			return folder ~= nil and folder:FindFirstChild("Possession") ~= nil
		end

		local function ballHasIFrames(e)
			local folder = e and e.iv
			return folder ~= nil and folder:FindFirstChild("IFrames") ~= nil
		end

		-- реальное зажатие ЛКМ пользователем (виртуальные клики игнорируем)
		Life.track(UIS.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 and not Life.synthetic then
				userHolding = true
			end
		end))
		Life.track(UIS.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 and not Life.synthetic then
				userHolding = false
			end
		end))

		local function click()
			Life.click(VIM, 0.03)
		end

		------------------------------------------------------------
		-- ПРЕДСКАЗАНИЕ
		------------------------------------------------------------
		local lgLastPos = Vector3.zero
		local lgVel = Vector3.zero
		local lgLastYaw = 0
		local lgYawVel = 0

		local function ballVelocity(b, now)
			local tr = ballTrackers[b]
			local pos = b.Position
			if not tr then
				tr = { pos = pos, t = now, vel = Vector3.zero }
				ballTrackers[b] = tr
			elseif now > tr.t then
				local instant = (pos - tr.pos) / (now - tr.t)
				if instant.Magnitude > 1500 then
					tr.vel = Vector3.zero
				else
					tr.vel = tr.vel:Lerp(instant, 0.6)
				end
				tr.pos = pos
				tr.t = now
			end

			local v = b.AssemblyLinearVelocity
			if v.Magnitude < S.MinTrustSpeed and tr.vel.Magnitude > 1 then
				v = tr.vel
			end
			return v
		end

		-- окажется ли мяч в кубе в течение lead секунд (lead = 0 -> только сейчас)
		local function predictBallInBox(lead, now)
			local size = Vector3.new(S.BoxX, S.BoxY, S.BoxZ)
			local half = size / 2
			local lgCF = LG.CFrame
			local lgRot = lgCF.Rotation
			local boxOffset = CFrame.new(S.BoxOffX, -S.FeetOffset + size.Y / 2 + S.BoxOffY, S.BoxOffZ)
			local yawRate = S.UseRotation and (lgYawVel * S.RotMult) or 0
			local accel = S.UseGravity and Vector3.new(0, -workspace.Gravity, 0) or Vector3.zero
			local stepT = math.max(0.002, S.PredictStep)

			for _, e in ipairs(Life.getBalls()) do
				local b = e.part
				local bPos = b.Position
				local bVel = ballVelocity(b, now)
				local margin = Life.ballRadius(b)

				-- мяч физически не успеет долететь до куба за lead секунд — не считаем траекторию
				local reach = half.Magnitude + math.abs(S.BoxOffX) + math.abs(S.BoxOffY) + math.abs(S.BoxOffZ)
					+ S.FeetOffset + half.Y + margin
					+ (bVel - lgVel).Magnitude * lead + 0.5 * accel.Magnitude * lead * lead
				if (bPos - lgCF.Position).Magnitude <= reach then
					local t = 0
					while true do
						local ballPos = bPos + bVel * t + accel * (0.5 * t * t)
						local lgAt = CFrame.new(lgCF.Position + lgVel * t) * CFrame.Angles(0, yawRate * t, 0) * lgRot
						local rel = (lgAt * boxOffset):PointToObjectSpace(ballPos)
						if
							math.abs(rel.X) <= half.X + margin
							and math.abs(rel.Y) <= half.Y + margin
							and math.abs(rel.Z) <= half.Z + margin
						then
							return true, e
						end
						if t >= lead then
							break
						end
						t = math.min(t + stepT, lead)
					end
				end
			end
			return false, nil
		end

		------------------------------------------------------------
		-- ОСНОВНОЙ ШАГ
		------------------------------------------------------------
		local lastStep = os.clock()

		local function cleanupIdle()
			SelfHighlight.Enabled = false
			clearEnemyHighlights()
			Box.Color = BLUE
			Box.Transparency = 1
			setInfo("—")
		end

		local function step()
			local now = os.clock()
			local dt = now - lastStep
			if dt < 0.004 then
				return
			end
			lastStep = now

			if not S.Enabled then
				lgRef = nil -- при включении скорость призрака начнёт считаться заново
				return
			end

			updatePing(dt)

			if not getLG() then
				if S.Enabled then
					setStatus("idle", "Нет призрака (lagghost)")
				end
				return
			end

			-- скорость призрака по смещению между кадрами
			if LG ~= lgRef then
				lgRef = LG
				lgLastPos = LG.Position
				lgVel = Vector3.zero
				local _, y0 = LG.CFrame:ToOrientation()
				lgLastYaw = y0
				lgYawVel = 0
			end
			local lgPos = LG.Position
			lgVel = lgVel:Lerp((lgPos - lgLastPos) / dt, 0.5)
			lgLastPos = lgPos

			local _, yaw = LG.CFrame:ToOrientation()
			local dyaw = (yaw - lgLastYaw + math.pi) % (2 * math.pi) - math.pi
			lgLastYaw = yaw
			local rate = dyaw / dt
			if math.abs(rate) > S.MaxYawRate then
				rate = 0
			end
			lgYawVel = lgYawVel + (rate - lgYawVel) * 0.5

			if not S.Enabled then
				return
			end

			-- привязка подсветки/звука к текущему персонажу
			local char = LocalPlayer.Character
			if char and char ~= lastChar then
				lastChar = char
				SelfHighlight.Parent = char
				local hrp = char:FindFirstChild("HumanoidRootPart")
				if hrp then
					AlertSound.Parent = hrp
				end
			end

			Box.Size = Vector3.new(S.BoxX, S.BoxY, S.BoxZ)
			Box.CFrame = LG.CFrame
				* CFrame.new(S.BoxOffX, -S.FeetOffset + S.BoxY / 2 + S.BoxOffY, S.BoxOffZ)
			Box.Transparency = S.ShowBox and 0.6 or 1

			-- упреждение: ЛКМ не зажата -> полный, зажата -> уменьшенный
			local mult = userHolding and S.HoldPingMult or S.PingMult
			local lead = math.clamp(ping * mult + S.ExtraLead, 0, S.MaxLead)

			local ballComing, hitBall = predictBallInBox(lead, now)

			local holders = {}
			if ballComing then
				for _, p in ipairs(Players:GetPlayers()) do
					if p ~= LocalPlayer and p.Character and isEnemy(p) and hasBall(p.Character) then
						holders[p] = true
					end
				end
			end

			local danger = ballComing and (not S.RequireEnemyPossession or next(holders) ~= nil)

			for p in pairs(holders) do
				if danger and S.HighlightEnemy and not EnemyHighlights[p] then
					local hl = Instance.new("Highlight")
					hl.FillColor = MAGENTA
					hl.OutlineColor = Color3.new(1, 1, 1)
					hl.FillTransparency = 0.3
					hl.Parent = p.Character
					EnemyHighlights[p] = hl
				end
			end
			for p, hl in pairs(EnemyHighlights) do
				if not (danger and S.HighlightEnemy and holders[p]) then
					hl:Destroy()
					EnemyHighlights[p] = nil
				end
			end

			SelfHighlight.Enabled = danger and S.HighlightSelf
			Box.Color = danger and MAGENTA or BLUE

			local modeText = userHolding and "ОБЫЧНЫЙ" or "ЗАРАНЕЕ"
			if S.GuiShown then
				setInfo(string.format("%s | упр. %d мс | пинг %d мс", modeText, math.floor(lead * 1000), math.floor(ping * 1000)))
			end

			if danger then
				setStatus("danger", "МЯЧ В ЗОНЕ!")
				if S.Sound and not AlertSound.IsPlaying then
					AlertSound:Play()
				end
				if canClick and not (S.IgnoreIFrames and ballHasIFrames(hitBall)) then
					canClick = false
					task.spawn(click)
					task.delay(S.ClickCooldown, function()
						canClick = true
					end)
				end
			elseif not VIM then
				setStatus("warn", "Нет VirtualInputManager")
			else
				setStatus("on", "M1 Tackle: ВКЛ")
			end
		end

		-- два хука: реакция в начале кадра и после физики (защита от пропуска кадра)
		Life.track(RunService.PreRender:Connect(step))
		Life.track(RunService.Heartbeat:Connect(step))

		Life.track(Players.PlayerRemoving:Connect(function(p)
			if EnemyHighlights[p] then
				EnemyHighlights[p]:Destroy()
				EnemyHighlights[p] = nil
			end
		end))

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "M1 Tackle: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				setStatus("on", "M1 Tackle: ВКЛ")
				restyle()
			else
				cleanupIdle()
				refreshOffText()
			end
		end
		refreshOffText()

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function foldout(title)
			local btn, g
			btn = UI.Button(h, "▸ " .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = false
			return g
		end

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO M1 TACKLE")
		local mainToggle = UI.Toggle(h, "Auto M1 Tackle", false, setEnabled)

		-- бинд (клик -> нажми клавишу; Esc/Backspace — очистить)
		local listening = nil
		local bindBtn
		do
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = "Бинд вкл/выкл",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			bindBtn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			bindBtn.Parent = row
		end

		local function renderBind()
			bindBtn.Text = S.Key and S.Key.Name or "—"
			refreshOffText()
		end
		renderBind()
        		Persist.addId("bind/AutoM1Tackle/Key", "bind", function() return S.Key end,
			function(k) S.Key = k; renderBind() end)

		bindBtn.MouseButton1Click:Connect(function()
			listening = true
			bindBtn.Text = "Нажми клавишу…"
		end)

		UI.Note(
			h,
			"Бьёт M1 (подкат), когда мяч врага с Possession окажется в кубе вокруг призрака LagGhost (workspace.lagghost) — с упреждением по пингу. Если ты сам зажал ЛКМ, используется уменьшенное упреждение (режим «ОБЫЧНЫЙ»). Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить)."
		)

		------------------------------------------------------------
		-- UI: ХИТБОКС (КУБ)
		------------------------------------------------------------
		local gBox = foldout("Хитбокс (куб)")
		slider(gBox, "Размер X", 0.5, 40, "BoxX", 2, restyle)
		slider(gBox, "Размер Y", 0.5, 40, "BoxY", 2, restyle)
		slider(gBox, "Размер Z", 0.5, 40, "BoxZ", 2, restyle)
		slider(gBox, "Смещение X", -20, 20, "BoxOffX", 2)
		slider(gBox, "Смещение Y", -20, 20, "BoxOffY", 2)
		slider(gBox, "Смещение Z (вперёд/назад)", -20, 20, "BoxOffZ", 2)
		slider(gBox, "Высота ног (от центра призрака)", 0, 8, "FeetOffset", 2)
		toggle(gBox, "Показывать куб", "ShowBox", restyle)

		------------------------------------------------------------
		-- UI: УПРЕЖДЕНИЕ
		------------------------------------------------------------
		local gLead = foldout("Упреждение (пинг)")
		UI.Section(gLead, "ЛКМ НЕ ЗАЖАТА (ЗАРАНЕЕ)")
		slider(gLead, "Множитель пинга", 0, 10, "PingMult", 2)
		UI.Section(gLead, "ЛКМ ЗАЖАТА (ОБЫЧНЫЙ)")
		slider(gLead, "Множитель пинга", 0, 10, "HoldPingMult", 2)
		UI.Section(gLead, "ОБЩЕЕ")
		slider(gLead, "Доп. запас (сек)", -0.3, 1, "ExtraLead", 3)
		slider(gLead, "Макс. упреждение (сек)", 0.05, 2, "MaxLead", 2)

		------------------------------------------------------------
		-- UI: ПРЕДСКАЗАНИЕ МЯЧА И ВРАЩЕНИЕ
		------------------------------------------------------------
		local gPred = foldout("Предсказание мяча и вращение")
		slider(gPred, "Шаг проверки (сек)", 0.002, 0.1, "PredictStep", 3)
		toggle(gPred, "Учитывать гравитацию мяча", "UseGravity")
		slider(gPred, "Порог доверия скорости мяча", 0, 10, "MinTrustSpeed", 2)
		toggle(gPred, "Учитывать вращение призрака", "UseRotation")
		slider(gPred, "Множитель вращения", 0, 2, "RotMult", 2)
		slider(gPred, "Макс. скорость вращения (рад/с)", 1, 60, "MaxYawRate", 1)

		------------------------------------------------------------
		-- UI: КЛИК И УСЛОВИЯ
		------------------------------------------------------------
		local gClick = foldout("Клик и условия")
		slider(gClick, "Кулдаун клика (сек)", 0.05, 2, "ClickCooldown", 2)
		toggle(gClick, "Только если у врага мяч (Possession)", "RequireEnemyPossession")
		toggle(gClick, "Не бить, если у мяча IFrames", "IgnoreIFrames")

		------------------------------------------------------------
		-- UI: ВИЗУАЛ И ЗВУК
		------------------------------------------------------------
		local gVis = foldout("Визуал и звук")
		toggle(gVis, "Подсветка меня при угрозе", "HighlightSelf")
		toggle(gVis, "Подсветка врага с мячом", "HighlightEnemy")
		toggle(gVis, "Звук при угрозе", "Sound")

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		local gGui = foldout("GUI M1 Tackle")
		UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
			S.GuiShown = v
			Widget.Visible = v
		end)
		UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(gGui, "Сбросить позицию GUI", function()
			setWidgetPos(86, 92)
			xSlider.Set(86, true)
			ySlider.Set(92, true)
		end)
		UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					listening = nil
					local key = input.KeyCode
					local dribbleKey = shared.AutoDribble and shared.AutoDribble.Settings and shared.AutoDribble.Settings.Key
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						S.Key = nil
					elseif key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
						-- клавиша занята панелью — оставляем прежний бинд
					elseif dribbleKey and key == dribbleKey then
						-- клавиша занята Auto Dribble — оставляем прежний бинд
					else
						S.Key = key
					end
					renderBind()
				end
				return
			end

			if gp or not S.Key then
				return
			end
			if input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			end
		end))

		-- отдаём наружу
		shared.AutoTackle = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoTackle)
	if not ok then
		warn("[Yokatta] AutoTackle: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO SLIDE TACKLE
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto M1 Tackle
-- (и тоже ПЕРЕД разделом «СТАРТ»). Отдельный скрипт больше не нужен.
-- Целится в мяч (/e ball), а не в оппонента.
------------------------------------------------------------
do
	local function initAutoSlide()
		local h = Holders.AutoUse
		if not h then
			return
		end
		-- UI.ClearPlaceholder(h) уже вызван блоком Auto Dribble.
		-- Если используешь этот блок БЕЗ Auto Dribble — раскомментируй:
		-- UI.ClearPlaceholder(h)

		local player = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoSlide")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaSlideVis")
			if v then
				v:Destroy()
			end
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil, -- бинд вкл/выкл скрипта
			TackleKey = Enum.KeyCode.F, -- клавиша такла в игре

			-- режим и талант (переключаются ТОЛЬКО в панели)
			Mode = 1, -- 1: мяч у оппонента | 2: у оппонента или на земле
			Glide = false,

			-- слайд
			SlideSpeed = 31.5, -- студ/сек
			GlideSpeed = 38, -- студ/сек с Glide
			SlideTime = 1.0, -- сек
			HitboxSize = 6, -- сторона куба хитбокса
			SlideStartLag = 0, -- через сколько сек после нажатия персонаж реально скользит
			GroundOffset = 3, -- от центра персонажа до земли

			-- точность прицела
			Safety = 1, -- запас: мяч должен быть уверенно внутри хитбокса
			Uncertainty = 0.15, -- доля пути мяча, на которую сжимаем запас
			AbortSlack = 1, -- перед самым нажатием проверка мягче на столько студ
			TrackWindow = 0.3, -- история позиций мяча (сек)
			TrackMinSpan = 0.06, -- мин. интервал для измерения скорости мяча

			-- пинг и задержки
			PingSmooth = 1, -- 1 = без сглаживания, меньше = плавнее
			PingMin = 0,
			PingMax = 1,
			PingMult = 1,
			PingExtra = 0,
			InputFrame = 0.017,
			MaxPingRTT = 0.4, -- если пинг туда-обратно больше, не кастуем
			PreAimTime = 0.05, -- сколько сек доворачиваемся перед нажатием
			KeyHold = 0.05, -- удержание клавиши такла
			HoldExtra = 0.15, -- сколько ещё держим управление после слайда
			HoldDuringSlide = true, -- пока слайд идёт, подруливаем взглядом к мячу
			AbortCooldown = 0.1, -- пауза после отменённого каста
			FireDelay = 0.6, -- не чаще чем раз в N сек

			-- условия
			RespectIFrames = true,

			-- визуал
			ShowAim = false, -- точка встречи
			ShowHitbox = false, -- куб хитбокса на тебе во время каста

			-- GUI
			GuiShown = false,
		}

		-- если у СВОЕГО персонажа в InstanceValue есть любое из этих значений, такл не жмём
		local BLOCKING = {
			{ name = "ChargingKick", enabled = true },
			{ name = "Kick", enabled = true },
			{ name = "SlideTackle", enabled = true },
			{ name = "SlideTackleCooldown", enabled = true },
		}

		local MODES = {
			"1: мяч у оппонента",
			"2: у оппонента или на земле",
		}

		------------------------------------------------------------
		-- СОСТОЯНИЕ
		------------------------------------------------------------
		local busy = false
		local lastCast = 0
		local casts = 0
		local injecting = {}

		local function slideSpeed()
			return S.Glide and S.GlideSpeed or S.SlideSpeed
		end

		------------------------------------------------------------
		-- ПИНГ
		------------------------------------------------------------
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local pingEma = readPing() or player:GetNetworkPing() * 2

		local function oneWay()
			-- Data Ping — это время туда-обратно, в одну сторону идёт половина.
			-- Раньше сюда попадал весь пинг, и упреждение получалось вдвое больше нужного.
			return math.max(0, pingEma * 0.5 * S.PingMult + S.PingExtra)
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ
		------------------------------------------------------------
		local SGui = create("ScreenGui", {
			Name = "YokattaAutoSlide",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 995,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		SGui.Parent = parent

		local widgetPos = { x = 86, y = 80 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(300, 82),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = SGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "Slide Tackle: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local Info1 = create("TextLabel", {
			Position = UDim2.fromOffset(12, 34),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "—",
		})
		Info1.Parent = Widget

		local Info2 = create("TextLabel", {
			Position = UDim2.fromOffset(12, 54),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "—",
		})
		Info2.Parent = Widget

		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			idle = Color3.fromRGB(90, 160, 255),
			blocked = Color3.fromRGB(255, 170, 0),
			warn = Color3.fromRGB(255, 170, 0),
		}

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local lastI1, lastI2 = "", ""
		local function refreshInfo()
			local t1 = string.format(
				"Режим %s | Glide: %s (%s ст/с)",
				tostring(S.Mode),
				S.Glide and "ВКЛ" or "ВЫКЛ",
				tostring(math.floor(slideSpeed() * 10 + 0.5) / 10)
			)
			local t2 = string.format("пинг %d мс | касты: %d", math.floor(oneWay() * 1000 + 0.5), casts)
			if t1 ~= lastI1 then
				lastI1 = t1
				Info1.Text = t1
			end
			if t2 ~= lastI2 then
				lastI2 = t2
				Info2.Text = t2
			end
		end
		refreshInfo()

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local xSlider, ySlider
		local function setWidgetPos(x, y)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		------------------------------------------------------------
		-- ВИЗУАЛ: точка встречи и куб хитбокса
		------------------------------------------------------------
		local visFolder = Instance.new("Folder")
		visFolder.Name = "YokattaSlideVis"
		visFolder.Parent = workspace

		local function visPart(shape, size, color)
			local p = Instance.new("Part")
			p.Shape = shape
			p.Size = size
			p.Transparency = 1
			p.Material = Enum.Material.Neon
			p.Color = color
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.CastShadow = false
			p.Parent = visFolder
			return p
		end

		local AimPart = visPart(Enum.PartType.Ball, Vector3.new(1.5, 1.5, 1.5), Color3.fromRGB(255, 255, 0))
		local HitPart = visPart(Enum.PartType.Block, Vector3.new(6, 6, 6), Color3.fromRGB(0, 170, 255))

		local function showAim(pos)
			if S.ShowAim and pos then
				AimPart.Position = pos
				AimPart.Transparency = 0.35
			else
				AimPart.Transparency = 1
			end
		end

		local function showHitbox(cf)
			if S.ShowHitbox and cf then
				local s = S.HitboxSize
				HitPart.Size = Vector3.new(s, s, s)
				HitPart.CFrame = cf
				HitPart.Transparency = 0.6
			else
				HitPart.Transparency = 1
			end
		end

		local function hideVisuals()
			AimPart.Transparency = 1
			HitPart.Transparency = 1
		end

		------------------------------------------------------------
		-- ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
		------------------------------------------------------------
		local function flat(v)
			return Vector3.new(v.X, 0, v.Z)
		end

		local function getRoot(char)
			return char and char:FindFirstChild("HumanoidRootPart")
		end

		local function getIV(char)
			return char and char:FindFirstChild("InstanceValue")
		end

		local function hasBlocking(iv)
			if not iv then
				return false
			end
			for _, e in ipairs(BLOCKING) do
				if e.enabled and iv:FindFirstChild(e.name) then
					return true
				end
			end
			return false
		end

		local function hasPossession(char)
			local iv = getIV(char)
			return iv ~= nil and iv:FindFirstChild("Possession") ~= nil
		end

		local function isOpponent(plr)
			if plr == player then
				return false
			end
			local mine = player:FindFirstChild("MatchTeam")
			local theirs = plr:FindFirstChild("MatchTeam")
			if not mine or not theirs then
				return false
			end
			return mine.Value ~= theirs.Value
		end

		-- мяч: workspace.Messi["/e ball"] (кэшируем), запасной поиск по workspace
		local function getBall()
			local e = Life.nearestBall()
			return e and e.inst
		end

		-- целимся в саму модель мяча (Football), а не в Collider
		local function getBallPart()
			local e = Life.nearestBall()
			return e and e.part
		end

		local function ballRadius(part)
			return math.max(part.Size.X, part.Size.Y, part.Size.Z) / 2
		end

		-- скорость мяча по истории позиций
		local samples = {}
		local samplesPart = nil
		Life.casting[#Life.casting + 1] = function()
			return busy
		end
		Life.track(RunService.Heartbeat:Connect(function()
			local p = readPing()
			if p then
				p = math.clamp(p, S.PingMin, S.PingMax)
				pingEma = pingEma + (p - pingEma) * math.clamp(S.PingSmooth, 0.01, 1)
			end

			if not S.Enabled then
				if #samples > 0 then
					table.clear(samples)
				end
				return
			end

			local part = getBallPart()
			if not part then
				table.clear(samples)
				return
			end
			if part ~= samplesPart then
				samplesPart = part -- другой мяч: старая история дала бы ложную скорость
				table.clear(samples)
			end
			local now = os.clock()
			samples[#samples + 1] = { t = now, p = part.Position }
			while #samples > 1 and now - samples[1].t > S.TrackWindow do
				table.remove(samples, 1)
			end
		end))

		local function ballVelocity(part)
			local newest = samples[#samples]
			if newest then
				for i = #samples - 1, 1, -1 do
					local span = newest.t - samples[i].t
					if span >= S.TrackMinSpan then
						return (newest.p - samples[i].p) / span
					end
				end
			end
			return part.AssemblyLinearVelocity
		end

		local function predictBall(pos, vel, t, floorY)
			local x = pos.X + vel.X * t
			local z = pos.Z + vel.Z * t
			local y = pos.Y
			if math.abs(vel.Y) > 1 then
				y = pos.Y + vel.Y * t - 0.5 * workspace.Gravity * t * t
				y = math.max(y, math.min(pos.Y, floorY))
			end
			return Vector3.new(x, y, z)
		end

		local function solveIntercept(D, V, Sp)
			local a = V:Dot(V) - Sp * Sp
			local b = 2 * D:Dot(V)
			local c = D:Dot(D)
			if math.abs(a) < 1e-6 then
				if math.abs(b) < 1e-6 then
					return nil
				end
				local t = -c / b
				return t > 0 and t or nil
			end
			local disc = b * b - 4 * a * c
			if disc < 0 then
				return nil
			end
			local sq = math.sqrt(disc)
			local t1 = (-b - sq) / (2 * a)
			local t2 = (-b + sq) / (2 * a)
			local best
			for _, t in ipairs({ t1, t2 }) do
				if t > 0 and (not best or t < best) then
					best = t
				end
			end
			return best
		end

		-- можно ли сейчас бить по состоянию мяча и режиму
		local function ballAllowed()
			local ball = getBall()
			local ballIV = ball and ball:FindFirstChild("InstanceValue")
			if S.RespectIFrames and ballIV and ballIV:FindFirstChild("IFrames") then
				return false
			end

			local ballHeld = ballIV ~= nil and ballIV:FindFirstChild("Possession") ~= nil

			local holder
			for _, plr in ipairs(Players:GetPlayers()) do
				local ch = plr.Character
				if ch and hasPossession(ch) then
					holder = plr
					break
				end
			end

			if holder then
				if holder == player or not isOpponent(holder) then
					return false
				end
				if S.RespectIFrames then
					local iv = getIV(holder.Character)
					if iv and iv:FindFirstChild("IFrames") then
						return false
					end
				end
				return true
			end

			if ballHeld then
				return true
			end

			return S.Mode == 2
		end

		------------------------------------------------------------
		-- ПРИЦЕЛ
		------------------------------------------------------------
		local function intercept(A, part, bvel, radius, lead)
			local B = predictBall(part.Position, bvel, lead, A.Y - S.GroundOffset + radius)
			local D = flat(B - A)
			if D.Magnitude < 0.1 then
				return D, 0, B
			end
			local V = flat(bvel)
			local sigma = solveIntercept(D, V, slideSpeed())
			if not sigma then
				return nil
			end
			return D + V * sigma, sigma, B
		end

		-- возвращает направление взгляда и точку встречи (или nil)
		local function plan(root, part, preLead, relax)
			local d = oneWay()
			if d * 2 > S.MaxPingRTT then
				return nil
			end
			local slack = relax and S.AbortSlack or 0
			local HALF = S.HitboxSize / 2

			local L = S.SlideStartLag
			local lead0 = preLead + d * 2 + S.InputFrame

			local myVel = flat(root.AssemblyLinearVelocity)
			local A = root.Position + myVel * (preLead + L)

			local bvel = ballVelocity(part)
			local radius = ballRadius(part)

			local toAim, sigma = intercept(A, part, bvel, radius, lead0 + L)
			if not toAim then
				return nil
			end

			local travel = toAim.Magnitude
			local dir = (travel >= 0.1) and toAim.Unit or flat(root.CFrame.LookVector)
			if dir.Magnitude < 0.1 then
				return nil
			end

			local speed = flat(bvel).Magnitude
			local margin = HALF
				+ radius
				- S.Safety
				+ slack
				- speed * (lead0 + L + math.min(sigma, S.SlideTime)) * S.Uncertainty
			if margin <= 0 then
				return nil
			end

			if travel > slideSpeed() * S.SlideTime + margin then
				return nil
			end

			local floorY = A.Y - S.GroundOffset + radius
			local Bf = predictBall(part.Position, bvel, lead0 + L + sigma, floorY)
			local hv = HALF + radius - S.Safety + slack
			if math.abs(part.Position.Y - A.Y) > hv or math.abs(Bf.Y - A.Y) > hv then
				return nil
			end

			local p = A + toAim
			return dir, Vector3.new(p.X, floorY, p.Z)
		end

		-- подруливание во время слайда
		local function aimNow(root, part, lead)
			local bvel = ballVelocity(part)
			local radius = ballRadius(part)
			local toAim = intercept(root.Position, part, bvel, radius, lead)
			if not toAim or toAim.Magnitude < 0.1 then
				return nil
			end
			local p = root.Position + toAim
			return toAim.Unit, Vector3.new(p.X, root.Position.Y - S.GroundOffset + radius, p.Z)
		end

		------------------------------------------------------------
		-- КАСТ
		------------------------------------------------------------
		local function pressKey(key)
			if not VIM then
				return
			end
			injecting[key] = (injecting[key] or 0) + 1
			VIM:SendKeyEvent(true, key, false, game)
			task.wait(S.KeyHold)
			VIM:SendKeyEvent(false, key, false, game)
			task.delay(0.15, function()
				injecting[key] = (injecting[key] or 1) - 1
				if injecting[key] <= 0 then
					injecting[key] = nil
				end
			end)
		end

		-- 1) PRE_AIM доворачиваемся, каждый кадр перепроверяя условия
		-- 2) нажимаем такл
		-- 3) держим взгляд, пока слайд идёт на сервере
		local function cast(key)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) then
				return
			end

			busy = true
			Life.lockRot(hum)

			local startT = os.clock()
			local pressT = nil
			local currentDir = flat(root.CFrame.LookVector)
			local conn

			local function finish(aborted)
				if conn then
					conn:Disconnect()
				end
				if hum.Parent then
					Life.unlockRot(hum)
				end
				if aborted then
					lastCast = os.clock() - S.FireDelay + S.AbortCooldown
				end
				hideVisuals()
				busy = false
			end

			conn = Life.track(RunService.RenderStepped:Connect(function()
				local now = os.clock()
				if not root.Parent or hum.Health <= 0 or not S.Enabled then
					finish(pressT == nil)
					return
				end

				local part = getBallPart()

				-- после нажатия
				if pressT then
					local since = now - pressT
					local d = oneWay()
					if since > d + S.SlideStartLag + S.SlideTime + S.HoldExtra or hasPossession(char) then
						finish(false)
						return
					end
					if S.HoldDuringSlide and part and since > d then
						local dir, point = aimNow(root, part, d)
						if dir then
							currentDir = dir
							showAim(point)
						end
					end
					showHitbox(root.CFrame)
					root.CFrame = CFrame.lookAt(root.Position, root.Position + currentDir)
					return
				end

				-- до нажатия: перепроверяем всё
				if not part or hasBlocking(getIV(char)) or not ballAllowed() then
					finish(true)
					return
				end

				local elapsed = now - startT
				local dir, point = plan(root, part, math.max(S.PreAimTime - elapsed, 0), true)
				if not dir then
					finish(true)
					return
				end

				currentDir = dir
				showAim(point)
				root.CFrame = CFrame.lookAt(root.Position, root.Position + currentDir)

				if elapsed >= S.PreAimTime then
					pressT = now
					casts += 1
					task.spawn(pressKey, key)
				end
			end))
		end

		------------------------------------------------------------
		-- ОСНОВНОЙ ЦИКЛ
		------------------------------------------------------------
		local infoTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			infoTimer += dt
			if infoTimer >= 0.25 then
				infoTimer = 0
				if S.GuiShown then
					refreshInfo()
				end
			end

			if not S.Enabled then
				return
			end
			if busy then
				setStatus("danger", "Слайд: каст!")
				return
			end

			if not VIM then
				setStatus("warn", "Нет VirtualInputManager")
				return
			end

			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) or hum.Health <= 0 then
				setStatus("idle", "Нет персонажа")
				return
			end

			if hasBlocking(getIV(char)) then
				setStatus("blocked", "Слайд: заблокирован")
				return
			end

			local now = os.clock()
			if now - lastCast < S.FireDelay then
				return
			end

			if not ballAllowed() then
				setStatus("idle", "Ждёт мяч (режим " .. tostring(S.Mode) .. ")")
				hideVisuals()
				return
			end

			local part = getBallPart()
			if not part then
				setStatus("idle", "Нет мяча")
				hideVisuals()
				return
			end

			local dir, point = plan(root, part, S.PreAimTime, false)
			if dir then
				lastCast = now
				showAim(point)
				task.spawn(cast, S.TackleKey)
			else
				setStatus("on", "Slide Tackle: ВКЛ")
				hideVisuals()
			end
		end))

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "Slide Tackle: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				setStatus("on", "Slide Tackle: ВКЛ")
			else
				hideVisuals()
				refreshOffText()
			end
		end
		refreshOffText()

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function foldout(title)
			local btn, g
			btn = UI.Button(h, "▸ " .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = false
			return g
		end

		-- бинды: клик -> нажми клавишу; Esc/Backspace очищают (только у бинда вкл/выкл)
		local listening = nil -- { field, render, canClear }

		local function isReserved(key, field)
			if key == CONFIG.ToggleKey or key == CONFIG.CursorKey then
				return true
			end
			local d = shared.AutoDribble and shared.AutoDribble.Settings
			if d and d.Key == key then
				return true
			end
			local t = shared.AutoTackle and shared.AutoTackle.Settings
			if t and t.Key == key then
				return true
			end
			local other = (field == "Key") and "TackleKey" or "Key"
			if S[other] == key then
				return true
			end
			return false
		end

		local function bindRow(labelText, field, canClear)
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = labelText,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row

			local function render()
				btn.Text = S[field] and S[field].Name or "—"
			end
			render()
            			Persist.addId("bind/AutoSlide/" .. field, "bind", function() return S[field] end,
				function(k) S[field] = k; render(); refreshOffText() end)

			btn.MouseButton1Click:Connect(function()
				if listening then
					listening.render()
				end
				listening = { field = field, render = render, canClear = canClear }
				btn.Text = "Нажми клавишу…"
			end)
			return render
		end

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO SLIDE TACKLE")
		local mainToggle = UI.Toggle(h, "Auto Slide Tackle", false, setEnabled)

		local renderToggleBind = bindRow("Бинд вкл/выкл", "Key", true)
		bindRow("Клавиша такла в игре", "TackleKey", false)

		-- режим (только из панели)
		local modeBtn
		modeBtn = UI.Button(h, "Режим: " .. MODES[S.Mode], function()
			S.Mode = S.Mode % #MODES + 1
			modeBtn.Text = "Режим: " .. MODES[S.Mode]
			refreshInfo()
		end)
        		Persist.addId("AutoSlide/Mode", "choice", function() return S.Mode end, function(v)
			if MODES[v] then S.Mode = v; modeBtn.Text = "Режим: " .. MODES[v]; refreshInfo() end
		end)

		-- Glide (только из панели)
		UI.Toggle(h, "Glide (талант)", S.Glide, function(v)
			S.Glide = v
			refreshInfo()
		end)

		UI.Note(
			h,
			"Целится в мяч (/e ball) и жмёт такл с упреждением по пингу, скорости мяча и твоему движению. Режим 1 — бьёт только когда мяч у оппонента, режим 2 — ещё и когда мяч свободен на земле. Режим и Glide переключаются только здесь, горячих клавиш на них нет. Бинд: нажми кнопку справа, затем клавишу."
		)

		------------------------------------------------------------
		-- UI: СЛАЙД И ХИТБОКС
		------------------------------------------------------------
		local gSlide = foldout("Слайд и хитбокс")
		slider(gSlide, "Скорость слайда (студ/с)", 5, 100, "SlideSpeed", 1, refreshInfo)
		slider(gSlide, "Скорость слайда с Glide (студ/с)", 5, 150, "GlideSpeed", 1, refreshInfo)
		slider(gSlide, "Длительность слайда (сек)", 0.2, 3, "SlideTime", 2)
		slider(gSlide, "Размер хитбокса (куб)", 1, 30, "HitboxSize", 2)
		slider(gSlide, "Задержка старта слайда (сек)", 0, 0.5, "SlideStartLag", 3)
		slider(gSlide, "Высота центра над землёй", 0, 8, "GroundOffset", 2)

		------------------------------------------------------------
		-- UI: ТОЧНОСТЬ
		------------------------------------------------------------
		local gAim = foldout("Точность прицела")
		slider(gAim, "Запас уверенности (студы)", -3, 6, "Safety", 2)
		slider(gAim, "Сжатие по скорости мяча", 0, 1, "Uncertainty", 3)
		slider(gAim, "Мягкость перед нажатием (студы)", 0, 6, "AbortSlack", 2)
		slider(gAim, "История позиций мяча (сек)", 0.05, 1, "TrackWindow", 2)
		slider(gAim, "Мин. интервал скорости мяча (сек)", 0.01, 0.3, "TrackMinSpan", 3)

		------------------------------------------------------------
		-- UI: ПИНГ И ЗАДЕРЖКИ
		------------------------------------------------------------
		local gPing = foldout("Пинг и задержки")
		slider(gPing, "Множитель пинга", 0, 4, "PingMult", 2)
		slider(gPing, "Поправка к пингу (сек)", -0.2, 0.5, "PingExtra", 3)
		slider(gPing, "Сглаживание пинга (1 = нет)", 0.05, 1, "PingSmooth", 2)
		slider(gPing, "Мин. пинг (сек)", 0, 1, "PingMin", 3)
		slider(gPing, "Макс. пинг (сек)", 0.05, 2, "PingMax", 2)
		slider(gPing, "Задержка кадра (сек)", 0, 0.1, "InputFrame", 3)
		slider(gPing, "Макс. RTT для каста (сек)", 0.05, 1.5, "MaxPingRTT", 2)
		slider(gPing, "Доворот перед нажатием (сек)", 0, 0.3, "PreAimTime", 3)
		slider(gPing, "Удержание клавиши (сек)", 0.01, 0.3, "KeyHold", 3)
		slider(gPing, "Держать управление после слайда (сек)", 0, 0.5, "HoldExtra", 2)
		toggle(gPing, "Подруливать к мячу во время слайда", "HoldDuringSlide")
		slider(gPing, "Пауза после отмены (сек)", 0, 1, "AbortCooldown", 2)
		slider(gPing, "Мин. интервал между кастами (сек)", 0.1, 3, "FireDelay", 2)

		------------------------------------------------------------
		-- UI: УСЛОВИЯ
		------------------------------------------------------------
		local gCond = foldout("Условия и блокировки")
		toggle(gCond, "Не бить, если у мяча/держателя IFrames", "RespectIFrames")
		UI.Section(gCond, "НЕ ЖАТЬ ТАКЛ, ЕСЛИ У МЕНЯ ЕСТЬ")
		for _, e in ipairs(BLOCKING) do
			UI.Toggle(gCond, e.name, e.enabled, function(v)
				e.enabled = v
			end)
		end

		------------------------------------------------------------
		-- UI: ВИЗУАЛ
		------------------------------------------------------------
		local gVis = foldout("Визуал")
		toggle(gVis, "Точка встречи (прицел)", "ShowAim", function()
			if not S.ShowAim then
				AimPart.Transparency = 1
			end
		end)
		toggle(gVis, "Куб хитбокса во время каста", "ShowHitbox", function()
			if not S.ShowHitbox then
				HitPart.Transparency = 1
			end
		end)

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		local gGui = foldout("GUI Slide Tackle")
		UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
			S.GuiShown = v
			Widget.Visible = v
		end)
		UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(gGui, "Сбросить позицию GUI", function()
			setWidgetPos(86, 80)
			xSlider.Set(86, true)
			ySlider.Set(80, true)
		end)
		UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local l = listening
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						if l.canClear then
							S[l.field] = nil
						end
					elseif not isReserved(key, l.field) then
						S[l.field] = key
					end
					l.render()
					refreshOffText()
				end
				return
			end

			if gp or not S.Key then
				return
			end
			-- игнорируем виртуальное нажатие такла самим скриптом
			if injecting[input.KeyCode] then
				return
			end
			if input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			end
		end))

		-- отдаём наружу
		shared.AutoSlide = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoSlide)
	if not ok then
		warn("[Yokatta] AutoSlide: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO SHOT
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto Slide Tackle
-- (и тоже ПЕРЕД разделом «СТАРТ»). Отдельный скрипт больше не нужен.
-- Использует призрака из LagGhost (workspace.lagghost).
------------------------------------------------------------
do
	local function initAutoShot()
		local h = Holders.AutoUse
		if not h then
			return
		end
		-- UI.ClearPlaceholder(h) уже вызван блоком Auto Dribble.
		-- Если используешь этот блок БЕЗ Auto Dribble — раскомментируй:
		-- UI.ClearPlaceholder(h)

		local LocalPlayer = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoShot")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaShotVis")
			if v then
				v:Destroy()
			end
			pcall(function()
				RunService:UnbindFromRenderStep("YokattaShotLoft")
			end)
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil, -- бинд вкл/выкл
			LoftKey = nil, -- бинд Loft вкл/выкл

			-- хитбокс вокруг призрака (обычный)
			BoxX = 19,
			BoxY = 40,
			BoxZ = 18.5,
			ReachY = 40, -- высота досягаемости без прыжка

			-- режим потока (Flow = Galaxy)
			UseFlow = true,
			FlowX = 26,
			FlowY = 46,
			FlowZ = 26,
			FlowReachY = 46,
			FlowHoldTrim = 1, -- уменьшение полувысоты, когда Hold M1

			-- режим Inbox
			UseInbox = true,
			InboxX = 12,
			InboxY = 40,
			InboxZ = 12,
			InboxReachY = 40,
			InboxFlowX = 18.5,
			InboxFlowY = 46,
			InboxFlowZ = 18.5,
			InboxFlowReachY = 46,
			InboxHoldTrim = 1,

			-- предсказание мяча
			Horizon = 0.6,
			Step = 0.01,
			UseGravity = false,
			LeadExtra = 0,
			KickedMode = 1, -- 1: пропускать мяч с Kicked | 2: бить только с Kicked | 3: не проверять

			-- пинг
			UseRealPing = true,
			FallbackPingMs = 120,
			PingSmooth = 0.25,
			PingUpdateEvery = 0.2,
			PingMin = 0.01,
			PingMax = 0.5,
			PingOffset = 0, -- + раньше, - позже
			HitDelayMult = 1,
			EarlyNoHoldMult = 1, -- если Hold не активен, бьём раньше на пинг × это

			-- клик
			ClickCooldown = 0.15,
			RepeatCooldown = 0.5,
			ClickHold = 0.03, -- сколько держим M1 при авто-ударе
			RequireCharging = true, -- Hold M1 только при ChargingKick

			-- прыжок
			AutoJump = true,
			JumpPingMult = 1,
			MinLift = 0.5,
			JumpOverreach = 2.75,
			JumpHorizon = 1.0,
			JumpCooldown = 0.5,
			JumpAfterHitCooldown = 0.25,
			JumpTapTime = 0.05,
			BlockGameJump = true, -- авто-прыжок выключен: после удара не даём персонажу прыгнуть
			KeepMouse = false, -- снимать Shift Lock, если его включил сам удар
			LateTolerance = 0.03,

			-- Loft (взгляд вверх перед ударом)
			Loft = false,
			LoftPitch = 89,
			LoftPre = 0.05,
			LoftHold = 0.15,
			LoftAfterClick = 0.1,

			-- визуал
			ShowHitbox = false,

			-- GUI
			GuiShown = false,
		}

		local TARGET_NAME = "lagghost"
		local VALUES_FOLDER_NAME = "InstanceValue"
		local POSSESSION_NAME = "Possession"
		local KICKED_NAME = "Kicked"
		local CHARGING_NAME = "ChargingKick"
		local FLOW_NAME = "Flow"
		local FLOW_VALUE = "Galaxy"
		local INBOX_NAME = "Inbox"

		local KICKED_MODES = {
			"1: пропускать мяч с Kicked",
			"2: бить только мяч с Kicked",
			"3: не проверять Kicked",
		}

		local NORMAL_COLOR = Color3.fromRGB(0, 170, 255)
		local HIT_COLOR = Color3.fromRGB(255, 0, 0)

		------------------------------------------------------------
		-- СОСТОЯНИЕ
		------------------------------------------------------------
		local jumpActive = false
		local jumpedAt = -10
		local jumpHitAbs = nil
		local groundY = nil
		local lastClick = -10
		local armed = true
		local m1Held = false
		local holdMode = false
		local flowActive, inboxActive = false, false
		local loftUntil = 0

		local hbSize = Vector3.new(S.BoxX, S.BoxY, S.BoxZ)
		local groundReach = S.ReachY

		local pingSec = S.FallbackPingMs / 1000
		local lastPingRead = 0
		local currentEta, currentLift, currentJumpIn = nil, nil, nil
		local shotCount = 0

		------------------------------------------------------------
		-- ПИНГ
		------------------------------------------------------------
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local function updatePing(now)
			if not S.UseRealPing then
				pingSec = S.FallbackPingMs / 1000
				return
			end
			if now - lastPingRead < S.PingUpdateEvery then
				return
			end
			lastPingRead = now
			local p = readPing()
			if p then
				p = math.clamp(p, S.PingMin, S.PingMax)
				pingSec = pingSec + (p - pingSec) * math.clamp(S.PingSmooth, 0.01, 1)
			end
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ
		------------------------------------------------------------
		local PGui = create("ScreenGui", {
			Name = "YokattaAutoShot",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 994,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		PGui.Parent = parent

		local widgetPos = { x = 14, y = 35 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(280, 128),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = PGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "Auto Shot: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local infoLabels, infoCache = {}, {}
		for i = 1, 4 do
			local l = create("TextLabel", {
				Position = UDim2.fromOffset(12, 32 + (i - 1) * 20),
				Size = UDim2.new(1, -24, 0, 16),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = C.TextMid,
				Text = "—",
			})
			l.Parent = Widget
			infoLabels[i] = l
			infoCache[i] = ""
		end

		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			idle = Color3.fromRGB(90, 160, 255),
			warn = Color3.fromRGB(255, 170, 0),
		}

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local function setInfo(i, text)
			if infoCache[i] == text then
				return
			end
			infoCache[i] = text
			infoLabels[i].Text = text
		end

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local xSlider, ySlider
		local function setWidgetPos(x, y)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		local function refreshInfo()
			if not S.Enabled then
				setInfo(1, "ETA: -  |  Lift: -")
				setInfo(2, "Jump: -  |  M1: -")
				setInfo(3, string.format("Пинг: %d мс", math.floor(pingSec * 1000 + 0.5)))
				setInfo(4, "Loft: " .. (S.Loft and "ВКЛ" or "ВЫКЛ") .. " [" .. (S.LoftKey and S.LoftKey.Name or "—") .. "]")
				return
			end
			local eta = currentEta and string.format("ETA: %.3fс", currentEta) or "ETA: -"
			local lift = currentLift and string.format("Lift: %.1f", currentLift) or "Lift: -"
			local jump
			if jumpActive then
				jump = "Jump: AIR"
			elseif currentJumpIn then
				jump = string.format("Jump in: %.3fс", math.max(currentJumpIn, 0))
			else
				jump = "Jump: -"
			end
			setInfo(1, eta .. "  |  " .. lift)
			setInfo(2, jump .. "  |  M1: " .. (holdMode and "HOLD" or "early"))
			setInfo(
				3,
				string.format("Пинг: %d мс | выстрелы: %d", math.floor(pingSec * 1000 + 0.5), shotCount)
			)
			setInfo(
				4,
				"Loft: "
					.. (S.Loft and "ВКЛ" or "ВЫКЛ")
					.. (flowActive and " | FLOW" or "")
					.. (inboxActive and " | INBOX" or "")
			)
		end

		------------------------------------------------------------
		-- ВИЗУАЛ: куб хитбокса
		------------------------------------------------------------
		local visFolder = Instance.new("Folder")
		visFolder.Name = "YokattaShotVis"
		visFolder.Parent = workspace

		local hitbox = Instance.new("Part")
		hitbox.Name = "Hitbox"
		hitbox.Size = hbSize
		hitbox.Color = NORMAL_COLOR
		hitbox.Material = Enum.Material.Neon
		hitbox.Transparency = 1
		hitbox.Anchored = true
		hitbox.CanCollide = false
		hitbox.CanTouch = false
		hitbox.CanQuery = false
		hitbox.CastShadow = false
		hitbox.Parent = visFolder

		local function restyle()
			hitbox.Transparency = (S.Enabled and S.ShowHitbox) and 0.6 or 1
		end

		------------------------------------------------------------
		-- ВВОД
		------------------------------------------------------------
		local spaceDown = false
		local guardToken = 0

		-- после авто-удара: не даём игре включить Shift Lock и (если авто-прыжок
		-- выключен) подпрыгнуть. Свои нажатия игрока не трогаем.
		local function guardAfterClick()
			local wasLocked = UIS.MouseBehavior == Enum.MouseBehavior.LockCenter
			local keepMouse = S.KeepMouse and not wasLocked
			local char = LocalPlayer.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local noJump = not S.AutoJump and S.BlockGameJump and hum ~= nil
			if not keepMouse and not noJump then
				return
			end
			guardToken += 1
			local my = guardToken
			local t0 = os.clock()
			local Jumping = Enum.HumanoidStateType.Jumping
			local blocked = false
			task.spawn(function()
				repeat
					if keepMouse then
						if (Life.lockKeyAt or 0) > t0 or UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
							keepMouse = false -- игрок сам включил Shift Lock / крутит камеру
						elseif UIS.MouseBehavior == Enum.MouseBehavior.LockCenter then
							UIS.MouseBehavior = Enum.MouseBehavior.Default
						end
					end
					if noJump and hum.Parent then
						local want = not S.AutoJump and not UIS:IsKeyDown(Enum.KeyCode.Space)
						if want ~= blocked then
							blocked = want
							hum:SetStateEnabled(Jumping, not want)
						end
					end
					RunService.Heartbeat:Wait()
				until my ~= guardToken or os.clock() - t0 > 0.4 or not S.Enabled
				if blocked and hum.Parent then
					hum:SetStateEnabled(Jumping, true)
				end
			end)
		end

		local function clickM1()
			local sent = Life.click(VIM, (m1Held or holdMode) and 0 or S.ClickHold)
			if sent then
				guardAfterClick()
			end
			return sent
		end

		local function releaseSpace()
			if spaceDown then
				spaceDown = false
				VIM:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
			end
		end

		local function tapJump()
			if not VIM or not S.AutoJump or spaceDown then
				return
			end
			spaceDown = true
			VIM:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
			task.delay(S.JumpTapTime, releaseSpace)
		end

		-- авто-прыжок выключили: отменяем запланированное и отпускаем Space
		local function cancelJump()
			jumpActive = false
			jumpHitAbs = nil
			releaseSpace()
		end

		-- реальное зажатие ЛКМ (свои виртуальные клики игнорируем по времени)
		Life.track(UIS.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				if not Life.synthetic then
					m1Held = true
				end
			end
		end))
		Life.track(UIS.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				if not Life.synthetic then
					m1Held = false
				end
			end
		end))

		------------------------------------------------------------
		-- LOFT: принудительный взгляд вверх, пока не истёк loftUntil
		------------------------------------------------------------
		Life.bindRS("YokattaShotLoft", Enum.RenderPriority.Camera.Value + 1, function()
			if os.clock() >= loftUntil then
				return
			end
			local cam = workspace.CurrentCamera
			if not cam then
				return
			end
			local cf = cam.CFrame
			local look = cf.LookVector
			local yaw = math.atan2(-look.X, -look.Z)
			local pitch = math.rad(math.clamp(S.LoftPitch, 0, 89))
			cam.CFrame = CFrame.new(cf.Position) * CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
		end)

		------------------------------------------------------------
		-- ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
		------------------------------------------------------------
		local function getTargetPart(obj)
			if not obj then
				return nil
			end
			if obj:IsA("BasePart") then
				return obj
			end
			if obj:IsA("Model") then
				return obj.PrimaryPart
					or obj:FindFirstChild("HumanoidRootPart")
					or obj:FindFirstChildWhichIsA("BasePart", true)
			end
		end

		local function ballHasMarker(ball, markerName)
			local current = ball
			while current and current ~= workspace do
				local vf = current:FindFirstChild(VALUES_FOLDER_NAME)
				if vf and vf:FindFirstChild(markerName) then
					return true
				end
				if current:FindFirstChild(markerName) then
					return true
				end
				current = current.Parent
			end
			return false
		end

		-- true = мяч пропускаем (не бьём)
		local function ballIsBlocked(ball)
			if ballHasMarker(ball, POSSESSION_NAME) then
				return true
			end
			if S.KickedMode == 1 then
				return ballHasMarker(ball, KICKED_NAME)
			elseif S.KickedMode == 2 then
				return not ballHasMarker(ball, KICKED_NAME)
			end
			return false
		end

		-- кэш мячей
		-- общий список: Life.getBalls(), всегда модель Football (не Collider)
		local ballTrackers = setmetatable({}, { __mode = "k" })

		local function newTracker()
			return { pos = nil, t = nil, vel = Vector3.zero }
		end

		local function updateTracker(tr, pos, now)
			if tr.pos and now > tr.t then
				local instant = (pos - tr.pos) / (now - tr.t)
				if instant.Magnitude > 1500 then
					tr.vel = Vector3.zero
				else
					tr.vel = tr.vel:Lerp(instant, 0.5)
				end
			end
			tr.pos = pos
			tr.t = now
		end

		local ghostTracker = newTracker()

		-- режимы персонажа
		local function hasInbox()
			local character = LocalPlayer.Character
			local f = character and character:FindFirstChild(VALUES_FOLDER_NAME)
			local inbox = f and f:FindFirstChild(INBOX_NAME)
			if not inbox then
				return false
			end
			local matchTeam = LocalPlayer:FindFirstChild("MatchTeam")
			if not matchTeam then
				return false
			end
			local v
			if inbox:IsA("ValueBase") then
				v = inbox.Value
			else
				v = inbox:GetAttribute("Value")
			end
			return v ~= nil and tostring(v) == tostring(matchTeam.Value)
		end

		local function isGalaxyFlow()
			local character = LocalPlayer.Character
			local f = character and character:FindFirstChild(VALUES_FOLDER_NAME)
			local flow = f and f:FindFirstChild(FLOW_NAME)
			if not flow then
				return false
			end
			if flow:IsA("ValueBase") then
				return tostring(flow.Value) == FLOW_VALUE
			end
			return tostring(flow:GetAttribute("Value")) == FLOW_VALUE
		end

		local function hasChargingKick()
			local character = LocalPlayer.Character
			local f = character and character:FindFirstChild(VALUES_FOLDER_NAME)
			return f ~= nil and f:FindFirstChild(CHARGING_NAME) ~= nil
		end

		-- размер хитбокса и высота по текущему режиму (читаем из S каждый кадр)
		local function applyMode(flow, inbox)
			flowActive, inboxActive = flow, inbox
			if inbox and flow then
				hbSize = Vector3.new(S.InboxFlowX, S.InboxFlowY, S.InboxFlowZ)
				groundReach = S.InboxFlowReachY
			elseif inbox then
				hbSize = Vector3.new(S.InboxX, S.InboxY, S.InboxZ)
				groundReach = S.InboxReachY
			elseif flow then
				hbSize = Vector3.new(S.FlowX, S.FlowY, S.FlowZ)
				groundReach = S.FlowReachY
			else
				hbSize = Vector3.new(S.BoxX, S.BoxY, S.BoxZ)
				groundReach = S.ReachY
			end
			-- хитбокс стоит по центру призрака, поэтому без прыжка он достаёт только до своей
			-- верхней грани. Раньше высота была в 2 раза больше, и прыжок планировался
			-- на мячи, до которых всё равно не достать.
			groundReach = math.min(groundReach, hbSize.Y / 2)
			if hitbox.Size ~= hbSize then
				hitbox.Size = hbSize
			end
		end

		------------------------------------------------------------
		-- ПРЕДСКАЗАНИЕ
		------------------------------------------------------------
		local function ballRadius(part)
			return Life.ballRadius(part)
		end

		-- мяч не успеет войти в хитбокс за horizon секунд — траекторию не считаем
		local function tooFar(part, vel, ghostVel, horizon, extraUp)
			local fall = S.UseGravity and 0.5 * workspace.Gravity * horizon * horizon or 0
			local reach = hbSize.Magnitude / 2 + ballRadius(part) + (extraUp or 0)
				+ (vel - ghostVel).Magnitude * horizon + fall
			return (part.Position - hitbox.Position).Magnitude > reach
		end

		local function ballPosAt(part, vel, t)
			local accel = S.UseGravity and Vector3.new(0, -workspace.Gravity, 0) or Vector3.zero
			return part.Position + vel * t + accel * (0.5 * t * t)
		end

		local function predictTimeToHit(part, vel, ghostVel)
			if tooFar(part, vel, ghostVel, S.Horizon) then
				return nil
			end
			local cf = hitbox.CFrame
			local rotation = cf.Rotation
			local ghostPos = cf.Position
			local r = ballRadius(part)
			local half = hbSize / 2 + Vector3.new(r, r, r)
			if holdMode and (flowActive or inboxActive) then
				local trim = inboxActive and S.InboxHoldTrim or S.FlowHoldTrim
				half = Vector3.new(half.X, half.Y - trim, half.Z)
			end

			local t = 0
			while t <= S.Horizon do
				local bp = ballPosAt(part, vel, t)
				local rel = rotation:PointToObjectSpace(bp - (ghostPos + ghostVel * t))
				if math.abs(rel.X) <= half.X and math.abs(rel.Y) <= half.Y and math.abs(rel.Z) <= half.Z then
					return t
				end
				t += math.max(0.002, S.Step)
			end
			return nil
		end

		-- модель прыжка по оси Y
		local function jumpParams(humanoid)
			local g = workspace.Gravity
			local v0
			if humanoid.UseJumpPower then
				v0 = humanoid.JumpPower
			else
				v0 = math.sqrt(2 * g * humanoid.JumpHeight)
			end
			return v0 * v0 / (2 * g), v0 / g
		end

		local function timeToReach(hh, apex, T)
			local x = math.clamp(hh / apex, 0, 1)
			return T * (1 - math.sqrt(1 - x))
		end

		local function jumpHeightAt(dt, apex, T)
			if dt <= 0 or dt >= 2 * T then
				return 0
			end
			local k = 1 - dt / T
			return apex * (1 - k * k)
		end

		local function planJump(part, vel, ghostVel, humanoid, jumpLead)
			if tooFar(part, vel, ghostVel, S.JumpHorizon, 30) then
				return nil
			end
			local apex, T = jumpParams(humanoid)
			local cf = hitbox.CFrame
			local rotation = cf.Rotation
			local ghostPos = cf.Position
			local r = ballRadius(part)
			local halfX = hbSize.X / 2 + r
			local halfZ = hbSize.Z / 2 + r
			local stepT = math.max(0.002, S.Step)

			local t = 0
			while t <= S.JumpHorizon do
				local bp = ballPosAt(part, vel, t)
				local rel = rotation:PointToObjectSpace(bp - (ghostPos + ghostVel * t))

				if math.abs(rel.X) <= halfX and math.abs(rel.Z) <= halfZ then
					local lift = bp.Y - (groundY + groundReach)
					if lift <= S.MinLift then
						return nil
					end
					if lift <= apex + S.JumpOverreach then
						local tau = timeToReach(math.min(lift, apex), apex, T)
						local jumpIn = t - tau - (jumpLead + S.PingOffset)
						if jumpIn >= -S.LateTolerance then
							return { hitIn = t, jumpIn = jumpIn, lift = lift }
						end
					end
				end
				t += stepT
			end
			return nil
		end

		local function replanHitInAir(part, vel, ghostVel, humanoid, now, jumpLead)
			local apex, T = jumpParams(humanoid)
			local cf = hitbox.CFrame
			local rotation = cf.Rotation
			local ghostPos = cf.Position
			local r = ballRadius(part)
			local halfX = hbSize.X / 2 + r
			local halfZ = hbSize.Z / 2 + r
			local startOffset = jumpLead + S.PingOffset
			local stepT = math.max(0.002, S.Step)

			local t = 0
			while t <= S.JumpHorizon do
				local bp = ballPosAt(part, vel, t)
				local rel = rotation:PointToObjectSpace(bp - (ghostPos + ghostVel * t))

				if math.abs(rel.X) <= halfX and math.abs(rel.Z) <= halfZ then
					local dt = now + t - jumpedAt - startOffset
					local reachY = groundY + groundReach + jumpHeightAt(dt, apex, T)
					if bp.Y <= reachY + S.JumpOverreach then
						return t
					end
				end
				t += stepT
			end
			return nil
		end

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local function resetState()
			hitbox.Transparency = 1
			hitbox.Color = NORMAL_COLOR
			currentEta, currentLift, currentJumpIn = nil, nil, nil
			jumpActive = false
			jumpHitAbs = nil
			loftUntil = 0
			armed = true
		end

		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "Auto Shot: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				setStatus("on", "Auto Shot: ВКЛ")
				restyle()
			else
				resetState()
				refreshOffText()
			end
			refreshInfo()
		end

		------------------------------------------------------------
		-- ОСНОВНОЙ ЦИКЛ
		------------------------------------------------------------
		local infoTimer = 0
		Life.track(RunService.RenderStepped:Connect(function(dt)
			infoTimer += dt
			if infoTimer >= 0.1 then
				infoTimer = 0
				if S.GuiShown then
					refreshInfo()
				end
			end

			if not S.Enabled then
				return
			end
			local now = os.clock()
			updatePing(now)

			-- режимы: Flow = Galaxy, Inbox
			local galaxy = S.UseFlow and isGalaxyFlow() or false
			local inbox = S.UseInbox and hasInbox() or false
			applyMode(galaxy, inbox)
			hitbox.Transparency = S.ShowHitbox and 0.6 or 1

			-- Hold M1: M1 зажат (+ ChargingKick, если включено требование)
			holdMode = m1Held and (not S.RequireCharging or hasChargingKick())

			local jumpLead = pingSec * S.JumpPingMult
			currentEta, currentLift, currentJumpIn = nil, nil, nil

			local targetPart = getTargetPart(workspace:FindFirstChild(TARGET_NAME))
			if not targetPart then
				setStatus("idle", "Нет призрака (lagghost)")
				return
			end

			hitbox.CFrame = targetPart.CFrame
			updateTracker(ghostTracker, targetPart.Position, now)

			-- данные по всем мячам
			local list = {}
			for _, e in ipairs(Life.getBalls()) do
				local b = e.part
				local tr = ballTrackers[b]
				if not tr then
					tr = newTracker()
					ballTrackers[b] = tr
				end
				updateTracker(tr, b.Position, now)

				local v = b.AssemblyLinearVelocity
				if v.Magnitude < 0.5 and tr.vel.Magnitude > 1 then
					v = tr.vel
				end
				list[#list + 1] = { part = b, vel = v, possessed = ballIsBlocked(b) }
			end

			if #list == 0 then
				hitbox.Color = NORMAL_COLOR
				setStatus("idle", "Нет мяча")
				return
			end

			-- ближайший по времени удар среди свободных мячей
			local eta = nil
			for _, d in ipairs(list) do
				if not d.possessed then
					local e = predictTimeToHit(d.part, d.vel, ghostTracker.vel)
					if e and (not eta or e < eta) then
						eta = e
					end
				end
			end
			currentEta = eta

			-- момент клика
			local hitDelay = pingSec * S.HitDelayMult
			local early = holdMode and 0 or (pingSec * S.EarlyNoHoldMult)
			local leadTime = (pingSec + S.PingOffset) + hitDelay + S.LeadExtra + early

			-- прыжок
			local hitIn = nil
			local character = LocalPlayer.Character
			local myRoot = character and character:FindFirstChild("HumanoidRootPart")
			local humanoid = character and character:FindFirstChildOfClass("Humanoid")

			if myRoot and humanoid then
				local grounded = humanoid.FloorMaterial ~= Enum.Material.Air

				if grounded and not jumpActive then
					groundY = myRoot.Position.Y
				end

				if jumpActive and ((now - jumpedAt > 0.15 and grounded) or now - jumpedAt > 2) then
					jumpActive = false
					jumpHitAbs = nil
				end

				if jumpActive then
					local bestT = nil
					if groundY then
						for _, d in ipairs(list) do
							if not d.possessed then
								local t = replanHitInAir(d.part, d.vel, ghostTracker.vel, humanoid, now, jumpLead)
								if t and (not bestT or t < bestT) then
									bestT = t
								end
							end
						end
					end
					if bestT then
						jumpHitAbs = now + bestT
					end
					if jumpHitAbs then
						hitIn = jumpHitAbs - now
					end
					currentJumpIn = 0
				else
					local cooldownOk = grounded
						and now - jumpedAt >= S.JumpCooldown
						and now - lastClick >= S.JumpAfterHitCooldown

					if S.AutoJump and groundY and cooldownOk then
						local bestPlan = nil
						for _, d in ipairs(list) do
							if not d.possessed then
								local plan = planJump(d.part, d.vel, ghostTracker.vel, humanoid, jumpLead)
								if plan and (not bestPlan or plan.hitIn < bestPlan.hitIn) then
									bestPlan = plan
								end
							end
						end

						if bestPlan then
							currentLift = bestPlan.lift
							currentJumpIn = bestPlan.jumpIn
							hitIn = bestPlan.hitIn

							if bestPlan.jumpIn <= 0 or bestPlan.hitIn <= leadTime then
								jumpActive = true
								jumpedAt = now
								jumpHitAbs = now + bestPlan.hitIn
								tapJump()
							end
						end
					end
				end
			end

			-- удар (M1)
			local effIn = hitIn or eta
			local shouldClick = effIn ~= nil and effIn <= leadTime and effIn >= -0.3
			hitbox.Color = shouldClick and HIT_COLOR or NORMAL_COLOR

			if not VIM then
				setStatus("warn", "Нет VirtualInputManager")
			elseif shouldClick then
				setStatus("danger", "УДАР!")
			elseif effIn then
				setStatus("on", "Auto Shot: цель найдена")
			else
				setStatus("on", "Auto Shot: ВКЛ")
			end

			-- Loft: за LoftPre секунд до клика смотрим вверх
			if S.Loft and armed and effIn ~= nil and effIn <= leadTime + S.LoftPre and effIn >= -0.3 then
				loftUntil = now + S.LoftHold
			end

			if shouldClick then
				if not armed and now - lastClick >= S.RepeatCooldown then
					armed = true
				end
				if armed and now - lastClick >= S.ClickCooldown and clickM1() then
					armed = false
					lastClick = now
					shotCount += 1
					if S.Loft then
						loftUntil = now + S.LoftAfterClick
					end
				end
			elseif effIn == nil or effIn > leadTime + 0.1 then
				armed = true
			end
		end))

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function foldout(title)
			local btn, g
			btn = UI.Button(h, "▸ " .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = false
			return g
		end

		-- бинды: клик -> нажми клавишу; Esc/Backspace очищают
		local listening = nil -- { field, render }

		local function isReserved(key, field)
			if key == CONFIG.ToggleKey or key == CONFIG.CursorKey or key == Enum.KeyCode.Space then
				return true
			end
			local d = shared.AutoDribble and shared.AutoDribble.Settings
			if d and d.Key == key then
				return true
			end
			local t = shared.AutoTackle and shared.AutoTackle.Settings
			if t and t.Key == key then
				return true
			end
			local s = shared.AutoSlide and shared.AutoSlide.Settings
			if s and (s.Key == key or s.TackleKey == key) then
				return true
			end
			local other = (field == "Key") and "LoftKey" or "Key"
			if S[other] == key then
				return true
			end
			return false
		end

		local function bindRow(labelText, field)
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = labelText,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row

			local function render()
				btn.Text = S[field] and S[field].Name or "—"
			end
			render()
			Persist.addId("bind/AutoShot/" .. field, "bind", function() return S[field] end,
				function(k) S[field] = k; render(); refreshOffText(); refreshInfo() end)

			btn.MouseButton1Click:Connect(function()
				if listening then
					listening.render()
				end
				listening = { field = field, render = render }
				btn.Text = "Нажми клавишу…"
			end)
			return render
		end

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO SHOT")
		local mainToggle = UI.Toggle(h, "Auto Shot", false, setEnabled)
		bindRow("Бинд вкл/выкл", "Key")

		local loftToggle = UI.Toggle(h, "Loft (взгляд вверх перед ударом)", S.Loft, function(v)
			S.Loft = v
			if not v then
				loftUntil = 0
			end
			refreshInfo()
		end)
		bindRow("Бинд Loft", "LoftKey")

		local kickedBtn
		kickedBtn = UI.Button(h, "Kicked: " .. KICKED_MODES[S.KickedMode], function()
			S.KickedMode = S.KickedMode % #KICKED_MODES + 1
			kickedBtn.Text = "Kicked: " .. KICKED_MODES[S.KickedMode]
		end)
        		Persist.addId("AutoShot/KickedMode", "choice", function() return S.KickedMode end, function(v)
			if KICKED_MODES[v] then S.KickedMode = v; kickedBtn.Text = "Kicked: " .. KICKED_MODES[v] end
		end)

		UI.Note(
			h,
			"Бьёт M1 по свободному мячу (Football), когда он входит в хитбокс вокруг призрака LagGhost (workspace.lagghost), с упреждением по пингу. Сам прыгает за высокими мячами. Размеры хитбокса и режимы Flow/Inbox настраиваются ниже. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить)."
		)

		------------------------------------------------------------
		-- UI: ХИТБОКС
		------------------------------------------------------------
		local gBox = foldout("Хитбокс (обычный)")
		slider(gBox, "Размер X", 1, 80, "BoxX", 2)
		slider(gBox, "Размер Y", 1, 100, "BoxY", 2)
		slider(gBox, "Размер Z", 1, 80, "BoxZ", 2)
		slider(gBox, "Высота досягаемости (Y)", 0, 100, "ReachY", 1)
		toggle(gBox, "Показывать хитбокс", "ShowHitbox", restyle)

		local gFlow = foldout("Хитбокс: Flow (Galaxy)")
		toggle(gFlow, "Использовать режим Flow", "UseFlow")
		slider(gFlow, "Размер X", 1, 80, "FlowX", 2)
		slider(gFlow, "Размер Y", 1, 100, "FlowY", 2)
		slider(gFlow, "Размер Z", 1, 80, "FlowZ", 2)
		slider(gFlow, "Высота досягаемости (Y)", 0, 100, "FlowReachY", 1)
		slider(gFlow, "Уменьшение по Y при Hold M1", 0, 10, "FlowHoldTrim", 2)

		local gInbox = foldout("Хитбокс: Inbox")
		toggle(gInbox, "Использовать режим Inbox", "UseInbox")
		UI.Section(gInbox, "ТОЛЬКО INBOX")
		slider(gInbox, "Размер X", 1, 80, "InboxX", 2)
		slider(gInbox, "Размер Y", 1, 100, "InboxY", 2)
		slider(gInbox, "Размер Z", 1, 80, "InboxZ", 2)
		slider(gInbox, "Высота досягаемости (Y)", 0, 100, "InboxReachY", 1)
		UI.Section(gInbox, "INBOX + FLOW")
		slider(gInbox, "Размер X", 1, 80, "InboxFlowX", 2)
		slider(gInbox, "Размер Y", 1, 100, "InboxFlowY", 2)
		slider(gInbox, "Размер Z", 1, 80, "InboxFlowZ", 2)
		slider(gInbox, "Высота досягаемости (Y)", 0, 100, "InboxFlowReachY", 1)
		slider(gInbox, "Уменьшение по Y при Hold M1", 0, 10, "InboxHoldTrim", 2)

		------------------------------------------------------------
		-- UI: УПРЕЖДЕНИЕ И ПИНГ
		------------------------------------------------------------
		local gPing = foldout("Упреждение и пинг")
		toggle(gPing, "Реальный пинг", "UseRealPing")
		slider(gPing, "Запасной пинг (мс)", 0, 500, "FallbackPingMs", 0)
		slider(gPing, "Сглаживание пинга", 0.01, 1, "PingSmooth", 2)
		slider(gPing, "Мин. пинг (сек)", 0, 1, "PingMin", 3)
		slider(gPing, "Макс. пинг (сек)", 0.05, 2, "PingMax", 2)
		slider(gPing, "Поправка (сек): + раньше, - позже", -0.3, 0.5, "PingOffset", 3)
		slider(gPing, "Множитель задержки удара", 0, 5, "HitDelayMult", 2)
		slider(gPing, "Раньше без Hold (× пинг)", 0, 5, "EarlyNoHoldMult", 2)
		slider(gPing, "Доп. запас (сек)", -0.3, 1, "LeadExtra", 3)

		local gPred = foldout("Предсказание мяча")
		slider(gPred, "Горизонт (сек)", 0.1, 3, "Horizon", 2)
		slider(gPred, "Шаг проверки (сек)", 0.002, 0.1, "Step", 3)
		toggle(gPred, "Учитывать гравитацию мяча", "UseGravity")

		------------------------------------------------------------
		-- UI: КЛИК
		------------------------------------------------------------
		local gClick = foldout("Клик")
		slider(gClick, "Кулдаун клика (сек)", 0.05, 2, "ClickCooldown", 2)
		slider(gClick, "Повтор по тому же мячу (сек)", 0.05, 3, "RepeatCooldown", 2)
		slider(gClick, "Удержание M1 при ударе (сек)", 0, 0.2, "ClickHold", 3)
		toggle(gClick, "Hold M1 только с ChargingKick", "RequireCharging")
		toggle(gClick, "Снимать Shift Lock после авто-удара", "KeepMouse")

		------------------------------------------------------------
		-- UI: ПРЫЖОК
		------------------------------------------------------------
		local gJump = foldout("Авто-прыжок")
		toggle(gJump, "Авто-прыжок", "AutoJump", function(v)
			if not v then
				cancelJump()
			end
		end)
		toggle(gJump, "Выключен = не прыгать совсем", "BlockGameJump")
		slider(gJump, "Упреждение прыжка (× пинг)", 0, 5, "JumpPingMult", 2)
		slider(gJump, "Мин. высота над досягаемостью", 0, 10, "MinLift", 2)
		slider(gJump, "Запас по высоте прыжка", 0, 10, "JumpOverreach", 2)
		slider(gJump, "Горизонт прыжка (сек)", 0.1, 3, "JumpHorizon", 2)
		slider(gJump, "Кулдаун прыжка (сек)", 0.1, 3, "JumpCooldown", 2)
		slider(gJump, "Пауза после удара (сек)", 0, 2, "JumpAfterHitCooldown", 2)
		slider(gJump, "Удержание Space (сек)", 0.01, 0.3, "JumpTapTime", 3)
		slider(gJump, "Допуск опоздания (сек)", 0, 0.3, "LateTolerance", 3)

		------------------------------------------------------------
		-- UI: LOFT
		------------------------------------------------------------
		local gLoft = foldout("Loft")
		slider(gLoft, "Угол вверх (градусы)", 0, 89, "LoftPitch", 0)
		slider(gLoft, "За сколько до клика (сек)", 0, 0.5, "LoftPre", 3)
		slider(gLoft, "Запас удержания (сек)", 0.02, 0.6, "LoftHold", 3)
		slider(gLoft, "Вернуть взгляд после удара (сек)", 0.02, 0.5, "LoftAfterClick", 3)

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		local gGui = foldout("GUI Auto Shot")
		UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
			S.GuiShown = v
			Widget.Visible = v
		end)
		UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(gGui, "Сбросить позицию GUI", function()
			setWidgetPos(14, 35)
			xSlider.Set(14, true)
			ySlider.Set(35, true)
		end)
		UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")

		refreshOffText()
		refreshInfo()

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local l = listening
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						S[l.field] = nil
					elseif not isReserved(key, l.field) then
						S[l.field] = key
					end
					l.render()
					refreshOffText()
					refreshInfo()
				end
				return
			end

			if gp then
				return
			end
			if S.Key and input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			elseif S.LoftKey and input.KeyCode == S.LoftKey then
				loftToggle.Set(not loftToggle.Get())
			end
		end))

		-- отдаём наружу
		shared.AutoShot = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoShot)
	if not ok then
		warn("[Yokatta] AutoShot: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO ES / BHT
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto Shot
-- (и тоже ПЕРЕД разделом «СТАРТ»). Отдельный скрипт больше не нужен.
-- Explosive Speed + Blackhole Trap. Использует призрака LagGhost.
-- Бинд только на общий вкл/выкл. ES и BHT включаются по отдельности
-- ТОЛЬКО из меню (горячих клавиш на них нет).
------------------------------------------------------------
do
	local function initAutoEsBht()
		local h = Holders.AutoUse
		if not h then
			return
		end
		-- UI.ClearPlaceholder(h) уже вызван блоком Auto Dribble.

		local player = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoEsBht")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaEsBhtVis")
			if v then
				v:Destroy()
			end
			pcall(function()
				RunService:UnbindFromRenderStep("YokattaBhtHold")
			end)
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil, -- бинд общего вкл/выкл

			-- что использовать (переключается ТОЛЬКО в панели)
			UseES = true,
			UseBHT = true,

			-- пинг и задержки
			PingMult = 1,
			PingOffset = 0,
			PingMin = 0,
			PingMax = 1,
			MaxPingExtra = 0.4, -- если RTT больше, не кастуем
			InterpDelay = 0.05,
			ExtraLatency = -0.03,
			InputFrame = 0.017,

			-- общее
			FireDelay = 0.2, -- не чаще чем раз в N сек
			HoldExtra = 0.15, -- держим взгляд после ES
			KeyHold = 0.05,
			GroundOffset = 3, -- запасной вариант, если луч землю не нашёл
			CheckAnyPossession = true,
			PossessionNear = 8, -- мяч «у игрока», когда ближе этого к владельцу
			BallBounce = 0.6,
			BallDrag = 0,

			-- Explosive Speed
			TpDist = 37,
			HalfW = 4,
			HalfH = 1.5,
			HalfHFast = 1,
			BallFastSpeed = 60,
			MeFastSpeed = 20,
			HitboxReach = 4,
			CastDelay = 0,
			TpPingMult = 1,
			TpTimeExtra = 0,
			MinTpTime = 0.03,
			MinDist = 0,

			-- Blackhole Trap
			BhtLiftHeight = 15,
			BhtLiftTime = 0.3,
			BhtJumpHeight = 7.5,
			BhtJumpDelay = 0.2,
			BhtHoverTime = 1.1,
			BhtBoxX = 20,
			BhtBoxY = 40,
			BhtBoxZ = 20,
			BhtBoxOffY = 7.5,
			BhtMaxCatchOffset = 1.0,
			BhtMinBallHeight = 9,
			BhtJumpMinHeight = 15, -- ниже этой высоты поимки прыжок не нужен
			BhtSafety = 1,
			BhtUncertainty = 0.04,
			BhtMaxMargin = 6,
			BhtSlack = 0.03,
			BhtEvalStep = 0.0167,
			BhtWaitJumpMax = 0.25,
			BhtWaitStep = 0.05,
			BhtHoldStill = true,
			BhtStopSlide = 0.08,

			-- визуал
			ShowDebug = false,

			-- GUI
			GuiShown = false,
		}

		local ES_NAMES = { "Explosive Speed", "Exploisive Speed" }
		local BHT_NAMES = { "Blackhole Trap", "BlackholeTrap" }
		local GHOST_NAMES = { "Lagghost", "LagGhost", "lagghost", "Lag Ghost" }
		local BALL_NAMES = { ["/e ball"] = true, ["Football"] = true }
		local NUM_KEYS = { "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Zero" }

		-- списки состояний (в панели можно выключать отдельные пункты)
		local SELF_BLOCK = {
			{ name = "Possession", enabled = true },
			{ name = "SlideTackle", enabled = true },
			{ name = "Dribble", enabled = true },
		}
		local ES_BALL_BLOCK = {
			{ name = "Possession", enabled = true },
			{ name = "Kicked", enabled = true },
		}
		local BHT_BALL_BLOCK = {
			{ name = "Possession", enabled = true },
			{ name = "Kicked", enabled = true },
			{ name = "IFrames", enabled = true },
		}
		local BHT_SELF_BLOCK = {
			{ name = "ChargingKick", enabled = true },
			{ name = "Possession", enabled = true },
			{ name = "Dribble", enabled = true },
			{ name = "Skill", enabled = true },
		}

		------------------------------------------------------------
		-- СОСТОЯНИЕ
		------------------------------------------------------------
		local busy = false
		Life.casting[#Life.casting + 1] = function()
			return busy
		end
		local castKind = nil
		local lastCast = 0
		local casts = { es = 0, bht = 0 }
		local bhtReason = "—"
		local statBalls = 0
		local injecting = {}

		------------------------------------------------------------
		-- ПИНГ
		------------------------------------------------------------
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local pingRaw = readPing() or player:GetNetworkPing()
		local function getPing()
			return math.max(0, pingRaw * S.PingMult + S.PingOffset)
		end
		local function updatePing()
			local p = readPing()
			if p then
				pingRaw = math.clamp(p, S.PingMin, S.PingMax)
			end
		end

		------------------------------------------------------------
		-- ПОМОЩНИКИ
		------------------------------------------------------------
		local function flat(v)
			return Vector3.new(v.X, 0, v.Z)
		end

		local function getRoot(char)
			return char and char:FindFirstChild("HumanoidRootPart")
		end

		local function getIV(char)
			return char and char:FindFirstChild("InstanceValue")
		end

		-- ищет первое включённое состояние из списка
		local function findAny(iv, list)
			if not iv then
				return nil
			end
			for _, e in ipairs(list) do
				if e.enabled and iv:FindFirstChild(e.name) then
					return e.name
				end
			end
			return nil
		end

		local function hasAny(iv, list)
			return findAny(iv, list) ~= nil
		end

		local function hasPossession(char)
			local iv = getIV(char)
			return iv ~= nil and iv:FindFirstChild("Possession") ~= nil
		end

		local function findSkill(names)
			local bp = player:FindFirstChildOfClass("Backpack")
			for _, name in ipairs(names) do
				local tool = bp and bp:FindFirstChild(name)
				if not tool and player.Character then
					tool = player.Character:FindFirstChild(name)
				end
				if tool then
					return tool, name
				end
			end
			return nil
		end

		local function cdName(skillName)
			return (skillName:gsub("%s", "")) .. "Cooldown"
		end

		local function readSlot(tool)
			local s = tool:FindFirstChild("Slot")
			if s and s:IsA("ValueBase") then
				return tonumber(s.Value)
			end
			return tonumber(tool:GetAttribute("Slot"))
		end

		-- состояние скилла: off (выключен в панели) | none (нет) | cd | ready
		local function skillState(names, use)
			if not use then
				return "off"
			end
			local tool, name = findSkill(names)
			if not tool then
				return "none"
			end
			local iv = getIV(player.Character)
			if iv and iv:FindFirstChild(cdName(name)) then
				return "cd"
			end
			return "ready"
		end

		-- клавиша скилла, если он есть и не на кулдауне
		local function getReadyKeyFor(char, names)
			local tool, name = findSkill(names)
			if not tool then
				return nil
			end
			local iv = getIV(char)
			if iv and iv:FindFirstChild(cdName(name)) then
				return nil
			end
			local slot = readSlot(tool)
			if not slot then
				return nil
			end
			local keyName = NUM_KEYS[slot + 1]
			return keyName and Enum.KeyCode[keyName] or nil
		end

		local function sendKey(key, hold)
			if not VIM then
				return
			end
			injecting[key] = (injecting[key] or 0) + 1
			VIM:SendKeyEvent(true, key, false, game)
			task.wait(hold or S.KeyHold)
			VIM:SendKeyEvent(false, key, false, game)
			task.delay(0.15, function()
				injecting[key] = (injecting[key] or 1) - 1
				if injecting[key] <= 0 then
					injecting[key] = nil
				end
			end)
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ
		------------------------------------------------------------
		local EGui = create("ScreenGui", {
			Name = "YokattaAutoEsBht",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 993,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		EGui.Parent = parent

		local widgetPos = { x = 86, y = 66 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(300, 124),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = EGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "ES / BHT: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local function newChip(text, x)
			local chip = create("TextLabel", {
				Position = UDim2.fromOffset(x, 34),
				Size = UDim2.fromOffset(86, 20),
				BackgroundColor3 = C.Off,
				BackgroundTransparency = 0.15,
				BorderSizePixel = 0,
				Font = Enum.Font.GothamBold,
				TextSize = 11,
				TextColor3 = Color3.new(1, 1, 1),
				Text = text,
			}, { corner(UDim.new(0, 5)) })
			chip.Parent = Widget
			return chip
		end
		local esChip = newChip("ES", 12)
		local bhtChip = newChip("BHT", 104)

		local Info1 = create("TextLabel", {
			Position = UDim2.fromOffset(12, 62),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "—",
		})
		Info1.Parent = Widget

		local Info2 = create("TextLabel", {
			Position = UDim2.fromOffset(12, 82),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "—",
		})
		Info2.Parent = Widget

		local Info3 = create("TextLabel", {
			Position = UDim2.fromOffset(12, 102),
			Size = UDim2.new(1, -24, 0, 16),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextMid,
			Text = "—",
		})
		Info3.Parent = Widget

		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			idle = Color3.fromRGB(90, 160, 255),
			warn = Color3.fromRGB(255, 170, 0),
		}
		local CHIP_COLORS = {
			ready = Color3.fromRGB(0, 190, 95),
			cd = Color3.fromRGB(220, 60, 60),
			off = C.Off,
			none = Color3.fromRGB(255, 170, 0),
		}
		local CHIP_TEXT = { ready = "", cd = " КД", off = " выкл", none = " нет" }

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local function setText(label, text)
			if sourceText(label) ~= text then
				label.Text = text
			end
		end

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local function refreshInfo()
			local es = skillState(ES_NAMES, S.UseES)
			local bht = skillState(BHT_NAMES, S.UseBHT)
			esChip.BackgroundColor3 = CHIP_COLORS[es]
			esChip.Text = "ES" .. CHIP_TEXT[es]
			bhtChip.BackgroundColor3 = CHIP_COLORS[bht]
			bhtChip.Text = "BHT" .. CHIP_TEXT[bht]

			setText(Info1, string.format("Мячей: %d | пинг %d мс", statBalls, math.floor(getPing() * 1000 + 0.5)))
			setText(Info2, string.format("Касты: ES %d | BHT %d", casts.es, casts.bht))
			setText(Info3, "BHT: " .. bhtReason)
		end

		local xSlider, ySlider
		local function setWidgetPos(x, y)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		------------------------------------------------------------
		-- ВИЗУАЛ (дебаг)
		------------------------------------------------------------
		local visFolder = Instance.new("Folder")
		visFolder.Name = "YokattaEsBhtVis"
		visFolder.Parent = workspace

		local function visPart(shape, color)
			local p = Instance.new("Part")
			if shape then
				p.Shape = shape
			end
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.CastShadow = false
			p.Material = Enum.Material.Neon
			p.Color = color
			p.Transparency = 1
			p.Parent = visFolder
			return p
		end

		local dbgBall = visPart(Enum.PartType.Ball, Color3.fromRGB(255, 60, 60))
		dbgBall.Size = Vector3.new(2, 2, 2)
		local dbgBox = visPart(nil, Color3.fromRGB(0, 255, 255))
		local dbgBhtBall = visPart(Enum.PartType.Ball, Color3.fromRGB(255, 160, 0))
		dbgBhtBall.Size = Vector3.new(2, 2, 2)
		local dbgBhtBox = visPart(nil, Color3.fromRGB(255, 160, 0))

		local function hideEsDebug()
			dbgBall.Transparency, dbgBox.Transparency = 1, 1
		end

		local function hideBhtDebug()
			dbgBhtBall.Transparency, dbgBhtBox.Transparency = 1, 1
		end

		local function hideAllDebug()
			hideEsDebug()
			hideBhtDebug()
		end

		local function showEsDebug(origin, dir, meet, halfH)
			if not S.ShowDebug then
				hideEsDebug()
				return
			end
			dbgBall.Position = meet
			dbgBall.Transparency = 0.2
			dbgBox.Size = Vector3.new(S.HalfW * 2, (halfH or S.HalfH) * 2, S.TpDist)
			dbgBox.CFrame = CFrame.lookAt(origin + dir * (S.TpDist / 2), origin + dir * S.TpDist)
			dbgBox.Transparency = 0.8
		end

		local function showBhtDebug(center, ballPos, look)
			if not S.ShowDebug then
				hideBhtDebug()
				return
			end
			dbgBhtBall.Position = ballPos
			dbgBhtBall.Transparency = 0.2
			dbgBhtBox.Size = Vector3.new(S.BhtBoxX, S.BhtBoxY, S.BhtBoxZ)
			dbgBhtBox.CFrame = CFrame.lookAt(center, center + look)
			dbgBhtBox.Transparency = 0.85
		end

		------------------------------------------------------------
		-- МЯЧИ (любое количество)
		------------------------------------------------------------
		-- общий список: Life.getBalls()
		local function insideCharacter(part)
			local a = part.Parent
			while a and a ~= workspace do
				if Players:GetPlayerFromCharacter(a) then
					return true
				end
				a = a.Parent
			end
			return false
		end

		local function ballRadius(part)
			return math.max(part.Size.X, part.Size.Y, part.Size.Z) / 2
		end

		local function getBalls()
			local list = {}
			for _, e in ipairs(Life.getBalls()) do
				local part = e.part
				if not part.Anchored and not insideCharacter(part) then
					list[#list + 1] = {
						inst = e.inst,
						part = part,
						iv = e.iv,
						radius = ballRadius(part),
					}
				end
			end
			return list
		end

		local function getPossessors()
			local t = {}
			for _, plr in ipairs(Players:GetPlayers()) do
				local c = plr.Character
				if c and hasPossession(c) then
					t[#t + 1] = getRoot(c) or true
				end
			end
			return t
		end

		-- мяч нельзя ловить: свои флаги или он у игрока с Possession
		local function ballBlocked(entry, list, possessors, nBalls)
			if hasAny(entry.iv, list) then
				return true
			end
			if S.CheckAnyPossession and #possessors > 0 then
				if nBalls <= 1 then
					return true
				end
				for _, r in ipairs(possessors) do
					if r ~= true and (r.Position - entry.part.Position).Magnitude <= S.PossessionNear then
						return true
					end
				end
			end
			return false
		end

		-- история позиций на каждый мяч (запасной способ узнать скорость)
		local histories = setmetatable({}, { __mode = "k" })

		local function sampleBall(part)
			local hist = histories[part]
			if not hist then
				hist = {}
				histories[part] = hist
			end
			local now = os.clock()
			hist[#hist + 1] = { t = now, p = part.Position }
			while #hist > 1 and now - hist[1].t > 0.12 do
				table.remove(hist, 1)
			end
		end

		local function getBallVelocity(part)
			local v = part.AssemblyLinearVelocity
			local hist = histories[part]
			if flat(v).Magnitude < 1 and hist and #hist >= 2 then
				local a, b = hist[1], hist[#hist]
				local dt = b.t - a.t
				if dt > 0.03 then
					local m = (b.p - a.p) / dt
					return Vector3.new(m.X, v.Y, m.Z)
				end
			end
			return v
		end

		------------------------------------------------------------
		-- LAGGHOST И ЗЕМЛЯ
		------------------------------------------------------------
		local ghostRoot = nil
		local lastGhostSearch = 0
		local function getGhostRoot()
			if ghostRoot and ghostRoot.Parent then
				return ghostRoot
			end
			ghostRoot = nil
			local now = os.clock()
			if now - lastGhostSearch < 0.5 then
				return nil
			end
			lastGhostSearch = now
			for _, name in ipairs(GHOST_NAMES) do
				local obj = workspace:FindFirstChild(name, true)
				if obj then
					local r = obj:IsA("BasePart") and obj
						or obj:FindFirstChild("HumanoidRootPart", true)
						or obj.PrimaryPart
						or obj:FindFirstChildWhichIsA("BasePart", true)
					if r then
						ghostRoot = r
						return r
					end
				end
			end
			return nil
		end

		local rayParams = RaycastParams.new()
		rayParams.FilterType = Enum.RaycastFilterType.Exclude
		local groundCache = { t = -1, y = nil }

		local function getGroundY(root)
			local now = os.clock()
			if groundCache.y and now - groundCache.t < 0.1 then
				return groundCache.y
			end
			local ignore = { visFolder }
			local cam = workspace.CurrentCamera
			if cam then
				ignore[#ignore + 1] = cam
			end
			for _, plr in ipairs(Players:GetPlayers()) do
				if plr.Character then
					ignore[#ignore + 1] = plr.Character
				end
			end
			for inst in pairs(Life.ballSet) do
				ignore[#ignore + 1] = inst
			end
			if ghostRoot and ghostRoot.Parent then
				local gm = ghostRoot:FindFirstAncestorOfClass("Model")
				ignore[#ignore + 1] = gm or ghostRoot
			end
			rayParams.FilterDescendantsInstances = ignore

			local res = workspace:Raycast(root.Position, Vector3.new(0, -60, 0), rayParams)
			local y = res and res.Position.Y or (root.Position.Y - S.GroundOffset)
			groundCache.t, groundCache.y = now, y
			return y
		end

		------------------------------------------------------------
		-- ФИЗИКА МЯЧА
		------------------------------------------------------------
		local function stepBall(pos, v, dt, floor, g)
			local airborne = pos.Y > floor + 0.05 or v.Y > 1
			if airborne then
				v = Vector3.new(v.X, v.Y - g * dt, v.Z)
			end
			if S.BallDrag > 0 then
				local k = math.max(0, 1 - S.BallDrag * dt)
				v = Vector3.new(v.X * k, v.Y, v.Z * k)
			end
			pos = pos + v * dt
			if pos.Y < floor then
				pos = Vector3.new(pos.X, floor, pos.Z)
				if v.Y < -3 then
					v = Vector3.new(v.X, -v.Y * S.BallBounce, v.Z)
				else
					v = Vector3.new(v.X, 0, v.Z)
				end
			end
			return pos, v
		end

		-- ES: траектория {tau, pos}, tau = время от старта телепорта (0..D)
		local function ballPath(part, vel, T0, D, floorY)
			local pos, v = part.Position, vel
			local g = workspace.Gravity
			local floor = math.min(floorY, pos.Y)
			local total = T0 + D
			local n = math.max(1, math.ceil(total / (1 / 60)))
			local dt = total / n

			local path = {}
			local time = 0
			if T0 <= 0 then
				table.insert(path, { tau = 0, pos = pos })
			end
			for _ = 1, n do
				pos, v = stepBall(pos, v, dt, floor, g)
				time += dt
				if time >= T0 - 1e-6 then
					table.insert(path, { tau = math.clamp(time - T0, 0, D), pos = pos })
				end
			end
			return path
		end

		-- BHT: траектория с фиксированным шагом, pts[1] = сейчас
		local SIM_DT = 1 / 60
		local function simulateBall(part, vel, horizon, floorY)
			local pos, v = part.Position, vel
			local g = workspace.Gravity
			local floor = math.min(floorY, pos.Y)
			local n = math.max(1, math.ceil(horizon / SIM_DT))
			local pts = { pos }
			for i = 1, n do
				pos, v = stepBall(pos, v, SIM_DT, floor, g)
				pts[i + 1] = pos
			end
			return pts
		end

		local function simAt(pts, t)
			local x = math.max(t, 0) / SIM_DT
			local i = math.floor(x)
			if i + 2 > #pts then
				return pts[#pts]
			end
			return pts[i + 1]:Lerp(pts[i + 2], x - i)
		end

		------------------------------------------------------------
		-- EXPLOSIVE SPEED: планирование
		------------------------------------------------------------
		local function serverStartIn(ping)
			return S.CastDelay + ping
		end

		local function leadTime(ping)
			return math.max(0, S.CastDelay + ping * 2 + S.InterpDelay + S.ExtraLatency)
		end

		local function tpDuration(ping)
			return math.max(S.MinTpTime, ping * S.TpPingMult + S.TpTimeExtra)
		end

		local function getHalfH(part, root)
			local ballSpeed = flat(getBallVelocity(part)).Magnitude
			local mySpeed = flat(root.AssemblyLinearVelocity).Magnitude
			local f = math.clamp(ballSpeed / math.max(0.001, S.BallFastSpeed), 0, 1)
				* math.clamp(mySpeed / math.max(0.001, S.MeFastSpeed), 0, 1)
			return S.HalfH + (S.HalfHFast - S.HalfH) * f
		end

		-- возвращает: dir, tau, позиция встречи, halfH, origin
		local function plan(root, part, elapsed)
			elapsed = elapsed or 0
			local ping = getPing()
			if ping * 2 > S.MaxPingExtra then
				return nil
			end

			local D = tpDuration(ping)
			local T0 = math.max(leadTime(ping) - elapsed, 0)

			local ghost = getGhostRoot()
			local origin
			if ghost then
				local gVel = flat(ghost.AssemblyLinearVelocity)
				origin = ghost.Position + gVel * math.max(S.CastDelay - elapsed, 0)
			else
				local myVel = flat(root.AssemblyLinearVelocity)
				origin = root.Position + myVel * math.max(serverStartIn(ping) - elapsed, 0)
			end

			local radius = ballRadius(part)
			local halfH = getHalfH(part, root)
			local floorY = origin.Y - S.GroundOffset + radius
			local path = ballPath(part, getBallVelocity(part), T0, D, floorY)
			if #path == 0 then
				return nil
			end

			local first = flat(path[1].pos - origin).Magnitude
			if first <= math.max(S.HitboxReach, S.MinDist) then
				return nil
			end

			for _, s in ipairs(path) do
				local travelled = S.TpDist * (s.tau / D)
				local rel = flat(s.pos - origin)
				local d = rel.Magnitude
				if d - travelled <= S.HitboxReach then
					if d < 0.1 then
						return nil
					end
					if math.abs(s.pos.Y - origin.Y) > halfH + radius then
						return nil
					end
					return rel.Unit, s.tau, s.pos, halfH, origin
				end
			end
			return nil
		end

		------------------------------------------------------------
		-- BLACKHOLE TRAP: планирование
		------------------------------------------------------------
		local function evalCatch(c, jump, wait)
			local sigS = wait + S.InputFrame + (jump and S.BhtJumpDelay or 0) + c.ping + S.BhtSlack
			local jumpH = jump and S.BhtJumpHeight or 0
			local activeEnd = S.BhtLiftTime + S.BhtHoverTime
			local uEnd = math.min(activeEnd, S.BhtMaxCatchOffset)
			local halfX, halfY, halfZ = S.BhtBoxX / 2, S.BhtBoxY / 2, S.BhtBoxZ / 2

			local u = 0
			while u <= uEnd + 1e-6 do
				local sigma = sigS + u
				local p = simAt(c.pts, sigma + c.seenDelay)

				if p.Y - c.groundY >= S.BhtMinBallHeight then
					local lift = S.BhtLiftHeight * math.clamp(u / math.max(0.001, S.BhtLiftTime), 0, 1)
					local cy = c.baseY + jumpH + lift + S.BhtBoxOffY

					local xz = c.holdStill and c.stillXZ or (c.ghostPos + c.ghostVel * sigma)
					local rel = flat(p) - xz

					local m = math.min(S.BhtMaxMargin, S.BhtSafety + c.speed * (sigma + c.seenDelay) * S.BhtUncertainty)
					local limX = halfX + c.radius - m
					local limZ = halfZ + c.radius - m
					local limY = halfY + c.radius - m

					if
						limX > 0
						and limY > 0
						and limZ > 0
						and math.abs(rel:Dot(c.right)) <= limX
						and math.abs(rel:Dot(c.look)) <= limZ
						and math.abs(p.Y - c.groundY - (cy - c.groundY)) <= limY
					then
						return sigma, p, Vector3.new(xz.X, cy, xz.Z)
					end
				end
				u += math.max(0.002, S.BhtEvalStep)
			end
			return nil
		end

		local function decideBHT(c)
			local sigN, pN, cN = evalCatch(c, false, 0)

			-- мяч низкий и без прыжка ловится: прыжок не нужен
			if sigN and (pN.Y - c.groundY) < S.BhtJumpMinHeight then
				return { jump = false, catch = sigN, ball = pN, center = cN }
			end

			local sig, p, center = evalCatch(c, true, 0)
			if sig then
				return { jump = true, catch = sig, ball = p, center = center }
			end

			if not sigN then
				return nil
			end

			local w = S.BhtWaitStep
			while w <= S.BhtWaitJumpMax + 1e-6 do
				if evalCatch(c, true, w) then
					if evalCatch(c, false, w) then
						return nil -- подождём: через w сек сработает вариант с прыжком
					end
					break
				end
				w += math.max(0.005, S.BhtWaitStep)
			end
			return { jump = false, catch = sigN, ball = pN, center = cN }
		end

		local function planBHT(root, hum, balls, possessors)
			local ping = getPing()
			if ping * 2 > S.MaxPingExtra then
				return nil
			end
			if hum.FloorMaterial == Enum.Material.Air then
				return nil
			end

			local groundY = getGroundY(root)
			local ghost = getGhostRoot()
			local myVel = flat(root.AssemblyLinearVelocity)

			local ghostPos, ghostVel
			if ghost then
				ghostPos, ghostVel = flat(ghost.Position), flat(ghost.AssemblyLinearVelocity)
			else
				ghostPos, ghostVel = flat(root.Position), myVel
			end

			local look = flat(root.CFrame.LookVector)
			look = look.Magnitude > 0.01 and look.Unit or Vector3.zAxis
			local right = look:Cross(Vector3.yAxis)

			local seenDelay = math.max(0, ping + S.InterpDelay + S.ExtraLatency)
			local horizon = seenDelay
				+ S.BhtWaitJumpMax
				+ S.InputFrame
				+ S.BhtJumpDelay
				+ ping
				+ S.BhtSlack
				+ math.min(S.BhtLiftTime + S.BhtHoverTime, S.BhtMaxCatchOffset)
				+ 0.2

			local best
			for _, e in ipairs(balls) do
				if not ballBlocked(e, BHT_BALL_BLOCK, possessors, #balls) then
					local vel = getBallVelocity(e.part)
					local c = {
						ping = ping,
						seenDelay = seenDelay,
						groundY = groundY,
						baseY = root.Position.Y,
						radius = e.radius,
						speed = vel.Magnitude,
						look = look,
						right = right,
						holdStill = S.BhtHoldStill,
						stillXZ = flat(root.Position + myVel * S.BhtStopSlide),
						ghostPos = ghostPos,
						ghostVel = ghostVel,
						pts = simulateBall(e.part, vel, horizon, groundY + e.radius),
					}
					local res = decideBHT(c)
					if res and (not best or res.catch < best.catch) then
						res.look = look
						best = res
					end
				end
			end
			return best
		end

		------------------------------------------------------------
		-- КАСТЫ
		------------------------------------------------------------
		local function runCast(fn, ...)
			task.spawn(function(...)
				local ok, err = pcall(fn, ...)
				if not ok then
					warn("[Yokatta] AutoEsBht: " .. tostring(err))
					busy = false
					castKind = nil
					pcall(function()
						RunService:UnbindFromRenderStep("YokattaBhtHold")
					end)
					local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
					if hum then
						Life.unlockRot(hum)
					end
					hideBhtDebug()
				end
			end, ...)
		end

		-- Explosive Speed
		local function castES(dir, key, targetPart)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) then
				return
			end

			busy = true
			castKind = "ES"
			casts.es += 1
			Life.lockRot(hum)

			local ping = getPing()
			local startT = os.clock()
			local total = S.CastDelay + S.HoldExtra + ping * 2 + tpDuration(ping)
			local currentDir = dir
			local conn

			local function finish()
				if conn then
					conn:Disconnect()
				end
				if hum.Parent then
					Life.unlockRot(hum)
				end
				busy = false
				castKind = nil
				hideEsDebug()
			end

			conn = Life.track(RunService.RenderStepped:Connect(function()
				local elapsed = os.clock() - startT
				if elapsed > total or not root.Parent then
					finish()
					return
				end
				-- пока сервер не начал телепорт, уточняем направление по тому же мячу
				if elapsed <= S.CastDelay + ping and targetPart and targetPart.Parent then
					local newDir = plan(root, targetPart, elapsed)
					if newDir then
						currentDir = newDir
					end
				end
				root.CFrame = CFrame.lookAt(root.Position, root.Position + currentDir)
			end))

			root.CFrame = CFrame.lookAt(root.Position, root.Position + currentDir)
			task.wait()
			sendKey(key, S.KeyHold)
		end

		-- Blackhole Trap: [прыжок] -> (задержка) -> скилл -> держим на месте
		local function castBHT(jump, key)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) then
				return
			end

			busy = true
			castKind = "BHT"
			casts.bht += 1
			local finished = false

			local function finish()
				if finished then
					return
				end
				finished = true
				pcall(function()
					RunService:UnbindFromRenderStep("YokattaBhtHold")
				end)
				busy = false
				castKind = nil
				hideBhtDebug()
			end

			if S.BhtHoldStill then
				Life.bindRS("YokattaBhtHold", Enum.RenderPriority.Last.Value, function()
					if not root.Parent or hum.Health <= 0 then
						finish()
						return
					end
					hum:Move(Vector3.zero, false)
				end)
			end

			if jump then
				task.spawn(sendKey, Enum.KeyCode.Space, 0.03)
				local t0 = os.clock()
				while os.clock() - t0 < S.BhtJumpDelay and not finished do
					RunService.Heartbeat:Wait()
				end
			end

			if not finished then
				task.spawn(sendKey, key, S.KeyHold)
				local pressT = os.clock()
				local total = S.BhtLiftTime + S.BhtHoverTime + getPing()
				while os.clock() - pressT < total and not finished do
					if not root.Parent or hum.Health <= 0 or hasPossession(char) then
						break
					end
					RunService.Heartbeat:Wait()
				end
			end
			finish()
		end

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "ES / BHT: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				setStatus("on", "ES / BHT: ВКЛ")
			else
				hideAllDebug()
				bhtReason = "—"
				refreshOffText()
			end
			refreshInfo()
		end
		refreshOffText()

		------------------------------------------------------------
		-- ОСНОВНОЙ ЦИКЛ
		------------------------------------------------------------
		local statTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			if not S.Enabled then
				return
			end
			updatePing()

			local balls = getBalls()
			for _, e in ipairs(balls) do
				sampleBall(e.part)
			end
			statBalls = #balls

			statTimer += dt
			if statTimer >= 0.25 then
				statTimer = 0
				refreshInfo()
			end

			if not S.Enabled then
				return
			end

			if not VIM then
				setStatus("warn", "Нет VirtualInputManager")
				return
			end

			if busy then
				setStatus("danger", "Каст: " .. tostring(castKind))
				return
			end

			if not S.UseES and not S.UseBHT then
				setStatus("warn", "ES и BHT выключены в меню")
				return
			end

			if #balls == 0 then
				setStatus("idle", "Нет мяча")
				return
			end

			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) or hum.Health <= 0 then
				setStatus("idle", "Нет персонажа")
				return
			end

			if hasAny(getIV(char), SELF_BLOCK) then
				setStatus("warn", "Заблокирован: " .. tostring(findAny(getIV(char), SELF_BLOCK)))
				return
			end

			setStatus("on", "ES / BHT: ВКЛ")

			local now = os.clock()
			if now - lastCast < S.FireDelay then
				return
			end

			local possessors = getPossessors()

			-- 1) Explosive Speed: берём мяч, который догоним раньше
			local esKey = S.UseES and getReadyKeyFor(char, ES_NAMES) or nil
			if esKey then
				local bestDir, bestPart, bestTau, bMeet, bHalfH, bOrigin
				for _, e in ipairs(balls) do
					if not ballBlocked(e, ES_BALL_BLOCK, possessors, #balls) then
						local dir, tau, meet, halfH, origin = plan(root, e.part, 0)
						if dir and (not bestTau or tau < bestTau) then
							bestDir, bestPart, bestTau, bMeet, bHalfH, bOrigin = dir, e.part, tau, meet, halfH, origin
						end
					end
				end
				if bestDir then
					showEsDebug(bOrigin, bestDir, bMeet, bHalfH)
					lastCast = now
					runCast(castES, bestDir, esKey, bestPart)
					return
				end
			end

			-- 2) Blackhole Trap: высокие мячи
			if S.UseBHT then
				local badState = findAny(getIV(char), BHT_SELF_BLOCK)
				if badState then
					bhtReason = "заблокирован: " .. badState
				else
					local bhtKey = getReadyKeyFor(char, BHT_NAMES)
					if bhtKey then
						bhtReason = "—"
						local res = planBHT(root, hum, balls, possessors)
						if res then
							showBhtDebug(res.center, res.ball, res.look)
							lastCast = now
							runCast(castBHT, res.jump, bhtKey)
						end
					else
						bhtReason = "нет скилла / кулдаун"
					end
				end
			else
				bhtReason = "выключен в меню"
			end
		end))

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function foldout(title)
			local btn, g
			btn = UI.Button(h, "▸ " .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = false
			return g
		end

		local function listToggles(holder, list)
			for _, e in ipairs(list) do
				UI.Toggle(holder, e.name, e.enabled, function(v)
					e.enabled = v
				end)
			end
		end

		-- бинд (клик -> нажми клавишу; Esc/Backspace — очистить)
		local listening = nil
		local bindBtn
		do
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = "Бинд вкл/выкл",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			bindBtn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			bindBtn.Parent = row
		end

		local function renderBind()
			bindBtn.Text = S.Key and S.Key.Name or "—"
			refreshOffText()
		end
		renderBind()
        		Persist.addId("bind/AutoESBHT/Key", "bind", function() return S.Key end,
			function(k) S.Key = k; renderBind() end)

		bindBtn.MouseButton1Click:Connect(function()
			listening = true
			bindBtn.Text = "Нажми клавишу…"
		end)

		-- клавиша занята другими скриптами/панелью?
		local function isReserved(key)
			if key == CONFIG.ToggleKey or key == CONFIG.CursorKey or key == Enum.KeyCode.Space then
				return true
			end
			local d = shared.AutoDribble and shared.AutoDribble.Settings
			if d and d.Key == key then
				return true
			end
			local t = shared.AutoTackle and shared.AutoTackle.Settings
			if t and t.Key == key then
				return true
			end
			local sl = shared.AutoSlide and shared.AutoSlide.Settings
			if sl and (sl.Key == key or sl.TackleKey == key) then
				return true
			end
			local sh = shared.AutoShot and shared.AutoShot.Settings
			if sh and (sh.Key == key or sh.LoftKey == key) then
				return true
			end
			return false
		end

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO ES / BHT")
		local mainToggle = UI.Toggle(h, "Auto ES / BHT", false, setEnabled)

		UI.Toggle(h, "Explosive Speed (ES)", S.UseES, function(v)
			S.UseES = v
			refreshInfo()
		end)
		UI.Toggle(h, "Blackhole Trap (BHT)", S.UseBHT, function(v)
			S.UseBHT = v
			if not v then
				bhtReason = "выключен в меню"
				hideBhtDebug()
			end
			refreshInfo()
		end)

		UI.Note(
			h,
			"ES — телепорт к мячу с прогнозом по пингу от позиции призрака LagGhost. BHT — ловит высокие мячи хитбоксом вокруг призрака, с прыжком или без. ES и BHT включаются по отдельности только здесь, горячих клавиш на них нет. Бинд на общий вкл/выкл: нажми кнопку выше, затем клавишу (Esc/Backspace — очистить). Скиллы берутся из Backpack, кнопка = Slot + 1."
		)

		------------------------------------------------------------
		-- UI: ПИНГ И ЗАДЕРЖКИ
		------------------------------------------------------------
		local gPing = foldout("Пинг и задержки")
		slider(gPing, "Множитель пинга", 0, 4, "PingMult", 2)
		slider(gPing, "Поправка к пингу (сек)", -0.2, 0.5, "PingOffset", 3)
		slider(gPing, "Мин. пинг (сек)", 0, 1, "PingMin", 3)
		slider(gPing, "Макс. пинг (сек)", 0.05, 2, "PingMax", 2)
		slider(gPing, "Макс. RTT для каста (сек)", 0.05, 1.5, "MaxPingExtra", 2)
		slider(gPing, "Задержка интерполяции (сек)", 0, 0.3, "InterpDelay", 3)
		slider(gPing, "Доп. задержка (сек)", -0.2, 0.3, "ExtraLatency", 3)
		slider(gPing, "Задержка кадра (сек)", 0, 0.1, "InputFrame", 3)

		------------------------------------------------------------
		-- UI: ОБЩЕЕ
		------------------------------------------------------------
		local gGen = foldout("Общее")
		slider(gGen, "Мин. интервал между кастами (сек)", 0.05, 3, "FireDelay", 2)
		slider(gGen, "Удержание клавиши (сек)", 0.01, 0.3, "KeyHold", 3)
		slider(gGen, "Держать взгляд после ES (сек)", 0, 0.6, "HoldExtra", 2)
		slider(gGen, "Высота центра над землёй (запас)", 0, 8, "GroundOffset", 2)
		toggle(gGen, "Не ловить мяч, если он у игрока", "CheckAnyPossession")
		slider(gGen, "Дистанция «мяч у игрока»", 1, 30, "PossessionNear", 1)
		slider(gGen, "Отскок мяча", 0, 1, "BallBounce", 2)
		slider(gGen, "Сопротивление мяча", 0, 2, "BallDrag", 3)

		------------------------------------------------------------
		-- UI: EXPLOSIVE SPEED
		------------------------------------------------------------
		local gEs = foldout("Explosive Speed")
		slider(gEs, "Дальность телепорта (студы)", 5, 100, "TpDist", 1)
		slider(gEs, "Полуширина хитбокса", 0.5, 20, "HalfW", 2)
		slider(gEs, "Полувысота хитбокса", 0.5, 20, "HalfH", 2)
		slider(gEs, "Полувысота при быстром мяче", 0.5, 20, "HalfHFast", 2)
		slider(gEs, "Быстрый мяч (студ/с)", 1, 200, "BallFastSpeed", 0)
		slider(gEs, "Быстрый я (студ/с)", 1, 100, "MeFastSpeed", 0)
		slider(gEs, "Досягаемость (студы)", 0, 15, "HitboxReach", 2)
		slider(gEs, "Мин. дистанция до мяча", 0, 30, "MinDist", 1)
		slider(gEs, "Задержка каста (сек)", 0, 0.5, "CastDelay", 3)
		slider(gEs, "Длительность ТП (× пинг)", 0, 4, "TpPingMult", 2)
		slider(gEs, "Доп. время ТП (сек)", -0.2, 0.5, "TpTimeExtra", 3)
		slider(gEs, "Мин. время ТП (сек)", 0.01, 0.5, "MinTpTime", 3)
		UI.Section(gEs, "НЕ ЛОВИТЬ МЯЧ, ЕСЛИ У НЕГО")
		listToggles(gEs, ES_BALL_BLOCK)

		------------------------------------------------------------
		-- UI: BLACKHOLE TRAP
		------------------------------------------------------------
		local gBht = foldout("Blackhole Trap: хитбокс и подъём")
		slider(gBht, "Хитбокс X", 1, 80, "BhtBoxX", 2)
		slider(gBht, "Хитбокс Y", 1, 100, "BhtBoxY", 2)
		slider(gBht, "Хитбокс Z", 1, 80, "BhtBoxZ", 2)
		slider(gBht, "Смещение хитбокса по Y", -20, 30, "BhtBoxOffY", 2)
		slider(gBht, "Высота подъёма скиллом", 0, 40, "BhtLiftHeight", 1)
		slider(gBht, "Время подъёма (сек)", 0.05, 2, "BhtLiftTime", 2)
		slider(gBht, "Время зависания (сек)", 0, 4, "BhtHoverTime", 2)
		slider(gBht, "Высота прыжка", 0, 20, "BhtJumpHeight", 2)
		slider(gBht, "Прыжок → скилл (сек)", 0, 0.6, "BhtJumpDelay", 3)

		local gBhtAim = foldout("Blackhole Trap: точность")
		slider(gBhtAim, "Макс. смещение поимки (сек)", 0.1, 3, "BhtMaxCatchOffset", 2)
		slider(gBhtAim, "Мин. высота мяча при поимке", 0, 40, "BhtMinBallHeight", 1)
		slider(gBhtAim, "Прыгать, если мяч выше", 0, 50, "BhtJumpMinHeight", 1)
		slider(gBhtAim, "Запас по размеру (студы)", -3, 8, "BhtSafety", 2)
		slider(gBhtAim, "Сжатие по скорости мяча", 0, 0.3, "BhtUncertainty", 3)
		slider(gBhtAim, "Макс. сжатие (студы)", 0, 15, "BhtMaxMargin", 1)
		slider(gBhtAim, "Запас по времени (сек)", 0, 0.3, "BhtSlack", 3)
		slider(gBhtAim, "Шаг проверки (сек)", 0.004, 0.1, "BhtEvalStep", 3)
		slider(gBhtAim, "Макс. ожидание прыжка (сек)", 0, 1, "BhtWaitJumpMax", 2)
		slider(gBhtAim, "Шаг ожидания (сек)", 0.01, 0.3, "BhtWaitStep", 2)
		toggle(gBhtAim, "Стоять на месте во время BHT", "BhtHoldStill")
		slider(gBhtAim, "Скольжение после остановки (сек)", 0, 0.4, "BhtStopSlide", 3)

		------------------------------------------------------------
		-- UI: УСЛОВИЯ И БЛОКИРОВКИ
		------------------------------------------------------------
		local gCond = foldout("Условия и блокировки")
		UI.Section(gCond, "НЕ ЖАТЬ ES/BHT, ЕСЛИ У МЕНЯ ЕСТЬ")
		listToggles(gCond, SELF_BLOCK)
		UI.Section(gCond, "НЕ ЖАТЬ BHT, ЕСЛИ У МЕНЯ ЕСТЬ")
		listToggles(gCond, BHT_SELF_BLOCK)
		UI.Section(gCond, "BHT: НЕ ЛОВИТЬ МЯЧ, ЕСЛИ У НЕГО")
		listToggles(gCond, BHT_BALL_BLOCK)

		------------------------------------------------------------
		-- UI: ВИЗУАЛ
		------------------------------------------------------------
		local gVis = foldout("Визуал")
		toggle(gVis, "Дебаг (точка встречи и хитбоксы)", "ShowDebug", function(v)
			if not v then
				hideAllDebug()
			end
		end)

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		local gGui = foldout("GUI ES / BHT")
		UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
			S.GuiShown = v
			Widget.Visible = v
		end)
		UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(gGui, "Сбросить позицию GUI", function()
			setWidgetPos(86, 66)
			xSlider.Set(86, true)
			ySlider.Set(66, true)
		end)
		UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")

		refreshInfo()

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						S.Key = nil
					elseif not isReserved(key) then
						S.Key = key
					end
					renderBind()
				end
				return
			end

			if gp or not S.Key then
				return
			end
			-- игнорируем виртуальные нажатия самого скрипта
			if injecting[input.KeyCode] then
				return
			end
			if input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			end
		end))

		-- отдаём наружу
		shared.AutoEsBht = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoEsBht)
	if not ok then
		warn("[Yokatta] AutoEsBht: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO DEFENCE SKILLS
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto ES / BHT
-- (и тоже ПЕРЕД разделом «СТАРТ»). Отдельный скрипт Auto Skills больше не нужен.
-- Призрак НЕ создаётся: берётся готовый workspace.lagghost (его делает LagGhost).
-- Горячих клавиш G (показ призрака) и H (Gate) больше нет: Gate — только в панели.
-- Всё настраивается из панели: радиусы, список и приоритет скиллов, хитбоксы, GUI.
------------------------------------------------------------
do
	local function initAutoDefence()
		local h = Holders.AutoUse
		if not h then
			return
		end
		-- UI.ClearPlaceholder(h) уже вызван блоком Auto Dribble.

		local player = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoDefence")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaDefenceVis")
			if v then
				v:Destroy()
			end
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil, -- бинд вкл/выкл
			JumpKey = nil, -- бинд Jump-макроса
			-- ModeKey = nil (М занята панелью; режим можно менять кнопкой или своим биндом)

			Mode = 1, -- режим проверки цели (см. MODES)
			UseJump = true, -- Jump-макрос для Ice Ground
			ManualAssist = true, -- если ты сам нажал скилл, скрипт берёт управление (поворот/движение)

			-- призрак (workspace.lagghost) и Gate
			Gate = true, -- жать скилл только когда призрак (= сервер) уже смотрит туда же
			GateTol = 0.985, -- совпадение взгляда (dot, 0.985 ≈ 10°)
			GateMax = 0.35, -- макс. ожидание призрака (сек)

			-- пинг и задержки
			PingMult = 1,
			PingOffset = 0,
			PingMin = 0,
			PingMax = 1,
			PingSmooth = 1,
			InputFrame = 0.017,
			OppUploadExtra = 0,
			MaxPingExtra = 0.4, -- если RTT больше, box-скиллы не кастуем

			-- клавиши
			KeyHold = 0.05,
			IceKeyHold = 0.03,

			-- box-скиллы (общее)
			CharHalf = 2,
			BoxHalfY = 2,
			CharHalfY = 2.5,
			BoxSafety = 2,
			CornerAngle = 45,
			BoxHoldExtra = 0.15,
			BoxSearchExtra = 8,
			BoxStopSlide = 0.08,
			SpinMoveLag = 0.1,

			-- chase-скиллы (общее)
			ClosingSpeed = 10,
			MaxInterceptT = 1.5,

			-- визуал
			ShowHitbox = false,

			-- GUI
			GuiShown = false,
		}

		------------------------------------------------------------
		-- СКИЛЛЫ (порядок в массиве = приоритет, меняется в панели)
		------------------------------------------------------------
		local STEAL = {
			kind = "steal", id = "steal", name = "Ignited Steal", short = "STEAL",
			enabled = true, radius = 45, fireDelay = 0.6,
			speed = 45, margin = 2, faceTime = 0.25,
		}
		local ICE = {
			kind = "ice", id = "ice", name = "Ice Ground", short = "ICE",
			enabled = true, radius = 40, fireDelay = 1.5,
			length = 31.5, width = 9.5, startOffset = 0,
			safetyF = 2, safetySide = 0.8,
			castDelay = 0.6, castDelayJump = 0.5,
			reaim = 0.5, holdExtra = 0.3, maxPredict = 1.2, moveFactor = 1,
		}
		local function box(t)
			t.kind = "box"
			t.enabled = true
			return t
		end
		local TOP = box({
			id = "top", name = "Spinning Top", short = "TOP",
			radius = 29.2, fireDelay = 2.5, castDelay = 0.3, activeTime = 1.0,
			half = 15, uncertainty = 0.15, moveSpeed = 0, maxDist = 0,
		})
		local RUNNING = box({
			id = "running", name = "Running Blaze", short = "BLAZE",
			radius = 22.1, fireDelay = 1.5, castDelay = 0.5, activeTime = 0,
			half = 10, uncertainty = 0.1, moveSpeed = 0, maxDist = 0,
		})
		local SPINCUT = box({
			id = "spincut", name = "Spinning Cut", short = "CUT",
			radius = 22.1, fireDelay = 1.5, castDelay = 0.5, activeTime = 0,
			half = 10, uncertainty = 0.1, moveSpeed = 8, maxDist = 0,
		})
		local EINSTAZ = box({
			id = "einstaz", name = "Einstaz", short = "EINS", dash = true,
			radius = 65, fireDelay = 2.5, castDelay = 0.5, activeTime = 0,
			half = 4, uncertainty = 0.15, moveSpeed = 0, maxDist = 0,
			dashDist = 50, extend = 5, dashTime = 0.3,
		})
		local MEGA = box({
			id = "mega", name = "Mega Quake", short = "MEGA",
			radius = 43.4, fireDelay = 2.0, castDelay = 1.0, activeTime = 0,
			half = 25, uncertainty = 0.25, moveSpeed = 0, maxDist = 20,
		})
		local KILLER = {
			kind = "chase", id = "killer", name = "Killer Slide", short = "KILL",
			enabled = true, radius = 20, fireDelay = 2.5,
			duration = 2, minDist = 0, speedMult = 0,
			back = 8, stop = 12, flee = 20,
		}
		local SPIRAL = {
			kind = "chase", id = "spiral", name = "Spiral Draw", short = "SPIR",
			enabled = true, radius = 130, fireDelay = 4.5,
			duration = 3.75, minDist = 10, speedMult = 10,
			back = 18, stop = 24, flee = 50,
		}

		local SKILLS = { STEAL, ICE, TOP, RUNNING, SPINCUT, EINSTAZ, MEGA, KILLER, SPIRAL }
		for _, cfg in ipairs(SKILLS) do
			cfg.last = 0
			cfg.step = "YokattaDef_" .. cfg.id
			pcall(function()
				RunService:UnbindFromRenderStep(cfg.step)
			end)
		end

		-- если у СВОЕГО персонажа есть любое из этих значений, скиллы не жмём
		local BLOCKING = {
			{ name = "ChargingKick", enabled = true },
			{ name = "Possession", enabled = true },
			{ name = "SlideTackle", enabled = true },
		}

		-- если у цели есть готовый скилл из списка (и включён режим), не кастуем
		local OPP = {
			{ name = "Exploisive Speed", enabled = true },
			{ name = "Explosive Speed", enabled = true },
			{ name = "Tsunami Boost", enabled = true },
			{ name = "Chop Dribble", enabled = true },
			{ name = "Flurry Dash", enabled = true },
			{ name = "Skystep", enabled = true },
			{ name = "Elastico", enabled = true },
			{ name = "Zero Reset Turn", enabled = true },
			{ name = "Illusion Ball", enabled = true },
			{ name = "Roulette", enabled = true },
		}

		local MODES = {
			{ name = "1: Всё", checkSkills = true, checkDribble = true },
			{ name = "2: Без дриблинга", checkSkills = true, checkDribble = false },
			{ name = "3: Без скиллов", checkSkills = false, checkDribble = true },
			{ name = "4: Без дриблинга/скиллов", checkSkills = false, checkDribble = false },
		}

		local NUM_KEYS = { "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Zero" }
		local SQRT2 = math.sqrt(2)

		------------------------------------------------------------
		-- СОСТОЯНИЕ
		------------------------------------------------------------
		local busy = false
		Life.casting[#Life.casting + 1] = function()
			return busy
		end
		local castName = nil
		local lastCast = nil
		local casts = 0
		local castToken = 0
		local conns = {}
		local injecting = {}

		------------------------------------------------------------
		-- ПИНГ
		------------------------------------------------------------
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local pingSec = readPing() or player:GetNetworkPing() * 2

		local function getPing()
			-- задержка в ОДНУ сторону. Data Ping — это время туда-обратно, поэтому берём половину:
			-- раньше весь пинг считался «в одну сторону», и скиллы летели сильно впереди цели
			return math.max(0, pingSec * 0.5 * S.PingMult + S.PingOffset)
		end

		Life.track(RunService.Heartbeat:Connect(function()
			local p = readPing()
			if p then
				p = math.clamp(p, S.PingMin, S.PingMax)
				pingSec = pingSec + (p - pingSec) * math.clamp(S.PingSmooth, 0.01, 1)
			end
		end))

		------------------------------------------------------------
		-- ПРИЗРАК (workspace.lagghost — создаётся другим скриптом)
		------------------------------------------------------------
		local LG
		local function getLG()
			if LG and LG.Parent then
				return LG
			end
			local m = workspace:FindFirstChild("lagghost")
			LG = m and m:FindFirstChild("HumanoidRootPart") or nil
			return LG
		end

		local function gateActive()
			return S.Gate and getLG() ~= nil
		end

		-- на сколько призрак реально отстаёт от персонажа (зависит от его режима в Settings)
		local function ghostDelay()
			local pub = shared.LagGhost
			local d = pub and pub.Delay
			return math.min(d or getPing() * 2, S.GateMax)
		end

		-- задержка от решения до отправки клавиши: кадр + (Gate) ожидание призрака
		local gateFrom = nil -- когда начали ждать призрака (nil = ещё не начали)
		local function pressDelay()
			if not gateActive() then
				return S.InputFrame
			end
			local waited = gateFrom and (os.clock() - gateFrom) or 0
			return S.InputFrame + math.max(ghostDelay() - waited, 0)
		end

		-- через сколько секунд оппонент окажется там, где его увидит каст на сервере
		local function oppLead(castDelay)
			return pressDelay() + getPing() * 2 + S.OppUploadExtra + (castDelay or 0)
		end

		------------------------------------------------------------
		-- ПОМОЩНИКИ
		------------------------------------------------------------
		local function flat(v)
			return Vector3.new(v.X, 0, v.Z)
		end

		local function getRoot(char)
			return char and char:FindFirstChild("HumanoidRootPart")
		end

		local function getIV(char)
			return char and char:FindFirstChild("InstanceValue")
		end

		local function cdName(skillName)
			return (skillName:gsub("%s", "")) .. "Cooldown"
		end

		local function onCooldown(char, skillName)
			local iv = getIV(char)
			return iv ~= nil and iv:FindFirstChild(cdName(skillName)) ~= nil
		end

		local function hasPossession(char)
			local iv = getIV(char)
			return iv ~= nil and iv:FindFirstChild("Possession") ~= nil
		end

		local function findBlocking(char)
			local iv = getIV(char)
			if not iv then
				return nil
			end
			for _, e in ipairs(BLOCKING) do
				if e.enabled and iv:FindFirstChild(e.name) then
					return e.name
				end
			end
			return nil
		end

		local function getTool(plr, name)
			local bp = plr:FindFirstChild("Backpack")
			local tool = bp and bp:FindFirstChild(name)
			if not tool and plr.Character then
				tool = plr.Character:FindFirstChild(name)
			end
			return tool
		end

		local function isOpponent(plr)
			if plr == player then
				return false
			end
			local mine = player:FindFirstChild("MatchTeam")
			local theirs = plr:FindFirstChild("MatchTeam")
			if not mine or not theirs then
				return false
			end
			return mine.Value ~= theirs.Value
		end

		local function readSlot(tool)
			local s = tool:FindFirstChild("Slot")
			if s and s:IsA("ValueBase") then
				return tonumber(s.Value)
			end
			return tonumber(tool:GetAttribute("Slot"))
		end

		-- KeyCode скилла, если он есть и не на кулдауне
		local function getReadySkillKey(char, skillName)
			local tool = getTool(player, skillName)
			if not tool then
				return nil
			end
			if onCooldown(char, skillName) then
				return nil
			end
			local slot = readSlot(tool)
			if not slot then
				return nil
			end
			local keyName = NUM_KEYS[slot + 1]
			return keyName and Enum.KeyCode[keyName] or nil
		end

		local function opponentHasReadySkill(plr)
			for _, e in ipairs(OPP) do
				if e.enabled and getTool(plr, e.name) and not onCooldown(plr.Character, e.name) then
					return true
				end
			end
			return false
		end

		local function dribbleAvailable(char)
			local iv = getIV(char)
			if not iv then
				return true
			end
			local dribbleCd = iv:FindFirstChild("DribbleCooldown")
			local feintCd = iv:FindFirstChild("FeintCooldown")
			local liftCd = iv:FindFirstChild("LiftCooldown")
			local safe = dribbleCd ~= nil or (feintCd ~= nil and liftCd ~= nil)
			return not safe
		end

		-- мяч: ближайший, всегда модель Football (не Collider)
		local function getBall()
			local e = Life.nearestBall()
			return e and e.inst
		end

		local function getBallPart()
			local e = Life.nearestBall()
			return e and e.part
		end

		local function ballHasIFrames()
			local ball = getBall()
			local ballIV = ball and ball:FindFirstChild("InstanceValue")
			return ballIV ~= nil and ballIV:FindFirstChild("IFrames") ~= nil
		end

		local function hasIFrames(char)
			if ballHasIFrames() then
				return true
			end
			local iv = getIV(char)
			return iv ~= nil and iv:FindFirstChild("IFrames") ~= nil
		end

		local function targetPasses(target)
			local m = MODES[S.Mode]
			if m.checkSkills and opponentHasReadySkill(target) then
				return false
			end
			if m.checkDribble and dribbleAvailable(target.Character) then
				return false
			end
			if hasIFrames(target.Character) then
				return false
			end
			return true
		end

		local function findPossessionTarget(root, radius)
			local target, targetRoot, bestDist
			for _, plr in ipairs(Players:GetPlayers()) do
				if isOpponent(plr) and plr.Character then
					local r = getRoot(plr.Character)
					if r and hasPossession(plr.Character) then
						local d = (r.Position - root.Position).Magnitude
						if d <= radius and (not bestDist or d < bestDist) then
							target, targetRoot, bestDist = plr, r, d
						end
					end
				end
			end
			return target, targetRoot, bestDist
		end

		local function predictPos(targetRoot, t)
			return targetRoot.Position + flat(targetRoot.AssemblyLinearVelocity) * t
		end

		local function solveIntercept(D, V, Sp)
			local a = V:Dot(V) - Sp * Sp
			local b = 2 * D:Dot(V)
			local c = D:Dot(D)
			if math.abs(a) < 1e-6 then
				if math.abs(b) < 1e-6 then
					return nil
				end
				local t = -c / b
				return t > 0 and t or nil
			end
			local disc = b * b - 4 * a * c
			if disc < 0 then
				return nil
			end
			local sq = math.sqrt(disc)
			local t1 = (-b - sq) / (2 * a)
			local t2 = (-b + sq) / (2 * a)
			local best
			for _, t in ipairs({ t1, t2 }) do
				if t > 0 and (not best or t < best) then
					best = t
				end
			end
			return best
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ
		------------------------------------------------------------
		local DGui = create("ScreenGui", {
			Name = "YokattaAutoDefence",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 992,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		DGui.Parent = parent

		local widgetPos = { x = 14, y = 55 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(372, 150),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = DGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "Auto Defence: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			idle = Color3.fromRGB(90, 160, 255),
			blocked = Color3.fromRGB(255, 170, 0),
			warn = Color3.fromRGB(255, 170, 0),
		}
		local CHIP_COLORS = {
			ready = Color3.fromRGB(0, 190, 95),
			cd = Color3.fromRGB(220, 60, 60),
			off = C.Off,
			none = Color3.fromRGB(255, 170, 0),
		}
		local CHIP_TEXT = { ready = "", cd = " КД", off = " выкл", none = " нет" }

		local chips = {}
		for _, cfg in ipairs(SKILLS) do
			local chip = create("TextLabel", {
				Size = UDim2.fromOffset(66, 20),
				BackgroundColor3 = CHIP_COLORS.off,
				BackgroundTransparency = 0.15,
				BorderSizePixel = 0,
				Font = Enum.Font.GothamBold,
				TextSize = 10,
				TextColor3 = Color3.new(1, 1, 1),
				Text = cfg.short,
			}, { corner(UDim.new(0, 5)) })
			chip.Parent = Widget
			chips[cfg] = chip
		end

		local infos = {}
		for i = 1, 3 do
			local l = create("TextLabel", {
				Size = UDim2.new(1, -24, 0, 16),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = C.TextMid,
				Text = "—",
			})
			l.Parent = Widget
			infos[i] = l
		end

		local CHIPS_PER_ROW = 5
		local function layoutWidget()
			for i, cfg in ipairs(SKILLS) do
				local col = (i - 1) % CHIPS_PER_ROW
				local row = math.floor((i - 1) / CHIPS_PER_ROW)
				chips[cfg].Position = UDim2.fromOffset(12 + col * 70, 34 + row * 24)
			end
			local rows = math.ceil(#SKILLS / CHIPS_PER_ROW)
			local y = 34 + rows * 24 + 4
			for i, l in ipairs(infos) do
				l.Position = UDim2.fromOffset(12, y + (i - 1) * 18)
			end
			Widget.Size = UDim2.fromOffset(372, y + #infos * 18 + 8)
		end
		layoutWidget()

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local function setText(label, text)
			if sourceText(label) ~= text then
				label.Text = text
			end
		end

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		-- off | none | cd | ready
		local function skillState(cfg)
			if not cfg.enabled then
				return "off"
			end
			if not getTool(player, cfg.name) then
				return "none"
			end
			if onCooldown(player.Character, cfg.name) then
				return "cd"
			end
			return "ready"
		end

		local function refreshWidget()
			for _, cfg in ipairs(SKILLS) do
				local st = skillState(cfg)
				local chip = chips[cfg]
				chip.BackgroundColor3 = CHIP_COLORS[st]
				setText(chip, cfg.short .. CHIP_TEXT[st])
			end
			local gateText = "ВЫКЛ"
			if S.Gate then
				gateText = getLG() and "ВКЛ" or "нет призрака"
			end
			setText(
				infos[1],
				string.format("Режим %d | Jump: %s | Gate: %s", S.Mode, S.UseJump and "ВКЛ" or "ВЫКЛ", gateText)
			)
			setText(infos[2], string.format("пинг %d мс | касты: %d", math.floor(getPing() * 1000 + 0.5), casts))
			setText(infos[3], "Последний: " .. (lastCast or "—"))
		end

		local xSlider, ySlider
		local function setWidgetPos(x, y)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		------------------------------------------------------------
		-- ВИЗУАЛ: хитбокс скилла и точка прицела
		------------------------------------------------------------
		local visFolder = Instance.new("Folder")
		visFolder.Name = "YokattaDefenceVis"
		visFolder.Parent = workspace

		local function visPart(shape, color)
			local p = Instance.new("Part")
			if shape then
				p.Shape = shape
			end
			p.Anchored = true
			p.CanCollide = false
			p.CanQuery = false
			p.CanTouch = false
			p.CastShadow = false
			p.Material = Enum.Material.Neon
			p.Color = color
			p.Transparency = 1
			p.Parent = visFolder
			return p
		end

		local dbgBox = visPart(nil, Color3.fromRGB(0, 255, 255))
		local dbgBall = visPart(Enum.PartType.Ball, Color3.fromRGB(255, 160, 0))
		dbgBall.Size = Vector3.new(2, 2, 2)

		local function dbgHide()
			dbgBox.Transparency = 1
			dbgBall.Transparency = 1
		end

		local function dbgShow(cf, size, point)
			if not S.ShowHitbox then
				dbgHide()
				return
			end
			if cf then
				dbgBox.Size = size
				dbgBox.CFrame = cf
				dbgBox.Transparency = 0.8
			else
				dbgBox.Transparency = 1
			end
			if point then
				dbgBall.Position = point
				dbgBall.Transparency = 0.2
			else
				dbgBall.Transparency = 1
			end
		end

		------------------------------------------------------------
		-- ВВОД / СБРОС КАСТОВ
		------------------------------------------------------------
		local function pressKey(key, hold)
			if not VIM then
				return
			end
			injecting[key] = (injecting[key] or 0) + 1
			VIM:SendKeyEvent(true, key, false, game)
			task.wait(hold or S.KeyHold)
			VIM:SendKeyEvent(false, key, false, game)
			task.delay(0.15, function()
				injecting[key] = (injecting[key] or 1) - 1
				if injecting[key] <= 0 then
					injecting[key] = nil
				end
			end)
		end

		local function drive(hum, state, moveDir)
			hum:Move(state == "idle" and Vector3.zero or moveDir, false)
		end

		local function resetCasts()
			castToken += 1
			gateFrom = nil
			for c in pairs(conns) do
				c:Disconnect()
				conns[c] = nil
			end
			for _, cfg in ipairs(SKILLS) do
				pcall(function()
					RunService:UnbindFromRenderStep(cfg.step)
				end)
			end
			busy = false
			castName = nil
			local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
			if hum then
				pcall(function()
					hum:Move(Vector3.zero, false)
				end)
				Life.unlockRot(hum)
			end
			dbgHide()
		end

		local function beginCast(cfg)
			busy = true
			castName = cfg.name
			lastCast = cfg.name
			casts += 1
			return castToken
		end

		-- запуск каста с защитой: при ошибке сбрасываем busy, чтобы скрипт не завис
		local function runCast(fn, ...)
			task.spawn(function(...)
				local ok, err = pcall(fn, ...)
				if not ok then
					warn("[Yokatta] AutoDefence: " .. tostring(err))
					resetCasts()
				end
			end, ...)
		end

		------------------------------------------------------------
		-- Ignited Steal
		------------------------------------------------------------
		local function planSteal(cfg, root, targetRoot)
			local pd = pressDelay()
			local myVel = flat(root.AssemblyLinearVelocity)
			local oppVel = flat(targetRoot.AssemblyLinearVelocity)

			local myStart = root.Position + myVel * pd
			local oppStart = targetRoot.Position + oppVel * oppLead(0)

			local D = flat(oppStart - myStart)
			local t = solveIntercept(D, oppVel, cfg.speed)
			if not (t and t <= 1) then
				return nil
			end

			local aimPoint = oppStart + oppVel * t
			local aimDir = flat(aimPoint - myStart)
			if aimDir.Magnitude > cfg.radius + cfg.margin then
				return nil
			end
			if aimDir.Magnitude < 0.1 then
				return nil
			end
			return aimDir.Unit
		end

		-- aimFn (необязательно) каждый кадр возвращает свежее направление, пока ждём призрака
		local function waitGhostSynced(root, aimFn)
			if not gateActive() then
				return
			end
			local t0 = os.clock()
			gateFrom = t0
			local maxWait = math.min(ghostDelay() + 0.05, S.GateMax)
			repeat
				local dir = aimFn and aimFn()
				if dir and root.Parent then
					root.CFrame = CFrame.lookAt(root.Position, root.Position + dir)
				end
				local g = getLG()
				if g then
					local want = flat(root.CFrame.LookVector)
					local have = flat(g.CFrame.LookVector)
					if
						have.Magnitude > 0.01
						and want.Magnitude > 0.01
						and have.Unit:Dot(want.Unit) >= S.GateTol
					then
						gateFrom = nil
						return
					end
				end
				RunService.Heartbeat:Wait()
			until os.clock() - t0 >= maxWait
			gateFrom = nil
		end

		local function castSteal(cfg, targetRoot, dir, keyCode)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not root then
				return
			end

			local tok = beginCast(cfg)
			if hum then
				Life.lockRot(hum)
			end

			local startT = os.clock()
			local pressT = nil
			local conn
			conn = Life.track(RunService.RenderStepped:Connect(function()
				local now = os.clock()
				if
					tok ~= castToken
					or not root.Parent
					or now - startT > 3
					or (pressT and now - pressT > cfg.faceTime + getPing())
				then
					conn:Disconnect()
					conns[conn] = nil
					if tok == castToken then
						busy = false
						dbgHide()
						if hum and hum.Parent then
							Life.unlockRot(hum)
						end
					end
					return
				end
				root.CFrame = CFrame.lookAt(root.Position, root.Position + dir)
				dbgShow(
					CFrame.lookAt(root.Position + dir * (cfg.radius / 2), root.Position + dir * cfg.radius),
					Vector3.new(4, 4, cfg.radius),
					nil
				)
			end))
			conns[conn] = true

			root.CFrame = CFrame.lookAt(root.Position, root.Position + dir)
			task.wait()
			waitGhostSynced(root, function()
				-- цель двигается, пока ждём призрака: наводимся заново
				if tok == castToken and targetRoot.Parent then
					dir = planSteal(cfg, root, targetRoot) or dir
				end
				return dir
			end)
			if tok ~= castToken then
				return
			end
			pressT = os.clock()
			pressKey(keyCode, S.KeyHold)
		end

		------------------------------------------------------------
		-- Ice Ground
		------------------------------------------------------------
		local function hitsIce(cfg, origin, dir, point)
			local rel = flat(point - origin)
			local f = rel:Dot(dir)
			local lateral = (rel - dir * f).Magnitude
			local minF = cfg.startOffset - S.CharHalf + cfg.safetyF
			local maxF = cfg.startOffset + cfg.length + S.CharHalf - cfg.safetyF
			local maxL = cfg.width / 2 + S.CharHalf - cfg.safetySide
			return f >= minF and f <= maxF and lateral <= maxL
		end

		local function canReachIce(cfg, origin, point)
			local rel = flat(point - origin)
			if rel.Magnitude < 0.1 then
				return false, nil
			end
			local dir = rel.Unit
			return hitsIce(cfg, origin, dir, point), dir
		end

		local function iceDelay(cfg)
			return S.UseJump and cfg.castDelayJump or cfg.castDelay
		end

		local function planIce(cfg, root, targetRoot)
			local castDelay = iceDelay(cfg)
			local t = oppLead(castDelay)
			if t > cfg.maxPredict then
				return nil
			end
			local myVel = flat(root.AssemblyLinearVelocity)
			local origin = root.Position + myVel * (pressDelay() + castDelay) * cfg.moveFactor
			local future = predictPos(targetRoot, t)
			local ok, dir = canReachIce(cfg, origin, future)
			if not ok then
				return nil
			end
			return dir
		end

		local function castIce(cfg, targetRoot, dir, keyCode)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not root then
				return
			end

			local tok = beginCast(cfg)
			if hum then
				Life.lockRot(hum)
			end

			local castDelay = iceDelay(cfg)
			local currentDir = dir

			root.CFrame = CFrame.lookAt(root.Position, root.Position + currentDir)
			task.wait()
			waitGhostSynced(root, function()
				if tok == castToken and targetRoot.Parent then
					currentDir = planIce(cfg, root, targetRoot) or currentDir
				end
				return currentDir
			end)
			if tok ~= castToken then
				return
			end

			local pressT = os.clock()
			pressKey(keyCode, S.IceKeyHold)

			-- макрос: сразу прыжок (заряд 0.5 вместо 0.6)
			if S.UseJump then
				pressKey(Enum.KeyCode.Space, S.IceKeyHold)
			end
			if tok ~= castToken then
				return
			end

			local conn
			conn = Life.track(RunService.Heartbeat:Connect(function()
				local ping = getPing()
				local elapsed = os.clock() - pressT

				if
					tok ~= castToken
					or elapsed > castDelay + cfg.holdExtra + ping
					or not root.Parent
					or not targetRoot.Parent
				then
					conn:Disconnect()
					conns[conn] = nil
					if tok == castToken then
						if hum and hum.Parent then
							Life.unlockRot(hum)
						end
						busy = false
						dbgHide()
					end
					return
				end

				-- в окне довода: если оппонент сменил направление, смотрим в его новую позицию
				local future = nil
				if elapsed <= cfg.reaim then
					local left = math.max(castDelay - elapsed, 0)
					local remain = left + ping * 2 + S.OppUploadExtra
					future = predictPos(targetRoot, remain)
					local origin = root.Position + flat(root.AssemblyLinearVelocity) * left * cfg.moveFactor

					-- ведём цель всё окно довода. Раньше поправка включалась, только когда цель
					-- уже вышла за край дорожки, и скилл летел на 3-5 студов мимо центра
					local ok, newDir = canReachIce(cfg, origin, future)
					if ok then
						currentDir = newDir
					end
				end

				root.CFrame = CFrame.lookAt(root.Position, root.Position + currentDir)
				dbgShow(
					CFrame.lookAt(
						root.Position + currentDir * (cfg.startOffset + cfg.length / 2),
						root.Position + currentDir * (cfg.startOffset + cfg.length)
					),
					Vector3.new(cfg.width, 4, cfg.length),
					future
				)
			end))
			conns[conn] = true
		end

		------------------------------------------------------------
		-- CHASE: Spiral Draw / Killer Slide
		------------------------------------------------------------
		local function castChase(cfg, keyCode)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) then
				return
			end

			local tok = beginCast(cfg)
			Life.lockRot(hum)
			local baseWalk = hum.WalkSpeed

			if keyCode then
				pressKey(keyCode, S.KeyHold)
				if tok ~= castToken then
					return
				end
			end

			local startT = os.clock()
			local duration = cfg.duration + getPing()
			local finished = false

			local function finish()
				if finished then
					return
				end
				finished = true
				pcall(function()
					RunService:UnbindFromRenderStep(cfg.step)
				end)
				if tok == castToken then
					drive(hum, "idle", Vector3.zero)
					if hum.Parent then
						Life.unlockRot(hum)
					end
					busy = false
				end
			end

			pcall(function()
				RunService:UnbindFromRenderStep(cfg.step)
			end)
			Life.bindRS(cfg.step, Enum.RenderPriority.Last.Value, function()
				if
					tok ~= castToken
					or os.clock() - startT > duration
					or not root.Parent
					or hum.Health <= 0
					or hasPossession(char)
				then
					finish()
					return
				end

				local part = getBallPart()
				if not part then
					drive(hum, "idle", Vector3.zero)
					return
				end

				local ping = getPing()
				local rtt = ping * 2
				local myVel = flat(root.AssemblyLinearVelocity)
				local ballVel = flat(part.AssemblyLinearVelocity)

				local myPos = root.Position + myVel * ping
				local ballPos = part.Position + ballVel * (rtt + S.OppUploadExtra)

				local toBall = flat(ballPos - myPos)
				local dist = toBall.Magnitude
				if dist < 0.1 then
					drive(hum, "idle", Vector3.zero)
					return
				end
				local dirToBall = toBall.Unit

				root.CFrame = CFrame.lookAt(root.Position, root.Position + dirToBall)

				local state, moveDir = "idle", Vector3.zero

				if ballHasIFrames() then
					local closing = ballVel:Dot(-dirToBall)
					if (closing > S.ClosingSpeed and dist < cfg.flee) or dist < cfg.back then
						state, moveDir = "back", -dirToBall
					elseif dist > cfg.stop then
						state, moveDir = "fwd", dirToBall
					end
				else
					local speed
					if cfg.speedMult and cfg.speedMult > 0 then
						speed = (hum.WalkSpeed >= baseWalk * 5) and hum.WalkSpeed or baseWalk * cfg.speedMult
					else
						speed = math.max(hum.WalkSpeed, myVel.Magnitude)
					end
					local aimDir = dirToBall
					local t = solveIntercept(toBall, ballVel, speed)
					if t and t <= S.MaxInterceptT then
						local aimVec = flat(ballPos + ballVel * t - myPos)
						if aimVec.Magnitude > 0.1 then
							aimDir = aimVec.Unit
						end
					end
					state, moveDir = "fwd", aimDir
				end

				drive(hum, state, moveDir)
			end)
		end

		------------------------------------------------------------
		-- BOX: Spinning Top / Running Blaze / Spinning Cut / Einstaz / Mega Quake
		------------------------------------------------------------
		local function activeOf(cfg)
			if cfg.dash then
				return cfg.dashTime * (1 + cfg.extend / math.max(1, cfg.dashDist))
			end
			return cfg.activeTime
		end

		local function cornerLook(dir, sign)
			local a = math.rad(S.CornerAngle) * sign
			return CFrame.Angles(0, a, 0):VectorToWorldSpace(dir)
		end

		local function hitsBox(me, look, point, half, margin)
			local rel = flat(point - me)
			local right = look:Cross(Vector3.yAxis)
			local lim = half + margin
			return math.abs(rel:Dot(look)) <= lim and math.abs(rel:Dot(right)) <= lim
		end

		-- Einstaz: рывок по прямой с постоянной скоростью, целимся в точку встречи
		local function einstazIntercept(cfg, me, targetRoot, lead)
			local speed = cfg.dashDist / math.max(0.01, cfg.dashTime)
			local vel = flat(targetRoot.AssemblyLinearVelocity)
			local p0 = targetRoot.Position + vel * lead
			local tau = solveIntercept(flat(p0 - me), vel, speed)
			if not tau then
				return nil
			end
			local aim = p0 + vel * tau
			return flat(aim - me), tau, vel
		end

		local function planEinstaz(cfg, root, targetRoot)
			local ping = getPing()
			if ping * 2 > S.MaxPingExtra then
				return false
			end
			local lead = oppLead(cfg.castDelay)

			local myVel = flat(root.AssemblyLinearVelocity)
			local me = root.Position + myVel * S.BoxStopSlide

			local toAim, tau, vel = einstazIntercept(cfg, me, targetRoot, lead)
			if not toAim or toAim.Magnitude < 0.1 then
				return false
			end

			local future = predictPos(targetRoot, lead)
			if math.abs(future.Y - me.Y) > cfg.half + S.CharHalfY then
				return false
			end

			local margin = cfg.half + S.CharHalf - S.BoxSafety - vel.Magnitude * (lead + tau) * cfg.uncertainty
			if margin <= 0 then
				return false
			end

			return toAim.Magnitude <= cfg.dashDist + cfg.extend + margin
		end

		local function planBox(cfg, root, targetRoot)
			if cfg.dash then
				return planEinstaz(cfg, root, targetRoot)
			end
			local ping = getPing()
			if ping * 2 > S.MaxPingExtra then
				return false
			end
			local t = oppLead(cfg.castDelay)

			if cfg.maxDist and cfg.maxDist > 0 and flat(targetRoot.Position - root.Position).Magnitude > cfg.maxDist then
				return false
			end

			local myVel = flat(root.AssemblyLinearVelocity)
			local origin = root.Position + myVel * S.BoxStopSlide
			local future = predictPos(targetRoot, t)
			local oppVel = flat(targetRoot.AssemblyLinearVelocity)

			local me = origin
			if cfg.moveSpeed > 0 then
				local toFuture = flat(future - origin)
				if toFuture.Magnitude > 0.1 then
					local travel = math.min(cfg.moveSpeed * math.max(cfg.castDelay - S.SpinMoveLag, 0), toFuture.Magnitude)
					me = origin + toFuture.Unit * travel
				end
			end

			if math.abs(future.Y - me.Y) > S.BoxHalfY + S.CharHalfY then
				return false
			end

			local toTarget = flat(future - me)
			if toTarget.Magnitude < 0.1 then
				return true
			end

			local look = cornerLook(toTarget.Unit, 1)
			local margin = S.CharHalf - S.BoxSafety - oppVel.Magnitude * t * cfg.uncertainty
			return hitsBox(me, look, future, cfg.half, margin)
		end

		local function getAimPoint(root, cfg, remain)
			local _, tRoot = findPossessionTarget(root, cfg.radius + S.BoxSearchExtra)
			if tRoot then
				return predictPos(tRoot, remain)
			end
			local part = getBallPart()
			if part then
				return part.Position + flat(part.AssemblyLinearVelocity) * remain
			end
			return nil
		end

		-- keyCode == nil: игрок сам нажал скилл, мы только берём управление
		local function castBox(cfg, keyCode)
			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) then
				return
			end

			local tok = beginCast(cfg)
			Life.lockRot(hum)

			local startT = os.clock()
			local pressT = (keyCode == nil) and startT or nil
			local sign = nil
			local active = activeOf(cfg)
			local finished = false

			local function finish()
				if finished then
					return
				end
				finished = true
				pcall(function()
					RunService:UnbindFromRenderStep(cfg.step)
				end)
				if tok == castToken then
					drive(hum, "idle", Vector3.zero)
					if hum.Parent then
						Life.unlockRot(hum)
					end
					busy = false
					dbgHide()
				end
			end

			local function step()
				if tok ~= castToken then
					finish()
					return
				end
				local now = os.clock()
				local ping = getPing()
				local elapsed = pressT and (now - pressT) or nil
				local total = cfg.castDelay + active + S.BoxHoldExtra + ping

				if
					(elapsed and elapsed > total)
					or (now - startT > total + 2)
					or not root.Parent
					or hum.Health <= 0
					or hasPossession(char)
				then
					finish()
					return
				end

				local remain
				if elapsed then
					remain = math.max(cfg.castDelay - elapsed, 0) + ping * 2 + S.OppUploadExtra
				else
					remain = oppLead(cfg.castDelay)
				end

				if cfg.dash then
					local _, tRoot = findPossessionTarget(root, cfg.radius + S.BoxSearchExtra)
					local dir
					if tRoot then
						local dashing = elapsed and elapsed >= cfg.castDelay
						local lead = dashing and ping or remain
						local toHit = einstazIntercept(cfg, root.Position, tRoot, lead)
						if toHit and toHit.Magnitude > 0.1 then
							dir = toHit.Unit
						end
					end
					if not dir then
						local fallback = getAimPoint(root, cfg, remain)
						if fallback then
							local v = flat(fallback - root.Position)
							if v.Magnitude > 0.1 then
								dir = v.Unit
							end
						end
					end
					if dir then
						root.CFrame = CFrame.lookAt(root.Position, root.Position + dir)
						local L = cfg.dashDist + cfg.extend
						dbgShow(
							CFrame.lookAt(root.Position + dir * (L / 2), root.Position + dir * L),
							Vector3.new(cfg.half * 2, 4, L),
							nil
						)
					end
					drive(hum, "idle", Vector3.zero)
					return
				end

				local aim = getAimPoint(root, cfg, remain)

				local toAim = Vector3.zero
				if aim then
					toAim = flat(aim - root.Position)
					if toAim.Magnitude > 0.1 then
						local dir = toAim.Unit
						if not sign then
							local cur = flat(root.CFrame.LookVector)
							local a = cornerLook(dir, 1)
							local b = cornerLook(dir, -1)
							sign = (cur:Dot(a) >= cur:Dot(b)) and 1 or -1
						end
						local look = cornerLook(dir, sign)
						root.CFrame = CFrame.lookAt(root.Position, root.Position + look)
					end
				end
				dbgShow(root.CFrame, Vector3.new(cfg.half * 2, S.BoxHalfY * 2, cfg.half * 2), aim)

				-- двигаться можно только в Spinning Cut, и только после нажатия
				if cfg.moveSpeed > 0 and elapsed and elapsed >= S.SpinMoveLag and toAim.Magnitude >= 1 then
					drive(hum, "fwd", toAim.Unit)
				else
					drive(hum, "idle", Vector3.zero)
				end
			end

			pcall(function()
				RunService:UnbindFromRenderStep(cfg.step)
			end)
			Life.bindRS(cfg.step, Enum.RenderPriority.Last.Value, step)

			-- сразу повернуться углом к цели ещё до нажатия
			step()
			if finished or tok ~= castToken then
				return
			end

			if keyCode then
				waitGhostSynced(root)
				if finished or tok ~= castToken then
					return
				end
				pressT = os.clock()
				pressKey(keyCode, S.KeyHold)
			end
		end

		------------------------------------------------------------
		-- ПОПЫТКИ КАСТА (по типам скиллов)
		------------------------------------------------------------
		local function trySteal(cfg, char, root, now)
			local key = getReadySkillKey(char, cfg.name)
			if not key then
				return false
			end
			local target, targetRoot = findPossessionTarget(root, cfg.radius)
			if not target or not targetPasses(target) then
				return false
			end
			local dir = planSteal(cfg, root, targetRoot)
			if not dir then
				return false
			end
			cfg.last = now
			runCast(castSteal, cfg, targetRoot, dir, key)
			return true
		end

		local function tryIce(cfg, char, root, now)
			local key = getReadySkillKey(char, cfg.name)
			if not key then
				return false
			end
			local target, targetRoot = findPossessionTarget(root, cfg.radius)
			if not target or not targetPasses(target) then
				return false
			end
			local dir = planIce(cfg, root, targetRoot)
			if not dir then
				return false
			end
			cfg.last = now
			runCast(castIce, cfg, targetRoot, dir, key)
			return true
		end

		local function tryBox(cfg, char, root, now)
			if hasPossession(char) then
				return false
			end
			local key = getReadySkillKey(char, cfg.name)
			if not key then
				return false
			end
			local target, targetRoot = findPossessionTarget(root, cfg.radius)
			if target and targetPasses(target) and planBox(cfg, root, targetRoot) then
				cfg.last = now
				runCast(castBox, cfg, key)
				return true
			end
			return false
		end

		local function tryChase(cfg, char, root, now)
			if hasPossession(char) then
				return false
			end
			local key = getReadySkillKey(char, cfg.name)
			if not key then
				return false
			end

			local lead = oppLead(0)
			local target, bestDist
			for _, plr in ipairs(Players:GetPlayers()) do
				if isOpponent(plr) and plr.Character and hasPossession(plr.Character) then
					local r = getRoot(plr.Character)
					if r then
						local predicted = r.Position + flat(r.AssemblyLinearVelocity) * lead
						local d = flat(predicted - root.Position).Magnitude
						if d <= cfg.radius and (not bestDist or d < bestDist) then
							target, bestDist = plr, d
						end
					end
				end
			end
			if not target or bestDist < cfg.minDist then
				return false
			end
			if not targetPasses(target) then
				return false
			end

			cfg.last = now
			runCast(castChase, cfg, key)
			return true
		end

		local TRY = { steal = trySteal, ice = tryIce, box = tryBox, chase = tryChase }

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "Auto Defence: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				setStatus("on", "Auto Defence: ВКЛ")
			else
				resetCasts()
				refreshOffText()
			end
			refreshWidget()
		end
		refreshOffText()

		------------------------------------------------------------
		-- ОСНОВНОЙ ЦИКЛ (скиллы проверяются по приоритету сверху вниз)
		------------------------------------------------------------
		local infoTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			infoTimer += dt
			if infoTimer >= 0.25 then
				infoTimer = 0
				if S.GuiShown then
					refreshWidget()
				end
			end

			if not S.Enabled then
				return
			end
			if not VIM then
				setStatus("warn", "Нет VirtualInputManager")
				return
			end
			if busy then
				setStatus("danger", "Каст: " .. tostring(castName))
				return
			end

			local char = player.Character
			local root = getRoot(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (root and hum) or hum.Health <= 0 then
				setStatus("idle", "Нет персонажа")
				return
			end

			local blockedBy = findBlocking(char)
			if blockedBy then
				setStatus("blocked", "Заблокирован: " .. blockedBy)
				return
			end

			setStatus("on", "Auto Defence: ВКЛ")

			local now = os.clock()
			for _, cfg in ipairs(SKILLS) do
				if cfg.enabled and now - cfg.last >= cfg.fireDelay then
					if TRY[cfg.kind](cfg, char, root, now) then
						return
					end
				end
			end
		end))

		-- респавн: сбрасываем касты
		Life.track(player.CharacterAdded:Connect(resetCasts))
		Life.track(player.CharacterRemoving:Connect(resetCasts))

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		-- слайдер на поле конкретного скилла
		local function cs(holder, cfg, key, text, min, max, decimals)
			return UI.Slider(holder, text, min, max, cfg[key], decimals, function(v)
				cfg[key] = v
			end)
		end

		local function foldout(title, open)
			local btn, g
			btn = UI.Button(h, (open and "▾ " or "▸ ") .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = open == true
			return g
		end

		local function listToggles(holder, list)
			for _, e in ipairs(list) do
				UI.Toggle(holder, e.name, e.enabled, function(v)
					e.enabled = v
				end)
			end
		end

		-- бинды: клик -> нажми клавишу; Esc/Backspace очищают
		local listening = nil -- { field, render }

		local function isReserved(key, field)
			if key == CONFIG.ToggleKey or key == CONFIG.CursorKey or key == Enum.KeyCode.Space then
				return true
			end
			for _, name in ipairs({ "AutoDribble", "AutoTackle", "AutoSlide", "AutoShot", "AutoEsBht" }) do
				local st = shared[name] and shared[name].Settings
				if st then
					for _, f in ipairs({ "Key", "LoftKey", "TackleKey" }) do
						if st[f] == key then
							return true
						end
					end
				end
			end
			for _, f in ipairs({ "Key", "JumpKey", "ModeKey" }) do
				if f ~= field and S[f] == key then
					return true
				end
			end
			return false
		end

		local function bindRow(labelText, field)
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = labelText,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row

			local function render()
				btn.Text = S[field] and S[field].Name or "—"
			end
			render()
            			Persist.addId("bind/AutoDefence/" .. field, "bind", function() return S[field] end,
				function(k) S[field] = k; render(); refreshOffText(); refreshWidget() end)

			btn.MouseButton1Click:Connect(function()
				if listening then
					listening.render()
				end
				listening = { field = field, render = render }
				btn.Text = "Нажми клавишу…"
			end)
			return render
		end

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO DEFENCE SKILLS")
		local mainToggle = UI.Toggle(h, "Auto Defence Skills", false, setEnabled)
		bindRow("Бинд вкл/выкл", "Key")

		local jumpToggle = UI.Toggle(h, "Jump-макрос (Ice Ground)", S.UseJump, function(v)
			S.UseJump = v
			refreshWidget()
		end)
		bindRow("Бинд Jump-макроса", "JumpKey")

		local modeBtn
		modeBtn = UI.Button(h, "Режим цели: " .. MODES[S.Mode].name, function()
			S.Mode = S.Mode % #MODES + 1
			modeBtn.Text = "Режим цели: " .. MODES[S.Mode].name
			refreshWidget()
		end)
        		Persist.addId("AutoDefence/Mode", "choice", function() return S.Mode end, function(v)
			if MODES[v] then S.Mode = v; modeBtn.Text = "Режим цели: " .. MODES[v].name; refreshWidget() end
		end)
		bindRow("Бинд смены режима", "ModeKey")

		toggle(h, "Ручной каст: перехватывать управление", "ManualAssist")
		toggle(h, "Gate: ждать призрака перед нажатием", "Gate", refreshWidget)

		UI.Note(
			h,
			"Защитные скиллы против соперника с мячом (Possession). Скилл жмётся с упреждением по пингу от позиции призрака LagGhost (workspace.lagghost) — сам призрак здесь не создаётся. Скиллы проверяются сверху вниз по приоритету (список ниже). Режим цели: 1 — не кастовать, если у соперника есть готовый скилл или дриблинг; 2 — только скиллы; 3 — только дриблинг; 4 — без проверок. Ручной каст: если ты сам нажал Box/Chase-скилл, скрипт берёт на себя поворот и движение. Бинды: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить)."
		)

		------------------------------------------------------------
		-- UI: ПРИОРИТЕТ И СПИСОК СКИЛЛОВ
		------------------------------------------------------------
		local gOrder = foldout("Приоритет и список скиллов", true)
		UI.Note(
			gOrder,
			"Сверху — самый высокий приоритет. ▲/▼ меняют порядок, кнопка ВКЛ/ВЫКЛ разрешает или запрещает скилл. Радиус и параметры каждого скилла — в разделах «Скилл: …» ниже."
		)

		local orderHolder
		local rebuildOrder

		local function moveSkill(i, d)
			local j = i + d
			if j < 1 or j > #SKILLS then
				return
			end
			SKILLS[i], SKILLS[j] = SKILLS[j], SKILLS[i]
			rebuildOrder()
			layoutWidget()
			refreshWidget()
		end

		rebuildOrder = function()
			if orderHolder then
				orderHolder:Destroy()
			end
			orderHolder = UI.Group(gOrder)
			for i, cfg in ipairs(SKILLS) do
				local row = create("Frame", {
					LayoutOrder = i,
					Size = UDim2.new(1, 0, 0, 36),
					BackgroundColor3 = C.Card,
					BorderSizePixel = 0,
				}, {
					corner(UDim.new(0, 10)),
					create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
				})
				row.Parent = orderHolder

				create("TextLabel", {
					Position = UDim2.fromOffset(12, 0),
					Size = UDim2.new(1, -150, 1, 0),
					BackgroundTransparency = 1,
					Text = i .. ". " .. cfg.name,
					TextColor3 = C.TextDark,
					Font = Enum.Font.GothamMedium,
					TextSize = 13,
					TextXAlignment = Enum.TextXAlignment.Left,
				}).Parent = row

				local function mini(text, w, off, onClick)
					local b = create("TextButton", {
						AnchorPoint = Vector2.new(1, 0.5),
						Position = UDim2.new(1, -off, 0.5, 0),
						Size = UDim2.fromOffset(w, 24),
						BackgroundColor3 = C.Sidebar,
						Text = text,
						TextColor3 = C.TextDark,
						Font = Enum.Font.GothamBold,
						TextSize = 12,
						AutoButtonColor = false,
					}, { corner(UDim.new(0, 8)) })
					b.Parent = row
					b.MouseButton1Click:Connect(onClick)
					return b
				end

				mini("▼", 30, 10, function()
					moveSkill(i, 1)
				end)
				mini("▲", 30, 46, function()
					moveSkill(i, -1)
				end)
				local tgl
				tgl = mini(cfg.enabled and "ВКЛ" or "ВЫКЛ", 48, 82, function()
					cfg.enabled = not cfg.enabled
					tgl.Text = cfg.enabled and "ВКЛ" or "ВЫКЛ"
					tgl.BackgroundColor3 = cfg.enabled and CHIP_COLORS.ready or CHIP_COLORS.off
					refreshWidget()
				end)
				tgl.TextColor3 = Color3.new(1, 1, 1)
				tgl.BackgroundColor3 = cfg.enabled and CHIP_COLORS.ready or CHIP_COLORS.off
			end
		end
		rebuildOrder()
        		Persist.addId("AutoDefence/skills", "data", function()
			local t = {}
			for _, c in ipairs(SKILLS) do t[#t + 1] = { id = c.id, on = c.enabled } end
			return t
		end, function(t)
			local byId, used, new = {}, {}, {}
			for _, c in ipairs(SKILLS) do byId[c.id] = c end
			for _, e in ipairs(t) do
				local c = byId[e.id]
				if c and not used[c] then c.enabled = e.on ~= false; used[c] = true; new[#new + 1] = c end
			end
			for _, c in ipairs(SKILLS) do if not used[c] then new[#new + 1] = c end end
			for i, c in ipairs(new) do SKILLS[i] = c end
			rebuildOrder(); layoutWidget(); refreshWidget()
		end)

		------------------------------------------------------------
		-- UI: УСЛОВИЯ И БЛОКИРОВКИ
		------------------------------------------------------------
		do
			local gCond = foldout("Условия и блокировки")
			UI.Section(gCond, "НЕ ЖАТЬ СКИЛЛЫ, ЕСЛИ У МЕНЯ ЕСТЬ")
			listToggles(gCond, BLOCKING)
			UI.Section(gCond, "У ЦЕЛИ ГОТОВЫЙ СКИЛЛ (УЧИТЫВАЕТСЯ В РЕЖИМАХ 1 И 2)")
			listToggles(gCond, OPP)
		end

		------------------------------------------------------------
		-- UI: ПИНГ, ПРИЗРАК, КЛАВИШИ
		------------------------------------------------------------
		do
			local gPing = foldout("Пинг и задержки")
			slider(gPing, "Множитель пинга", 0, 4, "PingMult", 2)
			slider(gPing, "Поправка к пингу (сек)", -0.2, 0.5, "PingOffset", 3)
			slider(gPing, "Сглаживание пинга (1 = нет)", 0.05, 1, "PingSmooth", 2)
			slider(gPing, "Мин. пинг (сек)", 0, 1, "PingMin", 3)
			slider(gPing, "Макс. пинг (сек)", 0.05, 2, "PingMax", 2)
			slider(gPing, "Задержка кадра (сек)", 0, 0.1, "InputFrame", 3)
			slider(gPing, "Доп. задержка оппонента (сек)", 0, 0.5, "OppUploadExtra", 3)
			slider(gPing, "Макс. RTT для box-скиллов (сек)", 0.05, 1.5, "MaxPingExtra", 2)
			slider(gPing, "Удержание клавиши скилла (сек)", 0.01, 0.3, "KeyHold", 3)
			slider(gPing, "Удержание клавиши Ice / прыжка (сек)", 0.01, 0.3, "IceKeyHold", 3)

			local gGate = foldout("Призрак и Gate")
			toggle(gGate, "Gate: ждать призрака", "Gate", refreshWidget)
			slider(gGate, "Совпадение взгляда (dot)", 0.5, 1, "GateTol", 3)
			slider(gGate, "Макс. ожидание призрака (сек)", 0.05, 1, "GateMax", 2)
			UI.Note(gGate, "Призрак берётся из workspace.lagghost (создаётся другим скриптом). Без призрака Gate не ждёт.")
		end

		------------------------------------------------------------
		-- UI: ОБЩИЕ ПАРАМЕТРЫ BOX / CHASE
		------------------------------------------------------------
		do
			local gBoxG = foldout("Box-скиллы: общее (хитбокс)")
			slider(gBoxG, "Половина размера персонажа (XZ)", 0, 6, "CharHalf", 2)
			slider(gBoxG, "Полувысота box-хитбокса", 0.5, 20, "BoxHalfY", 2)
			slider(gBoxG, "Полувысота персонажа", 0, 8, "CharHalfY", 2)
			slider(gBoxG, "Запас безопасности (студы)", -2, 8, "BoxSafety", 2)
			slider(gBoxG, "Угол поворота (градусы)", 0, 90, "CornerAngle", 0)
			slider(gBoxG, "Держать управление после каста (сек)", 0, 1, "BoxHoldExtra", 2)
			slider(gBoxG, "Доп. радиус поиска цели (студы)", 0, 40, "BoxSearchExtra", 1)
			slider(gBoxG, "Скольжение после остановки (сек)", 0, 0.4, "BoxStopSlide", 3)
			slider(gBoxG, "Задержка движения Spinning Cut (сек)", 0, 0.5, "SpinMoveLag", 3)

			local gChaseG = foldout("Chase-скиллы: общее")
			slider(gChaseG, "Скорость сближения мяча (студ/с)", 0, 60, "ClosingSpeed", 1)
			slider(gChaseG, "Макс. время перехвата (сек)", 0.2, 5, "MaxInterceptT", 2)
		end

		------------------------------------------------------------
		-- UI: ПАРАМЕТРЫ КАЖДОГО СКИЛЛА (радиус, хитбокс, тайминги)
		------------------------------------------------------------
		do
			-- по умолчанию порядок разделов = исходный порядок скиллов
			local order = { STEAL, ICE, TOP, RUNNING, SPINCUT, EINSTAZ, MEGA, KILLER, SPIRAL }
			for _, cfg in ipairs(order) do
				local g = foldout("Скилл: " .. cfg.name)
				cs(g, cfg, "radius", "Радиус применения (студы)", 1, 200, 1)
				cs(g, cfg, "fireDelay", "Мин. интервал между кастами (сек)", 0.1, 10, 2)

				if cfg.kind == "steal" then
					cs(g, cfg, "speed", "Скорость скилла (студ/с)", 5, 150, 1)
					cs(g, cfg, "margin", "Запас по хитбоксу (студы)", 0, 10, 1)
					cs(g, cfg, "faceTime", "Держать поворот после нажатия (сек)", 0, 1, 2)
				elseif cfg.kind == "ice" then
					UI.Section(g, "ХИТБОКС ЛЬДА")
					cs(g, cfg, "length", "Длина (студы)", 5, 80, 1)
					cs(g, cfg, "width", "Ширина (студы)", 1, 40, 1)
					cs(g, cfg, "startOffset", "Начало льда от персонажа", -10, 20, 1)
					cs(g, cfg, "safetyF", "Запас по длине", -2, 8, 2)
					cs(g, cfg, "safetySide", "Запас по ширине", -2, 8, 2)
					UI.Section(g, "ТАЙМИНГИ")
					cs(g, cfg, "castDelay", "Задержка каста (сек)", 0.1, 2, 2)
					cs(g, cfg, "castDelayJump", "Задержка каста с прыжком (сек)", 0.1, 2, 2)
					cs(g, cfg, "reaim", "Окно доворота (сек)", 0, 2, 2)
					cs(g, cfg, "holdExtra", "Держать поворот после каста (сек)", 0, 1, 2)
					cs(g, cfg, "maxPredict", "Макс. упреждение (сек)", 0.2, 3, 2)
					cs(g, cfg, "moveFactor", "Учёт моего движения (0 = стою)", 0, 2, 2)
				elseif cfg.kind == "box" then
					UI.Section(g, "ХИТБОКС")
					cs(g, cfg, "half", "Половина стороны (студы)", 1, 60, 2)
					cs(g, cfg, "uncertainty", "Сжатие по скорости цели", 0, 1, 3)
					if cfg.maxDist ~= nil and cfg.id == "mega" then
						cs(g, cfg, "maxDist", "Макс. дистанция до цели (0 = выкл)", 0, 80, 1)
					end
					UI.Section(g, "ТАЙМИНГИ")
					cs(g, cfg, "castDelay", "Задержка каста (сек)", 0.05, 3, 2)
					if cfg.dash then
						cs(g, cfg, "dashDist", "Дальность рывка (студы)", 5, 150, 1)
						cs(g, cfg, "extend", "Запас дальности рывка (студы)", 0, 30, 1)
						cs(g, cfg, "dashTime", "Длительность рывка (сек)", 0.05, 2, 3)
					else
						cs(g, cfg, "activeTime", "Время действия (сек)", 0, 5, 2)
					end
					if cfg.id == "spincut" then
						cs(g, cfg, "moveSpeed", "Скорость движения (студ/с)", 0, 60, 1)
					end
				elseif cfg.kind == "chase" then
					cs(g, cfg, "duration", "Длительность (сек)", 0.5, 10, 2)
					cs(g, cfg, "minDist", "Мин. дистанция до цели", 0, 60, 1)
					cs(g, cfg, "back", "Отходить, если ближе (студы)", 0, 60, 1)
					cs(g, cfg, "stop", "Идти вперёд, если дальше (студы)", 0, 80, 1)
					cs(g, cfg, "flee", "Отходить при сближении ближе (студы)", 0, 120, 1)
					if cfg.id == "spiral" then
						cs(g, cfg, "speedMult", "Множитель скорости (0 = выкл)", 0, 20, 1)
					end
				end
			end
		end

		------------------------------------------------------------
		-- UI: ВИЗУАЛ
		------------------------------------------------------------
		do
			local gVis = foldout("Визуал (хитбокс)")
			toggle(gVis, "Показывать хитбокс скилла и точку прицела", "ShowHitbox", function(v)
				if not v then
					dbgHide()
				end
			end)
			UI.Note(gVis, "Хитбокс и точка показываются только во время каста.")
		end

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		do
			local gGui = foldout("GUI Auto Defence")
			UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
				S.GuiShown = v
				Widget.Visible = v
			end)
			UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
				WScale.Scale = v
			end)
			xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
				setWidgetPos(v, widgetPos.y)
			end)
			ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
				setWidgetPos(widgetPos.x, v)
			end)
			UI.Button(gGui, "Сбросить позицию GUI", function()
				setWidgetPos(14, 55)
				xSlider.Set(14, true)
				ySlider.Set(55, true)
			end)
			UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")
		end

		refreshWidget()

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local l = listening
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						S[l.field] = nil
					elseif not isReserved(key, l.field) then
						S[l.field] = key
					end
					l.render()
					refreshOffText()
					refreshWidget()
				end
				return
			end

			if gp then
				return
			end
			-- игнорируем виртуальные нажатия самого скрипта
			if injecting[input.KeyCode] then
				return
			end

			-- ручной каст: игрок нажал скилл сам, скрипт берёт управление
			if S.Enabled and S.ManualAssist and not busy then
				local char = player.Character
				if char and not findBlocking(char) then
					for _, cfg in ipairs(SKILLS) do
						if cfg.enabled and (cfg.kind == "box" or cfg.kind == "chase") then
							local k = getReadySkillKey(char, cfg.name)
							if k and input.KeyCode == k then
								cfg.last = os.clock()
								runCast(cfg.kind == "box" and castBox or castChase, cfg, nil)
								return
							end
						end
					end
				end
			end

			if S.Key and input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			elseif S.JumpKey and input.KeyCode == S.JumpKey then
				jumpToggle.Set(not jumpToggle.Get())
			elseif S.ModeKey and input.KeyCode == S.ModeKey then
				S.Mode = S.Mode % #MODES + 1
				modeBtn.Text = "Режим цели: " .. MODES[S.Mode].name
				refreshWidget()
			end
		end))

		-- отдаём наружу
		shared.AutoDefence = {
			Settings = S,
			Skills = SKILLS,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoDefence)
	if not ok then
		warn("[Yokatta] AutoDefence: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO GOAL (W.I.P)
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto Defence Skills
-- (и тоже ПЕРЕД разделом «СТАРТ»). Отдельный скрипт AutoGoal больше не нужен.
-- Режимы: AIM (только наводит камеру) / SEMI (наводит и отпускает M1 по Power)
--         / AUTO (мяч в хитбоксе -> сам зажимает M1, наводит и отпускает).
-- Крученые удары (LEFT / RIGHT) с самообучением, память: AutoGoal_<UserId>.json
-- Сфера-цель по глубине: смещается НАЗАД (в сторону задней стенки ворот),
-- направление и величина настраиваются в панели («Сфера-цель»).
------------------------------------------------------------
do
	local function initAutoGoal()
		local h = Holders.AutoUse
		if not h then
			return
		end
		-- UI.ClearPlaceholder(h) уже вызван блоком Auto Dribble.

		local player = Players.LocalPlayer
		local HttpService = game:GetService("HttpService")
		local okVim, VIM = pcall(function()
			return game:GetService("VirtualInputManager")
		end)
		if not okVim then
			VIM = nil
		end

		-- чистим остатки старой версии
		do
			local o = parent:FindFirstChild("YokattaAutoGoal")
			if o then
				o:Destroy()
			end
			local v = workspace:FindFirstChild("YokattaGoalVis")
			if v then
				v:Destroy()
			end
			pcall(function()
				RunService:UnbindFromRenderStep("YokattaAutoGoal")
			end)
		end

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Mode = 1, -- 1: AIM | 2: SEMI | 3: AUTO
			GoalChoice = 1, -- 1: AUTO (противоположная MatchTeam) | 2: RED | 3: BLUE
			CurveIdx = 1, -- 1: OFF | 2: LEFT | 3: RIGHT

			-- бинды (Esc/Backspace очищают)
			Key = nil, -- вкл/выкл
			ModeKey = nil, -- смена режима
			GoalKey = nil, -- смена цели
			CurveKey = nil, -- смена закрутки
			GoalAddKey = nil, -- +1 гол вручную
			GoalSubKey = nil, -- -1 гол (H занят Auto M1 Tackle)

			-- мяч и условия
			BallName = "Football",
			RequirePossession = false,
			HitboxX = 14,
			HitboxY = 12,
			HitboxZ = 14,

			-- удар
			ShotPower = 100,
			MaxHold = 3,
			ShotCooldown = 1.0,
			AimAfter = 0.15,
			AimCamera = true,

			-- ворота
			GoalYOffset = 5,
			GoalW = 39,
			GoalH = 16,
			GoalDepth = 2,

			-- сфера-цель
			InsetH = 2.5,
			FarInsetH = 3,
			NearSideShift = 9,
			NearDepthShift = 5, -- насколько сфера уходит в глубину при остром угле
			DepthInvert = true, -- true: глубина «назад» (от стрелка, к задней стенке)
			InsetVNear = 2,
			InsetVFar = 5,
			BlockRadius = 10,
			RangeSafety = 0.92,

			-- крутка
			CurveTurn = 45,
			CurveRefDist = 150,
			CurvePower = 1.6,
			CurveLearnGain = 0.5,
			CurveMaxStep = 8,
			CurveTurnMin = 5,
			CurveTurnMax = 90,
			CurveOtherWeight = 0.25,

			-- самообучение
			Learn = true,
			ShotWindow = 6,
			TuneBandwidth = 25,
			TuneLatBandwidth = 0.3,
			PriorWeight = 2,
			MaxCorrection = 8,
			MaxOffCorrection = 8,
			MaxSamples = 300,
			OutlierY = 20,

			-- визуал
			ShowSpheres = true,
			ShowBestOnly = false,
			SphereSize = 2,
			SphereTransp = 0.2,
			ShowHitbox = true,
			HitboxTransp = 0.9,
			ShowGoalBox = true,
			GoalBoxTransp = 0.85,
			ShowPath = true,

			-- GUI
			GuiShown = false,
		}

		local MODES = { "AIM", "SEMI", "AUTO" }
		local MODE_DESC = {
			"AIM: ты заряжаешь M1, скрипт наводит",
			"SEMI: ты зажимаешь M1, скрипт отпускает",
			"AUTO: всё делает скрипт",
		}
		local GOAL_CHOICES = { "AUTO", "RED", "BLUE" }
		local CURVES = {
			{ name = "OFF", cv = 0 },
			{ name = "LEFT", cv = 1 },
			{ name = "RIGHT", cv = -1 },
		}

		local VALUES_FOLDER = "InstanceValue"
		local INFO_FOLDER = "PlayerInfo"
		local SAVE_FILE = "AutoGoal_" .. tostring(player.UserId) .. ".json"
		local LEGACY_FILE = "AutoGoal_tune.json"

		local FIELDS = {
			BIG = {
				RED = Vector3.new(-17524.4, 793.8, 241.9),
				BLUE = Vector3.new(-18516, 793.8, 241.9),
			},
			SMALL = {
				RED = Vector3.new(-20316.6, 1.2, 708.5),
				BLUE = Vector3.new(-20808.0, 1.2, 708.5),
			},
		}
		local ARC = { { 0, 0 }, { 40, 2 }, { 80, 6 }, { 120, 12 }, { 160, 20 } }
		local RANGE = { { 0, 156 }, { 22.5, 167.5 }, { 30, 179 }, { 45, 163.5 }, { 60, 135 } }

		------------------------------------------------------------
		-- УТИЛИТЫ
		------------------------------------------------------------
		local function interp(tbl, x)
			if x <= tbl[1][1] then
				return tbl[1][2]
			end
			for i = 2, #tbl do
				local a, b = tbl[i - 1], tbl[i]
				if x <= b[1] then
					return a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
				end
			end
			return tbl[#tbl][2]
		end

		local function distToSegment(p, a, b)
			local ab = b - a
			local t = math.clamp((p - a):Dot(ab) / math.max(ab:Dot(ab), 1e-6), 0, 1)
			return (p - (a + ab * t)).Magnitude
		end

		local function valuesFolder()
			local c = player.Character
			return (c and c:FindFirstChild(VALUES_FOLDER)) or player:FindFirstChild(VALUES_FOLDER)
		end

		local function flag(parentObj, name)
			local o = parentObj and parentObj:FindFirstChild(name)
			if not o then
				return false
			end
			if o:IsA("BoolValue") then
				return o.Value
			end
			return true
		end

		local function readInfo(name)
			local c = player.Character
			local pi = player:FindFirstChild(INFO_FOLDER) or (c and c:FindFirstChild(INFO_FOLDER))
			local v = pi and pi:FindFirstChild(name)
			if v and v:IsA("ValueBase") then
				return v.Value
			end
			return nil
		end

		local function myColor()
			local mt = player:FindFirstChild("MatchTeam")
			return mt and string.upper(tostring(mt.Value)) or nil
		end

		local function roundTo(x, n)
			local m = 10 ^ (n or 2)
			return math.floor(x * m + 0.5) / m
		end

		------------------------------------------------------------
		-- ВОРОТА
		------------------------------------------------------------
		local GOALS, ALL = {}, {}
		for fname, f in pairs(FIELDS) do
			local g = {}
			for color, pos in pairs(f) do
				g[color] = { field = fname, color = color, base = pos, pos = pos }
			end
			for color, gl in pairs(g) do
				local other = g[color == "RED" and "BLUE" or "RED"]
				local d = other.base - gl.base
				gl.forward = Vector3.new(d.X, 0, d.Z).Unit
				gl.right = gl.forward:Cross(Vector3.yAxis)
				table.insert(ALL, gl)
			end
			GOALS[fname] = g
		end

		local function applyGoalOffset()
			for _, g in ipairs(ALL) do
				g.pos = g.base + Vector3.new(0, S.GoalYOffset, 0)
			end
		end
		applyGoalOffset()

		local function pickGoal(origin)
			local nearest, nd
			for _, g in ipairs(ALL) do
				local d = (g.pos - origin).Magnitude
				if not nd or d < nd then
					nearest, nd = g, d
				end
			end
			local field = GOALS[nearest.field]
			local choice = GOAL_CHOICES[S.GoalChoice]
			if choice ~= "AUTO" then
				return field[choice]
			end
			local mc = myColor()
			if mc == "RED" then
				return field.BLUE
			end
			if mc == "BLUE" then
				return field.RED
			end
			return nearest
		end

		------------------------------------------------------------
		-- САМООБУЧЕНИЕ: данные (отдельный файл на каждого игрока)
		------------------------------------------------------------
		local tune = { version = 4, name = player.Name, samples = {}, goals = 0, shots = 0, curveTurn = {} }

		local function save()
			pcall(function()
				if writefile then
					writefile(SAVE_FILE, HttpService:JSONEncode(tune))
				end
			end)
		end

		local function loadFile(path)
			local ok, d = pcall(function()
				if isfile and isfile(path) then
					return HttpService:JSONDecode(readfile(path))
				end
			end)
			if ok and type(d) == "table" and type(d.samples) == "table" then
				return d
			end
			return nil
		end

		do
			local d = loadFile(SAVE_FILE)
			local migrated = false
			if not d then
				d = loadFile(LEGACY_FILE)
				migrated = d ~= nil
			end
			if d then
				tune.samples, tune.goals, tune.shots = d.samples, d.goals or 0, d.shots or 0
				if type(d.curveTurn) == "table" then
					tune.curveTurn = d.curveTurn
				end
				if migrated then
					save()
				end
			end
		end

		local function kernel(s, dist, lat, absLat)
			local kd = (dist - s.dist) / S.TuneBandwidth
			local sl = s.lat
			local kl = 0
			if sl then
				if absLat then
					kl = (math.abs(sl) - math.abs(lat)) / S.TuneLatBandwidth
				else
					kl = (sl - lat) / S.TuneLatBandwidth
				end
			end
			return math.exp(-(kd * kd + kl * kl)) * (s.w or 1)
		end

		local function arcComp(dist, lat, cv)
			local base = interp(ARC, dist)
			if not S.Learn then
				return base
			end
			local wsum, vsum = S.PriorWeight, base * S.PriorWeight
			for _, s in ipairs(tune.samples) do
				if s.arc then
					local w = kernel(s, dist, lat, true)
					if (s.cv or 0) ~= cv then
						w *= S.CurveOtherWeight
					end
					wsum += w
					vsum += s.arc * w
				end
			end
			return vsum / wsum
		end

		-- боковая поправка только для ПРЯМЫХ ударов
		local function offComp(dist, lat, cv)
			if not S.Learn or cv ~= 0 then
				return 0
			end
			local wsum, vsum = S.PriorWeight, 0
			for _, s in ipairs(tune.samples) do
				if s.off and (s.cv or 0) == 0 then
					local w = kernel(s, dist, lat, false)
					wsum += w
					vsum += s.off * w
				end
			end
			return vsum / wsum
		end

		------------------------------------------------------------
		-- КРУТКА
		------------------------------------------------------------
		local function curveTurn(cv)
			if cv == 0 then
				return 0
			end
			return tune.curveTurn[tostring(cv)] or S.CurveTurn
		end

		local function turnAt(cv, turnDeg, u)
			return cv * math.rad(turnDeg) * (u / S.CurveRefDist) ^ S.CurvePower
		end

		local function curveSolve(cv, turnDeg, d)
			if cv == 0 then
				return 0, d
			end
			local function chord(s)
				local X, Y = 0, 0
				local n = 24
				local ds = s / n
				for i = 1, n do
					local th = turnAt(cv, turnDeg, (i - 0.5) * ds)
					X += math.sin(th) * ds
					Y += math.cos(th) * ds
				end
				return X, Y
			end
			local lo, hi = d, d * 1.8
			for _ = 1, 14 do
				local mid = (lo + hi) / 2
				local X, Y = chord(mid)
				if math.sqrt(X * X + Y * Y) < d then
					lo = mid
				else
					hi = mid
				end
			end
			local s = (lo + hi) / 2
			local X, Y = chord(s)
			return math.atan2(X, Y), s
		end

		------------------------------------------------------------
		-- ВРАГИ
		------------------------------------------------------------
		local function enemyRoots()
			local list = {}
			local myTeam = player:FindFirstChild("MatchTeam")
			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= player and p.Character then
					local root = p.Character:FindFirstChild("HumanoidRootPart")
					if root then
						local mt = p:FindFirstChild("MatchTeam")
						local same = myTeam and mt and tostring(mt.Value) == tostring(myTeam.Value)
						if not same then
							table.insert(list, root)
						end
					end
				end
			end
			return list
		end

		------------------------------------------------------------
		-- ОЦЕНКА УГЛОВ
		------------------------------------------------------------
		local function evaluate(origin, goal, foes, cv)
			local rel0 = origin - goal.pos
			local lateral = rel0:Dot(goal.right)
			local dGoal = Vector3.new(rel0.X, 0, rel0.Z).Magnitude
			local lat = math.clamp(lateral / math.max(dGoal, 1), -1, 1)
			local steep = math.abs(lat)
			local vInset = interp({ { 0, S.InsetVNear }, { 150, S.InsetVFar } }, dGoal)
			local farK = math.clamp(dGoal / 150, 0, 1)
			local turn = curveTurn(cv)

			-- forward смотрит от ворот в поле. DepthInvert = true -> сфера уходит НАЗАД
			-- (от стрелка, к задней стенке ворот), false -> старое поведение (вперёд).
			local depthSign = S.DepthInvert and 1 or -1

			local keeper, kd = nil, 30
			for _, r in ipairs(foes) do
				local d = r.Position - goal.pos
				d = Vector3.new(d.X, 0, d.Z).Magnitude
				if d < kd then
					keeper, kd = r, d
				end
			end

			local halfW = S.GoalW / 2
			local result = {}
			for _, side in ipairs({ -1, 1 }) do
				local near = lateral * side > 0
				local inner = S.InsetH + farK * S.FarInsetH
				local depth = 0
				if near then
					inner += steep * S.NearSideShift
					depth = steep * S.NearDepthShift
				end

				local y = S.GoalH / 2 - vInset
				local lp0 = side * (halfW - inner)
				local pt0 = goal.pos + goal.right * lp0 + Vector3.yAxis * y + goal.forward * depth * depthSign
				local dist0 = (pt0 - origin).Magnitude

				local off = offComp(dist0, lat, cv)
				local lim = halfW - 1
				local lp = math.clamp(lp0 + off, -lim, lim)
				off = lp - lp0

				local pt = goal.pos + goal.right * lp + Vector3.yAxis * y + goal.forward * depth * depthSign
				local v = pt - origin
				local dist = v.Magnitude
				local flatLen = Vector3.new(v.X, 0, v.Z).Magnitude
				local flat = Vector3.new(v.X, 0, v.Z).Unit

				local phi, sArc = curveSolve(cv, turn, flatLen)
				local right = flat:Cross(Vector3.yAxis)
				local left = -right
				local flatAim = flat * math.cos(phi) + right * math.sin(phi)

				local arc = arcComp(dist, lat, cv)
				local pitch = math.deg(math.asin(math.clamp(v.Y / dist, -1, 1))) + arc
				local dir = flatAim * math.cos(math.rad(pitch)) + Vector3.yAxis * math.sin(math.rad(pitch))
				local reach = interp(RANGE, math.clamp(pitch, 0, 60)) * S.RangeSafety
				local pathDist = dist * (sArc / math.max(flatLen, 1))

				local so = (origin - goal.pos):Dot(goal.forward)
				local sp = (pt - goal.pos):Dot(goal.forward)
				local planePt = pt
				if so > 0 and sp < so then
					local t = so / (so - sp)
					planePt = origin + (pt - origin) * t
				end

				local score = -math.huge
				if pathDist <= reach then
					score = 100 - dist * 0.2
					for _, r in ipairs(foes) do
						if distToSegment(r.Position, origin, pt) < S.BlockRadius then
							score -= 40
						end
					end
					if keeper then
						score += math.min((keeper.Position - pt).Magnitude, 30)
					end
					score -= math.deg(math.acos(math.clamp(math.abs(flat:Dot(goal.forward)), 0, 1))) * 0.3
					score -= math.abs(math.deg(phi)) * 0.15
				end
				table.insert(result, {
					pt = pt, planePt = planePt, dir = dir, dist = dist, arc = arc,
					off = off, lat = lat, score = score, goal = goal, near = near,
					cv = cv, turn = turn, phi = phi, sArc = sArc, flatAim = flatAim, left = left,
				})
			end
			table.sort(result, function(a, b)
				return a.score > b.score
			end)
			return result
		end

		------------------------------------------------------------
		-- ВИЗУАЛ
		------------------------------------------------------------
		local visFolder = Instance.new("Folder")
		visFolder.Name = "YokattaGoalVis"
		visFolder.Parent = workspace

		local function makePart(shape, size)
			local p = Instance.new("Part")
			p.Shape = shape
			p.Size = size
			p.Anchored, p.CanCollide, p.CanTouch, p.CanQuery, p.CastShadow = true, false, false, false, false
			p.Material = Enum.Material.Neon
			p.Transparency = 1
			p.Parent = visFolder
			return p
		end

		local spheres = {
			makePart(Enum.PartType.Ball, Vector3.one * 2),
			makePart(Enum.PartType.Ball, Vector3.one * 2),
		}
		local hitBox = makePart(Enum.PartType.Block, Vector3.new(S.HitboxX, S.HitboxY, S.HitboxZ))
		hitBox.Color = Color3.fromRGB(0, 170, 255)
		local goalBox = makePart(Enum.PartType.Block, Vector3.new(S.GoalW, S.GoalH, S.GoalDepth))
		goalBox.Color = Color3.fromRGB(255, 220, 60)

		local PATH_DOTS = 14
		local pathDots = {}
		for i = 1, PATH_DOTS do
			local p = makePart(Enum.PartType.Ball, Vector3.one * 1.2)
			p.Color = Color3.fromRGB(255, 255, 255)
			pathDots[i] = p
		end

		local function hideVisuals()
			for _, s in ipairs(spheres) do
				s.Transparency = 1
			end
			for _, d in ipairs(pathDots) do
				d.Transparency = 1
			end
			hitBox.Transparency = 1
			goalBox.Transparency = 1
		end

		local function showPath(origin, aim)
			local n = PATH_DOTS
			local ds = aim.sArc / n
			local pos = origin
			local heading = aim.flatAim
			local left = Vector3.yAxis:Cross(heading)
			for i = 1, n do
				local th = turnAt(aim.cv, aim.turn, (i - 0.5) * ds)
				local step = (heading * math.cos(th) + left * math.sin(th)) * ds
				pos += Vector3.new(step.X, 0, step.Z)
				local k = i / n
				pathDots[i].Position = Vector3.new(pos.X, origin.Y + (aim.pt.Y - origin.Y) * k, pos.Z)
				pathDots[i].Transparency = 0.3
			end
		end

		------------------------------------------------------------
		-- GUI-ВИДЖЕТ
		------------------------------------------------------------
		local GGui = create("ScreenGui", {
			Name = "YokattaAutoGoal",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = 991,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		GGui.Parent = parent

		local widgetPos = { x = 86, y = 40 } -- проценты экрана
		local WStroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		local WScale = create("UIScale", { Scale = 1 })

		local Widget = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100),
			Size = UDim2.fromOffset(300, 128),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
			Visible = S.GuiShown,
		}, { corner(UDim.new(0, 12)), WStroke })
		WScale.Parent = Widget
		Widget.Parent = GGui

		local Dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = C.Off,
			BorderSizePixel = 0,
		}, { round() })
		Dot.Parent = Widget

		local StatusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = "Auto Goal: ВЫКЛ",
		})
		StatusLabel.Parent = Widget

		local infoLabels, infoCache = {}, {}
		for i = 1, 4 do
			local l = create("TextLabel", {
				Position = UDim2.fromOffset(12, 32 + (i - 1) * 20),
				Size = UDim2.new(1, -24, 0, 16),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = C.TextMid,
				Text = "—",
			})
			l.Parent = Widget
			infoLabels[i] = l
			infoCache[i] = ""
		end

		local STATUS_COLORS = {
			off = C.Off,
			on = Color3.fromRGB(0, 200, 100),
			danger = Color3.fromRGB(230, 40, 150),
			idle = Color3.fromRGB(90, 160, 255),
			warn = Color3.fromRGB(255, 170, 0),
		}

		local currentStatus, lastStatusText = nil, ""
		local function setStatus(name, text)
			if currentStatus == name and lastStatusText == text then
				return
			end
			currentStatus, lastStatusText = name, text
			StatusLabel.Text = text
			Dot.BackgroundColor3 = STATUS_COLORS[name]
			WStroke.Color = STATUS_COLORS[name]
		end

		local function setInfo(i, text)
			if infoCache[i] == text then
				return
			end
			infoCache[i] = text
			infoLabels[i].Text = text
		end

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local xSlider, ySlider
		local function setWidgetPos(x, y)
			widgetPos.x = math.clamp(x, 0, 100)
			widgetPos.y = math.clamp(y, 0, 100)
			Widget.Position = UDim2.fromScale(widgetPos.x / 100, widgetPos.y / 100)
		end

		-- перетаскивание виджета мышью (панель открыта и курсор свободен)
		do
			local dragging, startMouse, startPct
			Widget.InputBegan:Connect(function(input)
				if
					input.UserInputType == Enum.UserInputType.MouseButton1
					or input.UserInputType == Enum.UserInputType.Touch
				then
					dragging = true
					startMouse = Vector2.new(input.Position.X, input.Position.Y)
					startPct = { x = widgetPos.x, y = widgetPos.y }
					input.Changed:Connect(function()
						if input.UserInputState == Enum.UserInputState.End then
							dragging = false
						end
					end)
				end
			end)
			Life.track(UIS.InputChanged:Connect(function(input)
				if
					dragging
					and (
						input.UserInputType == Enum.UserInputType.MouseMovement
						or input.UserInputType == Enum.UserInputType.Touch
					)
				then
					local cam = workspace.CurrentCamera
					if not cam then
						return
					end
					local vp = cam.ViewportSize
					local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
					setWidgetPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
					if xSlider then
						xSlider.Set(widgetPos.x, true)
					end
					if ySlider then
						ySlider.Set(widgetPos.y, true)
					end
				end
			end))
		end

		------------------------------------------------------------
		-- УДАРЫ: слежение за мячом и обучение
		------------------------------------------------------------
		local shot = nil

		local function startShot(aim, root)
			local ball, bd = nil, 30
			for _, p in ipairs(workspace:GetPartBoundsInRadius(root.Position, 30)) do
				if p.Name == S.BallName then
					local d = (p.Position - root.Position).Magnitude
					if d < bd then
						ball, bd = p, d
					end
				end
			end
			if not ball then
				return
			end
			tune.shots += 1
			shot = {
				t = os.clock(), goal = aim.goal, pt = aim.pt, planePt = aim.planePt,
				dist = aim.dist, arc = aim.arc, off = aim.off, lat = aim.lat,
				cv = aim.cv, turn = aim.turn, phi = aim.phi, left = aim.left,
				ball = ball, resolved = false,
			}
		end

		local function resolveShot(isGoal, errY, errLat, errLeft)
			if not shot or shot.resolved then
				return
			end
			shot.resolved = true
			if isGoal then
				tune.goals += 1
			end

			if S.Learn then
				local arc, off = shot.arc, shot.off
				local cv = shot.cv or 0
				local valid = true
				if errY then
					if math.abs(errY) > S.OutlierY or (errLat and math.abs(errLat) > S.GoalW) then
						valid = false
					else
						local corr = math.deg(math.atan(errY / math.max(shot.dist, 10)))
						arc -= math.clamp(corr, -S.MaxCorrection, S.MaxCorrection)

						if cv == 0 then
							if errLat then
								off -= math.clamp(errLat, -S.MaxOffCorrection, S.MaxOffCorrection)
							end
						elseif errLeft then
							local e = math.deg(math.atan(errLeft / math.max(shot.dist, 10)))
							local phiDeg = math.abs(math.deg(shot.phi))
							if shot.turn > 0 and phiDeg > 0.5 then
								local k = phiDeg / shot.turn
								local dT = cv * e / k * S.CurveLearnGain
								dT = math.clamp(dT, -S.CurveMaxStep, S.CurveMaxStep)
								local nt = math.clamp(shot.turn + dT, S.CurveTurnMin, S.CurveTurnMax)
								tune.curveTurn[tostring(cv)] = roundTo(nt, 2)
							end
						end
					end
				end
				if valid then
					table.insert(tune.samples, {
						dist = roundTo(shot.dist, 1), lat = roundTo(shot.lat, 3),
						arc = roundTo(arc, 2), off = (cv == 0) and roundTo(off, 2) or nil,
						cv = cv, w = isGoal and 2 or 1,
					})
					while #tune.samples > S.MaxSamples do
						table.remove(tune.samples, 1)
					end
				end
			end
			save()
		end

		local function updateShot(now)
			if not shot or shot.resolved then
				return
			end
			if now - shot.t > S.ShotWindow or not shot.ball.Parent then
				shot.resolved = true
				return
			end
			local g = shot.goal
			local pos = shot.ball.Position
			local s = (pos - g.pos):Dot(g.forward)
			if shot.prevS and shot.prevS > 0 and s <= 0 then
				local t = shot.prevS / math.max(shot.prevS - s, 1e-6)
				local cross = shot.prevPos:Lerp(pos, t)
				local rel = cross - g.pos
				local inGoal = math.abs(rel:Dot(g.right)) <= S.GoalW / 2 and math.abs(rel.Y) <= S.GoalH / 2
				local errY = cross.Y - shot.planePt.Y
				local errLat = (cross - shot.planePt):Dot(g.right)
				local errLeft = shot.left and (cross - shot.planePt):Dot(shot.left) or errLat
				resolveShot(inGoal, errY, errLat, errLeft)
			end
			shot.prevS = s
			shot.prevPos = pos
		end

		------------------------------------------------------------
		-- ВВОД
		------------------------------------------------------------
		local holding = false
		local released = false
		local holdStart, lastShot = 0, -10
		local aimUntil, aimDir = 0, nil
		local wasCharging, lastAim, lastAimT = false, nil, 0

		local function mouseButton(down)
			if not VIM then
				return
			end
			local pos = UIS:GetMouseLocation()
			VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, down, game, 0)
		end

		local function releaseHold()
			if holding then
				holding = false
				mouseButton(false)
			end
		end

		local function ballInBox(cf)
			for _, part in ipairs(workspace:GetPartBoundsInBox(cf, Vector3.new(S.HitboxX, S.HitboxY, S.HitboxZ))) do
				if part.Name == S.BallName then
					return true
				end
			end
			return false
		end

		------------------------------------------------------------
		-- ВКЛ / ВЫКЛ
		------------------------------------------------------------
		local lastInfoRefresh = 0
		local function refreshOffText()
			if not S.Enabled then
				setStatus("off", "Auto Goal: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				setStatus("on", "Auto Goal: ВКЛ")
			else
				releaseHold()
				released = false
				aimDir = nil
				lastAim = nil
				hideVisuals()
				refreshOffText()
				for i = 1, 4 do
					setInfo(i, i == 1 and "—" or "")
				end
			end
		end
		refreshOffText()

		------------------------------------------------------------
		-- ОСНОВНОЙ ЦИКЛ
		------------------------------------------------------------
		Life.bindRS("YokattaAutoGoal", Enum.RenderPriority.Camera.Value + 1, function()
			local now = os.clock()
			updateShot(now)

			if not S.Enabled then
				return
			end

			local mode = MODES[S.Mode]
			local curve = CURVES[S.CurveIdx]
			local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")

			for _, s in ipairs(spheres) do
				s.Transparency = 1
			end
			for _, d in ipairs(pathDots) do
				d.Transparency = 1
			end
			hitBox.Transparency = 1
			goalBox.Transparency = 1

			if not root then
				releaseHold()
				setStatus("idle", "Нет персонажа")
				return
			end

			local origin = root.Position
			local goal = pickGoal(origin)
			local list = evaluate(origin, goal, enemyRoots(), curve.cv)
			local best = list[1]
			local ok = best.score > -math.huge

			if S.ShowSpheres then
				for i, c in ipairs(list) do
					if c.score > -math.huge and (not S.ShowBestOnly or i == 1) then
						spheres[i].Size = Vector3.one * S.SphereSize
						spheres[i].Position = c.pt
						spheres[i].Color = (i == 1) and Color3.fromRGB(0, 255, 100) or Color3.fromRGB(255, 70, 70)
						spheres[i].Transparency = S.SphereTransp
					end
				end
			end
			if S.ShowHitbox then
				hitBox.Size = Vector3.new(S.HitboxX, S.HitboxY, S.HitboxZ)
				hitBox.CFrame = root.CFrame
				hitBox.Transparency = S.HitboxTransp
			end
			if S.ShowGoalBox then
				goalBox.Size = Vector3.new(S.GoalW, S.GoalH, S.GoalDepth)
				goalBox.CFrame = CFrame.fromMatrix(goal.pos, goal.right, Vector3.yAxis)
				goalBox.Transparency = S.GoalBoxTransp
			end
			if S.ShowPath and ok and curve.cv ~= 0 then
				showPath(origin, best)
			end

			local charging = flag(valuesFolder(), "ChargingKick")
			local power = tonumber(readInfo("Power")) or 0

			if ok and (charging or holding) then
				aimDir = best.dir
				aimUntil = now + S.AimAfter
				lastAim, lastAimT = best, now
			end

			if wasCharging and not charging and lastAim and now - lastAimT < 0.5 then
				startShot(lastAim, root)
				lastAim = nil
			end
			wasCharging = charging

			if mode == "SEMI" then
				if charging and ok and power >= S.ShotPower and not released then
					released = true
					mouseButton(false)
					lastShot = now
				end
				if not charging then
					released = false
				end
			elseif mode == "AUTO" then
				if holding then
					if power >= S.ShotPower or now - holdStart > S.MaxHold or not ok then
						holding = false
						mouseButton(false)
						lastShot = now
					end
				elseif
					ok
					and not charging
					and now - lastShot > S.ShotCooldown
					and ballInBox(root.CFrame)
					and (not S.RequirePossession or flag(valuesFolder(), "Possession"))
				then
					holding = true
					holdStart = now
					mouseButton(true)
				end
			else
				releaseHold()
			end

			if S.AimCamera and aimDir and now < aimUntil then
				local cam = workspace.CurrentCamera
				local p = cam.CFrame.Position
				cam.CFrame = CFrame.lookAt(p, p + aimDir)
			end

			-- статус и инфо
			if not VIM and mode ~= "AIM" then
				setStatus("warn", "Нет VirtualInputManager")
			elseif holding or charging then
				setStatus("danger", ok and "Удар: цель наведена" or "Удар: цель вне досягаемости")
			elseif not ok then
				setStatus("idle", "Цель вне досягаемости")
			else
				setStatus("on", "Auto Goal: " .. mode)
			end

			if now - lastInfoRefresh >= 0.1 then
				lastInfoRefresh = now
				setInfo(1, string.format("%s | цель: %s | крутка: %s", mode, GOAL_CHOICES[S.GoalChoice], curve.name))
				setInfo(2, string.format("Ворота: %s (%s) | Power %d", goal.color, goal.field, math.floor(power)))
				setInfo(
					3,
					ok
						and string.format(
							"Дист %.0f | Arc %.1f | Off %.1f%s",
							best.dist,
							best.arc,
							best.off,
							curve.cv ~= 0 and string.format(" | Yaw %.1f", math.deg(best.phi)) or ""
						)
						or "Дист: —"
				)
				setInfo(4, string.format("Голы %d / удары %d | выборка %d", tune.goals, tune.shots, #tune.samples))
			end
		end)

		Life.track(Players.PlayerRemoving:Connect(function(p)
			if p == player then
				save()
			end
		end))

		------------------------------------------------------------
		-- UI-ХЕЛПЕРЫ
		------------------------------------------------------------
		local function slider(holder, text, min, max, key, decimals, after)
			return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function toggle(holder, text, key, after)
			return UI.Toggle(holder, text, S[key], function(v)
				S[key] = v
				if after then
					after(v)
				end
			end)
		end

		local function foldout(title)
			local btn, g
			btn = UI.Button(h, "▸ " .. title, function()
				g.Visible = not g.Visible
				btn.Text = (g.Visible and "▾ " or "▸ ") .. title
			end)
			g = UI.Group(h)
			g.Visible = false
			return g
		end

		-- бинды: клик -> нажми клавишу; Esc/Backspace очищают
		local listening = nil -- { field, render }
		local OWN_FIELDS = { "Key", "ModeKey", "GoalKey", "CurveKey", "GoalAddKey", "GoalSubKey" }

		local function isReserved(key, field)
			if key == CONFIG.ToggleKey or key == CONFIG.CursorKey or key == Enum.KeyCode.Space then
				return true
			end
			for _, name in ipairs({
				"AutoDribble", "AutoTackle", "AutoSlide", "AutoShot", "AutoEsBht", "AutoDefence",
			}) do
				local st = shared[name] and shared[name].Settings
				if st then
					for _, f in ipairs({ "Key", "LoftKey", "TackleKey", "JumpKey", "ModeKey" }) do
						if st[f] == key then
							return true
						end
					end
				end
			end
			for _, f in ipairs(OWN_FIELDS) do
				if f ~= field and S[f] == key then
					return true
				end
			end
			return false
		end

		local function bindRow(labelText, field)
			local g = UI.Group(h)
			local row = create("Frame", {
				LayoutOrder = 1,
				Size = UDim2.new(1, 0, 0, 40),
				BackgroundColor3 = C.Card,
				BorderSizePixel = 0,
			}, {
				corner(UDim.new(0, 10)),
				create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
			})
			row.Parent = g

			create("TextLabel", {
				Position = UDim2.fromOffset(14, 0),
				Size = UDim2.new(1, -140, 1, 0),
				BackgroundTransparency = 1,
				Text = labelText,
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamMedium,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}).Parent = row

			local btn = create("TextButton", {
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -10, 0.5, 0),
				Size = UDim2.fromOffset(110, 28),
				BackgroundColor3 = C.Sidebar,
				Text = "",
				TextColor3 = C.TextDark,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				AutoButtonColor = false,
			}, { corner(UDim.new(0, 8)) })
			btn.Parent = row

			local function render()
				btn.Text = S[field] and S[field].Name or "—"
			end
			render()
			Persist.addId("bind/AutoGoal/" .. field, "bind", function() return S[field] end,
				function(k) S[field] = k; render(); refreshOffText() end)

			btn.MouseButton1Click:Connect(function()
				if listening then
					listening.render()
				end
				listening = { field = field, render = render }
				btn.Text = "Нажми клавишу…"
			end)
			return render
		end

		------------------------------------------------------------
		-- UI: ГЛАВНОЕ
		------------------------------------------------------------
		UI.Section(h, "AUTO GOAL (W.I.P)")
		local mainToggle = UI.Toggle(h, "Auto Goal", false, setEnabled)
		bindRow("Бинд вкл/выкл", "Key")

		local modeBtn, goalBtn, curveBtn
		modeBtn = UI.Button(h, "Режим: " .. MODE_DESC[S.Mode], function()
			S.Mode = S.Mode % #MODES + 1
			modeBtn.Text = "Режим: " .. MODE_DESC[S.Mode]
			if MODES[S.Mode] ~= "AUTO" then
				releaseHold()
			end
		end)
		bindRow("Бинд смены режима", "ModeKey")

		goalBtn = UI.Button(h, "Цель: " .. GOAL_CHOICES[S.GoalChoice], function()
			S.GoalChoice = S.GoalChoice % #GOAL_CHOICES + 1
			goalBtn.Text = "Цель: " .. GOAL_CHOICES[S.GoalChoice]
		end)
		bindRow("Бинд смены цели", "GoalKey")

		curveBtn = UI.Button(h, "Закрутка: " .. CURVES[S.CurveIdx].name, function()
			S.CurveIdx = S.CurveIdx % #CURVES + 1
			curveBtn.Text = "Закрутка: " .. CURVES[S.CurveIdx].name
		end)
		bindRow("Бинд смены закрутки", "CurveKey")

		bindRow("Бинд +1 гол", "GoalAddKey")
		bindRow("Бинд -1 гол", "GoalSubKey")

		UI.Note(
			h,
			"AIM — ты сам заряжаешь и отпускаешь M1, скрипт только наводит камеру. SEMI — ты зажимаешь M1, скрипт отпускает при нужной силе (Power). AUTO — мяч в хитбоксе -> скрипт сам зажимает M1, наводит и отпускает. Цель AUTO = ворота, противоположные твоей MatchTeam. Закрутку ставь так же, как бьёшь в игре. Бинды: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить). Режим, цель и закрутку можно менять и кнопками выше."
		)

		------------------------------------------------------------
		-- UI: УДАР
		------------------------------------------------------------
		local gShot = foldout("Удар")
		slider(gShot, "Сила для отпускания (Power)", 1, 100, "ShotPower", 0)
		slider(gShot, "Макс. удержание M1 (сек)", 0.5, 6, "MaxHold", 2)
		slider(gShot, "Кулдаун между ударами (сек)", 0.1, 3, "ShotCooldown", 2)
		slider(gShot, "Держать наводку после заряда (сек)", 0, 0.6, "AimAfter", 3)
		toggle(gShot, "Наводить камеру", "AimCamera")
		toggle(gShot, "AUTO только с Possession", "RequirePossession")
		UI.Section(gShot, "ХИТБОКС МЯЧА (ТРИГГЕР ДЛЯ AUTO)")
		slider(gShot, "Размер X", 1, 60, "HitboxX", 1)
		slider(gShot, "Размер Y", 1, 60, "HitboxY", 1)
		slider(gShot, "Размер Z", 1, 60, "HitboxZ", 1)

		------------------------------------------------------------
		-- UI: ВОРОТА
		------------------------------------------------------------
		local gGoal = foldout("Ворота")
		slider(gGoal, "Высота центра над землёй (студы)", -10, 30, "GoalYOffset", 1, applyGoalOffset)
		slider(gGoal, "Ширина ворот", 10, 100, "GoalW", 1)
		slider(gGoal, "Высота ворот", 4, 60, "GoalH", 1)
		slider(gGoal, "Толщина зоны (визуал)", 0.5, 20, "GoalDepth", 1)

		------------------------------------------------------------
		-- UI: СФЕРА-ЦЕЛЬ
		------------------------------------------------------------
		local gAim = foldout("Сфера-цель")
		toggle(gAim, "Глубина НАЗАД (от стрелка, в сторону задней стенки)", "DepthInvert")
		slider(gAim, "Сдвиг по глубине при остром угле", -30, 30, "NearDepthShift", 1)
		slider(gAim, "Отступ от штанги (близкий)", 0, 15, "InsetH", 2)
		slider(gAim, "Доп. отступ на дальней дистанции", 0, 15, "FarInsetH", 2)
		slider(gAim, "Сдвиг у ближней штанги при угле", 0, 25, "NearSideShift", 1)
		slider(gAim, "Отступ от перекладины (близко)", 0, 8, "InsetVNear", 2)
		slider(gAim, "Отступ от перекладины (далеко)", 0, 8, "InsetVFar", 2)
		slider(gAim, "Радиус блока врагами (студы)", 0, 30, "BlockRadius", 1)
		slider(gAim, "Запас дальности (множитель)", 0.5, 1.2, "RangeSafety", 2)
		UI.Note(
			gAim,
			"Если сфера смещается не в ту сторону по глубине — переключи «Глубина НАЗАД» или поставь отрицательный сдвиг. 0 = сфера строго на линии ворот."
		)

		------------------------------------------------------------
		-- UI: КРУТКА
		------------------------------------------------------------
		local gCurve = foldout("Крутка")
		slider(gCurve, "Поворот мяча на опорной дистанции (град)", 5, 90, "CurveTurn", 1)
		slider(gCurve, "Опорная дистанция (студы)", 30, 400, "CurveRefDist", 0)
		slider(gCurve, "Степень (1 = ровная дуга, >1 = в конце круче)", 1, 4, "CurvePower", 2)
		slider(gCurve, "Мин. поворот (град)", 1, 45, "CurveTurnMin", 1)
		slider(gCurve, "Макс. поворот (град)", 10, 150, "CurveTurnMax", 1)
		slider(gCurve, "Сила обучения крутки", 0, 1, "CurveLearnGain", 2)
		slider(gCurve, "Макс. шаг обучения (град)", 0.5, 20, "CurveMaxStep", 1)
		slider(gCurve, "Вес ударов с другой круткой", 0, 1, "CurveOtherWeight", 2)

		------------------------------------------------------------
		-- UI: САМООБУЧЕНИЕ
		------------------------------------------------------------
		local gLearn = foldout("Самообучение")
		toggle(gLearn, "Обучаться по результатам ударов", "Learn")
		slider(gLearn, "Окно слежения за ударом (сек)", 1, 15, "ShotWindow", 1)
		slider(gLearn, "Ширина по дистанции", 5, 100, "TuneBandwidth", 1)
		slider(gLearn, "Ширина по углу", 0.05, 1, "TuneLatBandwidth", 2)
		slider(gLearn, "Вес базовой таблицы", 0.1, 10, "PriorWeight", 2)
		slider(gLearn, "Макс. поправка высоты (град)", 1, 20, "MaxCorrection", 1)
		slider(gLearn, "Макс. боковая поправка (студы)", 1, 20, "MaxOffCorrection", 1)
		slider(gLearn, "Макс. записей", 20, 1000, "MaxSamples", 0)
		slider(gLearn, "Порог выбросов по высоте", 5, 60, "OutlierY", 0)

		local resetAt = -10
		local resetBtn
		resetBtn = UI.Button(gLearn, "Стереть обучение (нажми дважды)", function()
			local now = os.clock()
			if now - resetAt < 2 then
				tune.samples, tune.goals, tune.shots, tune.curveTurn = {}, 0, 0, {}
				save()
				resetAt = -10
				resetBtn.Text = "Стереть обучение (нажми дважды)"
			else
				resetAt = now
				resetBtn.Text = "Точно? Нажми ещё раз"
				task.delay(2, function()
					if resetAt == now then
						resetBtn.Text = "Стереть обучение (нажми дважды)"
					end
				end)
			end
		end)
		UI.Button(gLearn, "Сохранить обучение сейчас", save)

		------------------------------------------------------------
		-- UI: ВИЗУАЛ
		------------------------------------------------------------
		local gVis = foldout("Визуал (сферы и хитбоксы)")
		toggle(gVis, "Сферы-цели", "ShowSpheres")
		toggle(gVis, "Только лучшая сфера", "ShowBestOnly")
		slider(gVis, "Размер сфер", 0.5, 8, "SphereSize", 1)
		slider(gVis, "Прозрачность сфер", 0, 1, "SphereTransp", 2)
		toggle(gVis, "Хитбокс мяча (куб вокруг меня)", "ShowHitbox")
		slider(gVis, "Прозрачность хитбокса", 0, 1, "HitboxTransp", 2)
		toggle(gVis, "Куб ворот", "ShowGoalBox")
		slider(gVis, "Прозрачность куба ворот", 0, 1, "GoalBoxTransp", 2)
		toggle(gVis, "Путь мяча при крутке (белые точки)", "ShowPath")

		------------------------------------------------------------
		-- UI: GUI
		------------------------------------------------------------
		local gGui = foldout("GUI Auto Goal")
		UI.Toggle(gGui, "Показывать GUI", S.GuiShown, function(v)
			S.GuiShown = v
			Widget.Visible = v
		end)
		UI.Slider(gGui, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			WScale.Scale = v
		end)
		xSlider = UI.Slider(gGui, "Позиция X (%)", 0, 100, widgetPos.x, 1, function(v)
			setWidgetPos(v, widgetPos.y)
		end)
		ySlider = UI.Slider(gGui, "Позиция Y (%)", 0, 100, widgetPos.y, 1, function(v)
			setWidgetPos(widgetPos.x, v)
		end)
		UI.Button(gGui, "Сбросить позицию GUI", function()
			setWidgetPos(86, 40)
			xSlider.Set(86, true)
			ySlider.Set(40, true)
		end)
		UI.Note(gGui, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if listening then
				if input.UserInputType == Enum.UserInputType.Keyboard then
					local l = listening
					listening = nil
					local key = input.KeyCode
					if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
						S[l.field] = nil
					elseif not isReserved(key, l.field) then
						S[l.field] = key
					end
					l.render()
					refreshOffText()
				end
				return
			end

			if gp then
				return
			end
			local k = input.KeyCode
			if S.Key and k == S.Key then
				mainToggle.Set(not mainToggle.Get())
			elseif S.ModeKey and k == S.ModeKey then
				S.Mode = S.Mode % #MODES + 1
				modeBtn.Text = "Режим: " .. MODE_DESC[S.Mode]
				if MODES[S.Mode] ~= "AUTO" then
					releaseHold()
				end
			elseif S.GoalKey and k == S.GoalKey then
				S.GoalChoice = S.GoalChoice % #GOAL_CHOICES + 1
				goalBtn.Text = "Цель: " .. GOAL_CHOICES[S.GoalChoice]
			elseif S.CurveKey and k == S.CurveKey then
				S.CurveIdx = S.CurveIdx % #CURVES + 1
				curveBtn.Text = "Закрутка: " .. CURVES[S.CurveIdx].name
			elseif S.GoalAddKey and k == S.GoalAddKey then
				if shot and not shot.resolved then
					resolveShot(true, nil, nil, nil)
				else
					tune.goals += 1
					save()
				end
			elseif S.GoalSubKey and k == S.GoalSubKey then
				tune.goals = math.max(0, tune.goals - 1)
				save()
			end
		end))

		-- отдаём наружу
		shared.AutoGoal = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoGoal)
	if not ok then
		warn("[Yokatta] AutoGoal: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: MACRO KIT (общие функции для 3 блоков ниже)
-- Вставь этот блок в Yokatta сразу ПОСЛЕ блока Auto Goal
-- (и ПЕРЕД разделом «СТАРТ»). Дальше вставь блоки Auto Call Pass,
-- Flick Macros и Head-Tap Macros в этом же порядке.
------------------------------------------------------------
do
	local Kit = {}
	shared.YokattaMacroKit = Kit

	local StatsService = game:GetService("Stats")
	local okVim, VIM = pcall(function()
		return game:GetService("VirtualInputManager")
	end)
	if not okVim then
		VIM = nil
	end
	Kit.VIM = VIM
	Kit.listening = nil
	Kit.swallowed = nil

	------------------------------------------------------------
	-- ПИНГ
	------------------------------------------------------------
	local function readPing()
		local ok, ms = pcall(function()
			return Life.dataPing()
		end)
		if ok and ms and ms > 0 then
			return ms / 1000
		end
		return nil
	end

	local ping = readPing() or 0.05
	Life.track(RunService.Heartbeat:Connect(function(dt)
		local p = readPing()
		if p then
			ping = ping + (math.clamp(p, 0, 1) - ping) * math.clamp(dt * 5, 0, 1)
		end
	end))

	function Kit.ping()
		return ping
	end

	-- rtt по настройкам конкретного блока (S.PingMult, S.PingOffset)
	function Kit.rtt(S)
		return math.max(0, ping * S.PingMult + S.PingOffset)
	end

	------------------------------------------------------------
	-- ПОМОЩНИКИ
	------------------------------------------------------------
	function Kit.flat(v)
		return Vector3.new(v.X, 0, v.Z)
	end

	function Kit.hasAny(iv, list)
		if not iv then
			return nil
		end
		for _, e in ipairs(list) do
			if e.enabled and iv:FindFirstChild(e.name) then
				return e.name
			end
		end
		return nil
	end

	function Kit.isOpponent(plr)
		local me = Players.LocalPlayer
		if plr == me then
			return false
		end
		local mine = me:FindFirstChild("MatchTeam")
		local theirs = plr:FindFirstChild("MatchTeam")
		if not mine or not theirs then
			return true
		end
		return mine.Value ~= theirs.Value
	end

	local LG
	function Kit.getLG()
		if LG and LG.Parent then
			return LG
		end
		local m = workspace:FindFirstChild("lagghost")
		LG = m and m:FindFirstChild("HumanoidRootPart") or nil
		return LG
	end

	function Kit.getFootball()
		local e = Life.nearestBall()
		return e and e.part
	end

	function Kit.tapKey(key, hold)
		if not VIM then
			return
		end
		VIM:SendKeyEvent(true, key, false, game)
		task.wait(hold or 0.03)
		VIM:SendKeyEvent(false, key, false, game)
	end

	function Kit.curveEmpty(v)
		if v == nil then
			return true
		end
		local s = string.lower(tostring(v))
		return s:match("^%s*$") ~= nil or s == "none" or s == "nil" or s == "null"
	end

	------------------------------------------------------------
	-- ЗАНЯТЫЕ КЛАВИШИ
	------------------------------------------------------------
	local SHARED_NAMES = {
		"AutoDribble", "AutoTackle", "AutoSlide", "AutoShot", "AutoEsBht",
		"AutoDefence", "AutoGoal", "AutoCallout", "FlickMacro", "HeadTap",
	}
	local KEY_FIELDS = {
		"Key", "LoftKey", "TackleKey", "JumpKey", "ModeKey",
		"GoalKey", "CurveKey", "GoalAddKey", "GoalSubKey",
	}

	function Kit.isReserved(key, S, field)
		if key == CONFIG.ToggleKey or key == CONFIG.CursorKey or key == Enum.KeyCode.Space then
			return true
		end
		for _, name in ipairs(SHARED_NAMES) do
			local st = shared[name] and shared[name].Settings
			if st then
				for _, f in ipairs(KEY_FIELDS) do
					if not (st == S and f == field) and st[f] == key then
						return true
					end
				end
			end
		end
		return false
	end

	-- единый обработчик «нажми клавишу» для всех строк-биндов Kit
	Life.track(UIS.InputBegan:Connect(function(input)
		local l = Kit.listening
		if not l or input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		Kit.listening = nil
		Kit.swallowed = input
		local key = input.KeyCode
		if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backspace then
			if l.canClear then
				l.S[l.field] = nil
			end
		elseif l.noReserve or not Kit.isReserved(key, l.S, l.field) then
			l.S[l.field] = key
		end
		l.render()
		if l.onChange then
			l.onChange()
		end
	end))

	------------------------------------------------------------
	-- UI-ХЕЛПЕРЫ
	------------------------------------------------------------
	function Kit.slider(holder, S, text, min, max, key, decimals, after)
		return UI.Slider(holder, text, min, max, S[key], decimals, function(v)
			S[key] = v
			if after then
				after(v)
			end
		end)
	end

	function Kit.toggle(holder, S, text, key, after)
		return UI.Toggle(holder, text, S[key], function(v)
			S[key] = v
			if after then
				after(v)
			end
		end)
	end

	function Kit.foldout(h, title)
		local btn, g
		btn = UI.Button(h, "▸ " .. title, function()
			g.Visible = not g.Visible
			btn.Text = (g.Visible and "▾ " or "▸ ") .. title
		end)
		g = UI.Group(h)
		g.Visible = false
		return g
	end

	function Kit.listToggles(holder, list)
		for _, e in ipairs(list) do
			UI.Toggle(holder, e.name, e.enabled, function(v)
				e.enabled = v
			end)
		end
	end

	-- opts: { canClear = bool, noReserve = bool, onChange = fn }
	function Kit.bindRow(h, labelText, S, field, opts)
		opts = opts or {}
		local g = UI.Group(h)
		local row = create("Frame", {
			LayoutOrder = 1,
			Size = UDim2.new(1, 0, 0, 40),
			BackgroundColor3 = C.Card,
			BorderSizePixel = 0,
		}, {
			corner(UDim.new(0, 10)),
			create("UIStroke", { Color = C.Accent, Thickness = 1, Transparency = 0.5 }),
		})
		row.Parent = g

		create("TextLabel", {
			Position = UDim2.fromOffset(14, 0),
			Size = UDim2.new(1, -140, 1, 0),
			BackgroundTransparency = 1,
			Text = labelText,
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamMedium,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}).Parent = row

		local btn = create("TextButton", {
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -10, 0.5, 0),
			Size = UDim2.fromOffset(110, 28),
			BackgroundColor3 = C.Sidebar,
			Text = "",
			TextColor3 = C.TextDark,
			Font = Enum.Font.GothamBold,
			TextSize = 12,
			AutoButtonColor = false,
		}, { corner(UDim.new(0, 8)) })
		btn.Parent = row

		local function render()
			btn.Text = S[field] and S[field].Name or "—"
		end
		render()
        		Persist.add(h, labelText, "bind", function() return S[field] end, function(k)
			S[field] = k
			render()
			if opts.onChange then
				opts.onChange()
			end
		end)

		btn.MouseButton1Click:Connect(function()
			if Kit.listening then
				Kit.listening.render()
			end
			Kit.listening = {
				S = S, field = field, render = render,
				canClear = opts.canClear, noReserve = opts.noReserve, onChange = opts.onChange,
			}
			btn.Text = "Нажми клавишу…"
		end)
		return render
	end

	------------------------------------------------------------
	-- GUI-ВИДЖЕТ
	-- o = { name, order, x, y, w, lines, offText }
	------------------------------------------------------------
	local STATUS_COLORS = {
		off = C.Off,
		on = Color3.fromRGB(0, 200, 100),
		danger = Color3.fromRGB(230, 40, 150),
		idle = Color3.fromRGB(90, 160, 255),
		warn = Color3.fromRGB(255, 170, 0),
	}

	function Kit.widget(o)
		local old = parent:FindFirstChild(o.name)
		if old then
			old:Destroy()
		end
		local gui = create("ScreenGui", {
			Name = o.name,
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			DisplayOrder = o.order,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		})
		gui.Parent = parent

		local W = { pos = { x = o.x, y = o.y }, defX = o.x, defY = o.y }
		local stroke = create("UIStroke", { Color = C.HeaderLine, Thickness = 2 })
		W.scale = create("UIScale", { Scale = 1 })
		W.frame = create("Frame", {
			Name = "Widget",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(o.x / 100, o.y / 100),
			Size = UDim2.fromOffset(o.w, 40 + o.lines * 20),
			BackgroundColor3 = C.Bg,
			BackgroundTransparency = 0.05,
			BorderSizePixel = 0,
		}, { corner(UDim.new(0, 12)), stroke })
		W.scale.Parent = W.frame
		W.frame.Parent = gui
        W.frame.Visible = false

		local dot = create("Frame", {
			Position = UDim2.fromOffset(12, 12),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = STATUS_COLORS.off,
			BorderSizePixel = 0,
		}, { round() })
		dot.Parent = W.frame

		local statusLabel = create("TextLabel", {
			Position = UDim2.fromOffset(32, 6),
			Size = UDim2.new(1, -40, 0, 24),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = C.TextDark,
			Text = o.offText,
		})
		statusLabel.Parent = W.frame

		local infoLabels, infoCache = {}, {}
		for i = 1, o.lines do
			local l = create("TextLabel", {
				Position = UDim2.fromOffset(12, 32 + (i - 1) * 20),
				Size = UDim2.new(1, -24, 0, 16),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = C.TextMid,
				Text = "—",
			})
			l.Parent = W.frame
			infoLabels[i], infoCache[i] = l, ""
		end

		local curName, curText = nil, ""
		function W.setStatus(name, text)
			if curName == name and curText == text then
				return
			end
			curName, curText = name, text
			statusLabel.Text = text
			dot.BackgroundColor3 = STATUS_COLORS[name]
			stroke.Color = STATUS_COLORS[name]
		end

		function W.setInfo(i, text)
			if infoCache[i] == text then
				return
			end
			infoCache[i] = text
			infoLabels[i].Text = text
		end

		function W.setPos(x, y)
			W.pos.x = math.clamp(x, 0, 100)
			W.pos.y = math.clamp(y, 0, 100)
			W.frame.Position = UDim2.fromScale(W.pos.x / 100, W.pos.y / 100)
		end

		-- перетаскивание мышью (панель открыта и курсор свободен)
		local dragging, startMouse, startPct
		W.frame.InputBegan:Connect(function(input)
			if
				input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch
			then
				dragging = true
				startMouse = Vector2.new(input.Position.X, input.Position.Y)
				startPct = { x = W.pos.x, y = W.pos.y }
				input.Changed:Connect(function()
					if input.UserInputState == Enum.UserInputState.End then
						dragging = false
					end
				end)
			end
		end)
		Life.track(UIS.InputChanged:Connect(function(input)
			if
				dragging
				and (
					input.UserInputType == Enum.UserInputType.MouseMovement
					or input.UserInputType == Enum.UserInputType.Touch
				)
			then
				local cam = workspace.CurrentCamera
				if not cam then
					return
				end
				local vp = cam.ViewportSize
				local delta = Vector2.new(input.Position.X, input.Position.Y) - startMouse
				W.setPos(startPct.x + delta.X / vp.X * 100, startPct.y + delta.Y / vp.Y * 100)
				if W.xSlider then
					W.xSlider.Set(W.pos.x, true)
				end
				if W.ySlider then
					W.ySlider.Set(W.pos.y, true)
				end
			end
		end))

		return W
	end

	-- секция «GUI» в панели
	function Kit.guiFoldout(h, title, W)
		local g = Kit.foldout(h, title)
		UI.Toggle(g, "Показывать GUI", W.frame.Visible, function(v)
			W.frame.Visible = v
		end)
		UI.Slider(g, "Размер GUI", 0.5, 2.5, 1, 2, function(v)
			W.scale.Scale = v
		end)
		W.xSlider = UI.Slider(g, "Позиция X (%)", 0, 100, W.pos.x, 1, function(v)
			W.setPos(v, W.pos.y)
		end)
		W.ySlider = UI.Slider(g, "Позиция Y (%)", 0, 100, W.pos.y, 1, function(v)
			W.setPos(W.pos.x, v)
		end)
		UI.Button(g, "Сбросить позицию GUI", function()
			W.setPos(W.defX, W.defY)
			W.xSlider.Set(W.defX, true)
			W.ySlider.Set(W.defY, true)
		end)
		UI.Note(g, "GUI можно таскать мышью, пока открыта панель (M) и включён режим курсора.")
		return g
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO CALL PASS
-- Вставь сразу ПОСЛЕ блока Macro Kit.
-- Спамит кнопку вызова паса (T), пока нет CalloutCooldown.
------------------------------------------------------------
do
	local function initCallout()
		local h = Holders.AutoUse
		local Kit = shared.YokattaMacroKit
		if not h or not Kit then
			return
		end

		local player = Players.LocalPlayer
		local VIM = Kit.VIM

		local S = {
			Enabled = false,
			Key = nil, -- бинд вкл/выкл
			SpamKey = Enum.KeyCode.T, -- что жмём в игре

			PressesPerSec = 20, -- нажатий в секунду
			MaxPerFrame = 5, -- лимит нажатий за один кадр
			WaitCooldown = true, -- не жать, пока есть CalloutCooldown
			SkipWhenTyping = true, -- не жать, пока открыт чат
		}

		local COOLDOWN_FLAG = "CalloutCooldown"
		local BLOCK = {
			{ name = "Possession", enabled = true },
		}

		local acc, total, lastPress = 0, 0, -10
		local state = "выкл"

		local W = Kit.widget({
			name = "YokattaAutoCallout", order = 990, x = 86, y = 54, w = 300, lines = 2,
			offText = "Call Pass: ВЫКЛ",
		})

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local function refreshOffText()
			if not S.Enabled then
				W.setStatus("off", "Call Pass: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			acc = 0
			if S.Enabled then
				W.setStatus("on", "Call Pass: ВКЛ")
			else
				state = "выкл"
				refreshOffText()
			end
		end
		refreshOffText()

		local function press(key)
			lastPress = os.clock()
			VIM:SendKeyEvent(true, key, false, game)
			VIM:SendKeyEvent(false, key, false, game)
		end

		local infoTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			infoTimer += dt
			if infoTimer >= 0.2 then
				infoTimer = 0
				W.setInfo(1, string.format("Скорость: %d/сек | кнопка %s", math.floor(S.PressesPerSec), S.SpamKey and S.SpamKey.Name or "—"))
				W.setInfo(2, string.format("Нажатий всего: %d | %s", total, state))
			end

			if not S.Enabled then
				return
			end
			if not VIM then
				W.setStatus("warn", "Нет VirtualInputManager")
				return
			end
			if not S.SpamKey then
				W.setStatus("warn", "Не выбрана кнопка спама")
				return
			end

			local char = player.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local iv = char and char:FindFirstChild("InstanceValue")
			if not (char and hum and iv) or hum.Health <= 0 then
				state = "нет персонажа"
				W.setStatus("idle", "Call Pass: нет персонажа")
				acc = 0
				return
			end

			local blocked = Kit.hasAny(iv, BLOCK)
			if blocked then
				state = "блок: " .. blocked
				W.setStatus("warn", "Call Pass: " .. blocked .. ", не спамим")
				acc = 0
				return
			end

			if S.SkipWhenTyping and UIS:GetFocusedTextBox() then
				state = "ввод текста"
				W.setStatus("idle", "Call Pass: открыт ввод текста")
				acc = 0
				return
			end

			if S.WaitCooldown and iv:FindFirstChild(COOLDOWN_FLAG) then
				state = "кулдаун"
				W.setStatus("idle", "Call Pass: кулдаун, ждём")
				acc = 0
				return
			end

			state = "спамим"
			W.setStatus("danger", "Call Pass: спамим " .. S.SpamKey.Name)
			acc = math.min(acc + dt * S.PressesPerSec, S.MaxPerFrame + 1)
			local n = math.min(math.floor(acc), S.MaxPerFrame)
			acc -= n
			for _ = 1, n do
				total += 1
				press(S.SpamKey)
			end
		end))

		------------------------------------------------------------
		-- UI
		------------------------------------------------------------
		UI.Section(h, "AUTO CALL PASS")
		local mainToggle = UI.Toggle(h, "Auto Call Pass", false, setEnabled)
		Kit.bindRow(h, "Бинд вкл/выкл", S, "Key", { canClear = true, onChange = refreshOffText })
		Kit.bindRow(h, "Кнопка вызова пасса в игре", S, "SpamKey", { noReserve = true })
		Kit.slider(h, S, "Нажатий в секунду", 1, 120, "PressesPerSec", 0)

		UI.Note(
			h,
			"Пока включено, быстро жмёт кнопку вызова пасса (по умолчанию T), пока в InstanceValue нет CalloutCooldown. Если есть Possession — не жмёт. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить)."
		)

		local gSet = Kit.foldout(h, "Условия и лимиты")
		Kit.slider(gSet, S, "Макс. нажатий за кадр", 1, 20, "MaxPerFrame", 0)
		Kit.toggle(gSet, S, "Ждать, пока есть CalloutCooldown", "WaitCooldown")
		Kit.toggle(gSet, S, "Не жать при открытом чате", "SkipWhenTyping")
		UI.Section(gSet, "НЕ СПАМИТЬ, ЕСЛИ У МЕНЯ ЕСТЬ")
		Kit.listToggles(gSet, BLOCK)

		Kit.guiFoldout(h, "GUI Call Pass", W)

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if gp or Kit.listening or Kit.swallowed == input or not S.Key then
				return
			end
			if S.SpamKey == input.KeyCode and os.clock() - lastPress < 0.25 then
				return
			end
			if input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			end
		end))

		shared.AutoCallout = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initCallout)
	if not ok then
		warn("[Yokatta] AutoCallout: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: FLICK MACROS
-- Вставь сразу ПОСЛЕ блока Auto Call Pass.
-- Зажим M1 до нужного Power, (опционально) камера вверх,
-- авто-закрутка, после удара смотрим на мяч.
-- Bolo включается ТОЛЬКО в панели. Кнопка запускает / отменяет макрос.
------------------------------------------------------------
do
	local function initFlick()
		local h = Holders.AutoUse
		local Kit = shared.YokattaMacroKit
		if not h or not Kit then
			return
		end

		local player = Players.LocalPlayer
		local VIM = Kit.VIM
		local flat = Kit.flat

		pcall(function()
			RunService:UnbindFromRenderStep("YokattaFlickCamera")
		end)
		pcall(function()
			RunService:UnbindFromRenderStep("YokattaFlickFace")
		end)

		local S = {
			Enabled = true, -- разрешить макрос (мастер-переключатель в панели)
			Key = nil, -- запуск / отмена макроса
			GameCurveKey = Enum.KeyCode.R, -- смена закрутки в игре

			-- режим (только из панели)
			Bolo = false,

			-- сила
			NormalLo = 65,
			NormalHi = 70,
			BoloLo = 55,
			BoloHi = 60,
			TargetFrac = 0.5, -- 0 = низ диапазона, 1 = верх
			ChargingMaxPower = 60, -- если уже ChargingKick и Power выше, не запускаем

			-- камера
			MoveCamera = true, -- false = камеру вообще не трогаем
			CamPitch = 80,
			CamPre = 0, -- (не используется в Flick, оставлено = 0) держим камеру вверху до отпускания
			CamExtra = 0.05,
			CamLookBall = true, -- после удара камера смотрит на мяч
			CamBallTime = 0.1,

			-- персонаж
			FaceBall = true,
			FaceTime = 0.5,
			FaceLeadMult = 1,

			-- закрутка
			AutoCurve = true,
			CurveMaxPresses = 4,
			CurveWait = 0.25,
			CurveRadius = 70,
			CurveBehind = 5,
			CurveDefaultRight = true,
			CurveInvert = false,

			-- пинг
			PingMult = 1,
			PingOffset = 0,
			InputFrame = 0.017,
			ReleaseExtra = 0, -- + отпускать раньше

			-- скорость набора Power
			DefaultPowerRate = 50,
			RateMinSpan = 0.1,
			MinHold = 0.05,
			HoldTimeout = 4,
		}

		local BLOCK = {
			{ name = "Kick", enabled = true },
			{ name = "Dribbling", enabled = true },
		}

		local running, cancelled = false, false
		local status = "готов"

		local W = Kit.widget({
			name = "YokattaFlickMacro", order = 989, x = 14, y = 72, w = 320, lines = 3,
			offText = "Flick Macro: ВЫКЛ",
		})

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local function range()
			if S.Bolo then
				return S.BoloLo, S.BoloHi
			end
			return S.NormalLo, S.NormalHi
		end

		local function refreshWidget()
			local char = player.Character
			local info = char and char:FindFirstChild("PlayerInfo")
			local pw = info and info:FindFirstChild("Power")
			local cv = info and info:FindFirstChild("Curve")
			local lo, hi = range()
			if not S.Enabled then
				W.setStatus("off", "Flick Macro: ВЫКЛ" .. keyHint())
			elseif running then
				W.setStatus("danger", "Flick: " .. status)
			else
				W.setStatus("on", "Flick Macro: " .. status)
			end
			W.setInfo(1, string.format("Режим: %s %d–%d | камера: %s", S.Bolo and "Bolo" or "Normal", lo, hi, S.MoveCamera and "двигаем" or "не трогаем"))
			W.setInfo(2, string.format("Power: %s | Curve: %s", pw and math.floor(pw.Value + 0.5) or "-", cv and (tostring(cv.Value) ~= "" and tostring(cv.Value) or "пусто") or "-"))
			W.setInfo(3, string.format("Пинг: %d мс", math.floor(Kit.ping() * 1000 + 0.5)))
		end

		local infoTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			infoTimer += dt
			if infoTimer >= 0.1 then
				infoTimer = 0
				refreshWidget()
			end
		end))

		-- выбор закрутки: уводим мяч в сторону, где меньше оппонентов
		local function chooseCurve(look)
			local lg = Kit.getLG()
			local origin = lg and lg.Position
			if not origin then
				local c = player.Character
				local r = c and c:FindFirstChild("HumanoidRootPart")
				origin = r and r.Position
			end
			local default = S.CurveDefaultRight and "right" or "left"
			if not origin then
				return default
			end

			local right = look:Cross(Vector3.yAxis)
			local lead = Kit.rtt(S)
			local score = { left = 0, right = 0 }
			for _, plr in ipairs(Players:GetPlayers()) do
				if Kit.isOpponent(plr) and plr.Character then
					local r = plr.Character:FindFirstChild("HumanoidRootPart")
					if r then
						local pos = r.Position + flat(r.AssemblyLinearVelocity) * lead
						local rel = flat(pos - origin)
						local dist = rel.Magnitude
						if dist <= S.CurveRadius and dist > 0.1 and rel:Dot(look) > -S.CurveBehind then
							local w = 1 / (dist + 5)
							if rel:Dot(right) >= 0 then
								score.right += w
							else
								score.left += w
							end
						end
					end
				end
			end

			local want
			if math.abs(score.left - score.right) < 1e-6 then
				want = default
			elseif score.left > score.right then
				want = "right"
			else
				want = "left"
			end
			if S.CurveInvert then
				want = (want == "left") and "right" or "left"
			end
			return want
		end

		------------------------------------------------------------
		-- МАКРОС
		------------------------------------------------------------
		local function runMacro()
			local char = player.Character
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local info = char and char:FindFirstChild("PlayerInfo")
			local iv = char and char:FindFirstChild("InstanceValue")
			local powerV = info and info:FindFirstChild("Power")
			if not (root and hum and iv and powerV) or hum.Health <= 0 then
				status = "нет данных персонажа"
				return
			end
			local blocked = Kit.hasAny(iv, BLOCK)
			if blocked then
				status = "заблокировано (" .. blocked .. ")"
				return
			end
			local charging = iv:FindFirstChild("ChargingKick") ~= nil
			if charging and powerV.Value > S.ChargingMaxPower then
				status = "уже заряжен выше " .. S.ChargingMaxPower
				return
			end

			running, cancelled = true, false

			local camera = workspace.CurrentCamera
			local mouseDown = false
			local mousePos = UIS:GetMouseLocation()
			local camTouched = false
			local prevCamType = camera.CameraType
			local powerConn = nil

			local function mouseUp()
				if mouseDown then
					mouseDown = false
					VIM:SendMouseButtonEvent(mousePos.X, mousePos.Y, 0, false, game, 0)
				end
			end

			local function restoreCamera()
				pcall(function()
					RunService:UnbindFromRenderStep("YokattaFlickCamera")
				end)
				if camTouched then
					camTouched = false
					camera.CameraType = prevCamType == Enum.CameraType.Scriptable and Enum.CameraType.Custom or prevCamType
				end
			end

			local function cleanup()
				mouseUp()
				restoreCamera()
				pcall(function()
					RunService:UnbindFromRenderStep("YokattaFlickFace")
				end)
				if powerConn then
					powerConn:Disconnect()
					powerConn = nil
				end
				if hum and hum.Parent then
					Life.unlockRot(hum)
				end
				running = false
			end

			local function waitFor(seconds)
				local t0 = os.clock()
				while os.clock() - t0 < seconds and not cancelled do
					RunService.Heartbeat:Wait()
				end
				return not cancelled
			end

			local ok, err = pcall(function()
				-- 1) направление взгляда и (опционально) камера вверх
				camera = workspace.CurrentCamera
				local look = flat(camera.CFrame.LookVector)
				if look.Magnitude < 0.01 then
					look = flat(root.CFrame.LookVector)
				end
				if look.Magnitude < 0.01 then
					look = Vector3.new(0, 0, -1)
				end
				look = look.Unit
				local yaw = math.atan2(-look.X, -look.Z)
				local camOffset = camera.CFrame.Position - root.Position
				local camOnBall = false

				if S.MoveCamera then
					prevCamType = camera.CameraType
					camera.CameraType = Enum.CameraType.Scriptable
					camTouched = true
					local function camStep()
						local camPos = root.Position + camOffset
						if camOnBall then
							local ball = Kit.getFootball()
							if ball and (ball.Position - camPos).Magnitude > 0.5 then
								camera.CFrame = CFrame.lookAt(camPos, ball.Position)
								return
							end
						end
						camera.CFrame = CFrame.new(camPos) * CFrame.fromEulerAnglesYXZ(math.rad(S.CamPitch), yaw, 0)
					end
					Life.bindRS("YokattaFlickCamera", Enum.RenderPriority.Last.Value, camStep)
					camStep()
				end

				-- 2) закрутка: меняем ТОЛЬКО если Curve пустой
				local curveV = info:FindFirstChild("Curve")
				if S.AutoCurve and curveV and Kit.curveEmpty(curveV.Value) then
					status = "выбор закрутки"
					local want = chooseCurve(look)
					for _ = 1, S.CurveMaxPresses do
						local before = tostring(curveV.Value)
						Kit.tapKey(S.GameCurveKey, 0.03)
						local t0 = os.clock()
						local limit = Kit.rtt(S) + S.CurveWait
						while os.clock() - t0 < limit and not cancelled and tostring(curveV.Value) == before do
							RunService.Heartbeat:Wait()
						end
						if cancelled then
							return
						end
						local now = tostring(curveV.Value)
						if not Kit.curveEmpty(now) and string.find(string.lower(now), want, 1, true) then
							break
						end
					end
				end
				if cancelled then
					return
				end

				-- 3) зажим M1 до нужного Power
				local lo, hi = range()
				local target = lo + (hi - lo) * S.TargetFrac

				local t0 = os.clock()
				local samples = { { t = t0, p = powerV.Value } }
				local pLast, tLast = powerV.Value, t0
				powerConn = Life.track(powerV.Changed:Connect(function(v)
					local t = os.clock()
					pLast, tLast = v, t
					samples[#samples + 1] = { t = t, p = v }
					while #samples > 2 and t - samples[1].t > 0.8 do
						table.remove(samples, 1)
					end
				end))

				local function rate()
					local n = #samples
					local newest = samples[n]
					for i = n - 1, 1, -1 do
						local span = newest.t - samples[i].t
						if span >= S.RateMinSpan then
							local r = (newest.p - samples[i].p) / span
							return r > 0 and r or S.DefaultPowerRate
						end
					end
					return S.DefaultPowerRate
				end

				status = "зарядка"
				if not charging then
					mousePos = UIS:GetMouseLocation()
					mouseDown = true
					VIM:SendMouseButtonEvent(mousePos.X, mousePos.Y, 0, true, game, 0)
				else
					mouseDown = true -- игрок уже держит M1, отпустим сами
				end
				local tStart = os.clock()

				while true do
					RunService.Heartbeat:Wait()
					if cancelled or not root.Parent or hum.Health <= 0 then
						return
					end
					local now = os.clock()
					local ahead = math.min(now - tLast, 0.3) + Kit.rtt(S) + S.InputFrame + S.ReleaseExtra
					local predicted = pLast + rate() * ahead
					local held = now - tStart
					if (held >= S.MinHold and predicted >= target) or pLast >= hi or held > S.HoldTimeout then
						status = string.format("отпуск: Power %.0f -> ~%.0f", pLast, predicted)
						break
					end
				end

				-- 4) отпускание M1
				mouseUp()

				-- 5) ждём, пока сервер получит отпускание
				if not waitFor(Kit.rtt(S) * 0.5 + S.CamExtra) then
					return
				end

				-- 6) смотрим на мяч
				status = "смотрим на мяч"
				camOnBall = S.CamLookBall
				if S.FaceBall then
					Life.lockRot(hum)
					Life.bindRS("YokattaFlickFace", Enum.RenderPriority.Last.Value, function()
						local ball = Kit.getFootball()
						if not ball or not root.Parent then
							return
						end
						local t3 = ball.Position + flat(ball.AssemblyLinearVelocity) * (Kit.rtt(S) * S.FaceLeadMult)
						local dir = flat(t3 - root.Position)
						if dir.Magnitude > 0.1 then
							root.CFrame = CFrame.lookAt(root.Position, root.Position + dir.Unit)
						end
					end)
				end

				if S.MoveCamera then
					if not waitFor(math.min(S.CamBallTime, S.FaceTime)) then
						return
					end
					restoreCamera()
					waitFor(math.max(S.FaceTime - S.CamBallTime, 0))
				else
					waitFor(S.FaceTime)
				end
			end)

			if not ok then
				warn("[Yokatta] FlickMacro: " .. tostring(err))
			end
			cleanup()
			status = cancelled and "отменено" or "готово"
		end

		local function trigger()
			if not S.Enabled or not VIM then
				return
			end
			if running then
				cancelled = true
			else
				task.spawn(runMacro)
			end
		end

		------------------------------------------------------------
		-- UI
		------------------------------------------------------------
		UI.Section(h, "FLICK MACROS")
		UI.Toggle(h, "Разрешить макрос", S.Enabled, function(v)
			S.Enabled = v
			if not v then
				cancelled = true
			end
			refreshWidget()
		end)
		Kit.bindRow(h, "Бинд запуска / отмены", S, "Key", { canClear = true })
		UI.Button(h, "Запустить / отменить сейчас", trigger)
		UI.Toggle(h, "Bolo режим (только здесь)", S.Bolo, function(v)
			S.Bolo = v
			refreshWidget()
		end)

		UI.Note(
			h,
			"Зажимает M1 до нужного Power (с поправкой на пинг), опционально поднимает камеру вверх, при необходимости выбирает закрутку и после удара смотрит на мяч. Повторное нажатие бинда во время работы отменяет макрос. Режим Bolo переключается только в этой панели. Если выключить «Двигать камеру», камера не трогается вообще."
		)

		local gPow = Kit.foldout(h, "Сила (Power)")
		UI.Section(gPow, "NORMAL")
		Kit.slider(gPow, S, "Normal: от", 1, 100, "NormalLo", 0)
		Kit.slider(gPow, S, "Normal: до", 1, 100, "NormalHi", 0)
		UI.Section(gPow, "BOLO")
		Kit.slider(gPow, S, "Bolo: от", 1, 100, "BoloLo", 0)
		Kit.slider(gPow, S, "Bolo: до", 1, 100, "BoloHi", 0)
		UI.Section(gPow, "ОБЩЕЕ")
		Kit.slider(gPow, S, "Позиция в диапазоне (0 = низ, 1 = верх)", 0, 1, "TargetFrac", 2)
		Kit.slider(gPow, S, "Не запускать, если Power уже выше", 0, 100, "ChargingMaxPower", 0)
		Kit.slider(gPow, S, "Скорость набора (запасная, ед/сек)", 5, 300, "DefaultPowerRate", 0)
		Kit.slider(gPow, S, "Мин. удержание (сек)", 0, 1, "MinHold", 2)
		Kit.slider(gPow, S, "Таймаут удержания (сек)", 0.5, 10, "HoldTimeout", 1)

		local gCam = Kit.foldout(h, "Камера")
		Kit.toggle(gCam, S, "Двигать камеру (выкл = не трогать)", "MoveCamera", refreshWidget)
		Kit.slider(gCam, S, "Угол вверх (градусы)", 0, 89.9, "CamPitch", 1)
		Kit.slider(gCam, S, "Держать после отпускания (сек)", 0, 0.5, "CamExtra", 3)
		Kit.toggle(gCam, S, "После удара камера смотрит на мяч", "CamLookBall")
		Kit.slider(gCam, S, "Сколько смотреть на мяч (сек)", 0, 2, "CamBallTime", 2)

		local gFace = Kit.foldout(h, "Взгляд персонажа")
		Kit.toggle(gFace, S, "После удара персонаж смотрит на мяч", "FaceBall")
		Kit.slider(gFace, S, "Сколько секунд смотреть", 0, 2, "FaceTime", 2)
		Kit.slider(gFace, S, "Упреждение по мячу (× rtt)", 0, 3, "FaceLeadMult", 2)

		local gCurve = Kit.foldout(h, "Закрутка")
		Kit.toggle(gCurve, S, "Авто-выбор закрутки (если Curve пустой)", "AutoCurve")
		Kit.toggle(gCurve, S, "При равенстве: вправо (выкл = влево)", "CurveDefaultRight")
		Kit.toggle(gCurve, S, "Инвертировать стороны", "CurveInvert")
		Kit.slider(gCurve, S, "Макс. нажатий смены", 1, 8, "CurveMaxPresses", 0)
		Kit.slider(gCurve, S, "Ожидание обновления Curve (сек)", 0, 1, "CurveWait", 2)
		Kit.slider(gCurve, S, "Радиус учёта оппонентов", 10, 200, "CurveRadius", 0)
		Kit.slider(gCurve, S, "Оппонент «сзади» до (студы)", 0, 30, "CurveBehind", 1)
		Kit.bindRow(gCurve, "Кнопка закрутки в игре", S, "GameCurveKey", { noReserve = true })

		local gPing = Kit.foldout(h, "Пинг и задержки")
		Kit.slider(gPing, S, "Множитель пинга", 0, 4, "PingMult", 2)
		Kit.slider(gPing, S, "Поправка к rtt (сек)", -0.2, 0.5, "PingOffset", 3)
		Kit.slider(gPing, S, "Задержка кадра (сек)", 0, 0.1, "InputFrame", 3)
		Kit.slider(gPing, S, "Отпускать раньше на (сек)", -0.2, 0.3, "ReleaseExtra", 3)

		local gCond = Kit.foldout(h, "Условия и блокировки")
		UI.Section(gCond, "НЕ ЗАПУСКАТЬ, ЕСЛИ У МЕНЯ ЕСТЬ")
		Kit.listToggles(gCond, BLOCK)

		Kit.guiFoldout(h, "GUI Flick Macro", W)

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if gp or Kit.listening or Kit.swallowed == input or not S.Key then
				return
			end
			if input.KeyCode == S.Key then
				trigger()
			end
		end))

		Life.track(player.CharacterRemoving:Connect(function()
			if running then
				cancelled = true
			end
		end))

		refreshWidget()

		shared.FlickMacro = {
			Settings = S,
			Run = trigger,
		}
	end

	local ok, err = pcall(initFlick)
	if not ok then
		warn("[Yokatta] FlickMacro: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: HEAD-TAP MACROS
-- Вставь сразу ПОСЛЕ блока Flick Macros (и ПЕРЕД разделом «СТАРТ»).
-- 1) сброс закрутки  2) зажим M1 до Power  3) (опц.) камера вверх, удар
-- 4) идём к точке падения мяча  5) после исчезновения Kick прыжок + второй удар.
-- Кнопка запускает / отменяет макрос.
------------------------------------------------------------
do
	local function initHeadTap()
		local h = Holders.AutoUse
		local Kit = shared.YokattaMacroKit
		if not h or not Kit then
			return
		end

		local player = Players.LocalPlayer
		local VIM = Kit.VIM
		local flat = Kit.flat

		pcall(function()
			RunService:UnbindFromRenderStep("YokattaHeadTapCamera")
		end)

		local S = {
			Enabled = true, -- разрешить макрос
			Key = nil, -- запуск / отмена
			GameCurveKey = Enum.KeyCode.R, -- смена закрутки в игре

			-- первый удар
			PowerTarget = 100,
			ResetCurve = true, -- жать R, пока Curve не станет пустым
			CurveMaxPresses = 4,
			CurveWait = 0.25,

			-- камера
			MoveCamera = true, -- false = камеру вообще не трогаем
			CamPitch = 89.9,
			CamPre = 0.05, -- камера уже вверху за N сек до отпускания
			CamExtra = 0.05, -- держим камеру вверху после отпускания

			-- второй удар (прыжок + заряд)
			JumpDelay = 0.6, -- через сколько после исчезновения Kick прыгаем
			SecondPower = 10, -- Power, при котором отпускаем M1 на втором ударе
			SecondTimeout = 1.0,
			ChargeTime = 0.4, -- запасное время зарядки
			M1StartExtra = 0, -- начать зажимать M1 раньше на N сек (+ раньше, - позже)
			KickWithJump = true, -- true: удар в момент прыжка; false: в верхней точке
			JumpSyncOffset = 0, -- (только KickWithJump) + удар позже прыжка
			JumpHeight = 5,
			JumpApexTime = 0, -- 0 = считается из высоты и гравитации
			JumpLag = 0.03,
			HitYOffset = 0,
			TimingExtra = 0, -- + позже
			SyncToBall = false, -- подгонять верх прыжка под мяч
			KickAppearTimeout = 1.0,
			KickGoneTimeout = 6,
			BallSyncTimeout = 8,

			-- мяч / точка падения
			LaunchVY = 20,
			GroundOffset = 3,
			WalkToLanding = true,
			ArriveRadius = 1.5,
			MaxWalkDist = 100,
			ShowMarker = true,

			-- пинг
			PingMult = 1,
			PingOffset = 0,
		}

		local BLOCK = {
			{ name = "Kick", enabled = true },
			{ name = "Dribbling", enabled = true },
		}

		local running, cancelled = false, false
		local status = "готов"

		local W = Kit.widget({
			name = "YokattaHeadTap", order = 988, x = 14, y = 88, w = 320, lines = 3,
			offText = "Head-Tap: ВЫКЛ",
		})

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local function refreshWidget()
			local char = player.Character
			local info = char and char:FindFirstChild("PlayerInfo")
			local pw = info and info:FindFirstChild("Power")
			local cv = info and info:FindFirstChild("Curve")
			if not S.Enabled then
				W.setStatus("off", "Head-Tap: ВЫКЛ" .. keyHint())
			elseif running then
				W.setStatus("danger", "Head-Tap: " .. status)
			else
				W.setStatus("on", "Head-Tap: " .. status)
			end
			W.setInfo(1, string.format("Power1: %d | Power2: %d | прыжок +%.2fс", S.PowerTarget, S.SecondPower, S.JumpDelay))
			W.setInfo(2, string.format("Power: %s | Curve: %s", pw and math.floor(pw.Value + 0.5) or "-", cv and (tostring(cv.Value) ~= "" and tostring(cv.Value) or "пусто") or "-"))
			W.setInfo(3, string.format("Пинг: %d мс | камера: %s", math.floor(Kit.ping() * 1000 + 0.5), S.MoveCamera and "двигаем" or "не трогаем"))
		end

		local infoTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			infoTimer += dt
			if infoTimer >= 0.1 then
				infoTimer = 0
				refreshWidget()
			end
		end))

		------------------------------------------------------------
		-- МАКРОС
		------------------------------------------------------------
		local function runMacro()
			local char = player.Character
			local root = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local info = char and char:FindFirstChild("PlayerInfo")
			local iv = char and char:FindFirstChild("InstanceValue")
			local powerV = info and info:FindFirstChild("Power")
			if not (root and hum and iv and powerV) or hum.Health <= 0 then
				status = "нет данных персонажа"
				return
			end
			local blocked = Kit.hasAny(iv, BLOCK)
			if blocked then
				status = "заблокировано (" .. blocked .. ")"
				return
			end
			local charging = iv:FindFirstChild("ChargingKick") ~= nil

			running, cancelled = true, false

			local mouseDown = false
			local mousePos = UIS:GetMouseLocation()

			local camera = workspace.CurrentCamera
			local savedType = camera.CameraType
			local savedRot = camera.CFrame.Rotation
			local savedOffset = camera.CFrame.Position - root.Position
			local camMode = "up"
			local camTouched = false

			local state = { launched = false, landing = nil, hitT = nil, stamp = 0, walk = S.WalkToLanding }
			local tracking = false
			local trackConn = nil
			local marker = nil

			local function mouseUp()
				if mouseDown then
					mouseDown = false
					VIM:SendMouseButtonEvent(mousePos.X, mousePos.Y, 0, false, game, 0)
				end
			end

			local function restoreCamera(immediate)
				if not camTouched then
					return
				end
				camMode = "restore"
				if not immediate then
					RunService.Heartbeat:Wait()
				end
				pcall(function()
					RunService:UnbindFromRenderStep("YokattaHeadTapCamera")
				end)
				camera.CameraType = savedType
				camTouched = false
			end

			local function cleanup()
				mouseUp()
				restoreCamera(true)
				tracking = false
				if trackConn then
					trackConn:Disconnect()
					trackConn = nil
				end
				if marker then
					marker:Destroy()
					marker = nil
				end
				if hum and hum.Parent then
					pcall(function()
						hum:Move(Vector3.zero, false)
					end)
				end
				running = false
			end

			local function waitFor(seconds)
				local t0 = os.clock()
				while os.clock() - t0 < seconds and not cancelled do
					RunService.Heartbeat:Wait()
				end
				return not cancelled
			end

			local function waitUntil(t)
				while os.clock() < t and not cancelled do
					RunService.Heartbeat:Wait()
				end
				return not cancelled
			end

			local ok, err = pcall(function()
				-- 1) Curve должен быть пустым
				local curveV = info:FindFirstChild("Curve")
				if S.ResetCurve and curveV and not Kit.curveEmpty(curveV.Value) then
					status = "сброс закрутки"
					for _ = 1, S.CurveMaxPresses do
						local before = tostring(curveV.Value)
						Kit.tapKey(S.GameCurveKey, 0.03)
						local t0 = os.clock()
						local limit = Kit.rtt(S) + S.CurveWait
						while os.clock() - t0 < limit and not cancelled and tostring(curveV.Value) == before do
							RunService.Heartbeat:Wait()
						end
						if cancelled then
							return
						end
						if Kit.curveEmpty(curveV.Value) then
							break
						end
					end
				end
				if cancelled then
					return
				end

				-- 2) зажим M1 до PowerTarget (+ замер скорости набора)
				status = "зарядка до " .. S.PowerTarget
				if not charging then
					mousePos = UIS:GetMouseLocation()
					mouseDown = true
					VIM:SendMouseButtonEvent(mousePos.X, mousePos.Y, 0, true, game, 0)
				else
					mouseDown = true
				end

				local chargeRate = nil
				local tStart = os.clock()
				local p0 = powerV.Value
				while powerV.Value < S.PowerTarget do
					RunService.Heartbeat:Wait()
					if cancelled or not root.Parent or hum.Health <= 0 then
						return
					end
					if os.clock() - tStart > 6 then
						status = "Power не дошёл до " .. S.PowerTarget
						return
					end
				end
				local dtCharge = os.clock() - tStart
				if dtCharge > 0.1 and powerV.Value - p0 > 10 then
					chargeRate = (powerV.Value - p0) / dtCharge
				end

				-- 3) (опц.) камера вверх -> отпускание M1
				status = S.MoveCamera and "камера вверх, отпускание" or "отпускание"
				if S.MoveCamera then
					local look = flat(savedRot.LookVector)
					if look.Magnitude < 0.01 then
						look = flat(root.CFrame.LookVector)
					end
					if look.Magnitude < 0.01 then
						look = Vector3.new(0, 0, -1)
					end
					look = look.Unit
					local yaw = math.atan2(-look.X, -look.Z)

					local function camStep()
						local pos = root.Position + savedOffset
						if camMode == "restore" then
							camera.CFrame = CFrame.new(pos) * savedRot
						else
							camera.CFrame = CFrame.new(pos) * CFrame.fromEulerAnglesYXZ(math.rad(S.CamPitch), yaw, 0)
						end
					end

					camera.CameraType = Enum.CameraType.Scriptable
					camTouched = true
					Life.bindRS("YokattaHeadTapCamera", Enum.RenderPriority.Last.Value, camStep)
					camStep()
				end

				if not waitFor(S.CamPre) then
					return
				end
				mouseUp()

				-- ловим мяч сразу после отпускания
				tracking = true
				trackConn = Life.track(RunService.Heartbeat:Connect(function()
					if not tracking then
						return
					end
					local ball = Kit.getFootball()
					if not ball or not root.Parent then
						return
					end
					local v = ball.AssemblyLinearVelocity
					if not state.launched then
						if v.Y > S.LaunchVY then
							state.launched = true
						else
							return
						end
					end

					local lg = Kit.getLG()
					local refY = lg and lg.Position.Y or root.Position.Y
					local g = workspace.Gravity
					local p = ball.Position
					local radius = math.max(ball.Size.X, ball.Size.Y, ball.Size.Z) / 2
					local floorY = refY - S.GroundOffset + radius

					local disc = v.Y * v.Y + 2 * g * (p.Y - floorY)
					if disc >= 0 then
						local tl = (v.Y + math.sqrt(disc)) / g
						state.landing = Vector3.new(p.X + v.X * tl, floorY, p.Z + v.Z * tl)
					end

					local hitY = refY + S.JumpHeight + S.HitYOffset
					local d2 = v.Y * v.Y - 2 * g * (hitY - p.Y)
					state.hitT = d2 >= 0 and (v.Y + math.sqrt(d2)) / g or nil
					state.stamp = os.clock()

					if S.ShowMarker and state.landing then
						if not marker then
							marker = Instance.new("Part")
							marker.Shape = Enum.PartType.Ball
							marker.Size = Vector3.new(2, 2, 2)
							marker.Anchored = true
							marker.CanCollide = false
							marker.CanQuery = false
							marker.CanTouch = false
							marker.Material = Enum.Material.Neon
							marker.Color = Color3.fromRGB(255, 160, 0)
							marker.Transparency = 0.3
							marker.Parent = workspace
						end
						marker.Position = state.landing
					elseif marker and not S.ShowMarker then
						marker:Destroy()
						marker = nil
					end

					if state.walk and state.landing and hum.Parent then
						local delta = flat(state.landing - root.Position)
						if delta.Magnitude > S.ArriveRadius and delta.Magnitude <= S.MaxWalkDist then
							hum:Move(delta.Unit, false)
						else
							hum:Move(Vector3.zero, false)
						end
					end
				end))

				-- 4) держим камеру, пока сервер не получит отпускание, потом возвращаем
				if not waitFor(Kit.rtt(S) * 0.5 + S.CamExtra) then
					return
				end
				restoreCamera(false)

				-- 5) ждём Kick -> исчезновение Kick
				status = "ждём Kick"
				local tw = os.clock()
				local appearLimit = S.KickAppearTimeout + Kit.rtt(S)
				while not iv:FindFirstChild("Kick") and os.clock() - tw < appearLimit and not cancelled do
					RunService.Heartbeat:Wait()
				end
				if cancelled then
					return
				end
				if not iv:FindFirstChild("Kick") then
					status = "Kick не появился, второй удар отменён"
					return
				end

				status = "Kick есть, ждём исчезновения"
				local tg = os.clock()
				while iv:FindFirstChild("Kick") and os.clock() - tg < S.KickGoneTimeout and not cancelled do
					RunService.Heartbeat:Wait()
				end
				if cancelled then
					return
				end
				if iv:FindFirstChild("Kick") then
					status = "Kick не исчез, второй удар отменён"
					return
				end
				local tGone = os.clock()

				-- 6) расписание второго удара
				local g = workspace.Gravity
				local tApex = S.JumpApexTime > 0 and S.JumpApexTime or math.sqrt(2 * S.JumpHeight / g)

				local chargeT = S.ChargeTime
				if chargeRate and chargeRate > 0 then
					chargeT = S.SecondPower / chargeRate
				end

				local lead = S.KickWithJump and S.JumpSyncOffset or (tApex + S.JumpLag)
				local fixedRel = tGone + S.JumpDelay - Kit.rtt(S) + lead + S.TimingExtra

				local relWant = fixedRel
				if S.SyncToBall then
					status = "подгон под мяч"
					local tSync = os.clock()
					while not cancelled do
						RunService.Heartbeat:Wait()
						local now = os.clock()
						if not state.hitT or now - tSync > S.BallSyncTimeout then
							relWant = fixedRel
							break
						end
						local relBall = state.stamp + state.hitT - Kit.rtt(S) + S.TimingExtra
						relWant = math.max(relBall, fixedRel)
						if now >= relWant - chargeT - S.M1StartExtra - 0.008 then
							break
						end
					end
					if cancelled then
						return
					end
				end

				local now = os.clock()
				local tRel = math.max(relWant, now + chargeT)
				local tDown = tRel - chargeT - S.M1StartExtra
				local tJump = tRel - lead

				local events = {
					{ t = tDown, kind = "down", o = 1 },
					{ t = tJump, kind = "jump", o = 2 },
					{ t = tRel, kind = "up", o = 3 },
				}
				table.sort(events, function(a, b)
					if a.t ~= b.t then
						return a.t < b.t
					end
					return a.o < b.o
				end)

				status = "второй удар"
				for _, ev in ipairs(events) do
					if not waitUntil(ev.t) then
						return
					end

					if state.walk then
						state.walk = false
						pcall(function()
							hum:Move(Vector3.zero, false)
						end)
					end

					if ev.kind == "down" then
						mousePos = UIS:GetMouseLocation()
						mouseDown = true
						VIM:SendMouseButtonEvent(mousePos.X, mousePos.Y, 0, true, game, 0)
					elseif ev.kind == "jump" then
						task.spawn(Kit.tapKey, Enum.KeyCode.Space, 0.03)
					else
						local twp = os.clock()
						while powerV.Value < S.SecondPower and os.clock() - twp < S.SecondTimeout and not cancelled do
							RunService.Heartbeat:Wait()
						end
						if cancelled then
							return
						end
						mouseUp()
					end
				end

				status = "готово"
				waitFor(0.2)
			end)

			if not ok then
				warn("[Yokatta] HeadTap: " .. tostring(err))
				status = "ошибка (см. консоль)"
			elseif cancelled then
				status = "отменено"
			end
			cleanup()
		end

		local function trigger()
			if not S.Enabled or not VIM then
				return
			end
			if running then
				cancelled = true
			else
				task.spawn(runMacro)
			end
		end

		------------------------------------------------------------
		-- UI
		------------------------------------------------------------
		UI.Section(h, "HEAD-TAP MACROS")
		UI.Toggle(h, "Разрешить макрос", S.Enabled, function(v)
			S.Enabled = v
			if not v then
				cancelled = true
			end
			refreshWidget()
		end)
		Kit.bindRow(h, "Бинд запуска / отмены", S, "Key", { canClear = true })
		UI.Button(h, "Запустить / отменить сейчас", trigger)

		UI.Note(
			h,
			"Первый удар: зажим M1 до Power (по умолчанию 100), мяч летит вверх, макрос идёт к точке падения. Второй удар: когда исчезает Kick, через «Прыжок после Kick» прыгает и бьёт (M1 отпускается в момент прыжка или в верхней точке). Повторное нажатие бинда отменяет макрос. Если выключить «Двигать камеру», камера не трогается."
		)

		local gPow = Kit.foldout(h, "Сила (Power)")
		Kit.slider(gPow, S, "Power первого удара", 10, 100, "PowerTarget", 0)
		Kit.slider(gPow, S, "Power второго удара", 1, 100, "SecondPower", 0)
		Kit.slider(gPow, S, "Макс. ожидание Power на втором (сек)", 0.1, 3, "SecondTimeout", 2)
		Kit.slider(gPow, S, "Запасное время зарядки (сек)", 0.05, 2, "ChargeTime", 2)

		local gJump = Kit.foldout(h, "Прыжок и второй удар (тайминги)")
		Kit.slider(gJump, S, "Прыжок после исчезновения Kick (сек)", 0, 3, "JumpDelay", 2)
		Kit.slider(gJump, S, "Начать M1 раньше на (сек)", -0.5, 1, "M1StartExtra", 3)
		Kit.toggle(gJump, S, "Удар в момент прыжка (выкл = в верхней точке)", "KickWithJump")
		Kit.slider(gJump, S, "Сдвиг удара от прыжка (сек)", -0.5, 0.5, "JumpSyncOffset", 3)
		Kit.slider(gJump, S, "Поправка момента отпускания (сек, + позже)", -0.5, 0.5, "TimingExtra", 3)
		Kit.slider(gJump, S, "Высота прыжка (студы)", 1, 20, "JumpHeight", 1)
		Kit.slider(gJump, S, "Время до верха прыжка (0 = авто)", 0, 1, "JumpApexTime", 3)
		Kit.slider(gJump, S, "Лаг от пробела до отрыва (сек)", 0, 0.3, "JumpLag", 3)
		Kit.slider(gJump, S, "Высота удара относительно центра", -5, 5, "HitYOffset", 2)
		Kit.toggle(gJump, S, "Подгонять верх прыжка под мяч", "SyncToBall")
		Kit.slider(gJump, S, "Макс. ожидание подгона (сек)", 1, 15, "BallSyncTimeout", 1)
		Kit.slider(gJump, S, "Ждать появления Kick (сек)", 0.2, 3, "KickAppearTimeout", 2)
		Kit.slider(gJump, S, "Ждать исчезновения Kick (сек)", 1, 15, "KickGoneTimeout", 1)

		local gCam = Kit.foldout(h, "Камера")
		Kit.toggle(gCam, S, "Двигать камеру (выкл = не трогать)", "MoveCamera", refreshWidget)
		Kit.slider(gCam, S, "Угол вверх (градусы)", 0, 89.9, "CamPitch", 1)
		Kit.slider(gCam, S, "Камера вверху за N сек до отпускания", 0, 0.5, "CamPre", 3)
		Kit.slider(gCam, S, "Держать вверху после отпускания (сек)", 0, 0.5, "CamExtra", 3)

		local gBall = Kit.foldout(h, "Мяч и ходьба")
		Kit.toggle(gBall, S, "Идти к точке падения мяча", "WalkToLanding")
		Kit.toggle(gBall, S, "Показывать маркер падения", "ShowMarker")
		Kit.slider(gBall, S, "Скорость вверх = «мяч ударен»", 1, 100, "LaunchVY", 0)
		Kit.slider(gBall, S, "Высота центра над землёй", 0, 8, "GroundOffset", 2)
		Kit.slider(gBall, S, "Радиус прибытия (студы)", 0.2, 10, "ArriveRadius", 1)
		Kit.slider(gBall, S, "Макс. дистанция ходьбы (студы)", 10, 300, "MaxWalkDist", 0)

		local gCurve = Kit.foldout(h, "Закрутка")
		Kit.toggle(gCurve, S, "Сбрасывать закрутку (жать R до пустого)", "ResetCurve")
		Kit.slider(gCurve, S, "Макс. нажатий", 1, 8, "CurveMaxPresses", 0)
		Kit.slider(gCurve, S, "Ожидание обновления Curve (сек)", 0, 1, "CurveWait", 2)
		Kit.bindRow(gCurve, "Кнопка закрутки в игре", S, "GameCurveKey", { noReserve = true })

		local gPing = Kit.foldout(h, "Пинг")
		Kit.slider(gPing, S, "Множитель пинга", 0, 4, "PingMult", 2)
		Kit.slider(gPing, S, "Поправка к rtt (сек)", -0.2, 0.5, "PingOffset", 3)

		local gCond = Kit.foldout(h, "Условия и блокировки")
		UI.Section(gCond, "НЕ ЗАПУСКАТЬ, ЕСЛИ У МЕНЯ ЕСТЬ")
		Kit.listToggles(gCond, BLOCK)

		Kit.guiFoldout(h, "GUI Head-Tap", W)

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if gp or Kit.listening or Kit.swallowed == input or not S.Key then
				return
			end
			if input.KeyCode == S.Key then
				trigger()
			end
		end))

		Life.track(player.CharacterRemoving:Connect(function()
			if running then
				cancelled = true
			end
		end))

		refreshWidget()

		shared.HeadTap = {
			Settings = S,
			Run = trigger,
		}
	end

	local ok, err = pcall(initHeadTap)
	if not ok then
		warn("[Yokatta] HeadTap: " .. tostring(err))
	end
end
------------------------------------------------------------
-- ВКЛАДКА AUTOUSE: AUTO DIVE
-- Вставь в САМЫЙ КОНЕЦ, после блока Head-Tap Macros
-- (и ПЕРЕД разделом «СТАРТ»). Нужен блок Macro Kit выше.
-- Призрак НЕ создаётся: берётся workspace.lagghost (делает LagGhost).
-- Если призрака нет, можно брать реального персонажа (настройка).
-- Всё выключено по умолчанию, GUI скрыт по умолчанию.
------------------------------------------------------------
do
	local function initAutoDive()
		local h = Holders.AutoUse
		local Kit = shared.YokattaMacroKit
		if not h or not Kit then
			return
		end

		local player = Players.LocalPlayer
		local StatsService = game:GetService("Stats")
		local VIM = Kit.VIM

		------------------------------------------------------------
		-- НАСТРОЙКИ (всё меняется из панели)
		------------------------------------------------------------
		local S = {
			Enabled = false,
			Key = nil, -- бинд вкл/выкл

			-- клавиши в игре
			GameDive = Enum.KeyCode.Q,
			GameLeft = Enum.KeyCode.A,
			GameRight = Enum.KeyCode.D,
			GameJump = Enum.KeyCode.Space,

			-- детекция мяча
			BallName = "Football",
			Radius = 85,
			MinSpeed = 64,
			Dot = 0.42,
			MinFwd = 0.9,
			NearLimit = 24, -- макс. дистанция траектории до цели (студы)
			HighY = 3.2, -- выше этого мяч считается высоким (прыжок)
			SimSteps = 35,
			SimDt = 0.04,

			-- скорость реакции
			MinT = 0.08, -- не нырять, если до мяча меньше (сек)
			MaxT = 0.75, -- не нырять, если до мяча больше (сек)
			Cooldown = 0.10, -- пауза между дайвами (сек)
			SideLead = 0.02, -- боковая клавиша за N сек до дайва
			JumpGap = 0.015, -- пауза между дайвом и прыжком
			DiveHold = 0.02, -- удержание клавиши дайва

			-- пинг
			UseRealPing = true,
			FallbackPingMs = 120,
			PingSmooth = 0.25, -- 1 = без сглаживания
			PingMin = 0,
			PingMax = 1,
			PingMult = 1, -- 1 = полный пинг, 0.5 = односторонний
			PingOffset = 0, -- + раньше, - позже

			-- поворот и прыжок
			UseJump = true,
			LockRotation = true, -- держать персонажа лицом по камере во время дайва
			LockTime = 0.8,
			UseRealIfNoGhost = true,

			-- GUI (по умолчанию скрыт)
			GuiShown = false,
		}

		------------------------------------------------------------
		-- ПИНГ
		------------------------------------------------------------
		local function readPing()
			local ok, ms = pcall(function()
				return Life.dataPing()
			end)
			if ok and ms and ms > 0 then
				return ms / 1000
			end
			return nil
		end

		local pingSec = S.FallbackPingMs / 1000
		local function updatePing()
			if not S.UseRealPing then
				pingSec = S.FallbackPingMs / 1000
				return
			end
			local p = readPing()
			if p then
				p = math.clamp(p, S.PingMin, S.PingMax)
				pingSec = pingSec + (p - pingSec) * math.clamp(S.PingSmooth, 0.01, 1)
			end
		end

		local function getLead()
			return math.max(0, pingSec * S.PingMult + S.PingOffset)
		end

		------------------------------------------------------------
		-- СОСТОЯНИЕ
		------------------------------------------------------------
		local busy = false
		local lastDive = -10
		local dives = 0
		local lastKind = "—"
		local lockUntil = 0
		local injecting = {}
		local lastT, lastLead = nil, 0
		local usingGhost = false

		local W = Kit.widget({
			name = "YokattaAutoDive", order = 987, x = 86, y = 28, w = 300, lines = 3,
			offText = "Auto Dive: ВЫКЛ",
		})
		W.frame.Visible = false

		local function keyHint()
			return S.Key and (" [" .. S.Key.Name .. "]") or ""
		end

		local function refreshOffText()
			if not S.Enabled then
				W.setStatus("off", "Auto Dive: ВЫКЛ" .. keyHint())
			end
		end

		local function setEnabled(v)
			S.Enabled = v and true or false
			if S.Enabled then
				W.setStatus("on", "Auto Dive: ВКЛ")
			else
				refreshOffText()
			end
		end
		refreshOffText()

		------------------------------------------------------------
		-- ПРИЗРАК
		------------------------------------------------------------
		local function getOrigin(char)
			local lg = Kit.getLG()
			if lg then
				usingGhost = true
				return lg.CFrame, lg.Parent
			end
			usingGhost = false
			if S.UseRealIfNoGhost then
				local hrp = char:FindFirstChild("HumanoidRootPart")
				if hrp then
					return hrp.CFrame, nil
				end
			end
			return nil, nil
		end

		------------------------------------------------------------
		-- ТРАЕКТОРИЯ (относительно призрака)
		------------------------------------------------------------
		local function trajectory(pos, vel, origin)
			local best, bestD, bestH = nil, 1e9, -999
			local g = Vector3.new(0, -workspace.Gravity, 0)
			local p, v = pos, vel
			for _ = 1, math.max(1, math.floor(S.SimSteps)) do
				local dd = (p - origin).Magnitude
				if dd < bestD then
					bestD, best, bestH = dd, p, p.Y - origin.Y
				end
				v = v + g * S.SimDt
				p = p + v * S.SimDt
				if p.Y < -80 then
					break
				end
			end
			return best, bestD, bestH
		end

		------------------------------------------------------------
		-- ВВОД
		------------------------------------------------------------
		local function kd(k)
			if not k then
				return
			end
			injecting[k] = (injecting[k] or 0) + 1
			pcall(function()
				VIM:SendKeyEvent(true, k, false, game)
			end)
		end

		local function ku(k)
			if not k then
				return
			end
			pcall(function()
				VIM:SendKeyEvent(false, k, false, game)
			end)
			task.delay(0.15, function()
				injecting[k] = (injecting[k] or 1) - 1
				if injecting[k] <= 0 then
					injecting[k] = nil
				end
			end)
		end

		local function wt(t)
			local s = os.clock()
			while os.clock() - s < t do
				RunService.Heartbeat:Wait()
			end
		end

		local function doDive(char, toRight, jump)
			busy = true
			if S.LockRotation then
				lockUntil = os.clock() + S.LockTime
				local hum = char:FindFirstChildOfClass("Humanoid")
				if hum then
					Life.lockRot(hum)
				end
			end

			local sideKey = toRight and S.GameRight or S.GameLeft
			local ok, err = pcall(function()
				kd(sideKey)
				wt(S.SideLead)
				kd(S.GameDive)
				if jump then
					wt(S.JumpGap)
					kd(S.GameJump)
					wt(S.DiveHold)
					ku(S.GameDive)
					ku(S.GameJump)
				else
					wt(S.DiveHold)
					ku(S.GameDive)
				end
			end)
			-- гарантированно отпускаем всё
			ku(S.GameDive)
			ku(S.GameJump)
			ku(S.GameLeft)
			ku(S.GameRight)
			if not ok then
				warn("[Yokatta] AutoDive: " .. tostring(err))
			end

			lastDive = os.clock()
			dives += 1
			lastKind = jump and "DIVE+JUMP" or "DIVE"
			busy = false
		end

		-- фиксируем поворот по камере, пока идёт дайв
		Life.track(RunService.RenderStepped:Connect(function()
			if lockUntil == 0 then
				return
			end
			local char = player.Character
			if os.clock() >= lockUntil then
				lockUntil = 0
				local hum = char and char:FindFirstChildOfClass("Humanoid")
				if hum then
					Life.unlockRot(hum)
				end
				return
			end
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local cam = workspace.CurrentCamera
			if not hrp or not cam then
				return
			end
			local f = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
			if f.Magnitude > 0.1 then
				hrp.CFrame = CFrame.new(hrp.Position, hrp.Position + f.Unit)
			end
		end))

		------------------------------------------------------------
		-- ОСНОВНОЙ ЦИКЛ
		------------------------------------------------------------
		local params = OverlapParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude

		local infoTimer = 0
		Life.track(RunService.Heartbeat:Connect(function(dt)
			updatePing()

			infoTimer += dt
			if infoTimer >= 0.2 then
				infoTimer = 0
				W.setInfo(1, string.format("Пинг %d мс | упреждение %d мс", math.floor(pingSec * 1000 + 0.5), math.floor(getLead() * 1000 + 0.5)))
				W.setInfo(2, string.format("Дайвов: %d | последний: %s", dives, lastKind))
				W.setInfo(3, string.format("Цель: %s | до мяча: %s", usingGhost and "lagghost" or "персонаж", lastT and string.format("%.2f с", lastT) or "—"))
			end

			if not S.Enabled then
				return
			end
			if not VIM then
				W.setStatus("warn", "Нет VirtualInputManager")
				return
			end
			if busy then
				W.setStatus("danger", "Дайв!")
				return
			end

			local char = player.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not (char and hum) or hum.Health <= 0 then
				W.setStatus("idle", "Нет персонажа")
				return
			end

			local cf, ghostModel = getOrigin(char)
			if not cf then
				W.setStatus("idle", "Нет призрака (lagghost)")
				return
			end

			W.setStatus("on", "Auto Dive: ВКЛ")

			if os.clock() - lastDive < S.Cooldown then
				return
			end

			local origin, look, right = cf.Position, cf.LookVector, cf.RightVector
			local lead = getLead()

			local ignore = { char }
			if ghostModel then
				ignore[2] = ghostModel
			end
			params.FilterDescendantsInstances = ignore

			lastT = nil
			for _, o in ipairs(workspace:GetPartBoundsInRadius(origin, S.Radius, params)) do
				if o:IsA("BasePart") and (o.Name == S.BallName or (o.Parent and o.Parent.Name == S.BallName)) then
					local vel = o.AssemblyLinearVelocity
					local sp = vel.Magnitude
					local to = origin - o.Position
					local dist = to.Magnitude
					if sp >= S.MinSpeed and dist <= S.Radius and dist > 0.1 then
						if vel.Unit:Dot(to.Unit) >= S.Dot then
							local fwd = vel:Dot(look)
							if math.abs(fwd) >= S.MinFwd then
								local t = to:Dot(look) / fwd
								local tAdj = t - lead -- жмём раньше на величину пинга
								lastT = tAdj
								if tAdj >= S.MinT and tAdj <= S.MaxT then
									local point, near, height = trajectory(o.Position, vel, origin)
									if point and near <= S.NearLimit then
										local side = right:Dot(point - origin)
										local jump = S.UseJump and height >= S.HighY
										task.spawn(doDive, char, side >= 0, jump)
										break
									end
								end
							end
						end
					end
				end
			end
		end))

		------------------------------------------------------------
		-- UI
		------------------------------------------------------------
		UI.Section(h, "AUTO DIVE")
		local mainToggle = UI.Toggle(h, "Auto Dive", false, setEnabled)
		Kit.bindRow(h, "Бинд вкл/выкл", S, "Key", { canClear = true, onChange = refreshOffText })

		UI.Note(
			h,
			"Ныряет за быстрым мячом (Football), летящим на призрака LagGhost (workspace.lagghost), с упреждением по пингу. Высокие мячи берёт с прыжком. Если призрака нет, может брать реального персонажа. Бинд: нажми кнопку справа, затем клавишу (Esc/Backspace — очистить). Скорость реакции настраивается в «Реакция и тайминги» и «Пинг»."
		)

		local gKeys = Kit.foldout(h, "Клавиши в игре")
		Kit.bindRow(gKeys, "Дайв", S, "GameDive", { noReserve = true })
		Kit.bindRow(gKeys, "Влево", S, "GameLeft", { noReserve = true })
		Kit.bindRow(gKeys, "Вправо", S, "GameRight", { noReserve = true })
		Kit.bindRow(gKeys, "Прыжок", S, "GameJump", { noReserve = true })

		local gReact = Kit.foldout(h, "Реакция и тайминги")
		Kit.slider(gReact, S, "Мин. время до мяча (сек)", 0, 0.5, "MinT", 3)
		Kit.slider(gReact, S, "Макс. время до мяча (сек)", 0.1, 2, "MaxT", 2)
		Kit.slider(gReact, S, "Пауза между дайвами (сек)", 0, 1, "Cooldown", 2)
		Kit.slider(gReact, S, "Боковая клавиша заранее (сек)", 0, 0.2, "SideLead", 3)
		Kit.slider(gReact, S, "Пауза дайв → прыжок (сек)", 0, 0.2, "JumpGap", 3)
		Kit.slider(gReact, S, "Удержание дайва (сек)", 0.01, 0.2, "DiveHold", 3)

		local gPing = Kit.foldout(h, "Пинг")
		Kit.toggle(gPing, S, "Реальный пинг", "UseRealPing")
		Kit.slider(gPing, S, "Запасной пинг (мс)", 0, 500, "FallbackPingMs", 0)
		Kit.slider(gPing, S, "Сглаживание (1 = нет)", 0.01, 1, "PingSmooth", 2)
		Kit.slider(gPing, S, "Множитель пинга", 0, 4, "PingMult", 2)
		Kit.slider(gPing, S, "Поправка (сек): + раньше, - позже", -0.3, 0.5, "PingOffset", 3)
		Kit.slider(gPing, S, "Мин. пинг (сек)", 0, 1, "PingMin", 3)
		Kit.slider(gPing, S, "Макс. пинг (сек)", 0.05, 2, "PingMax", 2)

		local gDet = Kit.foldout(h, "Детекция мяча")
		Kit.slider(gDet, S, "Радиус поиска (студы)", 10, 200, "Radius", 0)
		Kit.slider(gDet, S, "Мин. скорость мяча (студ/с)", 0, 200, "MinSpeed", 0)
		Kit.slider(gDet, S, "Направление на меня (dot)", -1, 1, "Dot", 2)
		Kit.slider(gDet, S, "Мин. скорость вдоль взгляда", 0, 5, "MinFwd", 2)
		Kit.slider(gDet, S, "Макс. промах траектории (студы)", 1, 60, "NearLimit", 1)
		Kit.slider(gDet, S, "Высота «высокого» мяча", 0, 15, "HighY", 1)
		Kit.slider(gDet, S, "Шагов симуляции", 5, 100, "SimSteps", 0)
		Kit.slider(gDet, S, "Шаг симуляции (сек)", 0.01, 0.1, "SimDt", 3)

		local gMove = Kit.foldout(h, "Прыжок и поворот")
		Kit.toggle(gMove, S, "Прыгать за высокими мячами", "UseJump")
		Kit.toggle(gMove, S, "Держать поворот по камере во время дайва", "LockRotation")
		Kit.slider(gMove, S, "Время фиксации поворота (сек)", 0.1, 2, "LockTime", 2)
		Kit.toggle(gMove, S, "Без призрака брать реального персонажа", "UseRealIfNoGhost")

		Kit.guiFoldout(h, "GUI Auto Dive", W)

		------------------------------------------------------------
		-- КЛАВИШИ
		------------------------------------------------------------
		Life.track(UIS.InputBegan:Connect(function(input, gp)
			if gp or Kit.listening or Kit.swallowed == input or not S.Key then
				return
			end
			if injecting[input.KeyCode] then
				return
			end
			if input.KeyCode == S.Key then
				mainToggle.Set(not mainToggle.Get())
			end
		end))

		Life.track(player.CharacterRemoving:Connect(function()
			lockUntil = 0
		end))

		shared.AutoDive = {
			Settings = S,
			SetEnabled = function(v)
				mainToggle.Set(v)
			end,
		}
	end

	local ok, err = pcall(initAutoDive)
	if not ok then
		warn("[Yokatta] AutoDive: " .. tostring(err))
	end
end
------------------------------------------------------------
-- СТАРТ
------------------------------------------------------------
selectTab(CONFIG.Tabs[1])
Persist.load()
task.spawn(function()
	-- снимок всех настроек не бесплатный: часто сохраняем только пока панель открыта
	local n = 0
	while Gui.Parent do
		task.wait(3)
		n += 1
		if isOpen or n % 10 == 0 then
			Persist.save()
		end
	end
end)
task.wait(0.1)
openPanel()

local API = {
	Gui = Gui,
	Colors = C,
	Look = Look, -- Look.SetTheme("black") / Look.SetLang("en")
	Pages = Holders, -- API.Pages.Stats / .Utilities / .Esp / .AutoUse / .Troll / .Settings
	Open = openPanel,
	Close = closePanel,
	Toggle = togglePanel,
	SelectTab = selectTab,
	UI = UI, -- компоненты для вкладок: Section / Note / Toggle / Choice / Slider / Button
	LagGhost = LagGhost,
}

-- Полная выгрузка: вызывается автоматически при повторном запуске скрипта
function API.Unload()
	if not Life.alive then
		return
	end
	Persist.save(true)
	Life.alive = false
	Persist.Loading = true -- выключение функций ниже не должно попасть в сохранение

	-- выключаем всё, что что-то меняет в игре (скорость, Magnet, Lock-On, касты, режимы…)
	for _, rec in ipairs(Persist.List) do
		if rec.kind == "toggle"
			and (Persist.SwitchLabels[rec.label] or (rec.section and Persist.SwitchSections[rec.section]))
		then
			pcall(function()
				if rec.get() then
					rec.set(false)
				end
			end)
		end
	end
	pcall(closePanel)

	for c in pairs(Life.conns) do
		pcall(function()
			c:Disconnect()
		end)
	end
	table.clear(Life.conns)
	for name in pairs(Life.rs) do
		pcall(function()
			RunService:UnbindFromRenderStep(name)
		end)
	end
	for name in pairs(Life.cas) do
		pcall(function()
			game:GetService("ContextActionService"):UnbindAction(name)
		end)
	end

	local function sweep(holder)
		for _, g in ipairs(holder:GetChildren()) do
			if string.sub(g.Name, 1, 7) == "Yokatta" or g.Name == "lagghost" then
				g:Destroy()
			end
		end
	end
	sweep(parent)
	sweep(workspace)
	for _, p in ipairs(Players:GetPlayers()) do
		local hrp = p.Character and p.Character:FindFirstChild("HumanoidRootPart")
		if hrp then
			sweep(hrp)
		end
	end
end

local env = getgenv and getgenv() or shared
env.Yokatta = API

return API
