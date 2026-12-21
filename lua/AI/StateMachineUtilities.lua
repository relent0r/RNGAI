local NavUtils = import('/lua/sim/NavUtils.lua')
local IntelManagerRNG = import('/mods/RNGAI/lua/IntelManagement/IntelManager.lua')
local RUtils = import('/mods/RNGAI/lua/AI/RNGUtilities.lua')
local AIAttackUtils = import('/lua/AI/aiattackutilities.lua')
local BaseTmplFile = lazyimport("/lua/basetemplates.lua")
local MAP = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetMap()
local GetPlatoonPosition = moho.platoon_methods.GetPlatoonPosition
local GetUnitsAroundPoint = moho.aibrain_methods.GetUnitsAroundPoint
local GetPlatoonUnits = moho.platoon_methods.GetPlatoonUnits

local IsBeingBuilt = moho.unit_methods.IsBeingBuilt
local GetFuelRatio = moho.unit_methods.GetFuelRatio

local ALLBPS = __blueprints
local RNGGETN = table.getn
local RNGINSERT = table.insert
local RNGCOPY = table.copy
local RNGTableEmpty = table.empty

CrossP = function(vec1,vec2,n)--cross product
    local z = vec2[3] + n * (vec2[1] - vec1[1])
    local y = vec2[2]
    local x = vec2[1] - n * (vec2[3] - vec1[3])
    return {x,y,z}
end

GetPlatoonCohesionRNG = function(platoon, targetPos, radiusSq, minRatio)
    minRatio = minRatio or 0.70
    if not platoon or not targetPos or not targetPos[1] then
        return false, 0, 0, 0, 0
    end
    local units = GetPlatoonUnits(platoon)
    if not units then
        return false, 0, 0, 0, 0
    end
    local numUnits = RNGGETN(units)
    if numUnits == 0 then
        return false, 0, 0, 0, 0
    end
    local totalUnits = 0
    local unitsInRange = 0
    local maxDistSq = 0
    local tx = targetPos[1]
    local tz = targetPos[3]
    for i = 1, numUnits do
        local u = units[i]
        if u and not u.Dead then
            totalUnits = totalUnits + 1
            local upos = u:GetPosition()
            if upos then
                local rx = upos[1] - tx
                local rz = upos[3] - tz
                local dSq = rx * rx + rz * rz
                if dSq <= radiusSq then
                    unitsInRange = unitsInRange + 1
                end
                if dSq > maxDistSq then
                    maxDistSq = dSq
                end
            end
        end
    end
    if totalUnits == 0 then
        return false, 0, 0, 0, 0
    end
    local ratio = unitsInRange / totalUnits
    return (ratio >= minRatio), unitsInRange, totalUnits, maxDistSq, ratio
end


GetClosestBaseManager = function(aiBrain, position, naval)
    local closestBase
    local closestBaseDistance
    if aiBrain.BuilderManagers and position[1] then
        for baseName, base in aiBrain.BuilderManagers do
            if (naval and base.Layer == 'Water' or not naval) then
                local location = base.Position
                local dx = position[1] - location[1]
                local dz = position[3] - location[3]
                local baseDistance = dx * dx + dz * dz
                if not closestBaseDistance or baseDistance < closestBaseDistance then
                    closestBase = baseName
                    closestBaseDistance = baseDistance
                end
            end
        end
        if closestBase then
            return closestBase, closestBaseDistance
        end
    end
end

SimpleTarget = function(platoon, aiBrain, specificPosition)--find enemies in a range and attack them- lots of complicated stuff here
    local function ViableTargetCheck(unit, unitPosition)
        if not unit or unit.Dead then return false end
        if platoon.MovementLayer=='Amphibious' then
            if NavUtils.CanPathTo(platoon.MovementLayer, platoon.Pos,unit:GetPosition()) then
                return true
            end
        else
            if GetTerrainHeight(unitPosition[1],unitPosition[3])<GetSurfaceHeight(unitPosition[1],unitPosition[3]) then
                return false
            else
                if NavUtils.CanPathTo(platoon.MovementLayer, platoon.Pos,unitPosition) then
                    return true
                end
            end
        end
    end
    local id=platoon.machinedata.id
    local position=platoon.Pos
    if not position then return false end
    local searchPos = specificPosition or position
    if platoon.PlatoonData.Defensive and VDist2Sq(position[1], position[3], platoon.Home[1], platoon.Home[3]) < 14400 then
        --RNGLOG('Defensive Posture Targets')
        platoon.targetcandidates=aiBrain:GetUnitsAroundPoint(categories.LAND + categories.STRUCTURE - categories.WALL - categories.INSIGNIFICANTUNIT, platoon.Home, 120, 'Enemy')
    else
        platoon.targetcandidates=aiBrain:GetUnitsAroundPoint(categories.LAND + categories.STRUCTURE - categories.WALL - categories.INSIGNIFICANTUNIT, searchPos, platoon.EnemyRadius, 'Enemy')
    end
    local candidates = platoon.targetcandidates
    platoon.targetcandidates={}
    local gameTime = GetGameTimeSeconds()
    for _,unit in candidates do
        local unitPos = unit:GetPosition()
        if ViableTargetCheck(unit, unitPos) then
            if not unit['rngdata'] then
                unit['rngdata'] = {}
            end
            if not unit['rngdata'] then
                unit['rngdata'] = {}
            end
            local unitData = unit['rngdata']
            if not unitData.TargetType then
                local unitCats = unit.Blueprint.CategoriesHash
                if unitCats.STRUCTURE then
                    if unitCats.SHIELD then
                        unitData.TargetType = 'Shield'
                    elseif unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE then
                        unitData.TargetType = 'Defense'
                    elseif unitCats.ENERGYPRODUCTION or unitCats.MASSPRODUCTION then
                        unitData.TargetType = 'EconomyStructure'
                    else
                        unitData.TargetType = 'Structure'
                    end
                end
            end
            if not unitData.machinepriority then unitData.machinepriority={} unitData.machinedistance={} end
            if not unitData.dangerupdate or not unitData.machinedanger or gameTime-unitData.dangerupdate>10 then
                unitData.machinedanger=math.max(10,RUtils.GrabPosDangerRNG(aiBrain,unitPos,30,30, true, false, false).enemyTotal)
                unitData.dangerupdate=gameTime
            end
            local unithealth = GetTrueHealth(unit, true)
            unitData.machinevalue = unit.Blueprint.Economy.BuildCostMass/unithealth
            unitData.machineworth = unitData.machinevalue/unithealth
            unitData.machinedistance[id] = VDist3(searchPos,unitPos)
            unitData.machinepriority[id]=unitData.machineworth/math.max(30,unitData.machinedistance[id])/unitData.machinedanger
            table.insert(platoon.targetcandidates,unit)
        end
    end
    if not table.empty(platoon.targetcandidates) then
        table.sort(platoon.targetcandidates, function(a,b) return a['rngdata'].machinepriority[id]>b['rngdata'].machinepriority[id] end)
        return true
    end
    return false
end

SetTargetData = function(aiBrain, platoon, target)
    local platPos = platoon.Pos or platoon:GetPlatoonPosition()
    local unitPos = target:GetPosition()
    local gameTime = GetGameTimeSeconds()
    local id = platoon.machinedata.id
    if not target['rngdata'] then
        target['rngdata'] = {}
    end
    if not target['rngdata'] then
        target['rngdata'] = {}
    end
    local unitData = target['rngdata']
    if not unitData.TargetType then
        local unitCats = target.Blueprint.CategoriesHash
        if unitCats.STRUCTURE then
            if unitCats.SHIELD then
                unitData.TargetType = 'Shield'
            elseif unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE then
                unitData.TargetType = 'Defense'
            elseif unitCats.ENERGYPRODUCTION or unitCats.MASSPRODUCTION then
                unitData.TargetType = 'EconomyStructure'
            else
                unitData.TargetType = 'Structure'
            end
        end
    end
    if not unitData.machinepriority then unitData.machinepriority={} unitData.machinedistance={} end
    if not unitData.dangerupdate or not unitData.machinedanger or gameTime-unitData.dangerupdate>10 then
        unitData.machinedanger=math.max(10,RUtils.GrabPosDangerRNG(aiBrain,unitPos,30,30, true, false, false).enemyTotal)
        unitData.dangerupdate=gameTime
    end
    local unithealth = GetTrueHealth(target, true)
    unitData.machinevalue = target.Blueprint.Economy.BuildCostMass/unithealth
    unitData.machineworth = unitData.machinevalue/unithealth
    unitData.machinedistance[id] = VDist3(platPos,unitPos)
    unitData.machinepriority[id]=unitData.machineworth/math.max(30,unitData.machinedistance[id])/unitData.machinedanger
    return true
end

SimpleNavalTarget = function(platoon, aiBrain)
    local function ViableTargetCheck(unit, unitPosition, platoonRange)
        if not unit or unit.Dead then return false end
        if platoon:CanAttackTarget('attack', unit) then
            if not NavUtils.CanPathTo(platoon.MovementLayer, platoon.Pos,unitPosition) then
                local checkPoints = NavUtils.GetPositionsInRadius('Water', unitPosition, platoonRange, 6)
                if checkPoints then
                    local platRangeSq = platoonRange * platoonRange
                    for _, m in checkPoints do
                        local dx = platoon.Pos[1] - m[1]
                        local dz = platoon.Pos[3] - m[3]
                        local posDist = dx * dx + dz * dz
                        if posDist <= platRangeSq then
                            return true
                        end
                    end
                end
                return false
            end
            return true
        end
    end
    local id=platoon.machinedata.id
    local position=platoon.Pos
    local searchRadius = math.max(platoon.EnemyRadius, platoon['rngdata'].MaxPlatoonWeaponRange)
    if not position then return false end
    platoon.targetcandidates=aiBrain:GetUnitsAroundPoint((categories.HOVER + categories.AMPHIBIOUS + categories.LAND + categories.NAVAL + categories.STRUCTURE) - categories.WALL - categories.INSIGNIFICANTUNIT, position, searchRadius, 'Enemy')
    local candidates = platoon.targetcandidates
    platoon.targetcandidates={}
    local gameTime = GetGameTimeSeconds()
    for _,unit in candidates do
        local unitPos = unit:GetPosition()
        if ViableTargetCheck(unit, unitPos, platoon['rngdata'].MaxPlatoonWeaponRange) then
            if not unit['rngdata'] then
                unit['rngdata'] = {}
            end
            local unitData = unit['rngdata']
            if not unitData.TargetType then
                local unitCats = unit.Blueprint.CategoriesHash
                if unitCats.STRUCTURE then
                    if unitCats.SHIELD then
                        unitData.TargetType = 'Shield'
                    elseif unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE then
                        unitData.TargetType = 'Defense'
                    elseif unitCats.ENERGYPRODUCTION or unitCats.MASSPRODUCTION then
                        unitData.TargetType = 'EconomyStructure'
                    else
                        unitData.TargetType = 'Structure'
                    end
                end
            end
            if not unitData.MaxWeaponRange then
                local unitRange = GetUnitMaxWeaponRange(unit)
                if not unitData.MaxWeaponRange then
                    unitData.MaxWeaponRange = unitRange
                end
            end
            if not unitData.machinepriority then unitData.machinepriority={} unitData.machinedistance={} end
            if not unitData.dangerupdate or not unitData.machinedanger or gameTime-unitData.dangerupdate>10 then
                unitData.machinedanger=math.max(10,RUtils.GrabPosDangerRNG(aiBrain,unitPos,30, 30, true, true, false).enemyTotal)
                unitData.dangerupdate=gameTime
            end
            local unithealth = GetTrueHealth(unit, true)
            if not unitData.machinevalue then unitData.machinevalue=unit.Blueprint.Economy.BuildCostMass/unithealth end
            unitData.machineworth=unitData.machinevalue/unithealth
            unitData.machinedistance[id]=VDist3(position,unitPos)
            unitData.machinepriority[id]=unitData.machineworth/math.max(30,unitData.machinedistance[id])/unitData.machinedanger
            table.insert(platoon.targetcandidates,unit)
        end
    end
    if not table.empty(platoon.targetcandidates) then
        table.sort(platoon.targetcandidates, function(a,b) return a['rngdata'].machinepriority[id]>b['rngdata'].machinepriority[id] end)
        return true
    end
    return false
end

FindSafeNavalTargetPosition = function(platoon, aiBrain, target, targetPosition)
    if not platoon.Pos then
        return false, false
    end

    if target and target.Dead then
        return false, false
    end

    local targetPos = targetPosition or (target and target:GetPosition())
    if not targetPos then
        return false, false
    end

    local navalZones = aiBrain.Zones and aiBrain.Zones.Naval
    local zoneSet = navalZones and navalZones.zones
    local zoneIndex = navalZones and navalZones.index
    local platoonThreatAntiSurface = platoon.CurrentPlatoonThreatAntiSurface or 0
    local platoonThreatAntiNavy = platoon.CurrentPlatoonThreatAntiNavy or 0
    local platoonRange = platoon['rngdata'].MaxPlatoonWeaponRange or 30
    local platoonSubmersibleCount = 0
    local platoonSurfaceCount = 0
    for _, unit in platoon:GetPlatoonUnits() do
        if unit and not unit.Dead then
            local unitCats = unit.Blueprint.CategoriesHash
            if unitCats.SUBMERSIBLE then
                platoonSubmersibleCount = platoonSubmersibleCount + 1
            elseif unitCats.NAVAL or unitCats.AMPHIBIOUS or unitCats.HOVER then
                platoonSurfaceCount = platoonSurfaceCount + 1
            end
        end
    end
    local submersibleOnly = platoonSubmersibleCount > 0 and platoonSurfaceCount == 0
    local safetyConfig = platoon.NavalSafetyConfig or {}
    local subHeavyThreatRatio = safetyConfig.SubHeavyThreatRatio or 1.25
    local subHeavyUnitRatio = safetyConfig.SubHeavyUnitRatio or 1.5
    local subHeavyAntiNavyOutmatchedRatio = safetyConfig.SubHeavyAntiNavyOutmatchedRatio or 1.5
    local subHeavy = not submersibleOnly and platoonSubmersibleCount > 0 and platoonSurfaceCount > 0 and (
        platoonThreatAntiNavy >= platoonThreatAntiSurface * subHeavyThreatRatio or
        (platoonSubmersibleCount >= platoonSurfaceCount * subHeavyUnitRatio and
            platoonThreatAntiNavy >= platoonThreatAntiSurface)
    )

    local function IsZoneOutmatched(zone)
        if not zone then
            return false
        end

        if submersibleOnly then
            return false
        end
        if subHeavy then
            local enemyAntiNavy = zone.enemynavalthreat or 0
            return enemyAntiNavy > platoonThreatAntiNavy * subHeavyAntiNavyOutmatchedRatio
        end

        local navOutmatched = (zone.enemynavalthreat or 0) > 0
            and platoonThreatAntiNavy > 0
            and (zone.enemynavalthreat or 0) > platoonThreatAntiNavy * 2.0

        return (zone.enemyantisurfacethreat or 0) > platoonThreatAntiSurface * 1.5 or navOutmatched
    end

    local function IsLocallyOutmatched(danger)
        if submersibleOnly then
            return (danger.enemySub or 0) > (danger.allySub or 0) * 1.3 and
                platoonThreatAntiNavy < (danger.enemySub or 0)
        end
        if subHeavy then
            local enemySubThreat = danger.enemySub or 0
            local allySubThreat = danger.allySub or 0
            return enemySubThreat > allySubThreat * 1.3 and
                platoonThreatAntiNavy < enemySubThreat
        end

        return (danger.enemyrange > platoonRange and danger.enemyTotal > (danger.allyTotal or 0) * 1.1) or
            (danger.enemySub > (danger.allySub or 0) * 1.3 and platoonThreatAntiNavy < danger.enemySub)
    end

    local targetZoneId = zoneIndex and MAP:GetZoneID(targetPos, zoneIndex)
    local targetZone = zoneSet and targetZoneId and zoneSet[targetZoneId]
    local targetDanger = RUtils.GrabPosDangerRNG(
        aiBrain, targetPos, platoon.EnemyRadius * 0.7, platoon.EnemyRadius, true, true, false, true
    )
    local enemyRange = targetDanger.enemyrange or 0
    local safeDistance = enemyRange + 25
    local safeDistanceSq = safeDistance * safeDistance
    local zoneOutmatched = IsZoneOutmatched(targetZone)
    local locallyOutmatched = IsLocallyOutmatched(targetDanger)
    local targetDx = platoon.Pos[1] - targetPos[1]
    local targetDz = platoon.Pos[3] - targetPos[3]
    local targetDistanceSq = targetDx * targetDx + targetDz * targetDz
    local platoonRangeSq = platoonRange * platoonRange
    local rangeAwareSurfaceFleet = platoonSurfaceCount > 0 and platoonSubmersibleCount == 0
    local rangeAdvantage = enemyRange < platoonRange and
        (enemyRange > 0 or (targetDanger.enemyTotal or 0) <= 0)
    local inSafeFiringWindow = rangeAwareSurfaceFleet and targetDistanceSq >= safeDistanceSq and
        targetDistanceSq <= platoonRangeSq and rangeAdvantage
    local rangeSafeToEngage = inSafeFiringWindow and not locallyOutmatched
    local builderManager = targetZone and targetZone.BuilderManager
    local factoryManager = builderManager and builderManager.FactoryManager
    local activeBaseZone = factoryManager and factoryManager.LocationActive

    --LOG('NAV_SAFE_EVAL | zOut='..tostring(zoneOutmatched)..' lOut='..tostring(locallyOutmatched)..' rSafe='..tostring(rangeSafeToEngage)..' rAdv='..tostring(rangeAdvantage)..' eRng='..tostring(enemyRange)..' pRng='..tostring(platoonRange))
    --LOG('NAV_SAFE_DIST | dSq='..tostring(math.floor(targetDistanceSq))..' safeSq='..tostring(math.floor(safeDistanceSq))..' pRngSq='..tostring(math.floor(platoonRangeSq))..' eTot='..tostring(targetDanger.enemyTotal)..' aTot='..tostring(targetDanger.allyTotal))
    --LOG('NAV_SAFE_THREAT | zAS='..tostring(targetZone and targetZone.enemyantisurfacethreat)..' zNav='..tostring(targetZone and targetZone.enemynavalthreat)..' pAS='..tostring(platoonThreatAntiSurface)..' pAN='..tostring(platoonThreatAntiNavy)..' eSub='..tostring(targetDanger.enemySub))

    if (not zoneOutmatched and not locallyOutmatched) or rangeSafeToEngage then
        return true, false
    end

    if activeBaseZone then
        return true, false
    end

    local currentZoneId = zoneIndex and MAP:GetZoneID(platoon.Pos, zoneIndex)
    local currentZone = zoneSet and currentZoneId and zoneSet[currentZoneId]
    if zoneSet and not currentZone and platoon.ZoneID then
        currentZone = zoneSet[platoon.ZoneID]
    end
    if not currentZone or not currentZone.edges then
        return false, false
    end

    if not rangeAwareSurfaceFleet then
        safeDistance = math.max(safeDistance, platoonRange + 15)
        safeDistanceSq = safeDistance * safeDistance
    end
    local bestPosition
    local bestScore

    for _, edge in currentZone.edges do
        local adjacentZone = edge.zone
        local candidatePos = adjacentZone and adjacentZone.pos
        local friendlyAntiNavy = (adjacentZone and adjacentZone.friendlyantinavythreat) or 0
        local statusAllowsBuffer = adjacentZone and (adjacentZone.status ~= 'Hostile' or friendlyAntiNavy > 0)

        if candidatePos and statusAllowsBuffer and
            (rangeAwareSurfaceFleet or not IsZoneOutmatched(adjacentZone)) then
            local dxToTarget = candidatePos[1] - targetPos[1]
            local dzToTarget = candidatePos[3] - targetPos[3]
            local candTargetDistSq = dxToTarget * dxToTarget + dzToTarget * dzToTarget
            local withinRangeCap = (not rangeAwareSurfaceFleet) or rangeAdvantage or (candTargetDistSq <= platoonRangeSq)

            if candTargetDistSq >= safeDistanceSq and withinRangeCap then
                local candidateDanger = RUtils.GrabPosDangerRNG(
                    aiBrain, candidatePos, platoon.EnemyRadius * 0.7, platoon.EnemyRadius, true, true, false, true
                )
                if not IsLocallyOutmatched(candidateDanger) then
                    local dxFromPlatoon = candidatePos[1] - platoon.Pos[1]
                    local dzFromPlatoon = candidatePos[3] - platoon.Pos[3]
                    local distanceSq = dxFromPlatoon * dxFromPlatoon + dzFromPlatoon * dzFromPlatoon
                    local supportBonus = 1.0 + math.min(friendlyAntiNavy / 50.0, 2.0)
                    local effectiveScore = distanceSq / supportBonus

                    if (not bestScore or effectiveScore < bestScore) and
                        NavUtils.CanPathTo(platoon.MovementLayer, platoon.Pos, candidatePos) then
                        bestPosition = candidatePos
                        bestScore = effectiveScore
                    end
                end
            end
        end
    end

    return false, bestPosition or false
end

function IsZoneInOrAdjacentToRNG(aiBrain, movementLayer, zoneId, targetZoneId, position)
    if not aiBrain or not targetZoneId then
        return false
    end
    if movementLayer == 'Water' then
        movementLayer = 'Naval'
    end

    local zoneGroup = aiBrain.Zones and aiBrain.Zones[movementLayer]
    if position and zoneGroup and zoneGroup.index then
        zoneId = MAP:GetZoneID(position, zoneGroup.index) or zoneId
    end
    if not zoneId then
        return false
    end
    if zoneId == targetZoneId then
        return true
    end

    local zone = zoneGroup and zoneGroup.zones and zoneGroup.zones[zoneId]
    if not zone then
        return false
    end

    for _, edge in ipairs(zone.edges or {}) do
        if edge.zone and edge.zone.id == targetZoneId then
            return true
        end
    end

    return false
end

VariableKite = function(platoon, unit, target, maxPlatoonRangeOverride, checkLayer)
    local function GetKitePosition(pos, tpos, targetRange, strafeMod, healthMod)
        local dx = pos[1] - tpos[1]
        local dz = pos[3] - tpos[3]
        local dist = VDist3(pos, tpos)

        if dist <= 0.001 then return pos end

        if healthMod and healthMod > 0 then
            targetRange = targetRange * (1 - healthMod)
        end

        local invDist = 1 / dist
        local uX = dx * invDist
        local uZ = dz * invDist

        local kiteX = tpos[1] + uX * targetRange
        local kiteZ = tpos[3] + uZ * targetRange

        strafeMod = strafeMod or 0
        local dir = (math.random(0, 1) == 0) and 1 or -1
        local strafeOffset = strafeMod * dir

        return {
            kiteX - uZ * strafeOffset,
            pos[2],
            kiteZ + uX * strafeOffset
        }
    end

    local function CheckRetreat(pos1, pos2, target)
        local vel = {}
        vel[1], vel[2], vel[3] = target:GetVelocity()
        local dotP = 0
        for i, k in pos2 do
            if type(k) ~= 'number' then continue end
            dotP = dotP + (pos1[i] - k) * vel[i]
        end
        return dotP < 0
    end

    local function GetRoleMod(unit)
        local healthMod = 20
        if unit['rngdata'].Role == 'Heavy' or unit['rngdata'].Role == 'Bruiser' then
            healthMod = 50
        end
        local ratio = GetWeightedHealthRatio(unit)
        healthMod = healthMod * ratio * ratio
        return healthMod / 100
    end

    local pos = unit:GetPosition()
    local tpos = target:GetPosition()
    local dest
    local mod = 0
    local layer
    local healthMod = GetRoleMod(unit)
    local strafeMod = 3

    if CheckRetreat(pos, tpos, target) then
        mod = 5
    end

    if unit['rngdata'].Role == 'Heavy' or unit['rngdata'].Role == 'Bruiser' or unit['rngdata'].GlassCannon then
        strafeMod = 7
    end

    if checkLayer then
        layer = target:GetCurrentLayer()
    end

    local distanceCheck = 9
    if (unit['rngdata'].Role == 'Sniper' or unit['rngdata'].Role == 'Artillery' or unit['rngdata'].Role == 'Silo' or unit['rngdata'].Role == 'MissileShip') and unit['rngdata'].MaxWeaponRange then
        distanceCheck = 25
    end

    if unit['rngdata'].Role == 'AA' then
        dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxPlatoonWeaponRange + 3, strafeMod, healthMod)
    elseif (unit['rngdata'].Role == 'Sniper' or unit['rngdata'].Role == 'Artillery' or unit['rngdata'].Role == 'Silo' or unit['rngdata'].Role == 'MissileShip') and unit['rngdata'].MaxWeaponRange then
        dest = GetKitePosition(pos, tpos, unit['rngdata'].MaxWeaponRange - 2, strafeMod, 0)
    elseif maxPlatoonRangeOverride and (unit['rngdata'].Role == 'Shield' or unit['rngdata'].Role == 'Stealth') and platoon['rngdata'].MaxDirectFireRange > 0 then
        dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxDirectFireRange - math.random(1, 3) - mod, strafeMod, 0)
    elseif (unit['rngdata'].Role == 'Shield' or unit['rngdata'].Role == 'Stealth') and platoon['rngdata'].MaxDirectFireRange > 0 then
        dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxDirectFireRange - math.random(1, 3) - mod, strafeMod, healthMod)
    elseif unit['rngdata'].Role == 'Scout' then
        dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxPlatoonWeaponRange - 3, strafeMod, 0)
    elseif unit['rngdata'].Role == 'Frigate' then
        local destRange = unit['rngdata'].MaxWeaponRange - 4 - mod - healthMod
        dest = GetKitePosition(pos, tpos, destRange, strafeMod, 0)
    elseif maxPlatoonRangeOverride then
        dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxPlatoonWeaponRange, strafeMod, 0)
    elseif checkLayer then
        if unit['rngdata'].CategoryAntiNavyRange and (layer == 'Seabed' or layer == 'Sub') then
            dest = GetKitePosition(pos, tpos, unit['rngdata'].CategoryAntiNavyRange, strafeMod, healthMod)
        else
            dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxPlatoonWeaponRange + 5 - math.random(1, 3) - mod, strafeMod, healthMod)
        end
    elseif unit['rngdata'].MaxWeaponRange then
        dest = GetKitePosition(pos, tpos, unit['rngdata'].MaxWeaponRange - math.random(1, 3) - mod, strafeMod, healthMod)
    else
        dest = GetKitePosition(pos, tpos, platoon['rngdata'].MaxPlatoonWeaponRange + 5 - math.random(1, 3) - mod, strafeMod, healthMod)
    end

    local weaponRange = unit['rngdata'].MaxWeaponRange or 0
    local targetDistanceSq = VDist2Sq(pos[1], pos[3], tpos[1], tpos[3])
    local outsideWeaponRange = targetDistanceSq > weaponRange * weaponRange

    if VDist3Sq(pos, dest) > distanceCheck or outsideWeaponRange then
        local navigator = unit.GetNavigator and unit:GetNavigator()
        if navigator then
            navigator:SetGoal(dest)
        else
            IssueClearCommands({unit})
            IssueMove({unit}, dest)
        end
    end

    return mod
end

VariableKiteOld = function(platoon,unit,target, maxPlatoonRangeOverride, checkLayer)--basic kiting function.. complicated as heck
    local function KiteDist(pos1,pos2,distance,healthmod)
        local vec={}
        local dist=VDist3(pos1,pos2)
        distance=distance*(1-healthmod)
        for i,k in pos2 do
            if type(k)~='number' then continue end
            vec[i]=k+distance/dist*(pos1[i]-k)
        end
        return vec
    end
    local function CheckRetreat(pos1,pos2,target)
        local vel={}
        vel[1],vel[2],vel[3]=target:GetVelocity()
        local dotp=0
        for i,k in pos2 do
            if type(k)~='number' then continue end
            dotp=dotp+(pos1[i]-k)*vel[i]
        end
        return dotp<0
    end
    local function GetRoleMod(unit)
        local healthmod=20
        if unit['rngdata'].Role=='Heavy' or unit['rngdata'].Role=='Bruiser' then
            healthmod=50
        end
        local ratio=GetWeightedHealthRatio(unit)
        healthmod=healthmod*ratio*ratio
        return healthmod/100
    end
    local pos=unit:GetPosition()
    local tpos=target:GetPosition()
    local dest
    local mod=0
    local layer
    local healthmod=GetRoleMod(unit)
    local strafemod=3
    if CheckRetreat(pos,tpos,target) then
        mod=5
    end
    if unit['rngdata'].Role=='Heavy' or unit['rngdata'].Role=='Bruiser' or unit['rngdata'].GlassCannon then
        strafemod=7
    end
    if checkLayer then
        layer = target:GetCurrentLayer()
    end
    local distanceCheck = 9
    if (unit['rngdata'].Role=='Sniper' or unit['rngdata'].Role=='Artillery' or unit['rngdata'].Role=='Silo' or unit['rngdata'].Role=='MissileShip') and unit['rngdata'].MaxWeaponRange then
        distanceCheck = 25
    end
    if unit['rngdata'].Role=='AA'  then
        dest=KiteDist(pos,tpos,platoon['rngdata'].MaxPlatoonWeaponRange+3,healthmod)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    elseif (unit['rngdata'].Role=='Sniper' or unit['rngdata'].Role=='Artillery' or unit['rngdata'].Role=='Silo' or unit['rngdata'].Role=='MissileShip') and unit['rngdata'].MaxWeaponRange then
        dest=KiteDist(pos,tpos,unit['rngdata'].MaxWeaponRange-2,0)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    elseif maxPlatoonRangeOverride and (unit['rngdata'].Role=='Shield' or unit['rngdata'].Role == 'Stealth') and platoon['rngdata'].MaxDirectFireRange > 0 then
        dest=KiteDist(pos,tpos,platoon['rngdata'].MaxDirectFireRange-math.random(1,3)-mod,0)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    elseif (unit['rngdata'].Role=='Shield' or unit['rngdata'].Role == 'Stealth') and platoon['rngdata'].MaxDirectFireRange > 0 then
        dest=KiteDist(pos,tpos,platoon['rngdata'].MaxDirectFireRange-math.random(1,3)-mod,healthmod)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    elseif unit['rngdata'].Role=='Scout' then
        dest=KiteDist(pos,tpos,(platoon['rngdata'].MaxPlatoonWeaponRange-3),0)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    elseif unit['rngdata'].Role=='Frigate' then
        -- frigates seems to not quite hit units some times due to their length
        local destRange = unit['rngdata'].MaxWeaponRange - 4 - mod - healthmod
        dest = KiteDist(pos, tpos, destRange, 0)
        dest = CrossP(pos, dest, strafemod/VDist3(pos, dest)*(1-2*math.random(0,1)))
    elseif maxPlatoonRangeOverride then
        dest=KiteDist(pos,tpos,platoon['rngdata'].MaxPlatoonWeaponRange,0)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    elseif checkLayer then
        if unit['rngdata'].CategoryAntiNavyRange and (layer == 'Seabed' or layer == 'Sub')then
            dest=KiteDist(pos,tpos,unit['rngdata'].CategoryAntiNavyRange,healthmod)
            dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
        else
            dest=KiteDist(pos,tpos,platoon['rngdata'].MaxPlatoonWeaponRange+5-math.random(1,3)-mod,healthmod)
            dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
        end
    elseif unit['rngdata'].MaxWeaponRange then
        dest=KiteDist(pos,tpos,unit['rngdata'].MaxWeaponRange-math.random(1,3)-mod,healthmod)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    else
        dest=KiteDist(pos,tpos,platoon['rngdata'].MaxPlatoonWeaponRange+5-math.random(1,3)-mod,healthmod)
        dest=CrossP(pos,dest,strafemod/VDist3(pos,dest)*(1-2*math.random(0,1)))
    end
    if VDist3Sq(pos,dest)>distanceCheck then
        if unit.GetNavigator then
            local navigator = unit:GetNavigator()
            if navigator then
                navigator:SetGoal(dest)
            end
        else
            IssueClearCommands({unit})
            IssueMove({unit},dest)
        end
        return mod
    else
        return mod
    end
end

SpreadMove = function(unitgroup,location)
    local num=RNGGETN(unitgroup)
    if num==0 then return end
    local sum={0,0,0}
    for i,v in unitgroup do
        if v and not v.Dead then
            local pos = v:GetPosition()
            for k,v in sum do
                sum[k]=sum[k] + pos[k]/num
            end
        end
    end
    local distance = VDist3(sum, location)
    local loc1
    local loc2
    if distance > 0.001 then
        loc1 = CrossP(sum, location, -num / distance)
        loc2 = CrossP(sum, location, num / distance)
    else
        loc1 = {location[1] - num, location[2], location[3]}
        loc2 = {location[1] + num, location[2], location[3]}
    end
    for i,v in unitgroup do
        if v and not v.Dead then
            local destination = Midpoint(loc1, loc2, i / num)
            local navigator = v.GetNavigator and v:GetNavigator()
            if navigator then
                navigator:SetGoal(destination)
            else
                IssueMove({v}, destination)
            end
        end
    end
end

Midpoint = function(vec1,vec2,ratio)
    local vec3={}
    for z,v in vec1 do
        if type(v)=='number' then 
            vec3[z]=vec2[z]*(ratio)+v*(1-ratio)
        end
    end
    return vec3
end

GetAngleCCW = function(base, direction)
    local newbase={x=base[1],y=base[2],z=base[3]}
    local newdir={x=direction[1],y=direction[2],z=direction[3]}
    local bn = NormalizeVector(newbase)
    local dn = NormalizeVector(newdir)

    -- compute the orthogonal vector to determine if we need to take the inverse
    local ort = { bn[3], 0, -bn[1] }

    -- compute the radians, correct it accordingly
    local rads = math.acos(bn[1] * dn[1] + bn[3] * dn[3])
    if ort[1] * dn[1] + ort[3] * dn[3] < 0 then
        rads = 2 * math.pi - rads
    end
    -- convert to degrees
    return (180 / math.pi) * rads
end

function NormalizeVector(v)
    local length = GetVectorLength(v)
    if length > 0 then
        local invlength = 1 / length
        return Vector(v.x * invlength, v.y * invlength, v.z * invlength)
    else
        return Vector(0,0,0)
    end
end

ExitConditions = function(self,aiBrain)
    if not self.path then
        --self:LogDebug(string.format('No self.path in ExitConditions'))
        return true
    end
    if not self.dest then
        --self:LogDebug(string.format('No self.dest in ExitConditions'))
        self:ChangeState(self.DecideWhatToDo)
        return
    end
    local selfPos = self.Pos
    if VDist3Sq(self.dest,selfPos) < 400 then
        --self:LogDebug(string.format('Close to destination exit condition true'))
        return true
    end
    local pathCount = RNGGETN(self.path)
    if pathCount > 0 and VDist3Sq(self.path[pathCount],selfPos) < 400 then
        --self:LogDebug(string.format('Close to end of path exition condition true'))
        return true
    end
    if self.navigating then
        local enemyRadius = self.EnemyRadius
        local targetCategories = categories.LAND + categories.STRUCTURE - categories.WALL
        if aiBrain:GetNumUnitsAroundPoint(targetCategories, selfPos, enemyRadius, 'Enemy') > 0 then
            local enemies=GetUnitsAroundPoint(aiBrain, targetCategories, selfPos, enemyRadius, 'Enemy')
            if enemies and not RNGTableEmpty(enemies) then
                local enemyThreat = 0
                for _,enemy in enemies do
                    local unitBp = enemy.Blueprint
                    local isRaid = (self.ZoneType == 'raid')
                    local catHash = unitBp.CategoriesHash
                    if catHash.COMMAND then
                        enemyThreat = enemyThreat + enemy:EnhancementThreatReturn()
                    else
                        enemyThreat = enemyThreat + unitBp.Defense.SurfaceThreatLevel
                    end
                    if isRaid and not self.retreat and catHash.ENGINEER and not catHash.COMMAND then
                        return true
                    end
                    if enemyThreat * 1.1 > self.CurrentPlatoonThreatAntiSurface and not self.retreat then
                        local ignoreEnemy = false
                        if isRaid then
                            local teamAveragePositions = aiBrain.IntelManager:GetTeamAveragePositions()
                            local teamValue = aiBrain.IntelManager:GetTeamDistanceValue(selfPos, teamAveragePositions)
                            if teamValue <= 0.8 then
                                ignoreEnemy = true
                            end
                        end
                        --RNGLOG('TruePlatoon enemy threat too high during navigating, exiting')
                        if not ignoreEnemy then
                            return true
                        end
                    end
                    local enemyPos = enemy:GetPosition()
                    if enemy and not enemy.Dead and NavUtils.CanPathTo(self.MovementLayer, selfPos, enemyPos) then
                        local dist=VDist3Sq(enemyPos,selfPos)
                        if catHash.STRUCTURE and catHash.DIRECTFIRE then
                            local range = GetUnitMaxWeaponRange(enemy)
                            if range and range > 0 then
                                local bufferedRange = range + 8
                                if dist <= (bufferedRange * bufferedRange) then
                                    return true
                                end
                            end
                        end
                        if isRaid or self.guard then
                            if dist<2025 then
                                --RNGLOG('Exit Path Navigation for raid')
                                --self:LogDebug(string.format('Enemy detected during navigation and less than 45'))
                                return true
                            end
                        else
                            if dist<math.max(self['rngdata'].MaxPlatoonWeaponRange*self['rngdata'].MaxPlatoonWeaponRange*3,625) then
                                --RNGLOG('Exit Path Navigation')
                                return true
                            end
                        end
                    end
                end
            end
        end
    end
end

GetTrueHealth = function(unit,total)--health+shieldhealth
    if total then
        if unit.MyShield then
            return (unit.MyShield:GetMaxHealth()+unit:GetMaxHealth())
        else
            return unit:GetMaxHealth()
        end
    else
        if unit.MyShield then
            return (unit.MyShield:GetHealth()+unit:GetHealth())
        else
            return unit:GetHealth()
        end
    end
end

GetWeightedHealthRatio = function(unit)--health % including shields
    if unit.MyShield then
        return (unit.MyShield:GetHealth()+unit:GetHealth())/(unit.MyShield:GetMaxHealth()+unit:GetMaxHealth())
    else
        return unit:GetHealthPercent()
    end
end

GetUnitMaxWeaponRange = function(unit, filterType, enhancementReset)
    local maxRange
    if unit and not unit.Dead then
        if not filterType and not enhancementReset then
            if not unit['rngdata'] then
                unit['rngdata'] = {}
            end
            if unit['rngdata'].MaxWeaponRange then
                --LOG('Found precached weapon range for unit '..tostring(unit.UnitId)..' max weapon range is '..tostring(unit['rngdata'].MaxWeaponRange))
                return unit['rngdata'].MaxWeaponRange
            end
        end
        local bp = unit.Blueprint
        for k, weapon in bp.Weapon or {} do
            -- unit can have MaxWeaponRange entry from the last platoon
            if weapon.MaxRadius and not weapon.DummyWeapon then
                local weaponRange
                if enhancementReset then
                    weaponRange = unit:GetWeapon(k).MaxRadius
                else
                    weaponRange = weapon.MaxRadius
                end
                if filterType then
                    if filterType == 'Direct Fire' and (weapon.WeaponCategory == 'Direct Fire' or weapon.WeaponCategory == 'Direct Fire Experimental') then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not maxRange or weaponRange > maxRange then
                                maxRange = weaponRange
                            end
                        end
                    elseif filterType == 'Anti Air' and weapon.WeaponCategory == 'Anti Air' then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not maxRange or weaponRange > maxRange then
                                maxRange = weaponRange
                            end
                        end
                    elseif filterType == 'Anti Navy' and weapon.WeaponCategory == 'Anti Navy' then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not maxRange or weaponRange > maxRange then
                                maxRange = weaponRange
                            end
                        end
                    elseif filterType == 'Indirect Fire' and (weapon.WeaponCategory == 'Indirect Fire' or weapon.WeaponCategory == 'Artillery') then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not maxRange or weaponRange > maxRange then
                                maxRange = weaponRange
                            end
                        end
                    end
                elseif not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                    if not maxRange or weaponRange > maxRange then
                        maxRange = weaponRange
                    end
                end
            end
        end
        if not maxRange and unit.Blueprint.CategoriesHash.ENGINEER then
            maxRange = unit.Blueprint.Economy.MaxBuildDistance
        end
        if enhancementReset then
            local brain = unit:GetAIBrain()
            if brain.RNG then
                unit.WeaponRange = maxRange
                --LOG('Enhancement reset to set Weapon range to '..maxRange)
            end
        end
        if not filterType then
            if not unit['rngdata'] then
                unit['rngdata'] = {}
            end
            if not unit['rngdata'].MaxWeaponRange then
                unit['rngdata'].MaxWeaponRange = maxRange
            end
        end
        return maxRange
    end
end

SetUnitCategoryRanges = function(unit)
    if unit and not unit.Dead then
        if not unit['rngdata'] then
            unit['rngdata'] = {}
        end
        local unitData = unit['rngdata']
        if not unitData.WeaponCategoryRangesSet then
            local bp = unit.Blueprint
            if not unit['rngdata'].MaxWeaponRange and bp.Weapon[1].MaxRadius and not bp.Weapon[1].ManualFire then
                unit['rngdata'].MaxWeaponRange = bp.Weapon[1].MaxRadius
                if bp.Weapon[1].BallisticArc == 'RULEUBA_LowArc' then
                    unit['rngdata'].WeaponArc = 'low'
                elseif bp.Weapon[1].BallisticArc == 'RULEUBA_HighArc' then
                    unit['rngdata'].WeaponArc = 'high'
                else
                    unit['rngdata'].WeaponArc = 'none'
                end
            end
            for _, weapon in bp.Weapon or {} do
                -- unit can have MaxWeaponRange entry from the last platoon
                if weapon.MaxRadius and not weapon.DummyWeapon then
                    local weaponRange = weapon.MaxRadius
                    if weapon.WeaponCategory == 'Direct Fire' or weapon.WeaponCategory == 'Direct Fire Experimental' or weapon.WeaponCategory == 'Direct Fire Naval' then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not unitData.CategoryDirectFireRange or weaponRange > unitData.CategoryDirectFireRange then
                                unitData.CategoryDirectFireRange = weaponRange
                            end
                        end
                    elseif weapon.WeaponCategory == 'Anti Air' then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not unitData.CategoryAntiAirRange or weaponRange > unitData.CategoryAntiAirRange then
                                unitData.CategoryAntiAirRange = weaponRange
                            end
                        end
                    elseif weapon.WeaponCategory == 'Anti Navy' then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not unitData.CategoryAntiNavyRange or weaponRange > unitData.CategoryAntiNavyRange then
                                unitData.CategoryAntiNavyRange = weaponRange
                            end
                        end
                    elseif weapon.WeaponCategory == 'Indirect Fire' or weapon.WeaponCategory == 'Artillery' or weapon.WeaponCategory == 'Missile' then
                        if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                            if not unitData.CategoryIndirectFireRange or weaponRange > unitData.CategoryIndirectFireRange then
                                unitData.CategoryIndirectFireRange = weaponRange
                            end
                        end
                    end
                end
            end
            unit['rngdata'].WeaponCategoryRangesSet = true
        end
        --LOG('Unit category ranges are set for unit '..tostring(unit.UnitId))
        --LOG('CategoryDirectFireRange : '..tostring(unit['rngdata'].CategoryDirectFireRange))
        --LOG('CategoryAntiAirRange : '..tostring(unit['rngdata'].CategoryAntiAirRange))
        --LOG('CategoryAntiNavyRange : '..tostring(unit['rngdata'].CategoryAntiNavyRange))
        --LOG('CategoryIndirectFireRange : '..tostring(unit['rngdata'].CategoryIndirectFireRange))
        return true
    end
end

GetUnitWeaponRisk = function(unit, targetLayer)
    if not unit or unit.Dead then
        return 0, 0, 0, 0
    end
    targetLayer = targetLayer or 'Land'
    if not unit['rngdata'] then
        unit['rngdata'] = {}
    end
    local unitData = unit['rngdata']
    if unitData.WeaponRiskSet then
        return unitData.SurfaceDPS or 0, unitData.MaxWeaponRange or 0, unitData.DirectFireDPS or 0, unitData.IndirectFireDPS or 0
    end

    local bp = unit.Blueprint
    local totalSurfaceDPS = 0
    local directFireDPS = 0
    local indirectFireDPS = 0
    local maxRange = 0

    if bp and bp.Weapon then
        for _, weapon in bp.Weapon do
            if weapon.MaxRadius and not weapon.DummyWeapon and not weapon.ManualFire then
                local wCat = weapon.WeaponCategory or ''
                local wLabel = weapon.Label or ''
                if wCat == 'Death' or string.find(wLabel, 'Death') or string.find(wLabel, 'death') then
                    continue
                end

                if not weapon.EnabledByEnhancement or (weapon.EnabledByEnhancement and unit.HasEnhancement and unit:HasEnhancement(weapon.EnabledByEnhancement)) then
                    local canTargetSurface = false
                    if weapon.FireTargetLayerCapsTable then
                        local caps = weapon.FireTargetLayerCapsTable
                        for _, capStr in caps do
                            if capStr and type(capStr) == 'string' and capStr ~= 'None' and capStr ~= '' then
                                if string.find(capStr, 'Land') or string.find(capStr, 'Water') or string.find(capStr, 'Seabed') then
                                    canTargetSurface = true
                                    break
                                end
                            end
                        end
                    end

                    if canTargetSurface and wCat ~= 'Anti Air' and wCat ~= 'Anti Navy' and wCat ~= 'Teleport' then
                        local damage = weapon.Damage or 0
                        local mSalvo = weapon.MuzzleSalvoSize or 1
                        local rSalvo = weapon.RackSalvoSize or 1
                        local rof = weapon.RateOfFire or 1
                        local dps = damage * mSalvo * rSalvo * rof

                        totalSurfaceDPS = totalSurfaceDPS + dps
                        if wCat == 'Direct Fire' or wCat == 'Direct Fire Experimental' or wCat == 'Direct Fire Naval' then
                            directFireDPS = directFireDPS + dps
                        elseif wCat == 'Indirect Fire' or wCat == 'Artillery' or wCat == 'Missile' or wCat == 'Bomb' then
                            indirectFireDPS = indirectFireDPS + dps
                        end

                        if weapon.MaxRadius > maxRange then
                            maxRange = weapon.MaxRadius
                        end
                    end
                end
            end
        end
    end

    unitData.SurfaceDPS = totalSurfaceDPS
    unitData.DirectFireDPS = directFireDPS
    unitData.IndirectFireDPS = indirectFireDPS
    if maxRange > 0 then
        unitData.MaxWeaponRange = maxRange
    end
    unitData.WeaponRiskSet = true

    return totalSurfaceDPS, maxRange, directFireDPS, indirectFireDPS
end

GetNearExtractorRNG = function(aiBrain, platoon, platoonPosition, enemyPosition, unitCat, threatCheck, alliance)
    local RangeList = {
        [1] = 30,
        [2] = 64,
        [3] = 128,
        [4] = 192,
    }
    local location

    for _, range in RangeList do
        local targetUnits = GetUnitsAroundPoint(aiBrain, unitCat, platoonPosition, range, alliance)
        if targetUnits then
            for _, unit in targetUnits do
                if unit and not unit.Dead then
                    local unitPos = unit:GetPosition()
                    if enemyPosition then
                        if RUtils.GetAngleRNG(platoonPosition[1], platoonPosition[3], unitPos[1], unitPos[3], enemyPosition[1], enemyPosition[3]) > 0.40 then
                            if NavUtils.CanPathTo(platoon.MovementLayer, platoonPosition,unitPos) then
                                if threatCheck then
                                    local threat = RUtils.GrabPosDangerRNG(aiBrain,unitPos,platoon.EnemyRadius,platoon.EnemyRadius, true, false, false)
                                    if (threat.enemyStructure + threat.enemySurface ) < threat.allySurface then
                                        --RNGLOG('Trueplatoon is going to try retreat towards an enemy unit')
                                        location = unitPos
                                        --RNGLOG('Retreat Position found for mex or engineer')
                                        break
                                    end
                                else
                                    location = unitPos
                                    break
                                end
                            end
                        end
                    else
                        if NavUtils.CanPathTo(platoon.MovementLayer, platoonPosition,unitPos) then
                            if threatCheck then
                                local threat = RUtils.GrabPosDangerRNG(aiBrain,unitPos,platoon.EnemyRadius, platoon.EnemyRadius, true, false, false)
                                if (threat.enemyStructure + threat.enemySurface ) < threat.allySurface then
                                    --RNGLOG('Trueplatoon is going to try retreat towards an enemy unit')
                                    location = unitPos
                                    --RNGLOG('Retreat Position found for mex or engineer')
                                    break
                                end
                            else
                                location = unitPos
                                break
                            end
                        end
                    end
                end
            end
        end
        if location then
            return location
        end
    end
end

GetClosestUnitRNG = function(aiBrain, platoon, platoonPosition, unitCat, pathCheck, threatCheck, rangeCutOff, alliance)
    local RangeList = {
        [1] = 30,
        [2] = 64,
        [3] = 128,
        [4] = 192,
        [5] = 256,
        [6] = 320,
    }
    local closestUnit
    local closestDistance
    local threatTable = {} 
    local maxThreatRangeFound = 0

    for _, range in RangeList do
        if range <= rangeCutOff then
            local targetUnits = GetUnitsAroundPoint(aiBrain, unitCat, platoonPosition, range, alliance)
            if targetUnits then
                for _, unit in targetUnits do
                    if unit and not unit.Dead and not unit.Tractored then
                        local pathable = true
                        local threatable = true
                        local unitPos = unit:GetPosition()
                        local ux = platoonPosition[1] - unitPos[1]
                        local uz = platoonPosition[3] - unitPos[3]
                        local distance = ux * ux + uz * uz
                        if not closestDistance or distance < closestDistance then
                            if pathCheck then
                                if not NavUtils.CanPathTo(platoon.MovementLayer, platoonPosition,unitPos) then
                                    pathable = false
                                end
                            end
                            if threatCheck then
                                local threat = RUtils.GrabPosDangerRNG(aiBrain,unitPos,platoon.EnemyRadius, platoon.EnemyRadius, true, false, false)
                                if (threat.enemyStructure + threat.enemySurface ) > threat.allyTotal then
                                    threatable = false
                                end
                            end
                            if pathable and threatable then
                                closestUnit = unit
                                closestDistance = distance
                            end
                        end
                    end
                end
            end
            if closestUnit then
                return closestUnit
            end
        end
    end
end

GetClosestBaseRNG = function(aiBrain, platoon, platoonPosition, naval)
    local closestBase
    local closestBaseDistance
    if aiBrain.BuilderManagers and platoonPosition[1] then
        local distanceToHome = VDist3Sq(platoonPosition, platoon.Home)
        for baseName, base in aiBrain.BuilderManagers do
            if (naval and base.Layer == 'Water' or not naval) and not table.empty(base.FactoryManager.FactoryList) then
                local baseDistance = VDist3Sq(platoonPosition, base.Position)
                if (not closestBase or distanceToHome > baseDistance) and NavUtils.CanPathTo(platoon.MovementLayer, platoonPosition, base.Position) then
                    if not closestBaseDistance then
                        closestBaseDistance = baseDistance
                    end
                    if baseDistance <= closestBaseDistance then
                        closestBase = baseName
                        closestBaseDistance = baseDistance
                    end
                end
            end
        end
        if closestBase then
            return closestBase, closestBaseDistance
        end
    end
end


GetClosestPlatoonRNG = function(platoon, platoonName, mergeType, distanceLimit, angleTargetPos, neededThreat, missingThreat)
    local aiBrain = platoon:GetBrain()
    if not aiBrain then
        return
    end
    if platoon.UsingTransport then
        return
    end
    if platoon.PlatoonFull then
        return false
    end
    local platPos = GetPlatoonPosition(platoon)
    if not platPos then
        return
    end
    local closestPlatoon = false
    local closestDistance = 62500
    local closestAPlatPos = false
    if distanceLimit then
        closestDistance = distanceLimit
    end
    --RNGLOG('Getting list of allied platoons close by')
    AlliedPlatoons = aiBrain:GetPlatoonsList()
    for _,aPlat in AlliedPlatoons do
        if mergeType and aPlat.MergeType ~= mergeType then
            continue
        end
        if platoonName and aPlat.PlatoonName ~= platoonName then
            continue
        end
        if aPlat == platoon then
            continue
        end

        if aPlat.UsingTransport then
            continue
        end

        if aPlat.PlatoonFull then
            --RNGLOG('Remote platoon is full, skip')
            continue
        end
        if not platoon.MovementLayer then
            AIAttackUtils.GetMostRestrictiveLayerRNG(platoon)
        end
        if not aPlat.MovementLayer then
            AIAttackUtils.GetMostRestrictiveLayerRNG(aPlat)
        end

        -- make sure we're the same movement layer type to avoid hamstringing air of amphibious
        if platoon.MovementLayer ~= aPlat.MovementLayer then
            continue
        end

        if missingThreat and platoon.MovementLayer == 'Water'
            and (not platoon.Label or not aPlat.Label or platoon.Label ~= aPlat.Label) then
            continue
        end

        if neededThreat then
            local hasThreat = false
            if neededThreat.antiSurface and (aPlat.CurrentPlatoonThreatAntiSurface or 0) > 0 then
                hasThreat = true
            end
            if neededThreat.antiNavy and (aPlat.CurrentPlatoonThreatAntiNavy or 0) > 0 then
                hasThreat = true
            end
            if neededThreat.antiAir and (aPlat.CurrentPlatoonThreatAntiAir or 0) > 0 then
                hasThreat = true
            end
            if not hasThreat then
                continue
            end
        end
        if missingThreat then
            local hasMissingThreat = false
            if missingThreat.antiSurface and (aPlat.CurrentPlatoonThreatAntiSurface or 0) <= 0 then
                hasMissingThreat = true
            end
            if missingThreat.antiNavy and (aPlat.CurrentPlatoonThreatAntiNavy or 0) <= 0 then
                hasMissingThreat = true
            end
            if missingThreat.antiAir and (aPlat.CurrentPlatoonThreatAntiAir or 0) <= 0 then
                hasMissingThreat = true
            end
            if not hasMissingThreat then
                continue
            end
        end

        if not aiBrain:PlatoonExists(aPlat) then
            continue
        end
        local aPlatPos = GetPlatoonPosition(aPlat)
        if not aPlatPos then
            continue
        end
        local aPlatDistance = VDist2Sq(platPos[1],platPos[3],aPlatPos[1],aPlatPos[3])
        if aPlatDistance < closestDistance then
            if missingThreat and platoon.MovementLayer ~= 'Air'
                and not NavUtils.CanPathTo(platoon.MovementLayer, platPos, aPlatPos) then
                continue
            end
            if angleTargetPos then
                if RUtils.GetAngleRNG(platPos[1], platPos[3], aPlatPos[1], aPlatPos[3], angleTargetPos[1], angleTargetPos[3]) > 0.40 then
                    closestPlatoon = aPlat
                    closestDistance = aPlatDistance
                    closestAPlatPos = aPlatPos
                end
            else
                closestPlatoon = aPlat
                closestDistance = aPlatDistance
                closestAPlatPos = aPlatPos
            end
        end
    end
    if closestPlatoon then
        if platoon.MovementLayer == 'Air' then
            return closestPlatoon, closestAPlatPos
        else
            if NavUtils.CanPathTo(platoon.MovementLayer, platPos,closestAPlatPos) then
                return closestPlatoon, closestAPlatPos
            end
        end
    end
    --RNGLOG('No platoon found within 250 units')
    return false, false
end

ZoneUpdate = function(aiBrain, platoon)
    local function SetZone(pos, zoneIndex)
        if not pos then
            return false
        end
        local zoneID = MAP:GetZoneID(pos,zoneIndex)
        if zoneID > 0 then
            platoon.ZoneID = zoneID
        else
            local searchPoints = RUtils.DrawCirclePoints(4, 5, pos)
            for k, v in searchPoints do
                zoneID = MAP:GetZoneID(v,zoneIndex)
                if zoneID > 0 then
                    platoon.ZoneID = zoneID
                    break
                end
            end
        end
    end
    if not platoon.MovementLayer then
        AIAttackUtils.GetMostRestrictiveLayerRNG(platoon)
    end
    while not IsDestroyed(platoon) do
        local platPos = platoon:GetPlatoonPosition()
        if platoon.MovementLayer == 'Land' or platoon.MovementLayer == 'Amphibious' then
            SetZone(platPos, aiBrain.Zones.Land.index)
        elseif platoon.MovementLayer == 'Water' then
            SetZone(platPos, aiBrain.Zones.Naval.index)
        end
        platoon.Label = NavUtils.GetLabel(platoon.MovementLayer, platPos)
        WaitTicks(30)
    end
end

MergeIntoTargetPlatoonRNG = function(self, targetPlatoon)
    if IsDestroyed(self) then
        return
    end
    local aiBrain = self:GetBrain()
    if not aiBrain then
        return
    end
    local platUnits = GetPlatoonUnits(self)
    local validUnits = {}
    local bValidUnits = false
    for _,u in platUnits do
        if not u.Dead and not u:IsUnitState('Attached') then
            RNGINSERT(validUnits, u)
            bValidUnits = true
        end
    end
    if bValidUnits then
        --LOG('Merging into target platoon '..tostring(table.getn(validUnits))..' many units')
        aiBrain:AssignUnitsToPlatoon(targetPlatoon, validUnits, 'Guard', 'none')
        return true
    end
    return false
end

GetIdleNavalDestinationRNG = function(platoon)
    if not platoon or IsDestroyed(platoon) then
        return false
    end
    local aiBrain = platoon:GetBrain()
    if not aiBrain then
        return false
    end
    local builderManager = aiBrain.BuilderManagers[platoon.LocationType]
    local factoryManager = builderManager and builderManager.FactoryManager
    local rallyPoint = factoryManager and factoryManager.RallyPoint
    local platoonPosition = GetPlatoonPosition(platoon)
    local rallyLabel = rallyPoint and NavUtils.GetLabel('Water', rallyPoint)
    if not rallyPoint or not platoonPosition or not rallyLabel or rallyLabel <= 0 then
        return false
    end
    if not NavUtils.CanPathTo(platoon.MovementLayer, platoonPosition, rallyPoint) then
        return false
    end

    local rallyX = platoonPosition[1] - rallyPoint[1]
    local rallyZ = platoonPosition[3] - rallyPoint[3]
    if rallyX * rallyX + rallyZ * rallyZ > 100 then
        return {
            Position = rallyPoint,
            IdleFallback = true,
        }
    end

    local missingThreat = {
        antiSurface = (platoon.CurrentPlatoonThreatAntiSurface or 0) > 0,
        antiNavy = (platoon.CurrentPlatoonThreatAntiNavy or 0) > 0,
        antiAir = (platoon.CurrentPlatoonThreatAntiAir or 0) > 0,
    }
    if not missingThreat.antiSurface and not missingThreat.antiNavy and not missingThreat.antiAir then
        return false
    end

    local reinforcePlatoon, reinforcePosition = GetClosestPlatoonRNG(
        platoon, nil, platoon.MergeType, 122500, nil, nil, missingThreat
    )
    if not reinforcePlatoon or not reinforcePosition then
        return false
    end
    return {
        Position = reinforcePosition,
        ReinforcePlatoon = reinforcePlatoon,
        IdleFallback = true,
    }
end

MergeWithNearbyPlatoonsRNG = function(self, stateMachineType, radius, maxMergeNumber, ignoreBase, mergeInto, ignoreRaid, findOnly, targetPlatoon)
    -- check to see we're not near an ally base
    -- ignoreBase is not worded well, if false then ignore if too close to base
    if IsDestroyed(self) then
        return
    end
    local aiBrain = self:GetBrain()
    if not aiBrain then
        return
    end

    if self.UsingTransport then
        return
    end
    local platUnits = GetPlatoonUnits(self)
    local platCount = 0

    for _, u in platUnits do
        if not u.Dead then
            platCount = platCount + 1
        end
    end

    if (maxMergeNumber and platCount > maxMergeNumber) or platCount < 1 then
        return
    end 

    local platPos = GetPlatoonPosition(self)
    if not platPos then
        return
    end

    local radiusSq = radius*radius
    -- if we're too close to a base, forget it
    if not ignoreBase then
        if aiBrain.BuilderManagers then
            for baseName, base in aiBrain.BuilderManagers do
                if VDist2Sq(platPos[1], platPos[3], base.Position[1], base.Position[3]) <= (2*radiusSq) then
                    --RNGLOG('Platoon too close to base, not merge happening')
                    return
                end
            end
        end
    end
    --LOG("Attempting Merge, current platoon count is "..tostring(platCount))

    local AlliedPlatoons = aiBrain:GetPlatoonsList()
    local bMergedPlatoons = false
    local mergedUnits
    local closestPlatoon = false
    local closestPlatoonPosition = false
    local closestPlatoonDistanceSq = radiusSq
    for _,aPlat in AlliedPlatoons do
        if targetPlatoon and aPlat ~= targetPlatoon then
            continue
        end
        if aPlat.MergeType ~= stateMachineType then
            continue
        end
        if aPlat == self then
            continue
        end
        if aPlat.PlatoonName == 'ACUSupportBehavior' then
            continue
        end
        if ignoreRaid and aPlat.PlatoonData and aPlat.PlatoonData.ZoneType and aPlat.PlatoonData.ZoneType == 'raid' then
            continue
        end
        if aPlat.ExcludeFromMerge then
            continue
        end

        if aPlat.UsingTransport then
            continue
        end

        if aPlat.PlatoonFull then
            continue
        end

        local allyPlatPos = GetPlatoonPosition(aPlat)
        if not allyPlatPos or not aiBrain:PlatoonExists(aPlat) then
            continue
        end

        if not self.MovementLayer then
            AIAttackUtils.GetMostRestrictiveLayerRNG(self)
        end
        if not aPlat.MovementLayer then
            AIAttackUtils.GetMostRestrictiveLayerRNG(aPlat)
        end

        -- make sure we're the same movement layer type to avoid hamstringing air of amphibious
        if self.MovementLayer ~= aPlat.MovementLayer then
            continue
        end

        local allyPlatDistanceSq = VDist2Sq(platPos[1], platPos[3], allyPlatPos[1], allyPlatPos[3])
        if findOnly then
            if allyPlatDistanceSq <= closestPlatoonDistanceSq then
                closestPlatoon = aPlat
                closestPlatoonPosition = allyPlatPos
                closestPlatoonDistanceSq = allyPlatDistanceSq
            end
        elseif allyPlatDistanceSq <= radiusSq then
            if mergeInto then
                local validUnits = {}
                local bValidUnits = false
                for _,u in platUnits do
                    if not u.Dead and not u:IsUnitState('Attached') then
                        RNGINSERT(validUnits, u)
                        bValidUnits = true
                    end
                end
                if bValidUnits then
                    --LOG("*AI DEBUG: Merging platoons " .. self.PlatoonName .. ": (" .. platPos[1] .. ", " .. platPos[3] .. ") and " .. aPlat.PlatoonName .. ": (" .. allyPlatPos[1] .. ", " .. allyPlatPos[3] .. ")")
                    aiBrain:AssignUnitsToPlatoon(aPlat, validUnits, 'Attack', 'GrowthFormation')
                    mergedUnits = validUnits
                    bMergedPlatoons = true
                    break
                end
            else
                local units = GetPlatoonUnits(aPlat)
                local validUnits = {}
                local bValidUnits = false
                for _,u in units do
                    if not u.Dead and not u:IsUnitState('Attached') then
                        RNGINSERT(validUnits, u)
                        bValidUnits = true
                    end
                end
                if bValidUnits then
                    --LOG("*AI DEBUG: Merging platoons " .. self.PlatoonName .. ": (" .. platPos[1] .. ", " .. platPos[3] .. ") and " .. aPlat.PlatoonName .. ": (" .. allyPlatPos[1] .. ", " .. allyPlatPos[3] .. ")")
                    aiBrain:AssignUnitsToPlatoon(self, validUnits, 'Attack', 'GrowthFormation')
                    bMergedPlatoons = true
                    break
                end
            end
        end
    end
    if findOnly then
        return closestPlatoon, closestPlatoonPosition, closestPlatoonDistanceSq
    end
    if bMergedPlatoons then
        IssueClearCommands(mergedUnits or GetPlatoonUnits(self))
    end
    return bMergedPlatoons
end

CenterAndMergeNearbyPlatoonsRNG = function(platoon, stateMachineType, radius, maxMergeNumber, ignoreBase, ignoreRaid)
    if IsDestroyed(platoon) or not platoon.Pos then
        return false
    end

    local aiBrain = platoon:GetBrain()
    if not aiBrain then
        return false
    end

    local mergePlatoon, mergePosition, mergeDistanceSq = MergeWithNearbyPlatoonsRNG(
        platoon, stateMachineType, radius, maxMergeNumber, ignoreBase, nil, ignoreRaid, true
    )
    if not mergePlatoon then
        platoon:LogDebug(string.format('Naval merge: no eligible nearby platoon found'))
        return false
    end

    platoon:LogDebug(string.format(
        'Naval merge: found platoon at (%.1f, %.1f), distance=%.1f; centering before merge',
        mergePosition[1], mergePosition[3], math.sqrt(mergeDistanceSq)
    ))
    local formationPosition = platoon.Pos
    RUtils.CenterPlatoonUnitsRNG(platoon, formationPosition)
    local unitsCentered = false
    local ticksWaited = 0
    while ticksWaited <= 60 do
        unitsCentered = true
        for _, unit in GetPlatoonUnits(platoon) do
            if not unit.Dead then
                local unitPosition = unit:GetPosition()
                if not unitPosition or VDist2Sq(
                    unitPosition[1], unitPosition[3],
                    formationPosition[1], formationPosition[3]
                ) > 625 then
                    unitsCentered = false
                    break
                end
            end
        end
        if unitsCentered then
            break
        end
        if ticksWaited == 60 then
            break
        end
        coroutine.yield(10)
        ticksWaited = ticksWaited + 10
        if IsDestroyed(platoon) then
            return false
        end
    end

    if not unitsCentered then
        platoon:LogDebug(string.format('Naval merge: formation did not fully center after 60 ticks; attempting merge'))
    end
    if aiBrain:PlatoonExists(mergePlatoon) then
        local merged = MergeWithNearbyPlatoonsRNG(
            platoon, stateMachineType, radius, maxMergeNumber, ignoreBase, nil, ignoreRaid, false, mergePlatoon
        )
        platoon:LogDebug(string.format('Naval merge: formation merge %s', tostring(merged)))
        return merged
    end

    platoon:LogDebug(string.format('Naval merge: target platoon no longer exists'))
    return false
end

HandleUnsafeNavalTargetRNG = function(platoon, aiBrain, target, targetPosition, cutOff)
    local safeToEngage, bufferPosition = FindSafeNavalTargetPosition(
        platoon, aiBrain, target, targetPosition
    )
    if safeToEngage then
        return false, true
    end

    if bufferPosition then
        return bufferPosition, false
    end

    return false, false
end

function ExperimentalTargetLocalCheckRNG(aiBrain, position, platoon, maxRange, ignoreNotCompleted, experimentalRange)
    if not position then
        position = platoon:GetPlatoonPosition()
    end
    if not aiBrain or not position or not maxRange then
        WARN('Missing Required parameters for ExperimentalTargetLocalCheckRNG')
        return false
    end
    if not platoon.MovementLayer then
        AIAttackUtils.GetMostRestrictiveLayerRNG(platoon)
    end
    local unitTable = {
        MaxUnitRange = 0,
        InRangeThreat = 0,
        TotalSuroundingThreat = 0,
        ClosestUnitDistance = 0,
        AirSurfaceThreat = {
            TotalThreat = 0,
            Units = {}
        },
        RangedUnitThreat = {
            TotalThreat = 0,
            Units = {}
        },
        CloseUnitThreat = {
            TotalThreat = 0,
            Units = {}
        },
        NavalUnitThreat = {
            TotalThreat = 0,
            Units = {}
        },
        DefenseThreat = {
            TotalThreat = 0,
            Units = {}
        },
        ArtilleryThreat = {
            TotalThreat = 0,
            TotalCount = 0,
            Units = {}
        },
        ExperimentalThreat = {
            TotalThreat = 0,
            TotalCount = 0,
            Units = {}
        },
        CommandThreat = {
            TotalThreat = 0,
            TotalCount = 0,
            Units = {}
        },
    }
    local targetUnits = GetUnitsAroundPoint(aiBrain, categories.ALLUNITS - categories.INSIGNIFICANTUNIT, position, maxRange, 'Enemy')
    for _, unit in targetUnits do
        if not unit.Dead and not unit.Tractored then
            if ignoreNotCompleted then
                if unit:GetFractionComplete() ~= 1 then
                    continue
                end
            end
            local unitPos = unit:GetPosition()
            local dx = unitPos[1] - position[1]
            local dz = unitPos[3] - position[3]
            local distance = dx * dx + dz * dz
            local unitThreat = unit.Blueprint.Defense.SurfaceThreatLevel or 0
            if unitTable.ClosestUnitDistance == 0 or unitTable.ClosestUnitDistance > distance then
                unitTable.ClosestUnitDistance = distance
            end
            local unitCats = unit.Blueprint.CategoriesHash
            if unitCats.COMMAND then
                local commanderThreat = unit:EnhancementThreatReturn()
                unitTable.CommandThreat.TotalThreat = unitTable.CommandThreat.TotalThreat + commanderThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + commanderThreat
                RNGINSERT(unitTable.CommandThreat.Units, {Object = unit, Distance = distance, Threat = commanderThreat})
            elseif unitCats.EXPERIMENTAL and (unitCats.LAND or unitCats.AMPHIBIOUS) then
                unitTable.ExperimentalThreat.TotalThreat = unitTable.ExperimentalThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.ExperimentalThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
            elseif unitCats.AIR and (unitCats.BOMBER or unitCats.GROUNDATTACK) then
                unitTable.AirSurfaceThreat.TotalThreat = unitTable.AirSurfaceThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.AirSurfaceThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
            elseif (unitCats.LAND or unitCats.AMPHIBIOUS or unitCats.HOVER) and (unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE) and not unitCats.SCOUT then
                local unitRange = GetUnitMaxWeaponRange(unit)
                if experimentalRange then
                    if unitRange < experimentalRange then
                        unitTable.InRangeThreat = unitTable.InRangeThreat + unitThreat
                    end
                end
                if unitRange > 35 then
                    if unitCats.INDIRECTFIRE and not unitCats.SNIPER then
                        unitThreat = unitThreat * 0.3
                    end
                    unitTable.RangedUnitThreat.TotalThreat = unitTable.RangedUnitThreat.TotalThreat + unitThreat
                    unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                    RNGINSERT(unitTable.RangedUnitThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
                else
                    if unitCats.INDIRECTFIRE then
                        unitThreat = unitThreat * 0.3
                    end
                    unitTable.CloseUnitThreat.TotalThreat = unitTable.CloseUnitThreat.TotalThreat + unitThreat
                    unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                    RNGINSERT(unitTable.CloseUnitThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
                end
            elseif unitCats.STRUCTURE and (unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE) then
                if unitCats.ARTILLERY and unitCats.TECH2 then
                    local unitRange = GetUnitMaxWeaponRange(unit)
                    if unitRange > unitTable.MaxUnitRange then
                        unitTable.MaxUnitRange = unitRange
                    end
                    if unitThreat == 0 and unit.Blueprint.Weapon then
                        for _, weapon in unit.Blueprint.Weapon do
                            if weapon.RangeCategory == 'UWRC_IndirectFire' or string.find(weapon.WeaponCategory or 'nope', 'Artillery') then
                                local unitDps = RUtils.CalculatedDPSRNG(weapon)
                                unitThreat = (unitDps * 0.3)
                            end
                        end
                    end
                    if experimentalRange then
                        if unitRange < experimentalRange then
                            unitTable.InRangeThreat = unitTable.InRangeThreat + unitThreat
                        end
                    end
                    unitTable.ArtilleryThreat.TotalThreat = unitTable.ArtilleryThreat.TotalThreat + unitThreat
                    unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                    RNGINSERT(unitTable.ArtilleryThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
                elseif unitCats.TACTICALMISSILEPLATFORM then
                    -- This shouldnt be a static number but the threat calculations are causing tmls to have over inflated values. Will try fix the faf blueprint-ai.lua calculation soon.
                    unitTable.DefenseThreat.TotalThreat = unitTable.DefenseThreat.TotalThreat + 120
                    unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + 120
                    RNGINSERT(unitTable.DefenseThreat.Units, {Object = unit, Distance = distance, Threat = 120})
                else
                    local unitRange = GetUnitMaxWeaponRange(unit)
                    if experimentalRange and experimentalRange > unitRange then
                        local rangeAdvantage = experimentalRange - unitRange
                        -- Bigger range advantage = lower effective threat
                        if distance > (unitRange * unitRange) then
                            local reductionFactor = math.max(0.25, 1.0 - (rangeAdvantage / experimentalRange) * 0.6)
                            unitThreat = unitThreat * reductionFactor
                        end
                    end
                    unitTable.DefenseThreat.TotalThreat = unitTable.DefenseThreat.TotalThreat + unitThreat
                    unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                    RNGINSERT(unitTable.DefenseThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
                end
            elseif unitCats.NAVAL and (unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE) then
                local unitRange = GetUnitMaxWeaponRange(unit)
                if unitRange > unitTable.MaxUnitRange then
                    unitTable.MaxUnitRange = unitRange
                end
                if unitRange > 35 or distance < 1225 then
                    unitTable.NavalUnitThreat.TotalThreat = unitTable.NavalUnitThreat.TotalThreat + unitThreat
                    unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                    RNGINSERT(unitTable.NavalUnitThreat.Units, {Object = unit, Distance = distance, Threat = unitThreat})
                end
            end
        end
    end
    return unitTable
end

function ExperimentalAirTargetLocalCheckRNG(aiBrain, position, platoon, maxRange, ignoreNotCompleted)
    if not position then
        position = platoon:GetPlatoonPosition()
    end
    if not aiBrain or not position or not maxRange then
        WARN('Missing Required parameters for ExperimentalTargetLocalCheckRNG')
        return false
    end
    if not platoon.MovementLayer then
        AIAttackUtils.GetMostRestrictiveLayerRNG(platoon)
    end
    local unitTable = {
        TotalSuroundingThreat = 0,
        ClosestUnitDistance = 0,
        AirSurfaceThreat = {
            TotalThreat = 0,
            Units = {}
        },
        AirThreat = {
            TotalThreat = 0,
            Units = {}
        },
        NavalUnitThreat = {
            TotalThreat = 0,
            Units = {}
        },
        DefenseThreat = {
            TotalThreat = 0,
            Units = {}
        },
        LandUnitThreat = {
            TotalThreat = 0,
            Units = {}
        },
        StructureUnitThreat = {
            TotalThreat = 0,
            Units = {}
        },
        ExperimentalThreat = {
            TotalThreat = 0,
            TotalCount = 0,
            Units = {}
        },
        CommandThreat = {
            TotalThreat = 0,
            TotalCount = 0,
            Units = {}
        },
    }
    local targetUnits = GetUnitsAroundPoint(aiBrain, categories.ALLUNITS - categories.INSIGNIFICANTUNIT, position, maxRange, 'Enemy')
    for _, unit in targetUnits do
        if not unit.Dead and not unit.Tractored then
            if ignoreNotCompleted then
                if unit:GetFractionComplete() ~= 1 then
                    continue
                end
            end
            local unitPos = unit:GetPosition()
            local dx = unitPos[1] - position[1]
            local dz = unitPos[3] - position[3]
            local distance = dx * dx + dz * dz
            local unitThreat = unit.Blueprint.Defense.AirThreatLevel or 0
            if unitTable.ClosestUnitDistance == 0 or unitTable.ClosestUnitDistance > distance then
                unitTable.ClosestUnitDistance = distance
            end
            if unit.Blueprint.CategoriesHash.COMMAND then
                local commanderThreat = unit:EnhancementThreatReturn()
                unitTable.CommandThreat.TotalThreat = unitTable.CommandThreat.TotalThreat + commanderThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + commanderThreat
                RNGINSERT(unitTable.CommandThreat.Units, {Object = unit, Distance = distance})
            elseif unit.Blueprint.CategoriesHash.EXPERIMENTAL and (unit.Blueprint.CategoriesHash.LAND or unit.Blueprint.CategoriesHash.AMPHIBIOUS) then
                unitTable.ExperimentalThreat.TotalThreat = unitTable.ExperimentalThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.ExperimentalThreat.Units, {Object = unit, Distance = distance})
            elseif unit.Blueprint.CategoriesHash.AIR and (unit.Blueprint.CategoriesHash.ANTIAIR or unit.Blueprint.CategoriesHash.GROUNDATTACK) then
                unitTable.AirThreat.TotalThreat = unitTable.AirThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.AirThreat.Units, {Object = unit, Distance = distance})
            elseif (unit.Blueprint.CategoriesHash.LAND or unit.Blueprint.CategoriesHash.AMPHIBIOUS) and unit.Blueprint.CategoriesHash.ANTIAIR then
                unitTable.AirSurfaceThreat.TotalThreat = unitTable.AirSurfaceThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.AirSurfaceThreat.Units, {Object = unit, Distance = distance})
            elseif unit.Blueprint.CategoriesHash.STRUCTURE and unit.Blueprint.CategoriesHash.ANTIAIR  then
                unitTable.DefenseThreat.TotalThreat = unitTable.DefenseThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.DefenseThreat.Units, {Object = unit, Distance = distance})
            elseif unit.Blueprint.CategoriesHash.NAVAL and unit.Blueprint.CategoriesHash.ANTIAIR and not unit.Blueprint.CategoriesHash.WEAKANTIAIR then
                unitTable.NavalUnitThreat.TotalThreat = unitTable.NavalUnitThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.NavalUnitThreat.Units, {Object = unit, Distance = distance})
            elseif unit.Blueprint.CategoriesHash.MOBILE and (unit.Blueprint.CategoriesHash.DIRECTFIRE or unit.Blueprint.CategoriesHash.INDIRECTFIRE) then
                unitTable.LandUnitThreat.TotalThreat = unitTable.LandUnitThreat.TotalThreat + unitThreat
                unitTable.TotalSuroundingThreat = unitTable.TotalSuroundingThreat + unitThreat
                RNGINSERT(unitTable.LandUnitThreat.Units, {Object = unit, Distance = distance})
            elseif unit.Blueprint.CategoriesHash.STRUCTURE and (unit.Blueprint.CategoriesHash.ENERGYPRODUCTION or unit.Blueprint.CategoriesHash.SHIELD or unit.Blueprint.CategoriesHash.STRATEGIC or unit.Blueprint.CategoriesHash.EXPERIMENTAL) then
                local unitThreat = unit.Blueprint.Defense.EconomyThreatLevel or 0
                unitTable.StructureUnitThreat.TotalThreat = unitTable.StructureUnitThreat.TotalThreat + unitThreat
                RNGINSERT(unitTable.StructureUnitThreat.Units, {Object = unit, Distance = distance})
            end
        end
    end
    return unitTable
end

FindExperimentalTargetRNG = function(aiBrain, platoon, layer, experimentalPosition)
    local im = IntelManagerRNG.GetIntelManager(aiBrain)
    if not im.MapIntelStats.ScoutLocationsBuilt then
        -- No target
        return
    end

    local bestUnit
    local bestBase
    local highPriorityDistanceLimit = 22500
    if layer == 'Air' then
        highPriorityDistanceLimit = 40000
    end
    -- If we haven't found a target check the main bases radius for any units, 
    -- Check if there are any high priority units from the main base position. But only if we came online around that position.
    if experimentalPosition and VDist3Sq(experimentalPosition, aiBrain.BuilderManagers['MAIN'].Position) < highPriorityDistanceLimit then
        if not bestUnit then
            if layer == 'Air' then
                bestUnit = RUtils.CheckHighPriorityTarget(aiBrain, nil, platoon, false, true, false, false, true)
            elseif layer == 'Water' then
                bestUnit = RUtils.CheckHighPriorityTarget(aiBrain, nil, platoon, false, true)
                --LOG('Air experimental looking for high priority target, current distance from main base is '..tostring(VDist3Sq(experimentalPosition, aiBrain.BuilderManagers['MAIN'].Position)))
            else
                bestUnit = RUtils.CheckHighPriorityTarget(aiBrain, nil, platoon, false, false)
            end
            if bestUnit and not bestUnit.Dead then
                bestBase = {}
                bestBase.Position = bestUnit:GetPosition()
                return bestUnit, bestBase
            end
        end
    end

    -- First we look for an acu snipe mission.
    -- Needs more logic for ACU's that are in bases or firebases.
    for k, v in aiBrain.TacticalMonitor.TacticalMissions.ACUSnipe do
        if v.LAND.GameTime and v.LAND.GameTime + 300 > GetGameTimeSeconds() then
            if RUtils.HaveUnitVisual(aiBrain, aiBrain.EnemyIntel.ACU[k].Unit, true) then
                if not RUtils.PositionInWater(aiBrain.EnemyIntel.ACU[k].Position) then
                    bestUnit = aiBrain.EnemyIntel.ACU[k].Unit
                end
                break
            end
        end
    end
    if bestUnit and not bestUnit.Dead then
        bestBase = {}
        bestBase.Position = bestUnit:GetPosition()
        return bestUnit, bestBase
    end

    local enemyBases = aiBrain.EnemyIntel.EnemyThreatLocations
    
    local highestPriorityValue = 0
    local airThreatWeightFactor = 0.75
    local aaThreatWeightFactor = 1.25
    -- Now we look at bases of any sort and find the highest mass worth then selecting the most valuable unit in that base.
        
    for _, x in enemyBases do
        for _, z in x do
            if z.StructuresNotMex then
                --RNGLOG('Base Position with '..base.Threat..' threat')
                local unitsAtBase = aiBrain:GetUnitsAroundPoint(categories.STRUCTURE, z.Position, 100, 'Enemy')
                local massValue = 0
                local massUnitValue = 0
                local highestMassValueUnit = 0
                local targetUnit

                for _, unit in unitsAtBase do
                    if not unit.Dead then
                        if unit.Blueprint.Economy.BuildCostMass then
                            if unit.Blueprint.CategoriesHash.DEFENSE then
                                massValue = massValue + (unit.Blueprint.Economy.BuildCostMass * 1.5)
                                massUnitValue = (unit.Blueprint.Economy.BuildCostMass * 1.5)
                            elseif unit.Blueprint.CategoriesHash.TECH3 and unit.Blueprint.CategoriesHash.ANTIMISSILE and unit.Blueprint.CategoriesHash.SILO then
                                massValue = massValue + (unit.Blueprint.Economy.BuildCostMass * 3)
                                massUnitValue = (unit.Blueprint.Economy.BuildCostMass * 3)
                            else
                                massValue = massValue + unit.Blueprint.Economy.BuildCostMass
                                massUnitValue = (unit.Blueprint.Economy.BuildCostMass)
                            end
                        end
                        if (not targetUnit) or massUnitValue > highestMassValueUnit then
                            highestMassValueUnit = massUnitValue
                            targetUnit = unit
                        end
                    end
                end
                local priorityValue

                if layer == 'Air' then
                    local aaThreat = z.AntiAir or 0
                    local airThreat = z.Air or 0
                    priorityValue = massValue - ((airThreat * airThreatWeightFactor) + (aaThreat * aaThreatWeightFactor))
                else
                    priorityValue = massValue
                end

                if priorityValue > 0 then
                    if priorityValue > highestPriorityValue then
                        bestBase = z
                        highestPriorityValue = priorityValue
                        bestUnit = targetUnit
                    elseif priorityValue == highestPriorityValue then
                        local dist1 = VDist2Sq(experimentalPosition[1], experimentalPosition[3], z.Position[1], z.Position[3])
                        local dist2 = VDist2Sq(experimentalPosition[1], experimentalPosition[3], bestBase.Position[1], bestBase.Position[3])
                        if dist1 < dist2 then
                            bestBase = z
                            bestUnit = targetUnit
                        end
                    end
                end
            end
        end
    end
    if bestBase and bestUnit then
        return bestUnit, bestBase
    end

    return false, false
end

function PositionInWater(position)
    local inWater = GetTerrainHeight(position[1], position[3]) < GetSurfaceHeight(position[1], position[3])
    return inWater
end

function GenerateGridPositions(referencePosition, distanceBetweenPositions, unitCount)
    local gridPositions = {}
    local gridSize = math.ceil(math.sqrt(unitCount))
    local numRows = math.ceil(unitCount / gridSize)
    local numCols = gridSize
    
    for row = 1, numRows do
        for col = 1, numCols do
            local xOffset = (col - 1) * distanceBetweenPositions
            local zOffset = (row - 1) * distanceBetweenPositions
            
            local newPosition = {
                referencePosition[1] + xOffset,
                referencePosition[2],
                referencePosition[3] + zOffset
            }
            table.insert(gridPositions, newPosition)
        end
    end
    
    return gridPositions
end

function GetClosestTargetByIMAP(aiBrain, platoon, position, threatType, searchFilter, avoidThreat, layer)
    local platoonPosition = platoon.Pos or platoon:GetPlatoonPosition()
    if not platoonPosition then
        return false
    end

    local id = platoon.machinedata.id
    local threatcandidates = {}
    local enemyThreat = aiBrain:GetThreatsAroundPosition(position, 16, true, threatType)
    local platoonWeaponRange = platoon['rngdata'].MaxPlatoonWeaponRange or 0
    local movementLayer = (layer == 'Sub' and 'Water') or layer or platoon.MovementLayer

    local function ViableTargetCheck(unit, unitPosition)
        if not unit or unit.Dead then
            return false
        end
        if NavUtils.CanPathTo(movementLayer, platoonPosition, unitPosition) then
            return unitPosition
        end
        if movementLayer ~= 'Water' or platoonWeaponRange <= 0 then
            return false
        end

        local weaponRangeSq = platoonWeaponRange * platoonWeaponRange
        local waterPositions = NavUtils.GetPositionsInRadius('Water', unitPosition, platoonWeaponRange + 30, 9) or {}
        local bestPosition
        local bestDistanceSq
        for _, waterPosition in waterPositions do
            local rangeX = waterPosition[1] - unitPosition[1]
            local rangeZ = waterPosition[3] - unitPosition[3]
            local targetDistanceSq = rangeX * rangeX + rangeZ * rangeZ
            if targetDistanceSq <= weaponRangeSq
                and not aiBrain:CheckBlockingTerrain(waterPosition, unitPosition, 'low')
                and NavUtils.CanPathTo('Water', platoonPosition, waterPosition)
            then
                local distanceX = waterPosition[1] - platoonPosition[1]
                local distanceZ = waterPosition[3] - platoonPosition[3]
                local distanceSq = distanceX * distanceX + distanceZ * distanceZ
                if not bestDistanceSq or distanceSq < bestDistanceSq then
                    bestPosition = waterPosition
                    bestDistanceSq = distanceSq
                end
            end
        end
        return bestPosition or false
    end

    for _, threat in enemyThreat do
        local tx = position[1] - threat[1]
        local tz = position[3] - threat[2]
        local threatDistance = tx * tx + tz * tz
        if threat[3] > 0 then
            table.insert(threatcandidates, { Position = { threat[1], 0, threat[2] }, Distance = threatDistance, Threat = threat[3], Type = threatType})
        end
    end
    if layer ~= 'Sub' then
        local structureThreat = aiBrain:GetThreatsAroundPosition(position, 16, true, 'Structures')
        for _, threat in structureThreat do
            local tx = position[1] - threat[1]
            local tz = position[3] - threat[2]
            local threatDistance = tx * tx + tz * tz
            if threat[3] > 0 then
                local navalCheckPoints = NavUtils.GetPositionsInRadius('Water', {threat[1], GetSurfaceHeight(threat[1], threat[2]),threat[2]}, platoonWeaponRange)
                if not table.empty(navalCheckPoints) then
                    table.insert(threatcandidates, { Position = { threat[1], 0, threat[2] }, Distance = threatDistance, Threat = threat[3], Type = 'Structures'})
                end
            end
        end
    end
    if not table.empty(threatcandidates) then
        table.sort(threatcandidates, function(a,b ) return a.Distance < b.Distance end)
        local gameTime = GetGameTimeSeconds()
        local targetCandidates = {}
        local targetApproachPositions = {}
        local checkedUnits = {}
        for _, grid in threatcandidates do
            local targetUnits = aiBrain:GetUnitsAroundPoint(searchFilter, grid.Position, aiBrain.BrainIntel.IMAPConfig.OgridRadius, 'Enemy')
            if not table.empty(targetUnits) then
                local antiThreat = aiBrain:GetThreatAtPosition(grid.Position, aiBrain.BrainIntel.IMAPConfig.Rings, true, avoidThreat)
                for _, unit in targetUnits do
                    local targetId = unit and unit.EntityId
                    if targetId and not checkedUnits[targetId] and not unit.Dead then
                        checkedUnits[targetId] = true
                        if not unit['rngdata'] then
                            unit['rngdata'] = {}
                        end
                        local unitData = unit['rngdata']
                        local unitCats = unit.Blueprint.CategoriesHash
                        local unithealth = GetTrueHealth(unit, true)
                        if not (layer == 'Sub' and unitCats.HOVER) then
                            local unitPos = unit:GetPosition()
                            local approachPosition = ViableTargetCheck(unit, unitPos)
                            if approachPosition then
                                unitData.machinepriority = unitData.machinepriority or {}
                                unitData.machinedistance = unitData.machinedistance or {}
                                if not unitData.dangerupdate or not unitData.machinedanger or gameTime - unitData.dangerupdate > 10 then
                                    unitData.machinedanger = math.max(10, antiThreat)
                                    unitData.dangerupdate = gameTime
                                end
                                if not unitData.machinevalue then
                                    unitData.machinevalue = unit.Blueprint.Economy.BuildCostMass / unithealth
                                end
                                unitData.machineworth = unitData.machinevalue / unithealth
                                unitData.machinedistance[id] = VDist3(position, unitPos)
                                unitData.machinepriority[id] = unitData.machineworth / math.max(30, unitData.machinedistance[id]) / unitData.machinedanger
                                targetApproachPositions[targetId] = approachPosition
                                table.insert(targetCandidates, unit)
                            end
                        end
                    end
                end
            end
        end
        if not table.empty(targetCandidates) then
            table.sort(targetCandidates, function(a, b)
                return a['rngdata'].machinepriority[id] > b['rngdata'].machinepriority[id]
            end)
            return targetCandidates, targetApproachPositions
        end
    else
        return false
    end
    return false
end

function GetBuildableUnitId(aiBrain, unit, category)
    local Game = import("/lua/game.lua")
    local armyIndex = aiBrain:GetArmyIndex()
    local bluePrints = EntityCategoryGetUnitList(category)
    local blueprintOptions = {}
    if unit.CanBuild then
        for _, v in bluePrints do
            if unit:CanBuild(v) and not(Game.IsRestricted(v, armyIndex)) then
                table.insert(blueprintOptions, v)
            end
        end
    end
    return blueprintOptions
end

SetupStateBuildAICallbacksRNG = function(eng)
    if eng and not eng.Dead then
        local aiBrain = eng:GetAIBrain()
        if not eng.StateBuildDoneCallbackSet and eng.PlatoonHandle and aiBrain:PlatoonExists(eng.PlatoonHandle) then
            import('/lua/ScenarioTriggers.lua').CreateUnitBuiltTrigger(BuildAIDoneRNG, eng, categories.ALLUNITS)
            eng.StateBuildDoneCallbackSet = true
        end
        if not eng.StateFailedToBuildCallbackSet and eng.PlatoonHandle and aiBrain:PlatoonExists(eng.PlatoonHandle) then
            import('/lua/ScenarioTriggers.lua').CreateOnFailedToBuildTrigger(BuildAIFailedRNG, eng)
            eng.StateFailedToBuildCallbackSet = true
        end
        if not eng.StateStartBuildCallbackSet and eng.PlatoonHandle and aiBrain:PlatoonExists(eng.PlatoonHandle) then
            -- note the CreateStartBuildTrigger says it takes a category but in reality it doesn't
            import('/lua/ScenarioTriggers.lua').CreateStartBuildTrigger(StartBuildRNG, eng)
            eng.StateStartBuildCallbackSet = true
        end
        --[[
        if not eng.StateCaptureDoneCallbackSet and eng.PlatoonHandle and aiBrain:PlatoonExists(eng.PlatoonHandle) then
            import('/lua/ScenarioTriggers.lua').CreateUnitStopCaptureTrigger(CaptureDoneRNG, eng)
            eng.StateCaptureDoneCallbackSet = true
        end
        ]]
    end
end

CaptureDoneRNG = function(unit, params)
    if unit.Active or unit.Dead then return end
    if not unit.AIPlatoonReference then return end
    --RNGLOG("*AI DEBUG: Capture done" .. unit.EntityId)
    unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.CompleteBuild)
end

BuildAIDoneRNG = function(unit, params)
    if unit.Active or unit.Dead then 
        return 
    end
    if not unit.AIPlatoonReference then 
        return 
    end
    if unit.CustomState then
        return 
    end
    if unit.EngineerBuildQueue and not table.empty(unit.EngineerBuildQueue) then
        if unit.EngineerBuildQueue[1][7] then
            ReleaseMassMarker(unit, unit.EngineerBuildQueue[1][7])
        end
        table.remove(unit.EngineerBuildQueue, 1)
    end
    if unit.UnitBeingBuilt then
        local unitBeingBuilt = unit.UnitBeingBuilt
        local locationType = unit.PlatoonHandle and (unit.PlatoonHandle.PlatoonData and unit.PlatoonHandle.PlatoonData.Construction.LocationType or unit.PlatoonHandle.LocationType)
        if locationType then
            local aiBrain = unit.Brain
            if aiBrain.BuilderManagers[locationType].EngineerManager.StructuresBeingBuilt then
                --LOG('StructuresBeingBuilt exist on engineer manager '..repr(aiBrain.BuilderManagers[locationType].EngineerManager.StructuresBeingBuilt))
                local structuresBeingBuilt = aiBrain.BuilderManagers[locationType].EngineerManager.StructuresBeingBuilt
                local unitBp = unitBeingBuilt.Blueprint
                if structuresBeingBuilt[unitBp.TechCategory][unitBeingBuilt.EntityId] then
                    structuresBeingBuilt[unitBp.TechCategory][unitBeingBuilt.EntityId] = nil
                end
            end
        end
    end
    if table.empty(unit.EngineerBuildQueue) and unit.PlatoonHandle.ChangeStateExt then
        unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.CompleteBuild)
    end
    --RNGLOG('Queue size after remove '..RNGGETN(unit.EngineerBuildQueue))
end

BuildAIFailedRNG = function(unit, params)
    if unit.Active or unit.Dead then 
        return
    end
    if not unit.AIPlatoonReference then return end
    --LOG('BuildFailed triggered Platoon was '..tostring(unit.PlatoonHandle.BuilderName))
    -- RNGLOG: Capture callback context
    if not unit.BuildFailedCount then
        unit.BuildFailedCount = 0
    end
    if unit.CustomState then 
        return 
    end
    unit.BuildFailedCount = unit.BuildFailedCount + 1
    if unit.BuildFailedCount > 4 and not table.empty(unit.EngineerBuildQueue) then
        table.remove(unit.EngineerBuildQueue, 1)
        if unit.PlatoonHandle.ChangeStateExt then
            unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.PerformBuildTask)
        end
    elseif not unit.PlatoonHandle.HighValueDiscard then
        if not unit.PerformingBuildTask then
            if unit.PlatoonHandle.ChangeStateExt then
                unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.CompleteBuild)
            end
        else
            unit.PerformingBuildTask = false
            if unit.PlatoonHandle.ChangeStateExt then
                unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.CompleteBuild)
            end
        end
    end
end

StartBuildRNG = function(eng, unit)
    if eng.Active or eng.Dead then return end
    if not eng.AIPlatoonReference then return end
    --LOG("*AI DEBUG: Build done " .. unit.EntityId)
    if eng and not eng.Dead and unit and not unit.Dead then
        local locationType = eng.PlatoonHandle and (eng.PlatoonHandle.PlatoonData and eng.PlatoonHandle.PlatoonData.Construction.LocationType or eng.PlatoonHandle.LocationType)
        local highValue = eng.PlatoonHandle and (eng.PlatoonHandle.PlatoonData and eng.PlatoonHandle.PlatoonData.Construction.HighValue or false)
        if locationType then
            local aiBrain = eng.Brain
            local multiplier = aiBrain.EcoManager.EcoMultiplier
            if aiBrain.BuilderManagers[locationType].EngineerManager.StructuresBeingBuilt then
                --LOG('StructuresBeingBuilt exist on engineer manager '..repr(aiBrain.BuilderManagers[locationType].EngineerManager.StructuresBeingBuilt))
                local structuresBeingBuilt = aiBrain.BuilderManagers[locationType].EngineerManager.StructuresBeingBuilt
                local queuedStructures = aiBrain.BuilderManagers[locationType].EngineerManager.QueuedStructures
                local unitBp = unit.Blueprint
                --LOG('Unit tech category is '..repr(unitBp.TechCategory))
                local unitsBeingBuilt = 0
                --if structuresBeingBuilt['QUEUED'][unitBp.TechCategory] then
                if structuresBeingBuilt[unitBp.TechCategory] and not structuresBeingBuilt[unitBp.TechCategory][unit.EntityId] then
                    for _, v in structuresBeingBuilt do
                        for _, c in v do
                            if c.Unit and not c.Unit.Dead and c.HighValue then
                                if c.Unit:GetFractionComplete() < 0.98 then
                                    unitsBeingBuilt = unitsBeingBuilt + 1
                                end
                            end
                        end
                    end
                    if highValue and unitsBeingBuilt > 0 and aiBrain.EconomyOverTimeCurrent.MassIncome * 10 < aiBrain.EcoManager.ApproxFactoryMassConsumption + (275 * multiplier) then
                        if queuedStructures[unitBp.TechCategory][eng.EntityId] then
                            queuedStructures[unitBp.TechCategory][eng.EntityId] = nil
                        end
                        eng.PlatoonHandle.BuilderData = {
                            Unit = unit
                        }
                        eng.PlatoonHandle.HighValueDiscard = true
                        eng.PlatoonHandle:ChangeStateExt(eng.PlatoonHandle.DiscardCurrentBuild)
                    else
                        if queuedStructures[unitBp.TechCategory][eng.EntityId] then
                            queuedStructures[unitBp.TechCategory][eng.EntityId] = nil
                        end
                        structuresBeingBuilt[unitBp.TechCategory][unit.EntityId] = { Unit = unit, HighValue = highValue, Engineer = eng}
                    end
                end
            end
        end
    end
end

function AIBuildAdjacencyPriorityRNG(aiBrain, builder, buildingType, whatToBuild, closeToBuilder, relative, buildingTemplate, baseTemplate, reference, cons)
    local scaleCount = 1
    local VDist3Sq = VDist3Sq
    local Centered=cons.Centered
    local AdjacencyBias=cons.AdjacencyBias
    local enemyReferencePos = aiBrain.emanager.enemy.Position or aiBrain.MapCenterPoint
    if AdjacencyBias then
        if AdjacencyBias=='Forward' then
            for _,v in reference do
                table.sort(v,function(a,b) return VDist3Sq(a:GetPosition(),enemyReferencePos)<VDist3Sq(b:GetPosition(),enemyReferencePos) end)
            end
        elseif AdjacencyBias=='Back' then
            for _,v in reference do
                table.sort(v,function(a,b) return VDist3Sq(a:GetPosition(),enemyReferencePos)>VDist3Sq(b:GetPosition(),enemyReferencePos) end)
            end
        elseif AdjacencyBias=='BackClose' then
            for _,v in reference do
                table.sort(v,function(a,b) return VDist3Sq(a:GetPosition(),enemyReferencePos)/VDist3Sq(a:GetPosition(),builder:GetPosition())>VDist3Sq(b:GetPosition(),enemyReferencePos)/VDist3Sq(b:GetPosition(),builder:GetPosition()) end)
            end
        elseif AdjacencyBias=='ForwardClose' then
            for _,v in reference do
                table.sort(v,function(a,b) return VDist3Sq(a:GetPosition(),enemyReferencePos)*VDist3Sq(a:GetPosition(),builder:GetPosition())<VDist3Sq(b:GetPosition(),enemyReferencePos)*VDist3Sq(b:GetPosition(),builder:GetPosition()) end)
            end
        end
    end
    local function normalposition(vec)
        return {vec[1],GetTerrainHeight(vec[1],vec[2]),vec[2]}
    end
    local function heightbuildpos(vec)
        return {vec[1],vec[2],GetTerrainHeight(vec[1],vec[2])}
    end
    if whatToBuild then
        local unitSize = ALLBPS[whatToBuild].Physics
        local template = {}
        table.insert(template, {})
        table.insert(template[1], { buildingType })
        --RNGLOG('reference contains '..repr(table.getn(reference))..' items')
        if cons.Scale then
            --RNGLOG('Scale construction option is true')
            if buildingType == 'T1EnergyProduction' then
                --RNGLOG('buildingType is T1EnergyProduction')
                if aiBrain.EconomyMonitorThread then
                    local currentEnergyTrend = aiBrain.EconomyOverTimeCurrent.EnergyTrendOverTime
                    --RNGLOG('EnergyTrend when going to build T1 power '..currentEnergyTrend)
                    --RNGLOG('Amount of power needed is '..(120 - currentEnergyTrend))
                    local energyNumber = 120 - currentEnergyTrend
                    scaleCount = math.max(1, math.ceil(energyNumber/20))
                end
            end
        end
        local scalenumber = 0
        local itemQueued = false
        for i=1, scaleCount do
            scalenumber = scalenumber + 1
            for _,x in reference do
                for k,v in x do
                    if not Centered then
                        if not v.Dead then
                            local targetSize = v.Blueprint.Physics
                            local targetPos = v:GetPosition()
                            local differenceX=math.abs(targetSize.SkirtSizeX-unitSize.SkirtSizeX)
                            local offsetX=math.floor(differenceX/2)
                            local differenceZ=math.abs(targetSize.SkirtSizeZ-unitSize.SkirtSizeZ)
                            local offsetZ=math.floor(differenceZ/2)
                            local offsetfactory=0
                            if EntityCategoryContains(categories.FACTORY, v) and (buildingType=='T1LandFactory' or buildingType=='T2SupportLandFactory' or buildingType=='T3SupportLandFactory') then
                                offsetfactory=2
                            end
                            -- Top/bottom of unit
                            for i=-offsetX,offsetX do
                                local testPos = { targetPos[1] + (i * 1), targetPos[3]-targetSize.SkirtSizeZ/2-(unitSize.SkirtSizeZ/2)-offsetfactory, 0 }
                                local testPos2 = { targetPos[1] + (i * 1), targetPos[3]+targetSize.SkirtSizeZ/2+(unitSize.SkirtSizeZ/2)+offsetfactory, 0 }
                                -- check if the buildplace is to close to the border or inside buildable area
                                if testPos[1] > 8 and testPos[1] < ScenarioInfo.size[1] - 8 and testPos[2] > 8 and testPos[2] < ScenarioInfo.size[2] - 8 then
                                    --ForkThread(RNGtemporaryrenderbuildsquare,testPos,unitSize.SkirtSizeX,unitSize.SkirtSizeZ)
                                    --table.insert(template[1], testPos)
                                    if aiBrain:CanBuildStructureAt(whatToBuild, normalposition(testPos)) then
                                        if cons.AvoidCategory and aiBrain:GetNumUnitsAroundPoint(cons.AvoidCategory, normalposition(testPos), cons.maxRadius, 'Ally')<cons.maxUnits then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        elseif not cons.AvoidCategory then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        end
                                    end
                                end
                                if testPos2[1] > 8 and testPos2[1] < ScenarioInfo.size[1] - 8 and testPos2[2] > 8 and testPos2[2] < ScenarioInfo.size[2] - 8 then
                                    --ForkThread(RNGtemporaryrenderbuildsquare,testPos2,unitSize.SkirtSizeX,unitSize.SkirtSizeZ)
                                    --table.insert(template[1], testPos2)
                                    if aiBrain:CanBuildStructureAt(whatToBuild, normalposition(testPos2)) then
                                        if cons.AvoidCategory and aiBrain:GetNumUnitsAroundPoint(cons.AvoidCategory, normalposition(testPos2), cons.maxRadius, 'Ally')<cons.maxUnits then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos2), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        elseif not cons.AvoidCategory then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos2), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        end
                                    end
                                end
                            end
                            -- Sides of unit
                            for i=-offsetZ,offsetZ do
                                local testPos = { targetPos[1]-targetSize.SkirtSizeX/2-(unitSize.SkirtSizeX/2)-offsetfactory, targetPos[3] + (i * 1), 0 }
                                local testPos2 = { targetPos[1]+targetSize.SkirtSizeX/2+(unitSize.SkirtSizeX/2)+offsetfactory, targetPos[3] + (i * 1), 0 }
                                if testPos[1] > 8 and testPos[1] < ScenarioInfo.size[1] - 8 and testPos[2] > 8 and testPos[2] < ScenarioInfo.size[2] - 8 then
                                    --ForkThread(RNGtemporaryrenderbuildsquare,testPos,unitSize.SkirtSizeX,unitSize.SkirtSizeZ)
                                    --table.insert(template[1], testPos)
                                    if aiBrain:CanBuildStructureAt(whatToBuild, normalposition(testPos)) then
                                        if cons.AvoidCategory and aiBrain:GetNumUnitsAroundPoint(cons.AvoidCategory, normalposition(testPos), cons.maxRadius, 'Ally')<cons.maxUnits then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        elseif not cons.AvoidCategory then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        end
                                    end
                                end
                                if testPos2[1] > 8 and testPos2[1] < ScenarioInfo.size[1] - 8 and testPos2[2] > 8 and testPos2[2] < ScenarioInfo.size[2] - 8 then
                                    --ForkThread(RNGtemporaryrenderbuildsquare,testPos2,unitSize.SkirtSizeX,unitSize.SkirtSizeZ)
                                    --table.insert(template[1], testPos2)
                                    if aiBrain:CanBuildStructureAt(whatToBuild, normalposition(testPos2)) then
                                        if cons.AvoidCategory and aiBrain:GetNumUnitsAroundPoint(cons.AvoidCategory, normalposition(testPos2), cons.maxRadius, 'Ally')<cons.maxUnits then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos2), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        elseif not cons.AvoidCategory then
                                            AddToBuildQueueRNG(aiBrain, builder, whatToBuild, heightbuildpos(testPos2), false)
                                            if cons.Scale then
                                                itemQueued = true
                                                break
                                            end
                                            return true
                                        end
                                    end
                                end
                            end
                        end
                    else
                        if not v.Dead then
                            local targetSize = v:GetBlueprint().Physics
                            local targetPos = v:GetPosition()
                            targetPos[1] = targetPos[1]-- - (targetSize.SkirtSizeX/2)
                            targetPos[3] = targetPos[3]-- - (targetSize.SkirtSizeZ/2)
                            -- Top/bottom of unit
                            local testPos = { targetPos[1], targetPos[3]-targetSize.SkirtSizeZ/2-(unitSize.SkirtSizeZ/2), 0 }
                            local testPos2 = { targetPos[1], targetPos[3]+targetSize.SkirtSizeZ/2+(unitSize.SkirtSizeZ/2), 0 }
                            -- check if the buildplace is to close to the border or inside buildable area
                            if testPos[1] > 8 and testPos[1] < ScenarioInfo.size[1] - 8 and testPos[2] > 8 and testPos[2] < ScenarioInfo.size[2] - 8 then
                                table.insert(template[1], testPos)
                            end
                            if testPos2[1] > 8 and testPos2[1] < ScenarioInfo.size[1] - 8 and testPos2[2] > 8 and testPos2[2] < ScenarioInfo.size[2] - 8 then
                                table.insert(template[1], testPos2)
                            end
                            -- Sides of unit
                            local testPos = { targetPos[1]+targetSize.SkirtSizeX/2 + (unitSize.SkirtSizeX/2), targetPos[3], 0 }
                            local testPos2 = { targetPos[1]-targetSize.SkirtSizeX/2-(unitSize.SkirtSizeX/2), targetPos[3], 0 }
                            if testPos[1] > 8 and testPos[1] < ScenarioInfo.size[1] - 8 and testPos[2] > 8 and testPos[2] < ScenarioInfo.size[2] - 8 then
                                table.insert(template[1], testPos)
                            end
                            if testPos2[1] > 8 and testPos2[1] < ScenarioInfo.size[1] - 8 and testPos2[2] > 8 and testPos2[2] < ScenarioInfo.size[2] - 8 then
                                table.insert(template[1], testPos2)
                            end
                        end
                    end
                    if itemQueued then
                        break
                    end
                end
                if itemQueued then
                    break
                end
                -- build near the base the engineer is part of, rather than the engineer location
                local baseLocation = {nil, nil, nil}
                if builder.BuildManagerData and builder.BuildManagerData.EngineerManager then
                    baseLocation = builder.BuildManagerData.EngineerManager.Location
                end
                --ForkThread(RNGrenderReference,template[1],unitSize.SkirtSizeX,unitSize.SkirtSizeZ)
                local location = aiBrain:FindPlaceToBuild(buildingType, whatToBuild, template, true, builder, baseLocation[1], baseLocation[3])
                if location then
                    if location[1] > 8 and location[1] < ScenarioInfo.size[1] - 8 and location[2] > 8 and location[2] < ScenarioInfo.size[2] - 8 then
                        --RNGLOG('Build '..repr(buildingType)..' at adjacency: '..repr(location) )
                        AddToBuildQueueRNG(aiBrain, builder, whatToBuild, location, false)
                        if cons.Scale then
                            itemQueued = true
                            break
                        end
                        return true
                    end
                end
                if itemQueued then
                    break
                end
            end
        end
        if itemQueued then
            return true
        end
        
        -- Build in a regular spot if adjacency not found
        if cons.AdjRequired then
            return false
        else
            return AIExecuteBuildStructureRNG(aiBrain, builder, buildingType, whatToBuild, builder, true,  buildingTemplate, baseTemplate)
        end
    end
    return false
end

GreaterThanEconEfficiencyRNG = function (aiBrain, MassEfficiency, EnergyEfficiency)

    local EnergyEfficiencyOverTime = math.min(aiBrain:GetEconomyIncome('ENERGY') / aiBrain:GetEconomyRequested('ENERGY'), 2)
    local MassEfficiencyOverTime = math.min(aiBrain:GetEconomyIncome('MASS') / aiBrain:GetEconomyRequested('MASS'), 2)
    --RNGLOG('Mass Wanted :'..MassEfficiency..'Actual :'..MassEfficiencyOverTime..'Energy Wanted :'..EnergyEfficiency..'Actual :'..EnergyEfficiencyOverTime)
    if (MassEfficiencyOverTime >= MassEfficiency and EnergyEfficiencyOverTime >= EnergyEfficiency) then
        --RNGLOG('GreaterThanEconEfficiencyOverTime Returned True')
        return true
    end
    --RNGLOG('GreaterThanEconEfficiencyOverTime Returned False')
    return false
end

function CanBuildOnMassMexPlatoon(aiBrain, engPos, distance)
    local playableArea = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetPlayableAreaRNG()
    local MassMarker = {}
    local massPoints = aiBrain.GridDeposits:GetResourcesWithinDistance('Mass', engPos, distance, 'Amphibious')
    distance = distance * distance
    for _, v in massPoints do
        if v.type == 'Mass' then
            if v.position[1] > playableArea[1] and v.position[1] < playableArea[3] and v.position[3] > playableArea[2] and v.position[3] < playableArea[4] then
                local mexBorderWarn = false
                if v.position[1] <= 8 or v.position[1] >= ScenarioInfo.size[1] - 8 or v.position[3] <= 8 or v.position[3] >= ScenarioInfo.size[2] - 8 then
                    mexBorderWarn = true
                end 
                local mexDistance = VDist2Sq( v.position[1],v.position[3], engPos[1], engPos[3] )
                if mexDistance < distance and NavUtils.CanPathTo('Amphibious', engPos, v.position) then
                    if aiBrain:CanBuildStructureAt('ueb1103', v.position) then
                        table.insert(MassMarker, {Position = v.position, Distance = mexDistance , MassSpot = v, BorderWarning = mexBorderWarn})
                    elseif aiBrain:GetNumUnitsAroundPoint(categories.MASSEXTRACTION, v.position, 1 , 'Enemy') > 0 then
                        table.insert(MassMarker, {Position = v.position, Distance = mexDistance , MassSpot = v, BorderWarning = mexBorderWarn})
                    end
                end
            end
        end
    end
    table.sort(MassMarker, function(a,b) return a.Distance < b.Distance end)
    if not table.empty(MassMarker) then
        return true, MassMarker
    else
        return false
    end
end

function ScryTargetPosition(unit, position)
    if unit.Blueprint.CategoriesHash.OPTICS then
        IssueScript( {unit}, {TaskName = "TargetLocation", Location = position} )
    else
        WARN("Invalid unit passed to ScryTargetPosition")
    end
end

function AIBuildBaseTemplateRNG(aiBrain, builder, buildingType ,whatToBuild, closeToBuilder, relative, buildingTemplate, baseTemplate, reference, constructionData)
    if whatToBuild then
        for _,bType in baseTemplate do
            for n,bString in bType[1] do
                AIExecuteBuildStructureRNG(aiBrain, builder, buildingType, whatToBuild, closeToBuilder, relative, buildingTemplate, baseTemplate, reference, constructionData)
                return
            end
        end
    end
end

function AIExecuteBuildStructureRNG(aiBrain, builder, buildingType, whatToBuild, closeToBuilder, relative, buildingTemplate, baseTemplate, reference, constructionData)
    local playableArea = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetPlayableAreaRNG()
    local factionIndex = aiBrain:GetFactionIndex()
    -- Small note here. FindPlaceToBuild caused a hard crash when I accidentally got buildingType and whatToBuild the wrong way around.
    -- find a place to build it (ignore enemy locations if it's a resource)
    -- build near the base the engineer is part of, rather than the engineer location
    local relativeTo
    if closeToBuilder then
        relativeTo = builder:GetPosition()
    elseif builder.BuilderManagerData and builder.BuilderManagerData.EngineerManager then
        relativeTo = builder.BuilderManagerData.EngineerManager:GetLocationCoords()
    else
        local startPosX, startPosZ = aiBrain:GetArmyStartPos()
        relativeTo = {startPosX, 0, startPosZ}
    end
    local location = false
    if buildingType == 'EnergyStorage' then
        location = aiBrain:FindPlaceToBuild('T1LandFactory', whatToBuild, baseTemplate, relative, closeToBuilder, nil, relativeTo[1], relativeTo[3])
    else
        location = aiBrain:FindPlaceToBuild(buildingType, whatToBuild, baseTemplate, relative, closeToBuilder, nil, relativeTo[1], relativeTo[3])
    end
    -- if it's a reference, look around with offsets
    if not location and reference then
        for num,offsetCheck in RandomIter({1,2,3,4,5,6,7,8}) do
            location = aiBrain:FindPlaceToBuild(buildingType, whatToBuild, BaseTmplFile['MovedTemplates'..offsetCheck][factionIndex], relative, closeToBuilder, nil, relativeTo[1], relativeTo[3])
            if location then
                break
            end
        end
    end
    -- if we have no place to build, then maybe we have a modded/new buildingType. Lets try 'T1LandFactory' as dummy and search for a place to build near base
    if not location and not IsResource(buildingType) and builder.BuilderManagerData and builder.BuilderManagerData.EngineerManager then
        --RNGLOG('*AIExecuteBuildStructure: Find no place to Build! - buildingType '..repr(buildingType)..' - ('..builder.factionCategory..') Trying again with T1LandFactory and RandomIter. Searching near base...')
        relativeTo = builder.BuilderManagerData.EngineerManager:GetLocationCoords()
        for num,offsetCheck in RandomIter({1,2,3,4,5,6,7,8}) do
            location = aiBrain:FindPlaceToBuild('T1LandFactory', whatToBuild, BaseTmplFile['MovedTemplates'..offsetCheck][factionIndex], relative, closeToBuilder, nil, relativeTo[1], relativeTo[3])
            if location then
                --RNGLOG('*AIExecuteBuildStructure: Yes! Found a place near base to Build! - buildingType '..repr(buildingType))
                break
            end
        end
    end
    -- if we still have no place to build, then maybe we have really no place near the base to build. Lets search near engineer position
    if not location and not IsResource(buildingType) then
        --RNGLOG('*AIExecuteBuildStructure: Find still no place to Build! - buildingType '..repr(buildingType)..' - ('..builder.factionCategory..') Trying again with T1LandFactory and RandomIter. Searching near Engineer...')
        relativeTo = builder:GetPosition()
        for num,offsetCheck in RandomIter({1,2,3,4,5,6,7,8}) do
            location = aiBrain:FindPlaceToBuild('T1LandFactory', whatToBuild, BaseTmplFile['MovedTemplates'..offsetCheck][factionIndex], relative, closeToBuilder, nil, relativeTo[1], relativeTo[3])
            if location then
                --RNGLOG('*AIExecuteBuildStructure: Yes! Found a place near engineer to Build! - buildingType '..repr(buildingType))
                break
            end
        end
    end
    -- if we have a location, build!
    if location then
        local borderWarning = false
        local relativeLoc = {location[1], 0, location[2]}
        if relative then
            relativeLoc = {relativeLoc[1] + relativeTo[1], relativeLoc[2] + relativeTo[2], relativeLoc[3] + relativeTo[3]}
        end
        if relativeLoc[1] - playableArea[1] <= 8 or relativeLoc[1] >= playableArea[3] - 8 or relativeLoc[3] - playableArea[2] <= 8 or relativeLoc[3] >= playableArea[4] - 8 then
            --RNGLOG('Playable Area 1, 3 '..repr(playableArea))
            --RNGLOG('Scenario Info 1, 3 '..repr(ScenarioInfo.size))
            --RNGLOG('BorderWarning is true, location is '..repr(relativeLoc))
            borderWarning = true
        end
        -- put in build queue.. but will be removed afterwards... just so that it can iteratively find new spots to build
        AddToBuildQueueRNG(aiBrain, builder, whatToBuild, {relativeLoc[1], relativeLoc[3], 0}, false, borderWarning)
        return true
    end
    -- At this point we're out of options, so move on to the next thing
    return false
end

function AddToBuildQueueRNG(aiBrain, builder, whatToBuild, buildLocation, relative, borderWarning)
    --if not aiBrain.RNG then
    --    return RNGAddToBuildQueue(aiBrain, builder, whatToBuild, buildLocation, relative)
    --end
    if not builder.EngineerBuildQueue then
        builder.EngineerBuildQueue = {}
    end
    -- put in build queue.. but will be removed afterwards... just so that it can iteratively find new spots to build
    --RUtils.EngineerTryReclaimCaptureArea(aiBrain, builder, {buildLocation[1], buildLocation[3], buildLocation[2]}) 
    if borderWarning then
        --LOG('BorderWarning build')
        IssueBuildMobile({builder}, { buildLocation[1], buildLocation[3], buildLocation[2] }, whatToBuild, {})
    else
        aiBrain:BuildStructure(builder, whatToBuild, { buildLocation[1], buildLocation[2], 0 }, false)
    end
    local newEntry = { whatToBuild, buildLocation, relative, borderWarning }
    table.insert(builder.EngineerBuildQueue, newEntry)
    if builder.PlatoonHandle and (builder.PlatoonHandle.PlatoonData.Construction or builder.PlatoonHandle.BuilderData.Construction) then
        --LOG('Engineer is building high value item')
        local ALLBPS = __blueprints
        local unitBp = ALLBPS[whatToBuild]
        if not builder.BuilderManagerData.EngineerManager.QueuedStructures[unitBp.TechCategory][builder.EntityId] then
            builder.BuilderManagerData.EngineerManager.QueuedStructures[unitBp.TechCategory][builder.EntityId] = {Engineer = builder, TimeStamp = GetGameTimeSeconds(), CategoriesHash = table.copy(unitBp.CategoriesHash)}
        end
    end
end

function AIBuildBaseTemplateOrderedRNG(aiBrain, builder, buildingType, whatToBuild, closeToBuilder, relative, buildingTemplate, baseTemplate, reference)
    if whatToBuild then
        if IsResource(buildingType) then
            return AIExecuteBuildStructureRNG(aiBrain, builder, buildingType, whatToBuild, closeToBuilder, relative, buildingTemplate, baseTemplate, reference)
        else
            for l,bType in baseTemplate do
                for m,bString in bType[1] do
                    if bString == buildingType then
                        for n,position in bType do
                            if n > 1 and aiBrain:CanBuildStructureAt(whatToBuild, {position[1], GetSurfaceHeight(position[1], position[2]), position[2]}) then
                                if buildingType == 'MassStorage' then
                                    AddToBuildQueueRNG(aiBrain, builder, whatToBuild, position, false, true)
                                else
                                    AddToBuildQueueRNG(aiBrain, builder, whatToBuild, position, false)
                                end
                                table.remove(bType,n)
                                return
                            end
                        end 
                        break
                    end 
                end 
            end 
        end 
    end 
    return
end

function IsResource(buildingType)
    return buildingType == 'Resource' or buildingType == 'T1HydroCarbon' or
            buildingType == 'T1Resource' or buildingType == 'T2Resource' or buildingType == 'T3Resource'
end

function MaintainSafeDistance(platoon,unit,target, artyUnit)
    local function KiteDist(pos1,pos2,distance)
        local vec={}
        local dist=VDist3(pos1,pos2)
        if dist <= 0.001 then
            return {pos1[1] + distance, pos1[2], pos1[3]}
        end
        for i,k in pos2 do
            if type(k)~='number' then continue end
            vec[i]=k+distance/dist*(pos1[i]-k)
        end
        return vec
    end

    if target.Dead then return end
    if unit.Dead then return end
    local pos=unit:GetPosition()
    local tpos=target:GetPosition()
    local dest
    local targetRange = RUtils.GetTargetRange(target) or 10
    if artyUnit then
        local unitRange = RUtils.GetTargetRange(unit) or 10
        if unitRange > targetRange then
            targetRange = unitRange
        end
    end
    if targetRange and not artyUnit then
        dest=KiteDist(pos,tpos,targetRange + 10)
    else
        dest=KiteDist(pos,tpos,targetRange + 3)
    end
    if VDist3Sq(pos,dest)>6 then
        IssueClearCommands({unit})
        IssueMove({unit},dest)
        coroutine.yield(2)
        return
    else
        coroutine.yield(2)
        return
    end
end

function GetSupportPosition(aiBrain, platoon)
    local function DrawCirclePoints(points, radius, center)
        local circlePoints = {}
        local slice = 2 * math.pi / points
        for i=1, points do
            local angle = slice * i
            local newX = center[1] + radius * math.cos(angle)
            local newY = center[3] + radius * math.sin(angle)
            table.insert(circlePoints, { newX, 0 , newY})
        end
        return circlePoints
    end
    local movetoPoint = false
    if aiBrain:GetCurrentEnemy() then
        local EnemyIndex = aiBrain:GetCurrentEnemy():GetArmyIndex()
        local reference = aiBrain.EnemyIntel.EnemyStartLocations[EnemyIndex].Position
        local platoonPos = GetPlatoonPosition(platoon)
        if platoon.SupportRotate then
            movetoPoint = RUtils.LerpyRotate(reference,aiBrain.CDRUnit.Position,{-90,15})
        else
            movetoPoint = RUtils.LerpyRotate(reference,aiBrain.CDRUnit.Position,{90,15})
        end
        if (not platoon.SupportRotate) and (not NavUtils.CanPathTo(platoon.MovementLayer, platoonPos, movetoPoint)) then
            movetoPoint = RUtils.LerpyRotate(reference,aiBrain.CDRUnit.Position,{-90,15})
            platoon.SupportRotate = true
        end
    else
        local pointTable = false
        if aiBrain.CDRUnit.Target and not aiBrain.CDRUnit.Target.Dead and aiBrain.CDRUnit.TargetPosition then
            pointTable = DrawCirclePoints(8, 15, aiBrain.CDRUnit.Position)
        end
        
        if pointTable then
            local platoonPos = GetPlatoonPosition(platoon)
            if not platoonPos then
                return
            end
            for k, v in pointTable do
                if VDist3Sq(aiBrain.CDRUnit.TargetPosition,v) < VDist3Sq(platoonPos,v) then
                    movetoPoint = v
                    platoon.MoveToPosition = v
                    break
                end
            end
        end
    end
    if movetoPoint then
        --LOG(string.format('[GetSupportPositionKnife] ACU Pos: %s | MoveToPos: %s | DistFromACU: %.2f', repr(aiBrain.CDRUnit.Position), repr(movetoPoint), math.sqrt(VDist2Sq(aiBrain.CDRUnit.Position[1], aiBrain.CDRUnit.Position[3], movetoPoint[1], movetoPoint[3]))))
        return movetoPoint
    end
    return false
end

function GetThreatAroundTarget(self, aiBrain, targetPosition)
    local enemyUnitThreat = 0
    local enemyACUPresent
    local enemyUnits = GetUnitsAroundPoint(aiBrain, (categories.STRUCTURE * categories.DEFENSE) + (categories.MOBILE * (categories.LAND + categories.AIR) - categories.SCOUT ), targetPosition, 35, 'Enemy')
    for k,v in enemyUnits do
        if v and not v.Dead then
            if EntityCategoryContains(categories.STRUCTURE * categories.DEFENSE, v) then
                enemyUnitThreat = enemyUnitThreat + v.Blueprint.Defense.SurfaceThreatLevel + 10
            end
            if EntityCategoryContains(categories.COMMAND, v) then
                enemyACUPresent = true
                enemyUnitThreat = enemyUnitThreat + v:EnhancementThreatReturn()
            else
                enemyUnitThreat = enemyUnitThreat + v.Blueprint.Defense.SurfaceThreatLevel
            end
        end
    end
    return enemyUnitThreat, enemyACUPresent
end

GenerateScoutVec = function(scout, targetArea)
    local vec = {0, 0, 0}
    local scoutPosition = scout:GetPosition()
    vec[1] = targetArea[1] - scoutPosition[1]
    vec[3] = targetArea[3] - scoutPosition[3]

    --Normalize
    local length = VDist2(targetArea[1], targetArea[3], scoutPosition[1], scoutPosition[3])
    local norm
    if length > 0.001 then
        norm = {vec[1] / length, 0, vec[3] / length}
    else
        norm = {1, 0, 0}
    end

    --Get negative reciprocal vector, make length of vision radius
    local dir = math.pow(-1, Random(1,2))

    local visRad = scout:GetBlueprint().Intel.VisionRadius
    local orthogonal = {norm[3]*visRad*dir, 0, -norm[1]*visRad*dir}

    --Offset the target location with an orthogonal vector and a flyby vector.
    local dest = {targetArea[1] + orthogonal[1] + norm[1]*75, 0, targetArea[3] + orthogonal[3] + norm[3]*75}

    --Clamp to map edges
    if dest[1] < 5 then dest[1] = 5
    elseif dest[1] > ScenarioInfo.size[1]-5 then dest[1] = ScenarioInfo.size[1]-5 end
    if dest[3] < 5 then dest[3] = 5
    elseif dest[3] > ScenarioInfo.size[2]-5 then dest[3] = ScenarioInfo.size[2]-5 end
    
    return dest
end

---@param x number
---@param z number
---@return table
function RandomLocation(x, z)
    local finalX = x + Random(-30, 30)
    while finalX <= 0 or finalX >= ScenarioInfo.size[1] do
        finalX = x + Random(-30, 30)
    end

    local finalZ = z + Random(-30, 30)
    while finalZ <= 0 or finalZ >= ScenarioInfo.size[2] do
        finalZ = z + Random(-30, 30)
    end

    local movePos = {finalX, 0, finalZ}
    local height = GetTerrainHeight(movePos[1], movePos[3])
    if GetSurfaceHeight(movePos[1], movePos[3]) > height then
        height = GetSurfaceHeight(movePos[1], movePos[3])
    end
    movePos[2] = height

    return movePos
end

function GetClosestEnemyACU(aiBrain, position)
    if not table.empty(aiBrain.EnemyIntel.ACU) and position[1] then
        local closestACU 
        local closestDistance
        for k,v in aiBrain.EnemyIntel.ACU do
            if not v.Unit.Dead and v.Position[1] then
                local rx = v.Position[1] -  position[1]
                local rz = v.Position[3] -  position[3]
                local acuDistance = rx * rx + rz * rz
                if not closestDistance or acuDistance < closestDistance then
                    closestDistance = acuDistance
                    closestACU = v.Unit
                end
            end
        end
        return closestACU
    end
end

function CheckDefenseClusters(aiBrain, position, platoonMaxWeaponRange, movementLayer, platoonThreat)
    if aiBrain.EnemyIntel.EnemyFireBaseDetected then
        --LOG('Firebase Detected ACU check range')
        for _, v in aiBrain.EnemyIntel.DirectorData.DefenseCluster do
            if v.MaxLandRange and v.MaxLandRange > 0 and v.aggx and v.aggz then
                local threat = 0
                if movementLayer == 'Air' and v.AntiAirThreat then
                    threat = v.AntiAirThreat
                else
                    threat = v.AntiSurfaceThreat
                end
                local ax = position[1] - v.aggx
                local az = position[3] - v.aggz
                if (ax * ax + az * az) - 400 < v.MaxLandRange * v.MaxLandRange and v.MaxLandRange > platoonMaxWeaponRange and threat > platoonThreat then
                    --LOG('ACU is within firebase range')
                    return true
                end
            end
        end
        return false
    end
end

function GetBestPlatoonShieldPos(platoonUnits, shieldUnit, shieldPos, target, predefinedTargetPos)
    local bestPosition = nil
    local maxCoveredUnits = 0
    local shieldSize = shieldUnit and shieldUnit.Blueprint and shieldUnit.Blueprint.Defense and shieldUnit.Blueprint.Defense.Shield and shieldUnit.Blueprint.Defense.Shield.ShieldSize or 0
    local shieldRadius = math.max(0, (shieldSize - 1) / 2)
    local shieldRadiusSq = shieldRadius * shieldRadius

    local shieldOffline = shieldUnit.MyShield and (shieldUnit.MyShield.DepletedByEnergy or shieldUnit.MyShield.DepletedByDamage)

    if shieldOffline then
        -- Logic for when the shield is offline
        local furthestDistanceSq = 0
        local targetPos = predefinedTargetPos or (target and not target.Dead and target:GetPosition())
        if not targetPos then
            return nil
        end
        local targetWeaponRange = target and target['rngdata'] and target['rngdata'].MaxWeaponRange or 0

        -- Iterate over platoon units to find the furthest ally unit from the enemy position
        for _, unit in ipairs(platoonUnits) do
            if not unit.Dead and unit ~= shieldUnit then
                local unitPos = unit:GetPosition()
                local rx = unitPos[1] - targetPos[1]
                local rz = unitPos[3] - targetPos[3]
                local distanceSq = rx * rx + rz * rz
                if distanceSq > furthestDistanceSq then
                    furthestDistanceSq = distanceSq
                    bestPosition = unitPos
                end
            end
        end

        -- If no valid furthest ally, fallback to moving directly away from the enemy position
        if not bestPosition then
            local rx = shieldPos[1] - targetPos[1]
            local rz = shieldPos[3] - targetPos[3]
            local norm = math.sqrt(rx * rx + rz * rz)
            if norm > 0 then
                local fallbackPos = Vector(
                    shieldPos[1] + (rx / norm) * (targetWeaponRange + 5),
                    shieldPos[2],
                    shieldPos[3] + (rz / norm) * (targetWeaponRange + 5)
                )
                bestPosition = fallbackPos
            end
        end
        --LOG('Shield is offline so returning furtherest unit')
        return bestPosition
    end

    local potentialOffsets = {
        {dx = -shieldRadius, dz = -shieldRadius},
        {dx = -shieldRadius, dz = shieldRadius},
        {dx = shieldRadius, dz = -shieldRadius},
        {dx = shieldRadius, dz = shieldRadius},
        {dx = 0, dz = 0}, -- Center position for flexibility
    }

    for _, offset in ipairs(potentialOffsets) do
        local potentialPos = Vector(
            shieldPos[1] + offset.dx,
            shieldPos[2],
            shieldPos[3] + offset.dz
        )

        -- Evaluate coverage for this position
        local coveredUnits = 0
        local otherUnitTypes = false
        for _, unit in ipairs(platoonUnits) do
            local unitCats = unit.Blueprint.CategoriesHash
            if not unit.Dead and not unitCats.SHIELD and not unitCats.SCOUT then
                otherUnitTypes = true
                local unitPos = unit:GetPosition()
                local rx = unitPos[1] - potentialPos[1]
                local rz = unitPos[3] - potentialPos[3]
                local distanceSq = rx * rx + rz * rz
                if distanceSq <= shieldRadiusSq then
                    coveredUnits = coveredUnits + 1
                end
            end
        end
        if not otherUnitTypes then
            --LOG('The loop for the shield found no other unit types so it will return nil')
        end

        -- Update the best position if coverage is higher
        if coveredUnits > maxCoveredUnits then
            maxCoveredUnits = coveredUnits
            bestPosition = potentialPos
        end
    end

    
    if not bestPosition then
        --LOG('Shield position being returned is nil')
        return nil
    else
        --LOG('Shield position being returned is '..tostring(bestPosition[1])..':'..tostring(bestPosition[2]))
        return bestPosition
    end
end

function IssueNavigationMove(unit, position, forceNonNavigator, debug)
    if unit.Dead then
        return
    end
    local navigator = not forceNonNavigator and unit.GetNavigator and unit:GetNavigator()
    if navigator then
        navigator:SetGoal(position)
    else
        IssueClearCommands({unit})
        IssueMove({unit},position)
    end
end

function SearchTargetFromZone(aiBrain, position, threatType, antiThreatType)
    local zoneThreatKey = threatType and ("enemy" .. string.lower(threatType) .. "threat") or nil
    local zoneAntiThreatKey = antiThreatType and ("enemy" .. string.lower(antiThreatType) .. "threat") or nil

    if not zoneThreatKey or not zoneAntiThreatKey then
        error("Invalid threatType or antiThreatType provided.")
        return nil
    end

    -- Determine the zone of the given position
    local zoneId = MAP:GetZoneID(position, aiBrain.Zones.Land.index)
    local currentZone = aiBrain.Zones.Land.zones[zoneId]

    if not currentZone then
        return nil -- No zone found for this position
    end

    -- Initialize the best zone metrics
    local bestZone = nil
    local bestThreatScore = nil
    local bestAntiThreatScore = nil
    local bestDistance = nil

    -- Function to evaluate a zone
    local function evaluateZone(zone, basePosition)
        local threatScore = zone[zoneThreatKey] or 0
        local antiThreatScore = zone[zoneAntiThreatKey] or 0
        local dx = basePosition[1] - zone.pos[1]
        local dz = basePosition[3] - zone.pos[3]
        local distance = dx * dx + dz * dz -- Squared distance for efficiency
    
        -- Check if this zone is better based on the criteria
        if not bestThreatScore or
            threatScore > bestThreatScore or
            (threatScore == bestThreatScore and (not bestAntiThreatScore or antiThreatScore < bestAntiThreatScore)) or
            (threatScore == bestThreatScore and antiThreatScore == bestAntiThreatScore and (not bestDistance or distance < bestDistance)) then
            
            bestZone = zone
            bestThreatScore = threatScore
            bestAntiThreatScore = antiThreatScore
            bestDistance = distance
        end
    end

    -- Evaluate the current zone
    evaluateZone(currentZone, position)

    -- Evaluate neighboring zones through edges
    for _, edge in ipairs(currentZone.edges or {}) do
        local neighborZone = edge.zone
        if neighborZone then
            evaluateZone(neighborZone, position)
        end
    end

    return bestZone -- Return the best zone found, or nil if none meet the criteria
end

function SearchHighestThreatFromZone(aiBrain, position, threatType)
    local zoneThreatKey = threatType and ("enemy" .. string.lower(threatType) .. "threat") or nil

    if not zoneThreatKey then
        error("Invalid threatType or antiThreatType provided.")
        return nil
    end

    -- Determine the zone of the given position
    local zoneId = MAP:GetZoneID(position, aiBrain.Zones.Land.index)
    local currentZone = aiBrain.Zones.Land.zones[zoneId]

    if not currentZone then
        return nil -- No zone found for this position
    end

    -- Initialize the best zone metrics
    local bestZone = nil
    local bestThreatScore = nil
    local bestDistance = nil

    -- Function to evaluate a zone
    local function evaluateZone(zone, basePosition)
        local threatScore = zone[zoneThreatKey] or 0
        local dx = basePosition[1] - zone.pos[1]
        local dz = basePosition[3] - zone.pos[3]
        local distance = dx * dx + dz * dz -- Squared distance for efficiency
    
        -- Check if this zone is better based on the criteria
        if not bestThreatScore or
            threatScore > bestThreatScore or
            (threatScore == bestThreatScore and (not bestDistance or distance < bestDistance)) then
            
            bestZone = zone
            bestThreatScore = threatScore
            bestDistance = distance
        end
    end

    -- Evaluate the current zone
    evaluateZone(currentZone, position)

    -- Evaluate neighboring zones through edges
    for _, edge in ipairs(currentZone.edges or {}) do
        local neighborZone = edge.zone
        if neighborZone and currentZone.label == neighborZone.label then
            evaluateZone(neighborZone, position)
        end
    end

    return bestZone -- Return the best zone found, or nil if none meet the criteria
end

function DrawPosition(pos, colour, radius)
    local posCol
    if colour == 'blue' then
        posCol = '0000FF'
    elseif colour == 'red' then
        posCol = 'FF0000'
    end
    local counter = 0
    while counter < 180 do
        DrawCircle(pos, radius, posCol)
        counter = counter + 1
        WaitTicks(2)
    end
end

function ShouldBomberRetreat(platoon)
    return true
end

function GetAirRetreatLocation(aiBrain, unit)
    local MAP = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetMap()
    local unitPos = unit:GetPosition()
    local zoneId = MAP:GetZoneID(unitPos, aiBrain.Zones.Land.index)  -- Use Land zones
    local landZones = aiBrain.Zones.Land.zones  -- Access land zones

    if not zoneId or not landZones[zoneId] then
        return false
    end

    local checkedZones = { [zoneId] = true }
    local adjacentZones = {}
    local bestRetreatZone = nil
    local lowestEnemyThreat
    local highestFriendlyAA = 0

    -- Function to evaluate a zone for retreat
    local function evaluateZone(zone)
        local enemyThreat = zone.enemyantiairthreat or 0
        local friendlyAA = zone.friendlylandantiairthreat or 0

        -- Prefer zones with lower enemy AA threat, but favor those with friendly AA support
        if not lowestEnemyThreat or enemyThreat < lowestEnemyThreat or (enemyThreat == lowestEnemyThreat and friendlyAA > highestFriendlyAA) then
            lowestEnemyThreat = enemyThreat
            highestFriendlyAA = friendlyAA
            bestRetreatZone = zone
        end
    end

    -- Get the current zone
    local currentZone = landZones[zoneId]

    -- First-layer search (directly connected zones)
    for _, edge in ipairs(currentZone.edges or {}) do
        local adjacentZone = edge and edge.zone
        local adjacentZoneId = adjacentZone and adjacentZone.id
        if adjacentZoneId and not checkedZones[adjacentZoneId] then
            checkedZones[adjacentZoneId] = true
            RNGINSERT(adjacentZones, adjacentZone)
            evaluateZone(adjacentZone)
        end
    end

    -- Second-layer search (zones connected to adjacent zones)
    for _, adjZone in ipairs(adjacentZones) do
        for _, edge in ipairs(adjZone.edges or {}) do
            local secondLayerZone = edge and edge.zone
            local secondLayerZoneId = secondLayerZone and secondLayerZone.id
            if secondLayerZoneId and not checkedZones[secondLayerZoneId] then
                checkedZones[secondLayerZoneId] = true
                evaluateZone(secondLayerZone)
            end
        end
    end
    --LOG('Friendly zone selected')
    --LOG('Friendly AA was '..tostring(highestFriendlyAA))
    --LOG('Enemy AA was '..tostring(lowestEnemyThreat))

    -- If a suitable retreat zone is found, return its position; otherwise, fallback
    if bestRetreatZone then
        return bestRetreatZone.pos
    end

    return false
end

function RetreatPositionUnderArtilleryThreat(retreatPosition, threatData)
    local artilleryData = threatData.ArtilleryThreat.Units
    for _, artillery in artilleryData do
        if artillery.Object and not artillery.Object.Dead then
            local artilleryPos = artillery.Object:GetPosition()
            local artilleryRange = GetUnitMaxWeaponRange(artillery.Object)
            local dx = retreatPosition[1] - artilleryPos[1]
            local dz = retreatPosition[3] - artilleryPos[3]
            local distSq = dx * dx + dz * dz
            if distSq < (artilleryRange * artilleryRange) then
                return true -- This retreat spot is in range of artillery
            end
        end
    end
    return false
end

function CheckEngineerReclaimOrEvadeLoop(eng, aiBrain, maxTicks)
    if eng.Dead then return end
    maxTicks = maxTicks or 100
    if not eng['rngdata'] then
        eng['rngdata'] = {}
    end

    local tick = 0
    while tick < maxTicks and not eng.Dead do
        local pos = eng:GetPosition()
        local engBP = eng.Blueprint
        local engSpeed = engBP.Physics.MaxSpeed or 1.8
        local enemyUnits = aiBrain:GetUnitsAroundPoint(categories.LAND * categories.MOBILE, pos, 45, 'Enemy')

        local closestThreat, reclaimTarget
        local minThreatDistSq = 999999999
        local minReclaimDistSq = 999999999

        for _, eunit in enemyUnits do
            if eunit and not eunit.Dead and eunit:GetFractionComplete() == 1 then
                local epos = eunit:GetPosition()
                local distSq = VDist3Sq(pos, epos)

                if EntityCategoryContains(categories.SCOUT + categories.ENGINEER * (categories.TECH1 + categories.TECH2) - categories.COMMAND, eunit) then
                    -- Reclaimable non-dangerous target
                    if distSq < 144 and distSq < minReclaimDistSq then
                        reclaimTarget = eunit
                        minReclaimDistSq = distSq
                    end

                elseif EntityCategoryContains(categories.LAND * categories.MOBILE - categories.SCOUT, eunit) then
                    local ebp = eunit.Blueprint
                    local threatLevel = ebp.Defense.SurfaceThreatLevel or 1
                    local enemySpeed = ebp.Physics.MaxSpeed or 2.5
                    local timeToReach = math.sqrt(distSq) / enemySpeed
                    local timeToFlee = 6 / engSpeed

                    if distSq < minThreatDistSq and threatLevel > 0 then
                        closestThreat = {
                            unit = eunit,
                            distSq = distSq,
                            threatLevel = threatLevel,
                            timeToReach = timeToReach,
                            timeToFlee = timeToFlee,
                            pos = epos,
                        }
                        minThreatDistSq = distSq
                    end
                end
            end
        end

        -- Decision logic loop
        if reclaimTarget and (not closestThreat or closestThreat.timeToReach > closestThreat.timeToFlee) then
            -- Attempt to reclaim (safe to do so)
            if VDist3Sq(eng:GetPosition(), reclaimTarget:GetPosition()) > 100 then
                IssueClearCommands({eng})
                IssueReclaim({eng}, reclaimTarget)
                eng.rngdata.lastReclaimTarget = reclaimTarget
                eng.rngdata.lastOrderTick = GetGameTick()
            end

        elseif closestThreat then
            if closestThreat.timeToReach <= closestThreat.timeToFlee then
                -- Reclaim dangerous enemy since we can't escape
                if VDist3Sq(eng:GetPosition(), closestThreat.unit:GetPosition()) <= 100 then
                    IssueClearCommands({eng})
                    IssueReclaim({eng}, closestThreat.unit)
                    eng.rngdata.lastReclaimTarget = closestThreat.unit
                    eng.rngdata.lastOrderTick = GetGameTick()
                end
            else
                -- Escape possible
                local lastMovePos = eng.rngdata.lastMovePosition
                local alreadyFleeing = eng:IsUnitState('Moving') and lastMovePos and VDist2Sq(pos[1], pos[3], lastMovePos[1], lastMovePos[3]) > 4
                if not alreadyFleeing then
                    local fleePos = RUtils.AvoidLocation(closestThreat.pos, pos, 50)
                    IssueClearCommands({eng})
                    IssueMove({eng}, fleePos)
                    eng.rngdata.lastMovePosition = fleePos
                    eng.rngdata.lastOrderTick = GetGameTick()
                end
            end
        else
            -- No immediate threats or targets
            break
        end

        tick = tick + 1
        coroutine.yield(5)
    end
end

GetCallBackCheck = function(unit)
    local function AntiNavalRetreat(unit, instigator)
            --LOG('AntiNavy Threat is '..repr(unit.PlatoonHandle.CurrentPlatoonThreatAntiNavy))
            if instigator and instigator.IsUnit and (not IsDestroyed(instigator)) and instigator.Blueprint.CategoriesHash.ANTINAVY 
            and unit.PlatoonHandle and unit.PlatoonHandle.CurrentPlatoonThreatAntiNavy == 0 and (not unit.PlatoonHandle.RetreatOrdered) then
                --LOG('Naval Callback AntiNavy We want to retreat '..unit.UnitId)
                unit.PlatoonHandle.RetreatOrdered = true
            end
        end
    local function AntiNavalRetreatState(unit, instigator)
        --RNGLOG('AntiNavy Threat is '..repr(unit.PlatoonHandle.CurrentPlatoonThreatAntiNavy))
        if instigator and instigator.IsUnit and (not IsDestroyed(instigator)) and instigator.Blueprint.CategoriesHash.ANTINAVY 
        and unit.PlatoonHandle and unit.PlatoonHandle.CurrentPlatoonThreatAntiNavy == 0 and unit.PlatoonHandle.StateName ~= 'Retreating' then
            unit.PlatoonHandle:LogDebug(string.format('Naval retreat callback fired'))
            unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.Retreating)
        end
    end
    local function AntiAirRetreat(unit, instigator)
        --RNGLOG('AntiNavy Threat is '..repr(unit.PlatoonHandle.CurrentPlatoonThreatAntiAir))
        if instigator and instigator.IsUnit and (not IsDestroyed(instigator)) and instigator.Blueprint.CategoriesHash.ANTINAVY and instigator.Blueprint.CategoriesHash.AIR
        and unit.PlatoonHandle and unit.PlatoonHandle.CurrentPlatoonThreatAntiAir == 0 and (not unit.PlatoonHandle.RetreatOrdered) then
            --RNGLOG('Naval Callback AntiAir We want to retreat '..unit.UnitId)
            unit.PlatoonHandle.RetreatOrdered = true
        end
    end
    local function AntiAirRetreatState(unit, instigator)
        --RNGLOG('AntiNavy Threat is '..repr(unit.PlatoonHandle.CurrentPlatoonThreatAntiAir))
        if instigator and instigator.IsUnit and (not IsDestroyed(instigator)) and (instigator.Blueprint.CategoriesHash.ANTINAVY or instigator.Blueprint.CategoriesHash.BOMBER or instigator.Blueprint.CategoriesHash.GROUNDATTACK) and instigator.Blueprint.CategoriesHash.AIR and not instigator.Blueprint.CategoriesHash.TRANSPORTFOCUS
        and unit.PlatoonHandle and unit.PlatoonHandle.CurrentPlatoonThreatAntiAir == 0 and unit.PlatoonHandle.StateName ~= 'Retreating' then
            unit.PlatoonHandle:LogDebug(string.format('Naval retreat callback fired'))
            unit.PlatoonHandle:ChangeStateExt(unit.PlatoonHandle.Retreating)
        end
    end
    local function ACUDamageDetail(unit, instigator)
        --RNGLOG('ACU Damaged by unit '..repr(instigator.UnitId))
        if instigator and instigator.IsUnit and (not IsDestroyed(instigator)) then
            if not unit['rngdata'] then
                unit['rngdata'] = {}
            end
            if instigator.Blueprint.Defense.SurfaceThreatLevel 
            and instigator.Blueprint.Defense.SurfaceThreatLevel > 0 and instigator.Blueprint.CategoriesHash.AIR
            and (not unit['rngdata'].EnemyAirPresent) then
            --RNGLOG('ACU EnemyAir is now present '..instigator.UnitId)
                unit['rngdata'].EnemyAirPresent = true
            elseif instigator.Blueprint.Defense.SubThreatLevel 
            and instigator.Blueprint.Defense.SubThreatLevel > 0 and instigator.Blueprint.CategoriesHash.ANTINAVY
            and (not unit['rngdata'].EnemyNavalPresent) then
                if not unit['rngdata'] then
                    unit['rngdata'] = {}
                end
                unit['rngdata'].EnemyNavalPresent = true
            end
        end
    end
    local function AntiAirTransport(unit, instigator)
        --RNGLOG('AntiNavy Threat is '..repr(unit.PlatoonHandle.CurrentPlatoonThreatAntiAir))
        if instigator and instigator.IsUnit and (not IsDestroyed(instigator)) and instigator.Blueprint.CategoriesHash.ANTIAIR
        and unit.PlatoonHandle and (not unit.PlatoonHandle.DistressCall) then
            --RNGLOG('Naval Callback AntiAir We want to retreat '..unit.UnitId)
            unit.PlatoonHandle.DistressCall = true
        end
    end
    if unit.Blueprint.CategoriesHash.TECH1 and unit.Blueprint.CategoriesHash.FRIGATE then
        --RNGLOG('Naval Callback Setting up callback '..unit.UnitId)
        if unit.AIPlatoonReference then
            unit:AddOnDamagedCallback( AntiNavalRetreatState, nil, 100)
        else
            unit:AddOnDamagedCallback( AntiNavalRetreat, nil, 100)
        end
        if not unit.Blueprint.CategoriesHash.ANTIAIR then
            if unit.AIPlatoonReference then
                unit:AddOnDamagedCallback( AntiAirRetreatState, nil, 100)
            else
                unit:AddOnDamagedCallback( AntiAirRetreat, nil, 100)
            end
        end
    end
    if unit.Blueprint.CategoriesHash.TECH2 and unit.Blueprint.CategoriesHash.CRUISER then
        --RNGLOG('Naval Callback Setting up callback '..unit.UnitId)
        if unit.AIPlatoonReference then
            unit:AddOnDamagedCallback( AntiNavalRetreatState, nil, 100)
        else
            unit:AddOnDamagedCallback( AntiNavalRetreat, nil, 100)
        end
    end
    if unit.Blueprint.CategoriesHash.TECH2 and unit.Blueprint.CategoriesHash.DESTROYER then
        --RNGLOG('Naval Callback Setting up callback '..unit.UnitId)
        if unit.AIPlatoonReference then
            unit:AddOnDamagedCallback( AntiAirRetreatState, nil, 100)
        else
            unit:AddOnDamagedCallback( AntiAirRetreat, nil, 100)
        end
    end
    if unit.Blueprint.CategoriesHash.TECH3 and unit.Blueprint.CategoriesHash.BATTLESHIP then
        --RNGLOG('Naval Callback Setting up callback '..unit.UnitId)
        if unit.AIPlatoonReference then
            unit:AddOnDamagedCallback( AntiAirRetreatState, nil, 100)
            unit:AddOnDamagedCallback( AntiNavalRetreatState, nil, 100)
        else
            unit:AddOnDamagedCallback( AntiAirRetreat, nil, 100)
            unit:AddOnDamagedCallback( AntiNavalRetreat, nil, 100)
        end
    end
    if unit.Blueprint.CategoriesHash.COMMAND then
        unit:AddOnDamagedCallback( ACUDamageDetail, nil, 100)
    end
end

local MinForwardBaseMassValue = 40
local MaxForwardBaseThreat = 5
local ForwardBaseDistanceThresholdSq = 64000 -- e.g., 250 units squared

function EvaluateForwardBaseOpportunity(aiBrain, engPos, zone)
    if zone.BuilderManager or zone.status == 'Occupied' then 
        return false 
    end

    local mainPos = aiBrain.BuilderManagers['MAIN'].Position
    local distSq = VDist2Sq(engPos[1], engPos[3], mainPos[1], mainPos[3])
    if distSq < ForwardBaseDistanceThresholdSq then
        return false
    end

    -- 3. Evaluate Value vs Danger
    if zone.resourcevalue >= MinForwardBaseMassValue and zone.enemylandthreat <= MaxForwardBaseThreat then
        return true
    end

    return false
end

local boneCache = {}

function GetDFWeaponPos(unit)

    local bpId = unit.UnitId
    local firingBone = boneCache[bpId]
    if firingBone == nil then
        local unitBp = unit.Blueprint
        local unitCats = unitBp.CategoriesHash
        
        -- Default to 'NoBone' so we don't recalculate failed lookups
        boneCache[bpId] = 'NoBone' 
        
        local bIsFatboy = unitCats.uel0401
        local bIsACU = unitCats.COMMAND
        local isMissileShip = unit['rngdata'] and unit['rngdata'].Role == 'MissileShip'

        if unitBp.Weapon then
            for _, wep in unitBp.Weapon do
                local isDf = wep.RangeCategory == 'UWRC_DirectFire'
                local isFatboyDf = bIsFatboy and wep.RangeCategory == 'UWRC_IndirectFire'
                local isIdfCruiser = isMissileShip and wep.RangeCategory == 'UWRC_IndirectFire'
                
                if isDf or isFatboyDf or isIdfCruiser then
                    -- ACU logic: must be OverCharge weapon
                    if bIsACU and not wep.OverChargeWeapon then
                        continue
                    end

                    local firstRack = wep.RackBones and wep.RackBones[1]
                    if firstRack and firstRack.MuzzleBones then
                        firingBone = firstRack.MuzzleBones[1]
                        boneCache[bpId] = firingBone
                        break
                    end
                end
            end
        end
    end

    local weaponPos
    if firingBone and firingBone ~= 'NoBone' then
        weaponPos = unit:GetPosition(firingBone)
    else
        weaponPos = unit:GetPosition()
    end

    return weaponPos
end

function FindAttackPosition(aiBrain, unit, startPosition, targetPosition, movementLayer, candidateLayer, weaponRange, weaponArc)
    if not unit or unit.Dead or not startPosition or not targetPosition or not weaponRange then
        return nil
    end

    local attackRange = math.max(weaponRange - 5, 10)
    local attackRangeSq = attackRange * attackRange
    local weaponPos = GetDFWeaponPos(unit)
    local weaponOffsetX = weaponPos[1] - startPosition[1]
    local weaponOffsetY = weaponPos[2] - startPosition[2]
    local weaponOffsetZ = weaponPos[3] - startPosition[3]
    local positions = NavUtils.GetPositionsInRadius(candidateLayer, targetPosition, attackRange, 10) or {}
    local bestPosition
    local bestDistance

    for _, position in positions do
        local targetDx = targetPosition[1] - position[1]
        local targetDz = targetPosition[3] - position[3]
        local targetDistanceSq = targetDx * targetDx + targetDz * targetDz
        if targetDistanceSq <= attackRangeSq then
            local dx = startPosition[1] - position[1]
            local dz = startPosition[3] - position[3]
            local distance = dx * dx + dz * dz
            local testWeaponPos = {
                position[1] + weaponOffsetX,
                position[2] + weaponOffsetY,
                position[3] + weaponOffsetZ,
            }
            if (not bestDistance or distance < bestDistance)
                and not PositionInWater(testWeaponPos)
                and NavUtils.CanPathTo(movementLayer, startPosition, position)
                and not aiBrain:CheckBlockingTerrain(testWeaponPos, targetPosition, weaponArc)
            then
                bestPosition = position
                bestDistance = distance
            end
        end
    end

    return bestPosition
end

-- Transport functions
local TransportDialog = false
function CreateTransportPool( aiBrain )
    
    if TransportDialog then
        LOG("*AI DEBUG "..aiBrain.Nickname.." Creates TRANSPORTPOOL" )
    end

    local transportplatoon = aiBrain:MakePlatoon( 'TransportPool', 'none' )
    transportplatoon:UniquelyNamePlatoon('TransportPool') 
    transportplatoon.BuilderName = 'TPool'
    transportplatoon.UsingTransport = true
    local ManagerClass = import("/mods/rngai/lua/ai/statemachines/platoon-air-transport-manager.lua").AITransportManagerRNG
    setmetatable(transportplatoon, ManagerClass)
    transportplatoon.RequestTable = {}
    transportplatoon.availableTransports = {}
    
    -- Start the State Machine logic
    ChangeState(transportplatoon, transportplatoon.Start)      -- never review this platoon during a merge

	aiBrain.TransportPool = transportplatoon

end

function AssignTransportToPool( unit, aiBrain )

    if not aiBrain.TransportPool then
        CreateTransportPool( aiBrain)
    end
	if TransportDialog then
		LOG("*AI DEBUG TRANSPORT "..tostring(unit.PlatoonHandle.BuilderName).." Transport "..tostring(unit.EntityId).." AssignTransportToPool" )
	end
    if not unit['rngdata'] then
        unit['rngdata'] = {}
    end

    -- if the unit is not already in the transport Pool --
	if not unit.Dead and (unit.PlatoonHandle ~= aiBrain.TransportPool) then
        if TransportDialog then
            LOG("*AI DEBUG TRANSPORT "..tostring(unit.PlatoonHandle.BuilderName).." Transport "..unit.EntityId.." starts assigning to Transport Pool" )
        end
		IssueClearCommands({unit})
		-- if not in need of repair or fuel -- We need to add ProcessAirUnits to this file and update it to put the transports into a management state machine to returns to base.
		if not ProcessTransportUnits( unit, aiBrain ) then
            if aiBrain.TransportPool then
                aiBrain:AssignUnitsToPlatoon(aiBrain.TransportPool, {unit}, 'Support','')
                local request = {
                    StateWanted = 'Insert'
                }
                import("/mods/rngai/lua/ai/statemachines/platoon-air-transport-manager.lua").AssignToUnitsMachine({ PlatoonData = request }, aiBrain.TransportPool, {unit})
            else
                return
            end
            unit['rngdata'].Assigning = false        
		end
    end
    
    unit['rngdata'].InUse = false
    unit['rngdata'].Assigning = false    
    
    if TransportDialog then
        LOG("*AI DEBUG TRANSPORT "..tostring(unit.PlatoonHandle.BuilderName).." Transport "..unit.EntityId.." now available to Transport Pool" )
    end
end

function ProcessTransportUnits( unit, aiBrain )
	if (not unit.Dead) and (not IsBeingBuilt(unit)) then
        local fuel = GetFuelRatio(unit)
		local health = unit:GetHealthPercent()
		if ( fuel > -1 and fuel < .75 ) or health < .30 then
            if not unit.InRefit then
                if TransportDialog then
                    LOG("*AI DEBUG "..aiBrain.Nickname.." Air Unit "..unit.Sync.id.." assigned to TransportReturnToBase ")
                end
                -- and send it off to the refit thread --
                local transportPlatoon = aiBrain:MakePlatoon('None', 'None')
                transportPlatoon.PlanName = 'TransportPlatoonRNG'
                
                -- Move unit to Mission Platoon
                unit.InUse = true
                aiBrain:AssignUnitsToPlatoon(transportPlatoon, {unit}, 'Support', 'None')

                local request = {
                    StateWanted = 'Refit'
                }

                -- Initialize the Mission State Machine
                import("/mods/rngai/lua/ai/statemachines/platoon-air-transport.lua").AssignToUnitsMachine({ PlatoonData = request }, transportPlatoon, {unit})
                return true
            else
				if TransportDialog then
                    LOG("*AI DEBUG "..aiBrain.Nickname.." Air Unit "..unit.Sync.id.." "..unit:GetBlueprint().Description.." already in return to base thread")
				end
            end
		end
	end
	return false    -- unit did not need processing
end

---@param platoon AIPlatoon
---@param destination Vector
---@return boolean # True if request was successfully filed
function RequestTransportRNG(platoon, destination, typeOverride)
    local aiBrain = platoon:GetBrain()
    local manager = aiBrain:GetPlatoonUniquelyNamed('TransportPool')
    
    if not manager then
        import('/mods/RNGAI/lua/AI/StateMachineUtilities.lua').CreateTransportPool(aiBrain)
        manager = aiBrain:GetPlatoonUniquelyNamed('TransportPool')
    end

    local units = platoon:GetPlatoonUnits()
    -- Initialize the slot table instead of a single float
    local neededSlots = { Large = 0, Medium = 0, Small = 0 }

    for _, unit in units do
        if not IsDestroyed(unit) then
            -- Default to 1 (Small) if missing
            local transportClass = unit:GetBlueprint().Transport.TransportClass or 1
            
            if transportClass == 1 then
                neededSlots.Small = neededSlots.Small + 1
            elseif transportClass == 2 then
                neededSlots.Medium = neededSlots.Medium + 1
            elseif transportClass == 3 or transportClass == 10 then
                neededSlots.Large = neededSlots.Large + 1
            end
        end
    end

    local timeRequested = GetGameTick()
    -- Ensure we check for engineers correctly using the first unit's categories
    local requestType = typeOverride or EntityCategoryContains(categories.ENGINEER, units[1]) and 'Engineer' or 'Combat'
    local location = platoon:GetPlatoonPosition()

    -- Pass neededSlots instead of capacityNeeded
    local requestId, requestData = manager:AddRequest(platoon, neededSlots, location, destination, requestType, timeRequested)
    
    return requestId, requestData
end

---@param platoon AIPlatoon
---@param destination Vector
---@return boolean # True if request was successfully filed
function CancelTransportRequest(platoon, requestId)
    local aiBrain = platoon:GetBrain()
    local manager = aiBrain:GetPlatoonUniquelyNamed('TransportPool')
    
    if not manager then
        return
    end
    if requestId then
        manager:RemoveRequest(requestId)
        return true
    end
end

---@param unit unit
---@param index Integer
function UpdateEngineerBuildQueueRNG(unit, index)
    -- This is a helper function to avoid random logic from not removing marker reservations.
    local queue = unit.EngineerBuildQueue
    if not queue then 
        unit.EngineerBuildQueue = {}
        return 
    end

    if index then
        -- Target Removal
        local entry = queue[index]
        if entry and entry[7] then
            ReleaseMassMarker(unit, entry[7])
        end
        table.remove(queue, index)
    else
        -- Full Flush
        for _, entry in queue do
            if entry and entry[7] then
                ReleaseMassMarker(unit, entry[7])
            end
        end
        unit.EngineerBuildQueue = {}
    end
end

---@param engineer Entity
---@param zone Table The zone table from your RNGLandResourceSet
---@param marker Table The specific marker within zone.resourcemarkers
function ReserveMassMarker(engineer, marker)
    if not engineer or engineer.Dead then
        return
    end
    local unitId = engineer.EntityId
    if not engineer.rngdata then
        engineer['rngdata'] = {}
    end
    local engPos = engineer:GetPosition()
    local distSq = VDist2Sq(engPos[1], engPos[3], marker.position[1], marker.position[3])

    -- Logging for audit trail
    marker.reservedBy = unitId
    marker.reservationDistSq = distSq
    
    -- We store the marker reference on the engineer for fast cleanup on death
    engineer.rngdata.ReservedMarker = marker
    --LOG(string.format("MassReservation: Engineer %s reserving marker %s. DistSq: %s", unitId, marker.name, distSq))
    --LOG('Check marker object, reservedBy '..tostring(marker.reservedBy)..' reservationDistSq '..tostring(marker.reservationDistSq))
end

---@param engineer Entity
---@param marker Table
function ReleaseMassMarker(engineer, marker)
    if not engineer or engineer.Dead then
        return
    end
    if not engineer.rngdata then
        engineer['rngdata'] = {}
    end
    if marker and marker.reservedBy == engineer.EntityId then
        --LOG(string.format("MassReservation: Engineer %s releasing marker %s", engineer.EntityId, marker.name))
        marker.reservedBy = nil
        marker.reservationDistSq = nil
        engineer.rngdata.ReservedMarker = nil
    end
end

---@param engineer Entity
---@param marker Table
function ReleaseMassMarkersInBuildQueue(engineer)
    if not engineer or engineer.Dead then
        return
    end
    if not engineer.rngdata then
        engineer['rngdata'] = {}
    end
    --LOG('Engineer is going to try and clear the reservations in its queue')
    if engineer.EngineerBuildQueue and not table.empty(engineer.EngineerBuildQueue) then
        --LOG('Engineer queue is not empty '..tostring(table.getn(engineer.EngineerBuildQueue)))
        for i = table.getn(engineer.EngineerBuildQueue), 1, -1 do
            local buildEntry = engineer.EngineerBuildQueue[i]
            --LOG('Queue Entry '..tostring(repr(buildEntry)))
            if buildEntry[7] then
                --LOG('Marker build entry exists')
                local marker = buildEntry[7]
                --LOG('Reserved by '..tostring(marker.reservedBy)..' engineer entity id '..tostring(engineer.EntityId))
                if marker.reservedBy == engineer.EntityId then
                    --LOG(string.format("MassReservation: EngineerBuildQueue %s releasing marker %s", engineer.EntityId, marker.name))
                    marker.reservedBy = nil
                    marker.reservationDistSq = nil
                    table.remove(engineer.EngineerBuildQueue, i)
                end
            end
        end
    end
end

---@param requester Entity The engineer looking for work
---@param marker Table The marker in the zone
---@return boolean
function CanReallocateMarker(requester, marker)
    if not marker.reservedBy then 
        return true 
    end

    local reqPos = requester:GetPosition()
    local reqDistSq = VDist2Sq(reqPos[1], reqPos[3], marker.position[1], marker.position[3])

    -- Check if the requester is significantly closer (using a 15% buffer and yes that is 85% not 72.225%)
    if marker.reservationDistSq and reqDistSq < (marker.reservationDistSq * 0.7225) then
        return true
    end

    return false
end

function RemoveFromZoneMarkersCache(zoneMarkers, zoneIndex, markerObject)
    if not (zoneMarkers and zoneIndex and markerObject) then 
        LOG('Missing parameters for RemoveFromZoneMarkersCache')
        return 
    end
    
    local resourceMarkers = zoneMarkers[zoneIndex].ResourceMarkers
    if resourceMarkers then
        for i, entry in resourceMarkers do
            -- Compare the raw marker reference inside our wrapper
            if entry.Marker == markerObject then
                entry.Enabled = nil
                break
            end
        end
    end
end

function GetEscortPocketPosition(unitId, unitPos, acuPos, targetPos, cdrWeaponRange)
    local distUnitToTargetSq = VDist2Sq(unitPos[1], unitPos[3], targetPos[1], targetPos[3])
    local distAcuToTargetSq = VDist2Sq(acuPos[1], acuPos[3], targetPos[1], targetPos[3])
    
    -- Leash constraint: Unit is extending past the ACU while the ACU is outside direct engagement range
    if distUnitToTargetSq < distAcuToTargetSq or distAcuToTargetSq > cdrWeaponRange then
        local dirX = acuPos[1] - targetPos[1]
        local dirZ = acuPos[3] - targetPos[3]
        local len = math.sqrt(dirX * dirX + dirZ * dirZ)
        
        if len > 0 then
            dirX = dirX / len
            dirZ = dirZ / len
            
            -- Perpendicular normal step for flanking
            local sideX = -dirZ
            local sideZ = dirX
            
            -- Safe Moho engine modulo math for odd/even entity IDs
            local sideSign = (math.mod(unitId, 2) == 0) and 1 or -1
            
            -- 9 units behind the ACU spine, 12 units offset laterally to open the escape corridor
            local pocketX = acuPos[1] + (dirX * 9) + (sideX * 12 * sideSign)
            local pocketZ = acuPos[3] + (dirZ * 9) + (sideZ * 12 * sideSign)
            
            return {pocketX, acuPos[2], pocketZ}
        end
    end
    return nil
end

function GetThreatCentroidRNG(brain, searchPos, searchRadius, searchCategory)
    local enemyUnits = brain:GetUnitsAroundPoint(searchCategory, searchPos, searchRadius, 'Enemy')
    if not enemyUnits or table.getn(enemyUnits) == 0 then 
        return nil 
    end

    local sumX = 0
    local sumZ = 0
    local count = 0

    for _, u in enemyUnits do
        if not u.Dead then
            local pos = u:GetPosition()
            sumX = sumX + pos[1]
            sumZ = sumZ + pos[3]
            count = count + 1
        end
    end

    if count > 0 then
        -- Return the average position at the search height level
        return { sumX / count, searchPos[2], sumZ / count }, count
    end

    return nil
end

function HasActiveLandBaseOnLabel(aiBrain, label)
    for baseName, manager in aiBrain.BuilderManagers do
        local hasEngineers = manager.EngineerManager and manager.EngineerManager:GetNumCategoryUnits('Engineers', categories.ALLUNITS) > 0
        local hasFactories = manager.FactoryManager and manager.FactoryManager.LocationActive
        if baseName ~= 'FLOATING' and manager.Layer ~= 'Water' and (baseName == 'MAIN' or manager.BaseType and (hasEngineers or hasFactories)) then
            local baseLabel = manager.Label or NavUtils.GetLabel('Land', manager.Position)
            if baseLabel == label then
                return true
            end
        end
    end
    return false
end

function HasEnemyWeaponCoveringZone(aiBrain, zonePosition, safetyRadius)
    local mapSearchRadius = 150
    local weaponCategories = categories.DIRECTFIRE + categories.INDIRECTFIRE - categories.INSIGNIFICANTUNIT
    local enemyWeapons = aiBrain:GetUnitsAroundPoint(weaponCategories, zonePosition, mapSearchRadius, 'Enemy')

    for _, enemyUnit in enemyWeapons do
        if not enemyUnit.Dead then
            if not enemyUnit['rngdata'] then
                enemyUnit['rngdata'] = {}
            end
            local weaponRange = GetUnitMaxWeaponRange(enemyUnit) or 0
            if weaponRange > 0 then
                local coverRange = weaponRange + safetyRadius
                local unitPosition = enemyUnit:GetPosition()
                local dx = unitPosition[1] - zonePosition[1]
                local dz = unitPosition[3] - zonePosition[3]
                if dx * dx + dz * dz <= coverRange * coverRange then
                    return true
                end
            end
        end
    end
    return false
end

function HasExpansionCandidate(aiBrain, label)
    local intelManager = aiBrain.IntelManager
    local currentTime = GetGameTimeSeconds()
    local hasTransport = aiBrain:GetCurrentUnits(categories.TRANSPORTFOCUS + (categories.STRUCTURE * categories.FACTORY * categories.AIR)) > 0
    local candidateLists = { intelManager.ZoneExpansions.Pathable }
    if hasTransport then
        table.insert(candidateLists, intelManager.ZoneExpansions.NonPathable)
    end

    for _, candidateList in candidateLists do
        for _, candidate in candidateList do
            if candidate.Label == label then
                local zone = aiBrain.Zones.Land.zones[candidate.ZoneID]
                local lastAttempt = zone and zone.lastexpansionattempt or 0
                local factoryActive = zone and zone.BuilderManager and zone.BuilderManager.FactoryManager.LocationActive
                local engineerAvailable = zone and (not zone.engineerplatoonallocated or IsDestroyed(zone.engineerplatoonallocated))
                local cooldownReady = lastAttempt == 0 or currentTime >= lastAttempt + 30
                local enemyWeaponCoverage
                if zone and not factoryActive and engineerAvailable and cooldownReady then
                    enemyWeaponCoverage = HasEnemyWeaponCoveringZone(aiBrain, zone.pos, 15)
                end
                if zone and not factoryActive and engineerAvailable and cooldownReady and not enemyWeaponCoverage then
                    return true
                end
            end
        end
    end
    return false
end

--- Collects and prioritises shield placement candidates from a base's EngineerManager.
--- Includes both completed structures and structures currently under construction.
--- Priority is value-based: Experimental > Strategic/AntiNuke > T3 Energy > T2 Energy
---   > T3 Factory > T2 Factory. Within the same priority tier candidates are sorted by
--- fewest existing shields, then by distance from the engineer.
---
--- Each entry in the returned table is a live unit object compatible with
--- RUtils.GetShieldPosition (responds to :GetPosition(), .Blueprint, .Dead, ['rngdata']).
---
---@param aiBrain AIBrain
---@param eng Unit          The engineer that will place the shield
---@param locationType string
---@param shieldMax number  Max shields allowed per unit before it is excluded (default 4)
---@return table            Ordered array of unit objects; may be empty
function GetShieldCandidatesFromBase(aiBrain, eng, locationType, shieldMax)
    shieldMax = shieldMax or 4
    local engineerManager = aiBrain.BuilderManagers[locationType].EngineerManager
    if not engineerManager then
        --LOG('GetShieldCandidatesFromBase: no EngineerManager for location '..tostring(locationType))
        return {}
    end

    local engPos = eng:GetPosition()

    -- Priority weights by category and existing shield count.
    local function getPriorityWeight(unit, isBeingBuilt, shields)
        local cats = unit.Blueprint.CategoriesHash
        local baseWeight
        if cats.EXPERIMENTAL then
            baseWeight = 500
        elseif cats.STRATEGIC or (cats.ANTIMISSILE and cats.DEFENSE and cats.TECH3) then
            baseWeight = 400
        elseif cats.ENERGYPRODUCTION and cats.TECH3 then
            baseWeight = 300
        elseif cats.ENERGYPRODUCTION and cats.TECH2 then
            baseWeight = 200
        elseif cats.FACTORY and cats.TECH3 then
            baseWeight = 150
        elseif cats.FACTORY and cats.TECH2 then
            baseWeight = 100
        else
            baseWeight = 50
        end

        local shieldPenalty = 100
        local weight = baseWeight - ((shields or 0) * shieldPenalty)
        
        if isBeingBuilt then
            weight = weight - 50
        end
        return weight
    end

    -- Helper: count alive shields already protecting a unit.
    local function liveShieldCount(unit)
        if not unit['rngdata'] or not unit['rngdata'].ShieldsInRange then
            return 0
        end
        local count = 0
        for _, s in unit['rngdata'].ShieldsInRange do
            if not s.Dead then
                count = count + 1
            end
        end
        return count
    end

    -- Helper: unit qualifies for shield candidacy. Returns isValid, shieldCount.
    local function isCandidate(unit)
        if unit.Dead then
            --LOG('GetShieldCandidatesFromBase: skip '..tostring(unit.UnitId)..' ['..tostring(unit.EntityId)..'] - Dead')
            return false, 0
        end
        if not unit['rngdata'] then unit['rngdata'] = {} end
        -- Skip if permanently marked as no space available.
        if unit['rngdata'].NoShieldSpace and unit['rngdata'].NoShieldSpace > 0 then
            --LOG('GetShieldCandidatesFromBase: skip '..tostring(unit.UnitId)..' ['..tostring(unit.EntityId)..'] - NoShieldSpace='..tostring(unit['rngdata'].NoShieldSpace))
            return false, 0
        end
        local cats = unit.Blueprint.CategoriesHash
        if not (cats.TECH2 or cats.TECH3 or cats.EXPERIMENTAL) then
            --LOG('GetShieldCandidatesFromBase: skip '..tostring(unit.UnitId)..' ['..tostring(unit.EntityId)..'] - not T2/T3/EXPERIMENTAL')
            return false, 0
        end
        local sc = liveShieldCount(unit)
        if sc >= shieldMax then
            --LOG('GetShieldCandidatesFromBase: skip '..tostring(unit.UnitId)..' ['..tostring(unit.EntityId)..'] - fully shielded ('..tostring(sc)..'/'..tostring(shieldMax)..')')
            return false, sc
        end
        return true, sc
    end

    local candidates = {}

    -- Collect candidates from ConsumptionUnits (completed structures).
    local consumptionGroups = {
        'EnergyProduction',
        'Strategic',
        'Experimental',
        'AntiNuke',
    }
    for _, groupName in consumptionGroups do
        local group = engineerManager.ConsumptionUnits[groupName]
        if group and not table.empty(group) then
            for _, v in group.UnitsList do
                local isValid, shieldCount = isCandidate(v)
                if isValid then
                    local dist = VDist3Sq(engPos, v:GetPosition())
                    local priority = getPriorityWeight(v, false, shieldCount)
                    --LOG('GetShieldCandidatesFromBase: candidate ('..groupName..') '..tostring(v.UnitId)..' ['..tostring(v.EntityId)..'] priority='..tostring(priority)..' shields='..tostring(shieldCount)..' distSq='..tostring(math.floor(dist)))
                    RNGINSERT(candidates, {
                        Unit     = v,
                        Priority = priority,
                        Shields  = shieldCount,
                        Dist     = dist,
                    })
                end
            end
        end
    end

    -- Collect candidates from FactoryManager (completed factories).
    local factoryManager = aiBrain.BuilderManagers[locationType].FactoryManager
    if factoryManager and factoryManager.LocationActive then
        for _, v in factoryManager.FactoryList do
            local isValid, shieldCount = isCandidate(v)
            if isValid then
                local dist = VDist3Sq(engPos, v:GetPosition())
                local priority = getPriorityWeight(v, false, shieldCount)
                --LOG('GetShieldCandidatesFromBase: candidate (Factory) '..tostring(v.UnitId)..' ['..tostring(v.EntityId)..'] priority='..tostring(priority)..' shields='..tostring(shieldCount)..' distSq='..tostring(math.floor(dist)))
                RNGINSERT(candidates, {
                    Unit     = v,
                    Priority = priority,
                    Shields  = shieldCount,
                    Dist     = dist,
                })
            end
        end
    end

    -- Collect candidates from StructuresBeingBuilt (under construction).
    if engineerManager.StructuresBeingBuilt then
        for _, techBucket in engineerManager.StructuresBeingBuilt do
            for _, entry in techBucket do
                local v = entry.Unit
                if v then
                    local isValid, shieldCount = isCandidate(v)
                    if isValid then
                        local cats = v.Blueprint.CategoriesHash
                        if cats.ENERGYPRODUCTION or cats.STRATEGIC or cats.EXPERIMENTAL
                                or (cats.ANTIMISSILE and cats.DEFENSE) or cats.FACTORY then
                            local dist = VDist3Sq(engPos, v:GetPosition())
                            local priority = getPriorityWeight(v, true, shieldCount)
                            --LOG('GetShieldCandidatesFromBase: candidate (BeingBuilt '..tostring(math.floor(v:GetFractionComplete()*100))..'%) '..tostring(v.UnitId)..' ['..tostring(v.EntityId)..'] priority='..tostring(priority)..' shields='..tostring(shieldCount)..' distSq='..tostring(math.floor(dist)))
                            RNGINSERT(candidates, {
                                Unit     = v,
                                Priority = priority,
                                Shields  = shieldCount,
                                Dist     = dist,
                            })
                        end
                    end
                end
            end
        end
    end

    if table.empty(candidates) then
        --LOG('GetShieldCandidatesFromBase: no candidates found for location '..tostring(locationType))
        return {}
    end
    --LOG('GetShieldCandidatesFromBase: '..tostring(RNGGETN(candidates))..' candidate(s) collected for location '..tostring(locationType))

    -- Sort: highest priority first; within same priority closest first.
    table.sort(candidates, function(a, b)
        if a.Priority ~= b.Priority then
            return a.Priority > b.Priority
        end
        return a.Dist < b.Dist
    end)

    -- Log the top-3 ranked candidates so the sort outcome is verifiable.
    local logLimit = math.min(3, RNGGETN(candidates))
    for i = 1, logLimit do
        local entry = candidates[i]
        --LOG('GetShieldCandidatesFromBase: rank #'..tostring(i)..' -> '..tostring(entry.Unit.UnitId)..' ['..tostring(entry.Unit.EntityId)..'] priority='..tostring(entry.Priority)..' shields='..tostring(entry.Shields)..' distSq='..tostring(math.floor(entry.Dist)))
    end

    -- Return plain unit array for GetShieldPosition compatibility.
    local unitList = {}
    for _, entry in candidates do
        RNGINSERT(unitList, entry.Unit)
    end
    return unitList
end

--- Evaluates the 3x3 MapIntelGrid neighborhood around `pos` for remembered or live enemy threats.
--- Returns whether `pos` is safe, a projected avoidance position when unsafe, and the accumulated threat score.
---@param aiBrain AIBrain
---@param pos Vector
---@param layer string|nil   'Air', 'Water', 'Amphibious', or 'Land' (defaults to 'Land')
---@param buffer number|nil  Extra standoff margin beyond enemy weapon range
---@param threatThreshold number|nil Cell-level IMAP historical/current threat trigger (defaults to 5 for Air, 8 otherwise)
---@return boolean isSafe
---@return Vector|nil avoidPos
---@return number totalThreat
function GetIntelGridAvoidanceRNG(aiBrain, pos, layer, buffer, threatThreshold)
    if not (aiBrain and pos and pos[1]) then
        return true, nil, 0
    end
    local intelManager = aiBrain.IntelManager
    if not (intelManager and intelManager.MapIntelGrid) then
        return true, nil, 0
    end

    local gridX, gridZ = intelManager:GetIntelGrid(pos)
    if not (gridX and gridZ) then
        return true, nil, 0
    end

    local isAir = (layer == 'Air')
    local isWater = (layer == 'Water')
    local margin = buffer or (isAir and 15 or 12)
    local minCellThreat = threatThreshold or (isAir and 5 or 8)
    local threatKey = isAir and 'AntiAir' or (isWater and 'Naval' or 'AntiSurface')
    local grid = intelManager.MapIntelGrid
    local cellRadiusSq = ((intelManager.MapIntelGridSize or 32) * 0.75)
    cellRadiusSq = cellRadiusSq * cellRadiusSq

    local xMin = math.max(intelManager.MapIntelGridXMin, gridX - 1)
    local xMax = math.min(intelManager.MapIntelGridXMax, gridX + 1)
    local zMin = math.max(intelManager.MapIntelGridZMin, gridZ - 1)
    local zMax = math.min(intelManager.MapIntelGridZMax, gridZ + 1)

    local repulseX = 0
    local repulseZ = 0
    local totalThreat = 0
    local dangerFound = false
    local startPos = aiBrain.BrainIntel and aiBrain.BrainIntel.StartPos

    local function addRepulse(dx, dz, distSq, weight)
        if distSq > 0.001 then
            local invDist = 1 / math.sqrt(distSq)
            repulseX = repulseX + dx * invDist * weight
            repulseZ = repulseZ + dz * invDist * weight
            return
        end
        if startPos then
            local sx = startPos[1] - pos[1]
            local sz = startPos[3] - pos[3]
            local sDistSq = sx * sx + sz * sz
            if sDistSq > 0.001 then
                local invS = 1 / math.sqrt(sDistSq)
                repulseX = repulseX + sx * invS * weight
                repulseZ = repulseZ + sz * invS * weight
            end
        end
    end

    for x = xMin, xMax do
        local col = grid[x]
        if col then
            for z = zMin, zMax do
                local cell = col[z]
                if cell and cell.Enabled then
                    local histThreat = (cell.IMAPHistoricalThreat and cell.IMAPHistoricalThreat[threatKey]) or 0
                    local curThreat = (cell.IMAPCurrentThreat and cell.IMAPCurrentThreat[threatKey]) or 0
                    local cellThreat = math.max(histThreat, curThreat)
                    local deaths = cell.RecentScoutDeaths or 0
                    totalThreat = totalThreat + cellThreat

                    local unitTriggeredCell = false
                    if cell.EnemyUnits then
                        for _, entry in cell.EnemyUnits do
                            if entry and entry.recent and entry.Position and not (entry.object and entry.object.Dead) then
                                local unitThreat = 0
                                local unitRange = 0
                                local entryType = entry.type
                                if isAir then
                                    unitThreat = entry.aaThreat or 0
                                    unitRange = entry.aaRange or 0
                                    if unitRange == 0 and (entryType == 'aa' or entryType == 'defense_aa') then
                                        unitRange = 45
                                        unitThreat = math.max(unitThreat, 1)
                                    end
                                elseif entryType ~= 'bomber' and entryType ~= 'gunship' and entryType ~= 'fighter' then
                                    unitThreat = (entry.surfaceThreat or 0) + (isWater and (entry.subThreat or 0) or 0)
                                    unitRange = entry.weaponRange or 0
                                end

                                if unitThreat > 0 and unitRange > 0 then
                                    local enemyPos = entry.Position
                                    local dx = pos[1] - enemyPos[1]
                                    local dz = pos[3] - enemyPos[3]
                                    local distSq = dx * dx + dz * dz
                                    local avoidRadius = unitRange + margin
                                    local avoidRadiusSq = avoidRadius * avoidRadius

                                    if distSq < avoidRadiusSq then
                                        dangerFound = true
                                        unitTriggeredCell = true
                                        totalThreat = totalThreat + unitThreat
                                        addRepulse(dx, dz, distSq, 1 - (distSq / avoidRadiusSq))
                                    end
                                end
                            end
                        end
                    end

                    -- Fallback to cell-level fog-of-war threat or recent scout deaths when no unit entry overlapped
                    if not unitTriggeredCell and (cellThreat >= minCellThreat or deaths > 0) and cell.Position and cell.Position[1] then
                        local cx = pos[1] - cell.Position[1]
                        local cz = pos[3] - cell.Position[3]
                        local cDistSq = cx * cx + cz * cz
                        if (x == gridX and z == gridZ) or cDistSq < cellRadiusSq then
                            dangerFound = true
                            local weight = (deaths > 0) and (1 + deaths * 0.5) or 1
                            addRepulse(cx, cz, cDistSq, weight)
                        end
                    end
                end
            end
        end
    end

    if not dangerFound then
        return true, nil, totalThreat
    end

    local magSq = repulseX * repulseX + repulseZ * repulseZ
    if magSq <= 0.0001 and startPos then
        repulseX = startPos[1] - pos[1]
        repulseZ = startPos[3] - pos[3]
        magSq = repulseX * repulseX + repulseZ * repulseZ
    end
    if magSq <= 0.0001 then
        return false, nil, totalThreat
    end

    local invMag = 1 / math.sqrt(magSq)
    local stepDist = math.max(25, margin * 2)
    local playableArea = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetPlayableAreaRNG()
    local minX = (playableArea and playableArea[1] or 0) + 8
    local minZ = (playableArea and playableArea[2] or 0) + 8
    local maxX = (playableArea and playableArea[3] or ScenarioInfo.size[1]) - 8
    local maxZ = (playableArea and playableArea[4] or ScenarioInfo.size[2]) - 8

    local avoidX = math.min(maxX, math.max(minX, pos[1] + repulseX * invMag * stepDist))
    local avoidZ = math.min(maxZ, math.max(minZ, pos[3] + repulseZ * invMag * stepDist))
    local avoidY = (isAir or isWater) and GetSurfaceHeight(avoidX, avoidZ) or GetTerrainHeight(avoidX, avoidZ)

    return false, { avoidX, avoidY, avoidZ }, totalThreat
end

--- Evaluates nearby enemy threats while an engineer platoon is moving/capturing or actively building.
--- Reclaims adjacent scouts/engineers/touching units, holds ground near zone center or when defended/almost finished,
--- and returns the requested state transition name (plus optional retreatContext on evasion).
---@param aiBrain AIBrain
---@param eng Unit
---@param platPos Vector
---@param isBuilding boolean
---@return string|nil nextState
---@return table|nil retreatContext
function HandleConstructingThreatRNG(aiBrain, eng, platPos, isBuilding)
    local scanRadius = isBuilding and 35 or 30
    if aiBrain:GetNumUnitsAroundPoint(categories.LAND * categories.MOBILE, platPos, scanRadius, 'Enemy') == 0 then
        return nil
    end

    local enemyUnits = GetUnitsAroundPoint(aiBrain, categories.LAND * categories.MOBILE, platPos, scanRadius, 'Enemy')
    if not enemyUnits then
        return nil
    end

    local zoneId = MAP:GetZoneID(platPos, aiBrain.Zones.Land.index)
    local currentZone = zoneId and aiBrain.Zones.Land.zones[zoneId]
    local nearZoneCenter = false
    if currentZone and currentZone.pos then
        local zx = platPos[1] - currentZone.pos[1]
        local zz = platPos[3] - currentZone.pos[3]
        nearZoneCenter = (zx * zx + zz * zz) <= 1600
    end

    local danger
    local fractionComplete = (isBuilding and eng.UnitBeingBuilt and not eng.UnitBeingBuilt.Dead) and eng.UnitBeingBuilt:GetFractionComplete() or 0

    for _, unit in enemyUnits do
        if not unit or unit.Dead then
            continue
        end
        local enemyUnitPos = unit:GetPosition()
        local distSq = VDist3Sq(platPos, enemyUnitPos)

        if EntityCategoryContains(categories.SCOUT + categories.ENGINEER * (categories.TECH1 + categories.TECH2) - categories.COMMAND, unit) then
            if distSq < 156 and unit:GetFractionComplete() == 1 and not unit:IsUnitState('Attached') then
                local oldUnitBeingBuilt = eng.UnitBeingBuilt
                eng.CustomState = true
                IssueClearCommands({eng})
                IssueReclaim({eng}, unit)
                coroutine.yield(40)
                local idleTimeout = 0
                while not unit.Dead and VDist3Sq(platPos, enemyUnitPos) < 156 do
                    if not eng:IsUnitState('Reclaiming') then
                        IssueReclaim({eng}, unit)
                    end
                    coroutine.yield(20)
                    idleTimeout = idleTimeout + 1
                    if idleTimeout > 15 then
                        break
                    end
                end
                eng.CustomState = nil
                if oldUnitBeingBuilt and not oldUnitBeingBuilt.Dead and oldUnitBeingBuilt:GetFractionComplete() < 1.0 then
                    eng.UnitBeingBuilt = oldUnitBeingBuilt
                    IssueGuard({eng}, oldUnitBeingBuilt)
                    coroutine.yield(10)
                    return 'Constructing'
                end
                return 'PerformBuildTask'
            end
        elseif EntityCategoryContains(categories.LAND * categories.MOBILE - categories.SCOUT, unit) then
            if distSq < 156 and unit:GetFractionComplete() == 1 then
                IssueClearCommands({eng})
                IssueReclaim({eng}, unit)
                coroutine.yield(60)
                return 'PerformBuildTask'
            end

            local enemyRange = GetUnitMaxWeaponRange(unit) or 20
            local threatReach = enemyRange + (nearZoneCenter and 5 or 10)
            if distSq <= (threatReach * threatReach) then
                if not danger then
                    danger = RUtils.GrabPosDangerRNG(aiBrain, platPos, 40, 40, true, false, false, true)
                end
                local allyDefense = (danger.allySurface or 0) + (danger.allyStructure or 0)
                local enemyThreat = (danger.enemySurface or 0) + (danger.enemyStructure or 0)
                local engHealth = eng:GetHealthPercent()

                if allyDefense >= enemyThreat * 1.1 and engHealth > 0.35 then
                    continue
                end
                if isBuilding and fractionComplete >= 0.5 and engHealth > 0.4 and enemyThreat <= math.max(10, allyDefense * 1.5) then
                    continue
                end

                local retreatContext = {
                    EnemyPos = enemyUnitPos,
                    EnemyRange = enemyRange,
                    StructureProgress = fractionComplete,
                    NearZoneCenter = nearZoneCenter,
                    RetreatTime = GetGameTimeSeconds(),
                }
                IssueClearCommands({eng})
                IssueMove({eng}, RUtils.AvoidLocation(enemyUnitPos, platPos, 50))
                coroutine.yield(60)
                return 'PerformBuildTask', retreatContext
            end
        end
    end

    return nil
end

function FindSafeProgressWaypointRNG(aiBrain, platoon, goalPosition, enemyPosition, enemyRange, stepDistance)
    if not aiBrain or not platoon or not platoon.Pos then
        return false
    end

    local startX = platoon.Pos[1]
    local startZ = platoon.Pos[3]
    local moveDistance = stepDistance or platoon.EnemyRadius or 60
    local safeDistance = enemyRange and (enemyRange + 10) or 0
    local safeDistanceSq = safeDistance * safeDistance

    local hasGoal = goalPosition ~= nil
    local goalX = hasGoal and goalPosition[1] or nil
    local goalZ = hasGoal and goalPosition[3] or nil
    local goalDirX = hasGoal and (goalX - startX) or nil
    local goalDirZ = hasGoal and (goalZ - startZ) or nil

    local hasEnemy = enemyPosition ~= nil
    local enemyX = hasEnemy and enemyPosition[1] or nil
    local enemyZ = hasEnemy and enemyPosition[3] or nil
    local currentEnemyDistSq = hasEnemy and VDist2Sq(startX, startZ, enemyX, enemyZ) or nil

    local bestPos
    local bestGoalDistSq
    local bestEnemyDistSq

    -- 8 directions (45-degree steps); tune count/step if needed
    local angleStep = (2 * math.pi) / 8
    for i = 0, 7 do
        local angle = i * angleStep
        local candX = startX + math.cos(angle) * moveDistance
        local candZ = startZ + math.sin(angle) * moveDistance

        local forwardOk = true
        if hasGoal and not hasEnemy then
            local deltaX = candX - startX
            local deltaZ = candZ - startZ
            forwardOk = (deltaX * goalDirX + deltaZ * goalDirZ) >= 0
        end

        local enemyOk = true
        local candEnemyDistSq
        if forwardOk and hasEnemy then
            candEnemyDistSq = VDist2Sq(candX, candZ, enemyX, enemyZ)
            if safeDistance > 0 then
                enemyOk = candEnemyDistSq >= safeDistanceSq or candEnemyDistSq > currentEnemyDistSq
            else
                enemyOk = candEnemyDistSq >= currentEnemyDistSq
            end
        end
        if forwardOk and enemyOk then
            local candGoalDistSq = hasGoal and VDist2Sq(candX, candZ, goalX, goalZ) or 0
            local isBetter = false

            if not bestPos then
                isBetter = true
            elseif hasEnemy then
                if candEnemyDistSq > bestEnemyDistSq or
                    (candEnemyDistSq == bestEnemyDistSq and hasGoal and candGoalDistSq < bestGoalDistSq) then
                    isBetter = true
                end
            elseif hasGoal and candGoalDistSq < bestGoalDistSq then
                isBetter = true
            end

            if isBetter then
                bestPos = { candX, GetTerrainHeight(candX, candZ), candZ } -- Confirm height/passability check below
                bestGoalDistSq = candGoalDistSq
                bestEnemyDistSq = candEnemyDistSq
            end
        end
    end
    --LOG(string.format('[SafeProgressWaypointRNG] platoon=%s start=(%s,%s) goal=(%s,%s) enemy=(%s,%s) range=%s step=%s best=(%s,%s) bestEnemySq=%s bestGoalSq=%s', tostring(platoon), tostring(startX), tostring(startZ), tostring(goalX), tostring(goalZ), tostring(enemyX), tostring(enemyZ), tostring(enemyRange), tostring(moveDistance), tostring(bestPos and bestPos[1]), tostring(bestPos and bestPos[3]), tostring(bestEnemyDistSq), tostring(bestGoalDistSq)))
    return bestPos or false
end