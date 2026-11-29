local obs = obslua
local session_file

local function launcher_active()
    local marker = io.open(session_file, "r")
    if marker then
        marker:close()
        return true
    end
    return false
end

local function stop_if_released()
    if launcher_active() then return end
    obs.timer_remove(stop_if_released)
    if obs.obs_frontend_virtualcam_active() then
        obs.obs_frontend_stop_virtualcam()
    end
end

local function start_camera()
    obs.timer_remove(start_camera)
    if not launcher_active() then return end
    if not obs.obs_frontend_virtualcam_active() then
        obs.obs_frontend_start_virtualcam()
    end
    obs.timer_add(stop_if_released, 250)
end

function script_load(settings)
    local trigger = obs.obs_data_get_string(settings, "launcher_trigger")
    session_file = obs.obs_data_get_string(settings, "launcher_session")
    if session_file == "" or trigger == "" or not os.remove(trigger) then return end
    -- Give OBS and Camera Extensions time to initialize after loading the scene.
    obs.timer_add(start_camera, 3500)
end

function script_unload()
    obs.timer_remove(start_camera)
    obs.timer_remove(stop_if_released)
end
