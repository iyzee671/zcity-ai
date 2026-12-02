--[[
    ZCAI - Combat

    Responsibilities:
      - Weapon profile registration
      - Active weapon inspection
      - Weapon state tracking
      - Weapon change events
      - Shared combat interfaces

    Z-City-specific firing, reloading, aiming and
    weapon behavior will be integrated later.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("combat", {

    Priority = 60,

    Dependencies = {
        "gamemode_awareness",
        "bot_management",
        "perception",
        "decision_making"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.Combat = {}

        local API = framework.Combat

        API.WeaponProfiles = {}

        --------------------------------------------------
        -- REGISTER WEAPON PROFILE
        --------------------------------------------------

        function API.RegisterWeaponProfile(
            weaponClass,
            profile
        )
            if not isstring(weaponClass) or
                weaponClass == "" or
                not istable(profile) then

                return false
            end

            weaponClass = string.lower(weaponClass)

            if API.WeaponProfiles[weaponClass] then
                return false
            end

            profile.Class = weaponClass

            API.WeaponProfiles[weaponClass] = profile

            framework.Log(
                "[COMBAT] Registered weapon profile: " ..
                weaponClass
            )

            return true
        end

        --------------------------------------------------
        -- REPLACE WEAPON PROFILE
        --------------------------------------------------

        function API.SetWeaponProfile(
            weaponClass,
            profile
        )
            if not isstring(weaponClass) or
                weaponClass == "" or
                not istable(profile) then

                return false
            end

            weaponClass = string.lower(weaponClass)

            profile.Class = weaponClass

            API.WeaponProfiles[weaponClass] = profile

            return true
        end

        --------------------------------------------------
        -- REMOVE WEAPON PROFILE
        --------------------------------------------------

        function API.RemoveWeaponProfile(weaponClass)

            if not isstring(weaponClass) then
                return false
            end

            weaponClass = string.lower(weaponClass)

            if not API.WeaponProfiles[weaponClass] then
                return false
            end

            API.WeaponProfiles[weaponClass] = nil

            return true
        end

        --------------------------------------------------
        -- GET ACTIVE WEAPON
        --------------------------------------------------

        function API.GetActiveWeapon(bot)

            if not IsValid(bot) then
                return nil
            end

            local success, weapon = pcall(function()

                return bot:GetActiveWeapon()
            end)

            if not success or not IsValid(weapon) then
                return nil
            end

            return weapon
        end

        --------------------------------------------------
        -- GET WEAPON CLASS
        --------------------------------------------------

        function API.GetWeaponClass(weapon)

            if isstring(weapon) then

                return string.lower(weapon)
            end

            if not IsValid(weapon) then
                return nil
            end

            local success, class = pcall(function()

                return weapon:GetClass()
            end)

            if not success or not isstring(class) then
                return nil
            end

            return string.lower(class)
        end

        --------------------------------------------------
        -- GET WEAPON PROFILE
        --------------------------------------------------

        function API.GetWeaponProfile(weapon)

            local weaponClass =
                API.GetWeaponClass(weapon)

            if not weaponClass then
                return nil
            end

            return API.WeaponProfiles[weaponClass]
        end

        --------------------------------------------------
        -- GET WEAPON STATE
        --------------------------------------------------

        function API.GetWeaponState(bot)

            if not IsValid(bot) then
                return nil
            end

            local weapon = API.GetActiveWeapon(bot)

            if not IsValid(weapon) then

                return {

                    Weapon = nil,

                    Class = nil,

                    Profile = nil,

                    Clip = nil,

                    MaxClip = nil
                }
            end

            local class =
                API.GetWeaponClass(weapon)

            local profile =
                class and API.WeaponProfiles[class] or nil

            --------------------------------------------------
            -- AMMUNITION
            --------------------------------------------------

            local clip = nil

            local maxClip = nil

            if isfunction(weapon.Clip1) then

                local success, result = pcall(function()

                    return weapon:Clip1()
                end)

                if success and isnumber(result) then

                    clip = result
                end
            end

            if isfunction(weapon.GetMaxClip1) then

                local success, result = pcall(function()

                    return weapon:GetMaxClip1()
                end)

                if success and isnumber(result) then

                    maxClip = result
                end
            end

            return {

                Weapon = weapon,

                Class = class,

                Profile = profile,

                Clip = clip,

                MaxClip = maxClip
            }
        end

        --------------------------------------------------
        -- UPDATE WEAPON STATE
        --------------------------------------------------

        local function UpdateWeaponState(bot, state)

            if not istable(state.combat) then

                state.combat = {

                    ActiveWeapon = nil,

                    WeaponClass = nil,

                    WeaponProfile = nil,

                    LastWeaponCheck = 0
                }
            end

            local combatState = state.combat

            local weaponState =
                API.GetWeaponState(bot)

            local previousWeapon =
                combatState.ActiveWeapon

            local currentWeapon =
                weaponState and weaponState.Weapon or nil

            --------------------------------------------------
            -- WEAPON CHANGED
            --------------------------------------------------

            if previousWeapon ~= currentWeapon then

                combatState.ActiveWeapon = currentWeapon

                combatState.WeaponClass =
                    weaponState and weaponState.Class or nil

                combatState.WeaponProfile =
                    weaponState and weaponState.Profile or nil

                -- Send the event through the module pipeline.
                -- mode_runtime receives it after combat.

                framework.DispatchModuleEvent(
                    "OnBotWeaponChanged",
                    bot,
                    state,
                    previousWeapon,
                    currentWeapon,
                    weaponState
                )

            else

                combatState.WeaponClass =
                    weaponState and weaponState.Class or nil

                combatState.WeaponProfile =
                    weaponState and weaponState.Profile or nil
            end

            combatState.Clip =
                weaponState and weaponState.Clip or nil

            combatState.MaxClip =
                weaponState and weaponState.MaxClip or nil

            combatState.LastWeaponCheck =
                CurTime()

            return weaponState
        end

        --------------------------------------------------
        -- PUBLIC UPDATE
        --------------------------------------------------

        API.UpdateWeaponState = UpdateWeaponState

        --------------------------------------------------
        -- BOT CREATED
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)

            state.combat = {

                ActiveWeapon = nil,

                WeaponClass = nil,

                WeaponProfile = nil,

                Clip = nil,

                MaxClip = nil,

                LastWeaponCheck = 0
            }
        end

        --------------------------------------------------
        -- BOT SPAWN
        --------------------------------------------------

        self.OnBotSpawn = function(module, bot, state)

            state.combat = {

                ActiveWeapon = nil,

                WeaponClass = nil,

                WeaponProfile = nil,

                Clip = nil,

                MaxClip = nil,

                LastWeaponCheck = 0
            }
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            if not state.combat then
                return
            end

            state.combat.ActiveWeapon = nil

            state.combat.WeaponClass = nil

            state.combat.WeaponProfile = nil
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            if not CONFIG.CombatEnabled then
                return
            end

            if not istable(state.combat) then

                state.combat = {

                    ActiveWeapon = nil,

                    WeaponClass = nil,

                    WeaponProfile = nil,

                    Clip = nil,

                    MaxClip = nil,

                    LastWeaponCheck = 0
                }
            end

            local now = CurTime()

            local interval =
                tonumber(CONFIG.WeaponScanInterval) or 0.5

            if now - (state.combat.LastWeaponCheck or 0) <
                interval then

                return
            end

            UpdateWeaponState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[COMBAT] Shared combat framework initialized."
        )

        framework.Log(
            "[COMBAT] Weapon behavior enabled: " ..
            tostring(CONFIG.CombatEnabled)
        )

        return true
    end
})