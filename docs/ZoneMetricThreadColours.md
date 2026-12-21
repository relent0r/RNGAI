# Zone Debug Color Cheat Sheet

## Core Scores
| Color | Hex Code | Field | Meaning |
| --- | --- | --- | --- |
| Blue | 0000FF | controlRadius | Static control score intensity |
| Red | ffFF0000 | raidRadius | Static raid score intensity |
| Spring Green | 00FF7F | defenseRadius | Static defense score intensity |

## Naval Coastal & Threat Rings
| Color | Hex Code | Field | Meaning |
| --- | --- | --- | --- |
| Orange | ffFFA500 | coastalBombardRadius | Coastal bombard value |
| Tomato | ffFF6347 | coastalRaidRadius | Coastal raid value |
| Deep Sky Blue | 00BFFF | coastalDefenseRadius | Coastal defense value |
| Crimson | ffDC143C | enemyNavalThreatRadius | Enemy naval threat |
| Lime Green | 32CD32 | friendlyAntiNavyRadius | Friendly anti-navy threat |

## Air Rings
| Color | Hex Code | Field | Meaning |
| --- | --- | --- | --- |
| Green | ff00FF00 | airSurfaceRadius | Air-surface score intensity |
| Magenta | ffFF00FF | airRiskRadius | Air risk |
| Hot Pink | FF69B4 | airSurfaceRisk | Air-surface risk |
| Red | ffFF0000 | airFighterThreat | Fighter threat (shares hex with raidRadius) |

## Paths, Frontlines & Active Selections
| Color | Hex Code | Field / Condition | Meaning |
| --- | --- | --- | --- |
| Yellow | ffFFFF00 | parentPos (DrawLinePop) | BFS path back to base |
| Orange-Red | ffFF4500 | lastSelectionType == 'raid' | Active raid target (double ring: r=6, r=8) |
| Cyan | ff00FFFF | lastSelectionType == 'control' | Active control target (double ring: r=6, r=8) |
| Magenta | ffFF00FF | Other lastSelectionType | Other active target (double ring: r=6, r=8) |
| Cyan | 00FFFF | modeConfig.naval | Current naval frontline zone (r=10) |
| White | FFFFFF | modeConfig.air / modeConfig.land | Current land/air frontline zone (r=10) |