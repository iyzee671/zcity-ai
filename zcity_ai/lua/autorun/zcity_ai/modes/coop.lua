--[[
    ZCAI - CO-OP

    Z-City source ID: coop
    ZCAI ID: coop

    Cooperative gameplay.

    Intelligence planned:
      - Cooperative player recognition
      - Objective awareness
      - AI threat prioritization
      - Group survival
      - Teammate assistance
      - Scenario progression
]]

if not SERVER then return end

ZCAI.RegisterMode("coop", {

    DisplayName = "CO-OP",

    Description =
        "Cooperative scenarios involving map objectives and AI threats.",

    Priority = 70,

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[CO-OP] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [CO-OP] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [CO-OP] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end
})