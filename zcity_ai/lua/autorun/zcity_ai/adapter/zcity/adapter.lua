--[[
    ZCAI - Z-City Adapter
    Version: 1.0.0

    Responsibilities:
      - Bridge ZCAI Core to the Z-City gamemode
      - Expose standardized game context
      - Expose standardized actor context
      - Expose player state
      - Expose team and relationship queries
      - Expose observer-aware role knowledge
      - Expose round state and objectives
      - Declare adapter capabilities

    This adapter intentionally reuses:
      - framework.GameMode
      - gamemode_awareness.lua

    It does not duplicate Z-City mode detection.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterAdapter("zcity", {

    Priority = 100,

    Dependencies = {
        "gamemode_awareness"
    },

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        local GameMode =
            framework.GameMode

        if not istable(GameMode) then

            framework.Log(
                "[ZCITY ADAPTER] Gamemode awareness is unavailable."
            )

            return false
        end

        --------------------------------------------------
        -- CAPABILITIES
        --------------------------------------------------

        function self.GetCapabilities()

            return {

                RoundLifecycle = true,

                RoundVariants = true,

                PlayerStates = true,

                PlayerRoles = true,

                ObserverAwareRoleKnowledge = true,

                Teams = true,

                Relationships = true,

                Objectives = true,

                GamemodeWeapons = true,

                GamemodeSpawning = true
            }
        end

        --------------------------------------------------
        -- CAN ACTIVATE
        --------------------------------------------------

        function self.CanActivate(module, framework)

            if not istable(zb) then
                return false
            end

            if not istable(framework.GameMode) then
                return false
            end

            if not isfunction(
                framework.GameMode.GetCurrentModeInfo
            ) then

                return false
            end

            return true
        end

        --------------------------------------------------
        -- GET GAME CONTEXT
        --------------------------------------------------

        function self.GetGameContext(module, framework)

            local info = {}

            local success, result = pcall(function()

                return framework.GameMode.GetCurrentModeInfo()
            end)

            if success and istable(result) then

                info = result
            end

            return {

                ID = info.ZCAIModeID,

                SourceID = info.SourceModeID,

                Name = info.DisplayName,

                Variant = info.Variant,

                Phase = info.RoundPhase or "unknown",

                RoundState = info.RoundState,

                RoundActive = info.RoundActive == true,

                RoundToken = info.RoundToken
            }
        end

        --------------------------------------------------
        -- GET ACTOR CONTEXT
        --------------------------------------------------

        function self.GetActorContext(
            module,
            bot,
            framework
        )
            if not IsValid(bot) then

                return {

                    Entity = nil,

                    IsPlayer = false,

                    IsAlive = false,

                    State = "invalid",

                    Role = nil,

                    RoleInfo = nil,

                    Team = nil
                }
            end

            local roleInfo =
                framework.GameMode.GetPlayerRoleInfo(bot)

            local team =
                framework.GameMode.GetPlayerTeam(bot)

            local playerState =
                framework.GameMode.GetPlayerState(bot)

            return {

                Entity = bot,

                IsPlayer = bot:IsPlayer(),

                IsAlive = bot:Alive(),

                State = playerState,

                Role = roleInfo and roleInfo.ID or nil,

                RoleInfo = roleInfo,

                Team = team
            }
        end

        --------------------------------------------------
        -- GET CONTEXT
        --------------------------------------------------

        function self.GetContext(
            module,
            bot,
            state,
            baseContext,
            framework
        )
            local game =
                self.GetGameContext(
                    module,
                    framework
                )

            local actor =
                self.GetActorContext(
                    module,
                    bot,
                    framework
                )

            local objectives = nil

            if IsValid(bot) then

                objectives =
                    framework.GameMode.GetObjectives(bot)
            end

            return {

                AdapterID = "zcity",

                Game = game,

                Actor = actor,

                World = {

                    Objectives = objectives
                },

                Capabilities =
                    self.GetCapabilities()
            }
        end

        --------------------------------------------------
        -- GET PLAYER STATE
        --------------------------------------------------

        function self.GetPlayerState(
            module,
            ply,
            framework
        )
            if not IsValid(ply) then
                return "invalid"
            end

            return framework.GameMode.GetPlayerState(
                ply
            )
        end

        --------------------------------------------------
        -- GET RELATIONSHIP
        --------------------------------------------------

        function self.GetRelationship(
            module,
            observer,
            target,
            framework
        )
            if not IsValid(observer) or
                not IsValid(target) then

                return "unknown"
            end

            return framework.GameMode.GetRelationship(
                observer,
                target
            )
        end

        --------------------------------------------------
        -- GET KNOWN PLAYER ROLE
        --------------------------------------------------

        function self.GetKnownPlayerRole(
            module,
            observer,
            target,
            framework
        )
            if not IsValid(observer) or
                not IsValid(target) then

                return nil, false
            end

            -- This is deliberately observer-aware.
            -- It must never return another player's hidden
            -- role merely because the server can access it.

            return framework.GameMode.GetKnownPlayerRole(
                observer,
                target
            )
        end

        --------------------------------------------------
        -- CAN BOT ACT
        --------------------------------------------------

        function self.CanBotAct(
            module,
            bot,
            framework
        )
            if not IsValid(bot) then
                return false
            end

            return framework.GameMode.CanBotAct(bot) == true
        end

        --------------------------------------------------
        -- ROUND ACTIVITY
        --------------------------------------------------

        function self.IsRoundActive(module, framework)

            return framework.GameMode.IsRoundActive() == true
        end

        --------------------------------------------------
        -- GET OBJECTIVES
        --------------------------------------------------

        function self.GetObjectives(
            module,
            bot,
            framework
        )
            if not IsValid(bot) then
                return nil
            end

            return framework.GameMode.GetObjectives(bot)
        end

        --------------------------------------------------
        -- GET ENTITY CONTEXT
        --------------------------------------------------

        function self.GetEntityContext(
            module,
            observer,
            entity,
            framework
        )
            if not IsValid(entity) then
                return nil
            end

            local result = {

                Entity = entity,

                Class = entity:GetClass(),

                IsPlayer = entity:IsPlayer(),

                IsNPC = entity:IsNPC(),

                IsVehicle = entity:IsVehicle(),

                State = nil,

                Team = nil,

                Role = nil,

                RoleKnown = false
            }

            if not entity:IsPlayer() then
                return result
            end

            --------------------------------------------------
            -- PUBLIC PLAYER STATE
            --------------------------------------------------

            result.State =
                framework.GameMode.GetPlayerState(entity)

            result.Team =
                framework.GameMode.GetPlayerTeam(entity)

            --------------------------------------------------
            -- OBSERVER-AWARE ROLE
            --------------------------------------------------

            if IsValid(observer) then

                local role, known =
                    framework.GameMode.GetKnownPlayerRole(
                        observer,
                        entity
                    )

                result.RoleKnown = known == true

                if result.RoleKnown then

                    result.Role = role
                end
            end

            return result
        end

        --------------------------------------------------
        -- ADAPTER CONTEXT FOR ACTIVATION
        --------------------------------------------------

        function self.GetAdapterContext(module, framework)

            return self.GetContext(
                module,
                nil,
                nil,
                nil,
                framework
            )
        end

        --------------------------------------------------
        -- ADAPTER ACTIVATED
        --------------------------------------------------

        framework.Log(
            "[ZCITY ADAPTER] Adapter initialized."
        )

        framework.Log(
            "[ZCITY ADAPTER] Existing gamemode awareness reused."
        )

        framework.Log(
            "[ZCITY ADAPTER] Observer-aware role interface enabled."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(
        self,
        context,
        previousAdapter
    )
        print(
            "[ZCAI] [ZCITY ADAPTER] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(
        self,
        context,
        nextAdapter
    )
        print(
            "[ZCAI] [ZCITY ADAPTER] Deactivated."
        )
    end
})