/*
 * l4d_witch_straight_start: a witch that starts her attack runs straight at her victim from the first moment.
 *
 * Stock L4D1: a sitting witch counts as "immobile" (INextBot::UpdateImmobileStatus, a 1 s check against a 30 unit
 * anchor), and DirectChasePath refuses to run straight at a victim while that flag is set. WitchAttack::OnStart never
 * clears it (ChaseVictim::OnStart does for common infected), so every attack starts on her nav path for 0.35 to 1.4 s
 * and she swerves before hooking onto the victim. When a witch's rage reaches 1.0 (her attack), this plugin calls
 * INextBot::ClearImmobileStatus and restarts the 1 s immobile check so it cannot flag her again before she has moved.
 *
 * Offsets in gamedata/l4d_witch_straight_start.txt. The first witch is checked: her INextBot's GetEntity() must
 * return the witch, or the plugin turns itself off and logs why.
 */
#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.0"

public Plugin myinfo = {
	name = "L4D1 Witch Straight Start",
	author = "Malevolence",
	description = "Witch attacks run straight at the victim from the start (clears the stock immobile latch)",
	version = PLUGIN_VERSION,
	url = ""
};

ConVar g_cvEnable;
Handle g_callGetEntity, g_callClear;
int g_offNextBot, g_offCheckDuration, g_offCheckStamp;
bool g_verified, g_broken;
bool g_done[2049];

public void OnPluginStart() {
	GameData gd = new GameData("l4d_witch_straight_start");
	if (gd == null) SetFailState("gamedata l4d_witch_straight_start.txt missing");
	g_offNextBot = gd.GetOffset("NextBotCombatCharacter::m_NextBot");
	g_offCheckDuration = gd.GetOffset("INextBot::m_immobileCheckTimer.m_duration");
	g_offCheckStamp = gd.GetOffset("INextBot::m_immobileCheckTimer.m_timestamp");
	int vGetEntity = gd.GetOffset("INextBot::GetEntity"), vClear = gd.GetOffset("INextBot::ClearImmobileStatus");
	delete gd;
	if (g_offNextBot <= 0 || g_offCheckDuration <= 0 || g_offCheckStamp <= 0 || vGetEntity <= 0 || vClear <= 0)
		SetFailState("gamedata offsets missing");

	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetVirtual(vGetEntity);
	PrepSDKCall_SetReturnInfo(SDKType_CBaseEntity, SDKPass_Pointer);
	g_callGetEntity = EndPrepSDKCall();
	StartPrepSDKCall(SDKCall_Raw);
	PrepSDKCall_SetVirtual(vClear);
	g_callClear = EndPrepSDKCall();
	if (g_callGetEntity == null || g_callClear == null) SetFailState("could not prepare INextBot calls");

	g_cvEnable = CreateConVar("l4d_witch_straight_start", "1", "1: a witch starting her attack is no longer counted as standing still, so she runs straight at her victim. 0: stock.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	CreateConVar("l4d_witch_straight_start_version", PLUGIN_VERSION, "plugin version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
}

public void OnEntityCreated(int entity, const char[] classname) {
	if (entity > 0 && entity <= 2048) g_done[entity] = false;
}

// The witch's INextBot, or Address_Null when the first-witch check failed.
Address NextBotOf(int witch) {
	Address nb = GetEntityAddress(witch) + view_as<Address>(g_offNextBot);
	if (!g_verified) {
		int ent = SDKCall(g_callGetEntity, nb);
		if (ent != witch) {
			g_broken = true;
			LogError("INextBot at witch+%d returned entity %d, not the witch %d: offsets do not match this server.so, plugin OFF", g_offNextBot, ent, witch);
			return Address_Null;
		}
		g_verified = true;
		LogMessage("ready: witch+%d is her INextBot (checked)", g_offNextBot);
	}
	return nb;
}

public void OnGameFrame() {
	if (g_broken || !g_cvEnable.BoolValue) return;
	int w = -1;
	while ((w = FindEntityByClassname(w, "witch")) != -1) {
		if (g_done[w]) continue;
		if (GetEntPropFloat(w, Prop_Send, "m_rage") < 1.0) continue;
		g_done[w] = true;
		Address nb = NextBotOf(w);
		if (nb == Address_Null) return;
		SDKCall(g_callClear, nb);
		StoreToAddress(nb + view_as<Address>(g_offCheckDuration), view_as<int>(1.0), NumberType_Int32);
		StoreToAddress(nb + view_as<Address>(g_offCheckStamp), view_as<int>(GetGameTime() + 1.0), NumberType_Int32);
	}
}
