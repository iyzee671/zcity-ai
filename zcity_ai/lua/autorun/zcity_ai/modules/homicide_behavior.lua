--[[
    ZCAI - Homicide Behavior
    Version: 0.1.1

    Responsibilities:
      - Register role-specific Homicide decision actions
      - Investigate suspicious players
      - Stay near groups of players
      - Conceal traitor identity through social positioning
      - Maintain proximity to known traitor accomplices
      - Request explicit navigation goals
      - Integrate with existing A* locomotion
      - Expose behavior diagnostics

    IMPORTANT:
      - No autonomous combat.
      - No weapon usage.
      - No attacking or reloading.
      - Uses only information available to each bot.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("homicide_behavior", {

    Priority = 55,

    Dependencies = {
        "gamemode_awareness",
        "bot_management",
        "locomotion",
        "perception",
        "decision_making",
        "homicide_knowledge"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        local GameMode = framework.GameMode

        local Locomotion = framework.Locomotion

        local Decision = framework.Decision

        local KnowledgeAPI = framework.HomicideKnowledge

        --------------------------------------------------
        -- PUBLIC API
        --------------------------------------------------

        framework.HomicideBehavior = {}

        local API = framework.HomicideBehavior

        API.Version = "0.1.1"

        API.Actions = {}

        --------------------------------------------------
        -- CONFIGURATION
        --------------------------------------------------

        if CONFIG.HomicideBehaviorEnabled == nil then
            CONFIG.HomicideBehaviorEnabled = true
        end

        if CONFIG.HomicideNavigationEnabled == nil then
            CONFIG.HomicideNavigationEnabled = true
        end

        --------------------------------------------------
        -- NAVIGATION DISTANCES
        --------------------------------------------------

        -- Distance from the requested approach position at
        -- which the bot is considered to have arrived.

        local ARRIVAL_DISTANCE = 80

        -- Hysteresis prevents unnecessary route recalculation
        -- when the target moves slightly after arrival.

        local ARRIVAL_HOLD_DISTANCE = 145

        local NAVIGATION_RETRY_DELAY = 2.5

        local NAVIGATION_REPATH_DELAY = 2.5

        local NAVIGATION_REPATH_DISTANCE = 200

        local MAX_NAVMESH_PROJECTION_DISTANCE = 900

        local MAX_NAVIGATION_DISTANCE = 1800

        --------------------------------------------------
        -- BEHAVIOR DISTANCES
        --------------------------------------------------

        local MIN_SOCIAL_DISTANCE = 450

        local MAX_SOCIAL_DISTANCE = 1800

        local MIN_COORDINATION_DISTANCE = 150

        local MAX_COORDINATION_DISTANCE = 2200

        local APPROACH_DISTANCE = 250

        local INVESTIGATION_APPROACH_DISTANCE = 300

        local COORDINATION_APPROACH_DISTANCE = 230

        local MAX_INVESTIGATION_DISTANCE = 2400

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[HOMICIDE BEHAVIOR] " ..
                tostring(message)
            )
        end

        local function DebugLog(message)

            if not CONFIG.Debug then
                return
            end

            Log("[DEBUG] " .. tostring(message))
        end

        --------------------------------------------------
        -- VALIDATION
        --------------------------------------------------

        local function IsValidPlayer(ply)

            return IsValid(ply) and
                ply:IsPlayer()
        end

        local function IsUsablePlayer(ply)

            if not IsValidPlayer(ply) then
                return false
            end

            if not ply:Alive() then
                return false
            end

            return GameMode.GetPlayerState(ply) == "alive"
        end

        --------------------------------------------------
        -- BEHAVIOR STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.homicideBehavior) then

                state.homicideBehavior = {

                    CurrentAction = nil,

                    CurrentIntent = "idle",

                    CurrentTarget = nil,

                    CurrentTargetName = nil,

                    CurrentGoal = nil,

                    NavigationActive = false,

                    LastUpdate = 0,

                    LastNavigationError = nil,

                    Candidates = {}
                }
            end

            return state.homicideBehavior
        end

        --------------------------------------------------
        -- KNOWLEDGE STATE
        --------------------------------------------------

        local function GetKnowledge(bot, state)

            if not IsValid(bot) or not istable(state) then
                return nil
            end

            local knowledge =
                state.homicideKnowledge

            if not istable(knowledge) then

                knowledge = KnowledgeAPI.GetState(bot)
            end

            if not istable(knowledge) or
                not knowledge.Active then

                return nil
            end

            return knowledge
        end

        --------------------------------------------------
        -- MODE VALIDATION
        --------------------------------------------------

        local function IsHomicideActive()

            if not GameMode.IsRoundActive() then
                return false
            end

            return GameMode.GetCurrentMode() == "homicide"
        end

        local function CanUseHomicideBehavior(
            bot,
            state,
            context
        )
            if CONFIG.HomicideBehaviorEnabled == false then
                return false
            end

            if CONFIG.HomicideNavigationEnabled == false then
                return false
            end

            if not IsValid(bot) or not bot:Alive() then
                return false
            end

            if not istable(state) then
                return false
            end

            if not navmesh.IsLoaded() then
                return false
            end

            if not framework.GameMode.CanBotAct(bot) then
                return false
            end

            if not IsHomicideActive() then
                return false
            end

            if istable(context) and
                context.Mode ~= "homicide" then

                return false
            end

            return GetKnowledge(bot, state) ~= nil
        end

        --------------------------------------------------
        -- CURRENT PLAYER OBSERVATION
        --------------------------------------------------

        local function GetCurrentPlayerObservation(
            perception,
            target
        )
            if not istable(perception) or
                not IsValidPlayer(target) then

                return nil
            end

            for _, observation in ipairs(
                perception.NearbyPlayers or {}
            ) do

                if observation.Entity == target and
                    observation.Visible == true then

                    return observation
                end
            end

            return nil
        end

        --------------------------------------------------
        -- PLAYER POSITION FROM AVAILABLE KNOWLEDGE
        --------------------------------------------------

        local function GetKnownPlayerPosition(
            bot,
            state,
            knowledge,
            target
        )
            if not IsValidPlayer(target) then
                return nil, nil, false
            end

            --------------------------------------------------
            -- CURRENTLY VISIBLE
            --------------------------------------------------

            local observation =
                GetCurrentPlayerObservation(
                    state.perception,
                    target
                )

            if observation then

                return target:GetPos(), 0, true
            end

            --------------------------------------------------
            -- REMEMBERED POSITION
            --------------------------------------------------

            local record =
                knowledge.Players[target]

            if not istable(record) then
                return nil, nil, false
            end

            if not isvector(record.Position) then
                return nil, nil, false
            end

            local lastSeen =
                tonumber(record.LastSeen) or 0

            local age =
                CurTime() - lastSeen

            local memoryDuration =
                tonumber(CONFIG.PerceptionMemoryDuration) or 15

            if lastSeen <= 0 or age > memoryDuration then
                return nil, nil, false
            end

            return record.Position, age, false
        end

        --------------------------------------------------
        -- PLAYER APPROACH POSITION
        --------------------------------------------------

        local function GetApproachPosition(
            bot,
            targetPosition,
            desiredDistance
        )
            if not IsValid(bot) or
                not isvector(targetPosition) then

                return nil
            end

            local direction =
                bot:GetPos() - targetPosition

            direction.z = 0

            if direction:LengthSqr() < 1 then

                direction = bot:GetForward()

                direction.z = 0
            end

            if direction:LengthSqr() < 1 then

                direction = Vector(1, 0, 0)
            end

            direction:Normalize()

            return targetPosition +
                direction * desiredDistance
        end

        --------------------------------------------------
        -- NAVMESH AREA VALIDATION
        --------------------------------------------------

        local function IsValidNavArea(area)

            if not area then
                return false
            end

            local success, result = pcall(function()
                return area:IsValid()
            end)

            return success and result == true
        end

        --------------------------------------------------
        -- FIND GOAL NAVMESH AREA
        --------------------------------------------------

        local function FindGoalArea(position)

            if not isvector(position) or
                not navmesh.IsLoaded() then

                return nil
            end

            --------------------------------------------------
            -- DIRECT NAV AREA
            --------------------------------------------------

            local directSuccess, directArea = pcall(function()

                return navmesh.GetNavArea(
                    position,
                    256
                )
            end)

            if directSuccess and
                IsValidNavArea(directArea) then

                return directArea
            end

            --------------------------------------------------
            -- NEAREST NAV AREA
            --------------------------------------------------

            local nearestSuccess, nearestArea = pcall(function()

                return navmesh.GetNearestNavArea(
                    position,
                    false,
                    MAX_NAVIGATION_DISTANCE,
                    false,
                    true
                )
            end)

            if nearestSuccess and
                IsValidNavArea(nearestArea) then

                return nearestArea
            end

            return nil
        end

        --------------------------------------------------
        -- PROJECT POSITION ONTO NAVMESH
        --------------------------------------------------

        local function ProjectPositionToArea(
            area,
            position
        )
            if not IsValidNavArea(area) or
                not isvector(position) then

                return nil
            end

            local success, projected = pcall(function()

                return area:GetClosestPointOnArea(
                    position
                )
            end)

            if not success or not isvector(projected) then
                return nil
            end

            if position:Distance(projected) >
                MAX_NAVMESH_PROJECTION_DISTANCE then

                return nil
            end

            return projected
        end

        --------------------------------------------------
        -- CLEAR NAVIGATION GOAL
        --------------------------------------------------

        function API.ClearNavigationGoal(
            bot,
            state,
            owner
        )
            if not IsValid(bot) or not istable(state) then
                return false
            end

            local metadata =
                state.homicideNavigation

            if not istable(metadata) then
                return false
            end

            --------------------------------------------------
            -- OWNERSHIP CHECK
            --------------------------------------------------

            if owner and metadata.Owner ~= owner then
                return false
            end

            if isfunction(Locomotion.ClearRouteState) then

                Locomotion.ClearRouteState(state)
            end

            state.homicideNavigation = nil

            state.status = "searching"

            state.nextDestinationAttempt =
                CurTime() + 1

            DebugLog(
                bot:Nick() ..
                " cleared its Homicide navigation goal."
            )

            return true
        end

        --------------------------------------------------
        -- REQUEST EXPLICIT NAVIGATION GOAL
        --------------------------------------------------

        function API.RequestNavigationGoal(
            bot,
            state,
            owner,
            goalKey,
            position,
            reason
        )
            if not IsValid(bot) or
                not istable(state) or
                not isstring(owner) or
                not isstring(goalKey) or
                not isvector(position) then

                return false
            end

            if not CONFIG.HomicideNavigationEnabled then
                return false
            end

            if not navmesh.IsLoaded() then
                return false
            end

            if not isfunction(Locomotion.GetCurrentNavArea) or
                not isfunction(Locomotion.ComputeAreaRoute) or
                not isfunction(Locomotion.BuildWaypoints) or
                not isfunction(Locomotion.ClearRouteState) then

                return false
            end

            local now = CurTime()

            local currentPosition = bot:GetPos()

            local distanceToGoal =
                currentPosition:Distance(position)

            local metadata =
                state.homicideNavigation

            --------------------------------------------------
            -- DIFFERENT OWNER OR TARGET
            --------------------------------------------------

            if istable(metadata) and (
                metadata.Owner ~= owner or
                metadata.Key ~= goalKey
            ) then

                API.ClearNavigationGoal(
                    bot,
                    state,
                    metadata.Owner
                )

                metadata = nil
            end

            --------------------------------------------------
            -- CREATE GOAL METADATA
            --------------------------------------------------

            if not istable(metadata) then

                if state.hasRoute then

                    Locomotion.ClearRouteState(state)
                end

                metadata = {

                    Owner = owner,

                    Key = goalKey,

                    Reason = reason,

                    Arrived = false,

                    RequestedPosition = nil,

                    RoutePosition = nil,

                    NextRepath = 0,

                    RetryAt = 0,

                    LastError = nil
                }

                state.homicideNavigation = metadata
            end

            metadata.Reason = reason

            --------------------------------------------------
            -- ARRIVAL HYSTERESIS
            --------------------------------------------------

            -- If the bot has already arrived, allow a small
            -- amount of movement around the requested position
            -- before issuing another route.

            if metadata.Arrived then

                if distanceToGoal <= ARRIVAL_HOLD_DISTANCE then

                    metadata.RequestedPosition = position

                    state.nextDestinationAttempt = math.huge

                    return true
                end

                -- The target moved, or the bot left the
                -- approach position. It needs a new route.

                metadata.Arrived = false

                metadata.NextRepath = 0

                metadata.RetryAt = 0

                DebugLog(
                    bot:Nick() ..
                    " left its Homicide arrival radius. Replanning."
                )
            end

            --------------------------------------------------
            -- FIRST ARRIVAL CHECK
            --------------------------------------------------

            -- This is deliberately much smaller than the
            -- approach distance. Being near the target player
            -- does not mean the requested approach position
            -- has been reached.

            if distanceToGoal <= ARRIVAL_DISTANCE then

                if state.hasRoute then

                    Locomotion.ClearRouteState(state)
                end

                metadata.Arrived = true

                metadata.RequestedPosition = position

                metadata.RoutePosition = position

                metadata.NextRepath = 0

                metadata.RetryAt = 0

                metadata.LastError = nil

                state.nextDestinationAttempt = math.huge

                state.status =
                    "homicide waiting: " ..
                    tostring(reason)

                DebugLog(
                    bot:Nick() ..
                    " reached its Homicide approach position."
                )

                return true
            end

            --------------------------------------------------
            -- KEEP EXISTING ROUTE
            --------------------------------------------------

            if state.hasRoute then

                local routePosition =
                    metadata.RequestedPosition

                if isvector(routePosition) then

                    local targetShift =
                        routePosition:Distance(position)

                    if targetShift <= NAVIGATION_REPATH_DISTANCE then

                        metadata.LastError = nil

                        return true
                    end
                end

                --------------------------------------------------
                -- REPATH COOLDOWN
                --------------------------------------------------

                if now < (metadata.NextRepath or 0) then
                    return true
                end

            else

                --------------------------------------------------
                -- FAILED ROUTE RETRY
                --------------------------------------------------

                if now < (metadata.RetryAt or 0) then

                    state.nextDestinationAttempt =
                        metadata.RetryAt

                    return false
                end

                --------------------------------------------------
                -- ROUTE WAS RESET BY LOCOMOTION
                --------------------------------------------------

                if isvector(metadata.RoutePosition) and
                    now < (metadata.NextRepath or 0) then

                    state.nextDestinationAttempt =
                        metadata.NextRepath

                    return false
                end
            end

            --------------------------------------------------
            -- NAVIGATION SOURCE AREA
            --------------------------------------------------

            local startArea =
                Locomotion.GetCurrentNavArea(bot)

            if not IsValidNavArea(startArea) then

                metadata.LastError =
                    "Bot has no current navmesh area."

                metadata.RetryAt =
                    now + NAVIGATION_RETRY_DELAY

                state.nextDestinationAttempt =
                    metadata.RetryAt

                state.status = "homicide navigation failed"

                return false
            end

            --------------------------------------------------
            -- NAVIGATION TARGET AREA
            --------------------------------------------------

            local goalArea = FindGoalArea(position)

            if not IsValidNavArea(goalArea) then

                metadata.LastError =
                    "No navmesh area near requested position."

                metadata.RetryAt =
                    now + NAVIGATION_RETRY_DELAY

                state.nextDestinationAttempt =
                    metadata.RetryAt

                state.status = "homicide navigation failed"

                return false
            end

            --------------------------------------------------
            -- PROJECT DESTINATION
            --------------------------------------------------

            local destination =
                ProjectPositionToArea(
                    goalArea,
                    position
                )

            if not destination then

                metadata.LastError =
                    "Could not project requested position onto navmesh."

                metadata.RetryAt =
                    now + NAVIGATION_RETRY_DELAY

                state.nextDestinationAttempt =
                    metadata.RetryAt

                state.status = "homicide navigation failed"

                return false
            end

            --------------------------------------------------
            -- COMPUTE A* ROUTE
            --------------------------------------------------

            local routeSuccess, route, expansions =
                pcall(
                    Locomotion.ComputeAreaRoute,
                    startArea,
                    goalArea
                )

            if not routeSuccess or
                not istable(route) or
                #route == 0 then

                metadata.LastError =
                    "A* could not find a route."

                metadata.RetryAt =
                    now + NAVIGATION_RETRY_DELAY

                state.nextDestinationAttempt =
                    metadata.RetryAt

                state.status = "homicide navigation failed"

                DebugLog(
                    bot:Nick() ..
                    " failed to compute a Homicide route."
                )

                return false
            end

            --------------------------------------------------
            -- BUILD WAYPOINTS
            --------------------------------------------------

            local waypointSuccess, waypoints =
                pcall(
                    Locomotion.BuildWaypoints,
                    bot,
                    route,
                    destination
                )

            if not waypointSuccess or
                not istable(waypoints) or
                #waypoints == 0 then

                metadata.LastError =
                    "Could not construct route waypoints."

                metadata.RetryAt =
                    now + NAVIGATION_RETRY_DELAY

                state.nextDestinationAttempt =
                    metadata.RetryAt

                state.status = "homicide navigation failed"

                return false
            end

            --------------------------------------------------
            -- REPLACE EXISTING ROUTE
            --------------------------------------------------

            Locomotion.ClearRouteState(state)

            state.routeAreas = route

            state.waypoints = waypoints

            state.waypointIndex = 1

            state.hasRoute = true

            state.destination = destination

            state.requestedDestination = position

            --------------------------------------------------
            -- ROUTE LENGTH
            --------------------------------------------------

            local routeLength = 0

            local previousPosition = currentPosition

            for _, waypoint in ipairs(waypoints) do

                routeLength = routeLength +
                    previousPosition:Distance(waypoint.pos)

                previousPosition = waypoint.pos
            end

            state.routeLength = routeLength

            state.routeCursor = 0

            --------------------------------------------------
            -- PROGRESS MONITORING
            --------------------------------------------------

            state.lastProgressTime = now

            state.nextProgressSample =
                now + CONFIG.ProgressSampleInterval

            state.progressSamplePosition =
                currentPosition

            state.progressSampleWaypoint = 1

            state.progressSampleDistance =
                currentPosition:Distance(waypoints[1].pos)

            --------------------------------------------------
            -- MOVEMENT
            --------------------------------------------------

            state.moveYaw = bot:EyeAngles().y

            state.cachedSteeringTarget = nil

            state.nextSteeringCheck = 0

            --------------------------------------------------
            -- DETOUR RESET
            --------------------------------------------------

            state.detourTarget = nil

            state.detourSince = nil

            state.detourEmergency = nil

            state.detourBlockedSince = nil

            state.nextDetourValidation = 0

            state.nextDetourAttempt = 0

            state.blockedSince = nil

            state.lastTrace = nil

            --------------------------------------------------
            -- GOAL METADATA
            --------------------------------------------------

            metadata.Arrived = false

            metadata.RequestedPosition = position

            metadata.RoutePosition = destination

            metadata.NextRepath =
                now + NAVIGATION_REPATH_DELAY

            metadata.RetryAt = 0

            metadata.LastError = nil

            metadata.Reason = reason

            state.nextDestinationAttempt = math.huge

            state.status =
                "homicide navigation: " ..
                tostring(reason)

            DebugLog(
                bot:Nick() ..
                " received Homicide navigation goal. " ..
                "Areas: " .. #route ..
                ", Waypoints: " .. #waypoints ..
                ", Expansions: " .. tostring(expansions)
            )

            return true
        end

        --------------------------------------------------
        -- PUBLIC NAVIGATION FUNCTIONS
        --------------------------------------------------

        API.SetNavigationGoal =
            API.RequestNavigationGoal

        --------------------------------------------------
        -- FIND CURRENT VISIBLE PLAYER
        --------------------------------------------------

        local function FindBestVisiblePlayer(
            bot,
            state,
            knowledge,
            requireKnownNonTraitor
        )
            if not istable(state.perception) then
                return nil
            end

            local best = nil

            local bestScore = -math.huge

            local origin = bot:GetPos()

            for _, observation in ipairs(
                state.perception.NearbyPlayers or {}
            ) do

                local target = observation.Entity

                if not observation.Visible or
                    not IsUsablePlayer(target) or
                    target == bot then

                    continue
                end

                --------------------------------------------------
                -- MAIN TRAITOR: ONLY APPROACH KNOWN NON-TRAITORS
                --------------------------------------------------

                if requireKnownNonTraitor then

                    local role, known =
                        GameMode.GetKnownPlayerRole(
                            bot,
                            target
                        )

                    if not known or role ~= "non_traitor" then
                        continue
                    end
                end

                local targetPosition =
                    target:GetPos()

                local distance =
                    origin:Distance(targetPosition)

                if distance < MIN_SOCIAL_DISTANCE or
                    distance > MAX_SOCIAL_DISTANCE then

                    continue
                end

                --------------------------------------------------
                -- PREFER THE NEAREST PLAYER
                --------------------------------------------------

                local score = 2000 - distance

                if score > bestScore then

                    bestScore = score

                    best = {

                        Entity = target,

                        Position = targetPosition,

                        Distance = distance,

                        Visible = true,

                        Age = 0,

                        Score = score
                    }
                end
            end

            return best
        end

        --------------------------------------------------
        -- FIND SUSPICIOUS PLAYER
        --------------------------------------------------

        local function FindBestSuspiciousPlayer(
            bot,
            state,
            knowledge
        )
            local best = nil

            local bestScore = -math.huge

            local origin = bot:GetPos()

            local minimumSuspicion = 25

            for _, target in ipairs(
                knowledge.SuspiciousPlayers or {}
            ) do

                if not IsUsablePlayer(target) or
                    target == bot then

                    continue
                end

                local record =
                    knowledge.Players[target]

                if not istable(record) then
                    continue
                end

                --------------------------------------------------
                -- RECALCULATE DECAYED SUSPICION
                --------------------------------------------------

                local suspicion =
                    KnowledgeAPI.GetSuspicion(
                        bot,
                        target
                    )

                if suspicion < minimumSuspicion then
                    continue
                end

                --------------------------------------------------
                -- POSITION
                --------------------------------------------------

                local position, age, visible =
                    GetKnownPlayerPosition(
                        bot,
                        state,
                        knowledge,
                        target
                    )

                if not isvector(position) or
                    not isnumber(age) then

                    continue
                end

                if age > CONFIG.PerceptionMemoryDuration then
                    continue
                end

                local distance =
                    origin:Distance(position)

                if distance > MAX_INVESTIGATION_DISTANCE then
                    continue
                end

                --------------------------------------------------
                -- CANDIDATE SCORE
                --------------------------------------------------

                local score =
                    suspicion * 1.7 -
                    distance * 0.015 -
                    age * 2

                if score > bestScore then

                    bestScore = score

                    best = {

                        Entity = target,

                        Position = position,

                        Distance = distance,

                        Suspicion = suspicion,

                        Visible = visible,

                        Age = age,

                        Score = score
                    }
                end
            end

            return best
        end

        --------------------------------------------------
        -- FIND KNOWN TRAITOR ACCOMPLICE
        --------------------------------------------------

        local function FindBestKnownAlly(
            bot,
            state,
            knowledge
        )
            local best = nil

            local bestScore = -math.huge

            local origin = bot:GetPos()

            for _, target in ipairs(
                knowledge.KnownTraitors or {}
            ) do

                if not IsUsablePlayer(target) or
                    target == bot then

                    continue
                end

                local position, age, visible =
                    GetKnownPlayerPosition(
                        bot,
                        state,
                        knowledge,
                        target
                    )

                if not isvector(position) then
                    continue
                end

                local distance =
                    origin:Distance(position)

                if distance < MIN_COORDINATION_DISTANCE or
                    distance > MAX_COORDINATION_DISTANCE then

                    continue
                end

                --------------------------------------------------
                -- PREFER RECENTLY OBSERVED ALLIES
                --------------------------------------------------

                age = tonumber(age) or 0

                local score =
                    2000 -
                    distance -
                    age * 100

                if visible then
                    score = score + 100
                end

                if score > bestScore then

                    bestScore = score

                    best = {

                        Entity = target,

                        Position = position,

                        Distance = distance,

                        Visible = visible == true,

                        Age = age,

                        Score = score
                    }
                end
            end

            return best
        end

        --------------------------------------------------
        -- ACTION CANDIDATE STORAGE
        --------------------------------------------------

        local function StoreCandidate(
            bot,
            state,
            actionID,
            candidate
        )
            local behavior =
                API.EnsureState(bot, state)

            if not behavior then
                return
            end

            behavior.Candidates[actionID] =
                candidate
        end

        local function GetCandidate(
            bot,
            state,
            actionID
        )
            local behavior =
                API.EnsureState(bot, state)

            if not behavior then
                return nil
            end

            return behavior.Candidates[actionID]
        end

        --------------------------------------------------
        -- ACTION LIFECYCLE
        --------------------------------------------------

        local function StartAction(
            action,
            bot,
            state
        )
            local behavior =
                API.EnsureState(bot, state)

            if not behavior then
                return
            end

            behavior.CurrentAction = action.ID

            behavior.CurrentIntent =
                action.Intent or action.ID

            behavior.CurrentTarget = nil

            behavior.CurrentTargetName = nil

            behavior.CurrentGoal = nil

            behavior.NavigationActive = false

            behavior.LastNavigationError = nil

            behavior.LastUpdate = CurTime()
        end

        --------------------------------------------------
        -- UPDATE ACTION
        --------------------------------------------------

        local function UpdateAction(
            action,
            bot,
            state
        )
            local behavior =
                API.EnsureState(bot, state)

            if not behavior then
                return
            end

            local candidate = GetCandidate(
                bot,
                state,
                action.ID
            )

            if not istable(candidate) or
                not IsValidPlayer(candidate.Entity) or
                not isvector(candidate.Position) then

                behavior.NavigationActive = false

                return
            end

            --------------------------------------------------
            -- APPROACH POSITION
            --------------------------------------------------

            local goal = GetApproachPosition(
                bot,
                candidate.Position,
                action.ApproachDistance or APPROACH_DISTANCE
            )

            if not isvector(goal) then
                return
            end

            --------------------------------------------------
            -- NAVIGATION REQUEST
            --------------------------------------------------

            local goalKey =
                action.ID ..
                ":" ..
                tostring(candidate.Entity:EntIndex())

            local success =
                API.RequestNavigationGoal(
                    bot,
                    state,
                    action.ID,
                    goalKey,
                    goal,
                    action.Intent or action.ID
                )

            --------------------------------------------------
            -- BEHAVIOR DIAGNOSTICS
            --------------------------------------------------

            behavior.CurrentAction = action.ID

            behavior.CurrentIntent =
                action.Intent or action.ID

            behavior.CurrentTarget =
                candidate.Entity

            behavior.CurrentTargetName =
                candidate.Entity:Nick()

            behavior.CurrentGoal = goal

            behavior.NavigationActive = success

            behavior.LastNavigationError =
                state.homicideNavigation and
                state.homicideNavigation.LastError or
                nil

            behavior.LastUpdate = CurTime()
        end

        --------------------------------------------------
        -- STOP ACTION
        --------------------------------------------------

        local function StopAction(
            action,
            bot,
            state
        )
            API.ClearNavigationGoal(
                bot,
                state,
                action.ID
            )

            local behavior =
                API.EnsureState(bot, state)

            if not behavior then
                return
            end

            if behavior.CurrentAction == action.ID then

                behavior.CurrentAction = nil

                behavior.CurrentIntent = "idle"

                behavior.CurrentTarget = nil

                behavior.CurrentTargetName = nil

                behavior.CurrentGoal = nil

                behavior.NavigationActive = false
            end

            behavior.Candidates[action.ID] = nil

            behavior.LastUpdate = CurTime()
        end

        --------------------------------------------------
        -- REGISTER HOMICIDE ACTION
        --------------------------------------------------

        local function RegisterHomicideAction(
            identifier,
            definition
        )
            definition.Modes = {
                homicide = true
            }

            definition.OnStart = StartAction

            definition.OnUpdate = UpdateAction

            definition.OnStop = StopAction

            local success =
                Decision.RegisterAction(
                    identifier,
                    definition
                )

            if success then

                API.Actions[identifier] = true
            end

            return success
        end

        --------------------------------------------------
        -- ACTION: INVESTIGATE SUSPICIOUS PLAYER
        --------------------------------------------------

        RegisterHomicideAction(
            "homicide_investigate_suspect",
            {

                Intent = "investigate suspicious player",

                ApproachDistance =
                    INVESTIGATION_APPROACH_DISTANCE,

                Roles = {

                    innocent = true,

                    gunner = true,

                    police = true
                },

                CanRun = function(
                    action,
                    bot,
                    state,
                    context
                )
                    if not CanUseHomicideBehavior(
                        bot,
                        state,
                        context
                    ) then

                        return false
                    end

                    local knowledge =
                        GetKnowledge(bot, state)

                    if not knowledge then
                        return false
                    end

                    local role = knowledge.OwnRole

                    if role ~= "innocent" and
                        role ~= "gunner" and
                        role ~= "police" then

                        return false
                    end

                    local candidate =
                        FindBestSuspiciousPlayer(
                            bot,
                            state,
                            knowledge
                        )

                    StoreCandidate(
                        bot,
                        state,
                        action.ID,
                        candidate
                    )

                    return candidate ~= nil
                end,

                Utility = function(
                    action,
                    bot,
                    state
                )
                    local knowledge =
                        GetKnowledge(bot, state)

                    if not knowledge then
                        return 0
                    end

                    local candidate =
                        GetCandidate(
                            bot,
                            state,
                            action.ID
                        )

                    if not candidate then
                        return 0
                    end

                    local baseUtility = 70

                    if knowledge.OwnRole == "police" then

                        baseUtility = 95

                    elseif knowledge.OwnRole == "innocent" then

                        baseUtility = 76

                    elseif knowledge.OwnRole == "gunner" then

                        baseUtility = 72
                    end

                    local suspicionBonus =
                        math.Clamp(
                            (candidate.Suspicion or 25) - 25,
                            0,
                            50
                        ) * 0.25

                    local distancePenalty =
                        math.min(
                            (candidate.Distance or 0) / 250,
                            8
                        )

                    local agePenalty =
                        math.min(
                            (candidate.Age or 0) * 0.3,
                            8
                        )

                    return math.max(
                        1,
                        baseUtility +
                        suspicionBonus -
                        distancePenalty -
                        agePenalty
                    )
                end
            }
        )

        --------------------------------------------------
        -- ACTION: STAY WITH A GROUP
        --------------------------------------------------

        RegisterHomicideAction(
            "homicide_stay_with_group",
            {

                Intent = "stay near other players",

                ApproachDistance = APPROACH_DISTANCE,

                Roles = {

                    innocent = true,

                    gunner = true,

                    police = true
                },

                CanRun = function(
                    action,
                    bot,
                    state,
                    context
                )
                    if not CanUseHomicideBehavior(
                        bot,
                        state,
                        context
                    ) then

                        return false
                    end

                    local knowledge =
                        GetKnowledge(bot, state)

                    if not knowledge then
                        return false
                    end

                    local candidate =
                        FindBestVisiblePlayer(
                            bot,
                            state,
                            knowledge,
                            false
                        )

                    StoreCandidate(
                        bot,
                        state,
                        action.ID,
                        candidate
                    )

                    return candidate ~= nil
                end,

                Utility = function(
                    action,
                    bot,
                    state
                )
                    local knowledge =
                        GetKnowledge(bot, state)

                    if not knowledge then
                        return 0
                    end

                    if knowledge.OwnRole == "police" then
                        return 38
                    end

                    if knowledge.OwnRole == "gunner" then
                        return 42
                    end

                    return 44
                end
            }
        )

        --------------------------------------------------
        -- ACTION: TRAITOR CONCEALMENT
        --------------------------------------------------

        RegisterHomicideAction(
            "homicide_traitor_blend",
            {

                Intent = "blend in with other players",

                ApproachDistance = APPROACH_DISTANCE,

                Roles = {
                    traitor = true
                },

                CanRun = function(
                    action,
                    bot,
                    state,
                    context
                )
                    if not CanUseHomicideBehavior(
                        bot,
                        state,
                        context
                    ) then

                        return false
                    end

                    local knowledge =
                        GetKnowledge(bot, state)

                    if not knowledge or
                        not knowledge.IsTraitor then

                        return false
                    end

                    local candidate =
                        FindBestVisiblePlayer(
                            bot,
                            state,
                            knowledge,
                            knowledge.IsMainTraitor
                        )

                    StoreCandidate(
                        bot,
                        state,
                        action.ID,
                        candidate
                    )

                    return candidate ~= nil
                end,

                Utility = function(
                    action,
                    bot,
                    state
                )
                    return 58
                end
            }
        )

        --------------------------------------------------
        -- ACTION: MAIN TRAITOR COORDINATION
        --------------------------------------------------

        RegisterHomicideAction(
            "homicide_traitor_coordinate",
            {

                Intent = "maintain proximity to known accomplice",

                ApproachDistance =
                    COORDINATION_APPROACH_DISTANCE,

                Roles = {
                    traitor = true
                },

                CanRun = function(
                    action,
                    bot,
                    state,
                    context
                )
                    if not CanUseHomicideBehavior(
                        bot,
                        state,
                        context
                    ) then

                        return false
                    end

                    local knowledge =
                        GetKnowledge(bot, state)

                    if not knowledge or
                        not knowledge.IsTraitor or
                        not knowledge.IsMainTraitor then

                        return false
                    end

                    local candidate =
                        FindBestKnownAlly(
                            bot,
                            state,
                            knowledge
                        )

                    StoreCandidate(
                        bot,
                        state,
                        action.ID,
                        candidate
                    )

                    return candidate ~= nil
                end,

                Utility = function(
                    action,
                    bot,
                    state
                )
                    local candidate =
                        GetCandidate(
                            bot,
                            state,
                            action.ID
                        )

                    if not candidate then
                        return 0
                    end

                    return 78
                end
            }
        )

        --------------------------------------------------
        -- BOT CREATED
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)

            API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT SPAWN
        --------------------------------------------------

        self.OnBotSpawn = function(module, bot, state)

            state.homicideBehavior = nil

            state.homicideNavigation = nil

            API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            if state.decision then

                Decision.StopCurrentAction(
                    bot,
                    state,
                    GameMode.GetContext(bot),
                    "died"
                )
            end

            API.ClearNavigationGoal(
                bot,
                state
            )

            state.homicideBehavior = nil

            state.status = "dead"
        end

        --------------------------------------------------
        -- RAGDOLL START
        --------------------------------------------------

        self.OnBotRagdollStart = function(module, bot, state)

            -- Stop the selected decision as well as navigation.
            -- Otherwise the decision module retains an action
            -- that cannot execute while the bot is ragdolled.

            if state.decision then

                Decision.StopCurrentAction(
                    bot,
                    state,
                    GameMode.GetContext(bot),
                    "ragdolled"
                )
            end

            API.ClearNavigationGoal(
                bot,
                state
            )

            local behavior =
                API.EnsureState(bot, state)

            if behavior then

                behavior.CurrentAction = nil

                behavior.CurrentIntent = "ragdolled"

                behavior.CurrentTarget = nil

                behavior.CurrentTargetName = nil

                behavior.CurrentGoal = nil

                behavior.NavigationActive = false
            end

            state.status = "ragdolled"
        end

        --------------------------------------------------
        -- RECOVERED
        --------------------------------------------------

        self.OnBotRecovered = function(module, bot, state)

            state.homicideNavigation = nil

            state.homicideBehavior = nil

            API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- ROUND INACTIVE
        --------------------------------------------------

        self.OnBotRoundInactive = function(
            module,
            bot,
            state
        )
            if state.decision then

                Decision.StopCurrentAction(
                    bot,
                    state,
                    GameMode.GetContext(bot),
                    "round inactive"
                )
            end

            API.ClearNavigationGoal(
                bot,
                state
            )

            local behavior =
                API.EnsureState(bot, state)

            if behavior then

                behavior.CurrentAction = nil

                behavior.CurrentIntent = "waiting for round"

                behavior.CurrentTarget = nil

                behavior.CurrentTargetName = nil

                behavior.CurrentGoal = nil

                behavior.NavigationActive = false
            end
        end

        --------------------------------------------------
        -- BOT REMOVED
        --------------------------------------------------

        self.OnBotRemoved = function(module, bot, state)

            if not istable(state) then
                return
            end

            state.homicideBehavior = nil

            state.homicideNavigation = nil
        end

        --------------------------------------------------
        -- PUBLIC STATUS
        --------------------------------------------------

        function API.PrintStatus(bot, state, output)

            output = output or framework.Log

            if not IsValid(bot) or not istable(state) then
                return
            end

            local behavior =
                API.EnsureState(bot, state)

            local knowledge =
                GetKnowledge(bot, state)

            output(
                "Alive: " ..
                tostring(bot:Alive())
            )

            output(
                "Fake/ragdoll detected: " ..
                tostring(framework.IsFaked(bot))
            )

            output(
                "Bot management state: " ..
                tostring(state.status)
            )

            output(
                "Homicide behavior enabled: " ..
                tostring(CONFIG.HomicideBehaviorEnabled)
            )

            output(
                "Homicide navigation enabled: " ..
                tostring(CONFIG.HomicideNavigationEnabled)
            )

            output(
                "Knowledge active: " ..
                tostring(knowledge and knowledge.Active or false)
            )

            output(
                "Role: " ..
                tostring(knowledge and knowledge.OwnRole or "unknown")
            )

            output(
                "Main traitor: " ..
                tostring(knowledge and knowledge.IsMainTraitor or false)
            )

            output(
                "Current action: " ..
                tostring(behavior.CurrentAction or "none")
            )

            output(
                "Current intent: " ..
                tostring(behavior.CurrentIntent)
            )

            output(
                "Target: " ..
                tostring(behavior.CurrentTargetName or "none")
            )

            output(
                "Goal: " ..
                tostring(behavior.CurrentGoal)
            )

            if isvector(behavior.CurrentGoal) then

                output(
                    "Distance to goal: " ..
                    math.floor(
                        bot:GetPos():Distance(behavior.CurrentGoal)
                    )
                )
            end

            output(
                "Navigation active: " ..
                tostring(behavior.NavigationActive)
            )

            output(
                "Last navigation error: " ..
                tostring(behavior.LastNavigationError)
            )

            local navigation =
                state.homicideNavigation

            if navigation then

                output(
                    "Navigation owner: " ..
                    tostring(navigation.Owner)
                )

                output(
                    "Navigation key: " ..
                    tostring(navigation.Key)
                )

                output(
                    "Navigation reason: " ..
                    tostring(navigation.Reason)
                )

                output(
                    "Arrived: " ..
                    tostring(navigation.Arrived)
                )

                output(
                    "Requested position: " ..
                    tostring(navigation.RequestedPosition)
                )

                output(
                    "Route position: " ..
                    tostring(navigation.RoutePosition)
                )

                output(
                    "Next repath: " ..
                    tostring(navigation.NextRepath)
                )

                output(
                    "Navigation error: " ..
                    tostring(navigation.LastError)
                )

            else

                output("Homicide navigation goal: none")
            end

            output(
                "Locomotion route active: " ..
                tostring(state.hasRoute == true)
            )

            output(
                "Registered Homicide actions: " ..
                table.Count(API.Actions)
            )
        end

        --------------------------------------------------
        -- DIAGNOSTIC COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_homicide_behavior",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== HOMICIDE BEHAVIOR ==========")

                Log(
                    "Active mode: " ..
                    tostring(GameMode.GetCurrentMode())
                )

                Log(
                    "Round active: " ..
                    tostring(GameMode.IsRoundActive())
                )

                Log(
                    "Behavior enabled: " ..
                    tostring(CONFIG.HomicideBehaviorEnabled)
                )

                Log(
                    "Navigation enabled: " ..
                    tostring(CONFIG.HomicideNavigationEnabled)
                )

                Log(
                    "Registered actions: " ..
                    table.Count(API.Actions)
                )

                Log("----------------------------------------")

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    Log("Bot: " .. bot:Nick())

                    API.PrintStatus(
                        bot,
                        state,
                        Log
                    )

                    Log("----------------------------------------")
                end

                Log("========================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        Log("Homicide behavior module initialized.")

        Log(
            "Registered actions: " ..
            table.Count(API.Actions)
        )

        Log("Role-specific navigation enabled.")

        Log("Autonomous combat: disabled.")

        return true
    end
})