--[[
    ZCAI - Locomotion

    Version: 0.3.3 extraction

    Responsibilities:
      - A* navmesh navigation
      - Connected area discovery
      - Area-to-area waypoint generation
      - Collision-aware waypoint following
      - Player-sized hull traces
      - Line-of-sight route smoothing
      - Forward-constrained obstacle detours
      - Detour target persistence
      - Detour search cooldown
      - Obstacle confirmation
      - Goal-visible detour preference
      - Waypoint-priority route resumption
      - Emergency rear-facing recovery
      - Dynamic obstacle detection
      - Automatic route recalculation
      - Progress-based stuck detection
      - Recent destination memory
      - Navigation debug visualization

    Lifecycle and bot spawning are handled by
    bot_management.lua.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("locomotion", {

    Priority = 30,

    Dependencies = {
        "gamemode_awareness",
        "bot_management"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.Locomotion = {}

        local API = framework.Locomotion

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)
            framework.Log(message)
        end

        local function DebugLog(message)
            framework.DebugLog("[LOCOMOTION] " .. tostring(message))
        end

        --------------------------------------------------
        -- NAVMESH UTILITIES
        --------------------------------------------------

        local function IsValidArea(area)

            if not area then
                return false
            end

            local success, result = pcall(function()
                return area:IsValid()
            end)

            return success and result == true
        end

        --------------------------------------------------
        -- AREA ID
        --------------------------------------------------

        local function GetAreaID(area)

            if not IsValidArea(area) then
                return nil
            end

            local success, id = pcall(function()
                return area:GetID()
            end)

            if success and isnumber(id) then
                return id
            end

            return nil
        end

        --------------------------------------------------
        -- AREA CENTER
        --------------------------------------------------

        local function GetAreaCenter(area)

            if not IsValidArea(area) then
                return nil
            end

            local success, center = pcall(function()
                return area:GetCenter()
            end)

            if success and isvector(center) then
                return center
            end

            return nil
        end

        --------------------------------------------------
        -- CURRENT NAVMESH AREA
        --------------------------------------------------

        local function GetCurrentNavArea(bot)

            if not IsValid(bot) or not navmesh.IsLoaded() then
                return nil
            end

            local position = bot:GetPos()

            local success, area = pcall(function()
                return navmesh.GetNavArea(position, 128)
            end)

            if success and IsValidArea(area) then
                return area
            end

            local nearestSuccess, nearest = pcall(function()
                return navmesh.GetNearestNavArea(
                    position,
                    false,
                    1500,
                    false,
                    true
                )
            end)

            if nearestSuccess and IsValidArea(nearest) then
                return nearest
            end

            return nil
        end

        --------------------------------------------------
        -- BINARY MIN HEAP
        --------------------------------------------------

        local function HeapPush(heap, node)

            local index = #heap + 1

            while index > 1 do

                local parent = math.floor(index / 2)

                if heap[parent].f <= node.f then
                    break
                end

                heap[index] = heap[parent]

                index = parent
            end

            heap[index] = node
        end

        --------------------------------------------------
        -- HEAP POP
        --------------------------------------------------

        local function HeapPop(heap)

            if #heap == 0 then
                return nil
            end

            local root = heap[1]

            local last = table.remove(heap)

            if #heap == 0 then
                return root
            end

            local index = 1

            local count = #heap

            while true do

                local left = index * 2

                local right = left + 1

                if left > count then
                    break
                end

                local smallest = left

                if right <= count and
                    heap[right].f < heap[left].f then

                    smallest = right
                end

                if last.f <= heap[smallest].f then
                    break
                end

                heap[index] = heap[smallest]

                index = smallest
            end

            heap[index] = last

            return root
        end

        --------------------------------------------------
        -- A* HEURISTIC
        --------------------------------------------------

        local function EstimateCost(area, goal)

            local a = GetAreaCenter(area)

            local b = GetAreaCenter(goal)

            if not a or not b then
                return math.huge
            end

            return a:Distance(b)
        end

        --------------------------------------------------
        -- A* TRAVERSAL COST
        --------------------------------------------------

        local function GetTraversalCost(fromArea, toArea)

            local fromCenter = GetAreaCenter(fromArea)

            local toCenter = GetAreaCenter(toArea)

            if not fromCenter or not toCenter then
                return math.huge
            end

            local distance = fromCenter:Distance(toCenter)

            local heightChange = 0

            local success, result = pcall(function()

                return fromArea:ComputeAdjacentConnectionHeightChange(
                    toArea
                )
            end)

            if success and isnumber(result) then

                heightChange = math.abs(result)
            end

            return distance +
                heightChange * CONFIG.HeightChangePenalty
        end

        --------------------------------------------------
        -- A* ROUTE RECONSTRUCTION
        --------------------------------------------------

        local function ReconstructRoute(
            cameFrom,
            areaByID,
            startID,
            goalID
        )
            local reverseRoute = {}

            local currentID = goalID

            local iterations = 0

            while currentID do

                iterations = iterations + 1

                if iterations > CONFIG.MaxAStarExpansions then
                    return nil
                end

                local area = areaByID[currentID]

                if not IsValidArea(area) then
                    return nil
                end

                reverseRoute[#reverseRoute + 1] = area

                if currentID == startID then
                    break
                end

                currentID = cameFrom[currentID]
            end

            if not reverseRoute[#reverseRoute] or
                GetAreaID(reverseRoute[#reverseRoute]) ~= startID then

                return nil
            end

            local route = {}

            for i = #reverseRoute, 1, -1 do

                route[#route + 1] = reverseRoute[i]
            end

            return route
        end

        --------------------------------------------------
        -- A* ROUTE CALCULATION
        --------------------------------------------------

        local function ComputeAreaRoute(startArea, goalArea)

            if not IsValidArea(startArea) or
                not IsValidArea(goalArea) then

                return nil
            end

            local startID = GetAreaID(startArea)

            local goalID = GetAreaID(goalArea)

            if not startID or not goalID then
                return nil
            end

            if startID == goalID then
                return {startArea}, 0
            end

            local openHeap = {}

            local cameFrom = {}

            local gScore = {}

            local areaByID = {}

            local closed = {}

            gScore[startID] = 0

            areaByID[startID] = startArea

            areaByID[goalID] = goalArea

            HeapPush(openHeap, {

                id = startID,

                g = 0,

                f = EstimateCost(
                    startArea,
                    goalArea
                )
            })

            local expansions = 0

            while #openHeap > 0 do

                local entry = HeapPop(openHeap)

                local currentID = entry.id

                local currentArea = areaByID[currentID]

                if not closed[currentID] and
                    entry.g <=
                    (gScore[currentID] or math.huge) + 0.001 then

                    --------------------------------------------------
                    -- GOAL REACHED
                    --------------------------------------------------

                    if currentID == goalID then

                        return ReconstructRoute(
                            cameFrom,
                            areaByID,
                            startID,
                            goalID
                        ), expansions
                    end

                    closed[currentID] = true

                    expansions = expansions + 1

                    if expansions >=
                        CONFIG.MaxAStarExpansions then

                        break
                    end

                    --------------------------------------------------
                    -- ADJACENT AREAS
                    --------------------------------------------------

                    local success, adjacent = pcall(function()

                        return currentArea:GetAdjacentAreas()
                    end)

                    if success and istable(adjacent) then

                        for _, neighbor in pairs(adjacent) do

                            if not IsValidArea(neighbor) then
                                continue
                            end

                            local neighborID =
                                GetAreaID(neighbor)

                            if not neighborID or
                                closed[neighborID] then

                                continue
                            end

                            areaByID[neighborID] = neighbor

                            local edgeCost = GetTraversalCost(
                                currentArea,
                                neighbor
                            )

                            if edgeCost == math.huge then
                                continue
                            end

                            local tentativeG =
                                (gScore[currentID] or math.huge) +
                                edgeCost

                            local previousG =
                                gScore[neighborID] or math.huge

                            if tentativeG < previousG then

                                cameFrom[neighborID] = currentID

                                gScore[neighborID] = tentativeG

                                HeapPush(openHeap, {

                                    id = neighborID,

                                    g = tentativeG,

                                    f = tentativeG +
                                        EstimateCost(
                                            neighbor,
                                            goalArea
                                        )
                                })
                            end
                        end
                    end
                end
            end

            return nil, expansions
        end

        --------------------------------------------------
        -- REACHABLE AREA DISCOVERY
        --------------------------------------------------

        local function BuildReachableAreas(startArea)

            if not IsValidArea(startArea) then
                return {}
            end

            local startID = GetAreaID(startArea)

            if not startID then
                return {}
            end

            local queue = {
                startArea
            }

            local visited = {
                [startID] = true
            }

            local reachable = {}

            local head = 1

            local areaCount = 3000

            local countSuccess, countResult = pcall(function()
                return navmesh.GetNavAreaCount()
            end)

            if countSuccess and isnumber(countResult) then
                areaCount = countResult
            end

            local maxNodes = areaCount + 10

            while head <= #queue and head <= maxNodes do

                local current = queue[head]

                head = head + 1

                reachable[#reachable + 1] = current

                local success, adjacent = pcall(function()

                    return current:GetAdjacentAreas()
                end)

                if success and istable(adjacent) then

                    for _, neighbor in pairs(adjacent) do

                        if not IsValidArea(neighbor) then
                            continue
                        end

                        local id = GetAreaID(neighbor)

                        if not id or visited[id] then
                            continue
                        end

                        visited[id] = true

                        queue[#queue + 1] = neighbor
                    end
                end
            end

            return reachable
        end

        --------------------------------------------------
        -- EXPLORATION MEMORY
        --------------------------------------------------

        local function RememberDestination(state, position)

            if not isvector(position) then
                return
            end

            state.recentDestinations =
                state.recentDestinations or {}

            table.insert(
                state.recentDestinations,
                1,
                position
            )

            while #state.recentDestinations >
                CONFIG.DestinationMemorySize do

                table.remove(state.recentDestinations)
            end
        end

        --------------------------------------------------
        -- RECENT DESTINATION CHECK
        --------------------------------------------------

        local function IsRecentDestination(state, position)

            local threshold =
                CONFIG.DestinationAvoidDistance ^ 2

            for _, previous in ipairs(
                state.recentDestinations or {}
            ) do

                if position:DistToSqr(previous) < threshold then
                    return true
                end
            end

            return false
        end

        --------------------------------------------------
        -- WAYPOINT UTILITIES
        --------------------------------------------------

        local function AddWaypoint(
            waypoints,
            position,
            kind,
            areaID,
            nextAreaID
        )
            if not isvector(position) then
                return
            end

            local previous = waypoints[#waypoints]

            if previous and
                previous.pos:DistToSqr(position) < 16 then

                return
            end

            waypoints[#waypoints + 1] = {

                pos = position,

                kind = kind,

                areaID = areaID,

                nextAreaID = nextAreaID
            }
        end

        --------------------------------------------------
        -- AREA TRANSITION POINTS
        --------------------------------------------------

        local function GetTransitionPoints(fromArea, toArea)

            local fromCenter = GetAreaCenter(fromArea)

            local toCenter = GetAreaCenter(toArea)

            if not fromCenter or not toCenter then
                return nil, nil
            end

            local success, toPoint = pcall(function()

                return toArea:GetClosestPointOnArea(
                    fromCenter
                )
            end)

            if not success or not isvector(toPoint) then

                return fromCenter, toCenter
            end

            local fromSuccess, fromPoint = pcall(function()

                return fromArea:GetClosestPointOnArea(
                    toPoint
                )
            end)

            if not fromSuccess or not isvector(fromPoint) then

                return fromCenter, toPoint
            end

            return fromPoint, toPoint
        end

        --------------------------------------------------
        -- BUILD ROUTE WAYPOINTS
        --------------------------------------------------

        local function BuildWaypoints(bot, route, destination)

            if not IsValid(bot) or
                not istable(route) or
                #route == 0 then

                return nil
            end

            local waypoints = {}

            for i = 2, #route do

                local fromArea = route[i - 1]

                local toArea = route[i]

                local fromID = GetAreaID(fromArea)

                local toID = GetAreaID(toArea)

                if not fromID or not toID then
                    return nil
                end

                local fromPoint, toPoint =
                    GetTransitionPoints(
                        fromArea,
                        toArea
                    )

                if not fromPoint or not toPoint then
                    return nil
                end

                AddWaypoint(
                    waypoints,
                    fromPoint,
                    "portal_exit",
                    fromID,
                    toID
                )

                AddWaypoint(
                    waypoints,
                    toPoint,
                    "portal_enter",
                    toID
                )

                local center = GetAreaCenter(toArea)

                if center and
                    center:DistToSqr(toPoint) >
                    CONFIG.CenterTolerance ^ 2 then

                    AddWaypoint(
                        waypoints,
                        center,
                        "area_center",
                        toID
                    )
                end
            end

            local goalArea = route[#route]

            local goalID = GetAreaID(goalArea)

            AddWaypoint(
                waypoints,
                destination,
                "destination",
                goalID
            )

            return waypoints
        end

        --------------------------------------------------
        -- ROUTE LENGTH
        --------------------------------------------------

        local function CalculateRouteLength(
            startPosition,
            waypoints
        )
            local total = 0

            local previous = startPosition

            for _, waypoint in ipairs(waypoints) do

                total = total +
                    previous:Distance(waypoint.pos)

                previous = waypoint.pos
            end

            return total
        end

        --------------------------------------------------
        -- CLEAR ROUTE STATE
        --------------------------------------------------

        local function ClearRouteState(state)

            state.hasRoute = false

            state.routeAreas = nil

            state.waypoints = nil

            state.waypointIndex = 1

            state.destination = nil

            state.requestedDestination = nil

            state.routeLength = 0

            state.routeCursor = 0

            state.progressSampleDistance = nil

            state.progressSampleWaypoint = nil

            state.cachedSteeringTarget = nil

            state.detourTarget = nil

            state.detourSince = nil

            state.detourEmergency = nil

            state.detourBlockedSince = nil

            state.nextDetourValidation = 0

            state.nextDetourAttempt = 0

            state.blockedSince = nil

            state.nextSteeringCheck = 0

            state.lastTrace = nil

            state.obstacleCount = 0

            state.moveYaw = nil
        end

        --------------------------------------------------
        -- RESET ROUTE
        --------------------------------------------------

        local function ResetRoute(bot, state, reason)

            ClearRouteState(state)

            state.status = "searching"

            state.lastProgressTime = CurTime()

            state.nextDestinationAttempt =
                CurTime() +
                (tonumber(CONFIG.RouteRetryCooldown) or 1.5)

            DebugLog(
                bot:Nick() ..
                ": " ..
                tostring(reason or "Route reset.")
            )
        end

        --------------------------------------------------
        -- PLAYER HULL
        --------------------------------------------------

        local function GetBotHull(bot)

            local success, mins, maxs = pcall(function()

                return bot:GetHull()
            end)

            if success and
                isvector(mins) and
                isvector(maxs) then

                return mins, maxs
            end

            local width = CONFIG.HullWidth or 16

            local height = CONFIG.HullHeight or 72

            return
                Vector(-width, -width, 0),
                Vector(width, width, height)
        end

        --------------------------------------------------
        -- COLLISION TRACE
        --------------------------------------------------

        local function TraceHullTo(bot, target)

            if not IsValid(bot) or not isvector(target) then
                return false, nil
            end

            local mins, maxs = GetBotHull(bot)

            local mask = MASK_PLAYERSOLID or MASK_SOLID

            local trace = util.TraceHull({

                start = bot:GetPos(),

                endpos = target,

                mins = mins,

                maxs = maxs,

                filter = bot,

                mask = mask
            })

            local clear =
                not trace.Hit and
                not trace.StartSolid and
                not trace.AllSolid

            return clear, trace
        end

        --------------------------------------------------
        -- COLLISION TRACE BETWEEN POSITIONS
        --------------------------------------------------

        local function TraceHullBetween(
            bot,
            startPosition,
            target
        )
            if not IsValid(bot) or
                not isvector(startPosition) or
                not isvector(target) then

                return false, nil
            end

            local mins, maxs = GetBotHull(bot)

            local mask = MASK_PLAYERSOLID or MASK_SOLID

            local trace = util.TraceHull({

                start = startPosition,

                endpos = target,

                mins = mins,

                maxs = maxs,

                filter = bot,

                mask = mask
            })

            local clear =
                not trace.Hit and
                not trace.StartSolid and
                not trace.AllSolid

            return clear, trace
        end

        --------------------------------------------------
        -- LOCAL DETOUR CANDIDATES
        --------------------------------------------------

        local function AddCandidate(candidates, position)

            if not isvector(position) then
                return
            end

            for _, existing in ipairs(candidates) do

                if existing:DistToSqr(position) <
                    32 * 32 then

                    return
                end
            end

            candidates[#candidates + 1] = position
        end

        --------------------------------------------------
        -- FIND LOCAL DETOUR
        --------------------------------------------------

        local function FindLocalDetour(
            bot,
            state,
            target
        )
            if not IsValid(bot) or not isvector(target) then
                return nil, false
            end

            local area = GetCurrentNavArea(bot)

            if not IsValidArea(area) then
                return nil, false
            end

            local candidates = {}

            local center = GetAreaCenter(area)

            AddCandidate(
                candidates,
                center
            )

            --------------------------------------------------
            -- CLOSEST POINT TO TARGET
            --------------------------------------------------

            local closeSuccess, closePoint = pcall(function()

                return area:GetClosestPointOnArea(target)
            end)

            if closeSuccess and isvector(closePoint) then

                AddCandidate(
                    candidates,
                    closePoint
                )
            end

            --------------------------------------------------
            -- NAVMESH RANDOM POINTS
            --------------------------------------------------

            for i = 1, CONFIG.DetourSamples do

                local success, position = pcall(function()

                    return area:GetRandomPoint()
                end)

                if success and isvector(position) then

                    AddCandidate(
                        candidates,
                        position
                    )
                end
            end

            --------------------------------------------------
            -- AREA CORNERS
            --------------------------------------------------

            for i = 0, 3 do

                local success, corner = pcall(function()

                    return area:GetCorner(i)
                end)

                if success and isvector(corner) then

                    local normalizeSuccess, normalized =
                        pcall(function()

                            return area:GetClosestPointOnArea(
                                corner
                            )
                        end)

                    if normalizeSuccess and isvector(normalized) then

                        AddCandidate(
                            candidates,
                            normalized
                        )
                    end
                end
            end

            --------------------------------------------------
            -- REFERENCE FORWARD DIRECTION
            --------------------------------------------------

            local origin = bot:GetPos()

            local forward = target - origin

            forward.z = 0

            if forward:LengthSqr() < 1 then
                return nil, false
            end

            forward:Normalize()

            --------------------------------------------------
            -- CANDIDATE SCORING
            --------------------------------------------------

            local targetDistance = origin:Distance(target)

            local bestCandidate = nil

            local bestScore = math.huge

            local bestPartialCandidate = nil

            local bestPartialScore = math.huge

            local bestEmergencyCandidate = nil

            local bestEmergencyScore = math.huge

            local bestEmergencyPartial = nil

            local bestEmergencyPartialScore = math.huge

            local minimumDot =
                tonumber(CONFIG.DetourForwardDotThreshold) or 0

            minimumDot = math.Clamp(
                minimumDot,
                -1,
                1
            )

            for _, candidate in ipairs(candidates) do

                --------------------------------------------------
                -- BASIC DISTANCE FILTERS
                --------------------------------------------------

                if origin:DistToSqr(candidate) < 48 * 48 then
                    continue
                end

                local botDistance =
                    origin:Distance(candidate)

                if botDistance > 550 then
                    continue
                end

                --------------------------------------------------
                -- CANDIDATE DIRECTION
                --------------------------------------------------

                local candidateDirection =
                    candidate - origin

                candidateDirection.z = 0

                if candidateDirection:LengthSqr() < 1 then
                    continue
                end

                candidateDirection:Normalize()

                -- Dot product:
                --   1  = directly forward
                --   0  = exactly sideways
                --  -1  = directly behind

                local forwardDot =
                    forward:Dot(candidateDirection)

                --------------------------------------------------
                -- GOAL DISTANCE FILTER
                --------------------------------------------------

                local targetDistanceAfter =
                    candidate:Distance(target)

                local maximumDistanceRatio =
                    forwardDot >= minimumDot and 1.4 or 1.8

                if targetDistanceAfter >
                    targetDistance * maximumDistanceRatio then

                    continue
                end

                --------------------------------------------------
                -- BOT TO CANDIDATE TRACE
                --------------------------------------------------

                local clearToCandidate = TraceHullTo(
                    bot,
                    candidate
                )

                if not clearToCandidate then
                    continue
                end

                --------------------------------------------------
                -- CANDIDATE TO ORIGINAL WAYPOINT TRACE
                --------------------------------------------------

                local clearToGoal = TraceHullBetween(
                    bot,
                    candidate,
                    target
                )

                --------------------------------------------------
                -- SCORE
                --------------------------------------------------

                local alignmentPenalty =
                    (1 - math.max(forwardDot, 0)) * 80

                local score =
                    targetDistanceAfter +
                    botDistance * 0.25 +
                    alignmentPenalty

                if clearToGoal then
                    score = score - 180
                end

                --------------------------------------------------
                -- NORMAL FORWARD DETOURS
                --------------------------------------------------

                if forwardDot >= minimumDot then

                    if clearToGoal then

                        if score < bestScore then

                            bestScore = score

                            bestCandidate = candidate
                        end

                    else

                        if score < bestPartialScore then

                            bestPartialScore = score

                            bestPartialCandidate = candidate
                        end
                    end

                --------------------------------------------------
                -- REAR-FACING EMERGENCY CANDIDATES
                --------------------------------------------------

                else

                    local emergencyScore =
                        targetDistanceAfter +
                        botDistance * 0.25 +
                        200 +
                        (1 + forwardDot) * 120

                    if clearToGoal then

                        if emergencyScore < bestEmergencyScore then

                            bestEmergencyScore = emergencyScore

                            bestEmergencyCandidate = candidate
                        end

                    else

                        if emergencyScore <
                            bestEmergencyPartialScore then

                            bestEmergencyPartialScore =
                                emergencyScore

                            bestEmergencyPartial = candidate
                        end
                    end
                end
            end

            --------------------------------------------------
            -- NORMAL DETOUR: CLEAR PATH BACK TO GOAL
            --------------------------------------------------

            if bestCandidate then

                DebugLog(
                    bot:Nick() ..
                    " found a forward detour with a clear path back to its waypoint."
                )

                return bestCandidate, false
            end

            --------------------------------------------------
            -- NORMAL PARTIAL DETOUR
            --------------------------------------------------

            local blockedFor =
                CurTime() -
                (state.blockedSince or CurTime())

            local partialDelay =
                tonumber(CONFIG.DetourPartialFallbackDelay) or 1.2

            if blockedFor >= partialDelay and
                bestPartialCandidate then

                DebugLog(
                    bot:Nick() ..
                    " selected a partial forward detour."
                )

                return bestPartialCandidate, false
            end

            --------------------------------------------------
            -- EMERGENCY REAR-FACING DETOUR
            --------------------------------------------------

            local emergencyDelay =
                tonumber(CONFIG.DetourEmergencyRecoveryDelay) or 3

            if blockedFor >= emergencyDelay then

                if bestEmergencyCandidate then

                    DebugLog(
                        bot:Nick() ..
                        " has no forward detour. " ..
                        "Using emergency rear-facing recovery."
                    )

                    return bestEmergencyCandidate, true
                end

                if blockedFor >= emergencyDelay + partialDelay and
                    bestEmergencyPartial then

                    DebugLog(
                        bot:Nick() ..
                        " using a partial emergency recovery detour."
                    )

                    return bestEmergencyPartial, true
                end
            end

            return nil, false
        end

        --------------------------------------------------
        -- DESTINATION SEARCH
        --------------------------------------------------

        local function FindDestination(bot, state)

            if not IsValid(bot) then
                return false
            end

            if not navmesh.IsLoaded() then

                state.status = "no navmesh"

                return false
            end

            local startArea = GetCurrentNavArea(bot)

            if not IsValidArea(startArea) then

                Log(
                    bot:Nick() ..
                    " is not standing on a navmesh area."
                )

                state.status = "outside navmesh"

                return false
            end

            local reachable =
                BuildReachableAreas(startArea)

            if #reachable == 0 then

                state.status = "no reachable areas"

                Log("No reachable navmesh areas.")

                return false
            end

            local origin = bot:GetPos()

            local minDistanceSqr =
                CONFIG.MinDestinationDistance ^ 2

            local candidates = {}

            for _, area in ipairs(reachable) do

                candidates[#candidates + 1] = area
            end

            --------------------------------------------------
            -- SHUFFLE CANDIDATES
            --------------------------------------------------

            for i = #candidates, 2, -1 do

                local j = math.random(i)

                candidates[i], candidates[j] =
                    candidates[j], candidates[i]
            end

            local stats = {

                reachableAreas = #reachable,

                sampled = 0,

                invalid = 0,

                tooClose = 0,

                recent = 0,

                routeFailures = 0,

                expansions = 0
            }

            --------------------------------------------------
            -- TWO PASS SEARCH
            --------------------------------------------------

            for pass = 1, 2 do

                local avoidRecent = pass == 1

                local attempted = 0

                for _, area in ipairs(candidates) do

                    if attempted >=
                        CONFIG.DestinationAttempts then

                        break
                    end

                    if not IsValidArea(area) then

                        stats.invalid =
                            stats.invalid + 1

                        continue
                    end

                    local success, destination = pcall(function()

                        return area:GetRandomPoint()
                    end)

                    if not success or not isvector(destination) then

                        stats.invalid =
                            stats.invalid + 1

                        continue
                    end

                    stats.sampled =
                        stats.sampled + 1

                    --------------------------------------------------
                    -- MINIMUM DISTANCE
                    --------------------------------------------------

                    if origin:DistToSqr(destination) <
                        minDistanceSqr then

                        stats.tooClose =
                            stats.tooClose + 1

                        continue
                    end

                    --------------------------------------------------
                    -- DESTINATION MEMORY
                    --------------------------------------------------

                    if avoidRecent and
                        IsRecentDestination(state, destination) then

                        stats.recent =
                            stats.recent + 1

                        continue
                    end

                    attempted = attempted + 1

                    --------------------------------------------------
                    -- CALCULATE ROUTE
                    --------------------------------------------------

                    local route, expansions =
                        ComputeAreaRoute(
                            startArea,
                            area
                        )

                    stats.expansions =
                        stats.expansions + (expansions or 0)

                    if not route then

                        stats.routeFailures =
                            stats.routeFailures + 1

                        continue
                    end

                    --------------------------------------------------
                    -- BUILD WAYPOINTS
                    --------------------------------------------------

                    local waypoints = BuildWaypoints(
                        bot,
                        route,
                        destination
                    )

                    if not waypoints or #waypoints == 0 then

                        stats.routeFailures =
                            stats.routeFailures + 1

                        continue
                    end

                    --------------------------------------------------
                    -- ACCEPT ROUTE
                    --------------------------------------------------

                    state.routeAreas = route

                    state.waypoints = waypoints

                    state.waypointIndex = 1

                    state.hasRoute = true

                    state.destination = destination

                    state.requestedDestination = destination

                    state.routeLength = CalculateRouteLength(
                        origin,
                        waypoints
                    )

                    state.routeCursor = 0

                    state.status = "exploring"

                    state.lastProgressTime = CurTime()

                    state.nextProgressSample =
                        CurTime() + CONFIG.ProgressSampleInterval

                    state.progressSampleWaypoint = 1

                    state.progressSampleDistance =
                        origin:Distance(waypoints[1].pos)

                    state.progressSamplePosition = origin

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

                    RememberDestination(
                        state,
                        destination
                    )

                    state.lastSearchStats = stats

                    Log(
                        bot:Nick() ..
                        " calculated a navmesh route. " ..
                        "Areas: " .. #route ..
                        ", Waypoints: " .. #waypoints ..
                        ", Length: " .. math.floor(state.routeLength)
                    )

                    DebugLog(
                        "Destination: " ..
                        tostring(destination)
                    )

                    DebugLog(
                        "Reachable areas: " ..
                        tostring(#reachable)
                    )

                    DebugLog(
                        "A* expansions: " ..
                        tostring(expansions)
                    )

                    return true
                end
            end

            --------------------------------------------------
            -- SEARCH FAILURE
            --------------------------------------------------

            state.hasRoute = false

            state.routeAreas = nil

            state.waypoints = nil

            state.destination = nil

            state.requestedDestination = nil

            state.status = "searching"

            state.lastSearchStats = stats

            Log(
                "Destination search failed for " ..
                bot:Nick() ..
                " | Reachable areas: " .. stats.reachableAreas ..
                " | Samples: " .. stats.sampled ..
                " | Invalid: " .. stats.invalid ..
                " | Too close: " .. stats.tooClose ..
                " | Recent: " .. stats.recent ..
                " | Route failures: " .. stats.routeFailures ..
                " | A* expansions: " .. stats.expansions
            )

            return false
        end

        --------------------------------------------------
        -- STEERING TARGET SELECTION
        --------------------------------------------------

        local function GetSteeringTarget(bot, state)

            if not state.hasRoute or
                not istable(state.waypoints) then

                return nil
            end

            local now = CurTime()

            local position = bot:GetPos()

            --------------------------------------------------
            -- CACHED STEERING RESULT
            --------------------------------------------------

            -- Cache both successful and unsuccessful results.
            --
            -- StartCommand runs every server tick. Without caching
            -- nil results, failed obstacle searches could be repeated
            -- many times before the next Think interval.

            if now < (state.nextSteeringCheck or 0) then

                return state.cachedSteeringTarget
            end

            state.nextSteeringCheck =
                now + CONFIG.SteeringCheckInterval

            --------------------------------------------------
            -- PRIORITY 1: CHECK THE ORIGINAL ROUTE
            --------------------------------------------------

            -- Always check whether one of the original waypoints
            -- is reachable before considering a temporary detour.

            local currentIndex = state.waypointIndex

            local maximumIndex = math.min(
                #state.waypoints,
                currentIndex + CONFIG.MaxWaypointSkip
            )

            local bestIndex = nil

            local bestPosition = nil

            local blockedTrace = nil

            for i = currentIndex, maximumIndex do

                local waypoint = state.waypoints[i]

                if not waypoint or
                    not isvector(waypoint.pos) then

                    continue
                end

                -- Don't shortcut large vertical transitions.
                if math.abs(
                    waypoint.pos.z - position.z
                ) > 96 then

                    continue
                end

                local clear, trace = TraceHullTo(
                    bot,
                    waypoint.pos
                )

                if clear then

                    bestIndex = i

                    bestPosition = waypoint.pos

                else

                    blockedTrace = trace
                end
            end

            --------------------------------------------------
            -- ORIGINAL ROUTE IS REACHABLE
            --------------------------------------------------

            if bestIndex then

                if bestIndex > currentIndex then

                    DebugLog(
                        bot:Nick() ..
                        " smoothed route: skipped " ..
                        (bestIndex - currentIndex) ..
                        " intermediate waypoint(s)."
                    )

                    state.waypointIndex = bestIndex
                end

                --------------------------------------------------
                -- CANCEL ACTIVE DETOUR
                --------------------------------------------------

                if isvector(state.detourTarget) then

                    DebugLog(
                        bot:Nick() ..
                        " abandoned its detour: original waypoint is reachable again."
                    )
                end

                state.detourTarget = nil

                state.detourSince = nil

                state.detourEmergency = nil

                state.detourBlockedSince = nil

                state.nextDetourValidation = 0

                --------------------------------------------------
                -- RESTORE NORMAL ROUTE FOLLOWING
                --------------------------------------------------

                state.cachedSteeringTarget = bestPosition

                state.blockedSince = nil

                state.nextDetourAttempt = 0

                state.lastTrace = nil

                state.status = "exploring"

                return bestPosition
            end

            --------------------------------------------------
            -- PRIORITY 2: ORIGINAL ROUTE IS BLOCKED
            --------------------------------------------------

            state.blockedSince =
                state.blockedSince or now

            state.lastTrace = blockedTrace

            --------------------------------------------------
            -- ACTIVE DETOUR
            --------------------------------------------------

            -- Only preserve an active detour after confirming
            -- that the original waypoint is still obstructed.

            if state.detourTarget then

                local distance = position:Distance(
                    state.detourTarget
                )

                local timedOut =
                    now > (state.detourSince or now) +
                    CONFIG.DetourDuration

                --------------------------------------------------
                -- DETOUR COMPLETED
                --------------------------------------------------

                if distance <=
                    CONFIG.DetourArrivalDistance or timedOut then

                    if timedOut and
                        distance > CONFIG.DetourArrivalDistance then

                        DebugLog(
                            bot:Nick() ..
                            " detour expired before arrival."
                        )

                    else

                        DebugLog(
                            bot:Nick() ..
                            " completed its local detour."
                        )
                    end

                    state.detourTarget = nil

                    state.detourSince = nil

                    state.detourEmergency = nil

                    state.detourBlockedSince = nil

                    state.nextDetourValidation = 0

                    state.cachedSteeringTarget = nil

                    state.nextDetourAttempt =
                        now + CONFIG.DetourRetryCooldown

                    state.status = "waiting for detour retry"

                    return nil

                else

                    --------------------------------------------------
                    -- VALIDATE ACTIVE DETOUR PERIODICALLY
                    --------------------------------------------------

                    if now < (state.nextDetourValidation or 0) then

                        state.cachedSteeringTarget =
                            state.detourTarget

                        return state.detourTarget
                    end

                    state.nextDetourValidation =
                        now + CONFIG.SteeringCheckInterval

                    local clear = TraceHullTo(
                        bot,
                        state.detourTarget
                    )

                    if clear then

                        state.detourBlockedSince = nil

                        state.cachedSteeringTarget =
                            state.detourTarget

                        state.status = state.detourEmergency and
                            "emergency obstacle recovery" or
                            "local obstacle detour"

                        return state.detourTarget
                    end

                    --------------------------------------------------
                    -- TEMPORARY TRACE FAILURE
                    --------------------------------------------------

                    state.detourBlockedSince =
                        state.detourBlockedSince or now

                    local invalidFor =
                        now - state.detourBlockedSince

                    if invalidFor <
                        CONFIG.DetourInvalidGracePeriod then

                        state.cachedSteeringTarget =
                            state.detourTarget

                        return state.detourTarget
                    end

                    --------------------------------------------------
                    -- DETOUR REALLY IS BLOCKED
                    --------------------------------------------------

                    DebugLog(
                        bot:Nick() ..
                        " abandoned a blocked detour target."
                    )

                    state.detourTarget = nil

                    state.detourSince = nil

                    state.detourEmergency = nil

                    state.detourBlockedSince = nil

                    state.nextDetourAttempt =
                        now + CONFIG.DetourRetryCooldown

                    state.cachedSteeringTarget = nil

                    state.status = "waiting for detour retry"

                    return nil
                end
            end

            --------------------------------------------------
            -- OBSTACLE DETECTED
            --------------------------------------------------

            state.status = "obstacle detected"

            state.cachedSteeringTarget = nil

            --------------------------------------------------
            -- CONFIRM OBSTACLE
            --------------------------------------------------

            local blockedFor =
                now - state.blockedSince

            if blockedFor <
                CONFIG.ObstacleConfirmationTime then

                return nil
            end

            --------------------------------------------------
            -- DETOUR RETRY COOLDOWN
            --------------------------------------------------

            if now < (state.nextDetourAttempt or 0) then

                state.status = "waiting for detour retry"

            else

                --------------------------------------------------
                -- LOCAL DETOUR SEARCH
                --------------------------------------------------

                local originalWaypoint =
                    state.waypoints[currentIndex]

                if originalWaypoint then

                    local detour, emergency =
                        FindLocalDetour(
                            bot,
                            state,
                            originalWaypoint.pos
                        )

                    state.nextDetourAttempt =
                        now + CONFIG.DetourRetryCooldown

                    if detour then

                        state.detourTarget = detour

                        state.detourSince = now

                        state.detourEmergency = emergency

                        state.detourBlockedSince = nil

                        state.nextDetourValidation =
                            now + CONFIG.SteeringCheckInterval

                        state.cachedSteeringTarget = detour

                        -- Begin a fresh obstruction interval for
                        -- this detour rather than inheriting the
                        -- entire time spent blocked before it.

                        state.blockedSince = now

                        if emergency then

                            state.status =
                                "emergency obstacle recovery"

                            Log(
                                bot:Nick() ..
                                " selected an emergency rear-facing detour."
                            )

                        else

                            state.status =
                                "local obstacle detour"

                            DebugLog(
                                bot:Nick() ..
                                " selected a forward-facing local detour."
                            )
                        end

                        return detour
                    end
                end
            end

            --------------------------------------------------
            -- NO CLEAR DETOUR FOUND
            --------------------------------------------------

            state.cachedSteeringTarget = nil

            --------------------------------------------------
            -- BLOCKED LONG ENOUGH: REPLAN
            --------------------------------------------------

            if now - state.blockedSince >=
                CONFIG.ObstacleRepathDelay then

                ResetRoute(
                    bot,
                    state,
                    "Route obstructed. Recalculating."
                )

                state.nextDestinationAttempt =
                    now + CONFIG.BlockedRouteRetryCooldown

                return nil
            end

            return nil
        end

        --------------------------------------------------
        -- WAYPOINT PROGRESSION
        --------------------------------------------------

        local function UpdateWaypointProgress(bot, state)

            if not state.hasRoute or
                not istable(state.waypoints) then

                return false
            end

            local currentArea = GetCurrentNavArea(bot)

            local currentAreaID =
                IsValidArea(currentArea) and
                GetAreaID(currentArea) or nil

            local position = bot:GetPos()

            while state.waypointIndex <= #state.waypoints do

                local waypoint =
                    state.waypoints[state.waypointIndex]

                local distanceSqr =
                    position:DistToSqr(waypoint.pos)

                local reached = false

                if waypoint.kind == "portal_exit" then

                    if currentAreaID == waypoint.nextAreaID then

                        reached = true

                    elseif distanceSqr <=
                        CONFIG.WaypointTolerance ^ 2 then

                        reached = true
                    end

                elseif waypoint.kind == "portal_enter" then

                    if currentAreaID == waypoint.areaID then

                        reached = true

                    elseif distanceSqr <=
                        CONFIG.WaypointTolerance ^ 2 then

                        reached = true
                    end

                elseif waypoint.kind == "area_center" then

                    if distanceSqr <=
                        CONFIG.CenterTolerance ^ 2 then

                        reached = true
                    end

                elseif waypoint.kind == "destination" then

                    if distanceSqr <=
                        CONFIG.GoalTolerance ^ 2 then

                        reached = true
                    end
                end

                if not reached then
                    break
                end

                state.routeCursor =
                    (state.routeCursor or 0) +
                    position:Distance(waypoint.pos)

                local previousIndex =
                    state.waypointIndex

                state.waypointIndex =
                    state.waypointIndex + 1

                state.lastProgressTime = CurTime()

                state.detourTarget = nil

                state.detourSince = nil

                state.detourEmergency = nil

                state.detourBlockedSince = nil

                state.cachedSteeringTarget = nil

                state.nextSteeringCheck = 0

                state.progressSampleWaypoint =
                    state.waypointIndex

                DebugLog(
                    bot:Nick() ..
                    " reached waypoint " ..
                    previousIndex ..
                    "/" ..
                    #state.waypoints
                )
            end

            --------------------------------------------------
            -- ROUTE COMPLETED
            --------------------------------------------------

            if state.waypointIndex > #state.waypoints then

                Log(
                    bot:Nick() ..
                    " completed its route."
                )

                ResetRoute(
                    bot,
                    state,
                    "Destination reached."
                )

                return true
            end

            return false
        end

        --------------------------------------------------
        -- MOVEMENT TARGET
        --------------------------------------------------

        local function GetMovementTarget(state)

            if not state.hasRoute or
                not istable(state.waypoints) then

                return nil
            end

            local waypoint =
                state.waypoints[state.waypointIndex]

            return waypoint and waypoint.pos or nil
        end

        --------------------------------------------------
        -- PROGRESS MONITORING
        --------------------------------------------------

        local function CheckProgress(bot, state)

            local now = CurTime()

            -- Obstruction handling has its own timers and retry
            -- logic. Do not let generic stuck detection reset
            -- the route before emergency recovery can be attempted.

            if state.status == "obstacle detected" or
                state.status == "waiting for detour retry" or
                state.status == "blocked" then

                return false
            end

            if now < (state.nextProgressSample or 0) then
                return false
            end

            state.nextProgressSample =
                now + CONFIG.ProgressSampleInterval

            local target =
                state.detourTarget or
                GetMovementTarget(state)

            if not isvector(target) then
                return false
            end

            local distance =
                bot:GetPos():Distance(target)

            local waypointChanged =
                state.progressSampleWaypoint ~= state.waypointIndex

            local distanceImproved = false

            if isnumber(state.progressSampleDistance) then

                distanceImproved =
                    distance <=
                    state.progressSampleDistance -
                    CONFIG.MinimumProgressDistance
            end

            if waypointChanged or distanceImproved then

                state.lastProgressTime = now

                DebugLog(
                    bot:Nick() ..
                    " made navigation progress."
                )
            end

            state.progressSampleDistance = distance

            state.progressSampleWaypoint =
                state.waypointIndex

            state.progressSamplePosition =
                bot:GetPos()

            --------------------------------------------------
            -- STUCK DETECTION
            --------------------------------------------------

            if now - state.lastProgressTime >=
                CONFIG.StuckTimeout then

                ResetRoute(
                    bot,
                    state,
                    "No progress towards current waypoint."
                )

                return true
            end

            return false
        end

        --------------------------------------------------
        -- DEBUG DRAWING
        --------------------------------------------------

        local function DrawRouteDebug(bot, state)

            if not CONFIG.Debug then
                return
            end

            if not state.hasRoute or
                not istable(state.waypoints) then

                return
            end

            local previous = bot:GetPos()

            for i = state.waypointIndex, #state.waypoints do

                local waypoint = state.waypoints[i]

                local color = Color(0, 180, 255)

                if waypoint.kind == "destination" then

                    color = Color(0, 255, 0)

                elseif waypoint.kind == "portal_enter" then

                    color = Color(255, 180, 0)

                elseif waypoint.kind == "portal_exit" then

                    color = Color(255, 80, 80)
                end

                debugoverlay.Line(
                    previous,
                    waypoint.pos,
                    0.25,
                    color,
                    true
                )

                debugoverlay.Sphere(
                    waypoint.pos,
                    8,
                    0.25,
                    color,
                    true
                )

                previous = waypoint.pos
            end

            if state.destination then

                debugoverlay.Cross(
                    state.destination,
                    14,
                    0.25,
                    Color(0, 255, 0),
                    true
                )
            end

            if isvector(state.detourTarget) then

                local detourColor =
                    state.detourEmergency and
                    Color(255, 100, 0) or
                    Color(255, 255, 0)

                debugoverlay.Cross(
                    state.detourTarget,
                    16,
                    0.25,
                    detourColor,
                    true
                )

                debugoverlay.Line(
                    bot:GetPos(),
                    state.detourTarget,
                    0.25,
                    detourColor,
                    true
                )
            end

            if state.lastTrace and
                isvector(state.lastTrace.HitPos) then

                debugoverlay.Cross(
                    state.lastTrace.HitPos,
                    12,
                    0.25,
                    Color(255, 0, 0),
                    true
                )
            end
        end

        --------------------------------------------------
        -- INITIALIZE BOT NAVIGATION STATE
        --------------------------------------------------

        local function InitializeBotState(bot, state)

            state.hasRoute = false

            state.routeAreas = nil

            state.waypoints = nil

            state.waypointIndex = 1

            state.destination = nil

            state.requestedDestination = nil

            state.routeLength = 0

            state.routeCursor = 0

            state.recentDestinations =
                state.recentDestinations or {}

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

            state.obstacleCount = 0

            state.lastTrace = nil

            state.lastProgressTime = CurTime()

            state.progressSamplePosition = bot:GetPos()

            state.progressSampleDistance = nil

            state.progressSampleWaypoint = nil

            state.nextProgressSample =
                CurTime() + CONFIG.ProgressSampleInterval

            state.lastSearchStats = nil
        end

        --------------------------------------------------
        -- THINK BOT
        --------------------------------------------------

        local function ThinkBot(bot, state)

            if not IsValid(bot) or not bot:Alive() then
                return
            end

            if framework.IsFaked(bot) then
                return
            end

            if not framework.IsRoundActive() then

                if state.hasRoute then

                    ClearRouteState(state)
                end

                state.status = "waiting for active round"

                return
            end

            --------------------------------------------------
            -- NAVMESH CHECK
            --------------------------------------------------

            if not navmesh.IsLoaded() then

                state.status = "no navmesh"

                return
            end

            --------------------------------------------------
            -- WAYPOINT PROGRESSION
            --------------------------------------------------

            if state.hasRoute then

                if UpdateWaypointProgress(bot, state) then
                    return
                end
            end

            --------------------------------------------------
            -- COLLISION-AWARE TARGET
            --------------------------------------------------

            if state.hasRoute then

                GetSteeringTarget(bot, state)
            end

            --------------------------------------------------
            -- STUCK DETECTION
            --------------------------------------------------

            if state.hasRoute then

                if CheckProgress(bot, state) then
                    return
                end
            end

            --------------------------------------------------
            -- DESTINATION SEARCH
            --------------------------------------------------

            if not state.hasRoute and
                CurTime() >= state.nextDestinationAttempt then

                local retryInterval =
                    tonumber(CONFIG.DestinationRetryInterval) or 3

                state.nextDestinationAttempt =
                    CurTime() + retryInterval

                FindDestination(
                    bot,
                    state
                )
            end

            --------------------------------------------------
            -- DEBUG VISUALIZATION
            --------------------------------------------------

            DrawRouteDebug(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- PUBLIC API
        --------------------------------------------------

        API.GetCurrentNavArea = GetCurrentNavArea

        API.GetAreaID = GetAreaID

        API.ComputeAreaRoute = ComputeAreaRoute

        API.BuildReachableAreas = BuildReachableAreas

        API.BuildWaypoints = BuildWaypoints

        API.FindDestination = FindDestination

        API.GetMovementTarget = GetMovementTarget

        API.GetSteeringTarget = GetSteeringTarget

        API.UpdateWaypointProgress = UpdateWaypointProgress

        API.ResetRoute = ResetRoute

        API.ClearRouteState = ClearRouteState

        API.ThinkBot = ThinkBot

        --------------------------------------------------
        -- MODULE EVENT: BOT CREATED
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)

            if not IsValid(bot) then
                return
            end

            InitializeBotState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- MODULE EVENT: BOT SPAWNED
        --------------------------------------------------

        self.OnBotSpawn = function(module, bot, state)

            if not IsValid(bot) then
                return
            end

            ClearRouteState(state)

            state.status = "waiting for active round"

            state.lastProgressTime = CurTime()

            state.nextDestinationAttempt =
                CurTime() + 2

            state.moveYaw = bot:EyeAngles().y

            state.recentDestinations = {}
        end

        --------------------------------------------------
        -- MODULE EVENT: BOT DIED
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            ClearRouteState(state)

            state.status = "dead"

            state.lastProgressTime = CurTime()
        end

        --------------------------------------------------
        -- MODULE EVENT: RAGDOLL START
        --------------------------------------------------

        self.OnBotRagdollStart = function(module, bot, state)

            ClearRouteState(state)

            state.status = "ragdolled"
        end

        --------------------------------------------------
        -- MODULE EVENT: RAGDOLL RECOVERED
        --------------------------------------------------

        self.OnBotRecovered = function(module, bot, state)

            ClearRouteState(state)

            state.status = "searching"

            state.lastProgressTime = CurTime()

            state.nextDestinationAttempt =
                CurTime() + 1

            state.moveYaw = bot:EyeAngles().y
        end

        --------------------------------------------------
        -- MODULE EVENT: ROUND INACTIVE
        --------------------------------------------------

        self.OnBotRoundInactive = function(module, bot, state)

            if state.hasRoute then
                ClearRouteState(state)
            end

            state.status = "waiting for active round"
        end

        --------------------------------------------------
        -- MODULE EVENT: BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            ThinkBot(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- MOVEMENT CONTROLLER
        --------------------------------------------------

        hook.Add(
            "StartCommand",
            "ZCAI.Locomotion.StartCommand",
            function(bot, cmd)

                local state = framework.Bots[bot]

                if not state then
                    return
                end

                --------------------------------------------------
                -- CLEAR INPUT
                --------------------------------------------------

                cmd:ClearMovement()

                cmd:ClearButtons()

                if not IsValid(bot) or not bot:Alive() then
                    return
                end

                if framework.IsFaked(bot) or
                    not framework.IsRoundActive() then

                    return
                end

                if not state.hasRoute then
                    return
                end

                --------------------------------------------------
                -- COLLISION-AWARE TARGET
                --------------------------------------------------

                local target = GetSteeringTarget(
                    bot,
                    state
                )

                if not isvector(target) then
                    return
                end

                --------------------------------------------------
                -- DIRECTION
                --------------------------------------------------

                local direction = target - bot:GetPos()

                direction.z = 0

                if direction:LengthSqr() < 4 then
                    return
                end

                direction:Normalize()

                --------------------------------------------------
                -- DESIRED ANGLE
                --------------------------------------------------

                local targetYaw =
                    direction:Angle().y +
                    CONFIG.MovementYawOffset

                --------------------------------------------------
                -- CURRENT ANGLE
                --------------------------------------------------

                if not isnumber(state.moveYaw) then

                    state.moveYaw = bot:EyeAngles().y
                end

                local difference = math.AngleDifference(
                    targetYaw,
                    state.moveYaw
                )

                --------------------------------------------------
                -- TURNING
                --------------------------------------------------

                local tickInterval = engine.TickInterval()

                if not isnumber(tickInterval) or
                    tickInterval <= 0 then

                    tickInterval = 0.015
                end

                local maximumTurn =
                    CONFIG.TurnRate * tickInterval

                local turn = math.Clamp(
                    difference,
                    -maximumTurn,
                    maximumTurn
                )

                state.moveYaw = math.NormalizeAngle(
                    state.moveYaw + turn
                )

                local movementAngle = Angle(
                    0,
                    state.moveYaw,
                    0
                )

                --------------------------------------------------
                -- SYNCHRONIZE EYE AND COMMAND ANGLES
                --------------------------------------------------

                cmd:SetViewAngles(movementAngle)

                bot:SetEyeAngles(movementAngle)

                --------------------------------------------------
                -- TURNING SPEED
                --------------------------------------------------

                local absoluteDifference =
                    math.abs(difference)

                local stopAngle =
                    tonumber(CONFIG.StopTurningAngle) or 165

                stopAngle = math.Clamp(
                    stopAngle,
                    90,
                    180
                )

                local minimumMultiplier =
                    tonumber(CONFIG.MinimumTurningSpeedMultiplier) or 0.35

                minimumMultiplier = math.Clamp(
                    minimumMultiplier,
                    0,
                    1
                )

                local speedMultiplier = 0

                if absoluteDifference < stopAngle then

                    -- Keep forward movement while turning.
                    -- The minimum multiplier prevents normal
                    -- turns from completely stopping movement.

                    speedMultiplier = math.max(
                        minimumMultiplier,
                        math.max(
                            0,
                            math.cos(
                                math.rad(absoluteDifference)
                            )
                        )
                    )
                end

                --------------------------------------------------
                -- MOVEMENT SPEED
                --------------------------------------------------

                local speed = CONFIG.MovementSpeed

                if not isnumber(speed) then

                    speed = bot:GetWalkSpeed()
                end

                if not isnumber(speed) or speed <= 0 then

                    speed = 180
                end

                speed = math.min(
                    speed,
                    CONFIG.MaxMovementSpeed
                )

                --------------------------------------------------
                -- FORWARD INPUT ONLY
                --------------------------------------------------

                cmd:SetForwardMove(
                    speed * speedMultiplier
                )
            end
        )

        --------------------------------------------------
        -- COMMAND: REPATH
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_repath",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log(
                    "Manual route recalculation requested."
                )

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    if not bot:Alive() then

                        Log(bot:Nick() .. " is dead.")

                        continue
                    end

                    if framework.IsFaked(bot) then

                        Log(bot:Nick() .. " is ragdolled.")

                        continue
                    end

                    if not framework.IsRoundActive() then

                        Log("Round isn't active.")

                        continue
                    end

                    ClearRouteState(state)

                    state.status = "searching"

                    Log(
                        "Generating route for " ..
                        bot:Nick() ..
                        "..."
                    )

                    local success = FindDestination(
                        bot,
                        state
                    )

                    if success then

                        Log("New navmesh route generated.")

                    else

                        Log("Route generation failed.")
                    end
                end
            end
        )

        --------------------------------------------------
        -- COMMAND: DEBUG
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_debug",
            function(ply, cmd, args)

                if not framework.IsAuthorized(ply) then
                    return
                end

                CONFIG.Debug =
                    tonumber(args[1] or "0") == 1

                Log(
                    "Debug mode: " ..
                    tostring(CONFIG.Debug)
                )
            end
        )

        --------------------------------------------------
        -- COMMAND: SPEED
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_speed",
            function(ply, cmd, args)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local speed = tonumber(args[1] or "")

                if not speed then

                    Log(
                        "Movement speed: " ..
                        tostring(
                            CONFIG.MovementSpeed or
                            "Player walk speed"
                        )
                    )

                    return
                end

                if speed <= 0 then

                    CONFIG.MovementSpeed = nil

                    Log("Restored player walking speed.")

                else

                    CONFIG.MovementSpeed = math.Clamp(
                        speed,
                        1,
                        1000
                    )

                    Log(
                        "Movement speed set to " ..
                        CONFIG.MovementSpeed
                    )
                end
            end
        )

        --------------------------------------------------
        -- PUBLIC STATUS REPORT
        --------------------------------------------------

        function API.PrintStatus(bot, state, output)

            output = output or framework.Log

            if not IsValid(bot) or not istable(state) then
                return
            end

            output(
                "Route valid: " ..
                tostring(state.hasRoute)
            )

            output(
                "Destination: " ..
                tostring(state.destination)
            )

            output(
                "Requested destination: " ..
                tostring(state.requestedDestination)
            )

            output(
                "Movement yaw: " ..
                tostring(state.moveYaw)
            )

            output(
                "Yaw offset: " ..
                tostring(CONFIG.MovementYawOffset)
            )

            output(
                "Turning stop angle: " ..
                tostring(CONFIG.StopTurningAngle)
            )

            output(
                "Minimum turning speed: " ..
                tostring(CONFIG.MinimumTurningSpeedMultiplier)
            )

            if state.hasRoute then

                output(
                    "Route areas: " ..
                    tostring(
                        state.routeAreas and
                        #state.routeAreas or
                        0
                    )
                )

                output(
                    "Waypoints: " ..
                    tostring(state.waypointIndex) ..
                    "/" ..
                    tostring(
                        state.waypoints and
                        #state.waypoints or
                        0
                    )
                )

                output(
                    "Route length: " ..
                    math.floor(state.routeLength or 0)
                )

                output(
                    "Route cursor: " ..
                    math.floor(state.routeCursor or 0)
                )

                local target = GetSteeringTarget(
                    bot,
                    state
                )

                if isvector(target) then

                    output(
                        "Steering target distance: " ..
                        math.floor(
                            bot:GetPos():Distance(target)
                        )
                    )
                end
            end

            output(
                "Obstacle detour active: " ..
                tostring(isvector(state.detourTarget))
            )

            output(
                "Emergency detour: " ..
                tostring(state.detourEmergency == true)
            )

            output(
                "Blocked since: " ..
                tostring(state.blockedSince)
            )

            output(
                "Next detour attempt: " ..
                tostring(state.nextDetourAttempt)
            )

            if state.lastTrace then

                output(
                    "Last collision: " ..
                    tostring(state.lastTrace.HitWorld) ..
                    " / " ..
                    tostring(state.lastTrace.Entity)
                )
            end

            output(
                "Obstacle encounters: " ..
                tostring(state.obstacleCount)
            )

            local currentArea = GetCurrentNavArea(bot)

            output(
                "Current nav area: " ..
                tostring(GetAreaID(currentArea))
            )

            if state.lastSearchStats then

                local stats = state.lastSearchStats

                output(
                    "Last search: " ..
                    "reachableAreas=" .. (stats.reachableAreas or 0) ..
                    ", sampled=" .. (stats.sampled or 0) ..
                    ", invalid=" .. (stats.invalid or 0) ..
                    ", tooClose=" .. (stats.tooClose or 0) ..
                    ", recent=" .. (stats.recent or 0) ..
                    ", routeFailures=" .. (stats.routeFailures or 0) ..
                    ", expansions=" .. (stats.expansions or 0)
                )
            end
        end

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[LOCOMOTION] Navigation module initialized."
        )

        framework.Log(
            "[LOCOMOTION] A* navigation enabled."
        )

        framework.Log(
            "[LOCOMOTION] Waypoint-priority steering enabled."
        )

        framework.Log(
            "[LOCOMOTION] Forward-constrained detours enabled."
        )

        framework.Log(
            "[LOCOMOTION] Emergency recovery enabled."
        )

        return true
    end
})