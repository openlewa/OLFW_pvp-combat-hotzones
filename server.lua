local sessions = {}
local playerSession = {}
local combatPartners = {}
local playerZoneType = {}
local playerCitizen = {}

local function now()
    return os.time()
end

local function getPlayer(src)
    return exports['nd-pvp-bridge']:GetPlayer(src)
end

local function getOrCreateSession(zoneId, zoneName)
    if not sessions[zoneId] then
        sessions[zoneId] = {
            id = zoneId,
            name = zoneName or zoneId,
            participants = {},
            kills = {},
            deaths = {},
            roundStart = now(),
            roundEnd = now() + (Config.RoundMaxMinutes * 60),
            leaveRequestedBy = nil,
            leaveRequestedAt = nil
        }
    end

    return sessions[zoneId]
end

local function topKiller(session)
    local winner, winnerKills = nil, -1
    for src in pairs(session.participants) do
        local kills = session.kills[src] or 0
        if kills > winnerKills then
            winner = src
            winnerKills = kills
        end
    end
    return winner, winnerKills
end

local function resetRound(session)
    session.kills = {}
    session.deaths = {}
    session.roundStart = now()
    session.roundEnd = now() + (Config.RoundMaxMinutes * 60)
    session.leaveRequestedBy = nil
    session.leaveRequestedAt = nil
end

local function notifyParticipants(session, message, notifyType)
    for src in pairs(session.participants) do
        if GetPlayerPing(src) > 0 then
            exports['nd-pvp-bridge']:Notify(src, message, notifyType or 'inform')
        end
    end
end

local function finalizeRound(session, killer, reason)
    local winner = killer
    local topKills = 0
    if not winner or not session.participants[winner] then
        winner, topKills = topKiller(session)
    else
        topKills = session.kills[winner] or 0
    end

    if winner and GetPlayerPing(winner) > 0 then
        notifyParticipants(session, ('Hotzone-Runde beendet (%s). Sieger: %s mit %d Kills.'):format(reason, GetPlayerName(winner), topKills), 'success')
    else
        notifyParticipants(session, ('Hotzone-Runde beendet (%s). Kein Sieger ermittelt.'):format(reason), 'inform')
    end

    TriggerEvent('pvp_combat:server:roundEnded', session.id, winner, reason, session.kills, session.deaths)
    resetRound(session)
end

local function addParticipant(src, zoneId, zoneName)
    local session = getOrCreateSession(zoneId, zoneName)
    session.participants[src] = true
    playerSession[src] = zoneId

    local player = getPlayer(src)
    if player then
        playerCitizen[src] = tostring(player.id)
    end
end

local function removeParticipant(src)
    local zoneId = playerSession[src]
    if not zoneId then return end

    local session = sessions[zoneId]
    if session then
        session.participants[src] = nil
        session.kills[src] = nil
        session.deaths[src] = nil

        if session.leaveRequestedBy == src then
            session.leaveRequestedBy = nil
            session.leaveRequestedAt = nil
        end

        if not next(session.participants) then
            sessions[zoneId] = nil
        end
    end

    playerSession[src] = nil
end

local function getCombatPartners(src)
    local partnerMap = combatPartners[src]
    if not partnerMap then return {} end

    local activePartners = {}
    local timestamp = now()
    for partner, expiresAt in pairs(partnerMap) do
        if expiresAt > timestamp and GetPlayerPing(partner) > 0 then
            activePartners[#activePartners + 1] = partner
        end
    end

    return activePartners
end

local function tryDeductCombatLogPenalty(src, amount)
    local player = getPlayer(src)
    if player then
        local deducted = 0
        local cash = player.cash or 0
        local bank = player.bank or 0
        local remaining = amount

        if cash > 0 then
            local cashTake = math.min(cash, remaining)
            if player.deductMoney('cash', cashTake, 'hotzone-combat-log') then
                deducted += cashTake
                remaining -= cashTake
            end
        end

        if remaining > 0 and bank > 0 then
            local bankTake = math.min(bank, remaining)
            if player.deductMoney('bank', bankTake, 'hotzone-combat-log') then
                deducted += bankTake
            end
        end

        return deducted
    end

    local citizenid = playerCitizen[src]
    if not citizenid then
        return 0
    end

    MySQL.update.await([[
        UPDATE nd_characters
        SET cash = GREATEST(cash - ?, 0)
        WHERE charid = ?
    ]], { amount, citizenid })

    return amount
end

AddEventHandler('pvp_zones:server:zoneChanged', function(src, oldZone, newZone)
    playerZoneType[src] = newZone and newZone.type or 'world'

    if newZone and newZone.type == 'hot' and newZone.id then
        addParticipant(src, newZone.id, newZone.name)
    elseif oldZone and oldZone.type == 'hot' then
        removeParticipant(src)
    end
end)

RegisterNetEvent('pvp_combat:server:tagCombat', function(targetSrc)
    local src = source
    targetSrc = tonumber(targetSrc)
    if not targetSrc or src == targetSrc then return end

    local sourceSession = playerSession[src]
    local targetSession = playerSession[targetSrc]
    if not sourceSession or sourceSession ~= targetSession then return end

    local expiresAt = now() + Config.CombatWindowSeconds
    combatPartners[src] = combatPartners[src] or {}
    combatPartners[targetSrc] = combatPartners[targetSrc] or {}
    combatPartners[src][targetSrc] = expiresAt
    combatPartners[targetSrc][src] = expiresAt
end)

lib.addCommand('hotzoneleave', {
    help = 'Hotzone verlassen (ab Minute 15, endet beim nächsten Kill/Tod)',
}, function(source)
    local zoneId = playerSession[source]
    if not zoneId then
        exports['nd-pvp-bridge']:Notify(source, 'Du bist aktuell in keiner Hotzone-Runde.', 'error')
        return
    end

    local session = sessions[zoneId]
    if not session then return end

    local elapsed = now() - session.roundStart
    local required = Config.RoundMinMinutes * 60
    if elapsed < required then
        exports['nd-pvp-bridge']:Notify(source, ('Verlassen erst nach %d Minuten möglich.'):format(Config.RoundMinMinutes), 'error')
        return
    end

    session.leaveRequestedBy = source
    session.leaveRequestedAt = now()
    notifyParticipants(session, ('%s will die Runde verlassen. Nächster Kill/Tod entscheidet den Sieger.'):format(GetPlayerName(source)), 'inform')
end)

AddEventHandler('baseevents:onPlayerKilled', function(killedBy)
    local victim = source
    local killer = tonumber(killedBy)
    if not killer or killer <= 0 or killer == victim then return end

    local victimSession = playerSession[victim]
    if not victimSession or playerSession[killer] ~= victimSession then return end

    local session = sessions[victimSession]
    if not session then return end

    session.kills[killer] = (session.kills[killer] or 0) + 1
    session.deaths[victim] = (session.deaths[victim] or 0) + 1

    TriggerEvent('pvp_combat:server:hotzoneKill', victimSession, killer, victim)

    if session.leaveRequestedBy then
        finalizeRound(session, killer, 'leave_resolution')
    end
end)

CreateThread(function()
    while true do
        local timestamp = now()
        for zoneId, session in pairs(sessions) do
            if timestamp >= session.roundEnd then
                finalizeRound(session, nil, 'max_duration')
            end

            if not next(session.participants) then
                sessions[zoneId] = nil
            end
        end

        Wait(15000)
    end
end)

AddEventHandler('playerDropped', function()
    local src = source

    if playerZoneType[src] == 'hot' then
        local partners = getCombatPartners(src)
        if #partners > 0 then
            local deducted = tryDeductCombatLogPenalty(src, Config.CombatLogPenalty)
            if deducted > 0 then
                local share = math.floor(deducted / #partners)
                if share > 0 then
                    for _, partner in ipairs(partners) do
                        local player = getPlayer(partner)
                        if player then
                            player.addMoney('cash', share, 'hotzone-combat-log-reward')
                            exports['nd-pvp-bridge']:Notify(partner, ('Combat-Log Belohnung: +$%d'):format(share), 'success')
                        end
                    end
                end
            end
        end
    end

    removeParticipant(src)
    playerZoneType[src] = nil
    combatPartners[src] = nil
    playerCitizen[src] = nil

    for owner, partners in pairs(combatPartners) do
        partners[src] = nil
        if not next(partners) then
            combatPartners[owner] = nil
        end
    end
end)

exports('GetPlayerHotzone', function(source)
    return playerSession[source]
end)
