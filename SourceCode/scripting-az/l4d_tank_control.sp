#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <multicolors>
#include <left4dhooks>
#include <l4d_lib>

public Plugin:myinfo = {
	name = "L4D Tank Control",
	author = "Jahze, vintik, raziEiL [disawar1], Harry Potter",
	version = "2.4-2026/11/25",
	description = "Forces each player to play the tank at least once before Map change, picked and swapped during ready-up."
};

// Public void TankControl_OnRageRefilled(int tank): the HUDs count it as a new control
GlobalForward g_hFwdRefill;				
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	EngineVersion test = GetEngineVersion();

	if( test != Engine_Left4Dead )
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 1.");
		return APLRes_SilentFailure;
	}

	RegPluginLibrary("l4d_tank_control");

	g_hFwdRefill = new GlobalForward("TankControl_OnRageRefilled", ET_Ignore, Param_Cell);
	CreateNative("WhoIsTank", Native_WhoIsTank);

	return APLRes_Success;
}

int queuedTank;
public Native_WhoIsTank(Handle:plugin, numParams)
{
	return queuedTank;
}

#define CVAR_FLAGS			FCVAR_NOTIFY

char g_sFirstPickSteamId_ThisRound[32];
Handle hTeamTanks, hTeamFinalTanks;
ConVar g_hCvarInfLimit, g_hCvarSurLimit, g_hCvarHunterLimit, g_hCvarSmokerLimit, g_hCvarBoomerLimit;
static		bool:IsSecondTank,bool:IsFinal;	
static Handle:hPreviousMapTeamTanks;

ConVar hCvarFlags, g_hCvarHunterFirst;
bool g_bCvartankcontroldisable, g_bHunterFirst;
static String:previousmap[128];

// riverside3: pick the half's first tank during ready-up (owner, 2026-11-21, Discord thread "Getting rid of
// the ability to pass tanks": the hunter swap at go-live turned a boomer into a hunter as survivors left).
// Before riverside3 the half-2 swap always waited for go-live: no ghost entry reached the plan between the
// halves (Dallas 11-21: no PUG_PlannedTank call in any half-2 ready-up, swap logged the same second as go-live).
static Handle g_hPreRoundTimer;
static int g_iPreRoundSig;		// infected humans seen at the last pre-round ask (userid hash)
static char g_sLastSkip[192];	// hunter-first skip reason already logged this half

int 
	g_iRoundStart, g_iPlayerSpawn;

bool 
	g_bHalfLive;

#define HUNTER_FIRST_DELAY	0.3	// after QuadCaps ghost class checks (next frame, KEEPSICHECKDELAY)

public OnPluginStart()
{
	LoadTranslations("Roto2-AZ_mod.phrases");
	g_hCvarInfLimit = FindConVar("z_max_player_zombies");
	g_hCvarSurLimit = FindConVar("survivor_limit");
	g_hCvarHunterLimit = FindConVar("z_hunter_limit");
	g_hCvarSmokerLimit = FindConVar("z_versus_smoker_limit");
	g_hCvarBoomerLimit = FindConVar("z_versus_boomer_limit");
	
	hCvarFlags 			= CreateConVar("tank_control_disable", "0", "if set, no Forces each player to play the tank at once,1=disabled", CVAR_FLAGS, true, 0.0, true, 1.0);
	g_hCvarHunterFirst 	= CreateConVar("tank_control_hunter_first", "1", "1 = the map's first tank starts the half as a hunter: before the half's first spawn his ghost class is swapped with a teammate's hunter ghost (class counts unchanged)", CVAR_FLAGS, true, 0.0, true, 1.0);

	GetCvars();
	hCvarFlags.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarHunterFirst.AddChangeHook(ConVarChanged_Cvars);

	HookEvent("player_team", TC_ev_OnTeamChange);
	HookEvent("round_start", TC_ev_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("round_end", TC_ev_RoundEnd, EventHookMode_PostNoCopy);
	HookEvent("player_spawn", TC_ev_PlayerSpawn);
	
	RegConsoleCmd("sm_tank", Command_FindNexTank);
	RegConsoleCmd("sm_t", Command_FindNexTank);
	RegConsoleCmd("sm_boss", Command_FindNexTank);
	RegAdminCmd("sm_settankplayer", Command_SetTank, ADMFLAG_SLAY, "sm_settankplayer <player> - force this player will become the tank");
	RegAdminCmd("sm_givetank", Command_SetTank, ADMFLAG_SLAY, "sm_givetank <player> - force this player will become the tank");
	RegAdminCmd("sm_clearteam", ClearTeam_Cmd, ADMFLAG_SLAY, "clear who_has_been_tank_arraylist for both team, useful when map change.");
	
	hTeamTanks = CreateArray(64);
	hTeamFinalTanks = CreateArray(64);
	
	hPreviousMapTeamTanks = CreateArray(8);
	strcopy(previousmap, sizeof(previousmap), "");
	
	LoadTranslations("common.phrases");
}

public void OnRoundIsLive() 
{
	if(g_bHalfLive) return;
	g_bHalfLive = true;

	if(queuedTank > 0 && IsClientInGame(queuedTank) && GetClientTeam(queuedTank) == 3)
	{
		static char queuedTankName[128];
		GetClientName(queuedTank,queuedTankName,128);
		CPrintToChatAll("%t","player will be the tank", queuedTankName); 

		if (!GetClientAuthId(queuedTank, AuthId_Steam2, g_sFirstPickSteamId_ThisRound, sizeof(g_sFirstPickSteamId_ThisRound)))
			g_sFirstPickSteamId_ThisRound[0] = '\0';
	}
	else
	{
		ChoseTankAndPrintWhoBecome();

		if (queuedTank > 0)
		{
			if (!GetClientAuthId(queuedTank, AuthId_Steam2, g_sFirstPickSteamId_ThisRound, sizeof(g_sFirstPickSteamId_ThisRound)))
				g_sFirstPickSteamId_ThisRound[0] = '\0';
		}
	}
}

public void L4D_OnFirstSurvivorLeftSafeArea_Post(int client)
{
	if(g_bHalfLive) return;
	g_bHalfLive = true;

	if(queuedTank > 0 && IsClientInGame(queuedTank) && GetClientTeam(queuedTank) == 3)
	{
		static char queuedTankName[128];
		GetClientName(queuedTank,queuedTankName,128);
		CPrintToChatAll("%t","player will be the tank", queuedTankName); 

		if (!GetClientAuthId(queuedTank, AuthId_Steam2, g_sFirstPickSteamId_ThisRound, sizeof(g_sFirstPickSteamId_ThisRound)))
			g_sFirstPickSteamId_ThisRound[0] = '\0';
	}
	else
	{
		ChoseTankAndPrintWhoBecome();

		if (queuedTank > 0)
		{
			if (!GetClientAuthId(queuedTank, AuthId_Steam2, g_sFirstPickSteamId_ThisRound, sizeof(g_sFirstPickSteamId_ThisRound)))
				g_sFirstPickSteamId_ThisRound[0] = '\0';
		}
	}
}

public Action:Command_SetTank(client, args)
{
	if (args < 1 || args > 1)
	{
		ReplyToCommand(client, "[TS] Usage: sm_settankplayer <player> - %T","force this player will become the tank",client);
		return Plugin_Handled;
	}
	if(IsPluginDisabled())
	{
		ReplyToCommand(client, "[TS] %T","l4d_tank_control1",client);
		return Plugin_Handled;
	}

	char target_name[MAX_TARGET_LENGTH];
	int target_list[MAXPLAYERS], target_count;
	bool tn_is_ml;
	char arg[65];
	GetCmdArg(1, arg, sizeof(arg));
	if ((target_count = ProcessTargetString(
			arg,
			client,
			target_list,
			MAXPLAYERS,
			COMMAND_FILTER_NO_BOTS,
			target_name,
			sizeof(target_name),
			tn_is_ml)) <= 0)
	{
		ReplyToTargetError(client, target_count);
		return Plugin_Handled;
	}

	int player_id = target_list[0];
	
	decl String:player_idName[128];
	GetClientName(player_id,player_idName,128);
	if(GetClientTeam(player_id) != 3)
	{
		ReplyToCommand(client, "[TS] %T","target is not in infected team",client,player_idName);
		return Plugin_Handled;
	}
	
	queuedTank = player_id;
	static char queuedTankName[128];
	GetClientName(queuedTank,queuedTankName,sizeof(queuedTankName));
	CPrintToChatAll("%t","l4d_tank_control2", queuedTankName); 
	if (!GetClientAuthId(queuedTank, AuthId_Steam2, g_sFirstPickSteamId_ThisRound, sizeof(g_sFirstPickSteamId_ThisRound)))
		g_sFirstPickSteamId_ThisRound[0] = '\0';
	QueueHunterFirst(queuedTank);
	
	return Plugin_Handled;	
}

public Action:Command_FindNexTank(client, args)
{
	if (client<=0 || IsPluginDisabled()) return Plugin_Handled;

	new iTeam = GetClientTeam(client);

	if(queuedTank== -2)
		ChooseTank();
	if(queuedTank== -1 && iTeam !=2){
		CPrintToChat(client, "%T","l4d_tank_control3",client); 
	}
	else if (queuedTank>0)
	{
		decl String:queuedTankName[128];
		GetClientName(queuedTank,queuedTankName,128);
		CPrintToChat(client, "%T","player will be the tank",client, queuedTankName); 
	}
	
	
	PrintTankOwners(client);
	return Plugin_Handled;
}

PrintTankOwners(client)//給玩家debug用,查看那些人已經當過tank
{
	new iMaxArray = GetArraySize(hTeamTanks);
	new iMaxArrayFinal = GetArraySize(hTeamFinalTanks);
	decl String:sTankSteamId[64], i;

	PrintToConsole(client, "The tanks were in control of:");
	
	for (new iIndex; iIndex < iMaxArray; iIndex++){

		GetArrayString(hTeamTanks, iIndex, sTankSteamId, sizeof(sTankSteamId));
		if ((i= GetPlayerBySteamId(sTankSteamId))){

			PrintToConsole(client, "0%d. %N [%s]", iIndex + 1, i, sTankSteamId);
		}
		else
			PrintToConsole(client, "0%d. (left the team) [%s]", iIndex + 1, sTankSteamId);
			
	}
	
	if(IsFinal){
		PrintToConsole(client, "The Final tanks were in control of:");
		
		for (new iIndex; iIndex < iMaxArrayFinal; iIndex++){

			GetArrayString(hTeamFinalTanks, iIndex, sTankSteamId, sizeof(sTankSteamId));
			if ((i= GetPlayerBySteamId(sTankSteamId))){

				PrintToConsole(client, "0%d. %N [%s]", iIndex + 1, i, sTankSteamId);
			}
			else
				PrintToConsole(client, "0%d. (left the team) [%s]", iIndex + 1, sTankSteamId);
				
		}
	}
}

public OnMapStart()//每個地圖的第一關載入時清除所有has been tank list
{
	if(L4D_IsFirstMapInScenario())
	{
		ClearArray(hTeamTanks);
		ClearArray(hTeamFinalTanks);
		ClearArray(hPreviousMapTeamTanks);
		GetCurrentMap(previousmap, sizeof(previousmap));
		return;
	}
	IsFinal = (L4D_IsMissionFinalMap())? true: false;
	
	decl String:currentmap[128];
	GetCurrentMap(currentmap, sizeof(currentmap));
	if(StrEqual(currentmap, previousmap))
	{
		new iMaxArray = GetArraySize(hPreviousMapTeamTanks);
		decl String:sTankSteamId[64], i;
		for (new iIndex; iIndex < iMaxArray; iIndex++)
		{
			GetArrayString(hPreviousMapTeamTanks, iIndex, sTankSteamId, sizeof(sTankSteamId));//前地圖當過坦克的玩家
			if( (i = FindStringInArray(hTeamTanks,sTankSteamId)) != -1)
				RemoveFromArray(hTeamTanks,i);
			if(IsFinal)
			{
				if( (i = FindStringInArray(hTeamFinalTanks,sTankSteamId)) != -1)
					RemoveFromArray(hTeamFinalTanks,i);
			}
		}		
	}
	strcopy(previousmap, sizeof(previousmap),currentmap);
	ClearArray(hPreviousMapTeamTanks);
}

public void OnMapEnd()
{
	g_iRoundStart = 0;
	g_iPlayerSpawn = 0;

	delete g_hPreRoundTimer;
}

void TC_ev_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	if( g_iPlayerSpawn == 0 && g_iRoundStart == 1 )
		CreateTimer(0.25, PluginStart);
	g_iPlayerSpawn = 1;

	int client = GetClientOfUserId(event.GetInt("userid"));
	if (queuedTank == client && client && IsClientInGame(client) && !IsFakeClient(client) && GetClientTeam(client) == 3 && IsPlayerAlive(client) && IsPlayerTank(client))
	{
		RecordTaker(client);
		queuedTank = 0;
		IsSecondTank = true;
		g_sFirstPickSteamId_ThisRound[0] = '\0';
	}
}

void TC_ev_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	queuedTank = 0;
	IsSecondTank = false;
	g_sFirstPickSteamId_ThisRound[0] = '\0';
	g_bHalfLive = false;

	if( g_iPlayerSpawn == 1 && g_iRoundStart == 0 )
		CreateTimer(0.25, PluginStart);

	g_iRoundStart = 1;
}

Action PluginStart(Handle timer)
{
	if (IsPluginDisabled()) return Plugin_Continue;

	g_iPreRoundSig = 0;
	g_sLastSkip[0] = '\0';
	delete g_hPreRoundTimer;
	g_hPreRoundTimer = CreateTimer(1.0, Timer_PreRound, _, TIMER_REPEAT);

	return Plugin_Continue;
}

Action Timer_PreRound(Handle timer)
{
	if (g_bHalfLive)
	{
		g_hPreRoundTimer = null;
		return Plugin_Stop;
	}

	PreRoundPick();
	return Plugin_Continue;
}

// riverside3: the next half's ghosts can appear before its round_start; stale flags from the half that just
public void TC_ev_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	g_iRoundStart = 0;
	g_iPlayerSpawn = 0;
}

void TC_ev_OnTeamChange(Event event, const char[] name, bool dontBroadcast)
{
	if (IsPluginDisabled()) return;

	int userid = event.GetInt("userid");
	CreateTimer(0.1, PlayerChangeTeamCheck, userid);//延遲一秒檢查
}

Action PlayerChangeTeamCheck(Handle timer, any userid)
{
	if (IsSecondTank || queuedTank == 0) return Plugin_Continue;

	int client = GetClientOfUserId(userid);
	if (client && IsClientInGame(client) && !IsFakeClient(client))
	{
		int team = GetClientTeam(client);
		if(team == 3)
		{
			if(client == queuedTank || strlen(g_sFirstPickSteamId_ThisRound) <= 0) return Plugin_Continue;

			static char sTankSteamId[32];
			// 回合開始時被選上tank的玩家回到了特感隊伍
			if(GetClientAuthId(client, AuthId_Steam2, sTankSteamId, sizeof(sTankSteamId)) 
				&& strcmp(sTankSteamId, g_sFirstPickSteamId_ThisRound) == 0)
			{
				queuedTank = client;
				static char queuedTankName[128];
				GetClientName(queuedTank,queuedTankName, sizeof(queuedTankName));
				CPrintToChatAll("%t","player will be the tank", queuedTankName); 
				QueueHunterFirst(queuedTank);
	
				return Plugin_Continue;
			}
		}
		else
		{
			// 被選上tank的玩家離開了特感隊伍
			if(client == queuedTank)
				ChoseTankAndPrintWhoBecome();
		}
	}

	return Plugin_Continue;
}

public OnClientDisconnect(client)
{
	if (IsPluginDisabled() || !IsClientInGame(client) || IsFakeClient(client)) return;

	if (client && client == queuedTank)
		ChoseTankAndPrintWhoBecome();
}

void ChoseTankAndPrintWhoBecome()
{
	if (IsPluginDisabled()) return;

	ChooseTank();
	if (queuedTank>0) 
	{
		static char queuedTankName[128];
		GetClientName(queuedTank,queuedTankName,sizeof(queuedTankName));
		CPrintToChatAll("%t","player will be the tank", queuedTankName); 
		QueueHunterFirst(queuedTank);
	}
	else if (queuedTank==-1){
		CPrintToChatAll("%t","l4d_tank_control3"); 
	}
	else if (queuedTank==-2){
		CPrintToChatAll("%t","l4d_tank_control4");
	}
}

public Action L4D_OnTryOfferingTankBot(int tank_index, bool &enterStasis)
{
	if(IsPluginDisabled()) return Plugin_Continue;

	if(L4D2Direct_GetTankPassedCount() >= 2)
		return Plugin_Continue;	

	if (tank_index && IsClientInGame(tank_index) && !IsFakeClient(tank_index)){
		for (int i=1; i <= MaxClients; i++) {
			if (!IsClientInGame(i))
				continue;

			if (GetClientTeam(i) == 2)
				continue;
				
			static char tank_indexName[128];
			GetClientName(tank_index,tank_indexName,128);
			CPrintToChat(i, "%T","l4d_tank_control5",i, tank_indexName);
			if (GetClientTeam(i) == 1) continue;

			CPrintToChat(i, "%T","l4d_tank_control6",i);
		}
		SetTankFrustration(tank_index, 100);
		L4D2Direct_SetTankPassedCount(L4D2Direct_GetTankPassedCount() + 1);
		Call_StartForward(g_hFwdRefill);
		Call_PushCell(tank_index);
		Call_Finish();

		return Plugin_Handled;
	}

	return Plugin_Continue;
}

public void L4D_OnTryOfferingTankBot_Post(int tank_index, bool enterStasis)
{
	if (IsPluginDisabled()) 
		return;

	if(L4D2Direct_GetTankPassedCount() >= 1)
		return;	

	if(IsSecondTank && queuedTank<=0)//第二隻克以後
	{
		ChooseTank();
		if(queuedTank == -1 && IsFinal) //最後一關所有人都當過另外重新輪盤 第二隻以後的克皆是不同的人當
			ChooseFinalTank();
	}
	else if (queuedTank == -2)//本來特感沒有人 現在克復活再選一次人
	{
		ChooseTank();
	}
	else if (queuedTank == -1)//自由搶第一隻克
	{
		CreateTimer(5.0, CheckForAITank, _, TIMER_FLAG_NO_MAPCHANGE);
	}
	if (queuedTank>0)
	{
		ForceTankPlayer(queuedTank);//強制該玩家當tank
	}
}

public Action:KickBot(Handle:timer, any:client)
{
	if ( client && IsClientInGame(client) && IsFakeClient(client))
	{
		KickClient(client);
	}
}

public Action:CheckForAITank(Handle:timer)
{

	for (new i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == 3 && GetEntProp(i, Prop_Send, "m_zombieClass") == 5)
		{
			if (!IsFakeClient(i))//Tank is not AI
			{
				static char SteamId[32];
				if (!GetClientAuthId(i, AuthId_Steam2, SteamId, sizeof(SteamId))) {
					continue;
				}

				if(HasBeenTank(SteamId) == false)
				{
					if(FindStringInArray(hTeamTanks, SteamId) == -1)
						PushArrayString(hTeamTanks, SteamId);
				}
				if(IsFinal)
				{
					if(FindStringInArray(hTeamFinalTanks, SteamId) == -1)
						PushArrayString(hTeamFinalTanks, SteamId);
				}

			}
			return Plugin_Handled;
		}
	}
	return Plugin_Handled;
}

void ChooseFinalTank() {

	decl String:SteamId[32];
	new Handle:SteamIds = CreateArray(32);
	new infectedplayer = 0;

	for (new i = 1; i < MaxClients+1; i++) {
		if (!IsClientInGame(i) ||IsFakeClient(i)) {
			continue;
		}

		if(!IsInfected(i))
			continue;
		
		infectedplayer++;

		if (!GetClientAuthId(i, AuthId_Steam2, SteamId, sizeof(SteamId))) {
			continue;
		}

		if (HasBeenFinalTank(SteamId) || i == queuedTank) {
			continue;
		}

		if(FindStringInArray(SteamIds, SteamId) == -1)
			PushArrayString(SteamIds, SteamId);
	}

	if (GetArraySize(SteamIds) == 0) {//沒有人可以成為tank
		if(infectedplayer == 0)//1.SI沒有人
			queuedTank = -2;
		else//2.代表兩邊的隊伍都找過 特感這裡所有人都當過tank
			queuedTank = -1;
		return;
	}

	// Using "int random" to vary the output
	// Using "GetGameTickCount" to vary the output
	// Using "SetRandomSeed" to generate a truly random number
	// Without this, the server will always output the same random numbers in the same order over reboots
	int random = GetRandomInt(0, 2147483647);
	SetRandomSeed(GetGameTickCount() + random);
	int idx = GetRandomInt(0, GetArraySize(SteamIds)-1);
	static char sTankSteamId[32];
	GetArrayString(SteamIds, idx, sTankSteamId, sizeof(sTankSteamId));
	queuedTank = GetInfectedPlayerBySteamId(sTankSteamId);
}

bool HasBeenFinalTank(const String:SteamId[])
{
	if(FindStringInArray(hTeamFinalTanks, SteamId) != -1)
		return true;
	else
		return false;
}

bool HasBeenTank(const String:SteamId[])
{
	if(FindStringInArray(hTeamTanks, SteamId) != -1)
		return true;
	else
		return false;
}

void ChooseTank() {

	decl String:SteamId[32];
	new Handle:SteamIds = CreateArray(32);
	new infectedplayer = 0;

	for (new i = 1; i < MaxClients+1; i++) {
		if (!IsClientInGame(i) ||IsFakeClient(i)) {
			continue;
		}

		if(!IsInfected(i))
			continue;

		infectedplayer++;

		if (!GetClientAuthId(i, AuthId_Steam2, SteamId, sizeof(SteamId))) {
			continue;
		}

		if (HasBeenTank(SteamId) || i == queuedTank) {
			continue;
		}

		if(FindStringInArray(SteamIds, SteamId) == -1)
			PushArrayString(SteamIds, SteamId);
	}

	if (GetArraySize(SteamIds) == 0) {//沒有人可以成為tank
		if(infectedplayer == 0)//1.SI沒有人
			queuedTank = -2;
		else//2.代表兩邊的隊伍都找過 特感這裡所有人都當過tank
			queuedTank = -1;
		return;
	}

	// Using "int random" to vary the output
	// Using "GetGameTickCount" to vary the output
	// Using "SetRandomSeed" to generate a truly random number
	// Without this, the server will always output the same random numbers in the same order over reboots
	int random = GetRandomInt(0, 2147483647);
	SetRandomSeed(GetGameTickCount() + random);
	int idx = GetRandomInt(0, GetArraySize(SteamIds)-1);
	static char sTankSteamId[32];
	GetArrayString(SteamIds, idx, sTankSteamId, sizeof(sTankSteamId));
	queuedTank = GetInfectedPlayerBySteamId(sTankSteamId);
}

void ForceTankPlayer(iTank) {
	for (new i = 1; i < MaxClients+1; i++) {
		if (!IsClientInGame(i)) {
			continue;
		}

		if (IsInfected(i)) {
			if (iTank == i) {
				L4D2Direct_SetTankTickets(i, 1000);
			}
			else {
				L4D2Direct_SetTankTickets(i, 0);
			}
		}
	}
}

int GetInfectedPlayerBySteamId(const String:SteamId[]) {
	decl String:cmpSteamId[32];

	for (new i = 1; i < MaxClients+1; i++) {
		if (!IsInfected(i)) {
			continue;
		}

		if (!GetClientAuthId(i, AuthId_Steam2, cmpSteamId, sizeof(cmpSteamId))) {
			continue;
		}

		if (StrEqual(SteamId, cmpSteamId)) {
			return i;
		}
	}

	return 0;
}

int GetPlayerBySteamId(const String:SteamId[]) {
	decl String:cmpSteamId[32];

	for (new i = 1; i < MaxClients+1; i++) {
		if (!IsClientInGame(i)) {
			continue;
		}

		if (!GetClientAuthId(i, AuthId_Steam2, cmpSteamId, sizeof(cmpSteamId))) {
			continue;
		}

		if (StrEqual(SteamId, cmpSteamId)) {
			return i;
		}
	}

	return 0;
}

bool IsPluginDisabled()
{
	if(g_bCvartankcontroldisable)
		return true;
	return (g_hCvarInfLimit.IntValue == 1 || g_hCvarSurLimit.IntValue == 1);
}


void ConVarChanged_Cvars(ConVar hCvar, const char[] sOldVal, const char[] sNewVal)
{
	GetCvars();
}

void GetCvars()
{
	g_bCvartankcontroldisable = hCvarFlags.BoolValue;
	g_bHunterFirst = g_hCvarHunterFirst.BoolValue;
}

Action ClearTeam_Cmd(int client, int args)
{
	if(IsPluginDisabled())
		return Plugin_Continue;

	ClearArray(hTeamTanks);
	ClearArray(hTeamFinalTanks);
	ClearArray(hPreviousMapTeamTanks);	
	
	ReplyToCommand(client,"[TS] %T","Tank Control has been clear and reset!",client);
	return Plugin_Handled;
}

/**
 * riverside3: during ready-up (or before the survivors leave without l4dready) choose the half's first tank
 * as soon as the infected side can answer, announce it, and give him his hunter then, so nobody's class
 * changes at go-live. The plan (pug-match) is asked again only when the infected humans change, since every
 * PUG_PlannedTank call logs a line. With no answer from the plan, the random "everyone once" pick waits for a
 * full infected team so it cannot pick among the first players to load. Go-live keeps its own pick for
 * anything left open (Native_ChoseTankPrintWhoBecome).
 */
void PreRoundPick()
{
	if (queuedTank > 0 && IsInfectedHuman(queuedTank))
	{
		HunterFirst(queuedTank);	// no-op once he is a hunter; waits for his and a partner's ghost
		return;
	}

	int sig = 0, humans = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsInfectedHuman(i)) continue;
		humans++;
		sig = sig * 31 + GetClientUserId(i);
	}
	if (humans == 0 || sig == g_iPreRoundSig) return;
	g_iPreRoundSig = sig;

	int was = queuedTank;
	if (humans < g_hCvarInfLimit.IntValue) return;	// still loading: the plan or a full team will answer
		
	ChooseTank();

	if (queuedTank > 0 && queuedTank != was)
	{
		//LogMessage("[tank_control] pre-round pick (%s): %L", "random", queuedTank);
		static char name[128];
		GetClientName(queuedTank, name, sizeof(name));
		CPrintToChatAll("%t", "player will be the tank", name);
		QueueHunterFirst(queuedTank);
	}
}

bool IsInfectedHuman(int client)
{
	return client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client) && GetClientTeam(client) == 3;
}

void QueueHunterFirst(int client)
{
	if (client > 0 && IsClientInGame(client))
		CreateTimer(HUNTER_FIRST_DELAY, Timer_HunterFirst, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

Action Timer_HunterFirst(Handle timer, any userid)
{
	int client = GetClientOfUserId(userid);
	if (client > 0 && client == queuedTank)	// still the queued tank 0.3 s later
		HunterFirst(client);

	return Plugin_Continue;
}

void HunterFirst(int tank)
{
	if (IsPluginDisabled() || !g_bHunterFirst || g_bHalfLive) return;
	if (!IsHumanGhost(tank)) return;	// not a ghost yet (or spawned): his own ghost entry comes back here
	int tankClass = ZClass(tank);
	if (tankClass == ZC_HUNTER || tankClass == ZC_TANK) return;
	if (tankClass != ZC_SMOKER && tankClass != ZC_BOOMER) return;

	int partners[MAXPLAYERS + 1], nPartners = 0, hunters = 0, sameClass = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != 3 || !IsPlayerAlive(i)) continue;
		int zc = ZClass(i);
		if (zc == ZC_HUNTER)
		{
			hunters++;
			if (i != tank && IsHumanGhost(i)) partners[nPartners++] = i;
		}
		else if (zc == tankClass && i != tank) sameClass++;	// other players of his class
	}

	char tankName[MAX_NAME_LENGTH], oldClass[16];
	GetClientName(tank, tankName, sizeof(tankName));
	ClassName(tankClass, oldClass, sizeof(oldClass));

	if (nPartners > 0)
	{
		int partner = partners[GetRandomInt(0, nPartners - 1)];
		char partnerName[MAX_NAME_LENGTH];
		GetClientName(partner, partnerName, sizeof(partnerName));
		SetGhostClass(tank, tankClass, ZC_HUNTER);
		SetGhostClass(partner, ZC_HUNTER, tankClass);
		//LogMessage("[tank_control] hunter first: %L (was %s) <-> %L (was Hunter)", tank, oldClass, partner);
		PrintToChat(tank, "[Tank] You will be the tank this map, so you start as Hunter; you swapped classes with %s (now %s).", partnerName, oldClass);
		PrintToChat(partner, "[Tank] %s will be the tank this map and starts as Hunter; you swapped classes with them (you are now %s).", tankName, oldClass);
		return;
	}

	// no teammate ghost holds a hunter: change him alone only if the hunter limit allows it and his class
	// is not the team's only smoker / boomer under a limit of 1
	int hunterLimit = g_hCvarHunterLimit.IntValue;
	ConVar classLimitCvar = (tankClass == ZC_SMOKER) ? g_hCvarSmokerLimit : g_hCvarBoomerLimit;
	int classLimit = classLimitCvar.IntValue;
	if (hunters >= hunterLimit)
	{
		//LogMessage("[tank_control] hunter first skipped: %L is %s, no hunter ghost to swap with and the team has %d of z_hunter_limit %d hunters", tank, oldClass, hunters, hunterLimit);
		return;
	}
	if (classLimit == 1 && sameClass == 0)
	{
		//LogMessage("[tank_control] hunter first skipped: %L is the team's only %s (limit 1) and no hunter ghost to swap with", tank, oldClass);
		return;
	}
	SetGhostClass(tank, tankClass, ZC_HUNTER);
	//LogMessage("[tank_control] hunter first: %L (was %s) -> Hunter, no hunter ghost to swap with (%d of z_hunter_limit %d hunters)", tank, oldClass, hunters, hunterLimit);
	PrintToChat(tank, "[Tank] You will be the tank this map, so you start as Hunter (was %s).", oldClass);
}

bool IsHumanGhost(int client)
{
	return IsInfectedHuman(client) && IsPlayerAlive(client) && GetEntProp(client, Prop_Send, "m_isGhost") == 1;
}

int ZClass(int client)
{
	return GetEntProp(client, Prop_Send, "m_zombieClass");
}

void ClassName(int zclass, char[] buf, int len)
{
	switch (zclass)
	{
		case ZC_SMOKER: strcopy(buf, len, "Smoker");
		case ZC_BOOMER: strcopy(buf, len, "Boomer");
		case ZC_HUNTER: strcopy(buf, len, "Hunter");
		case ZC_TANK:   strcopy(buf, len, "Tank");
		default:        FormatEx(buf, len, "class %d", zclass);
	}
}

void SetGhostClass(int client, int from, int to)
{
	int n = GetEntProp(client, Prop_Send, "m_classSpawnCount", 4, from);
	if (n > 0) SetEntProp(client, Prop_Send, "m_classSpawnCount", n - 1, 4, from);
	SetEntProp(client, Prop_Send, "m_classSpawnCount", GetEntProp(client, Prop_Send, "m_classSpawnCount", 4, to) + 1, 4, to);
	L4D_SetClass(client, to);
}

void RecordTaker(int client)
{
	static char sTankSteamId[32];

	if (GetClientAuthId(client, AuthId_Steam2, sTankSteamId, sizeof(sTankSteamId))) 
	{
		if(HasBeenTank(sTankSteamId) == false)
		{
			if(FindStringInArray(hTeamTanks, sTankSteamId) == -1)
				PushArrayString(hTeamTanks, sTankSteamId);
		}
		if(IsFinal)
		{
			if(FindStringInArray(hTeamFinalTanks, sTankSteamId) == -1)
				PushArrayString(hTeamFinalTanks, sTankSteamId);
		}
			
		if(FindStringInArray(hPreviousMapTeamTanks, sTankSteamId) == -1)
			PushArrayString(hPreviousMapTeamTanks, sTankSteamId);
	}
}