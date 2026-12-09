/*
 * l4d_killzone_nomobs
 *
 * Some maps have nav areas inside a lethal trigger_hurt (mc6m1_riverbank's river: match 1411,
 * 2026-12-07, a boom's 28 commons spawned in the water and the trigger killed 25 the same second;
 * match 1400 the day before lost ~25 the same way). The director never checks triggers when it
 * picks mob spawn areas. This plugin marks every nav area whose ground sits inside an enabled,
 * lethal trigger_hurt as NAV_SPAWN_NO_MOBS, which the mob area search (and l4d_boomer_horde_fix
 * placement) already skips. An area counts when any point of a 3x3 grid over it, at its floor
 * height, is inside the trigger's box AND a floor-to-body-height ray touches the trigger brush
 * (c13m3_memorialbridge: the box held 741 areas, the brush 10, all already no-mobs in the nav).
 *
 * Rig (standalone server.so, 128 tick), replay of match 1411's 21:22 boom, commons within 120 u
 * of the victim in 15 s: off 0 (4/4 runs, 28 of 28 killed by the river each time), on median
 * ~19 (12 runs, 8-25); 0 of 168 boom commons spawned in a marked area. Remaining river deaths are
 * commons spawned on high ground that path down into the water. Survey of 58 maps: marks areas
 * only on c6m1_riverbank and mc6m1_riverbank (111 each).
 *
 * Works on any map. Applied at every round start (idempotent: it only ORs one flag).
 * Not covered: wanderers walking into the water on their own, and triggers a map enables later.
 *
 * Off: l4d_killzone_nomobs 0 (takes effect at the next round start; flags already set stay
 * until the map changes).
 */
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION "1.0-riverside1"
#define BODY_HEIGHT 64.0   // a common standing on the area floor touches a trigger anywhere from its feet to this height
#define MAX_ZONES 64

public Plugin myinfo =
{
	name = "L4D kill zone no-mobs",
	author = "Malevolence",
	description = "Stops hordes spawning in nav areas inside a lethal trigger_hurt",
	version = PLUGIN_VERSION,
	url = ""
};

ConVar g_cvEnabled, g_cvMinDamage;
float g_fZoneMin[MAX_ZONES][3], g_fZoneMax[MAX_ZONES][3];
int g_iZoneEnt[MAX_ZONES];
int g_iZones;
ArrayList g_aMarked;   // areas this plugin flagged on the current map
bool g_bBrushTest = true;
int g_iBoxHits, g_iBrushHits;

public void OnPluginStart()
{
	CreateConVar("l4d_killzone_nomobs_version", PLUGIN_VERSION, "l4d_killzone_nomobs version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
	g_cvEnabled = CreateConVar("l4d_killzone_nomobs", "1", "1 = nav areas inside a lethal trigger_hurt get no mob spawns", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvMinDamage = CreateConVar("l4d_killzone_nomobs_min_damage", "100", "trigger_hurt damage at or above this counts as lethal", FCVAR_NONE, true, 1.0);
	g_aMarked = new ArrayList();
	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	RegAdminCmd("sm_killzone_list", Cmd_List, ADMFLAG_ROOT, "List lethal trigger_hurt volumes and the nav areas marked no-mobs");
	RegAdminCmd("sm_killzone_area", Cmd_Area, ADMFLAG_ROOT, "sm_killzone_area <nav area id>: its extent, spawn flags and whether it counts as in a kill zone");
}

public void OnMapEnd()
{
	g_aMarked.Clear();
	g_iZones = 0;
}

public void OnMapStart()
{
	g_aMarked.Clear();
	CreateTimer(2.0, Timer_Apply, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	// map entities are respawned at a round restart; wait for them
	CreateTimer(1.0, Timer_Apply, _, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_Apply(Handle timer)
{
	if (g_cvEnabled.BoolValue)
		Apply(true);
	return Plugin_Stop;
}

// World-space box of a brush entity, rotation included.
void EntityWorldBox(int ent, float wmin[3], float wmax[3])
{
	float origin[3], ang[3], mins[3], maxs[3];
	GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", origin);
	GetEntPropVector(ent, Prop_Data, "m_angAbsRotation", ang);
	GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
	GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
	if (ang[0] == 0.0 && ang[1] == 0.0 && ang[2] == 0.0)
	{
		AddVectors(origin, mins, wmin);
		AddVectors(origin, maxs, wmax);
		return;
	}
	float fwd[3], right[3], up[3];
	GetAngleVectors(ang, fwd, right, up);
	for (int k = 0; k < 3; k++)
	{
		wmin[k] = 999999.0;
		wmax[k] = -999999.0;
	}
	for (int c = 0; c < 8; c++)
	{
		float lx = (c & 1) ? maxs[0] : mins[0];
		float ly = (c & 2) ? maxs[1] : mins[1];
		float lz = (c & 4) ? maxs[2] : mins[2];
		float p[3];
		// Source: local y points left, GetAngleVectors gives right
		for (int k = 0; k < 3; k++)
		{
			p[k] = origin[k] + fwd[k] * lx - right[k] * ly + up[k] * lz;
			if (p[k] < wmin[k]) wmin[k] = p[k];
			if (p[k] > wmax[k]) wmax[k] = p[k];
		}
	}
}

// Collects the enabled lethal trigger_hurt volumes that can hurt commons. report >= 0: print each to that client (0 = server).
void CollectZones(int report)
{
	g_iZones = 0;
	float minDamage = g_cvMinDamage.FloatValue;
	int ent = -1;
	while ((ent = FindEntityByClassname(ent, "trigger_hurt")) != -1)
	{
		float damage = GetEntPropFloat(ent, Prop_Data, "m_flDamage");
		bool disabled = GetEntProp(ent, Prop_Data, "m_bDisabled") != 0;
		int flags = GetEntProp(ent, Prop_Data, "m_spawnflags");
		char filter[64];
		GetEntPropString(ent, Prop_Data, "m_iFilterName", filter, sizeof(filter));
		// spawnflags: 2 = NPCs, 64 = everything; commons are neither clients nor physics
		bool hitsCommons = (flags & (2 | 64)) != 0;
		bool use = damage >= minDamage && !disabled && hitsCommons && filter[0] == '\0' && g_iZones < MAX_ZONES;
		float wmin[3], wmax[3];
		EntityWorldBox(ent, wmin, wmax);
		if (report >= 0)
			ReplyToCommand(report, "[killzone] trigger_hurt #%d damage %.0f disabled %d flags %d filter '%s' box (%.0f %.0f %.0f)-(%.0f %.0f %.0f) %s",
			               ent, damage, disabled, flags, filter, wmin[0], wmin[1], wmin[2], wmax[0], wmax[1], wmax[2], use ? "USED" : "skipped");
		if (!use)
			continue;
		g_fZoneMin[g_iZones] = wmin;
		g_fZoneMax[g_iZones] = wmax;
		g_iZoneEnt[g_iZones] = ent;
		g_iZones++;
	}
}

// p is a point on the floor: true when a common standing there would overlap a zone
// (mc6m1_riverbank: river floor -88, trigger top -79, so only the feet are inside).
// The box test is a first cut; the trigger's own brush then has to touch a vertical ray from the
// floor up to body height, so a brush smaller than its box (sloped or L-shaped) is not overcounted.
bool InZone(const float p[3])
{
	for (int z = 0; z < g_iZones; z++)
	{
		if (p[0] >= g_fZoneMin[z][0] && p[0] <= g_fZoneMax[z][0]
		    && p[1] >= g_fZoneMin[z][1] && p[1] <= g_fZoneMax[z][1]
		    && p[2] <= g_fZoneMax[z][2] && p[2] + BODY_HEIGHT >= g_fZoneMin[z][2])
		{
			g_iBoxHits++;
			if (!g_bBrushTest || TouchesBrush(g_iZoneEnt[z], p))
				return true;
		}
	}
	return false;
}

bool TouchesBrush(int ent, const float p[3])
{
	float top[3], bottom[3];
	top = p; bottom = p;
	top[2] += BODY_HEIGHT;
	bottom[2] -= 2.0;
	TR_ClipRayToEntity(top, bottom, MASK_ALL, RayType_EndPoint, ent);
	if (TR_DidHit() || TR_StartSolid())
	{
		g_iBrushHits++;
		return true;
	}
	return false;
}

// An area counts when any point of a 3x3 grid over it (corners, edge middles, centre), at the
// area's own floor height there, is inside a zone. Commons spawn anywhere in an area, and bank
// areas slope into the water (mc6m1_riverbank areas 778 and 14280: centre on the bank, the low
// side in the river; a centre-only test missed them and the rig still lost ~10 commons a boom).
bool AreaInZone(Address area)
{
	float nw[3], se[3];
	L4D_NavArea_GetCorner(area, NORTH_WEST, nw);
	L4D_NavArea_GetCorner(area, SOUTH_EAST, se);
	float p[3];
	for (int i = 0; i < 3; i++)
	{
		for (int j = 0; j < 3; j++)
		{
			p[0] = nw[0] + (se[0] - nw[0]) * 0.5 * float(i);
			p[1] = nw[1] + (se[1] - nw[1]) * 0.5 * float(j);
			p[2] = 0.0;
			p[2] = L4D_NavArea_GetZ(area, p);
			if (InZone(p))
				return true;
		}
	}
	return false;
}

int Apply(bool log)
{
	CollectZones(-1);
	if (g_iZones == 0)
		return 0;
	ArrayList areas = new ArrayList();
	L4D_GetAllNavAreas(areas);
	// a ray that never touches a trigger brush would mean the brush test is not working here
	// (it does on mc6m1_riverbank); fall back to the boxes rather than mark nothing
	g_bBrushTest = true;
	g_iBoxHits = 0; g_iBrushHits = 0;
	for (int i = 0; i < areas.Length; i++)
		AreaInZone(areas.Get(i));
	int boxHits = g_iBoxHits, brushHits = g_iBrushHits;
	g_bBrushTest = !(boxHits > 0 && brushHits == 0);
	int added, already;
	for (int i = 0; i < areas.Length; i++)
	{
		Address area = areas.Get(i);
		if (!AreaInZone(area))
			continue;
		int attrs = L4D_GetNavArea_SpawnAttributes(area);
		if (attrs & NAV_SPAWN_NO_MOBS)
		{
			already++;
			continue;
		}
		L4D_SetNavArea_SpawnAttributes(area, attrs | NAV_SPAWN_NO_MOBS);
		g_aMarked.Push(area);
		added++;
	}
	int total = areas.Length;
	delete areas;
	if (log)
	{
		char map[64];
		GetCurrentMap(map, sizeof(map));
		LogMessage("(KILLZONE) %s: %d lethal trigger_hurt, %d nav areas set no-mobs now, %d already no-mobs (%d marked by this plugin this map, %d areas; box points %d, brush points %d%s)",
		           map, g_iZones, added, already, g_aMarked.Length, total, boxHits, brushHits, g_bBrushTest ? "" : ", BRUSH TEST OFF: boxes only");
	}
	return added;
}

public Action Cmd_List(int client, int args)
{
	CollectZones(client);
	int marked;
	for (int i = 0; i < g_aMarked.Length; i++)
	{
		Address area = g_aMarked.Get(i);
		float c[3];
		L4D_GetNavAreaCenter(area, c);
		bool still = (L4D_GetNavArea_SpawnAttributes(area) & NAV_SPAWN_NO_MOBS) != 0;
		if (still)
			marked++;
		if (args > 0)
			ReplyToCommand(client, "[killzone] area %d at %.0f %.0f %.0f no-mobs %d", L4D_GetNavAreaID(area), c[0], c[1], c[2], still);
	}
	ReplyToCommand(client, "[killzone] %d zones used, %d areas marked by this plugin, %d still no-mobs", g_iZones, g_aMarked.Length, marked);
	return Plugin_Handled;
}

public Action Cmd_Area(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "usage: sm_killzone_area <nav area id>");
		return Plugin_Handled;
	}
	int want = GetCmdArgInt(1);
	CollectZones(-1);
	ArrayList areas = new ArrayList();
	L4D_GetAllNavAreas(areas);
	for (int i = 0; i < areas.Length; i++)
	{
		Address area = areas.Get(i);
		if (L4D_GetNavAreaID(area) != want)
			continue;
		float nw[3], se[3], c[3];
		L4D_NavArea_GetCorner(area, NORTH_WEST, nw);
		L4D_NavArea_GetCorner(area, SOUTH_EAST, se);
		L4D_GetNavAreaCenter(area, c);
		int attrs = L4D_GetNavArea_SpawnAttributes(area);
		ReplyToCommand(client, "[killzone] area %d nw (%.0f %.0f %.0f) se (%.0f %.0f %.0f) centre (%.0f %.0f %.0f) spawn attrs %d no-mobs %d in zone %d",
		               want, nw[0], nw[1], nw[2], se[0], se[1], se[2], c[0], c[1], c[2], attrs, (attrs & NAV_SPAWN_NO_MOBS) != 0, AreaInZone(area));
	}
	delete areas;
	return Plugin_Handled;
}
