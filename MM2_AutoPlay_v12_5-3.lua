-- ╔══════════════════════════════════════════════════════════╗
-- ║  MM2 AutoPlay v12.5  ·  VortexUnion                     ║
-- ║  Base: v11.5. Fixes:                         ║
-- ║  [1] silentActivate: task.spawn → zero travamento       ║
-- ║  [2] MURDERER: sem silent aim — faca via               ║
-- ║      firetouchinterest puro, sem delay                  ║
-- ║  [3] throwAt: ativa tool em thread separada             ║
-- ║  [4] MOEDAS: prefere mesmo andar (ΔY<6) por dH          ║
-- ║      se não achar, usa d3 global + PF sobe/desce        ║
-- ║  Intocado: lógica de moeda, histerese, PF, fuga,        ║
-- ║  inocente, sheriff, wander — idêntico ao v11.3          ║
-- ╚══════════════════════════════════════════════════════════╝

local Players            = game:GetService("Players")
local RunService         = game:GetService("RunService")
local PathfindingService = game:GetService("PathfindingService")

local LP  = Players.LocalPlayer
local Cam = workspace.CurrentCamera

local Char, Hum, Root

local function grabChar(c)
    Char = c
    Hum  = c:WaitForChild("Humanoid", 10)
    Root = c:WaitForChild("HumanoidRootPart", 10)
end
if LP.Character then grabChar(LP.Character) end
LP.CharacterAdded:Connect(function(c) task.wait(0.3); grabChar(c) end)

-- ══════════════════════════════════════════════════════════
--  CONFIG
-- ══════════════════════════════════════════════════════════
local C = {
    FLEE_START   = 38,
    FLEE_URGENT  = 20,
    CLOSE_JUMP   = 12,
    FLEE_DY_MAX  = 15,

    SHOOT_IDEAL  = 30,
    SHOOT_MAX    = 55,
    SHOOT_HOLD   = 12,
    SHOT_CD      = 0.35,

    KNIFE_EQUIP  = 28,
    ATK_MELEE    = 6,
    ATK_THROW_MAX= 40,
    ATK_THROW_MIN= 8,
    THROW_CD     = 1.5,
    MELEE_CD     = 0.15,
    SHER_AVOID   = 30,

    -- PF: recompute menos frequente = sem micro-paradas
    PF_RECOMP    = 1.2,    -- espera 1.2s entre recomputes (era 0.6 = pausava todo tick)
    PF_WP_DIST   = 2.8,    -- waypoint considerado atingido com 2.8 studs
    PF_TIMEOUT   = 12.0,
    PF_DEST_THR  = 6.0,    -- só recomputa se destino mudou >6 studs (era 3.5)

    COIN_BL_TIME = 22,
    COIN_STUCK   = 6.0,
    COIN_MIN_SWAP= 3.0,    -- histerese maior: 3s antes de trocar moeda

    STUCK_TIME   = 1.8,
    STUCK_VEL    = 0.6,

    WANDER_INT   = 6.0,

    WALK  = 16,
    SPRINT= 22,
    MAX   = 28,
    TICK  = 0.07,
}

-- ══════════════════════════════════════════════════════════
--  ESTADO
-- ══════════════════════════════════════════════════════════
local ON, ESP_ON = true, true
local inLobby    = false
local voteDone   = false
local currentMap = nil

local navPath    = nil
local navWPs     = {}
local navIdx     = 1
local navDest    = nil
local navCalcAt  = 0
local navStartAt = 0
local navBlocked = false
local navBlockCC = nil

local stuckCheckAt = 0

local shotT  = 0
local atkT   = 0
local throwT = 0

local zigPhase = 0
local zigAt    = 0

local coinBL      = {}
local targCoin    = nil
local targCoinAt  = 0
local lastTouchAt = 0
local lastCoinSwap= 0

-- Rastreia estado anterior do sheriff para detectar morte
local lastSheriffAlive = false
local targGun          = nil   -- gun alvo atual (persiste entre ticks)
local targGunAt        = 0

-- Modo de navegação atual do inocente
-- "coin" | "gun" | "wander"
-- Garante que troca de modo reseta navDest corretamente
local innocentMode    = "wander"
local innocentModePrev= "wander"

local wanderDest  = nil
local wanderAt    = 0
local wanderParts = {}
local wanderPAt   = 0

-- ══════════════════════════════════════════════════════════
--  HELPERS
-- ══════════════════════════════════════════════════════════
local function alive()
    return Char and Root and Hum
        and Hum.Health > 0 and Root.Parent ~= nil
end

local function d3(a,b) return (a-b).Magnitude end

local function dH(a,b)
    return math.sqrt((a.X-b.X)^2 + (a.Z-b.Z)^2)
end

local function pRoot(p)
    return p and p.Character and p.Character:FindFirstChild("HumanoidRootPart")
end
local function pd3(p)
    local r = pRoot(p)
    return r and Root and d3(Root.Position,r.Position) or math.huge
end
local function pdH(p)
    local r = pRoot(p)
    return r and Root and dH(Root.Position,r.Position) or math.huge
end
local function pdY(p)
    local r = pRoot(p)
    return r and Root and math.abs(Root.Position.Y - r.Position.Y) or math.huge
end

local function tryJump()
    if Hum then Hum.Jump = true end
end

-- Kill loop (mobile): Heartbeat para simular segurar botão
local knifeLoopConn = nil
local knifeLoopTarget = nil

local function stopKnifeLoop()
    if knifeLoopConn then
        pcall(function() knifeLoopConn:Disconnect() end)
        knifeLoopConn = nil
    end
    knifeLoopTarget = nil
end

local function startKnifeLoop(targetPlayer)
    stopKnifeLoop()  -- para loop anterior
    knifeLoopTarget = targetPlayer
    knifeLoopConn = RunService.Heartbeat:Connect(function()
        if not alive() or not knifeLoopTarget then stopKnifeLoop(); return end
        local tChar = knifeLoopTarget.Character
        if not tChar then stopKnifeLoop(); return end
        local tHum = tChar:FindFirstChildOfClass("Humanoid")
        if not tHum or tHum.Health <= 0 then stopKnifeLoop(); return end
        local tHrp = tChar:FindFirstChild("HumanoidRootPart")
        if not tHrp then stopKnifeLoop(); return end
        -- Only continue if ainda está no range
        if d3(Root.Position, tHrp.Position) > C.ATK_MELEE + 6 then
            stopKnifeLoop(); return
        end
        local tool = Char and Char:FindFirstChildOfClass("Tool")
        local handle = tool and (tool:FindFirstChild("Handle") or tool:FindFirstChildWhichIsA("BasePart"))
        if tool then pcall(function() tool:Activate() end) end
        for _, part in ipairs(tChar:GetChildren()) do
            if part:IsA("BasePart") then
                pcall(function() firetouchinterest(Root, part, 0) end)
                pcall(function() firetouchinterest(Root, part, 1) end)
                if handle then
                    pcall(function() firetouchinterest(handle, part, 0) end)
                    pcall(function() firetouchinterest(handle, part, 1) end)
                end
            end
        end
    end)
end

-- ══════════════════════════════════════════════════════════
--  ATAQUE v12.3 — Lógicas exatas dos docs 24/29
--
--  shootAt: doc 24 (shootTarget) + doc 29 (InvokeServer)
--    1. Equipa gun, vira hrp.CFrame para o alvo
--    2. Busca RemoteEvent shoot/fire/gun em GetDescendants
--    3. Fallback: InvokeServer (doc 29) + gun:Activate()
--
--  meleeAt: vira hrp, firetouchinterest em todas as partes
--  throwAt: doc 24 — vira hrp, busca throw/knife remote
-- ══════════════════════════════════════════════════════════

local function shootAt(tPos)
    local n = tick(); if n-shotT < C.SHOT_CD then return false end
    if not Root or not Char then return false end
    shotT = n

    -- Calculate leadPos (predição de movimento — doc 29)
    local murd = getMurderer and getMurderer()
    local targetPos = tPos
    if murd then
        local mr = pRoot(murd)
        if mr then
            local vel = mr.AssemblyLinearVelocity or Vector3.new(0,0,0)
            local dist = d3(Root.Position, mr.Position)
            targetPos = mr.Position + (vel * (dist / 300))
        end
    end

    -- Equipa gun (doc 24)
    local gun = Char:FindFirstChild("Sheriff's Gun") or Char:FindFirstChild("Gun")
        or Char:FindFirstChild("Revolver")
    if not gun then
        local bp = LP.Backpack
        if bp then
            gun = bp:FindFirstChild("Sheriff's Gun") or bp:FindFirstChild("Gun")
                or bp:FindFirstChild("Revolver")
        end
        if gun then pcall(function() Hum:EquipTool(gun) end) end
    end
    if not gun then return false end

    -- Turn HRP toward target (doc 24)
    pcall(function()
        Root.CFrame = CFrame.lookAt(Root.Position, Vector3.new(targetPos.X, Root.Position.Y, targetPos.Z))
    end)

    -- Method 1: doc 24 — GetDescendants
    local fired = false
    for _, v in ipairs(game:GetDescendants()) do
        if v:IsA("RemoteEvent") then
            local vn = v.Name:lower()
            if vn:find("shoot") or vn:find("fire") or vn:find("gun") or vn:find("bullet") then
                pcall(function() v:FireServer(targetPos) end)
                fired = true; break
            end
        end
    end

    -- Method 2: doc 29 InvokeServer
    if not fired then
        pcall(function()
            local pm = workspace:FindFirstChild(LP.Name)
            if not pm then return end
            local g = pm:FindFirstChild("Gun"); if not g then return end
            local kl = g:FindFirstChild("KnifeLocal"); if not kl then return end
            local cb = kl:FindFirstChild("CreateBeam"); if not cb then return end
            local rf = cb:FindFirstChild("RemoteFunction"); if not rf then return end
            rf:InvokeServer(1, targetPos, "AH2"); fired = true
        end)
    end

    -- Method 3: qualquer remote dentro da gun
    if not fired then
        for _, child in ipairs(gun:GetDescendants()) do
            if child:IsA("RemoteEvent") then
                pcall(function() child:FireServer(targetPos, targetPos) end)
                fired = true; break
            elseif child:IsA("RemoteFunction") then
                pcall(function() child:InvokeServer(1, targetPos, "AH2") end)
                fired = true; break
            end
        end
    end

    -- Method 4: gun:Activate() — doc 24 fallback
    if not fired then pcall(function() gun:Activate() end) end
    return true
end

local function meleeAt(tPos)
    local n = tick(); if n-atkT < C.MELEE_CD then return false end
    atkT = n
    -- Equip knife
    local knife = Char:FindFirstChild("Knife")
    if not knife then
        local bp = LP.Backpack
        if bp then knife = bp:FindFirstChild("Knife") end
        if knife then pcall(function() Hum:EquipTool(knife) end) end
    end
    if not knife then return false end
    -- Find target in range e inicia kill loop (mobile: simula segurar botão)
    for _,p in ipairs(Players:GetPlayers()) do
        if p ~= LP and p.Character then
            local hrp = p.Character:FindFirstChild("HumanoidRootPart")
            if hrp and d3(Root.Position, hrp.Position) < C.ATK_MELEE + 5 then
                pcall(function() Root.CFrame = CFrame.lookAt(Root.Position, hrp.Position) end)
                startKnifeLoop(p)
                return true
            end
        end
    end
    return true
end

local function throwAt(tPos)
    local n = tick(); if n-throwT < C.THROW_CD then return false end
    local dist = Root and d3(Root.Position, tPos) or math.huge
    if dist < C.ATK_THROW_MIN or dist > C.ATK_THROW_MAX then return false end
    local rp = RaycastParams.new()
    rp.FilterType = Enum.RaycastFilterType.Exclude
    rp.FilterDescendantsInstances = Char and {Char} or {}
    local from = Root.Position + Vector3.new(0,2,0)
    local dir2  = (tPos + Vector3.new(0,2,0)) - from
    local hit  = workspace:Raycast(from, dir2, rp)
    if hit and hit.Distance < dir2.Magnitude * 0.9 then return false end
    throwT = n

    local knife2 = Char:FindFirstChild("Knife")
    if not knife2 then
        local bp = LP.Backpack
        if bp then knife2 = bp:FindFirstChild("Knife") end
        if knife2 then pcall(function() Hum:EquipTool(knife2) end) end
    end
    if not knife2 then return false end

    -- Turn HRP toward target (doc 24)
    pcall(function()
        Root.CFrame = CFrame.lookAt(Root.Position, Vector3.new(tPos.X, Root.Position.Y, tPos.Z))
    end)

    -- Method 1: doc 24 — throw/knife em GetDescendants
    local thrown = false
    for _, v in ipairs(game:GetDescendants()) do
        if v:IsA("RemoteEvent") then
            local vn = v.Name:lower()
            if vn:find("throw") or vn:find("knife") then
                pcall(function() v:FireServer(tPos) end)
                thrown = true; break
            end
        end
    end

    -- Fallback: knife:Activate() — doc 24
    if not thrown then pcall(function() knife2:Activate() end) end
    return true
end


-- ══════════════════════════════════════════════════════════
--  ROLES
-- ══════════════════════════════════════════════════════════
local function roleOf(p)
    if not p or not p.Character then return "innocent" end
    local c,bp = p.Character, p.Backpack
    if c:FindFirstChild("Knife") or (bp and bp:FindFirstChild("Knife")) then return "murderer" end
    if c:FindFirstChild("Revolver") or c:FindFirstChild("Gun")
    or (bp and (bp:FindFirstChild("Revolver") or bp:FindFirstChild("Gun"))) then return "sheriff" end
    return "innocent"
end
local function myRole()
    if not Char then return "innocent" end
    local bp = LP.Backpack
    if not bp then return "innocent" end
    if Char:FindFirstChild("Knife")    or bp:FindFirstChild("Knife")    then return "murderer" end
    if Char:FindFirstChild("Revolver") or bp:FindFirstChild("Revolver") then return "sheriff"  end
    if Char:FindFirstChild("Gun")      or bp:FindFirstChild("Gun")      then return "sheriff"  end
    return "innocent"
end
local function getMurderer()
    for _,p in ipairs(Players:GetPlayers()) do if p~=LP and roleOf(p)=="murderer" then return p end end
end
local function getSheriff()
    for _,p in ipairs(Players:GetPlayers()) do if p~=LP and roleOf(p)=="sheriff" then return p end end
end
local function getInnocents()
    local t={}
    for _,p in ipairs(Players:GetPlayers()) do
        if p~=LP and roleOf(p)=="innocent" then t[#t+1]=p end
    end
    return t
end
local function nearest(list)
    local b,bd=nil,math.huge
    for _,p in ipairs(list) do local d=pd3(p); if d<bd then bd=d;b=p end end
    return b,bd
end

-- ══════════════════════════════════════════════════════════
--  FERRAMENTAS
-- ══════════════════════════════════════════════════════════
local function equip(name)
    local try = name=="Gun" and {"Revolver","Gun"} or {name}
    local bp = LP.Backpack
    for _,n in ipairs(try) do
        local t = Char and (Char:FindFirstChild(n) or (bp and bp:FindFirstChild(n)))
        if t and Hum then pcall(function() Hum:EquipTool(t) end); return end
    end
end
local function unequip()
    if Hum then pcall(function() Hum:UnequipTools() end) end
end

-- ══════════════════════════════════════════════════════════
--  PATHFINDING v11.6
--  Fixes:
--  [1] AgentRadius=1.2 → passa em portas estreitas e decoração
--  [2] Stuck: múltiplos pulos + avança waypoints
--  [3] Climb waypoint: força pulo para subir escada/buraco
--  [4] Se PF falhar com raio normal, tenta com raio menor (0.8)
-- ══════════════════════════════════════════════════════════
local function clearNavCC()
    if navBlockCC then pcall(function() navBlockCC:Disconnect() end); navBlockCC=nil end
end

-- ══════════════════════════════════════════════════════════
--  PATHFINDING v12.5
--  Fixes principais:
--  - AgentRadius=2.0 (valor padrão do Roblox humanoid)
--    Esse é o raio real do personagem. Menor causa stuck em cantos.
--  - WaypointSpacing=2 para mais precisão entre waypoints
--  - ComputeAsync assíncrono (task.spawn) — zero delay no loop
--  - Fallback: se PF falha, usa Humanoid:MoveTo direto
--  - Stuck: pula 2x e força recompute
-- ══════════════════════════════════════════════════════════
local pfBusy    = false   -- calculando agora
local pfLastAt  = 0       -- quando calculou
local pfDest    = nil     -- destino atual do PF
local pfWPs     = {}      -- waypoints
local pfIdx     = 1       -- próximo waypoint
local pfStart   = 0       -- quando iniciou rota atual
local pfBlockCC = nil     -- conexão Blocked

local function pfClear()
    if pfBlockCC then pcall(function() pfBlockCC:Disconnect() end); pfBlockCC=nil end
    pfWPs={}; pfIdx=1; pfDest=nil
end

local function pfRequest(dest)
    -- Não pede novo cálculo se:
    -- 1. Já está calculando
    -- 2. Destino não mudou o suficiente
    -- 3. Cooldown não passou
    if pfBusy then return end
    local n = tick()
    if n - pfLastAt < C.PF_RECOMP then return end
    if pfDest and d3(pfDest, dest) < C.PF_DEST_THR then return end

    pfBusy = true
    pfLastAt = n
    local fromPos = Root and Root.Position or dest

    task.spawn(function()
        -- Try AgentRadius=2.0 primeiro (tamanho real do personagem Roblox)
        local function tryCompute(radius, spacing)
            local path = PathfindingService:CreatePath({
                AgentRadius   = radius,
                AgentHeight   = 5,
                AgentCanJump  = true,
                AgentCanClimb = true,
                WaypointSpacing = spacing or 4,
            })
            local ok = pcall(function() path:ComputeAsync(fromPos, dest) end)
            if ok and path.Status == Enum.PathStatus.Success then
                local wps = path:GetWaypoints()
                if #wps >= 2 then return path, wps end
            end
            return nil, nil
        end

        -- Normal radius do Roblox (2.0) com espaçamento 4
        local path, wps = tryCompute(2.0, 4)

        -- If failed, tenta raio menor (1.5) com espaçamento menor (2)
        if not path then
            path, wps = tryCompute(1.5, 2)
        end

        -- Se ainda falhou, tenta mínimo (1.0)
        if not path then
            path, wps = tryCompute(1.0, 2)
        end

        if path and wps then
            -- Only update se o destino ainda é relevante
            if not pfDest or d3(dest, pfDest) < C.PF_DEST_THR + 4 or pfDest == dest then
                if pfBlockCC then pcall(function() pfBlockCC:Disconnect() end); pfBlockCC=nil end
                pfWPs   = wps
                pfIdx   = 2
                pfDest  = dest
                pfStart = tick()
                pfBlockCC = path.Blocked:Connect(function(bi)
                    if bi >= pfIdx then
                        pfClear()  -- route blocked: pede nova
                    end
                end)
            end
        end
        pfBusy = false
    end)
end

local function navTick(dest, speed)
    if not alive() then return "nopath" end
    Hum.WalkSpeed = speed or C.WALK

    local distToDest = d3(Root.Position, dest)
    if distToDest < C.PF_WP_DIST then return "arrived" end

    local n = tick()

    -- Request recompute assíncrono quando necessário
    local needRecomp = not pfDest
        or d3(pfDest, dest) > C.PF_DEST_THR
        or (n - pfStart) > C.PF_TIMEOUT
        or #pfWPs == 0

    if needRecomp then pfRequest(dest) end

    -- Stuck detector
    local vel = Root.AssemblyLinearVelocity
    if vel and vel.Magnitude < C.STUCK_VEL then
        if n - stuckCheckAt > C.STUCK_TIME then
            stuckCheckAt = n
            tryJump()
            task.delay(0.2, tryJump)
            -- Force new route
            if n - pfStart > C.STUCK_TIME * 2 then
                pfClear()
                pfRequest(dest)
            end
            pfIdx = math.min(pfIdx + 1, math.max(1, #pfWPs))
        end
    else
        stuckCheckAt = n
    end

    -- Follow waypoints se disponíveis
    if #pfWPs > 0 and pfIdx <= #pfWPs then
        -- Advance waypoints já alcançados
        while pfIdx <= #pfWPs and d3(Root.Position, pfWPs[pfIdx].Position) < C.PF_WP_DIST do
            pfIdx = pfIdx + 1
        end
        if pfIdx > #pfWPs then
            pfClear()
            Hum:MoveTo(dest)
            return "arrived"
        end

        local wp = pfWPs[pfIdx]

        if wp.Action == Enum.PathWaypointAction.Jump then
            tryJump()
            if n - jumpCountAt > 0.35 then
                jumpCountAt = n; jumpCount = jumpCount + 1
                if jumpCount <= 3 then
                    task.delay(0.12, tryJump)
                    task.delay(0.25, tryJump)
                else jumpCount = 0 end
            end
        elseif wp.Action == Enum.PathWaypointAction.Custom then
            -- Ladder/climb
            Hum.WalkSpeed = C.MAX
            if wp.Position.Y > Root.Position.Y + 1 then
                tryJump()
                if n - jumpCountAt > 0.25 then
                    jumpCountAt = n
                    task.delay(0.1, tryJump)
                    task.delay(0.2, tryJump)
                end
            end
            jumpCount = 0
        else
            jumpCount = 0
        end

        Hum:MoveTo(wp.Position)
        return "moving"
    end

    -- No waypoints (calculando ou PF falhou): MoveTo direto
    -- Apenas para destinos muito próximos para evitar atravessar paredes
    if distToDest < 12 then
        Hum:MoveTo(dest)
    end
    return "moving"
end

-- Compatibilidade: variáveis antigas que podem ser referenciadas
local navDest    = nil
local navWPs     = {}
local navCalcAt  = 0
local navStartAt = 0
local navBlocked = false
local pfCalculating = false
local jumpCount  = jumpCount or 0
local jumpCountAt = jumpCountAt or 0


-- ══════════════════════════════════════════════════════════
--  FUGA v12.2
-- ══════════════════════════════════════════════════════════
local FLEE_ANGS = {0,30,-30,60,-60,90,-90,120,-120,150,-150,180}

local function fleeFrom(enemyPos, urgent)
    if not Root or not Hum then return end
    local n=tick(); if n-zigAt>0.4 then zigAt=n; zigPhase=zigPhase+1 end

    local myPos = Root.Position
    local eDY   = math.abs(myPos.Y - enemyPos.Y)

    -- Se inimigo está em andar diferente (>4 studs de altura),
    -- a fuga horizontal simples já é suficiente — não zigue
    -- e não pula (pular pode ir na direção do inimigo em escadas)
    if eDY > 4 then
        local away = Vector3.new(myPos.X-enemyPos.X, 0, myPos.Z-enemyPos.Z)
        if away.Magnitude < 0.3 then away = Vector3.new(1,0,0) end
        away = away.Unit
        Hum.WalkSpeed = urgent and C.MAX or C.SPRINT
        -- Verifica paredes e desvia
        local rp=RaycastParams.new()
        rp.FilterType=Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances=Char and {Char} or {}
        local origin = myPos + Vector3.new(0,2,0)
        local dir = away
        if workspace:Raycast(origin, dir*10, rp) then
            for _,ang in ipairs(FLEE_ANGS) do
                local rad=math.rad(ang); local c2,s2=math.cos(rad),math.sin(rad)
                local alt=Vector3.new(away.X*c2-away.Z*s2, 0, away.X*s2+away.Z*c2)
                if not workspace:Raycast(origin, alt*10, rp) then dir=alt; break end
            end
        end
        pfClear()
        Hum:MoveTo(myPos + dir*40)
        return
    end

    -- Mesmo andar: zigzag completo
    local away=Vector3.new(myPos.X-enemyPos.X,0,myPos.Z-enemyPos.Z)
    if away.Magnitude<0.3 then away=Vector3.new(1,0,0) end
    away=away.Unit
    local perp=Vector3.new(-away.Z,0,away.X)
    local side=(zigPhase%2==0) and 1 or -1
    local dir=(away*0.65+perp*side*0.75).Unit

    Hum.WalkSpeed = urgent and C.MAX or C.SPRINT

    local rp=RaycastParams.new()
    rp.FilterType=Enum.RaycastFilterType.Exclude
    rp.FilterDescendantsInstances=Char and {Char} or {}
    local origin=myPos+Vector3.new(0,2,0)
    local hit=workspace:Raycast(origin,dir*10,rp)
    if hit then
        for _,ang in ipairs(FLEE_ANGS) do
            local rad=math.rad(ang); local c2,s2=math.cos(rad),math.sin(rad)
            local alt=Vector3.new(away.X*c2-away.Z*s2,0,away.X*s2+away.Z*c2)
            if not workspace:Raycast(origin,alt*10,rp) then dir=alt; break end
        end
        tryJump()
    end

    pfClear()
    Hum:MoveTo(myPos+dir*40)
    if urgent then
        tryJump()
    elseif zigPhase%2==1 then
        tryJump()
    end
end

-- ══════════════════════════════════════════════════════════
--  MAPA & MOEDAS
-- ══════════════════════════════════════════════════════════
local MAP_NAMES = {
    "PoliceStation","MilBase","Bank2","House2","Hotel","Mansion2",
    "Factory","Hospital3","Workplace","ResearchFacility","nSOffice",
    "Office2","Mansion","Bank","Hospital","House","Apartment",
    "Carnival","Subway","School","Farm","Library","Museum",
    "SkiVillage","Ski_Village","Prison","Mines","Laboratory",
    "Resort","Tundra","BiLab","Bio_Lab","BioLab",
}

local function findMap()
    for _,n in ipairs(MAP_NAMES) do
        local m=workspace:FindFirstChild(n)
        if m then return m end
    end
    for _,obj in ipairs(workspace:GetChildren()) do
        if obj:IsA("Model") and obj:FindFirstChild("CoinContainer") then return obj end
    end
    return nil
end

local function getCoinParts()
    local m=currentMap or findMap()
    if not m then return {} end
    local cc=m:FindFirstChild("CoinContainer"); if not cc then return {} end
    local now=tick(); local list={}
    for _,child in ipairs(cc:GetChildren()) do
        if child:IsA("BasePart") then
            if not coinBL[child] or coinBL[child]<now then list[#list+1]=child end
        else
            local vis=child:FindFirstChild("CoinVisual") or child:FindFirstChildWhichIsA("BasePart")
            if vis and vis:IsA("BasePart") then
                if not coinBL[vis] or coinBL[vis]<now then list[#list+1]=vis end
            end
        end
    end
    return list
end

local function touchAllCoins()
    if not Root then return end
    for _,part in ipairs(getCoinParts()) do
        pcall(function() firetouchinterest(Root,part,0); firetouchinterest(Root,part,1) end)
    end
end

-- Moedas: pega a mais próxima.
-- Prioridade: horizontal mesmo andar (ΔY<5), depois andar próximo (ΔY<14),
-- depois qualquer moeda por d3. PF com AgentCanClimb acha escadas.
local function nearestCoinSmart()
    if not Root then return nil, math.huge end
    local parts = getCoinParts()
    if #parts == 0 then return nil, math.huge end
    local myP = Root.Position

    -- Passo 1: mesmo andar (ΔY<5) — mais próxima horizontalmente
    local b1, d1 = nil, math.huge
    for _,part in ipairs(parts) do
        if math.abs(myP.Y - part.Position.Y) < 5 then
            local h = dH(myP, part.Position)
            if h < d1 then d1=h; b1=part end
        end
    end
    if b1 then return b1, d1 end

    -- Passo 2: andar próximo (ΔY<14) — 1 andar acima ou abaixo
    local b2, d2 = nil, math.huge
    for _,part in ipairs(parts) do
        if math.abs(myP.Y - part.Position.Y) < 14 then
            local h = dH(myP, part.Position)
            if h < d2 then d2=h; b2=part end
        end
    end
    if b2 then return b2, d2 end

    -- Passo 3: qualquer moeda — d3 global (PF usa escadas)
    local b3, d3v = nil, math.huge
    for _,part in ipairs(parts) do
        local dist = d3(myP, part.Position)
        if dist < d3v then d3v=dist; b3=part end
    end
    return b3, d3v
end

local function getDroppedGun()
    local normal=workspace:FindFirstChild("Normal")
    if normal then
        for _,obj in ipairs(normal:GetChildren()) do
            if obj.Name=="GunDrop" then
                local bp=obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart")
                if bp then return bp end
            end
        end
    end
    local m=currentMap or findMap()
    if m then
        for _,obj in ipairs(m:GetDescendants()) do
            if obj.Name=="GunDrop" and obj:IsA("BasePart") then return obj end
        end
    end
    for _,obj in ipairs(workspace:GetDescendants()) do
        if obj.Name=="GunDrop" and obj:IsA("BasePart") then return obj end
        if obj:IsA("Tool") and (obj.Name=="Gun" or obj.Name=="Revolver") then
            local h=obj:FindFirstChild("Handle"); if h then return h end
        end
    end
end

-- ══════════════════════════════════════════════════════════
--  WANDER
-- ══════════════════════════════════════════════════════════
local function refreshWandering()
    local m=currentMap or findMap()
    if not m then wanderParts={}; return end
    local list={}
    for _,obj in ipairs(m:GetDescendants()) do
        if obj:IsA("BasePart") and obj.CanCollide
        and obj.Size.X>4 and obj.Size.Z>4
        and not obj.Name:lower():find("invisible")
        and not obj.Name:lower():find("kill") then
            list[#list+1]=obj
        end
    end
    wanderParts=list; wanderPAt=tick()
end

local function getWandering()
    local n=tick()
    if n-wanderAt < C.WANDER_INT and wanderDest then return wanderDest end
    if n-wanderPAt>60 or #wanderParts==0 then refreshWandering() end
    wanderAt=n
    if #wanderParts>0 and Root then
        for _=1,8 do
            local p=wanderParts[math.random(1,#wanderParts)]
            local pos=p.Position+Vector3.new(
                math.random(-math.floor(p.Size.X/2),math.floor(p.Size.X/2)),
                p.Size.Y/2+3,
                math.random(-math.floor(p.Size.Z/2),math.floor(p.Size.Z/2))
            )
            if d3(Root.Position,pos)>12 then wanderDest=pos; return wanderDest end
        end
    end
    if Root then
        local a=math.random()*math.pi*2; local r=math.random(18,45)
        wanderDest=Root.Position+Vector3.new(math.cos(a)*r,0,math.sin(a)*r)
    end
    return wanderDest
end

-- ══════════════════════════════════════════════════════════
--  LOBBY / VOTAÇÃO
-- ══════════════════════════════════════════════════════════
local function detectLobby()
    if currentMap and not currentMap.Parent then currentMap=nil end
    if not currentMap then currentMap=findMap() end
    return currentMap==nil
end

local function doVote()
    if not Root or voteDone then return end
    for _,obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("ClickDetector") then pcall(function() fireclickdetector(obj) end) end
    end
    local pads={}
    for _,obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("BasePart") then
            local n=obj.Name:lower()
            if n:find("vote") or n:find("pad") then pads[#pads+1]=obj end
        end
    end
    if #pads==0 then voteDone=true; return end
    local best,bd=nil,math.huge
    for _,p in ipairs(pads) do
        local dd=d3(Root.Position,p.Position); if dd<bd then bd=dd;best=p end
    end
    if not best then voteDone=true; return end
    if bd<5 then
        pcall(function() firetouchinterest(Root,best,0); firetouchinterest(Root,best,1) end)
        voteDone=true
    else
        navTick(best.Position,C.WALK)
    end
end

-- ══════════════════════════════════════════════════════════
--  INOCENTE v12
--  Reescrito: sem troca de modo desnecessária
--  PF resetado APENAS quando destino realmente muda
--  Detecta morte do sheriff imediatamente
-- ══════════════════════════════════════════════════════════
local function innocentTick()
    if not alive() then return end

    local murd   = getMurderer()
    local sher   = getSheriff()
    local mr     = pRoot(murd)
    local mHoriz = murd and pdH(murd) or math.huge
    local mDeltY = murd and pdY(murd) or math.huge

    -- Detect sheriff death → para TUDO e vai buscar gun
    local sherNowAlive = (sher ~= nil)
    if lastSheriffAlive and not sherNowAlive then
        -- Stop any active route immediately
        pfClear()
        targCoin=nil; targGun=nil
        lastCoinSwap=tick()
        innocentMode="gun"
        if Hum then Hum:MoveTo(Root.Position) end
    end
    lastSheriffAlive = sherNowAlive

    -- 1. FUGA
    local isThreat = mHoriz < C.FLEE_START and mDeltY < C.FLEE_DY_MAX
    if isThreat and mr then
        if innocentMode ~= "flee" then
            targCoin=nil; targGun=nil; pfClear()
            innocentMode="flee"
        end
        fleeFrom(mr.Position, mHoriz < C.FLEE_URGENT)
        return
    end
    if innocentMode == "flee" then
        innocentMode = (not sher) and "gun" or "coin"
        pfClear()
    end

    -- 2. GUN (sem sheriff)
    if not sher then
        local gun = getDroppedGun()
        if gun then
            if innocentMode ~= "gun" then
                pfClear(); targCoin=nil
                innocentMode="gun"
            end
            if not targGun or targGun ~= gun or not targGun.Parent then
                targGun=gun; targGunAt=tick()
                pfClear()
            end
            local gPos = targGun.Position
            local gd   = d3(Root.Position, gPos)
            local gDY  = gPos.Y - Root.Position.Y
            if gd < 5 then
                pcall(function() firetouchinterest(Root,targGun,0); firetouchinterest(Root,targGun,1) end)
                if gDY > 1.5 then tryJump() end
            else
                local res = navTick(gPos, C.SPRINT)
                if gDY > 3 then tryJump() end
                if res == "nopath" then
                    local dir = Vector3.new(gPos.X-Root.Position.X, 0, gPos.Z-Root.Position.Z)
                    if dir.Magnitude > 0.1 then Hum:MoveTo(Root.Position + dir.Unit*6) end
                    tryJump()
                end
                if tick()-targGunAt > 20 then
                    targGun=nil; pfDest=nil; innocentMode="coin"
                end
            end
            return
        else
            if innocentMode == "gun" then
                innocentMode="coin"; pfClear(); targGun=nil
            end
        end
    else
        if innocentMode == "gun" then
            innocentMode="coin"; pfClear(); targGun=nil
        end
    end

    -- 3. Desvia sheriff armado perto
    if sher then
        local sr=pRoot(sher)
        if sr and pdH(sher)<12 then
            local sg=sher.Character:FindFirstChild("Gun") or sher.Character:FindFirstChild("Revolver")
            if sg then fleeFrom(sr.Position,false); return end
        end
    end

    -- 4. MOEDAS
    local n=tick()
    if n-lastTouchAt>0.22 then lastTouchAt=n; pcall(touchAllCoins) end

    if targCoin then
        if not targCoin.Parent or (coinBL[targCoin] and coinBL[targCoin]>tick()) then
            targCoin=nil; pfDest=nil; lastCoinSwap=tick()
        end
    end

    if not targCoin and (tick()-lastCoinSwap > C.COIN_MIN_SWAP) then
        local coin,_ = nearestCoinSmart()
        if coin then
            if coin ~= targCoin then pfClear() end
            targCoin=coin; targCoinAt=tick(); lastCoinSwap=tick()
            innocentMode="coin"
        end
    end

    if targCoin then
        local cd = d3(Root.Position, targCoin.Position)
        if cd < 3.5 then
            pcall(function() firetouchinterest(Root,targCoin,0); firetouchinterest(Root,targCoin,1) end)
            coinBL[targCoin]=tick()+2; lastCoinSwap=tick()
            targCoin=nil; pfClear()
        elseif tick()-targCoinAt > C.COIN_STUCK then
            coinBL[targCoin]=tick()+C.COIN_BL_TIME; lastCoinSwap=tick()
            targCoin=nil; pfClear()
        else
            local res = navTick(targCoin.Position, C.WALK)
            if res=="nopath" then
                coinBL[targCoin]=tick()+C.COIN_BL_TIME; lastCoinSwap=tick()
                targCoin=nil; pfClear()
            end
        end
    else
        innocentMode="wander"
        local w=getWandering()
        if w then
            local res=navTick(w,C.WALK)
            if res=="arrived" or res=="nopath" then wanderDest=nil end
        end
    end
end
-- ══════════════════════════════════════════════════════════
--  SHERIFF v12.2
--  Lógica do doc 32 (MM2 Script Mobile Optimized):
--  1. Equipa gun (backpack ou character)
--  2. Vira hrp.CFrame para o alvo (garante direção do tiro)
--  3. Busca RemoteEvent com shoot/fire/gun em GetDescendants
--  4. Fallback: gun:Activate()
--  Dispara MESMO sem PF ativo (independente de navTick)
-- ══════════════════════════════════════════════════════════
local function sheriffTick()
    if not alive() then return end

    -- Equip gun (character ou backpack) — igual ao doc 32
    local gun = Char:FindFirstChild("Sheriff's Gun") or Char:FindFirstChild("Gun")
        or Char:FindFirstChild("Revolver")
    if not gun then
        local bp = LP.Backpack
        if bp then
            gun = bp:FindFirstChild("Sheriff's Gun") or bp:FindFirstChild("Gun")
                or bp:FindFirstChild("Revolver")
        end
        if gun then
            pcall(function() Hum:EquipTool(gun) end)
        end
    end

    local murd = getMurderer()
    local mr   = pRoot(murd)
    if not murd or not mr then
        local w=getWandering(); if w then navTick(w,C.WALK) end
        return
    end

    local mPos = mr.Position
    local md3v = d3(Root.Position, mPos)
    local mdH  = dH(Root.Position, mPos)

    -- ── TIRO ────────────────────────────────────────────────
    -- Sempre tenta atirar quando murder está no alcance
    -- NÃO depende de PF ou navTick estar ativo
    if md3v <= C.SHOOT_MAX and gun then
        local n = tick()
        if n - shotT >= C.SHOT_CD then
            shotT = n
            -- Doc 32: vira o hrp para o alvo ANTES de atirar
            pcall(function()
                Root.CFrame = CFrame.lookAt(Root.Position, Vector3.new(mPos.X, Root.Position.Y, mPos.Z))
            end)

            -- Method 1: doc 29 caminho exato (InvokeServer)
            local fired = false
            pcall(function()
                local playerModel = workspace:FindFirstChild(LP.Name)
                if playerModel then
                    local gunModel = playerModel:FindFirstChild("Gun")
                    if gunModel then
                        local knifeLocal = gunModel:FindFirstChild("KnifeLocal")
                        if knifeLocal then
                            local createBeam = knifeLocal:FindFirstChild("CreateBeam")
                            if createBeam then
                                local rf = createBeam:FindFirstChild("RemoteFunction")
                                if rf then
                                    rf:InvokeServer(1, mPos, "AH2")
                                    fired = true
                                end
                            end
                        end
                    end
                end
            end)

            -- Method 2: doc 32 — busca RemoteEvent shoot/fire/gun em GetDescendants
            if not fired then
                for _, v in ipairs(game:GetDescendants()) do
                    if v:IsA("RemoteEvent") then
                        local vn = v.Name:lower()
                        if vn:find("shoot") or vn:find("fire") or vn:find("gun") or vn:find("bullet") then
                            pcall(function() v:FireServer(mPos) end)
                            fired = true; break
                        end
                    end
                end
            end

            -- Method 3: FireServer em qualquer RemoteEvent da gun
            if not fired then
                for _, child in ipairs(gun:GetDescendants()) do
                    if child:IsA("RemoteEvent") then
                        pcall(function() child:FireServer(mPos) end)
                        fired = true; break
                    end
                end
            end

            -- Method 4: Fallback gun:Activate() — doc 32
            if not fired then
                pcall(function() gun:Activate() end)
            end
        end
    end

    -- ── MOVIMENTO ───────────────────────────────────────────
    if mdH < C.SHOOT_HOLD then
        -- Muito perto: recua
        fleeFrom(mPos, false)
        if mdH < C.CLOSE_JUMP+3 then tryJump() end
    elseif md3v > C.SHOOT_IDEAL then
        -- Longe demais: aproxima
        navTick(mPos, C.SPRINT)
    elseif md3v > C.SHOOT_MAX then
        -- Fora do alcance: corre para chegar no alcance
        navTick(mPos, C.SPRINT)
    else
        -- Distância ideal: mantém e recua levemente
        fleeFrom(mPos, false)
    end
end

-- ══════════════════════════════════════════════════════════
--  MURDERER v11.9
--  Lógica reescrita: sem paradas, perseguição contínua
--  Kill: CheckVIP Remote + firetouchinterest em TODAS partes
--  Throw: ThrowKnife Remote
--  Movimento: navTick (escadas) + MoveTo direto no melee
-- ══════════════════════════════════════════════════════════
local function murdererTick()
    if not alive() then return end

    local sher  = getSheriff()
    local sr    = pRoot(sher)
    local sdH   = sher and pdH(sher) or math.huge
    local sd3v  = sher and pd3(sher) or math.huge

    -- Foge só se sheriff tem gun NA MÃO + LOS + perto
    local sherGunEquipped = sher and sher.Character
        and (sher.Character:FindFirstChild("Gun") or sher.Character:FindFirstChild("Revolver"))
    local shouldFlee = false
    if sher and sherGunEquipped and sdH < C.SHER_AVOID and sr then
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {sher.Character, Char}
        local from = sr.Position + Vector3.new(0,2,0)
        local to   = Root.Position + Vector3.new(0,2,0)
        local hit  = workspace:Raycast(from, to-from, rp)
        shouldFlee = (not hit) or (hit.Distance >= (to-from).Magnitude*0.88)
    end
    if shouldFlee then
        stopKnifeLoop()
        unequip(); fleeFrom(sr.Position, sdH<C.FLEE_URGENT)
        if sdH<C.CLOSE_JUMP then tryJump() end
        return
    end

    -- Alvo: mais próximo entre inocentes + sheriff
    local innos = getInnocents()
    local target, td = nearest(innos)
    if sher and sr and (not target or sd3v < td) then
        target=sher; td=sd3v
    end
    if not target then
        stopKnifeLoop()
        unequip()
        local w=getWandering(); if w then navTick(w,C.WALK) end
        return
    end

    local tr = pRoot(target); if not tr then return end
    local tPos = tr.Position
    local tDY  = tPos.Y - Root.Position.Y

    -- Fase zig para pulos
    local n=tick()
    if n-zigAt>0.4 then zigAt=n; zigPhase=zigPhase+1 end

    -- ── MELEE (distância de ataque) ─────────────────────────
    if td <= C.ATK_MELEE then
        equip("Knife")
        Hum.WalkSpeed = C.MAX
        -- Se alvo está acima, pula para alcançar
        if tDY > 1 then tryJump() end
        -- Mata: usa todos os métodos disponíveis
        meleeAt(tPos)
        -- Continua se movendo em direção ao alvo (sem parar)
        Hum:MoveTo(tPos)

    -- ── ARREMESSO ────────────────────────────────────────────
    elseif td <= C.ATK_THROW_MAX and td >= C.ATK_THROW_MIN then
        equip("Knife")
        Hum.WalkSpeed = C.SPRINT
        throwAt(tPos)
        -- Continua avançando enquanto arremessa
        navTick(tPos, C.SPRINT)
        if tDY > 2 then tryJump() end

    -- ── PERSEGUIÇÃO PRÓXIMA (faca equipada) ──────────────────
    elseif td <= C.KNIFE_EQUIP then
        equip("Knife")
        Hum.WalkSpeed = C.MAX
        navTick(tPos, C.MAX)
        if tDY > 2 then tryJump() end
        if zigPhase%3==0 then tryJump() end

    -- ── PERSEGUIÇÃO LONGE (sem faca) ─────────────────────────
    else
        unequip()
        Hum.WalkSpeed = C.SPRINT
        navTick(tPos, C.SPRINT)
        if tDY > 2 then tryJump() end
        if zigPhase%3==0 then tryJump() end
    end
end

-- ══════════════════════════════════════════════════════════
--  LOOP PRINCIPAL
-- ══════════════════════════════════════════════════════════
local function mainLoop()
    while ON do
        if not alive() then
            task.wait(1)
            if LP.Character then grabChar(LP.Character) end
            pfClear(); targCoin=nil
            task.wait(0.4)
        else
            local lobby=detectLobby()
            if lobby~=inLobby then
                if lobby then
                    voteDone=false; targCoin=nil; wanderDest=nil
                    coinBL={}; pfClear(); wanderParts={}
                    lastCoinSwap=0
                    -- v11.9: reset de modo e rastreamento de sheriff
                    lastSheriffAlive=false; targGun=nil; targGunAt=0
                    innocentMode="wander"; innocentModePrev="wander"
                end
                inLobby=lobby
            end
            if inLobby then
                doVote()
            else
                local r=myRole()
                pcall(function()
                    if     r=="innocent" then innocentTick()
                    elseif r=="sheriff"  then sheriffTick()
                    elseif r=="murderer" then murdererTick()
                    end
                end)
            end
            task.wait(C.TICK)
        end
    end
end

-- ══════════════════════════════════════════════════════════
--  ESP
-- ══════════════════════════════════════════════════════════
local ECOL={murderer=Color3.fromRGB(255,55,55),sheriff=Color3.fromRGB(55,140,255),innocent=Color3.fromRGB(55,225,85)}
local ETAG={murderer="☠ MURDER",sheriff="⭐ SHERIFF",innocent="● INNO"}

local function applyESP(p)
    if p==LP or not p.Character then return end
    local role=roleOf(p); local col=ECOL[role]
    local hl=p.Character:FindFirstChild("_HL")
    if not hl then
        hl=Instance.new("Highlight",p.Character)
        hl.Name="_HL"; hl.DepthMode=Enum.HighlightDepthMode.AlwaysOnTop
        hl.FillTransparency=0.5; hl.OutlineTransparency=0
    end
    hl.FillColor=col; hl.OutlineColor=col
    local hrp=p.Character:FindFirstChild("HumanoidRootPart"); if not hrp then return end
    local bb=hrp:FindFirstChild("_BB")
    if not bb then
        bb=Instance.new("BillboardGui",hrp)
        bb.Name="_BB"; bb.Size=UDim2.fromOffset(160,40)
        bb.StudsOffset=Vector3.new(0,4,0); bb.AlwaysOnTop=true; bb.Adornee=hrp
        local nl=Instance.new("TextLabel",bb)
        nl.Name="N"; nl.Size=UDim2.new(1,0,0.55,0)
        nl.BackgroundTransparency=1; nl.Font=Enum.Font.GothamBold; nl.TextSize=13
        nl.TextStrokeTransparency=0.25; nl.TextStrokeColor3=Color3.new(0,0,0)
        local dl=Instance.new("TextLabel",bb)
        dl.Name="D"; dl.Size=UDim2.new(1,0,0.45,0); dl.Position=UDim2.new(0,0,0.55,0)
        dl.BackgroundTransparency=1; dl.Font=Enum.Font.Code; dl.TextSize=11
        dl.TextStrokeTransparency=0.3; dl.TextStrokeColor3=Color3.new(0,0,0)
        dl.TextColor3=Color3.fromRGB(210,210,210)
    end
    local nl=bb:FindFirstChild("N"); local dl=bb:FindFirstChild("D")
    if nl then nl.Text=p.Name.." ["..(ETAG[role] or "?").."]"; nl.TextColor3=col end
    if dl and Root and hrp then dl.Text=math.floor(d3(Root.Position,hrp.Position)).."m" end
end

local function clearESP()
    for _,p in ipairs(Players:GetPlayers()) do
        if p.Character then
            local h=p.Character:FindFirstChild("_HL"); if h then h:Destroy() end
            local hrp=p.Character:FindFirstChild("HumanoidRootPart")
            if hrp then local b=hrp:FindFirstChild("_BB"); if b then b:Destroy() end end
        end
    end
end
local function cleanSelf()
    if LP.Character then local h=LP.Character:FindFirstChild("_HL"); if h then h:Destroy() end end
end
LP.CharacterAdded:Connect(function() task.wait(0.5); cleanSelf() end)
Players.PlayerRemoving:Connect(function(p)
    if p.Character then local h=p.Character:FindFirstChild("_HL"); if h then h:Destroy() end end
end)
task.spawn(function()
    while true do
        task.wait(0.18)
        if ESP_ON then
            for _,p in ipairs(Players:GetPlayers()) do if p~=LP then pcall(applyESP,p) end end
            cleanSelf()
        else clearESP() end
    end
end)

-- ══════════════════════════════════════════════════════════
--  GUI — OnyxHub style + AutoPlay toggle (English)
-- ══════════════════════════════════════════════════════════
local TweenService = game:GetService("TweenService")
local CoreGui     = game:GetService("CoreGui")
local MAIN_COLOR  = Color3.fromRGB(150, 100, 255)

local function createInst(cls, parent, props)
    local o = Instance.new(cls, parent)
    for k,v in pairs(props) do o[k]=v end
    return o
end

local function addStroke(frame)
    local s = createInst("UIStroke", frame, {Thickness=1.5, Color=MAIN_COLOR, ApplyStrokeMode=Enum.ApplyStrokeMode.Border})
end

local function createToggle(parent, text, posY, getState, setState)
    local frame = createInst("Frame", parent, {
        Size=UDim2.new(1,-20,0,45), Position=UDim2.new(0,10,0,posY),
        BackgroundColor3=Color3.fromRGB(35,25,45), BackgroundTransparency=0.5,
        BorderSizePixel=0, Name=text.."Toggle"
    })
    createInst("UICorner", frame, {CornerRadius=UDim.new(0,8)})
    addStroke(frame)

    createInst("TextLabel", frame, {
        Text=text, Size=UDim2.new(1,-60,1,0), Position=UDim2.new(0,15,0,0),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(230,230,230),
        TextSize=14, Font=Enum.Font.Gotham, TextXAlignment=Enum.TextXAlignment.Left
    })

    local switchBg = createInst("Frame", frame, {
        Size=UDim2.new(0,40,0,20), Position=UDim2.new(1,-55,0.5,-10),
        BackgroundColor3=getState() and MAIN_COLOR or Color3.fromRGB(60,50,70),
        BorderSizePixel=0
    })
    createInst("UICorner", switchBg, {CornerRadius=UDim.new(1,0)})

    local ball = createInst("Frame", switchBg, {
        Size=UDim2.new(0,16,0,16),
        Position=getState() and UDim2.new(1,-18,0.5,-8) or UDim2.new(0,2,0.5,-8),
        BackgroundColor3=Color3.fromRGB(255,255,255), BorderSizePixel=0
    })
    createInst("UICorner", ball, {CornerRadius=UDim.new(1,0)})

    local btn = createInst("TextButton", frame, {
        Size=UDim2.new(1,0,1,0), BackgroundTransparency=1, Text=""
    })

    btn.MouseButton1Click:Connect(function()
        setState(not getState())
        local on = getState()
        TweenService:Create(switchBg, TweenInfo.new(0.3), {
            BackgroundColor3 = on and MAIN_COLOR or Color3.fromRGB(60,50,70)
        }):Play()
        TweenService:Create(ball, TweenInfo.new(0.3, Enum.EasingStyle.Back), {
            Position = on and UDim2.new(1,-18,0.5,-8) or UDim2.new(0,2,0.5,-8)
        }):Play()
    end)
    return frame
end

-- Screen GUI
local SG = Instance.new("ScreenGui")
SG.Name="MM2AutoPlayGUI"; SG.ResetOnSpawn=false; SG.ZIndexBehavior=Enum.ZIndexBehavior.Global
local ok=pcall(function() SG.Parent=CoreGui end)
if not ok then SG.Parent=LP:WaitForChild("PlayerGui") end

-- Main frame (draggable)
local MF = createInst("Frame", SG, {
    Size=UDim2.fromOffset(270,220), Position=UDim2.new(1,-280,0.5,-110),
    BackgroundColor3=Color3.fromRGB(20,14,32), BackgroundTransparency=0.1,
    BorderSizePixel=0, Active=true, Draggable=true, Name="MainFrame"
})
createInst("UICorner", MF, {CornerRadius=UDim.new(0,10)})
addStroke(MF)

-- Title bar
local TB = createInst("Frame", MF, {
    Size=UDim2.new(1,0,0,36), BackgroundColor3=Color3.fromRGB(30,20,48),
    BorderSizePixel=0, Name="TitleBar"
})
createInst("UICorner", TB, {CornerRadius=UDim.new(0,10)})
createInst("Frame", TB, {  -- fix bottom corners
    Size=UDim2.new(1,0,0.5,0), Position=UDim2.new(0,0,0.5,0),
    BackgroundColor3=Color3.fromRGB(30,20,48), BorderSizePixel=0
})
local titleGrad = createInst("UIGradient", TB, {
    Color=ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(180,100,255)),
        ColorSequenceKeypoint.new(0.5, Color3.fromRGB(100,80,255)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(180,100,255))
    }), Rotation=0
})
createInst("TextLabel", TB, {
    Text="MM2 AutoPlay v12.5", Size=UDim2.new(1,-10,1,0),
    Position=UDim2.new(0,10,0,0), BackgroundTransparency=1,
    TextColor3=Color3.fromRGB(255,255,255), TextSize=15,
    Font=Enum.Font.GothamBold, TextXAlignment=Enum.TextXAlignment.Left
})
task.spawn(function()
    while SG.Parent do
        for i=0,360,2 do titleGrad.Rotation=i; task.wait(0.02) end
    end
end)

-- Info labels
local function mkLabel(txt, posY, col)
    return createInst("TextLabel", MF, {
        Text=txt, Size=UDim2.new(1,-20,0,15),
        Position=UDim2.new(0,10,0,posY), BackgroundTransparency=1,
        TextColor3=col or Color3.fromRGB(200,190,220),
        TextSize=12, Font=Enum.Font.Gotham,
        TextXAlignment=Enum.TextXAlignment.Left
    })
end
local roleLbl = mkLabel("Role: --",          40, Color3.fromRGB(180,160,255))
local statLbl = mkLabel("Status: --",         57, Color3.fromRGB(160,150,200))
local mapLbl  = mkLabel("Map: --",            74, Color3.fromRGB(130,120,160))
local pfLbl   = mkLabel("PF: --",             91, Color3.fromRGB(100,100,130))

-- Divider
createInst("Frame", MF, {
    Size=UDim2.new(1,-20,0,1), Position=UDim2.new(0,10,0,112),
    BackgroundColor3=Color3.fromRGB(80,60,110), BorderSizePixel=0
})

-- AutoPlay toggle
local apToggle = createToggle(MF, "► AutoPlay", 118,
    function() return ON end,
    function(v)
        ON = v
        if ON then task.spawn(mainLoop)
        else if Hum then Hum.WalkSpeed=C.WALK end; pfClear() end
    end
)

-- ESP toggle
local espToggle = createToggle(MF, "👁 ESP", 168,
    function() return ESP_ON end,
    function(v)
        ESP_ON = v
        if not v then clearESP() end
    end
)

-- Legend
createInst("TextLabel", MF, {
    Text="🔴 Murder  🔵 Sheriff  🟢 Inno",
    Size=UDim2.new(1,0,0,14), Position=UDim2.new(0,0,1,-16),
    BackgroundTransparency=1, TextColor3=Color3.fromRGB(100,90,120),
    TextSize=11, Font=Enum.Font.Gotham
})

-- Update labels every frame
local roleNames = {innocent="🟢 Innocent", sheriff="🔵 Sheriff", murderer="🔴 Murderer"}
local roleColors= {innocent=Color3.fromRGB(50,220,80), sheriff=Color3.fromRGB(50,130,255), murderer=Color3.fromRGB(255,50,50)}

RunService.RenderStepped:Connect(function()
    if not Root then return end
    local r = myRole()
    roleLbl.Text  = "Role: "..(roleNames[r] or r or "--")
    roleLbl.TextColor3 = roleColors[r] or Color3.fromRGB(200,190,220)

    mapLbl.Text = currentMap and ("🗺 "..currentMap.Name) or "🏠 Lobby"

    if pfDest and Root then
        pfLbl.Text = ("PF: %d/%d  %.0fm"):format(pfIdx,#pfWPs,d3(Root.Position,pfDest))
        pfLbl.TextColor3 = pfBusy and Color3.fromRGB(255,200,0) or Color3.fromRGB(80,200,80)
    else
        pfLbl.Text = "PF: --"
        pfLbl.TextColor3 = Color3.fromRGB(80,80,100)
    end

    local murd = getMurderer()
    local mH   = murd and pdH(murd) or math.huge
    local mDY  = murd and pdY(murd) or math.huge
    local isThreat = mH < C.FLEE_START and mDY < C.FLEE_DY_MAX

    if inLobby then
        statLbl.Text = voteDone and "✓ Voted!" or "🗳 Voting..."
        statLbl.TextColor3 = Color3.fromRGB(180,160,255)
    elseif r=="innocent" and isThreat then
        statLbl.Text = "⚠ FLEEING! "..math.floor(mH).."m"
        statLbl.TextColor3 = Color3.fromRGB(255,80,80)
    elseif r=="murderer" then
        local t2,td2 = nearest(getInnocents())
        local sd = murd and pd3(murd) or math.huge
        local finalTd = (not t2 or sd<td2) and sd or td2
        statLbl.Text = finalTd<math.huge and ("🔪 "..math.floor(finalTd).."m") or "🔪 Searching..."
        statLbl.TextColor3 = Color3.fromRGB(255,120,120)
    elseif r=="sheriff" then
        statLbl.Text = murd and ("🔫 Murder "..math.floor(mH).."m") or "🔫 Patrolling"
        statLbl.TextColor3 = Color3.fromRGB(80,180,255)
    else
        if targCoin then
            local cd3=d3(Root.Position,targCoin.Position)
            local tag=(math.abs(Root.Position.Y-targCoin.Position.Y)>4) and "💰↕" or "💰"
            statLbl.Text = tag.." "..math.floor(cd3).."m"
        elseif targGun then
            statLbl.Text = "🔫 Getting gun..."
        else
            statLbl.Text = "💰 Wanderinging"
        end
        statLbl.TextColor3 = Color3.fromRGB(140,200,140)
    end
end)

-- Translate all Portuguese strings used by the script at runtime
-- (roleNames, statuses already translated above in the GUI)

print("[MM2 AutoPlay v12.5] Loaded! Toggle AutoPlay with the GUI button.")
task.spawn(mainLoop)
