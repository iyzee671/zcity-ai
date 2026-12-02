--[[
    ZCAI - Homicide Knowledge
    Version: 0.4.2

    Responsibilities:
      - Per-bot role knowledge
      - Role-specific private information
      - Main traitor accomplice identification
      - Known and unidentified player tracking
      - Player relationship knowledge
      - Suspicion and evidence tracking
      - Direct witnessed-attack verification
      - Direct witnessed-kill verification
      - Evidence decay and cleanup
      - Witness diagnostics

    Witness verification:
      - Uses PostEntityTakeDamage for damage that was actually taken
      - Defers attacker transform inspection by one timer tick
      - Requires the observer to see both attacker and victim
      - Checks distance, view cone and line of sight
      - Does not rely on stale perception visibility snapshots
      - Does not accuse known traitor allies

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("homicide_knowledge", {

    Priority = 45,

    Dependencies = {
        "gamemode_awareness",
        "bot_management",
        "perception"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        local GameMode = framework.GameMode

        framework.HomicideKnowledge = {}

        local API = framework.HomicideKnowledge

        --------------------------------------------------
        -- CONFIGURATION
        --------------------------------------------------

        if CONFIG.HomicideKnowledgeEnabled == nil then
            CONFIG.HomicideKnowledgeEnabled = true
        end

        if CONFIG.HomicideWitnessEnabled == nil then
            CONFIG.HomicideWitnessEnabled = true
        end

        if CONFIG.HomicideWitnessMaxDistance == nil then
            CONFIG.HomicideWitnessMaxDistance = 1400
        end

        if CONFIG.HomicideWitnessRequireFOV == nil then
            CONFIG.HomicideWitnessRequireFOV = true
        end

        if CONFIG.HomicideWitnessFOVDot == nil then
            -- Approximately 196 degrees total horizontal
            -- field of view, allowing generous peripheral vision.
            CONFIG.HomicideWitnessFOVDot = -0.15
        end

        if CONFIG.HomicideWitnessRequireLineOfSight == nil then
            CONFIG.HomicideWitnessRequireLineOfSight = true
        end

        local KNOWLEDGE_INTERVAL = 0.5

        local EVIDENCE_LIFETIME = 180

        local MAX_EVIDENCE_RECORDS = 20

        local MAX_SUSPICION = 100

        local SUSPICION_THRESHOLD = 25

        local DAMAGE_EVIDENCE_COOLDOWN = 1.5

        --------------------------------------------------
        -- LOGGING
        --------------------------------------------------

        local function Log(message)

            framework.Log(
                "[HOMICIDE KNOWLEDGE] " ..
                tostring(message)
            )
        end

        --------------------------------------------------
        -- WITNESS STATISTICS
        --------------------------------------------------

        local function CreateWitnessStatistics()

            return {

                DamageEvents = 0,

                DamageTakenEvents = 0,

                KillEvents = 0,

                QueuedEvaluations = 0,

                ObserverChecks = 0,

                WitnessedAttacks = 0,

                WitnessedKills = 0,

                RejectedInactiveObserver = 0,

                RejectedOutOfRange = 0,

                RejectedOutsideView = 0,

                RejectedBlocked = 0,

                RejectedKnownAlly = 0,

                RejectedCooldown = 0,

                RejectedInvalidEvent = 0,

                LastEventType = nil,

                LastEventAt = 0,

                LastAttacker = nil,

                LastVictim = nil,

                LastWitness = nil
            }
        end

        API.WitnessStatistics =
            CreateWitnessStatistics()

        function API.ResetWitnessStatistics()

            API.WitnessStatistics =
                CreateWitnessStatistics()

            return true
        end

        function API.GetWitnessStatistics()

            return table.Copy(
                API.WitnessStatistics
            )
        end

        --------------------------------------------------
        -- ACTIVE MODE CHECK
        --------------------------------------------------

        local function IsHomicideActive()

            return GameMode and
                GameMode.IsRoundActive() and
                GameMode.GetCurrentMode() == "homicide"
        end

        --------------------------------------------------
        -- ENTITY VALIDATION
        --------------------------------------------------

        local function IsValidPlayer(ply)

            return IsValid(ply) and
                ply:IsPlayer()
        end

        --------------------------------------------------
        -- SAFE ENTITY POSITION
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

            local fallbackSuccess, fallbackPosition =
                pcall(function()

                    return entity:GetPos()
                end)

            if fallbackSuccess and isvector(fallbackPosition) then
                return fallbackPosition
            end

            return nil
        end

        --------------------------------------------------
        -- SAFE DAMAGE INFO ACCESS
        --------------------------------------------------

        local function GetDamageInfoValue(
            damageInfo,
            methodName
        )
            if not damageInfo then
                return nil
            end

            local method = damageInfo[methodName]

            if not isfunction(method) then
                return nil
            end

            local success, result = pcall(
                method,
                damageInfo
            )

            if success then
                return result
            end

            return nil
        end

        --------------------------------------------------
        -- CREATE KNOWLEDGE STATE
        --------------------------------------------------

        local function CreateKnowledgeState()

            return {

                Active = false,

                RoundToken = nil,

                Variant = nil,

                LastUpdate = 0,

                --------------------------------------------------
                -- OWN ROLE
                --------------------------------------------------

                OwnRole = "unassigned",

                OwnRoleInfo = {},

                IsTraitor = false,

                IsGunner = false,

                IsPolice = false,

                IsMainTraitor = false,

                SubRole = nil,

                Profession = nil,

                --------------------------------------------------
                -- TRAITOR-ONLY INFORMATION
                --------------------------------------------------

                ExpectedTraitorCount = nil,

                ExpectedOtherTraitors = nil,

                SecretWords = nil,

                --------------------------------------------------
                -- PLAYER KNOWLEDGE
                --------------------------------------------------

                Players = {},

                KnownTraitors = {},

                KnownNonTraitors = {},

                UnidentifiedPlayers = {},

                SuspiciousPlayers = {},

                --------------------------------------------------
                -- EVIDENCE COOLDOWNS
                --------------------------------------------------

                DamageCooldowns = {},

                --------------------------------------------------
                -- WITNESS HISTORY
                --------------------------------------------------

                LastWitnessedEvent = 0,

                LastWitness = nil
            }
        end

        --------------------------------------------------
        -- ENSURE STATE
        --------------------------------------------------

        function API.EnsureState(bot, state)

            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.homicideKnowledge) then

                state.homicideKnowledge =
                    CreateKnowledgeState()
            end

            return state.homicideKnowledge
        end

        --------------------------------------------------
        -- GET BOT STATE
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
        -- RESET STATE
        --------------------------------------------------

        function API.Reset(bot, state)

            if not IsValid(bot) or not istable(state) then
                return false
            end

            state.homicideKnowledge =
                CreateKnowledgeState()

            return true
        end

        --------------------------------------------------
        -- UPDATE OWN ROLE
        --------------------------------------------------

        local function UpdateOwnRole(bot, knowledge)

            local roleInfo =
                GameMode.GetPlayerRoleInfo(bot) or {}

            local isTraitor =
                roleInfo.IsTraitor == true or
                bot.isTraitor == true

            local isGunner =
                roleInfo.IsGunner == true or
                bot.isGunner == true

            local isPolice =
                roleInfo.IsPolice == true or
                bot.isPolice == true

            local isMainTraitor =
                isTraitor and (
                    roleInfo.MainTraitor == true or
                    bot.MainTraitor == true
                )

            local roleID = roleInfo.ID

            if isPolice then

                roleID = "police"

            elseif isTraitor then

                roleID = "traitor"

            elseif isGunner then

                roleID = "gunner"

            elseif not roleID or roleID == "unassigned" then

                if bot.isTraitor == false and
                    bot.isGunner == false then

                    roleID = "innocent"
                end
            end

            knowledge.OwnRole =
                roleID or "unassigned"

            knowledge.IsTraitor = isTraitor

            knowledge.IsGunner = isGunner

            knowledge.IsPolice = isPolice

            knowledge.IsMainTraitor = isMainTraitor

            knowledge.SubRole = roleInfo.SubRole

            knowledge.Profession = roleInfo.Profession

            knowledge.OwnRoleInfo = {

                ID = knowledge.OwnRole,

                IsTraitor = isTraitor,

                IsGunner = isGunner,

                IsPolice = isPolice,

                MainTraitor = isMainTraitor,

                SubRole = roleInfo.SubRole,

                Profession = roleInfo.Profession
            }
        end

        --------------------------------------------------
        -- TRAITOR-ONLY INFORMATION
        --------------------------------------------------

        local function UpdateTraitorInformation(
            knowledge,
            modeObject
        )

            knowledge.ExpectedTraitorCount = nil

            knowledge.ExpectedOtherTraitors = nil

            knowledge.SecretWords = nil

            if not knowledge.IsTraitor then
                return
            end

            if not istable(modeObject) then
                return
            end

            local expected =
                tonumber(modeObject.TraitorExpectedAmt)

            if expected then

                knowledge.ExpectedTraitorCount = expected

                knowledge.ExpectedOtherTraitors =
                    math.max(expected - 1, 0)
            end

            local firstWord =
                modeObject.TraitorWord

            local secondWord =
                modeObject.TraitorWordSecond

            if isstring(firstWord) or
                isstring(secondWord) then

                knowledge.SecretWords = {

                    First = isstring(firstWord) and
                        firstWord or nil,

                    Second = isstring(secondWord) and
                        secondWord or nil
                }
            end
        end

        --------------------------------------------------
        -- GET OR CREATE PLAYER RECORD
        --------------------------------------------------

        local function GetOrCreatePlayerRecord(
            knowledge,
            target
        )
            if not IsValidPlayer(target) then
                return nil
            end

            local record =
                knowledge.Players[target]

            if record then
                return record
            end

            record = {

                Entity = target,

                Name = target:Nick(),

                Role = nil,

                RoleKnown = false,

                RoleSource = nil,

                Relationship = "unknown",

                Visible = false,

                Distance = nil,

                Position = nil,

                LastObserved = 0,

                LastSeen = 0,

                Suspicion = 0,

                Assessment = "unknown",

                Evidence = {}
            }

            knowledge.Players[target] = record

            return record
        end

        --------------------------------------------------
        -- UPDATE PLAYER ROLE KNOWLEDGE
        --------------------------------------------------

        local function UpdatePlayerRoleKnowledge(
            bot,
            target,
            record
        )
            if not IsValid(bot) or
                not IsValid(target) or
                not record then

                return
            end

            --------------------------------------------------
            -- ROLE REVEAL INTERFACE
            --------------------------------------------------

            local role, known =
                GameMode.GetKnownPlayerRole(
                    bot,
                    target
                )

            record.RoleKnown = known == true

            record.Role =
                record.RoleKnown and role or nil

            record.RoleSource =
                record.RoleKnown and
                "zcity_role_reveal" or
                nil

            --------------------------------------------------
            -- RELATIONSHIPS
            --------------------------------------------------

            if bot == target then

                record.Relationship = "self"

            elseif record.RoleKnown then

                if record.Role == "traitor" then

                    if bot.isTraitor == true then

                        record.Relationship = "ally"

                    else

                        record.Relationship = "enemy"
                    end

                elseif record.Role == "non_traitor" then

                    if bot.isTraitor == true then

                        record.Relationship = "enemy"

                    else

                        record.Relationship = "known_non_traitor"
                    end

                else

                    record.Relationship = "unknown"
                end

            else

                record.Relationship = "unknown"
            end
        end

        --------------------------------------------------
        -- CALCULATE SUSPICION
        --------------------------------------------------

        function API.GetSuspicion(bot, target)

            if not IsValid(bot) or not IsValid(target) then
                return 0
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return 0
            end

            local record =
                knowledge.Players[target]

            if not record then
                return 0
            end

            local now = CurTime()

            local total = 0

            local retained = {}

            --------------------------------------------------
            -- DECAY EVIDENCE
            --------------------------------------------------

            for _, evidence in ipairs(record.Evidence) do

                local age =
                    now - evidence.At

                if age >= EVIDENCE_LIFETIME then
                    continue
                end

                local remaining =
                    1 - age / EVIDENCE_LIFETIME

                total = total +
                    evidence.Weight * remaining

                retained[#retained + 1] = evidence
            end

            record.Evidence = retained

            total = math.Clamp(
                total,
                0,
                MAX_SUSPICION
            )

            record.Suspicion = total

            --------------------------------------------------
            -- ASSESSMENT
            --------------------------------------------------

            if record.RoleKnown then

                if record.Role == "traitor" then

                    record.Assessment =
                        "confirmed_traitor"

                elseif record.Role == "non_traitor" then

                    record.Assessment =
                        "confirmed_non_traitor"

                else

                    record.Assessment = "known_role"
                end

            elseif total >= SUSPICION_THRESHOLD then

                record.Assessment = "suspected"

            else

                record.Assessment = "unknown"
            end

            return total
        end

        --------------------------------------------------
        -- RECORD EVIDENCE
        --------------------------------------------------

        function API.RecordEvidence(
            bot,
            target,
            evidenceType,
            weight,
            details
        )
            if not IsValid(bot) or
                not IsValidPlayer(target) or
                bot == target then

                return false
            end

            if not isstring(evidenceType) then
                return false
            end

            local botState =
                framework.GetBotState(bot)

            if not botState then
                return false
            end

            local knowledge =
                API.EnsureState(
                    bot,
                    botState
                )

            if not knowledge or not knowledge.Active then
                return false
            end

            local record =
                GetOrCreatePlayerRecord(
                    knowledge,
                    target
                )

            if not record then
                return false
            end

            weight = math.Clamp(
                tonumber(weight) or 0,
                0,
                100
            )

            if weight <= 0 then
                return false
            end

            --------------------------------------------------
            -- APPEND EVIDENCE
            --------------------------------------------------

            record.Evidence[#record.Evidence + 1] = {

                Type = evidenceType,

                Weight = weight,

                At = CurTime(),

                Details = istable(details) and
                    table.Copy(details) or nil
            }

            --------------------------------------------------
            -- LIMIT HISTORY
            --------------------------------------------------

            while #record.Evidence > MAX_EVIDENCE_RECORDS do

                table.remove(record.Evidence, 1)
            end

            API.GetSuspicion(
                bot,
                target
            )

            record.LastEvidence = CurTime()

            knowledge.LastWitnessedEvent =
                CurTime()

            return true
        end

        --------------------------------------------------
        -- INGEST CURRENT PERCEPTION
        --------------------------------------------------

        local function UpdateObservedPlayers(
            bot,
            knowledge,
            perception
        )
            if not istable(perception) then
                return
            end

            local now = CurTime()

            --------------------------------------------------
            -- NEARBY PLAYERS
            --------------------------------------------------

            for _, observation in ipairs(
                perception.NearbyPlayers or {}
            ) do

                local target =
                    observation.Entity

                if not IsValidPlayer(target) then
                    continue
                end

                local record =
                    GetOrCreatePlayerRecord(
                        knowledge,
                        target
                    )

                if not record then
                    continue
                end

                record.Name = target:Nick()

                record.Visible =
                    observation.Visible == true

                record.Distance =
                    observation.Distance

                if isvector(observation.Position) then

                    record.Position =
                        observation.Position
                end

                record.LastObserved = now

                if observation.Visible then

                    record.LastSeen = now
                end
            end

            --------------------------------------------------
            -- REMEMBERED PLAYERS
            --------------------------------------------------

            for target, memory in pairs(
                perception.RememberedEntities or {}
            ) do

                if not IsValidPlayer(target) then
                    continue
                end

                local record =
                    GetOrCreatePlayerRecord(
                        knowledge,
                        target
                    )

                if not record then
                    continue
                end

                record.Name = target:Nick()

                if isvector(memory.Position) then

                    record.Position =
                        memory.Position
                end

                record.LastSeen =
                    memory.LastSeen or
                    record.LastSeen
            end
        end

        --------------------------------------------------
        -- MAIN TRAITOR KNOWLEDGE
        --------------------------------------------------

        local function UpdateMainTraitorKnowledge(
            bot,
            knowledge
        )
            if not knowledge.IsTraitor or
                not knowledge.IsMainTraitor then

                return
            end

            for _, target in ipairs(player.GetAll()) do

                if not IsValidPlayer(target) or
                    target == bot then

                    continue
                end

                if GameMode.GetPlayerState(target) == "spectator" then
                    continue
                end

                local role, known =
                    GameMode.GetKnownPlayerRole(
                        bot,
                        target
                    )

                if not known then
                    continue
                end

                local record =
                    GetOrCreatePlayerRecord(
                        knowledge,
                        target
                    )

                if not record then
                    continue
                end

                record.Role = role

                record.RoleKnown = true

                record.RoleSource =
                    "main_traitor_role_reveal"

                if role == "traitor" then

                    record.Relationship = "ally"

                elseif role == "non_traitor" then

                    record.Relationship = "enemy"
                end
            end
        end

        --------------------------------------------------
        -- REBUILD KNOWLEDGE LISTS
        --------------------------------------------------

        local function RebuildPlayerLists(
            bot,
            knowledge
        )
            knowledge.KnownTraitors = {}

            knowledge.KnownNonTraitors = {}

            knowledge.UnidentifiedPlayers = {}

            knowledge.SuspiciousPlayers = {}

            for target, record in pairs(
                knowledge.Players
            ) do

                if not IsValid(target) then

                    knowledge.Players[target] = nil

                    continue
                end

                --------------------------------------------------
                -- ROLE KNOWLEDGE
                --------------------------------------------------

                UpdatePlayerRoleKnowledge(
                    bot,
                    target,
                    record
                )

                --------------------------------------------------
                -- SUSPICION
                --------------------------------------------------

                API.GetSuspicion(
                    bot,
                    target
                )

                --------------------------------------------------
                -- CLASSIFICATION
                --------------------------------------------------

                if record.RoleKnown then

                    if record.Role == "traitor" then

                        knowledge.KnownTraitors[
                            #knowledge.KnownTraitors + 1
                        ] = target

                    elseif record.Role == "non_traitor" then

                        knowledge.KnownNonTraitors[
                            #knowledge.KnownNonTraitors + 1
                        ] = target
                    end

                else

                    knowledge.UnidentifiedPlayers[
                        #knowledge.UnidentifiedPlayers + 1
                    ] = target
                end

                --------------------------------------------------
                -- SUSPICIOUS PLAYERS
                --------------------------------------------------

                if record.Assessment == "suspected" then

                    knowledge.SuspiciousPlayers[
                        #knowledge.SuspiciousPlayers + 1
                    ] = target
                end
            end
        end

        --------------------------------------------------
        -- UPDATE BOT KNOWLEDGE
        --------------------------------------------------

        function API.UpdateBot(bot, state)

            if not IsValid(bot) or not istable(state) then
                return false
            end

            local knowledge =
                API.EnsureState(
                    bot,
                    state
                )

            if not knowledge then
                return false
            end

            --------------------------------------------------
            -- MODE CHECK
            --------------------------------------------------

            if not IsHomicideActive() then

                knowledge.Active = false

                return false
            end

            if not bot:Alive() or
                framework.IsFaked(bot) then

                knowledge.Active = false

                return false
            end

            --------------------------------------------------
            -- ROUND INFORMATION
            --------------------------------------------------

            local modeInfo =
                GameMode.GetCurrentModeInfo()

            knowledge.Active = true

            knowledge.RoundToken =
                modeInfo.RoundToken

            knowledge.Variant =
                modeInfo.Variant

            --------------------------------------------------
            -- OWN ROLE
            --------------------------------------------------

            UpdateOwnRole(
                bot,
                knowledge
            )

            --------------------------------------------------
            -- TRAITOR-ONLY INFORMATION
            --------------------------------------------------

            UpdateTraitorInformation(
                knowledge,
                modeInfo.ModeObject
            )

            --------------------------------------------------
            -- PERCEPTION
            --------------------------------------------------

            UpdateObservedPlayers(
                bot,
                knowledge,
                state.perception
            )

            --------------------------------------------------
            -- MAIN TRAITOR ROLE REVEAL
            --------------------------------------------------

            UpdateMainTraitorKnowledge(
                bot,
                knowledge
            )

            --------------------------------------------------
            -- REBUILD LISTS
            --------------------------------------------------

            RebuildPlayerLists(
                bot,
                knowledge
            )

            knowledge.LastUpdate = CurTime()

            return true
        end

        --------------------------------------------------
        -- GET PLAYER KNOWLEDGE
        --------------------------------------------------

        function API.GetPlayerKnowledge(bot, target)

            if not IsValid(bot) or not IsValid(target) then
                return nil
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return nil
            end

            return knowledge.Players[target]
        end

        --------------------------------------------------
        -- GET KNOWN TRAITORS
        --------------------------------------------------

        function API.GetKnownTraitors(bot)

            local knowledge =
                API.GetState(bot)

            return knowledge and
                knowledge.KnownTraitors or {}
        end

        --------------------------------------------------
        -- GET KNOWN NON-TRAITORS
        --------------------------------------------------

        function API.GetKnownNonTraitors(bot)

            local knowledge =
                API.GetState(bot)

            return knowledge and
                knowledge.KnownNonTraitors or {}
        end

        --------------------------------------------------
        -- GET UNIDENTIFIED PLAYERS
        --------------------------------------------------

        function API.GetUnidentifiedPlayers(bot)

            local knowledge =
                API.GetState(bot)

            return knowledge and
                knowledge.UnidentifiedPlayers or {}
        end

        --------------------------------------------------
        -- GET SUSPICIOUS PLAYERS
        --------------------------------------------------

        function API.GetSuspiciousPlayers(bot)

            local knowledge =
                API.GetState(bot)

            return knowledge and
                knowledge.SuspiciousPlayers or {}
        end

        --------------------------------------------------
        -- GET RELATIONSHIP
        --------------------------------------------------

        function API.GetRelationship(bot, target)

            if not IsValid(bot) or not IsValid(target) then
                return "unknown"
            end

            if bot == target then
                return "self"
            end

            local knowledge =
                API.GetState(bot)

            if not knowledge then
                return "unknown"
            end

            local record =
                knowledge.Players[target]

            if not record then
                return "unknown"
            end

            if record.Relationship == "ally" or
                record.Relationship == "enemy" then

                return record.Relationship
            end

            if record.Assessment == "suspected" then
                return "suspicious"
            end

            return "unknown"
        end

        --------------------------------------------------
        -- WITNESS: VIEW CONE
        --------------------------------------------------

        local function IsInsideViewCone(
            observer,
            position
        )
            if CONFIG.HomicideWitnessRequireFOV == false then
                return true
            end

            if not IsValid(observer) or
                not isvector(position) then

                return false
            end

            local eyePosition = observer:EyePos()

            local direction =
                position - eyePosition

            if direction:LengthSqr() < 1 then
                return true
            end

            direction:Normalize()

            local forward =
                observer:EyeAngles():Forward()

            local threshold =
                tonumber(CONFIG.HomicideWitnessFOVDot)

            if not isnumber(threshold) then
                threshold = -0.15
            end

            threshold = math.Clamp(
                threshold,
                -1,
                1
            )

            return forward:Dot(direction) >= threshold
        end

        --------------------------------------------------
        -- WITNESS: LINE OF SIGHT
        --------------------------------------------------

        local function HasLineOfSight(
            observer,
            target
        )
            if CONFIG.HomicideWitnessRequireLineOfSight == false then
                return true
            end

            if not IsValid(observer) or
                not IsValid(target) then

                return false
            end

            local startPosition =
                observer:EyePos()

            local targetPosition =
                GetEntityCenter(target)

            if not isvector(startPosition) or
                not isvector(targetPosition) then

                return false
            end

            local trace = util.TraceLine({

                start = startPosition,

                endpos = targetPosition,

                filter = observer,

                mask = MASK_VISIBLE or MASK_SOLID
            })

            --------------------------------------------------
            -- NO OBSTRUCTION
            --------------------------------------------------

            if not trace.Hit and
                not trace.StartSolid and
                not trace.AllSolid then

                return true
            end

            --------------------------------------------------
            -- TRACE HIT THE REQUESTED PLAYER
            --------------------------------------------------

            if trace.Entity == target then
                return true
            end

            --------------------------------------------------
            -- TRACE ENDED ON THE PLAYER'S SURFACE
            --------------------------------------------------

            if isvector(trace.HitPos) and
                trace.HitPos:DistToSqr(targetPosition) <=
                16 * 16 then

                return true
            end

            return false
        end

        --------------------------------------------------
        -- WITNESS: PLAYER VISIBILITY
        --------------------------------------------------

        local function CanSeePlayer(
            observer,
            target,
            targetPosition,
            maxDistance
        )
            if not IsValidPlayer(observer) or
                not IsValidPlayer(target) or
                not isvector(targetPosition) then

                return false, nil
            end

            local eyePosition =
                observer:EyePos()

            local distance =
                eyePosition:Distance(targetPosition)

            if distance > maxDistance then
                return false, "out_of_range"
            end

            --------------------------------------------------
            -- VIEW CONE
            --------------------------------------------------

            if not IsInsideViewCone(
                observer,
                targetPosition
            ) then

                return false, "outside_view"
            end

            --------------------------------------------------
            -- LINE OF SIGHT
            --------------------------------------------------

            if not HasLineOfSight(
                observer,
                target
            ) then

                return false, "blocked"
            end

            return true, distance
        end

        --------------------------------------------------
        -- WITNESS: KNOWN ALLY CHECK
        --------------------------------------------------

        local function IsKnownAlly(
            observer,
            attacker
        )
            if not IsValidPlayer(observer) or
                not IsValidPlayer(attacker) then

                return false
            end

            local relationship =
                GameMode.GetRelationship(
                    observer,
                    attacker
                )

            return relationship == "ally"
        end

        --------------------------------------------------
        -- WITNESS: EVIDENCE COOLDOWN
        --------------------------------------------------

        local function CanRecordDamageEvidence(
            knowledge,
            attacker,
            victim
        )
            if not istable(knowledge.DamageCooldowns) then

                knowledge.DamageCooldowns = {}
            end

            local attackerCooldown =
                knowledge.DamageCooldowns[attacker]

            if not attackerCooldown then

                attackerCooldown = {}

                knowledge.DamageCooldowns[attacker] =
                    attackerCooldown
            end

            local now = CurTime()

            local nextAllowed =
                attackerCooldown[victim] or 0

            if now < nextAllowed then
                return false
            end

            attackerCooldown[victim] =
                now + DAMAGE_EVIDENCE_COOLDOWN

            return true
        end

        --------------------------------------------------
        -- WITNESS: VERIFY A SINGLE OBSERVER
        --------------------------------------------------

        local function CanObserverWitness(
            observer,
            attacker,
            victim
        )
            if not IsValidPlayer(observer) or
                not IsValidPlayer(attacker) or
                not IsValidPlayer(victim) then

                return false, "invalid"
            end

            if observer == attacker or
                observer == victim then

                return false, "invalid"
            end

            --------------------------------------------------
            -- OBSERVER MUST BE ABLE TO ACT
            --------------------------------------------------

            if not GameMode.CanBotAct(observer) then
                return false, "inactive"
            end

            --------------------------------------------------
            -- GET CURRENT POSITIONS
            --------------------------------------------------

            local attackerPosition =
                GetEntityCenter(attacker)

            local victimPosition =
                GetEntityCenter(victim)

            if not isvector(attackerPosition) or
                not isvector(victimPosition) then

                return false, "invalid"
            end

            --------------------------------------------------
            -- ATTACKER VISIBILITY
            --------------------------------------------------

            local attackerVisible, attackerResult =
                CanSeePlayer(
                    observer,
                    attacker,
                    attackerPosition,
                    tonumber(CONFIG.HomicideWitnessMaxDistance) or 1400
                )

            if not attackerVisible then
                return false, attackerResult
            end

            --------------------------------------------------
            -- VICTIM VISIBILITY
            --------------------------------------------------

            local victimVisible, victimResult =
                CanSeePlayer(
                    observer,
                    victim,
                    victimPosition,
                    tonumber(CONFIG.HomicideWitnessMaxDistance) or 1400
                )

            if not victimVisible then
                return false, victimResult
            end

            --------------------------------------------------
            -- EVENT OBSERVATION CONFIRMED
            --------------------------------------------------

            local totalDistance =
                attackerResult + victimResult

            return true, {

                AttackerPosition = attackerPosition,

                VictimPosition = victimPosition,

                AttackerDistance = attackerResult,

                VictimDistance = victimResult,

                AverageDistance = totalDistance * 0.5
            }
        end

        --------------------------------------------------
        -- WITNESS: RECORD VERIFIED EVENT
        --------------------------------------------------

        local function RecordVerifiedWitness(
            observer,
            state,
            attacker,
            victim,
            event
        )
            local knowledge =
                API.EnsureState(
                    observer,
                    state
                )

            if not knowledge or not knowledge.Active then
                return false
            end

            --------------------------------------------------
            -- DO NOT ACCUSE KNOWN ALLIES
            --------------------------------------------------

            if IsKnownAlly(
                observer,
                attacker
            ) then

                API.WitnessStatistics.RejectedKnownAlly =
                    API.WitnessStatistics.RejectedKnownAlly + 1

                return false
            end

            --------------------------------------------------
            -- DAMAGE EVENT COOLDOWN
            --------------------------------------------------

            if event.Type == "witnessed_attack" then

                if not CanRecordDamageEvidence(
                    knowledge,
                    attacker,
                    victim
                ) then

                    API.WitnessStatistics.RejectedCooldown =
                        API.WitnessStatistics.RejectedCooldown + 1

                    return false
                end
            end

            --------------------------------------------------
            -- WITNESS DETAILS
            --------------------------------------------------

            local now = CurTime()

            local details = {

                Attacker = attacker:Nick(),

                Victim = victim:Nick(),

                AttackerEntity = attacker,

                VictimEntity = victim,

                WitnessDistance =
                    event.WitnessDistance,

                AttackerDistance =
                    event.AttackerDistance,

                VictimDistance =
                    event.VictimDistance,

                AttackerPosition =
                    event.AttackerPosition,

                VictimPosition =
                    event.VictimPosition,

                ImpactPosition =
                    event.ImpactPosition,

                WeaponClass =
                    event.WeaponClass,

                InflictorClass =
                    event.InflictorClass,

                Damage =
                    event.Damage,

                WitnessedAt = now
            }

            --------------------------------------------------
            -- RECORD EVIDENCE
            --------------------------------------------------

            local weight = event.Weight or 8

            local recorded = API.RecordEvidence(
                observer,
                attacker,
                event.Type,
                weight,
                details
            )

            if not recorded then
                return false
            end

            --------------------------------------------------
            -- PER-BOT WITNESS HISTORY
            --------------------------------------------------

            knowledge.LastWitnessedEvent = now

            knowledge.LastWitness = {

                Type = event.Type,

                Attacker = attacker,

                Victim = victim,

                At = now,

                WitnessDistance =
                    event.WitnessDistance,

                WeaponClass =
                    event.WeaponClass,

                Damage =
                    event.Damage,

                ImpactPosition =
                    event.ImpactPosition
            }

            --------------------------------------------------
            -- GLOBAL STATISTICS
            --------------------------------------------------

            if event.Type == "witnessed_attack" then

                API.WitnessStatistics.WitnessedAttacks =
                    API.WitnessStatistics.WitnessedAttacks + 1

            elseif event.Type == "witnessed_kill" then

                API.WitnessStatistics.WitnessedKills =
                    API.WitnessStatistics.WitnessedKills + 1
            end

            API.WitnessStatistics.LastWitness = {

                Observer = observer:Nick(),

                Attacker = attacker:Nick(),

                Victim = victim:Nick(),

                Type = event.Type,

                At = now,

                Distance = event.WitnessDistance
            }

            return true
        end

        --------------------------------------------------
        -- WITNESS: EVALUATE EVENT
        --------------------------------------------------

        local function EvaluateWitnessEvent(
            attacker,
            victim,
            event
        )
            if CONFIG.HomicideWitnessEnabled == false then
                return
            end

            if not IsHomicideActive() then
                return
            end

            if not IsValidPlayer(attacker) or
                not IsValidPlayer(victim) or
                attacker == victim then

                API.WitnessStatistics.RejectedInvalidEvent =
                    API.WitnessStatistics.RejectedInvalidEvent + 1

                return
            end

            --------------------------------------------------
            -- ITERATE MANAGED BOTS
            --------------------------------------------------

            for bot, state in pairs(framework.Bots) do

                if not IsValidPlayer(bot) or
                    bot == attacker or
                    bot == victim then

                    continue
                end

                API.WitnessStatistics.ObserverChecks =
                    API.WitnessStatistics.ObserverChecks + 1

                --------------------------------------------------
                -- VERIFY DIRECT OBSERVATION
                --------------------------------------------------

                local witnessed, result =
                    CanObserverWitness(
                        bot,
                        attacker,
                        victim
                    )

                if not witnessed then

                    if result == "inactive" then

                        API.WitnessStatistics.RejectedInactiveObserver =
                            API.WitnessStatistics.RejectedInactiveObserver + 1

                    elseif result == "out_of_range" then

                        API.WitnessStatistics.RejectedOutOfRange =
                            API.WitnessStatistics.RejectedOutOfRange + 1

                    elseif result == "outside_view" then

                        API.WitnessStatistics.RejectedOutsideView =
                            API.WitnessStatistics.RejectedOutsideView + 1

                    elseif result == "blocked" then

                        API.WitnessStatistics.RejectedBlocked =
                            API.WitnessStatistics.RejectedBlocked + 1
                    end

                    continue
                end

                --------------------------------------------------
                -- ATTACH OBSERVER DETAILS
                --------------------------------------------------

                event.AttackerPosition =
                    result.AttackerPosition

                event.VictimPosition =
                    result.VictimPosition

                event.AttackerDistance =
                    result.AttackerDistance

                event.VictimDistance =
                    result.VictimDistance

                event.WitnessDistance =
                    result.AverageDistance

                --------------------------------------------------
                -- RECORD EVIDENCE
                --------------------------------------------------

                RecordVerifiedWitness(
                    bot,
                    state,
                    attacker,
                    victim,
                    event
                )
            end
        end

        --------------------------------------------------
        -- WITNESS: QUEUE EVENT EVALUATION
        --------------------------------------------------

        local function QueueWitnessEvent(
            attacker,
            victim,
            event
        )
            if CONFIG.HomicideWitnessEnabled == false then
                return
            end

            if not IsHomicideActive() then
                return
            end

            if not IsValidPlayer(attacker) or
                not IsValidPlayer(victim) or
                attacker == victim then

                return
            end

            API.WitnessStatistics.QueuedEvaluations =
                API.WitnessStatistics.QueuedEvaluations + 1

            --------------------------------------------------
            -- DEFER TRANSFORM INSPECTION
            --------------------------------------------------

            -- Garry's Mod can report incorrect attacker
            -- transforms inside damage hooks. Evaluate
            -- visibility on the following timer tick.
            --
            -- Damage position and event metadata were captured
            -- in the original hook and remain attached to event.

            timer.Simple(0, function()

                if not IsHomicideActive() then
                    return
                end

                if not IsValidPlayer(attacker) or
                    not IsValidPlayer(victim) then

                    return
                end

                EvaluateWitnessEvent(
                    attacker,
                    victim,
                    event
                )
            end)
        end

        --------------------------------------------------
        -- WITNESS: CAPTURE DAMAGE EVENT
        --------------------------------------------------

        hook.Remove(
            "EntityTakeDamage",
            "ZCAI.HomicideKnowledge.EntityTakeDamage"
        )

        hook.Remove(
            "PostEntityTakeDamage",
            "ZCAI.HomicideKnowledge.PostEntityTakeDamage"
        )

        hook.Add(
            "PostEntityTakeDamage",
            "ZCAI.HomicideKnowledge.PostEntityTakeDamage",
            function(victim, damageInfo, wasDamageTaken)

                if CONFIG.HomicideWitnessEnabled == false then
                    return
                end

                if not IsHomicideActive() then
                    return
                end

                if not IsValidPlayer(victim) or
                    not damageInfo then

                    return
                end

                local attacker =
                    GetDamageInfoValue(
                        damageInfo,
                        "GetAttacker"
                    )

                if not IsValidPlayer(attacker) or
                    attacker == victim then

                    return
                end

                API.WitnessStatistics.DamageEvents =
                    API.WitnessStatistics.DamageEvents + 1

                --------------------------------------------------
                -- ACTUAL DAMAGE CHECK
                --------------------------------------------------

                if wasDamageTaken ~= true then
                    return
                end

                local damage =
                    tonumber(
                        GetDamageInfoValue(
                            damageInfo,
                            "GetDamage"
                        )
                    ) or 0

                if damage <= 0 then
                    return
                end

                API.WitnessStatistics.DamageTakenEvents =
                    API.WitnessStatistics.DamageTakenEvents + 1

                --------------------------------------------------
                -- CAPTURE IMPACT POSITION
                --------------------------------------------------

                local impactPosition =
                    GetDamageInfoValue(
                        damageInfo,
                        "GetDamagePosition"
                    )

                if not isvector(impactPosition) then
                    impactPosition = nil
                end

                --------------------------------------------------
                -- CAPTURE WEAPON
                --------------------------------------------------

                local weapon =
                    GetDamageInfoValue(
                        damageInfo,
                        "GetWeapon"
                    )

                local weaponClass = nil

                if IsValid(weapon) then

                    weaponClass = weapon:GetClass()
                end

                --------------------------------------------------
                -- CAPTURE INFLICTOR
                --------------------------------------------------

                local inflictor =
                    GetDamageInfoValue(
                        damageInfo,
                        "GetInflictor"
                    )

                local inflictorClass = nil

                if IsValid(inflictor) then

                    inflictorClass = inflictor:GetClass()
                end

                --------------------------------------------------
                -- EVENT INFORMATION
                --------------------------------------------------

                local event = {

                    Type = "witnessed_attack",

                    Weight = 8,

                    Damage = damage,

                    ImpactPosition = impactPosition,

                    WeaponClass = weaponClass,

                    InflictorClass = inflictorClass
                }

                QueueWitnessEvent(
                    attacker,
                    victim,
                    event
                )
            end
        )

        --------------------------------------------------
        -- WITNESS: CAPTURE PLAYER DEATH
        --------------------------------------------------

        hook.Remove(
            "PlayerDeath",
            "ZCAI.HomicideKnowledge.PlayerDeath"
        )

        hook.Add(
            "PlayerDeath",
            "ZCAI.HomicideKnowledge.PlayerDeath",
            function(victim, inflictor, attacker)

                if CONFIG.HomicideWitnessEnabled == false then
                    return
                end

                if not IsHomicideActive() then
                    return
                end

                if not IsValidPlayer(victim) or
                    not IsValidPlayer(attacker) or
                    attacker == victim then

                    return
                end

                API.WitnessStatistics.KillEvents =
                    API.WitnessStatistics.KillEvents + 1

                local inflictorClass = nil

                if IsValid(inflictor) then

                    inflictorClass = inflictor:GetClass()
                end

                --------------------------------------------------
                -- KILL EVENT
                --------------------------------------------------

                local event = {

                    Type = "witnessed_kill",

                    Weight = 30,

                    Damage = nil,

                    ImpactPosition = nil,

                    WeaponClass = nil,

                    InflictorClass = inflictorClass
                }

                QueueWitnessEvent(
                    attacker,
                    victim,
                    event
                )
            end
        )

        --------------------------------------------------
        -- BOT CREATED
        --------------------------------------------------

        self.OnBotCreated = function(module, bot, state)

            state.homicideKnowledge =
                CreateKnowledgeState()
        end

        --------------------------------------------------
        -- BOT SPAWN
        --------------------------------------------------

        self.OnBotSpawn = function(module, bot, state)

            state.homicideKnowledge =
                CreateKnowledgeState()
        end

        --------------------------------------------------
        -- BOT DEATH
        --------------------------------------------------

        self.OnBotDeath = function(module, bot, state)

            if state.homicideKnowledge then

                state.homicideKnowledge.Active = false
            end
        end

        --------------------------------------------------
        -- ROUND INACTIVE
        --------------------------------------------------

        self.OnBotRoundInactive = function(
            module,
            bot,
            state
        )
            if state.homicideKnowledge then

                state.homicideKnowledge.Active = false
            end
        end

        --------------------------------------------------
        -- BOT THINK
        --------------------------------------------------

        self.OnBotThink = function(module, bot, state)

            if CONFIG.HomicideKnowledgeEnabled == false then
                return
            end

            if not IsHomicideActive() then

                if state.homicideKnowledge then

                    state.homicideKnowledge.Active = false
                end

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

            if now - (knowledge.LastUpdate or 0) <
                KNOWLEDGE_INTERVAL then

                return
            end

            API.UpdateBot(
                bot,
                state
            )
        end

        --------------------------------------------------
        -- DIAGNOSTIC COMMAND: KNOWLEDGE
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_homicide_knowledge",
            function(ply)

                if not framework.IsAuthorized(ply) then
                    return
                end

                Log("========== HOMICIDE KNOWLEDGE ==========")

                for bot, state in pairs(framework.Bots) do

                    if not IsValid(bot) then
                        continue
                    end

                    local knowledge =
                        API.GetState(bot)

                    if not knowledge then
                        continue
                    end

                    Log("----------------------------------------")

                    Log("Bot: " .. bot:Nick())

                    Log("Active: " .. tostring(knowledge.Active))

                    Log("Own role: " .. tostring(knowledge.OwnRole))

                    Log(
                        "Main traitor: " ..
                        tostring(knowledge.IsMainTraitor)
                    )

                    Log(
                        "Gunner: " ..
                        tostring(knowledge.IsGunner)
                    )

                    Log(
                        "Police: " ..
                        tostring(knowledge.IsPolice)
                    )

                    Log(
                        "Variant: " ..
                        tostring(knowledge.Variant)
                    )

                    --------------------------------------------------
                    -- TRAITOR-ONLY INFORMATION
                    --------------------------------------------------

                    if knowledge.IsTraitor then

                        Log(
                            "Expected traitors: " ..
                            tostring(knowledge.ExpectedTraitorCount)
                        )

                        Log(
                            "Expected accomplices: " ..
                            tostring(knowledge.ExpectedOtherTraitors)
                        )

                        if knowledge.SecretWords then

                            Log(
                                "Secret word 1: " ..
                                tostring(knowledge.SecretWords.First)
                            )

                            Log(
                                "Secret word 2: " ..
                                tostring(knowledge.SecretWords.Second)
                            )
                        end

                    else

                        Log(
                            "Traitor-only information: unavailable"
                        )
                    end

                    --------------------------------------------------
                    -- KNOWN TRAITORS
                    --------------------------------------------------

                    Log(
                        "Known traitors: " ..
                        #knowledge.KnownTraitors
                    )

                    for _, target in ipairs(
                        knowledge.KnownTraitors
                    ) do

                        if IsValid(target) then

                            Log(
                                "  [KNOWN TRAITOR] " ..
                                target:Nick()
                            )
                        end
                    end

                    --------------------------------------------------
                    -- KNOWN NON-TRAITORS
                    --------------------------------------------------

                    Log(
                        "Known non-traitors: " ..
                        #knowledge.KnownNonTraitors
                    )

                    for _, target in ipairs(
                        knowledge.KnownNonTraitors
                    ) do

                        if IsValid(target) then

                            Log(
                                "  [KNOWN NON-TRAITOR] " ..
                                target:Nick()
                            )
                        end
                    end

                    --------------------------------------------------
                    -- UNIDENTIFIED PLAYERS
                    --------------------------------------------------

                    Log(
                        "Unidentified players: " ..
                        #knowledge.UnidentifiedPlayers
                    )

                    for _, target in ipairs(
                        knowledge.UnidentifiedPlayers
                    ) do

                        if IsValid(target) then

                            Log(
                                "  [UNKNOWN] " ..
                                target:Nick()
                            )
                        end
                    end

                    --------------------------------------------------
                    -- SUSPICIOUS PLAYERS
                    --------------------------------------------------

                    Log(
                        "Suspicious players: " ..
                        #knowledge.SuspiciousPlayers
                    )

                    for _, target in ipairs(
                        knowledge.SuspiciousPlayers
                    ) do

                        if not IsValid(target) then
                            continue
                        end

                        local record =
                            knowledge.Players[target]

                        Log(
                            "  [SUSPECT] " ..
                            target:Nick() ..
                            " | Suspicion: " ..
                            math.floor(record.Suspicion or 0) ..
                            " | Evidence records: " ..
                            #(record.Evidence or {})
                        )
                    end

                    --------------------------------------------------
                    -- LAST WITNESSED EVENT
                    --------------------------------------------------

                    if knowledge.LastWitness then

                        local witness =
                            knowledge.LastWitness

                        Log(
                            "Last witnessed event: " ..
                            tostring(witness.Type)
                        )

                        Log(
                            "  Attacker: " ..
                            tostring(
                                IsValid(witness.Attacker) and
                                witness.Attacker:Nick() or
                                "invalid"
                            )
                        )

                        Log(
                            "  Victim: " ..
                            tostring(
                                IsValid(witness.Victim) and
                                witness.Victim:Nick() or
                                "invalid"
                            )
                        )

                        Log(
                            "  Time: " ..
                            tostring(witness.At)
                        )

                        Log(
                            "  Distance: " ..
                            tostring(witness.WitnessDistance)
                        )
                    end
                end

                Log("========================================")
            end
        )

        --------------------------------------------------
        -- DIAGNOSTIC COMMAND: WITNESS STATISTICS
        --------------------------------------------------

        concommand.Add(
            "zcity_ai_homicide_witness",
            function(ply, cmd, args)

                if not framework.IsAuthorized(ply) then
                    return
                end

                if string.lower(args[1] or "") == "reset" then

                    API.ResetWitnessStatistics()

                    Log("Witness statistics reset.")

                    return
                end

                local stats =
                    API.WitnessStatistics

                Log("========== HOMICIDE WITNESS ==========")

                Log(
                    "Enabled: " ..
                    tostring(CONFIG.HomicideWitnessEnabled)
                )

                Log(
                    "Max distance: " ..
                    tostring(CONFIG.HomicideWitnessMaxDistance)
                )

                Log(
                    "Require FOV: " ..
                    tostring(CONFIG.HomicideWitnessRequireFOV)
                )

                Log(
                    "FOV dot threshold: " ..
                    tostring(CONFIG.HomicideWitnessFOVDot)
                )

                Log(
                    "Require line of sight: " ..
                    tostring(CONFIG.HomicideWitnessRequireLineOfSight)
                )

                Log("--------------------------------------")

                Log(
                    "Damage events: " ..
                    stats.DamageEvents
                )

                Log(
                    "Damage actually taken: " ..
                    stats.DamageTakenEvents
                )

                Log(
                    "Player death events: " ..
                    stats.KillEvents
                )

                Log(
                    "Queued evaluations: " ..
                    stats.QueuedEvaluations
                )

                Log(
                    "Observer checks: " ..
                    stats.ObserverChecks
                )

                Log(
                    "Witnessed attacks: " ..
                    stats.WitnessedAttacks
                )

                Log(
                    "Witnessed kills: " ..
                    stats.WitnessedKills
                )

                Log("--------------------------------------")

                Log(
                    "Rejected - inactive observer: " ..
                    stats.RejectedInactiveObserver
                )

                Log(
                    "Rejected - out of range: " ..
                    stats.RejectedOutOfRange
                )

                Log(
                    "Rejected - outside view: " ..
                    stats.RejectedOutsideView
                )

                Log(
                    "Rejected - blocked line of sight: " ..
                    stats.RejectedBlocked
                )

                Log(
                    "Rejected - known ally: " ..
                    stats.RejectedKnownAlly
                )

                Log(
                    "Rejected - cooldown: " ..
                    stats.RejectedCooldown
                )

                Log(
                    "Rejected - invalid event: " ..
                    stats.RejectedInvalidEvent
                )

                --------------------------------------------------
                -- LAST WITNESS
                --------------------------------------------------

                if stats.LastWitness then

                    Log("--------------------------------------")

                    Log(
                        "Last recorded witness:"
                    )

                    Log(
                        "  Observer: " ..
                        tostring(stats.LastWitness.Observer)
                    )

                    Log(
                        "  Attacker: " ..
                        tostring(stats.LastWitness.Attacker)
                    )

                    Log(
                        "  Victim: " ..
                        tostring(stats.LastWitness.Victim)
                    )

                    Log(
                        "  Event: " ..
                        tostring(stats.LastWitness.Type)
                    )

                    Log(
                        "  Distance: " ..
                        tostring(stats.LastWitness.Distance)
                    )

                    Log(
                        "  Time: " ..
                        tostring(stats.LastWitness.At)
                    )
                else

                    Log("Last recorded witness: none")
                end

                Log("--------------------------------------")

                Log(
                    "Use zcity_ai_homicide_witness reset to clear statistics."
                )

                Log("======================================")
            end
        )

        --------------------------------------------------
        -- INITIALIZATION
        --------------------------------------------------

        Log("Homicide knowledge system initialized.")

        Log(
            "Knowledge update interval: " ..
            KNOWLEDGE_INTERVAL
        )

        Log(
            "Evidence lifetime: " ..
            EVIDENCE_LIFETIME
        )

        Log(
            "Witness detection: " ..
            tostring(CONFIG.HomicideWitnessEnabled)
        )

        Log(
            "Witness maximum distance: " ..
            tostring(CONFIG.HomicideWitnessMaxDistance)
        )

        Log(
            "Witness field-of-view verification: " ..
            tostring(CONFIG.HomicideWitnessRequireFOV)
        )

        Log(
            "Witness line-of-sight verification: " ..
            tostring(CONFIG.HomicideWitnessRequireLineOfSight)
        )

        Log("Automatic role omniscience: disabled.")

        return true
    end
})