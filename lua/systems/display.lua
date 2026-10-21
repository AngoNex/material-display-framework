MDF_MOUSE_MOVE = 99
MDF_MOUSE_CAPTURE = -99

local mdf_screen = {}
mdf_screen.__index = mdf_screen
MDF_ScreenMeta = mdf_screen

--------------------------------------------------------------------------
-- JS-мост для HTML-панели (инжектится в страницу при каждой загрузке документа)
-- Lua -> JS: __gmod_simulateMouse / __gmod_simulateKey / __gmod_typeText
-- JS -> Lua: mdf.send( name, ... )  ->  screen:OnHTMLEvent( name, ... )
--------------------------------------------------------------------------
local HTML_BRIDGE_JS = [==[
(function () {
    if (window.__gmod_simulateMouse) return;

    let hovered = null;      // .hover-zone / элемент под курсором (для класса gmod-hover)
    let lastTarget = null;   // для mouseover/mouseout
    let downTarget = null;
    let buttons = 0;         // битовая маска зажатых кнопок (1 = ЛКМ, 2 = ПКМ, 4 = СКМ)
    let lastClick = { t: 0, x: 0, y: 0, n: 0 };
    const MASK = [1, 4, 2];  // button 0/1/2 -> buttons

    function mk(type, x, y, button, extra) {
        return new MouseEvent(type, Object.assign({
            clientX: x, clientY: y, button: button, buttons: buttons,
            bubbles: true, cancelable: true, view: window
        }, extra || {}));
    }

    function setHover(el) {
        if (hovered === el) return;
        if (hovered) hovered.classList.remove('gmod-hover');
        hovered = el;
        if (hovered) hovered.classList.add('gmod-hover');
    }

    function setTarget(t, x, y) {
        if (lastTarget === t) return;
        if (lastTarget) lastTarget.dispatchEvent(mk('mouseout', x, y, 0, { relatedTarget: t }));
        if (t) t.dispatchEvent(mk('mouseover', x, y, 0, { relatedTarget: lastTarget }));
        lastTarget = t;
    }

    function scrollable(el) {
        const s = getComputedStyle(el);
        const oy = s.overflowY, ox = s.overflowX;
        return ((oy === 'auto' || oy === 'scroll') && el.scrollHeight > el.clientHeight) ||
               ((ox === 'auto' || ox === 'scroll') && el.scrollWidth > el.clientWidth);
    }

    // type: move | down | up | wheel | leave
    // для wheel параметр button = deltaY (положительный = вниз)
    window.__gmod_simulateMouse = function (x, y, type, button) {
        button = button || 0;

        if (type === 'leave') {
            setTarget(null, x, y);
            setHover(null);
            buttons = 0;
            downTarget = null;
            return;
        }

        const target = document.elementFromPoint(x, y);
        if (!target) { setTarget(null, x, y); setHover(null); return; }
        const hoverTarget = target.closest('.hover-zone') || target;

        if (type === 'move') {
            setHover(hoverTarget);
            setTarget(target, x, y);
            target.dispatchEvent(mk('mousemove', x, y, 0));

        } else if (type === 'down') {
            buttons |= MASK[button] || 0;
            downTarget = target;
            if (document.activeElement && document.activeElement !== target &&
                !target.contains(document.activeElement)) {
                document.activeElement.blur();
            }
            target.dispatchEvent(mk('mousedown', x, y, button));
            if (target.focus) target.focus();

        } else if (type === 'up') {
            buttons &= ~(MASK[button] || 0);
            target.dispatchEvent(mk('mouseup', x, y, button));

            // click только если отпустили там же, где нажали
            if (downTarget && (downTarget === target || downTarget.contains(target) || target.contains(downTarget))) {
                if (button === 0) {
                    const now = performance.now();
                    const near = Math.abs(x - lastClick.x) < 6 && Math.abs(y - lastClick.y) < 6;
                    lastClick.n = (now - lastClick.t < 350 && near) ? lastClick.n + 1 : 1;
                    lastClick.t = now; lastClick.x = x; lastClick.y = y;

                    target.dispatchEvent(mk('click', x, y, 0, { detail: lastClick.n }));
                    if (lastClick.n === 2) target.dispatchEvent(mk('dblclick', x, y, 0, { detail: 2 }));
                } else if (button === 2) {
                    target.dispatchEvent(mk('contextmenu', x, y, 2));
                } else {
                    target.dispatchEvent(mk('auxclick', x, y, button));
                }
            }
            downTarget = null;

        } else if (type === 'wheel') {
            const dy = button;
            const ev = new WheelEvent('wheel', {
                clientX: x, clientY: y, deltaY: dy, deltaMode: 0,
                bubbles: true, cancelable: true, view: window
            });
            target.dispatchEvent(ev);

            if (!ev.defaultPrevented) { // ручной скролл ближайшего прокручиваемого предка
                let el = target;
                while (el && el !== document.body && el !== document.documentElement) {
                    if (scrollable(el)) { el.scrollTop += dy; return; }
                    el = el.parentElement;
                }
                window.scrollBy(0, dy);
            }
        }
    };

    // Клавиатура: type = down | up. key - как в KeyboardEvent.key ("Enter", "Backspace", "a"...)
    window.__gmod_simulateKey = function (key, type, code) {
        const t = document.activeElement || document.body;
        const ev = new KeyboardEvent(type === 'up' ? 'keyup' : 'keydown',
            { key: key, code: code || key, bubbles: true, cancelable: true });
        t.dispatchEvent(ev);
        if (type === 'up' || ev.defaultPrevented) return;

        const isField = t.tagName === 'INPUT' || t.tagName === 'TEXTAREA';
        if (isField && key === 'Backspace') {
            const s = t.selectionStart, e = t.selectionEnd;
            if (s !== e) t.setRangeText('', s, e, 'end');
            else if (s > 0) t.setRangeText('', s - 1, s, 'end');
            t.dispatchEvent(new Event('input', { bubbles: true }));
        } else if (key === 'Enter') {
            t.dispatchEvent(new KeyboardEvent('keypress', { key: key, bubbles: true }));
            if (t.tagName === 'INPUT' && t.form) t.form.requestSubmit && t.form.requestSubmit();
        }
    };

    // Ввод текста в активное поле
    window.__gmod_typeText = function (text) {
        const t = document.activeElement;
        if (!t) return;
        if (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA') {
            t.setRangeText(text, t.selectionStart, t.selectionEnd, 'end');
            t.dispatchEvent(new Event('input', { bubbles: true }));
        } else if (t.isContentEditable) {
            document.execCommand('insertText', false, text);
        }
    };
})();
]==]

local MOUSE_TO_JS = { [MOUSE_LEFT] = 0, [MOUSE_MIDDLE] = 1, [MOUSE_RIGHT] = 2 }

function MaterialScreen( name, w, h )
    local material_name = "MDF_Screen_" .. name
    local rt = GetRenderTarget( material_name, w, h )
    local mt = Matrix()
    mt:SetTranslation( Vector( 0, 0, 0 ) )
    mt:SetScale( Vector( 1, 1, 1 ) )

    return setmetatable( {
        ScreenResolution = Vector( w, h ),
        MaterialName = material_name,
        RenderTarget = rt,
        ScreenMaterial = CreateMaterial( material_name, "VertexLitGeneric", {
            ["$basetexture"] = rt:GetName(),
            ["$receiveflashlight"] = 0,
            ["$model"] = 1,
            ["$selfillum"] = 1
        } ),
        ScreenMatrix = mt,
        ScreenStartPos = Vector( 0, 0 ),
        ScreenEndPos = Vector( w, h ),
        ScreenRealResolution = Vector( w, h ),
        Touch = false,
        ButtonDown = {},
        ButtonRealize = {},
        Cursor = {
            Draw = false,
            Pos = Vector(),
            Events = {
                [MOUSE_LEFT] = {},
                [MOUSE_MIDDLE] = {},
                [MOUSE_RIGHT] = {},
                [MOUSE_WHEEL_UP] = {},
                [MOUSE_WHEEL_DOWN] = {},
                [MDF_MOUSE_MOVE] = {},
                [MDF_MOUSE_CAPTURE] = {}
            }
        },
        Illum = 1
    }, mdf_screen )
end

do
    function mdf_screen:Draw( w, h )

    end

    function mdf_screen:__Render()
        render.PushRenderTarget( self.RenderTarget )
            render.OverrideAlphaWriteEnable( true, true )
            render.ClearDepth()
            render.Clear( 0, 0, 0, 0 )
            cam.Start2D()
                cam.PushModelMatrix( self.ScreenMatrix )
                    render.SetScissorRect( self.ScreenStartPos.x, self.ScreenStartPos.y, self.ScreenRealResolution.x, self.ScreenRealResolution.y, true )
                    -- HTML рисуется под Draw: поверх него можно рисовать свои оверлеи
                    if IsValid( self.HTML ) then self.HTML:PaintManual() end
                    self:Draw( self.ScreenRealResolution.x, self.ScreenRealResolution.y )
                    -- курсор поверх всего; отключить: screen.AutoCursor = false
                    if self.Cursor.Draw and self.AutoCursor ~= false then
                        self:DrawCursor( self.Cursor.Pos.x, self.Cursor.Pos.y )
                    end
                    render.SetScissorRect( 0, 0, 0, 0, false )
                cam.PopModelMatrix()
            cam.End2D()
            render.OverrideAlphaWriteEnable( false )
        render.PopRenderTarget()
    end

    -- Курсор по умолчанию: белый кружок с чёрной обводкой. Размер: screen.CursorSize (px в RT)
    local function Circle( x, y, rad, col )
        local pts = {}
        for i = 0, 15 do
            local a = math.rad( i * 22.5 )
            pts[#pts + 1] = { x = x + math.cos( a ) * rad, y = y + math.sin( a ) * rad }
        end
        surface.SetDrawColor( col )
        surface.DrawPoly( pts )
    end

    function mdf_screen:DrawCursor( x, y )
        local r = self.CursorSize or 6
        draw.NoTexture()
        Circle( x, y, r + 2, Color( 0, 0, 0, 230 ) )
        Circle( x, y, r, Color( 255, 255, 255, 255 ) )
    end

    function mdf_screen:RenderUpdate()
        self:__Render()
    end

    function mdf_screen:Recompute()
        self.ScreenMaterial:Recompute()
    end

end

do
    function mdf_screen:SetScreenPos( x, y )
        self.ScreenStartPos = Vector( x, y )
        self.ScreenMatrix:SetTranslation( Vector( self.ScreenStartPos.x, self.ScreenStartPos.y, 0 ) )
    end

    function mdf_screen:SetScreenRealResolution( x, y )
        self.ScreenRealResolution = Vector( x, y )
        -- HTML-панель всегда равна области рисования, иначе координаты курсора разъедутся
        if IsValid( self.HTML ) then self.HTML:SetSize( x, y ) end
    end

    function mdf_screen:IsValid()
        return true
    end

    function mdf_screen:OnChangeSize() end

    function mdf_screen:ChangeSize()
        self:OnChangeSize()
    end

    function mdf_screen:OnRemove() end

    function mdf_screen:Remove()
        self:OnRemove()
        self:RemoveHTML()   -- панель живёт ровно столько же, сколько экран
        self.Touch = false
    end
end

do
    function mdf_screen:TouchEvent( event, func )
        table.insert( self.Cursor.Events[event], func )
    end

    function mdf_screen:PressEvent( event, func )
        if not istable( self.ButtonDown[event] ) then
            self.ButtonDown[event] = {}
        end
        table.insert( self.ButtonDown[event], func )
    end

    function mdf_screen:RealizeEvent( event, func )
        if not istable( self.ButtonRealize[event] ) then
            self.ButtonRealize[event] = {}
        end
        table.insert( self.ButtonRealize[event], func )
    end

    function mdf_screen:SetTouchable( bool )
        bool = bool and true or false
        if self.Touch == bool then return end

        self.Touch = bool
        for _, func in ipairs( self.Cursor.Events[MDF_MOUSE_CAPTURE] ) do
            func( bool )
        end
    end

    function mdf_screen:GetTouchable()
        return self.Touch
    end

    function mdf_screen:TouchableToggle()
        self:SetTouchable( not self:GetTouchable() )
    end

    function mdf_screen:SetDrawCursor( bool )
        self.Cursor.Draw = bool
    end

    function mdf_screen:GetDrawCursor()
        return self.Cursor.Draw
    end

    function mdf_screen:DrawCursorToggle()
        self.Cursor.Draw = not self.Cursor.Draw
    end

    function mdf_screen:SetCursorPos( input )
        self.Cursor.Pos = Vector(
            math.Clamp( input.x, 0, self.ScreenRealResolution.x ),
            math.Clamp( input.y, 0, self.ScreenRealResolution.y )
        )
    end

    function mdf_screen:GetCursorPos()
        return self.Cursor.Pos
    end

end

--------------------------------------------------------------------------
-- HTML-панель внутри экрана
--
--   local html = screen:CreateHTML( "<html>...</html>" )        -- строка HTML
--   local html = screen:CreateHTML( "https://site.com", true )  -- или URL
--
--   screen:RunJS( "document.title" )
--   function screen:OnHTMLEvent( name, ... ) end    -- из JS:  mdf.send( "name", a, b )
--   screen:HTMLKey( "Enter", true ) / screen:HTMLText( "abc" )  -- клавиатура (вызывать из своего ввода)
--   screen:RemoveHTML()                              -- вызывается автоматически в screen:Remove()
--
-- Ввод (мышь, ЛКМ/ПКМ/СКМ, колесо, уход курсора) подключается автоматически
-- через стандартные события экрана - MDF_Interact / worldclick менять не нужно.
--------------------------------------------------------------------------
do
    local function JSNum( n ) return string.format( "%d", math.floor( n + 0.5 ) ) end

    function mdf_screen:RunJS( code )
        if IsValid( self.HTML ) then self.HTML:RunJavascript( code ) end
    end

    function mdf_screen:GetHTML()
        return self.HTML
    end

    function mdf_screen:HTMLMouse( pos, kind, arg )
        if not IsValid( self.HTML ) then return end
        self.HTML:RunJavascript( string.format(
            "window.__gmod_simulateMouse&&window.__gmod_simulateMouse(%s,%s,'%s',%d)",
            JSNum( pos.x ), JSNum( pos.y ), kind, arg or 0 ) )
    end

    function mdf_screen:HTMLKey( key, down, code )
        if not IsValid( self.HTML ) then return end
        self.HTML:RunJavascript( string.format(
            "window.__gmod_simulateKey&&window.__gmod_simulateKey(%s,'%s',%s)",
            string.format( "%q", key ), down and "down" or "up", code and string.format( "%q", code ) or "undefined" ) )
    end

    function mdf_screen:HTMLText( text )
        if not IsValid( self.HTML ) then return end
        self.HTML:RunJavascript( string.format( "window.__gmod_typeText&&window.__gmod_typeText(%q)", text ) )
    end

    function mdf_screen:OnHTMLEvent( name, ... ) end

    -- Базовые обработчики: если переопределяешь в своём экране - вызови mdf_screen.OnCursorLeave( self )
    function mdf_screen:OnCursorEnter() end
    function mdf_screen:OnCursorLeave()
        self:HTMLMouse( self.Cursor.Pos, "leave" )
    end

    -- Подписка на события ввода. Делается один раз на экран; обработчики
    -- проверяют IsValid( self.HTML ), так что пересоздание панели безопасно.
    local function HookInput( self )
        if self.__htmlHooked then return end
        self.__htmlHooked = true

        self:TouchEvent( MDF_MOUSE_MOVE, function( pos )
            self:HTMLMouse( pos, "move" )
        end )

        -- ButtonDown/ButtonRealize вызываются worldclick'ом ровно один раз на нажатие
        for code, jsBtn in pairs( MOUSE_TO_JS ) do
            self:PressEvent( code, function( pos )
                self:HTMLMouse( pos, "move" )          -- гарантируем актуальную позицию/hover
                self:HTMLMouse( pos, "down", jsBtn )
            end )
            self:RealizeEvent( code, function( pos )
                self:HTMLMouse( pos, "up", jsBtn )
            end )
        end

        -- колесо: delta в пикселях (WHEEL_UP -> скролл вверх -> отрицательный deltaY)
        self:PressEvent( MOUSE_WHEEL_UP,   function( pos ) self:HTMLMouse( pos, "wheel", -100 ) end )
        self:PressEvent( MOUSE_WHEEL_DOWN, function( pos ) self:HTMLMouse( pos, "wheel",  100 ) end )

        -- выход из режима управления: отпускаем кнопки и снимаем hover
        self:TouchEvent( MDF_MOUSE_CAPTURE, function( active )
            if not active then self:HTMLMouse( self.Cursor.Pos, "leave" ) end
        end )
    end

    function mdf_screen:CreateHTML( source, isURL )
        self:RemoveHTML()

        local p = vgui.Create( "DHTML" )
        p:SetPos( 0, 0 )
        p:SetSize( self.ScreenRealResolution.x, self.ScreenRealResolution.y )
        p:SetPaintedManually( true )         -- рисуем только в render target экрана
        p:SetMouseInputEnabled( false )      -- настоящий ввод панель не получает, всё идёт через мост
        p:SetKeyboardInputEnabled( false )
        p:SetAllowLua( false )

        local screen = self
        p.MDFScreen = self

        -- JS -> Lua
        p:AddFunction( "mdf", "send", function( name, ... )
            if screen.Removed then return end
            screen:OnHTMLEvent( name, ... )
        end )

        -- мост нужно ставить после каждой загрузки документа
        function p:OnDocumentReady( url )
            self:RunJavascript( HTML_BRIDGE_JS )
            if screen.OnHTMLReady then screen:OnHTMLReady( url ) end
        end

        self.HTML = p
        HookInput( self )

        if source then
            if isURL then p:OpenURL( source ) else p:SetHTML( source ) end
        end

        return p
    end

    function mdf_screen:RemoveHTML()
        if IsValid( self.HTML ) then
            self.HTML:Remove()
        end
        self.HTML = nil
    end
end