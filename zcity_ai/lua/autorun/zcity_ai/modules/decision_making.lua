--[[
    ZCAI - Decision Making
    Version: 1.0.0

    Responsibilities:
      - Register AI actions
      - Evaluate action eligibility
      - Evaluate generic context restrictions
      - Calculate action utility
      - Select the highest-utility action
      - Manage action transitions
      - Execute action lifecycle callbacks
      - Handle interrupted bot actions

    This module is gamemode-agnostic.

    It does not directly access:
      - Z-City round state
      - Z-City role fields
      - Z-City team APIs
      - Z-City relationship APIs

    All game-specific information comes from
    the standardized framework context.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("decision_making", {

    Priority = 50,

    Dependencies = {
        "bot_management",
        "perception"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.Decision = {}

        local API = framework.Decision

        API.Actions = {}

        --------------------------------------------------
        -- REGISTER ACTION
        --------------------------------------------------

        function API.RegisterAction(
            identifier,
            definition
        )
            if not isstring(identifier) or
                identifier == "" then

                return false
            end

            if not istable(definition) then
                return false
            end

            identifier = string.lower(identifier)

            if API.Actions[identifier] then

                framework.Log(
                    "[DECISION] Duplicate action: " ..
                    identifier
                )

                return false
            end

            if not isfunction(definition.Utility) then

                framework.Log(
                    "[DECISION] Action '" ..
                    identifier ..
                    "' requires a Utility function."
                )

                return false
            end

            definition.ID = identifier

            definition.Enabled =
                definition.Enabled ~= false

            definition.Weight =
                tonumber(definition.Weight) or 1

            API.Actions[identifier] =
                definition

            framework.Log(
                "[DECISION] Registered action: " ..
                identifier
            )

            return true
        end

        --------------------------------------------------
        -- REMOVE ACTION
        --------------------------------------------------

        function API.RemoveAction(identifier)

            if not isstring(identifier) then
                return false
            end

            identifier = string.lower(identifier)

            local action =
                API.Actions[identifier]

            if not action then
                return false
            end

            API.Actions[identifier] = nil

            return true
        end

        --------------------------------------------------
        -- GET ACTION
        --------------------------------------------------

        function API.GetAction(identifier)

            if not isstring(identifier) then
                return nil
            end

            return API.Actions[
                string.lower(identifier)
            ]
        end

        --------------------------------------------------
        -- ACTION CALLBACK
        --------------------------------------------------

        local function RunActionCallback(
            action,
            callbackName,
            bot,
            state,
            context,
            ...
        )
            if not istable(action) then
                return false
            end

            local callback =
                action[callbackName]

            if not isfunction(callback) then
                return true
            end

            local success, result = pcall(
                callback,
                action,
                bot,
                state,
                context,
                ...
            )

            if not success then

                framework.Log(
                    "[DECISION] Action '" ..
                    tostring(action.ID) ..
                    "' callback '" ..
                    callbackName ..
                    "' failed: " ..
                    tostring(result)
                )

                return false
            end

            return true, result
        end

        --------------------------------------------------
        -- VALIDATE CONTEXT
        --------------------------------------------------

        local function GetContext(bot, state)

            if not isfunction(framework.BuildContext) then

                framework.Log(
                    "[DECISION] Framework context API unavailable."
                )

                return nil
            end

            local success, context = pcall(
                framework.BuildContext,
                bot,
                state
            )

            if not success or not istable(context) then

                framework.Log(
                    "[DECISION] Context construction failed: " ..
                    tostring(context)
                )

                return nil
            end

            return context
        end

        --------------------------------------------------
        -- ACTION ELIGIBILITY
        --------------------------------------------------

        function API.CanRunAction(
            action,
            bot,
            state,
            context
        )
            if not istable(action) or
                not IsValid(bot) or
                not istable(state) then

                return false
            end

            if action.Enabled == false then
                return false
            end

            context = context or
                GetContext(bot, state)

            if not istable(context) then
                return false
            end

            --------------------------------------------------
            -- MODE RESTRICTION
            --------------------------------------------------

            if istable(action.Modes) then

                if not isstring(context.Mode) then
                    return false
                end

                if not action.Modes[context.Mode] then
                    return false
                end
            end

            --------------------------------------------------
            -- ROLE RESTRICTION
            --------------------------------------------------

            if istable(action.Roles) then

                if not isstring(context.Role) then
                    return false
                end

                if not action.Roles[context.Role] then
                    return false
                end
            end

            --------------------------------------------------
            -- TEAM RESTRICTION
            --------------------------------------------------

            if istable(action.Teams) then

                if context.Team == nil then
                    return false
                end

                if not action.Teams[context.Team] then
                    return false
                end
            end

            --------------------------------------------------
            -- CUSTOM ELIGIBILITY
            --------------------------------------------------

            if isfunction(action.CanRun) then

                local success, allowed =
                    RunActionCallback(
                        action,
                        "CanRun",
                        bot,
                        state,
                        context
                    )

                if not success or allowed ~= true then
                    return false
                end
            end

            return true
        end

        --------------------------------------------------
        -- EVALUATE ACTION
        --------------------------------------------------

        function API.EvaluateAction(
            action,
            bot,
            state,
            context
        )
            if not API.CanRunAction(
                action,
                bot,
                state,
                context
            ) then

                return nil
            end

            local success, utility =
                RunActionCallback(
                    action,
                    "Utility",
                    bot,
                    state,
                    context
                )

            if not success or
                not isnumber(utility) then

                return nil
            end

            local weight =
                tonumber(action.Weight) or 1

            return utility * weight
        end

        --------------------------------------------------
        -- SELECT BEST ACTION
        --------------------------------------------------

        function API.SelectAction(
            bot,
            state,
            context
        )
            if not IsValid(bot) or
                not istable(state) then

                return nil, nil
            end

            context = context or
                GetContext(bot, state)

            if not istable(context) then
                return nil, nil
            end

            local bestAction = nil

            local bestUtility = -math.huge

            for _, action in pairs(API.Actions) do

                local utility =
                    API.EvaluateAction(
                        action,
                        bot,
                        state,
                        context
                    )

                if not isnumber(utility) then
                    continue
                end

                if utility > bestUtility then

                    bestUtility = utility

                    bestAction = action
                end
            end

            if not bestAction then
                return nil, nil
            end

            return bestAction, bestUtility
        end

        --------------------------------------------------
        -- STOP CURRENT ACTION
        --------------------------------------------------

        function API.StopCurrentAction(
            bot,
            state,
            context,
            reason
        )
            if not istable(state) or
                not istable(state.decision) then

                return false
            end

            local decision =
                state.decision

            local currentAction =
                decision.CurrentAction

            if currentAction then

                RunActionCallback(
                    currentAction,
                    "OnStop",
                    bot,
                    state,
                    context,
                    reason
                )
            end

            decision.CurrentAction = nil

            decision.CurrentUtility = nil

            decision.ActionStartedAt = nil

            decision.CurrentContext = nil

            decision.LastTransition = CurTime()

            decision.LastStopReason =
                reason

            return true
        end

        --------------------------------------------------
        -- CREATE DECISION STATE
        --------------------------------------------------

        function API.CreateState()

            return {

                CurrentAction = nil,

                CurrentUtility = nil,

                ActionStartedAt = nil,

                CurrentContext = nil,

                LastEvaluation = 0,

                LastTransition = 0,

                LastStopReason = nil,

                EvaluationCount = 0,

                TransitionCount = 0
            }
        end

        --------------------------------------------------
        -- UPDATE BOT DECISION
        --------------------------------------------------

        function API.Update(bot, state)

            if not IsValid(bot) or
                not istable(state) then

                return nil
            end

            if not CONFIG.DecisionEnabled then
                return nil
            end

            --------------------------------------------------
            -- ACTION PERMISSION
            --------------------------------------------------

            if not framework.CanBotAct(bot) then

                if state.decision then

                    local context =
                        GetContext(bot, state)

                    API.StopCurrentAction(
                        bot,
                        state,
                        context,
                        "cannot act"
                    )
                end

                return nil
            end

            --------------------------------------------------
            -- DECISION STATE
            --------------------------------------------------

            if not istable(state.decision) then

                state.decision =
                    API.CreateState()
            end

            local decision =
                state.decision

            --------------------------------------------------
            -- GENERIC CONTEXT
            --------------------------------------------------

            local context =
                GetContext(bot, state)

            if not context then
                return nil
            end

            context.Decision =
                decision

            --------------------------------------------------
            -- SELECT ACTION
            --------------------------------------------------

            local nextAction, utility =
                API.SelectAction(
                    bot,
                    state,
                    context
                )

            local previousAction =
                decision.CurrentAction

            --------------------------------------------------
            -- ACTION TRANSITION
            --------------------------------------------------

            if previousAction ~= nextAction then

                if previousAction then

                    RunActionCallback(
                        previousAction,
                        "OnStop",
                        bot,
                        state,
                        context,
                        "replaced"
                    )
                end

                decision.CurrentAction =
                    nextAction

                decision.CurrentUtility =
                    utility

                decision.ActionStartedAt =
                    nextAction and CurTime() or nil

                decision.CurrentContext =
                    context

                decision.LastTransition =
                    CurTime()

                decision.TransitionCount =
                    (decision.TransitionCount or 0) + 1

                if nextAction then

                    RunActionCallback(
                        nextAction,
                        "OnStart",
                        bot,
                        state,
                        context
                    )
                end

            else

                decision.CurrentUtility =
                    utility

                decision.CurrentContext =
                    context
            end

            --------------------------------------------------
            -- ACTION UPDATE
            --------------------------------------------------

            if decision.CurrentAction then

                RunActionCallback(
                    decision.CurrentAction,
                    "OnUpdate",
                    bot,
                    state,
                    context,
                    utility
                )
            end

            --------------------------------------------------
            -- UPDATE STATISTICS
            --------------------------------------------------

            decision.LastEvaluation =
                CurTime()

            decision.EvaluationCount =
                (decision.EvaluationCount or 0) + 1

            return decision.CurrentAction
        end

        --------------------------------------------------
        -- BOT CREATED
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)

            state.decision =
                API.CreateState()
        end

        --------------------------------------------------
        -- BOT SPAWN
        --------------------------------------------------

        self.OnBotSpawn = function(module, bot, state)

            if state.decision then

                API.StopCurrentAction(
                    bot,
                    state,
                    framework.BuildContext(bot, state),
                    "spawned"
                )
            end

            state.decision =
                API.CreateState()
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            if state.decision then

                API.StopCurrentAction(
                    bot,
                    state,
                    framework.BuildContext(bot, state),
                    "died"
                )
            end
        end

        --------------------------------------------------
        -- BOT RAGDOLL
        --------------------------------------------------

        self.OnBotRagdollStart = function(module, bot, state)

            if state.decision then

                API.StopCurrentAction(
                    bot,
                    state,
                    framework.BuildContext(bot, state),
                    "ragdolled"
                )
            end
        end

        --------------------------------------------------
        -- BOT RECOVERED
        --------------------------------------------------

        self.OnBotRecovered = function(module, bot, state)

            if not state.decision then

                state.decision =
                    API.CreateState()
            end
        end

        --------------------------------------------------
        -- ROUND INACTIVE
        --------------------------------------------------

        self.OnBotRoundInactive = function(module, bot, state)

            if state.decision then

                API.StopCurrentAction(
                    bot,
                    state,
                    framework.BuildContext(bot, state),
                    "round inactive"
                )
            end
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            if not CONFIG.DecisionEnabled then
                return
            end

            local interval =
                tonumber(CONFIG.DecisionInterval) or 0.25

            local decision =
                state.decision

            if decision and
                CurTime() - (decision.LastEvaluation or 0) <
                interval then

                return
            end

            API.Update(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- STATUS REPORT
        --------------------------------------------------

        function API.PrintStatus(bot, state, output)

            output = output or framework.Log

            if not istable(state.decision) then

                output("Decision state: unavailable")

                return
            end

            local decision =
                state.decision

            output(
                "Current action: " ..
                tostring(
                    decision.CurrentAction and
                    decision.CurrentAction.ID or
                    "none"
                )
            )

            output(
                "Action utility: " ..
                tostring(decision.CurrentUtility)
            )

            output(
                "Registered actions: " ..
                table.Count(API.Actions)
            )

            output(
                "Last evaluation: " ..
                tostring(decision.LastEvaluation)
            )

            output(
                "Evaluation count: " ..
                tostring(decision.EvaluationCount)
            )

            output(
                "Transition count: " ..
                tostring(decision.TransitionCount)
            )

            output(
                "Last stop reason: " ..
                tostring(decision.LastStopReason)
            )

            output(
                "Context adapter: " ..
                tostring(
                    decision.CurrentContext and
                    decision.CurrentContext.AdapterID or
                    "none"
                )
            )
        end

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[DECISION] Generic utility-based decision system initialized."
        )

        framework.Log(
            "[DECISION] Registered actions: " ..
            table.Count(API.Actions)
        )

        framework.Log(
            "[DECISION] Gamemode-independent context enabled."
        )

        return true
    end
})