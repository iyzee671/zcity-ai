--[[
    ZCAI - Framework Diagnostics
    Version: 1.0.0

    Responsibilities:
      - Report framework status
      - Report registered modules
      - Report registered adapters
      - Report registered behavior modes
      - Report context providers
      - Inspect standardized per-bot context

    Generic framework diagnostic tools.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("framework_diagnostics", {

    Priority = 5,

    Dependencies = {},

    Initialize = function(self, framework)

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[FRAMEWORK] " ..
                tostring(message)
            )
        end

        --------------------------------------------------
        -- FRAMEWORK STATUS COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_framework_status",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local status =
                    framework.GetFrameworkStatus()

                Log("========== FRAMEWORK STATUS ==========")

                Log(
                    "Version: " ..
                    tostring(status.Version)
                )

                Log(
                    "State schema: " ..
                    tostring(status.StateSchemaVersion)
                )

                Log(
                    "Bootstrap ready: " ..
                    tostring(status.Ready)
                )

                Log(
                    "Bootstrap loading: " ..
                    tostring(status.Loading)
                )

                Log(
                    "Active adapter: " ..
                    tostring(status.ActiveAdapter)
                )

                Log(
                    "Active behavior mode: " ..
                    tostring(status.ActiveMode)
                )

                Log(
                    "Managed bots: " ..
                    tostring(status.ManagedBots)
                )

                Log(
                    "Registered modules: " ..
                    tostring(status.RegisteredModules)
                )

                Log(
                    "Registered adapters: " ..
                    tostring(status.RegisteredAdapters)
                )

                Log(
                    "Registered behavior modes: " ..
                    tostring(status.RegisteredModes)
                )

                Log(
                    "Context providers: " ..
                    tostring(status.ContextProviders)
                )

                --------------------------------------------------
                -- MODULES
                --------------------------------------------------

                Log("----------------------------------------")

                Log("MODULES")

                for _, module in ipairs(
                    framework.GetRegisteredModules()
                ) do

                    Log(
                        "  " ..
                        module.ID ..
                        " | Initialized: " ..
                        tostring(module.Initialized) ..
                        " | Failed: " ..
                        tostring(module.Failed)
                    )
                end

                --------------------------------------------------
                -- ADAPTERS
                --------------------------------------------------

                Log("----------------------------------------")

                Log("ADAPTERS")

                for _, adapter in ipairs(
                    framework.GetRegisteredAdapters()
                ) do

                    Log(
                        "  " ..
                        adapter.ID ..
                        " | Initialized: " ..
                        tostring(adapter.Initialized) ..
                        " | Active: " ..
                        tostring(
                            framework.ActiveAdapterID == adapter.ID
                        )
                    )
                end

                --------------------------------------------------
                -- BEHAVIOR MODES
                --------------------------------------------------

                Log("----------------------------------------")

                Log("BEHAVIOR MODES")

                for _, mode in ipairs(
                    framework.GetRegisteredModes()
                ) do

                    Log(
                        "  " ..
                        mode.ID ..
                        " | Initialized: " ..
                        tostring(mode.Initialized) ..
                        " | Active: " ..
                        tostring(
                            framework.ActiveModeID == mode.ID
                        )
                    )
                end

                --------------------------------------------------
                -- CONTEXT PROVIDERS
                --------------------------------------------------

                Log("----------------------------------------")

                Log("CONTEXT PROVIDERS")

                for providerID, provider in pairs(
                    framework.ContextProviders
                ) do

                    Log(
                        "  " ..
                        providerID ..
                        " | Enabled: " ..
                        tostring(provider.Enabled) ..
                        " | Adapter: " ..
                        tostring(provider.AdapterID or "any") ..
                        " | Priority: " ..
                        tostring(provider.Priority)
                    )
                end

                Log("========================================")
            end
        )

        --------------------------------------------------
        -- BOT CONTEXT COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_context",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== BOT CONTEXT ==========")

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    local context =
                        framework.BuildContext(
                            bot,
                            state
                        )

                    if not istable(context) then

                        Log(
                            "Context construction failed for " ..
                            bot:Nick()
                        )

                        continue
                    end

                    --------------------------------------------------
                    -- BOT
                    --------------------------------------------------

                    Log("----------------------------------------")

                    Log(
                        "Bot: " ..
                        bot:Nick()
                    )

                    --------------------------------------------------
                    -- ADAPTER
                    --------------------------------------------------

                    Log(
                        "Adapter: " ..
                        tostring(context.AdapterID)
                    )

                    --------------------------------------------------
                    -- GAME
                    --------------------------------------------------

                    Log(
                        "Game ID: " ..
                        tostring(context.Game.ID)
                    )

                    Log(
                        "Source ID: " ..
                        tostring(context.Game.SourceID)
                    )

                    Log(
                        "Game name: " ..
                        tostring(context.Game.Name)
                    )

                    Log(
                        "Variant: " ..
                        tostring(context.Game.Variant)
                    )

                    Log(
                        "Game phase: " ..
                        tostring(context.Game.Phase)
                    )

                    Log(
                        "Round active: " ..
                        tostring(context.Game.RoundActive)
                    )

                    Log(
                        "Round token: " ..
                        tostring(context.Game.RoundToken)
                    )

                    --------------------------------------------------
                    -- ACTOR
                    --------------------------------------------------

                    Log(
                        "Actor state: " ..
                        tostring(context.Actor.State)
                    )

                    Log(
                        "Actor role: " ..
                        tostring(context.Actor.Role)
                    )

                    Log(
                        "Actor team: " ..
                        tostring(context.Actor.Team)
                    )

                    Log(
                        "Actor alive: " ..
                        tostring(context.Actor.IsAlive)
                    )

                    --------------------------------------------------
                    -- CAPABILITIES
                    --------------------------------------------------

                    Log("Capabilities:")

                    for capability, available in pairs(
                        context.Capabilities or {}
                    ) do

                        Log(
                            "  " ..
                            tostring(capability) ..
                            ": " ..
                            tostring(available)
                        )
                    end

                    --------------------------------------------------
                    -- STATE METADATA
                    --------------------------------------------------

                    Log(
                        "State schema: " ..
                        tostring(
                            state.core and
                            state.core.SchemaVersion
                        )
                    )

                    Log(
                        "Lifecycle status: " ..
                        tostring(
                            state.core and
                            state.core.Lifecycle and
                            state.core.Lifecycle.Status
                        )
                    )

                    Log(
                        "Lifecycle spawn count: " ..
                        tostring(
                            state.core and
                            state.core.Lifecycle and
                            state.core.Lifecycle.SpawnCount
                        )
                    )

                    Log(
                        "State adapter: " ..
                        tostring(
                            state.core and
                            state.core.Adapter and
                            state.core.Adapter.ID
                        )
                    )

                    Log("----------------------------------------")
                end

                Log("==================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[FRAMEWORK] Diagnostic module initialized."
        )

        return true
    end
})