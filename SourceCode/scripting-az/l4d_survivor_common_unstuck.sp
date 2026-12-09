/*
 * Survivor Common Unstuck
 *
 * A smoker drag can end with the survivor inside a clump of common infected. (通常是因為使用l4d_collision_adjustments，倖存者被smoker拉走期間與普通的感染者沒有碰撞)
 * Survivor movement treats L4D1 commons as solid, so the survivor cannot move,
 * the engine's CGameMovement::CheckStuck counts m_StuckLast up, and after 5 s it
 * warps the survivor onto the nearest living teammate ("Teleported stuck
 * player"). Commons attacking a stuck survivor stand still, so nothing frees him
 * first.
 *
 * Seen in matches 675 (farm02, 10-13), 689 (hospital03, 10-15) and 1370
 * (drainage, 12-04; KoRn's "another teleport during tank"): a smoker drag, then
 * 5.7-6.0 s frozen with live commons 4-26 u from the survivor's origin, world
 * hull clear, then a 200-500 u warp onto a teammate. About 1 in 2,000 halves.
 *
 * Fix: 5 Hz, a living survivor who is not pinned, incapped or hanging, walking,
 * has not moved and is in the engine's stuck state (m_StuckLast > 0) for 0.6 s
 * gets every living common that overlaps his hull killed (world damage, nobody
 * is credited). Nothing is ever teleported. A stuck survivor with no common in
 * him is logged only (what the hull hit), for later.
 *
 * Log: logs/survivor_stuck.log
 *   KILL "name" at=x y z commons=N stucklast=K (still blocked by <what> | free)
 *   STUCK "name" at=x y z stucklast=K hit=<what> (no commons, log only)
 */
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.1"

#define MASK_SURVIVOR_MOVE 0x14a0b	// CTerrorGameMovement::PlayerSolidMask for survivors
#define STUCK_TICKS 3				// 5 Hz: 0.6 s frozen in the engine's stuck state
#define MAX_COMMONS 32

ConVar g_cvEnabled;
char g_sLog[PLATFORM_MAX_PATH];
float g_vLastPos[MAXPLAYERS + 1][3];
int g_iStuckTicks[MAXPLAYERS + 1];
float g_fLastNoCommonLog[MAXPLAYERS + 1];

// Filled by the trace filter: commons whose bounds overlap the hull.
int g_iCommons[MAX_COMMONS];
int g_iCommonCount;
int g_iSelf;
float g_vHullMin[3], g_vHullMax[3];	// survivor hull in world space, set by CollectCommons

bool bLate;
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	EngineVersion test = GetEngineVersion();
	
	if( test != Engine_Left4Dead )
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 1.");
		return APLRes_SilentFailure;
	}

	bLate = late;
	return APLRes_Success;
}

public Plugin myinfo =
{
	name = "Survivor Common Unstuck",
	author = "Malevolence",
	description = "Kills the common infected a stuck survivor is inside, before the engine warps him onto a teammate",
	version = PLUGIN_VERSION,
	url = "https://riversidepug.com"
};

#define MAXENTITIES                   2048
bool g_bIsCommon[MAXENTITIES + 1];

public void OnPluginStart()
{
	g_cvEnabled = CreateConVar("l4d_survivor_common_unstuck", "1", "1 = kill living commons inside a survivor who has been stuck 0.6 s, 0 = log only.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	CreateConVar("l4d_survivor_common_unstuck_version", PLUGIN_VERSION, "Survivor Common Unstuck version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
	BuildPath(Path_SM, g_sLog, sizeof(g_sLog), "logs/survivor_stuck.log");
	CreateTimer(0.2, Timer_Check, _, TIMER_REPEAT);

	if(bLate)
	{
		LateLoad();
	}
}

void LateLoad()
{
    int entity;
    char classname[36];

    entity = INVALID_ENT_REFERENCE;
    while ((entity = FindEntityByClassname(entity, "infected")) != INVALID_ENT_REFERENCE)
    {
        if (entity < 0)
            continue;

        GetEntityClassname(entity, classname, sizeof(classname));
        OnEntityCreated(entity, classname);
    }
}

public void OnClientPutInServer(int client)
{
	g_iStuckTicks[client] = 0;
	g_fLastNoCommonLog[client] = 0.0;
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (!IsValidEntityIndex(entity))
		return;

	g_bIsCommon[entity] = false;
	switch (classname[0])
	{
		case 'i':
		{
			if (StrEqual(classname, "infected"))
			{
				g_bIsCommon[entity] = true;
			}
		}
	}
}

Action Timer_Check(Handle timer)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != 2 || !IsPlayerAlive(i))
		{
			g_iStuckTicks[i] = 0;
			continue;
		}
		float pos[3];
		GetClientAbsOrigin(i, pos);
		bool frozen = GetVectorDistance(pos, g_vLastPos[i]) < 1.0;
		g_vLastPos[i] = pos;
		if (!frozen || !Eligible(i) || GetEntProp(i, Prop_Data, "m_StuckLast") <= 0)
		{
			g_iStuckTicks[i] = 0;
			continue;
		}
		if (++g_iStuckTicks[i] < STUCK_TICKS)
			continue;
		g_iStuckTicks[i] = 0;
		Unstick(i, pos);
	}
	return Plugin_Continue;
}

bool Eligible(int client)
{
	if (GetEntityMoveType(client) != MOVETYPE_WALK)
		return false;
	if (GetEntProp(client, Prop_Send, "m_isIncapacitated") || GetEntProp(client, Prop_Send, "m_isHangingFromLedge"))
		return false;
	if (GetEntPropEnt(client, Prop_Send, "m_tongueOwner") > 0 || GetEntPropEnt(client, Prop_Send, "m_pounceAttacker") > 0)
		return false;
	return true;
}

void Unstick(int client, const float pos[3])
{
	int stuckLast = GetEntProp(client, Prop_Data, "m_StuckLast");
	CollectCommons(client, pos);

	if (g_iCommonCount == 0)
	{
		// m_StuckLast can stay up on a survivor who is free but standing still,
		// so log only a real block, at most every 5 s per survivor.
		float now = GetGameTime();
		if (now - g_fLastNoCommonLog[client] < 5.0 && g_fLastNoCommonLog[client] > 0.0)
			return;
		char hit[64];
		HullHit(client, pos, hit, sizeof(hit));
		if (StrEqual(hit, "free"))
			return;
		g_fLastNoCommonLog[client] = now;
		char map[64];
		GetCurrentMap(map, sizeof(map));
		LogToFileEx(g_sLog, "STUCK map=%s \"%N\" at=%.1f %.1f %.1f stucklast=%d hit=%s (no commons, log only)",
			map, client, pos[0], pos[1], pos[2], stuckLast, hit);
		return;
	}

	int killed = 0;
	if (g_cvEnabled.BoolValue)
	{
		for (int k = 0; k < g_iCommonCount; k++)
		{
			int ent = EntRefToEntIndex(g_iCommons[k]);
			if (ent == INVALID_ENT_REFERENCE || GetEntProp(ent, Prop_Data, "m_iHealth") <= 0)
				continue;
			SDKHooks_TakeDamage(ent, 0, 0, float(GetEntProp(ent, Prop_Data, "m_iHealth")) + 100.0, DMG_GENERIC);
			killed++;
		}
	}

	char after[64];
	HullHit(client, pos, after, sizeof(after));
	char map[64];
	GetCurrentMap(map, sizeof(map));
	LogToFileEx(g_sLog, "%s map=%s \"%N\" at=%.1f %.1f %.1f commons=%d killed=%d stucklast=%d after=%s",
		g_cvEnabled.BoolValue ? "KILL" : "KILL(log only)", map, client, pos[0], pos[1], pos[2],
		g_iCommonCount, killed, stuckLast, after);
}

// Every living common whose bounds overlap the survivor's hull, by the same
// mask survivor movement uses. The filter records commons and lets the trace
// pass through them, so the trace visits all of them.
void CollectCommons(int client, const float pos[3])
{
	float mins[3], maxs[3];
	GetClientMins(client, mins);
	GetClientMaxs(client, maxs);
	for (int k = 0; k < 3; k++)
	{
		g_vHullMin[k] = pos[k] + mins[k];
		g_vHullMax[k] = pos[k] + maxs[k];
	}
	g_iCommonCount = 0;
	g_iSelf = client;
	TR_TraceHullFilter(pos, pos, mins, maxs, MASK_SURVIVOR_MOVE, TraceFilter_Collect, client);
}

bool TraceFilter_Collect(int entity, int contentsMask, any self)
{
	if (entity == g_iSelf || (entity >= 1 && entity <= MaxClients))
		return false;
	// The filter also sees commons that are only near the hull (broad phase),
	// so keep a common only when its box really overlaps the survivor's.
	// Commons are SOLID_BBOX, so the box test is exact.
	if (IsValidEntityIndex(entity) && g_bIsCommon[entity] && g_iCommonCount < MAX_COMMONS
		&& GetEntProp(entity, Prop_Data, "m_iHealth") > 0 && OverlapsSurvivor(entity))
		g_iCommons[g_iCommonCount++] = EntIndexToEntRef(entity);
	return false;	// collect only; HullHit names what else blocks
}


bool OverlapsSurvivor(int entity)
{
	float o[3], mins[3], maxs[3];
	GetEntPropVector(entity, Prop_Data, "m_vecAbsOrigin", o);
	GetEntPropVector(entity, Prop_Send, "m_vecMins", mins);
	GetEntPropVector(entity, Prop_Send, "m_vecMaxs", maxs);
	for (int k = 0; k < 3; k++)
	{
		if (o[k] + maxs[k] <= g_vHullMin[k] || o[k] + mins[k] >= g_vHullMax[k])
			return false;
	}
	return true;
}

// What the survivor hull at pos starts inside, ignoring players and dead commons.
void HullHit(int client, const float pos[3], char[] out, int maxlen)
{
	float mins[3], maxs[3];
	GetClientMins(client, mins);
	GetClientMaxs(client, maxs);
	g_iSelf = client;
	Handle tr = TR_TraceHullFilterEx(pos, pos, mins, maxs, MASK_SURVIVOR_MOVE, TraceFilter_Blockers, client);
	if (!TR_StartSolid(tr))
	{
		strcopy(out, maxlen, "free");
	}
	else
	{
		int ent = TR_GetEntityIndex(tr);
		if (ent <= 0)
		{
			strcopy(out, maxlen, "world");
		}
		else
		{
			char cls[32], model[64];
			GetEdictClassname(ent, cls, sizeof(cls));
			GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
			Format(out, maxlen, "%s:%s", cls, model);
		}
	}
	delete tr;
}

bool TraceFilter_Blockers(int entity, int contentsMask, any self)
{
	if (entity == g_iSelf || (entity >= 1 && entity <= MaxClients))
		return false;
	if (IsValidEntityIndex(entity) && g_bIsCommon[entity] && GetEntProp(entity, Prop_Data, "m_iHealth") <= 0)
		return false;
	return true;
}

bool IsValidEntityIndex(int entity)
{
	return (MaxClients+1 <= entity <= MAXENTITIES);
}