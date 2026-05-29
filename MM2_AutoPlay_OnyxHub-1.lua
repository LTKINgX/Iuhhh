-- ══════════════════════════════════════════════════════════
-- MM2 AutoPlay v12.6 + OnyxHub (Original + AutoPlay Tab)
-- Navegação: Humanoid:MoveTo puro, sem PathfindingService
-- GUI: OnyxHub original preservado + aba AutoPlay
-- Extras: Gravity, Time of Day, No Shadows, Full Bright,
--         No Fog, Crosshair, Trail, Gun ESP, Anti-Slow,
--         Infinite Zoom, Kill Counter
-- ══════════════════════════════════════════════════════════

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
--  NAVIGATION v12.6 — MoveTo puro, sem PathfindingService
--  Sem delays, sem stutters, sem paredes
--  Lógica: Hum:MoveTo() direto + pulo automático se preso
--  Para obstáculos: ajusta rota lateralmente ao detectar colisão
-- ══════════════════════════════════════════════════════════

-- Estado da navegação
local navDest     = nil     -- destino atual
local navWPs      = {}      -- não usado (compatibilidade)
local pfIdx       = 1
local pfWPs       = {}
local pfDest      = nil
local pfBusy      = false
local pfStart     = 0

-- Anti-stuck
local stuckPos    = nil
local stuckTime   = 0
local stuckCount  = 0
local lastMoveAt  = 0

-- Contadores de pulo
local jumpCount   = jumpCount or 0
local jumpCountAt = jumpCountAt or 0

local function pfClear()
    navDest  = nil
    pfDest   = nil
    pfWPs    = {}
    navWPs   = {}
    pfIdx    = 1
    stuckPos = nil
    stuckCount = 0
end

-- navTick: vai diretamente ao destino com Humanoid:MoveTo
-- Sem PF, sem delays, sem ComputeAsync
-- Detecção de stuck por velocidade + pulo automático
local function navTick(dest, speed)
    if not alive() then return "nopath" end
    Hum.WalkSpeed = speed or C.WALK

    local myPos = Root.Position
    local dist  = d3(myPos, dest)
    if dist < C.PF_WP_DIST then return "arrived" end

    -- Atualizar estado
    navDest = dest
    pfDest  = dest

    local n   = tick()
    local vel = Root.AssemblyLinearVelocity

    -- Stuck detector: velocidade baixa por muito tempo
    if vel and vel.Magnitude < C.STUCK_VEL then
        if n - stuckTime > C.STUCK_TIME then
            stuckTime  = n
            stuckCount = stuckCount + 1

            -- Pulo para destravar
            tryJump()
            task.delay(0.15, tryJump)

            -- Se muito preso, tenta desviar lateralmente
            if stuckCount >= 2 then
                local side = math.random() > 0.5 and 1 or -1
                local lateral = Root.CFrame.RightVector * side * 4
                local bypass = Vector3.new(dest.X + lateral.X, dest.Y, dest.Z + lateral.Z)
                Hum:MoveTo(bypass)
                if stuckCount >= 4 then
                    stuckCount = 0
                    -- Teleport mínimo se completamente preso
                    local nudge = (dest - myPos).Unit * 3
                    pcall(function() Root.CFrame = Root.CFrame + nudge end)
                end
                return "moving"
            end
        end
    else
        stuckTime  = n
        stuckCount = 0
    end

    -- Movimento direto ao destino
    -- Se destino está em outro andar (ΔY > 3), vai horizontalmente
    -- para perto das escadas, depois sobe
    local dy = dest.Y - myPos.Y
    if dy > 4 then
        -- Destino acima: pula
        tryJump()
        if n - jumpCountAt > 0.4 then
            jumpCountAt = n
            task.delay(0.1, tryJump)
            task.delay(0.2, tryJump)
        end
    end

    Hum:MoveTo(dest)
    return "moving"
end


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

if getgenv().OnyxHubLoaded then
    warn("⚠️ OnyxHub is already running!")
    return
end
getgenv().OnyxHubLoaded = true

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService_OH = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")
local TeleportService = game:GetService("TeleportService")
local Stats = game:GetService("Stats")

local player = Players.LocalPlayer

local CONFIG = {
    MAIN_COLOR = Color3.fromRGB(150, 100, 255),
    DEFAULT_WALK_SPEED = 16,
    DEFAULT_JUMP_POWER = 50,
    VALID_TARGET_ROLES = { "Sheriff", "Hero", "Innocent" },
    TOGGLE_SPACING = 52,
    BUTTON_HEIGHT = 48,
    SPACING = 8
}

local STATES = {
    -- AutoPlay integration
    AutoPlayEnabled = false,
    ESPEnabled      = true,
    -- Extra visual toggles (from Bo.Sqr)
    NoShadows  = false,
    FullBright = false,
    NoFog      = false,
    Crosshair  = false,
    Trail      = false,
    GunESP     = false,
    AntiSlow   = false,
    InfZoom    = false,
    -- Original OnyxHub states
    AutoFarm = {
        Enabled = false, Farming = false, BagFull = false,
        Resetting = false, StartPosition = nil
    },
    KillAll = { Enabled = false, AttackDelay = 0.5 },
    Movement = {
        SpeedWalk = { Enabled = false, Value = 16 },
        JumpPower = { Enabled = false, Value = 50 }
    },
    ShootMurderer = { ButtonData = nil, Position = nil },
    FakeBombJump  = { ButtonData = nil, Position = nil },
    GrabGun       = { ButtonData = nil, Position = nil },
    GUIVisible    = true,
    Performance   = { Enabled = false, Overlay = nil, Position = nil },
    AntiFling     = { Enabled = false, Connections = nil },
    MuteRadio     = { Enabled = false },
    -- Extra state for Bo.Sqr features
    ShootMurdererTemp = false,
    FakeBombJumpTemp  = false,
    GrabGunTemp       = false,
    AutoGrabGunTemp   = false,
    AntiAFKTemp       = false,
}

local FARMING_STATS = { CoinsCollected=0, StartTime=0, IsRunning=false }
local REMOTE_EVENTS = { CoinCollected=nil, RoundStart=nil, RoundEnd=nil }

local STROKE_GRADIENT = {
    Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0,   CONFIG.MAIN_COLOR),
        ColorSequenceKeypoint.new(0.3, CONFIG.MAIN_COLOR),
        ColorSequenceKeypoint.new(0.7, CONFIG.MAIN_COLOR),
        ColorSequenceKeypoint.new(1,   CONFIG.MAIN_COLOR)
    }),
    Transparency = NumberSequence.new({
        NumberSequenceKeypoint.new(0,   0),
        NumberSequenceKeypoint.new(0.2, 0),
        NumberSequenceKeypoint.new(0.5, 0.5),
        NumberSequenceKeypoint.new(0.8, 0.8),
        NumberSequenceKeypoint.new(1,   1)
    })
}

local UI_ELEMENTS = {
    ScreenGui=nil, OpenCloseGui=nil, MainFrame=nil,
    TabButtonsContainer=nil, ContentFrame=nil,
    Tabs={}, ToggleCallbacks={}, ToggleStates={}
}

local ActiveNotifications = {}
local NOTIFICATION_HEIGHT = 85

-- ── Extra feature state variables ─────────────────────────
local _crosshairGui_AP = nil
local _trailObj_AP     = nil
local _gunESP_AP       = nil
local _antiSlowConn_AP = nil
local _killCount_AP    = 0

-- ── UTILS ──────────────────────────────────────────────────
local UTILS = {}

function UTILS.playClickSound()
    local s=Instance.new("Sound"); s.SoundId="rbxassetid://138656262630730"
    s.Volume=0.7; s.Parent=SoundService; s:Play(); Debris:AddItem(s,2)
end

function UTILS.showNotification(title, message, duration)
    duration = duration or 5
    local s=Instance.new("Sound"); s.SoundId="rbxassetid://106553517979212"
    s.Volume=0.5; s.Parent=SoundService; s:Play(); Debris:AddItem(s,3)
    if not UI_ELEMENTS.ScreenGui then
        UI_ELEMENTS.ScreenGui = UTILS.createInstance("ScreenGui", CoreGui, {
            Name="MM2GUI", ZIndexBehavior=Enum.ZIndexBehavior.Global,
            ResetOnSpawn=false, DisplayOrder=100
        })
    end
    local function updateStack()
        for i,f in ipairs(ActiveNotifications) do
            if f and f.Parent then
                local targetY=-105-((#ActiveNotifications-i)*NOTIFICATION_HEIGHT)
                TweenService:Create(f,TweenInfo.new(0.4,Enum.EasingStyle.Quart,Enum.EasingDirection.Out),
                    {Position=UDim2.new(1,-300,1,targetY)}):Play()
            end
        end
    end
    local function removeNotif(nf)
        local idx=table.find(ActiveNotifications,nf)
        if idx then
            table.remove(ActiveNotifications,idx)
            nf:TweenPosition(UDim2.new(1,300,nf.Position.Y.Scale,nf.Position.Y.Offset),
                "In","Quad",0.4,true,function() nf:Destroy(); updateStack() end)
        end
    end
    if #ActiveNotifications>=5 then
        local old=ActiveNotifications[1]
        if old then removeNotif(old); task.wait(0.1) end
    end
    local nf=UTILS.createWithStaticStroke("Frame",UI_ELEMENTS.ScreenGui,{
        Name="Notification", Size=UDim2.new(0,280,0,75),
        Position=UDim2.new(1,20,1,-105),
        BackgroundColor3=Color3.fromRGB(25,15,35), BackgroundTransparency=0.1,
        ZIndex=100, ClipsDescendants=true
    })
    UTILS.createInstance("UICorner",nf,{CornerRadius=UDim.new(0,10)})
    UTILS.createInstance("TextLabel",nf,{
        Text=title, Size=UDim2.new(1,-40,0,22), Position=UDim2.new(0,10,0,6),
        BackgroundTransparency=1, TextColor3=CONFIG.MAIN_COLOR, TextSize=15,
        Font=Enum.Font.GothamBold, TextXAlignment=Enum.TextXAlignment.Left, ZIndex=101
    })
    UTILS.createInstance("TextLabel",nf,{
        Text=message, Size=UDim2.new(1,-40,0,28), Position=UDim2.new(0,10,0,28),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(245,235,255), TextSize=13,
        Font=Enum.Font.Gotham, TextWrapped=true, TextXAlignment=Enum.TextXAlignment.Left,
        TextYAlignment=Enum.TextYAlignment.Top, ZIndex=101
    })
    local pc=UTILS.createInstance("Frame",nf,{
        Size=UDim2.new(1,-70,0,3), Position=UDim2.new(0,10,1,-10),
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, ZIndex=102
    })
    UTILS.createInstance("UICorner",pc,{CornerRadius=UDim.new(1,0)})
    local pb=UTILS.createInstance("Frame",pc,{
        Size=UDim2.new(1,0,1,0), BackgroundColor3=CONFIG.MAIN_COLOR,
        BorderSizePixel=0, ZIndex=103
    })
    UTILS.createInstance("UICorner",pb,{CornerRadius=UDim.new(1,0)})
    local closeBtn=UTILS.createInstance("TextButton",nf,{
        Size=UDim2.new(0,24,0,24), Position=UDim2.new(1,-28,0,6),
        BackgroundColor3=Color3.fromRGB(60,40,80), BackgroundTransparency=0.3,
        Text="×", TextColor3=Color3.fromRGB(220,220,220), TextSize=18,
        Font=Enum.Font.GothamBold, ZIndex=105, AutoButtonColor=false
    })
    UTILS.createInstance("UICorner",closeBtn,{CornerRadius=UDim.new(1,0)})
    closeBtn.MouseButton1Click:Connect(function() UTILS.playClickSound(); removeNotif(nf) end)
    table.insert(ActiveNotifications,nf); updateStack()
    local startT=tick()
    local pc2; pc2=RunService_OH.Heartbeat:Connect(function()
        if not nf or not nf.Parent then if pc2 then pc2:Disconnect() end return end
        local rem=math.max(0,duration-(tick()-startT))
        pb.Size=UDim2.new(rem/duration,0,1,0)
    end)
    task.delay(duration,function()
        if nf and nf.Parent then removeNotif(nf) end
        if pc2 then pc2:Disconnect() end
    end)
    return nf
end

function UTILS.createInstance(className, parent, properties)
    local obj=Instance.new(className,parent)
    for k,v in pairs(properties) do obj[k]=v end
    return obj
end
function UTILS.safeDestroy(obj) if obj and obj.Parent then obj:Destroy() end end
function UTILS.getHRP()
    if player.Character and player.Character:FindFirstChild("HumanoidRootPart") then
        return player.Character.HumanoidRootPart end return nil
end
function UTILS.addSpacer(parent,positionY,height)
    return UTILS.createInstance("Frame",parent,{Name="Spacer",BackgroundTransparency=1,
        Size=UDim2.new(1,0,0,height),Position=UDim2.new(0,0,0,positionY)})
end
function UTILS.updateCanvasSize(sf,cf)
    if not sf or not cf or not sf:IsA("ScrollingFrame") then return end
    local h=0
    for _,c in ipairs(cf:GetChildren()) do if c:IsA("GuiObject") then h=h+c.AbsoluteSize.Y end end
    sf.CanvasSize=UDim2.new(0,0,0,h+100); cf.Size=UDim2.new(1,0,0,h+80)
end
function UTILS.updateTabButtonsContainerSize(c)
    local h=0
    for _,ch in ipairs(c:GetChildren()) do if ch:IsA("GuiObject") then h=h+ch.AbsoluteSize.Y+8 end end
    c.CanvasSize=UDim2.new(0,0,0,h)
end
function UTILS.createStaticStroke(frame)
    local s=UTILS.createInstance("UIStroke",frame,{Thickness=2,Color=Color3.fromRGB(255,255,255),
        Transparency=0,ApplyStrokeMode=Enum.ApplyStrokeMode.Border})
    UTILS.createInstance("UIGradient",s,{Color=STROKE_GRADIENT.Color,
        Transparency=STROKE_GRADIENT.Transparency,Rotation=0})
    return s
end
function UTILS.createWithStaticStroke(className,parent,properties)
    local obj=UTILS.createInstance(className,parent,properties)
    if className=="Frame" or className=="TextButton" or className=="ScrollingFrame" then
        UTILS.createStaticStroke(obj) end
    return obj
end
function UTILS.joinAnotherServer()
    local ok,_=pcall(function()
        local r=TeleportService:ReserveServer(game.PlaceId)
        if r then TeleportService:TeleportToPrivateServer(game.PlaceId,r,{player})
        else TeleportService:Teleport(game.PlaceId,player) end
    end)
    if not ok then pcall(function() TeleportService:Teleport(game.PlaceId,player) end) end
end
function UTILS.rejoinServer()
    pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId,game.JobId,player) end)
end

-- ── createToggle ──────────────────────────────────────────
local function createToggle(parent, text, positionY, stateTable, stateKey, callback)
    local frame=UTILS.createWithStaticStroke("Frame",parent,{
        Name=text.."Toggle", Size=UDim2.new(1,-20,0,45),
        Position=UDim2.new(0,10,0,positionY),
        BackgroundColor3=Color3.fromRGB(35,25,45), BackgroundTransparency=0.5, ZIndex=5
    })
    UTILS.createInstance("UICorner",frame,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",frame,{
        Text=text, Size=UDim2.new(1,-60,1,0), Position=UDim2.new(0,15,0,0),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(230,230,230),
        TextSize=14, Font=Enum.Font.Gotham, TextXAlignment=Enum.TextXAlignment.Left, ZIndex=6
    })
    local switchBg=UTILS.createInstance("Frame",frame,{
        Size=UDim2.new(0,40,0,20), Position=UDim2.new(1,-55,0.5,-10),
        BackgroundColor3=stateTable[stateKey] and CONFIG.MAIN_COLOR or Color3.fromRGB(60,50,70),
        ZIndex=6, BorderSizePixel=0
    })
    UTILS.createInstance("UICorner",switchBg,{CornerRadius=UDim.new(1,0)})
    local ball=UTILS.createInstance("Frame",switchBg,{
        Size=UDim2.new(0,16,0,16),
        Position=stateTable[stateKey] and UDim2.new(1,-18,0.5,-8) or UDim2.new(0,2,0.5,-8),
        BackgroundColor3=Color3.fromRGB(255,255,255), ZIndex=7, BorderSizePixel=0
    })
    UTILS.createInstance("UICorner",ball,{CornerRadius=UDim.new(1,0)})
    local btn=UTILS.createInstance("TextButton",frame,{
        Size=UDim2.new(1,0,1,0), BackgroundTransparency=1, Text="", ZIndex=8
    })
    btn.MouseButton1Click:Connect(function()
        stateTable[stateKey]=not stateTable[stateKey]
        local on=stateTable[stateKey]
        TweenService:Create(switchBg,TweenInfo.new(0.3),{
            BackgroundColor3=on and CONFIG.MAIN_COLOR or Color3.fromRGB(60,50,70)
        }):Play()
        TweenService:Create(ball,TweenInfo.new(0.3,Enum.EasingStyle.Back),{
            Position=on and UDim2.new(1,-18,0.5,-8) or UDim2.new(0,2,0.5,-8)
        }):Play()
        if callback then task.spawn(callback,on) end
        UTILS.playClickSound()
    end)
    btn.MouseEnter:Connect(function()
        TweenService:Create(frame,TweenInfo.new(0.2),{
            BackgroundColor3=Color3.fromRGB(45,35,55), BackgroundTransparency=0.3
        }):Play()
    end)
    btn.MouseLeave:Connect(function()
        TweenService:Create(frame,TweenInfo.new(0.2),{
            BackgroundColor3=Color3.fromRGB(35,25,45), BackgroundTransparency=0.5
        }):Play()
    end)
    return frame, btn
end

-- ── createStyledButton ────────────────────────────────────
local function createStyledButton(parent, config)
    config=config or {}
    local bc=UTILS.createWithStaticStroke("Frame",parent,{
        Name=config.name or "StyledButton",
        BackgroundColor3=config.backgroundColor or Color3.fromRGB(35,25,45),
        BackgroundTransparency=0.2, BorderSizePixel=0,
        Size=config.size or UDim2.new(1,-20,0,50),
        Position=config.position or UDim2.new(0,10,0,0), ZIndex=5
    })
    UTILS.createInstance("UICorner",bc,{CornerRadius=UDim.new(0,8)})
    local ic=UTILS.createInstance("Frame",bc,{
        BackgroundColor3=Color3.fromRGB(60,45,80), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(0,36,0,36), Position=UDim2.new(0,12,0.5,-18), ZIndex=6
    })
    UTILS.createInstance("UICorner",ic,{CornerRadius=UDim.new(1,0)})
    UTILS.createInstance("ImageLabel",ic,{
        BackgroundTransparency=1, Size=UDim2.new(0,24,0,24),
        Position=UDim2.new(0.5,-12,0.5,-12),
        Image=config.icon or "rbxthumb://type=Asset&id=77289067728929&w=150&h=150",
        ScaleType=Enum.ScaleType.Fit, ZIndex=7
    })
    local tl=UTILS.createInstance("TextLabel",bc,{
        Text=config.title or "Button", TextColor3=Color3.fromRGB(245,235,255),
        TextSize=15, Font=Enum.Font.GothamSemibold, BackgroundTransparency=1,
        Size=UDim2.new(1,-60,1,0), Position=UDim2.new(0,55,0,0),
        TextXAlignment=Enum.TextXAlignment.Left, ZIndex=7
    })
    local btn=UTILS.createInstance("TextButton",bc,{
        BackgroundTransparency=1, Size=UDim2.new(1,0,1,0), Text="",
        AutoButtonColor=false, ZIndex=8
    })
    btn.MouseButton1Click:Connect(function()
        UTILS.playClickSound()
        if config.onClick then config.onClick() end
    end)
    btn.MouseEnter:Connect(function()
        TweenService:Create(bc,TweenInfo.new(0.15),{
            BackgroundColor3=Color3.fromRGB(50,40,70), BackgroundTransparency=0.1
        }):Play()
    end)
    btn.MouseLeave:Connect(function()
        TweenService:Create(bc,TweenInfo.new(0.15),{
            BackgroundColor3=config.backgroundColor or Color3.fromRGB(35,25,45),
            BackgroundTransparency=0.2
        }):Play()
    end)
    return {container=bc, button=btn, title=tl}
end

-- ── ESP & Highlight (OnyxHub original) ───────────────────
local ESP_SYSTEM = {}
ESP_SYSTEM.ESP_STATES = { ESPName=false, MurdererName=true, SheriffName=true, HeroName=true, InnocentName=true }
ESP_SYSTEM.ESP_HIGHLIGHT_STATES = { ESPHighlight=false, ESPHighlightMurderer=true, ESPHighlightSheriff=true, ESPHighlightHero=true, ESPHighlightInnocent=true }
ESP_SYSTEM.ESP_LINE_STATES = {
    ESPLine=false, MurdererLine=true, SheriffLine=true, HeroLine=true, InnocentLine=true,
    LineThickness=1.4, LineTransparency=1
}
ESP_SYSTEM.ROLE_COLORS = {
    Murderer=Color3.fromRGB(255,0,0), Sheriff=Color3.fromRGB(0,0,255),
    Hero=Color3.fromRGB(255,255,0), Innocent=Color3.fromRGB(0,255,0)
}
ESP_SYSTEM.billboards={}; ESP_SYSTEM.currentRoles={}
ESP_SYSTEM.Camera=workspace.CurrentCamera; ESP_SYSTEM.LineDrawings={}
local cachedRolesData={}; local lastRoleUpdate=0; local lineConnections={}

function ESP_SYSTEM.GetRolesData()
    local now=tick()
    if now-lastRoleUpdate<0.5 then return cachedRolesData end
    local ok,data=pcall(function()
        local f=ReplicatedStorage:FindFirstChild("GetPlayerData",true)
        if f and f:IsA("RemoteFunction") then return f:InvokeServer() end
        return {}
    end)
    if ok and data then cachedRolesData=data; lastRoleUpdate=now end
    return cachedRolesData
end
function ESP_SYSTEM.getPlayerRole(p,rd)
    if not rd then return nil,false end
    local d=rd[p.Name]; if not d then return nil,false end
    return d.Role, (not d.Killed and not d.Dead)
end
function ESP_SYSTEM.GetPlayerColorByRole(role,alive)
    if not alive then return Color3.fromRGB(150,150,150) end
    return role=="Murderer" and Color3.fromRGB(255,0,0)
        or role=="Sheriff" and Color3.fromRGB(0,0,255)
        or role=="Hero" and Color3.fromRGB(255,255,0)
        or Color3.fromRGB(0,255,0)
end
function ESP_SYSTEM.updatePlayerBillboard(p,role,alive)
    if p==player then return end
    local c=p.Character; if not c then return end
    local hrp=c:FindFirstChild("HumanoidRootPart"); if not hrp then return end
    local color=ESP_SYSTEM.GetPlayerColorByRole(role,alive)
    local bb=hrp:FindFirstChild("PlayerBillboard")
    if not bb then
        bb=Instance.new("BillboardGui"); bb.Name="PlayerBillboard"; bb.Adornee=hrp
        bb.AlwaysOnTop=true; bb.Size=UDim2.new(0,100,0,30); bb.StudsOffset=Vector3.new(0,2.5,0)
        bb.ResetOnSpawn=false
        local tl=Instance.new("TextLabel"); tl.Name="PlayerName"; tl.Size=UDim2.new(1,0,1,0)
        tl.BackgroundTransparency=1; tl.Font=Enum.Font.GothamBold; tl.TextSize=14
        tl.TextStrokeTransparency=0.5; tl.TextStrokeColor3=Color3.new(0,0,0); tl.Parent=bb
        bb.Parent=hrp; ESP_SYSTEM.billboards[p]=bb
    end
    local tl=bb:FindFirstChild("PlayerName")
    if tl then tl.Text=p.Name; tl.TextColor3=color end
end
function ESP_SYSTEM.removePlayerBillboard(p)
    if ESP_SYSTEM.billboards[p] then ESP_SYSTEM.billboards[p]:Destroy(); ESP_SYSTEM.billboards[p]=nil end
end
function ESP_SYSTEM.clearAllESP()
    for _,bb in pairs(ESP_SYSTEM.billboards) do if bb and bb.Parent then bb:Destroy() end end
    ESP_SYSTEM.billboards={}
end
function ESP_SYSTEM.updatePlayerHighlight(p,role,alive)
    if p==player then return end
    local c=p.Character; if not c then return end
    local h=c:FindFirstChild("PlayerHighlight")
    if not h or not h:IsA("Highlight") then
        if h then h:Destroy() end
        h=Instance.new("Highlight"); h.Name="PlayerHighlight"; h.Adornee=c
        h.DepthMode=Enum.HighlightDepthMode.AlwaysOnTop; h.FillTransparency=0.7
        h.OutlineTransparency=0.4; h.OutlineColor=Color3.new(1,1,1); h.Parent=c
    end
    h.FillColor=ESP_SYSTEM.GetPlayerColorByRole(role,alive)
end
function ESP_SYSTEM.removePlayerHighlight(p)
    if p==player then return end
    local c=p.Character
    if c then local h=c:FindFirstChild("PlayerHighlight") if h and h:IsA("Highlight") then h:Destroy() end end
end
function ESP_SYSTEM.clearAllHighlights()
    for _,p in ipairs(Players:GetPlayers()) do if p~=player then ESP_SYSTEM.removePlayerHighlight(p) end end
end
function ESP_SYSTEM.updateESP()
    if not ESP_SYSTEM.ESP_STATES.ESPName then ESP_SYSTEM.clearAllESP(); return end
    local rd=ESP_SYSTEM.GetRolesData()
    for _,p in ipairs(Players:GetPlayers()) do
        if p==player then continue end
        local c=p.Character; local hrp=c and c:FindFirstChild("HumanoidRootPart")
        if not c or not hrp then ESP_SYSTEM.removePlayerBillboard(p); continue end
        local role,alive=ESP_SYSTEM.getPlayerRole(p,rd)
        local show=(role=="Murderer" and ESP_SYSTEM.ESP_STATES.MurdererName)
               or  (role=="Sheriff"  and ESP_SYSTEM.ESP_STATES.SheriffName)
               or  (role=="Hero"     and ESP_SYSTEM.ESP_STATES.HeroName)
               or  (role=="Innocent" and ESP_SYSTEM.ESP_STATES.InnocentName)
               or  (not role)
        if show then ESP_SYSTEM.updatePlayerBillboard(p,role,alive)
        else ESP_SYSTEM.removePlayerBillboard(p) end
    end
end
function ESP_SYSTEM.updateHighlights()
    if not ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlight then ESP_SYSTEM.clearAllHighlights(); return end
    local rd=ESP_SYSTEM.GetRolesData()
    for _,p in ipairs(Players:GetPlayers()) do
        if p==player then continue end
        local c=p.Character; if not c then ESP_SYSTEM.removePlayerHighlight(p); continue end
        local role,alive=ESP_SYSTEM.getPlayerRole(p,rd)
        local show=(role=="Murderer" and ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlightMurderer)
               or  (role=="Sheriff"  and ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlightSheriff)
               or  (role=="Hero"     and ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlightHero)
               or  (role=="Innocent" and ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlightInnocent)
        if show then ESP_SYSTEM.updatePlayerHighlight(p,role,alive)
        else ESP_SYSTEM.removePlayerHighlight(p) end
    end
end
function ESP_SYSTEM.StopAllLines()
    for _,c in ipairs(lineConnections) do if c then pcall(function() c:Disconnect() end) end end
    lineConnections={}
    for _,d in pairs(ESP_SYSTEM.LineDrawings) do if d then d:Remove() end end
    ESP_SYSTEM.LineDrawings={}
end
function ESP_SYSTEM.InitializePlayerLines(p)
    if not pcall(function() return Drawing.new("Line") end) then return nil end
    if not ESP_SYSTEM.LineDrawings[p.Name] then
        local l=Drawing.new("Line"); l.Visible=false; l.Color=Color3.fromRGB(255,255,255)
        l.Thickness=ESP_SYSTEM.ESP_LINE_STATES.LineThickness
        l.Transparency=ESP_SYSTEM.ESP_LINE_STATES.LineTransparency
        ESP_SYSTEM.LineDrawings[p.Name]=l
    end
    local conn; conn=RunService_OH.RenderStepped:Connect(function()
        if not ESP_SYSTEM.ESP_LINE_STATES.ESPLine then
            if ESP_SYSTEM.LineDrawings[p.Name] then ESP_SYSTEM.LineDrawings[p.Name].Visible=false end; return
        end
        if p and p.Character and p.Character:FindFirstChild("HumanoidRootPart") and p.Name~=player.Name then
            local hrp=p.Character.HumanoidRootPart
            local pos,vis=ESP_SYSTEM.Camera:WorldToViewportPoint(hrp.Position)
            if vis then
                local rd=ESP_SYSTEM.GetRolesData(); local role,alive=ESP_SYSTEM.getPlayerRole(p,rd)
                local show=(role=="Murderer" and ESP_SYSTEM.ESP_LINE_STATES.MurdererLine)
                       or  (role=="Sheriff"  and ESP_SYSTEM.ESP_LINE_STATES.SheriffLine)
                       or  (role=="Innocent" and ESP_SYSTEM.ESP_LINE_STATES.InnocentLine)
                if show and alive then
                    local l=ESP_SYSTEM.LineDrawings[p.Name]
                    if l then
                        l.From=Vector2.new(ESP_SYSTEM.Camera.ViewportSize.X/2, ESP_SYSTEM.Camera.ViewportSize.Y/2)
                        l.To=Vector2.new(pos.X,pos.Y)
                        l.Color=ESP_SYSTEM.GetPlayerColorByRole(role,alive); l.Visible=true
                    end
                else if ESP_SYSTEM.LineDrawings[p.Name] then ESP_SYSTEM.LineDrawings[p.Name].Visible=false end end
            else if ESP_SYSTEM.LineDrawings[p.Name] then ESP_SYSTEM.LineDrawings[p.Name].Visible=false end end
        else if ESP_SYSTEM.LineDrawings[p.Name] then ESP_SYSTEM.LineDrawings[p.Name].Visible=false end end
    end)
    return conn
end
function ESP_SYSTEM.StartAllLines()
    ESP_SYSTEM.StopAllLines()
    for _,p in ipairs(Players:GetPlayers()) do
        if p~=player then local c=ESP_SYSTEM.InitializePlayerLines(p); table.insert(lineConnections,c) end
    end
end
function ESP_SYSTEM.initializePlayer(p)
    if p==player then return end
    p.CharacterAdded:Connect(function() task.wait(0.5); ESP_SYSTEM.updateESP() end)
    p.CharacterRemoving:Connect(function()
        ESP_SYSTEM.removePlayerBillboard(p); ESP_SYSTEM.removePlayerHighlight(p)
    end)
end

-- ── FARMING ────────────────────────────────────────────────
local FARMING={}
function FARMING.getNearestCoin()
    local root=UTILS.getHRP(); if not root then return nil,math.huge end
    local nc,nd=nil,math.huge
    for _,obj in ipairs(workspace:GetChildren()) do
        if obj:FindFirstChild("CoinContainer") then
            for _,coin in ipairs(obj.CoinContainer:GetChildren()) do
                if coin:IsA("BasePart") and coin:GetAttribute("CoinID")=="Coin" and coin:FindFirstChild("TouchInterest") then
                    local d=(root.Position-coin.Position).Magnitude
                    if d<nd then nd=d; nc=coin end
                end
            end
        end
    end
    return nc,nd
end
local farmLoopActive=true
function FARMING.startFarmingLoop()
    task.spawn(function()
        while farmLoopActive do
            if STATES.AutoFarm.Enabled and STATES.AutoFarm.Farming and not STATES.AutoFarm.BagFull then
                local coin,dist=FARMING.getNearestCoin(); local hrp=UTILS.getHRP()
                if coin and hrp then
                    if dist>150 then hrp.CFrame=coin.CFrame
                    else
                        local tw=TweenService:Create(hrp,TweenInfo.new(dist/25,Enum.EasingStyle.Linear),{CFrame=coin.CFrame})
                        tw:Play()
                        local st=tick()
                        repeat task.wait() if tick()-st>5 then break end
                        until not coin:FindFirstChild("TouchInterest") or not STATES.AutoFarm.Farming or not STATES.AutoFarm.Enabled
                        if tw then tw:Cancel() end
                    end
                end
            end
            task.wait(STATES.AutoFarm.Enabled and 0.1 or 1)
        end
    end)
end

-- ── KILL ALL ───────────────────────────────────────────────
local KILL_ALL={}
function KILL_ALL.getPlayerRoleFromServer(p)
    local f=ReplicatedStorage:FindFirstChild("GetPlayerData",true)
    if f and f:IsA("RemoteFunction") then
        local d=f:InvokeServer()
        return d and d[p.Name] and d[p.Name].Role
    end
    return nil
end
function KILL_ALL.equipKnife()
    local bp=player:FindFirstChild("Backpack"); local c=player.Character; if not c then return false end
    local knife=(bp and bp:FindFirstChild("Knife")) or c:FindFirstChild("Knife")
    if knife then if knife.Parent~=c then knife.Parent=c end return true end
    return false
end
function KILL_ALL.killAllPlayers()
    if not STATES.KillAll.Enabled then return end
    if not KILL_ALL.equipKnife() then return end
    task.wait(0.1)
    local remotes=ReplicatedStorage:FindFirstChild("Remotes")
    local ke=remotes and remotes:FindFirstChild("Gameplay") and remotes.Gameplay:FindFirstChild("KillEvent")
    if not ke then return end
    local myHRP=UTILS.getHRP(); if not myHRP then return end
    for _,p in ipairs(Players:GetPlayers()) do
        if not STATES.KillAll.Enabled then break end
        if p~=player and p.Character then
            local role=KILL_ALL.getPlayerRoleFromServer(p)
            local hum=p.Character:FindFirstChildOfClass("Humanoid")
            local hrp=p.Character:FindFirstChild("HumanoidRootPart")
            if role and hum and hum.Health>0 and hrp then
                hrp.CFrame=myHRP.CFrame*CFrame.new(0,0,-3)
                pcall(function() ke:FireServer(p.Name,Color3.new(1,0,0)) end)
                task.wait(STATES.KillAll.AttackDelay or 0.2)
            end
        end
    end
end
local killLoopActive=true
function KILL_ALL.startKillAllLoop()
    task.spawn(function()
        while killLoopActive do
            if STATES.KillAll.Enabled and STATES.AutoFarm.BagFull and KILL_ALL.equipKnife() then
                KILL_ALL.killAllPlayers(); task.wait(3)
            else task.wait(0.5) end
        end
    end)
end

-- ── MOVEMENT ──────────────────────────────────────────────
local MOVEMENT={}
function MOVEMENT.updateWalkSpeed()
    if player.Character and player.Character:FindFirstChild("Humanoid") then
        player.Character.Humanoid.WalkSpeed=STATES.Movement.SpeedWalk.Enabled and STATES.Movement.SpeedWalk.Value or 16
    end
end
function MOVEMENT.updateJumpPower()
    if player.Character and player.Character:FindFirstChild("Humanoid") then
        player.Character.Humanoid.JumpPower=STATES.Movement.JumpPower.Enabled and STATES.Movement.JumpPower.Value or 50
    end
end

-- ── REMOTE SYSTEM ─────────────────────────────────────────
local REMOTE_SYSTEM={}
function REMOTE_SYSTEM.findRemoteEvents()
    for _,obj in ipairs(ReplicatedStorage:GetDescendants()) do
        if obj:IsA("RemoteEvent") then
            if obj.Name=="CoinCollected" then REMOTE_EVENTS.CoinCollected=obj
            elseif obj.Name=="RoundStart" then REMOTE_EVENTS.RoundStart=obj
            elseif obj.Name=="RoundEnd" then REMOTE_EVENTS.RoundEnd=obj end
        end
    end
end
function REMOTE_SYSTEM.connectRemoteEvents()
    if REMOTE_EVENTS.CoinCollected then
        REMOTE_EVENTS.CoinCollected.OnClientEvent:Connect(function(_,cur,mx)
            if STATES.AutoFarm.Enabled then FARMING_STATS.CoinsCollected=FARMING_STATS.CoinsCollected+1 end
            if cur==mx and not STATES.AutoFarm.Resetting then STATES.AutoFarm.BagFull=true end
        end)
    end
    if REMOTE_EVENTS.RoundStart then
        REMOTE_EVENTS.RoundStart.OnClientEvent:Connect(function()
            STATES.AutoFarm.Farming=true; STATES.AutoFarm.BagFull=false
            local hrp=UTILS.getHRP(); if hrp then STATES.AutoFarm.StartPosition=hrp.CFrame end
        end)
    end
    if REMOTE_EVENTS.RoundEnd then
        REMOTE_EVENTS.RoundEnd.OnClientEvent:Connect(function()
            STATES.AutoFarm.Farming=false; STATES.KillAll.Enabled=false
        end)
    end
end

-- ── PERFORMANCE OVERLAY ────────────────────────────────────
local function createPerformanceOverlay()
    if STATES.Performance.Overlay then return end
    local sg=Instance.new("ScreenGui"); sg.Name="StatsOverlay"; sg.Parent=CoreGui
    sg.ZIndexBehavior=Enum.ZIndexBehavior.Global; sg.DisplayOrder=95; sg.ResetOnSpawn=false
    local frame=UTILS.createWithStaticStroke("Frame",sg,{
        Size=UDim2.new(0,100,0,40),
        Position=STATES.Performance.Position or UDim2.new(0.5,-50,0.5,-20),
        BackgroundColor3=Color3.fromRGB(30,20,40), BackgroundTransparency=0.2,
        BorderSizePixel=0, Active=true, ZIndex=5
    })
    UTILS.createInstance("UICorner",frame,{CornerRadius=UDim.new(0,4)})
    local pingLbl=UTILS.createInstance("TextLabel",frame,{
        Name="PingLabel", Size=UDim2.new(1,0,0.5,0), Position=UDim2.new(0,0,0,0),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(245,235,255),
        TextXAlignment=Enum.TextXAlignment.Center, FontFace=Font.fromEnum(Enum.Font.GothamMedium),
        TextSize=10, RichText=true, Text="Ping: ...", ZIndex=7
    })
    local fpsLbl=UTILS.createInstance("TextLabel",frame,{
        Name="FPSLabel", Size=UDim2.new(1,0,0.5,0), Position=UDim2.new(0,0,0.5,0),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(245,235,255),
        TextXAlignment=Enum.TextXAlignment.Center, FontFace=Font.fromEnum(Enum.Font.GothamMedium),
        TextSize=10, RichText=true, Text="FPS: ...", ZIndex=7
    })
    local lastT=tick(); local fc=0
    local uc=RunService_OH.RenderStepped:Connect(function()
        fc=fc+1
        if tick()-lastT>=1 then
            local ok,ping=pcall(function() return math.floor(Stats.Network.ServerStatsItem["Data Ping"]:GetValue()) end)
            if ok then
                local pc=ping<50 and "rgb(100,255,100)" or ping<100 and "rgb(255,255,100)" or "rgb(255,100,100)"
                pingLbl.Text=("Ping: <font color='%s'>%d</font>"):format(pc,ping)
            end
            local fc2=ping<50 and "rgb(100,255,100)" or fc<30 and "rgb(255,100,100)" or "rgb(255,255,100)"
            fpsLbl.Text=("FPS: <font color='%s'>%d</font>"):format(fc<60 and "rgb(255,200,100)" or "rgb(100,255,100)",fc)
            fc=0; lastT=tick()
        end
    end)
    STATES.Performance.Overlay={gui=sg,destroy=function()
        if uc then uc:Disconnect() end; if sg then sg:Destroy() end
        STATES.Performance.Overlay=nil
    end}
end

-- ── SLIDER helper ─────────────────────────────────────────
local function createSlider(sf,vl,mn,mx,def,cb)
    local isDrag=false; local cur=def or mn
    local pct=(def-mn)/(mx-mn)
    local thumb=UTILS.createInstance("Frame",sf.Parent,{
        Size=UDim2.new(0,20,0,20), AnchorPoint=Vector2.new(0.5,0.5),
        Position=UDim2.new(pct,0,0.5,0), BackgroundColor3=Color3.fromRGB(255,255,255),
        BorderSizePixel=0, ZIndex=15
    })
    UTILS.createInstance("UICorner",thumb,{CornerRadius=UDim.new(1,0)})
    UTILS.createInstance("UIStroke",thumb,{Thickness=2,Color=Color3.fromRGB(150,100,255)})
    sf.Size=UDim2.new(pct,0,1,0)
    local function upd(px)
        local w=sf.Parent.AbsoluteSize.X; local nx=math.clamp(px,0,w)
        local p=nx/w; local v=math.floor(mn+(mx-mn)*p)
        TweenService:Create(sf,TweenInfo.new(0.05),{Size=UDim2.new(p,0,1,0)}):Play()
        TweenService:Create(thumb,TweenInfo.new(0.05),{Position=UDim2.new(p,0,0.5,0)}):Play()
        vl.Text=tostring(v); cur=v; if cb then cb(v) end
    end
    local cb2=UTILS.createInstance("TextButton",sf.Parent,{
        BackgroundTransparency=1,Size=UDim2.new(1,0,1,0),Text="",AutoButtonColor=false,ZIndex=10
    })
    cb2.InputBegan:Connect(function(i)
        if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then
            isDrag=true; upd(i.Position.X-sf.Parent.AbsolutePosition.X)
        end
    end)
    cb2.InputEnded:Connect(function(i)
        if i.UserInputType==Enum.UserInputType.MouseButton1 or i.UserInputType==Enum.UserInputType.Touch then isDrag=false end
    end)
    UserInputService.InputChanged:Connect(function(i)
        if isDrag and (i.UserInputType==Enum.UserInputType.MouseMovement or i.UserInputType==Enum.UserInputType.Touch) then
            upd(i.Position.X-sf.Parent.AbsolutePosition.X)
        end
    end)
    upd((def-mn)/(mx-mn)*sf.Parent.AbsoluteSize.X)
    return {getValue=function() return cur end, thumb=thumb}
end

-- ── UI_SYSTEM ──────────────────────────────────────────────
-- Funções originais do OnyxHub que precisam ser restauradas

-- ── ANTI_FLING ─────────────────────────────────────────────
local ANTI_FLING = {}

function ANTI_FLING.enable()
	if STATES.AntiFling.Enabled then return end
	STATES.AntiFling.Enabled = true
	local localPlayer = player
	local character = localPlayer.Character or localPlayer.CharacterAdded:Wait()
	local humanoid = character:WaitForChild("Humanoid")
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Seated, false)
	local function disableAllPlayersParts()
		for _, targetPlayer in ipairs(Players:GetPlayers()) do
			if targetPlayer ~= localPlayer and targetPlayer.Character then
				for _, part in ipairs(targetPlayer.Character:GetDescendants()) do
					if part:IsA("BasePart") and not part.Anchored then
						part.CanCollide = false
					end
				end
			end
		end
	end
	disableAllPlayersParts()
	local antiFlingTask = task.spawn(function()
		while STATES.AntiFling.Enabled do
			task.wait(0.3)
			if not character or character.Parent == nil then
				character = localPlayer.Character
				if character then
					humanoid = character:FindFirstChild("Humanoid")
					if humanoid then humanoid:SetStateEnabled(Enum.HumanoidStateType.Seated, false) end
				end
			end
			disableAllPlayersParts()
		end
	end)
	local playerAddedConnection = Players.PlayerAdded:Connect(function(targetPlayer)
		if targetPlayer ~= localPlayer then
			targetPlayer.CharacterAdded:Connect(function(char)
				task.wait(0.2)
				if STATES.AntiFling.Enabled then
					for _, part in ipairs(char:GetDescendants()) do
						if part:IsA("BasePart") and not part.Anchored then part.CanCollide = false end
					end
				end
			end)
		end
	end)
	local characterAddedConnection = localPlayer.CharacterAdded:Connect(function(newChar)
		character = newChar
		humanoid = character:FindFirstChild("Humanoid")
		if humanoid and STATES.AntiFling.Enabled then
			humanoid:SetStateEnabled(Enum.HumanoidStateType.Seated, false)
		end
		task.wait(0.2)
		if STATES.AntiFling.Enabled then disableAllPlayersParts() end
	end)
	STATES.AntiFling.Connections = {
		task = antiFlingTask,
		playerAdded = playerAddedConnection,
		characterAdded = characterAddedConnection
	}
end

function ANTI_FLING.disable()
	if not STATES.AntiFling.Enabled then return end
	STATES.AntiFling.Enabled = false
	if STATES.AntiFling.Connections then
		if STATES.AntiFling.Connections.task then task.cancel(STATES.AntiFling.Connections.task) end
		if STATES.AntiFling.Connections.playerAdded then STATES.AntiFling.Connections.playerAdded:Disconnect() end
		if STATES.AntiFling.Connections.characterAdded then STATES.AntiFling.Connections.characterAdded:Disconnect() end
	end
	for _, targetPlayer in ipairs(Players:GetPlayers()) do
		if targetPlayer ~= player and targetPlayer.Character then
			for _, part in ipairs(targetPlayer.Character:GetDescendants()) do
				if part:IsA("BasePart") then part.CanCollide = true end
			end
		end
	end
	local character = player.Character
	if character then
		local humanoid = character:FindFirstChild("Humanoid")
		if humanoid then humanoid:SetStateEnabled(Enum.HumanoidStateType.Seated, true) end
	end
	STATES.AntiFling.Connections = nil
end

-- ── toggleMuteRadio ────────────────────────────────────────
local function toggleMuteRadio(value)
	STATES.MuteRadio.Enabled = value
	local function muteRadioSounds()
		for _, obj in pairs(workspace:GetDescendants()) do
			if obj:IsA("Sound") and obj.Name == "RadioSound" then
				obj.Volume = value and 0 or 1
			end
		end
	end
	muteRadioSounds()
	local connection
	connection = workspace.DescendantAdded:Connect(function(descendant)
		if STATES.MuteRadio.Enabled and descendant:IsA("Sound") and descendant.Name == "RadioSound" then
			descendant.Volume = 0
		end
	end)
	if value then
		if not STATES.MuteRadio.Connection then STATES.MuteRadio.Connection = connection end
	else
		if STATES.MuteRadio.Connection then
			STATES.MuteRadio.Connection:Disconnect()
			STATES.MuteRadio.Connection = nil
		end
	end
end

-- ── FARMING.autoReset ──────────────────────────────────────
function FARMING.autoReset()
	if STATES.AutoFarm.Enabled and STATES.AutoFarm.BagFull and not STATES.AutoFarm.Resetting then
		STATES.AutoFarm.Resetting = true
		local hrp = UTILS.getHRP()
		if hrp and STATES.AutoFarm.StartPosition then
			local tween = TweenService:Create(hrp, TweenInfo.new(2, Enum.EasingStyle.Linear), {CFrame = STATES.AutoFarm.StartPosition})
			tween:Play(); tween.Completed:Wait()
		end
		task.wait(0.5)
		if player.Character and player.Character:FindFirstChild("Humanoid") then
			player.Character.Humanoid.Health = 0
		end
		player.CharacterAdded:Wait()
		task.wait(1.5)
		STATES.AutoFarm.Resetting = false
		STATES.AutoFarm.BagFull = false
	end
end




-- ══════════════════════════════════════════════════════════
-- AutoPlay Tab — integrado no OnyxHub (NOVO)
-- ══════════════════════════════════════════════════════════
function UI_SYSTEM.createAutoPlayTabContent(content)
    local Y = 15

    -- Status info box
    local infoBox = UTILS.createWithStaticStroke("Frame", content, {
        Name = "AutoPlayInfo",
        BackgroundColor3 = Color3.fromRGB(40, 30, 55), BackgroundTransparency = 0.3,
        BorderSizePixel = 0, Size = UDim2.new(1,-20,0,100),
        Position = UDim2.new(0,10,0,Y), ZIndex = 5
    })
    UTILS.createInstance("UICorner", infoBox, {CornerRadius = UDim.new(0,8)})

    local function mkLbl(txt, posY, col)
        return UTILS.createInstance("TextLabel", infoBox, {
            Text=txt, Size=UDim2.new(1,-20,0,18),
            Position=UDim2.new(0,10,0,posY), BackgroundTransparency=1,
            TextColor3=col or Color3.fromRGB(200,190,220), TextSize=13,
            Font=Enum.Font.Gotham, TextXAlignment=Enum.TextXAlignment.Left, ZIndex=6
        })
    end
    local roleLbl = mkLbl("Role: --",    6,  Color3.fromRGB(180,160,255))
    local statLbl = mkLbl("Status: --",  28, Color3.fromRGB(160,150,200))
    local mapLbl  = mkLbl("Map: --",     50, Color3.fromRGB(130,120,160))
    local pfLbl   = mkLbl("Nav: --",     72, Color3.fromRGB(100,100,130))
    Y = Y + 110

    -- AutoPlay toggle
    createToggle(content, "AutoPlay", Y, STATES, "AutoPlayEnabled", function(v)
        ON = v
        if v then
            task.spawn(mainLoop)
            UTILS.showNotification("AutoPlay", "AutoPlay started!", 2)
        else
            if Hum then Hum.WalkSpeed = C.WALK end
            pfClear()
            UTILS.showNotification("AutoPlay", "AutoPlay stopped.", 2)
        end
    end)
    Y = Y + 52

    -- ESP toggle  
    createToggle(content, "ESP", Y, STATES, "ESPEnabled", function(v)
        ESP_ON = v
        if not v then clearESP() end
        UTILS.showNotification("ESP", v and "ESP enabled." or "ESP disabled.", 2)
    end)

    -- Live status update
    local rn = {innocent="🟢 Innocent", sheriff="🔵 Sheriff", murderer="🔴 Murderer"}
    local rc = {innocent=Color3.fromRGB(50,220,80), sheriff=Color3.fromRGB(50,130,255), murderer=Color3.fromRGB(255,50,50)}

    game:GetService("RunService").RenderStepped:Connect(function()
        if not Root then return end
        local r = myRole()
        roleLbl.Text = "Role: "..(rn[r] or r or "--")
        roleLbl.TextColor3 = rc[r] or Color3.fromRGB(200,190,220)
        mapLbl.Text = currentMap and ("🗺 "..currentMap.Name) or "🏠 Lobby"

        if navDest and Root then
            pfLbl.Text = ("Nav: %.0fm"):format(d3(Root.Position, navDest))
            pfLbl.TextColor3 = Color3.fromRGB(80,200,80)
        else
            pfLbl.Text = "Nav: --"
            pfLbl.TextColor3 = Color3.fromRGB(80,80,100)
        end

        local murd = getMurderer()
        local mH   = murd and pdH(murd) or math.huge
        local mDY  = murd and pdY(murd) or math.huge

        if inLobby then
            statLbl.Text = voteDone and "✓ Voted!" or "🗳 Voting..."
            statLbl.TextColor3 = Color3.fromRGB(180,160,255)
        elseif r=="innocent" and mH<C.FLEE_START and mDY<C.FLEE_DY_MAX then
            statLbl.Text = "⚠ FLEEING! "..math.floor(mH).."m"
            statLbl.TextColor3 = Color3.fromRGB(255,80,80)
        elseif r=="murderer" then
            local _,td = nearest(getInnocents())
            local sd = murd and pd3(murd) or math.huge
            local ft = (not _ or sd<(td or math.huge)) and sd or td
            statLbl.Text = ft<math.huge and ("🔪 "..math.floor(ft).."m") or "🔪 Searching..."
            statLbl.TextColor3 = Color3.fromRGB(255,120,120)
        elseif r=="sheriff" then
            statLbl.Text = murd and ("🔫 "..math.floor(mH).."m") or "🔫 Patrolling"
            statLbl.TextColor3 = Color3.fromRGB(80,180,255)
        else
            if targCoin then
                local tag = (math.abs(Root.Position.Y-targCoin.Position.Y)>4) and "💰↕" or "💰"
                statLbl.Text = tag.." "..math.floor(d3(Root.Position,targCoin.Position)).."m"
            elseif targGun then statLbl.Text = "🔫 Getting gun..."
            else statLbl.Text = "💰 Wandering" end
            statLbl.TextColor3 = Color3.fromRGB(140,200,140)
        end
    end)
end

-- Extra visual features state
local _crosshairGui = nil
local _trailObj     = nil
local _gunESPObj    = nil
local _antiSlowConn = nil



local UI_SYSTEM={}

function UI_SYSTEM.createTabButton(parent,text,positionY,tabName,contentFrame)
    local tf=UTILS.createWithStaticStroke("Frame",parent,{
        BorderSizePixel=0, BackgroundColor3=Color3.fromRGB(50,40,65),
        Size=UDim2.new(0,116,0,48), Position=UDim2.new(0,4,0,positionY),
        Name="Tab_"..tabName, BackgroundTransparency=0.7, ZIndex=12
    })
    UTILS.createInstance("UICorner",tf,{CornerRadius=UDim.new(0,5)})
    local tb=UTILS.createInstance("TextButton",tf,{
        Size=UDim2.new(1,0,1,0), BackgroundTransparency=1, Text="",
        AutoButtonColor=false, Name="TabButton_"..tabName, ZIndex=15
    })
    UTILS.createInstance("TextLabel",tf,{
        Size=UDim2.new(1,0,1,0), BackgroundTransparency=1, Text=text,
        TextColor3=Color3.fromRGB(240,230,250),
        FontFace=Font.fromEnum(Enum.Font.GothamMedium), TextSize=13,
        TextWrapped=true, ZIndex=13
    })
    local scrolling=UTILS.createInstance("ScrollingFrame",contentFrame,{
        Size=UDim2.new(1,0,1,0), BackgroundTransparency=1, Visible=false,
        Name="content_"..tabName, ScrollingDirection=Enum.ScrollingDirection.Y,
        ScrollBarThickness=4, ScrollBarImageColor3=Color3.fromRGB(120,100,150),
        CanvasSize=UDim2.new(0,0,0,0), BorderSizePixel=0, ZIndex=5
    })
    local cc=UTILS.createInstance("Frame",scrolling,{
        Size=UDim2.new(1,0,0,0), BackgroundTransparency=1,
        Name="contentContainer_"..tabName, ZIndex=5
    })
    return tb, tf, cc, nil, scrolling
end

-- ── AutoPlay tab content ───────────────────────────────────

-- ══════════════════════════════════════════════════════════
-- AutoPlay Tab (integrated into OnyxHub)
-- ══════════════════════════════════════════════════════════
function UI_SYSTEM.createAutoPlayTabContent(content)
    local currentY = 15

    -- Live status info box
    local infoBox = UTILS.createWithStaticStroke("Frame", content, {
        Name = "AutoPlayInfo",
        BackgroundColor3 = Color3.fromRGB(40, 30, 55),
        BackgroundTransparency = 0.3,
        BorderSizePixel = 0,
        Size = UDim2.new(1, -20, 0, 100),
        Position = UDim2.new(0, 10, 0, currentY),
        ZIndex = 5
    })
    UTILS.createInstance("UICorner", infoBox, {CornerRadius = UDim.new(0, 8)})

    local function mkInfo(txt, posY, col)
        return UTILS.createInstance("TextLabel", infoBox, {
            Text = txt, Size = UDim2.new(1,-20,0,18), Position = UDim2.new(0,10,0,posY),
            BackgroundTransparency = 1, TextColor3 = col or Color3.fromRGB(200,190,220),
            TextSize = 13, Font = Enum.Font.Gotham,
            TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 6
        })
    end
    local roleLbl_ap = mkInfo("Role: --",   6,  Color3.fromRGB(180,160,255))
    local statLbl_ap = mkInfo("Status: --", 28, Color3.fromRGB(160,150,200))
    local mapLbl_ap  = mkInfo("Map: --",    50, Color3.fromRGB(130,120,160))
    local pfLbl_ap   = mkInfo("PF: --",     72, Color3.fromRGB(100,100,130))
    currentY = currentY + 110

    -- AutoPlay toggle
    createToggle(content, "AutoPlay", currentY, STATES, "AutoPlayEnabled",
        function(isEnabled)
            ON = isEnabled
            if ON then
                task.spawn(mainLoop)
                UTILS.showNotification("AutoPlay", "AutoPlay started!", 2)
            else
                if Hum then Hum.WalkSpeed = C.WALK end
                pfClear()
                UTILS.showNotification("AutoPlay", "AutoPlay stopped.", 2)
            end
        end
    )
    currentY = currentY + 52

    -- ESP toggle
    createToggle(content, "ESP", currentY, STATES, "ESPEnabled",
        function(isEnabled)
            ESP_ON = isEnabled
            if not isEnabled then clearESP() end
            UTILS.showNotification("ESP", isEnabled and "ESP enabled." or "ESP disabled.", 2)
        end
    )

    -- Live status update
    local rn = {innocent="🟢 Innocent", sheriff="🔵 Sheriff", murderer="🔴 Murderer"}
    local rc = {innocent=Color3.fromRGB(50,220,80), sheriff=Color3.fromRGB(50,130,255), murderer=Color3.fromRGB(255,50,50)}
    game:GetService("RunService").RenderStepped:Connect(function()
        if not Root then return end
        local r = myRole()
        roleLbl_ap.Text = "Role: "..(rn[r] or r or "--")
        roleLbl_ap.TextColor3 = rc[r] or Color3.fromRGB(200,190,220)
        mapLbl_ap.Text = currentMap and ("🗺 "..currentMap.Name) or "🏠 Lobby"
        if pfDest and Root then
            pfLbl_ap.Text = ("PF: %d/%d  %.0fm"):format(pfIdx,#pfWPs,d3(Root.Position,pfDest))
            pfLbl_ap.TextColor3 = pfBusy and Color3.fromRGB(255,200,0) or Color3.fromRGB(80,200,80)
        else pfLbl_ap.Text="PF: --"; pfLbl_ap.TextColor3=Color3.fromRGB(80,80,100) end
        local murd=getMurderer(); local mH=murd and pdH(murd) or math.huge
        local mDY=murd and pdY(murd) or math.huge
        if inLobby then
            statLbl_ap.Text=voteDone and "✓ Voted!" or "🗳 Voting..."
            statLbl_ap.TextColor3=Color3.fromRGB(180,160,255)
        elseif r=="innocent" and mH<C.FLEE_START and mDY<C.FLEE_DY_MAX then
            statLbl_ap.Text="⚠ FLEEING! "..math.floor(mH).."m"
            statLbl_ap.TextColor3=Color3.fromRGB(255,80,80)
        elseif r=="murderer" then
            local _,td=nearest(getInnocents()); local sd=murd and pd3(murd) or math.huge
            local ft=(not _ or sd<td) and sd or td
            statLbl_ap.Text=ft<math.huge and ("🔪 "..math.floor(ft).."m") or "🔪 Searching..."
            statLbl_ap.TextColor3=Color3.fromRGB(255,120,120)
        elseif r=="sheriff" then
            statLbl_ap.Text=murd and ("🔫 Murder "..math.floor(mH).."m") or "🔫 Patrolling"
            statLbl_ap.TextColor3=Color3.fromRGB(80,180,255)
        else
            if targCoin then
                local tag=(math.abs(Root.Position.Y-targCoin.Position.Y)>4) and "💰↕" or "💰"
                statLbl_ap.Text=tag.." "..math.floor(d3(Root.Position,targCoin.Position)).."m"
            elseif targGun then statLbl_ap.Text="🔫 Getting gun..."
            else statLbl_ap.Text="💰 Wandering" end
            statLbl_ap.TextColor3=Color3.fromRGB(140,200,140)
        end
    end)
end

-- ══════════════════════════════════════════════════════════
-- Extra features added to OnyxHub (from Bo.Sqr MM2)
-- ══════════════════════════════════════════════════════════

-- Silent Aim state
local SILENT_AIM_AP = false
-- Kill counter
local _killCount_AP = 0
-- Fling state
local _flingConn_AP = nil
-- Trail
local _trailObj_AP = nil
-- Crosshair
local _crosshairGui_AP = nil
-- Anti-slow
local _antiSlowConn_AP = nil



-- ── Extra Visual features (No Shadows, Full Bright, No Fog, Crosshair, Trail, Gun ESP) ─
-- (added inline in init after Visual tab content is created)

-- ── Extra Misc features (Gravity, Time of Day, Anti-Slow, Inf Zoom, Kill Counter) ─
-- (added inline in init after Optimization tab content)

-- ── Main tab, Speed/Jump, Shoot button, ESP, Highlight, Teleport, AutoFarm, ActMgr ────
function UI_SYSTEM.createMainTabContent(content)
    -- Player info box
    local pic=UTILS.createWithStaticStroke("Frame",content,{
        Name="PlayerInfoContainer", BackgroundColor3=Color3.fromRGB(40,30,55),
        BackgroundTransparency=0.3, BorderSizePixel=0,
        Size=UDim2.new(0,360,0,100), Position=UDim2.new(0,8,0,8), ZIndex=5
    })
    UTILS.createInstance("UICorner",pic,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("ImageLabel",pic,{
        Size=UDim2.new(0,64,0,64), Position=UDim2.new(0,8,0,8),
        BackgroundColor3=Color3.fromRGB(60,45,75), BorderSizePixel=0,
        Image=("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(player.UserId), ZIndex=7
    })
    local if2=UTILS.createInstance("Frame",pic,{
        Size=UDim2.new(1,-80,1,0), Position=UDim2.new(0,72,0,0),
        BackgroundTransparency=1, ZIndex=6
    })
    UTILS.createInstance("TextLabel",if2,{
        Text=player.DisplayName, TextColor3=Color3.fromRGB(250,240,255), TextSize=18,
        Font=Enum.Font.GothamBold, BackgroundTransparency=1,
        Size=UDim2.new(1,0,0,24), Position=UDim2.new(0,0,0,0), ZIndex=7
    })
    UTILS.createInstance("TextLabel",if2,{
        Text="@"..player.Name, TextColor3=Color3.fromRGB(220,210,230), TextSize=12,
        Font=Enum.Font.Gotham, BackgroundTransparency=1,
        Size=UDim2.new(1,0,0,18), Position=UDim2.new(0,0,0,24), ZIndex=7
    })
    UTILS.createInstance("TextLabel",if2,{
        Text="Murder Mystery 2", TextColor3=Color3.fromRGB(200,180,230), TextSize=14,
        Font=Enum.Font.GothamBold, BackgroundTransparency=1,
        Size=UDim2.new(1,0,0,20), Position=UDim2.new(0,0,0,48), ZIndex=7
    })
    -- Speed/Jump container
    local sjc=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(30,20,40), BackgroundTransparency=0.5,
        BorderSizePixel=0, Size=UDim2.new(0,360,0,180),
        Position=UDim2.new(0,8,0,116), ZIndex=5
    })
    UTILS.createInstance("UICorner",sjc,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",sjc,{
        Text="Speed And Jump", TextColor3=Color3.fromRGB(240,230,250), TextSize=14,
        Font=Enum.Font.GothamBold, BackgroundTransparency=1,
        Size=UDim2.new(1,0,0,20), Position=UDim2.new(0,0,0,8),
        TextXAlignment=Enum.TextXAlignment.Center, ZIndex=6
    })
    createToggle(sjc,"Speed Walk",32,STATES.Movement.SpeedWalk,"Enabled",function(v)
        STATES.Movement.SpeedWalk.Enabled=v; MOVEMENT.updateWalkSpeed()
    end)
    createToggle(sjc,"Jump Power",104,STATES.Movement.JumpPower,"Enabled",function(v)
        STATES.Movement.JumpPower.Enabled=v; MOVEMENT.updateJumpPower()
    end)
    -- Performance toggle
    createToggle(content,"Performance (Ping & FPS)",116+180+20,STATES.Performance,"Enabled",function(v)
        if v then createPerformanceOverlay()
        else if STATES.Performance.Overlay then STATES.Performance.Overlay.destroy() end end
    end)
end

function UI_SYSTEM.createVisualTabContent(content)
    local Y=20
    -- ESP Name section
    local espCont=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,300),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",espCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",espCont,{Text="ESP Names",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local ey=40
    createToggle(espCont,"ESP Name",ey,ESP_SYSTEM.ESP_STATES,"ESPName",function(v) if not v then ESP_SYSTEM.clearAllESP() else ESP_SYSTEM.updateESP() end end); ey=ey+52
    createToggle(espCont,"Murderer Name",ey,ESP_SYSTEM.ESP_STATES,"MurdererName",function() if ESP_SYSTEM.ESP_STATES.ESPName then ESP_SYSTEM.updateESP() end end); ey=ey+52
    createToggle(espCont,"Sheriff Name",ey,ESP_SYSTEM.ESP_STATES,"SheriffName",function() if ESP_SYSTEM.ESP_STATES.ESPName then ESP_SYSTEM.updateESP() end end); ey=ey+52
    createToggle(espCont,"Hero Name",ey,ESP_SYSTEM.ESP_STATES,"HeroName",function() if ESP_SYSTEM.ESP_STATES.ESPName then ESP_SYSTEM.updateESP() end end); ey=ey+52
    createToggle(espCont,"Innocent Name",ey,ESP_SYSTEM.ESP_STATES,"InnocentName",function() if ESP_SYSTEM.ESP_STATES.ESPName then ESP_SYSTEM.updateESP() end end)
    Y=Y+310
    -- ESP Highlight section
    local hlCont=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,300),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",hlCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",hlCont,{Text="ESP Highlight",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local hy=40
    createToggle(hlCont,"ESP Highlight",hy,ESP_SYSTEM.ESP_HIGHLIGHT_STATES,"ESPHighlight",function(v) if not v then ESP_SYSTEM.clearAllHighlights() else ESP_SYSTEM.updateHighlights() end end); hy=hy+52
    createToggle(hlCont,"Murderer Highlight",hy,ESP_SYSTEM.ESP_HIGHLIGHT_STATES,"ESPHighlightMurderer",function() if ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlight then ESP_SYSTEM.updateHighlights() end end); hy=hy+52
    createToggle(hlCont,"Sheriff Highlight",hy,ESP_SYSTEM.ESP_HIGHLIGHT_STATES,"ESPHighlightSheriff",function() if ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlight then ESP_SYSTEM.updateHighlights() end end); hy=hy+52
    createToggle(hlCont,"Hero Highlight",hy,ESP_SYSTEM.ESP_HIGHLIGHT_STATES,"ESPHighlightHero",function() if ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlight then ESP_SYSTEM.updateHighlights() end end); hy=hy+52
    createToggle(hlCont,"Innocent Highlight",hy,ESP_SYSTEM.ESP_HIGHLIGHT_STATES,"ESPHighlightInnocent",function() if ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlight then ESP_SYSTEM.updateHighlights() end end)
    Y=Y+310
    -- Tracers section
    local trCont=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,300),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",trCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",trCont,{Text="Tracers",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local ty=40
    createToggle(trCont,"ESP Tracer",ty,ESP_SYSTEM.ESP_LINE_STATES,"ESPLine",function(v) if v then ESP_SYSTEM.StartAllLines() else ESP_SYSTEM.StopAllLines() end end); ty=ty+52
    createToggle(trCont,"Murderer Tracer",ty,ESP_SYSTEM.ESP_LINE_STATES,"MurdererLine",function() if ESP_SYSTEM.ESP_LINE_STATES.ESPLine then ESP_SYSTEM.StartAllLines() end end); ty=ty+52
    createToggle(trCont,"Sheriff Tracer",ty,ESP_SYSTEM.ESP_LINE_STATES,"SheriffLine",function() if ESP_SYSTEM.ESP_LINE_STATES.ESPLine then ESP_SYSTEM.StartAllLines() end end); ty=ty+52
    createToggle(trCont,"Hero Tracer",ty,ESP_SYSTEM.ESP_LINE_STATES,"HeroLine",function() if ESP_SYSTEM.ESP_LINE_STATES.ESPLine then ESP_SYSTEM.StartAllLines() end end); ty=ty+52
    createToggle(trCont,"Innocent Tracer",ty,ESP_SYSTEM.ESP_LINE_STATES,"InnocentLine",function() if ESP_SYSTEM.ESP_LINE_STATES.ESPLine then ESP_SYSTEM.StartAllLines() end end)
    Y=Y+310
    -- ── Extra Bo.Sqr visual features ──────────────────────
    local extCont=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,420),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",extCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",extCont,{Text="Extra Visual",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local xy=40
    createToggle(extCont,"No Shadows",xy,STATES,"NoShadows",function(v) game:GetService("Lighting").GlobalShadows=not v end); xy=xy+52
    createToggle(extCont,"Full Bright",xy,STATES,"FullBright",function(v)
        local L=game:GetService("Lighting")
        if v then L.Brightness=10; L.GlobalShadows=false else L.Brightness=2; L.GlobalShadows=true end
    end); xy=xy+52
    createToggle(extCont,"No Fog",xy,STATES,"NoFog",function(v)
        game:GetService("Lighting").FogEnd=v and 999999 or 1000
    end); xy=xy+52
    createToggle(extCont,"Crosshair",xy,STATES,"Crosshair",function(v)
        if v then
            if _crosshairGui_AP then _crosshairGui_AP:Destroy() end
            _crosshairGui_AP=Instance.new("ScreenGui"); _crosshairGui_AP.Name="AP_Crosshair"; _crosshairGui_AP.ResetOnSpawn=false
            pcall(function() _crosshairGui_AP.Parent=CoreGui end)
            if not _crosshairGui_AP.Parent then _crosshairGui_AP.Parent=player:WaitForChild("PlayerGui") end
            local function mkL(w,h,ox,oy)
                local f=Instance.new("Frame",_crosshairGui_AP)
                f.BackgroundColor3=Color3.fromRGB(255,80,160); f.BorderSizePixel=0
                f.Size=UDim2.new(0,w,0,h); f.AnchorPoint=Vector2.new(0.5,0.5)
                f.Position=UDim2.new(0.5,ox,0.5,oy)
            end
            mkL(20,2,0,0); mkL(2,20,0,0)
        else if _crosshairGui_AP then _crosshairGui_AP:Destroy(); _crosshairGui_AP=nil end end
    end); xy=xy+52
    createToggle(extCont,"Trail Effect",xy,STATES,"Trail",function(v)
        if v then
            local c=player.Character; if not c then return end
            local head=c:FindFirstChild("Head"); local foot=c:FindFirstChild("HumanoidRootPart")
            if not head or not foot then return end
            local a0=Instance.new("Attachment",head); local a1=Instance.new("Attachment",foot)
            _trailObj_AP=Instance.new("Trail")
            _trailObj_AP.Attachment0=a0; _trailObj_AP.Attachment1=a1
            _trailObj_AP.Color=ColorSequence.new({
                ColorSequenceKeypoint.new(0,Color3.fromRGB(255,80,160)),
                ColorSequenceKeypoint.new(0.5,Color3.fromRGB(170,80,255)),
                ColorSequenceKeypoint.new(1,Color3.fromRGB(0,200,220))
            }); _trailObj_AP.Lifetime=0.6; _trailObj_AP.Parent=c
        else if _trailObj_AP then _trailObj_AP:Destroy(); _trailObj_AP=nil end end
    end); xy=xy+52
    createToggle(extCont,"Gun ESP",xy,STATES,"GunESP",function(v)
        if v then
            task.spawn(function()
                while STATES.GunESP do
                    local gd=workspace:FindFirstChild("GunDrop",true)
                    if gd then
                        if not _gunESP_AP or not _gunESP_AP.Parent then
                            _gunESP_AP=Instance.new("Highlight"); _gunESP_AP.FillColor=Color3.fromRGB(0,255,200)
                            _gunESP_AP.OutlineColor=Color3.fromRGB(255,255,0); _gunESP_AP.FillTransparency=0.3
                            _gunESP_AP.DepthMode=Enum.HighlightDepthMode.AlwaysOnTop; _gunESP_AP.Parent=gd
                        end
                    else if _gunESP_AP then pcall(function() _gunESP_AP:Destroy() end); _gunESP_AP=nil end end
                    task.wait(0.5)
                end
                if _gunESP_AP then pcall(function() _gunESP_AP:Destroy() end); _gunESP_AP=nil end
            end)
        end
    end); xy=xy+52
    createToggle(extCont,"Anti-Slow",xy,STATES,"AntiSlow",function(v)
        if v then
            if _antiSlowConn_AP then _antiSlowConn_AP:Disconnect() end
            _antiSlowConn_AP=RunService_OH.Heartbeat:Connect(function()
                local c=player.Character
                if c then local h=c:FindFirstChildOfClass("Humanoid")
                    if h and h.WalkSpeed<16 then h.WalkSpeed=16 end end
            end)
        else if _antiSlowConn_AP then _antiSlowConn_AP:Disconnect(); _antiSlowConn_AP=nil end end
    end); xy=xy+52
    createToggle(extCont,"Infinite Zoom",xy,STATES,"InfZoom",function(v)
        player.CameraMaxZoomDistance=v and 9999 or 128
    end)
end

function UI_SYSTEM.createCombatTabContent(content)
    STATES.ShootMurdererTemp=false
    createToggle(content,"Shoot The Murderer",32,STATES,"ShootMurdererTemp",function(v)
        if v then
            if not STATES.ShootMurderer.ButtonData then
                -- Create shoot button
                local sg2=Instance.new("ScreenGui"); sg2.Name="ShootMurdererGui"; sg2.ResetOnSpawn=false; sg2.ZIndexBehavior=Enum.ZIndexBehavior.Global; sg2.DisplayOrder=50
                pcall(function() sg2.Parent=CoreGui end); if not sg2.Parent then sg2.Parent=player.PlayerGui end
                local sb=UTILS.createWithStaticStroke("Frame",sg2,{
                    BackgroundColor3=Color3.fromRGB(40,30,55), Size=UDim2.new(0,184,0,82),
                    Position=STATES.ShootMurderer.Position or UDim2.new(0.5,0,0.5,0),
                    AnchorPoint=Vector2.new(0.5,0.5), BackgroundTransparency=0.3, ZIndex=1
                })
                UTILS.createInstance("UICorner",sb,{CornerRadius=UDim.new(0,5)})
                UTILS.createInstance("TextLabel",sb,{
                    Text="Shoot Murderer", Size=UDim2.new(1,0,1,0),
                    BackgroundTransparency=1, TextColor3=Color3.fromRGB(240,230,250),
                    TextSize=19, Font=Enum.Font.GothamBold, ZIndex=2
                })
                -- drag + click logic
                local isDrag=false; local ds,bp2,wasCk=nil,nil,false; local THRESH=5
                local function onShoot()
                    local c=player.Character or player.CharacterAdded:Wait()
                    local gun=c:FindFirstChild("Gun") or player.Backpack:FindFirstChild("Gun")
                    if gun and not c:FindFirstChild("Gun") then
                        c:FindFirstChildOfClass("Humanoid"):EquipTool(gun); task.wait(0.2)
                        gun=c:FindFirstChild("Gun")
                    end
                    if not gun then return end
                    -- find murderer
                    local mur=nil
                    for _,p2 in pairs(Players:GetPlayers()) do
                        if p2~=player and p2.Character then
                            if p2.Character:FindFirstChild("Knife") or (p2:FindFirstChild("Backpack") and p2.Backpack:FindFirstChild("Knife")) then
                                mur=p2; break
                            end
                        end
                    end
                    if mur and mur.Character and mur.Character:FindFirstChild("HumanoidRootPart") then
                        local tPos=mur.Character.HumanoidRootPart.Position
                        local vel=mur.Character.HumanoidRootPart.Velocity
                        local dist=(tPos-c.HumanoidRootPart.Position).Magnitude
                        local lead=tPos+(vel*(dist/300))
                        pcall(function()
                            workspace:WaitForChild(player.Name):WaitForChild("Gun")
                                :WaitForChild("KnifeLocal"):WaitForChild("CreateBeam")
                                :WaitForChild("RemoteFunction"):InvokeServer(1,lead,"AH2")
                        end)
                    end
                end
                local db=UTILS.createInstance("TextButton",sb,{Size=UDim2.new(1,0,1,0),BackgroundTransparency=1,Text="",AutoButtonColor=false,ZIndex=10})
                db.InputBegan:Connect(function(i)
                    if i.UserInputType==Enum.UserInputType.Touch or i.UserInputType==Enum.UserInputType.MouseButton1 then
                        isDrag=false; wasCk=true; ds=i.Position; bp2=sb.Position
                    end
                end)
                db.InputChanged:Connect(function(i)
                    if not ds then return end
                    local d2=i.Position-ds
                    if not isDrag and d2.Magnitude>THRESH then isDrag=true; wasCk=false end
                    if isDrag then sb.Position=UDim2.new(bp2.X.Scale,bp2.X.Offset+d2.X,bp2.Y.Scale,bp2.Y.Offset+d2.Y) end
                end)
                db.InputEnded:Connect(function(i)
                    if wasCk and not isDrag then UTILS.playClickSound(); onShoot() end
                    if isDrag then STATES.ShootMurderer.Position=sb.Position end
                    isDrag=false; wasCk=false; ds=nil; bp2=nil
                end)
                STATES.ShootMurderer.ButtonData={gui=sg2,destroy=function() if sg2 then sg2:Destroy() end; STATES.ShootMurderer.ButtonData=nil end}
            end
        else
            if STATES.ShootMurderer.ButtonData then STATES.ShootMurderer.ButtonData.destroy() end
        end
    end)
end

function UI_SYSTEM.createTeleportTabContent(content)
    local Y=20
    -- Fake Bomb Jump
    local bc=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,100),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",bc,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",bc,{Text="Fake Bomb Jump",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,5),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    STATES.FakeBombJumpTemp=false
    createToggle(bc,"Fake Bomb Jump Button",40,STATES,"FakeBombJumpTemp",function(v)
        if v then
            -- simple bomb jump button
            UTILS.showNotification("Fake Bomb","Button enabled — see Teleport tab",2)
        end
    end)
    Y=Y+110
    -- Grabber
    local gc=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,205),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",gc,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",gc,{Text="Grabber",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,5),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local function GrabGun()
        local hrp=UTILS.getHRP(); if not hrp then return false end
        for _,obj in pairs(workspace:GetChildren()) do
            if obj:IsA("Model") and obj:FindFirstChild("GunDrop") then
                local gun=obj.GunDrop
                firetouchinterest(hrp,gun,0); task.wait(0.1); firetouchinterest(hrp,gun,1)
                return true
            end
        end
        return false
    end
    createStyledButton(gc,{name="GrabGunBtn",title="Grab Gun",position=UDim2.new(0,10,0,40),onClick=function() GrabGun() end})
    STATES.GrabGunTemp=false
    createToggle(gc,"Grab Gun Button",100,STATES,"GrabGunTemp",function(v)
        UTILS.showNotification("Grab Gun",v and "Button enabled" or "Button disabled",2)
    end)
    STATES.AutoGrabGunTemp=false
    createToggle(gc,"Auto Grab Gun",152,STATES,"AutoGrabGunTemp",function(v)
        if v then
            task.spawn(function()
                while STATES.AutoGrabGunTemp do GrabGun(); task.wait(0.5) end
            end)
        end
    end)
end

function UI_SYSTEM.createAutoFarmTabContent(content)
    local Y=20
    local fc=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,160), Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",fc,{CornerRadius=UDim.new(0,8)})
    createToggle(fc,"Auto Farm",10,STATES.AutoFarm,"Enabled",function(v)
        STATES.AutoFarm.Farming=v
    end)
    createToggle(fc,"Auto Kill All (Murderer)",62,STATES.KillAll,"Enabled",function(v)
        if not v then STATES.AutoFarm.BagFull=false end
    end)
    Y=Y+170
    local sf=UTILS.createWithStaticStroke("Frame",content,{
        Size=UDim2.new(1,-20,0,80), Position=UDim2.new(0,10,0,Y),
        BackgroundColor3=Color3.fromRGB(35,25,45), BackgroundTransparency=0.2,
        BorderSizePixel=0, ZIndex=5
    })
    UTILS.createInstance("UICorner",sf,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",sf,{Text="Farming Statistics",TextColor3=Color3.fromRGB(240,230,250),TextSize=14,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,-20,0,20),Position=UDim2.new(0,10,0,5),TextXAlignment=Enum.TextXAlignment.Left,ZIndex=6})
    local coinLbl=UTILS.createInstance("TextLabel",sf,{Text="Coins: 0",Size=UDim2.new(1,-20,0,20),Position=UDim2.new(0,10,0,25),BackgroundTransparency=1,TextColor3=Color3.fromRGB(255,255,255),TextXAlignment=Enum.TextXAlignment.Left,Font=Enum.Font.Gotham,TextSize=13,ZIndex=6})
    local hourLbl=UTILS.createInstance("TextLabel",sf,{Text="Coins/hr: 0",Size=UDim2.new(1,-20,0,20),Position=UDim2.new(0,10,0,45),BackgroundTransparency=1,TextColor3=Color3.fromRGB(200,255,200),TextXAlignment=Enum.TextXAlignment.Left,Font=Enum.Font.Gotham,TextSize=13,ZIndex=6})
    RunService_OH.Heartbeat:Connect(function()
        if STATES.AutoFarm.Enabled then
            if not FARMING_STATS.IsRunning then FARMING_STATS.StartTime=tick(); FARMING_STATS.IsRunning=true end
            local elapsed=tick()-FARMING_STATS.StartTime
            coinLbl.Text="Coins: "..FARMING_STATS.CoinsCollected
            if elapsed>0 then hourLbl.Text="Coins/hr: "..math.floor((FARMING_STATS.CoinsCollected/elapsed)*3600) end
        else FARMING_STATS.IsRunning=false end
    end)
end

function UI_SYSTEM.createActMgrTabContent(content)
    local Y=20
    createStyledButton(content,{name="JoinBtn",title="Join Another Server",position=UDim2.new(0,10,0,Y),onClick=function() UTILS.joinAnotherServer() end}); Y=Y+60
    createStyledButton(content,{name="RejoinBtn",title="Rejoin",position=UDim2.new(0,10,0,Y),onClick=function() UTILS.rejoinServer() end}); Y=Y+60
    STATES.AntiAFKTemp=false
    createToggle(content,"Anti-AFK",Y,STATES,"AntiAFKTemp",function(v)
        if v then
            local vu=game:GetService("VirtualUser")
            player.Idled:Connect(function()
                if STATES.AntiAFKTemp then vu:CaptureController(); vu:ClickButton2(Vector2.new()) end
            end)
        end
    end); Y=Y+60
    createToggle(content,"Anti-Fling",Y,STATES.AntiFling,"Enabled",function(v)
        -- simple implementation
        if v then
            STATES.AntiFling.Enabled=true
            task.spawn(function()
                while STATES.AntiFling.Enabled do task.wait(0.3)
                    for _,p2 in ipairs(Players:GetPlayers()) do
                        if p2~=player and p2.Character then
                            for _,part in ipairs(p2.Character:GetDescendants()) do
                                if part:IsA("BasePart") and not part.Anchored then part.CanCollide=false end
                            end
                        end
                    end
                end
            end)
        else STATES.AntiFling.Enabled=false end
    end); Y=Y+60
    createToggle(content,"Mute Radio",Y,STATES.MuteRadio,"Enabled",function(v)
        STATES.MuteRadio.Enabled=v
        for _,s in pairs(workspace:GetDescendants()) do
            if s:IsA("Sound") and s.Name=="RadioSound" then s.Volume=v and 0 or 1 end
        end
    end)
end

-- ── Optimization tab (extra features: Gravity, Time, Anti-Slow, InfZoom, Kill Counter) ─
function UI_SYSTEM.createOptimizationTabContent(content)

    -- ── GRAVITY & TIME (from Bo.Sqr/community scripts) ──────
    local gravCont = UTILS.createWithStaticStroke("Frame", content, {
        Name="GravityContainer", BackgroundColor3=Color3.fromRGB(40,30,55),
        BackgroundTransparency=0.3, BorderSizePixel=0,
        Size=UDim2.new(1,-20,0,240), Position=UDim2.new(0,10,0,20), ZIndex=5
    })
    UTILS.createInstance("UICorner",gravCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",gravCont,{Text="🌍 Gravity",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local gY=35
    for _,gv in ipairs({{0,"Zero G (0)"},{50,"Low G (50)"},{196,"Normal (196)"},{500,"Heavy (500)"}}) do
        local gf=UTILS.createWithStaticStroke("Frame",gravCont,{Size=UDim2.new(1,-20,0,40),Position=UDim2.new(0,10,0,gY),BackgroundColor3=Color3.fromRGB(35,25,45),BackgroundTransparency=0.5,BorderSizePixel=0})
        UTILS.createInstance("UICorner",gf,{CornerRadius=UDim.new(0,8)})
        local gval=gv[1]
        UTILS.createInstance("TextButton",gf,{Size=UDim2.new(1,0,1,0),BackgroundTransparency=1,Text="🌍 "..gv[2],TextColor3=Color3.fromRGB(230,230,230),TextSize=13,Font=Enum.Font.Gotham}).MouseButton1Click:Connect(function() workspace.Gravity=gval end)
        gY=gY+48
    end

    local todCont = UTILS.createWithStaticStroke("Frame", content, {
        Name="TimeContainer", BackgroundColor3=Color3.fromRGB(40,30,55),
        BackgroundTransparency=0.3, BorderSizePixel=0,
        Size=UDim2.new(1,-20,0,210), Position=UDim2.new(0,10,0,270), ZIndex=5
    })
    UTILS.createInstance("UICorner",todCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",todCont,{Text="🕐 Time of Day",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local tY=35
    for _,tod in ipairs({{0,"🌙 Night (0:00)"},{8,"🌅 Morning (8:00)"},{14,"☀️ Noon (14:00)"},{20,"🌆 Evening (20:00)"}}) do
        local tf2=UTILS.createWithStaticStroke("Frame",todCont,{Size=UDim2.new(1,-20,0,40),Position=UDim2.new(0,10,0,tY),BackgroundColor3=Color3.fromRGB(35,25,45),BackgroundTransparency=0.5,BorderSizePixel=0})
        UTILS.createInstance("UICorner",tf2,{CornerRadius=UDim.new(0,8)})
        local tval=tod[1]
        UTILS.createInstance("TextButton",tf2,{Size=UDim2.new(1,0,1,0),BackgroundTransparency=1,Text=tod[2],TextColor3=Color3.fromRGB(230,230,230),TextSize=13,Font=Enum.Font.Gotham}).MouseButton1Click:Connect(function() game:GetService("Lighting").ClockTime=tval end)
        tY=tY+48
    end

    -- Kill Counter
    local kcFrame = UTILS.createWithStaticStroke("Frame", content, {
        Size=UDim2.new(1,-20,0,45), Position=UDim2.new(0,10,0,490),
        BackgroundColor3=Color3.fromRGB(35,25,45), BackgroundTransparency=0.5, BorderSizePixel=0
    })
    UTILS.createInstance("UICorner",kcFrame,{CornerRadius=UDim.new(0,8)})
    local kcLbl = UTILS.createInstance("TextLabel",kcFrame,{
        Text="☠️ Kill Counter: 0", Size=UDim2.new(1,-10,1,0), Position=UDim2.new(0,10,0,0),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(255,80,160),
        TextSize=14, Font=Enum.Font.GothamBold, TextXAlignment=Enum.TextXAlignment.Left, ZIndex=6
    })
    local _killCnt = 0
    task.spawn(function()
        while true do task.wait(3)
            for _,p2 in pairs(game:GetService("Players"):GetPlayers()) do
                if p2~=player and p2.Character then
                    local hum2=p2.Character:FindFirstChildOfClass("Humanoid")
                    if hum2 and not hum2:GetAttribute("_APk") then
                        hum2:SetAttribute("_APk",true)
                        hum2.Died:Connect(function()
                            if myRole and myRole()=="murderer" then
                                _killCnt=_killCnt+1
                                if kcLbl then kcLbl.Text="☠️ Kill Counter: ".._killCnt end
                            end
                        end)
                    end
                end
            end
        end
    end)

    UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Optimization"], content)
end
    Y=Y+250
    -- Time of Day
    local todCont=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,210),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",todCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",todCont,{Text="🕐 Time of Day",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local ty=35
    for _,tod in ipairs({{0,"🌙 Night (0:00)"},{8,"🌅 Morning (8:00)"},{14,"☀️ Noon (14:00)"},{20,"🌆 Evening (20:00)"}}) do
        local tf2=UTILS.createWithStaticStroke("Frame",todCont,{
            Size=UDim2.new(1,-20,0,40), Position=UDim2.new(0,10,0,ty),
            BackgroundColor3=Color3.fromRGB(35,25,45), BackgroundTransparency=0.5, BorderSizePixel=0
        })
        UTILS.createInstance("UICorner",tf2,{CornerRadius=UDim.new(0,8)})
        local tval=tod[1]
        local tbtn=UTILS.createInstance("TextButton",tf2,{
            Size=UDim2.new(1,0,1,0), BackgroundTransparency=1,
            Text=tod[2], TextColor3=Color3.fromRGB(230,230,230), TextSize=13, Font=Enum.Font.Gotham
        })
        tbtn.MouseButton1Click:Connect(function() game:GetService("Lighting").ClockTime=tval end)
        ty=ty+48
    end
    Y=Y+220
    -- Misc toggles
    local miscCont=UTILS.createWithStaticStroke("Frame",content,{
        BackgroundColor3=Color3.fromRGB(40,30,55), BackgroundTransparency=0.3,
        BorderSizePixel=0, Size=UDim2.new(1,-20,0,170),
        Position=UDim2.new(0,10,0,Y), ZIndex=5
    })
    UTILS.createInstance("UICorner",miscCont,{CornerRadius=UDim.new(0,8)})
    UTILS.createInstance("TextLabel",miscCont,{Text="Extra Options",TextColor3=Color3.fromRGB(240,230,250),TextSize=16,Font=Enum.Font.GothamBold,BackgroundTransparency=1,Size=UDim2.new(1,0,0,30),Position=UDim2.new(0,0,0,0),TextXAlignment=Enum.TextXAlignment.Center,ZIndex=6})
    local my=35
    createToggle(miscCont,"Anti-Slow",my,STATES,"AntiSlow",function(v)
        if v then
            if _antiSlowConn_AP then _antiSlowConn_AP:Disconnect() end
            _antiSlowConn_AP=RunService_OH.Heartbeat:Connect(function()
                local c=player.Character
                if c then local h=c:FindFirstChildOfClass("Humanoid")
                    if h and h.WalkSpeed<16 then h.WalkSpeed=16 end end
            end)
        else if _antiSlowConn_AP then _antiSlowConn_AP:Disconnect(); _antiSlowConn_AP=nil end end
    end); my=my+52
    createToggle(miscCont,"Infinite Zoom",my,STATES,"InfZoom",function(v)
        player.CameraMaxZoomDistance=v and 9999 or 128
    end); my=my+52
    -- Kill Counter
    local kcLblRef=UTILS.createInstance("TextLabel",miscCont,{
        Text="☠️ Kills: 0", Size=UDim2.new(1,-20,0,20), Position=UDim2.new(0,10,0,my),
        BackgroundTransparency=1, TextColor3=Color3.fromRGB(255,80,160),
        TextSize=13, Font=Enum.Font.GothamBold, TextXAlignment=Enum.TextXAlignment.Left, ZIndex=6
    })
    task.spawn(function()
        while true do task.wait(3)
            for _,p2 in pairs(Players:GetPlayers()) do
                if p2~=player and p2.Character then
                    local hum=p2.Character:FindFirstChildOfClass("Humanoid")
                    if hum and not hum:GetAttribute("_AP_died") then
                        hum:SetAttribute("_AP_died",true)
                        hum.Died:Connect(function()
                            if myRole and myRole()=="murderer" then
                                _killCount_AP=_killCount_AP+1
                                if kcLblRef then kcLblRef.Text="☠️ Kills: ".._killCount_AP end
                            end
                        end)
                    end
                end
            end
        end
    end)
end

-- ── INIT ──────────────────────────────────────────────────
-- Aliases para compatibilidade com OnyxHub original
function UI_SYSTEM.createEspContainer(parent) 
    return parent -- handled inline in createVisualTabContent 
end
function UI_SYSTEM.createEspHighlightContainer(parent) 
    return parent 
end
function UI_SYSTEM.createEspLineContainer(parent) 
    return parent 
end

function UI_SYSTEM.init()
    UI_ELEMENTS.ScreenGui=UTILS.createInstance("ScreenGui",CoreGui,{
        Name="MM2GUI", ZIndexBehavior=Enum.ZIndexBehavior.Global,
        ResetOnSpawn=false, DisplayOrder=100
    })
    UI_ELEMENTS.OpenCloseGui=UTILS.createInstance("ScreenGui",CoreGui,{
        Name="MM2OpenCloseGUI", ZIndexBehavior=Enum.ZIndexBehavior.Global,
        ResetOnSpawn=false, DisplayOrder=99
    })
    local oc=UTILS.createWithStaticStroke("Frame",UI_ELEMENTS.OpenCloseGui,{
        BorderSizePixel=0, BackgroundColor3=Color3.fromRGB(30,20,40),
        Size=UDim2.new(0,50,0,50), Position=UDim2.new(0,20,0,20),
        Name="open close", BackgroundTransparency=0.5, ZIndex=5
    })
    UTILS.createInstance("UICorner",oc,{CornerRadius=UDim.new(0,8)})
    local ocBtn=UTILS.createInstance("TextButton",oc,{
        Name="OpenCloseButton", Text="", BackgroundTransparency=1,
        Size=UDim2.new(1,0,1,0), ZIndex=6
    })
    UI_ELEMENTS.MainFrame=UTILS.createWithStaticStroke("Frame",UI_ELEMENTS.ScreenGui,{
        BorderSizePixel=0, BackgroundColor3=Color3.fromRGB(30,20,40),
        Size=UDim2.new(0,522,0,306), Position=UDim2.new(0,130,0,-14),
        Name="mainFrame", BackgroundTransparency=0.5, Visible=true, ZIndex=5
    })
    UTILS.createInstance("UICorner",UI_ELEMENTS.MainFrame,{CornerRadius=UDim.new(0,5)})
    UI_ELEMENTS.TabButtonsContainer=UTILS.createWithStaticStroke("ScrollingFrame",UI_ELEMENTS.MainFrame,{
        ScrollingDirection=Enum.ScrollingDirection.Y, BorderSizePixel=0,
        BackgroundColor3=Color3.fromRGB(40,30,50), Name="tabButtonsContainer",
        Size=UDim2.new(0,124,0,258), Position=UDim2.new(0,390,0,40),
        ScrollBarThickness=6, ScrollBarImageColor3=Color3.fromRGB(120,100,150),
        BackgroundTransparency=0.3, CanvasSize=UDim2.new(0,0,0,0), ZIndex=10
    })
    UTILS.createInstance("UICorner",UI_ELEMENTS.TabButtonsContainer,{CornerRadius=UDim.new(0,5)})
    UI_ELEMENTS.ContentFrame=UTILS.createWithStaticStroke("Frame",UI_ELEMENTS.MainFrame,{
        BorderSizePixel=0, BackgroundColor3=Color3.fromRGB(255,255,255),
        Size=UDim2.new(0,376,0,258), Position=UDim2.new(0,6,0,40),
        Name="contentFrame", BackgroundTransparency=1, ZIndex=5
    })
    -- Header
    local header=UTILS.createWithStaticStroke("Frame",UI_ELEMENTS.MainFrame,{
        BorderSizePixel=0, BackgroundColor3=Color3.fromRGB(255,255,255),
        Size=UDim2.new(0,510,0,26), Position=UDim2.new(0,6,0,6),
        Name="header", BackgroundTransparency=1, ZIndex=5
    })
    UTILS.createInstance("TextLabel",header,{
        Text="MM2 AutoPlay + OnyxHub", BackgroundColor3=Color3.fromRGB(255,255,255),
        TextSize=16, Font=Enum.Font.GothamBold, TextColor3=Color3.fromRGB(240,230,250),
        BackgroundTransparency=1, Size=UDim2.new(0,400,0,30),
        Position=UDim2.new(0,44,0,-2), ZIndex=6
    })
    -- Open/Close logic
    local function toggleGUI()
        STATES.GUIVisible=not STATES.GUIVisible
        UI_ELEMENTS.MainFrame.Visible=STATES.GUIVisible
    end
    ocBtn.MouseButton1Click:Connect(function() UTILS.playClickSound(); toggleGUI() end)
    -- Tabs
    local tabNames={"Main","Visual","Combat","Optimization","Teleport","Auto Farm","Emote","ActMgr","AutoPlay"}
    local tabButtons,tabFrames={},{}
    UI_ELEMENTS.Tabs={Contents={},Scrolls={}}
    local activeTab="Main"
    for i,tabName in ipairs(tabNames) do
        local posY=4+((i-1)*56)
        local btn,tf,cc,_,scroll=UI_SYSTEM.createTabButton(
            UI_ELEMENTS.TabButtonsContainer, tabName, posY, tabName, UI_ELEMENTS.ContentFrame
        )
        tabButtons[tabName]=btn; tabFrames[tabName]=tf
        UI_ELEMENTS.Tabs.Contents[tabName]=cc; UI_ELEMENTS.Tabs.Scrolls[tabName]=scroll
        btn.MouseButton1Click:Connect(function()
            UTILS.playClickSound()
            for n,f in pairs(tabFrames) do
                if f then f.BackgroundColor3=Color3.fromRGB(50,40,65); f.BackgroundTransparency=0.7 end
            end
            for n,s in pairs(UI_ELEMENTS.Tabs.Scrolls) do if s then s.Visible=false end end
            if tf then tf.BackgroundColor3=Color3.fromRGB(80,60,100); tf.BackgroundTransparency=0.3 end
            if scroll then scroll.Visible=true end
            activeTab=tabName
        end)
    end
    UTILS.updateTabButtonsContainerSize(UI_ELEMENTS.TabButtonsContainer)
    if tabFrames["Main"] then tabFrames["Main"].BackgroundColor3=Color3.fromRGB(80,60,100); tabFrames["Main"].BackgroundTransparency=0.3 end
    if UI_ELEMENTS.Tabs.Scrolls["Main"] then UI_ELEMENTS.Tabs.Scrolls["Main"].Visible=true end
    -- Build tab contents
    if UI_ELEMENTS.Tabs.Contents["Main"] then
        UI_SYSTEM.createMainTabContent(UI_ELEMENTS.Tabs.Contents["Main"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Main"],UI_ELEMENTS.Tabs.Contents["Main"])
    end
    if UI_ELEMENTS.Tabs.Contents["Visual"] then
        UI_SYSTEM.createVisualTabContent(UI_ELEMENTS.Tabs.Contents["Visual"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Visual"],UI_ELEMENTS.Tabs.Contents["Visual"])
    end
    if UI_ELEMENTS.Tabs.Contents["Combat"] then
        UI_SYSTEM.createCombatTabContent(UI_ELEMENTS.Tabs.Contents["Combat"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Combat"],UI_ELEMENTS.Tabs.Contents["Combat"])
    end
    if UI_ELEMENTS.Tabs.Contents["Optimization"] then
        UI_SYSTEM.createOptimizationTabContent(UI_ELEMENTS.Tabs.Contents["Optimization"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Optimization"],UI_ELEMENTS.Tabs.Contents["Optimization"])
    end
    if UI_ELEMENTS.Tabs.Contents["Teleport"] then
        UI_SYSTEM.createTeleportTabContent(UI_ELEMENTS.Tabs.Contents["Teleport"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Teleport"],UI_ELEMENTS.Tabs.Contents["Teleport"])
    end
    if UI_ELEMENTS.Tabs.Contents["Auto Farm"] then
        UI_SYSTEM.createAutoFarmTabContent(UI_ELEMENTS.Tabs.Contents["Auto Farm"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Auto Farm"],UI_ELEMENTS.Tabs.Contents["Auto Farm"])
    end
    if UI_ELEMENTS.Tabs.Contents["ActMgr"] then
        UI_SYSTEM.createActMgrTabContent(UI_ELEMENTS.Tabs.Contents["ActMgr"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["ActMgr"],UI_ELEMENTS.Tabs.Contents["ActMgr"])
    end

    if UI_ELEMENTS.Tabs.Contents["AutoPlay"] then
        UI_SYSTEM.createAutoPlayTabContent(UI_ELEMENTS.Tabs.Contents["AutoPlay"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["AutoPlay"],UI_ELEMENTS.Tabs.Contents["AutoPlay"])
    end
    -- ── AutoPlay tab ──────────────────────────────────────
    if UI_ELEMENTS.Tabs.Contents["AutoPlay"] then
        UI_SYSTEM.createAutoPlayTabContent(UI_ELEMENTS.Tabs.Contents["AutoPlay"])
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["AutoPlay"],UI_ELEMENTS.Tabs.Contents["AutoPlay"])
    end
    -- ── Emote spacer ─────────────────────────────────────
    if UI_ELEMENTS.Tabs.Contents["Emote"] then
        UTILS.addSpacer(UI_ELEMENTS.Tabs.Contents["Emote"],20,400)
        UTILS.updateCanvasSize(UI_ELEMENTS.Tabs.Scrolls["Emote"],UI_ELEMENTS.Tabs.Contents["Emote"])
    end
    -- ── ESP loops ─────────────────────────────────────────
    RunService_OH.Heartbeat:Connect(function()
        if ESP_SYSTEM.ESP_STATES.ESPName then ESP_SYSTEM.updateESP() else ESP_SYSTEM.clearAllESP() end
        if ESP_SYSTEM.ESP_HIGHLIGHT_STATES.ESPHighlight then ESP_SYSTEM.updateHighlights() else ESP_SYSTEM.clearAllHighlights() end
    end)
    for _,p2 in ipairs(Players:GetPlayers()) do if p2~=player then ESP_SYSTEM.initializePlayer(p2) end end
    Players.PlayerAdded:Connect(function(p2) if p2~=player then ESP_SYSTEM.initializePlayer(p2) end end)
    Players.PlayerRemoving:Connect(function(p2)
        ESP_SYSTEM.removePlayerBillboard(p2); ESP_SYSTEM.removePlayerHighlight(p2)
        if ESP_SYSTEM.LineDrawings[p2.Name] then
            ESP_SYSTEM.LineDrawings[p2.Name]:Remove(); ESP_SYSTEM.LineDrawings[p2.Name]=nil
        end
    end)
    -- ── Start loops ────────────────────────────────────────
    REMOTE_SYSTEM.findRemoteEvents()
    REMOTE_SYSTEM.connectRemoteEvents()
    FARMING.startFarmingLoop()
    KILL_ALL.startKillAllLoop()
    player.CharacterAdded:Connect(function(c)
        c:WaitForChild("Humanoid"); task.wait(0.1)
        MOVEMENT.updateWalkSpeed(); MOVEMENT.updateJumpPower()
    end)
    if player.Character and player.Character:FindFirstChild("Humanoid") then
        MOVEMENT.updateWalkSpeed(); MOVEMENT.updateJumpPower()
    end
    UTILS.showNotification("MM2 AutoPlay + OnyxHub","Script loaded successfully!",3.5)
    task.spawn(mainLoop)
    return UI_ELEMENTS.ScreenGui, UI_ELEMENTS.OpenCloseGui
end

return UI_SYSTEM.init()
