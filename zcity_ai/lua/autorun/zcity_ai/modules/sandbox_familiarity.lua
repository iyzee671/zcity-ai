--[[
    ZCAI - Sandbox Familiarity Memory
    Version: 0.1.0

    Stores each bot's own interaction history with individual players.

    Familiarity is deliberately independent from disposition:
      - Familiarity measures remembered contact and recency.
      - Disposition remains neutral/friendly/hostile as set by the
        separate Social Relationships system.
      - A repeated greeting never creates an ally automatically.

    The memory is session-scoped and per bot. It does not create shared
    server-wide knowledge or persist personal data across map restarts.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("sandbox_familiarity", {

    Priority = 52,

    Dependencies = {
        "bot_management",
        "social_relationships"
    },

    Initialize = function(self, framework)

        local Social = framework.SocialRelationships

        if not istable(Social) or
            not isfunction(Social.GetDisposition) then
            framework.Log("[SANDBOX FAMILIARITY] Social relationships API unavailable.")
            return false
        end

        local API = {}

        API.Version = "0.1.0"

        API.Settings = {
            MaximumContactsPerBot = 64,
            MaximumHistoryPerContact = 12,
            ContactRetention = 30 * 24 * 60 * 60,
            FamiliarityHalfLife = 7 * 24 * 60 * 60,
            PruneInterval = 30,
            MaximumListedContacts = 8
        }

        API.Statistics = {
            InteractionsRecorded = 0,
            ResponsesRecorded = 0,
            ContactsCreated = 0,
            ContactsPruned = 0,
            InvalidEvents = 0
        }

        framework.SandboxFamiliarity = API

        local function Log(message)
            framework.Log("[SANDBOX FAMILIARITY] " .. tostring(message))
        end

        local function NormalizeEvent(event)
            if not istable(event) then return nil end

            local direction = string.lower(string.Trim(tostring(event.Direction or "")))
            if direction ~= "inbound" and direction ~= "outbound" then
                return nil
            end

            local kind = string.lower(string.Trim(tostring(event.Kind or "")))
            if kind == "" or #kind > 48 then
                return nil
            end

            local channel = string.lower(string.Trim(tostring(event.Channel or "unknown")))
            if channel == "" then channel = "unknown" end

            return {
                Direction = direction,
                Kind = kind,
                Channel = channel,
                Detail = isstring(event.Detail) and string.sub(event.Detail, 1, 128) or nil,
                Result = isstring(event.Result) and string.sub(event.Result, 1, 48) or nil
            }
        end

        function API.CreateState()
            return {
                Schema = 1,
                Contacts = {},
                LastPruneAt = 0,
                Statistics = {
                    InteractionsRecorded = 0,
                    ResponsesRecorded = 0,
                    ContactsCreated = 0,
                    ContactsPruned = 0,
                    InvalidEvents = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.sandboxFamiliarity) or
                state.sandboxFamiliarity.Schema ~= 1 then
                state.sandboxFamiliarity = API.CreateState()
            end

            local familiarity = state.sandboxFamiliarity
            familiarity.Contacts = istable(familiarity.Contacts) and familiarity.Contacts or {}
            familiarity.Statistics = istable(familiarity.Statistics) and
                familiarity.Statistics or {}

            local statisticKeys = {
                "InteractionsRecorded",
                "ResponsesRecorded",
                "ContactsCreated",
                "ContactsPruned",
                "InvalidEvents"
            }

            for _, key in ipairs(statisticKeys) do
                familiarity.Statistics[key] =
                    tonumber(familiarity.Statistics[key]) or 0
            end

            return familiarity
        end

        function API.CalculateScore(interactionCount, lastInteractionAt, now)
            interactionCount = math.max(math.floor(tonumber(interactionCount) or 0), 0)
            if interactionCount == 0 then return 0 end

            now = tonumber(now) or CurTime()
            lastInteractionAt = tonumber(lastInteractionAt) or now

            local repetitions = 12 + 15 * (math.log(interactionCount) / math.log(2))
            local age = math.max(now - lastInteractionAt, 0)
            local decay = math.pow(
                0.5,
                age / API.Settings.FamiliarityHalfLife
            )

            return math.Clamp(repetitions * decay, 0, 100)
        end

        function API.GetLevel(score)
            score = math.max(tonumber(score) or 0, 0)

            if score <= 0 then return "unknown" end
            if score < 20 then return "new_contact" end
            if score < 50 then return "acquaintance" end
            if score < 80 then return "familiar" end

            return "well_known"
        end

        local function EvictOldestContact(familiarity)
            local oldestIndex
            local oldestAt = math.huge

            for index, contact in pairs(familiarity.Contacts) do
                local at = istable(contact) and
                    tonumber(contact.LastInteractionAt) or 0

                if at < oldestAt then
                    oldestAt = at
                    oldestIndex = index
                end
            end

            if oldestIndex then
                familiarity.Contacts[oldestIndex] = nil
                familiarity.Statistics.ContactsPruned =
                    familiarity.Statistics.ContactsPruned + 1
                API.Statistics.ContactsPruned =
                    API.Statistics.ContactsPruned + 1
                return true
            end

            return false
        end

        local function GetOrCreateContact(familiarity, target, now)
            local index = target:EntIndex()
            local contact = familiarity.Contacts[index]

            if istable(contact) then
                if contact.Entity ~= target or
                    contact.EntityIndex ~= index or
                    not IsValid(contact.Entity) then
                    familiarity.Contacts[index] = nil
                    contact = nil
                end
            end

            if contact then
                return contact, false
            end

            if table.Count(familiarity.Contacts) >=
                API.Settings.MaximumContactsPerBot then
                EvictOldestContact(familiarity)
            end

            contact = {
                Entity = target,
                EntityIndex = index,
                FirstInteractionAt = now,
                LastInteractionAt = now,
                InteractionCount = 0,
                InboundCount = 0,
                OutboundCount = 0,
                ResponsesSent = 0,
                EventCounts = {},
                History = {},
                LastResponseAt = nil,
                LastResponseKind = nil
            }

            familiarity.Contacts[index] = contact
            familiarity.Statistics.ContactsCreated =
                familiarity.Statistics.ContactsCreated + 1
            API.Statistics.ContactsCreated =
                API.Statistics.ContactsCreated + 1

            return contact, true
        end

        function API.RecordInteraction(bot, state, target, event, now)
            if not IsValid(bot) or
                not bot:IsPlayer() or
                not IsValid(target) or
                not target:IsPlayer() or
                bot == target then
                API.Statistics.InvalidEvents = API.Statistics.InvalidEvents + 1
                return false, "invalid_actor"
            end

            local normalized = NormalizeEvent(event)
            if not normalized then
                API.Statistics.InvalidEvents = API.Statistics.InvalidEvents + 1
                return false, "invalid_event"
            end

            local familiarity = API.EnsureState(bot, state)
            if not familiarity then
                API.Statistics.InvalidEvents = API.Statistics.InvalidEvents + 1
                return false, "familiarity_state_unavailable"
            end

            now = tonumber(now) or CurTime()

            local contact = GetOrCreateContact(familiarity, target, now)
            contact.InteractionCount = contact.InteractionCount + 1
            contact.LastInteractionAt = now

            if normalized.Direction == "inbound" then
                contact.InboundCount = contact.InboundCount + 1
            else
                contact.OutboundCount = contact.OutboundCount + 1
            end

            contact.EventCounts[normalized.Kind] =
                (contact.EventCounts[normalized.Kind] or 0) + 1

            local historyEntry = {
                At = now,
                Direction = normalized.Direction,
                Kind = normalized.Kind,
                Channel = normalized.Channel,
                Detail = normalized.Detail,
                Result = normalized.Result
            }

            contact.History[#contact.History + 1] = historyEntry

            while #contact.History > API.Settings.MaximumHistoryPerContact do
                table.remove(contact.History, 1)
            end

            familiarity.Statistics.InteractionsRecorded =
                familiarity.Statistics.InteractionsRecorded + 1
            API.Statistics.InteractionsRecorded =
                API.Statistics.InteractionsRecorded + 1

            return true, contact
        end

        -- Attach the bot's reply to the existing inbound event. A response
        -- enriches the exchange but is not counted as another player contact.
        function API.RecordResponse(bot, state, target, response, now)
            if not IsValid(bot) or
                not IsValid(target) or
                bot == target then
                return false, "invalid_actor"
            end

            local familiarity = API.EnsureState(bot, state)
            if not familiarity then
                return false, "familiarity_state_unavailable"
            end

            local index = target:EntIndex()
            local contact = familiarity.Contacts[index]

            if not istable(contact) or
                contact.Entity ~= target or
                contact.EntityIndex ~= index then
                return false, "contact_not_found"
            end

            response = istable(response) and response or {}
            now = tonumber(now) or CurTime()

            contact.ResponsesSent = (contact.ResponsesSent or 0) + 1
            contact.LastResponseAt = now
            contact.LastResponseKind = isstring(response.Kind) and
                response.Kind or "social_reply"

            for i = #contact.History, 1, -1 do
                local entry = contact.History[i]
                if istable(entry) and
                    entry.Direction == "inbound" and
                    not entry.ResponseAt and
                    now - (entry.At or now) <= 15 then

                    entry.ResponseAt = now
                    entry.ResponseKind = contact.LastResponseKind
                    entry.ResponseGesturePlayed = response.GesturePlayed == true
                    entry.ResponsePhrasePlayed = response.PhrasePlayed == true
                    break
                end
            end

            familiarity.Statistics.ResponsesRecorded =
                familiarity.Statistics.ResponsesRecorded + 1
            API.Statistics.ResponsesRecorded =
                API.Statistics.ResponsesRecorded + 1

            return true, contact
        end

        function API.GetContact(bot, state, target, now)
            if not IsValid(bot) or not IsValid(target) then return nil end

            local familiarity = API.EnsureState(bot, state)
            if not familiarity then return nil end

            local contact = familiarity.Contacts[target:EntIndex()]
            if not istable(contact) or
                contact.Entity ~= target or
                contact.EntityIndex ~= target:EntIndex() then
                return nil
            end

            now = tonumber(now) or CurTime()

            local copy = table.Copy(contact)
            copy.FamiliarityScore = API.CalculateScore(
                contact.InteractionCount,
                contact.LastInteractionAt,
                now
            )
            copy.FamiliarityLevel = API.GetLevel(copy.FamiliarityScore)

            return copy
        end

        function API.Prune(bot, state, now, force)
            local familiarity = API.EnsureState(bot, state)
            if not familiarity then return 0 end

            now = tonumber(now) or CurTime()

            if not force and
                now - (familiarity.LastPruneAt or 0) <
                    API.Settings.PruneInterval then
                return 0
            end

            familiarity.LastPruneAt = now
            local removed = 0

            for index, contact in pairs(familiarity.Contacts) do
                local invalid = not istable(contact) or
                    not IsValid(contact.Entity) or
                    contact.EntityIndex ~= (IsValid(contact.Entity) and
                        contact.Entity:EntIndex() or -1)

                local expired = istable(contact) and
                    now - (contact.LastInteractionAt or 0) >
                        API.Settings.ContactRetention

                if invalid or expired then
                    familiarity.Contacts[index] = nil
                    removed = removed + 1
                end
            end

            familiarity.Statistics.ContactsPruned =
                familiarity.Statistics.ContactsPruned + removed
            API.Statistics.ContactsPruned =
                API.Statistics.ContactsPruned + removed

            return removed
        end

        function API.GetStatus(bot, state, now)
            local familiarity = API.EnsureState(bot, state)
            if not familiarity then return nil end

            now = tonumber(now) or CurTime()

            local status = {
                Version = API.Version,
                ContactCount = 0,
                Levels = {
                    NewContact = 0,
                    Acquaintance = 0,
                    Familiar = 0,
                    WellKnown = 0
                },
                Contacts = {},
                Statistics = table.Copy(familiarity.Statistics)
            }

            for _, contact in pairs(familiarity.Contacts) do
                if not istable(contact) or not IsValid(contact.Entity) then
                    continue
                end

                local score = API.CalculateScore(
                    contact.InteractionCount,
                    contact.LastInteractionAt,
                    now
                )
                local level = API.GetLevel(score)

                status.ContactCount = status.ContactCount + 1

                if level == "new_contact" then
                    status.Levels.NewContact = status.Levels.NewContact + 1
                elseif level == "acquaintance" then
                    status.Levels.Acquaintance = status.Levels.Acquaintance + 1
                elseif level == "familiar" then
                    status.Levels.Familiar = status.Levels.Familiar + 1
                elseif level == "well_known" then
                    status.Levels.WellKnown = status.Levels.WellKnown + 1
                end

                status.Contacts[#status.Contacts + 1] = {
                    Entity = contact.Entity,
                    Name = contact.Entity:Nick(),
                    InteractionCount = contact.InteractionCount,
                    InboundCount = contact.InboundCount,
                    OutboundCount = contact.OutboundCount,
                    ResponsesSent = contact.ResponsesSent or 0,
                    FirstInteractionAt = contact.FirstInteractionAt,
                    LastInteractionAt = contact.LastInteractionAt,
                    LastResponseAt = contact.LastResponseAt,
                    LastResponseKind = contact.LastResponseKind,
                    FamiliarityScore = score,
                    FamiliarityLevel = level,
                    EventCounts = table.Copy(contact.EventCounts)
                }
            end

            table.sort(status.Contacts, function(a, b)
                if a.FamiliarityScore == b.FamiliarityScore then
                    return a.InteractionCount > b.InteractionCount
                end

                return a.FamiliarityScore > b.FamiliarityScore
            end)

            return status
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
            local previousGlobalStatistics = table.Copy(API.Statistics)

            Check(
                "No interactions means unknown familiarity",
                API.CalculateScore(0, nil, now) == 0 and
                    API.GetLevel(0) == "unknown",
                "No contact history is not treated as a relationship."
            )

            local firstScore = API.CalculateScore(1, now, now)
            local repeatedScore = API.CalculateScore(4, now, now)
            Check(
                "Repeated interactions increase familiarity",
                repeatedScore > firstScore,
                tostring(firstScore) .. " -> " .. tostring(repeatedScore)
            )

            local decayedScore = API.CalculateScore(
                4,
                now - API.Settings.FamiliarityHalfLife,
                now
            )
            Check(
                "Familiarity decays with long gaps",
                decayedScore < repeatedScore and
                    math.abs(decayedScore - repeatedScore * 0.5) < 0.01,
                tostring(repeatedScore) .. " -> " .. tostring(decayedScore)
            )

            Check(
                "Familiarity levels are separate descriptive bands",
                API.GetLevel(10) == "new_contact" and
                    API.GetLevel(30) == "acquaintance" and
                    API.GetLevel(60) == "familiar" and
                    API.GetLevel(90) == "well_known",
                "new_contact / acquaintance / familiar / well_known"
            )

            Check(
                "Familiarity score is capped",
                API.CalculateScore(1000000, now, now) <= 100,
                tostring(API.CalculateScore(1000000, now, now))
            )

            local scratchOne = {}
            local scratchTwo = {}

            local recordSuccess = false
            local responseSuccess = false
            local contact

            if IsValid(firstBot) and IsValid(secondBot) and firstBot ~= secondBot then
                recordSuccess, contact = API.RecordInteraction(
                    firstBot,
                    scratchOne,
                    secondBot,
                    {
                        Direction = "inbound",
                        Kind = "greeting",
                        Channel = "gesture",
                        Detail = "wave",
                        Result = "observed"
                    },
                    now
                )

                responseSuccess = API.RecordResponse(
                    firstBot,
                    scratchOne,
                    secondBot,
                    {
                        Kind = "reply_to_greeting",
                        GesturePlayed = true,
                        PhrasePlayed = true
                    },
                    now + 1
                )
            end

            Check(
                "A directed interaction creates a per-bot contact",
                recordSuccess and istable(contact) and
                    contact.InteractionCount == 1 and
                    contact.InboundCount == 1,
                istable(contact) and
                    tostring(contact.InteractionCount) or "No two managed bots available."
            )

            Check(
                "A response annotates the exchange without double-counting contact",
                responseSuccess and
                    contact.InteractionCount == 1 and
                    contact.ResponsesSent == 1 and
                    contact.History[1].ResponseGesturePlayed == true,
                istable(contact) and
                    tostring(contact.InteractionCount) .. "/" ..
                    tostring(contact.ResponsesSent or 0) or "Response could not be recorded."
            )

            local secondEventSuccess = false
            if recordSuccess then
                secondEventSuccess = API.RecordInteraction(
                    firstBot,
                    scratchOne,
                    secondBot,
                    {
                        Direction = "outbound",
                        Kind = "greeting",
                        Channel = "phrase_gesture",
                        Result = "played"
                    },
                    now + 2
                )
            end

            Check(
                "Outbound interactions are counted separately",
                secondEventSuccess and
                    contact.InteractionCount == 2 and
                    contact.OutboundCount == 1,
                istable(contact) and
                    tostring(contact.InboundCount) .. "/" ..
                    tostring(contact.OutboundCount) or "No contact record."
            )

            local isolated = API.EnsureState(firstBot, scratchTwo)
            Check(
                "Familiarity memory is isolated between state instances",
                istable(isolated) and
                    isolated ~= API.EnsureState(firstBot, scratchOne) and
                    table.Count(isolated.Contacts) == 0,
                "A second state does not inherit the first state's contacts."
            )

            local copied = API.GetContact(firstBot, scratchOne, secondBot, now + 2)
            Check(
                "Contact query returns computed familiarity",
                istable(copied) and
                    copied.FamiliarityScore > 0 and
                    copied.FamiliarityLevel ~= "unknown" and
                    istable(copied.History),
                istable(copied) and
                    copied.FamiliarityLevel .. " (" ..
                    string.format("%.1f", copied.FamiliarityScore) .. ")" or "No contact."
            )

            local dispositionBefore = IsValid(firstBot) and
                IsValid(secondBot) and
                Social.GetDisposition(firstBot, secondBot) or nil

            Check(
                "Familiarity remains independent from disposition",
                IsValid(firstBot) and
                    IsValid(secondBot) and
                    Social.GetDisposition(firstBot, secondBot) == dispositionBefore,
                tostring(dispositionBefore)
            )

            -- Synthetic records use scratch states and must not pollute
            -- live global diagnostics.
            for key, value in pairs(previousGlobalStatistics) do
                API.Statistics[key] = value
            end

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

            API.Prune(bot, state, CurTime())
        end

        self.OnBotDeath = function(module, bot, state)
            -- Keep remembered contacts across deaths within this server
            -- session; only active navigation/interaction tasks are cleared.
            API.EnsureState(bot, state)
        end

        self.OnBotRemoved = function(module, bot, state)
            if istable(state) then
                state.sandboxFamiliarity = nil
            end
        end

        concommand.Add("zcity_ai_sandbox_familiarity", function(ply)
            if not framework.IsAuthorized(ply) then return end

            Log("========== SANDBOX FAMILIARITY ==========")
            Log("Version: " .. API.Version)
            Log("Memory scope: per bot, current server session")
            Log("Familiarity half-life: " ..
                tostring(API.Settings.FamiliarityHalfLife / 86400) .. " days")

            for bot, state in pairs(framework.Bots) do
                if not IsValid(bot) then continue end

                local status = API.GetStatus(bot, state)
                if not status then continue end

                Log("----------------------------------------")
                Log("Bot: " .. bot:Nick())
                Log("Known contacts: " .. status.ContactCount)
                Log("Levels - new: " .. status.Levels.NewContact ..
                    " | acquaintance: " .. status.Levels.Acquaintance ..
                    " | familiar: " .. status.Levels.Familiar ..
                    " | well-known: " .. status.Levels.WellKnown)

                for index = 1, math.min(#status.Contacts, API.Settings.MaximumListedContacts) do
                    local contact = status.Contacts[index]

                    Log(contact.Name .. " | " .. contact.FamiliarityLevel ..
                        " | score " .. string.format("%.1f", contact.FamiliarityScore) ..
                        " | interactions " .. contact.InteractionCount ..
                        " (in " .. contact.InboundCount ..
                        ", out " .. contact.OutboundCount ..
                        ", replies " .. contact.ResponsesSent .. ")")
                end

                Log("Interactions/responses/pruned: " ..
                    status.Statistics.InteractionsRecorded .. "/" ..
                    status.Statistics.ResponsesRecorded .. "/" ..
                    status.Statistics.ContactsPruned)
            end

            Log("Global interactions/responses/contacts created: " ..
                API.Statistics.InteractionsRecorded .. "/" ..
                API.Statistics.ResponsesRecorded .. "/" ..
                API.Statistics.ContactsCreated)
            Log("=========================================")
        end)

        concommand.Add("zcity_ai_sandbox_familiarity_test", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local bots = {}
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    bots[#bots + 1] = bot
                end
            end

            local result = API.RunSelfTest(bots[1], bots[2])

            Log("========== SANDBOX FAMILIARITY TEST ==========")

            for _, check in ipairs(result.Checks) do
                Log(
                    "[" .. (check.Passed and "PASS" or "FAIL") .. "] " ..
                    check.Name .. " - " .. check.Details
                )
            end

            Log("Checks: " .. #result.Checks ..
                " | passed: " .. result.Passed ..
                " | failed: " .. result.Failed)
            Log("==============================================")
        end)

        Log("Sandbox familiarity memory v" .. API.Version .. " initialized.")
        Log("Per-bot contact history is separate from social disposition.")

        return true
    end
})
