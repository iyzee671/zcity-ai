--[[
    ZCAI - Long Team Deathmatch

    ZCAI ID: long_tdm
    Parent source mode: tdm

    This is a separate behavior profile.
    It is not assumed to be a separate Z-City mode
    table in the current server's registry.

    Intelligence planned:
      - Extended team coordination
      - Tactical resource management
      - Longer-term positioning
      - Weapon and equipment management
      - Team survival
]]

if not SERVER then return end

ZCAI.RegisterMode("long_tdm", {

    DisplayName = "Long Team Deathmatch",

    Description =
        "Extended team-based engagements with longer-term tactical decisions.",

    Priority = 21,

    ParentMode = "tdm",

    SourceIDs = {
        "tdm"
    },

    AcceptedVariants = {
        "longtdm",
        "long_tdm"
    },

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[LONG TDM] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [LONG TDM] Activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [LONG TDM] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end
})