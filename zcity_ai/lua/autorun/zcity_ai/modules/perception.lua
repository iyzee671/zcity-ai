--[[
    ZCAI - Perception
    Version: 1.0.0

    Responsibilities:
      - Scan nearby entities
      - Classify players, NPCs, weapons and other entities
      - Perform line-of-sight checks
      - Maintain visible entity lists
      - Remember previously observed entities
      - Expire old observations
      - Expose per-bot perception information
      - Query relationships through the framework interface

    This module is gamemode-agnostic.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("perception", {

    Priority = 40,

    Dependencies = {
        "bot_management",
        "locomotion"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.Perception = {}

        local API = framework.Perception

        --------------------------------------------------
        -- CREATE PERCEPTION STATE
        --------------------------------------------------

        function API.CreateState()

            return {

                NearbyPlayers = {},

                NearbyNPCs = {},

                NearbyEntities = {},

                VisibleEntities = {},

                RememberedEntities = {},

                LastScan = 0,

                LastUpdate = 0,

                ScanCount = 0
            }
        end

        --------------------------------------------------
        -- ENSURE PERCEPTION STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.perception) then

                state.perception =
                    API.CreateState()
            end

            return state.perception
        end

        --------------------------------------------------
        -- ENTITY CENTER
        --------------------------------------------------

        local function GetEntityCenter(entity)

            if not IsValid(entity) then
                return nil
            end

            local success, position = pcall(function()

                return entity:WorldSpaceCenter()
            end)

            if success and isvector(position) then
                return position
            end

            return entity:GetPos()
        end

        --------------------------------------------------
        -- ENTITY CLASS
        --------------------------------------------------

        local function GetEntityClass(entity)

            if not IsValid(entity) then
                return "unknown"
            end

            local success, class = pcall(function()

                return entity:GetClass()
            end)

            if success and isstring(class) then
                return class
            end

            return "unknown"
        end

        --------------------------------------------------
        -- ENTITY CLASSIFICATION
        --------------------------------------------------

        local function ClassifyEntity(entity)

            if not IsValid(entity) then
                return "unknown"
            end

            if entity:IsPlayer() then
                return "player"
            end

            if entity:IsNPC() then
                return "npc"
            end

            if isfunction(entity.IsWeapon) then

                local success, result = pcall(function()
                    return entity:IsWeapon()
                end)

                if success and result then
                    return "weapon"
                end
            end

            if entity:IsVehicle() then
                return "vehicle"
            end

            if entity:GetClass() == "prop_physics" then
                return "prop"
            end

            return "entity"
        end

        --------------------------------------------------
        -- LINE OF SIGHT
        --------------------------------------------------

        local function IsVisible(bot, target)

            if not CONFIG.PerceptionLineOfSight then
                return true, nil
            end

            if not IsValid(bot) or
                not IsValid(target) then

                return false, nil
            end

            local startPosition =
                bot:EyePos()

            local targetPosition =
                GetEntityCenter(target)

            if not isvector(targetPosition) then
                return false, nil
            end

            local trace = util.TraceLine({

                start = startPosition,

                endpos = targetPosition,

                filter = bot,

                mask = MASK_VISIBLE or MASK_SOLID
            })

            local visible =
                not trace.Hit or
                trace.Entity == target

            return visible, trace
        end

        --------------------------------------------------
        -- GET GENERIC RELATIONSHIP
        --------------------------------------------------

        local function GetRelationship(bot, target)

            if not IsValid(bot) or
                not IsValid(target) then

                return "unknown"
            end

            if not isfunction(framework.GetRelationship) then
                return "unknown"
            end

            local success, relationship = pcall(
                framework.GetRelationship,
                bot,
                target
            )

            if success and isstring(relationship) then
                return relationship
            end

            return "unknown"
        end

        --------------------------------------------------
        -- OBSERVATION RECORD
        --------------------------------------------------

        local function CreateObservation(
            bot,
            entity,
            position,
            distance,
            entityType,
            visible,
            now
        )
            local record = {

                Entity = entity,

                Class = GetEntityClass(entity),

                Type = entityType,

                Position = position,

                Distance = distance,

                Visible = visible,

                LastSeen = visible and now or nil,

                ObservedAt = now,

                Relationship = nil,

                IsPlayer = entityType == "player",

                IsNPC = entityType == "npc",

                IsWeapon = entityType == "weapon"
            }

            --------------------------------------------------
            -- GENERIC PLAYER RELATIONSHIP
            --------------------------------------------------

            if entityType == "player" then

                record.Relationship =
                    GetRelationship(
                        bot,
                        entity
                    )
            end

            return record
        end

        --------------------------------------------------
        -- UPDATE REMEMBERED ENTITY
        --------------------------------------------------

        local function UpdateMemory(
            perception,
            entity,
            record,
            now
        )
            local previous =
                perception.RememberedEntities[entity]

            if previous then

                previous.Position =
                    record.Position

                previous.Distance =
                    record.Distance

                previous.Class =
                    record.Class

                previous.Type =
                    record.Type

                previous.LastSeen =
                    now

                previous.Relationship =
                    record.Relationship

                previous.IsPlayer =
                    record.IsPlayer

                previous.IsNPC =
                    record.IsNPC

                previous.IsWeapon =
                    record.IsWeapon

            else

                local memory =
                    table.Copy(record)

                memory.LastSeen = now

                memory.FirstSeen = now

                perception.RememberedEntities[entity] =
                    memory
            end
        end

        --------------------------------------------------
        -- PRUNE MEMORY
        --------------------------------------------------

        local function PruneMemory(perception, now)

            local memoryDuration =
                tonumber(CONFIG.PerceptionMemoryDuration) or 15

            for entity, memory in pairs(
                perception.RememberedEntities
            ) do

                if not IsValid(entity) then

                    perception.RememberedEntities[entity] = nil

                    continue
                end

                local lastSeen =
                    memory.LastSeen or 0

                if now - lastSeen > memoryDuration then

                    perception.RememberedEntities[entity] = nil
                end
            end
        end

        --------------------------------------------------
        -- CLEAR SCAN RESULTS
        --------------------------------------------------

        local function ClearScanResults(perception)

            perception.NearbyPlayers = {}

            perception.NearbyNPCs = {}

            perception.NearbyEntities = {}

            perception.VisibleEntities = {}
        end

        --------------------------------------------------
        -- PERFORM PERCEPTION SCAN
        --------------------------------------------------

        function API.Scan(bot, state)

            if not IsValid(bot) or
                not istable(state) or
                not bot:Alive() then

                return false
            end

            if framework.IsFaked(bot) then
                return false
            end

            local perception =
                API.EnsureState(
                    bot,
                    state
                )

            if not perception then
                return false
            end

            local now = CurTime()

            local radius =
                tonumber(CONFIG.PerceptionRadius) or 1600

            radius = math.max(radius, 0)

            local origin =
                bot:GetPos()

            local entities =
                ents.FindInSphere(
                    origin,
                    radius
                )

            ClearScanResults(perception)

            --------------------------------------------------
            -- PROCESS ENTITIES
            --------------------------------------------------

            for _, entity in ipairs(entities) do

                if not IsValid(entity) or
                    entity == bot then

                    continue
                end

                --------------------------------------------------
                -- CLASSIFICATION
                --------------------------------------------------

                local entityType =
                    ClassifyEntity(entity)

                if entityType == "unknown" then
                    continue
                end

                --------------------------------------------------
                -- POSITION
                --------------------------------------------------

                local position =
                    GetEntityCenter(entity)

                if not isvector(position) then
                    continue
                end

                local distance =
                    origin:Distance(position)

                --------------------------------------------------
                -- VISIBILITY
                --------------------------------------------------

                local visible, trace =
                    IsVisible(
                        bot,
                        entity
                    )

                --------------------------------------------------
                -- OBSERVATION
                --------------------------------------------------

                local record =
                    CreateObservation(
                        bot,
                        entity,
                        position,
                        distance,
                        entityType,
                        visible,
                        now
                    )

                record.Trace = trace

                --------------------------------------------------
                -- NEARBY COLLECTIONS
                --------------------------------------------------

                if entityType == "player" then

                    perception.NearbyPlayers[
                        #perception.NearbyPlayers + 1
                    ] = record

                elseif entityType == "npc" then

                    perception.NearbyNPCs[
                        #perception.NearbyNPCs + 1
                    ] = record
                end

                perception.NearbyEntities[
                    #perception.NearbyEntities + 1
                ] = record

                --------------------------------------------------
                -- VISIBLE ENTITIES
                --------------------------------------------------

                if visible then

                    perception.VisibleEntities[
                        #perception.VisibleEntities + 1
                    ] = record

                    UpdateMemory(
                        perception,
                        entity,
                        record,
                        now
                    )
                end
            end

            --------------------------------------------------
            -- SORT BY DISTANCE
            --------------------------------------------------

            local function SortByDistance(a, b)

                return a.Distance < b.Distance
            end

            table.sort(
                perception.NearbyPlayers,
                SortByDistance
            )

            table.sort(
                perception.NearbyNPCs,
                SortByDistance
            )

            table.sort(
                perception.NearbyEntities,
                SortByDistance
            )

            table.sort(
                perception.VisibleEntities,
                SortByDistance
            )

            --------------------------------------------------
            -- MEMORY CLEANUP
            --------------------------------------------------

            PruneMemory(
                perception,
                now
            )

            --------------------------------------------------
            -- UPDATE STATISTICS
            --------------------------------------------------

            perception.LastScan = now

            perception.LastUpdate = now

            perception.ScanCount =
                (perception.ScanCount or 0) + 1

            return true
        end

        --------------------------------------------------
        -- GET PERCEPTION STATE
        --------------------------------------------------

        function API.GetState(bot)

            if not IsValid(bot) then
                return nil
            end

            local state =
                framework.GetBotState(bot)

            if not state then
                return nil
            end

            return API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- GET NEAREST VISIBLE PLAYER
        --------------------------------------------------

        function API.GetNearestVisiblePlayer(bot)

            local perception =
                API.GetState(bot)

            if not perception then
                return nil
            end

            for _, record in ipairs(
                perception.NearbyPlayers
            ) do

                if record.Visible and
                    IsValid(record.Entity) then

                    return record.Entity, record
                end
            end

            return nil
        end

        --------------------------------------------------
        -- GET NEAREST VISIBLE NPC
        --------------------------------------------------

        function API.GetNearestVisibleNPC(bot)

            local perception =
                API.GetState(bot)

            if not perception then
                return nil
            end

            for _, record in ipairs(
                perception.NearbyNPCs
            ) do

                if record.Visible and
                    IsValid(record.Entity) then

                    return record.Entity, record
                end
            end

            return nil
        end

        --------------------------------------------------
        -- GET REMEMBERED ENTITY
        --------------------------------------------------

        function API.GetRememberedEntity(bot, entity)

            if not IsValid(bot) or
                not IsValid(entity) then

                return nil
            end

            local perception =
                API.GetState(bot)

            if not perception then
                return nil
            end

            return perception.RememberedEntities[entity]
        end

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

            state.perception =
                API.CreateState()
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            state.perception =
                API.CreateState()
        end

        --------------------------------------------------
        -- RAGDOLL
        --------------------------------------------------

        self.OnBotRagdollStart = function(module, bot, state)

            if state.perception then

                ClearScanResults(
                    state.perception
                )
            end
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            if not CONFIG.PerceptionEnabled then
                return
            end

            local perception =
                API.EnsureState(
                    bot,
                    state
                )

            if not perception then
                return
            end

            local now = CurTime()

            local interval =
                tonumber(CONFIG.PerceptionInterval) or 0.5

            if now - (perception.LastScan or 0) < interval then
                return
            end

            API.Scan(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- STATUS REPORT
        --------------------------------------------------

        function API.PrintStatus(bot, state, output)

            output = output or framework.Log

            if not IsValid(bot) or
                not istable(state) or
                not istable(state.perception) then

                output("Perception: unavailable")

                return
            end

            local perception =
                state.perception

            output(
                "Nearby players: " ..
                #perception.NearbyPlayers
            )

            output(
                "Nearby NPCs: " ..
                #perception.NearbyNPCs
            )

            output(
                "Nearby entities: " ..
                #perception.NearbyEntities
            )

            output(
                "Visible entities: " ..
                #perception.VisibleEntities
            )

            output(
                "Remembered entities: " ..
                table.Count(perception.RememberedEntities)
            )

            output(
                "Scan count: " ..
                tostring(perception.ScanCount)
            )

            output(
                "Last perception scan: " ..
                tostring(perception.LastScan)
            )
        end

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[PERCEPTION] Generic entity scanner initialized."
        )

        framework.Log(
            "[PERCEPTION] Scan radius: " ..
            tostring(CONFIG.PerceptionRadius)
        )

        framework.Log(
            "[PERCEPTION] Line of sight: " ..
            tostring(CONFIG.PerceptionLineOfSight)
        )

        framework.Log(
            "[PERCEPTION] Relationship queries use the adapter interface."
        )

        return true
    end
})