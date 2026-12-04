--[[
    ZCAI - Generic Evidence Acquisition
    Version: 1.0.0

    Responsibilities:
      - Register generic evidence sources
      - Normalize incoming evidence events
      - Route evidence into the generic Knowledge system
      - Deduplicate repeated events
      - Track provenance and evidence metadata
      - Expire and withdraw evidence
      - Maintain per-bot evidence statistics
      - Provide evidence diagnostics and preflight tests

    This module is gamemode-agnostic.

    It does not:
      - Interpret teams, roles or relationships
      - Decide what an event means
      - Create domain-specific knowledge claims
      - Automatically treat every observation as evidence
      - Control combat or bot behavior

    Evidence must be submitted against an existing
    generic knowledge claim.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("evidence", {

    Priority = 46,

    Dependencies = {
        "bot_management",
        "knowledge"
    },

    Initialize = function(self, framework)

        local Knowledge = framework.Knowledge

        if not istable(Knowledge) then

            framework.Log(
                "[EVIDENCE] Generic knowledge API unavailable."
            )

            return false
        end

        if not isfunction(Knowledge.GetClaim) or
            not isfunction(Knowledge.GetEvidence) or
            not isfunction(Knowledge.AddEvidence) or
            not isfunction(Knowledge.RemoveEvidence) then

            framework.Log(
                "[EVIDENCE] Required knowledge functions are missing."
            )

            return false
        end

        framework.Evidence = {}

        local API = framework.Evidence

        --------------------------------------------------
        -- CONFIGURATION
        --------------------------------------------------

        local MAX_RECORDS_PER_BOT =
            math.max(
                math.floor(
                    tonumber(
                        framework.Config.EvidenceMaxRecordsPerBot
                    ) or 512
                ),
                32
            )

        local MAX_SOURCE_LENGTH = 48

        local MAX_EVENT_ID_LENGTH = 128

        local MAX_CLAIM_ID_LENGTH = 128

        local MAX_DETAILS_LENGTH = 512

        local MAX_WEIGHT = 100

        if framework.Config.EvidencePruneInterval == nil then
            framework.Config.EvidencePruneInterval = 1
        end

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[EVIDENCE] " ..
                tostring(message)
            )
        end

        --------------------------------------------------
        -- BASIC HELPERS
        --------------------------------------------------

        local function Clamp(value, minimum, maximum)

            value = tonumber(value)

            if not value then
                return minimum
            end

            return math.max(
                minimum,
                math.min(maximum, value)
            )
        end

        local function NormalizeIdentifier(
            value,
            maximumLength
        )
            if not isstring(value) then
                return nil
            end

            value = string.Trim(
                string.lower(value)
            )

            if value == "" then
                return nil
            end

            if #value > maximumLength then
                return nil
            end

            return value
        end

        local function SafeCopy(value)

            if not istable(value) then
                return {}
            end

            return table.Copy(value)
        end

        local function BuildKnowledgeEvidenceID(
            sourceID,
            eventID
        )
            local identifier =
                sourceID .. ":" .. eventID

            if #identifier > 192 then
                return nil
            end

            return identifier
        end

        local function BuildRecordKey(
            claimID,
            knowledgeEvidenceID
        )
            return
                tostring(#claimID) ..
                ":" ..
                claimID ..
                ":" ..
                tostring(#knowledgeEvidenceID) ..
                ":" ..
                knowledgeEvidenceID
        end

        --------------------------------------------------
        -- SOURCE REGISTRY
        --------------------------------------------------

        API.Sources = {}

        function API.RegisterSource(
            identifier,
            definition
        )
            local sourceID =
                NormalizeIdentifier(
                    identifier,
                    MAX_SOURCE_LENGTH
                )

            if not sourceID then
                return false, "invalid_source_id"
            end

            if not istable(definition) then
                return false, "invalid_definition"
            end

            if API.Sources[sourceID] then
                return false, "source_already_registered"
            end

            local source = {

                ID = sourceID,

                Name =
                    isstring(definition.Name) and
                    definition.Name or
                    sourceID,

                Description =
                    isstring(definition.Description) and
                    definition.Description or
                    "",

                Weight = Clamp(
                    definition.Weight or 1,
                    0.01,
                    MAX_WEIGHT
                ),

                Strength = Clamp(
                    definition.Strength or 0.75,
                    0,
                    1
                ),

                DefaultTTL = math.max(
                    tonumber(definition.DefaultTTL) or 0,
                    0
                ),

                Enabled =
                    definition.Enabled ~= false
            }

            API.Sources[sourceID] = source

            Log(
                "Registered source: " ..
                sourceID
            )

            return true, source
        end

        --------------------------------------------------
        -- UNREGISTER SOURCE
        --------------------------------------------------

        function API.UnregisterSource(identifier)

            local sourceID =
                NormalizeIdentifier(
                    identifier,
                    MAX_SOURCE_LENGTH
                )

            if not sourceID then
                return false
            end

            if not API.Sources[sourceID] then
                return false
            end

            API.Sources[sourceID] = nil

            Log(
                "Unregistered source: " ..
                sourceID
            )

            return true
        end

        --------------------------------------------------
        -- GET SOURCE
        --------------------------------------------------

        function API.GetSource(identifier)

            local sourceID =
                NormalizeIdentifier(
                    identifier,
                    MAX_SOURCE_LENGTH
                )

            if not sourceID then
                return nil
            end

            local source =
                API.Sources[sourceID]

            if not source then
                return nil
            end

            return table.Copy(source)
        end

        --------------------------------------------------
        -- GET ALL SOURCES
        --------------------------------------------------

        function API.GetSources()

            local result = {}

            for _, source in pairs(API.Sources) do

                result[#result + 1] =
                    table.Copy(source)
            end

            table.sort(result, function(a, b)

                return a.ID < b.ID
            end)

            return result
        end

        --------------------------------------------------
        -- BUILT-IN GENERIC SOURCES
        --
        -- These are source definitions only.
        -- They do not install hooks or gather events.
        --------------------------------------------------

        local builtInSources = {

            manual = {

                Name = "Manual",

                Description =
                    "Explicitly submitted evidence.",

                Weight = 1,

                Strength = 1,

                DefaultTTL = 0
            },

            visual = {

                Name = "Visual Observation",

                Description =
                    "Evidence submitted by visual perception.",

                Weight = 1,

                Strength = 0.75,

                DefaultTTL = 20
            },

            audio = {

                Name = "Audio Observation",

                Description =
                    "Evidence submitted by an audio perception source.",

                Weight = 0.75,

                Strength = 0.60,

                DefaultTTL = 12
            },

            damage = {

                Name = "Damage Event",

                Description =
                    "Evidence submitted by a damage event source.",

                Weight = 1.2,

                Strength = 0.9,

                DefaultTTL = 60
            },

            interaction = {

                Name = "Interaction",

                Description =
                    "Evidence submitted by an interaction event source.",

                Weight = 1,

                Strength = 0.8,

                DefaultTTL = 30
            },

            environment = {

                Name = "Environment",

                Description =
                    "Evidence submitted by an environmental event source.",

                Weight = 0.7,

                Strength = 0.6,

                DefaultTTL = 20
            }
        }

        for identifier, definition in pairs(
            builtInSources
        ) do

            API.RegisterSource(
                identifier,
                definition
            )
        end

        --------------------------------------------------
        -- CREATE BOT EVIDENCE STATE
        --------------------------------------------------

        function API.CreateState()

            return {

                Schema = 1,

                Records = {},

                ByClaim = {},

                Stats = {

                    Submitted = 0,

                    Accepted = 0,

                    Duplicates = 0,

                    Rejected = 0,

                    Withdrawn = 0,

                    Expired = 0,

                    CapacityPruned = 0,

                    KnowledgeAlreadyAbsent = 0,

                    KnowledgeFailures = 0
                },

                LastEventAt = 0,

                LastSource = nil,

                LastClaim = nil
            }
        end

        --------------------------------------------------
        -- ENSURE BOT EVIDENCE STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or
                not istable(state) then

                return nil
            end

            if not istable(state.evidence) or
                state.evidence.Schema ~= 1 then

                state.evidence =
                    API.CreateState()
            end

            return state.evidence
        end

        --------------------------------------------------
        -- GET BOT EVIDENCE STATE
        --------------------------------------------------

        function API.GetState(bot)

            if not IsValid(bot) then
                return nil
            end

            if not isfunction(framework.GetBotState) then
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
        -- GET RECORD COUNT
        --------------------------------------------------

        local function CountRecords(state)

            local count = 0

            for _ in pairs(state.Records) do
                count = count + 1
            end

            return count
        end

        --------------------------------------------------
        -- REMOVE RECORD FROM LOCAL STATE
        --------------------------------------------------

        local function RemoveLocalRecord(
            state,
            record
        )
            if not istable(record) then
                return false
            end

            local key =
                record.RecordKey

            if key then
                state.Records[key] = nil
            end

            local claimRecords =
                state.ByClaim[record.ClaimID]

            if istable(claimRecords) then

                claimRecords[key] = nil

                local empty = true

                for _ in pairs(claimRecords) do
                    empty = false
                    break
                end

                if empty then
                    state.ByClaim[record.ClaimID] = nil
                end
            end

            return true
        end

        --------------------------------------------------
        -- REMOVE KNOWLEDGE EVIDENCE
        --------------------------------------------------

        local function RemoveKnowledgeEvidence(
            bot,
            record,
            state
        )
            if not IsValid(bot) or
                not istable(record) then

                return false, "invalid_arguments"
            end

            state = state or API.GetState(bot)

            --------------------------------------------------
            -- CHECK WHETHER KNOWLEDGE ALREADY PRUNED IT
            --
            -- Knowledge performs its own periodic evidence
            -- expiry. Its cleanup may run before this module
            -- gets a chance to remove the matching intake
            -- record. An absent item is already clean; it
            -- must not be reported as a removal failure.
            --------------------------------------------------

            local lookupSuccess, existing = pcall(
                Knowledge.GetEvidence,
                bot,
                record.ClaimID,
                record.KnowledgeEvidenceID
            )

            if not lookupSuccess then

                return false,
                    "knowledge_lookup_error: " ..
                    tostring(existing)
            end

            if not existing then

                if istable(state) and
                    istable(state.Stats) then

                    state.Stats.KnowledgeAlreadyAbsent =
                        (state.Stats.KnowledgeAlreadyAbsent or 0) + 1
                end

                return true, "already_absent"
            end

            --------------------------------------------------
            -- REMOVE THE KNOWLEDGE RECORD
            --------------------------------------------------

            local success, result = pcall(
                Knowledge.RemoveEvidence,
                bot,
                record.ClaimID,
                record.KnowledgeEvidenceID
            )

            if not success then

                return false,
                    "knowledge_remove_error: " ..
                    tostring(result)
            end

            if result == false then

                -- A knowledge maintenance pass may have
                -- removed the evidence between lookup and
                -- removal. Verify before declaring failure.

                local verifySuccess, remaining = pcall(
                    Knowledge.GetEvidence,
                    bot,
                    record.ClaimID,
                    record.KnowledgeEvidenceID
                )

                if verifySuccess and not remaining then

                    if istable(state) and
                        istable(state.Stats) then

                        state.Stats.KnowledgeAlreadyAbsent =
                            (state.Stats.KnowledgeAlreadyAbsent or 0) + 1
                    end

                    return true, "already_absent"
                end

                return false, "knowledge_remove_rejected"
            end

            return true, "removed"
        end

        --------------------------------------------------
        -- ENFORCE RECORD CAPACITY
        --------------------------------------------------

        local function EnforceCapacity(
            bot,
            state
        )
            local count =
                CountRecords(state)

            while count > MAX_RECORDS_PER_BOT do

                local oldestRecord = nil

                for _, record in pairs(
                    state.Records
                ) do

                    if not oldestRecord or
                        (record.CreatedAt or 0) <
                        (oldestRecord.CreatedAt or 0) then

                        oldestRecord = record
                    end
                end

                if not oldestRecord then
                    break
                end

                local removed, reason =
                    RemoveKnowledgeEvidence(
                        bot,
                        oldestRecord,
                        state
                    )

                if not removed then

                    state.Stats.KnowledgeFailures =
                        state.Stats.KnowledgeFailures + 1
                end

                RemoveLocalRecord(
                    state,
                    oldestRecord
                )

                state.Stats.CapacityPruned =
                    state.Stats.CapacityPruned + 1

                count = count - 1
            end
        end

        --------------------------------------------------
        -- GET RECORD
        --------------------------------------------------

        function API.GetRecord(
            bot,
            claimID,
            eventID,
            sourceID
        )
            local state =
                API.GetState(bot)

            if not state then
                return nil
            end

            claimID =
                NormalizeIdentifier(
                    claimID,
                    MAX_CLAIM_ID_LENGTH
                )

            eventID =
                NormalizeIdentifier(
                    eventID,
                    MAX_EVENT_ID_LENGTH
                )

            sourceID =
                NormalizeIdentifier(
                    sourceID or "manual",
                    MAX_SOURCE_LENGTH
                )

            if not claimID or
                not eventID or
                not sourceID then

                return nil
            end

            local knowledgeEvidenceID =
                BuildKnowledgeEvidenceID(
                    sourceID,
                    eventID
                )

            if not knowledgeEvidenceID then
                return nil
            end

            local key =
                BuildRecordKey(
                    claimID,
                    knowledgeEvidenceID
                )

            local record =
                state.Records[key]

            if not record then
                return nil
            end

            return table.Copy(record)
        end

        --------------------------------------------------
        -- GET RECORDS
        --------------------------------------------------

        function API.GetRecords(
            bot,
            claimID,
            sourceID
        )
            local state =
                API.GetState(bot)

            if not state then
                return {}
            end

            if claimID ~= nil then

                claimID =
                    NormalizeIdentifier(
                        claimID,
                        MAX_CLAIM_ID_LENGTH
                    )

                if not claimID then
                    return {}
                end
            end

            if sourceID ~= nil then

                sourceID =
                    NormalizeIdentifier(
                        sourceID,
                        MAX_SOURCE_LENGTH
                    )

                if not sourceID then
                    return {}
                end
            end

            local result = {}

            for _, record in pairs(
                state.Records
            ) do

                local matchesClaim =
                    claimID == nil or
                    record.ClaimID == claimID

                local matchesSource =
                    sourceID == nil or
                    record.Source == sourceID

                if matchesClaim and matchesSource then

                    result[#result + 1] =
                        table.Copy(record)
                end
            end

            table.sort(result, function(a, b)

                return
                    (a.CreatedAt or 0) >
                    (b.CreatedAt or 0)
            end)

            return result
        end

        --------------------------------------------------
        -- SUBMIT EVIDENCE
        --
        -- Signature:
        --
        -- Submit(
        --     bot,
        --     claimID,
        --     eventID,
        --     stance,
        --     options
        -- )
        --
        -- stance:
        --     "supports"
        --     "contradicts"
        --
        -- options:
        -- {
        --     Source = "visual",
        --     Strength = 0.8,
        --     Weight = 1,
        --     Details = "...",
        --     Reference = entity,
        --     ExpiresIn = 20,
        --     ExpiresAt = CurTime() + 20,
        --     Metadata = {}
        -- }
        --------------------------------------------------

        function API.Submit(
            bot,
            claimID,
            eventID,
            stance,
            options
        )
            local state =
                API.GetState(bot)

            if not state then
                return false, "invalid_bot_state"
            end

            state.Stats.Submitted =
                state.Stats.Submitted + 1

            options = istable(options) and
                options or {}

            --------------------------------------------------
            -- IDENTIFIERS
            --------------------------------------------------

            claimID =
                NormalizeIdentifier(
                    claimID,
                    MAX_CLAIM_ID_LENGTH
                )

            eventID =
                NormalizeIdentifier(
                    eventID,
                    MAX_EVENT_ID_LENGTH
                )

            local sourceID =
                NormalizeIdentifier(
                    options.Source or "manual",
                    MAX_SOURCE_LENGTH
                )

            stance = isstring(stance) and
                string.lower(
                    string.Trim(stance)
                ) or nil

            if not claimID then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "invalid_claim_id"
            end

            if not eventID then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "invalid_event_id"
            end

            if not sourceID then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "invalid_source"
            end

            if stance ~= "supports" and
                stance ~= "contradicts" then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "invalid_stance"
            end

            --------------------------------------------------
            -- SOURCE VALIDATION
            --------------------------------------------------

            local source =
                API.Sources[sourceID]

            if not source then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "unknown_source"
            end

            if not source.Enabled then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "source_disabled"
            end

            --------------------------------------------------
            -- KNOWLEDGE EVIDENCE ID
            --------------------------------------------------

            local knowledgeEvidenceID =
                BuildKnowledgeEvidenceID(
                    sourceID,
                    eventID
                )

            if not knowledgeEvidenceID then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "evidence_id_too_long"
            end

            local recordKey =
                BuildRecordKey(
                    claimID,
                    knowledgeEvidenceID
                )

            --------------------------------------------------
            -- PRUNE EXPIRED EVENTS BEFORE DEDUPLICATION
            --------------------------------------------------

            API.Prune(
                bot,
                state,
                CurTime()
            )

            --------------------------------------------------
            -- DUPLICATE DETECTION
            --------------------------------------------------

            local existing =
                state.Records[recordKey]

            if existing then

                existing.DuplicateCount =
                    (existing.DuplicateCount or 0) + 1

                existing.LastDuplicateAt =
                    CurTime()

                state.Stats.Duplicates =
                    state.Stats.Duplicates + 1

                return false,
                    "duplicate",
                    table.Copy(existing)
            end

            --------------------------------------------------
            -- CLAIM VALIDATION
            --------------------------------------------------

            local claimSuccess, claim =
                pcall(
                    Knowledge.GetClaim,
                    bot,
                    claimID
                )

            if not claimSuccess then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                state.Stats.KnowledgeFailures =
                    state.Stats.KnowledgeFailures + 1

                return false,
                    "knowledge_lookup_failed: " ..
                    tostring(claim)
            end

            if not claim then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "unknown_claim"
            end

            --------------------------------------------------
            -- EVIDENCE PARAMETERS
            --------------------------------------------------

            local now = CurTime()

            local strength = Clamp(
                options.Strength or source.Strength,
                0,
                1
            )

            local weight = Clamp(
                options.Weight or source.Weight,
                0.01,
                MAX_WEIGHT
            )

            local details =
                isstring(options.Details) and
                string.sub(
                    options.Details,
                    1,
                    MAX_DETAILS_LENGTH
                ) or ""

            local reference = nil

            if options.Reference ~= nil and
                IsValid(options.Reference) then

                reference = options.Reference
            end

            --------------------------------------------------
            -- EXPIRATION
            --------------------------------------------------

            local expiresAt =
                tonumber(options.ExpiresAt)

            if not expiresAt then

                local ttl =
                    options.ExpiresIn ~= nil and
                    tonumber(options.ExpiresIn) or
                    source.DefaultTTL

                ttl = math.max(
                    tonumber(ttl) or 0,
                    0
                )

                if ttl > 0 then
                    expiresAt = now + ttl
                end
            end

            if expiresAt and expiresAt <= now then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                return false, "evidence_already_expired"
            end

            local expiresIn = nil

            if expiresAt then

                expiresIn = math.max(
                    expiresAt - now,
                    0
                )
            end

            --------------------------------------------------
            -- PREPARE KNOWLEDGE EVIDENCE
            --------------------------------------------------

            local knowledgeOptions = {

                Strength = strength,

                Weight = weight,

                Source = sourceID,

                Details = details,

                Reference = reference,

                ExpiresIn = expiresIn,

                ExpiresAt = expiresAt,

                Category = options.Category,

                Tags = istable(options.Tags) and
                    table.Copy(options.Tags) or
                    nil
            }

            --------------------------------------------------
            -- SUBMIT TO GENERIC KNOWLEDGE
            --------------------------------------------------

            local addSuccess, addResult =
                pcall(
                    Knowledge.AddEvidence,
                    bot,
                    claimID,
                    knowledgeEvidenceID,
                    stance,
                    knowledgeOptions
                )

            if not addSuccess or
                addResult == false then

                state.Stats.Rejected =
                    state.Stats.Rejected + 1

                state.Stats.KnowledgeFailures =
                    state.Stats.KnowledgeFailures + 1

                return false,
                    "knowledge_add_failed: " ..
                    tostring(addResult)
            end

            --------------------------------------------------
            -- CREATE LOCAL EVIDENCE RECORD
            --------------------------------------------------

            local record = {

                RecordKey = recordKey,

                ID = knowledgeEvidenceID,

                KnowledgeEvidenceID =
                    knowledgeEvidenceID,

                EventID = eventID,

                ClaimID = claimID,

                Source = sourceID,

                Stance = stance,

                Strength = strength,

                Weight = weight,

                Details = details,

                Reference = reference,

                CreatedAt = now,

                LastReceivedAt = now,

                ExpiresAt = expiresAt,

                DuplicateCount = 0,

                Metadata = SafeCopy(
                    options.Metadata
                )
            }

            state.Records[recordKey] =
                record

            state.ByClaim[claimID] =
                state.ByClaim[claimID] or {}

            state.ByClaim[claimID][recordKey] =
                true

            state.Stats.Accepted =
                state.Stats.Accepted + 1

            state.LastEventAt = now

            state.LastSource = sourceID

            state.LastClaim = claimID

            --------------------------------------------------
            -- ENFORCE STORAGE LIMIT
            --------------------------------------------------

            EnforceCapacity(
                bot,
                state
            )

            return true, table.Copy(record)
        end

        --------------------------------------------------
        -- ADD EVIDENCE ALIAS
        --------------------------------------------------

        API.AddEvidence = API.Submit

        --------------------------------------------------
        -- SUBMIT ONE EVENT TO MULTIPLE CLAIMS
        --------------------------------------------------

        function API.SubmitBatch(
            bot,
            claimIDs,
            eventID,
            stance,
            options
        )
            if not istable(claimIDs) then
                return false, "invalid_claim_list"
            end

            local result = {

                Total = 0,

                Accepted = 0,

                Rejected = 0,

                Duplicates = 0,

                Results = {}
            }

            for _, claimID in ipairs(claimIDs) do

                result.Total =
                    result.Total + 1

                local success, response, record =
                    API.Submit(
                        bot,
                        claimID,
                        eventID,
                        stance,
                        options
                    )

                result.Results[#result.Results + 1] = {

                    ClaimID = claimID,

                    Success = success,

                    Result = response,

                    Record = record
                }

                if success then

                    result.Accepted =
                        result.Accepted + 1

                else

                    result.Rejected =
                        result.Rejected + 1

                    if response == "duplicate" then

                        result.Duplicates =
                            result.Duplicates + 1
                    end
                end
            end

            return result.Accepted > 0, result
        end

        --------------------------------------------------
        -- WITHDRAW EVIDENCE
        --------------------------------------------------

        function API.Withdraw(
            bot,
            claimID,
            eventID,
            sourceID
        )
            local state =
                API.GetState(bot)

            if not state then
                return false, "invalid_bot_state"
            end

            claimID =
                NormalizeIdentifier(
                    claimID,
                    MAX_CLAIM_ID_LENGTH
                )

            eventID =
                NormalizeIdentifier(
                    eventID,
                    MAX_EVENT_ID_LENGTH
                )

            sourceID =
                NormalizeIdentifier(
                    sourceID or "manual",
                    MAX_SOURCE_LENGTH
                )

            if not claimID or
                not eventID or
                not sourceID then

                return false, "invalid_arguments"
            end

            local knowledgeEvidenceID =
                BuildKnowledgeEvidenceID(
                    sourceID,
                    eventID
                )

            if not knowledgeEvidenceID then
                return false, "invalid_evidence_id"
            end

            local recordKey =
                BuildRecordKey(
                    claimID,
                    knowledgeEvidenceID
                )

            local record =
                state.Records[recordKey]

            if not record then
                return false, "not_found"
            end

            local removed, reason =
                RemoveKnowledgeEvidence(
                    bot,
                    record,
                    state
                )

            if not removed then

                state.Stats.KnowledgeFailures =
                    state.Stats.KnowledgeFailures + 1

                return false, reason
            end

            RemoveLocalRecord(
                state,
                record
            )

            state.Stats.Withdrawn =
                state.Stats.Withdrawn + 1

            return true
        end

        --------------------------------------------------
        -- REMOVE EVIDENCE ALIAS
        --------------------------------------------------

        API.RemoveEvidence = API.Withdraw

        --------------------------------------------------
        -- PRUNE EXPIRED EVIDENCE
        --------------------------------------------------

        function API.Prune(
            bot,
            state,
            now
        )
            if not IsValid(bot) then
                return 0
            end

            state = state or API.GetState(bot)

            if not state then
                return 0
            end

            now = tonumber(now) or CurTime()

            local expired = {}

            for key, record in pairs(
                state.Records
            ) do

                local expiresAt =
                    tonumber(record.ExpiresAt)

                if expiresAt and now >= expiresAt then

                    expired[#expired + 1] = {
                        Key = key,
                        Record = record
                    }
                end
            end

            local removed = 0

            for _, entry in ipairs(expired) do

                local record =
                    entry.Record

                local success =
                    RemoveKnowledgeEvidence(
                        bot,
                        record,
                        state
                    )

                if not success then

                    state.Stats.KnowledgeFailures =
                        state.Stats.KnowledgeFailures + 1
                end

                RemoveLocalRecord(
                    state,
                    record
                )

                state.Stats.Expired =
                    state.Stats.Expired + 1

                removed = removed + 1
            end

            return removed
        end

        --------------------------------------------------
        -- CLEAR ALL BOT EVIDENCE
        --------------------------------------------------

        function API.Clear(bot)

            local state =
                API.GetState(bot)

            if not state then
                return false, 0
            end

            local records = {}

            for _, record in pairs(
                state.Records
            ) do

                records[#records + 1] =
                    record
            end

            local removed = 0

            for _, record in ipairs(records) do

                local success =
                    RemoveKnowledgeEvidence(
                        bot,
                        record
                    )

                if not success then

                    state.Stats.KnowledgeFailures =
                        state.Stats.KnowledgeFailures + 1
                end

                RemoveLocalRecord(
                    state,
                    record
                )

                removed = removed + 1
            end

            return true, removed
        end

        --------------------------------------------------
        -- GET STATUS
        --------------------------------------------------

        function API.GetStatus(bot)

            local state =
                API.GetState(bot)

            if not state then
                return nil
            end

            API.Prune(
                bot,
                state,
                CurTime()
            )

            local status = {

                RecordCount =
                    CountRecords(state),

                ClaimCount = 0,

                SourceCounts = {},

                Stats = table.Copy(state.Stats),

                LastEventAt = state.LastEventAt,

                LastSource = state.LastSource,

                LastClaim = state.LastClaim
            }

            for claimID in pairs(state.ByClaim) do

                status.ClaimCount =
                    status.ClaimCount + 1
            end

            for _, record in pairs(
                state.Records
            ) do

                status.SourceCounts[record.Source] =
                    (status.SourceCounts[record.Source] or 0) + 1
            end

            return status
        end

        --------------------------------------------------
        -- PRINT BOT STATUS
        --------------------------------------------------

        function API.PrintStatus(
            bot,
            output
        )
            output = isfunction(output) and
                output or
                framework.Log

            local status =
                API.GetStatus(bot)

            if not status then

                output(
                    "[EVIDENCE] No evidence state for bot."
                )

                return false
            end

            output(
                "[EVIDENCE] Bot: " ..
                (IsValid(bot) and bot:Nick() or "invalid")
            )

            output(
                "[EVIDENCE] Records: " ..
                status.RecordCount
            )

            output(
                "[EVIDENCE] Claims with evidence: " ..
                status.ClaimCount
            )

            output(
                "[EVIDENCE] Last source: " ..
                tostring(status.LastSource)
            )

            output(
                "[EVIDENCE] Last claim: " ..
                tostring(status.LastClaim)
            )

            output(
                "[EVIDENCE] Submitted: " ..
                status.Stats.Submitted ..
                " | Accepted: " ..
                status.Stats.Accepted ..
                " | Rejected: " ..
                status.Stats.Rejected
            )

            output(
                "[EVIDENCE] Duplicates: " ..
                status.Stats.Duplicates ..
                " | Withdrawn: " ..
                status.Stats.Withdrawn ..
                " | Expired: " ..
                status.Stats.Expired
            )

            output(
                "[EVIDENCE] Capacity pruned: " ..
                status.Stats.CapacityPruned ..
                " | Knowledge already absent: " ..
                tostring(status.Stats.KnowledgeAlreadyAbsent or 0) ..
                " | Knowledge failures: " ..
                status.Stats.KnowledgeFailures
            )

            for sourceID, count in pairs(
                status.SourceCounts
            ) do

                output(
                    "[EVIDENCE] Source [" ..
                    sourceID ..
                    "]: " ..
                    count
                )
            end

            return true
        end

        --------------------------------------------------
        -- PREFLIGHT SELF TEST
        --
        -- This uses unique temporary claims and removes
        -- them before returning. Existing claims are not
        -- modified.
        --
        -- It verifies the evidence API, safe rejection of
        -- unknown claims, and cleanup ordering with the
        -- generic Knowledge maintenance system.
        --------------------------------------------------

        function API.RunSelfTest(bot)

            local result = {

                Passed = 0,

                Failed = 0,

                Checks = {}
            }

            local function Check(
                name,
                passed,
                details
            )
                result.Checks[#result.Checks + 1] = {

                    Name = name,

                    Passed = passed == true,

                    Details = details
                }

                if passed then
                    result.Passed = result.Passed + 1
                else
                    result.Failed = result.Failed + 1
                end
            end

            if not IsValid(bot) then

                Check(
                    "Valid bot",
                    false,
                    "Bot is invalid."
                )

                return result
            end

            local state =
                API.GetState(bot)

            Check(
                "Bot evidence state",
                istable(state),
                state and "Evidence state initialized." or
                    "Evidence state unavailable."
            )

            Check(
                "Knowledge lookup API",
                isfunction(Knowledge.GetClaim),
                "Knowledge.GetClaim"
            )

            Check(
                "Knowledge evidence retrieval API",
                isfunction(Knowledge.GetEvidence),
                "Knowledge.GetEvidence"
            )

            Check(
                "Knowledge insertion API",
                isfunction(Knowledge.AddEvidence),
                "Knowledge.AddEvidence"
            )

            Check(
                "Knowledge removal API",
                isfunction(Knowledge.RemoveEvidence),
                "Knowledge.RemoveEvidence"
            )

            Check(
                "Built-in manual source",
                istable(API.Sources.manual) and
                    API.Sources.manual.Enabled == true,
                "manual"
            )

            Check(
                "Built-in visual source",
                istable(API.Sources.visual) and
                    API.Sources.visual.Enabled == true,
                "visual"
            )

            --------------------------------------------------
            -- UNKNOWN CLAIM REJECTION
            --------------------------------------------------

            -- Prune first so the before/after comparison
            -- only measures this rejected submission.
            API.Prune(
                bot,
                state,
                CurTime()
            )

            local before =
                state and CountRecords(state) or 0

            local accepted, reason =
                API.Submit(
                    bot,
                    "__zcai_evidence_preflight_missing_claim__",
                    "__zcai_evidence_preflight_event__",
                    "supports",
                    {
                        Source = "manual",

                        Strength = 1,

                        Weight = 1,

                        Details =
                            "Evidence preflight validation."
                    }
                )

            local after =
                state and CountRecords(state) or 0

            Check(
                "Unknown claim rejected",
                accepted == false and
                    reason == "unknown_claim",
                tostring(reason)
            )

            Check(
                "Rejected event not stored",
                before == after,
                "Records before: " ..
                    before ..
                    ", after: " ..
                    after
            )

            --------------------------------------------------
            -- CLEANUP ORDERING REGRESSION
            --
            -- Simulate Knowledge pruning an evidence item
            -- before the Evidence module prunes its matching
            -- intake record. This must be treated as an
            -- already-completed cleanup, not a failure.
            --------------------------------------------------

            local now = CurTime()

            local cleanupClaimID =
                "__zcai_evidence_cleanup_sync_" ..
                tostring(bot:EntIndex()) ..
                "_" ..
                tostring(math.floor(now * 1000))

            local cleanupEventID =
                "cleanup_sync_event_" ..
                tostring(bot:EntIndex()) ..
                "_" ..
                tostring(math.floor(now * 1000))

            local cleanupClaimCreated, cleanupClaim =
                Knowledge.CreateClaim(
                    bot,
                    cleanupClaimID,
                    bot,
                    "evidence_cleanup_sync_test",
                    true,
                    {
                        Source = "evidence_self_test",

                        Category = "test",

                        Description =
                            "Temporary claim for evidence cleanup ordering test.",

                        PriorConfidence = 0.5,

                        PriorWeight = 0.5,

                        ExpiresAt = now + 15,

                        Tags = {
                            "test",
                            "evidence_cleanup"
                        }
                    }
                )

            Check(
                "Cleanup regression claim created",
                cleanupClaimCreated == true and
                    istable(cleanupClaim),
                cleanupClaimCreated and
                    "Temporary claim created." or
                    "Claim creation failed."
            )

            if cleanupClaimCreated then

                local cleanupAccepted, cleanupResult =
                    API.Submit(
                        bot,
                        cleanupClaimID,
                        cleanupEventID,
                        "supports",
                        {
                            Source = "manual",

                            Strength = 0.8,

                            Weight = 1,

                            Details =
                                "Synthetic evidence cleanup ordering test.",

                            ExpiresIn = 10
                        }
                    )

                Check(
                    "Cleanup regression evidence accepted",
                    cleanupAccepted == true,
                    tostring(cleanupResult)
                )

                local cleanupRecord =
                    API.GetRecord(
                        bot,
                        cleanupClaimID,
                        cleanupEventID,
                        "manual"
                    )

                Check(
                    "Cleanup regression intake record exists",
                    istable(cleanupRecord),
                    cleanupRecord and
                        cleanupRecord.KnowledgeEvidenceID or
                        "Record not found."
                )

                if cleanupAccepted and cleanupRecord then

                    local knowledgeRemoved =
                        Knowledge.RemoveEvidence(
                            bot,
                            cleanupClaimID,
                            cleanupRecord.KnowledgeEvidenceID
                        )

                    Check(
                        "Simulated prior knowledge pruning",
                        knowledgeRemoved == true,
                        tostring(knowledgeRemoved)
                    )

                    -- Expire the intake record after removing
                    -- its matching knowledge evidence.
                    local liveRecord =
                        state.Records[cleanupRecord.RecordKey]

                    if liveRecord then
                        liveRecord.ExpiresAt = CurTime() - 1
                    end

                    local failuresBefore =
                        state.Stats.KnowledgeFailures

                    local alreadyAbsentBefore =
                        state.Stats.KnowledgeAlreadyAbsent or 0

                    local pruned =
                        API.Prune(
                            bot,
                            state,
                            CurTime()
                        )

                    Check(
                        "Expired intake record pruned",
                        pruned == 1 and
                            API.GetRecord(
                                bot,
                                cleanupClaimID,
                                cleanupEventID,
                                "manual"
                            ) == nil,
                        "Pruned records: " ..
                            tostring(pruned)
                    )

                    Check(
                        "Already-pruned evidence is not a failure",
                        state.Stats.KnowledgeFailures == failuresBefore and
                            (state.Stats.KnowledgeAlreadyAbsent or 0) ==
                                alreadyAbsentBefore + 1,
                        "Knowledge already absent: " ..
                            tostring(
                                state.Stats.KnowledgeAlreadyAbsent or 0
                            ) ..
                            " | Failures: " ..
                            tostring(state.Stats.KnowledgeFailures)
                    )
                end

                local cleanupClaimForgotten =
                    Knowledge.ForgetClaim(
                        bot,
                        cleanupClaimID
                    )

                Check(
                    "Cleanup regression claim removed",
                    cleanupClaimForgotten == true and
                        Knowledge.GetClaim(
                            bot,
                            cleanupClaimID
                        ) == nil,
                    tostring(cleanupClaimForgotten)
                )
            end

            return result
        end

        --------------------------------------------------
        -- PERIODIC EXPIRY MAINTENANCE
        --------------------------------------------------

        self.OnBotThink = function(
            module,
            bot,
            state
        )
            if not IsValid(bot) or
                not istable(state) then

                return
            end

            local evidenceState =
                API.EnsureState(
                    bot,
                    state
                )

            if not evidenceState then
                return
            end

            local now = CurTime()

            local interval = math.max(
                tonumber(framework.Config.EvidencePruneInterval) or 1,
                0.1
            )

            if now < (evidenceState.NextPrune or 0) then
                return
            end

            API.Prune(
                bot,
                evidenceState,
                now
            )

            evidenceState.NextPrune =
                now + interval
        end

        --------------------------------------------------
        -- BOT CREATED
        --------------------------------------------------

        self.OnBotCreated = function(
            module,
            bot,
            state
        )
            API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT REMOVED
        --------------------------------------------------

        self.OnBotRemoved = function(
            module,
            bot,
            state
        )
            if not IsValid(bot) or
                not istable(state) then

                return
            end

            API.Clear(bot)
        end

        --------------------------------------------------
        -- COMMAND: EVIDENCE STATUS
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_evidence",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== EVIDENCE STATUS ==========")

                local botCount = 0

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    botCount = botCount + 1

                    API.PrintStatus(
                        bot,
                        Log
                    )

                    Log("--------------------------------")
                end

                Log(
                    "Managed bots: " ..
                    botCount
                )

                Log(
                    "Registered sources: " ..
                    table.Count(API.Sources)
                )

                Log("=====================================")
            end
        )

        --------------------------------------------------
        -- COMMAND: EVIDENCE RECORDS
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_evidence_records",
            function(ply, cmd, args)

                if not framework.IsAuthorized(ply) then
                    return
                end

                local claimID = args[1]

                local sourceID = args[2]

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    Log(
                        "========== RECORDS: " ..
                        bot:Nick() ..
                        " =========="
                    )

                    local records =
                        API.GetRecords(
                            bot,
                            claimID,
                            sourceID
                        )

                    if #records == 0 then

                        Log("No matching evidence records.")

                    else

                        for _, record in ipairs(records) do

                            Log(
                                "Claim: " ..
                                record.ClaimID ..
                                " | Event: " ..
                                record.EventID
                            )

                            Log(
                                "Source: " ..
                                record.Source ..
                                " | Stance: " ..
                                record.Stance
                            )

                            Log(
                                "Strength: " ..
                                tostring(record.Strength) ..
                                " | Weight: " ..
                                tostring(record.Weight)
                            )

                            Log(
                                "Created: " ..
                                tostring(record.CreatedAt) ..
                                " | Expires: " ..
                                tostring(record.ExpiresAt)
                            )

                            Log(
                                "Details: " ..
                                tostring(record.Details)
                            )

                            Log("--------------------------------")
                        end
                    end
                end
            end
        )

        --------------------------------------------------
        -- COMMAND: EVIDENCE SOURCES
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_evidence_sources",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== EVIDENCE SOURCES ==========")

                for _, source in ipairs(
                    API.GetSources()
                ) do

                    Log(
                        source.ID ..
                        " | Enabled: " ..
                        tostring(source.Enabled)
                    )

                    Log(
                        "Weight: " ..
                        tostring(source.Weight) ..
                        " | Strength: " ..
                        tostring(source.Strength) ..
                        " | Default TTL: " ..
                        tostring(source.DefaultTTL)
                    )

                    Log(
                        "Description: " ..
                        tostring(source.Description)
                    )

                    Log("--------------------------------")
                end

                Log("======================================")
            end
        )

        --------------------------------------------------
        -- COMMAND: EVIDENCE PREFLIGHT TEST
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_evidence_test",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== EVIDENCE TEST ==========")

                local totalPassed = 0

                local totalFailed = 0

                local botCount = 0

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    botCount = botCount + 1

                    Log(
                        "Testing bot: " ..
                        bot:Nick()
                    )

                    local result =
                        API.RunSelfTest(bot)

                    for _, check in ipairs(
                        result.Checks
                    ) do

                        Log(
                            (check.Passed and "[PASS] " or "[FAIL] ") ..
                            check.Name ..
                            " - " ..
                            tostring(check.Details)
                        )
                    end

                    totalPassed =
                        totalPassed + result.Passed

                    totalFailed =
                        totalFailed + result.Failed

                    Log(
                        "Bot result: " ..
                        result.Passed ..
                        "/" ..
                        (result.Passed + result.Failed)
                    )

                    Log("--------------------------------")
                end

                Log(
                    "Bots tested: " ..
                    botCount
                )

                Log(
                    "Total checks: " ..
                    (totalPassed + totalFailed)
                )

                Log(
                    "Passed: " ..
                    totalPassed ..
                    " | Failed: " ..
                    totalFailed
                )

                Log("====================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        Log("Initialized.")

        Log(
            "Registered sources: " ..
            table.Count(API.Sources)
        )

        Log(
            "Maximum records per bot: " ..
            MAX_RECORDS_PER_BOT
        )

        Log(
            "Automatic event capture: disabled."
        )

        Log(
            "Evidence is accepted only for existing knowledge claims."
        )

        return true
    end
})