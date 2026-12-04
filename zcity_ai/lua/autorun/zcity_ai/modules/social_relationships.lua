--[[
    ZCAI - Social Relationships
    Version: 1.0.0

    Responsibilities:
      - Store entity dispositions independently for each managed bot
      - Provide neutral defaults in the Sandbox behavior profile
      - Support friendly/ally and hostile/enemy relationship overrides
      - Preserve reasons, sources, timestamps, and optional expiry
      - Keep relationship state separate between observers
      - Prune invalid or expired entity references
      - Expose diagnostics and synthetic isolation tests

    This module does not yet infer friendship, hostility, trust, reputation,
    or team membership. Those require interaction and evidence systems.

    Server-side only.
]]

if not SERVER then return end

ZCAI.RegisterModule("social_relationships", {

    Priority = 32,

    Dependencies = {
        "bot_management"
    },

    Initialize = function(self, framework)

        local CONFIG = framework.Config

        framework.SocialRelationships = {}
        local API = framework.SocialRelationships

        API.Version = "1.0.0"
        API.Schema = 1

        local DISPOSITION_ALIASES = {
            neutral = "neutral",
            friendly = "ally",
            friend = "ally",
            ally = "ally",
            hostile = "enemy",
            enemy = "enemy"
        }

        local function Log(message)
            framework.Log("[SOCIAL] " .. tostring(message))
        end

        local function NormalizeDisposition(value)
            if not isstring(value) then return nil end
            return DISPOSITION_ALIASES[string.lower(string.Trim(value))]
        end

        local function CountEntries(values)
            local count = 0
            if istable(values) then
                for _ in pairs(values) do
                    count = count + 1
                end
            end
            return count
        end

        function API.CreateState()
            return {
                Schema = API.Schema,
                Relationships = {},
                LastPruneAt = 0,
                Statistics = {
                    DispositionsSet = 0,
                    DispositionsCleared = 0,
                    ExpiredRecords = 0,
                    InvalidTargets = 0
                }
            }
        end

        function API.EnsureState(bot, state)
            if not IsValid(bot) or not istable(state) then
                return nil
            end

            if not istable(state.socialRelationships) or
                state.socialRelationships.Schema ~= API.Schema then
                state.socialRelationships = API.CreateState()
            end

            return state.socialRelationships
        end

        function API.GetState(bot)
            if not IsValid(bot) or
                not isfunction(framework.GetBotState) then
                return nil
            end

            local state = framework.GetBotState(bot)
            if not istable(state) then return nil end

            return API.EnsureState(bot, state)
        end

        function API.SetDisposition(bot, target, disposition, options)
            if not IsValid(bot) or not IsValid(target) then
                return false, "invalid_entity"
            end

            if bot == target then
                return false, "cannot_set_disposition_toward_self"
            end

            local botState = framework.GetBotState(bot)
            if not istable(botState) then
                return false, "observer_not_managed"
            end

            local normalized = NormalizeDisposition(disposition)
            if not normalized then
                return false, "invalid_disposition"
            end

            local social = API.EnsureState(bot, botState)
            if not social then
                return false, "social_state_unavailable"
            end

            options = istable(options) and options or {}

            local now = CurTime()
            local previous = social.Relationships[target]
            local expiresIn = math.max(tonumber(options.ExpiresIn) or 0, 0)
            local expiresAt = expiresIn > 0 and (now + expiresIn) or nil

            local record = {
                Entity = target,
                EntityIndex = target:EntIndex(),
                Disposition = normalized,
                Source = isstring(options.Source) and options.Source or "manual",
                Reason = isstring(options.Reason) and options.Reason or nil,
                CreatedAt = istable(previous) and previous.CreatedAt or now,
                UpdatedAt = now,
                ExpiresAt = expiresAt
            }

            social.Relationships[target] = record
            social.Statistics.DispositionsSet =
                social.Statistics.DispositionsSet + 1

            return true, record
        end

        function API.GetDisposition(bot, target)
            if not IsValid(bot) or not IsValid(target) then
                return nil
            end

            if bot == target then
                return "self"
            end

            local social = API.GetState(bot)
            if social then
                local record = social.Relationships[target]
                if istable(record) then
                    if not IsValid(record.Entity) or
                        record.EntityIndex ~= target:EntIndex() then
                        social.Relationships[target] = nil
                        social.Statistics.InvalidTargets =
                            social.Statistics.InvalidTargets + 1
                    elseif record.ExpiresAt and CurTime() >= record.ExpiresAt then
                        social.Relationships[target] = nil
                        social.Statistics.ExpiredRecords =
                            social.Statistics.ExpiredRecords + 1
                    else
                        return record.Disposition, record, false
                    end
                end
            end

            if framework.ActiveModeID == "sandbox" then
                return "neutral", nil, true
            end

            return nil
        end

        function API.ClearDisposition(bot, target)
            if not IsValid(bot) or not IsValid(target) then
                return false, "invalid_entity"
            end

            local social = API.GetState(bot)
            if not social then
                return false, "observer_not_managed"
            end

            if not social.Relationships[target] then
                return false, "no_explicit_disposition"
            end

            social.Relationships[target] = nil
            social.Statistics.DispositionsCleared =
                social.Statistics.DispositionsCleared + 1

            return true
        end

        function API.Prune(bot, state, now)
            local social = API.EnsureState(bot, state)
            if not social then return 0 end

            now = tonumber(now) or CurTime()
            if now - (social.LastPruneAt or 0) < 5 then
                return 0
            end
            social.LastPruneAt = now

            local removed = 0
            for target, record in pairs(social.Relationships) do
                local invalid = not IsValid(target) or
                    not istable(record) or
                    record.EntityIndex ~= target:EntIndex()
                local expired = istable(record) and
                    record.ExpiresAt and now >= record.ExpiresAt

                if invalid or expired then
                    social.Relationships[target] = nil
                    removed = removed + 1

                    if expired then
                        social.Statistics.ExpiredRecords =
                            social.Statistics.ExpiredRecords + 1
                    else
                        social.Statistics.InvalidTargets =
                            social.Statistics.InvalidTargets + 1
                    end
                end
            end

            return removed
        end

        function API.GetStatus(bot)
            local social = API.GetState(bot)
            if not social then return nil end

            local counts = {
                Ally = 0,
                Enemy = 0,
                Neutral = 0
            }

            for _, record in pairs(social.Relationships) do
                if istable(record) then
                    if record.Disposition == "ally" then
                        counts.Ally = counts.Ally + 1
                    elseif record.Disposition == "enemy" then
                        counts.Enemy = counts.Enemy + 1
                    elseif record.Disposition == "neutral" then
                        counts.Neutral = counts.Neutral + 1
                    end
                end
            end

            return {
                Version = API.Version,
                RelationshipCount = CountEntries(social.Relationships),
                Counts = counts,
                Statistics = table.Copy(social.Statistics)
            }
        end

        function API.RunSelfTest(observer, otherObserver, target)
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

            if not IsValid(observer) or not IsValid(target) or observer == target then
                Check("Valid observer and target", false, "A distinct managed observer and target are required.")
                return result
            end

            local observerState = framework.GetBotState(observer)
            local otherState = IsValid(otherObserver) and framework.GetBotState(otherObserver) or nil

            if not istable(observerState) then
                Check("Observer state exists", false, "Managed bot state unavailable.")
                return result
            end

            local observerSocial = API.EnsureState(observer, observerState)
            local otherSocial = istable(otherState) and API.EnsureState(otherObserver, otherState) or nil

            local previousRelationships = table.Copy(observerSocial.Relationships)
            local previousStatistics = table.Copy(observerSocial.Statistics)
            local previousLastPruneAt = observerSocial.LastPruneAt

            local previousOtherRelationships = otherSocial and table.Copy(otherSocial.Relationships) or nil
            local previousOtherStatistics = otherSocial and table.Copy(otherSocial.Statistics) or nil
            local previousOtherLastPruneAt = otherSocial and otherSocial.LastPruneAt or nil

            local defaultBefore = API.GetDisposition(observer, target)
            local otherBefore = IsValid(otherObserver) and
                API.GetDisposition(otherObserver, target) or nil

            Check(
                "Per-bot social state exists",
                istable(observerSocial) and istable(observerSocial.Relationships),
                "Relationship table is available."
            )

            Check(
                "Sandbox default disposition is neutral",
                framework.ActiveModeID ~= "sandbox" or defaultBefore == "neutral",
                tostring(defaultBefore)
            )

            local setFriendly, friendlyResult = API.SetDisposition(
                observer,
                target,
                "friendly",
                {Source = "self_test", Reason = "Synthetic relationship test."}
            )
            local friendly = API.GetDisposition(observer, target)
            Check(
                "Friendly disposition can be stored",
                setFriendly == true and friendly == "ally",
                setFriendly and friendly or friendlyResult
            )

            local isolated = true
            if IsValid(otherObserver) and otherObserver ~= observer then
                isolated = API.GetDisposition(otherObserver, target) == otherBefore
            end
            Check(
                "One bot's opinion does not alter another's",
                isolated,
                IsValid(otherObserver) and "Other observer retained its previous disposition." or "Only one managed bot is available."
            )

            local setHostile, hostileResult = API.SetDisposition(observer, target, "hostile")
            local hostile = API.GetDisposition(observer, target)
            Check(
                "Hostile disposition can be stored",
                setHostile == true and hostile == "enemy",
                setHostile and hostile or hostileResult
            )

            local cleared, clearResult = API.ClearDisposition(observer, target)
            local afterClear = API.GetDisposition(observer, target)
            Check(
                "Clearing restores the default disposition",
                cleared == true and afterClear == defaultBefore,
                cleared and tostring(afterClear) or clearResult
            )

            -- Restore complete relationship tables so the test cannot alter
            -- any real opinions the bots had before it ran.
            observerSocial.Relationships = previousRelationships
            observerSocial.Statistics = previousStatistics
            observerSocial.LastPruneAt = previousLastPruneAt

            if otherSocial and previousOtherRelationships then
                otherSocial.Relationships = previousOtherRelationships
                otherSocial.Statistics = previousOtherStatistics
                otherSocial.LastPruneAt = previousOtherLastPruneAt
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
            API.Prune(bot, state, CurTime())
        end

        concommand.Add("zcity_ai_social", function(ply)
            if not framework.IsAuthorized(ply) then return end

            Log("========== SOCIAL RELATIONSHIPS ==========")
            Log("Active mode: " .. tostring(framework.ActiveModeID))

            local bots = 0
            for bot in pairs(framework.Bots) do
                if not IsValid(bot) then continue end
                bots = bots + 1

                local status = API.GetStatus(bot)
                Log("Bot: " .. bot:Nick())
                Log("Explicit relationships: " .. status.RelationshipCount)
                Log(string.format(
                    "Allies: %d | enemies: %d | neutral: %d",
                    status.Counts.Ally,
                    status.Counts.Enemy,
                    status.Counts.Neutral
                ))
            end

            Log("Managed bots: " .. bots)
            Log("===========================================")
        end)

        concommand.Add("zcity_ai_social_test", function(ply)
            if not framework.IsAuthorized(ply) then return end

            local bots = {}
            for bot in pairs(framework.Bots) do
                if IsValid(bot) then
                    bots[#bots + 1] = bot
                end
            end

            if #bots == 0 then
                Log("Social test requires at least one managed fakeclient.")
                return
            end

            local observer = bots[1]
            local hasThreeObservers = IsValid(bots[2]) and IsValid(bots[3])
            local target = hasThreeObservers and bots[2] or Entity(0)
            local otherObserver = hasThreeObservers and bots[3] or bots[2]

            Log("========== SOCIAL RELATIONSHIP TEST ==========")
            local test = API.RunSelfTest(observer, otherObserver, target)

            for _, check in ipairs(test.Checks) do
                Log((check.Passed and "[PASS] " or "[FAIL] ") ..
                    check.Name .. " - " .. check.Details)
            end

            Log(string.format(
                "Checks: %d | passed: %d | failed: %d",
                test.Passed + test.Failed,
                test.Passed,
                test.Failed
            ))
            Log("==============================================")
        end)

        Log("Initialized. Sandbox dispositions default to neutral.")
        Log("Supported explicit dispositions: neutral, ally/friendly, enemy/hostile.")

        return true
    end
})
