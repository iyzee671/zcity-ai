--[[
    ZCAI - PathOwOgen

    Z-City source ID: pathowogen
    ZCAI ID: pathowogen

    Infection-based survival mode.

    Intelligence planned:
      - Infection awareness
      - Infection-state recognition
      - Survivor behavior
      - Infected behavior
      - Threat avoidance
      - Contagion-related decisions
      - Extraction and survival behavior
]]

if not SERVER then return end

ZCAI.RegisterMode("pathowogen", {

    DisplayName = "PathOwOgen",

    Description =
        "Infection-based survival, contagion and extraction gameplay.",

    Priority = 60,

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[PATHOWOGEN] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [PATHOWOGEN] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [PATHOWOGEN] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end
})