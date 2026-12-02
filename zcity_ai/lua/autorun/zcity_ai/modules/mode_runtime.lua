--[[
    ZCAI - Mode Runtime
    Version: 1.0.0

    Responsibilities:
      - Forward bot lifecycle events to the active behavior mode
      - Forward per-bot thinking events
      - Forward weapon change events
      - Build standardized bot context
      - Expose generic navigation information
      - Expose generic component state
      - Provide event diagnostics

    Mode callback signature:

      function(self, context, bot, state, ...)

    This module is independent of any specific gamemode.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("mode_runtime", {

    Priority = 90,

    Dependencies = {
        "bot_management",
        "locomotion",
        "perception",
        "decision_making",
        "combat"
    },

    Initialize = function(self, framework)

        framework.ModeRuntime = {}

        local API = framework.ModeRuntime

        API.EventStatistics = {}

        API.TotalDispatches = 0

        API.TotalErrors = 0

        --------------------------------------------------
        -- EVENT STATISTICS
        --------------------------------------------------

        local function RecordEvent(
            eventName,
            succeeded
        )
            local statistics =
                API.EventStatistics[eventName]

            if not statistics then

                statistics = {

                    Calls = 0,

                    Errors = 0,

                    LastCall = 0
                }

                API.EventStatistics[eventName] =
                    statistics
            end

            statistics.Calls =
                statistics.Calls + 1

            statistics.LastCall =
                CurTime()

            API.TotalDispatches =
                API.TotalDispatches + 1

            if not succeeded then

                statistics.Errors =
                    statistics.Errors + 1

                API.TotalErrors =
                    API.TotalErrors + 1
            end
        end

        --------------------------------------------------
        -- BUILD BOT CONTEXT
        --------------------------------------------------

        function API.BuildContext(bot, state)

            local context =
                framework.BuildContext(
                    bot,
                    state
                )

            if not istable(context) then
                return nil
            end

            --------------------------------------------------
            -- BOT REFERENCES
            --------------------------------------------------

            context.Bot = bot

            context.BotState = state

            --------------------------------------------------
            -- STANDARD COMPONENTS
            --------------------------------------------------

            context.Perception =
                state and state.perception or nil

            context.Memory =
                state and state.memory or nil

            context.Decision =
                state and state.decision or nil

            context.Combat =
                state and state.combat or nil

            --------------------------------------------------
            -- GENERIC KNOWLEDGE / BEHAVIOR
            --------------------------------------------------

            context.Knowledge =
                state and (
                    state.knowledge or
                    state.homicideKnowledge
                ) or nil

            context.BehaviorState =
                state and (
                    state.behavior or
                    state.homicideBehavior
                ) or nil

            -- Compatibility aliases for existing mode code.

            context.HomicideKnowledge =
                state and state.homicideKnowledge or nil

            context.HomicideBehavior =
                state and state.homicideBehavior or nil

            context.HomicideNavigation =
                state and state.homicideNavigation or nil

            --------------------------------------------------
            -- NAVIGATION CONTEXT
            --------------------------------------------------

            context.Navigation = {

                Status =
                    state and state.status or nil,

                HasRoute =
                    state and state.hasRoute or false,

                Destination =
                    state and state.destination or nil,

                RequestedDestination =
                    state and state.requestedDestination or nil,

                WaypointIndex =
                    state and state.waypointIndex or nil,

                WaypointCount =
                    state and
                    state.waypoints and
                    #state.waypoints or
                    0,

                DetourTarget =
                    state and state.detourTarget or nil,

                HomicideGoal =
                    state and state.homicideNavigation or nil
            }

            --------------------------------------------------
            -- FRAMEWORK API SHORTCUTS
            --------------------------------------------------

            context.GetRelationship = function(target)

                return framework.GetRelationship(
                    bot,
                    target
                )
            end

            context.GetKnownPlayerRole = function(target)

                return framework.GetKnownPlayerRole(
                    bot,
                    target
                )
            end

            context.CanAct = function()

                return framework.CanBotAct(bot)
            end

            --------------------------------------------------
            -- ADAPTER INFORMATION
            --------------------------------------------------

            context.Adapter = {

                ID = framework.ActiveAdapterID,

                Definition =
                    framework.GetActiveAdapter()
            }

            return context
        end

        --------------------------------------------------
        -- DISPATCH BOT EVENT
        --------------------------------------------------

        function API.DispatchBotEvent(
            eventName,
            bot,
            state,
            ...
        )
            if not isstring(eventName) then
                return false
            end

            --------------------------------------------------
            -- ACTIVE BEHAVIOR MODE
            --------------------------------------------------

            local mode =
                framework.GetActiveMode()

            if not mode or
                not mode.Initialized or
                mode.Failed then

                return false
            end

            --------------------------------------------------
            -- CALLBACK
            --------------------------------------------------

            local callback =
                mode[eventName]

            if not isfunction(callback) then
                return false
            end

            --------------------------------------------------
            -- BUILD CONTEXT
            --------------------------------------------------

            local context =
                API.BuildContext(
                    bot,
                    state
                )

            if not context then
                return false
            end

            --------------------------------------------------
            -- EXECUTE CALLBACK
            --------------------------------------------------

            local success, result =
                framework.SafeCall(
                    callback,
                    mode,
                    context,
                    bot,
                    state,
                    ...
                )

            RecordEvent(
                eventName,
                success
            )

            return success, result
        end

        --------------------------------------------------
        -- EVENT FORWARDER
        --------------------------------------------------

        local forwardedEvents = {

            "OnBotCreated",

            "OnBotSpawn",

            "OnBotDeath",

            "OnBotRemoved",

            "OnBotRagdollStart",

            "OnBotRecovered",

            "OnBotRoundInactive",

            "OnBotRoundActive",

            "OnBotThink",

            "OnBotWeaponChanged"
        }

        for _, eventName in ipairs(forwardedEvents) do

            local currentEvent =
                eventName

            self[currentEvent] = function(
                module,
                bot,
                state,
                ...
            )
                API.DispatchBotEvent(
                    currentEvent,
                    bot,
                    state,
                    ...
                )
            end
        end

        --------------------------------------------------
        -- MODULE STATUS
        --------------------------------------------------

        function API.GetStatus()

            return {

                ActiveMode =
                    framework.ActiveModeID,

                ActiveAdapter =
                    framework.ActiveAdapterID,

                TotalDispatches =
                    API.TotalDispatches,

                TotalErrors =
                    API.TotalErrors,

                EventStatistics =
                    API.EventStatistics
            }
        end

        --------------------------------------------------
        -- DIAGNOSTIC COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_mode_status",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local mode =
                    framework.GetActiveMode()

                framework.Log(
                    "========== ZCAI MODE RUNTIME =========="
                )

                framework.Log(
                    "Active adapter: " ..
                    tostring(framework.ActiveAdapterID)
                )

                framework.Log(
                    "Active behavior mode: " ..
                    tostring(framework.ActiveModeID)
                )

                framework.Log(
                    "Mode initialized: " ..
                    tostring(
                        mode and mode.Initialized or false
                    )
                )

                framework.Log(
                    "Total event dispatches: " ..
                    API.TotalDispatches
                )

                framework.Log(
                    "Total callback errors: " ..
                    API.TotalErrors
                )

                --------------------------------------------------
                -- CALLBACK AVAILABILITY
                --------------------------------------------------

                if mode then

                    framework.Log(
                        "Mode callbacks:"
                    )

                    for _, eventName in ipairs(forwardedEvents) do

                        framework.Log(
                            "  " ..
                            eventName ..
                            ": " ..
                            tostring(
                                isfunction(mode[eventName])
                            )
                        )
                    end
                end

                --------------------------------------------------
                -- EVENT STATISTICS
                --------------------------------------------------

                framework.Log(
                    "Event statistics:"
                )

                for eventName, statistics in pairs(
                    API.EventStatistics
                ) do

                    framework.Log(
                        "  " ..
                        eventName ..
                        " | Calls: " ..
                        statistics.Calls ..
                        " | Errors: " ..
                        statistics.Errors
                    )
                end

                framework.Log(
                    "========================================"
                )
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[MODE RUNTIME] Generic behavior event bridge initialized."
        )

        framework.Log(
            "[MODE RUNTIME] Registered event forwarders: " ..
            #forwardedEvents
        )

        framework.Log(
            "[MODE RUNTIME] Standardized context enabled."
        )

        return true
    end
})