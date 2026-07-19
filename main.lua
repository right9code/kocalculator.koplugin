-- KOCalculator v1.0.0: Calculator plugin for KOReader
-- Standard + Scientific modes, history, configurable size, cursor navigation

local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local Font = require("ui/font")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Dispatcher = require("dispatcher")
local _ = require("gettext")
local Screen = Device.screen

local KOCalculator = WidgetContainer:extend{
    name = "kocalculator",
    is_doc_only = false,
}

------------------------------------------------------------------------
-- Settings keys
------------------------------------------------------------------------
local SK_SIZE    = "kocalculator_popup_size"
local SK_MODE    = "kocalculator_mode"
local SK_HISTORY = "kocalculator_history"

local SIZE_FACTORS = {
    small        = 0.40,
    medium       = 0.60,
    large        = 0.80,
    extra_large  = 0.90,
}

local PI_STR      = string.format("%.15g", math.pi)
local E_STR       = string.format("%.15g", math.exp(1))
local MAX_HISTORY = 50

------------------------------------------------------------------------
-- Calculator state
------------------------------------------------------------------------
local calc_input      = ""
local calc_result     = ""
local calc_has_result = false
local calc_cursor_pos = 0   -- byte offset: cursor is after this many bytes
local is_fullscreen   = false
local calc_history    = {}

------------------------------------------------------------------------
-- UTF-8 helpers
------------------------------------------------------------------------
local function utf8_remove_last(s)
    if #s == 0 then return s end
    local i = #s
    while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do
        i = i - 1
    end
    return s:sub(1, i - 1)
end

local function utf8_last(s)
    if #s == 0 then return nil end
    local i = #s
    while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do
        i = i - 1
    end
    return s:sub(i)
end

------------------------------------------------------------------------
-- Cursor helpers
------------------------------------------------------------------------
local function char_before_pos(s, pos)
    if pos <= 0 then return nil end
    local p = pos
    while p > 1 and s:byte(p) >= 0x80 and s:byte(p) < 0xC0 do
        p = p - 1
    end
    return s:sub(p, pos)
end

local function cursor_move_left()
    if calc_cursor_pos <= 0 then return end
    local p = calc_cursor_pos
    while p > 1 and calc_input:byte(p) >= 0x80 and calc_input:byte(p) < 0xC0 do
        p = p - 1
    end
    calc_cursor_pos = p - 1
end

local function cursor_move_right()
    if calc_cursor_pos >= #calc_input then return end
    calc_cursor_pos = calc_cursor_pos + 1
    while calc_cursor_pos < #calc_input
      and calc_input:byte(calc_cursor_pos + 1) >= 0x80
      and calc_input:byte(calc_cursor_pos + 1) < 0xC0 do
        calc_cursor_pos = calc_cursor_pos + 1
    end
end

------------------------------------------------------------------------
-- Settings helpers
------------------------------------------------------------------------
local function get_popup_size()
    return G_reader_settings:readSetting(SK_SIZE) or "medium"
end

local function set_popup_size(sz)
    G_reader_settings:saveSetting(SK_SIZE, sz)
end

local function get_calc_mode()
    return G_reader_settings:readSetting(SK_MODE) or "standard"
end

local function set_calc_mode(md)
    G_reader_settings:saveSetting(SK_MODE, md)
end

local function load_history()
    calc_history = G_reader_settings:readSetting(SK_HISTORY) or {}
end

local function save_history()
    G_reader_settings:saveSetting(SK_HISTORY, calc_history)
end

------------------------------------------------------------------------
-- Operators
------------------------------------------------------------------------
local OPERATORS = {["+"] = true, ["−"] = true, ["×"] = true, ["÷"] = true}

local function is_operator(ch)
    return OPERATORS[ch] or false
end

------------------------------------------------------------------------
-- Math engine
------------------------------------------------------------------------
local function safe_math(expr)
    local s = expr

    s = s:gsub("×", "*")
    s = s:gsub("÷", "/")
    s = s:gsub("−", "-")
    s = s:gsub("π", "(" .. PI_STR .. ")")
    s = s:gsub("e", "(" .. E_STR .. ")")
    s = s:gsub("sin%(",  "math.sin(math.rad(")
    s = s:gsub("cos%(",  "math.cos(math.rad(")
    s = s:gsub("tan%(",  "math.tan(math.rad(")
    s = s:gsub("log%(",  "math.log10(")
    s = s:gsub("ln%(",   "math.log(")
    s = s:gsub("sqrt%(", "math.sqrt(")
    s = s:gsub("²", "^2")
    s = s:gsub("%%", "/100")
    s = s:gsub("(%d)%(",        "%1*(")
    s = s:gsub("%)%(",          ")*(")
    s = s:gsub("%)(%d)",        ")*%1")
    s = s:gsub("([%d%)])math",  "%1*math")

    local code = "return tonumber(string.format('%.10g', (" .. s .. ")))"
    local fn, err = load(code)
    if not fn then return nil, err end
    local ok, res = pcall(fn)
    if not ok then return nil, res end
    return res
end

local function format_number(val)
    if type(val) ~= "number" then return "Error" end
    if val ~= val then return "Error" end
    if val == math.huge or val == -math.huge then return "Error" end
    if val == math.floor(val) and math.abs(val) < 1e15 then
        return string.format("%.0f", val)
    end
    return string.format("%.10g", val)
end

------------------------------------------------------------------------
-- Expression cleanup
------------------------------------------------------------------------
local function clean_expr(s)
    while #s > 0 do
        local lc = utf8_last(s)
        if lc and is_operator(lc) then
            s = utf8_remove_last(s)
        else
            break
        end
    end
    local depth = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b == 0x28 then depth = depth + 1
        elseif b == 0x29 then depth = depth - 1 end
    end
    while depth > 0 do
        s = s .. ")"
        depth = depth - 1
    end
    return s
end

------------------------------------------------------------------------
-- Get trailing number segment (scanning backwards from pos)
------------------------------------------------------------------------
local function last_number_seg(s, pos)
    local seg = ""
    local i = pos
    while i >= 1 do
        local b = s:byte(i)
        if (b >= 0x30 and b <= 0x39) or b == 0x2E then
            seg = string.char(b) .. seg
            i = i - 1
        else
            break
        end
    end
    return seg
end

------------------------------------------------------------------------
-- Button press handler  (all insertions use calc_cursor_pos)
------------------------------------------------------------------------
local function onButtonPress(text)
    -- Input length cap: prevent runaway expressions
    if #calc_input >= 200 and text ~= "AC" and text ~= "⌫"
       and text ~= "=" and text ~= "◀" and text ~= "▶" then
        return
    end

    if text == "AC" then
        calc_input      = ""
        calc_result     = ""
        calc_has_result = false
        calc_cursor_pos = 0
        return
    end

    if text == "⌫" then
        if calc_has_result then
            calc_input      = ""
            calc_result     = ""
            calc_has_result = false
            calc_cursor_pos = 0
        elseif calc_cursor_pos > 0 then
            -- Try deleting a full function token first
            local tokens = {"sqrt(", "sin(", "cos(", "tan(", "log(", "ln("}
            local removed = false
            for _, tok in ipairs(tokens) do
                local tok_start = calc_cursor_pos - #tok + 1
                if tok_start >= 1 and calc_input:sub(tok_start, calc_cursor_pos) == tok then
                    calc_input = calc_input:sub(1, tok_start - 1)
                               .. calc_input:sub(calc_cursor_pos + 1)
                    calc_cursor_pos = tok_start - 1
                    removed = true
                    break
                end
            end
            if not removed then
                -- Delete one UTF-8 character before cursor
                local p = calc_cursor_pos
                while p > 1 and calc_input:byte(p) >= 0x80 and calc_input:byte(p) < 0xC0 do
                    p = p - 1
                end
                calc_input = calc_input:sub(1, p - 1)
                           .. calc_input:sub(calc_cursor_pos + 1)
                calc_cursor_pos = p - 1
            end
        end
        return
    end

    if text == "=" then
        if calc_input ~= "" then
            local cleaned = clean_expr(calc_input)
            if cleaned ~= "" then
                local val = safe_math(cleaned)
                if val and val == val and val ~= math.huge and val ~= -math.huge then
                    calc_result     = format_number(val)
                    calc_has_result = true
                    calc_cursor_pos = #calc_input
                    table.insert(calc_history, 1, {
                        expression = cleaned,
                        result     = calc_result,
                    })
                    while #calc_history > MAX_HISTORY do
                        table.remove(calc_history)
                    end
                    save_history()
                else
                    calc_result     = "Error"
                    calc_has_result = true
                    calc_cursor_pos = #calc_input
                end
            end
        end
        return
    end

    if text == "◀" then
        if calc_has_result then return end
        cursor_move_left()
        return
    end

    if text == "▶" then
        if calc_has_result then return end
        cursor_move_right()
        return
    end

    if text == "±" then
        if calc_has_result and calc_result ~= "" and calc_result ~= "Error" then
            if calc_result:sub(1, #"−") == "−" then
                calc_result = calc_result:sub(#"−" + 1)
            else
                calc_result = "−" .. calc_result
            end
            calc_input      = calc_result
            calc_has_result = false
            calc_cursor_pos = #calc_input
        elseif calc_input ~= "" then
            if calc_input:sub(1, #"−") == "−" then
                calc_input = calc_input:sub(#"−" + 1)
                if calc_cursor_pos > #"−" then
                    calc_cursor_pos = calc_cursor_pos - #"−"
                else
                    calc_cursor_pos = 0
                end
            elseif calc_input:sub(1, 1) == "("
               and calc_input:sub(2, 1 + #"−") == "−" then
                calc_input = "(" .. calc_input:sub(2 + #"−")
                calc_cursor_pos = math.max(0, calc_cursor_pos - #"−")
            else
                calc_input = "−" .. calc_input
                calc_cursor_pos = calc_cursor_pos + #"−"
            end
        end
        return
    end

    if text == "1/x" then
        if calc_has_result and calc_result ~= "" and calc_result ~= "Error" then
            local num = tonumber(calc_result:gsub("−", "-"))
            if num and num ~= 0 then
                calc_result     = format_number(1 / num)
                calc_input      = calc_result
                calc_has_result = true
                calc_cursor_pos = #calc_input
            else
                calc_result     = "Error"
                calc_has_result = true
            end
        elseif calc_input ~= "" then
            local num = tonumber(calc_input:gsub("−", "-"))
            if num and num ~= 0 then
                calc_result     = format_number(1 / num)
                calc_input      = calc_result
                calc_has_result = true
                calc_cursor_pos = #calc_input
            else
                local ins = "1/("
                calc_input = calc_input:sub(1, calc_cursor_pos) .. ins
                           .. calc_input:sub(calc_cursor_pos + 1)
                calc_cursor_pos = calc_cursor_pos + #ins
            end
        end
        return
    end

    -- After a result
    if calc_has_result then
        if text:match("[%d%.]") then
            calc_input = (text == ".") and "0." or text
            calc_cursor_pos = #calc_input
        elseif is_operator(text) then
            calc_input = calc_result .. text
            calc_cursor_pos = #calc_input
        elseif text == "(" then
            calc_input = text
            calc_cursor_pos = #calc_input
        elseif text == ")" then
            return
        elseif text == "√" then
            calc_input = "sqrt("
            calc_cursor_pos = #calc_input
        elseif text == "x²" then
            calc_input = calc_result .. "²"
            calc_cursor_pos = #calc_input
        elseif text == "sin" or text == "cos" or text == "tan"
            or text == "log" or text == "ln" then
            calc_input = text .. "("
            calc_cursor_pos = #calc_input
        elseif text == "π" or text == "e" then
            calc_input = text
            calc_cursor_pos = #calc_input
        elseif text == "%" then
            calc_input = calc_result .. "%"
            calc_cursor_pos = #calc_input
        else
            calc_input = text
            calc_cursor_pos = #calc_input
        end
        calc_result     = ""
        calc_has_result = false
        return
    end

    -- Building expression with validation
    local lc = char_before_pos(calc_input, calc_cursor_pos)

    if text:match("%d") then
        local seg = last_number_seg(calc_input, calc_cursor_pos)
        if seg == "0" and text == "0" then
            return
        elseif seg == "0" and text ~= "0" then
            -- Replace leading zero: remove byte before cursor, insert digit
            calc_input = calc_input:sub(1, calc_cursor_pos - 1)
                       .. text
                       .. calc_input:sub(calc_cursor_pos + 1)
            -- cursor stays in same position (replaced one byte with one byte)
        else
            calc_input = calc_input:sub(1, calc_cursor_pos)
                       .. text
                       .. calc_input:sub(calc_cursor_pos + 1)
            calc_cursor_pos = calc_cursor_pos + #text
        end
        return
    end

    if text == "." then
        local seg = last_number_seg(calc_input, calc_cursor_pos)
        if not seg:find("%.") then
            calc_input = calc_input:sub(1, calc_cursor_pos)
                       .. "."
                       .. calc_input:sub(calc_cursor_pos + 1)
            calc_cursor_pos = calc_cursor_pos + 1
        end
        return
    end

    if is_operator(text) then
        if lc and is_operator(lc) then
            -- Replace operator before cursor
            calc_input = calc_input:sub(1, calc_cursor_pos - #lc)
                       .. text
                       .. calc_input:sub(calc_cursor_pos + 1)
            calc_cursor_pos = calc_cursor_pos - #lc + #text
        elseif lc == nil or lc == "(" then
            if text == "−" then
                calc_input = calc_input:sub(1, calc_cursor_pos)
                           .. text
                           .. calc_input:sub(calc_cursor_pos + 1)
                calc_cursor_pos = calc_cursor_pos + #"−"
            end
        else
            calc_input = calc_input:sub(1, calc_cursor_pos)
                       .. text
                       .. calc_input:sub(calc_cursor_pos + 1)
            calc_cursor_pos = calc_cursor_pos + #text
        end
        return
    end

    if text == "%" then
        if lc and (lc:match("%d") or lc == ")" or lc == "²") then
            calc_input = calc_input:sub(1, calc_cursor_pos)
                       .. "%"
                       .. calc_input:sub(calc_cursor_pos + 1)
            calc_cursor_pos = calc_cursor_pos + 1
        end
        return
    end

    if text == "(" then
        calc_input = calc_input:sub(1, calc_cursor_pos)
                   .. "("
                   .. calc_input:sub(calc_cursor_pos + 1)
        calc_cursor_pos = calc_cursor_pos + 1
        return
    end

    if text == ")" then
        if lc and not is_operator(lc) and lc ~= "(" then
            local depth = 0
            for i = 1, #calc_input do
                local b = calc_input:byte(i)
                if     b == 0x28 then depth = depth + 1
                elseif b == 0x29 then depth = depth - 1 end
            end
            if depth > 0 then
                calc_input = calc_input:sub(1, calc_cursor_pos)
                           .. ")"
                           .. calc_input:sub(calc_cursor_pos + 1)
                calc_cursor_pos = calc_cursor_pos + 1
            end
        end
        return
    end

    if text == "√" then
        local ins = "sqrt("
        calc_input = calc_input:sub(1, calc_cursor_pos)
                   .. ins
                   .. calc_input:sub(calc_cursor_pos + 1)
        calc_cursor_pos = calc_cursor_pos + #ins
        return
    end

    if text == "x²" then
        if lc and (lc:match("%d") or lc == ")" or lc == "²" or lc == "%") then
            calc_input = calc_input:sub(1, calc_cursor_pos)
                       .. "²"
                       .. calc_input:sub(calc_cursor_pos + 1)
            calc_cursor_pos = calc_cursor_pos + #"²"
        end
        return
    end

    if text == "sin" or text == "cos" or text == "tan"
        or text == "log" or text == "ln" then
        local ins = text .. "("
        calc_input = calc_input:sub(1, calc_cursor_pos)
                   .. ins
                   .. calc_input:sub(calc_cursor_pos + 1)
        calc_cursor_pos = calc_cursor_pos + #ins
        return
    end

    if text == "π" or text == "e" then
        calc_input = calc_input:sub(1, calc_cursor_pos)
                   .. text
                   .. calc_input:sub(calc_cursor_pos + 1)
        calc_cursor_pos = calc_cursor_pos + #text
        return
    end
end

------------------------------------------------------------------------
-- Display (with cursor marker when building expression)
------------------------------------------------------------------------
local current_max_display_len = 24  -- recalculated per dialog open

-- Helper: truncate a single line with cursor windowing if too long
-- Recalculate max display chars based on dialog width and title font size
local function recalc_max_display(dialog_width, title_font_size)
    -- scfont average char width ≈ font_size * 0.52 (screen-pt units, DPI-adjusted)
    -- Dialog internal padding ≈ 12% of width
    local text_width = dialog_width * 0.88
    local char_w = title_font_size * 0.52
    if char_w < 1 then char_w = 1 end
    current_max_display_len = math.max(8, math.floor(text_width / char_w) - 1)
end

local function fit_line_with_cursor(full, max_len)
    if #full <= max_len then return full end
    -- Find cursor position (│ byte offset)
    local cursor_byte = full:find("│", 1, true)
    if not cursor_byte then
        -- No cursor, just truncate from end
        return "…" .. full:sub(#full - max_len + 2)
    end
    -- Window around cursor
    local half = math.floor(max_len / 2)
    local start_pos = math.max(1, cursor_byte - half)
    local end_pos   = math.min(#full, start_pos + max_len - 1)
    start_pos = math.max(1, end_pos - max_len + 1)
    local chunk = full:sub(start_pos, end_pos)
    local prefix = (start_pos > 1) and "…" or ""
    local suffix = (end_pos < #full) and "…" or ""
    return prefix .. chunk .. suffix
end

-- Helper: truncate a plain text line from the right
local function fit_line_right(s, max_len)
    if #s <= max_len then return s end
    return s:sub(1, max_len - 1) .. "…"
end

local function get_display()
    -- Always return exactly 2 lines: line1 = input, line2 = result
    local line1, line2

    local max_len = current_max_display_len

    if calc_has_result and calc_result ~= "" then
        -- After pressing "=": line1 shows expression, line2 shows result
        local before = calc_input:sub(1, calc_cursor_pos)
        local after  = calc_input:sub(calc_cursor_pos + 1)
        line1 = fit_line_with_cursor(before .. "│" .. after, max_len)
        line2 = fit_line_right(calc_result, max_len)
    elseif calc_input ~= "" then
        -- Building expression: cursor on line1, line2 empty
        local before = calc_input:sub(1, calc_cursor_pos)
        local after  = calc_input:sub(calc_cursor_pos + 1)
        line1 = fit_line_with_cursor(before .. "│" .. after, max_len)
        line2 = ""
    else
        line1 = "0│"
        line2 = ""
    end

    return line1 .. "\n" .. line2
end

------------------------------------------------------------------------
-- Build buttons
------------------------------------------------------------------------
local function build_buttons(self_ref, mode, toggle_label)
    if mode == "scientific" then
        return {
            {
                { text = "AC", callback = function()
                    onButtonPress("AC"); self_ref:refreshDisplay() end },
                { text = "(", callback = function()
                    onButtonPress("("); self_ref:refreshDisplay() end },
                { text = ")", callback = function()
                    onButtonPress(")"); self_ref:refreshDisplay() end },
                { text = "%", callback = function()
                    onButtonPress("%"); self_ref:refreshDisplay() end },
                { text = "⌫", callback = function()
                    onButtonPress("⌫"); self_ref:refreshDisplay() end },
            },
            {
                { text = "sin", callback = function()
                    onButtonPress("sin"); self_ref:refreshDisplay() end },
                { text = "cos", callback = function()
                    onButtonPress("cos"); self_ref:refreshDisplay() end },
                { text = "tan", callback = function()
                    onButtonPress("tan"); self_ref:refreshDisplay() end },
                { text = "π", callback = function()
                    onButtonPress("π"); self_ref:refreshDisplay() end },
                { text = "÷", callback = function()
                    onButtonPress("÷"); self_ref:refreshDisplay() end },
            },
            {
                { text = "log", callback = function()
                    onButtonPress("log"); self_ref:refreshDisplay() end },
                { text = "ln", callback = function()
                    onButtonPress("ln"); self_ref:refreshDisplay() end },
                { text = "√", callback = function()
                    onButtonPress("√"); self_ref:refreshDisplay() end },
                { text = "e", callback = function()
                    onButtonPress("e"); self_ref:refreshDisplay() end },
                { text = "×", callback = function()
                    onButtonPress("×"); self_ref:refreshDisplay() end },
            },
            {
                { text = "x²", callback = function()
                    onButtonPress("x²"); self_ref:refreshDisplay() end },
                { text = "7", callback = function()
                    onButtonPress("7"); self_ref:refreshDisplay() end },
                { text = "8", callback = function()
                    onButtonPress("8"); self_ref:refreshDisplay() end },
                { text = "9", callback = function()
                    onButtonPress("9"); self_ref:refreshDisplay() end },
                { text = "−", callback = function()
                    onButtonPress("−"); self_ref:refreshDisplay() end },
            },
            {
                { text = "±", callback = function()
                    onButtonPress("±"); self_ref:refreshDisplay() end },
                { text = "4", callback = function()
                    onButtonPress("4"); self_ref:refreshDisplay() end },
                { text = "5", callback = function()
                    onButtonPress("5"); self_ref:refreshDisplay() end },
                { text = "6", callback = function()
                    onButtonPress("6"); self_ref:refreshDisplay() end },
                { text = "+", callback = function()
                    onButtonPress("+"); self_ref:refreshDisplay() end },
            },
            {
                { text = "1/x", callback = function()
                    onButtonPress("1/x"); self_ref:refreshDisplay() end },
                { text = "1", callback = function()
                    onButtonPress("1"); self_ref:refreshDisplay() end },
                { text = "2", callback = function()
                    onButtonPress("2"); self_ref:refreshDisplay() end },
                { text = "3", callback = function()
                    onButtonPress("3"); self_ref:refreshDisplay() end },
                { text = ".", callback = function()
                    onButtonPress("."); self_ref:refreshDisplay() end },
            },
            {
                { text = "◀", callback = function()
                    onButtonPress("◀"); self_ref:refreshDisplay() end },
                { text = "▶", callback = function()
                    onButtonPress("▶"); self_ref:refreshDisplay() end },
                { text = toggle_label, callback = function()
                    is_fullscreen = not is_fullscreen
                    UIManager:close(self_ref._dialog)
                    self_ref._dialog = nil
                    self_ref:showCalculator() end },
                { text = "⚙", callback = function()
                    self_ref:showSettings() end },
                { text = "0", callback = function()
                    onButtonPress("0"); self_ref:refreshDisplay() end },
                { text = "=", is_enter_default = true, callback = function()
                    onButtonPress("="); self_ref:refreshDisplay() end },
            },
        }
    end

    -- Standard mode
    return {
        {
            { text = "AC", callback = function()
                onButtonPress("AC"); self_ref:refreshDisplay() end },
            { text = "(", callback = function()
                onButtonPress("("); self_ref:refreshDisplay() end },
            { text = ")", callback = function()
                onButtonPress(")"); self_ref:refreshDisplay() end },
            { text = "%", callback = function()
                onButtonPress("%"); self_ref:refreshDisplay() end },
            { text = "⌫", callback = function()
                onButtonPress("⌫"); self_ref:refreshDisplay() end },
        },
        {
            { text = "√", callback = function()
                onButtonPress("√"); self_ref:refreshDisplay() end },
            { text = "7", callback = function()
                onButtonPress("7"); self_ref:refreshDisplay() end },
            { text = "8", callback = function()
                onButtonPress("8"); self_ref:refreshDisplay() end },
            { text = "9", callback = function()
                onButtonPress("9"); self_ref:refreshDisplay() end },
            { text = "÷", callback = function()
                onButtonPress("÷"); self_ref:refreshDisplay() end },
        },
        {
            { text = "x²", callback = function()
                onButtonPress("x²"); self_ref:refreshDisplay() end },
            { text = "4", callback = function()
                onButtonPress("4"); self_ref:refreshDisplay() end },
            { text = "5", callback = function()
                onButtonPress("5"); self_ref:refreshDisplay() end },
            { text = "6", callback = function()
                onButtonPress("6"); self_ref:refreshDisplay() end },
            { text = "×", callback = function()
                onButtonPress("×"); self_ref:refreshDisplay() end },
        },
        {
            { text = "±", callback = function()
                onButtonPress("±"); self_ref:refreshDisplay() end },
            { text = "1", callback = function()
                onButtonPress("1"); self_ref:refreshDisplay() end },
            { text = "2", callback = function()
                onButtonPress("2"); self_ref:refreshDisplay() end },
            { text = "3", callback = function()
                onButtonPress("3"); self_ref:refreshDisplay() end },
            { text = "−", callback = function()
                onButtonPress("−"); self_ref:refreshDisplay() end },
        },
        {
            { text = "1/x", callback = function()
                onButtonPress("1/x"); self_ref:refreshDisplay() end },
            { text = "0", callback = function()
                onButtonPress("0"); self_ref:refreshDisplay() end },
            { text = ".", callback = function()
                onButtonPress("."); self_ref:refreshDisplay() end },
            { text = "=", is_enter_default = true, callback = function()
                onButtonPress("="); self_ref:refreshDisplay() end },
            { text = "+", callback = function()
                onButtonPress("+"); self_ref:refreshDisplay() end },
        },
        {
            { text = "◀", callback = function()
                onButtonPress("◀"); self_ref:refreshDisplay() end },
            { text = "▶", callback = function()
                onButtonPress("▶"); self_ref:refreshDisplay() end },
            { text = toggle_label, callback = function()
                is_fullscreen = not is_fullscreen
                UIManager:close(self_ref._dialog)
                self_ref._dialog = nil
                self_ref:showCalculator() end },
            { text = "⚙", callback = function()
                self_ref:showSettings() end },
        },
    }
end

------------------------------------------------------------------------
-- Show / refresh calculator dialog
------------------------------------------------------------------------
function KOCalculator:showCalculator()
    local self_ref = self
    local mode = get_calc_mode()
    local toggle_label = is_fullscreen and "⤢ Popup" or "⤢ Full"
    local display = get_display()

    local buttons = build_buttons(self_ref, mode, toggle_label)

    local dialog_opts = {
        title          = display,
        title_face     = Font:getFace("scfont"),
        use_info_style = false,
        title_align    = "right",
        buttons        = buttons,
        dismissable    = true,
    }

    if is_fullscreen then
        -- Use explicit width from screen dimensions
        local sw = Screen:getWidth()
        local sh = Screen:getHeight()
        dialog_opts.width = math.floor(sw * 0.95)
        -- Title scales with screen height
        dialog_opts.title_face = Font:getFace("scfont", math.floor(sh / 18))
        -- Button height and font scale with screen height
        local btn_h  = math.floor(sh / 11)
        local btn_fs = math.floor(sh / 28)
        for _, row in ipairs(buttons) do
            for _, btn in ipairs(row) do
                btn.height    = btn_h
                btn.font_face = "scfont"
                btn.font_size = btn_fs
            end
        end
    else
        local factor = SIZE_FACTORS[get_popup_size()] or 0.60
        dialog_opts.width_factor = factor
        -- Scale button height, font, and title proportionally to size factor
        local sh = math.min(Screen:getWidth(), Screen:getHeight())
        local btn_h  = math.floor(sh * factor * 0.065)
        local btn_fs = math.floor(sh * factor * 0.030)
        local title_fs = math.floor(sh * factor * 0.035)
        dialog_opts.title_face = Font:getFace("scfont", title_fs)
        for _, row in ipairs(buttons) do
            for _, btn in ipairs(row) do
                btn.height    = btn_h
                btn.font_face = "scfont"
                btn.font_size = btn_fs
            end
        end
    end

    -- Calculate dynamic max display chars to prevent title overflow
    local dlg_width = dialog_opts.width
    local dlg_title_fs = 20  -- fallback
    if dialog_opts.title_face and dialog_opts.title_face.size then
        dlg_title_fs = dialog_opts.title_face.size
    end
    -- If width not set explicitly, compute from width_factor
    if not dlg_width and dialog_opts.width_factor then
        dlg_width = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * dialog_opts.width_factor)
    end
    if not dlg_width then dlg_width = math.floor(Screen:getWidth() * 0.60) end
    recalc_max_display(dlg_width, dlg_title_fs)

    self._dialog = ButtonDialog:new(dialog_opts)
    UIManager:show(self._dialog)
end

function KOCalculator:refreshDisplay()
    if self._dialog then
        self._dialog:setTitle(get_display())
    end
end

------------------------------------------------------------------------
-- History panel
------------------------------------------------------------------------
function KOCalculator:showHistory()
    local self_ref = self

    if #calc_history == 0 then
        self._dialog:setTitle("No history")
        return
    end

    local hist_buttons = {}

    table.insert(hist_buttons, {
        { text = "Clear All History", callback = function()
            calc_history = {}
            save_history()
            UIManager:close(self_ref._hist_dialog)
            self_ref._hist_dialog = nil
        end },
    })

    local count = math.min(#calc_history, 20)
    for i = 1, count do
        local entry = calc_history[i]
        local label = entry.expression .. " = " .. entry.result
        table.insert(hist_buttons, {
            { text = label, callback = function()
                calc_input      = entry.result
                calc_result     = ""
                calc_has_result = false
                calc_cursor_pos = #calc_input
                UIManager:close(self_ref._hist_dialog)
                self_ref._hist_dialog = nil
                self_ref:refreshDisplay()
            end },
        })
    end

    self._hist_dialog = ButtonDialog:new{
        title          = "History",
        title_face     = Font:getFace("scfont"),
        use_info_style = false,
        buttons        = hist_buttons,
        width_factor   = 0.85,
        dismissable    = true,
    }
    UIManager:show(self._hist_dialog)
end

------------------------------------------------------------------------
-- Settings panel (opened from ⚙ button inside calculator)
------------------------------------------------------------------------
function KOCalculator:showSettings()
    local self_ref = self
    local current_size = get_popup_size()
    local current_mode = get_calc_mode()

    local function refresh_calc()
        -- Close settings and calculator, reopen calculator with new proportions
        UIManager:close(self_ref._settings_dialog)
        self_ref._settings_dialog = nil
        if self_ref._dialog then
            UIManager:close(self_ref._dialog)
            self_ref._dialog = nil
        end
        self_ref:showCalculator()
    end

    local function size_label(sz, label)
        local check = (current_size == sz) and "● " or "  "
        return check .. label
    end
    local function mode_label(md, label)
        local check = (current_mode == md) and "● " or "  "
        return check .. label
    end

    local settings_buttons = {
        {
            { text = size_label("small", "Small"), callback = function()
                set_popup_size("small"); refresh_calc()
            end },
            { text = size_label("medium", "Medium"), callback = function()
                set_popup_size("medium"); refresh_calc()
            end },
            { text = size_label("large", "Large"), callback = function()
                set_popup_size("large"); refresh_calc()
            end },
            { text = size_label("extra_large", "XL"), callback = function()
                set_popup_size("extra_large"); refresh_calc()
            end },
        },
        {
            { text = mode_label("standard", "Standard"), callback = function()
                set_calc_mode("standard"); refresh_calc()
            end },
            { text = mode_label("scientific", "Scientific"), callback = function()
                set_calc_mode("scientific"); refresh_calc()
            end },
        },
        {
            { text = "History", callback = function()
                UIManager:close(self_ref._settings_dialog)
                self_ref._settings_dialog = nil
                self_ref:showHistory()
            end },
            { text = "Clear History", callback = function()
                calc_history = {}
                save_history()
                UIManager:close(self_ref._settings_dialog)
                self_ref._settings_dialog = nil
            end },
        },
        {
            { text = "About", callback = function()
                UIManager:close(self_ref._settings_dialog)
                self_ref._settings_dialog = nil
                self_ref:showAbout()
            end },
        },
    }

    self._settings_dialog = ButtonDialog:new{
        title          = "KOCalculator Settings",
        title_face     = Font:getFace("scfont"),
        use_info_style = false,
        buttons        = settings_buttons,
        width_factor   = 0.75,
        dismissable    = true,
    }
    UIManager:show(self._settings_dialog)
end

------------------------------------------------------------------------
-- About popup
------------------------------------------------------------------------
function KOCalculator:showAbout()
    UIManager:show(InfoMessage:new{
        text = "KOCalculator v1.0.0\n\nA calculator plugin for KOReader.\nStandard + Scientific modes,\nhistory, configurable size,\ncursor navigation.\n\n© right9code",
        face = Font:getFace("scfont"),
    })
end

------------------------------------------------------------------------
-- Plugin lifecycle
------------------------------------------------------------------------
function KOCalculator:init()
    load_history()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function KOCalculator:addToMainMenu(menu_items)
    menu_items.kocalculator = {
        text        = _("KOCalculator"),
        sorting_hint = "tools",
        callback = function()
            calc_input      = ""
            calc_result     = ""
            calc_has_result = false
            calc_cursor_pos = 0
            self:showCalculator()
        end,
    }
end

function KOCalculator:onDispatcherRegisterActions()
    Dispatcher:registerAction("show_kocalculator",
        { category = "none", event = "KOCalculatorStart",
          title = _("KOCalculator"), device = true })
end

function KOCalculator:onKOCalculatorStart()
    calc_input      = ""
    calc_result     = ""
    calc_has_result = false
    calc_cursor_pos = 0
    self:showCalculator()
end

return KOCalculator