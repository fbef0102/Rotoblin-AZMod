#pragma semicolon 1
#pragma newdecls required //強制1.7以後的新語法

#include <sourcemod>
#include <sdktools>
#include <geoip>
#include <basecomm>

#define PLUGIN_VERSION "2.3-2026/12/12"
#define PLUGIN_NAME	   "css_savechat_command"
#define DEBUG 0

public Plugin myinfo = 
{
	name = "[L4D/CSS/Any] SaveChat/SaveCommand",
	author = "citkabuto & Harry Potter",
	description = "Records player chat messages and commands to a file",
	version = PLUGIN_VERSION,
	url = "http://forums.alliedmods.net/showthread.php?t=117116"
}

EngineVersion g_eGameVersion;
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_eGameVersion = GetEngineVersion();

    return APLRes_Success;
}

#define CVAR_FLAGS                    FCVAR_NOTIFY
#define CVAR_FLAGS_PLUGIN_VERSION     FCVAR_NOTIFY|FCVAR_DONTRECORD|FCVAR_SPONLY

ConVar hostport, mp_gamemode;
char sHostport[10];
char g_sGamemode[64];

char chatFile[128];
Handle fileHandle       = null;
ConVar g_hCvarEnable, g_hCvarConsole;
bool g_bCvarEnable, g_bCvarConsole;

StringMap
	g_smIgnoreList;

int 
    g_iRoundStart, 
    g_iPlayerSpawn,
	g_iRoundCounter;

bool 
	g_bRoundEnded;

char 
	g_sCurrentMap[128];

public void OnPluginStart()
{
	hostport = FindConVar("hostport");
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2) mp_gamemode = FindConVar("mp_gamemode");
	GetOfficialCvars();
	hostport.AddChangeHook(ConVarChanged_OfficialCvars);
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2) mp_gamemode.AddChangeHook(ConVarChanged_OfficialCvars);

	g_hCvarEnable = 	CreateConVar( 	PLUGIN_NAME ... "_enable",  "1", "0=Plugin off, 1=Plugin on.", CVAR_FLAGS, true, 0.0, true, 1.0); 
	g_hCvarConsole = 	CreateConVar( 	PLUGIN_NAME ... "_command", "1", "If 1, Record and save console commands.", CVAR_FLAGS, true, 0.0, true, 1.0); 
	CreateConVar(PLUGIN_NAME ... "_version", PLUGIN_VERSION, "Save Player Chat Messages Plugin", CVAR_FLAGS_PLUGIN_VERSION);
	AutoExecConfig(true, "savechat");
	
	GetCvars();
	g_hCvarEnable.AddChangeHook(ConVarChanged_Cvars);
	g_hCvarConsole.AddChangeHook(ConVarChanged_Cvars);

	HookEvent("player_disconnect", 		event_PlayerDisconnect);
	HookEvent("round_start",            Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("player_spawn",           Event_PlayerSpawn);
	HookEvent("round_end",				Event_RoundEnd,		EventHookMode_PostNoCopy); //trigger twice in versus/survival/scavenge mode, one when all survivors wipe out or make it to saferom, one when first round ends (second round_start begins).
	
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2)
	{
		HookEvent("map_transition", 		Event_RoundEnd,		EventHookMode_PostNoCopy); //1. all survivors make it to saferoom in and server is about to change next level in coop mode (does not trigger round_end), 2. all survivors make it to saferoom in versus
		HookEvent("mission_lost", 			Event_RoundEnd,		EventHookMode_PostNoCopy); //all survivors wipe out in coop mode (also triggers round_end)
		HookEvent("finale_win", 			Event_RoundEnd,		EventHookMode_PostNoCopy); //戰役最後一關通關勝利 (does not trigger round_end)
	}

	AddCommandListener(ServerCmd_changelevel, "changelevel");

	g_smIgnoreList = new StringMap();
	g_smIgnoreList.SetValue("spec_prev", true);
	g_smIgnoreList.SetValue("spec_next", true);
	g_smIgnoreList.SetValue("spec_mode", true);
	g_smIgnoreList.SetValue("vmodenable", true); // join server check
	g_smIgnoreList.SetValue("vban", true); // join server check
	g_smIgnoreList.SetValue("joingame", true);
	g_smIgnoreList.SetValue("jointeam", true);
	g_smIgnoreList.SetValue("vote", true); // Vote Yes / Vote No
	g_smIgnoreList.SetValue("demorestart", true);
	g_smIgnoreList.SetValue("menuselect", true); // menuselect 1~9
	g_smIgnoreList.SetValue("achievement_earned", true); // achievement_earned x x

	// l4d1/2
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2)
	{
		g_smIgnoreList.SetValue("skipouttro", true);
		g_smIgnoreList.SetValue("vocalize", true); // character vocalize
		g_smIgnoreList.SetValue("choose_closedoor", true); // close door
		g_smIgnoreList.SetValue("choose_opendoor", true); // open door
	}
	//css
	else if(g_eGameVersion == Engine_CSS)
	{
		g_smIgnoreList.SetValue("buyammo1", true);
		g_smIgnoreList.SetValue("buyammo2", true);
		g_smIgnoreList.SetValue("commandmenu", true);
		g_smIgnoreList.SetValue("joinclass", true); // select character
		g_smIgnoreList.SetValue("demo", true); // character vocalize
		g_smIgnoreList.SetValue("drop", true); // drop weapon
		g_smIgnoreList.SetValue("buy", true); // buy weapon
	}
}

void ConVarChanged_OfficialCvars(ConVar convar, const char[] oldValue, const char[] newValue)
{
	GetOfficialCvars();
}

void GetOfficialCvars()
{
	hostport.GetString(sHostport, sizeof(sHostport));
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2) mp_gamemode.GetString(g_sGamemode, sizeof(g_sGamemode));
}

void ConVarChanged_Cvars(ConVar convar, const char[] oldValue, const char[] newValue)
{
	GetCvars();
}

void GetCvars()
{
	g_bCvarEnable = g_hCvarEnable.BoolValue;
	g_bCvarConsole = g_hCvarConsole.BoolValue;
}

public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs)
{
	if(g_bCvarEnable == false)
		return Plugin_Continue;

	if(client < 0 || client > MaxClients)
		return Plugin_Continue;

	if (client > 0 && IsClientInGame(client) && BaseComm_IsClientGagged(client) == true) //this client has been gagged
		return Plugin_Continue;	

	if (strcmp(command, "say_team") == 0)
	{
		LogChat2(client, sArgs, true);
	}
	else
	{
		LogChat2(client, sArgs, false);
	}

	return Plugin_Continue;
}

// 不會檢測到客戶端能執行的指令
public Action OnClientCommand(int client, int args) 
{
	if(g_bCvarEnable == false || g_bCvarConsole == false)
		return Plugin_Continue;

	if(client < 0 || client > MaxClients)
		return Plugin_Continue;

	LogCommand(client);
	return Plugin_Continue;
}

/**
 * 當控制台輸入changelevel時，發生在OnMapEnd之前
 * 過關換圖也會有changelevel xxxxx (xxxxx is map name)
 * 投票換圖或重新章節 也會有changelevel xxxxx (xxxxx is map name)
 * 管理員!admin->換圖 也會有changelevel xxxxx (xxxxx is map name)
 * 插件使用 ServerCommand("changelevel %s", ..... 也會有changelevel xxxxx (xxxxx is map name)
 * 插件使用 ForceChangeLevel("xxxxxx", ..... 也會有changelevel xxxxx (xxxxx is map name)
 */
Action ServerCmd_changelevel(int client, const char[] command, int argc)
{
	if(g_bCvarEnable == false)
		return Plugin_Continue;

	static char map[128];
	static char msg[1024];
	static char time[21];

	if(argc > 0)
	{
		GetCmdArg(1, map, sizeof(map));
	}
	else
	{
		FormatEx(map, sizeof(map), "unknown");
	}

	FormatTime(time, sizeof(time), "%d/%m/%Y %H:%M:%S", -1);
	FormatEx(msg, sizeof(msg), "[%s] --- Prepare To Change Map -> %s ---", time, map);

	SaveMessage("--=================================================================--");
	SaveMessage(msg);
	SaveMessage("--=================================================================--");

	return Plugin_Continue;
}

public void OnMapStart()
{
	g_iRoundCounter = 0;
	if(g_bCvarEnable == false)
		return;

	static char msg[1024];
	static char date[21];
	static char time[21];
	static char logFile[100];

	GetCurrentMap(g_sCurrentMap, sizeof(g_sCurrentMap));

	/* The date may have rolled over, so update the logfile name here */
	FormatTime(date, sizeof(date), "%Y_%m_%d", -1);
	Format(logFile, sizeof(logFile), "/logs/chat/server_%s_chat_%s.log", sHostport, date);
	BuildPath(Path_SM, chatFile, PLATFORM_MAX_PATH, logFile);

	FormatTime(time, sizeof(time), "%d/%m/%Y %H:%M:%S", -1);
	FormatEx(msg, sizeof(msg), "[%s] --- Map Start: %s ---", time, g_sCurrentMap);

	SaveMessage("--=================================================================--");
	SaveMessage(msg);
	SaveMessage("--=================================================================--");
}

public void OnMapEnd()
{
	ClearDefault();

	if(g_bCvarEnable == false)
		return;

	static char msg[1024];
	static char time[21];

	FormatTime(time, sizeof(time), "%d/%m/%Y %H:%M:%S", -1);
	FormatEx(msg, sizeof(msg), "[%s] --- Map End: %s ---", time, g_sCurrentMap);

	SaveMessage("--=================================================================--");
	SaveMessage(msg);
	SaveMessage("--=================================================================--");
}

public void OnClientPostAdminCheck(int client)
{
	if(g_bCvarEnable == false)
		return;

	if(IsFakeClient(client)) 
		return;

	static char msg[2048];
	static char time[21];
	static char country[3];
	static char steamID[128];
	static char playerIP[50];
	
	GetClientAuthId(client, AuthId_Steam2, steamID, sizeof(steamID));
	
	if(GetClientIP(client, playerIP, sizeof(playerIP), true) == false) {
		//country   = "  "
	} else {
		if(GeoipCode2(playerIP, country) == false) {
			//country = "  ";
		}
	}
	
	FormatTime(time, sizeof(time), "%H:%M:%S", -1);
	FormatEx(msg, sizeof(msg), "[%s] (%-20s | %-15s) %-25N has joined.",
		time,
		steamID,
		playerIP,
		client);

	SaveMessage(msg);
}

void event_PlayerDisconnect(Event event, const char[] name, bool dontBroadcast) 
{
	if(g_bCvarEnable == false)
		return;

	int client = GetClientOfUserId(event.GetInt("userid"));

	static char msg[2048];
	static char time[21];
	//static char country[3];
	static char steamID[64];
	static char playerIP[50];
	static char reason[128];
	event.GetString("reason", reason, sizeof(reason));
	
	if(client == 0 && strcmp(reason, "Connection closing", false) == 0)
	{
		static char playerName[128];
		event.GetString("name", playerName, sizeof(playerName));

		static char networkid[32];
		event.GetString("networkid", networkid, sizeof(networkid));

		FormatTime(time, sizeof(time), "%H:%M:%S", -1);
		FormatEx(msg, sizeof(msg), "[%s] (%-20s | %-15s) %-25s has left (%s)",
			time,
			networkid,
			"Unknown",
			playerName,
			reason);

		SaveMessage(msg);
		return;
	}
	
	if( client && !IsFakeClient(client) )
	{
		GetClientAuthId(client, AuthId_Steam2, steamID, sizeof(steamID));
		
		if(GetClientIP(client, playerIP, sizeof(playerIP), true) == false) {
			//country   = "  "
		} else {
			//if(GeoipCode2(playerIP, country) == false) {
			//	//country = "  ";
			//}
		}
		
		FormatTime(time, sizeof(time), "%H:%M:%S", -1);
		FormatEx(msg, sizeof(msg), "[%s] (%-20s | %-15s) %-25N has left (%s).",
			time,
			steamID,
			playerIP,
			client,
			reason);

		SaveMessage(msg);
	}
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast) 
{
	if( g_iPlayerSpawn == 1 && g_iRoundStart == 0 )
		CreateTimer(0.1, Timer_NewRoundStart, _, TIMER_FLAG_NO_MAPCHANGE);
	g_iRoundStart = 1;

	g_bRoundEnded = false;
}

void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{ 
    if( g_iPlayerSpawn == 0 && g_iRoundStart == 1 )
        CreateTimer(0.1, Timer_NewRoundStart, _, TIMER_FLAG_NO_MAPCHANGE);
    g_iPlayerSpawn = 1;	
}

Action Timer_NewRoundStart(Handle timer)
{
	ClearDefault();
	g_iRoundCounter++;

	if(g_bCvarEnable == false)
		return Plugin_Continue;

	static char msg[1024];
	static char time[21];

	FormatTime(time, sizeof(time), "%d/%m/%Y %H:%M:%S", -1);
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2) FormatEx(msg, sizeof(msg), "[%s] --- Round %d Start, Game Mode: %s ---", time, g_iRoundCounter, g_sGamemode);
	else FormatEx(msg, sizeof(msg), "[%s] --- Round %d Start ---", time, g_iRoundCounter);
	
	SaveMessage("--=================================================================--");
	SaveMessage(msg);
	SaveMessage("--=================================================================--");

    return Plugin_Continue;
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast) 
{
	ClearDefault();

	if(g_bCvarEnable && !g_bRoundEnded)
	{
		static char msg[1024];
		static char time[21];

		FormatTime(time, sizeof(time), "%d/%m/%Y %H:%M:%S", -1);
		if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2) FormatEx(msg, sizeof(msg), "[%s] --- Round %d End, Game Mode: %s ---", time, g_iRoundCounter, g_sGamemode);
		else FormatEx(msg, sizeof(msg), "[%s] --- Round %d End ---", time, g_iRoundCounter);

		SaveMessage("--=================================================================--");
		SaveMessage(msg);
		SaveMessage("--=================================================================--");
	}

	g_bRoundEnded = true;
}

void LogChat2(int client, const char[] sArgs, bool teamchat)
{
	static char Args[512];
	static char msg[2048];
	static char time[21];
	static char country[3];
	static char playerIP[50];
	static char teamName[20];
	static char steamID[128];
	
	if (client == 0 || !IsClientInGame(client)) {
		country[0] = '\0';
		teamName[0] = '\0';
		playerIP[0] = '\0';
		steamID[0] = '\0';
	} else {
		if(GetClientIP(client, playerIP, sizeof(playerIP), true) == false) {
			//country   = "  ";
		} else {
			if(GeoipCode2(playerIP, country) == false) {
				//country = "  ";
			}
		}
		my_GetTeamName(GetClientTeam(client), teamName, sizeof(teamName));
		GetClientAuthId(client, AuthId_Steam2, steamID, sizeof(steamID));
	}
	FormatTime(time, sizeof(time), "%H:%M:%S", -1);
	FormatEx(Args, sizeof(Args), "%s", sArgs);
	//ReplaceString(Args, sizeof(Args), "%", "%%");

	FormatEx(msg, sizeof(msg), "[%s] (%-20s | %-15s) [%s] %-25N : %s%s",
		time,
		steamID,
		playerIP,
		teamName,
		client,
		teamchat == true ? "(TEAM) " : "",
		Args);

	SaveMessage(msg);
}

void LogCommand(int client)
{
	static char cmd[64];
	static char text[1024];

	GetCmdArg(0, cmd, sizeof(cmd));
	StringToLowerCase(cmd);
	bool bTemp;
	if( g_smIgnoreList.GetValue(cmd, bTemp) == true )
	{
		return;
	}

	GetCmdArgString(text, sizeof(text));
	StripQuotes(text);

	static char country[3];
	static char playerIP[50];
	static char teamName[20];
	static char msg[2048];
	static char time[21];
	static char steamID[128];
	
	if (client == 0 || !IsClientInGame(client)) {
		country[0] = '\0';
		teamName[0] = '\0';
		playerIP[0] = '\0';
		steamID[0] = '\0';
	} else {
		/* Get 2 digit country code for current player */
		if(GetClientIP(client, playerIP, sizeof(playerIP), true) == false) {
			//country   = "  ";
		} else {
			if(GeoipCode2(playerIP, country) == false) {
				//country = "  ";
			}
		}
		my_GetTeamName(GetClientTeam(client), teamName, sizeof(teamName));
		GetClientAuthId(client, AuthId_Steam2, steamID, sizeof(steamID));
	}
	FormatTime(time, sizeof(time), "%H:%M:%S", -1);
	//ReplaceString(text, sizeof(text), "%", "%%");

	FormatEx(msg, sizeof(msg), "[%s] (%-20s | %-15s) [%s] %-25N : (CMD) %s %s",
		time,
		steamID,
		playerIP,
		teamName,
		client,
		cmd,
		text);

	SaveMessage(msg);
}

void SaveMessage(const char[] message)
{
	fileHandle = OpenFile(chatFile, "a");  /* Append */
	if(fileHandle == null)
	{
		// 十進制: 511 -> 八進制: 777
		// 八進制寫法: 0o777
		CreateDirectory("/addons/sourcemod/logs/chat", 0o777);
		fileHandle = OpenFile(chatFile, "a"); //open again
		if(fileHandle == null)
		{
			LogError("Can not create chat file: %s", chatFile);
			return;
		}
	}

	//  log line used as a format string. A name like %s%s made WriteFileLine throw. The line was lost and the file handle leaked.
	// Fix: WriteFileLine(fileHandle, "%s", message), and remove the % to %% replaces (they would log "100%%").
	WriteFileLine(fileHandle, "%s", message);
	delete fileHandle;
}

void my_GetTeamName(int team, char[] sTeamName, int size)
{
	if(g_eGameVersion == Engine_Left4Dead || g_eGameVersion == Engine_Left4Dead2)
	{
		switch(team)
		{
			case 1:
			{
				FormatEx(sTeamName, size, "Spe");
			}
			case 2:
			{
				FormatEx(sTeamName, size, "Sur");
			}
			case 3:
			{
				FormatEx(sTeamName, size, "Inf");
			}
			case 4:
			{
				FormatEx(sTeamName, size, "NPC");
			}
			default:
			{
				FormatEx(sTeamName, size, "Unknown");
			}
		}
	}
	else if(g_eGameVersion == Engine_CSS)
	{
		switch(team)
		{
			case 1:
			{
				FormatEx(sTeamName, size, "Spe");
			}
			case 2:
			{
				FormatEx(sTeamName, size, "T");
			}
			case 3:
			{
				FormatEx(sTeamName, size, "CT");
			}
			default:
			{
				FormatEx(sTeamName, size, "None");
			}
		}
	}
	else
	{
		FormatEx(sTeamName, size, "Team: %d", team);
	}
}

void StringToLowerCase(char[] input)
{
    for (int i = 0; i < strlen(input); i++)
    {
        input[i] = CharToLower(input[i]);
    }
}

void ClearDefault()
{
	g_iRoundStart = 0;
	g_iPlayerSpawn = 0;
}