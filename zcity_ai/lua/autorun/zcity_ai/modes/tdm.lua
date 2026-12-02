--[[
    ZCAI - Team Deathmatch

    Z-City source ID: tdm
    ZCAI ID: tdm

    Intelligence planned:
      - Team identification
      - Ally coordination
      - Enemy recognition
      - Tactical positioning
      - Weapon selection
      - Team survival
]]

if not SERVER then return end

ZCAI.RegisterMode("tdm", {

    DisplayName = "Team Deathmatch",

    Description =
        "Two opposing factions fighting in tactical engagements.",

    Priority = 20,

    SourceIDs = {
        "tdm"
    },

    TeamIDs = {

        [0] = {
            ID = "terrorist",
            DisplayName = "Terrorist"
        },

        [1] = {
            ID = "counter_terrorist",
            DisplayName = "Counter-Terrorist"
        }
    },

    --------------------------------------------------
    -- INITIALIZE
    --------------------------------------------------

    Initialize = function(self, framework)

        self.Enabled = true

        self.ActiveContext = nil

        framework.Log(
            "[TDM] Mode definition initialized."
        )

        return true
    end,

    --------------------------------------------------
    -- ACTIVATE
    --------------------------------------------------

    OnActivate = function(self, context, previousMode)

        self.ActiveContext = context

        print(
            "[ZCAI] [TDM] Team Deathmatch activated."
        )
    end,

    --------------------------------------------------
    -- DEACTIVATE
    --------------------------------------------------

    OnDeactivate = function(self, context, nextMode)

        print(
            "[ZCAI] [TDM] Deactivated. Next mode: " ..
            tostring(nextMode)
        )

        self.ActiveContext = nil
    end,

    --------------------------------------------------
    -- TEAM LOOKUP
    --------------------------------------------------

    GetTeam = function(self, teamID)

        return self.TeamIDs[teamID]
    end
})