-- API хотспотов и использования:
--   MDF_Interact.AddHotspot( ent, id, localPos, { radius=3, label="Play", tip="ЛКМ - вкл/выкл", OnUse=function(ent, hs) end } )
--   MDF_Interact.RemoveHotspot( ent, id )
--   MDF_Interact.SetUsable( ent, true, { label="Открыть", offset=Vector(0,0,10) } )
--   (иконку E также включает ent:SetNWBool( "MDF_Usable", true ) с сервера)
--
-- API поверхностей (для внешних систем, например экранов):
--   MDF_Interact.RegisterSurface( surface ) / UnregisterSurface( surface )
--   surface = {
--     Entity   = ent,                               -- обязательно: удержание E на этой энтити включает режим
--     Pick     = function( self, ply, start, dir, maxDist ) return dist, a, b end,   -- луч; nil если мимо
--     Cursor   = "blank",                           -- необязательно: системный курсор над поверхностью
--     HoldLabel = "Удерживать - управление",        -- необязательно: подпись под E-иконкой
--     OnMode   = function( self, active ) end,      -- режим управления включён/выключен
--     OnHover  = function( self, hovering ) end,    -- курсор вошёл/вышел
--     OnCursor = function( self, a, b, moved ) end, -- позиция на поверхности (a, b из Pick); moved=false при нажатии
--     OnButton = function( self, code, pressed ) end,  -- MOUSE_LEFT / RIGHT / MIDDLE
--     OnWheel  = function( self, delta ) end,
--   }
--
-- Хук: hook.Run( "MDF_InteractMode", active ) - режим управления включился/выключился.

MDF_Interact = MDF_Interact or {}
local I = MDF_Interact

local defaults = {
    Key               = KEY_E,
    HoldTime          = 0.35,   -- удержание до режима управления
    UseRange          = 110,    -- дальность фокуса / иконок / хотспотов под курсором
    AimTolerance      = 0.04,   -- допуск прицела по хотспотам (доля от дистанции)
    TapPulse          = 0.08,   -- длительность "обычного" +use при коротком нажатии
    PassthroughAttack = true,   -- ЛКМ/ПКМ стреляют, пока курсор не над поверхностью/хотспотом
    ShowPrompts       = true,
    HoldLabel         = "Удерживать - управление",
    PickDistance      = 300,    -- дальность луча от курсора до поверхности
    TipDelay          = 0.15,   -- задержка перед подсказкой хотспота
}
MDF_Interact.Config = MDF_Interact.Config or {}
for k, v in pairs( defaults ) do
    if MDF_Interact.Config[k] == nil then MDF_Interact.Config[k] = v end
end
local cfg = MDF_Interact.Config

local weak = { __mode = "k" }
MDF_Interact.Hotspots = MDF_Interact.Hotspots or setmetatable( {}, weak )
MDF_Interact.Usable   = MDF_Interact.Usable   or setmetatable( {}, weak )
MDF_Interact.Surfaces = MDF_Interact.Surfaces or {}
local hotspots, usable, surfaces = MDF_Interact.Hotspots, MDF_Interact.Usable, MDF_Interact.Surfaces

MDF_Interact.Dbg = MDF_Interact.Dbg or {}

local panel                 -- прозрачная панель: ловит мышь, показывает курсор
local active, engaged = false, false
local hovered, captured     -- поверхность под курсором / с зажатой кнопкой мыши
local hot, hotSince         -- хотспот под курсором мыши: { ent, hs, pos }
local down = {}             -- зажатые кнопки мыши (для capture)
local noFire = {}           -- кнопки мыши, нажатые на хотспоте: стрельба заблокирована до отпускания

local keyDownPrev = false
local needRelease = false   -- после аварийного выхода ждём отпускания клавиши
local pressStart            -- момент нажатия клавиши
local target                -- цель нажатия { ent, hs, hold, consume }
local entered = false       -- режим уже включён этим нажатием
local pendingEnter = false
local pulseUntil = 0        -- до какого времени подмешивать IN_USE

local function Call( obj, name, ... )
    local f = obj[name]
    if f then return f( obj, ... ) end
end

--------------------------------------------------------------------------
-- API хотспотов
--------------------------------------------------------------------------

function MDF_Interact.AddHotspot( ent, id, pos, opts )
    if not IsValid( ent ) then return end
    opts = opts or {}
    hotspots[ent] = hotspots[ent] or {}
    hotspots[ent][id] = {
        id = id, pos = pos,
        radius = opts.radius or 3,
        label = opts.label or "",
        tip = opts.tip,
        OnUse = opts.OnUse,
    }
end

function MDF_Interact.RemoveHotspot( ent, id )
    if hotspots[ent] then hotspots[ent][id] = nil end
end

function MDF_Interact.SetUsable( ent, enabled, opts )
    usable[ent] = enabled and ( opts or {} ) or nil
end

local function IsUsable( ent )
    return usable[ent] ~= nil or ent:GetNWBool( "MDF_Usable" )
end

-- Где камера игрока. EyePos() вне отрисовки отдаёт последний вид, а на карте с зеркальным полом
-- (func_reflective_glass) это отражённая камера под полом: луч курсора уходит мимо всех поверхностей.
local viewOrigin
hook.Add( "RenderScene", "MDF_Interact_View", function( origin ) viewOrigin = origin end )
local function ViewOrigin() return viewOrigin or LocalPlayer():EyePos() end

--------------------------------------------------------------------------
-- Поверхности
--------------------------------------------------------------------------

local function SurfaceOf( ent )
    for s in pairs( surfaces ) do
        if s.Entity == ent then return s end
    end
end

local function IsInteractable( ent )
    return hotspots[ent] ~= nil or IsUsable( ent ) or SurfaceOf( ent ) ~= nil
end

-- Ближайшая поверхность под лучом с учётом перекрытия миром.
-- only (необязательно) - проверять только её (drag / capture).
-- Возвращает surface, dist, a, b
local function PickSurface( ply, start, dir, only )
    local best, bd, ba, bb

    for s in pairs( only and { [only] = true } or surfaces ) do
        if IsValid( s.Entity ) then
            local d, a, b = s:Pick( ply, start, dir, cfg.PickDistance )
            if d and ( not bd or d < bd ) then best, bd, ba, bb = s, d, a, b end
        end
    end

    if not best then return end

    local tr = util.TraceLine( {
        start = start, endpos = start + dir * ( bd + 1 ),
        filter = { ply, best.Entity }
    } )
    if tr.Hit then return end -- что-то стоит перед поверхностью

    return best, bd, ba, bb
end

--------------------------------------------------------------------------
-- Вспомогательное
--------------------------------------------------------------------------

-- возвращает ok, причина отказа
local function CanListen( ply )
    if not IsValid( ply ) then return false, "нет игрока" end
    if not ply:Alive() then return false, "мёртв" end
    if ply:IsTyping() then return false, "печатает в чат" end
    if gui.IsGameUIVisible() then return false, "открыто игровое меню" end
    if IsValid( ply:GetVehicle() ) then return false, "в транспорте" end
    if vgui.CursorVisible() and not IsValid( panel ) then return false, "курсор уже виден (чужое меню)" end
    return true, "ok"
end

-- Хотспот, ближайший к лучу eye + dir. maxAlong - игнорировать всё, что дальше (например, глубже поверхности).
-- Возвращает { ent, hs, pos } или nil
local function ScanHotspots( ply, eye, dir, maxAlong )
    local range = cfg.UseRange
    local best, bestScore

    for ent, list in pairs( hotspots ) do
        if IsValid( ent ) and ent:GetPos():Distance( eye ) < range + ent:BoundingRadius() then
            for _, hs in pairs( list ) do
                local wp = ent:LocalToWorld( hs.pos )
                local to = wp - eye
                local along = to:Dot( dir )
                if along > 0 and along <= range and ( not maxAlong or along <= maxAlong + 2 ) then
                    local perp = ( to - dir * along ):Length()
                    local lim = hs.radius + along * cfg.AimTolerance
                    if perp <= lim then
                        local score = perp / lim
                        if not bestScore or score < bestScore then
                            local tr = util.TraceLine( { start = eye, endpos = wp, filter = ply } )
                            if not tr.Hit or tr.Entity == ent or tr.HitPos:DistToSqr( wp ) < 16 then
                                best, bestScore = { ent = ent, hs = hs, pos = wp }, score
                            end
                        end
                    end
                end
            end
        end
    end

    return best
end

-- Что сейчас "в фокусе" у прицела: хотспот (приоритет) или интерактивная энтити.
-- Возвращает { ent, hs?, pos? } или nil
local function GetFocus( ply )
    local eye = ply:EyePos()
    local f = ScanHotspots( ply, eye, ply:EyeAngles():Forward() )
    if f then return f end

    local tr = ply:GetEyeTrace()
    local ent = tr.Entity
    if IsValid( ent ) and IsInteractable( ent ) and eye:Distance( tr.HitPos ) <= cfg.UseRange then
        return { ent = ent }
    end
end

local function SetHovered( s )
    if hovered == s then return end

    if hovered then Call( hovered, "OnHover", false ) end
    hovered = s
    if s then Call( s, "OnHover", true ) end

    if IsValid( panel ) then panel:SetCursor( s and ( s.Cursor or "blank" ) or "arrow" ) end
end

local function SetHot( h )
    local old = hot and hot.hs
    hot = h
    if ( h and h.hs ) == old then return end

    hotSince = CurTime()
    if IsValid( panel ) then panel:SetCursor( h and "hand" or "arrow" ) end
end

function MDF_Interact.RegisterSurface( s )
    if not istable( s ) or not s.Pick then return end
    surfaces[s] = true
    if active then Call( s, "OnMode", true ) end
    return s
end

function MDF_Interact.UnregisterSurface( s )
    if not surfaces[s] then return end
    surfaces[s] = nil

    if hovered == s then SetHovered( nil ) end
    if captured == s then
        captured = nil
        table.Empty( down )
    end
end

--------------------------------------------------------------------------
-- Мышь (через панель)
--------------------------------------------------------------------------

local function MousePressed( code )
    if hot then
        noFire[code] = true -- стрельбу этой кнопкой гасим до отпускания
        if code == MOUSE_LEFT and IsValid( hot.ent ) and hot.hs.OnUse then
            hot.hs.OnUse( hot.ent, hot.hs )
        end
        return
    end

    local aim = gui.ScreenToVector( gui.MouseX(), gui.MouseY() )
    local s, _, a, b = PickSurface( LocalPlayer(), ViewOrigin(), aim )
    if not s then return end

    captured = s
    down[code] = true
    Call( s, "OnCursor", a, b, false )
    Call( s, "OnButton", code, true )
end

local function MouseReleased( code )
    noFire[code] = nil
    if not captured then return end
    local s = captured

    down[code] = nil
    Call( s, "OnButton", code, false )

    if next( down ) == nil then captured = nil end
end

local function MouseWheeled( delta )
    if hovered then Call( hovered, "OnWheel", delta ) end
end

local function CreatePanel()
    panel = vgui.Create( "DPanel" )
    panel:SetSize( ScrW(), ScrH() )
    panel:SetPos( 0, 0 )
    panel.Paint = function() end
    panel:SetCursor( "arrow" )
    panel:MakePopup()
    panel:SetKeyboardInputEnabled( false ) -- клавиатура остаётся игровой

    panel.OnMousePressed  = function( _, code ) MousePressed( code ) end
    panel.OnMouseReleased = function( _, code ) MouseReleased( code ) end
    panel.OnMouseWheeled  = function( _, delta ) MouseWheeled( delta ) end
end

--------------------------------------------------------------------------
-- Вход / выход из режима управления
--------------------------------------------------------------------------

local function Enter()
    if active then return end
    active = true

    CreatePanel()
    input.SetCursorPos( ScrW() / 2, ScrH() / 2 ) -- курсор стартует там, куда смотрел игрок

    for s in pairs( surfaces ) do Call( s, "OnMode", true ) end
    hook.Run( "MDF_InteractMode", true )
end

local function Exit()
    if not active then return end
    active, engaged = false, false
    captured, hot = nil, nil
    table.Empty( down )
    table.Empty( noFire )

    SetHovered( nil )
    if IsValid( panel ) then panel:Remove() end
    panel = nil

    for s in pairs( surfaces ) do Call( s, "OnMode", false ) end
    hook.Run( "MDF_InteractMode", false )
end

MDF_Interact.Enter, MDF_Interact.Exit = Enter, Exit
MDF_Interact.CanListen, MDF_Interact.GetFocus, MDF_Interact.SurfaceOf = CanListen, GetFocus, SurfaceOf
function MDF_Interact.IsActive()  return active end
function MDF_Interact.IsEngaged() return engaged end
function MDF_Interact.GetHot()    return hot, hotSince end

-- прогресс удержания E на объекте с поверхностью (0..1), для иконки
function MDF_Interact.GetHoldFraction()
    if target and target.hold and keyDownPrev and pressStart and not entered then
        return math.Clamp( ( CurTime() - pressStart ) / cfg.HoldTime, 0, 1 )
    end
    return 0
end

function MDF_Interact.DebugState()
    return {
        needRelease = needRelease, keyDown = keyDownPrev, pressStart = pressStart,
        target = target, active = active, engaged = engaged,
        hovered = hovered, captured = captured, hot = hot, panel = IsValid( panel ),
    }
end

--------------------------------------------------------------------------
-- Клавиша: нажатие / удержание / отпускание
--------------------------------------------------------------------------

local function Trigger( t )
    if t.hs then
        if t.hs.OnUse then t.hs.OnUse( t.ent, t.hs ) end
    else
        pulseUntil = CurTime() + cfg.TapPulse -- обычное E
    end
end

local function OnPress( ply )
    entered = false
    pressStart = CurTime()
    target = nil
    if active then return end

    local f = GetFocus( ply )
    if not f then return end -- ничего нашего: E работает как обычно

    if f.hs then
        -- хотспот - чистая кнопка: срабатывает сразу, удержание не поддерживается
        f.hold, f.consume = false, true
        target = f
        Trigger( f )
    elseif SurfaceOf( f.ent ) then
        -- объект с поверхностью: тап = обычное действие, удержание = режим
        f.hold, f.consume = true, true
        target = f
    end
end

local function OnRelease( ply )
    local t = target
    target = nil
    if not t or not t.hold or entered or active then return end

    if CurTime() - pressStart >= cfg.HoldTime then return end -- долго держали, режим не включился

    if t.hs then
        Trigger( t )
    else
        local f = GetFocus( ply )
        if f and f.ent == t.ent then Trigger( t ) end
    end
end

-- идемпотентно: вызывается и из Think, и из CreateMove
local function UpdateKey( ply )
    local can, why = CanListen( ply )
    MDF_Interact.Dbg.can, MDF_Interact.Dbg.why = can, why

    local raw = input.IsKeyDown( cfg.Key )
    if not raw then needRelease = false end

    if not can then
        if raw then needRelease = true end
        target, pressStart, entered = nil, nil, false
        keyDownPrev = false
        return false
    end

    local keyDown = raw and not needRelease

    if keyDown and not keyDownPrev then OnPress( ply ) end

    -- удержание на объекте с поверхностью -> просим войти в режим (сам вход делает Think)
    if keyDown and target and target.hold and not entered and not active
        and CurTime() - pressStart >= cfg.HoldTime then
        local f = GetFocus( ply )
        if f and SurfaceOf( f.ent ) then
            pendingEnter, entered = true, true
        end
    end

    if not keyDown and keyDownPrev then OnRelease( ply ) end

    keyDownPrev = keyDown
    return keyDown
end

--------------------------------------------------------------------------
-- Основной цикл
--------------------------------------------------------------------------

hook.Add( "Think", "MDF_Interact", function()
    local ply = LocalPlayer()
    local keyDown = UpdateKey( ply )

    if not MDF_Interact.Dbg.can then
        if active then Exit() end
        return
    end

    if pendingEnter then
        pendingEnter = false
        Enter()
    end

    if not active then return end

    -- луч из позиции курсора; при зажатой кнопке следим только за "захваченной" поверхностью
    local aim = gui.ScreenToVector( gui.MouseX(), gui.MouseY() )
    local s, dist, a, b = PickSurface( ply, ViewOrigin(), aim, captured )

    -- хотспот под курсором (пока тянем за поверхность - не трогаем); глубже поверхности не ищем
    local h
    if not captured then
        h = ScanHotspots( ply, ViewOrigin(), aim, s and dist )
    end

    if h then SetHovered( nil ) end -- на хотспоте курсор поверхности не рисуем
    SetHot( h )

    if h then
        engaged = true -- режим не гасим и ходьбу блокируем, пока курсор на кнопке
    elseif s then
        SetHovered( s )
        Call( s, "OnCursor", a, b, true )
        engaged = true
    elseif captured then
        engaged = true -- тянем за пределы поверхности: курсор остаётся на последней позиции
    else
        SetHovered( nil )
        engaged = false
        if not keyDown then Exit() end -- ушли и E не держат -> конец
    end
end )

--------------------------------------------------------------------------
-- Блокировка / подмена управления
--------------------------------------------------------------------------

hook.Add( "CreateMove", "MDF_Interact", function( cmd )
    local ply = LocalPlayer()
    if not IsValid( ply ) then return end

    UpdateKey( ply ) -- чтобы подавить IN_USE уже в первом cmd после нажатия

    if engaged then
        -- курсор над поверхностью/хотспотом: никакой ходьбы и стрельбы
        cmd:ClearMovement()
        cmd:ClearButtons()
        cmd:SetImpulse( 0 )
        cmd:SetMouseWheel( 0 )
        return
    end

    if active then
        cmd:RemoveKey( IN_USE )

        -- страховка: метка осталась, а кнопка уже отпущена (например, отпустили вне панели)
        for code in pairs( noFire ) do
            if not input.IsMouseDown( code ) then noFire[code] = nil end
        end

        if cfg.PassthroughAttack then
            if input.IsMouseDown( MOUSE_LEFT )  and not noFire[MOUSE_LEFT]  then cmd:AddKey( IN_ATTACK )  end
            if input.IsMouseDown( MOUSE_RIGHT ) and not noFire[MOUSE_RIGHT] then cmd:AddKey( IN_ATTACK2 ) end
        end
        return
    end

    -- E отдана нам (объект с поверхностью / хотспот) - стандартное +use только через "тап"
    if target and target.consume then cmd:RemoveKey( IN_USE ) end

    if pulseUntil > CurTime() then cmd:AddKey( IN_USE ) end
end )

hook.Add( "PlayerBindPress", "MDF_Interact", function( ply, bind )
    if not engaged then return end
    -- смена оружия
    if string.find( bind, "^slot" ) or bind == "invnext" or bind == "invprev" or bind == "lastinv" then
        return true
    end
end )

-- энтити удалена -> забываем её хотспоты, usable-метку и текущую цель нажатия
-- (поверхности чистит их владелец через UnregisterSurface)
hook.Add( "EntityRemoved", "MDF_Interact", function( ent )
    hotspots[ent] = nil
    usable[ent] = nil
    if target and target.ent == ent then target = nil end
    if hot and hot.ent == ent then hot = nil end
end )

hook.Add( "OnScreenSizeChanged", "MDF_Interact", function()
    if IsValid( panel ) then panel:SetSize( ScrW(), ScrH() ) end
end )

print( "[MDF] mdf_interact.lua загружен" )
