--[[
    ZCAI - Generic Visual Evidence Integration
    Version: 1.0.0

    Responsibilities:
      - Consume completed generic perception scans
      - Validate observations against line of sight and field of view
      - Detect new visual-contact episodes
      - Create short-lived generic knowledge claims
      - Submit visual evidence through the generic evidence API
      - Avoid repeated evidence from consecutive perception scans
      - Expose diagnostics and an end-to-end synthetic test

    This module is gamemode-independent.

    It does not:
      - Interpret roles, teams, or allegiances
      - Infer hostile or friendly intent
      - Treat a visual observation as proof of unrelated behavior
      - Modify perception, locomotion, or Homicide-specific knowledge

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("visual_evidence", {

    Priority = 48,

    Dependencies = {
        "bot_management",
        "perception",
        "knowledge",
        "evidence"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        local Perception = framework.Perception

        local Knowledge = framework.Knowledge

        local Evidence = framework.Evidence

        --------------------------------------------------
        -- DEPENDENCY VALIDATION
        --------------------------------------------------

        if not istable(Perception) or
            not isfunction(Perception.GetState) then

            framework.Log(
                "[VISUAL EVIDENCE] Perception API unavailable."
            )

            return false
        end

        if not istable(Knowledge) or
            not isfunction(Knowledge.CreateClaim) or
            not isfunction(Knowledge.GetClaim) or
            not isfunction(Knowledge.ForgetClaim) then

            framework.Log(
                "[VISUAL EVIDENCE] Knowledge API unavailable."
            )

            return false
        end

        if not istable(Evidence) or
            not isfunction(Evidence.Submit) or
            not isfunction(Evidence.GetRecord) or
            not isfunction(Evidence.Withdraw) then

            framework.Log(
                "[VISUAL EVIDENCE] Evidence API unavailable."
            )

            return false
        end

        if not Evidence.GetSource("visual") then

            framework.Log(
                "[VISUAL EVIDENCE] Built-in visual source is not registered."
            )

            return false
        end

        --------------------------------------------------
        -- CONFIGURATION
        --------------------------------------------------

        if CONFIG.VisualEvidenceEnabled == nil then
            CONFIG.VisualEvidenceEnabled = true
        end

        if CONFIG.VisualEvidenceReacquisitionGap == nil then
            CONFIG.VisualEvidenceReacquisitionGap = 3
        end

        if CONFIG.VisualEvidenceContactRetention == nil then
            CONFIG.VisualEvidenceContactRetention = 30
        end

        if CONFIG.VisualEvidenceClaimLifetime == nil then
            CONFIG.VisualEvidenceClaimLifetime = 30
        end

        if CONFIG.VisualEvidenceLifetime == nil then
            CONFIG.VisualEvidenceLifetime = 20
        end

        if CONFIG.VisualEvidenceRetryInterval == nil then
            CONFIG.VisualEvidenceRetryInterval = 1
        end

        if CONFIG.VisualEvidenceFOVDot == nil then
            -- Approximately a 140-degree full field of view.
            CONFIG.VisualEvidenceFOVDot = 0.34
        end

        --------------------------------------------------
        -- FRAMEWORK API
        --------------------------------------------------

        framework.VisualEvidence = {}

        local API = framework.VisualEvidence

        framework.VisualEvidenceSequence =
            math.max(
                math.floor(
                    tonumber(framework.VisualEvidenceSequence) or 0
                ),
                0
            )

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[VISUAL EVIDENCE] " ..
                tostring(message)
            )
        end

        --------------------------------------------------
        -- HELPERS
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

        local function CountEntries(values)

            if not istable(values) then
                return 0
            end

            local count = 0

            for _ in pairs(values) do
                count = count + 1
            end

            return count
        end

        local function NextSerial()

            framework.VisualEvidenceSequence =
                framework.VisualEvidenceSequence + 1

            return framework.VisualEvidenceSequence
        end

        local function GetObservationPosition(observation)

            if not istable(observation) then
                return nil
            end

            if isvector(observation.Position) then
                return observation.Position
            end

            return nil
        end

        --------------------------------------------------
        -- CREATE BOT STATE
        --------------------------------------------------

        function API.CreateState()

            return {

                Schema = 1,

                Contacts = {},

                LastProcessedScan = 0,

                LastEventAt = 0,

                LastEntityIndex = nil,

                LastClaimID = nil,

                LastEventID = nil,

                Statistics = {

                    ScansProcessed = 0,

                    VisibleEntitiesEvaluated = 0,

                    EventsDetected = 0,

                    ClaimsCreated = 0,

                    EvidenceAccepted = 0,

                    DuplicateEvents = 0,

                    SubmissionFailures = 0,

                    RejectedOutsideFOV = 0,

                    RejectedWithoutLineOfSight = 0,

                    ContactsPruned = 0
                }
            }
        end

        --------------------------------------------------
        -- ENSURE BOT STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or
                not istable(state) then

                return nil
            end

            if not istable(state.visualEvidence) or
                state.visualEvidence.Schema ~= 1 then

                state.visualEvidence =
                    API.CreateState()
            end

            return state.visualEvidence
        end

        --------------------------------------------------
        -- GET BOT STATE
        --------------------------------------------------

        function API.GetState(bot)

            if not IsValid(bot) or
                not isfunction(framework.GetBotState) then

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
        -- RESET CONTACT TRACKING
        --
        -- Statistics are retained unless a full reset is
        -- explicitly requested. Knowledge claims remain
        -- managed by the generic Knowledge module.
        --------------------------------------------------

        function API.ResetContacts(bot, state)

            if not IsValid(bot) then
                return false
            end

            state = state or framework.GetBotState(bot)

            if not state then
                return false
            end

            local visual =
                API.EnsureState(
                    bot,
                    state
                )

            if not visual then
                return false
            end

            visual.Contacts = {}

            visual.LastProcessedScan = 0

            return true
        end

        --------------------------------------------------
        -- FIELD OF VIEW VALIDATION
        --
        -- Perception's visibility test confirms line of
        -- sight, but it does not check the bot's view cone.
        -- This additional check prevents evidence from
        -- being generated for entities merely visible
        -- around a corner of the bot's view direction.
        --------------------------------------------------

        local function PassesFieldOfView(
            bot,
            observation
        )
            if not IsValid(bot) then
                return false, "invalid_bot"
            end

            local targetPosition =
                GetObservationPosition(observation)

            if not targetPosition then
                return false, "missing_position"
            end

            local success, passes, dot = pcall(function()

                local eyePosition =
                    bot:EyePos()

                local eyeAngles =
                    bot:EyeAngles()

                local forward =
                    eyeAngles:Forward()

                local direction =
                    targetPosition - eyePosition

                if direction:LengthSqr() <= 0.0001 then
                    return true, 1
                end

                direction:Normalize()

                local viewDot =
                    forward:Dot(direction)

                local threshold = Clamp(
                    CONFIG.VisualEvidenceFOVDot,
                    -1,
                    1
                )

                return viewDot >= threshold, viewDot
            end)

            if not success then
                return false, "view_validation_error"
            end

            return passes == true, dot
        end

        --------------------------------------------------
        -- VALIDATE VISUAL OBSERVATION
        --------------------------------------------------

        function API.ValidateObservation(
            bot,
            observation
        )
            if not IsValid(bot) then
                return false, "invalid_bot"
            end

            if not istable(observation) then
                return false, "invalid_observation"
            end

            if observation.Visible ~= true then
                return false, "not_visible"
            end

            if CONFIG.PerceptionLineOfSight == false then
                return false, "line_of_sight_disabled"
            end

            local passesFOV, fovResult =
                PassesFieldOfView(
                    bot,
                    observation
                )

            if not passesFOV then
                return false, "outside_field_of_view"
            end

            return true, fovResult
        end

        --------------------------------------------------
        -- BUILD CLAIM AND EVENT IDENTIFIERS
        --------------------------------------------------

        local function BuildIdentifiers(
            entity,
            serial
        )
            local entityIndex =
                entity:EntIndex()

            local claimID =
                "visual_observation_" ..
                tostring(entityIndex) ..
                "_" ..
                tostring(serial)

            local eventID =
                "visual_contact_" ..
                tostring(entityIndex) ..
                "_" ..
                tostring(serial)

            return claimID, eventID, entityIndex
        end

        --------------------------------------------------
        -- CREATE GENERIC VISUAL OBSERVATION CLAIM
        --------------------------------------------------

        local function EnsureVisualClaim(
            bot,
            entity,
            observation,
            contact,
            now
        )
            local existing =
                Knowledge.GetClaim(
                    bot,
                    contact.ClaimID
                )

            if existing then

                if existing.Subject == entity then
                    return true, existing, false
                end

                -- A serial collision should not attach
                -- evidence to a claim about another entity.
                Knowledge.ForgetClaim(
                    bot,
                    contact.ClaimID
                )
            end

            local claimLifetime = math.max(
                tonumber(CONFIG.VisualEvidenceClaimLifetime) or 30,
                1
            )

            local success, claim =
                Knowledge.CreateClaim(
                    bot,
                    contact.ClaimID,
                    entity,
                    "visually_observed",
                    true,
                    {
                        Source = "perception",

                        Category = "observation",

                        Description =
                            "This bot visually observed the subject during a visual-contact episode.",

                        PriorConfidence = 0.5,

                        PriorWeight = 0.5,

                        ExpiresAt =
                            now + claimLifetime,

                        Tags = {
                            "visual",
                            "observation",
                            "perception"
                        }
                    }
                )

            if not success then
                return false, "claim_creation_failed", false
            end

            return true, claim, true
        end

        --------------------------------------------------
        -- SUBMIT A VISUAL OBSERVATION
        --------------------------------------------------

        function API.SubmitObservation(
            bot,
            entity,
            observation,
            contact,
            now,
            validationResult
        )
            if not IsValid(bot) or
                not IsValid(entity) or
                not istable(observation) or
                not istable(contact) then

                return false, "invalid_arguments"
            end

            now = tonumber(now) or CurTime()

            if not isnumber(validationResult) then

                local valid, reason =
                    API.ValidateObservation(
                        bot,
                        observation
                    )

                if not valid then
                    return false, reason
                end

                validationResult = reason
            end

            if not contact.ClaimID or
                not contact.EventID then

                return false, "missing_event_identifiers"
            end

            contact.LastAttemptAt =
                contact.LastAttemptAt or 0

            local retryInterval = math.max(
                tonumber(CONFIG.VisualEvidenceRetryInterval) or 1,
                0.1
            )

            if contact.LastAttemptAt and
                now - contact.LastAttemptAt < retryInterval then

                return false, "retry_cooldown"
            end

            contact.LastAttemptAt = now

            --------------------------------------------------
            -- ENSURE CLAIM
            --------------------------------------------------

            local claimSuccess, claim, claimCreated =
                EnsureVisualClaim(
                    bot,
                    entity,
                    observation,
                    contact,
                    now,
                    validationResult
                )

            if not claimSuccess then
                return false, claim
            end

            if claimCreated then

                local visualState =
                    API.GetState(bot)

                if visualState then

                    visualState.Statistics.ClaimsCreated =
                        visualState.Statistics.ClaimsCreated + 1
                end
            end

            --------------------------------------------------
            -- EVIDENCE DETAILS
            --------------------------------------------------

            local entityType =
                isstring(observation.Type) and
                observation.Type or
                "entity"

            local entityClass =
                isstring(observation.Class) and
                observation.Class or
                "unknown"

            local distance =
                tonumber(observation.Distance) or 0

            local details = string.format(
                "Visual contact: %s (%s), approximately %.0f units away.",
                entityType,
                entityClass,
                distance
            )

            local evidenceLifetime = math.max(
                tonumber(CONFIG.VisualEvidenceLifetime) or 20,
                1
            )

            --------------------------------------------------
            -- SUBMIT TO GENERIC EVIDENCE
            --------------------------------------------------

            local accepted, result =
                Evidence.Submit(
                    bot,
                    contact.ClaimID,
                    contact.EventID,
                    "supports",
                    {
                        Source = "visual",

                        -- A clear line-of-sight and view-cone
                        -- observation is strong evidence that
                        -- this observation occurred.
                        Strength = 0.98,

                        Weight = 1.2,

                        Details = details,

                        Reference = entity,

                        ExpiresAt =
                            now + evidenceLifetime,

                        Category = "observation",

                        Tags = {
                            "visual",
                            "direct_observation"
                        },

                        Metadata = {

                            EntityIndex = entity:EntIndex(),

                            EntityType = entityType,

                            EntityClass = entityClass,

                            Distance = distance,

                            Position =
                                GetObservationPosition(observation),

                            Relationship =
                                observation.Relationship,

                            ViewDot =
                                validationResult
                        }
                    }
                )

            if accepted then

                contact.EvidenceAccepted = true

                contact.AcceptedAt = now

                local visualState =
                    API.GetState(bot)

                if visualState then

                    local stats =
                        visualState.Statistics

                    stats.EvidenceAccepted =
                        stats.EvidenceAccepted + 1

                    visualState.LastEventAt = now

                    visualState.LastEntityIndex =
                        entity:EntIndex()

                    visualState.LastClaimID =
                        contact.ClaimID

                    visualState.LastEventID =
                        contact.EventID
                end

                return true, result
            end

            if result == "duplicate" then

                -- The evidence already exists in the intake
                -- layer. Treat the contact as accepted so
                -- consecutive scans do not retry it forever.

                contact.EvidenceAccepted = true

                local visualState =
                    API.GetState(bot)

                if visualState then

                    visualState.Statistics.DuplicateEvents =
                        visualState.Statistics.DuplicateEvents + 1
                end

                return true, "duplicate"
            end

            local visualState =
                API.GetState(bot)

            if visualState then

                visualState.Statistics.SubmissionFailures =
                    visualState.Statistics.SubmissionFailures + 1
            end

            return false, tostring(result)
        end

        --------------------------------------------------
        -- START A NEW VISUAL CONTACT EPISODE
        --------------------------------------------------

        local function StartContactEpisode(
            entity,
            contact,
            now
        )
            contact.Episode =
                (contact.Episode or 0) + 1

            local serial =
                NextSerial()

            local claimID, eventID, entityIndex =
                BuildIdentifiers(
                    entity,
                    serial
                )

            contact.ClaimID = claimID

            contact.EventID = eventID

            contact.EntityIndex = entityIndex

            contact.Serial = serial

            contact.EpisodeStartedAt = now

            contact.LastAttemptAt = nil

            contact.EvidenceAccepted = false

            contact.AcceptedAt = nil

            return contact
        end

        --------------------------------------------------
        -- RECORD VISUAL CONTACT
        --------------------------------------------------

        function API.RecordVisualContact(
            bot,
            state,
            entity,
            observation,
            now
        )
            if not IsValid(bot) or
                not IsValid(entity) or
                not istable(state) or
                not istable(observation) then

                return false, "invalid_arguments"
            end

            local visual =
                API.EnsureState(
                    bot,
                    state
                )

            if not visual then
                return false, "invalid_visual_state"
            end

            local valid, validationResult =
                API.ValidateObservation(
                    bot,
                    observation
                )

            if not valid then
                return false, validationResult
            end

            now = tonumber(now) or CurTime()

            local reacquisitionGap = math.max(
                tonumber(CONFIG.VisualEvidenceReacquisitionGap) or 3,
                0.1
            )

            local contact =
                visual.Contacts[entity]

            local isNewEpisode =
                not contact or
                now - (contact.LastVisibleAt or 0) >= reacquisitionGap

            if not contact then

                contact = {
                    Episode = 0
                }

                visual.Contacts[entity] = contact
            end

            if isNewEpisode then

                StartContactEpisode(
                    entity,
                    contact,
                    now
                )

                visual.Statistics.EventsDetected =
                    visual.Statistics.EventsDetected + 1
            end

            contact.LastVisibleAt = now

            contact.LastEntityType =
                observation.Type

            contact.LastEntityClass =
                observation.Class

            contact.LastDistance =
                tonumber(observation.Distance)

            if contact.EvidenceAccepted then
                return true, "already_recorded"
            end

            local accepted, result =
                API.SubmitObservation(
                    bot,
                    entity,
                    observation,
                    contact,
                    now
                )

            if accepted then
                return true, result
            end

            return false, result
        end

        --------------------------------------------------
        -- PRUNE CONTACT TRACKING
        --------------------------------------------------

        function API.PruneContacts(
            bot,
            state,
            now
        )
            local visual =
                API.EnsureState(
                    bot,
                    state
                )

            if not visual then
                return 0
            end

            now = tonumber(now) or CurTime()

            local retention = math.max(
                tonumber(CONFIG.VisualEvidenceContactRetention) or 30,
                1
            )

            local removed = 0

            for entity, contact in pairs(
                visual.Contacts
            ) do

                local lastVisibleAt =
                    tonumber(contact.LastVisibleAt) or 0

                if not IsValid(entity) or
                    now - lastVisibleAt > retention then

                    visual.Contacts[entity] = nil

                    removed = removed + 1
                end
            end

            visual.Statistics.ContactsPruned =
                visual.Statistics.ContactsPruned + removed

            return removed
        end

        --------------------------------------------------
        -- PROCESS ONE COMPLETED PERCEPTION SCAN
        --------------------------------------------------

        function API.ProcessScan(
            bot,
            state
        )
            if not IsValid(bot) or
                not istable(state) or
                not bot:Alive() then

                return false, "invalid_bot_or_state"
            end

            if framework.IsFaked(bot) then
                return false, "bot_is_faked"
            end

            if CONFIG.VisualEvidenceEnabled == false then
                return false, "disabled"
            end

            local perception =
                state.perception

            if not istable(perception) or
                not istable(perception.VisibleEntities) then

                return false, "perception_unavailable"
            end

            local visual =
                API.EnsureState(
                    bot,
                    state
                )

            if not visual then
                return false, "visual_state_unavailable"
            end

            local scanTime =
                tonumber(perception.LastScan) or 0

            if scanTime <= 0 or
                scanTime <= visual.LastProcessedScan then

                return false, "no_new_scan"
            end

            visual.LastProcessedScan = scanTime

            visual.Statistics.ScansProcessed =
                visual.Statistics.ScansProcessed + 1

            local now = CurTime()

            for _, observation in ipairs(
                perception.VisibleEntities
            ) do

                if not istable(observation) then
                    continue
                end

                local entity =
                    observation.Entity

                if not IsValid(entity) or
                    entity == bot then

                    continue
                end

                visual.Statistics.VisibleEntitiesEvaluated =
                    visual.Statistics.VisibleEntitiesEvaluated + 1

                local accepted, reason =
                    API.RecordVisualContact(
                        bot,
                        state,
                        entity,
                        observation,
                        now
                    )

                if not accepted then

                    if reason == "outside_field_of_view" then

                        visual.Statistics.RejectedOutsideFOV =
                            visual.Statistics.RejectedOutsideFOV + 1

                    elseif reason == "line_of_sight_disabled" then

                        visual.Statistics.RejectedWithoutLineOfSight =
                            visual.Statistics.RejectedWithoutLineOfSight + 1
                    end
                end
            end

            API.PruneContacts(
                bot,
                state,
                now
            )

            return true
        end

        --------------------------------------------------
        -- STATUS
        --------------------------------------------------

        function API.GetStatus(bot)

            local visual =
                API.GetState(bot)

            if not visual then
                return nil
            end

            return {

                ContactCount =
                    CountEntries(visual.Contacts),

                LastProcessedScan =
                    visual.LastProcessedScan,

                LastEventAt =
                    visual.LastEventAt,

                LastEntityIndex =
                    visual.LastEntityIndex,

                LastClaimID =
                    visual.LastClaimID,

                LastEventID =
                    visual.LastEventID,

                Statistics =
                    table.Copy(visual.Statistics)
            }
        end

        --------------------------------------------------
        -- PRINT STATUS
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
                    "[VISUAL EVIDENCE] State unavailable."
                )

                return false
            end

            output(
                "[VISUAL EVIDENCE] Bot: " ..
                (IsValid(bot) and bot:Nick() or "invalid")
            )

            output(
                "[VISUAL EVIDENCE] Enabled: " ..
                tostring(CONFIG.VisualEvidenceEnabled ~= false)
            )

            output(
                "[VISUAL EVIDENCE] Tracked contacts: " ..
                status.ContactCount
            )

            output(
                "[VISUAL EVIDENCE] Scans processed: " ..
                status.Statistics.ScansProcessed
            )

            output(
                "[VISUAL EVIDENCE] Entities evaluated: " ..
                status.Statistics.VisibleEntitiesEvaluated
            )

            output(
                "[VISUAL EVIDENCE] Events detected: " ..
                status.Statistics.EventsDetected
            )

            output(
                "[VISUAL EVIDENCE] Claims created: " ..
                status.Statistics.ClaimsCreated
            )

            output(
                "[VISUAL EVIDENCE] Evidence accepted: " ..
                status.Statistics.EvidenceAccepted
            )

            output(
                "[VISUAL EVIDENCE] Duplicates: " ..
                status.Statistics.DuplicateEvents
            )

            output(
                "[VISUAL EVIDENCE] Submission failures: " ..
                status.Statistics.SubmissionFailures
            )

            output(
                "[VISUAL EVIDENCE] Rejected outside FOV: " ..
                status.Statistics.RejectedOutsideFOV
            )

            output(
                "[VISUAL EVIDENCE] Rejected with LOS disabled: " ..
                status.Statistics.RejectedWithoutLineOfSight
            )

            output(
                "[VISUAL EVIDENCE] Last claim: " ..
                tostring(status.LastClaimID)
            )

            output(
                "[VISUAL EVIDENCE] Last event: " ..
                tostring(status.LastEventID)
            )

            return true
        end

        --------------------------------------------------
        -- COUNT CLAIM EVIDENCE
        --------------------------------------------------

        local function CountClaimEvidence(claim)

            if not istable(claim) or
                not istable(claim.Evidence) then

                return 0
            end

            return CountEntries(
                claim.Evidence
            )
        end

        --------------------------------------------------
        -- SYNTHETIC END-TO-END SELF TEST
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

                    Details = tostring(details or "")
                }

                if passed then
                    result.Passed = result.Passed + 1
                else
                    result.Failed = result.Failed + 1
                end
            end

            if not IsValid(bot) then

                Check(
                    "Valid managed bot",
                    false,
                    "Bot is invalid."
                )

                return result
            end

            local visualState =
                API.GetState(bot)

            Check(
                "Visual evidence state",
                istable(visualState),
                "Per-bot visual evidence state is available."
            )

            Check(
                "Visual source registered",
                Evidence.GetSource("visual") ~= nil,
                "Evidence source: visual"
            )

            if not visualState then
                return result
            end

            local serial =
                NextSerial()

            local claimID =
                "visual_evidence_test_claim_" ..
                tostring(serial)

            local eventID =
                "visual_evidence_test_event_" ..
                tostring(serial)

            --------------------------------------------------
            -- CREATE TEMPORARY CLAIM
            --------------------------------------------------

            local claimCreated, claim =
                Knowledge.CreateClaim(
                    bot,
                    claimID,
                    bot,
                    "visual_evidence_test",
                    true,
                    {
                        Source = "visual_evidence_test",

                        Category = "test",

                        Description =
                            "Temporary claim created by the visual evidence self-test.",

                        PriorConfidence = 0.5,

                        PriorWeight = 0.5,

                        ExpiresIn = 15,

                        Tags = {
                            "test",
                            "visual_evidence"
                        }
                    }
                )

            Check(
                "Temporary test claim created",
                claimCreated == true and istable(claim),
                claimCreated and "Claim created." or "Knowledge rejected claim creation."
            )

            if not claimCreated then
                return result
            end

            --------------------------------------------------
            -- SUBMIT TEST EVIDENCE
            --------------------------------------------------

            local accepted, submitResult =
                Evidence.Submit(
                    bot,
                    claimID,
                    eventID,
                    "supports",
                    {
                        Source = "visual",

                        Strength = 0.98,

                        Weight = 1.2,

                        Details =
                            "Synthetic visual evidence self-test.",

                        Reference = bot,

                        ExpiresIn = 10
                    }
                )

            Check(
                "Evidence accepted",
                accepted == true,
                accepted and "Evidence accepted." or submitResult
            )

            --------------------------------------------------
            -- VERIFY KNOWLEDGE INTEGRATION
            --------------------------------------------------

            local storedClaim =
                Knowledge.GetClaim(
                    bot,
                    claimID
                )

            Check(
                "Evidence reached knowledge",
                CountClaimEvidence(storedClaim) == 1,
                "Stored evidence count: " ..
                    CountClaimEvidence(storedClaim)
            )

            --------------------------------------------------
            -- VERIFY INTAKE RECORD
            --------------------------------------------------

            local storedRecord =
                Evidence.GetRecord(
                    bot,
                    claimID,
                    eventID,
                    "visual"
                )

            Check(
                "Evidence intake record stored",
                istable(storedRecord),
                istable(storedRecord) and
                    storedRecord.ID or
                    "Record not found."
            )

            --------------------------------------------------
            -- DUPLICATE SUBMISSION
            --------------------------------------------------

            local duplicateAccepted, duplicateResult =
                Evidence.Submit(
                    bot,
                    claimID,
                    eventID,
                    "supports",
                    {
                        Source = "visual",

                        Strength = 0.98,

                        Weight = 1.2,

                        Details =
                            "Duplicate synthetic event."
                    }
                )

            Check(
                "Duplicate event rejected",
                duplicateAccepted == false and
                    duplicateResult == "duplicate",
                tostring(duplicateResult)
            )

            storedClaim =
                Knowledge.GetClaim(
                    bot,
                    claimID
                )

            Check(
                "Duplicate did not add evidence",
                CountClaimEvidence(storedClaim) == 1,
                "Stored evidence count: " ..
                    CountClaimEvidence(storedClaim)
            )

            --------------------------------------------------
            -- WITHDRAW EVIDENCE
            --------------------------------------------------

            local withdrawn, withdrawResult =
                Evidence.Withdraw(
                    bot,
                    claimID,
                    eventID,
                    "visual"
                )

            Check(
                "Evidence withdrawal",
                withdrawn == true,
                withdrawn and "Evidence withdrawn." or withdrawResult
            )

            storedClaim =
                Knowledge.GetClaim(
                    bot,
                    claimID
                )

            Check(
                "Withdrawal updated knowledge",
                CountClaimEvidence(storedClaim) == 0,
                "Remaining evidence count: " ..
                    CountClaimEvidence(storedClaim)
            )

            local remainingRecord =
                Evidence.GetRecord(
                    bot,
                    claimID,
                    eventID,
                    "visual"
                )

            Check(
                "Withdrawal removed intake record",
                remainingRecord == nil,
                remainingRecord and "Record still exists." or "Record removed."
            )

            --------------------------------------------------
            -- CLEAN UP TEMPORARY CLAIM
            --------------------------------------------------

            local forgotten =
                Knowledge.ForgetClaim(
                    bot,
                    claimID
                )

            Check(
                "Temporary claim cleanup",
                forgotten == true,
                forgotten and "Claim forgotten." or "Claim cleanup failed."
            )

            Check(
                "No test claim remains",
                Knowledge.GetClaim(
                    bot,
                    claimID
                ) == nil,
                "Temporary claim is absent."
            )

            return result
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
        -- BOT SPAWN
        --------------------------------------------------

        self.OnBotSpawn = function(
            module,
            bot,
            state
        )
            state.visualEvidence =
                API.CreateState()
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(
            module,
            bot,
            state
        )
            if istable(state) then
                state.visualEvidence =
                    API.CreateState()
            end
        end

        --------------------------------------------------
        -- RAGDOLL / FAKE STATE
        --------------------------------------------------

        self.OnBotRagdollStart = function(
            module,
            bot,
            state
        )
            API.ResetContacts(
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
            API.ResetContacts(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(
            module,
            bot,
            state
        )
            if CONFIG.VisualEvidenceEnabled == false then
                return
            end

            API.ProcessScan(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- COMMAND: VISUAL EVIDENCE STATUS
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_visual_evidence",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== VISUAL EVIDENCE ==========")

                local botCount = 0

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    botCount = botCount + 1

                    API.PrintStatus(
                        bot,
                        Log
                    )

                    Log("------------------------------------")
                end

                Log(
                    "Managed bots: " ..
                    botCount
                )

                Log("====================================")
            end
        )

        --------------------------------------------------
        -- COMMAND: VISUAL EVIDENCE SELF TEST
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_visual_evidence_test",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== VISUAL EVIDENCE TEST ==========")

                local totalPassed = 0

                local totalFailed = 0

                local botsTested = 0

                for bot in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    botsTested = botsTested + 1

                    Log(
                        "Testing bot: " ..
                        bot:Nick()
                    )

                    local test =
                        API.RunSelfTest(bot)

                    for _, check in ipairs(
                        test.Checks
                    ) do

                        Log(
                            (check.Passed and "[PASS] " or "[FAIL] ") ..
                            check.Name ..
                            " - " ..
                            tostring(check.Details)
                        )
                    end

                    totalPassed =
                        totalPassed + test.Passed

                    totalFailed =
                        totalFailed + test.Failed

                    Log(
                        "Bot result: " ..
                        test.Passed ..
                        "/" ..
                        (test.Passed + test.Failed)
                    )

                    Log("------------------------------------")
                end

                Log(
                    "Bots tested: " ..
                    botsTested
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

                Log("==========================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        Log("Initialized.")

        Log(
            "Reacquisition gap: " ..
            tostring(CONFIG.VisualEvidenceReacquisitionGap)
        )

        Log(
            "Field-of-view dot threshold: " ..
            tostring(CONFIG.VisualEvidenceFOVDot)
        )

        Log(
            "Line-of-sight validation required: " ..
            tostring(CONFIG.PerceptionLineOfSight ~= false)
        )

        Log(
            "Evidence source: visual"
        )

        Log(
            "Automatic visual evidence: " ..
            tostring(CONFIG.VisualEvidenceEnabled ~= false)
        )

        return true
    end
})
