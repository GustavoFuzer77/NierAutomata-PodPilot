-- pod_pilot.lua: fly the Pod freely while the character follows it on her own.
--
-- Pilot mode (toggle key, default G):
--   - the active Pod is moved by the mod (nier.pod.set_position, applied right after the game moves it):
--     W/A/S/D relative to the camera, Space up, Ctrl down; it stays within `max_range` meters of the character;
--   - the character runs after the Pod (Pl0000.setRunTarget) when it is farther than `follow_distance`;
--   - auto attack: an enemy within `engage_range` of the character makes her run to it and attack (virtual light
--     attack presses); she goes back to following the Pod when no enemy is left;
--   - your attack buttons drive the Pod: light attack = Pod fire, heavy attack = Pod program (nier.player.buttons, so it
--     follows the game's own key / pad bindings);
--   - the player's own input is ignored by the character (nier.player.block_movement + block_buttons), so W/A/S/D,
--     Space, attacks... only control the Pod;
--   - the camera orbits the Pod at a fixed distance (nier.camera.set_focus + set_offset); the mouse / stick rotate it.
-- Settings are tweaked in the Scripts tab; "Save" writes nierframework/pod_pilot.cfg (loaded at startup).
-- Requires NierFramework. Uses: nier.pod.*, nier.camera.get/set_focus/set_offset, nier.get_player, nier.get_player_entity, Entity:call,
-- nier.on_input/on_update/on_draw_ui, nier.time, nier.data_dir, imgui.*.

local CONFIG_PATH = nier.data_dir() .. "/pod_pilot.cfg"

local settings = {
    speed = 8.0,              -- m/s horizontal
    vertical_speed = 5.0,     -- m/s up/down
    max_range = 30.0,         -- m from the character (Pod is kept inside)
    follow_distance = 4.0,    -- m: the character runs to the Pod when farther than this
    follow_interval = 0.5,    -- s between run-target updates
    invert_strafe = true,     -- swap A/D if they go the wrong way
    auto_attack = true,       -- the character fights enemies near her
    engage_range = 25.0,      -- m from the character
    attack_range = 2.5,       -- m: closer than this she attacks instead of running
    attack_interval = 0.35,   -- s between light attack presses
    cam_distance = 4.5,       -- m from the Pod
    cam_height = 0.5,         -- m: camera raised (offset height)
}
local SETTING_KEYS = { "speed", "vertical_speed", "max_range", "follow_distance", "follow_interval", "invert_strafe",
    "auto_attack", "engage_range", "attack_range", "attack_interval", "cam_distance", "cam_height" }

-- Virtual-key codes (Win32).
local KEYS = {
    toggle = 0x47, -- G
    forward = 0x57, back = 0x53, left = 0x41, right = 0x44, -- W S A D
    up = 0x20, down = 0x11, -- Space, Ctrl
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
local target = nil          -- Entity the character is fighting
local next_target_scan = 0
local next_attack, attack_release = 0, nil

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
    nier.player.block_buttons(true)
    nier.player.block_movement(true)
    last_time = nil
    status = "piloting"
end

local function stop_pilot()
    piloting = false
    target = nil
    nier.pod.clear_position()
    nier.camera.clear_focus()
    nier.camera.clear_offset()
    nier.player.block_buttons(false)
    nier.player.block_movement(false)
    nier.player.release_all()
    if following then
        call_player("Pl0000.clearRunTarget")
        following = false
    end
    status = "off"
end

-- Entity position as {x, y, z}, or nil (entity gone / no transform).
local function pos_of(e)
    local x, y, z = e:get_position()
    return x and { x = x, y = y, z = z } or nil
end

local function dist3(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Nearest living enemy within engage_range of `pos`, or nil. Game thread (get_hp).
local function find_target(pos)
    local best, best_d = nil, settings.engage_range
    for _, e in ipairs(nier.get_entities("EmBase")) do
        local ep = pos_of(e)
        local hp = ep and e:get_hp()
        if hp and hp > 0 then
            local d = dist3(ep, pos)
            if d < best_d then
                best, best_d = e, d
            end
        end
    end
    return best
end

-- Remaps the player's attack buttons to the Pod (the real buttons are blocked while piloting).
local function drive_pod_buttons()
    local fire, program = false, false
    for _, b in ipairs(nier.player.buttons()) do
        if b == "light" or b == "pod_fire" then fire = true end
        if b == "heavy" or b == "pod_program" then program = true end
    end
    nier.player.hold("pod_fire", fire)
    nier.player.hold("pod_program", program)
end

-- Character AI: fight the nearest enemy, else follow the Pod. Returns true while fighting.
local function fight(now, p)
    if not settings.auto_attack then
        target = nil
        return false
    end
    if attack_release and now >= attack_release then
        nier.player.hold("light", false)
        attack_release = nil
    end
    if now >= next_target_scan then
        next_target_scan = now + 0.25
        local hp = target and target:get_hp()
        local tp = target and pos_of(target)
        if not hp or hp <= 0 or not tp or dist3(tp, p) > settings.engage_range then
            target = find_target(p)
        end
    end
    if not target then
        return false
    end
    local tp = pos_of(target)
    if not tp then
        target = nil
        return false
    end
    local d = dist3(tp, p)
    if d > settings.attack_range then
        if now >= next_follow then
            next_follow = now + 0.25
            following = call_player("Pl0000.setRunTarget", { tp.x, tp.y, tp.z }) or following
        end
    else
        if following then
            call_player("Pl0000.clearRunTarget")
            following = false
        end
        if now >= next_attack then
            next_attack = now + settings.attack_interval
            nier.player.hold("light", true)
            attack_release = now + 0.1
        end
    end
    return true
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
    elseif msg == WM_KEYUP or msg == WM_SYSKEYUP then
        down[wparam] = nil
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
        down = {} -- key/button-up messages are lost while the game is paused / unfocused
        nier.player.release_all()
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


    drive_pod_buttons()

    -- The character fights nearby enemies, else follows the Pod (ground position under it).
    if fight(now, p) then
        status = "piloting (character fighting)"
        return
    end
    status = "piloting"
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

-- Camera: orbits the Pod (nier.camera.set_focus) at a fixed distance. The game keeps the rotation (mouse / stick); the
-- distance it wants changes in combat, so the offset scale is recomputed every frame to cancel that out. (Placing the
-- camera ourselves far from the character does not work: the game pulls its own camera toward the rendered one.)
nier.on_frame(function()
    if not piloting or not pod_pos then
        return
    end
    local cam = nier.camera.get()
    if not cam or not cam.distance or cam.distance < 0.1 then
        return
    end
    local scale = math.max(0.2, math.min(4.0, settings.cam_distance / cam.distance))
    nier.camera.set_focus(pod_pos.x, pod_pos.y, pod_pos.z)
    nier.camera.set_offset(scale, 0.0, settings.cam_height)
end)

nier.on_draw_ui(function()
    if not imgui.collapsing_header("Pod Pilot") then
        return
    end
    imgui.text("G = pilot on/off | W/A/S/D move | Space up | Ctrl down | attack = Pod fire | heavy = Pod program")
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
    changed, v = imgui.checkbox("Invert strafe (A/D)", settings.invert_strafe)
    if changed then settings.invert_strafe = v end
    changed, v = imgui.slider_float("Camera distance (m)", settings.cam_distance, 1.5, 15.0)
    if changed then settings.cam_distance = v end
    changed, v = imgui.slider_float("Camera height (m)", settings.cam_height, -2.0, 4.0)
    if changed then settings.cam_height = v end
    changed, v = imgui.checkbox("Character attacks nearby enemies", settings.auto_attack)
    if changed then settings.auto_attack = v end
    changed, v = imgui.slider_float("Engage range (m)", settings.engage_range, 3.0, 60.0)
    if changed then settings.engage_range = v end
    changed, v = imgui.slider_float("Attack range (m)", settings.attack_range, 1.0, 6.0)
    if changed then settings.attack_range = v end
    changed, v = imgui.slider_float("Attack interval (s)", settings.attack_interval, 0.15, 1.0)
    if changed then settings.attack_interval = v end
    if target then
        imgui.text("Target: " .. tostring(target:get_class()) .. " hp " .. tostring(target:get_health_field()))
    end
    if imgui.button("Save") then
        save()
    end
end)
