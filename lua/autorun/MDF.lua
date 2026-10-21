if SERVER then
    AddCSLuaFile("systems/display.lua")
    AddCSLuaFile("systems/worldclick.lua")
    AddCSLuaFile("systems/interact.lua")
    AddCSLuaFile("systems/interact_ui.lua")
    AddCSLuaFile("systems/web.lua")
else
    include("systems/display.lua")
    include("systems/worldclick.lua")
    include("systems/interact.lua")
    include("systems/interact_ui.lua")
    include("systems/web.lua")
end