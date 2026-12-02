--[[
    ZCAI - Generic Knowledge and Belief System
    Version: 1.0.0

    Responsibilities:
      - Maintain per-bot knowledge claims
      - Represent beliefs about subjects
      - Store supporting and contradicting evidence
      - Calculate belief confidence
      - Recalculate beliefs when evidence changes
      - Expire old evidence and claims
      - Remove invalid entity references
      - Synchronize belief summaries with generic memory
      - Expose standardized knowledge context
      - Provide diagnostics and synthetic self-tests

    This module is completely gamemode-independent.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("knowledge", {

    Priority = 44,

    Dependencies = {
        "bot_management",
        "memory"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config
        local Memory = framework.Memory

        --------------------------------------------------
        -- DEPENDENCY VALIDATION
        --------------------------------------------------

        if not istable(Memory) or
            not isfunction(Memory.SetFact) or
            not isfunction(Memory.GetFact) or
            not isfunction(Memory.ForgetFact) then

            framework.Log(
                "[KNOWLEDGE] Generic memory API is unavailable."
            )

            return false
        end

        --------------------------------------------------
        -- CONFIGURATION
        --------------------------------------------------

        if CONFIG.KnowledgeEnabled == nil then
            CONFIG.KnowledgeEnabled = true
        end

        if CONFIG.KnowledgePruneInterval == nil then
            CONFIG.KnowledgePruneInterval = 1
        end

        if CONFIG.KnowledgeMaxEvidencePerClaim == nil then
            CONFIG.KnowledgeMaxEvidencePerClaim = 32
        end

        if CONFIG.KnowledgeDefaultPriorConfidence == nil then
            CONFIG.KnowledgeDefaultPriorConfidence = 0.5
        end

        if CONFIG.KnowledgeDefaultPriorWeight == nil then
            CONFIG.KnowledgeDefaultPriorWeight = 2
        end

        if CONFIG.KnowledgeBelievedThreshold == nil then
            CONFIG.KnowledgeBelievedThreshold = 0.70
        end

        if CONFIG.KnowledgeDisbelievedThreshold == nil then
            CONFIG.KnowledgeDisbelievedThreshold = 0.30
        end

        if CONFIG.KnowledgeEvidenceLifetime == nil then
            CONFIG.KnowledgeEvidenceLifetime = 0
        end

        if CONFIG.KnowledgeClaimLifetime == nil then
            CONFIG.KnowledgeClaimLifetime = 0
        end

        --------------------------------------------------
        -- FRAMEWORK API
        --------------------------------------------------

        framework.Knowledge = {}

        local API = framework.Knowledge

        API.Version = "1.0.0"

        API.SchemaVersion = 1

        API.MemoryFactPrefix = "knowledge:"

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[KNOWLEDGE] " ..
                tostring(message)
            )
        end

        --------------------------------------------------
        -- NORMALIZATION
        --------------------------------------------------

        local function NormalizeIdentifier(value)

            if not isstring(value) then
                return nil
            end

            value = string.Trim(value)

            if value == "" then
                return nil
            end

            return string.lower(value)
        end

        --------------------------------------------------
        -- CLAMP CONFIDENCE
        --------------------------------------------------

        local function NormalizeConfidence(value, fallback)

            value = tonumber(value)

            if not value then
                value = tonumber(fallback) or 0.5
            end

            return math.Clamp(value, 0, 1)
        end

        --------------------------------------------------
        -- NORMALIZE POSITIVE WEIGHT
        --------------------------------------------------

        local function NormalizeWeight(value, fallback)

            value = tonumber(value)

            if not value then
                value = tonumber(fallback) or 1
            end

            return math.Clamp(value, 0.0001, 100)
        end

        --------------------------------------------------
        -- ENTITY VALIDATION
        --------------------------------------------------

        local function IsInvalidEntityReference(value)

            if not isfunction(isentity) then
                return false
            end

            if not isentity(value) then
                return false
            end

            return not IsValid(value)
        end

        --------------------------------------------------
        -- EXPIRATION TIME
        --------------------------------------------------

        local function GetExpirationTime(
            options,
            defaultLifetime
        )
            if not istable(options) then
                return nil
            end

            local expiresAt =
                tonumber(options.ExpiresAt)

            if expiresAt then
                return expiresAt
            end

            local ttl =
                tonumber(options.TTL)

            if not ttl then
                ttl = tonumber(defaultLifetime)
            end

            if ttl and ttl > 0 then
                return CurTime() + ttl
            end

            return nil
        end

        --------------------------------------------------
        -- CREATE STATISTICS
        --------------------------------------------------

        local function CreateStatistics()

            return {

                ClaimsCreated = 0,

                ClaimsForgotten = 0,

                EvidenceAdded = 0,

                EvidenceRemoved = 0,

                EvidenceExpired = 0,

                ClaimsExpired = 0,

                InvalidReferencesRemoved = 0,

                MemorySyncFailures = 0,

                Recalculations = 0
            }
        end

        --------------------------------------------------
        -- CREATE KNOWLEDGE STATE
        --------------------------------------------------

        function API.CreateState()

            local now = CurTime()

            return {

                SchemaVersion = API.SchemaVersion,

                CreatedAt = now,

                LastUpdated = now,

                NextPrune = now,

                Claims = {},

                Statistics = CreateStatistics()
            }
        end

        --------------------------------------------------
        -- ENSURE KNOWLEDGE STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or
                not istable(state) then

                return nil
            end

            if not istable(state.knowledge) then

                state.knowledge =
                    API.CreateState()

                return state.knowledge
            end

            local knowledge =
                state.knowledge

            knowledge.SchemaVersion =
                API.SchemaVersion

            knowledge.CreatedAt =
                knowledge.CreatedAt or CurTime()

            knowledge.LastUpdated =
                knowledge.LastUpdated or CurTime()

            knowledge.NextPrune =
                knowledge.NextPrune or CurTime()

            knowledge.Claims =
                knowledge.Claims or {}

            knowledge.Statistics =
                knowledge.Statistics or CreateStatistics()

            return knowledge
        end

        --------------------------------------------------
        -- GET KNOWLEDGE STATE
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
        -- MEMORY FACT KEY
        --------------------------------------------------

        local function GetMemoryFactKey(claimID)

            return API.MemoryFactPrefix .. claimID
        end

        --------------------------------------------------
        -- SYNCHRONIZE CLAIM WITH MEMORY
        --------------------------------------------------

        local function SyncClaimToMemory(
            bot,
            claim
        )
            if not IsValid(bot) or
                not istable(claim) then

                return false
            end

            local snapshot = {

                ClaimID = claim.ID,

                Predicate = claim.Predicate,

                Value = claim.Value,

                Status = claim.Status,

                Confidence = claim.Confidence,

                EvidenceCount = claim.EvidenceCount,

                SupportWeight = claim.SupportWeight,

                ContradictionWeight = claim.ContradictionWeight,

                CreatedAt = claim.CreatedAt,

                UpdatedAt = claim.UpdatedAt
            }

            local success = Memory.SetFact(
                bot,
                claim.Subject,
                GetMemoryFactKey(claim.ID),
                snapshot,
                {

                    Confidence = claim.Confidence,

                    Source = "knowledge",

                    ExpiresAt = claim.ExpiresAt
                }
            )

            if not success then

                local state =
                    framework.GetBotState(bot)

                if state and state.knowledge then

                    local statistics =
                        state.knowledge.Statistics

                    statistics.MemorySyncFailures =
                        (statistics.MemorySyncFailures or 0) + 1
                end

                return false
            end

            return true
        end

        --------------------------------------------------
        -- REMOVE CLAIM FROM MEMORY
        --------------------------------------------------

        local function RemoveClaimFromMemory(
            bot,
            claim
        )
            if not IsValid(bot) or
                not istable(claim) then

                return false
            end

            return Memory.ForgetFact(
                bot,
                claim.Subject,
                GetMemoryFactKey(claim.ID)
            )
        end

        --------------------------------------------------
        -- NORMALIZE EVIDENCE STANCE
        --------------------------------------------------

        local function NormalizeStance(stance)

            if stance == true then
                return "supports"
            end

            if stance == false then
                return "contradicts"
            end

            if not isstring(stance) then
                return nil
            end

            stance = string.lower(
                string.Trim(stance)
            )

            if stance == "support" or
                stance == "supports" or
                stance == "positive" then

                return "supports"
            end

            if stance == "contradict" or
                stance == "contradicts" or
                stance == "negative" then

                return "contradicts"
            end

            return nil
        end

        --------------------------------------------------
        -- GET CLAIM STATUS
        --------------------------------------------------

        local function GetClaimStatus(
            confidence,
            believedThreshold,
            disbelievedThreshold
        )
            if confidence >= believedThreshold then
                return "believed"
            end

            if confidence <= disbelievedThreshold then
                return "disbelieved"
            end

            return "uncertain"
        end

        --------------------------------------------------
        -- RECALCULATE CLAIM
        --------------------------------------------------

        local function RecalculateClaim(
            bot,
            state,
            claim,
            now
        )
            if not istable(claim) then
                return false, 0
            end

            now = tonumber(now) or CurTime()

            local supportWeight = 0

            local contradictionWeight = 0

            local evidenceCount = 0

            local removed = 0

            --------------------------------------------------
            -- PROCESS EVIDENCE
            --------------------------------------------------

            for evidenceID, evidence in pairs(
                claim.Evidence
            ) do

                local expiresAt =
                    tonumber(evidence.ExpiresAt)

                local expired =
                    expiresAt and now >= expiresAt

                local invalidReference =
                    IsInvalidEntityReference(
                        evidence.Reference
                    )

                if expired or invalidReference then

                    claim.Evidence[evidenceID] = nil

                    removed = removed + 1

                    if expired then

                        state.Statistics.EvidenceExpired =
                            state.Statistics.EvidenceExpired + 1

                        state.Statistics.EvidenceRemoved =
                            state.Statistics.EvidenceRemoved + 1

                    else

                        state.Statistics.InvalidReferencesRemoved =
                            state.Statistics.InvalidReferencesRemoved + 1
                    end

                    continue
                end

                local strength =
                    NormalizeConfidence(
                        evidence.Strength,
                        1
                    )

                local weight =
                    NormalizeWeight(
                        evidence.Weight,
                        1
                    )

                local impact =
                    strength * weight

                if evidence.Stance == "supports" then

                    supportWeight =
                        supportWeight + impact

                elseif evidence.Stance == "contradicts" then

                    contradictionWeight =
                        contradictionWeight + impact
                end

                evidenceCount = evidenceCount + 1
            end

            --------------------------------------------------
            -- PRIOR
            --------------------------------------------------

            local priorConfidence =
                NormalizeConfidence(
                    claim.PriorConfidence,
                    0.5
                )

            local priorWeight =
                NormalizeWeight(
                    claim.PriorWeight,
                    2
                )

            --------------------------------------------------
            -- WEIGHTED BELIEF CALCULATION
            --------------------------------------------------

            local positiveWeight =
                priorConfidence * priorWeight +
                supportWeight

            local negativeWeight =
                (1 - priorConfidence) * priorWeight +
                contradictionWeight

            local totalWeight =
                positiveWeight + negativeWeight

            local confidence = priorConfidence

            if totalWeight > 0 then

                confidence =
                    positiveWeight / totalWeight
            end

            --------------------------------------------------
            -- THRESHOLDS
            --------------------------------------------------

            local believedThreshold =
                NormalizeConfidence(
                    claim.BelievedThreshold,
                    CONFIG.KnowledgeBelievedThreshold
                )

            local disbelievedThreshold =
                NormalizeConfidence(
                    claim.DisbelievedThreshold,
                    CONFIG.KnowledgeDisbelievedThreshold
                )

            if disbelievedThreshold >= believedThreshold then

                believedThreshold = 0.70

                disbelievedThreshold = 0.30
            end

            --------------------------------------------------
            -- UPDATE CLAIM
            --------------------------------------------------

            local newStatus =
                GetClaimStatus(
                    confidence,
                    believedThreshold,
                    disbelievedThreshold
                )

            local changed =
                claim.Confidence ~= confidence or
                claim.Status ~= newStatus or
                claim.EvidenceCount ~= evidenceCount or
                claim.SupportWeight ~= supportWeight or
                claim.ContradictionWeight ~= contradictionWeight

            claim.Confidence = confidence

            claim.Status = newStatus

            claim.EvidenceCount =
                evidenceCount

            claim.SupportWeight =
                supportWeight

            claim.ContradictionWeight =
                contradictionWeight

            claim.LastRecalculated = now

            if changed or removed > 0 then

                claim.UpdatedAt = now

                state.LastUpdated = now
            end

            state.Statistics.Recalculations =
                state.Statistics.Recalculations + 1

            --------------------------------------------------
            -- SYNCHRONIZE MEMORY
            --------------------------------------------------

            if changed or removed > 0 then

                SyncClaimToMemory(
                    bot,
                    claim
                )
            end

            return true, removed
        end

        --------------------------------------------------
        -- CREATE CLAIM
        --------------------------------------------------

        function API.CreateClaim(
            bot,
            claimID,
            subject,
            predicate,
            value,
            options
        )
            if CONFIG.KnowledgeEnabled == false then
                return false
            end

            if not IsValid(bot) or
                subject == nil or
                value == nil then

                return false
            end

            claimID =
                NormalizeIdentifier(claimID)

            predicate =
                NormalizeIdentifier(predicate)

            if not claimID or not predicate then
                return false
            end

            options =
                istable(options) and options or {}

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return false
            end

            if knowledge.Claims[claimID] then

                Log(
                    "Duplicate claim rejected: " ..
                    claimID
                )

                return false
            end

            local now = CurTime()

            local priorConfidence =
                NormalizeConfidence(
                    options.PriorConfidence,
                    CONFIG.KnowledgeDefaultPriorConfidence
                )

            local priorWeight =
                NormalizeWeight(
                    options.PriorWeight,
                    CONFIG.KnowledgeDefaultPriorWeight
                )

            local expiresAt =
                GetExpirationTime(
                    options,
                    CONFIG.KnowledgeClaimLifetime
                )

            local believedThreshold =
                NormalizeConfidence(
                    options.BelievedThreshold,
                    CONFIG.KnowledgeBelievedThreshold
                )

            local disbelievedThreshold =
                NormalizeConfidence(
                    options.DisbelievedThreshold,
                    CONFIG.KnowledgeDisbelievedThreshold
                )

            if disbelievedThreshold >= believedThreshold then

                believedThreshold = 0.70

                disbelievedThreshold = 0.30
            end

            local claim = {

                ID = claimID,

                Subject = subject,

                Predicate = predicate,

                Value = value,

                Description = options.Description,

                Category = options.Category,

                Source = options.Source or "unknown",

                Tags = istable(options.Tags) and
                    table.Copy(options.Tags) or
                    {},

                CreatedAt = now,

                UpdatedAt = now,

                LastRecalculated = now,

                ExpiresAt = expiresAt,

                PriorConfidence = priorConfidence,

                PriorWeight = priorWeight,

                Confidence = priorConfidence,

                BelievedThreshold = believedThreshold,

                DisbelievedThreshold = disbelievedThreshold,

                Status =
                    GetClaimStatus(
                        priorConfidence,
                        believedThreshold,
                        disbelievedThreshold
                    ),

                Evidence = {},

                EvidenceCount = 0,

                SupportWeight = 0,

                ContradictionWeight = 0
            }

            knowledge.Claims[claimID] = claim

            knowledge.Statistics.ClaimsCreated =
                knowledge.Statistics.ClaimsCreated + 1

            knowledge.LastUpdated = now

            SyncClaimToMemory(
                bot,
                claim
            )

            return true, claim
        end

        --------------------------------------------------
        -- FORGET CLAIM
        --------------------------------------------------

        function API.ForgetClaim(
            bot,
            claimID
        )
            claimID =
                NormalizeIdentifier(claimID)

            if not claimID then
                return false
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return false
            end

            local claim =
                knowledge.Claims[claimID]

            if not claim then
                return false
            end

            knowledge.Claims[claimID] = nil

            knowledge.Statistics.ClaimsForgotten =
                knowledge.Statistics.ClaimsForgotten + 1

            knowledge.LastUpdated = CurTime()

            RemoveClaimFromMemory(
                bot,
                claim
            )

            return true
        end

        --------------------------------------------------
        -- GET CLAIM
        --------------------------------------------------

        function API.GetClaim(
            bot,
            claimID
        )
            claimID =
                NormalizeIdentifier(claimID)

            if not claimID then
                return nil
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return nil
            end

            local claim =
                knowledge.Claims[claimID]

            if not claim then
                return nil
            end

            local now = CurTime()

            local expiresAt =
                tonumber(claim.ExpiresAt)

            if expiresAt and now >= expiresAt then

                API.ForgetClaim(
                    bot,
                    claimID
                )

                return nil
            end

            RecalculateClaim(
                bot,
                knowledge,
                claim,
                now
            )

            return claim
        end

        --------------------------------------------------
        -- GET BELIEF
        --------------------------------------------------

        -- Returns:
        --   value, confidence, status, claim

        function API.GetBelief(
            bot,
            claimID
        )
            local claim =
                API.GetClaim(
                    bot,
                    claimID
                )

            if not claim then
                return nil, nil, nil, nil
            end

            return
                claim.Value,
                claim.Confidence,
                claim.Status,
                claim
        end

        --------------------------------------------------
        -- GET CLAIMS
        --------------------------------------------------

        function API.GetClaims(
            bot,
            subject,
            predicate
        )
            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return nil
            end

            local normalizedPredicate =
                predicate and
                NormalizeIdentifier(predicate) or
                nil

            local results = {}

            local expiredClaims = {}

            local now = CurTime()

            for claimID, claim in pairs(
                knowledge.Claims
            ) do

                local expiresAt =
                    tonumber(claim.ExpiresAt)

                if expiresAt and now >= expiresAt then

                    expiredClaims[#expiredClaims + 1] =
                        claimID

                    continue
                end

                if subject ~= nil and
                    claim.Subject ~= subject then

                    continue
                end

                if normalizedPredicate and
                    claim.Predicate ~= normalizedPredicate then

                    continue
                end

                RecalculateClaim(
                    bot,
                    knowledge,
                    claim,
                    now
                )

                results[#results + 1] = claim
            end

            for _, claimID in ipairs(expiredClaims) do

                API.ForgetClaim(
                    bot,
                    claimID
                )
            end

            table.sort(results, function(a, b)

                if a.Confidence == b.Confidence then
                    return a.ID < b.ID
                end

                return a.Confidence > b.Confidence
            end)

            return results
        end

        --------------------------------------------------
        -- FIND CLAIM
        --------------------------------------------------

        function API.FindClaim(
            bot,
            subject,
            predicate,
            value
        )
            if subject == nil or
                not isstring(predicate) then

                return nil
            end

            local claims =
                API.GetClaims(
                    bot,
                    subject,
                    predicate
                )

            if not claims then
                return nil
            end

            for _, claim in ipairs(claims) do

                if value == nil or claim.Value == value then
                    return claim
                end
            end

            return nil
        end

        --------------------------------------------------
        -- ADD EVIDENCE
        --------------------------------------------------

        function API.AddEvidence(
            bot,
            claimID,
            evidenceID,
            stance,
            options
        )
            if CONFIG.KnowledgeEnabled == false then
                return false
            end

            claimID =
                NormalizeIdentifier(claimID)

            evidenceID =
                NormalizeIdentifier(evidenceID)

            stance =
                NormalizeStance(stance)

            if not claimID or
                not evidenceID or
                not stance then

                return false
            end

            options =
                istable(options) and options or {}

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return false
            end

            local claim =
                API.GetClaim(
                    bot,
                    claimID
                )

            if not claim then
                return false
            end

            if claim.Evidence[evidenceID] then
                return false
            end

            --------------------------------------------------
            -- EVIDENCE LIMIT
            --------------------------------------------------

            local maximum =
                tonumber(CONFIG.KnowledgeMaxEvidencePerClaim) or 32

            maximum = math.max(
                math.floor(maximum),
                1
            )

            local evidenceCount =
                table.Count(claim.Evidence)

            if evidenceCount >= maximum then

                local oldestID = nil

                local oldestTime = math.huge

                for currentID, evidence in pairs(
                    claim.Evidence
                ) do

                    local createdAt =
                        tonumber(evidence.CreatedAt) or 0

                    if createdAt < oldestTime then

                        oldestTime = createdAt

                        oldestID = currentID
                    end
                end

                if oldestID then

                    claim.Evidence[oldestID] = nil

                    knowledge.Statistics.EvidenceRemoved =
                        knowledge.Statistics.EvidenceRemoved + 1
                end
            end

            --------------------------------------------------
            -- EVIDENCE EXPIRATION
            --------------------------------------------------

            local expiresAt =
                GetExpirationTime(
                    options,
                    CONFIG.KnowledgeEvidenceLifetime
                )

            --------------------------------------------------
            -- CREATE EVIDENCE
            --------------------------------------------------

            local evidence = {

                ID = evidenceID,

                Stance = stance,

                Strength = NormalizeConfidence(
                    options.Strength,
                    1
                ),

                Weight = NormalizeWeight(
                    options.Weight,
                    1
                ),

                Source = options.Source or "unknown",

                Details = options.Details,

                Reference = options.Reference,

                CreatedAt = CurTime(),

                ExpiresAt = expiresAt
            }

            claim.Evidence[evidenceID] = evidence

            claim.LastEvidenceAt = CurTime()

            knowledge.Statistics.EvidenceAdded =
                knowledge.Statistics.EvidenceAdded + 1

            RecalculateClaim(
                bot,
                knowledge,
                claim,
                CurTime()
            )

            return true, evidence
        end

        --------------------------------------------------
        -- GET EVIDENCE
        --------------------------------------------------

        function API.GetEvidence(
            bot,
            claimID,
            evidenceID
        )
            claimID =
                NormalizeIdentifier(claimID)

            evidenceID =
                NormalizeIdentifier(evidenceID)

            if not claimID or not evidenceID then
                return nil
            end

            local claim =
                API.GetClaim(
                    bot,
                    claimID
                )

            if not claim then
                return nil
            end

            return claim.Evidence[evidenceID]
        end

        --------------------------------------------------
        -- REMOVE EVIDENCE
        --------------------------------------------------

        function API.RemoveEvidence(
            bot,
            claimID,
            evidenceID
        )
            claimID =
                NormalizeIdentifier(claimID)

            evidenceID =
                NormalizeIdentifier(evidenceID)

            if not claimID or not evidenceID then
                return false
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return false
            end

            local claim =
                API.GetClaim(
                    bot,
                    claimID
                )

            if not claim or
                not claim.Evidence[evidenceID] then

                return false
            end

            claim.Evidence[evidenceID] = nil

            knowledge.Statistics.EvidenceRemoved =
                knowledge.Statistics.EvidenceRemoved + 1

            RecalculateClaim(
                bot,
                knowledge,
                claim,
                CurTime()
            )

            return true
        end

        --------------------------------------------------
        -- WITHDRAW EVIDENCE ALIAS
        --------------------------------------------------

        API.WithdrawEvidence =
            API.RemoveEvidence

        --------------------------------------------------
        -- CHANGE CLAIM PRIOR
        --------------------------------------------------

        function API.SetPrior(
            bot,
            claimID,
            confidence,
            weight
        )
            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return false
            end

            local claim =
                API.GetClaim(
                    bot,
                    claimID
                )

            if not claim then
                return false
            end

            if confidence ~= nil then

                claim.PriorConfidence =
                    NormalizeConfidence(
                        confidence,
                        claim.PriorConfidence
                    )
            end

            if weight ~= nil then

                claim.PriorWeight =
                    NormalizeWeight(
                        weight,
                        claim.PriorWeight
                    )
            end

            claim.UpdatedAt = CurTime()

            knowledge.LastUpdated = CurTime()

            RecalculateClaim(
                bot,
                knowledge,
                claim,
                CurTime()
            )

            SyncClaimToMemory(
                bot,
                claim
            )

            return true
        end

        --------------------------------------------------
        -- PUBLIC RECALCULATION
        --------------------------------------------------

        function API.Recalculate(
            bot,
            claimID,
            now
        )
            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return false
            end

            local claim =
                knowledge.Claims[
                    NormalizeIdentifier(claimID)
                ]

            if not claim then
                return false
            end

            return RecalculateClaim(
                bot,
                knowledge,
                claim,
                now or CurTime()
            )
        end

        --------------------------------------------------
        -- FORGET ALL CLAIMS ABOUT SUBJECT
        --------------------------------------------------

        function API.ForgetSubject(
            bot,
            subject
        )
            if subject == nil then
                return 0
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return 0
            end

            local removed = 0

            for claimID, claim in pairs(
                knowledge.Claims
            ) do

                if claim.Subject ~= subject then
                    continue
                end

                knowledge.Claims[claimID] = nil

                RemoveClaimFromMemory(
                    bot,
                    claim
                )

                removed = removed + 1
            end

            knowledge.Statistics.ClaimsForgotten =
                knowledge.Statistics.ClaimsForgotten + removed

            knowledge.LastUpdated = CurTime()

            return removed
        end

        --------------------------------------------------
        -- CLEAR KNOWLEDGE
        --------------------------------------------------

        function API.Clear(
            bot,
            state
        )
            local knowledge =
                API.EnsureState(
                    bot,
                    state
                )

            if not knowledge then
                return false
            end

            local claimIDs = {}

            for claimID in pairs(
                knowledge.Claims
            ) do

                claimIDs[#claimIDs + 1] = claimID
            end

            for _, claimID in ipairs(claimIDs) do

                API.ForgetClaim(
                    bot,
                    claimID
                )
            end

            return true
        end

        --------------------------------------------------
        -- PRUNE KNOWLEDGE
        --------------------------------------------------

        function API.Prune(
            bot,
            state,
            now
        )
            local knowledge =
                API.EnsureState(
                    bot,
                    state
                )

            if not knowledge then
                return 0, 0
            end

            now = tonumber(now) or CurTime()

            local removedClaims = 0

            local removedEvidence = 0

            for claimID, claim in pairs(
                knowledge.Claims
            ) do

                --------------------------------------------------
                -- INVALID SUBJECT
                --------------------------------------------------

                if IsInvalidEntityReference(claim.Subject) then

                    knowledge.Claims[claimID] = nil

                    RemoveClaimFromMemory(
                        bot,
                        claim
                    )

                    removedClaims = removedClaims + 1

                    knowledge.Statistics.InvalidReferencesRemoved =
                        knowledge.Statistics.InvalidReferencesRemoved + 1

                    continue
                end

                --------------------------------------------------
                -- CLAIM EXPIRATION
                --------------------------------------------------

                local expiresAt =
                    tonumber(claim.ExpiresAt)

                if expiresAt and now >= expiresAt then

                    knowledge.Claims[claimID] = nil

                    RemoveClaimFromMemory(
                        bot,
                        claim
                    )

                    removedClaims = removedClaims + 1

                    knowledge.Statistics.ClaimsExpired =
                        knowledge.Statistics.ClaimsExpired + 1

                    continue
                end

                --------------------------------------------------
                -- EVIDENCE EXPIRATION
                --------------------------------------------------

                local _, removed =
                    RecalculateClaim(
                        bot,
                        knowledge,
                        claim,
                        now
                    )

                removedEvidence =
                    removedEvidence + removed
            end

            if removedClaims > 0 then

                knowledge.Statistics.ClaimsForgotten =
                    knowledge.Statistics.ClaimsForgotten + removedClaims
            end

            return removedClaims, removedEvidence
        end

        --------------------------------------------------
        -- KNOWLEDGE STATUS
        --------------------------------------------------

        function API.GetStatus(bot)

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return nil
            end

            API.Prune(
                bot,
                framework.GetBotState(bot),
                CurTime()
            )

            local status = {

                Version = API.Version,

                SchemaVersion = knowledge.SchemaVersion,

                ClaimCount = 0,

                EvidenceCount = 0,

                BelievedCount = 0,

                DisbelievedCount = 0,

                UncertainCount = 0,

                Statistics = knowledge.Statistics,

                LastUpdated = knowledge.LastUpdated
            }

            for _, claim in pairs(
                knowledge.Claims
            ) do

                status.ClaimCount =
                    status.ClaimCount + 1

                status.EvidenceCount =
                    status.EvidenceCount +
                    table.Count(claim.Evidence)

                if claim.Status == "believed" then

                    status.BelievedCount =
                        status.BelievedCount + 1

                elseif claim.Status == "disbelieved" then

                    status.DisbelievedCount =
                        status.DisbelievedCount + 1

                else

                    status.UncertainCount =
                        status.UncertainCount + 1
                end
            end

            return status
        end

        --------------------------------------------------
        -- PRINT KNOWLEDGE STATUS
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

                output("Knowledge: unavailable")

                return
            end

            output(
                "Knowledge version: " ..
                tostring(status.Version)
            )

            output(
                "Knowledge schema: " ..
                tostring(status.SchemaVersion)
            )

            output(
                "Claims: " ..
                tostring(status.ClaimCount)
            )

            output(
                "Evidence: " ..
                tostring(status.EvidenceCount)
            )

            output(
                "Believed: " ..
                tostring(status.BelievedCount)
            )

            output(
                "Disbelieved: " ..
                tostring(status.DisbelievedCount)
            )

            output(
                "Uncertain: " ..
                tostring(status.UncertainCount)
            )

            output(
                "Evidence added: " ..
                tostring(status.Statistics.EvidenceAdded)
            )

            output(
                "Evidence expired: " ..
                tostring(status.Statistics.EvidenceExpired)
            )

            output(
                "Claims expired: " ..
                tostring(status.Statistics.ClaimsExpired)
            )

            output(
                "Memory sync failures: " ..
                tostring(status.Statistics.MemorySyncFailures)
            )
        end

        --------------------------------------------------
        -- SELF-TEST
        --------------------------------------------------

        function API.RunSelfTest(bot)

            if not IsValid(bot) then
                return false, "Invalid bot."
            end

            local claimID =
                "__zcai_knowledge_test_" ..
                tostring(bot:EntIndex()) ..
                "_" ..
                tostring(CurTime())

            local subject =
                "__zcai_knowledge_selftest"

            local memoryKey =
                GetMemoryFactKey(claimID)

            local results = {}

            local function Check(name, passed)

                results[#results + 1] = {

                    Name = name,

                    Passed = passed == true
                }
            end

            local function Near(a, b)

                return isnumber(a) and
                    math.abs(a - b) < 0.0001
            end

            local success, errorMessage = pcall(function()

                --------------------------------------------------
                -- CREATE CLAIM
                --------------------------------------------------

                local created =
                    API.CreateClaim(
                        bot,
                        claimID,
                        subject,
                        "self_test_belief",
                        "test_value",
                        {

                            PriorConfidence = 0.5,

                            PriorWeight = 2,

                            Source = "self_test"
                        }
                    )

                Check(
                    "Create claim",
                    created
                )

                local claim =
                    API.GetClaim(
                        bot,
                        claimID
                    )

                Check(
                    "Initial confidence",
                    claim and Near(claim.Confidence, 0.5)
                )

                --------------------------------------------------
                -- SUPPORTING EVIDENCE
                --------------------------------------------------

                local addedSupport =
                    API.AddEvidence(
                        bot,
                        claimID,
                        "support_test",
                        "supports",
                        {

                            Strength = 1,

                            Weight = 1,

                            Source = "self_test"
                        }
                    )

                Check(
                    "Add supporting evidence",
                    addedSupport
                )

                claim =
                    API.GetClaim(
                        bot,
                        claimID
                    )

                Check(
                    "Supporting evidence raises confidence",
                    claim and Near(
                        claim.Confidence,
                        2 / 3
                    )
                )

                --------------------------------------------------
                -- CONTRADICTING EVIDENCE
                --------------------------------------------------

                local addedContradiction =
                    API.AddEvidence(
                        bot,
                        claimID,
                        "contradiction_test",
                        "contradicts",
                        {

                            Strength = 1,

                            Weight = 1,

                            Source = "self_test"
                        }
                    )

                Check(
                    "Add contradicting evidence",
                    addedContradiction
                )

                claim =
                    API.GetClaim(
                        bot,
                        claimID
                    )

                Check(
                    "Contradicting evidence lowers confidence",
                    claim and Near(
                        claim.Confidence,
                        0.5
                    )
                )

                --------------------------------------------------
                -- EVIDENCE REMOVAL
                --------------------------------------------------

                local removed =
                    API.RemoveEvidence(
                        bot,
                        claimID,
                        "contradiction_test"
                    )

                Check(
                    "Remove evidence",
                    removed
                )

                claim =
                    API.GetClaim(
                        bot,
                        claimID
                    )

                Check(
                    "Confidence recalculated after removal",
                    claim and Near(
                        claim.Confidence,
                        2 / 3
                    )
                )

                --------------------------------------------------
                -- EXPIRATION
                --------------------------------------------------

                local expiresAt =
                    CurTime() + 1

                local addedExpiringEvidence =
                    API.AddEvidence(
                        bot,
                        claimID,
                        "expiring_test",
                        "contradicts",
                        {

                            Strength = 1,

                            Weight = 1,

                            Source = "self_test",

                            ExpiresAt = expiresAt
                        }
                    )

                Check(
                    "Add expiring evidence",
                    addedExpiringEvidence
                )

                API.Recalculate(
                    bot,
                    claimID,
                    expiresAt + 1
                )

                local expiredEvidence =
                    API.GetEvidence(
                        bot,
                        claimID,
                        "expiring_test"
                    )

                Check(
                    "Expired evidence removed",
                    expiredEvidence == nil
                )

                claim =
                    API.GetClaim(
                        bot,
                        claimID
                    )

                Check(
                    "Confidence restored after expiration",
                    claim and Near(
                        claim.Confidence,
                        2 / 3
                    )
                )

                --------------------------------------------------
                -- GENERIC MEMORY SYNCHRONIZATION
                --------------------------------------------------

                local snapshot =
                    Memory.GetFact(
                        bot,
                        subject,
                        memoryKey
                    )

                Check(
                    "Belief snapshot stored in memory",
                    istable(snapshot) and
                    snapshot.ClaimID == claimID and
                    Near(snapshot.Confidence, 2 / 3)
                )

                --------------------------------------------------
                -- FORGET CLAIM
                --------------------------------------------------

                local forgotten =
                    API.ForgetClaim(
                        bot,
                        claimID
                    )

                Check(
                    "Forget claim",
                    forgotten
                )

                local remainingClaim =
                    API.GetClaim(
                        bot,
                        claimID
                    )

                local remainingFact =
                    Memory.GetFact(
                        bot,
                        subject,
                        memoryKey
                    )

                Check(
                    "Claim removed",
                    remainingClaim == nil
                )

                Check(
                    "Memory snapshot removed",
                    remainingFact == nil
                )
            end)

            --------------------------------------------------
            -- CLEANUP AFTER TEST FAILURE
            --------------------------------------------------

            pcall(function()

                API.ForgetClaim(
                    bot,
                    claimID
                )
            end)

            if not success then

                return false, tostring(errorMessage), results
            end

            --------------------------------------------------
            -- RESULT
            --------------------------------------------------

            local passed = 0

            local failed = 0

            for _, result in ipairs(results) do

                if result.Passed then

                    passed = passed + 1

                else

                    failed = failed + 1
                end
            end

            return failed == 0, {

                Passed = passed,

                Failed = failed,

                Total = #results,

                Results = results
            }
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

            -- Generic knowledge persists across lives.
            -- Individual game modes may reset their
            -- own game-specific knowledge separately.

            API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            -- Knowledge is not automatically erased on death.

            API.EnsureState(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            if CONFIG.KnowledgeEnabled == false then
                return
            end

            local knowledge =
                API.EnsureState(
                    bot,
                    state
                )

            if not knowledge then
                return
            end

            local now = CurTime()

            local interval =
                tonumber(CONFIG.KnowledgePruneInterval) or 1

            interval = math.max(interval, 0.1)

            if now < (knowledge.NextPrune or 0) then
                return
            end

            API.Prune(
                bot,
                state,
                now
            )

            knowledge.NextPrune =
                now + interval
        end

        --------------------------------------------------
        -- CONTEXT PROVIDER
        --------------------------------------------------

        local providerRegistered =
            framework.RegisterContextProvider(
                "knowledge",
                {

                    Priority = 50,

                    Build = function(
                        provider,
                        bot,
                        state,
                        baseContext,
                        framework
                    )
                        if not istable(state) or
                            not istable(state.knowledge) then

                            return nil
                        end

                        return {

                            Knowledge = state.knowledge,

                            Beliefs = state.knowledge.Claims
                        }
                    end
                }
            )

        if not providerRegistered then

            Log(
                "Failed to register standardized knowledge context."
            )

            return false
        end

        --------------------------------------------------
        -- KNOWLEDGE DIAGNOSTIC COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_knowledge",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== ZCAI KNOWLEDGE ==========")

                Log(
                    "Enabled: " ..
                    tostring(CONFIG.KnowledgeEnabled)
                )

                Log(
                    "Believed threshold: " ..
                    tostring(CONFIG.KnowledgeBelievedThreshold)
                )

                Log(
                    "Disbelieved threshold: " ..
                    tostring(CONFIG.KnowledgeDisbelievedThreshold)
                )

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    Log("-----------------------------------")

                    Log(
                        "Bot: " ..
                        bot:Nick()
                    )

                    API.PrintStatus(
                        bot,
                        state,
                        Log
                    )

                    local claims =
                        API.GetClaims(bot)

                    for index, claim in ipairs(claims or {}) do

                        if index > 12 then

                            Log("Additional claims omitted.")

                            break
                        end

                        Log(
                            "  [" ..
                            claim.Status ..
                            "] " ..
                            claim.ID ..
                            " | " ..
                            claim.Predicate ..
                            " = " ..
                            tostring(claim.Value) ..
                            " | Confidence: " ..
                            string.format(
                                "%.3f",
                                claim.Confidence
                            ) ..
                            " | Evidence: " ..
                            tostring(claim.EvidenceCount)
                        )
                    end
                end

                Log("====================================")
            end
        )

        --------------------------------------------------
        -- KNOWLEDGE SELF-TEST COMMAND
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_knowledge_test",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("======= KNOWLEDGE SELF-TEST =======")

                local tested = 0

                local passedBots = 0

                local failedBots = 0

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    tested = tested + 1

                    local success, report =
                        API.RunSelfTest(bot)

                    Log("----------------------------------")

                    Log(
                        "Bot: " ..
                        bot:Nick()
                    )

                    if success then

                        passedBots = passedBots + 1

                        Log("Result: PASS")

                    else

                        failedBots = failedBots + 1

                        Log("Result: FAIL")
                    end

                    if istable(report) then

                        Log(
                            "Passed: " ..
                            tostring(report.Passed)
                        )

                        Log(
                            "Failed: " ..
                            tostring(report.Failed)
                        )

                        for _, result in ipairs(
                            report.Results or {}
                        ) do

                            Log(
                                "  " ..
                                tostring(result.Passed and "PASS" or "FAIL") ..
                                " | " ..
                                result.Name
                            )
                        end

                    else

                        Log(
                            "Error: " ..
                            tostring(report)
                        )
                    end
                end

                Log("----------------------------------")

                Log(
                    "Tested bots: " ..
                    tested
                )

                Log(
                    "Passed bots: " ..
                    passedBots
                )

                Log(
                    "Failed bots: " ..
                    failedBots
                )

                Log("==================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        Log(
            "Generic knowledge and belief system initialized."
        )

        Log(
            "Evidence support and contradiction enabled."
        )

        Log(
            "Confidence recalculation enabled."
        )

        Log(
            "Generic memory synchronization enabled."
        )

        Log(
            "Standardized knowledge context registered."
        )

        Log(
            "No gamemode dependencies."
        )

        return true
    end
})