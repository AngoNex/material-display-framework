-- mdf_interact_ui.lua  (CLIENT, подключать после mdf_interact.lua)
-- СИСТЕМА 1, интерфейс: E-иконки, точки хотспотов, подсказки при наведении мышью, диагностика, инструменты.
-- Логики взаимодействия здесь нет - только отрисовка поверх публичного API MDF_Interact.

if SERVER then AddCSLuaFile() return end

local I = MDF_Interact
if not I then
    ErrorNoHalt( "[MDF] mdf_interact_ui.lua: сначала подключи mdf_interact.lua\n" )
    return
end

local cfg = I.Config
local hotspots, usable = I.Hotspots, I.Usable

--------------------------------------------------------------------------
-- E-иконки
--------------------------------------------------------------------------

local function DrawArc( x, y, r1, r2, frac, col )
    if frac <= 0 then return end
    draw.NoTexture()
    surface.SetDrawColor( col )
    local segs = math.max( 2, math.floor( 48 * frac ) )
    for i = 0, segs - 1 do
        local a1 = math.rad( -90 + 360 * frac * ( i / segs ) )
        local a2 = math.rad( -90 + 360 * frac * ( ( i + 1 ) / segs ) )
        surface.DrawPoly( { -- по часовой стрелке
            { x = x + math.cos( a1 ) * r2, y = y + math.sin( a1 ) * r2 },
            { x = x + math.cos( a2 ) * r2, y = y + math.sin( a2 ) * r2 },
            { x = x + math.cos( a2 ) * r1, y = y + math.sin( a2 ) * r1 },
            { x = x + math.cos( a1 ) * r1, y = y + math.sin( a1 ) * r1 },
        } )
    end
end

local function DrawKeyIcon( x, y, frac, line1, line2 )
    draw.RoundedBox( 6, x - 14, y - 14, 28, 28, Color( 15, 15, 15, 215 ) )
    surface.SetDrawColor( 255, 255, 255, 230 )
    surface.DrawOutlinedRect( x - 14, y - 14, 28, 28 )
    draw.SimpleText( string.upper( input.GetKeyName( cfg.Key ) or "E" ), "DermaDefaultBold",
        x, y, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER )

    DrawArc( x, y, 18, 22, frac, Color( 255, 255, 255, 240 ) )

    local ty = y + 26
    if line1 and line1 ~= "" then
        draw.SimpleTextOutlined( line1, "DermaDefaultBold", x, ty, color_white, TEXT_ALIGN_CENTER,
            TEXT_ALIGN_TOP, 1, color_black )
        ty = ty + 14
    end
    if line2 and line2 ~= "" then
        draw.SimpleTextOutlined( line2, "DermaDefault", x, ty, Color( 200, 200, 200 ), TEXT_ALIGN_CENTER,
            TEXT_ALIGN_TOP, 1, color_black )
    end
end

local function PromptPos( ent )
    local u = usable[ent]
    if u and u.offset then return ent:LocalToWorld( u.offset ) end
    local oc = ent:OBBCenter()
    return ent:LocalToWorld( Vector( oc.x, oc.y, ent:OBBMaxs().z + 6 ) )
end

hook.Add( "HUDPaint", "MDF_InteractPrompt", function()
    if not cfg.ShowPrompts or I.IsActive() then return end

    local ply = LocalPlayer()
    if not I.CanListen( ply ) then return end

    local eye = EyePos()
    local focus = I.GetFocus( ply )
    I.Dbg.focus = focus

    -- точки хотспотов поблизости
    for ent, list in pairs( hotspots ) do
        if IsValid( ent ) and ent:GetPos():Distance( eye ) < cfg.UseRange * 1.5 + ent:BoundingRadius() then
            for _, hs in pairs( list ) do
                if not ( focus and focus.hs == hs ) then
                    local sp = ent:LocalToWorld( hs.pos ):ToScreen()
                    if sp.visible then
                        draw.RoundedBox( 3, sp.x - 3, sp.y - 3, 6, 6, Color( 255, 255, 255, 150 ) )
                    end
                end
            end
        end
    end

    if not focus then return end

    if focus.hs then
        local sp = focus.pos:ToScreen()
        if sp.visible then
            DrawKeyIcon( sp.x, sp.y, 0, focus.hs.label, focus.hs.tip )
        end
    else
        local sp = PromptPos( focus.ent ):ToScreen()
        if sp.visible then
            local u = usable[focus.ent]
            local label = ( u and u.label ) or focus.ent:GetNWString( "MDF_UseLabel" )
            local surf = I.SurfaceOf( focus.ent )
            DrawKeyIcon( sp.x, sp.y, I.GetHoldFraction(), label, surf and ( surf.HoldLabel or cfg.HoldLabel ) or nil )
        end
    end
end )

--------------------------------------------------------------------------
-- Подсказка хотспота при наведении мышью (режим управления)
--------------------------------------------------------------------------

hook.Add( "HUDPaint", "MDF_InteractTip", function()
    if not I.IsActive() then return end

    local hot, since = I.GetHot()
    if not hot or not IsValid( hot.ent ) then return end
    local hs = hot.hs

    -- кольцо на самой точке
    local sp = hot.pos:ToScreen()
    if sp.visible then
        surface.DrawCircle( sp.x, sp.y, 8, 255, 255, 255, 220 )
    end

    if CurTime() - since < cfg.TipDelay then return end
    local l1 = hs.label ~= "" and hs.label or nil
    local l2 = hs.tip
    if not l1 and not l2 then return end

    surface.SetFont( "DermaDefaultBold" )
    local w1 = l1 and surface.GetTextSize( l1 ) or 0
    surface.SetFont( "DermaDefault" )
    local w2 = l2 and surface.GetTextSize( l2 ) or 0

    local pad = 6
    local bw = math.max( w1, w2 ) + pad * 2
    local bh = pad * 2 + ( l1 and 14 or 0 ) + ( l2 and 14 or 0 )

    local mx, my = input.GetCursorPos()
    local bx = math.Clamp( mx + 16, 0, ScrW() - bw )
    local by = my + 22
    if by + bh > ScrH() then by = my - bh - 8 end

    draw.RoundedBox( 4, bx, by, bw, bh, Color( 20, 20, 20, 235 ) )
    surface.SetDrawColor( 255, 255, 255, 120 )
    surface.DrawOutlinedRect( bx, by, bw, bh )

    local ty = by + pad
    if l1 then draw.SimpleText( l1, "DermaDefaultBold", bx + pad, ty, color_white ) ty = ty + 14 end
    if l2 then draw.SimpleText( l2, "DermaDefault", bx + pad, ty, Color( 200, 200, 200 ) ) end
end )

--------------------------------------------------------------------------
-- Инструменты и диагностика
--------------------------------------------------------------------------

concommand.Add( "mdf_interact_force", function() I.Enter() end )
concommand.Add( "mdf_interact_exit",  function() I.Exit() end )

-- Наведись на кнопку на модели -> получи готовую строку с локальной позицией
concommand.Add( "mdf_hotspot_pick", function( _, _, args )
    local tr = LocalPlayer():GetEyeTrace()
    local ent = tr.Entity
    if not IsValid( ent ) then print( "[MDF] прицел не на энтити" ) return end

    local lp = ent:WorldToLocal( tr.HitPos )
    local line = string.format(
        'MDF_Interact.AddHotspot( ent, "%s", Vector( %.2f, %.2f, %.2f ), { radius = 3, label = "", tip = "", OnUse = function( ent, hs ) end } )',
        args[1] or "btn", lp.x, lp.y, lp.z )
    print( "[MDF] " .. ent:GetModel() )
    print( line )
    SetClipboardText( line )
end )

print( "[MDF] mdf_interact_ui.lua загружен" )
