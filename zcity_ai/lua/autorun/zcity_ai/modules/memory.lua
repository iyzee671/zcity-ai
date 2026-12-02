
--[[
    ZCAI - Generic Memory System
    Version: 1.0.0

    Responsibilities:
      - Maintain independent per-bot memory
      - Store observations of entities
      - Track first and last observation times
      - Store generic knowledge facts
      - Track fact confidence and source
      - Support optional fact expiration
      - Prune invalid and expired records
      - Enforce memory limits
      - Expose memory query APIs
      - Provide memory diagnostics

    This module is completely gamemode-independent.

    It does not interpret:
      - Roles
      - Teams
      - Allegiances
      - Suspicion
      - Objectives
      - Game-specific events

    Those belong to higher-level systems.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("memory", {

    Priority = 35,

    Dependencies = {
        "bot_management"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        --------------------------------------------------
        -- CONFIGURATION
        --------------------------------------------------

        if CONFIG.MemoryEnabled == nil then
            CONFIG.MemoryEnabled = true
        end

        if CONFIG.MemoryEntityDuration == nil then

            CONFIG.MemoryEntityDuration =
                tonumber(CONFIG.PerceptionMemoryDuration) or 15
        end

        if CONFIG.MemoryPruneInterval == nil then
            CONFIG.MemoryPruneInterval = 1
        end

        if CONFIG.MemoryMaxEntityRecords == nil then
            CONFIG.MemoryMaxEntityRecords = 256
        end

        --------------------------------------------------
        -- FRAMEWORK API
        --------------------------------------------------

        framework.Memory = {}

        local API = framework.Memory

        API.Version = "1.0.0"

        --------------------------------------------------
        -- STATISTICS
        --------------------------------------------------

        local function CreateStatistics()

            return {

                ObservationsRecorded = 0,

                FactsWritten = 0,

                EntityRecordsPruned = 0,

                FactRecordsPruned = 0,

                EntityRecordsForgotten = 0,

                FactRecordsForgotten = 0
            }
        end

        --------------------------------------------------
        -- CREATE MEMORY STATE
        --------------------------------------------------

        function API.CreateState()

            local now = CurTime()

            return {

                SchemaVersion = 1,

                CreatedAt = now,

                LastUpdated = now,

                NextPrune = now,

                --------------------------------------------------
                -- ENTITY OBSERVATIONS
                --------------------------------------------------

                Entities = {},

                --------------------------------------------------
                -- GENERIC FACTS
                --------------------------------------------------

                Facts = {},

                --------------------------------------------------
                -- STATISTICS
                --------------------------------------------------

                Statistics = CreateStatistics()
            }
        end

        --------------------------------------------------
        -- ENSURE MEMORY STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or
                not istable(state) then

                return nil
            end

            if not istable(state.memory) then

                state.memory =
                    API.CreateState()

                return state.memory
            end

            local memory = state.memory

            memory.SchemaVersion = 1

            memory.CreatedAt =
                memory.CreatedAt or CurTime()

            memory.LastUpdated =
                memory.LastUpdated or CurTime()

            memory.NextPrune =
                memory.NextPrune or CurTime()

            memory.Entities =
                memory.Entities or {}

            memory.Facts =
                memory.Facts or {}

            memory.Statistics =
                memory.Statistics or CreateStatistics()

            return memory
        end

        --------------------------------------------------
        -- GET MEMORY STATE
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
        -- SAFE VECTOR COPY
        --------------------------------------------------

        local function CopyVector(position)

            if not isvector(position) then
                return nil
            end

            return Vector(
                position.x,
                position.y,
                position.z
            )
        end

        --------------------------------------------------
        -- RECORD ENTITY OBSERVATION
        --------------------------------------------------

        function API.RecordObservation(
            bot,
            state,
            entity,
            observation
        )
            if CONFIG.MemoryEnabled == false then
                return nil
            end

            if not IsValid(bot) or
                not istable(state) or
                not IsValid(entity) or
                not istable(observation) then

                return nil
            end

            local memory =
                API.EnsureState(
                    bot,
                    state
                )

            if not memory then
                return nil
            end

            local now = CurTime()

            local previous =
                memory.Entities[entity]

            local record =
                previous or {}

            --------------------------------------------------
            -- ENTITY IDENTIFICATION
            --------------------------------------------------

            record.Entity = entity

            record.EntityIndex = entity:EntIndex()

            record.Class =
                observation.Class or "unknown"

            record.Type =
                observation.Type or "unknown"

            --------------------------------------------------
            -- POSITION
            --------------------------------------------------

            local position =
                CopyVector(observation.Position)

            if position then
                record.Position = position
            end

            record.Distance =
                tonumber(observation.Distance)

            --------------------------------------------------
            -- OBSERVATION METADATA
            --------------------------------------------------

            record.Visible =
                observation.Visible == true

            record.FirstSeen =
                previous and previous.FirstSeen or now

            record.LastSeen = now

            record.ObservedAt =
                previous and previous.ObservedAt or
                tonumber(observation.ObservedAt) or
                now

            record.LastObserved = now

            record.ObservationCount =
                (previous and previous.ObservationCount or 0) + 1

            --------------------------------------------------
            -- GENERIC RELATIONSHIP DATA
            --------------------------------------------------

            record.Relationship =
                observation.Relationship

            --------------------------------------------------
            -- ENTITY CLASSIFICATION
            --------------------------------------------------

            record.IsPlayer =
                observation.IsPlayer == true

            record.IsNPC =
                observation.IsNPC == true

            record.IsWeapon =
                observation.IsWeapon == true

            record.Source =
                observation.Source or
                "perception"

            memory.Entities[entity] = record

            memory.LastUpdated = now

            memory.Statistics.ObservationsRecorded =
                memory.Statistics.ObservationsRecorded + 1

            return record
        end

        --------------------------------------------------
        -- GET ENTITY MEMORY
        --------------------------------------------------

        function API.GetEntityMemory(bot, entity)

            if not IsValid(bot) or
                not IsValid(entity) then

                return nil
            end

            local memory =
                API.GetState(bot)

            if not memory then
                return nil
            end

            return memory.Entities[entity]
        end

        --------------------------------------------------
        -- GET ALL ENTITY MEMORIES
        --------------------------------------------------

        function API.GetEntityMemories(bot)

            local memory =
                API.GetState(bot)

            if not memory then
                return nil
            end

            return memory.Entities
        end

        --------------------------------------------------
        -- FORGET ENTITY
        --------------------------------------------------

        function API.ForgetEntity(
            bot,
            entity
        )
            if not IsValid(bot) or
                not IsValid(entity) then

                return false
            end

            local memory =
                API.GetState(bot)

            if not memory or
                not memory.Entities[entity] then

                return false
            end

            memory.Entities[entity] = nil

            memory.LastUpdated = CurTime()

            memory.Statistics.EntityRecordsForgotten =
                memory.Statistics.EntityRecordsForgotten + 1

            return true
        end

        --------------------------------------------------
        -- CLEAR ENTITY MEMORIES
        --------------------------------------------------

        function API.ClearEntityMemory(
            bot,
            state
        )
            local memory =
                API.EnsureState(
                    bot,
                    state
                )

            if not memory then
                return false
            end

            local removed = 0

            -- Clear in place so external references remain valid.

            for entity in pairs(memory.Entities) do

                memory.Entities[entity] = nil

                removed = removed + 1
            end

            memory.Statistics.EntityRecordsForgotten =
                memory.Statistics.EntityRecordsForgotten + removed

            memory.LastUpdated = CurTime()

            return true
        end

        --------------------------------------------------
        -- PRUNE ENTITY MEMORIES
        --------------------------------------------------

        function API.PruneEntityMemory(
            bot,
            state,
            now,
            maxAge
        )
            local memory =
                API.EnsureState(
                    bot,
                    state
                )

            if not memory then
                return 0
            end

            now = tonumber(now) or CurTime()

            local memoryDuration =
                tonumber(maxAge) or
                tonumber(CONFIG.MemoryEntityDuration) or
                15

            memoryDuration =
                math.max(memoryDuration, 0)

            local removed = 0

            local count = 0

            --------------------------------------------------
            -- REMOVE INVALID / EXPIRED ENTITIES
            --------------------------------------------------

            for entity, record in pairs(
                memory.Entities
            ) do

                local lastSeen =
                    tonumber(record.LastSeen) or 0

                local expired =
                    now - lastSeen > memoryDuration

                if not IsValid(entity) or expired then

                    memory.Entities[entity] = nil

                    removed = removed + 1

                else

                    count = count + 1
                end
            end

            --------------------------------------------------
            -- ENFORCE MEMORY LIMIT
            --------------------------------------------------

            local maximum =
                tonumber(CONFIG.MemoryMaxEntityRecords) or 256

            maximum = math.max(
                math.floor(maximum),
                1
            )

            while count > maximum do

                local oldestEntity = nil

                local oldestTime = math.huge

                for entity, record in pairs(
                    memory.Entities
                ) do

                    local lastSeen =
                        tonumber(record.LastSeen) or 0

                    if lastSeen < oldestTime then

                        oldestTime = lastSeen

                        oldestEntity = entity
                    end
                end

                if not oldestEntity then
                    break
                end

                memory.Entities[oldestEntity] = nil

                count = count - 1

                removed = removed + 1
            end

            memory.Statistics.EntityRecordsPruned =
                memory.Statistics.EntityRecordsPruned + removed

            if removed > 0 then
                memory.LastUpdated = now
            end

            return removed
        end

        --------------------------------------------------
        -- FACT CONFIDENCE
        --------------------------------------------------

        local function NormalizeConfidence(value)

            value = tonumber(value) or 1

            return math.Clamp(
                value,
                0,
                1
            )
        end

        --------------------------------------------------
        -- SET GENERIC FACT
        --------------------------------------------------

        function API.SetFact(
            bot,
            subject,
            key,
            value,
            metadata
        )
            if CONFIG.MemoryEnabled == false then
                return false
            end

            if not IsValid(bot) or
                subject == nil or
                key == nil or
                value == nil then

                return false
            end

            metadata =
                istable(metadata) and metadata or {}

            local memory =
                API.GetState(bot)

            if not memory then
                return false
            end

            local facts =
                memory.Facts[subject]

            if not facts then

                facts = {}

                memory.Facts[subject] = facts
            end

            local previous =
                facts[key]

            local now = CurTime()

            local expiresAt =
                tonumber(metadata.ExpiresAt)

            if not expiresAt then

                local ttl =
                    tonumber(metadata.TTL)

                if ttl and ttl > 0 then
                    expiresAt = now + ttl
                end
            end

            facts[key] = {

                Value = value,

                Confidence = NormalizeConfidence(
                    metadata.Confidence or
                    (previous and previous.Confidence) or
                    1
                ),

                Source =
                    metadata.Source or
                    "unknown",

                CreatedAt =
                    previous and previous.CreatedAt or now,

                UpdatedAt = now,

                ExpiresAt = expiresAt
            }

            memory.LastUpdated = now

            memory.Statistics.FactsWritten =
                memory.Statistics.FactsWritten + 1

            return true
        end

        --------------------------------------------------
        -- GET FACT RECORD
        --------------------------------------------------

        function API.GetFactRecord(
            bot,
            subject,
            key
        )
            if not IsValid(bot) or
                subject == nil or
                key == nil then

                return nil
            end

            local memory =
                API.GetState(bot)

            if not memory then
                return nil
            end

            local facts =
                memory.Facts[subject]

            if not facts then
                return nil
            end

            local record =
                facts[key]

            if not istable(record) then
                return nil
            end

            local expiresAt =
                tonumber(record.ExpiresAt)

            if expiresAt and CurTime() >= expiresAt then

                facts[key] = nil

                memory.Statistics.FactRecordsPruned =
                    memory.Statistics.FactRecordsPruned + 1

                if table.IsEmpty(facts) then
                    memory.Facts[subject] = nil
                end

                return nil
            end

            return record
        end

        --------------------------------------------------
        -- GET FACT VALUE
        --------------------------------------------------

        function API.GetFact(
            bot,
            subject,
            key
        )
            local record =
                API.GetFactRecord(
                    bot,
                    subject,
                    key
                )

            if not record then
                return nil
            end

            return record.Value, record
        end

        --------------------------------------------------
        -- GET FACT COLLECTION
        --------------------------------------------------

        function API.GetFacts(
            bot,
            subject
        )
            if not IsValid(bot) or subject == nil then
                return nil
            end

            local memory =
                API.GetState(bot)

            if not memory then
                return nil
            end

            return memory.Facts[subject]
        end

        --------------------------------------------------
        -- FORGET FACT
        --------------------------------------------------

        function API.ForgetFact(
            bot,
            subject,
            key
        )
            if not IsValid(bot) then
                return false
            end

            local memory =
                API.GetState(bot)

            if not memory then
                return false
            end

            local facts =
                memory.Facts[subject]

            if not facts then
                return false
            end

            local removed = 0

            if key ~= nil then

                if facts[key] then

                    facts[key] = nil

                    removed = 1
                end

                if table.IsEmpty(facts) then
                    memory.Facts[subject] = nil
                end

            else

                for factKey in pairs(facts) do

                    facts[factKey] = nil

                    removed = removed + 1
                end

                memory.Facts[subject] = nil
            end

            memory.Statistics.FactRecordsForgotten =
                memory.Statistics.FactRecordsForgotten + removed

            memory.LastUpdated = CurTime()

            return removed > 0
        end

        --------------------------------------------------
        -- CLEAR ALL FACTS
        --------------------------------------------------

        function API.ClearFacts(
            bot,
            state,
            subject
        )
            local memory =
                API.EnsureState(
                    bot,
                    state
                )

            if not memory then
                return false
            end

            if subject ~= nil then

                return API.ForgetFact(
                    bot,
                    subject
                )
            end

            local removed = 0

            for factSubject, facts in pairs(memory.Facts) do

                for key in pairs(facts) do

                    facts[key] = nil

                    removed = removed + 1
                end

                memory.Facts[factSubject] = nil
            end

            memory.Statistics.FactRecordsForgotten =
                memory.Statistics.FactRecordsForgotten + removed

            memory.LastUpdated = CurTime()

            return true
        end

        --------------------------------------------------
        -- ENTITY SUBJECT VALIDATION
        --------------------------------------------------

        local function IsInvalidEntitySubject(subject)

            if not isfunction(isentity) then
                return false
            end

            if not isentity(subject) then
                return false
            end

            return not IsValid(subject)
        end

        --------------------------------------------------
        -- PRUNE FACTS
        --------------------------------------------------

        function API.PruneFacts(
            bot,
            state,
            now
        )
            local memory =
                API.EnsureState(
                    bot,
                    state
                )

            if not memory then
                return 0
            end

            now = tonumber(now) or CurTime()

            local removed = 0

            for subject, facts in pairs(memory.Facts) do

                if IsInvalidEntitySubject(subject) then

                    for key in pairs(facts) do

                        facts[key] = nil

                        removed = removed + 1
                    end

                    memory.Facts[subject] = nil

                    continue
                end

                for key, record in pairs(facts) do

                    local expiresAt =
                        istable(record) and
                        tonumber(record.ExpiresAt) or
                        nil

                    if expiresAt and now >= expiresAt then

                        facts[key] = nil

                        removed = removed + 1
                    end
                end

                if table.IsEmpty(facts) then
                    memory.Facts[subject] = nil
                end
            end

            memory.Statistics.FactRecordsPruned =
                memory.Statistics.FactRecordsPruned + removed

            if removed > 0 then
                memory.LastUpdated = now
            end

            return removed
        end

        --------------------------------------------------
        -- PRUNE ALL MEMORY
        --------------------------------------------------

        function API.Prune(
            bot,
            state,
            now
        )
            now = tonumber(now) or CurTime()

            local entities =
                API.PruneEntityMemory(
                    bot,
                    state,
                    now
                )

            local facts =
                API.PruneFacts(
                    bot,
                    state,
                    now
                )

            return entities, facts
        end

        --------------------------------------------------
        -- MEMORY STATUS
        --------------------------------------------------

        function API.GetStatus(bot)

            local memory =
                API.GetState(bot)

            if not memory then
                return nil
            end

            local factCount = 0

            for _, facts in pairs(memory.Facts) do
                factCount = factCount + table.Count(facts)
            end

            return {

                Version = API.Version,

                SchemaVersion = memory.SchemaVersion,

                EntityCount = table.Count(memory.Entities),

                FactCount = factCount,

                CreatedAt = memory.CreatedAt,

                LastUpdated = memory.LastUpdated,

                Statistics = memory.Statistics
            }
        end

        --------------------------------------------------
        -- PRINT MEMORY STATUS
        --------------------------------------------------

        function API.PrintStatus(
            bot,
            state,
            output
        )
            output = output or framework.Log

            local status =
                API.GetStatus(bot)

            if not status then

                output("Memory: unavailable")

                return
            end

            output(
                "Memory version: " ..
                tostring(status.Version)
            )

            output(
                "Memory schema: " ..
                tostring(status.SchemaVersion)
            )

            output(
                "Entity records: " ..
                tostring(status.EntityCount)
            )

            output(
                "Stored facts: " ..
                tostring(status.FactCount)
            )

            output(
                "Observations recorded: " ..
                tostring(status.Statistics.ObservationsRecorded)
            )

            output(
                "Facts written: " ..
                tostring(status.Statistics.FactsWritten)
            )

            output(
                "Entity records pruned: " ..
                tostring(status.Statistics.EntityRecordsPruned)
            )

            output(
                "Fact records pruned: " ..
                tostring(status.Statistics.FactRecordsPruned)
            )

            output(
                "Entity records forgotten: " ..
                tostring(status.Statistics.EntityRecordsForgotten)
            )

            output(
                "Fact records forgotten: " ..
                tostring(status.Statistics.FactRecordsForgotten)
            )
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

            API.EnsureState(
                bot,
                state
            )

            -- Old entity observations should not leak
            -- across a new life.

            API.ClearEntityMemory(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            API.EnsureState(
                bot,
                state
            )

            -- Keep generic facts, but discard live-world
            -- observations from the previous life.

            API.ClearEntityMemory(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            if CONFIG.MemoryEnabled == false then
                return
            end

            local memory =
                API.EnsureState(
                    bot,
                    state
                )

            if not memory then
                return
            end

            local now = CurTime()

            local interval =
                tonumber(CONFIG.MemoryPruneInterval) or 1

            interval = math.max(interval, 0.1)

            if now < (memory.NextPrune or 0) then
                return
            end

            API.Prune(
                bot,
                state,
                now
            )

            memory.NextPrune = now + interval
        end

        --------------------------------------------------
        -- DIAGNOSTIC COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_memory",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                framework.Log(
                    "========== ZCAI MEMORY =========="
                )

                framework.Log(
                    "Enabled: " ..
                    tostring(CONFIG.MemoryEnabled)
                )

                framework.Log(
                    "Entity memory duration: " ..
                    tostring(CONFIG.MemoryEntityDuration)
                )

                framework.Log(
                    "Maximum entity records: " ..
                    tostring(CONFIG.MemoryMaxEntityRecords)
                )

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    framework.Log("--------------------------------")

                    framework.Log(
                        "Bot: " ..
                        bot:Nick()
                    )

                    API.PrintStatus(
                        bot,
                        state,
                        framework.Log
                    )
                end

                framework.Log(
                    "================================="
                )
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        framework.Log(
            "[MEMORY] Generic memory system initialized."
        )

        framework.Log(
            "[MEMORY] Entity observation storage enabled."
        )

        framework.Log(
            "[MEMORY] Generic fact storage enabled."
        )

        framework.Log(
            "[MEMORY] No gamemode dependencies."
        )

        return true
    end
})
