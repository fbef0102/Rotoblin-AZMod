#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>
#include <profiler>

#define PLUGIN_VERSION "0.4.6-riverside1"

/**
 * l4d_boomer_horde_fix - every boom brings a full horde that actually arrives.
 *
 * Owner report 2026-11-06 (Grma, PUG 1004 and 1037 on Passifice): some booms
 * bring almost no commons, others feel like all 30. Cause, from the source
 * rebuild (NextBotManager::OnSurvivorVomitedUpon): when a survivor is vomited
 * on, every living common within z_notice_it_range (1500, straight line,
 * through floors) is told to attack and counted, and only
 * z_mob_spawn_max_size (28) minus that count is spawned new. With 28 in range
 * nothing new spawns ("(MOB) 30 wanderers grabbed", no "will make" line).
 * Commons a floor away or stuck on a ledge count fully but take 20-40 s to
 * arrive or never do. Dallas logs: zero-new booms on 59% of NM4, 49% of DA2,
 * 48% of bedlam. Rig on bedlam: mid-map about half the grabbed commons
 * arrived within 40 s.
 *
 * Fix: just before the game counts (left4dhooks pre-forward on
 * CTerrorPlayer::OnVomitedUpon), remove each in-range common that cannot get
 * there soon: nav travel distance to the victim over
 * l4d_boomer_horde_fix_travel, or no path at all. Removal only happens at the
 * end of the frame, so the game still counts those commons; the post-forward
 * then raises the pending mob by the number removed through
 * ZombieManager::SpawnITMob, so the fresh mob is 28 minus the commons that
 * really are on their way. A common is never removed if a
 * survivor can see it, if it is within l4d_boomer_horde_fix_guard of any
 * survivor, or if it is under 3 s old (so a boom that covers several
 * survivors does not throw away the mob it just spawned). Commons out of
 * range are left to the engine's own cull, which already removes unseen
 * calm commons while a mob waits for room under z_common_limit.
 *
 * Each vomit with a removal logs a "(BOOMHORDE)" line to the game log, next
 * to the engine's "(MOB)" lines.
 *
 * 0.2 (PUG 1060, farm02): the vomit stream calls OnVomitedUpon on the same
 * victim several times in a row (7 calls in 0.08 s there). The engine only
 * spawns on the first, but 0.1 re-found the same 15 commons each time (still
 * alive, removal pending), and each post-forward raised the pending mob by
 * another 15: one boom became a mob of 117. Now the plugin acts only when the
 * engine itself will count (the victim's m_itTimer has run out, the same test
 * CTerrorPlayer::OnVomitedUpon makes before NextBotManager::
 * OnSurvivorVomitedUpon), and a common already slated for removal is never
 * counted or added again (the BOOMHORDE line reports any still pending).
 *
 * 0.2.1: "already removed" is the engine's EFL_KILLME flag, not a plugin
 * array. RemoveEntity runs UpdateOnRemove at once, so OnEntityDestroyed fires
 * immediately while the common stays in the entity list until the frame ends;
 * 0.2's array was cleared there, and a boomer splash covering several
 * survivors in one frame replaced the same commons once per victim (rig: two
 * victims, 30 replaced twice, pending 60).
 *
 * Also 0.2: NavAreaTravelDistance only finds the goal when it lies over a nav
 * area, so a victim on a car roof, ledge or prop (Double at z 176 on farm02)
 * made every common "no path" and nearly all of them were replaced. When the
 * victim is not over nav, the walk is measured to the centre of the victim's
 * last known nav area instead; if that area is not near the victim either,
 * nothing is replaced.
 *
 * 0.3 (owner 2026-11-07, Suicide Blitz 2, PUG on Dallas): a boom in the start
 * saferoom during a tank run back brought no commons at all. Every nav area a
 * survivor has seen is marked cleared (TerrorNavArea::MarkAreaCleared), and
 * the mob spawn search (ZombieManager::AccumulateSpawnAreaCollection) skips
 * cleared areas through IsSpawningAllowed. Survivors who fall back through
 * ground they already walked leave the game nowhere to spawn: "MOB SPAWN
 * ERROR: Empty spawn area set" every frame, and the mob waits until the
 * boundary creep (z_boundary_clear_type 1) has uncleared areas again: 22 s
 * there, after the tank was dead. Stock on every map (Dallas logs: farm,
 * hospital, airport, cwm1, c1m1), mostly at the start saferoom.
 * z_dont_clear 1 would stop the marking everywhere and let every horde come
 * back behind the survivors, so instead: after a counted vomit, the plugin
 * watches for the failure itself. SpawnITMob only sets the mob up (location
 * IT, no area); ZombieManager::StartFrame calls ChooseMobSpawnAreas on the
 * next frame, and only its empty-set branch drops the location to ANYWHERE
 * (0) with no area chosen. CollectSpawnAreas keeps each result for 2 s, so
 * the first sighting only expires that cache; if the next poll, after a fresh
 * search, still shows the failure while commons are owed,
 * cleared areas no survivor can see, at least l4d_boomer_horde_fix_fallback_min
 * from every survivor and within z_spawn_range of the victim (the engine only
 * draws from survivors' active areas, which end there), are marked uncleared
 * for that one mob. When it is done (or after FALLBACK_TIMEOUT) their bits are
 * put back and TerrorNavMesh::OnAreaCleared re-seeds the boundary creep from
 * them, as a real clear would. Normal spawning, other hordes and wanderers are
 * untouched (wanderers need a culled count that clearing already zeroed).
 * Each fallback logs a "(BOOMHORDE)" line.
 *
 * 0.4.6 (owner 2026-12-07, match 1367 no_mercy_mirror 1 "boomer didn't spawn
 * horde"): the game often spawns the boom's mob 1000-1800 walk away, so it
 * arrives late or not at all. Fresh commons of the boom's own mob (at most its
 * size at the boom, so other hordes and wanderers are left alone) whose walk to
 * the victim is over l4d_boomer_horde_fix_place_trigger are moved to random
 * spots in nav areas 500-1000 walk from the victim (300 when those are full),
 * at least 250 from every survivor and out of every survivor's sight. A common a
 * survivor can see is never moved. Walk distances come from the plugin's own
 * map of the nav mesh around the victim (ladders not followed). Commons with no
 * spot or in sight are retried every 0.5 s for 20 s. All work is spread over
 * frames under l4d_boomer_horde_fix_budget ms per frame. Fixes the sight trace
 * counting a ray that hit the common itself as blocked. Rig, standalone
 * server.so, 8 runs, commons within 120 of the victim in 15 s, 0.3 -> 0.4.6
 * line: airport02 0 -> 11, mirror hospital 1 19.5 -> 26, airport01 12 -> 18,
 * airport03 6 -> 8.5; worst frame typically 0.3-0.6 ms. "(BOOMHORDE) placement"
 * lines in the SM log per boom.
 */

#define TEAM_SURVIVOR 2
#define MIN_AGE 3.0
#define EFL_KILLME 1   // UTIL_Remove has run; the entity goes away at the end of the frame
#define GOAL_SNAP 400.0   // furthest the last known area centre may be from the victim
#define WATCH_POLL 0.1         // how often a counted vomit's mob is checked for a failed spawn search
#define WATCH_TIME 15.0        // how long it is watched (the search only runs once there is room under z_common_limit)
#define FALLBACK_POLL 0.5
#define FALLBACK_TIMEOUT 20.0
#define PLACE_PER_AREA 3       // most moved commons put in one nav area, so a horde comes from several places
#define PLACE_PATHS 80          // most walk measurements one boom makes to find spots for moved commons
#define PLACE_POLL 0.25
#define SCAN_PER_FRAME 1000     // nav areas the spot search filters per frame
#define AREA_FAIL_MAX 1000      // (0.4.1 debug: effectively off; each common tries every area once instead)
#define PICK_TRIES 3
// 0.4.3 (from the 0.5i prototype): walk distances for the spot search come from a walk map, a
// Dijkstra search outwards from the victim's nav area built a few areas per step under the budget,
// instead of one L4D2_NavAreaTravelDistance per candidate (up to ~3 ms each on airport02/03, and a
// single call cannot be split across frames). Edge cost is the distance between area centres; an
// edge is used only when the outer area connects into the inner one (the way a common walks).
// Ladders are not followed (no left4dhooks native gives a ladder's ends), so areas reached only by
// ladder count as out of reach; one-way drops into the map are missed the same way.
#define FIELD_POPS 4            // areas settled per walk map step
#define CACHE_CHUNK 500         // nav areas cached per step (once per map)
#define MAX_AREA_ID 131072
#define PLACE_GUARD 250.0       // spots no closer than this (straight line) to any survivor; they are hidden anyway
#define WIDEN_MIN 300.0
// 0.4.5 (0.5i's retry pass, without its moving-victim rules): a far common that was in sight or found
// no hidden spot stays tracked and is tried again every RETRY_POLL until RETRY_TIME after the boom,
// with the first try's rules (still far, not visible now, a hidden spot in the band). A common is
// still moved at most once, so 0.5i's 3-moves and 3 s spacing limits do not come into play.
#define RETRY_POLL 0.5
#define RETRY_TIME 20.0         // fallback band: walk WIDEN_MIN..place_min, used only when the normal spots are full            // areas tried per common per frame before it waits for the next frame

// Offsets in the L4D1 server.so (from the source rebuild's field tables and disassembly)
#define ZM_MOB_SPAWN_AREA 0x144   // ZombieManager::m_mobSpawnArea, the area ChooseMobSpawnAreas picked
#define ZM_MOB_LOCATION 0x170     // ZombieManager::m_mobLocation: SpawnITMob sets 2, a failed search 0
#define ZM_ANYWHERE_CACHE 0xd8    // CollectSpawnAreas' 2 s cache timer for ANYWHERE: its timestamp
#define AREA_CLEARED_BITS 0x14d   // TerrorNavArea::m_clearedSurvivorBits, one bit per survivor who saw it
#define AREA_POTENTIAL_VIS 0x178  // TerrorNavArea::m_potentialSurvivorVisibility, survivors who may see it
// Areas the mob search rejects anyway (AccumulateSpawnAreaCollection), so never worth opening
#define SPAWN_SKIP (NAV_SPAWN_PLAYER_START | NAV_SPAWN_CHECKPOINT | NAV_SPAWN_NOT_CLEARABLE | NAV_SPAWN_NO_MOBS | NAV_SPAWN_RESCUE_VEHICLE | NAV_SPAWN_RESCUE_CLOSET)
#define AREA_ATTR_SKIP 0x30003

ConVar g_cvEnabled;
ConVar g_cvTravel;
ConVar g_cvGuard;
ConVar g_cvNoticeRange;
ConVar g_cvFallback;
ConVar g_cvFallbackMin;
ConVar g_cvSpawnRange;
ConVar g_cvPlace;
ConVar g_cvPlaceTrigger;
ConVar g_cvPlaceMin;
ConVar g_cvPlaceMax;
float g_fBorn[2049];   // game time each common was created
// 0.4 placement: fresh mob commons that spawn too far from the victim are moved closer
int g_iPlaceAdmitLeft;  // commons still to be taken as part of the boom's mob (its size at the boom); later ones are not ours
int g_iPlaceVictim;    // userid of the counted victim whose mob is being placed, 0 = none
float g_fPlaceUntil;
float g_vPlaceGoal[3];
ArrayList g_aSpots;    // candidate areas for this boom: [address]
//bool g_bSpotsBuilt;
int g_iSpotNext;
int g_iPlaced, g_iPlaceSeen, g_iPlaceNoSpot;
//int g_iCandCheap;//, g_iCandWalked;
// 0.4.1: the spot search and the moves run a little each frame under a time budget
ConVar g_cvBudget;
ArrayList g_aAllAreas;   // every nav area of the map, cached once per map
ArrayList g_aCand;       // [distance key, area] cheap-filtered candidates while the spot search runs
ArrayList g_aQueue;      // entity refs of fresh commons waiting to be checked
int g_iBuildStage;       // 0 idle, 1 area cache, 2 walk map, 4 picking spots, 3 done
int g_iScanNext;//, g_iWalkNext;
float g_vPlaceVictim[3];
float g_fSurv[MAXPLAYERS][3];
int g_iSurvCount;
int g_iPlaceSkipSeen;    // fresh commons not moved because a survivor could see them
Profiler g_hBudget;
float g_fWorstFrameMs;
float g_fFrameUsed;
Profiler g_hUnit;        // DEBUG: cost of single steps
float g_fMaxGetAll, g_fMaxScanFrame/*, g_fMaxWalk*/, g_fMaxCheck;
// 0.4.3 walk map
ArrayList g_aAreaRow;    // per cached area: [address, cx, cy, cz, spawnable]
int g_iRowOf[MAX_AREA_ID];   // area id -> row + 1
int g_iCacheNext;
bool g_bCacheReady, g_bFieldOk;
float g_fField[MAX_AREA_ID];
int g_iFieldGen[MAX_AREA_ID], g_iSettledGen[MAX_AREA_ID];
int g_iGen, g_iFieldSettled, g_iNormalSpots;
ArrayList g_aHeap;       // [cost, area id]
ArrayList g_aAdj;
float g_fMaxCache, g_fMaxField;
int g_iEntKind[2049];
ArrayList g_aRetry;      // 0.4.5: [entity ref, game time of the next try]
float g_fRetryUntil;
int g_iRetryMoved, g_iRetryTracked, g_iLastOutcome;   // outcome of the last CheckFresh: 0 settled, 1 in sight, 2 no spot    // trace filter cache: 0 unknown, 1 common, 2 other
int g_iChecks;     // seconds of placement work so far this frame
Handle g_hPlaceTimer;
int g_iPlaceIdle;      // polls in a row with no mob owed
int g_iRemoved;        // commons removed by the pre-forward of the vomit being handled
bool g_bCounted;       // the vomit being handled is the one the engine counts and spawns for
Handle g_hSpawnITMob;
Handle g_hOnAreaCleared;
ArrayList g_aOpened;   // areas the fallback uncleared: [address, cleared bits before]
Handle g_hWatchTimer;  // watching a counted vomit's mob for a failed search
Handle g_hFallbackTimer; // areas are open, waiting for the mob to finish
float g_fWatchStart;
float g_fFallbackStart;
int g_iWatchVictim;    // userid
int g_iWatchHits;      // polls in a row that saw the failure

public Plugin myinfo =
{
	name = "L4D Boomer Horde Fix",
	author = "Malevolence",
	description = "Boomer hordes replace far or stuck commons with fresh ones so the full horde arrives",
	version = PLUGIN_VERSION,
	url = ""
};

public void OnPluginStart()
{
	g_cvEnabled = CreateConVar("l4d_boomer_horde_fix", "1", "Replace far or stuck commons when a survivor is vomited on (0 = off)", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvTravel = CreateConVar("l4d_boomer_horde_fix_travel", "1200.0", "A common with a longer walk than this to the victim (or no path) is replaced", FCVAR_NONE, true, 0.0);
	g_cvGuard = CreateConVar("l4d_boomer_horde_fix_guard", "500.0", "Never replace a common this close to any survivor", FCVAR_NONE, true, 0.0);
	g_cvFallback = CreateConVar("l4d_boomer_horde_fix_fallback", "1", "When a boom's mob finds no spawn area, let it spawn in cleared areas out of sight (0 = off)", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvFallbackMin = CreateConVar("l4d_boomer_horde_fix_fallback_min", "500.0", "Fallback areas are at least this far from every survivor", FCVAR_NONE, true, 0.0);
	g_cvPlace = CreateConVar("l4d_boomer_horde_fix_place", "1", "Move a boom's fresh commons that spawn too far away to unseen spots near the victim (0 = off)", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvPlaceTrigger = CreateConVar("l4d_boomer_horde_fix_place_trigger", "1000.0", "A fresh boom common with a longer walk than this to the victim (or no path) is moved", FCVAR_NONE, true, 0.0);
	g_cvPlaceMin = CreateConVar("l4d_boomer_horde_fix_place_min", "500.0", "Moved commons go to areas at least this far (walk) from the victim", FCVAR_NONE, true, 0.0);
	g_cvBudget = CreateConVar("l4d_boomer_horde_fix_budget", "0.4", "Most milliseconds the placement work may use in one server frame", FCVAR_NONE, true, 0.05, true, 5.0);
	g_cvPlaceMax = CreateConVar("l4d_boomer_horde_fix_place_max", "1000.0", "Moved commons go to areas at most this far (walk) from the victim", FCVAR_NONE, true, 0.0);
	CreateConVar("l4d_boomer_horde_fix_version", PLUGIN_VERSION, "l4d_boomer_horde_fix version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
	g_cvNoticeRange = FindConVar("z_notice_it_range");
	g_cvSpawnRange = FindConVar("z_spawn_range");

	GameData gd = new GameData("left4dhooks.l4d1");
	if (gd == null)
		SetFailState("left4dhooks.l4d1 gamedata missing");
	StartPrepSDKCall(SDKCall_Raw);
	if (!PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "ZombieManager::SpawnITMob"))
		SetFailState("ZombieManager::SpawnITMob signature not found");
	PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
	g_hSpawnITMob = EndPrepSDKCall();
	delete gd;
	if (g_hSpawnITMob == null)
		SetFailState("ZombieManager::SpawnITMob call could not be prepared");

	gd = new GameData("l4d_boomer_horde_fix");
	if (gd == null)
		SetFailState("l4d_boomer_horde_fix gamedata missing");
	StartPrepSDKCall(SDKCall_Raw);
	if (!PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "TerrorNavMesh::OnAreaCleared"))
		SetFailState("TerrorNavMesh::OnAreaCleared signature not found");
	PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
	g_hOnAreaCleared = EndPrepSDKCall();
	delete gd;
	if (g_hOnAreaCleared == null)
		SetFailState("TerrorNavMesh::OnAreaCleared call could not be prepared");

	g_aOpened = new ArrayList(2);
	g_aSpots = new ArrayList(3);   // [area, commons placed there, times a spot there was in sight]
	g_aCand = new ArrayList(3);
	g_aAreaRow = new ArrayList(5);
	g_aHeap = new ArrayList(2);
	g_aRetry = new ArrayList(2);
	g_aAdj = new ArrayList();
	g_aQueue = new ArrayList(2);   // [entity ref, frames it found no spot]
	g_hBudget = new Profiler();
	g_hUnit = new Profiler();
	HookEvent("round_start", Event_RoundChange, EventHookMode_PostNoCopy);
	HookEvent("round_end", Event_RoundChange, EventHookMode_PostNoCopy);
}

public void OnPluginEnd()
{
	if (g_aOpened.Length > 0)
		RestoreCleared();
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (entity > 0 && entity < sizeof(g_fBorn) && StrEqual(classname, "infected"))
	{
		g_fBorn[entity] = GetGameTime();
		// a mob common of the boom being placed: its position is only known once it has spawned
		if (g_iPlaceVictim != 0 && GetGameTime() < g_fPlaceUntil && g_iPlaceAdmitLeft > 0)
			{
				g_iPlaceAdmitLeft--;
				int row = g_aQueue.Push(EntIndexToEntRef(entity));
				g_aQueue.Set(row, 0, 1);
			}
	}
}

void StopPlacing()
{
	if (g_iPlaceVictim != 0 && g_iPlaceSeen == 0)
		LogMessage("(BOOMHORDE) placement ended before any fresh common was checked: build stage %d, %d queued, cache %s, walk map settled %d; worst frame %.2f ms", g_iBuildStage, g_aQueue.Length, g_bCacheReady ? "ready" : "building", g_iFieldSettled, g_fWorstFrameMs);
	if (g_iPlaceVictim != 0 && g_iPlaceSeen > 0)
		LogMessage("(BOOMHORDE) placement retries: moved first try %d, moved on retry %d, never moved %d (%d tracked for retry)", g_iPlaced, g_iRetryMoved, g_iRetryTracked - g_iRetryMoved, g_iRetryTracked);
	if (g_iPlaceVictim != 0 && g_iPlaceSeen > 0)
		LogMessage("(BOOMHORDE) placement done: %d fresh commons, moved %d, %d had no spot, %d in sight; spots %d (%d normal, %d fallback; walk map settled %d%s); worst frame %.2f ms [getall %.2f cache %.2f field %.2f scanframe %.2f check %.2f x%d areas %d]", g_iPlaceSeen, g_iPlaced, g_iPlaceNoSpot, g_iPlaceSkipSeen, g_aSpots.Length, g_iNormalSpots, g_aSpots.Length - g_iNormalSpots, g_iFieldSettled, g_bFieldOk ? "" : ", OFF: area id too large", g_fWorstFrameMs, g_fMaxGetAll, g_fMaxCache, g_fMaxField, g_fMaxScanFrame, g_fMaxCheck, g_iChecks, g_aAreaRow.Length);
	g_fMaxGetAll = 0.0; g_fMaxScanFrame = 0.0; /*g_fMaxWalk = 0.0;*/ g_fMaxCheck = 0.0; g_iChecks = 0; g_fMaxCache = 0.0; g_fMaxField = 0.0;
	g_iPlaceVictim = 0;
	g_aSpots.Clear();
	g_aCand.Clear();
	g_aQueue.Clear();
	g_aRetry.Clear();
	g_aHeap.Clear();
	g_iBuildStage = 0;
	//g_bSpotsBuilt = false;
	delete g_hPlaceTimer;
}

// placing ends once the mob is fully out (no commons owed for two polls) or the window runs out
public Action Timer_Place(Handle timer)
{
	// 0.4.3: the spot search now takes a few frames longer (walk map); the mob is often fully out
	// before it ends, and stopping then threw the queued commons away unchecked (rig, airport02)
	bool busy = L4D2Direct_GetPendingMobCount() > 0 || g_iBuildStage != 3 || g_aQueue.Length > 0;
	g_iPlaceIdle = busy ? 0 : g_iPlaceIdle + 1;
	if (g_iPlaceIdle < 2 && GetGameTime() < g_fPlaceUntil)
		return Plugin_Continue;
	// 0.4.5: tracked commons keep being retried until RETRY_TIME after the boom
	if (g_aRetry.Length > 0 && GetGameTime() < g_fRetryUntil)
		return Plugin_Continue;
	g_hPlaceTimer = null;
	StopPlacing();
	return Plugin_Stop;
}

// 0.4.1: everything below runs from OnGameFrame under l4d_boomer_horde_fix_budget ms per frame
// (0.4 did the whole spot search and every move in the frame the commons spawned: up to 4.6 ms).
public void OnGameFrame()
{
	if (g_iPlaceVictim == 0)
		return;
	int victim = GetClientOfUserId(g_iPlaceVictim);
	if (victim == 0 || !IsClientInGame(victim) || GetClientTeam(victim) != TEAM_SURVIVOR || !IsPlayerAlive(victim))
	{
		StopPlacing();
		return;
	}
	float budget = g_cvBudget.FloatValue / 1000.0;
	g_fFrameUsed = 0.0;
	g_hBudget.Start();
	bool spent;
	if (g_iBuildStage == 1 || g_iBuildStage == 2 || g_iBuildStage == 4)
		spent = BuildStep(budget);
	// a common is only looked at once the spots exist; each one is looked at most once a frame
	int todo = g_iBuildStage == 3 ? g_aQueue.Length : 0;
	while (!spent && todo-- > 0)
	{
		int ref = g_aQueue.Get(0, 0), tries = g_aQueue.Get(0, 1);
		g_aQueue.Erase(0);
		g_hUnit.Start();
		g_iLastOutcome = 0;
		bool again = CheckFresh(ref, tries);
		g_hUnit.Stop();
		g_iChecks++;
		if (g_hUnit.Time * 1000.0 > g_fMaxCheck) g_fMaxCheck = g_hUnit.Time * 1000.0;
		// like 0.4, a common gets one try at every area, spread over frames, then counts as having no spot
		if (again && (tries + 1) * PICK_TRIES >= g_aSpots.Length)
		{
			g_iPlaceNoSpot++;
			g_iLastOutcome = 2;
			again = false;
		}
		if (!again && g_iLastOutcome != 0)
			TrackRetry(ref);
		if (again)
		{
			int row = g_aQueue.Push(ref);
			g_aQueue.Set(row, tries + 1, 1);
		}
		spent = OverBudget(budget);
	}
	// 0.4.5: tracked commons whose next try is due, oldest first, each at most once a frame
	float now = GetGameTime();
	int rtodo = g_iBuildStage == 3 && now < g_fRetryUntil ? g_aRetry.Length : 0;
	for (int i = 0; !spent && i < rtodo && i < g_aRetry.Length; )
	{
		if (view_as<float>(g_aRetry.Get(i, 1)) > now)
		{
			i++;
			continue;
		}
		int ref = g_aRetry.Get(i, 0);
		g_hUnit.Start();
		bool keep = RetryOne(ref);
		g_hUnit.Stop();
		g_iChecks++;
		if (g_hUnit.Time * 1000.0 > g_fMaxCheck) g_fMaxCheck = g_hUnit.Time * 1000.0;
		if (keep)
		{
			g_aRetry.Set(i, now + RETRY_POLL, 1);
			i++;
		}
		else
		{
			g_aRetry.Erase(i);
			rtodo--;
		}
		spent = OverBudget(budget);
	}
	g_hBudget.Stop();
	g_fFrameUsed += g_hBudget.Time;
	float ms = g_fFrameUsed * 1000.0;
	if (ms > g_fWorstFrameMs)
		g_fWorstFrameMs = ms;
}

// a Profiler can only be stopped once per start: bank the time so far and start again
bool OverBudget(float budget)
{
	g_hBudget.Stop();
	g_fFrameUsed += g_hBudget.Time;
	g_hBudget.Start();
	return g_fFrameUsed >= budget;
}

void TrackRetry(int ref)
{
	if (g_aRetry.FindValue(ref, 0) != -1)
		return;
	int row = g_aRetry.Push(ref);
	g_aRetry.Set(row, GetGameTime() + RETRY_POLL, 1);
	g_iRetryTracked++;
}

// One retry with the first try's rules; true to try again later. Gone, close enough now, moved, or
// every area full: done.
bool RetryOne(int ref)
{
	int ent = EntRefToEntIndex(ref);
	if (ent == INVALID_ENT_REFERENCE || (GetEntProp(ent, Prop_Data, "m_iEFlags") & EFL_KILLME) || GetEntProp(ent, Prop_Data, "m_iHealth") <= 0)
		return false;
	float p[3];
	GetEntPropVector(ent, Prop_Send, "m_vecOrigin", p);
	float travel = L4D2_NavAreaTravelDistance(p, g_vPlaceGoal, false);
	if (travel >= 0.0 && travel <= g_cvPlaceTrigger.FloatValue)
		return false;
	if (SeenBySurvivor(ent, p))
		return true;
	float spot[3];
	int found = PickSpot(ent, spot);
	if (found == 1)
	{
		TeleportEntity(ent, spot, NULL_VECTOR, NULL_VECTOR);
		g_iRetryMoved++;
		return false;
	}
	return found == -1;
}

// True when the common should be tried again next frame (no hidden spot in the areas tried this frame).
bool CheckFresh(int ref, int tries)
{
	int ent = EntRefToEntIndex(ref);
	if (ent == INVALID_ENT_REFERENCE || (GetEntProp(ent, Prop_Data, "m_iEFlags") & EFL_KILLME))
		return false;
	float p[3];
	GetEntPropVector(ent, Prop_Send, "m_vecOrigin", p);
	if (tries == 0)
	{
		g_iPlaceSeen++;
		float travel = L4D2_NavAreaTravelDistance(p, g_vPlaceGoal, false);
		if (travel >= 0.0 && travel <= g_cvPlaceTrigger.FloatValue)
			return false;
	}
	// never make a common a survivor can see vanish
	if (SeenBySurvivor(ent, p))
	{
		g_iPlaceSkipSeen++;
		g_iLastOutcome = 1;
		return false;
	}
	float spot[3];
	int found = PickSpot(ent, spot);
	if (found == 1)
	{
		TeleportEntity(ent, spot, NULL_VECTOR, NULL_VECTOR);
		g_iPlaced++;
		return false;
	}
	if (found == 0)
	{
		g_iPlaceNoSpot++;
		g_iLastOutcome = 2;
		return false;
	}
	return true;
}

// Spot search, under the budget: stage 1 caches every nav area of the map (once per map), stage 2
// builds the walk map from the victim's area out to place_max, stage 3 keeps the areas the mob search
// would accept anyway (no start, checkpoint, rescue or no-mobs areas) with a walk of place_min..place_max,
// at least PLACE_GUARD from every survivor, nearest the middle of the band first (0.4 order), then the
// fallback band WIDEN_MIN..place_min after them. Returns true when the budget is spent.
bool BuildStep(float budget)
{
	if (g_iBuildStage == 1)
	{
		while (!g_bCacheReady)
		{
			if (CacheStep() && OverBudget(budget))
				return true;
		}
		if (!g_bFieldOk || !FieldStart(g_vPlaceGoal))
		{
			// no usable map (area ids too large, or the victim's area is unknown): no spots this boom
			g_iBuildStage = 3;
			//g_bSpotsBuilt = true;
			return OverBudget(budget);
		}
		g_iBuildStage = 2;
		if (OverBudget(budget))
			return true;
	}
	if (g_iBuildStage == 2)
	{
		for (;;)
		{
			g_hUnit.Start();
			bool done = FieldStep(g_cvPlaceMax.FloatValue);
			g_hUnit.Stop();
			if (g_hUnit.Time * 1000.0 > g_fMaxField) g_fMaxField = g_hUnit.Time * 1000.0;
			if (done)
				break;
			if (OverBudget(budget))
				return true;
		}
		g_iScanNext = 0;
		g_aCand.Clear();
		g_iBuildStage = 4;
		if (OverBudget(budget))
			return true;
	}
	// stage 4: pick the spots out of the walk map
	float minWalk = g_cvPlaceMin.FloatValue, maxWalk = g_cvPlaceMax.FloatValue;
	float lo = minWalk < WIDEN_MIN ? minWalk : WIDEN_MIN, mid = (minWalk + maxWalk) * 0.5, c[3];
	int total = g_aAreaRow.Length;
	while (g_iScanNext < total)
	{
		int stop = g_iScanNext + SCAN_PER_FRAME;
		if (stop > total)
			stop = total;
		g_hUnit.Start();
		for (; g_iScanNext < stop; g_iScanNext++)
		{
			if (g_aAreaRow.Get(g_iScanNext, 4) == 0)
				continue;
			Address area = g_aAreaRow.Get(g_iScanNext, 0);
			int id = L4D_GetNavAreaID(area);
			if (id <= 0 || id >= MAX_AREA_ID || g_iSettledGen[id] != g_iGen)
				continue;
			float walk = g_fField[id];
			if (walk < lo || walk > maxWalk)
				continue;
			c[0] = g_aAreaRow.Get(g_iScanNext, 1); c[1] = g_aAreaRow.Get(g_iScanNext, 2); c[2] = g_aAreaRow.Get(g_iScanNext, 3);
			bool near;
			for (int j = 0; j < g_iSurvCount && !near; j++)
				near = GetVectorDistance(c, g_fSurv[j]) < PLACE_GUARD;
			if (near)
				continue;
			int row = g_aCand.Push(FloatAbs(GetVectorDistance(c, g_vPlaceVictim) - mid * 0.8));
			g_aCand.Set(row, area, 1);
			g_aCand.Set(row, walk >= minWalk ? 1 : 0, 2);
		}
		g_hUnit.Stop();
		if (g_hUnit.Time * 1000.0 > g_fMaxScanFrame) g_fMaxScanFrame = g_hUnit.Time * 1000.0;
		if (OverBudget(budget))
			return true;
	}
	g_aCand.Sort(Sort_Ascending, Sort_Float);
	//g_iCandCheap = g_aCand.Length;
	g_iNormalSpots = 0;
	for (int pass = 1; pass >= 0; pass--)
	{
		for (int i = 0; i < g_aCand.Length; i++)
		{
			if (g_aCand.Get(i, 2) != pass)
				continue;
			int row = g_aSpots.Push(g_aCand.Get(i, 1));
			g_aSpots.Set(row, 0, 1);
			g_aSpots.Set(row, 0, 2);
			if (pass == 1)
				g_iNormalSpots++;
		}
	}
	g_aCand.Clear();
	g_iBuildStage = 3;
	//g_bSpotsBuilt = true;
	return OverBudget(budget);
}

// Every nav area with its centre and whether the mob search would use it; true after each chunk.
bool CacheStep()
{
	if (g_aAllAreas == null)
	{
		g_hUnit.Start();
		g_aAllAreas = new ArrayList();
		L4D_GetAllNavAreas(g_aAllAreas);
		g_hUnit.Stop();
		g_fMaxGetAll = g_hUnit.Time * 1000.0;
		g_iCacheNext = 0;
		g_aAreaRow.Clear();
		g_bFieldOk = true;
		for (int i = 0; i < MAX_AREA_ID; i++) g_iRowOf[i] = 0;
		return true;
	}
	g_hUnit.Start();
	float c[3];
	int stop = g_iCacheNext + CACHE_CHUNK;
	if (stop > g_aAllAreas.Length)
		stop = g_aAllAreas.Length;
	for (; g_iCacheNext < stop; g_iCacheNext++)
	{
		Address area = g_aAllAreas.Get(g_iCacheNext);
		int id = L4D_GetNavAreaID(area);
		L4D_GetNavAreaCenter(area, c);
		bool spawnable = !((L4D_GetNavArea_SpawnAttributes(area) & SPAWN_SKIP) || (L4D_GetNavArea_AttributeFlags(area) & AREA_ATTR_SKIP));
		int row = g_aAreaRow.Push(area);
		g_aAreaRow.Set(row, c[0], 1);
		g_aAreaRow.Set(row, c[1], 2);
		g_aAreaRow.Set(row, c[2], 3);
		g_aAreaRow.Set(row, spawnable ? 1 : 0, 4);
		if (id > 0 && id < MAX_AREA_ID)
			g_iRowOf[id] = row + 1;
		else
			g_bFieldOk = false;
	}
	if (g_iCacheNext >= g_aAllAreas.Length)
		g_bCacheReady = true;
	g_hUnit.Stop();
	if (g_hUnit.Time * 1000.0 > g_fMaxCache) g_fMaxCache = g_hUnit.Time * 1000.0;
	return true;
}

void HeapPush(float cost, int id)
{
	int i = g_aHeap.Push(cost);
	g_aHeap.Set(i, id, 1);
	while (i > 0)
	{
		int parent = (i - 1) / 2;
		if (view_as<float>(g_aHeap.Get(parent, 0)) <= cost)
			break;
		g_aHeap.SwapAt(i, parent);
		i = parent;
	}
}

bool HeapPop(float &cost, int &id)
{
	int n = g_aHeap.Length;
	if (n == 0)
		return false;
	cost = g_aHeap.Get(0, 0);
	id = g_aHeap.Get(0, 1);
	n--;
	if (n == 0)
	{
		g_aHeap.Clear();
		return true;
	}
	g_aHeap.SwapAt(0, n);
	g_aHeap.Erase(n);
	int i = 0;
	for (;;)
	{
		int l = 2 * i + 1, r = l + 1, m = i;
		if (l < n && view_as<float>(g_aHeap.Get(l, 0)) < view_as<float>(g_aHeap.Get(m, 0))) m = l;
		if (r < n && view_as<float>(g_aHeap.Get(r, 0)) < view_as<float>(g_aHeap.Get(m, 0))) m = r;
		if (m == i)
			break;
		g_aHeap.SwapAt(i, m);
		i = m;
	}
	return true;
}

bool FieldStart(const float goal[3])
{
	g_iGen++;
	g_aHeap.Clear();
	g_iFieldSettled = 0;
	float probe[3];
	probe = goal;
	Address area = L4D2Direct_GetTerrorNavArea(probe, 120.0);
	if (area == Address_Null)
		area = L4D_GetNearestNavArea(probe, 200.0, false, false, false, 3);
	if (area == Address_Null)
		return false;
	int id = L4D_GetNavAreaID(area);
	if (id <= 0 || id >= MAX_AREA_ID || g_iRowOf[id] == 0)
		return false;
	g_fField[id] = 0.0;
	g_iFieldGen[id] = g_iGen;
	HeapPush(0.0, id);
	return true;
}

// settle FIELD_POPS areas; true once the map reaches limit (or runs out of areas)
bool FieldStep(float limit)
{
	float cost, a[3], b[3];
	int id;
	for (int k = 0; k < FIELD_POPS; k++)
	{
		if (!HeapPop(cost, id) || cost > limit)
		{
			g_aHeap.Clear();
			return true;
		}
		if (g_iSettledGen[id] == g_iGen || cost > g_fField[id])
			continue;
		g_iSettledGen[id] = g_iGen;
		g_iFieldSettled++;
		int row = g_iRowOf[id] - 1;
		Address area = g_aAreaRow.Get(row, 0);
		a[0] = g_aAreaRow.Get(row, 1); a[1] = g_aAreaRow.Get(row, 2); a[2] = g_aAreaRow.Get(row, 3);
		for (int dir = 0; dir < 4; dir++)
		{
			g_aAdj.Clear();
			L4D_NavArea_GetAdjacentAreas(area, dir, g_aAdj);
			for (int j = 0; j < g_aAdj.Length; j++)
			{
				Address nb = g_aAdj.Get(j);
				int nid = L4D_GetNavAreaID(nb);
				if (nid <= 0 || nid >= MAX_AREA_ID || g_iRowOf[nid] == 0 || g_iSettledGen[nid] == g_iGen)
					continue;
				if (!L4D_NavArea_IsConnected(nb, area, NAV_ALL))   // a common there could not walk in
					continue;
				if (L4D_NavArea_IsBlocked(nb, 3, false))
					continue;
				int nrow = g_iRowOf[nid] - 1;
				b[0] = g_aAreaRow.Get(nrow, 1); b[1] = g_aAreaRow.Get(nrow, 2); b[2] = g_aAreaRow.Get(nrow, 3);
				float nc = cost + GetVectorDistance(a, b);
				if (g_iFieldGen[nid] == g_iGen && g_fField[nid] <= nc)
					continue;
				g_iFieldGen[nid] = g_iGen;
				g_fField[nid] = nc;
				HeapPush(nc, nid);
			}
		}
	}
	return false;
}

// Up to PICK_TRIES usable areas in turn, a random spot in each, hidden from every survivor's eyes.
// 1 = found, 0 = no usable area left for this boom, -1 = none this frame (try again next frame).
// An area whose spots were in sight AREA_FAIL_MAX times is dropped, so retries always end.
int PickSpot(int common, float spot[3])
{
	int n = g_aSpots.Length, tried;
	bool normalRoom;
	for (int r = 0; r < g_iNormalSpots && !normalRoom; r++)
		normalRoom = g_aSpots.Get(r, 1) < PLACE_PER_AREA && g_aSpots.Get(r, 2) < AREA_FAIL_MAX;
	for (int k = 0; k < n && tried < PICK_TRIES; k++)
	{
		int row = g_iSpotNext;
		g_iSpotNext = (g_iSpotNext + 1) % n;
		if (g_aSpots.Get(row, 1) >= PLACE_PER_AREA || g_aSpots.Get(row, 2) >= AREA_FAIL_MAX)
			continue;
		if (row >= g_iNormalSpots && normalRoom)   // fallback band only once the normal spots are full
			continue;
		tried++;
		Address area = g_aSpots.Get(row, 0);
		L4D_FindRandomSpot(view_as<int>(area), spot);
		if (SeenBySurvivor(common, spot))
		{
			g_aSpots.Set(row, g_aSpots.Get(row, 2) + 1, 2);
			continue;
		}
		g_aSpots.Set(row, g_aSpots.Get(row, 1) + 1, 1);
		return 1;
	}
	return tried == 0 ? 0 : -1;
}

bool SeenBySurvivor(int common, const float pos[3])
{
	float eye[3], pt[3];
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR || !IsPlayerAlive(i))
			continue;
		GetClientEyePosition(i, eye);
		for (int k = 0; k < 2; k++)
		{
			pt = pos;
			pt[2] += k == 0 ? 60.0 : 20.0;   // head and knee
			Handle tr = TR_TraceRayFilterEx(eye, pt, MASK_VISIBLE, RayType_EndPoint, Filter_WorldOnly, common);
			bool seen = !TR_DidHit(tr);
			delete tr;
			if (seen)
				return true;
		}
	}
	return false;
}

public void OnMapEnd()
{
	// the areas are freed with the map: forget them, nothing to restore
	g_aOpened.Clear();
	delete g_aAllAreas;
	g_bCacheReady = false;
	g_aAreaRow.Clear();
	delete g_hWatchTimer;
	delete g_hFallbackTimer;
	StopPlacing();
}

// a round restart resets every area's cleared bits; restoring old bits after it would be wrong
public void Event_RoundChange(Event event, const char[] name, bool dontBroadcast)
{
	g_aOpened.Clear();
	delete g_hWatchTimer;
	delete g_hFallbackTimer;
	StopPlacing();
}

public Action L4D_OnVomitedUpon(int victim, int &attacker, bool &boomerExplosion)
{
	g_iRemoved = 0;
	g_bCounted = false;
	if (!g_cvEnabled.BoolValue || victim < 1 || victim > MaxClients || !IsClientInGame(victim) || GetClientTeam(victim) != TEAM_SURVIVOR)
		return Plugin_Continue;

	float now = GetGameTime();
	// the engine only counts and spawns while the victim is not yet "it"; the vomit
	// stream calls this several times per boom and every later call must do nothing
	float itEnd = GetEntPropFloat(victim, Prop_Send, "m_itTimer", 1);
	if (itEnd > 0.0 && !(now > itEnd))
		return Plugin_Continue;
	g_bCounted = true;

	float range = g_cvNoticeRange.FloatValue;
	float maxTravel = g_cvTravel.FloatValue;
	float v[3], p[3];
	GetClientAbsOrigin(victim, v);
	float goal[3];
	if (!VictimNavGoal(victim, v, goal))
		return Plugin_Continue;

	int inRange, noPath, far, stale;
	int ent = -1;
	while ((ent = FindEntityByClassname(ent, "infected")) != -1)
	{
		if (GetEntProp(ent, Prop_Data, "m_iHealth") <= 0)
			continue;
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", p);
		if (GetVectorDistance(v, p) >= range)
			continue;
		if (GetEntProp(ent, Prop_Data, "m_iEFlags") & EFL_KILLME)
		{
			stale++;   // removed by an earlier vomit and still alive: never count it twice
			continue;
		}
		inRange++;
		if (ent < sizeof(g_fBorn) && now - g_fBorn[ent] < MIN_AGE)
			continue;
		if (NearOrSeenBySurvivor(ent, p))
			continue;
		float travel = L4D2_NavAreaTravelDistance(p, goal, false);
		if (travel >= 0.0 && travel <= maxTravel)
			continue;
		if (travel < 0.0)
			noPath++;
		else
			far++;
		RemoveEntity(ent);
	}

	g_iRemoved = noPath + far;
	//if (g_iRemoved > 0)
	//	LogToGame("(BOOMHORDE) %N vomited: %d commons in range, replacing %d (%d no path, %d over %.0f walk, %d still pending removal)",
	//	          victim, inRange, g_iRemoved, noPath, far, maxTravel, stale);
	return Plugin_Continue;
}

public void L4D_OnVomitedUpon_Post(int victim, int attacker, bool boomerExplosion)
{
	Address zm = L4D_GetPointer(POINTER_ZOMBIEMANAGER);
	if (g_iRemoved > 0)
	{
		// the game has spawned 28 minus everything it counted, removed commons included; add those back
		int want = L4D2Direct_GetPendingMobCount() + g_iRemoved;
		g_iRemoved = 0;
		if (zm != Address_Null)
			SDKCall(g_hSpawnITMob, zm, want);
	}
	// SpawnITMob only sets the mob up; the area search runs from the next frame on
	// one boom at a time: a second counted vomit while areas are open shares that window
	bool counted = g_bCounted;
	g_bCounted = false;
	if (counted && g_cvPlace.BoolValue && g_iPlaceVictim == 0 && L4D2Direct_GetPendingMobCount() > 0)
	{
		float v[3];
		GetClientAbsOrigin(victim, v);
		if (VictimNavGoal(victim, v, g_vPlaceGoal))
		{
			g_iPlaceVictim = GetClientUserId(victim);
			// only the boom's own mob is placed: a director horde, panic or wanderers born in the window are left alone
			g_iPlaceAdmitLeft = L4D2Direct_GetPendingMobCount();
			g_fPlaceUntil = GetGameTime() + WATCH_TIME;
			g_fRetryUntil = GetGameTime() + RETRY_TIME;
			g_iRetryMoved = 0; g_iRetryTracked = 0;
			g_aRetry.Clear();
			g_iPlaced = 0; g_iPlaceSeen = 0; g_iPlaceNoSpot = 0; g_iPlaceIdle = 0; g_iPlaceSkipSeen = 0;
			g_fWorstFrameMs = 0.0;
			//g_bSpotsBuilt = false;
			g_vPlaceVictim = v;
			g_iSurvCount = 0;
			for (int i = 1; i <= MaxClients; i++)
				if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i))
					GetClientAbsOrigin(i, g_fSurv[g_iSurvCount++]);
			g_aSpots.Clear();
			g_aCand.Clear();
			g_aQueue.Clear();
			g_iSpotNext = 0;
			g_iScanNext = 0;
			g_iBuildStage = 1;
			g_hPlaceTimer = CreateTimer(PLACE_POLL, Timer_Place, _, TIMER_REPEAT);
		}
	}
	if (counted && g_cvFallback.BoolValue && g_hWatchTimer == null && g_hFallbackTimer == null)
	{
		g_iWatchVictim = GetClientUserId(victim);
		g_iWatchHits = 0;
		g_fWatchStart = GetGameTime();
		g_hWatchTimer = CreateTimer(WATCH_POLL, Timer_Watch, _, TIMER_REPEAT);
	}
}

// A failed search leaves no area and drops the location to ANYWHERE (0). The first sighting may
// be CollectSpawnAreas' 2 s cache answering with an old empty set (and a director SpawnMob looks
// the same for one frame), so it expires the cache and the failure must still show on the next poll.
public Action Timer_Watch(Handle timer)
{
	Address zm = L4D_GetPointer(POINTER_ZOMBIEMANAGER);
	int victim = GetClientOfUserId(g_iWatchVictim);
	if (zm == Address_Null || victim == 0 || !IsClientInGame(victim) || GetClientTeam(victim) != TEAM_SURVIVOR
	    || L4D2Direct_GetPendingMobCount() <= 0 || GetGameTime() - g_fWatchStart > WATCH_TIME)
	{
		g_hWatchTimer = null;
		return Plugin_Stop;
	}
	bool failed = LoadFromAddress(zm + view_as<Address>(ZM_MOB_SPAWN_AREA), NumberType_Int32) == 0
	           && LoadFromAddress(zm + view_as<Address>(ZM_MOB_LOCATION), NumberType_Int32) == 0;
	g_iWatchHits = failed ? g_iWatchHits + 1 : 0;
	if (g_iWatchHits == 1)
		StoreToAddress(zm + view_as<Address>(ZM_ANYWHERE_CACHE), view_as<int>(-1.0), NumberType_Int32, false);
	if (g_iWatchHits < 2)
		return Plugin_Continue;
	g_hWatchTimer = null;
	OpenClearedAreas(victim, zm);
	return Plugin_Stop;
}

// Mark cleared, unseen areas around the victim uncleared so the pending mob can use them.
void OpenClearedAreas(int victim, Address zm)
{
	float minDist = g_cvFallbackMin.FloatValue;
	float maxDist = g_cvSpawnRange.FloatValue;
	float v[3], c[3], s[3];
	GetClientAbsOrigin(victim, v);

	float survivors[MAXPLAYERS][3];
	int count;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i))
		{
			GetClientAbsOrigin(i, s);
			survivors[count++] = s;
		}
	}

	ArrayList areas = new ArrayList();
	L4D_GetAllNavAreas(areas);
	for (int i = 0; i < areas.Length; i++)
	{
		Address area = areas.Get(i);
		int bits = LoadFromAddress(area + view_as<Address>(AREA_CLEARED_BITS), NumberType_Int8);
		if (bits == 0)
			continue;
		if ((L4D_GetNavArea_SpawnAttributes(area) & SPAWN_SKIP) || (L4D_GetNavArea_AttributeFlags(area) & AREA_ATTR_SKIP))
			continue;
		if (LoadFromAddress(area + view_as<Address>(AREA_POTENTIAL_VIS), NumberType_Int32) != 0)
			continue;
		L4D_GetNavAreaCenter(area, c);
		if (GetVectorDistance(c, v) > maxDist)
			continue;
		bool near;
		for (int j = 0; j < count && !near; j++)
			near = GetVectorDistance(c, survivors[j]) < minDist;
		if (near)
			continue;
		int row = g_aOpened.Push(area);
		g_aOpened.Set(row, bits, 1);
		StoreToAddress(area + view_as<Address>(AREA_CLEARED_BITS), 0, NumberType_Int8, false);
	}
	delete areas;

	//LogToGame("(BOOMHORDE) %N vomited: no mob spawn area, opened %d cleared areas %.0f-%.0f away for %d commons",
	//          victim, g_aOpened.Length, minDist, maxDist, L4D2Direct_GetPendingMobCount());
	if (g_aOpened.Length == 0)
		return;
	// CollectSpawnAreas keeps its last result for 2 s; make the next retry look again
	StoreToAddress(zm + view_as<Address>(ZM_ANYWHERE_CACHE), view_as<int>(-1.0), NumberType_Int32, false);
	g_fFallbackStart = GetGameTime();
	g_hFallbackTimer = CreateTimer(FALLBACK_POLL, Timer_Fallback, _, TIMER_REPEAT);
}

public Action Timer_Fallback(Handle timer)
{
	if (L4D2Direct_GetPendingMobCount() > 0 && GetGameTime() - g_fFallbackStart < FALLBACK_TIMEOUT)
		return Plugin_Continue;
	g_hFallbackTimer = null;
	RestoreCleared();
	return Plugin_Stop;
}

// Put back the cleared bits, keeping any survivor who has seen the area since, and let the
// boundary creep start from these areas again: while they were open, front areas next to
// them may have dropped off the spread list. All bits go back first, so OnAreaCleared never
// sees a ring area as an uncleared neighbour and pushes it onto the spread list.
void RestoreCleared()
{
	for (int i = 0; i < g_aOpened.Length; i++)
	{
		Address bitsAt = view_as<Address>(g_aOpened.Get(i, 0)) + view_as<Address>(AREA_CLEARED_BITS);
		int now = LoadFromAddress(bitsAt, NumberType_Int8);
		StoreToAddress(bitsAt, now | g_aOpened.Get(i, 1), NumberType_Int8, false);
	}
	Address mesh = L4D_GetPointer(POINTER_NAVMESH);
	if (mesh != Address_Null)
		for (int i = 0; i < g_aOpened.Length; i++)
			SDKCall(g_hOnAreaCleared, mesh, g_aOpened.Get(i, 0));
	g_aOpened.Clear();
}

// another plugin blocked the vomit: our post-forward will not run, drop the count
public void L4D_OnVomitedUpon_PostHandled(int victim, int attacker, bool boomerExplosion)
{
	g_iRemoved = 0;
	g_bCounted = false;
}

// NavAreaTravelDistance only reaches a goal that lies over a nav area; off the mesh
// (car roof, ledge, prop) use the centre of the victim's last known area. False when
// that area is missing or too far away to stand in for the victim.
bool VictimNavGoal(int victim, const float v[3], float goal[3])
{
	goal = v;
	float probe[3];
	probe = v;
	if (L4D2Direct_GetTerrorNavArea(probe) != Address_Null)
		return true;
	Address area = L4D_GetLastKnownArea(victim);
	if (area == Address_Null)
		return false;
	L4D_GetNavAreaCenter(area, goal);
	return GetVectorDistance(v, goal) <= GOAL_SNAP;
}

bool NearOrSeenBySurvivor(int common, const float pos[3])
{
	float guard = g_cvGuard.FloatValue;
	float eye[3], s[3], head[3];
	head = pos;
	head[2] += 56.0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR || !IsPlayerAlive(i))
			continue;
		GetClientAbsOrigin(i, s);
		if (GetVectorDistance(s, pos) < guard)
			return true;
		GetClientEyePosition(i, eye);
		Handle tr = TR_TraceRayFilterEx(eye, head, MASK_VISIBLE, RayType_EndPoint, Filter_WorldOnly, common);
		bool seen = !TR_DidHit(tr) || TR_GetEntityIndex(tr) == common;
		delete tr;
		if (seen)
			return true;
	}
	return false;
}

public bool Filter_WorldOnly(int entity, int contentsMask, any common)
{
	if (entity == common)
		return false;   // a ray that reaches the common's own body is not blocked (was: true, so a common in plain view tested hidden)
	if (entity >= 1 && entity <= MaxClients)
		return false;
	if (entity < 0 || entity >= sizeof(g_iEntKind))
		return true;
	// 1 = common, 2 = anything else; looked up once per entity (rays through a horde touch dozens)
	if (g_iEntKind[entity] == 0)
	{
		char cls[16];
		GetEntityClassname(entity, cls, sizeof(cls));
		g_iEntKind[entity] = StrEqual(cls, "infected") ? 1 : 2;
	}
	return g_iEntKind[entity] != 1;
}

public void OnEntityDestroyed(int entity)
{
	if (entity >= 0 && entity < sizeof(g_iEntKind))
		g_iEntKind[entity] = 0;
}