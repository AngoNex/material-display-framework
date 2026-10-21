-- mdf_worldclick.lua  (CLIENT)
-- СИСТЕМА 2 (экраны): мост между экранами display.lua и системой взаимодействия.
--
-- Зависимости, порядок подключения:
--   mdf_interact.lua -> mdf_interact_ui.lua -> display.lua -> mdf_worldclick.lua -> mdf_debug.lua
--   (display.lua не знает про ввод: курсором и клавишами занимается MDF_Interact)
--
-- Что делает:
--   * Mapper'ы (плоскость / меш по UV): луч -> dist, u, v
--   * screen:SetMapper( mapper, ent ) регистрирует экран как "поверхность" в MDF_Interact
--     (удержание E на ent включает режим управления, мышь/колёсико идут в события экрана)
--   * screen:AddHotspot( id, localPos, opts ) - хотспот на энтити экрана (делегирует в MDF_Interact)
--   * чистка при Remove() экрана и при удалении энтити

if SERVER then AddCSLuaFile() return end

MDF_Screens = MDF_Screens or {}      -- реестр экранов, у которых есть Mapper
local meta = MDF_ScreenMeta

--------------------------------------------------------------------------
-- Mapper: function( rayStart, rayDir, maxDist ) -> dist, u, v  | nil
-- rayDir нормализован, dist - расстояние вдоль луча в юнитах
--------------------------------------------------------------------------

-- 1) Плоский прямоугольник, прикреплённый к энтити.
-- origin/ang - локальные относительно ent. Левый верхний угол экрана,
-- ang:Forward() = вправо по экрану, ang:Right() = вниз по экрану.
function MDF_PlaneMapper( ent, origin, ang, width, height )
    return function( start, dir, maxDist )
        if not IsValid( ent ) then return end

        local wpos = ent:LocalToWorld( origin )
        local wang = ent:LocalToWorldAngles( ang )

        local hit = util.IntersectRayWithPlane( start, dir, wpos, wang:Up() )
        if not hit then return end

        local dist = ( hit - start ):Dot( dir )
        if dist < 0 or dist > maxDist then return end

        local rel = hit - wpos
        local u = rel:Dot( wang:Forward() ) / width
        local v = rel:Dot( wang:Right() ) / height
        if u < 0 or u > 1 or v < 0 or v > 1 then return end

        return dist, u, v
    end
end

-- 2) Произвольный меш: берём треугольники нужного материала и
-- интерполируем UV по барицентрическим координатам.
local triCache = {}

local function GetTriangles( model, matPath )
    local key = model .. "|" .. matPath
    if triCache[key] then return triCache[key] end

    local tris = {}
    for _, m in ipairs( util.GetModelMeshes( model ) or {} ) do
        if string.lower( m.material ) == matPath then
            local t = m.triangles
            for i = 1, #t - 2, 3 do
                local a, b, c = t[i], t[i + 1], t[i + 2]
                tris[#tris + 1] = {
                    a.pos, b.pos, c.pos,
                    a.u, a.v, b.u, b.v, c.u, c.v
                }
            end
        end
    end

    triCache[key] = tris
    return tris
end

MDF_GetTriangles = GetTriangles

-- Поправка меша относительно энтити. Глобальная, чтобы её можно было крутить
-- в дебаге; когда найдём правильные значения - зашьём константами.
--   bone >= 0 : вершины считаются как boneMatrix * pos
--   иначе     : pos поворачивается на ang, сдвигается на pos, затем ent:LocalToWorld
MDF_MeshFix = MDF_MeshFix or { ang = Angle(), pos = Vector(), bone = -1 }

function MDF_MeshToWorld( ent, p, fix )
    fix = fix or MDF_MeshFix
    if fix.bone and fix.bone >= 0 then
        local bm = ent:GetBoneMatrix( fix.bone )
        if bm then return bm * p end
    end
    local q = Vector( p.x, p.y, p.z )
    q:Rotate( fix.ang + Angle( 0, 0, 0 ) )
    return ent:LocalToWorld( q + fix.pos )
end

-- subIndex - 0-based индекс материала модели (как в SetSubMaterial).
-- flipV    - если картинка окажется перевёрнутой по вертикали.
-- fix      - своя поправка (по умолчанию глобальная MDF_MeshFix).
function MDF_MeshMapper( ent, subIndex, flipV, fix )
    local mats = ent:GetMaterials()
    local matPath = string.lower( mats[subIndex + 1] or "" )
    local tris = GetTriangles( ent:GetModel(), matPath )

    return function( start, dir, maxDist )
        if not IsValid( ent ) or #tris == 0 then return end

        local bestT, bestU, bestV = maxDist

        for i = 1, #tris do
            local tr = tris[i]
            -- треугольники небольшие, считаем в мировом пространстве
            local p0 = MDF_MeshToWorld( ent, tr[1], fix )
            local p1 = MDF_MeshToWorld( ent, tr[2], fix )
            local p2 = MDF_MeshToWorld( ent, tr[3], fix )

            -- Möller–Trumbore (dir нормализован -> t = дистанция)
            local e1, e2 = p1 - p0, p2 - p0
            local pv = dir:Cross( e2 )
            local det = e1:Dot( pv )
            if det > -1e-8 and det < 1e-8 then continue end

            local inv = 1 / det
            local tv = start - p0
            local bu = tv:Dot( pv ) * inv
            if bu < 0 or bu > 1 then continue end

            local qv = tv:Cross( e1 )
            local bv = dir:Dot( qv ) * inv
            if bv < 0 or bu + bv > 1 then continue end

            local t = e2:Dot( qv ) * inv
            if t > 0 and t < bestT then
                bestT = t
                local bw = 1 - bu - bv
                bestU = tr[4] * bw + tr[6] * bu + tr[8] * bv
                bestV = tr[5] * bw + tr[7] * bu + tr[9] * bv
            end
        end

        if not bestU then return end
        if flipV then bestV = 1 - bestV end
        return bestT, bestU, bestV
    end
end

--------------------------------------------------------------------------
-- UV <-> курсор экрана
--------------------------------------------------------------------------

-- UV (0..1 по render target) -> координаты, которые получают события
-- (относительно ScreenStartPos, как и при рисовании в Draw)
function meta:UVToCursor( u, v )
    local x = u * self.ScreenResolution.x - self.ScreenStartPos.x
    local y = v * self.ScreenResolution.y - self.ScreenStartPos.y
    return x, y
end

-- Подгоняет область рисования под реальные UV экрана на модели:
-- ScreenStartPos / ScreenRealResolution считаются по границам UV треугольников.
-- Вызывать после SetMapper, subIndex - как в MDF_MeshMapper.
function meta:FitToUV( subIndex )
    local ent = self.Entity
    if not IsValid( ent ) then return end

    local mats = ent:GetMaterials()
    local tris = GetTriangles( ent:GetModel(), string.lower( mats[( subIndex or 0 ) + 1] or "" ) )
    if #tris == 0 then return end

    local minu, minv, maxu, maxv = math.huge, math.huge, -math.huge, -math.huge
    for _, t in ipairs( tris ) do
        for k = 0, 2 do
            local u, v = t[4 + k * 2], t[5 + k * 2]
            minu = math.min( minu, u ) maxu = math.max( maxu, u )
            minv = math.min( minv, v ) maxv = math.max( maxv, v )
        end
    end

    local W, H = self.ScreenResolution.x, self.ScreenResolution.y
    self:SetScreenPos( math.floor( minu * W ), math.floor( minv * H ) )
    self:SetScreenRealResolution( math.floor( ( maxu - minu ) * W ), math.floor( ( maxv - minv ) * H ) )
end

local function Fire( list, pos )
    if not istable( list ) then return end
    for _, f in ipairs( list ) do f( pos ) end
end

MDF_Fire = Fire

function MDF_UpdateCursor( screen, u, v )
    local x, y = screen:UVToCursor( u, v )
    screen:SetCursorPos( Vector( x, y ) ) -- клампится в ScreenRealResolution
end

--------------------------------------------------------------------------
-- Адаптер: экран -> поверхность MDF_Interact
--------------------------------------------------------------------------

local function MakeSurface( screen )
    return {
        Entity    = screen.Entity,
        Cursor    = "cross",                 -- над экраном системный курсор прячем, рисуется свой
        DebugName = screen.MaterialName,

        -- луч -> dist, u, v (только в пределах области рисования)
        Pick = function( _, ply, start, dir, maxDist )
            screen.DebugHit, screen.DebugUV = nil, nil
            if not screen.Touch or not screen.Mapper then return end

            local d, u, v = screen.Mapper( start, dir, maxDist )
            if not d then return end

            local x, y = screen:UVToCursor( u, v )
            local r = screen.ScreenRealResolution
            if x < 0 or y < 0 or x > r.x or y > r.y then return end

            screen.DebugHit = start + dir * d
            screen.DebugUV  = { u, v, d }
            return d, u, v
        end,

        OnMode = function( _, active )
            screen:SetTouchable( active )
        end,

        OnHover = function( _, hovering )
            screen:SetDrawCursor( hovering )
            if hovering then
                if screen.OnCursorEnter then screen:OnCursorEnter() end
            else
                if screen.OnCursorLeave then screen:OnCursorLeave() end
            end
        end,

        -- moved = true: обычное движение (шлём MDF_MOUSE_MOVE); false: просто синхронизация при нажатии
        OnCursor = function( _, u, v, moved )
            MDF_UpdateCursor( screen, u, v )
            if moved then Fire( screen.Cursor.Events[MDF_MOUSE_MOVE], screen.Cursor.Pos ) end
        end,

        OnButton = function( _, code, pressed )
            if pressed then
                Fire( screen.ButtonDown[code], screen.Cursor.Pos )
                Fire( screen.Cursor.Events[code], screen.Cursor.Pos )
            else
                Fire( screen.ButtonRealize[code], screen.Cursor.Pos )
            end
        end,

        OnWheel = function( _, delta )
            local ev = delta > 0 and MOUSE_WHEEL_UP or MOUSE_WHEEL_DOWN
            Fire( screen.ButtonDown[ev], screen.Cursor.Pos )
            Fire( screen.Cursor.Events[ev], screen.Cursor.Pos )
        end,
    }
end

--------------------------------------------------------------------------
-- Методы экрана
--------------------------------------------------------------------------

-- mapper = nil снимает регистрацию
function meta:SetMapper( mapper, ent )
    if self.Surface and MDF_Interact then
        MDF_Interact.UnregisterSurface( self.Surface )
        self.Surface = nil
    end

    self.Mapper = mapper
    self.Entity = ent
    self.WorldClick = mapper ~= nil
    MDF_Screens[self] = mapper and true or nil

    if mapper then
        if not MDF_Interact then
            ErrorNoHalt( "[MDF] mdf_worldclick.lua: сначала подключи mdf_interact.lua\n" )
            return
        end
        self.Surface = MakeSurface( self )
        MDF_Interact.RegisterSurface( self.Surface )
    end
end

-- хотспот на энтити экрана: screen:AddHotspot( id, localPos, { radius, label, tip, OnUse } )
function meta:AddHotspot( id, pos, opts )
    if MDF_Interact then return MDF_Interact.AddHotspot( self.Entity, id, pos, opts ) end
end

function meta:RemoveHotspot( id )
    if MDF_Interact then return MDF_Interact.RemoveHotspot( self.Entity, id ) end
end

local baseRemove = meta.Remove
function meta:Remove()
    if self.Removed then return end
    self.Removed = true

    MDF_Screens[self] = nil
    self.Touch = false
    self.DebugHit, self.DebugUV = nil, nil
    if self.SetDrawCursor then self:SetDrawCursor( false ) end

    if self.Surface and MDF_Interact then
        MDF_Interact.UnregisterSurface( self.Surface )
        self.Surface = nil
    end
    return baseRemove( self )
end

hook.Add( "EntityRemoved", "MDF_ScreenCleanup", function( ent, fullUpdate )
    if fullUpdate then return end

    local dead
    for screen in pairs( MDF_Screens ) do
        if screen.Entity == ent then
            dead = dead or {}
            dead[#dead + 1] = screen
        end
    end

    if dead then
        for _, screen in ipairs( dead ) do screen:Remove() end
    end
end )