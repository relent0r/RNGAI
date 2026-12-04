local RUtils = import('/mods/RNGAI/lua/AI/RNGUtilities.lua')
local GetEconomyStoredRatio = moho.aibrain_methods.GetEconomyStoredRatio
local GetCurrentUnits = moho.aibrain_methods.GetCurrentUnits
local RNGSORT = table.sort
local RNGLOG = import('/mods/RNGAI/lua/AI/RNGDebug.lua').RNGLOG

-- ##############################################################################################################
-- # function: ReclaimablesInArea = BuildCondition   doc = "Please work function docs."
-- #
-- # parameter 0: string   aiBrain     = "default_brain"
-- # parameter 1: string   locType     = "MAIN"
-- #
-- ##############################################################################################################
function ReclaimablesAvailableAtBase(aiBrain, locType)
    if aiBrain:GetEconomyStoredRatio('MASS') < .80 then
        local builderManager = aiBrain.BuilderManagers[locType]
        local engineerManager = builderManager and builderManager.EngineerManager
        local reclaimData = builderManager and builderManager.ReclaimData

        if engineerManager and reclaimData and reclaimData.ReclaimAvailable then
            local reclaimCount = engineerManager:GetEngineerStateMachineCount('Engineers', 'ReclaimEngineer')
            local desiredReclaimCount = reclaimData.EngineersRequired
            if reclaimCount and desiredReclaimCount and reclaimCount < desiredReclaimCount then
                --LOG('*AI DEBUG: ReclaimablesAvailableAtBase return true')
                --LOG('Reclaim count is '..tostring(reclaimCount)..' and desired reclaim count is '..tostring(desiredReclaimCount))
                return true
            end
        end
    end
    return false
end

function PathCheckToCurrentEnemyRNG(aiBrain, locationType, pathType, notCheck)
    local enemyX, enemyZ
    if aiBrain:GetCurrentEnemy() then
        enemyX, enemyZ = aiBrain:GetCurrentEnemy():GetArmyStartPos()
        -- if we don't have an enemy position then we can't search for a path. Return until we have an enemy position
        if not enemyX then
            return false
        end
    else
        -- if we don't have a current enemy then return false
        return false
    end

    -- Get the armyindex from the enemy
    local EnemyIndex = aiBrain:GetCurrentEnemy():GetArmyIndex()
    local OwnIndex = aiBrain:GetArmyIndex()

    -- Check if we have already done a path search to the current enemy
    if notCheck then
        if aiBrain.CanPathToEnemyRNG[OwnIndex][EnemyIndex][locationType] ~= pathType then
            return true
        end
        return false
    end
    if aiBrain.CanPathToEnemyRNG[OwnIndex][EnemyIndex][locationType] == pathType then
        return true
    end
    return false
end

function DamagedStructuresInAreaRNG(aiBrain, locationtype)
    local engineerManager = aiBrain.BuilderManagers[locationtype].EngineerManager
    if not engineerManager then
        return false
    end
    local Structures = AIUtils.GetOwnUnitsAroundPoint(aiBrain, categories.STRUCTURE - (categories.TECH1 - categories.FACTORY), engineerManager.Location, engineerManager.Radius)
    for k,v in Structures do
        if not v.Dead and v:GetHealthPercent() < .8 then
        --RNGLOG('*AI DEBUG: DamagedStructuresInArea return true')
            return true
        end
    end
    --RNGLOG('*AI DEBUG: DamagedStructuresInArea return false')
    return false
end

function CheckIfReclaimEnabled(aiBrain)
    if aiBrain.ReclaimEnabled == false then
        --RNGLOG('Reclaim Currently Disabled..validate last check time.')
        if (GetGameTimeSeconds() - aiBrain.ReclaimLastCheck) > 300 then
            --RNGLOG('Last check time older than 5 minutes, re-enabling')
            aiBrain.ReclaimEnabled = true
            return true
        else
            return false
        end
    else
        return true
    end
end

function CheckMustScoutAreas(aiBrain)
    local im = import('/mods/RNGAI/lua/IntelManagement/IntelManager.lua').GetIntelManager(aiBrain)
    if im.MapIntelStats.MustScoutArea then
        return true
    else
        return false
    end
end

function ACURequiresSupport(aiBrain)
    if aiBrain.ACUSupport.Supported then
        --RNGLOG('ACU Supported is TRUE')
        return true
    else
        return false
    end
    return false
end

function MassMarkersInWater(aiBrain)
    if aiBrain.MassMarkersInWater then
        return true
    end
    return false
end

function CanBuildAggressivebaseRNG( aiBrain, locationType, radius, tMin, tMax, tRings, tType)
    local ref, refName = AIUtils.AIFindAggressiveBaseLocationRNG( aiBrain, locationType, radius, tMin, tMax, tRings, tType)
    if not ref then
        return false
    end
    --RNGLOG('CanBuildAggressivebaseRNG is true')
    return true
end

function NumCloseMassMarkers(aiBrain, number)
    local massMarkers = RUtils.AIGetMassMarkerLocations(aiBrain, false, false)
    local engPos = aiBrain.BuilderManagers.MAIN.Position
    local closeMarkers = 0
    for k, marker in massMarkers do
        if VDist2Sq(marker.Position[1], marker.Position[3],engPos[1], engPos[3]) < 121 then
            closeMarkers = closeMarkers + 1
        end
    end
    --RNGLOG('Number of mass markers is :'..closeMarkers)
    if closeMarkers == number then
        return true
    elseif closeMarkers > 4 and number > 4 then
        return true
    else
        return false
    end
    return false
end

function TMLEnemyStartRangeCheck(aiBrain)
    local mainPos = aiBrain.BuilderManagers.MAIN.Position
    if aiBrain.EnemyIntel.EnemyStartLocations then
        if not table.empty(aiBrain.EnemyIntel.EnemyStartLocations) then
            for e, pos in aiBrain.EnemyIntel.EnemyStartLocations do
                if VDist2Sq(mainPos[1],  mainPos[3], pos.Position[1], pos.Position[3]) < 65536 then
                    --RNGLOG('TMLEnemyStartRangeCheck is true')
                    return true
                end
            end
        end
    end
    --RNGLOG('TMLEnemyStartRangeCheck is false')
    return false
end

function GreaterThanGameTimeRNG(aiBrain, num, caution)
    local time = GetGameTimeSeconds()
    local multiplier = aiBrain.EcoManager.EcoMultiplier
    if aiBrain.CheatEnabled and (num / math.sqrt(multiplier)) < time then
        return true
    elseif num < time then
        return true
    end
    return false
end

function MapSizeLessThan(aiBrain, size)
    local mapSizeX, mapSizeZ = GetMapSize()
    if mapSizeX < size and mapSizeZ < size then
        if size == 4000 and mapSizeX > 2000 and mapSizeZ > 2000 then
            --RNGLOG('40 KM Map Check true')
            return true
        elseif size == 2000 and mapSizeX > 1000 and mapSizeZ > 1000 then
            --RNGLOG('20 KM Map Check true')
            return true
        elseif size == 1000 and mapSizeX > 500 and mapSizeZ > 500 then
            --RNGLOG('10 KM Map Check true')
            return true
        elseif size == 500 and mapSizeX > 200 and mapSizeZ > 200 then
            --RNGLOG('5 KM Map Check true')
            return true
        else
            return false
        end
    else
        return false
    end
    return false
end

function AirAttackModeCheck(aiBrain)
    local myAirThreat = aiBrain.BrainIntel.SelfThreat.AirNow
    local enemyAirThreat = aiBrain.EnemyIntel.EnemyThreatCurrent.Air
    if myAirThreat and enemyAirThreat then
        if myAirThreat / 2 > enemyAirThreat then
            return true
        else
            return false
        end
    end
    return false
end

function ExpansionIsActive(aiBrain, locationType)
    local activeExpansion = aiBrain.BrainIntel.ActiveExpansion
    if activeExpansion and activeExpansion == locationType then
        return true
    end
    return false
end

function ArmyNeedOrWantTransports(aiBrain)
    if aiBrain and (not aiBrain.NoRush.Active ) and aiBrain.TransportRequested then
        return true
    end
    return false
end

function TransportPressureLevelRNG(aiBrain, requiredLevel)
    if not aiBrain.TransportPressure then return false end
    if aiBrain.NoRush and aiBrain.NoRush.Active then return false end
    --LOG('Transport pressure , current level is '..tostring(aiBrain.TransportPressure.PressureLevel))
    --LOG('Current transport count is '..aiBrain:GetCurrentUnits(categories.TRANSPORTFOCUS))
    
    -- Level 1: Any valid request
    -- Level 2: Multiple requests or significant slot count
    -- Level 3: Long wait times or massive slot count
    return aiBrain.TransportPressure.PressureLevel >= requiredLevel
end

function TransportNeedsT2RNG(aiBrain, minSlots)
    local transportPressure = aiBrain.TransportPressure
    if not transportPressure then return false end
    if aiBrain.NoRush and aiBrain.NoRush.Active then return false end

    local slotThreshold = minSlots or 6

    -- 1. Hard Tech Constraint: T2 or T3 units waiting
    if (transportPressure.MissingMedium or 0) > 0 or (transportPressure.MissingLarge or 0) > 0 then
        --LOG('TransportNeedsT2RNG: T2/T3 units waiting, returning true')
        return true
    end

    -- 2. Payload Volume Constraint: Single dense drop or total combat volume
    if (transportPressure.MaxSingleRequestSlots or 0) >= slotThreshold then
        --LOG('TransportNeedsT2RNG: Single request exceeds threshold, returning true')
        return true
    end

    if (transportPressure.CombatDropSlots or 0) >= slotThreshold then
        --LOG('TransportNeedsT2RNG: Total combat drop slots exceeds threshold, returning true')
        return true
    end

    return false
end

-- Not in use
function CanBuildOnMassLessThanDistanceRNG(aiBrain, locationType, distance, threatMin, threatMax, threatRings, threatType, maxNum )
    local engineerManager = aiBrain.BuilderManagers[locationType].EngineerManager
    if not engineerManager then
        return false
    end
    local position = engineerManager:GetLocationCoords()
    local markerTable = AIGetSortedMassLocationsThreatRNG(aiBrain, distance, threatMin, threatMax, threatRings, threatType, position)
    if markerTable[1] then
        return true
    end

    return false
end

function MassPointRatioAvailable(aiBrain)
    local buildable = aiBrain.BrainIntel.SelfThreat.MassMarkerBuildable or 0
    local share = aiBrain.BrainIntel.MassSharePerPlayer or 1
    if buildable > 0 and buildable >= (share * 0.5) then
        return true
    end
    return false
end

function ReclaimPlatoonsActive(aiBrain, numPlatoon)
    --RNGLOG('Number of reclaim platoons '..aiBrain:GetNumPlatoonsTemplateNamed('EngineerReclaimStateT1RNG'))
    if aiBrain.ReclaimEnabled then
        if GetEconomyStoredRatio(aiBrain, 'MASS') < 0.10 and aiBrain:GetNumPlatoonsTemplateNamed('EngineerReclaimStateT1RNG') < numPlatoon then
            --RNGLOG('Less than 5 reclaim platoons')
            return true
        end
    end
    --RNGLOG('More than 5 reclaim platoons')
    return false
end

function FrigateRaidTrue(aiBrain)
    -- Will check if frigate raiding is enabled
    if aiBrain.EnemyIntel.FrigateRaid then
        return true
    end
    return false
end



function BaseCouldBuildMobileAA(aiBrain, locationType)
    local basePosition = aiBrain.BuilderManagers[locationType].Position
    local zoneCount = aiBrain.BuilderManagers[locationType].PathableZones.PathableLandZoneCount
    if zoneCount > 0 then
        for k, v in aiBrain.BuilderManagers[baseName].PathableZones.Zones do
            math.ceil(zoneCount * (enemyairthreat / myairthreat))
        end
    end

end

function GatewayValidation(aiBrain)
    -- Tuning: curveExponent (1.1-2.0) and curveWeight (0.3-1.0+) raise requiredIncome per extra gate after #1 (roiScale = 1.0).
    -- Role/mode factors (<1.0 earlier, ~1.0 stricter) and income gate base (250-400 * multiplier) adjust entry timing.
    -- Increase curve/weight or role factors to curb stalls; lower them to spend high eco faster.

    local multiplier = aiBrain.EcoManager.EcoMultiplier
    local numUnits = aiBrain:GetCurrentUnits(categories.FACTORY * categories.GATE * categories.TECH3)
    local currentRole = RUtils.GetCurrentRole(aiBrain)
    local currentIncome = aiBrain.cmanager.income.r.m

    local baseDraw = aiBrain.EcoManager.ApproxFactoryMassConsumption or 0
    local engSpendData = (aiBrain.cmanager and aiBrain.cmanager.categoryspend and aiBrain.cmanager.categoryspend.eng) or {}
    local totalEngSpend = (engSpendData.T1 or 0) + (engSpendData.T2 or 0) + (engSpendData.T3 or 0) + (engSpendData.com or 0)
    local spendWeight = 0.80
    local currentSpend = (baseDraw + totalEngSpend) * spendWeight

    local gatewayBuildDraw = 23 * multiplier
    local gatewayActiveDraw = 34 * multiplier

    local nextCount = numUnits + 1
    -- 1.0 for 1st gateway, rising with additional gateways to reflect diminishing ROI
    local roiScale = 1.0 + (math.pow(nextCount - 1, 1.35) * 0.6)

    local currentAndBuildDraw = currentSpend + gatewayBuildDraw
    local activeGatewayLoad = nextCount * gatewayActiveDraw * roiScale
    local requiredIncome
    if numUnits == 0 then
        -- 1st gateway only needs to fund construction draw on top of current spend (SACU eco offsets upkeep)
        requiredIncome = currentSpend + gatewayBuildDraw
    else
        requiredIncome = currentSpend + gatewayBuildDraw + (numUnits * gatewayActiveDraw * roiScale)
    end

    if aiBrain.RNGEXP then
        requiredIncome = requiredIncome * 0.70
    elseif currentRole == 'AirPlayer' then
        requiredIncome = requiredIncome * 0.80
    end
    --LOG('AI Name: '..aiBrain.Nickname..' | GatewayVal | inc:'..tostring(currentIncome)..' req:'..tostring(requiredIncome)..' base:'..tostring(baseDraw)..' eng:'..tostring(totalEngSpend)..' mult:'..tostring(multiplier)..' mexT3:'..tostring(aiBrain.EcoManager.CoreExtractorT3Percentage)..' gates:'..tostring(numUnits))

    if (aiBrain.EcoManager.CoreExtractorT3Percentage >= 1.0 or currentIncome > (300 * multiplier)) and currentIncome >= requiredIncome then
        return true
    end

    return false
end

function ScoutsRequiredForBase(aiBrain, locationType, baseRatio, scoutCategories)
    local scoutsRequired = 0
    if not aiBrain.ZonesInitialized then
        return false
    end
    if aiBrain.BuilderManagers[locationType].PathableZones then
        local manager = aiBrain.BuilderManagers[locationType]
        local layer = manager.Layer or 'Land'
        for _, v in manager.PathableZones.Zones do
            if v.ZoneID and v.PathType == layer then
                local zone = aiBrain.Zones[layer].zones[v.ZoneID]
                if zone.teamvalue then
                    local teamValue = zone.teamvalue
                    local adjustedRatio = baseRatio * (1 + (1 - teamValue))
                    if zone.intelassignment.RadarCoverage then
                        adjustedRatio = adjustedRatio * 0.5
                    end
                    if zone.enemylandthreat > 0 then
                        adjustedRatio = adjustedRatio * 1.2
                    end
                    scoutsRequired = scoutsRequired + math.min(adjustedRatio, 1)
                end
            end
        end
        --LOG('Scouts required for base '..tostring(locationType)..' '..tostring(scoutsRequired)..' current count it '..tostring(GetCurrentUnits(aiBrain, scoutCategories)))
        if math.floor(scoutsRequired) > GetCurrentUnits(aiBrain, scoutCategories) then
            return true
        end
    end
    return false
end

function DisableOnStrategy(aiBrain, strategyTable, teamPlayerCount)
    teamPlayerCount = teamPlayerCount or 1
    for _,strategy in strategyTable do
        if aiBrain.BrainIntel.PlayerStrategy[strategy] and aiBrain.BrainIntel.AllyCount > teamPlayerCount then
            return false
        end
    end
    return true
end

function DisableOnRole(aiBrain, roleTable, teamPlayerCount)
    teamPlayerCount = teamPlayerCount or 1
    for _,role in roleTable do
        if aiBrain.BrainIntel.PlayerRole[role] and aiBrain.BrainIntel.AllyCount > teamPlayerCount then
            return false
        end
    end
    return true
end

function IsCategoryNotRestricted(aiBrain, category)
    local restricted = true
    if not table.empty(ScenarioInfo.Options.RestrictedCategories) then
        for _, v in ScenarioInfo.Options.RestrictedCategories do
            if v == category then
                return false
            end
        end
    end
    return restricted
end

function LessThanEngineerTech(aiBrain, locationType, tech, number)
    local engineerManager = aiBrain.BuilderManagers[locationType].EngineerManager
    if not engineerManager then
        return false
    end

    local engineerCount = engineerManager.EngineerTierCounts[tech]
    if engineerCount < number then
        return true
    end
    return false
end

function GreaterThanEngineerTech(aiBrain, locationType, tech, number)
    local engineerManager = aiBrain.BuilderManagers[locationType].EngineerManager
    if not engineerManager then
        return false
    end

    local engineerCount = engineerManager.EngineerTierCounts[tech]
    if engineerCount > number then
        return true
    end
    return false
end
