--[[
    ZCAI - Sandbox Cognitive Core
    Version: 0.1.3

    First active Sandbox brain milestone.

    Current capability:
      - Per-bot social need state
      - Goal generation from each bot's own visible-player observations
      - Neutral/ally target evaluation; explicit enemies are never approached
      - Utility-based intent selection through the generic decision module
      - Persistent social approach goal with movement-aware route replanning
      - Close-range Z-City greeting using native phrase/gesture pathways
      - Per-bot interaction cooldowns and diagnostics

    This module deliberately does not assign friendship, hostility or teams.
    Those require further interaction/reputation reasoning stages.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("sandbox_cognition", {

    Priority = 55,

    Dependencies = {
        "bot_management",
        "perception",
        "locomotion",
        "social_relationships",
        "sandbox_familiarity",
        "decision_making",
        "zcity_communication"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config
        local Decision = framework.Decision
        local Perception = framework.Perception
        local Locomotion = framework.Locomotion
        local Social = framework.SocialRelationships
        local Familiarity = framework.SandboxFamiliarity
        local Communication = framework.ZCityCommunication

        if not istable(Decision) or
            not isfunction(Decision.RegisterAction) or
            not istable(Perception) or
            not istable(Locomotion) or
            not istable(Social) or
            not istable(Familiarity) or
            not isfunction(Familiarity.RecordInteraction) or
            not istable(Communication) then

            framework.Log("[SANDBOX BRAIN] Required dependency API unavailable.")
            return false
        end

        local API = {}

        API.Version = "0.1.3"
        API.ActionID = "sandbox_socialize"

        API.Settings = {
            MaxSocialDistance = 900,
            InteractionDistance = 230,
            RevisitCooldown = 90,
            MinimumSocialNeed = 0.35,
            SocialNeedStart = 0.72,
            SocialNeedRecoveryPerSecond = 0.0045,
            RouteUpdateInterval = 1.25,
            RouteReplanDistance = 110,
            RouteStandoffDistance = 175,
            ThinkInterval = 0.25
        }

        API.Statistics = {
            Thinks = 0,
            GoalsGenerated = 0,
            GoalsStarted = 0,
            RoutesPlanned = 0,
            RouteFailures = 0,
            GreetingsAttempted = 0,
            GreetingsCompleted = 0,
            GreetingsFailed = 0,
            GoalsCancelled = 0
        }

        framework.SandboxCognition = API

        local function Log(message)
            framework.Log("[SANDBOX BRAIN] " .. tostring(message))
        end

        local function Clamp(value, minimum, maximum)
            return math.max(minimum, math.min(maximum, value))
        end

        function API.CreateState()
            local now = CurTime()

            return {
                Schema = 2,
                CreatedAt = now,

                Needs = {
                    Social = API.Settings.SocialNeedStart,
                    Safety = 0.75,
                    Curiosity = 0.45,
                    Cooperation = 0.5
                },

                ActiveIntent = nil,
                ActiveTarget = nil,
                CandidateTarget = nil,
                CandidateScore = nil,

                RecentInteractions = {},

                GoalStartedAt = nil,
                LastThinkAt = now,
                LastNeedUpdate = now,
                LastRoutePlanAt = 0,
                NextRoutePlanAt = 0,
                LastPlannedTargetPosition = nil,
                RouteDestination = nil,
                RouteOwned = false,
                NextCommunicationAt = 0,

                LastResult = nil,
                LastResultAt = 0,

                Statistics = {
                    Thinks = 0,
                    GoalsStarted = 0,
                    GoalsCompleted = 0,
                    GoalsCancelled = 0,
                    RoutesPlanned = 0,
                    RouteFailures = 0,
                    GreetingsAttempted = 0,
                    GreetingsCompleted = 0,
                    GreetingsFailed = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.sandboxCognition) or
                state.sandboxCognition.Schema ~= 2 then
                state.sandboxCognition = API.CreateState()
            end

            return state.sandboxCognition
        end

        function API.ScoreCandidate(
            distance,
            disposition,
            socialNeed,
            isHuman,
            lastInteractionAt,
            now
        )
            distance = tonumber(distance)
            socialNeed = tonumber(socialNeed) or 0
            now = tonumber(now) or CurTime()

            if not distance or distance < 0 then return nil end
            if distance > API.Settings.MaxSocialDistance then return nil end
            if socialNeed < API.Settings.MinimumSocialNeed then return nil end
            if disposition == "enemy" or disposition == "hostile" then return nil end

            if isnumber(lastInteractionAt) and
                now - lastInteractionAt < API.Settings.RevisitCooldown then
                return nil
            end

            local distanceFactor = 1 - (distance / API.Settings.MaxSocialDistance)
            local score = 18 + distanceFactor * 34 + socialNeed * 55

            if isHuman then
                score = score + 14
            end

            if disposition == "ally" or disposition == "friendly" then
                score = score + 9
            end

            return score
        end

        local function FindVisibleRecord(bot, target, state)
            local perception = state and state.perception
            if not istable(perception) or not istable(perception.NearbyPlayers) then
                return nil
            end

            for _, record in ipairs(perception.NearbyPlayers) do
                if istable(record) and
                    record.Entity == target and
                    record.Visible == true and
                    IsValid(record.Entity) then
                    return record
                end
            end

            return nil
        end

        local function GetDisposition(bot, target)
            local disposition = Social.GetDisposition(bot, target)
            return isstring(disposition) and disposition or "neutral"
        end

        local function GetRecentInteraction(brain, target)
            if not istable(brain.RecentInteractions) or not IsValid(target) then
                return nil
            end

            local entry = brain.RecentInteractions[target:EntIndex()]
            if not istable(entry) then return nil end

            if entry.Entity ~= target then
                brain.RecentInteractions[target:EntIndex()] = nil
                return nil
            end

            return entry
        end

        function API.FindCandidate(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            local brain = API.EnsureState(bot, state)
            if not brain then return nil end

            local now = CurTime()

            -- Keep an existing visible target until the goal completes or
            -- the target becomes ineligible. This prevents target jitter.
            if IsValid(brain.ActiveTarget) then
                local activeRecord = FindVisibleRecord(bot, brain.ActiveTarget, state)

                if activeRecord then
                    local distance = bot:GetPos():Distance(brain.ActiveTarget:GetPos())
                    local disposition = GetDisposition(bot, brain.ActiveTarget)

                    local recent = GetRecentInteraction(brain, brain.ActiveTarget)
                    local lastInteractionAt = recent and recent.At or nil

                    local score = API.ScoreCandidate(
                        distance,
                        disposition,
                        brain.Needs.Social,
                        not brain.ActiveTarget:IsBot(),
                        lastInteractionAt,
                        now
                    )

                    if score then
                        return {
                            Entity = brain.ActiveTarget,
                            Record = activeRecord,
                            Distance = distance,
                            Disposition = disposition,
                            Score = score + 18
                        }
                    end
                end
            end

            local perception = state.perception
            if not istable(perception) or not istable(perception.NearbyPlayers) then
                return nil
            end

            local best = nil

            for _, record in ipairs(perception.NearbyPlayers) do
                if not istable(record) or
                    record.Visible ~= true or
                    not IsValid(record.Entity) then
                    continue
                end

                local target = record.Entity

                if target == bot or
                    not target:IsPlayer() or
                    not target:Alive() then
                    continue
                end

                local distance = bot:GetPos():Distance(target:GetPos())
                local disposition = GetDisposition(bot, target)
                local recent = GetRecentInteraction(brain, target)

                local score = API.ScoreCandidate(
                    distance,
                    disposition,
                    brain.Needs.Social,
                    not target:IsBot(),
                    recent and recent.At or nil,
                    now
                )

                if score and (not best or score > best.Score) then
                    best = {
                        Entity = target,
                        Record = record,
                        Distance = distance,
                        Disposition = disposition,
                        Score = score
                    }
                end
            end

            return best
        end

        local function FaceTarget(bot, target)
            if not IsValid(bot) or not IsValid(target) then return end

            local direction = target:WorldSpaceCenter() - bot:EyePos()
            if direction:LengthSqr() <= 1 then return end

            local yaw = direction:Angle().y
            local current = bot:EyeAngles()

            bot:SetEyeAngles(Angle(current.p, yaw, current.r))
        end

        local function ClearOwnedRoute(bot, state, brain, reason)
            if not brain.RouteOwned then
                return false
            end

            local ownsCurrentRoute =
                state.hasRoute and
                isvector(brain.RouteDestination) and
                isvector(state.requestedDestination) and
                state.requestedDestination:DistToSqr(brain.RouteDestination) < 1

            if ownsCurrentRoute and isfunction(Locomotion.ResetRoute) then
                Locomotion.ResetRoute(
                    bot,
                    state,
                    reason or "Sandbox social goal ended."
                )
            end

            brain.RouteOwned = false
            brain.RouteDestination = nil
            brain.LastPlannedTargetPosition = nil
            brain.NextRoutePlanAt = 0

            return ownsCurrentRoute
        end

        local function BuildStandoffDestination(bot, target)
            local targetPosition = target:GetPos()
            local away = bot:GetPos() - targetPosition

            if away:LengthSqr() < 1 then
                away = -bot:GetForward()
            end

            away:Normalize()

            return targetPosition + away * API.Settings.RouteStandoffDistance
        end

        function API.RequestApproachRoute(bot, state, brain, target)
            if not IsValid(bot) or
                not IsValid(target) or
                not istable(state) or
                not istable(brain) then
                return false, "invalid_route_request"
            end

            if not navmesh.IsLoaded() then
                return false, "navmesh_unavailable"
            end

            if CurTime() < (brain.NextRoutePlanAt or 0) then
                return false, "route_plan_cooldown"
            end

            local destination = BuildStandoffDestination(bot, target)

            local areaSuccess, goalArea = pcall(
                navmesh.GetNearestNavArea,
                destination,
                false,
                1500,
                false,
                true
            )

            if not areaSuccess or not goalArea then
                brain.NextRoutePlanAt = CurTime() + API.Settings.RouteUpdateInterval
                brain.Statistics.RouteFailures = brain.Statistics.RouteFailures + 1
                API.Statistics.RouteFailures = API.Statistics.RouteFailures + 1
                return false, "goal_nav_area_unavailable"
            end

            if isfunction(goalArea.IsValid) and not goalArea:IsValid() then
                brain.NextRoutePlanAt = CurTime() + API.Settings.RouteUpdateInterval
                brain.Statistics.RouteFailures = brain.Statistics.RouteFailures + 1
                API.Statistics.RouteFailures = API.Statistics.RouteFailures + 1
                return false, "invalid_goal_nav_area"
            end

            if isfunction(goalArea.GetClosestPointOnArea) then
                local closestSuccess, closest = pcall(
                    goalArea.GetClosestPointOnArea,
                    goalArea,
                    destination
                )

                if closestSuccess and isvector(closest) then
                    destination = closest
                end
            end

            local startArea = Locomotion.GetCurrentNavArea(bot)
            if not startArea then
                brain.NextRoutePlanAt = CurTime() + API.Settings.RouteUpdateInterval
                brain.Statistics.RouteFailures = brain.Statistics.RouteFailures + 1
                API.Statistics.RouteFailures = API.Statistics.RouteFailures + 1
                return false, "start_nav_area_unavailable"
            end

            local route, expansions = Locomotion.ComputeAreaRoute(
                startArea,
                goalArea
            )

            if not istable(route) or #route == 0 then
                brain.NextRoutePlanAt = CurTime() + API.Settings.RouteUpdateInterval
                brain.Statistics.RouteFailures = brain.Statistics.RouteFailures + 1
                API.Statistics.RouteFailures = API.Statistics.RouteFailures + 1
                return false, "no_navmesh_route"
            end

            local waypoints = Locomotion.BuildWaypoints(
                bot,
                route,
                destination
            )

            if not istable(waypoints) or #waypoints == 0 then
                brain.NextRoutePlanAt = CurTime() + API.Settings.RouteUpdateInterval
                brain.Statistics.RouteFailures = brain.Statistics.RouteFailures + 1
                API.Statistics.RouteFailures = API.Statistics.RouteFailures + 1
                return false, "waypoint_generation_failed"
            end

            if state.hasRoute and isfunction(Locomotion.ResetRoute) then
                Locomotion.ResetRoute(
                    bot,
                    state,
                    "Sandbox social goal preempted the exploration route."
                )
            elseif brain.RouteOwned then
                ClearOwnedRoute(bot, state, brain, "Replanning social approach.")
            end

            local origin = bot:GetPos()
            local routeLength = 0
            local previous = origin

            for _, waypoint in ipairs(waypoints) do
                if isvector(waypoint.pos) then
                    routeLength = routeLength + previous:Distance(waypoint.pos)
                    previous = waypoint.pos
                end
            end

            local now = CurTime()

            state.routeAreas = route
            state.waypoints = waypoints
            state.waypointIndex = 1
            state.hasRoute = true
            state.destination = destination
            state.requestedDestination = destination
            state.routeLength = routeLength
            state.routeCursor = 0
            state.status = "socializing"

            state.lastProgressTime = now
            state.nextProgressSample = now +
                (tonumber(CONFIG.ProgressSampleInterval) or 0.75)
            state.progressSampleWaypoint = 1
            state.progressSamplePosition = origin
            state.progressSampleDistance = origin:Distance(waypoints[1].pos)

            state.moveYaw = bot:EyeAngles().y
            state.cachedSteeringTarget = nil
            state.nextSteeringCheck = 0
            state.detourTarget = nil
            state.detourSince = nil
            state.detourEmergency = nil
            state.detourBlockedSince = nil
            state.nextDetourValidation = 0
            state.nextDetourAttempt = 0
            state.blockedSince = nil
            state.lastTrace = nil

            brain.RouteOwned = true
            brain.RouteDestination = destination
            brain.LastPlannedTargetPosition = target:GetPos()
            brain.LastRoutePlanAt = now
            brain.NextRoutePlanAt = now + API.Settings.RouteUpdateInterval

            brain.Statistics.RoutesPlanned = brain.Statistics.RoutesPlanned + 1
            API.Statistics.RoutesPlanned = API.Statistics.RoutesPlanned + 1

            return true, {
                Waypoints = #waypoints,
                Areas = #route,
                Expansions = expansions or 0,
                Destination = destination
            }
        end

        local function RecordGreetingResult(brain, successful, globalStatistics)
            if not istable(brain) or not istable(brain.Statistics) then
                return false
            end

            globalStatistics = istable(globalStatistics) and
                globalStatistics or API.Statistics

            if successful then
                brain.Statistics.GreetingsCompleted =
                    (brain.Statistics.GreetingsCompleted or 0) + 1

                globalStatistics.GreetingsCompleted =
                    (globalStatistics.GreetingsCompleted or 0) + 1
            else
                brain.Statistics.GreetingsFailed =
                    (brain.Statistics.GreetingsFailed or 0) + 1

                globalStatistics.GreetingsFailed =
                    (globalStatistics.GreetingsFailed or 0) + 1
            end

            return true
        end

        local function FinishGoal(bot, state, brain, result, successful)
            ClearOwnedRoute(
                bot,
                state,
                brain,
                "Sandbox social goal completed."
            )

            brain.ActiveTarget = nil
            brain.CandidateTarget = nil
            brain.CandidateScore = nil
            brain.ActiveIntent = nil
            brain.GoalStartedAt = nil
            brain.LastResult = result
            brain.LastResultAt = CurTime()

            if successful then
                brain.Needs.Social = math.max(0.2, brain.Needs.Social - 0.45)
                brain.Statistics.GoalsCompleted = brain.Statistics.GoalsCompleted + 1
                RecordGreetingResult(brain, true)
            else
                RecordGreetingResult(brain, false)
            end
        end

        local function UpdateSocialGoal(bot, state, brain)
            local candidate = API.FindCandidate(bot, state)

            if not candidate then
                return
            end

            local target = candidate.Entity

            if brain.ActiveTarget ~= target then
                ClearOwnedRoute(
                    bot,
                    state,
                    brain,
                    "Sandbox social target changed."
                )

                brain.ActiveTarget = target
                brain.ActiveIntent = "approach_player"
                brain.GoalStartedAt = CurTime()
            end

            local record = FindVisibleRecord(bot, target, state)
            if not record then
                return
            end

            local distance = bot:GetPos():Distance(target:GetPos())
            brain.LastTargetDistance = distance
            brain.LastTargetSeenAt = CurTime()

            if distance <= API.Settings.InteractionDistance then
                if brain.RouteOwned then
                    ClearOwnedRoute(
                        bot,
                        state,
                        brain,
                        "Reached social interaction distance."
                    )
                elseif state.hasRoute and isfunction(Locomotion.ResetRoute) then
                    -- Stop an existing exploration route while the bot
                    -- performs a face-to-face interaction.
                    Locomotion.ResetRoute(
                        bot,
                        state,
                        "Sandbox social interaction took priority."
                    )
                    state.nextDestinationAttempt = CurTime() + 3
                end

                FaceTarget(bot, target)

                if CurTime() < (brain.NextCommunicationAt or 0) then
                    return
                end

                brain.NextCommunicationAt = CurTime() + 5
                brain.Statistics.GreetingsAttempted = brain.Statistics.GreetingsAttempted + 1
                API.Statistics.GreetingsAttempted = API.Statistics.GreetingsAttempted + 1

                local result = Communication.Greet(bot)

                brain.LastGreeting = {
                    Target = target,
                    At = CurTime(),
                    AnyPlayed = result and result.AnyPlayed == true or false,
                    GesturePlayed = result and result.GesturePlayed == true or false,
                    PhrasePlayed = result and result.PhrasePlayed == true or false,
                    GestureResult = result and tostring(result.GestureResult) or "unavailable",
                    PhraseResult = result and tostring(result.PhraseResult) or "unavailable"
                }

                if result and result.AnyPlayed then
                    brain.RecentInteractions[target:EntIndex()] = {
                        Entity = target,
                        At = CurTime(),
                        GesturePlayed = result.GesturePlayed,
                        PhrasePlayed = result.PhrasePlayed
                    }

                    Familiarity.RecordInteraction(
                        bot,
                        state,
                        target,
                        {
                            Direction = "outbound",
                            Kind = "greeting",
                            Channel = "phrase_gesture",
                            Result = "played"
                        },
                        CurTime()
                    )

                    FinishGoal(bot, state, brain, "greeted", true)
                else
                    local phraseResult = result and result.PhraseResult or "unavailable"
                    local gestureResult = result and result.GestureResult or "unavailable"

                    FinishGoal(
                        bot,
                        state,
                        brain,
                        "greeting_unavailable:" ..
                            tostring(gestureResult) .. "/" ..
                            tostring(phraseResult),
                        false
                    )
                end

                return
            end

            local shouldPlan = not state.hasRoute or not brain.RouteOwned
            local targetMoved = isvector(brain.LastPlannedTargetPosition) and
                target:GetPos():DistToSqr(brain.LastPlannedTargetPosition) >=
                API.Settings.RouteReplanDistance ^ 2

            if targetMoved and CurTime() >= (brain.NextRoutePlanAt or 0) then
                shouldPlan = true
            end

            if shouldPlan and CurTime() >= (brain.NextRoutePlanAt or 0) then
                local success, routeResult = API.RequestApproachRoute(
                    bot,
                    state,
                    brain,
                    target
                )

                brain.LastRouteResult = success and "planned" or routeResult
            end
        end

        local function ReleaseAction(bot, state, reason)
            local brain = API.EnsureState(bot, state)
            if not brain then return end

            local wasActive = brain.ActiveIntent ~= nil or brain.RouteOwned

            ClearOwnedRoute(
                bot,
                state,
                brain,
                "Sandbox social action stopped: " .. tostring(reason or "unknown")
            )

            brain.ActiveTarget = nil
            brain.CandidateTarget = nil
            brain.CandidateScore = nil
            brain.ActiveIntent = nil
            brain.GoalStartedAt = nil

            if wasActive then
                brain.Statistics.GoalsCancelled = brain.Statistics.GoalsCancelled + 1
                API.Statistics.GoalsCancelled = API.Statistics.GoalsCancelled + 1
            end
        end

        local actionRegistered = Decision.RegisterAction(
            API.ActionID,
            {
                Enabled = true,
                Weight = 1,
                Modes = {
                    sandbox = true
                },

                CanRun = function(action, bot, state, context)
                    if not context or context.Mode ~= "sandbox" then
                        return false
                    end

                    local candidate = API.FindCandidate(bot, state)
                    local brain = API.EnsureState(bot, state)

                    if not candidate or not brain then
                        return false
                    end

                    brain.CandidateTarget = candidate.Entity
                    brain.CandidateScore = candidate.Score
                    return true
                end,

                Utility = function(action, bot, state, context)
                    local candidate = API.FindCandidate(bot, state)
                    local brain = API.EnsureState(bot, state)

                    if not candidate or not brain then
                        return 0
                    end

                    brain.CandidateTarget = candidate.Entity
                    brain.CandidateScore = candidate.Score

                    return candidate.Score
                end,

                OnStart = function(action, bot, state, context)
                    local brain = API.EnsureState(bot, state)
                    if not brain then return end

                    brain.ActiveTarget = brain.CandidateTarget
                    brain.ActiveIntent = "approach_player"
                    brain.GoalStartedAt = CurTime()

                    brain.Statistics.GoalsStarted = brain.Statistics.GoalsStarted + 1
                    API.Statistics.GoalsStarted = API.Statistics.GoalsStarted + 1
                end,

                OnUpdate = function(action, bot, state, context)
                    local brain = API.EnsureState(bot, state)
                    if not brain then return end

                    API.Statistics.Thinks = API.Statistics.Thinks + 1

                    UpdateSocialGoal(bot, state, brain)
                end,

                OnStop = function(action, bot, state, context, reason)
                    ReleaseAction(bot, state, reason)
                end
            }
        )

        API.ActionRegistered = actionRegistered == true

        function API.UpdateNeeds(bot, state, now)
            local brain = API.EnsureState(bot, state)
            if not brain then return nil end

            now = tonumber(now) or CurTime()

            local previous = brain.LastNeedUpdate or now
            local elapsed = Clamp(now - previous, 0, 5)

            brain.Needs.Social = Clamp(
                brain.Needs.Social +
                    elapsed * API.Settings.SocialNeedRecoveryPerSecond,
                0.2,
                0.95
            )

            brain.LastNeedUpdate = now
            brain.LastThinkAt = now
            brain.Statistics.Thinks = brain.Statistics.Thinks + 1

            for index, interaction in pairs(brain.RecentInteractions) do
                if not istable(interaction) or
                    not IsValid(interaction.Entity) or
                    now - (interaction.At or 0) >
                        API.Settings.RevisitCooldown * 2 then
                    brain.RecentInteractions[index] = nil
                end
            end

            return brain
        end

        function API.OnModeThink(bot, state, context)
            local brain = API.EnsureState(bot, state)
            if not brain then return end

            brain.ModeThinkCount = (brain.ModeThinkCount or 0) + 1
            brain.LastModeThinkAt = CurTime()

            local sandbox = state.sandbox
            if istable(sandbox) then
                sandbox.BotThinkCount = (sandbox.BotThinkCount or 0) + 1
                sandbox.LastThinkAt = CurTime()
                sandbox.ActiveIntent = brain.ActiveIntent
                sandbox.ActiveTarget = brain.ActiveTarget
            end
        end

        function API.GetStatus(bot, state)
            local brain = API.EnsureState(bot, state)
            if not brain then return nil end

            return {
                Version = API.Version,
                ActionRegistered = API.ActionRegistered,
                ActiveIntent = brain.ActiveIntent,
                ActiveTarget = IsValid(brain.ActiveTarget) and brain.ActiveTarget:Nick() or nil,
                CandidateTarget = IsValid(brain.CandidateTarget) and brain.CandidateTarget:Nick() or nil,
                SocialNeed = brain.Needs.Social,
                LastTargetDistance = brain.LastTargetDistance,
                RouteOwned = brain.RouteOwned,
                RouteResult = brain.LastRouteResult,
                RecentInteractions = table.Count(brain.RecentInteractions),
                LastGreeting = istable(brain.LastGreeting) and
                    table.Copy(brain.LastGreeting) or nil,
                LastResult = brain.LastResult,
                LastResultAt = brain.LastResultAt,
                Statistics = table.Copy(brain.Statistics)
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
            local neutralScore = API.ScoreCandidate(300, "neutral", 0.7, true, nil, now)
            local enemyScore = API.ScoreCandidate(300, "enemy", 0.7, true, nil, now)
            local farScore = API.ScoreCandidate(1200, "neutral", 0.7, true, nil, now)
            local lowNeedScore = API.ScoreCandidate(300, "neutral", 0.2, true, nil, now)
            local recentScore = API.ScoreCandidate(300, "neutral", 0.7, true, now - 10, now)
            local closeScore = API.ScoreCandidate(180, "neutral", 0.7, true, nil, now)
            local botScore = API.ScoreCandidate(300, "neutral", 0.7, false, nil, now)

            Check(
                "Decision action is registered",
                API.ActionRegistered and Decision.GetAction(API.ActionID) ~= nil,
                API.ActionID
            )

            local syntheticGreetingBrain = {
                Statistics = {
                    GreetingsCompleted = 0,
                    GreetingsFailed = 0
                }
            }

            local syntheticGreetingGlobal = {
                GreetingsCompleted = 0,
                GreetingsFailed = 0
            }

            RecordGreetingResult(
                syntheticGreetingBrain,
                true,
                syntheticGreetingGlobal
            )

            Check(
                "Successful greeting updates per-bot and global completion counters",
                syntheticGreetingBrain.Statistics.GreetingsCompleted == 1 and
                    syntheticGreetingGlobal.GreetingsCompleted == 1,
                syntheticGreetingBrain.Statistics.GreetingsCompleted .. "/" ..
                    syntheticGreetingGlobal.GreetingsCompleted
            )

            RecordGreetingResult(
                syntheticGreetingBrain,
                false,
                syntheticGreetingGlobal
            )

            Check(
                "Failed greeting updates per-bot and global failure counters",
                syntheticGreetingBrain.Statistics.GreetingsFailed == 1 and
                    syntheticGreetingGlobal.GreetingsFailed == 1,
                syntheticGreetingBrain.Statistics.GreetingsFailed .. "/" ..
                    syntheticGreetingGlobal.GreetingsFailed
            )

            Check(
                "Neutral players can become social goals",
                isnumber(neutralScore) and neutralScore > 0,
                tostring(neutralScore)
            )

            Check(
                "Explicit enemies are never selected for social approach",
                enemyScore == nil,
                tostring(enemyScore)
            )

            Check(
                "Targets outside social range are rejected",
                farScore == nil,
                tostring(farScore)
            )

            Check(
                "Low social need suppresses unnecessary approaches",
                lowNeedScore == nil,
                tostring(lowNeedScore)
            )

            Check(
                "Recently greeted targets are temporarily skipped",
                recentScore == nil,
                tostring(recentScore)
            )

            Check(
                "Closer neutral targets receive higher utility",
                isnumber(closeScore) and isnumber(neutralScore) and closeScore > neutralScore,
                tostring(closeScore) .. " > " .. tostring(neutralScore)
            )

            Check(
                "Human players receive a modest social preference",
                isnumber(neutralScore) and isnumber(botScore) and neutralScore > botScore,
                tostring(neutralScore) .. " > " .. tostring(botScore)
            )

            Check(
                "Locomotion exposes the route-building APIs",
                isfunction(Locomotion.GetCurrentNavArea) and
                    isfunction(Locomotion.ComputeAreaRoute) and
                    isfunction(Locomotion.BuildWaypoints) and
                    isfunction(Locomotion.ResetRoute),
                "A* route and waypoint APIs available."
            )

            Check(
                "Z-City phrase and gesture bridge is available",
                isfunction(Communication.Greet) and
                    isfunction(Communication.PerformGesture) and
                    isfunction(Communication.Speak),
                "Native communication bridge registered."
            )

            local firstState = IsValid(firstBot) and framework.GetBotState(firstBot) or nil
            local secondState = IsValid(secondBot) and framework.GetBotState(secondBot) or nil
            local firstBrain = istable(firstState) and API.EnsureState(firstBot, firstState) or nil
            local secondBrain = istable(secondState) and API.EnsureState(secondBot, secondState) or nil

            Check(
                "Per-bot cognitive state exists",
                istable(firstBrain),
                IsValid(firstBot) and firstBot:Nick() or "No managed bot available."
            )

            Check(
                "Cognitive state is isolated between bots",
                istable(firstBrain) and
                    istable(secondBrain) and
                    firstBrain ~= secondBrain and
                    firstBrain.Needs ~= secondBrain.Needs and
                    firstBrain.RecentInteractions ~= secondBrain.RecentInteractions,
                IsValid(secondBot) and secondBot:Nick() or "A second managed bot is required."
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

            API.UpdateNeeds(bot, state, CurTime())
        end

        concommand.Add("zcity_ai_sandbox_brain", function(ply)
            if not framework.IsAuthorized(ply) then return end

            Log("========== SANDBOX COGNITIVE CORE ==========")
            Log("Version: " .. API.Version)
            Log("Active mode: " .. tostring(framework.ActiveModeID))
            Log("Decision action registered: " .. tostring(API.ActionRegistered))
            Log("Managed bots: " .. tostring(table.Count(framework.Bots)))

            for bot, state in pairs(framework.Bots) do
                if not IsValid(bot) then continue end

                local status = API.GetStatus(bot, state)
                if not status then continue end

                Log("--------------------------------------------")
                Log("Bot: " .. bot:Nick())
                Log("Intent: " .. tostring(status.ActiveIntent or "none"))
                Log("Target: " .. tostring(status.ActiveTarget or "none"))
                Log("Candidate: " .. tostring(status.CandidateTarget or "none"))
                Log("Social need: " .. string.format("%.2f", status.SocialNeed or 0))
                Log("Target distance: " .. tostring(status.LastTargetDistance or "n/a"))
                Log("Route owned: " .. tostring(status.RouteOwned))
                Log("Route result: " .. tostring(status.RouteResult or "none"))
                Log("Recent interactions: " .. tostring(status.RecentInteractions))
                Log("Last greeting: " .. tostring(status.LastResult or "none"))
                if status.LastGreeting then
                    Log("Last greeting channels: gesture=" ..
                        tostring(status.LastGreeting.GesturePlayed) ..
                        " (" .. tostring(status.LastGreeting.GestureResult) .. ")" ..
                        " | phrase=" ..
                        tostring(status.LastGreeting.PhrasePlayed) ..
                        " (" .. tostring(status.LastGreeting.PhraseResult) .. ")")
                end
                Log("Goals started/completed/cancelled: " ..
                    status.Statistics.GoalsStarted .. "/" ..
                    status.Statistics.GoalsCompleted .. "/" ..
                    status.Statistics.GoalsCancelled)
                Log("Routes planned: " .. tostring(status.Statistics.RoutesPlanned))
                Log("Greetings attempted/completed/failed: " ..
                    status.Statistics.GreetingsAttempted .. "/" ..
                    status.Statistics.GreetingsCompleted .. "/" ..
                    status.Statistics.GreetingsFailed)
            end

            Log("============================================")
        end)

        concommand.Add("zcity_ai_sandbox_brain_test", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local bots = {}
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    bots[#bots + 1] = bot
                end
            end

            local result = API.RunSelfTest(bots[1], bots[2])

            Log("========== SANDBOX BRAIN TEST ==========")

            for _, check in ipairs(result.Checks) do
                Log(
                    "[" .. (check.Passed and "PASS" or "FAIL") .. "] " ..
                    check.Name .. " - " .. check.Details
                )
            end

            Log("Checks: " .. #result.Checks ..
                " | passed: " .. result.Passed ..
                " | failed: " .. result.Failed)
            Log("========================================")
        end)

        Log("Sandbox cognitive core v" .. API.Version .. " initialized.")
        Log("Registered goal/action: " .. API.ActionID)
        Log("Goal generation uses per-bot visible observations.")
        Log("Social default: neutral; enemies are excluded.")
        Log("First behavior: approach a visible player and greet at close range.")

        return true
    end
})
