--[[
    ZCAI - Sandbox Behavior Profile
    Version: 1.0.0

    Z-City / stock Garry's Mod Sandbox baseline.

    Design:
      - This is the default behavior profile when stock Sandbox is active
        and no Z-City round mode is selected.
      - Bots begin socially neutral.
      - Dispositions are private to each bot and managed by the
        social_relationships module.
      - Sandbox does not assign automatic teams or hostile targets.
      - Homicide and other round-based profiles remain separate.

    The profile currently establishes lifecycle and social defaults.
    Autonomous social interaction, friendship development, teams,
    and goal-oriented behavior are subsequent implementation stages.
]]

if not SERVER then return end

ZCAI.RegisterMode("sandbox", {

    DisplayName = "Sandbox",

    Description =
        "Open-ended Sandbox behavior with neutral social defaults.",

    Priority = 5,

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true
        self.ActiveContext = nil
        self.BotThinkCount = 0

        framework.Log("[SANDBOX] Behavior profile initialized.")
        framework.Log("[SANDBOX] Default disposition: neutral.")
        framework.Log("[SANDBOX] Autonomous combat and team assignment remain disabled.")

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [SANDBOX] Activated. Previous mode: " ..
            tostring(previousMode or "none")
        )
    end,

    --------------------------------------------------
    -- CONTEXT CHANGE
    --------------------------------------------------

    OnContextChanged = function(self, context, previousContext)

        self.ActiveContext = context
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [SANDBOX] Deactivated. Next mode: " ..
            tostring(nextMode or "none")
        )

        self.ActiveContext = nil
    end,

    --------------------------------------------------
    -- ENSURE BOT PROFILE STATE
    --------------------------------------------------

    EnsureBotState = function(self, bot, state)

        if not IsValid(bot) or not istable(state) then
            return nil
        end

        state.sandbox = state.sandbox or {
            CreatedAt = CurTime(),
            SpawnCount = 0,
            LastSpawnedAt = nil,
            Alive = bot:Alive()
        }

        local social = ZCAI.SocialRelationships
        if istable(social) and isfunction(social.EnsureState) then
            social.EnsureState(bot, state)
        end

        return state.sandbox
    end,

    --------------------------------------------------
    -- BOT CREATED
    --------------------------------------------------

    OnBotCreated = function(self, context, bot, state)

        self:EnsureBotState(bot, state)
    end,

    --------------------------------------------------
    -- BOT SPAWN
    --------------------------------------------------

    OnBotSpawn = function(self, context, bot, state)

        local sandbox = self:EnsureBotState(bot, state)
        if not sandbox then return end

        sandbox.SpawnCount = (sandbox.SpawnCount or 0) + 1
        sandbox.LastSpawnedAt = CurTime()
        sandbox.Alive = true
    end,

    --------------------------------------------------
    -- BOT DEATH
    --------------------------------------------------

    OnBotDeath = function(self, context, bot, state)

        local sandbox = self:EnsureBotState(bot, state)
        if not sandbox then return end

        sandbox.Alive = false
        sandbox.LastDeathAt = CurTime()
    end,

    --------------------------------------------------
    -- BOT RECOVERY
    --------------------------------------------------

    OnBotRecovered = function(self, context, bot, state)

        local sandbox = self:EnsureBotState(bot, state)
        if not sandbox then return end

        sandbox.Alive = bot:Alive()
        sandbox.LastRecoveredAt = CurTime()
    end,

    --------------------------------------------------
    -- BOT REMOVED
    --------------------------------------------------

    OnBotRemoved = function(self, context, bot, state)

        if istable(state) then
            state.sandbox = nil
        end
    end
})
