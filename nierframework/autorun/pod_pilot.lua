-- pod_pilot.lua: fly the Pod freely while the character follows it on her own.
--
-- Pilot mode (toggle key, default G):
--   - the active Pod is moved by the mod (nier.pod.set_position, applied right after the game moves it):
--     W/A/S/D relative to the camera, R up, F down; it stays within `max_range` meters of the character;
--   - the character runs after the Pod (Pl0000.setRunTarget) when it is farther than `follow_distance`;
--   - hold E to make the Pod fire (nier.pod.fire); the game's own fire button keeps working too;
--   - "Ignore player input" (experimental) calls Pl0000.setInputIgnore every tick so W/A/S/D don't also move the
--     character. Turn it off if it misbehaves.
-- The camera still follows the character (camera on the Pod: TODO, needs a camera target API in NierFramework).
-- Settings are tweaked in the Scripts tab; "Save" writes nierframework/pod_pilot.cfg (loaded at startup).
-- Requires NierFramework. Uses: nier.pod.*, nier.camera.get, nier.get_player, nier.get_player_entity, Entity:call,
-- nier.on_input/on_update/on_draw_ui, nier.time, nier.data_dir, imgui.*.

local CONFIG_PATH = nier.data_dir() .. "/pod_pilot.cfg"

local settings = {
    speed = 8.0,              -- m/s horizontal
    vertical_speed = 5.0,     -- m/s up/down
    max_range = 30.0,         -- m from the character (Pod is kept inside)
    follow_distance = 4.0,    -- m: the character runs to the Pod when farther than this
    follow_interval = 0.5,    -- s between run-target updates
    ignore_input = true,      -- experimental: Pl0000.setInputIgnore while piloting
    invert_strafe = false,    -- swap A/D if they go the wrong way
}
local SETTING_KEYS = { "speed", "vertical_speed", "max_range", "follow_distance", "follow_interval", "ignore_input",
    "invert_strafe" }

-- Virtual-key codes (Win32).
local KEYS = {
    toggle = 0x47, -- G
    forward = 0x57, back = 0x53, left = 0x41, right = 0x44, -- W S A D
    up = 0x52, down = 0x46, -- R F
    fire = 0x45, -- E
}
local WM_KEYDOWN, WM_KEYUP, WM_SYSKEYDOWN, WM_SYSKEYUP = 0x100, 0x101, 0x104, 0x105

local down = {}             -- vk -> true while held
local piloting = false
local toggle_requested = false
local pod_pos = nil         -- {x, y, z} driven by the mod while piloting
local last_time = nil
local next_follow = 0
local following = false
local status = "off"
local last_error = nil

-- ---------------------------------------------------------------------------------------------
-- Save / load ("key=value" lines)
-- ---------------------------------------------------------------------------------------------
local function save()
    local f, err = io.open(CONFIG_PATH, "w")
    if not f then
        last_error = "save failed: " .. tostring(err)
        return
    end
    for _, k in ipairs(SETTING_KEYS) do
        f:write(string.format("%s=%s\n", k, tostring(settings[k])))
    end
    f:close()
end

local function load()
    local f = io.open(CONFIG_PATH, "r")
    if not f then
        return
    end
    for line in f:lines() do
        local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if key and settings[key] ~= nil then
            if type(settings[key]) == "boolean" then
                settings[key] = value == "true"
            else
                settings[key] = tonumber(value) or settings[key]
            end
        end
    end
    f:close()
end
load()

-- ---------------------------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------------------------
local function call_player(name, ...)
    local e = nier.get_player_entity()
    if not e then
        return false
    end
    local args = { ... }
    local ok, err = pcall(function() return e:call(name, table.unpack(args)) end)
    if not ok then
        last_error = name .. ": " .. tostring(err)
    end
    return ok
end

-- Horizontal camera axes (forward = camera -> target), or nil.
local function camera_axes()
    local cam = nier.camera.get()
    if not cam then
        return nil
    end
    local fx, fz = cam.target.x - cam.position.x, cam.target.z - cam.position.z
    local len = math.sqrt(fx * fx + fz * fz)
    if len < 1e-4 then
        return nil
    end
    fx, fz = fx / len, fz / len
    local rx, rz = fz, -fx
    if settings.invert_strafe then
        rx, rz = -rx, -rz
    end
    return fx, fz, rx, rz
end

local function axis(positive, negative)
    return (down[positive] and 1 or 0) - (down[negative] and 1 or 0)
end

local function start_pilot()
    local pod = nier.pod.get()
    if not pod then
        status = "no Pod (load a save first)"
        return
    end
    pod_pos = { x = pod.position.x, y = pod.position.y, z = pod.position.z }
    piloting = true
    last_time = nil
    status = "piloting"
end

local function stop_pilot()
    piloting = false
    nier.pod.clear_position()
    nier.pod.fire(false)
    if following then
        call_player("Pl0000.clearRunTarget")
        following = false
    end
    status = "off"
end

-- ---------------------------------------------------------------------------------------------
-- Callbacks
-- ---------------------------------------------------------------------------------------------
nier.on_input(function(msg, wparam)
    if msg == WM_KEYDOWN or msg == WM_SYSKEYDOWN then
        if wparam == KEYS.toggle and not down[wparam] then
            toggle_requested = true
        end
        down[wparam] = true
        if piloting and wparam == KEYS.fire then
            nier.pod.fire(true)
        end
    elseif msg == WM_KEYUP or msg == WM_SYSKEYUP then
        down[wparam] = nil
        if wparam == KEYS.fire then
            nier.pod.fire(false)
        end
    end
end)

nier.on_update(function()
    if toggle_requested then
        toggle_requested = false
        if piloting then stop_pilot() else start_pilot() end
    end
    if not piloting then
        return
    end

    local player = nier.get_player()
    if not player or not player.position or nier.game.is_loading() then
        stop_pilot()
        status = "stopped (no player / loading)"
        return
    end

    local now = nier.time()
    local dt = last_time and math.min(now - last_time, 0.1) or 0
    last_time = now
    if nier.game.is_paused() then
        down = {} -- key-up messages are lost while the game is paused / unfocused
        nier.pod.fire(false)
        return
    end

    -- Move the Pod.
    local fwd, side, vert = axis(KEYS.forward, KEYS.back), axis(KEYS.right, KEYS.left), axis(KEYS.up, KEYS.down)
    local fx, fz, rx, rz = camera_axes()
    if fx and (fwd ~= 0 or side ~= 0) then
        local mx, mz = fx * fwd + rx * side, fz * fwd + rz * side
        local len = math.sqrt(mx * mx + mz * mz)
        pod_pos.x = pod_pos.x + mx / len * settings.speed * dt
        pod_pos.z = pod_pos.z + mz / len * settings.speed * dt
    end
    pod_pos.y = pod_pos.y + vert * settings.vertical_speed * dt

    -- Keep it within max_range of the character.
    local p = player.position
    local dx, dy, dz = pod_pos.x - p.x, pod_pos.y - p.y, pod_pos.z - p.z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
    if dist > settings.max_range then
        local k = settings.max_range / dist
        pod_pos.x, pod_pos.y, pod_pos.z = p.x + dx * k, p.y + dy * k, p.z + dz * k
    end
    nier.pod.set_position(pod_pos.x, pod_pos.y, pod_pos.z)

    -- Keep the player's own input from moving the character (experimental).
    if settings.ignore_input then
        call_player("Pl0000.setInputIgnore", 0.2)
    end

    -- The character follows the Pod (ground position under it).
    local flat = math.sqrt(dx * dx + dz * dz)
    if flat > settings.follow_distance then
        if now >= next_follow then
            next_follow = now + settings.follow_interval
            following = call_player("Pl0000.setRunTarget", { pod_pos.x, p.y, pod_pos.z }) or following
        end
    elseif following then
        call_player("Pl0000.clearRunTarget")
        following = false
    end
end)

nier.on_draw_ui(function()
    if not imgui.collapsing_header("Pod Pilot") then
        return
    end
    imgui.text("G = pilot on/off | W/A/S/D move | R up | F down | hold E fire")
    imgui.text("Status: " .. status .. (following and " (character following)" or ""))
    if last_error then
        imgui.text_colored("Last error: " .. last_error, 1.0, 0.5, 0.3, 1.0)
    end
    local changed, v
    changed, v = imgui.slider_float("Speed (m/s)", settings.speed, 1.0, 30.0)
    if changed then settings.speed = v end
    changed, v = imgui.slider_float("Vertical speed (m/s)", settings.vertical_speed, 1.0, 20.0)
    if changed then settings.vertical_speed = v end
    changed, v = imgui.slider_float("Max range (m)", settings.max_range, 5.0, 100.0)
    if changed then settings.max_range = v end
    changed, v = imgui.slider_float("Follow distance (m)", settings.follow_distance, 1.0, 20.0)
    if changed then settings.follow_distance = v end
    changed, v = imgui.checkbox("Ignore player input while piloting (experimental)", settings.ignore_input)
    if changed then settings.ignore_input = v end
    changed, v = imgui.checkbox("Invert strafe (A/D)", settings.invert_strafe)
    if changed then settings.invert_strafe = v end
    if imgui.button("Save") then
        save()
    end
end)
