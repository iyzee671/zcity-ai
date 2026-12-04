--[[
    ZCAI - Gamemode Awareness
    Version: 0.4.3

    Z-City round-system integration.

    Responsibilities:
      - Detect active round modes and variants
      - Resolve Z-City mode IDs
      - Track round lifecycle
      - Expose player roles and teams
      - Expose observer-aware role information
      - Determine relationships
      - Expose objectives
      - Synchronize active ZCAI mode

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("gamemode_awareness", {

    Priority = 10,

    Dependencies = {},

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.GameMode = framework.GameMode or {}

        local GameMode = framework.GameMode

        GameMode.CurrentInfo = nil

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[GAMEMODE] " .. tostring(message)
            )
        end

        --------------------------------------------------
        -- NORMALIZATION
        --------------------------------------------------

        local function NormalizeIdentifier(value)

            if not isstring(value) then
                return nil
            end

            value = string.Trim(
                string.lower(value)
            )

            if value == "" then
                return nil
            end

            return value
        end

        --------------------------------------------------
        -- CUSTOM DETECTOR
        --------------------------------------------------

        local function RunDetector(detectorName, ...)

            local detector = CONFIG[detectorName]

            if not isfunction(detector) then
                return nil
            end

            local success, result = pcall(
                detector,
                ...
            )

            if not success then

                Log(
                    "Detector error [" ..
                    detectorName ..
                    "]: " ..
                    tostring(result)
                )

                return nil
            end

            return result
        end

        --------------------------------------------------
        -- ROUND STATE
        --------------------------------------------------

        function GameMode.GetRoundState()

            if not istable(zb) or
                not isnumber(zb.ROUND_STATE) then

                return nil
            end

            return zb.ROUND_STATE
        end

        --------------------------------------------------
        -- ROUND PHASE
        --------------------------------------------------

        function GameMode.GetRoundPhase()

            local state = GameMode.GetRoundState()

            if state == 0 then
                return "waiting"
            end

            if state == 1 then
                return "active"
            end

            if state == 3 then
                return "ending"
            end

            return "unknown"
        end

        --------------------------------------------------
        -- ROUND ACTIVITY
        --------------------------------------------------

        function GameMode.IsRoundActive()

            if not CONFIG.RespectRoundState then
                return true
            end

            local state = GameMode.GetRoundState()

            -- Preserve original v0.3.3 fallback.

            if not isnumber(state) then
                return true
            end

            return state == 1
        end

        --------------------------------------------------
        -- FIND MODE TABLE IDENTITY
        --------------------------------------------------

        local function FindModeTableID(modeObject)

            if not istable(modeObject) or
                not istable(zb) or
                not istable(zb.modes) then

                return nil
            end

            for modeID, registeredMode in pairs(zb.modes) do

                if registeredMode == modeObject then

                    return NormalizeIdentifier(modeID)
                end
            end

            return nil
        end

        --------------------------------------------------
        -- SOURCE MODE ALIASES
        --------------------------------------------------

        local SOURCE_MODE_ALIASES = {

            sandbox = "sandbox",

            hmcd = "homicide",

            homicide = "homicide",

            tdm = "tdm",

            longtdm = "long_tdm",

            long_tdm = "long_tdm",

            dm = "deathmatch",

            deathmatch = "deathmatch",

            gwars = "gang_wars",

            gangwar = "gang_wars",

            gangwars = "gang_wars",

            gang_wars = "gang_wars",

            riot = "riot",

            pathowogen = "pathowogen",

            coop = "coop"
        }

        GameMode.ModeAliases = SOURCE_MODE_ALIASES

        --------------------------------------------------
        -- RESOLVE ZCAI MODE ID
        --------------------------------------------------

        local function ResolveZCAIModeID(
            sourceModeID,
            variant
        )
            if not sourceModeID then
                return nil
            end

            local alias =
                SOURCE_MODE_ALIASES[sourceModeID]

            --------------------------------------------------
            -- LONG TDM VARIANT
            --------------------------------------------------

            if sourceModeID == "tdm" and
                isstring(variant) then

                local normalized =
                    NormalizeIdentifier(variant)

                if normalized == "longtdm" or
                    normalized == "long_tdm" then

                    alias = "long_tdm"
                end
            end

            --------------------------------------------------
            -- REGISTERED MODE PREFERENCE
            --------------------------------------------------

            if alias and framework.GetMode(alias) then

                return alias
            end

            if framework.GetMode(sourceModeID) then

                return sourceModeID
            end

            return alias or sourceModeID
        end

        --------------------------------------------------
        -- READ ROUND INFORMATION
        --------------------------------------------------

        local function IsSandboxEnvironmentInfo(info)
            if not istable(info) then
                return false
            end

            -- An explicitly reported Sandbox source mode takes precedence
            -- over the stock-gamemode fallback switch.
            if info.SourceModeID == "sandbox" then
                return true
            end

            if CONFIG.SandboxDefaultEnabled == false then
                return false
            end

            if not istable(engine) or
                not isfunction(engine.ActiveGamemode) then
                return false
            end

            local success, activeGamemode = pcall(engine.ActiveGamemode)
            if not success or not isstring(activeGamemode) or
                string.lower(activeGamemode) ~= "sandbox" then
                return false
            end

            -- Only use Sandbox when no Z-City round mode can be identified.
            -- An unknown but explicitly selected round must remain unknown.
            return info.SourceModeID == nil and
                info.RoundToken == nil and
                not istable(info.ModeObject)
        end

        local function ReadRoundInfo()

            local roundState = GameMode.GetRoundState()
            local roundActive = not CONFIG.RespectRoundState or
                not isnumber(roundState) or roundState == 1

            local info = {

                RoundState = roundState,

                RoundPhase = GameMode.GetRoundPhase(),

                RoundActive = roundActive,

                RoundToken = nil,

                ModeObject = nil,

                SourceModeID = nil,

                ZCAIModeID = nil,

                Variant = nil,

                DisplayName = nil
            }

            --------------------------------------------------
            -- CURRENT ROUND
            --------------------------------------------------

            if isfunction(CurrentRound) then

                local success, modeObject, roundToken =
                    pcall(CurrentRound)

                if success then

                    info.ModeObject = modeObject

                    info.RoundToken = roundToken

                else

                    Log(
                        "CurrentRound() failed: " ..
                        tostring(modeObject)
                    )
                end
            end

            --------------------------------------------------
            -- FALLBACK TOKEN
            --------------------------------------------------

            if not isstring(info.RoundToken) and
                istable(zb) and
                isstring(zb.CROUND) then

                info.RoundToken = zb.CROUND
            end

            --------------------------------------------------
            -- FALLBACK MODE OBJECT
            --------------------------------------------------

            if not istable(info.ModeObject) and
                istable(zb) and
                istable(zb.modes) and
                isstring(info.RoundToken) then

                local parentID

                if isfunction(zb.GetMode) then

                    local success, result = pcall(
                        zb.GetMode,
                        zb,
                        info.RoundToken
                    )

                    if success then
                        parentID = result
                    end
                end

                parentID = NormalizeIdentifier(
                    parentID or info.RoundToken
                )

                if parentID then

                    info.ModeObject =
                        zb.modes[parentID]
                end
            end

            --------------------------------------------------
            -- SOURCE MODE ID
            --------------------------------------------------

            info.SourceModeID =
                FindModeTableID(info.ModeObject)

            if not info.SourceModeID and
                istable(zb) and
                isfunction(zb.GetMode) and
                isstring(info.RoundToken) then

                local success, result = pcall(
                    zb.GetMode,
                    zb,
                    info.RoundToken
                )

                if success then

                    info.SourceModeID =
                        NormalizeIdentifier(result)
                end
            end

            if not info.SourceModeID then

                info.SourceModeID =
                    NormalizeIdentifier(info.RoundToken)
            end

            --------------------------------------------------
            -- VARIANT
            --------------------------------------------------

            local modeObject = info.ModeObject

            if istable(modeObject) then

                local variants = modeObject.Types

                local modeType = modeObject.Type

                if istable(variants) and
                    isstring(modeType) and
                    variants[modeType] then

                    info.Variant =
                        NormalizeIdentifier(modeType)

                elseif istable(variants) and
                    isstring(info.RoundToken) and
                    variants[info.RoundToken] then

                    info.Variant =
                        NormalizeIdentifier(info.RoundToken)

                elseif isstring(modeType) then

                    info.Variant =
                        NormalizeIdentifier(modeType)
                end

                info.DisplayName =
                    modeObject.PrintName or
                    modeObject.name or
                    modeObject.Name
            end

            --------------------------------------------------
            -- CUSTOM OVERRIDE
            --------------------------------------------------

            local override = RunDetector("ModeDetector")

            if isstring(override) then

                info.SourceModeID =
                    NormalizeIdentifier(override)

            elseif istable(override) then

                info.SourceModeID =
                    NormalizeIdentifier(
                        override.ID or
                        override.id
                    )

                if isstring(override.Variant) then

                    info.Variant =
                        NormalizeIdentifier(override.Variant)
                end
            end

            --------------------------------------------------
            -- ZCAI MODE ID
            --------------------------------------------------

            info.ZCAIModeID = ResolveZCAIModeID(
                info.SourceModeID,
                info.Variant
            )

            info.IsSandboxEnvironment = IsSandboxEnvironmentInfo(info)

            if info.IsSandboxEnvironment then
                info.SourceModeID = info.SourceModeID or "sandbox"
                info.ZCAIModeID = "sandbox"
                info.DisplayName = info.DisplayName or "Sandbox"
                info.RoundPhase = "sandbox"

                -- Stock Sandbox remains playable outside Z-City round state.
                info.RoundActive = true
            end

            return info
        end

        --------------------------------------------------
        -- PUBLIC ROUND API
        --------------------------------------------------

        function GameMode.GetCurrentModeInfo()

            return ReadRoundInfo()
        end

        function GameMode.IsSandboxEnvironment()
            return ReadRoundInfo().IsSandboxEnvironment == true
        end

        -- ReadRoundInfo calculates this directly from raw round state and
        -- applies the Sandbox fallback without recursively calling this API.
        function GameMode.IsRoundActive()
            return ReadRoundInfo().RoundActive == true
        end

        function GameMode.GetCurrentModeID()

            return ReadRoundInfo().SourceModeID
        end

        function GameMode.GetCurrentMode()

            return ReadRoundInfo().ZCAIModeID
        end

        function GameMode.GetCurrentModeVariant()

            return ReadRoundInfo().Variant
        end

        function GameMode.GetCurrentModeObject()

            return ReadRoundInfo().ModeObject
        end

        function GameMode.GetRoundToken()

            return ReadRoundInfo().RoundToken
        end

        function GameMode.GetModeDisplayName()

            return ReadRoundInfo().DisplayName
        end

        --------------------------------------------------
        -- MODE CHECKS
        --------------------------------------------------

        local TEAM_MODES = {

            tdm = true,

            long_tdm = true,

            gang_wars = true,

            riot = true
        }

        local function IsHomicideMode(info)

            info = info or ReadRoundInfo()

            return info.ZCAIModeID == "homicide"
        end

        local function IsTeamMode(info)

            info = info or ReadRoundInfo()

            return TEAM_MODES[info.ZCAIModeID] == true
        end

        --------------------------------------------------
        -- PLAYER TEAM
        --------------------------------------------------

        function GameMode.GetPlayerTeam(ply)

            if not IsValid(ply) then
                return nil
            end

            local customTeam = RunDetector(
                "TeamDetector",
                ply
            )

            if customTeam ~= nil then
                return customTeam
            end

            local success, teamID = pcall(function()

                return ply:Team()
            end)

            if success then
                return teamID
            end

            return nil
        end

        --------------------------------------------------
        -- PLAYER ROLE INFORMATION
        --------------------------------------------------

        function GameMode.GetPlayerRoleInfo(ply)

            if not IsValid(ply) then
                return nil
            end

            local customRole = RunDetector(
                "RoleDetector",
                ply
            )

            if customRole ~= nil then

                if isstring(customRole) then

                    return {

                        ID = customRole,

                        Source = "custom"
                    }
                end

                if istable(customRole) then
                    return customRole
                end
            end

            local info = {

                ID = nil,

                Source = "unknown",

                Team = GameMode.GetPlayerTeam(ply),

                IsTraitor = nil,

                IsGunner = nil,

                IsPolice = nil,

                MainTraitor = false,

                SubRole = ply.SubRole,

                Profession = ply.Profession
            }

            if not IsHomicideMode() then
                return info
            end

            --------------------------------------------------
            -- HOMICIDE ROLE FLAGS
            --------------------------------------------------

            if isbool(ply.isTraitor) then

                info.IsTraitor = ply.isTraitor
            end

            if isbool(ply.isGunner) then

                info.IsGunner = ply.isGunner
            end

            if isbool(ply.isPolice) then

                info.IsPolice = ply.isPolice
            end

            info.MainTraitor =
                ply.MainTraitor == true

            --------------------------------------------------
            -- ROLE IDENTIFICATION
            --------------------------------------------------

            if ply.isPolice == true then

                info.ID = "police"

            elseif ply.isTraitor == true then

                info.ID = "traitor"

            elseif ply.isGunner == true then

                info.ID = "gunner"

            elseif ply.isTraitor == false and
                ply.isGunner == false then

                info.ID = "innocent"

            else

                info.ID = "unassigned"
            end

            info.Source = "zcity_homicide"

            return info
        end

        --------------------------------------------------
        -- SIMPLE ROLE
        --------------------------------------------------

        function GameMode.GetPlayerRole(ply)

            local info =
                GameMode.GetPlayerRoleInfo(ply)

            return info and info.ID or nil
        end

        --------------------------------------------------
        -- OBSERVER-AWARE ROLE KNOWLEDGE
        --------------------------------------------------

        function GameMode.GetKnownPlayerRole(
            observer,
            target
        )
            if not IsValid(observer) or
                not IsValid(target) then

                return nil, false
            end

            if observer == target then

                return GameMode.GetPlayerRole(target), true
            end

            if IsHomicideMode() then

                if observer.MainTraitor == true and
                    isbool(target.isTraitor) then

                    if target.isTraitor then
                        return "traitor", true
                    end

                    return "non_traitor", true
                end

                return nil, false
            end

            return nil, false
        end

        --------------------------------------------------
        -- PLAYER STATE
        --------------------------------------------------

        function GameMode.GetPlayerState(ply)

            if not IsValid(ply) then
                return "invalid"
            end

            local customState = RunDetector(
                "PlayerStateDetector",
                ply
            )

            if customState ~= nil then
                return customState
            end

            if isnumber(TEAM_SPECTATOR) and
                GameMode.GetPlayerTeam(ply) == TEAM_SPECTATOR then

                return "spectator"
            end

            if not ply:Alive() then
                return "dead"
            end

            if isfunction(framework.IsFaked) and
                framework.IsFaked(ply) then

                return "ragdolled"
            end

            if istable(ply.organism) and
                ply.organism.incapacitated then

                return "incapacitated"
            end

            return "alive"
        end

        --------------------------------------------------
        -- PLAYER RELATIONSHIPS
        --------------------------------------------------

        function GameMode.GetRelationship(bot, target)

            if not IsValid(bot) or not IsValid(target) then
                return "unknown"
            end

            if bot == target then
                return "self"
            end

            local info = ReadRoundInfo()

            if not target:IsPlayer() and
                info.ZCAIModeID ~= "sandbox" then
                return "unknown"
            end

            local customRelationship = RunDetector(
                "RelationshipDetector",
                bot,
                target
            )

            if customRelationship ~= nil then
                return customRelationship
            end

            -- Sandbox inhabitants start neutral. Explicit per-bot
            -- dispositions override this default without sharing opinions.
            if info.ZCAIModeID == "sandbox" then
                local social = framework.SocialRelationships
                if istable(social) and isfunction(social.GetDisposition) then
                    local disposition = social.GetDisposition(bot, target)
                    if isstring(disposition) then
                        return disposition
                    end
                end

                return "neutral"
            end

            local targetState =
                GameMode.GetPlayerState(target)

            if targetState == "dead" or
                targetState == "spectator" then

                return "neutral"
            end

            --------------------------------------------------
            -- HOMICIDE
            --------------------------------------------------

            if IsHomicideMode(info) then

                if bot.MainTraitor == true and
                    isbool(target.isTraitor) then

                    if target.isTraitor then
                        return "ally"
                    end

                    return "enemy"
                end

                return "unknown"
            end

            --------------------------------------------------
            -- DEATHMATCH
            --------------------------------------------------

            if info.ZCAIModeID == "deathmatch" then

                return "enemy"
            end

            --------------------------------------------------
            -- CO-OP
            --------------------------------------------------

            if info.ZCAIModeID == "coop" then

                return "ally"
            end

            --------------------------------------------------
            -- TEAM MODES
            --------------------------------------------------

            if IsTeamMode(info) then

                local botTeam =
                    GameMode.GetPlayerTeam(bot)

                local targetTeam =
                    GameMode.GetPlayerTeam(target)

                if not isnumber(botTeam) or
                    not isnumber(targetTeam) then

                    return "unknown"
                end

                if isnumber(TEAM_SPECTATOR) and
                    targetTeam == TEAM_SPECTATOR then

                    return "neutral"
                end

                return botTeam == targetTeam and
                    "ally" or
                    "enemy"
            end

            return "unknown"
        end

        --------------------------------------------------
        -- OBJECTIVES
        --------------------------------------------------

        function GameMode.GetObjectives(bot)

            return RunDetector(
                "ObjectiveDetector",
                bot
            )
        end

        --------------------------------------------------
        -- BOT ACTION PERMISSION
        --------------------------------------------------

        function GameMode.CanBotAct(bot)

            if not IsValid(bot) or not bot:Alive() then
                return false
            end

            if not GameMode.IsRoundActive() then
                return false
            end

            if isfunction(framework.IsFaked) and
                framework.IsFaked(bot) then

                return false
            end

            return true
        end

        --------------------------------------------------
        -- PER-BOT CONTEXT
        --------------------------------------------------

        function GameMode.GetContext(bot)

            local info = ReadRoundInfo()

            local context = {

                RoundState = info.RoundState,

                RoundPhase = info.RoundPhase,

                RoundActive = info.RoundActive,

                RoundToken = info.RoundToken,

                SourceModeID = info.SourceModeID,

                Mode = info.ZCAIModeID,

                ModeVariant = info.Variant,

                ModeDisplayName = info.DisplayName,

                Role = nil,

                RoleInfo = nil,

                Team = nil,

                PlayerState = nil,

                Objectives = nil
            }

            if IsValid(bot) then

                context.RoleInfo =
                    GameMode.GetPlayerRoleInfo(bot)

                context.Role =
                    context.RoleInfo and
                    context.RoleInfo.ID or
                    nil

                context.Team =
                    GameMode.GetPlayerTeam(bot)

                context.PlayerState =
                    GameMode.GetPlayerState(bot)

                context.Objectives =
                    GameMode.GetObjectives(bot)
            end

            return context
        end

        --------------------------------------------------
        -- ACTIVE MODE SYNCHRONIZATION
        --------------------------------------------------

        function GameMode.RefreshActiveMode()

            --------------------------------------------------
            -- BOOTSTRAP GUARD
            --------------------------------------------------

            if framework.Bootstrap and
                not framework.Bootstrap.Ready then

                return false
            end

            local info = ReadRoundInfo()

            GameMode.CurrentInfo = info

            local context = {

                RoundState = info.RoundState,

                RoundPhase = info.RoundPhase,

                RoundActive = info.RoundActive,

                RoundToken = info.RoundToken,

                SourceModeID = info.SourceModeID,

                Mode = info.ZCAIModeID,

                ModeVariant = info.Variant,

                ModeDisplayName = info.DisplayName
            }

            --------------------------------------------------
            -- INACTIVE ROUND
            --------------------------------------------------

            if not info.RoundActive then

                GameMode.LastUnknownMode = nil

                GameMode.LastUnregisteredMode = nil

                framework.SetActiveMode(
                    nil,
                    context
                )

                return true
            end

            --------------------------------------------------
            -- UNKNOWN MODE
            --------------------------------------------------

            if not info.ZCAIModeID then

                GameMode.LastUnknownMode =
                    info.RoundToken

                if framework.ActiveModeID then

                    framework.SetActiveMode(
                        nil,
                        context
                    )
                end

                return false
            end

            GameMode.LastUnknownMode = nil

            --------------------------------------------------
            -- MODE REGISTRATION
            --------------------------------------------------

            local mode =
                framework.GetMode(info.ZCAIModeID)

            if not mode or
                not mode.Initialized or
                mode.Failed then

                if GameMode.LastUnregisteredMode ~=
                    info.ZCAIModeID then

                    Log(
                        "Detected Z-City mode '" ..
                        tostring(info.SourceModeID) ..
                        "' (" ..
                        tostring(info.ZCAIModeID) ..
                        "'), but no initialized ZCAI mode exists."
                    )

                    GameMode.LastUnregisteredMode =
                        info.ZCAIModeID
                end

                if framework.ActiveModeID then

                    framework.SetActiveMode(
                        nil,
                        context
                    )
                end

                return false
            end

            GameMode.LastUnregisteredMode = nil

            --------------------------------------------------
            -- PREVIOUS CONTEXT
            --------------------------------------------------

            local previousModeID =
                framework.ActiveModeID

            local previousContext =
                framework.ActiveModeContext

            --------------------------------------------------
            -- SELECT MODE
            --------------------------------------------------

            local success = framework.SetActiveMode(
                info.ZCAIModeID,
                context
            )

            if not success then
                return false
            end

            --------------------------------------------------
            -- SAME MODE, CHANGED VARIANT
            --------------------------------------------------

            if previousModeID == info.ZCAIModeID and
                istable(previousContext) then

                local variantChanged =
                    previousContext.ModeVariant ~= context.ModeVariant

                local tokenChanged =
                    previousContext.RoundToken ~= context.RoundToken

                if variantChanged or tokenChanged then

                    if isfunction(mode.OnContextChanged) then

                        framework.SafeCall(
                            mode.OnContextChanged,
                            mode,
                            context,
                            previousContext
                        )
                    end
                end
            end

            return true
        end

        --------------------------------------------------
        -- ROUND HOOKS
        --------------------------------------------------

        hook.Remove(
            "ZB_StartRound",
            "ZCAI.GameModeAwareness.StartRound"
        )

        hook.Remove(
            "ZB_EndRound",
            "ZCAI.GameModeAwareness.EndRound"
        )

        hook.Remove(
            "ZB_PreRoundStart",
            "ZCAI.GameModeAwareness.PreRoundStart"
        )

        hook.Add(
            "ZB_StartRound",
            "ZCAI.GameModeAwareness.StartRound",
            function()

                GameMode.RefreshActiveMode()
            end
        )

        hook.Add(
            "ZB_EndRound",
            "ZCAI.GameModeAwareness.EndRound",
            function()

                GameMode.RefreshActiveMode()
            end
        )

        hook.Add(
            "ZB_PreRoundStart",
            "ZCAI.GameModeAwareness.PreRoundStart",
            function()

                GameMode.RefreshActiveMode()
            end
        )

        --------------------------------------------------
        -- PERIODIC SAFETY REFRESH
        --------------------------------------------------

        timer.Remove("ZCAI.GameModeAwareness")

        timer.Create(
            "ZCAI.GameModeAwareness",
            1,
            0,
            function()

                if not ZCAI or
                    not ZCAI.Bootstrap or
                    not ZCAI.Bootstrap.Ready then

                    return
                end

                GameMode.RefreshActiveMode()
            end
        )

        --------------------------------------------------
        -- DIAGNOSTIC COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_gamemode",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local info = ReadRoundInfo()

                Log("========== GAMEMODE STATUS ==========")

                local activeGamemode = "unknown"
                if istable(engine) and isfunction(engine.ActiveGamemode) then
                    local success, result = pcall(engine.ActiveGamemode)
                    if success then
                        activeGamemode = tostring(result)
                    end
                end

                Log("Engine gamemode: " .. activeGamemode)
                Log("Sandbox environment: " .. tostring(info.IsSandboxEnvironment == true))
                Log("Sandbox default enabled: " .. tostring(CONFIG.SandboxDefaultEnabled ~= false))
                Log("Round state: " .. tostring(info.RoundState))

                Log("Round phase: " .. tostring(info.RoundPhase))

                Log("Round active: " .. tostring(info.RoundActive))

                Log("Round token: " .. tostring(info.RoundToken))

                Log("Z-City mode ID: " .. tostring(info.SourceModeID))

                Log("ZCAI mode ID: " .. tostring(info.ZCAIModeID))

                Log("Mode variant: " .. tostring(info.Variant))

                Log("Mode display name: " .. tostring(info.DisplayName))

                Log(
                    "Mode object valid: " ..
                    tostring(istable(info.ModeObject))
                )

                local mode =
                    info.ZCAIModeID and
                    framework.GetMode(info.ZCAIModeID) or
                    nil

                Log(
                    "ZCAI mode registered: " ..
                    tostring(mode ~= nil)
                )

                Log(
                    "ZCAI mode initialized: " ..
                    tostring(mode and mode.Initialized or false)
                )

                if istable(zb) and istable(zb.modes) then

                    local modeIDs = {}

                    for id in pairs(zb.modes) do

                        modeIDs[#modeIDs + 1] = tostring(id)
                    end

                    table.sort(modeIDs)

                    Log(
                        "Registered Z-City modes: " ..
                        table.concat(modeIDs, ", ")
                    )
                end

                Log(
                    "Active ZCAI mode: " ..
                    tostring(framework.ActiveModeID)
                )

                Log("====================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        Log("Z-City awareness interface initialized.")

        Log(
            "CurrentRound() available: " ..
            tostring(isfunction(CurrentRound))
        )

        Log(
            "Z-City round state: " ..
            tostring(GameMode.GetRoundState())
        )

        Log(
            "Automatic mode detection enabled."
        )

        -- Mode activation is intentionally deferred.
        -- The periodic refresh starts after the bootstrapper
        -- has initialized both shared modules and mode files.

        return true
    end
})