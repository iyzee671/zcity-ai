--[[
    ZCAI - Homicide

    Z-City source ID: hmcd
    ZCAI ID: homicide

    Variants:
      - standard
      - soe
      - gunfreezone
      - wildwest

    Current functionality:
      - Mode registration
      - Variant tracking
      - Bot-specific Homicide state
      - Role-aware knowledge integration
      - Knowledge statistics

    Future functionality:
      - Innocent survival behavior
      - Traitor behavior
      - Main traitor coordination
      - Gunner behavior
      - Police behavior
      - Suspicion-based investigation
      - Social deduction
]]

if not SERVER then return end

ZCAI.RegisterMode("homicide", {

    DisplayName = "Homicide",

    Description =
        "Social deduction involving innocents, traitors and special roles.",

    Priority = 10,

    SourceIDs = {
        "hmcd"
    },

    --------------------------------------------------
    -- VARIANTS
    --------------------------------------------------

    Variants = {

        standard = {
            DisplayName = "Standard"
        },

        soe = {
            DisplayName = "State of Emergency"
        },

        gunfreezone = {
            DisplayName = "Gun Free Zone"
        },

        wildwest = {
            DisplayName = "Wild West"
        }
    },

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveVariant = nil

        self.ActiveContext = nil

        self.BotThinkCount = 0

        framework.Log(
            "[HOMICIDE] Mode definition initialized."
        )

        framework.Log(
            "[HOMICIDE] Registered variants: " ..
            table.Count(self.Variants)
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        self.ActiveVariant =
            istable(context) and
            context.ModeVariant or
            nil

        print(
            "[ZCAI] [HOMICIDE] Activated. Variant: " ..
            tostring(self.ActiveVariant or "unknown")
        )
    end,

    --------------------------------------------------
    -- CONTEXT CHANGE
    --------------------------------------------------

    OnContextChanged = function(
        self,
        context,
        previousContext
    )
        local previousVariant =
            previousContext and
            previousContext.ModeVariant or
            nil

        local currentVariant =
            context and
            context.ModeVariant or
            nil

        self.ActiveContext = context

        self.ActiveVariant = currentVariant

        if previousVariant ~= currentVariant then

            print(
                "[ZCAI] [HOMICIDE] Variant changed: " ..
                tostring(previousVariant) ..
                " -> " ..
                tostring(currentVariant)
            )
        end
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [HOMICIDE] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil

        self.ActiveVariant = nil
    end,

    --------------------------------------------------
    -- BOT CREATED
    --------------------------------------------------

    OnBotCreated = function(self, context, bot, state)

        if not IsValid(bot) or not istable(state) then
            return
        end

        state.homicide = {

            Active = false,

            Role = "unassigned",

            IsTraitor = false,

            IsGunner = false,

            IsPolice = false,

            IsMainTraitor = false,

            Variant = nil,

            KnownTraitorCount = 0,

            KnownNonTraitorCount = 0,

            UnidentifiedPlayerCount = 0,

            SuspiciousPlayerCount = 0,

            LastKnowledgeUpdate = 0
        }
    end,

    --------------------------------------------------
    -- BOT SPAWN
    --------------------------------------------------

    OnBotSpawn = function(self, context, bot, state)

        if not IsValid(bot) or not istable(state) then
            return
        end

        state.homicide = {

            Active = false,

            Role = "unassigned",

            IsTraitor = false,

            IsGunner = false,

            IsPolice = false,

            IsMainTraitor = false,

            Variant = nil,

            KnownTraitorCount = 0,

            KnownNonTraitorCount = 0,

            UnidentifiedPlayerCount = 0,

            SuspiciousPlayerCount = 0,

            LastKnowledgeUpdate = 0
        }
    end,

    --------------------------------------------------
    -- BOT THINK
    --------------------------------------------------

    -- The shared homicide_knowledge module has priority 45.
    -- The mode runtime has priority 90.
    --
    -- Consequently, the knowledge state is updated before
    -- this callback receives it.

    OnBotThink = function(self, context, bot, state)

        if not IsValid(bot) or not istable(state) then
            return
        end

        local knowledgeAPI =
            ZCAI.HomicideKnowledge

        if not knowledgeAPI then
            return
        end

        local knowledge =
            knowledgeAPI.GetState(bot)

        if not knowledge or not knowledge.Active then
            return
        end

        --------------------------------------------------
        -- BOT MODE STATE
        --------------------------------------------------

        state.homicide = state.homicide or {}

        local homicide = state.homicide

        homicide.Active = true

        homicide.Role = knowledge.OwnRole

        homicide.IsTraitor = knowledge.IsTraitor

        homicide.IsGunner = knowledge.IsGunner

        homicide.IsPolice = knowledge.IsPolice

        homicide.IsMainTraitor = knowledge.IsMainTraitor

        homicide.Variant = knowledge.Variant

        --------------------------------------------------
        -- KNOWLEDGE STATISTICS
        --------------------------------------------------

        homicide.KnownTraitorCount =
            #knowledge.KnownTraitors

        homicide.KnownNonTraitorCount =
            #knowledge.KnownNonTraitors

        homicide.UnidentifiedPlayerCount =
            #knowledge.UnidentifiedPlayers

        homicide.SuspiciousPlayerCount =
            #knowledge.SuspiciousPlayers

        homicide.LastKnowledgeUpdate =
            knowledge.LastUpdate

        --------------------------------------------------
        -- THINK STATISTICS
        --------------------------------------------------

        self.BotThinkCount =
            self.BotThinkCount + 1
    end,

    --------------------------------------------------
    -- BOT DEATH
    --------------------------------------------------

    OnBotDeath = function(self, context, bot, state)

        if state and state.homicide then

            state.homicide.Active = false
        end
    end,

    --------------------------------------------------
    -- BOT RAGDOLL
    --------------------------------------------------

    OnBotRagdollStart = function(self, context, bot, state)

        if state and state.homicide then

            state.homicide.Ragdolled = true
        end
    end,

    --------------------------------------------------
    -- BOT RECOVERED
    --------------------------------------------------

    OnBotRecovered = function(self, context, bot, state)

        if state and state.homicide then

            state.homicide.Ragdolled = false
        end
    end,

    --------------------------------------------------
    -- BOT REMOVED
    --------------------------------------------------

    OnBotRemoved = function(self, context, bot, state)

        if state then

            state.homicide = nil
        end
    end,

    --------------------------------------------------
    -- VARIANT LOOKUP
    --------------------------------------------------

    GetVariant = function(self, context)

        if not istable(context) or
            not isstring(context.ModeVariant) then

            return nil
        end

        local variant =
            string.lower(context.ModeVariant)

        if self.Variants[variant] then

            return variant
        end

        return nil
    end,

    --------------------------------------------------
    -- ROLE DESCRIPTION
    --------------------------------------------------

    GetRoleDescription = function(self, role)

        local descriptions = {

            innocent =
                "Survive, observe suspicious activity and protect yourself.",

            traitor =
                "Eliminate the opposing players without exposing your identity.",

            gunner =
                "Use your concealed firearm to help eliminate the murderer.",

            police =
                "Enforce the law and respond to threats.",

            unassigned =
                "Waiting for role assignment."
        }

        return descriptions[role] or "Unknown role."
    end
})