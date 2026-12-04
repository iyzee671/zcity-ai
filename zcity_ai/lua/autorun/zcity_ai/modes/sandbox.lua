--[[
    ZCAI - Sandbox Behavior Profile
    Version: 1.1.0

    Z-City / stock Garry's Mod Sandbox baseline.

    Design:
      - Stock Sandbox is the default open-ended behavior profile.
      - Bots begin socially neutral.
      - Individual dispositions and cognitive state are private per bot.
      - The generic decision system runs the Sandbox cognitive actions.
      - The Sandbox profile supplies mode lifecycle and Think context.
      - Z-City round-based modes remain separate behavior profiles.
      - Autonomous combat, automatic hostility and automatic team
        assignment remain disabled.
]]

if not SERVER then return end

ZCAI.RegisterMode("sandbox", {

    DisplayName = "Sandbox",

    Description =
        "Open-ended Sandbox behavior with neutral social defaults and autonomous social goals.",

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
        framework.Log("[SANDBOX] Social goal generation: enabled.")
        framework.Log("[SANDBOX] Autonomous combat and automatic teams remain disabled.")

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
            Alive = bot:Alive(),
            BotThinkCount = 0,
            LastThinkAt = nil,
            ActiveIntent = nil,
            ActiveTarget = nil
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
    -- BOT THINK
    --------------------------------------------------

    OnBotThink = function(self, context, bot, state)

        local sandbox = self:EnsureBotState(bot, state)
        if not sandbox then return end

        local cognition = ZCAI.SandboxCognition
        if istable(cognition) and isfunction(cognition.OnModeThink) then
            cognition.OnModeThink(bot, state, context)
        else
            sandbox.BotThinkCount = (sandbox.BotThinkCount or 0) + 1
            sandbox.LastThinkAt = CurTime()
        end
    end,

    --------------------------------------------------
    -- BOT DEATH
    --------------------------------------------------

    OnBotDeath = function(self, context, bot, state)

        local sandbox = self:EnsureBotState(bot, state)
        if not sandbox then return end

        sandbox.Alive = false
        sandbox.LastDeathAt = CurTime()
        sandbox.ActiveIntent = nil
        sandbox.ActiveTarget = nil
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
