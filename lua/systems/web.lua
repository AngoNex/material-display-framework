-- mdf_web.lua (CLIENT) - подключать после display.lua и worldclick.lua
-- MDF_AutoScreen( ent, subIndex, name, longSide ) -> screen
--   Считает физические пропорции экрана по мешу (3D-размер UV-области материала)
--   и создаёт render target так, чтобы пиксели на модели были квадратными
--   (картинка и HTML не растягиваются).
-- Команда: mdf_web <subIndex> <url> [longSide]

if SERVER then AddCSLuaFile() return end

function MDF_AutoScreen( ent, subIndex, name, longSide )
    longSide = longSide or 1024

    local mats = ent:GetMaterials()
    local tris = MDF_GetTriangles( ent:GetModel(), string.lower( mats[subIndex + 1] or "" ) )
    if #tris == 0 then return end

    local minu, minv, maxu, maxv = math.huge, math.huge, -math.huge, -math.huge
    local sumU, sumV, sumW = 0, 0, 0

    for _, t in ipairs( tris ) do
        local p0, p1, p2 = t[1], t[2], t[3]
        local u0, v0, u1, v1, u2, v2 = t[4], t[5], t[6], t[7], t[8], t[9]

        minu = math.min( minu, u0, u1, u2 ) maxu = math.max( maxu, u0, u1, u2 )
        minv = math.min( minv, v0, v1, v2 ) maxv = math.max( maxv, v0, v1, v2 )

        -- аффинное отображение UV -> 3D: dP/du и dP/dv
        local e1, e2 = p1 - p0, p2 - p0
        local du1, dv1, du2, dv2 = u1 - u0, v1 - v0, u2 - u0, v2 - v0
        local det = du1 * dv2 - du2 * dv1
        if math.abs( det ) > 1e-10 then
            local dPu = ( e1 * dv2 - e2 * dv1 ) / det
            local dPv = ( e2 * du1 - e1 * du2 ) / det
            local w = math.abs( det ) -- вес = площадь в UV
            sumU = sumU + dPu:Length() * w
            sumV = sumV + dPv:Length() * w
            sumW = sumW + w
        end
    end

    if sumW == 0 then return end
    local scale = ent:GetModelScale() or 1
    local lenU, lenV = sumU / sumW * scale, sumV / sumW * scale  -- юнитов на единицу UV

    local physW = ( maxu - minu ) * lenU
    local physH = ( maxv - minv ) * lenV
    local aspect = physW / physH

    -- размер области рисования в пикселях (длинная сторона = longSide)
    local rw, rh
    if aspect >= 1 then rw, rh = longSide, longSide / aspect
    else rw, rh = longSide * aspect, longSide end

    -- размер RT: область занимает только часть текстуры (по UV)
    local W = math.ceil( rw / ( maxu - minu ) )
    local H = math.ceil( rh / ( maxv - minv ) )
    local k = math.min( 1, 4096 / math.max( W, H ) )
    W, H = math.max( 16, math.floor( W * k ) ), math.max( 16, math.floor( H * k ) )

    -- размер в имени: GetRenderTarget с тем же именем вернул бы RT старого размера
    local screen = MaterialScreen( string.format( "%s_%dx%d", name, W, H ), W, H )
    screen:SetMapper( MDF_MeshMapper( ent, subIndex ), ent )
    screen:FitToUV( subIndex )

    print( string.format( "[MDF] экран %.1f x %.1f units (aspect %.3f) -> RT %dx%d, область %dx%d",
        physW, physH, aspect, W, H, screen.ScreenRealResolution.x, screen.ScreenRealResolution.y ) )

    return screen
end

concommand.Add( "mdf_web", function( _, _, args )
    local ent = LocalPlayer():GetEyeTrace().Entity
    if not IsValid( ent ) then print( "[MDF] прицел не на энтити" ) return end

    for i, m in ipairs( ent:GetMaterials() ) do print( "[MDF]", i - 1, m ) end

    local sub = tonumber( args[1] ) or 0
    local url = args[2] or "https://www.google.com"

    local screen = MDF_AutoScreen( ent, sub, "web_" .. ent:EntIndex() .. "_" .. sub, tonumber( args[3] ) )
    if not screen then print( "[MDF] нет треугольников у материала " .. sub ) return end

    screen:CreateHTML( url, true )
    ent:SetSubMaterial( sub, "!" .. screen.MaterialName )

    local id = "MDF_WebRender_" .. screen.MaterialName
    hook.Add( "PreRender", id, function()
        if screen.Removed then hook.Remove( "PreRender", id ) return end
        screen:RenderUpdate()
    end )
end )
