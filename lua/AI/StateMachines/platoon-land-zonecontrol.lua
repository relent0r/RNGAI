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
AIPlatoonBehavior = Class(AIPlatoonRNG) {

    PlatoonName = 'ZoneControlBehavior',
    Debug = false,

    Start = State {

        StateName = 'Start',

        --- Initial state of any state machine
        ---@param self AIPlatoonBehavior
        Main = function(self)
            self:LogDebug(string.format('Welcome to the ZoneControlBehavior StateMachine'))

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
            local raidTime = GetGameTimeSeconds() < 210
            if raidTime then
                self.ZoneType = 'raid'
                self.Raid = true
            end
            self:LogDebug(string.format('Zone type is '..tostring(self.ZoneType)))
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
                self.MaxPathDistance = self.PlatoonData.MaxPathDistance or 250
            end
            if self.PlatoonData.LocationType then
                self.LocationType = self.PlatoonData.LocationType
            else
                self.LocationType = 'MAIN'
            end
            self.PlatoonLimit = self.PlatoonData.PlatoonLimit or 18
            self:LogDebug(string.format('This platoon has a control type of '..(self.ZoneType)))
            self.Home = aiBrain.BuilderManagers[self.LocationType].Position
            self.ScoutSupported = true
            self.ScoutUnit = false
            self.atkPri = {}
            self.CurrentPlatoonThreatAntiSurface = 0
            self.CurrentPlatoonThreatAntiNavy = 0
            self.CurrentPlatoonThreatAntiAir = 0
            StartZoneControlThreads(aiBrain, self)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    DecideWhatToDo = State {

        StateName = 'DecideWhatToDo',
        StateColor = 'FFC400',

        --- The platoon searches for a target
        ---@param self AIPlatoonZoneControlBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local rangedAttack = false
            local rangedSkirmishAttack = false
            if not PlatoonExists(aiBrain, self) then
                return
            end
            local threatMultiplier = 1.0
            local raidPlatoon = self.Raid or self.ZoneType == 'raid'
            if raidPlatoon then
                threatMultiplier = 0.7
            end
            if aiBrain.BrainIntel.SuicideModeActive and aiBrain.BrainIntel.SuicideModeTarget and not aiBrain.BrainIntel.SuicideModeTarget.Dead then
                local suicideTarget = aiBrain.BrainIntel.SuicideModeTarget
                local enemyAcuPosition = suicideTarget:GetPosition()
                local rx = self.Pos[1] - enemyAcuPosition[1]
                local rz = self.Pos[3] - enemyAcuPosition[3]
                local acuDistance = rx * rx + rz * rz
                if NavUtils.CanPathTo(self.MovementLayer, self.Pos, enemyAcuPosition) then
                    if acuDistance > 6400 then
                        self.BuilderData = {
                            AttackTarget = suicideTarget,
                            Position = enemyAcuPosition,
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
            local enemyACU, enemyACUDistance = StateUtils.GetClosestEnemyACU(aiBrain, self.Pos)
            local threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7,self.EnemyRadius, true, false, true, true, 400)
            local raidDefendingBase
            if raidPlatoon then
                --LOG(string.format('[RaidDiag] type=%s early=%s raid=%s zone=%s main=%s pos=%s allySurf=%s enemySurf=%s enemyStruct=%s allyRange=%s enemyRange=%s', tostring(self.ZoneType), tostring(self.PlatoonData.EarlyRaid), tostring(self.Raid), tostring(self.ZoneID), tostring(aiBrain.BuilderManagers['MAIN'].ZoneID), tostring(self.Pos), tostring(threat.allySurface), tostring(threat.enemySurface), tostring(threat.enemyStructure), tostring(threat.allyrange), tostring(threat.enemyrange)))
                local mainZoneID = aiBrain.BuilderManagers['MAIN'] and aiBrain.BuilderManagers['MAIN'].ZoneID
                raidDefendingBase = raidPlatoon and StateUtils.IsZoneInOrAdjacentToRNG(aiBrain, 'Land', self.ZoneID, mainZoneID, self.Pos)
                if not raidDefendingBase and ((threat.enemySurface or 0) > 0 or (threat.enemyStructure or 0) > 0) then
                    self.retreat = true
                    self:ChangeState(self.Retreating)
                    return
                end
            end
            if threat.enemySurface > 0 and threat.enemyAir > 0 and self.CurrentPlatoonThreatAntiAir == 0 and threat.allyAir == 0 then
                --self:LogDebug(string.format('DecideWhatToDo we have no antiair threat and there are air units around'))
                local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos)
                local label = NavUtils.GetLabel('Land', self.Pos)
                aiBrain:PlatoonReinforcementRequestRNG(self, 'AntiAir', closestBase, label)
            end
            if not raidDefendingBase and (
                threat.allySurface and threat.enemySurface and
                threat.allySurface * threatMultiplier < (threat.enemyStructure + threat.enemySurface) and
                threat.allySurface < 450 or
                raidPlatoon and threat.allyrange < threat.enemyrange
            ) then
                if threat.enemyStructure > 0 and threat.allyrange > threat.enemyrange and threat.allySurface*2 > (threat.enemySurface - threat.enemyStructure) then
                    rangedAttack = true
                elseif threat.allyrange > threat.enemyrange and threat.allySurface*3 > threat.enemySurface then
                    --LOG('Select ranged skirmish attack for platoon')
                    rangedSkirmishAttack = true
                    self:LogDebug(string.format('DecideWhatToDo ranged attack set to true'))
                else
                    self:LogDebug(string.format('DecideWhatToDo high threat retreating threat is '..threat.enemySurface))
                    self.retreat=true
                    self:ChangeState(self.Retreating)
                    return
                end
            else
                if not raidDefendingBase and threat.allyACU > 0 and threat.enemyStructure > 0 and not table.empty(threat.enemyStructureUnits) then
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
                            if structureDistance < acuDistance + 25 and threat.allySurface - threat.allyACU < threat.enemyStructure then
                                self.retreat=true
                                self:ChangeState(self.Retreating)
                                return
                            end
                        end
                    end
                end
                if not raidDefendingBase and threat.allySurface > threat.enemySurface and threat.allyRadiusThreat > 0 and threat.enemySurface > threat.allyRadiusThreat then
                    self:LogDebug(string.format('DecideWhatToDo enemy threat is greater than our short radius threat but we have more actual threat'))
                    self.retreat=true
                    self:ChangeState(self.Retreating)
                    return
                end
                self.retreat=false
            end
            if not raidDefendingBase and enemyACU and enemyACU.GetPosition and enemyACUDistance < 1225 then
                local enemyPos = enemyACU:GetPosition()
                local rx = self.Pos[1] - enemyPos[1]
                local rz = self.Pos[3] - enemyPos[3]
                local currentAcuDistance = rx * rx + rz * rz
                if currentAcuDistance < 1225 and threat.allySurface < 50 then
                    --self:LogDebug(string.format('DecideWhatToDo enemy ACU forcing retreat '..threat.enemySurface))
                    self.retreat=true
                    self:ChangeState(self.Retreating)
                    return
                end
            end
            if self.BuilderData.AttackTarget and not IsDestroyed(self.BuilderData.AttackTarget) and not self.BuilderData.AttackTarget.Tractored then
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
            if self.PlatoonStrengthNone then
                local targetPlatoon, targetPlatoonPos = StateUtils.GetClosestPlatoonRNG(self, false, 'LandMergeStateMachine', 62500)
                --LOG('Platoon Strength none')
                if targetPlatoon then
                    --LOG('Have platoon to retreat to')
                    self.BuilderData = {
                        SupportPlatoon = targetPlatoon,
                        Position = targetPlatoonPos,
                        CutOff = 400
                    }
                    self.dest = self.BuilderData.Position
                    local ax = self.Pos[1] - targetPlatoonPos[1]
                    local az = self.Pos[3] - targetPlatoonPos[3]
                    if ax * ax + az * az < 3600 then
                        coroutine.yield(5)
                        --LOG('Lerping to support platoon')
                        self:ChangeState(self.SupportUnit)
                        return
                    else
                        --LOG('Navigating to support platoon')
                        coroutine.yield(5)
                        self.dest = self.BuilderData.Position
                        self:ChangeState(self.Navigating)
                        return
                    end
                else
                    local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos)
                    if closestBase then
                        self.BuilderData = {
                            Position = targetPlatoonPos,
                            CutOff = 400
                        }
                        coroutine.yield(5)
                        self.dest = self.BuilderData.Position
                        self:ChangeState(self.Navigating)
                        return
                    end
                end
            end
            self:LogDebug(string.format('DecideWhatToDo threat data enemy surface '..tostring(threat.enemySurface)))
            self:LogDebug(string.format('DecideWhatToDo threat data ally surface '..tostring(threat.allySurface)))
            self:LogDebug(string.format('DecideWhatToDo threat data ally multiplier surface '..tostring(threat.allySurface*threatMultiplier)))
            self:LogDebug(string.format('DecideWhatToDo enemy range '..tostring(threat.enemyrange)))
            self:LogDebug(string.format('DecideWhatToDo friendly range '..tostring(threat.allyrange)))
            local target
            if StateUtils.SimpleTarget(self,aiBrain) then
                if rangedAttack then
                    self:LogDebug(string.format('Ranged Attack Combat Loop'))
                    self:ChangeState(self.RangedCombatLoop)
                    return
                elseif rangedSkirmishAttack then
                    self:LogDebug(string.format('Skirmish Combat Loop'))
                    self:ChangeState(self.RangedCombatLoop)
                    return
                else
                    self:LogDebug(string.format('Standard combat loop'))
                    self:ChangeState(self.CombatLoop)
                    return
                end
            end
            --local defenseCheck = StateUtils.CheckDefenseClusters(aiBrain, self.Pos, self['rngdata'].MaxPlatoonWeaponRange, self.MovementLayer, self.CurrentPlatoonThreatAntiSurface)
            --if defenseCheck then
            --    LOG('Platoon is almost within range of defense cluster')
            --end
            if not target then
                target = RUtils.CheckHighPriorityTarget(aiBrain, nil, self)
                if target and RUtils.HaveUnitVisual(aiBrain, target, true) then
                    self:LogDebug(string.format('Have a high priority target'))
                    local targetPos = target:GetPosition()
                    self.BuilderData = {
                        AttackTarget = target,
                        Position = targetPos,
                        CutOff = 400
                    }
                    self.dest = self.BuilderData.Position
                    local ax = self.Pos[1] - targetPos[1]
                    local az = self.Pos[3] - targetPos[3]
                    if ax * ax + az * az < self.EnemyRadiusSq then
                        self:LogDebug(string.format('DecideWhatToDo high priority target close combatloop'))
                        self.targetcandidates = {target}
                        self:ChangeState(self.CombatLoop)
                        return
                    end
                    --self:LogDebug(string.format('DecideWhatToDo high priority distant navigate'))
                    self.dest = self.BuilderData.Position
                    self.targetcandidates = {target}
                    self:ChangeState(self.Navigating)
                    return
                end
            end
            local targetZone
            if raidPlatoon and self.RaidObjective then
                local objectiveZone = aiBrain.Zones.Land.zones[self.RaidObjective.TargetZone]
                if objectiveZone and objectiveZone.pos then
                    targetZone = self.RaidObjective.TargetZone
                else
                    self.RaidObjective = nil
                end
            end
            if not targetZone then
                if self.PlatoonData.EarlyRaid then
                    self:LogDebug(string.format('Early Raid Platoon'))
                    local playableArea = import('/mods/RNGAI/lua/FlowAI/framework/mapping/Mapping.lua').GetPlayableAreaRNG()
                    local ignoreRadius = aiBrain.OperatingAreas['BaseMilitaryArea']
                    ignoreRadius = ignoreRadius * ignoreRadius
                    local startPos = aiBrain.BrainIntel.StartPos
                    if not self.ZoneMarkerTable then
                        local myLabel = NavUtils.GetLabel('Land', self.Pos)
                        local zoneMarkers = {}
                        for _, v in aiBrain.Zones.Land.zones do
                            if v.resourcevalue > 0 and v.label == myLabel then
                                local withinRange
                                for _, pos in aiBrain.EnemyIntel.EnemyStartLocations do
                                    if VDist2Sq(v.pos[1],  v.pos[3], pos.Position[1], pos.Position[3]) < ignoreRadius then
                                        withinRange = true
                                        break
                                    end
                                end
                                if withinRange then
                                    table.insert(zoneMarkers, { Position = v.pos, ResourceMarkers = table.copy(v.resourcemarkers), ResourceValue = v.resourcevalue, ZoneID = v.id })
                                end
                            end
                        end
                        self.ZoneMarkerTable = zoneMarkers
                    end
                    table.sort(self.ZoneMarkerTable,function(a,b) return VDist2Sq(a.Position[1], a.Position[3],startPos[1], startPos[3]) / (VDist2Sq(a.Position[1], a.Position[3], self.Pos[1], self.Pos[3]) + RUtils.EdgeDistance(a.Position[1],a.Position[3],playableArea[1])) > VDist2Sq(b.Position[1], b.Position[3], startPos[1], startPos[3]) / (VDist2Sq(b.Position[1], b.Position[3], self.Pos[1], self.Pos[3]) + RUtils.EdgeDistance(b.Position[1],b.Position[3],playableArea[1])) end)
                    local pathable = false
                    while not pathable do
                        if NavUtils.CanPathTo(self.MovementLayer, self.Pos,self.ZoneMarkerTable[1].Position) then
                            pathable = true
                        else
                            table.remove(self.ZoneMarkerTable, 1)
                        end
                        if table.empty(self.ZoneMarkerTable) then
                            self:LogDebug(string.format('Cancel early raid due to no paths'))
                            self.PlatoonData.EarlyRaid = false
                            break
                        end
                        coroutine.yield(1)
                    end
                    targetZone = self.ZoneMarkerTable[1].ZoneID
                    table.remove(self.ZoneMarkerTable, 1)
                else
                    local currentLabel = false
                    local transportsRequired = 3
                    if self.Raid then
                        transportsRequired = 1
                    end
                    if self.MovementLayer == 'Land' and aiBrain:GetCurrentUnits(categories.TRANSPORTFOCUS) < transportsRequired then
                        currentLabel = true
                    end
                    if currentLabel then
                        --LOG('We are requesting a position on our current label, which is '..tostring(self.Label))
                    end
                    targetZone = IntelManagerRNG.GetIntelManager(aiBrain):GetBestZoneForPlatoon(self, self.ZoneType, self.ZoneID)
                    --LOG('Zone selected with GetBestZoneForPlatoon : '..tostring(targetZone)..' with zone type '..tostring(self.ZoneType))
                    self:LogDebug(string.format('Looked for zone at the current label'))
                end
            end
            if targetZone then
                self:LogDebug(string.format('Zone Type is '..tostring(self.ZoneType)..', TargetZone is '..tostring(targetZone)..' our home zone is '..tostring(aiBrain.BuilderManagers[self.LocationType].ZoneID)))
                if targetZone == self.LastTargetZone then
                    local zonePosition = aiBrain.Zones.Land.zones[targetZone].pos
                    local rx = self.Pos[1] - zonePosition[1]
                    local rz = self.Pos[3] - zonePosition[3]
                    local currentZoneDistance = rx * rx + rz * rz
                    if currentZoneDistance < 1225 then
                        self:LogDebug(string.format('Zone detected was our starting base, go to loiter mode'))
                        self.RaidObjective = nil
                        self.BuilderData = {
                            TargetZone = targetZone,
                            Position = aiBrain.Zones.Land.zones[targetZone].pos,
                            CutOff = 400
                        }
                        self:ChangeState(self.ZoneLoiter)
                        return
                    end
                end
                self.BuilderData = {
                    TargetZone = targetZone,
                    Position = aiBrain.Zones.Land.zones[targetZone].pos,
                    CutOff = 400
                }
                if raidPlatoon then
                    self.RaidObjective = self.BuilderData
                end
                self.dest = self.BuilderData.Position
                self.LastTargetZone = targetZone
                --self:LogDebug(string.format('DecideWhatToDo target zone navigate, zone selection '..targetZone))
                self:LogDebug(string.format('Distance to zone is '..VDist3(self.Pos, self.dest)))
                self:ChangeState(self.Navigating)
                return
            end
            if not targetZone and self.Home and self.LocationType then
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
                    coroutine.yield(50)
                end
            end
            coroutine.yield(25)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    DefenseLoiter = State {

        StateName = 'DefenseLoiter',
        StateColor = 'ffffff',

        --- The platoon will stay out of range of a group of enemy units but not retreat
        ---@param self AIPlatoonLandAssaultBehavior
        Main = function(self)
            local function GetRolePosition(unit, platoonCenter, fallbackPos, destPos, platoonNum, units)
                local weaponRange = unit['rngdata'].MaxWeaponRange or 30
                local offset = math.sqrt(platoonNum)
                local role = unit['rngdata'].Role or 'Default'
            
                if role == 'Scout' then
                    return platoonCenter
                elseif role == 'Sniper' then
                    return RUtils.lerpy(platoonCenter, destPos or fallbackPos, {VDist3(destPos or fallbackPos, platoonCenter), weaponRange / 7 + offset})
                elseif role == 'Support' then
                    return RUtils.lerpy(platoonCenter, destPos or fallbackPos, {VDist3(destPos or fallbackPos, platoonCenter), weaponRange / 5 + offset})
                elseif role == 'Shield' then
                    local shieldPos = StateUtils.GetBestPlatoonShieldPos(units, unit, unitPos, target)
                    if not shieldPos then
                        local closestTargetDist = VDist3(platoonCenter, targetPos)
                        local standoff = closestTargetDist - (unit['rngdata'].MaxDirectFireRange or weaponRange) + 4
                        shieldPos = RUtils.lerpy(unit:GetPosition(), targetPos, {closestTargetDist, standoff})
                    end
                    return shieldPos
                else
                    return RUtils.lerpy(platoonCenter, destPos or fallbackPos, {VDist3(destPos or fallbackPos, platoonCenter), weaponRange / 4 + offset})
                end
            end
            local aiBrain = self:GetBrain()
            local builderData = self.BuilderData
            local lastKnownEnemyPosition = builderData.Position
            local enemyUnits = aiBrain:GetUnitsAroundPoint(categories.STRUCTURE + categories.MOBILE - categories.INSIGNIFICANTUNIT, self.Pos, 125, 'Enemy')
            local threatVector = {0, 0, 0}
            local enemyCount = 0
            for _, enemy in enemyUnits do
                if enemy and not enemy.Dead then
                    local enemyPos = enemy:GetPosition()
                    local enemyRange = StateUtils.GetUnitMaxWeaponRange(enemy, false, false) or 10
                    local dx = self.Pos[1] - enemyPos[1]
                    local dz = self.Pos[3] - enemyPos[3]
                    local distSq = dx * dx + dz * dz
                    local rangeBuffer = enemyRange + 25
                    local rangeBufferSq = rangeBuffer * rangeBuffer
            
                    if distSq < rangeBufferSq then
                        -- Repulsion scale is stronger the closer you are
                        local scale = 1 - math.min(1, distSq / rangeBufferSq)
                        
                        -- Normalize the direction vector (dx, dz) to avoid extreme offsets
                        local mag = math.sqrt(dx * dx + dz * dz)
                        if mag > 0 then
                            dx = dx / mag
                            dz = dz / mag
                        end
                        
                        -- Apply the scaled threat direction to the threat vector
                        threatVector[1] = threatVector[1] + dx * scale
                        threatVector[3] = threatVector[3] + dz * scale
                        enemyCount = enemyCount + 1
                    end
                end
            end
            --LOG('Threat vector provided '..tostring(repr(threatVector)))
            --LOG('Enemy Count '..tostring(enemyCount))
            if enemyCount > 0 then
                local counter = 0
                local offsetDist = 20
                local vx, vz = threatVector[1], threatVector[3]
                local magSq = vx * vx + vz * vz
                if magSq > 1 then
                    local invMag = 1 / math.sqrt(magSq)
                    vx = vx * invMag
                    vz = vz * invMag
                end
            
                local bestPlatoonPos = {
                    self.Pos[1] + vx * offsetDist,
                    self.Pos[2],
                    self.Pos[3] + vz * offsetDist,
                }
                --LOG('Best plat pos '..tostring(repr(bestPlatoonPos)))
                --LOG('Distance from pos to enemy is '..tostring(VDist3(bestPlatoonPos,lastKnownEnemyPosition)))
                if bestPlatoonPos and NavUtils.CanPathTo(self.MovementLayer, self.Pos, bestPlatoonPos) then
                    self.LoiterPos = bestPlatoonPos
                    --LOG('We can path to this position ')
                    while counter < 10 do
                        --LOG('Performing loop to move to position , counter '..tostring(counter))
                        counter = counter + 1
                        local spread = 0
                        local snum = 0
                        local platoonUnits = self:GetPlatoonUnits()
                        local platoonNum = table.getn(platoonUnits)
                        for _, v in platoonUnits do
                            if v and not v.Dead then
                                local unitPos = v:GetPosition()
                                local role = v['rngdata'].Role or 'Default'
                        
                                -- Too far? (e.g., stuck or idle units)
                                if VDist2Sq(unitPos[1], unitPos[3], self.Pos[1], self.Pos[3]) > self['rngdata'].MaxPlatoonWeaponRange*self['rngdata'].MaxPlatoonWeaponRange+900 + 900 then
                                    local vec = {v:GetVelocity()}
                                    if VDist3Sq({0, 0, 0}, vec) < 1 then
                                        IssueClearCommands({v})
                                        IssueMove({v}, self.Home)
                                        aiBrain:AssignUnitsToPlatoon('ArmyPool', {v}, 'Unassigned', 'NoFormation')
                                        continue
                                    end
                                end
                        
                                local roleMovePos = GetRolePosition(v, self.Pos, self.Home, bestPlatoonPos, platoonNum, platoonUnits)
                                if VDist3Sq(unitPos, roleMovePos) > 9 then
                                    StateUtils.IssueNavigationMove(v, roleMovePos)
                                end
                        
                                -- Optional: track spread factor if needed
                                spread = spread + VDist3Sq(unitPos, self.Pos) / (v['rngdata'].MaxWeaponRange^2)
                                snum = snum + 1
                            end
                        end
                        --execute a spread position
                        coroutine.yield(45) -- 4.5 seconds
                        local threat=RUtils.GrabPosDangerRNG(aiBrain,self.Pos,self.EnemyRadius * 0.7, self.EnemyRadius, true, false, true, true) -- we need to get the threat again so we can                     if (threat.enemyStructure > 0 or threat.enemySurface > 0) and threat.enemyrange > self['rngdata'].MaxPlatoonWeaponRange and (threat.allySurface + platoonTotalSurfaceThreat) < (threat.enemyStructure + threat.enemySurface * 1.3) then
                        --LOG('Threat details after loiter loop at platoon pos')
                        --LOG('threat.enemyStructure '..tostring(threat.enemyStructure))
                        --LOG('threat.enemySurface '..tostring(threat.enemySurface))
                        --LOG('threat.allySurface '..tostring(threat.allySurface))
                        --LOG('threat.enemyrange '..tostring(threat.enemyrange))
                        --LOG('MaxPlatoonWeaponRange '..tostring(self['rngdata'].MaxPlatoonWeaponRange))
                    end
                end
                self.LoiterPos = nil
            end
            self.BuilderData = {}
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    ZoneLoiter = State {

        StateName = 'ZoneLoiter',
        StateColor = 'FFC400',

        --- The platoon avoids danger or attempts to reclaim if they are too close to avoid
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local builderData = self.BuilderData
            if not builderData.Position then
                WARN('No position passed to ZoneControlDefense')
                self:ChangeState(self.DecideWhatToDo)
                return false
            end
            local counter = 0
            local target = RUtils.AIFindBrainTargetInRangeRNG(aiBrain, self.Pos, self, 'Attack', 120, {categories.MOBILE * categories.LAND}, false)
            if target and not target.Dead then
                local raidPlatoon = self.Raid or self.ZoneType == 'raid'
                if raidPlatoon then
                    local mainZoneID = aiBrain.BuilderManagers['MAIN'] and aiBrain.BuilderManagers['MAIN'].ZoneID
                    local raidDefendingBase = raidPlatoon and StateUtils.IsZoneInOrAdjacentToRNG(aiBrain, 'Land', self.ZoneID, mainZoneID, self.Pos)
                    if not raidDefendingBase then
                        self.retreat = true
                        self:ChangeState(self.Retreating)
                        return
                    end
                end
                --LOG('Zone Control found target around loiter position')
                self.targetcandidates = {}
                StateUtils.SetTargetData(aiBrain, self, target)
                table.insert(self.targetcandidates, target)
                self:ChangeState(self.CombatLoop)
                return
            end
            local maxPlatoonRange = self['rngdata'].MaxPlatoonWeaponRange or 0
            local potentialTargetZone = StateUtils.SearchHighestThreatFromZone(aiBrain, self.Pos, 'land', 'antisurface')
            if potentialTargetZone and potentialTargetZone ~= self.ZoneID then
                local zonePos = potentialTargetZone.pos
                local rx = self.Pos[1] - zonePos[1]
                local rz = self.Pos[3] - zonePos[3]
                local distanceToZone = math.sqrt(rx * rx + rz * rz)
                local lerpPosition = RUtils.lerpy(self.Pos, zonePos, {distanceToZone, distanceToZone - math.max(15, maxPlatoonRange)})
                self.BuilderData = {
                    Position = lerpPosition,
                    CutOff = 225,
                    Loiter = true,
                }
                self.dest = self.BuilderData.Position
                self:ChangeState(self.Navigating)
                return
            end
            if aiBrain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint then
                --LOG('Zone Control is moving to factory manager rally point')
                local platUnits = self:GetPlatoonUnits()
                for _, v in platUnits do
                    StateUtils.IssueNavigationMove(v, aiBrain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint)
                end
                coroutine.yield(25)
            end
            local loiterLimit = Random(7, 15)
            while counter < loiterLimit and not IsDestroyed(self) do
                --LOG('Zone Control is loitering at rally pont')
                if aiBrain:GetNumUnitsAroundPoint(categories.MOBILE * categories.LAND, self.Pos, math.max(45, maxPlatoonRange), 'Enemy') > 0 then
                    self.BuilderData = {}
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                counter = counter + 1
                coroutine.yield(20)
            end
            self.BuilderData = {}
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
                            if aiBrain.BrainIntel.SuicideModeActive or approxThreat.allySurface and approxThreat.enemySurface and approxThreat.allySurface > (approxThreat.enemyStructure + approxThreat.enemySurface) and not self.Raid then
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
                                    IssueAggressiveMove({v},targetPos)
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
                            if approxThreat.allySurface and approxThreat.enemySurface and approxThreat.allySurface > approxThreat.enemySurface*1.5 and not targetCats.INDIRECTFIRE and targetCats.MOBILE and unitRange <= targetRange then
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
                                    IssueAggressiveMove({v},targetPos)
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
                                if unitRange > targetRange and closestTarget > unitRange * unitRange + 25 then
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
            coroutine.yield(25)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    RangedSkirmishCombatLoop = State {
        StateName = 'RangedSkirmishCombatLoop',
        StateColor = 'FFC400',
    
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            --LOG('Ranged Skirmish combat activated')
            local aiBrain = self:GetBrain()
            local units = GetPlatoonUnits(self)
    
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
    
            if table.getn(self.targetcandidates) == 0 then
                coroutine.yield(10)
                self:ChangeState(self.DecideWhatToDo)
                return
            end
    
            -- Get max enemy range
            local maxEnemyRange = 0
            for _, enemy in self.targetcandidates do
                if not enemy.Dead and enemy['rngdata'] and enemy['rngdata'].MaxWeaponRange then
                    maxEnemyRange = math.max(maxEnemyRange, enemy['rngdata'].MaxWeaponRange)
                end
            end
    
            -- Pick closest target to platoon center
            local target, closestDist
            for _, enemy in self.targetcandidates do
                if not enemy.Dead then
                    local ePos = enemy:GetPosition()
                    local rx = self.Pos[1] - ePos[1]
                    local rz = self.Pos[3] - ePos[3]
                    local eDistance = rx * rx + rz * rz
                    if not closestDist or eDistance < closestDist then
                        target = enemy
                        closestDist = eDistance
                    end
                end
            end
    
            if not target then
                coroutine.yield(10)
                self:ChangeState(self.DecideWhatToDo)
                return
            end
    
            local targetPos = target:GetPosition()
    
            for _, v in units do
                if not v.Dead and v['rngdata'] then
                    local unitPos = v:GetPosition()
                    local unitRange = v['rngdata'].MaxWeaponRange or 20
                    local role = v['rngdata'].Role or 'Generic'
    
                    if unitRange > (maxEnemyRange + 2) then
                        --LOG('Ranged unit is attacting target')
                        -- Ranged unit outranges enemy, attack/kite
                        StateUtils.VariableKite(self, v, target, true)
    
                    elseif role == 'Shield' or role == 'Stealth' then
                        -- Escort role: hover close to ranged units
                        local escortPos = StateUtils.GetBestPlatoonShieldPos(units, v, unitPos, target)
                        if escortPos then
                            StateUtils.IssueNavigationMove(v, escortPos)
                        end
    
                    elseif role == 'Scout' then
                        -- Intel role: stay at range but near front
                        local intelRange = v['rngdata'].IntelRange or unitRange
                        local rx = unitPos[1] - targetPos[1]
                        local rz = unitPos[3] - targetPos[3]
                        local targetDistance = rx * rx + rz * rz
                        local movePos = RUtils.lerpy(unitPos, targetPos, {
                            targetDistance,
                            intelRange * intelRange - 25
                        })
                        StateUtils.IssueNavigationMove(v, movePos)
    
                    else
                        -- Melee or short-range units: screen behind main line
                        local margin = 5  -- a little buffer
                        local safeRange = maxEnemyRange + margin
                        local fallbackDist = safeRange * safeRange
                        local rx = unitPos[1] - targetPos[1]
                        local rz = unitPos[3] - targetPos[3]
                        local targetDistance = rx * rx + rz * rz
                        local movePos = RUtils.lerpy(unitPos, targetPos, {
                            targetDistance,
                            fallbackDist
                        })
                        StateUtils.IssueNavigationMove(v, movePos)
                    end
                end
            end
    
            coroutine.yield(30)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Retreating = State {

        StateName = "Retreating",
        StateColor = 'FFC400',

        --- The platoon retreats from a threat
        ---@param self AIPlatoonZoneControlBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local location = false
            local avoidTargetPos
            local controlRequired = true
            local target = StateUtils.GetClosestUnitRNG(aiBrain, self, self.Pos, (categories.MOBILE + categories.STRUCTURE) * (categories.DIRECTFIRE + categories.INDIRECTFIRE),false,  false, 128, 'Enemy')
            local targetRange = target and not target.Dead and (StateUtils.GetUnitMaxWeaponRange(target) or 10) or nil
            local targetPosition = target and not target.Dead and target:GetPosition() or nil
            local raidPlatoon = self.Raid or self.ZoneType == 'raid'

            if raidPlatoon then
                local mainZoneID = aiBrain.BuilderManagers['MAIN'] and aiBrain.BuilderManagers['MAIN'].ZoneID
                local raidDefendingBase = raidPlatoon and StateUtils.IsZoneInOrAdjacentToRNG(aiBrain, 'Land', self.ZoneID, mainZoneID, self.Pos)
                --LOG('Raid platoon is retreating from a threat and not defending base')
                if not raidDefendingBase then
                    local raidObjective = self.RaidObjective or
                        (self.BuilderData and self.BuilderData.TargetZone and self.BuilderData)
                    local goalPosition = raidObjective and raidObjective.Position
                    local evasionPosition = StateUtils.FindSafeProgressWaypointRNG(
                        aiBrain, self, goalPosition, targetPosition, targetRange, self.EnemyRadius
                    )
                    if evasionPosition then
                        --LOG('We have evade position, goal position is '..tostring(repr(goalPosition)))
                        if not self.RaidObjective and raidObjective then
                            self.RaidObjective = raidObjective
                        end
                        self.RaidEvasionActive = true
                        local platUnits = self:GetPlatoonUnits()
                        for _, v in platUnits do
                            StateUtils.IssueNavigationMove(v, evasionPosition)
                        end
                        self:LogDebug(string.format('We are moving to our avoid position'))
                        coroutine.yield(30)
                        self.retreat = false
                        self.BuilderData = {
                            Position = goalPosition,
                            CutOff = 400,
                        }
                        self.dest = goalPosition
                        self:ChangeState(self.Navigating)
                        return
                    end
                end
            end
            local zoneRetreat
            if target and not target.Dead then
                local minTargetRange
                if targetRange then
                    minTargetRange = targetRange + 10
                end
                local avoidRange = math.max(minTargetRange or 60)
                local targetPos = targetPosition
                avoidTargetPos = targetPos
                --IssueClearCommands(GetPlatoonUnits(self))
                local rx = self.Pos[1] - targetPos[1]
                local rz = self.Pos[3] - targetPos[3]
                local targetDistance = rx * rx + rz * rz
                zoneRetreat = aiBrain.IntelManager:GetClosestRetreatZone(aiBrain, self, false, targetPos, targetRange, controlRequired, nil, 'Land')
                local zonePos = zoneRetreat and zoneRetreat.pos
                local platUnits = self:GetPlatoonUnits()
                if targetDistance < targetRange * targetRange then
                    self:LogDebug(string.format('We are within enemy weapon range'))
                    if zonePos then
                        for _, v in platUnits do
                            StateUtils.IssueNavigationMove(v, zonePos)
                        end
                        self:LogDebug(string.format('We are moving straight to the closest zone'))
                        coroutine.yield(30)
                    else
                        local retreatPos = RUtils.AvoidLocation(targetPos, self.Pos, avoidRange)
                        for _, v in platUnits do
                            StateUtils.IssueNavigationMove(v, retreatPos)
                        end
                        coroutine.yield(30)
                    end
                else
                    self:LogDebug(string.format('We are outside of enemy weapon range'))
                    local targetCats = target.Blueprint.CategoriesHash
                    local attackStructure = false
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
                    if attackStructure then
                        for _, v in platUnits do
                            if v['rngdata'].Role ~= 'Artillery' and v['rngdata'].Role ~= 'Silo' then
                                if zoneRetreat then
                                    StateUtils.IssueNavigationMove(v, zonePos)
                                else
                                    local unitPos = v:GetPosition()
                                    local movePos = RUtils.lerpy(unitPos, targetPos, {targetDistance, targetDistance - self['rngdata'].MaxPlatoonWeaponRange })
                                    StateUtils.IssueNavigationMove(v, movePos)
                                end
                            end
                        end
                    else
                        if zoneRetreat then
                            self:LogDebug(string.format('We are retreating to the closest zone'))
                            for _, v in platUnits do
                                if not v.Dead then
                                    StateUtils.IssueNavigationMove(v, zonePos)
                                end
                            end
                        else
                            self:LogDebug(string.format('We are retreating home'))
                            for _, v in platUnits do
                                if not v.Dead then
                                    StateUtils.IssueNavigationMove(v, self.Home)
                                end
                            end
                        end
                    end
                end
                coroutine.yield(20)
            end
            if not zoneRetreat then
                zoneRetreat = aiBrain.IntelManager:GetClosestRetreatZone(aiBrain, self, false, avoidTargetPos, targetRange, controlRequired, nil, 'Land')
            end
            local location = zoneRetreat and zoneRetreat.pos
            if (not location) then
                self:LogDebug(string.format('We have no zone retreat position so will retreat to the closest base'))
                local closestBase = StateUtils.GetClosestBaseRNG(aiBrain, self, self.Pos)
                if closestBase then
                    --LOG('base only Closest base is '..closestBase)
                    location = aiBrain.BuilderManagers[closestBase].Position
                end
            end
            self.retreat = true
            self.BuilderData = {
                Position = location,
                CutOff = 400,
            }
            self.dest = self.BuilderData.Position
            self:LogDebug(string.format('We are going to navigate to somewhere '..tostring(repr(self.BuilderData.Position))))
            self:ChangeState(self.Navigating)
            return
        end,
    },

    Transporting = State {

        StateName = 'Transporting',
        StateColor = 'FFC400',

        --- The platoon avoids danger or attempts to reclaim if they are too close to avoid
        ---@param self AIPlatoonAdaptiveReclaimBehavior
        Main = function(self)
            --LOG('ZoneControl trying to use transport')
            local brain = self:GetBrain()
            local builderData = self.BuilderData
            if not builderData.Position then
                WARN('No position passed to ZoneControl')
                return false
            end
            local requestId = StateUtils.RequestTransportRNG(self, builderData.Position, 'Combat')
            if requestId then
                -- 2. THE WAITING LOOP
                local attached = false
                local timeout = 0
                local maxWait = 120 -- Ticks/Loops before we give up (approx 2 mins at 20-tick intervals)
                
                while timeout < maxWait do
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
                    if manager then
                        if not manager:GetRequestById(requestId) and not allAttached then
                            -- Request disappeared but we aren't attached? Transport probably died.
                            break 
                        end
                        if self.targetcandidates then
                            local candidateCount = 0
                            for _, candidate in self.targetcandidates do
                                if candidate and not candidate.Dead then
                                    candidateCount = candidateCount + 1
                                end
                            end
                            if candidateCount == 0 then
                                manager:RemoveRequest(requestId)
                                break
                            end
                        end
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
                self:LogDebug(string.format('platoon tried but didnt use transports'))
                coroutine.yield(20)
                if self.MovementLayer == 'Land' and self:CalculatePlatoonThreat('Surface', categories.AMPHIBIOUS + categories.HOVER) > 0 then
                    --LOG('This platoon has no transport but amphib surface threat')
                    if NavUtils.CanPathTo('Amphibious', self.Pos, builderData.Position) then
                        --LOG('This platoon can path to the position via amphib')
                        local amphibiousSurfaceUnits = {}
                        local amphibiousAntiAirUnits = {}
                        local units = self:GetPlatoonUnits()
                        for _, unit in units do
                            local unitCats = unit.Blueprint.CategoriesHash
                            if (unitCats.AMPHIBIOUS or unitCats.HOVER) and unitCats.DIRECTFIRE and not unitCats.ANTIAIR then
                                table.insert(amphibiousSurfaceUnits, unit)
                            elseif (unitCats.AMPHIBIOUS or unitCats.HOVER) and unitCats.ANTIAIR then
                                table.insert(amphibiousAntiAirUnits, unit)
                            end
                        end
                        --LOG('This platoon has this count of amphib surface fire units '..tostring(table.getn(amphibiousSurfaceUnits)))
                        if table.getn(amphibiousSurfaceUnits) > 0 then
                            --LOG('Creating new platoon')
                            local plat = brain:MakePlatoon('', 'none')
                            brain:AssignUnitsToPlatoon(plat, amphibiousSurfaceUnits, 'Attack', 'None')
                            brain:AssignUnitsToPlatoon(plat, amphibiousAntiAirUnits, 'Guard', 'None')
                            import("/mods/rngai/lua/ai/statemachines/platoon-land-zonecontrol.lua").AssignToUnitsMachine({ PlatoonData = self.PlatoonData }, plat, plat:GetPlatoonUnits())
                            coroutine.yield(2)
                        end
                    end
                end
                if self.Home and self.LocationType then
                    self:LogDebug(string.format('We have a home and location'))
                    local hx = self.Pos[1] - self.Home[1]
                    local hz = self.Pos[3] - self.Home[3]
                    local homeDistance = hx * hx + hz * hz
                    self:LogDebug(string.format('homeDistance is '..tostring(homeDistance)))
                    if homeDistance < 6400 and brain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint then
                        --self:LogDebug(string.format('No transport used and close to base, move to rally point'))
                        local rallyPoint = brain.BuilderManagers[self.LocationType].FactoryManager.RallyPoint
                        local rx = self.Pos[1] - rallyPoint[1]
                        local rz = self.Pos[3] - rallyPoint[3]
                        local rallyPointDist = rx * rx + rz * rz
                        self:LogDebug(string.format('rallyPoint Distance is '..tostring(rallyPointDist)))
                        if rallyPointDist > 144 then
                            self:LogDebug(string.format('Moving to rallypoint'))
                            local units = self:GetPlatoonUnits()
                            IssueMove(units, rallyPoint )
                        end
                        coroutine.yield(50)
                    end
                end
                self:LogDebug(string.format('Looping from transport to decide what to do'))
                self:ChangeState(self.DecideWhatToDo)
                return
            end
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Navigating = State {

        StateName = "Navigating",

        --- The platoon retreats from a threat
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            local aiBrain = self:GetBrain()
            local platoonUnits = GetPlatoonUnits(self)
            IssueClearCommands(platoonUnits)
            local pathmaxdist=0
            local lastfinalpoint=nil
            local lastfinaldist=0
            local minPathDistance = 120
            self.navigating = true
            if not self.path and self.BuilderData.Position and self.BuilderData.CutOff then
                self:LogDebug(string.format('No path yet, attempting to generate path to position'))
                local path, reason, distance, threats = AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, self.MovementLayer, self.Pos, self.BuilderData.Position, 5000, minPathDistance)
                --LOG(string.format('[RaidDiag] path platoon=%s from=(%s,%s) to=(%s,%s) nodes=%s reason=%s distance=%s', tostring(self), tostring(self.Pos[1]), tostring(self.Pos[3]), tostring(self.BuilderData.Position[1]), tostring(self.BuilderData.Position[3]), tostring(path and table.getn(path)), tostring(reason), tostring(distance)))
                if not path then
                    --self:LogDebug(string.format('We dont have a path after rechecking'))
                    if reason ~= "TooMuchThreat" then
                        --self:LogDebug(string.format('platoon is going to use transport'))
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
                    elseif (reason == "TooMuchThreat" and table.getn(threats) > 0) and NavUtils.CanPathTo(self.MovementLayer, self.Pos,self.BuilderData.Position) then
                        local alternativeStageZone = aiBrain.IntelManager:GetClosestZone(aiBrain, false, self.BuilderData.Position, false, true, 2)
                        if alternativeStageZone and aiBrain.Zones.Land.zones[alternativeStageZone].pos then
                            local alternativeStagePos = aiBrain.Zones.Land.zones[alternativeStageZone].pos
                            if NavUtils.CanPathTo(self.MovementLayer, self.Pos,alternativeStagePos) then
                                local rx = self.Pos[1] - alternativeStagePos[1]
                                local rz = self.Pos[3] -alternativeStagePos[3]
                                local stageDistance = rx * rx + rz * rz
                                if stageDistance > 2500 then
                                    path, reason, distance  = AIAttackUtils.PlatoonGeneratePathToRNG(self.MovementLayer, self.Pos, alternativeStagePos, 300, 20)
                                end
                            end
                        end
                    end
                end
                self.path = path
                if not self.path then
                    self:LogDebug(string.format('We dont have a path, looping back to DecideWhatToDo'))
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
                            coroutine.yield(50)
                        end
                    end
                    coroutine.yield(30)
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                self:LogDebug(string.format('We have a path after checking'))
            end

            while PlatoonExists(aiBrain, self) do
                coroutine.yield(1)
                if StateUtils.ExitConditions(self,aiBrain) then
                    self.navigating=false
                    self.path=false
                    if self.retreat then
                        if self.RaidEvasionActive then
                            self.RaidEvasionActive = false
                        else
                            local ignoreRaid = true
                            if self.PlatoonStrengthNone or self.PlatoonStrengthNone then
                                ignoreRaid = false
                            end
                            StateUtils.MergeWithNearbyPlatoonsRNG(self, 'LandMergeStateMachine', 80, 35, false, ignoreRaid)
                        end
                        self.retreat = false
                    end
                    coroutine.yield(10)
                    self:LogDebug(string.format('Navigating exit condition met, decidewhattodo'))
                    self:ChangeState(self.DecideWhatToDo)
                    return
                else
                    coroutine.yield(10)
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
                        self.path=AIAttackUtils.PlatoonGenerateSafePathToRNG(aiBrain, self.MovementLayer, self.Pos, self.path[nodenum], 5000, minPathDistance)
                        coroutine.yield(10)
                        continue
                    end
                end
                if (self.dest and not NavUtils.CanPathTo(self.MovementLayer, self.Pos,self.dest)) or (self.path and GetTerrainHeight(self.path[nodenum][1],self.path[nodenum][3])<GetSurfaceHeight(self.path[nodenum][1],self.path[nodenum][3])) then
                    self.navigating=false
                    self.path=nil
                    coroutine.yield(15)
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
                                    if v['rngdata'].Role=='Scout' then
                                        StateUtils.IssueNavigationMove(v, self.Pos)
                                    elseif v['rngdata'].Role=='Sniper' or v['rngdata'].Role=='Support' then
                                        local movePos = RUtils.lerpy(self.Pos,self.dest,{VDist3(self.dest,self.Pos),v['rngdata'].MaxWeaponRange/7+math.sqrt(platoonNum)})
                                        StateUtils.IssueNavigationMove(v, movePos)
                                    else
                                        local movePos = RUtils.lerpy(self.Pos,self.dest,{VDist3(self.dest,self.Pos),v['rngdata'].MaxWeaponRange/4+math.sqrt(platoonNum)})
                                        StateUtils.IssueNavigationMove(v, movePos)
                                    end
                                    spread=spread+VDist3Sq(unitPos,self.Pos)/v['rngdata'].MaxWeaponRange/v['rngdata'].MaxWeaponRange
                                    snum=snum+1
                                else
                                    if v['rngdata'].Role=='Scout' then
                                        StateUtils.IssueNavigationMove(v, self.Pos)
                                    elseif v['rngdata'].Role=='Sniper' or v['rngdata'].Role=='Support' then
                                        local movePos = RUtils.lerpy(self.Pos,self.Home,{VDist3(self.Home,self.Pos),v['rngdata'].MaxWeaponRange/7+math.sqrt(platoonNum)})
                                        StateUtils.IssueNavigationMove(v, movePos)
                                    else
                                        local movePos = RUtils.lerpy(self.Pos,self.Home,{VDist3(self.Home,self.Pos),v['rngdata'].MaxWeaponRange/4+math.sqrt(platoonNum)})
                                        StateUtils.IssueNavigationMove(v, movePos)
                                    end
                                    spread=spread+VDist3Sq(unitPos,self.Pos)/v['rngdata'].MaxWeaponRange/v['rngdata'].MaxWeaponRange
                                    snum=snum+1
                                end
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
                if self.path then
                    nodenum=RNGGETN(self.path)
                    if nodenum>=3 then
                        self.dest={self.path[3][1],self.path[3][2],self.path[3][3]}
                        for _, v in attack do
                            StateUtils.IssueNavigationMove(v, self.dest)
                        end
                        StateUtils.SpreadMove(supportsquad,StateUtils.Midpoint(self.path[1],self.path[2],0.2))
                        StateUtils.SpreadMove(scouts,StateUtils.Midpoint(self.path[1],self.path[2],0.15))
                        StateUtils.SpreadMove(aa,StateUtils.Midpoint(self.path[1],self.path[2],0.1))
                    else
                        --self:LogDebug(string.format('ZoneControl final movement'..nodenum))
                        self.dest=self.BuilderData.Position
                        for _,v in platoonUnits do
                            StateUtils.IssueNavigationMove(v, self.dest)
                        end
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
                coroutine.yield(20)
            end
        end,
    },

    SupportUnit = State {

        StateName = 'SupportUnit',
        StateColor = 'FFC400',

        --- The platoon searches for a target
        ---@param self AIPlatoonLandCombatBehavior
        Main = function(self)
            if IsDestroyed(self) then
                return
            end
            local aiBrain = self:GetBrain()
            local platoonUnits = GetPlatoonUnits(self)
            IssueClearCommands(platoonUnits)
            --LOG('Scout support unit')
            local builderData = self.BuilderData
            local supportPos
            while not IsDestroyed(self) do
                coroutine.yield(1)
                self:LogDebug(string.format('AssistPlatoon'))
                if IsDestroyed(builderData.SupportPlatoon) then
                    self.BuilderData = {}
                    coroutine.yield(10)
                    self:LogDebug(string.format('AssistPlatoon is destroyed, DecideWhatToDo'))
                    self:ChangeState(self.DecideWhatToDo)
                end
                self:LogDebug(string.format('AssistPlatoon is alive, getting position'))
                supportPos = builderData.SupportPlatoon:GetPlatoonPosition()
                --RNGLOG('Move to support platoon position')
                if not supportPos then
                    self:LogDebug(string.format('No Support Pos, decidewhattodo'))
                    coroutine.yield(20)
                    self:ChangeState(self.DecideWhatToDo)
                    return
                end
                local platoonPos = self:GetPlatoonPosition()
                self:LogDebug(string.format('Current distance to support post '..tostring(VDist3Sq(supportPos, platoonPos))))
                if VDist3Sq(supportPos, platoonPos) > 100 then
                    local movePos = RUtils.AvoidLocation(supportPos, platoonPos, 2)
                    for _, v in platoonUnits do
                        if v and not v.dead then
                            StateUtils.IssueNavigationMove(v, movePos)
                        end
                    end
                else
                    --LOG('Current distance to support platoon '..tostring(VDist3Sq(supportPos, platoonPos)))
                    --LOG('Support platoon plan '..tostring(builderData.SupportPlatoon.MergeType))
                    --LOG('Low strength platoon is merging with another')
                    local merged = StateUtils.MergeIntoTargetPlatoonRNG(self, builderData.SupportPlatoon)
                    if merged then
                        return
                    end
                end
                coroutine.yield(20)
            end
            coroutine.yield(20)
            self:ChangeState(self.DecideWhatToDo)
            return
        end,
    },

    Visualize = function(self)
        local position = self:GetPlatoonPosition()
        local target = self.BuilderData.TargetZone
        if position and target then
            local aiBrain = self:GetBrain()
            local targetPosition = aiBrain.Zones.Land.zones[target].pos
            if self.ZoneType == 'raid' then
                DrawLinePop(position, targetPosition, 'FF0000')
            else
                DrawLinePop(position, targetPosition, '00FF00')
            end
        end
    end
}

---@param data { Behavior: 'AIBehavior' }
---@param units Unit[]
AssignToUnitsMachine = function(data, platoon, units)
    if units and not table.empty(units) then
        --if not platoon.VisualizeEnabled then
        --    platoon.VisualizeEnabled = true
        --    import('/mods/RNGAI/lua/AI/RNGDebug.lua').RegisterPlatoonForVisualization(platoon)
        --end
        -- meet platoon requirements
        --LOG('Assigning units to zone control')
        import("/lua/sim/navutils.lua").Generate()
        import("/lua/sim/markerutilities.lua").GenerateExpansionMarkers()
        -- create the platoon
        setmetatable(platoon, AIPlatoonBehavior)
        platoon.PlatoonData = data.PlatoonData
        local platoonthreat=0
        local platoonhealth=0
        local platoonhealthtotal=0
        if data.ZoneType then
            platoon.ZoneType = data.ZoneType
        else
            platoon.ZoneType = 'control'
        end
        local platoonUnits = platoon:GetPlatoonUnits()
        if platoonUnits then
            for _, v in platoonUnits do
                v.PlatoonHandle = platoon
                if not platoon.machinedata then
                    platoon.machinedata = {name = 'ZoneControl',id=v.EntityId}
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
        platoon:OnUnitsAddedToPlatoon()
        -- start the behavior
        ChangeState(platoon, platoon.Start)
    end
end

---@param data { Behavior: 'AIBehaviorZoneControl' }
---@param units Unit[]
StartZoneControlThreads = function(brain, platoon)
    brain:ForkThread(ZoneControlPositionThread, platoon)
    brain:ForkThread(StateUtils.ZoneUpdate, platoon)
    brain:ForkThread(ThreatThread, platoon)
end

---@param aiBrain AIBrain
---@param platoon AIPlatoon
ZoneControlPositionThread = function(aiBrain, platoon)
    while aiBrain:PlatoonExists(platoon) do
        local platBiasUnit = RUtils.GetPlatUnitEnemyBias(aiBrain, platoon)
        if platBiasUnit and not platBiasUnit.Dead then
            platoon.Pos=platBiasUnit:GetPosition()
        else
            platoon.Pos=GetPlatoonPosition(platoon)
        end
        coroutine.yield(5)
    end
end

ThreatThread = function(aiBrain, platoon)
    while aiBrain:PlatoonExists(platoon) do
        if IsDestroyed(platoon) then
            return
        end
        local currentPlatoonCount = 0
        local combatUnits = 0
        local supportUnits = 0
        local platoonUnits = platoon:GetPlatoonUnits()
        for _, unit in platoonUnits do
            local unitCats = unit.Blueprint.CategoriesHash
            currentPlatoonCount = currentPlatoonCount + 1
            if (unitCats.DIRECTFIRE or unitCats.INDIRECTFIRE) and not unitCats.SCOUT then
                combatUnits = combatUnits + 1
            end
            if unitCats.SHIELD or unitCats.STEALTHFIELD then
                supportUnits = supportUnits + 1
            end
        end
        if supportUnits > 0 and combatUnits < 1 then
            platoon.PlatoonStrengthNone = true
        else
            platoon.PlatoonStrengthNone = false
        end
        if currentPlatoonCount < 3 then
            platoon.PlatoonStrengthLow = true
        else
            platoon.PlatoonStrengthLow = false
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
        coroutine.yield(25)
    end
end