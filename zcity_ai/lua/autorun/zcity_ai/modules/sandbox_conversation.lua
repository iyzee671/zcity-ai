--[[
    ZCAI - Sandbox Conversation Layer
    Version: 0.1.0

    Runs one short follow-up beat after a successful autonomous greeting:
      - observes the greeting event emitted by sandbox_cognition
      - waits for the greeting animation/voice cooldowns to clear
      - verifies that the original target is still alive, visible and nearby
      - plays one random Z-City hg_phrase-style voice line
      - performs the native hg_hand_gesture thumb_up animation

    The layer is per-bot and does not infer a relationship change. It never
    asks a fakeclient to execute a client console command.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("sandbox_conversation", {

    Priority = 60,

    Dependencies = {
        "bot_management",
        "perception",
        "sandbox_cognition",
        "zcity_communication"
    },

    Initialize = function(self, framework)

        local Communication = framework.ZCityCommunication

        if not istable(Communication) or
            not isfunction(Communication.SocialFollowUp) then
            framework.Log("[SANDBOX CONVERSATION] Communication API unavailable.")
            return false
        end

        local API = {}

        API.Version = "0.1.0"

        API.Settings = {
            FollowUpDelayMin = 2.75,
            FollowUpDelayMax = 3.75,
            MaximumTargetDistance = 400,
            PendingLifetime = 9
        }

        API.Statistics = {
            GreetingsObserved = 0,
            FollowUpsScheduled = 0,
            FollowUpsAttempted = 0,
            FollowUpsCompleted = 0,
            FollowUpsFailed = 0,
            FollowUpsCancelled = 0
        }

        framework.SandboxConversation = API

        local function Log(message)
            framework.Log("[SANDBOX CONVERSATION] " .. tostring(message))
        end

        function API.CreateState()
            return {
                Schema = 1,
                LastGreetingAt = 0,
                Pending = nil,
                LastFollowUp = nil,
                Statistics = {
                    GreetingsObserved = 0,
                    FollowUpsScheduled = 0,
                    FollowUpsAttempted = 0,
                    FollowUpsCompleted = 0,
                    FollowUpsFailed = 0,
                    FollowUpsCancelled = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.sandboxConversation) or
                state.sandboxConversation.Schema ~= 1 then
                state.sandboxConversation = API.CreateState()
            end

            return state.sandboxConversation
        end

        function API.ShouldQueueGreeting(greetingAt, anyPlayed, lastGreetingAt)
            greetingAt = tonumber(greetingAt)
            lastGreetingAt = tonumber(lastGreetingAt) or 0

            return isnumber(greetingAt) and
                greetingAt > lastGreetingAt and
                anyPlayed == true
        end

        function API.IsValidGreetingTarget(greeting)
            local target = istable(greeting) and greeting.Target or nil
            return IsValid(target) and target:IsPlayer()
        end

        function API.IsFollowUpDue(now, dueAt, expiresAt)
            now = tonumber(now)
            dueAt = tonumber(dueAt)
            expiresAt = tonumber(expiresAt)

            if not now or not dueAt or not expiresAt then
                return false
            end

            return now >= dueAt and now <= expiresAt
        end

        local function FindVisibleTarget(bot, target, state)
            local perception = state and state.perception
            if not istable(perception) or not istable(perception.NearbyPlayers) then
                return false
            end

            for _, record in ipairs(perception.NearbyPlayers) do
                if istable(record) and
                    record.Entity == target and
                    record.Visible == true and
                    IsValid(record.Entity) then
                    return true
                end
            end

            return false
        end

        local function FaceTarget(bot, target)
            if not IsValid(bot) or not IsValid(target) then return end

            local direction = target:WorldSpaceCenter() - bot:EyePos()
            if direction:LengthSqr() <= 1 then return end

            local current = bot:EyeAngles()
            bot:SetEyeAngles(Angle(current.p, direction:Angle().y, current.r))
        end

        local function ObserveGreeting(bot, brain, conversation, now)
            local greeting = brain and brain.LastGreeting
            if not istable(greeting) then return end

            if not API.ShouldQueueGreeting(
                greeting.At,
                greeting.AnyPlayed,
                conversation.LastGreetingAt
            ) then
                -- Record new failed greeting attempts too, so they are not
                -- reconsidered on every Think callback.
                if isnumber(greeting.At) and
                    greeting.At > (conversation.LastGreetingAt or 0) then
                    conversation.LastGreetingAt = greeting.At
                end
                return
            end

            conversation.LastGreetingAt = greeting.At
            conversation.Statistics.GreetingsObserved =
                conversation.Statistics.GreetingsObserved + 1
            API.Statistics.GreetingsObserved =
                API.Statistics.GreetingsObserved + 1

            if not API.IsValidGreetingTarget(greeting) then
                return
            end

            local target = greeting.Target

            local nowTime = now or CurTime()
            local delay = math.Rand(
                API.Settings.FollowUpDelayMin,
                API.Settings.FollowUpDelayMax
            )

            conversation.Pending = {
                Target = target,
                QueuedAt = nowTime,
                DueAt = nowTime + delay,
                ExpiresAt = nowTime + API.Settings.PendingLifetime
            }

            conversation.Statistics.FollowUpsScheduled =
                conversation.Statistics.FollowUpsScheduled + 1
            API.Statistics.FollowUpsScheduled =
                API.Statistics.FollowUpsScheduled + 1
        end

        function API.UpdateBot(bot, state, now)
            if not IsValid(bot) or not istable(state) then return nil end

            local conversation = API.EnsureState(bot, state)
            if not conversation then return nil end

            now = tonumber(now) or CurTime()

            local brain = state.sandboxCognition
            ObserveGreeting(bot, brain, conversation, now)

            local pending = conversation.Pending
            if not istable(pending) then return conversation end

            local target = pending.Target

            if not IsValid(target) or not target:IsPlayer() or not target:Alive() then
                conversation.Pending = nil
                conversation.Statistics.FollowUpsCancelled =
                    conversation.Statistics.FollowUpsCancelled + 1
                API.Statistics.FollowUpsCancelled =
                    API.Statistics.FollowUpsCancelled + 1
                return conversation
            end

            if now > pending.ExpiresAt then
                conversation.Pending = nil
                conversation.Statistics.FollowUpsCancelled =
                    conversation.Statistics.FollowUpsCancelled + 1
                API.Statistics.FollowUpsCancelled =
                    API.Statistics.FollowUpsCancelled + 1
                return conversation
            end

            if now < pending.DueAt then
                return conversation
            end

            local distance = bot:GetPos():Distance(target:GetPos())
            if distance > API.Settings.MaximumTargetDistance or
                not FindVisibleTarget(bot, target, state) then
                return conversation
            end

            FaceTarget(bot, target)

            conversation.Statistics.FollowUpsAttempted =
                conversation.Statistics.FollowUpsAttempted + 1
            API.Statistics.FollowUpsAttempted =
                API.Statistics.FollowUpsAttempted + 1

            local result = Communication.SocialFollowUp(bot)
            local successful = result and result.AnyPlayed == true

            conversation.LastFollowUp = {
                At = now,
                Target = target,
                AnyPlayed = successful,
                PhrasePlayed = result and result.PhrasePlayed == true or false,
                PhraseResult = result and tostring(result.PhraseResult) or "unavailable",
                GesturePlayed = result and result.GesturePlayed == true or false,
                GestureResult = result and tostring(result.GestureResult) or "unavailable"
            }

            if successful then
                conversation.Statistics.FollowUpsCompleted =
                    conversation.Statistics.FollowUpsCompleted + 1
                API.Statistics.FollowUpsCompleted =
                    API.Statistics.FollowUpsCompleted + 1
            else
                conversation.Statistics.FollowUpsFailed =
                    conversation.Statistics.FollowUpsFailed + 1
                API.Statistics.FollowUpsFailed =
                    API.Statistics.FollowUpsFailed + 1
            end

            -- This is intentionally a one-shot action, not an idle chatter
            -- loop. A later interaction can schedule another conversation.
            conversation.Pending = nil

            return conversation
        end

        function API.GetStatus(bot, state)
            local conversation = API.EnsureState(bot, state)
            if not conversation then return nil end

            local pending = conversation.Pending

            return {
                Version = API.Version,
                Pending = istable(pending),
                PendingTarget = istable(pending) and
                    IsValid(pending.Target) and pending.Target:Nick() or nil,
                DueAt = istable(pending) and pending.DueAt or nil,
                LastFollowUp = istable(conversation.LastFollowUp) and
                    table.Copy(conversation.LastFollowUp) or nil,
                Statistics = table.Copy(conversation.Statistics)
            }
        end

        function API.RunSelfTest(firstBot, secondBot)
            local result = {
                Passed = 0,
                Failed = 0,
                Checks = {}
            }

            local function Check(name, passed, details)
                result.Checks[#result.Checks + 1] = {
                    Name = name,
                    Passed = passed == true,
                    Details = tostring(details or "")
                }

                if passed then
                    result.Passed = result.Passed + 1
                else
                    result.Failed = result.Failed + 1
                end
            end

            local now = CurTime()
            local due = API.Settings.FollowUpDelayMin
            local expires = API.Settings.PendingLifetime

            Check(
                "Communication follow-up API is available",
                isfunction(Communication.SocialFollowUp),
                "Random phrase plus native thumb-up gesture."
            )

            Check(
                "Only a new successful greeting is queued",
                API.ShouldQueueGreeting(now + 1, true, now) and
                    not API.ShouldQueueGreeting(now, true, now) and
                    not API.ShouldQueueGreeting(now + 1, false, now),
                "New timestamp and at least one successful greeting channel are required."
            )

            Check(
                "Follow-up waits beyond the initial gesture cooldown",
                due > 2,
                tostring(due)
            )

            Check(
                "Follow-up deadline is inside its expiry window",
                expires > API.Settings.FollowUpDelayMax,
                tostring(expires) .. " > " .. tostring(API.Settings.FollowUpDelayMax)
            )

            Check(
                "Due-time gate rejects early and expired actions",
                not API.IsFollowUpDue(now, now + 1, now + 5) and
                    API.IsFollowUpDue(now + 2, now + 1, now + 5) and
                    not API.IsFollowUpDue(now + 6, now + 1, now + 5),
                "Early=false, in-window=true, expired=false."
            )

            local firstState = IsValid(firstBot) and framework.GetBotState(firstBot) or nil
            local secondState = IsValid(secondBot) and framework.GetBotState(secondBot) or nil
            local firstConversation = istable(firstState) and
                API.EnsureState(firstBot, firstState) or nil
            local secondConversation = istable(secondState) and
                API.EnsureState(secondBot, secondState) or nil

            Check(
                "Per-bot conversation state exists",
                istable(firstConversation),
                IsValid(firstBot) and firstBot:Nick() or "No managed bot available."
            )

            Check(
                "Conversation state is isolated between bots",
                istable(firstConversation) and
                    istable(secondConversation) and
                    firstConversation ~= secondConversation and
                    firstConversation.Statistics ~= secondConversation.Statistics,
                IsValid(secondBot) and secondBot:Nick() or "A second managed bot is required."
            )

            Check(
                "Greeting event requires a valid player target",
                IsValid(firstBot) and
                    API.IsValidGreetingTarget({Target = firstBot}) and
                    not API.IsValidGreetingTarget({}),
                "A player entity is required; missing targets are rejected."
            )

            return result
        end

        self.OnBotCreated = function(module, bot, state)
            API.EnsureState(bot, state)
        end

        self.OnBotSpawn = function(module, bot, state)
            API.EnsureState(bot, state)
        end

        self.OnBotThink = function(module, bot, state)
            if framework.ActiveModeID ~= "sandbox" then return end
            if not framework.CanBotAct(bot) then return end

            API.UpdateBot(bot, state, CurTime())
        end

        concommand.Add("zcity_ai_sandbox_conversation", function(ply)
            if not framework.IsAuthorized(ply) then return end

            Log("========== SANDBOX CONVERSATION ==========")
            Log("Version: " .. API.Version)
            Log("Active mode: " .. tostring(framework.ActiveModeID))

            for bot, state in pairs(framework.Bots) do
                if not IsValid(bot) then continue end

                local status = API.GetStatus(bot, state)
                if not status then continue end

                Log("------------------------------------------")
                Log("Bot: " .. bot:Nick())
                Log("Pending: " .. tostring(status.Pending))
                Log("Pending target: " .. tostring(status.PendingTarget or "none"))
                local lastFollowUpState = "none"
                if status.LastFollowUp then
                    lastFollowUpState = status.LastFollowUp.AnyPlayed and "played" or "failed"
                end

                Log("Last follow-up: " .. lastFollowUpState)

                if status.LastFollowUp then
                    Log("Phrase: " .. tostring(status.LastFollowUp.PhrasePlayed) ..
                        " (" .. tostring(status.LastFollowUp.PhraseResult) .. ")")
                    Log("Gesture: " .. tostring(status.LastFollowUp.GesturePlayed) ..
                        " (" .. tostring(status.LastFollowUp.GestureResult) .. ")")
                end

                Log("Scheduled/attempted/completed/failed/cancelled: " ..
                    status.Statistics.FollowUpsScheduled .. "/" ..
                    status.Statistics.FollowUpsAttempted .. "/" ..
                    status.Statistics.FollowUpsCompleted .. "/" ..
                    status.Statistics.FollowUpsFailed .. "/" ..
                    status.Statistics.FollowUpsCancelled)
            end

            Log("Totals observed/scheduled/attempted/completed/failed/cancelled: " ..
                API.Statistics.GreetingsObserved .. "/" ..
                API.Statistics.FollowUpsScheduled .. "/" ..
                API.Statistics.FollowUpsAttempted .. "/" ..
                API.Statistics.FollowUpsCompleted .. "/" ..
                API.Statistics.FollowUpsFailed .. "/" ..
                API.Statistics.FollowUpsCancelled)
            Log("==========================================")
        end)

        concommand.Add("zcity_ai_sandbox_conversation_test", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local bots = {}
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    bots[#bots + 1] = bot
                end
            end

            local result = API.RunSelfTest(bots[1], bots[2])

            Log("========== SANDBOX CONVERSATION TEST ==========")

            for _, check in ipairs(result.Checks) do
                Log(
                    "[" .. (check.Passed and "PASS" or "FAIL") .. "] " ..
                    check.Name .. " - " .. check.Details
                )
            end

            Log("Checks: " .. #result.Checks ..
                " | passed: " .. result.Passed ..
                " | failed: " .. result.Failed)
            Log("===============================================")
        end)

        Log("Sandbox conversation layer v" .. API.Version .. " initialized.")
        Log("One delayed hg_phrase-style line and hg_hand_gesture thumb_up follow-up enabled.")

        return true
    end
})
