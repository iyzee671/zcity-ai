--[[
    ZCAI - Core Framework
    Version: 1.0.0

    Responsibilities:
      - Shared configuration
      - Standardized bot state
      - Context construction
      - Context provider registry
      - Adapter access
      - Generic player and relationship queries
      - Generic action permission
      - Round-state interface
      - Generic lifecycle tracking
      - Shared logging
      - Safe callback execution

    Server-side only.
]]

if not SERVER then return end

ZCAI = ZCAI or {}

--------------------------------------------------
-- FRAMEWORK STATE
--------------------------------------------------

ZCAI.Config = ZCAI.Config or {}

ZCAI.Bots = ZCAI.Bots or {}

ZCAI.ContextProviders =
    ZCAI.ContextProviders or {}

local CONFIG = ZCAI.Config

ZCAI.Version = "1.0.0"

ZCAI.StateSchemaVersion = 1

--------------------------------------------------
-- DEFAULT CONFIGURATION
--------------------------------------------------

local defaults = {

    --------------------------------------------------
    -- BOT MANAGEMENT
    --------------------------------------------------

    MaxBots = 5,

    ThinkInterval = 0.20,

    --------------------------------------------------
    -- ADAPTER DETECTION
    --------------------------------------------------

    AdapterDetectionInterval = 1,

    --------------------------------------------------
    -- NAVIGATION
    --------------------------------------------------

    DestinationAttempts = 48,

    DestinationRetryInterval = 3,

    MinDestinationDistance = 450,

    WaypointTolerance = 42,

    CenterTolerance = 72,

    GoalTolerance = 70,

    --------------------------------------------------
    -- EXPLORATION
    --------------------------------------------------

    DestinationMemorySize = 10,

    DestinationAvoidDistance = 650,

    --------------------------------------------------
    -- A*
    --------------------------------------------------

    HeightChangePenalty = 0.35,

    MaxAStarExpansions = 10000,

    --------------------------------------------------
    -- MOVEMENT
    --------------------------------------------------

    MovementSpeed = nil,

    MaxMovementSpeed = 200,

    TurnRate = 420,

    StopTurningAngle = 165,

    MinimumTurningSpeedMultiplier = 0.35,

    MovementYawOffset = 0,

    --------------------------------------------------
    -- COLLISION DETECTION
    --------------------------------------------------

    SteeringCheckInterval = 0.18,

    MaxWaypointSkip = 5,

    HullHeight = 72,

    HullWidth = 16,

    --------------------------------------------------
    -- LOCAL OBSTACLE AVOIDANCE
    --------------------------------------------------

    DetourSamples = 16,

    DetourArrivalDistance = 48,

    DetourDuration = 6,

    --------------------------------------------------
    -- FORWARD-CONSTRAINED DETOURS
    --------------------------------------------------

    DetourForwardDotThreshold = 0,

    DetourRetryCooldown = 0.85,

    ObstacleConfirmationTime = 0.35,

    DetourInvalidGracePeriod = 0.4,

    DetourPartialFallbackDelay = 1.2,

    DetourEmergencyRecoveryDelay = 3,

    --------------------------------------------------
    -- OBSTACLE RECOVERY
    --------------------------------------------------

    ObstacleRepathDelay = 7,

    BlockedRouteRetryCooldown = 2,

    --------------------------------------------------
    -- PROGRESS MONITORING
    --------------------------------------------------

    ProgressSampleInterval = 1.25,

    MinimumProgressDistance = 18,

    StuckTimeout = 5,

    RouteRetryCooldown = 1.5,

    --------------------------------------------------
    -- FAKE / RAGDOLL RECOVERY
    --------------------------------------------------

    FakeCommand = "fake",

    FakeRecoveryDelay = 3,

    FakeRecoveryRetryDelay = 8,

    FakeRecoveryMaxAttempts = 3,

    --------------------------------------------------
    -- ROUND HANDLING
    --------------------------------------------------

    RespectRoundState = true,

    -- When stock Sandbox is running without a Z-City round mode,
    -- use the neutral Sandbox behavior profile.
    SandboxDefaultEnabled = true,

    --------------------------------------------------
    -- INITIAL SPAWNING
    --------------------------------------------------

    InitialSpawnDelay = 2,

    InitialSpawnRetryInterval = 5,

    --------------------------------------------------
    -- PERCEPTION
    --------------------------------------------------

    PerceptionEnabled = true,

    PerceptionInterval = 0.5,

    PerceptionRadius = 1600,

    PerceptionMemoryDuration = 15,

    PerceptionLineOfSight = true,

    --------------------------------------------------
    -- DECISION MAKING
    --------------------------------------------------

    DecisionEnabled = true,

    DecisionInterval = 0.25,

    --------------------------------------------------
    -- COMBAT
    --------------------------------------------------

    CombatEnabled = false,

    WeaponScanInterval = 0.5,

    --------------------------------------------------
    -- LEGACY ADAPTER OVERRIDES
    --------------------------------------------------

    ModeDetector = nil,

    RoleDetector = nil,

    TeamDetector = nil,

    PlayerStateDetector = nil,

    ObjectiveDetector = nil,

    RelationshipDetector = nil,

    FakeDetector = nil,

    --------------------------------------------------
    -- DEBUGGING
    --------------------------------------------------

    Debug = false
}

--------------------------------------------------
-- APPLY DEFAULTS
--------------------------------------------------

for key, value in pairs(defaults) do

    if CONFIG[key] == nil then
        CONFIG[key] = value
    end
end

--------------------------------------------------
-- LOGGING
--------------------------------------------------

function ZCAI.Log(message)

    print(
        "[ZCAI] " ..
        tostring(message)
    )
end

--------------------------------------------------
-- DEBUG LOGGING
--------------------------------------------------

function ZCAI.DebugLog(message)

    if not CONFIG.Debug then
        return
    end

    ZCAI.Log(
        "[DEBUG] " ..
        tostring(message)
    )
end

--------------------------------------------------
-- SAFE FUNCTION EXECUTION
--------------------------------------------------

function ZCAI.SafeCall(callback, ...)

    if not isfunction(callback) then
        return false, "callback is not a function"
    end

    local success, a, b, c, d = pcall(
        callback,
        ...
    )

    if not success then

        ZCAI.Log(
            "Protected callback error: " ..
            tostring(a)
        )

        return false, a
    end

    return true, a, b, c, d
end

--------------------------------------------------
-- AUTHORIZATION
--------------------------------------------------

function ZCAI.IsAuthorized(ply)

    return not IsValid(ply) or
        ply:IsAdmin()
end

--------------------------------------------------
-- BOT STATE ACCESS
--------------------------------------------------

function ZCAI.GetBotState(bot)

    if not IsValid(bot) then
        return nil
    end

    return ZCAI.Bots[bot]
end

--------------------------------------------------
-- GENERIC BOT STATE METADATA
--------------------------------------------------

function ZCAI.EnsureBotState(bot, state)

    if not IsValid(bot) or not istable(state) then
        return nil
    end

    local now = CurTime()

    if not istable(state.core) then

        state.core = {

            SchemaVersion = ZCAI.StateSchemaVersion,

            CreatedAt = now,

            LastUpdated = now,

            EntityIndex = bot:EntIndex(),

            Lifecycle = {

                CreatedAt = now,

                LastSpawned = nil,

                SpawnCount = 0,

                HasEverBeenAlive = bot:Alive(),

                DeadThisRound = false,

                Status = state.status or "initializing"
            },

            Adapter = {

                ID = nil,

                LastContextUpdate = 0
            },

            Diagnostics = {

                LastContextError = nil,

                LastAdapterError = nil
            }
        }

    else

        local metadata = state.core

        metadata.SchemaVersion =
            ZCAI.StateSchemaVersion

        metadata.LastUpdated = now

        metadata.EntityIndex =
            bot:EntIndex()

        metadata.Lifecycle =
            metadata.Lifecycle or {}

        metadata.Adapter =
            metadata.Adapter or {}

        metadata.Diagnostics =
            metadata.Diagnostics or {}
    end

    --------------------------------------------------
    -- SYNCHRONIZE LIFECYCLE STATUS
    --------------------------------------------------

    if state.status ~= nil then

        state.core.Lifecycle.Status =
            state.status
    end

    if bot:Alive() then

        state.core.Lifecycle.HasEverBeenAlive = true
    end

    --------------------------------------------------
    -- SYNCHRONIZE ACTIVE ADAPTER
    --------------------------------------------------

    state.core.Adapter.ID =
        ZCAI.ActiveAdapterID

    return state
end

--------------------------------------------------
-- CREATE STANDARD BOT STATE
--------------------------------------------------

function ZCAI.CreateBotState(bot)

    if not IsValid(bot) then
        return nil
    end

    local now = CurTime()

    local state = {

        status = "initializing",

        core = {

            SchemaVersion = ZCAI.StateSchemaVersion,

            CreatedAt = now,

            LastUpdated = now,

            EntityIndex = bot:EntIndex(),

            Lifecycle = {

                CreatedAt = now,

                LastSpawned = nil,

                SpawnCount = 0,

                HasEverBeenAlive = bot:Alive(),

                DeadThisRound = false,

                Status = "initializing"
            },

            Adapter = {

                ID = nil,

                LastContextUpdate = 0
            },

            Diagnostics = {

                LastContextError = nil,

                LastAdapterError = nil
            }
        }
    }

    return state
end

--------------------------------------------------
-- BOT LIFECYCLE EVENT TRACKING
--------------------------------------------------

function ZCAI.UpdateBotLifecycle(
    bot,
    state,
    eventName
)
    if not IsValid(bot) or
        not istable(state) or
        not isstring(eventName) then

        return false
    end

    ZCAI.EnsureBotState(
        bot,
        state
    )

    local lifecycle =
        state.core.Lifecycle

    local now = CurTime()

    --------------------------------------------------
    -- CREATED
    --------------------------------------------------

    if eventName == "OnBotCreated" then

        lifecycle.CreatedAt = now

        lifecycle.Status = "initializing"

        lifecycle.HasEverBeenAlive =
            bot:Alive()

    --------------------------------------------------
    -- SPAWNED
    --------------------------------------------------

    elseif eventName == "OnBotSpawn" then

        lifecycle.LastSpawned = now

        lifecycle.SpawnCount =
            (lifecycle.SpawnCount or 0) + 1

        lifecycle.HasEverBeenAlive = true

        lifecycle.DeadThisRound = false

        lifecycle.Status = "alive"

    --------------------------------------------------
    -- DIED
    --------------------------------------------------

    elseif eventName == "OnBotDeath" then

        lifecycle.DeadThisRound = true

        lifecycle.Status = "dead"

    --------------------------------------------------
    -- RAGDOLL
    --------------------------------------------------

    elseif eventName == "OnBotRagdollStart" then

        lifecycle.Status = "ragdolled"

    --------------------------------------------------
    -- RECOVERED
    --------------------------------------------------

    elseif eventName == "OnBotRecovered" then

        lifecycle.Status = "alive"

    --------------------------------------------------
    -- ROUND INACTIVE
    --------------------------------------------------

    elseif eventName == "OnBotRoundInactive" then

        lifecycle.Status = "waiting"

    --------------------------------------------------
    -- ROUND ACTIVE
    --------------------------------------------------

    elseif eventName == "OnBotRoundActive" then

        lifecycle.Status = "active"

    --------------------------------------------------
    -- REMOVED
    --------------------------------------------------

    elseif eventName == "OnBotRemoved" then

        lifecycle.Status = "removed"
    end

    state.core.LastUpdated = now

    return true
end

--------------------------------------------------
-- ACTIVE ADAPTER CALLBACK
--------------------------------------------------

local function CallActiveAdapter(
    callbackName,
    ...
)
    -- GetActiveAdapter is owned by the bootstrapper.
    -- The core deliberately does not redefine it.

    local adapter =
        ZCAI.GetActiveAdapter and
        ZCAI.GetActiveAdapter() or
        nil

    if not adapter then
        return false, nil
    end

    local callback =
        adapter[callbackName]

    if not isfunction(callback) then
        return false, nil
    end

    local success, a, b, c = pcall(
        callback,
        adapter,
        ...
    )

    if not success then

        ZCAI.Log(
            "Adapter callback error [" ..
            tostring(adapter.ID) ..
            "." ..
            callbackName ..
            "]: " ..
            tostring(a)
        )

        return false, nil
    end

    return true, a, b, c
end

--------------------------------------------------
-- CONTEXT PROVIDER REGISTRATION
--------------------------------------------------

function ZCAI.RegisterContextProvider(
    identifier,
    definition
)
    if not isstring(identifier) then
        return false
    end

    identifier = string.Trim(
        string.lower(identifier)
    )

    if identifier == "" or
        not istable(definition) then

        return false
    end

    if not isfunction(definition.Build) then

        ZCAI.Log(
            "[CONTEXT] Provider '" ..
            identifier ..
            "' requires a Build function."
        )

        return false
    end

    if ZCAI.ContextProviders[identifier] then

        ZCAI.Log(
            "[CONTEXT] Duplicate provider: " ..
            identifier
        )

        return false
    end

    definition.ID = identifier

    definition.Priority =
        tonumber(definition.Priority) or 100

    definition.Enabled =
        definition.Enabled ~= false

    ZCAI.ContextProviders[identifier] =
        definition

    ZCAI.Log(
        "[CONTEXT] Registered provider: " ..
        identifier
    )

    return true
end

--------------------------------------------------
-- REMOVE CONTEXT PROVIDER
--------------------------------------------------

function ZCAI.RemoveContextProvider(identifier)

    if not isstring(identifier) then
        return false
    end

    identifier = string.lower(identifier)

    if not ZCAI.ContextProviders[identifier] then
        return false
    end

    ZCAI.ContextProviders[identifier] = nil

    return true
end

--------------------------------------------------
-- CONTEXT PROVIDER ORDER
--------------------------------------------------

local function GetSortedContextProviders()

    local providers = {}

    for _, provider in pairs(
        ZCAI.ContextProviders
    ) do

        providers[#providers + 1] =
            provider
    end

    table.sort(providers, function(a, b)

        if a.Priority == b.Priority then
            return a.ID < b.ID
        end

        return a.Priority < b.Priority
    end)

    return providers
end

--------------------------------------------------
-- CONTEXT MERGING
--------------------------------------------------

local function MergeContext(target, source)

    if not istable(target) or
        not istable(source) then

        return
    end

    for key, value in pairs(source) do

        if istable(value) and
            istable(target[key]) then

            for subKey, subValue in pairs(value) do

                target[key][subKey] =
                    subValue
            end

        else

            target[key] = value
        end
    end
end

--------------------------------------------------
-- GENERIC RELATIONSHIP QUERY
--------------------------------------------------

function ZCAI.GetRelationship(
    observer,
    target
)
    if not IsValid(observer) or
        not IsValid(target) then

        return "unknown"
    end

    if observer == target then
        return "self"
    end

    local success, relationship =
        CallActiveAdapter(
            "GetRelationship",
            observer,
            target,
            ZCAI
        )

    if success and isstring(relationship) then
        return relationship
    end

    --------------------------------------------------
    -- LEGACY COMPATIBILITY FALLBACK
    --------------------------------------------------

    if ZCAI.GameMode and
        isfunction(ZCAI.GameMode.GetRelationship) then

        local fallbackSuccess, result = pcall(
            ZCAI.GameMode.GetRelationship,
            observer,
            target
        )

        if fallbackSuccess and isstring(result) then
            return result
        end
    end

    return "unknown"
end

--------------------------------------------------
-- GENERIC KNOWN ROLE QUERY
--------------------------------------------------

function ZCAI.GetKnownPlayerRole(
    observer,
    target
)
    if not IsValid(observer) or
        not IsValid(target) then

        return nil, false
    end

    local success, role, known =
        CallActiveAdapter(
            "GetKnownPlayerRole",
            observer,
            target,
            ZCAI
        )

    if success then
        return role, known == true
    end

    --------------------------------------------------
    -- LEGACY COMPATIBILITY FALLBACK
    --------------------------------------------------

    if ZCAI.GameMode and
        isfunction(ZCAI.GameMode.GetKnownPlayerRole) then

        local fallbackSuccess, fallbackRole, fallbackKnown =
            pcall(
                ZCAI.GameMode.GetKnownPlayerRole,
                observer,
                target
            )

        if fallbackSuccess then

            return fallbackRole,
                fallbackKnown == true
        end
    end

    return nil, false
end

--------------------------------------------------
-- GENERIC PLAYER STATE
--------------------------------------------------

function ZCAI.GetPlayerState(ply)

    if not IsValid(ply) then
        return "invalid"
    end

    --------------------------------------------------
    -- ADAPTER OVERRIDE
    --------------------------------------------------

    local success, result =
        CallActiveAdapter(
            "GetPlayerState",
            ply,
            ZCAI
        )

    if success and result ~= nil then
        return result
    end

    --------------------------------------------------
    -- GENERIC FALLBACK
    --------------------------------------------------

    if not ply:IsPlayer() then
        return "entity"
    end

    if not ply:Alive() then
        return "dead"
    end

    if isfunction(ZCAI.IsFaked) and
        ZCAI.IsFaked(ply) then

        return "ragdolled"
    end

    return "alive"
end

--------------------------------------------------
-- GENERIC ACTION PERMISSION
--------------------------------------------------

function ZCAI.CanBotAct(bot)

    if not IsValid(bot) or
        not bot:IsPlayer() or
        not bot:Alive() then

        return false
    end

    --------------------------------------------------
    -- GENERIC FAKE / RAGDOLL CHECK
    --------------------------------------------------

    if isfunction(ZCAI.IsFaked) and
        ZCAI.IsFaked(bot) then

        return false
    end

    --------------------------------------------------
    -- ADAPTER POLICY
    --------------------------------------------------

    local success, allowed =
        CallActiveAdapter(
            "CanBotAct",
            bot,
            ZCAI
        )

    if success then
        return allowed == true
    end

    return true
end

--------------------------------------------------
-- GENERIC ROUND ACTIVITY
--------------------------------------------------

function ZCAI.IsRoundActive()

    if not CONFIG.RespectRoundState then
        return true
    end

    --------------------------------------------------
    -- ADAPTER INTERFACE
    --------------------------------------------------

    local success, result =
        CallActiveAdapter(
            "IsRoundActive",
            ZCAI
        )

    if success and isbool(result) then
        return result
    end

    --------------------------------------------------
    -- LEGACY COMPATIBILITY
    --------------------------------------------------

    if ZCAI.GameMode and
        isfunction(ZCAI.GameMode.IsRoundActive) then

        local fallbackSuccess, fallbackResult =
            pcall(
                ZCAI.GameMode.IsRoundActive
            )

        if fallbackSuccess and
            isbool(fallbackResult) then

            return fallbackResult
        end
    end

    if istable(zb) and
        isnumber(zb.ROUND_STATE) then

        return zb.ROUND_STATE == 1
    end

    return true
end

--------------------------------------------------
-- GENERIC BOT CONTEXT
--------------------------------------------------

function ZCAI.BuildContext(bot, state)

    if IsValid(bot) and istable(state) then

        ZCAI.EnsureBotState(
            bot,
            state
        )
    end

    --------------------------------------------------
    -- BASE CONTEXT
    --------------------------------------------------

    local context = {

        Framework = ZCAI,

        FrameworkVersion = ZCAI.Version,

        AdapterID = ZCAI.ActiveAdapterID,

        Time = CurTime(),

        Bot = IsValid(bot) and bot or nil,

        BotState = istable(state) and state or nil,

        --------------------------------------------------
        -- GAME
        --------------------------------------------------

        Game = {

            ID = nil,

            SourceID = nil,

            Name = nil,

            Variant = nil,

            Phase = "unknown",

            RoundState = nil,

            RoundActive = true,

            RoundToken = nil
        },

        --------------------------------------------------
        -- ACTOR
        --------------------------------------------------

        Actor = {

            Entity = IsValid(bot) and bot or nil,

            IsPlayer = IsValid(bot) and
                bot:IsPlayer() or false,

            IsAlive = IsValid(bot) and
                bot:Alive() or false,

            State = IsValid(bot) and
                ZCAI.GetPlayerState(bot) or
                "invalid",

            Role = nil,

            RoleInfo = nil,

            Team = nil
        },

        --------------------------------------------------
        -- WORLD
        --------------------------------------------------

        World = {

            Objectives = nil,

            Entities = nil
        },

        --------------------------------------------------
        -- CAPABILITIES
        --------------------------------------------------

        Capabilities = {},

        --------------------------------------------------
        -- STANDARD COMPONENT REFERENCES
        --------------------------------------------------

        Perception = state and
            state.perception or nil,

        Memory = state and
            state.memory or nil,

        Navigation = {

            Status = state and state.status or nil,

            HasRoute = state and
                state.hasRoute or false,

            Destination = state and
                state.destination or nil
        },

        Decision = state and
            state.decision or nil,

        Combat = state and
            state.combat or nil
    }

    --------------------------------------------------
    -- ACTIVE ADAPTER CONTEXT
    --------------------------------------------------

    local adapter =
        ZCAI.GetActiveAdapter and
        ZCAI.GetActiveAdapter() or
        nil

    if adapter and isfunction(adapter.GetContext) then

        local success, adapterContext = pcall(
            adapter.GetContext,
            adapter,
            bot,
            state,
            context,
            ZCAI
        )

        if success and istable(adapterContext) then

            MergeContext(
                context,
                adapterContext
            )

            context.AdapterID =
                adapter.ID

            if state and state.core then

                state.core.Adapter.ID =
                    adapter.ID

                state.core.Adapter.LastContextUpdate =
                    CurTime()
            end

        elseif not success and state and state.core then

            state.core.Diagnostics.LastContextError =
                tostring(adapterContext)
        end
    end

    --------------------------------------------------
    -- GAMEMODE-AWARENESS FALLBACK CONTEXT
    --------------------------------------------------

    -- The Z-City adapter may be absent in stock Sandbox even while the
    -- generic awareness module can still identify the Sandbox profile.
    -- Fill missing game fields without overwriting adapter-provided values.
    if istable(ZCAI.GameMode) and
        isfunction(ZCAI.GameMode.GetCurrentModeInfo) then

        local success, info = pcall(
            ZCAI.GameMode.GetCurrentModeInfo
        )

        if success and istable(info) then
            context.Game = istable(context.Game) and context.Game or {}

            if context.Game.ID == nil then
                context.Game.ID = info.ZCAIModeID
            end

            if context.Game.SourceID == nil then
                context.Game.SourceID = info.SourceModeID
            end

            if context.Game.Name == nil then
                context.Game.Name = info.DisplayName
            end

            if context.Game.Variant == nil then
                context.Game.Variant = info.Variant
            end

            if context.Game.Phase == nil or context.Game.Phase == "unknown" then
                context.Game.Phase = info.RoundPhase or context.Game.Phase
            end

            if context.Game.RoundState == nil then
                context.Game.RoundState = info.RoundState
            end

            if context.AdapterID == nil or context.Game.RoundActive == nil then
                context.Game.RoundActive = info.RoundActive
            end

            if context.Game.RoundToken == nil then
                context.Game.RoundToken = info.RoundToken
            end
        end
    end

    --------------------------------------------------
    -- ADDITIONAL CONTEXT PROVIDERS
    --------------------------------------------------

    local providers =
        GetSortedContextProviders()

    for _, provider in ipairs(providers) do

        if not provider.Enabled then
            continue
        end

        if provider.AdapterID and
            provider.AdapterID ~= context.AdapterID then

            continue
        end

        local success, providerContext = pcall(
            provider.Build,
            provider,
            bot,
            state,
            context,
            ZCAI
        )

        if success and istable(providerContext) then

            MergeContext(
                context,
                providerContext
            )

        elseif not success then

            ZCAI.Log(
                "[CONTEXT] Provider error [" ..
                provider.ID ..
                "]: " ..
                tostring(providerContext)
            )
        end
    end

    --------------------------------------------------
    -- STANDARD FIELD ALIASES
    --------------------------------------------------

    context.Mode =
        context.Mode or
        context.Game.ID

    context.ModeVariant =
        context.ModeVariant or
        context.Game.Variant

    context.Role =
        context.Role or
        context.Actor.Role

    context.Team =
        context.Team or
        context.Actor.Team

    context.PlayerState =
        context.PlayerState or
        context.Actor.State

    context.Objectives =
        context.Objectives or
        context.World.Objectives

    --------------------------------------------------
    -- STANDARD QUERY FUNCTIONS
    --------------------------------------------------

    context.GetRelationship = function(target)

        return ZCAI.GetRelationship(
            bot,
            target
        )
    end

    context.GetKnownPlayerRole = function(target)

        return ZCAI.GetKnownPlayerRole(
            bot,
            target
        )
    end

    context.CanAct = function()

        return ZCAI.CanBotAct(bot)
    end

    local social = ZCAI.SocialRelationships
    if istable(social) then
        context.Social = {
            GetDisposition = function(target)
                if not isfunction(social.GetDisposition) then
                    return nil
                end
                return social.GetDisposition(bot, target)
            end,
            SetDisposition = function(target, disposition, options)
                if not isfunction(social.SetDisposition) then
                    return false, "social API unavailable"
                end
                return social.SetDisposition(bot, target, disposition, options)
            end,
            ClearDisposition = function(target)
                if not isfunction(social.ClearDisposition) then
                    return false, "social API unavailable"
                end
                return social.ClearDisposition(bot, target)
            end
        }
    end

    return context
end

--------------------------------------------------
-- CONTEXT ALIAS
--------------------------------------------------

ZCAI.GetContext =
    ZCAI.BuildContext

--------------------------------------------------
-- FRAMEWORK STATUS
--------------------------------------------------

function ZCAI.GetFrameworkStatus()

    return {

        Version = ZCAI.Version,

        StateSchemaVersion =
            ZCAI.StateSchemaVersion,

        Ready = ZCAI.Bootstrap and
            ZCAI.Bootstrap.Ready or false,

        Loading = ZCAI.Bootstrap and
            ZCAI.Bootstrap.Loading or false,

        ActiveAdapter = ZCAI.ActiveAdapterID,

        ActiveMode = ZCAI.ActiveModeID,

        ManagedBots = table.Count(ZCAI.Bots),

        RegisteredModules =
            table.Count(ZCAI.Modules),

        RegisteredAdapters =
            table.Count(ZCAI.AdapterRegistry),

        RegisteredModes =
            table.Count(ZCAI.ModeRegistry),

        ContextProviders =
            table.Count(ZCAI.ContextProviders)
    }
end

--------------------------------------------------
-- INITIALIZATION
--------------------------------------------------

ZCAI.Log("----------------------------------------")

ZCAI.Log(
    "Core framework v" ..
    ZCAI.Version ..
    " initialized."
)

ZCAI.Log(
    "Configuration entries: " ..
    table.Count(defaults)
)

ZCAI.Log(
    "Bot state schema: " ..
    ZCAI.StateSchemaVersion
)

ZCAI.Log("Context provider API: enabled.")

ZCAI.Log("Adapter interface: enabled.")

ZCAI.Log("Generic action permission: enabled.")

ZCAI.Log("Lifecycle tracking: enabled.")

ZCAI.Log("----------------------------------------")

ZCAI.CoreInitialized = true