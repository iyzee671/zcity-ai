--[[
    ZCAI - Gang Wars

    Z-City source ID: gwars
    ZCAI ID: gang_wars

    Intelligence planned:
      - Gang/faction identification
      - Ally coordination
      - Enemy detection
      - Street-level combat
      - Group positioning
      - Tactical retreat
]]

if not SERVER then return end

ZCAI.RegisterMode("gang_wars", {

    DisplayName = "Gang Wars",

    Description =
        "Street-level faction shootouts between opposing groups.",

    Priority = 40,

    SourceIDs = {
        "gwars"
    },

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[GANG WARS] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [GANG WARS] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [GANG WARS] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end
})