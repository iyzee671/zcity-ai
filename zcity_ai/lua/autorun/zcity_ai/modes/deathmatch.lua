--[[
    ZCAI - Deathmatch

    Z-City source ID: dm
    ZCAI ID: deathmatch

    Intelligence planned:
      - Free-for-all threat recognition
      - Individual survival
      - Target selection
      - Weapon selection
      - Combat positioning
]]

if not SERVER then return end

ZCAI.RegisterMode("deathmatch", {

    DisplayName = "Deathmatch",

    Description =
        "Free-for-all combat between individual players.",

    Priority = 30,

    SourceIDs = {
        "dm"
    },

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[DEATHMATCH] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [DEATHMATCH] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [DEATHMATCH] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end
})