--[[
    ZCAI - Riot

    Z-City source ID: riot
    ZCAI ID: riot

    Asymmetric combat between:
      - Riot police
      - Armed protesters

    Intelligence planned:
      - Faction recognition
      - Asymmetric tactical behavior
      - Crowd awareness
      - Group coordination
      - Melee combat
      - Threat assessment
]]

if not SERVER then return end

ZCAI.RegisterMode("riot", {

    DisplayName = "Riot",

    Description =
        "Asymmetric combat between riot police and protesters.",

    Priority = 50,

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[RIOT] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [RIOT] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [RIOT] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end
})