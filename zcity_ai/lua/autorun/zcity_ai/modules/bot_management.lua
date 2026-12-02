--[[
    ZCAI - Bot Management

    Responsibilities:
      - Fake-client spawning
      - Bot state initialization
      - Initial spawning
      - Round-aware lifecycle
      - Death handling
      - Gamemode-controlled subsequent spawning
      - Fake/ragdoll detection
      - Fake/ragdoll recovery
      - Disconnection cleanup
      - Bot management commands

    Navigation and movement are delegated to locomotion.lua.
]]

if not SERVER then return end

ZCAI.RegisterModule("bot_management", {

    Priority = 20,

    Dependencies = {
        "gamemode_awareness"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.BotManagement =
            framework.BotManagement or {}

        local Management = framework.BotManagement

        --------------------------------------------------
        -- FAKE STATE DETECTION FIELDS
        --------------------------------------------------

        local FAKE_BOOLEAN_FIELDS = {
            "fake",
            "Fake",
            "faked",
            "Faked",
            "isFake",
            "isFaked",
            "ragdolled",
            "Ragdolled"
        }

        local FAKE_NETWORK_FIELDS = {
            "fake",
            "Fake",
            "faked",
            "Faked",
            "isFake",
            "isFaked",
            "ragdolled",
            "Ragdolled"
        }

        local FAKE_ENTITY_FIELDS = {
            "fakeRagdoll",
            "FakeRagdoll",
            "ragdoll",
            "Ragdoll"
        }

        --------------------------------------------------
        -- BOT COUNT
        --------------------------------------------------

        function Management.CountManagedBots()

            local count = 0

            for bot in pairs(framework.Bots) do

                if IsValid(bot) then
                    count = count + 1
                end
            end

            return count
        end

        --------------------------------------------------
        -- CREATE BASE BOT STATE
        --------------------------------------------------

        function Management.CreateBotState(bot)

            local now = CurTime()

            local state = {

                status = "initializing",

                --------------------------------------------------
                -- LIFECYCLE
                --------------------------------------------------

                hasEverBeenAlive = bot:Alive(),

                deadThisRound = false,

                nextInitialSpawn =
                    now + CONFIG.InitialSpawnDelay,

                --------------------------------------------------
                -- EXPLORATION
                --------------------------------------------------

                recentDestinations = {},

                --------------------------------------------------
                -- PROGRESS
                --------------------------------------------------

                lastProgressTime = now,

                progressSamplePosition = bot:GetPos(),

                progressSampleDistance = nil,

                progressSampleWaypoint = nil,

                nextProgressSample =
                    now + CONFIG.ProgressSampleInterval,

                nextDestinationAttempt = now + 2,

                --------------------------------------------------
                -- DIAGNOSTICS
                --------------------------------------------------

                lastThinkError = nil,

                lastThinkErrorAt = 0,

                --------------------------------------------------
                -- RECOVERY
                --------------------------------------------------

                fakeSince = nil,

                fakeRecoveryAttempts = 0,

                nextFakeAttempt = 0
            }

            return state
        end

        --------------------------------------------------
        -- FAKE / RAGDOLL DETECTION
        --------------------------------------------------

        function framework.IsFaked(bot)

            if not IsValid(bot) then
                return false
            end

            --------------------------------------------------
            -- OPTIONAL CUSTOM DETECTOR
            --------------------------------------------------

            if isfunction(CONFIG.FakeDetector) then

                local success, result = pcall(
                    CONFIG.FakeDetector,
                    bot
                )

                if success and isbool(result) then
                    return result
                end
            end

            --------------------------------------------------
            -- GAMEMODE METHODS
            --------------------------------------------------

            local methods = {
                "IsFaked",
                "IsFake",
                "IsRagdolled"
            }

            for _, methodName in ipairs(methods) do

                local method = bot[methodName]

                if isfunction(method) then

                    local success, result = pcall(
                        method,
                        bot
                    )

                    if success and result == true then
                        return true
                    end
                end
            end

            --------------------------------------------------
            -- BOOLEAN FIELDS
            --------------------------------------------------

            for _, field in ipairs(FAKE_BOOLEAN_FIELDS) do

                if bot[field] == true then
                    return true
                end
            end

            --------------------------------------------------
            -- NETWORK VARIABLES
            --------------------------------------------------

            for _, field in ipairs(FAKE_NETWORK_FIELDS) do

                local success, result = pcall(function()
                    return bot:GetNWBool(field, false)
                end)

                if success and result == true then
                    return true
                end

                if isfunction(bot.GetNetVar) then

                    local netSuccess, netResult = pcall(function()
                        return bot:GetNetVar(field)
                    end)

                    if netSuccess and netResult == true then
                        return true
                    end
                end
            end

            --------------------------------------------------
            -- RAGDOLL ENTITY REFERENCES
            --------------------------------------------------

            for _, field in ipairs(FAKE_ENTITY_FIELDS) do

                local entity = bot[field]

                if IsValid(entity) and
                    entity:GetClass() == "prop_ragdoll" then

                    return true
                end

                local success, networkEntity = pcall(function()
                    return bot:GetNWEntity(field)
                end)

                if success and
                    IsValid(networkEntity) and
                    networkEntity:GetClass() == "prop_ragdoll" then

                    return true
                end
            end

            return false
        end

        --------------------------------------------------
        -- EXECUTE FAKE COMMAND
        --------------------------------------------------

        function framework.ExecuteFakeCommand(bot)

            if not IsValid(bot) then
                return false
            end

            if not isfunction(concommand.Run) then

                framework.Log(
                    "concommand.Run unavailable."
                )

                return false
            end

            local success, executed = pcall(
                concommand.Run,
                bot,
                CONFIG.FakeCommand,
                {},
                ""
            )

            if not success then

                framework.Log(
                    "Fake command error: " ..
                    tostring(executed)
                )

                return false
            end

            if executed ~= true then

                framework.Log(
                    "Fake command '" ..
                    CONFIG.FakeCommand ..
                    "' is not registered."
                )

                return false
            end

            framework.Log(
                bot:Nick() ..
                " executed '" ..
                CONFIG.FakeCommand ..
                "'."
            )

            return true
        end

        --------------------------------------------------
        -- HANDLE FAKE / RAGDOLL RECOVERY
        --------------------------------------------------

        function framework.HandleFakeRecovery(bot, state)

            if not framework.IsFaked(bot) then

                if state.fakeSince then

                    framework.Log(
                        bot:Nick() ..
                        " recovered from ragdoll."
                    )

                    state.fakeSince = nil

                    state.fakeRecoveryAttempts = 0

                    state.nextFakeAttempt = 0

                    state.status = "searching"

                    state.lastProgressTime = CurTime()

                    state.nextDestinationAttempt =
                        CurTime() + 1

                    framework.DispatchModuleEvent(
                        "OnBotRecovered",
                        bot,
                        state
                    )
                end

                return false
            end

            --------------------------------------------------
            -- ENTERED RAGDOLL
            --------------------------------------------------

            if not state.fakeSince then

                state.fakeSince = CurTime()

                state.fakeRecoveryAttempts = 0

                state.nextFakeAttempt = 0

                framework.Log(
                    bot:Nick() ..
                    " entered fake/ragdoll state."
                )

                framework.DispatchModuleEvent(
                    "OnBotRagdollStart",
                    bot,
                    state
                )
            end

            state.status = "ragdolled"

            --------------------------------------------------
            -- RECOVERY DELAY
            --------------------------------------------------

            local now = CurTime()

            if now - state.fakeSince <
                CONFIG.FakeRecoveryDelay then

                return true
            end

            if now < (state.nextFakeAttempt or 0) then
                return true
            end

            --------------------------------------------------
            -- ATTEMPT LIMIT
            --------------------------------------------------

            if state.fakeRecoveryAttempts >=
                CONFIG.FakeRecoveryMaxAttempts then

                state.status =
                    "ragdolled - recovery limit reached"

                return true
            end

            --------------------------------------------------
            -- ATTEMPT RECOVERY
            --------------------------------------------------

            state.fakeRecoveryAttempts =
                state.fakeRecoveryAttempts + 1

            state.nextFakeAttempt =
                now + CONFIG.FakeRecoveryRetryDelay

            framework.Log(
                bot:Nick() ..
                ": attempting recovery (" ..
                state.fakeRecoveryAttempts ..
                "/" ..
                CONFIG.FakeRecoveryMaxAttempts ..
                ")."
            )

            local success =
                framework.ExecuteFakeCommand(bot)

            if success then

                state.status = "attempting recovery"

            else

                state.status = "ragdolled - recovery failed"
            end

            return true
        end

        --------------------------------------------------
        -- INITIAL SPAWN
        --------------------------------------------------

        local function TryInitialSpawn(bot, state)

            if state.hasEverBeenAlive or state.deadThisRound then
                return
            end

            if CurTime() < state.nextInitialSpawn then
                return
            end

            state.nextInitialSpawn =
                CurTime() + CONFIG.InitialSpawnRetryInterval

            if not framework.IsRoundActive() then

                state.status = "waiting for active round"

                return
            end

            --------------------------------------------------
            -- GAMEMODE SPAWN PERMISSION
            --------------------------------------------------

            if isfunction(bot.CanSpawn) then

                local success, allowed = pcall(function()
                    return bot:CanSpawn()
                end)

                if not success or allowed ~= true then

                    state.status = "waiting for gamemode spawn"

                    return
                end
            end

            --------------------------------------------------
            -- INITIAL SPAWN ONLY
            --------------------------------------------------

            framework.Log(
                "Attempting initial spawn for " ..
                bot:Nick()
            )

            local success, err = pcall(function()
                bot:Spawn()
            end)

            if not success then

                framework.Log(
                    "Initial spawn error: " ..
                    tostring(err)
                )

                return
            end

            if bot:Alive() then

                state.hasEverBeenAlive = true

                state.status = "searching"

                framework.Log(
                    bot:Nick() ..
                    " spawned successfully."
                )
            end
        end

        --------------------------------------------------
        -- SPAWN BOT
        --------------------------------------------------

        function Management.SpawnBot(name)

            if game.SinglePlayer() then

                framework.Log(
                    "Fake clients cannot be created in singleplayer."
                )

                return nil
            end

            if player.GetCount() >= game.MaxPlayers() then

                framework.Log("No available player slots.")

                return nil
            end

            if Management.CountManagedBots() >=
                CONFIG.MaxBots then

                framework.Log(
                    "Maximum managed bot count reached."
                )

                return nil
            end

            name = name or "ZCAI_Test"

            local bot = player.CreateNextBot(name)

            if not IsValid(bot) then

                framework.Log(
                    "Failed to create fake client."
                )

                return nil
            end

            local state =
                Management.CreateBotState(bot)

            framework.Bots[bot] = state

            framework.DispatchModuleEvent(
                "OnBotCreated",
                bot,
                state
            )

            framework.Log(
                "Created fake client: " ..
                bot:Nick()
            )

            return bot
        end

        --------------------------------------------------
        -- REMOVE ALL MANAGED BOTS
        --------------------------------------------------

        function Management.RemoveAllBots()

            local removed = 0

            for bot in pairs(framework.Bots) do

                if IsValid(bot) then

                    framework.DispatchModuleEvent(
                        "OnBotRemoved",
                        bot,
                        framework.Bots[bot]
                    )

                    bot:Kick("ZCAI bot removed")

                    removed = removed + 1
                end

                framework.Bots[bot] = nil
            end

            framework.Log(
                "Removed " ..
                removed ..
                " managed bot(s)."
            )

            return removed
        end

        --------------------------------------------------
        -- MAIN BOT THINKING TIMER
        --------------------------------------------------

        timer.Remove("ZCAI.MainThink")

        timer.Create(
            "ZCAI.MainThink",
            CONFIG.ThinkInterval,
            0,
            function()

                for bot, state in pairs(framework.Bots) do

                    --------------------------------------------------
                    -- INVALID BOT
                    --------------------------------------------------

                    if not IsValid(bot) then

                        framework.Bots[bot] = nil

                        continue
                    end

                    --------------------------------------------------
                    -- PROTECTED BOT THINK
                    --------------------------------------------------

                    local success, err = pcall(function()

                        --------------------------------------------------
                        -- DEATH / INITIAL SPAWN
                        --------------------------------------------------

                        if not bot:Alive() then

                            if state.hasEverBeenAlive or
                                state.deadThisRound then

                                state.status =
                                    "dead - waiting for next round"

                            else

                                TryInitialSpawn(
                                    bot,
                                    state
                                )
                            end

                            return
                        end

                        state.hasEverBeenAlive = true

                        --------------------------------------------------
                        -- RAGDOLL RECOVERY
                        --------------------------------------------------

                        if framework.HandleFakeRecovery(
                            bot,
                            state
                        ) then

                            return
                        end

                        --------------------------------------------------
                        -- ROUND HANDLING
                        --------------------------------------------------

                        if not framework.IsRoundActive() then

                            if state.status ~= "waiting for active round" then

                                framework.DispatchModuleEvent(
                                    "OnBotRoundInactive",
                                    bot,
                                    state
                                )
                            end

                            state.status =
                                "waiting for active round"

                            return
                        end

                        if state.status == "waiting for active round" then

                            state.status = "searching"

                            state.nextDestinationAttempt =
                                CurTime() + 0.5

                            framework.DispatchModuleEvent(
                                "OnBotRoundActive",
                                bot,
                                state
                            )
                        end

                        --------------------------------------------------
                        -- MODULE THINKING
                        --------------------------------------------------

                        framework.DispatchModuleEvent(
                            "OnBotThink",
                            bot,
                            state
                        )
                    end)

                    --------------------------------------------------
                    -- THINK ERROR LOGGING
                    --------------------------------------------------

                    if not success then

                        local now = CurTime()

                        if state.lastThinkError ~= tostring(err) or
                            now - state.lastThinkErrorAt >= 5 then

                            framework.Log(
                                "Think error (" ..
                                bot:Nick() ..
                                "): " ..
                                tostring(err)
                            )

                            state.lastThinkError = tostring(err)

                            state.lastThinkErrorAt = now
                        end
                    end
                end
            end
        )

        --------------------------------------------------
        -- PLAYER DEATH
        --------------------------------------------------

        hook.Add(
            "PlayerDeath",
            "ZCAI.BotManagement.PlayerDeath",
            function(ply)

                local state = framework.Bots[ply]

                if not state then
                    return
                end

                state.deadThisRound = true

                state.hasEverBeenAlive = true

                state.status = "dead"

                state.fakeSince = nil

                state.fakeRecoveryAttempts = 0

                state.nextFakeAttempt = 0

                framework.DispatchModuleEvent(
                    "OnBotDeath",
                    ply,
                    state
                )

                framework.Log(
                    ply:Nick() ..
                    " died. Waiting for the next legitimate spawn."
                )
            end
        )

        --------------------------------------------------
        -- PLAYER SPAWN
        --------------------------------------------------

        hook.Add(
            "PlayerSpawn",
            "ZCAI.BotManagement.PlayerSpawn",
            function(ply)

                local state = framework.Bots[ply]

                if not state then
                    return
                end

                -- Subsequent spawning belongs to the gamemode.
                -- This hook only observes legitimate spawning.

                state.deadThisRound = false

                state.hasEverBeenAlive = true

                state.fakeSince = nil

                state.fakeRecoveryAttempts = 0

                state.nextFakeAttempt = 0

                state.status = "waiting for active round"

                state.lastProgressTime = CurTime()

                state.nextDestinationAttempt =
                    CurTime() + 2

                framework.DispatchModuleEvent(
                    "OnBotSpawn",
                    ply,
                    state
                )

                framework.Log(
                    ply:Nick() ..
                    " spawned through the gamemode."
                )
            end
        )

        --------------------------------------------------
        -- DISCONNECTION CLEANUP
        --------------------------------------------------

        hook.Add(
            "PlayerDisconnected",
            "ZCAI.BotManagement.Disconnect",
            function(ply)

                local state = framework.Bots[ply]

                if not state then
                    return
                end

                framework.DispatchModuleEvent(
                    "OnBotRemoved",
                    ply,
                    state
                )

                framework.Bots[ply] = nil

                framework.Log(
                    "Cleaned up disconnected bot."
                )
            end
        )

        --------------------------------------------------
        -- COMMAND: SPAWN
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_spawn",
            function(ply, cmd, args)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local name = table.concat(args or {}, " ")

                if name == "" then
                    name = "ZCAI_Test"
                end

                Management.SpawnBot(name)
            end
        )

        --------------------------------------------------
        -- COMMAND: REMOVE
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_remove",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Management.RemoveAllBots()
            end
        )

        --------------------------------------------------
        -- COMMAND: STATUS
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_status",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                framework.Log("========== ZCAI STATUS ==========")

                local count = 0

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    count = count + 1

                    framework.Log("Name: " .. bot:Nick())

                    framework.Log("Alive: " .. tostring(bot:Alive()))

                    framework.Log("State: " .. tostring(state.status))

                    framework.Log(
                        "Fake detected: " ..
                        tostring(framework.IsFaked(bot))
                    )

                    framework.Log(
                        "Fake recovery attempts: " ..
                        tostring(state.fakeRecoveryAttempts)
                    )

                    framework.Log(
                        "Recent destinations: " ..
                        tostring(#(state.recentDestinations or {}))
                    )

                    if framework.Locomotion and
                        isfunction(framework.Locomotion.PrintStatus) then

                        framework.Locomotion.PrintStatus(
                            bot,
                            state,
                            framework.Log
                        )
                    end

                    if framework.Perception and
                        isfunction(framework.Perception.PrintStatus) then

                        framework.Perception.PrintStatus(
                            bot,
                            state,
                            framework.Log
                        )
                    end

                    if framework.Decision and
                        isfunction(framework.Decision.PrintStatus) then

                        framework.Decision.PrintStatus(
                            bot,
                            state,
                            framework.Log
                        )
                    end

                    framework.Log("--------------------------------")
                end

                framework.Log("Managed bots: " .. count)

                framework.Log(
                    "Navmesh loaded: " ..
                    tostring(navmesh.IsLoaded())
                )

                if navmesh.IsLoaded() then

                    framework.Log(
                        "Navmesh areas: " ..
                        #navmesh.GetAllNavAreas()
                    )
                end

                framework.Log(
                    "Round active: " ..
                    tostring(framework.IsRoundActive())
                )

                if istable(zb) then

                    framework.Log(
                        "Z-City round state: " ..
                        tostring(zb.ROUND_STATE)
                    )
                end

                framework.Log("================================")
            end
        )

        --------------------------------------------------
        -- COMMAND: ROUND GATE
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_roundgate",
            function(ply, cmd, args)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local value = tonumber(args[1] or "")

                if value == nil then

                    framework.Log(
                        "Round gate: " ..
                        tostring(CONFIG.RespectRoundState)
                    )

                    return
                end

                CONFIG.RespectRoundState = value ~= 0

                framework.Log(
                    "Round gate: " ..
                    tostring(CONFIG.RespectRoundState)
                )
            end
        )

        --------------------------------------------------
        -- COMMAND: MANUAL RECOVERY
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_recover",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    if not framework.IsFaked(bot) then

                        framework.Log(
                            bot:Nick() ..
                            " isn't ragdolled."
                        )

                        continue
                    end

                    framework.Log(
                        "Manual recovery requested for " ..
                        bot:Nick()
                    )

                    framework.ExecuteFakeCommand(bot)

                    state.fakeRecoveryAttempts =
                        state.fakeRecoveryAttempts + 1

                    state.nextFakeAttempt =
                        CurTime() + CONFIG.FakeRecoveryRetryDelay
                end
            end
        )

        --------------------------------------------------
        -- COMMAND: FAKE PROBE
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_probe",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                framework.Log(
                    "========== ZCAI FAKE PROBE =========="
                )

                local registered =
                    concommand.GetTable()[
                        string.lower(CONFIG.FakeCommand)
                    ]

                framework.Log(
                    "Fake callback registered: " ..
                    tostring(isfunction(registered))
                )

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    framework.Log("Bot: " .. bot:Nick())

                    framework.Log(
                        "Alive: " .. tostring(bot:Alive())
                    )

                    framework.Log(
                        "Detected fake: " ..
                        tostring(framework.IsFaked(bot))
                    )

                    framework.Log(
                        "Move type: " ..
                        tostring(bot:GetMoveType())
                    )

                    for _, key in ipairs(FAKE_BOOLEAN_FIELDS) do

                        framework.Log(
                            "Field [" ..
                            key ..
                            "]: " ..
                            tostring(bot[key])
                        )
                    end

                    for _, key in ipairs(FAKE_NETWORK_FIELDS) do

                        local success, value = pcall(function()
                            return bot:GetNWBool(key, false)
                        end)

                        if success then

                            framework.Log(
                                "NWBool [" ..
                                key ..
                                "]: " ..
                                tostring(value)
                            )
                        end

                        if isfunction(bot.GetNetVar) then

                            local netSuccess, netValue = pcall(function()
                                return bot:GetNetVar(key)
                            end)

                            if netSuccess then

                                framework.Log(
                                    "NetVar [" ..
                                    key ..
                                    "]: " ..
                                    tostring(netValue)
                                )
                            end
                        end
                    end

                    for _, key in ipairs(FAKE_ENTITY_FIELDS) do

                        framework.Log(
                            "Ragdoll [" ..
                            key ..
                            "]: " ..
                            tostring(bot[key])
                        )
                    end

                    framework.Log("--------------------------------")
                end

                framework.Log(
                    "====================================="
                )
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[BOT MANAGEMENT] Initialized."
        )

        framework.Log(
            "[BOT MANAGEMENT] Maximum bots: " ..
            tostring(CONFIG.MaxBots)
        )

        framework.Log(
            "[BOT MANAGEMENT] Autonomous respawning: disabled."
        )

        return true
    end
})