local AIPlatoonRNG = import("/mods/rngai/lua/ai/statemachines/platoon-base-rng.lua").AIPlatoonRNG
local RUtils = import('/mods/RNGAI/lua/AI/RNGUtilities.lua')
local NavUtils = import('/lua/sim/NavUtils.lua')
local AIAttackUtils = import("/lua/ai/aiattackutilities.lua")
local IntelManagerRNG = import('/mods/RNGAI/lua/IntelManagement/IntelManager.lua')
local StateUtils = import('/mods/RNGAI/lua/AI/StateMachineUtilities.lua')
local GetPlatoonPosition = moho.platoon_methods.GetPlatoonPosition
local GetPlatoonUnits = moho.platoon_methods.GetPlatoonUnits
local PlatoonExists = moho.aibrain_methods.PlatoonExists

local Random = Random
local IsDestroyed = IsDestroyed

local RNGGETN = table.getn
local RNGTableEmpty = table.empty
local RNGINSERT = table.insert
local RNGSORT = table.sort
local RNGMAX = math.max

---@class AIPlatoonBehavior : AIPlatoon
---@field RetreatCount number 
---@field ThreatToEvade Vector | nil
---@field LocationToRaid Vector | nil
---@field OpportunityToRaid Vector | nil
AIPlatoonACUSupportBehavior = Class(AIPlatoonRNG) {

    PlatoonName = 'ACUSupportBehavior',
    Debug = false,

    Start = State {

        StateName = 'Start',

        --- Initial state of any state machine
        ---@param self AIPlatoonBehavior
        Main = function(self)
            self:LogDebug(string.format('Welcome to the ACUSupportBehavior StateMachine'))
            -- requires navigational mesh
            if not NavUtils.IsGenerated() then
                self:LogWarning('requires generated navigational mesh')
                self:ChangeState(self.Error)
                return
            end
            if not self.MovementLayer then
                self.MovementLayer = self:GetNavigationalLayer()
            end
            local aiBrain = self:GetBrain()
            self.MergeType = 'LandMergeStateMachine'
            self.ZoneType = self.PlatoonData.ZoneType or 'control'
            if aiBrain.EnemyIntel.LandPhase > 1 then
                self.EnemyRadius = math.max(self['rngdata'].MaxPlatoonWeaponRange+35, 85)
                self.EnemyRadiusSq = self.EnemyRadius * self.EnemyRadius
            else
                self.EnemyRadius = math.max(self['rngdata'].MaxPlatoonWeaponRange+35, 60)
                self.EnemyRadiusSq = self.EnemyRadius * self.EnemyRadius
            end
            if type(self.PlatoonData.MaxPathDistance) == 'string' then
                self.MaxPathDistance = aiBrain.OperatingAreas[self.PlatoonData.MaxPathDistance]
            else
                self.MaxPathDistance = self.PlatoonData.MaxPathDistance or 200
            end
            if self.PlatoonData.LocationType then
                self.LocationType = self.PlatoonData.LocationType
            else
                self.LocationType = 'MAIN'
            end
            self.PlatoonLimit = self.PlatoonData.PlatoonLimit or 18
            self.Home = aiBrain.BuilderManagers[self.LocationType].Position
            self.ScoutSupported = true
            self.ScoutUnit = false
            self.atkPri = {}
            self.CurrentPlatoonThreatAntiSurface = 0
            self.CurrentPlatoonThreatAntiNavy = 0
            self.CurrentPlatoonThreatAntiAir = 0
            self.MachineStarted = true
            self.threatTimeout = 0
            self.targetcandidates = {}
            StartACUSupportThreads(aiBrain, self)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    DecideWhatToDo = State {

        StateName = 'DecideWhatToDo',

        --- The platoon searches for a target
        ---@param self AIPlatoonACUSupportBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local acu = aiBrain.CDRUnit
            local acuValid = acu and not acu.Dead
            if not acuValid then
                self:LogDebug('ACU is dead or missing; venting support platoon to ZoneControlBehavior.')
                RUtils.VentToPlatoon(self, aiBrain, 'ZoneControlBehavior')
                return
            end
            local rangedAttack 
            local distToHomeSq = VDist2Sq(acu.CDRHome[1], acu.CDRHome[3], acu.Position[1], acu.Position[3])
            if aiBrain.BrainIntel.SuicideModeActive and aiBrain.BrainIntel.SuicideModeTarget and not aiBrain.BrainIntel.SuicideModeTarget.Dead then
                local suicideTarget = aiBrain.BrainIntel.SuicideModeTarget
                local enemyAcuPosition = suicideTarget:GetPosition()
                local rx = self.Pos[1] - enemyAcuPosition[1]
                local rz = self.Pos[3] - enemyAcuPosition[3]
                local enemyAcuDistance = rx * rx + rz * rz
                if NavUtils.CanPathTo(self.MovementLayer, self.Pos, enemyAcuPosition) then
                    if enemyAcuDistance > 6400 then
                        self.BuilderData = {
                            AttackTarget = suicideTarget,
                            Position = suicideTarget:GetPosition(),
                            CutOff = 400
                        }
                        if not self.BuilderData.Position then
                            --LOG('No self.BuilderData.Position in DecideWhatToDo suicide')
                        end
                        self.dest = self.BuilderData.Position
                        self:ChangeState(self.Navigating)
                        return
                    else
                        self.targetcandidates = {suicideTarget}
                        self:ChangeState(self.CombatLoop)
                        return
                    end
                end
            end
            local isAcuCohesive, unitsNearAcu, totalUnits, maxAcuDistSq, ratioNearAcu = false, 0, 0, 0, 0
            if acu and not acu.Dead and acu.Position then
                isAcuCohesive, unitsNearAcu, totalUnits, maxAcuDistSq, ratioNearAcu = StateUtils.GetPlatoonCohesionRNG(self, acu.Position, 2025, 0.70)
                --LOG('ACU Support platoon cohesion, platoon: ' .. self.PlatoonName)
                --LOG('isAcuCohesive: ' .. tostring(isAcuCohesive))
                --LOG('unitsNearAcu: ' .. tostring(unitsNearAcu))
                --LOG('totalUnits: ' .. tostring(totalUnits))
                --LOG('maxAcuDistSq: ' .. tostring(maxAcuDistSq))
                --LOG('ratioNearAcu: ' .. tostring(ratioNearAcu))
            end
            local distToAcuSq = maxAcuDistSq
            local testLocation = self.Pos
            if ratioNearAcu >= 0.70 and acu and not acu.Dead and acu.Position then
                testLocation = acu.Position
            end

            local threat=RUtils.GrabPosDangerRNG(aiBrain,testLocation,self.EnemyRadius, self.EnemyRadius, true, false, true, true)
            local friendlyThreat = threat.allySurface or 0
            --LOG('Friendly Threat '..tostring(threat.allySurface)..' platoon: ' .. self.PlatoonName)
            --LOG('Enemy Threat '..tostring(threat.enemySurface)..' platoon: ' .. self.PlatoonName)
            if ratioNearAcu < 0.70 and threat.allyACU and threat.allyACU > 0 then
                friendlyThreat = friendlyThreat - threat.allyACU
            end
            if threat.enemySurface > 0 and threat.enemyAir > 0 and self.CurrentPlatoonThreatAntiAir == 0 and threat.allyAir == 0 then
                --self:LogDebug(string.format('DecideWhatToDo we have no antiair threat and there are air units around'))
                local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos)
                local label = NavUtils.GetLabel('Land', self.Pos)
                aiBrain:PlatoonReinforcementRequestRNG(self, 'AntiAir', closestBase, label)
            end

            -- Get distance between ally ACU and closest enemy ACU
            local distAllyToEnemyAcuSq = nil
            if acu and not acu.Dead and acu.Position then
                local enemyAcu = StateUtils.GetClosestEnemyACU(aiBrain, acu.Position)
                if enemyAcu and not enemyAcu.Dead then
                    local enemyAcuPos = enemyAcu:GetPosition()
                    if enemyAcuPos then
                        local rx = acu.Position[1] - enemyAcuPos[1]
                        local rz = acu.Position[3] - enemyAcuPos[3]
                        distAllyToEnemyAcuSq = rx * rx + rz * rz
                    end
                end
            end

            local acuThreatened = (acu.CurrentEnemyThreat and acu.CurrentEnemyThreat > 2)

            local enemyAcuNearAcu = (distAllyToEnemyAcuSq and distAllyToEnemyAcuSq < 6400) -- 80^2
            --LOG('enemy acu near distance is '..tostring(distAllyToEnemyAcuSq))

            -- If our ACU is threatened or engaged with the enemy ACU, and we are not close to it,
            -- rush to support the ACU instead of evaluating local retreat or independent combat.
            if (acuThreatened or enemyAcuNearAcu) and (ratioNearAcu < 0.70) then
                if ratioNearAcu >= 0.60 and StateUtils.SimpleTarget(self, aiBrain, acu.Position) then
                    self:LogDebug(string.format('DecideWhatToDo ACU Threatened combat loop from acu pos'))
                    self:ChangeState(self.CombatLoop)
                    return
                end
                self:ChangeState(self.SupportACU)
                return
            end

            -- Filter out "phantom threat support" if the ally ACU is too far away to protect the platoon
            local friendlyThreat = threat.allySurface or 0
            if ratioNearAcu < 0.70 and threat.allyACU and threat.allyACU > 0 then
                friendlyThreat = friendlyThreat - threat.allyACU
            end

            local checkThreatRetreat = false
            if friendlyThreat > 0 and threat.enemySurface and threat.enemySurface > 0 then
                -- Bypass local retreat if we are near an endangered ACU that needs protection
                local protectAcu = (ratioNearAcu >= 0.70 or enemyAcuNearAcu) and (acu.Confidence < 3 or acuThreatened or acu.Retreat)
                if not protectAcu and (friendlyThreat * 1.0 < threat.enemySurface) then
                    checkThreatRetreat = true
                end
            end
            --LOG(string.format('[ACUSupport] ratioNearAcu: %s | acuThreat: %s | enemySurface: %s | friendlyThreat: %s | checkRetreat: %s', tostring(ratioNearAcu), tostring(acu and acu.CurrentEnemyThreat), tostring(threat.enemySurface), tostring(friendlyThreat), tostring(checkThreatRetreat)))

            if checkThreatRetreat then
                if threat.enemyStructure > 0 and threat.allyrange > threat.enemyrange and friendlyThreat*1.5 > (threat.enemySurface - threat.enemyStructure) then
                    rangedAttack = true
                else
                    --self:LogDebug(string.format('DecideWhatToDo high threat retreating threat is '..threat.enemySurface))
                    self.retreat=true
                    self:ChangeState(self.Retreating)
                    return
                end
            else
                --LOG('ACUSUPPORT: ACU is in caution')
                local cdrRange = acu.WeaponRange or 20
                local enemyMobileThreat = threat.enemySurface or 0
                local enemyStructureThreat = threat.enemyStructure or 0
                local outRanged = threat.enemyrange and cdrRange and (threat.enemyrange > cdrRange)

                if outRanged and enemyMobileThreat > 0 and (acu.Confidence < 3 or acu.Retreat or acuThreatened) then
                    -- Detect PD Trap: Do not charge if structure threat equals or exceeds mobile threat unless friendly force can crush both
                    local pdTrap = enemyStructureThreat > 0 and (enemyStructureThreat >= enemyMobileThreat) and (friendlyThreat < enemyStructureThreat * 1.5)

                    if not pdTrap then
                        if ratioNearAcu >= 0.60 and StateUtils.SimpleTarget(self, aiBrain, acu.Position) then
                            self:LogDebug(string.format('DecideWhatToDo Simple Target combat loop from acu pos'))
                            self:ChangeState(self.CombatLoop)
                            return
                        end
                    end
                end
                if threat.allyACU > 0 and threat.enemyStructure > 0 and not table.empty(threat.enemyStructureUnits) then
                    for _, v in threat.enemyStructureUnits do
                        if not v.Dead then
                            local structurePos = v:GetPosition()
                            local sx = self.Pos[1] - structurePos[1]
                            local sz = self.Pos[3] - structurePos[3]
                            local structureDistance = sx * sx + sz * sz
                            local acuDistance = 0
                            for _, c in threat.allyACUUnits do
                                if not c.Dead then
                                    local allyACUPos = c:GetPosition()
                                    local ax = structurePos[1] - allyACUPos[1]
                                    local az = structurePos[3] - allyACUPos[3]
                                    acuDistance = ax * ax + az * az
                                end
                            end
                            if structureDistance < acuDistance + 25 and friendlyThreat - threat.allyACU < threat.enemyStructure then
                                self.retreat=true
                                self:ChangeState(self.Retreating)
                                return
                            end
                        end
                    end
                end
                --LOG('ACUSUPPORT: we are not retreating')
                self.retreat=false
            end
            if (acu.Confidence < 3 or acu.Retreat) and distToHomeSq > 225 then
                self:ChangeState(self.SupportACU)
                return
            end

            -- Enemy ACU check: ensure we support the ally ACU rather than engaging independently if ally ACU is not in range
            if threat.enemyACU and threat.enemyACU > 0 and acu and not acu.Dead and acu.Position then
                local enemyAcuPos
                for _, v in threat.enemyACUUnits or {} do
                    if not v.Dead then
                        enemyAcuPos = v:GetPosition()
                        break
                    end
                end
                if enemyAcuPos then
                    local distAllyToEnemySq = VDist2Sq(acu.Position[1], acu.Position[3], enemyAcuPos[1], enemyAcuPos[3])
                    local allyAcuRange = StateUtils.GetUnitMaxWeaponRange(acu) or 35
                    if distAllyToEnemySq > (allyAcuRange * allyAcuRange) or (ratioNearAcu < 0.70) then
                        self:ChangeState(self.SupportACU)
                        return
                    end
                end
            end

            --LOG('ACUSUPPORT: ACU confidence is '..tostring(acu.Confidence))
            --LOG('ACUSUPPORT: Is ACU retreating '..tostring(acu.Retreat))
            --LOG('ACUSUPPORT: Is ACU caution '..tostring(acu.Caution))
            if self.BuilderData.AttackTarget and not IsDestroyed(self.BuilderData.AttackTarget) and not self.BuilderData.AttackTarget.Tractored then
                --LOG('ACUSUPPORT: we already have a previous target')
                local targetPos = self.BuilderData.AttackTarget:GetPosition()
                local ax = self.Pos[1] - targetPos[1]
                local az = self.Pos[3] - targetPos[3]
                if ax * ax + az * az < self.EnemyRadiusSq then
                    self:LogDebug(string.format('DecideWhatToDo previous target combatloop'))
                    self.targetcandidates = {self.BuilderData.AttackTarget}
                    self:ChangeState(self.CombatLoop)
                    return
                end
            end
            local target
            local targetCheckPos = acu.Position or self.Pos
            if StateUtils.SimpleTarget(self,aiBrain, targetCheckPos) then
                if ratioNearAcu < 0.60 then
                    self:LogDebug(string.format('DecideWhatToDo units fragmented (ratio %.2f), supporting ACU instead of attacking', ratioNearAcu))
                    self:ChangeState(self.SupportACU)
                    return
                end
                if rangedAttack then
                    --LOG('ACUSUPPORT: we are attempting ranged attack')
                    self:LogDebug(string.format('DecideWhatToDo Ranged Attack combat loop from targetCheckPos'))
                    self:ChangeState(self.RangedCombatLoop)
                    return
                else
                    self:LogDebug(string.format('DecideWhatToDo Simple Target combat loop from targetCheckPos'))
                    self:ChangeState(self.CombatLoop)
                    return
                end
            end
            
            if acu.Confidence > 3.5 and not acu.Dead and distToHomeSq < 14400 and acu.CurrentEnemyThreat < 5 then
                self:LogDebug(string.format('Request to vent platoon: ACU is safe at home base.'))
                RUtils.VentToPlatoon(self, aiBrain, 'ZoneControlBehavior')
                return
            end
            if acu.Retreat and acu.CurrentEnemyThreat < 2 then
                --RNGLOG('CDR is not in danger and retreating, vent')
                self:LogDebug(string.format('Request to vent platoon due to retreating acu and low enemy threat'))
                RUtils.VentToPlatoon(self, aiBrain, 'ZoneControlBehavior')
                return
            end
            if acu.CurrentEnemyThreat < 5 and acu.CurrentFriendlyThreat > 15 then
                --RNGLOG('CDR is not in danger, threatTimeout increased')
                self.threatTimeout = self.threatTimeout + 1
                if self.threatTimeout > 10 then
                    self:LogDebug(string.format('Request to vent platoon due to low enemy threat and high friendly threat'))
                    RUtils.VentToPlatoon(self, aiBrain, 'ZoneControlBehavior')
                    return
                end
            end
            if self.MovementLayer == 'Land' and RUtils.PositionOnWater(acu.Position[1], acu.Position[3]) then
                self:LogDebug(string.format('Request to vent platoon just to acu in water'))
                RUtils.VentToPlatoon(self, aiBrain, 'LandAssaultBehavior')
                return
            end
            if acu.Position and NavUtils.CanPathTo(self.MovementLayer, self.Pos, acu.Position) then
                --LOG('ACUSUPPORT: we are moving to the acu')
                local rx = self.Pos[1] - acu.Position[1]
                local rz = self.Pos[3] - acu.Position[3]
                local acuDistance = rx * rx + rz * rz
                if acuDistance > 14400 then
                    self.BuilderData = {
                        Position = acu.Position,
                        CutOff = 25,
                    }
                    self.dest = self.BuilderData.Position
                    self:ChangeState(self.Navigating)
                    return
                else
                    self:ChangeState(self.SupportACU)
                    return
                end
            end
            coroutine.yield(25)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    CombatLoop = State {

        StateName = 'CombatLoop',

        --- The platoon searches for a target
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local units=GetPlatoonUnits(self)
            if not aiBrain.BrainIntel.SuicideModeActive then
                for i = table.getn(self.targetcandidates), 1, -1 do
                    local unit = self.targetcandidates[i]
                    if unit and not unit.Dead and not unit['rngdata'].machineworth then
                        if not unit['rngdata'] then
                            unit['rngdata'] = {}
                        end
                        local unitData = unit['rngdata']
                        local unithealth = StateUtils.GetTrueHealth(unit, true)
                        unitData.machinevalue = unit.Blueprint.Economy.BuildCostMass/unithealth
                        unitData.machineworth = unitData.machinevalue/unithealth
                    end
                    if not unit or unit.Dead then 
                        --RNGLOG('Unit with no machineworth is '..unit.UnitId) 
                        table.remove(self.targetcandidates, i) 
                    end
                end
            end
            local combatWait = 30
            if self.Raid then
                combatWait = 15
            end
            local target
            local approxThreat
            local targetPos
            local maxEnemyDirectIndirectRange
            local maxEnemyDirectIndirectRangeDistance
            local friendlyAcuPos = aiBrain.CDRUnit and not aiBrain.CDRUnit.Dead and aiBrain.CDRUnit.Position
            for _,v in units do
                if v and not v.Dead then
                    local unitPos = v:GetPosition()
                    local unitRange = v['rngdata'].MaxWeaponRange
                    local unitRole = v['rngdata'].Role
                    local closestTargetRange
                    local closestTarget
                    local closestRoleTarget
                    if aiBrain.BrainIntel.SuicideModeActive and not IsDestroyed(aiBrain.BrainIntel.SuicideModeTarget) then
                        target = aiBrain.BrainIntel.SuicideModeTarget
                    else
                        for l, m in self.targetcandidates do
                            if m and not m.Dead then
                                local enemyPos = m:GetPosition()
                                local rx = unitPos[1] - enemyPos[1]
                                local rz = unitPos[3] - enemyPos[3]
                                local tmpDistance = rx * rx + rz * rz
                                local candidateWeaponRange = m['rngdata'].MaxWeaponRange or 0
                                candidateWeaponRange = candidateWeaponRange * candidateWeaponRange
                                if not closestTargetRange then
                                    closestTargetRange = candidateWeaponRange
                                end
                                if tmpDistance < candidateWeaponRange then
                                    if not maxEnemyDirectIndirectRange or candidateWeaponRange > maxEnemyDirectIndirectRange then
                                        maxEnemyDirectIndirectRange = candidateWeaponRange
                                        maxEnemyDirectIndirectRangeDistance = tmpDistance
                                    elseif candidateWeaponRange == maxEnemyDirectIndirectRange and tmpDistance < maxEnemyDirectIndirectRangeDistance then
                                        maxEnemyDirectIndirectRangeDistance = tmpDistance
                                    end
                                end
                                local immediateThreat = tmpDistance < candidateWeaponRange
                                if unitRole == 'Bruiser' or unitRole == 'Heavy' then
                                    tmpDistance = tmpDistance*m['rngdata'].machineworth
                                end
                                if unitRole == 'Silo' or unitRole == 'Artillery' or unitRole == 'Sniper' then
                                    if m['rngdata'].TargetType then
                                        local targetType = m['rngdata'].TargetType
                                        if targetType == 'Shield' or targetType == 'Defense' then
                                            if not closestRoleTarget or (tmpDistance < closestRoleTarget and tmpDistance > maxEnemyDirectIndirectRangeDistance) then
                                                --LOG('We have selected a shield or defense structure to strike')
                                                target = m
                                                closestRoleTarget = tmpDistance
                                            end
                                        elseif targetType == 'EconomyStructure' then
                                            if not closestRoleTarget or (tmpDistance < closestRoleTarget and tmpDistance > maxEnemyDirectIndirectRangeDistance) then
                                                --LOG('We have selected an economy structure to strike')
                                                target = m
                                                closestRoleTarget = tmpDistance
                                            end
                                        else
                                            if not closestRoleTarget or (tmpDistance < closestRoleTarget and tmpDistance > maxEnemyDirectIndirectRangeDistance) then
                                                --LOG('We have selected another structure to strike')
                                                target = m
                                                closestRoleTarget = tmpDistance
                                            end
                                        end
                                    elseif not closestRoleTarget and (not closestTarget or tmpDistance < closestTarget) or tmpDistance < candidateWeaponRange then
                                        target = m
                                        closestTarget = tmpDistance
                                    end
                                end
                                if immediateThreat and (not closestTarget or tmpDistance < closestTarget) then
                                    --LOG('Immediate threat detected within enemy weapon range!')
                                    --LOG('Distance '..tostring(tmpDistance))
                                    --LOG('Candidate weapon range '..tostring(candidateWeaponRange))
                                    target = m
                                    closestTarget = tmpDistance
                                end

                                if not closestTarget or tmpDistance < closestTarget then
                                    target = m
                                    closestTarget = tmpDistance
                                end
                            end
                        end
                    end
                    if target then
                        local skipKite = false
                        local targetRange = StateUtils.GetUnitMaxWeaponRange(target) or 10
                        targetPos = target:GetPosition()
                        local targetCats = target.Blueprint.CategoriesHash
                        if not approxThreat then
                            approxThreat=RUtils.GrabPosDangerRNG(aiBrain,unitPos,self.EnemyRadius * 0.7,self.EnemyRadius, true, false, false, true)
                        end
                        if (unitRole ~= 'Sniper' and unitRole ~= 'Silo' and unitRole ~= 'Scout' and unitRole ~= 'Artillery') and closestTarget>(unitRange*unitRange+400)*(unitRange*unitRange+400) then
                            if aiBrain.BrainIntel.SuicideModeActive or approxThreat.allySurface and approxThreat.enemySurface and approxThreat.allySurface > ( approxThreat.enemyStructure + approxThreat.enemySurface ) and not self.Raid then
                                IssueClearCommands({v}) 
                                if unitRole == 'Shield' and closestTarget then
                                    --LOG('UnitRole is Shield')
                                    local shieldPos = StateUtils.GetBestPlatoonShieldPos(units, v, unitPos, target) or RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - (self['rngdata'].MaxDirectFireRange or self['rngdata'].MaxPlatoonWeaponRange) + 4})
                                    StateUtils.IssueNavigationMove(v, shieldPos)
                                    --aiBrain:ForkThread(RUtils.DrawCircleAtPosition, shieldPos)
                                elseif unitRole == 'Stealth' and closestTarget then
                                    local movePos = RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - self['rngdata'].MaxPlatoonWeaponRange})
                                    StateUtils.IssueNavigationMove(v, movePos)
                                else
                                    local pocketPosition = nil
                                    if targetCats.COMMAND and friendlyAcuPos and not aiBrain.BrainIntel.SuicideModeActive then
                                        local cdrUnit = aiBrain.CDRUnit
                                        local cdrWeaponRange = cdrUnit.WeaponRange or 20
                                        cdrWeaponRange = cdrWeaponRange * cdrWeaponRange
                                        local friendlyThreat = cdrUnit.CurrentFriendlyThreat or 0
                                        local enemyThreat = (cdrUnit.CurrentEnemyThreat or 0) + (cdrUnit.CurrentEnemyDefenseThreat or 0)
                                        
                                        -- Only break pocket if we have overwhelming local force (> 3.5x) to secure the kill safely
                                        local isOverwhelmingSuperiority = friendlyThreat > (enemyThreat * 3.5)
                                        if not isOverwhelmingSuperiority or cdrUnit.Retreating then
                                            pocketPosition = StateUtils.GetEscortPocketPosition(v:GetEntityId(), unitPos, friendlyAcuPos, targetPos, cdrWeaponRange)
                                        end
                                    end
                                    if pocketPosition then
                                        StateUtils.IssueNavigationMove(v, pocketPosition)
                                    else
                                        IssueAggressiveMove({v}, targetPos)
                                    end
                                end
                                continue
                            end
                        end
                        if unitRole == 'Artillery' or unitRole == 'Silo' or unitRole == 'Sniper' then
                            if targetCats.DIRECTFIRE and targetCats.STRUCTURE and targetCats.DEFENSE then
                                if unitRange > targetRange and closestTarget > unitRange * unitRange + 25  then
                                    skipKite = true
                                    if not v:IsUnitState("Attacking") then
                                        IssueClearCommands({v})
                                        IssueAttack({v}, target)
                                    end
                                end
                            end
                        end
                        if not skipKite then
                            if approxThreat.allySurface and approxThreat.enemySurface and approxThreat.allySurface > ( approxThreat.enemyStructure + approxThreat.enemySurface )*1.5 and not targetCats.INDIRECTFIRE and targetCats.MOBILE and unitRange <= targetRange then
                                IssueClearCommands({v})
                                if unitRole == 'Shield' and closestTarget then
                                    --LOG('UnitRole is Shield')
                                    local shieldPos = StateUtils.GetBestPlatoonShieldPos(units, v, unitPos, target) or RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - (self['rngdata'].MaxDirectFireRange or self['rngdata'].MaxPlatoonWeaponRange) + 4})
                                    StateUtils.IssueNavigationMove(v, shieldPos)
                                    --aiBrain:ForkThread(RUtils.DrawCircleAtPosition, shieldPos)
                                elseif unitRole == 'Scout' and closestTarget then
                                    --LOG("land combat scout trying to get into intelrange")
                                    local movePos = RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - (self['rngdata'].IntelRange or self['rngdata'].MaxPlatoonWeaponRange) })
                                    StateUtils.IssueNavigationMove(v, movePos)
                                elseif unitRole == 'Stealth' and closestTarget then
                                    local movePos = RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - self['rngdata'].MaxPlatoonWeaponRange})
                                    StateUtils.IssueNavigationMove(v, movePos)
                                else
                                    local pocketPosition = nil
                                    if targetCats.COMMAND and friendlyAcuPos and not aiBrain.BrainIntel.SuicideModeActive then
                                        local cdrUnit = aiBrain.CDRUnit
                                        local cdrWeaponRange = cdrUnit.WeaponRange or 20
                                        cdrWeaponRange = cdrWeaponRange * cdrWeaponRange
                                        local friendlyThreat = cdrUnit.CurrentFriendlyThreat or 0
                                        local enemyThreat = (cdrUnit.CurrentEnemyThreat or 0) + (cdrUnit.CurrentEnemyDefenseThreat or 0)
                                        
                                        -- Only break pocket if we have overwhelming local force (> 3.5x) to secure the kill safely
                                        local isOverwhelmingSuperiority = friendlyThreat > (enemyThreat * 3.5)
                                        
                                        if not isOverwhelmingSuperiority or cdrUnit.Retreating then
                                            pocketPosition = StateUtils.GetEscortPocketPosition(v:GetEntityId(), unitPos, friendlyAcuPos, targetPos, cdrWeaponRange)
                                        end
                                    end
                                    if pocketPosition then
                                        StateUtils.IssueNavigationMove(v, pocketPosition)
                                    else
                                        IssueAggressiveMove({v}, targetPos)
                                    end
                                end
                            elseif unitRole == 'Shield' and closestTarget then
                                --LOG('UnitRole is Shield')
                                local shieldPos = StateUtils.GetBestPlatoonShieldPos(units, v, unitPos, target) or RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - (self['rngdata'].MaxDirectFireRange or self['rngdata'].MaxPlatoonWeaponRange) + 4})
                                StateUtils.IssueNavigationMove(v, shieldPos)
                            else
                                StateUtils.VariableKite(self,v,target)
                            end
                        else
                            if unitRole == 'Shield' and closestTarget then
                                --LOG('UnitRole is Shield')
                                local shieldPos = StateUtils.GetBestPlatoonShieldPos(units, v, unitPos, target) or RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - (self['rngdata'].MaxDirectFireRange or self['rngdata'].MaxPlatoonWeaponRange) + 4})
                                StateUtils.IssueNavigationMove(v, shieldPos)
                                --aiBrain:ForkThread(RUtils.DrawCircleAtPosition, shieldPos)
                            elseif unitRole == 'Stealth' and closestTarget then
                                local movePos = RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - self['rngdata'].MaxPlatoonWeaponRange})
                                StateUtils.IssueNavigationMove(v, movePos)
                            elseif unitRole == 'Scout' and closestTarget then
                                local movePos = RUtils.lerpy(unitPos, targetPos, {closestTarget, closestTarget - (self['rngdata'].IntelRange or self['rngdata'].MaxPlatoonWeaponRange) })
                                StateUtils.IssueNavigationMove(v, movePos)
                            end
                        end
                    end
                end
            end
            if target and not target.Dead and targetPos and aiBrain:CheckBlockingTerrain(self.Pos, targetPos, 'none') then
                for _, v in units do
                    if not v.Dead and v['rngdata'].Role ~= 'Artillery' and v['rngdata'].Role ~= 'Silo' and v['rngdata'].Role ~= 'Sniper' and v['rngdata'].Role ~= 'Shield' then
                        StateUtils.IssueNavigationMove(v, targetPos)
                    end
                end
            end
            coroutine.yield(combatWait)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    SupportACU = State {

        StateName = 'SupportACU',

        --- The platoon searches for a target
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local acuUnit = aiBrain.CDRUnit
            local platUnits=GetPlatoonUnits(self)
            if not self.Pos or not self.Pos[1] then
                self:ChangeState(self.WaitForPos)
                return
            end
            local ax = self.Pos[1] - acuUnit.Position[1]
            local az = self.Pos[3] - acuUnit.Position[3]
            local acuDistance = ax * ax + az * az
            if acuUnit.Active and acuDistance > 1600 then
                --LOG('ACU Active and acuDistance greater than 1600')
                --self:LogDebug(string.format('ACU Support ACU is active and further than 1600 units'))
                self.MoveToPosition = StateUtils.GetSupportPosition(aiBrain, self)
                if not self.MoveToPosition then
                    self.MoveToPosition = RUtils.AvoidLocation(acuUnit.Position, self.Pos, 15)
                end
                for _, unit in platUnits do
                    if unit and not IsDestroyed(unit) then
                        --RNGLOG('Distance to support position is '..VDist3Sq(self.MoveToPosition, unit:GetPosition()))
                        --RNGLOG('Unit is too far and not moving, clearning and moving')
                        IssueClearCommands({unit})
                        IssueMove({unit},self.MoveToPosition)
                    end
                end
                --LOG('Support moving to position '..tostring(repr(self.MoveToPosition)))
                coroutine.yield(40)
                --RNGLOG('Support waiting after move command')
                ax = self.Pos[1] - acuUnit.Position[1]
                az = self.Pos[3] - acuUnit.Position[3]
                acuDistance = ax * ax + az * az
                if aiBrain.BrainIntel.SuicideModeActive then
                    if aiBrain.BrainIntel.SuicideModeTarget and not aiBrain.BrainIntel.SuicideModeTarget.Dead then
                        self:ChangeState(self.DecideWhatToDo)
                        return
                    end
                end
            end
            local target
            if not target or target.Dead then
                --LOG('No target, looking for one around acu')
                local targetTable, acuUnit = RUtils.AIFindBrainTargetInACURangeRNG(aiBrain, acuUnit.Position, self, 'Attack', 80, self.atkPri, self.CurrentPlatoonThreat, true)
                if targetTable.Attack.Unit then
                    target = targetTable.Attack.Unit
                elseif targetTable.Artillery.Unit then
                    target = targetTable.Artillery.Unit
                end
                if acuUnit then
                    target = acuUnit
                end
                if target then
                    table.insert(self.targetcandidates, target)
                end
            end
            -- Big chunk of micro code for stuff.
            if target and not IsDestroyed(target) then
                --LOG('Have a target from the ACU')
                local targetPosition = target:GetPosition()
                local targetRange = RUtils.GetTargetRange(target) or 30
                targetRange = targetRange * targetRange + 5
                local targetDistance = VDist2Sq(targetPosition[1], targetPosition[3], acuUnit.Position[1], acuUnit.Position[3])
                --LOG('Target distance is '..VDist2Sq(targetPosition[1], targetPosition[3], acuUnit.Position[1], acuUnit.Position[3]))
                if targetDistance < math.max(targetRange, 1225) and targetRange <= 2500 then
                    if not NavUtils.CanPathTo(self.MovementLayer, self.Pos, targetPosition) then 
                        --self:LogDebug(string.format('Request to vent platoon as we cant path to them'))
                        RUtils.VentToPlatoon(self, aiBrain, 'LandAssaultBehavior')
                        coroutine.yield(20)
                        self:LogDebug(string.format('We have been asked to vent so I should be disbanded'))
                        return
                    end
                    if not self.Pos then
                        self:LogDebug(string.format('2 No self.Pos so we will exit, platoon count at the time was '..tostring(table.getn(platUnits))))
                        --LOG('Current platoon unit count '..tostring(table.getn(self:GetPlatoonUnits())))
                        return
                    end 
                    IssueClearCommands(GetPlatoonUnits(self))
                    if self.ScoutUnit and (not self.ScoutUnit.Dead) then
                        --RNGLOG('Scout unit using told to move')
                        IssueClearCommands({self.ScoutUnit})
                        IssueMove({self.ScoutUnit}, GetPlatoonPosition(self))
                    end
                    --RNGLOG('Do micro stuff')
                    while PlatoonExists(aiBrain, self) do
                        --LOG('Start platoonexist loop')
                        coroutine.yield(1)
                        self.CurrentPlatoonThreat = self:CalculatePlatoonThreatAroundPosition('Surface', categories.MOBILE * categories.LAND, self.Pos, 25)
                        --LOG('Current ACU Support platoon threat is '..self.CurrentPlatoonThreat)
                        self.MoveToPosition = targetPosition
                        local attackSquad = self:GetSquadUnits('Attack')
                        local artillerySquad = self:GetSquadUnits('Artillery')
                        local snipeAttempt = false
                        local acuFocus = false
                        local retreatTrigger = 0
                        local retreatTimeout = 0
                        local holdBack = false
                        if target and not IsDestroyed(target) then
                            --LOG('ACU Support has target and will attack')
                            if target and target.Blueprint.CategoriesHash.COMMAND then
                                local possibleTarget, _, index = RUtils.CheckACUSnipe(aiBrain, 'Land')
                                if possibleTarget and target:GetAIBrain():GetArmyIndex() == index then
                                    snipeAttempt = true
                                end
                            end
                            if not snipeAttempt and aiBrain.BrainIntel.SuicideModeActive and target.Blueprint.CategoriesHash.COMMAND then
                                snipeAttempt = true
                            end
                            targetPosition = target:GetPosition()
                            local enemyUnitThreat = StateUtils.GetThreatAroundTarget(self, aiBrain, targetPosition)
                            --LOG('EnemyUnitThreat '..enemyUnitThreat)
                            --LOG('CurrentPlatoonThreat '..self.CurrentPlatoonThreat)
                            if enemyUnitThreat > self.CurrentPlatoonThreat then
                                holdBack = true
                            end
                            local targetRange = RUtils.GetTargetRange(target) or 30
                            targetRange = targetRange + 5
                            if VDist2Sq(targetPosition[1], targetPosition[3], acuUnit.Position[1], acuUnit.Position[3]) > 2500 and targetRange <= 50 then
                                if acuFocus then
                                    for _,unit in GetPlatoonUnits(self) do
                                        RUtils.SetAcuSnipeMode(unit)
                                    end
                                end
                                break
                            end
                            local microCap = 50
                            --LOG('Performing attack squad micro')
                            if attackSquad then
                                for _, unit in attackSquad do
                                    microCap = microCap - 1
                                    if microCap <= 0 then break end
                                    if unit.Dead then continue end
                                    if not unit['rngdata'].MaxWeaponRange then
                                        coroutine.yield(1)
                                        continue
                                    end
                                    if snipeAttempt or (target and target.Blueprint.CategoriesHash.COMMAND and (target:GetHealth() - acuUnit.Health > 3250) and self.CurrentPlatoonThreat > 15) 
                                        or (acuUnit.Caution and acuUnit.Health < 9000 and target and target.Blueprint.CategoriesHash.COMMAND) then
                                        acuFocus = true
                                        IssueClearCommands({unit})
                                        RUtils.SetAcuSnipeMode(unit, true)
                                        IssueMove({unit},targetPosition)
                                        coroutine.yield(15)
                                    elseif acuUnit.Caution and acuUnit.Health < 4600 and acuUnit.target then
                                        IssueClearCommands({unit})
                                        IssueMove({unit},targetPosition)
                                        coroutine.yield(15)
                                    elseif holdBack and (acuUnit.Health > 6500 or acuUnit.CurrentEnemyInnerCircle < 3) then
                                        MaintainSafeDistance(self,unit,target)
                                    else
                                        retreatTrigger = StateUtils.VariableKite(self,unit,target)
                                    end
                                end
                            end
                            if artillerySquad then
                                local targetStructure
                                if targetTable.Artillery.Unit then
                                end
                                if targetTable.Artillery.Unit and targetTable.Artillery.Distance < (self['rngdata'].MaxPlatoonWeaponRange * self['rngdata'].MaxPlatoonWeaponRange) and not IsDestroyed(targetTable.Artillery.Unit) then
                                    targetStructure = targetTable.Artillery.Unit
                                end
                                for _, unit in artillerySquad do
                                    microCap = microCap - 1
                                    if microCap <= 0 then break end
                                    if unit.Dead then continue end
                                    if not unit['rngdata'].MaxWeaponRange then
                                        coroutine.yield(1)
                                        continue
                                    end
                                    if snipeAttempt then
                                        IssueClearCommands({unit})
                                        IssueAttack({unit},target)
                                        coroutine.yield(15)
                                    elseif targetStructure then
                                        IssueAttack({unit},targetStructure)
                                    elseif aiBrain.CDRUnit.Caution and aiBrain.CDRUnit.Health < 4600 and aiBrain.CDRUnit.target then
                                        IssueClearCommands({unit})
                                        IssueAttack({unit},target)
                                        coroutine.yield(15)
                                    elseif holdBack and aiBrain.CDRUnit.Health > 6500 then
                                        MaintainSafeDistance(self,unit,target, true)
                                    else
                                        retreatTrigger = StateUtils.VariableKite(self,unit,target)
                                    end
                                end
                            end
                        else
                            --LOG('No longer target or target.Dead')
                            if acuFocus then
                                for _,unit in GetPlatoonUnits(self) do
                                    RUtils.SetAcuSnipeMode(unit)
                                end
                            end
                            self.MoveToPosition = GetSupportPosition(aiBrain)
                            --LOG('MoveToPosition is '..tostring(repr(self.MoveToPosition)))
                            
                            if self.MoveToPosition then
                                if VDist3Sq(self.Pos,self.MoveToPosition) > 25 then
                                    IssueClearCommands(GetPlatoonUnits(self))
                                    self:MoveToLocation(self.MoveToPosition, false)
                                end
                            else
                                self.MoveToPosition = RUtils.AvoidLocation(aiBrain.CDRUnit.Position, self.Pos, 15)
                                if VDist3Sq(self.Pos,self.MoveToPosition) > 25 then
                                    IssueClearCommands(GetPlatoonUnits(self))
                                    self:MoveToLocation(self.MoveToPosition, false)
                                end
                            end
                            coroutine.yield(30)
                            break
                        end
                        if retreatTrigger > 5 then
                            retreatTimeout = retreatTimeout + 1
                        end
                        coroutine.yield(15)
                        if retreatTimeout > 3 then
                            --RNGLOG('retreatTimeout > 3 platoon stopped chasing unit')
                            break
                        end
                    end
                else
                    --LOG('Target is too far from acu')
                    local attackSquad = self:GetSquadUnits('Attack')
                    local artillerySquad = self:GetSquadUnits('Artillery')
                    self.MoveToPosition = GetSupportPosition(aiBrain)
                    if not self.MoveToPosition then
                        self.MoveToPosition = RUtils.AvoidLocation(aiBrain.CDRUnit.Position, self.Pos, 15)
                    end
                    if artillerySquad and targetTable.Artillery.Unit and targetTable.Artillery.Distance < (self['rngdata'].MaxPlatoonWeaponRange * self['rngdata'].MaxPlatoonWeaponRange) and not IsDestroyed(targetTable.Artillery.Unit) then
                        local targetStructure
                        local microCap = 50
                        targetStructure = targetTable.Artillery.Unit
                        for _, unit in artillerySquad do
                            microCap = microCap - 1
                            if microCap <= 0 then break end
                            if unit.Dead then continue end
                            if not unit['rngdata'].MaxWeaponRange then
                                coroutine.yield(1)
                                continue
                            end
                            if targetStructure then
                                IssueClearCommands({unit})
                                IssueAttack({unit},targetStructure)
                            else
                                IssueClearCommands({unit})
                                IssueMove({unit},self.MoveToPosition)
                            end
                        end
                        if attackSquad then
                            for _, unit in attackSquad do
                                microCap = microCap - 1
                                if microCap <= 0 then break end
                                if unit.Dead then continue end
                                if not unit['rngdata'].MaxWeaponRange then
                                    coroutine.yield(1)
                                    continue
                                end
                                IssueClearCommands({unit})
                                IssueMove({unit},self.MoveToPosition)
                            end
                        end
                    elseif VDist3Sq(self.MoveToPosition,self.Pos) > 25 then
                        for _, unit in GetPlatoonUnits(self) do
                            if unit and not IsDestroyed(unit) then
                                IssueClearCommands({unit})
                                IssueMove({unit},self.MoveToPosition)
                            end
                        end
                    end
                end
                --RNGLOG('Target kite has completed')
            else
                --LOG('No Target Found')
                self.MoveToPosition = StateUtils.GetSupportPosition(aiBrain, self)
                if not self.MoveToPosition then
                    self.MoveToPosition = RUtils.AvoidLocation(acuUnit.Position, self.Pos, 15)
                end
                for _, unit in platUnits do
                    if unit and not IsDestroyed(unit) then
                        --RNGLOG('Distance to support position is '..VDist3Sq(self.MoveToPosition, unit:GetPosition()))
                        --RNGLOG('Unit is too far and not moving, clearning and moving')
                        IssueClearCommands({unit})
                        IssueMove({unit},self.MoveToPosition)
                    end
                end
            end
            coroutine.yield(30)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    RangedCombatLoop = State {

        StateName = 'RangedCombatLoop',

        --- The platoon searches for a target
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local units=GetPlatoonUnits(self)
            if not aiBrain.BrainIntel.SuicideModeActive then
                for i = table.getn(self.targetcandidates), 1, -1 do
                    local unit = self.targetcandidates[i]
                    if unit and not unit.Dead and not unit['rngdata'].machineworth then
                        if not unit['rngdata'] then
                            unit['rngdata'] = {}
                        end
                        local unitData = unit['rngdata']
                        local unithealth = StateUtils.GetTrueHealth(unit, true)
                        unitData.machinevalue = unit.Blueprint.Economy.BuildCostMass/unithealth
                        unitData.machineworth = unitData.machinevalue/unithealth
                    end
                    if not unit or unit.Dead then 
                        --RNGLOG('Unit with no machineworth is '..unit.UnitId) 
                        table.remove(self.targetcandidates, i) 
                    end
                end
            end
            local target
            local closestTarget
            local targetPos
            for _,v in units do
                if v and not v.Dead then
                    local unitPos = v:GetPosition()
                    local unitRange = v['rngdata'].MaxWeaponRange
                    local unitRole = v['rngdata'].Role
                    if aiBrain.BrainIntel.SuicideModeActive and not IsDestroyed(aiBrain.BrainIntel.SuicideModeTarget) then
                        target = aiBrain.BrainIntel.SuicideModeTarget
                    else
                        for l, m in self.targetcandidates do
                            if m and not m.Dead then
                                local enemyPos = m:GetPosition()
                                local rx = unitPos[1] - enemyPos[1]
                                local rz = unitPos[3] - enemyPos[3]
                                local tmpDistance = rx * rx + rz * rz
                                local targetCandidateCat = m.Blueprint.CategoriesHash
                                if (targetCandidateCat.DIRECTFIRE and targetCandidateCat.STRUCTURE and targetCandidateCat.DEFENSE and tmpDistance < unitRange * unitRange) then
                                    target = m
                                    closestTarget = tmpDistance
                                    break
                                end
                                if not closestTarget or tmpDistance < closestTarget then
                                    target = m
                                    closestTarget = tmpDistance
                                end
                            end
                        end
                    end
                    if target then
                        local skipKite = false
                        local targetRange = StateUtils.GetUnitMaxWeaponRange(target) or 10
                        targetPos = target:GetPosition()
                        local targetCats = target.Blueprint.CategoriesHash
                        if unitRole == 'Artillery' or unitRole == 'Silo' or unitRole == 'Sniper' then
                            if targetCats.DIRECTFIRE and targetCats.STRUCTURE and targetCats.DEFENSE then
                                if unitRange > targetRange and closestTarget > unitRange * unitRange then
                                    skipKite = true
                                    if not v:IsUnitState("Attacking") then
                                        IssueClearCommands({v})
                                        IssueAttack({v}, target)
                                    end
                                end
                            end
                        end
                        if not skipKite then
                            StateUtils.VariableKite(self,v,target, true)
                        end
                    end
                end
            end
            if target and not target.Dead and targetPos and aiBrain:CheckBlockingTerrain(self.Pos, targetPos, 'none') then
                IssueMove(units, targetPos)
            end
            coroutine.yield(30)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Retreating = State {

        StateName = "Retreating",

        --- The platoon retreats from a threat
        ---@param self AIPlatoonACUSupportBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local location = false
            local avoidTargetPos
            local target = StateUtils.GetClosestUnitRNG(aiBrain, self, self.Pos, (categories.MOBILE + categories.STRUCTURE) * (categories.DIRECTFIRE + categories.INDIRECTFIRE),false,  false, 128, 'Enemy')
            local zoneRetreat
            if target and not target.Dead then
                local targetRange = StateUtils.GetUnitMaxWeaponRange(target) or 10
                local minTargetRange
                if targetRange then
                    minTargetRange = targetRange + 10
                end
                local avoidRange = math.max(minTargetRange or 60)
                local targetPos = target:GetPosition()
                avoidTargetPos = targetPos
                IssueClearCommands(GetPlatoonUnits(self))
                local rx = self.Pos[1] - targetPos[1]
                local rz = self.Pos[3] - targetPos[3]
                if rx * rx + rz * rz < targetRange * targetRange then
                    self:MoveToLocation(RUtils.AvoidLocation(targetPos, self.Pos, avoidRange), false)
                else
                    local targetCats = target.Blueprint.CategoriesHash
                    local attackStructure = false
                    local platUnits = self:GetPlatoonUnits()
                    if targetCats.STRUCTURE and targetCats.DEFENSE then
                        if targetRange < self['rngdata'].MaxPlatoonWeaponRange then
                            attackStructure = true
                            for _, v in platUnits do
                                if v['rngdata'].Role == 'Artillery' or v['rngdata'].Role == 'Silo' and not v:IsUnitState("Attacking") then
                                    IssueClearCommands({v})
                                    IssueAttack({v},target)
                                end
                            end
                        end
                    end
                    zoneRetreat = IntelManagerRNG.GetIntelManager(aiBrain):GetClosestZone(aiBrain, self, false, targetPos, true)
                    if attackStructure then
                        --self:LogDebug(string.format('Non Artillery retreating'))
                        for _, v in platUnits do
                            if v['rngdata'].Role ~= 'Artillery' and v['rngdata'].Role ~= 'Silo' then
                                if zoneRetreat then
                                    IssueMove({v}, aiBrain.Zones.Land.zones[zoneRetreat].pos)
                                else
                                    IssueMove({v}, aiBrain.Zones.Land.zones[zoneRetreat].pos)
                                end
                            end
                        end
                    else
                        if zoneRetreat then
                            --self:LogDebug(string.format('Performing zone retreat to '..tostring(aiBrain.Zones.Land.zones[zoneRetreat].pos[1])..' : '..tostring(aiBrain.Zones.Land.zones[zoneRetreat].pos[3])))
                            self:MoveToLocation(aiBrain.Zones.Land.zones[zoneRetreat].pos, false)
                        else
                            self:MoveToLocation(self.Home, false)
                        end
                    end
                end
                coroutine.yield(40)
            end
            if not zoneRetreat then
                if aiBrain.GridPresence:GetInferredStatus(self.Pos) == 'Hostile' then
                    zoneRetreat = IntelManagerRNG.GetIntelManager(aiBrain):GetClosestZone(aiBrain, self, false, avoidTargetPos, true)
                else
                    zoneRetreat = IntelManagerRNG.GetIntelManager(aiBrain):GetClosestZone(aiBrain, self, false, false, true)
                end
            end
            local location = aiBrain.Zones.Land.zones[zoneRetreat].pos
            if (not location) then
                local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos)
                if closestBase then
                    --LOG('base only Closest base is '..closestBase)
                    location = aiBrain.BuilderManagers[closestBase].Position
                end
            end
            StateUtils.MergeWithNearbyPlatoonsRNG(self, 'LandMergeStateMachine', 80, 35, false)
            self.retreat = true
            self.BuilderData = {
                Position = location,
                CutOff = 400,
            }
            if not self.BuilderData.Position then
                --LOG('No self.BuilderData.Position in retreat')
            end
            self.dest = self.BuilderData.Position
            self:ChangeState(self.Navigating)
            return
        end,
    },

    Transporting = State {

        StateName = 'Transporting',

        --- The platoon avoids danger or attempts to reclaim if they are too close to avoid
        ---@param self AIPlatoonAdaptiveReclaimBehavior
        Main = function(self)
            --LOG('ACUSupport trying to use transport')
            local brain = self:GetBrain()
            local builderData = self.BuilderData
            if not builderData.Position then
                WARN('No position passed to ACUSupport')
                self:ChangeState(self.DecideWhatToDo)
                return
            end
            local requestId = StateUtils.RequestTransportRNG(self, builderData.Position)
            if requestId then
                -- 2. THE WAITING LOOP
                local attached = false
                local timeout = 0
                local maxWait = 120 -- Ticks/Loops before we give up (approx 2 mins at 20-tick intervals)
                
                while timeout < maxWait and not IsDestroyed(self) do
                    local units = self:GetPlatoonUnits()
                    if table.getn(units) == 0 then return end -- Platoon dead

                    -- Check attachment status
                    local allAttached = true
                    
                    for _, unit in units do
                        if not unit.Dead then
                            if not unit:IsUnitState('Attached') then
                                allAttached = false
                            end
                        end
                    end

                    if allAttached then
                        attached = true
                        break
                    end

                    -- Check if the transport manager still has our request active
                    -- If the transport was killed, the manager likely removed the request
                    local manager = brain:GetPlatoonUniquelyNamed('TransportPool')
                    if manager and not manager:GetRequestById(requestId) and not allAttached then
                        -- Request disappeared but we aren't attached? Transport probably died.
                        break 
                    end

                    timeout = timeout + 1
                    coroutine.yield(20) 
                end

                if attached then
                    self:ChangeState(self.Navigating)
                    return
                else
                    -- Cleanup: If we timed out or transport died, clear any lingering 'Move to Transport' commands
                    local units = self:GetPlatoonUnits()
                    IssueClearCommands(units)
                    -- Fall through to the 'No Transport' logic below
                end
            else
                --self:LogDebug(string.format('platoon tried but didnt use transports'))
                coroutine.yield(20)
                if self.Home and self.LocationType then
                    local hx = self.Pos[1] - self.Home[1]
                    local hz = self.Pos[3] - self.Home[3]
                    local homeDistance = hx * hx + hz * hz
                    if homeDistance < 6400 and brain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint then
                        --self:LogDebug(string.format('No transport used and close to base, move to rally point'))
                        local rallyPoint = brain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint
                        local rx = self.Pos[1] - self.Home[1]
                        local rz = self.Pos[3] - self.Home[3]
                        local rallyPointDist = rx * rx + rz * rz
                        if rallyPointDist > 225 then
                            local units = self:GetPlatoonUnits()
                            IssueMove(units, rallyPoint )
                        end
                        coroutine.yield(50)
                    end
                end
                self:ChangeState(self.DecideWhatToDo)
                return
            end
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Loiter = State {

        StateName = 'Loiter',

        --- The platoon avoids danger or attempts to reclaim if they are too close to avoid
        ---@param self AIPlatoonAdaptiveReclaimBehavior
        Main = function(self)
            --LOG('ACUSupport trying to use transport')
            local brain = self:GetBrain()
            local builderData = self.BuilderData
            if not builderData.Position then
                WARN('No position passed to ACUSupport')
                self:ChangeState(self.DecideWhatToDo)
                return false
            end
            local usedTransports = StateUtils.RequestTransportRNG(self, builderData.Position)
            if usedTransports then
                --self:LogDebug(string.format('platoon used transports'))
                if not self.BuilderData.Position then
                    --LOG('No self.BuilderData.Position in Transporting')
                end
                self.dest = builderData.Position
                self:ChangeState(self.Navigating)
                return
            else
                --self:LogDebug(string.format('platoon tried but didnt use transports'))
                coroutine.yield(20)
                if self.Home and self.LocationType then
                    local hx = self.Pos[1] - self.Home[1]
                    local hz = self.Pos[3] - self.Home[3]
                    local homeDistance = hx * hx + hz * hz
                    if homeDistance < 6400 and brain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint then
                        --self:LogDebug(string.format('No transport used and close to base, move to rally point'))
                        local rallyPoint = brain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint
                        local rx = self.Pos[1] - self.Home[1]
                        local rz = self.Pos[3] - self.Home[3]
                        local rallyPointDist = rx * rx + rz * rz
                        if rallyPointDist > 225 then
                            local units = self:GetPlatoonUnits()
                            IssueMove(units, rallyPoint )
                        end
                        coroutine.yield(50)
                    end
                end
                self:ChangeState(self.DecideWhatToDo)
                return
            end
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    WaitForPos = State {

        StateName = 'WaitForPos',

        --- The platoon avoids danger or attempts to reclaim if they are too close to avoid
        ---@param self AIPlatoonAdaptiveReclaimBehavior
        Main = function(self)
            --LOG('ACUSupport trying to use transport')
            local brain = self:GetBrain()
            while not self.Pos or not self.Pos[1] do
                coroutine.yield(5)
            end
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Navigating = State {

        StateName = "Navigating",
        StateColor = 'ffffff',

        --- The platoon retreats from a threat
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local platoonUnits = GetPlatoonUnits(self)
            local pathmaxdist=0
            local lastfinalpoint=nil
            local lastfinaldist=0
            self.navigating = true
            if not self.path and self.BuilderData.Position and self.BuilderData.CutOff then
                local path, reason = AIAttackUtils.PlatoonGeneratePathToRNG(self.MovementLayer, self.Pos, self.BuilderData.Position, 1000, 80)
                self.path = path
            end
            if not self.path then
                --self:LogDebug(string.format('platoon is going to use transport'))
                --LOG('ACU Support platoon has not path to position '..tostring(self.BuilderData.Position[1])..':'..tostring(self.BuilderData.Position[3]))
                if self.Home and self.LocationType then
                    local hx = self.Pos[1] - self.Home[1]
                    local hz = self.Pos[3] - self.Home[3]
                    local homeDistance = hx * hx + hz * hz
                    if homeDistance < 6400 and aiBrain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint then
                        --self:LogDebug(string.format('No transport used and close to base, move to rally point'))
                        local rallyPoint = aiBrain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint
                        local rx = self.Pos[1] - rallyPoint[1]
                        local rz = self.Pos[3] - rallyPoint[3]
                        local rallyPointDist = rx * rx + rz * rz
                        if rallyPointDist > 144 then
                            local units = self:GetPlatoonUnits()
                            IssueMove(units, rallyPoint )
                        end
                        coroutine.yield(20)
                    end
                end
                self:ChangeState(self.Transporting)
                return
            end
            while PlatoonExists(aiBrain, self) do
                coroutine.yield(1)
                if StateUtils.ExitConditions(self,aiBrain) then
                    self.navigating=false
                    self.path=false
                    self.dest=false
                    coroutine.yield(10)
                    --self:LogDebug(string.format('Navigating exit condition met, decidewhattodo'))
                    self:ChangeState(self.DecideWhatToDo)
                    return
                else
                    coroutine.yield(15)
                end
                local nodenum=RNGGETN(self.path)
                if not (self.path[nodenum]==lastfinalpoint) and nodenum > 1 then
                    pathmaxdist=0
                    for i,v in self.path do
                        if not v then continue end
                        if not type(i)=='number' then continue end
                        if i==nodenum then continue end
                        --totaldist=totaldist+self.path[i+1].nodedist
                        pathmaxdist=math.max(VDist3Sq(v,self.path[i+1]),pathmaxdist)
                    end
                    lastfinalpoint=self.path[nodenum]
                    lastfinaldist=VDist3Sq(self.path[nodenum],self.path[nodenum-1])
                end
                if self.path[nodenum-1] and VDist3Sq(self.path[nodenum],self.path[nodenum-1])>lastfinaldist*3 then
                    if NavUtils.CanPathTo(self.MovementLayer, self.Pos,self.path[nodenum]) then
                        self.path=AIAttackUtils.PlatoonGeneratePathToRNG(self.MovementLayer, self.Pos, self.path[nodenum], 1000, 80)
                        coroutine.yield(10)
                        continue
                    end
                end
                if (self.dest and not NavUtils.CanPathTo(self.MovementLayer, self.Pos,self.dest)) or (self.path and GetTerrainHeight(self.path[nodenum][1],self.path[nodenum][3])<GetSurfaceHeight(self.path[nodenum][1],self.path[nodenum][3])) then
                    self.navigating=false
                    self.path=nil
                    coroutine.yield(20)
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                platoonUnits = GetPlatoonUnits(self)
                local platoonNum=RNGGETN(platoonUnits)
                local spread=0
                local snum=0
                if GetTerrainHeight(self.Pos[1],self.Pos[3])<self.Pos[2]+3 then
                    for _,v in platoonUnits do
                        if v and not v.Dead then
                            local unitPos = v:GetPosition()
                            if VDist2Sq(unitPos[1],unitPos[3],self.Pos[1],self.Pos[3])>self['rngdata'].MaxPlatoonWeaponRange*self['rngdata'].MaxPlatoonWeaponRange+900 then
                                local vec={}
                                vec[1],vec[2],vec[3]=v:GetVelocity()
                                if VDist3Sq({0,0,0},vec)<1 then
                                    IssueClearCommands({v})
                                    IssueMove({v},self.Home)
                                    aiBrain:AssignUnitsToPlatoon('ArmyPool', {v}, 'Unassigned', 'NoFormation')
                                    continue
                                end
                            end
                            if VDist2Sq(unitPos[1],unitPos[3],self.Pos[1],self.Pos[3])>v['rngdata'].MaxWeaponRange/3*v['rngdata'].MaxWeaponRange/3+platoonNum*platoonNum then
                                if self.dest then
                                    IssueClearCommands({v})
                                    if v.Sniper then
                                        IssueMove({v},RUtils.lerpy(self.Pos,self.dest,{VDist3(self.dest,self.Pos),v['rngdata'].MaxWeaponRange/7+math.sqrt(platoonNum)}))
                                    else
                                        IssueMove({v},RUtils.lerpy(self.Pos,self.dest,{VDist3(self.dest,self.Pos),v['rngdata'].MaxWeaponRange/4+math.sqrt(platoonNum)}))
                                    end
                                    spread=spread+VDist3Sq(unitPos,self.Pos)/v['rngdata'].MaxWeaponRange/v['rngdata'].MaxWeaponRange
                                    snum=snum+1
                                else
                                    IssueClearCommands({v})
                                    if v.Sniper or v.Support then
                                        IssueMove({v},RUtils.lerpy(self.Pos,self.Home,{VDist3(self.Home,self.Pos),v['rngdata'].MaxWeaponRange/7+math.sqrt(platoonNum)}))
                                    else
                                        IssueMove({v},RUtils.lerpy(self.Pos,self.Home,{VDist3(self.Home,self.Pos),v['rngdata'].MaxWeaponRange/4+math.sqrt(platoonNum)}))
                                    end
                                    spread=spread+VDist3Sq(unitPos,self.Pos)/v['rngdata'].MaxWeaponRange/v['rngdata'].MaxWeaponRange
                                    snum=snum+1
                                end--]]
                            end
                        end
                    end
                end
                if spread>5 then
                    coroutine.yield(math.ceil(math.sqrt(spread+10)*5))
                end
                platoonUnits = GetPlatoonUnits(self)
                local supportsquad={}
                local scouts={}
                local aa={}
                local attack={}
                for _,v in platoonUnits do
                    if v and not v.Dead then
                        if v['rngdata'].Role=='Artillery' or v['rngdata'].Role=='Silo' or v['rngdata'].Role=='Sniper' or v['rngdata'].Role=='Shield' then
                            RNGINSERT(supportsquad,v)
                        elseif v['rngdata'].Role=='Scout' then
                            RNGINSERT(scouts,v)
                        elseif v['rngdata'].Role=='AA' then
                            RNGINSERT(aa,v)
                        else
                            RNGINSERT(attack,v)
                        end
                    end
                end
                if IsDestroyed(self) then
                    return
                end
                IssueClearCommands(platoonUnits)
                if self.path then
                    nodenum=RNGGETN(self.path)
                    if nodenum>=3 then
                        self.dest={self.path[3][1],self.path[3][2],self.path[3][3]}
                        IssueMove(attack, self.dest)
                        StateUtils.SpreadMove(supportsquad,StateUtils.Midpoint(self.path[1],self.path[2],0.2))
                        StateUtils.SpreadMove(scouts,StateUtils.Midpoint(self.path[1],self.path[2],0.15))
                        StateUtils.SpreadMove(aa,StateUtils.Midpoint(self.path[1],self.path[2],0.1))
                    else
                        --self:LogDebug(string.format('ACUSupport final movement'..nodenum))
                        self.dest=self.BuilderData.Position
                        self:MoveToLocation(self.dest,false)
                    end
                    for i,v in self.path do
                        if not self.Pos then break end
                        if (not v) then continue end
                        if not type(i)=='number' or type(v)=='number' then continue end
                        if i==nodenum then continue end
                        if VDist2Sq(v[1],v[3],self.Pos[1],self.Pos[3])<1089 then
                            table.remove(self.path,i)
                        end
                    end
                end
                coroutine.yield(25)
            end
        end,

        Visualize = function(self)
            local position = self.Pos
            local target = self.dest
            if position and target then
                DrawLinePop(position, target, self.StateColor)
            end
        end
    },


}

---@param data { Behavior: 'AIBehavior' }
---@param units Unit[]
AssignToUnitsMachine = function(data, platoon, units)
    if units and not table.empty(units) then
        -- meet platoon requirements
        --LOG('Assigning units to zone control')
        import("/lua/sim/navutils.lua").Generate()
        -- create the platoon
        platoon.PlatoonData = data.PlatoonData
        local platoonthreat=0
        local platoonhealth=0
        local platoonhealthtotal=0
        if units then
            for _, v in units do
                v.PlatoonHandle = platoon
                if not platoon.machinedata then
                    platoon.machinedata = {name = 'ACUSupport',id=v.EntityId}
                end
                IssueClearCommands({v})
                if EntityCategoryContains(categories.SCOUT, v) then
                    platoon.ScoutPresent = true
                end
                platoonhealth=platoonhealth+StateUtils.GetTrueHealth(v)
                platoonhealthtotal=platoonhealthtotal+StateUtils.GetTrueHealth(v,true)
                local mult=1
                if EntityCategoryContains(categories.INDIRECTFIRE,v) then
                    mult=0.3
                end
                if v.Blueprint.Defense.SurfaceThreatLevel ~= nil then
                    platoonthreat = platoonthreat + v.Blueprint.Defense.SurfaceThreatLevel*StateUtils.GetWeightedHealthRatio(v)*mult
                end
            end
        end
        if not platoon.MachineInitialized then
            platoon.MachineInitialized = true
            setmetatable(platoon, AIPlatoonACUSupportBehavior)
            platoon.PlatoonData = data.PlatoonData
        end
        platoon:OnUnitsAddedToPlatoon()
        -- start the behavior
        if not platoon.MachineStarted then
            ChangeState(platoon, platoon.Start)
        end
    end
end

---@param data { Behavior: 'AIBehaviorACUSupport' }
---@param units Unit[]
StartACUSupportThreads = function(brain, platoon)
    --LOG('Start acu support threads')
    brain:ForkThread(ACUSupportPositionThread, platoon)
    brain:ForkThread(StateUtils.ZoneUpdate, platoon)
    brain:ForkThread(ThreatThread, platoon)
end

---@param aiBrain AIBrain
---@param platoon AIPlatoon
ACUSupportPositionThread = function(aiBrain, platoon)
    --LOG('ACU support position thread has started')
    while not IsDestroyed(platoon) do
        local platBiasUnit = RUtils.GetPlatUnitEnemyBias(aiBrain, platoon, true)
        if platBiasUnit and not platBiasUnit.Dead then
            platoon.Pos=platBiasUnit:GetPosition()
        else
            platoon.Pos=GetPlatoonPosition(platoon)
        end
        coroutine.yield(5)
    end
    --LOG('ACU support position thread is exiting')
end

ThreatThread = function(aiBrain, platoon)
    while aiBrain:PlatoonExists(platoon) do
        if IsDestroyed(platoon) then
            return
        end
        local currentPlatoonCount = 0
        local platoonUnits = platoon:GetPlatoonUnits()
        for _, unit in platoonUnits do
            currentPlatoonCount = currentPlatoonCount + 1
        end
        if currentPlatoonCount > platoon.PlatoonLimit then
            platoon.PlatoonFull = true
        else
            platoon.PlatoonFull = false
        end
        platoon.CurrentPlatoonThreatDirectFireAntiSurface = platoon:CalculatePlatoonThreat('Surface', categories.DIRECTFIRE)
        platoon.CurrentPlatoonThreatIndirectFireAntiSurface = platoon:CalculatePlatoonThreat('Surface', categories.INDIRECTFIRE)
        platoon.CurrentPlatoonThreatAntiSurface = platoon.CurrentPlatoonThreatDirectFireAntiSurface + platoon.CurrentPlatoonThreatIndirectFireAntiSurface
        platoon.CurrentPlatoonThreatAntiNavy = platoon:CalculatePlatoonThreat('Sub', categories.ALLUNITS)
        platoon.CurrentPlatoonThreatAntiAir = platoon:CalculatePlatoonThreat('Air', categories.ALLUNITS)
        coroutine.yield(35)
    end
end