/*
 *	l4d2_si_respawn - 接管玩家特感（SI）的复活计时
 *
 *	v1.4.0（2026-12-23）：
 *	  · 模式 2 计分调整（其余链路不变）：
 *	      血量额外时间 E = (1 - P) × (N×1)（12 人时满值 12 秒，原为 N×2）。
 *	      新增倒地/死亡动态分数 D：每有 1 名生还者倒地或死亡 +0.5 秒，
 *	      满值 N×0.5（12 人时 6 秒）；超过上限时按上限计。
 *	      未缩放时间 T = 本次随机基准 B(16~18) + E + D。
 *	      之后的真人感染者数 / z_max_player_zombies 缩放与 min 下限不变。
 *
 *	v1.3.0（2026-12-21）：
 *	  · 模式 1/2 的基准不再是每回合抽一次；每次特感死亡/复活独立从
 *	    [l4d2_sirespawn_base_min, l4d2_sirespawn_base_max]（默认 16~18）抽整数。
 *	    同一名特感的 player_death / ghost_spawn_time 双路径复用同一次抽取与延迟。
 *	  · 模式 1（默认）公式不变：基准 + 缺感染者×per_missing + 倒地×per_incapped
 *	    + 死亡×per_dead，最终不低于 l4d2_sirespawn_min（默认 5 秒）。
 *	  · 模式 2：
 *	      生还者上限 N = l4d_survivor_limit（退回 survivor_limit/4）。
 *	      每名存活且未倒地的生还者（真人和 AI 都算）计入
 *	        Hp = clamp(实血 + L4D_GetTempHealth() 当前有效虚血, 0, 100)；
 *	      倒地、死亡、空位计 0。总体血量 P = ΣHp / (N×100)，限制在 [0,1]。
 *	      血量额外时间 E = (1 - P) × (N×2)（12 人时满值 24 秒）。
 *	      未缩放时间 T = 本次随机基准 B(16~18) + E。
 *	      真正感染者人数 I = 在线真人、感染队的玩家数（不含 AI）；
 *	      上限 Z = z_max_player_zombies（当前 12）。
 *	      若 I < Z：最终 = T × (I / Z)；否则最终 = T。最终不低于 min。
 *	  · sihud 用只读原语获取当前状态下“最低基准~最高基准”对应的动态范围，
 *	    不消耗随机数；新原语 L4D2_SIRespawn_GetDelayRange(min,max) 返回 bool。
 *	    L4D2_SIRespawn_GetCurrentDelay() 保留兼容，返回该范围的下限整秒
 *	    （禁用时旧原语 -1、新原语 false）。
 *
 *	接管链路（v1.1.0 起）：
 *	  1) player_death(Post) 为主：抽本次基准 → 写插件绝对时刻/引擎 m_flBecomeGhostAt；
 *	  2) ghost_spawn_time(Pre)：异常兜底，复用本次已抽的基准/延迟，改写 spawntime；
 *	  3) L4D_OnEnterGhostStatePre：到点前拦住，防止引擎提前放行；
 *	  4) 1 秒安全计时器：到点仍未进 ghost 就 L4D_BecomeGhost 推一把（最多 10 次）；
 *	  5) 进 ghost / 实体化 / 掉线 / 换队 / 换图 / 回合起止都清理本次抽取状态。
 *
 *	l4d2_sirespawn_debug 默认 0 = 静默；设 1 才用 LogMessage 记日志。
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <left4dhooks>

#define PLUGIN_VERSION "1.4.0"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3

#define SAFETY_MAX_RETRY 10

#define RESPAWN_MODE_CLASSIC 1
#define RESPAWN_MODE_HEALTH  2

ConVar g_hEnable;
ConVar g_hBaseMin;
ConVar g_hBaseMax;
ConVar g_hInfectedRef;
ConVar g_hPerMissing;
ConVar g_hPerIncapped;
ConVar g_hPerDead;
ConVar g_hCountAI;
ConVar g_hMinValue;
ConVar g_hDebug;
ConVar g_hMode;
ConVar g_hMaxPlayerZombies;

float  g_fRolledDelay[MAXPLAYERS + 1];
bool   g_bRolled[MAXPLAYERS + 1];
float  g_fGhostAt[MAXPLAYERS + 1];
bool   g_bPending[MAXPLAYERS + 1];
bool   g_bOverride[MAXPLAYERS + 1];
int    g_iRetry[MAXPLAYERS + 1];
Handle g_hSafetyTimer;

bool g_bHasSetGhostAt;
bool g_bHasBecomeGhost;

public Plugin myinfo =
{
	name = "l4d2_si_respawn",
	author = "apples1949",
	description = "玩家特感复活时长：基准 16~18 秒，按双方人数动态增减（默认静默，debug 可开日志）",
	version = PLUGIN_VERSION,
	url = "https://github.com/apples1949"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
		return APLRes_SilentFailure;

	CreateNative("L4D2_SIRespawn_GetCurrentDelay", Native_GetCurrentDelay);
	CreateNative("L4D2_SIRespawn_GetDelayRange", Native_GetDelayRange);

	return APLRes_Success;
}

/**
 * native int L4D2_SIRespawn_GetCurrentDelay()
 * 兼容旧调用：返回按当前场上状态算出的动态复活范围下限（四舍五入到整秒）；
 * 插件被禁用时返回 -1。只读，不消耗随机数、不改变任何计时器。
 */
public any Native_GetCurrentDelay(Handle plugin, int numParams)
{
	if (g_hEnable == null || !g_hEnable.BoolValue)
		return -1;

	float fMin, fMax;
	ComputeDelayRange(fMin, fMax);
	return RoundToNearest(fMin);
}

/**
 * native bool L4D2_SIRespawn_GetDelayRange(int &iMin, int &iMax)
 * 返回当前场上状态下、基准取 base_min/base_max 时对应的最低/最高动态复活秒数
 * （均四舍五入到整秒）。只读，不抽随机数；插件禁用时返回 false。
 */
public any Native_GetDelayRange(Handle plugin, int numParams)
{
	if (g_hEnable == null || !g_hEnable.BoolValue)
		return false;

	float fMin, fMax;
	ComputeDelayRange(fMin, fMax);
	SetNativeCellRef(1, RoundToNearest(fMin));
	SetNativeCellRef(2, RoundToNearest(fMax));
	return true;
}

public void OnPluginStart()
{
	g_hEnable      = CreateConVar("l4d2_sirespawn_enable", "1", "1=接管 SI 复活计时；0=完全不管，恢复引擎原生 z_ghost_delay_min/max", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hBaseMin     = CreateConVar("l4d2_sirespawn_base_min", "16", "基准时长随机下限（秒）。每次特感复活都在 [base_min, base_max] 里独立随机取一个整数值", FCVAR_NOTIFY, true, 0.0, true, 120.0);
	g_hBaseMax     = CreateConVar("l4d2_sirespawn_base_max", "18", "基准时长随机上限（秒）。小于 base_min 时按 base_min 处理", FCVAR_NOTIFY, true, 0.0, true, 120.0);
	g_hInfectedRef = CreateConVar("l4d2_sirespawn_infected_ref", "12", "感染者参考人数。当前感染者玩家数少于此值时按 per_missing 扣秒；多于或等于此值不扣不加", FCVAR_NOTIFY, true, 0.0, true, 32.0);
	g_hPerMissing  = CreateConVar("l4d2_sirespawn_per_missing_infected", "-1.0", "每少 1 名感染者玩家调整的秒数。负值=扣秒（人少刷得快），0=不按人数调整", FCVAR_NOTIFY, true, -30.0, true, 30.0);
	g_hPerIncapped = CreateConVar("l4d2_sirespawn_per_incapped", "1.0", "每名倒地生还者增加的秒数。0=不因倒地调整，负值=倒地反而加快", FCVAR_NOTIFY, true, -30.0, true, 30.0);
	g_hPerDead     = CreateConVar("l4d2_sirespawn_per_dead", "2.0", "每名死亡生还者增加的秒数。0=不因死亡调整，负值=死亡反而加快", FCVAR_NOTIFY, true, -30.0, true, 30.0);
	g_hCountAI     = CreateConVar("l4d2_sirespawn_count_ai", "0", "0=只统计真人玩家（AI 不计入人数、也不接管 AI 的复活）；1=AI 一起统计并一并接管", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hMinValue    = CreateConVar("l4d2_sirespawn_min", "5.0", "模式1/2最终复活时间下限（秒）。无论如何调整、缩放都不会低于这个值", FCVAR_NOTIFY, true, 0.0, true, 120.0);
	g_hDebug       = CreateConVar("l4d2_sirespawn_debug", "0", "0=不输出日志（默认）；1=用 LogMessage 记录基准重算/计时启动/实际放行/被跳过及原因", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_hMode        = CreateConVar("l4d2_sirespawn_mode", "1", "复活时长算法: 1=按人数/倒地/死亡调整(默认); 2=每次复活随机基准16~18 + 血量缺口×(生还者上限×1) + 倒地/死亡生还者×0.5(满值生还者上限×0.5), 再按真人感染者数/z_max_player_zombies缩放, 不低于min", FCVAR_NOTIFY, true, 1.0, true, 2.0);
	g_hMaxPlayerZombies = FindConVar("z_max_player_zombies");

	// ghost_spawn_time 才是引擎真正设定鬼魂倒计时的时机，必须挂 Pre 才能改写 spawntime
	HookEvent("ghost_spawn_time", Event_GhostSpawnTime, EventHookMode_Pre);
	HookEvent("player_death", Event_PlayerDeath, EventHookMode_Post);
	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("round_end", Event_RoundEnd, EventHookMode_PostNoCopy);
	HookEvent("player_team", Event_PlayerTeam, EventHookMode_Post);

	// Left4DHooks 的这些 native 是 MarkNativeAsOptional 的，旧版本可能没有
	g_bHasSetGhostAt  = (GetFeatureStatus(FeatureType_Native, "L4D_SetBecomeGhostAt") == FeatureStatus_Available);
	g_bHasBecomeGhost = (GetFeatureStatus(FeatureType_Native, "L4D_BecomeGhost") == FeatureStatus_Available);

	if (!g_bHasSetGhostAt)
		LogError("[sirespawn] Left4DHooks 缺少 L4D_SetBecomeGhostAt，引擎倒计时无法同步，只能靠兜底拦截");

	g_hSafetyTimer = CreateTimer(1.0, Timer_SafetyTick, _, TIMER_REPEAT);

	for (int i = 1; i <= MaxClients; i++)
		ResetClientState(i, "OnPluginStart");
}

public void OnMapStart()
{
	for (int i = 1; i <= MaxClients; i++)
		ResetClientState(i, "OnMapStart");
}

public void OnClientDisconnect(int client)
{
	ResetClientState(client, "OnClientDisconnect");
}

public void OnPluginEnd()
{
	delete g_hSafetyTimer;
}

/**
 * 清掉某个 client 的全部状态。reason 只用于 debug 日志。
 */
void ResetClientState(int client, const char[] reason)
{
	if (client < 1 || client > MaxClients)
		return;

	if (g_bPending[client] || g_fGhostAt[client] > 0.0)
		LogDbg("清理 client %L 的待复活状态（原因：%s，剩余 %.1f 秒）",
			client, reason, g_fGhostAt[client] - GetGameTime());

	g_bPending[client]  = false;
	g_fGhostAt[client]  = 0.0;
	g_bOverride[client] = false;
	g_iRetry[client]    = 0;
	g_fRolledDelay[client] = 0.0;
	g_bRolled[client] = false;
}

void LogDbg(const char[] fmt, any ...)
{
	if (!g_hDebug.BoolValue)
		return;

	char sBuf[256];
	VFormat(sBuf, sizeof(sBuf), fmt, 2);
	LogMessage("[sirespawn] %s", sBuf);
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	// 新回合所有人都会重生，上一回合遗留的待复活状态必须清掉
	for (int i = 1; i <= MaxClients; i++)
		ResetClientState(i, "round_start");
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	for (int i = 1; i <= MaxClients; i++)
		ResetClientState(i, "round_end");
}

void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client < 1 || client > MaxClients)
		return;

	// 换队后旧的倒计时不再有意义
	ResetClientState(client, "player_team");
}

/**
 * 引擎真正设置鬼魂倒计时的时机。这里改写 spawntime 让客户端 HUD 立刻同步，
 * 同时调 L4D_SetBecomeGhostAt 把内部 m_flBecomeGhostAt 一起改掉。
 */
public Action Event_GhostSpawnTime(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_hEnable.BoolValue)
		return Plugin_Continue;

	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return Plugin_Continue;

	if (GetClientTeam(client) != TEAM_INFECTED)
		return Plugin_Continue;

	// 自己调 L4D_SetBecomeGhostAt 会同步再触发一次本事件（引擎内部 FireEvent("ghost_spawn_time")），
	// 靠这个标记断开递归。注意：这里不能直接 return Plugin_Continue —— 否则引擎那次嵌套触发
	// 仍会把 z_ghost_delay 的原始值写进 HUD，覆盖掉外层刚算好的秒数。
	// 所以仍然改写 spawntime，只是跳过「再调一次 SetBecomeGhostAt」这一步。
	if (g_bOverride[client])
	{
		if (g_fGhostAt[client] > 0.0)
		{
			int iRemain = RoundToNearest(g_fGhostAt[client] - GetGameTime());
			if (iRemain < 0)
				iRemain = 0;

			if (event.GetInt("spawntime") != iRemain)
				event.SetInt("spawntime", iRemain);

			return Plugin_Changed;
		}

		return Plugin_Continue;
	}

	if (!g_hCountAI.BoolValue && IsFakeClient(client))
	{
		LogDbg("跳过 %L：AI 且 count_ai=0", client);
		return Plugin_Continue;
	}

	int iEngineTime = event.GetInt("spawntime");
	float fDelay = GetOrRollRespawnDelay(client, "ghost_spawn_time");
	ApplyGhostDelay(client, fDelay, "ghost_spawn_time");

	int iNewTime = RoundToNearest(fDelay);
	event.SetInt("spawntime", iNewTime);

	LogDbg("接管 %L：引擎原倒计时 %d 秒 → 插件 %d 秒（内部时刻 %.2f）",
		client, iEngineTime, iNewTime, g_fGhostAt[client]);

	return Plugin_Changed;
}

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_hEnable.BoolValue)
		return;

	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return;

	if (GetClientTeam(client) != TEAM_INFECTED)
		return;

	if (!g_hCountAI.BoolValue && IsFakeClient(client))
	{
		LogDbg("跳过 %L 的死亡事件：AI 且 count_ai=0", client);
		return;
	}

	// 主路径：每次死亡为本次复活独立抽基准并固定延迟；若 ghost_spawn_time 已先到则复用同一次结果
	float fDelay = GetOrRollRespawnDelay(client, "player_death");
	ApplyGhostDelay(client, fDelay, "player_death");

	LogDbg("%L 死亡，按 player_death 记下本次 %.1f 秒（ghost_spawn_time 若到达会复用）",
		client, fDelay);
}

/**
 * 把「延迟秒数」同时写进插件状态与引擎内部计时器。
 * 注意：L4D_SetBecomeGhostAt 收的是**绝对时间**（GetGameTime() 基准），不是剩余秒数。
 */
void ApplyGhostDelay(int client, float fDelay, const char[] source)
{
	g_fGhostAt[client] = GetGameTime() + fDelay;
	g_bPending[client] = true;
	g_iRetry[client]   = 0;

	if (!g_bHasSetGhostAt)
		return;

	g_bOverride[client] = true;
	L4D_SetBecomeGhostAt(client, g_fGhostAt[client]);
	g_bOverride[client] = false;

	LogDbg("%L 倒计时已写入引擎（来源 %s，%.1f 秒）", client, source, fDelay);
}

void GetBaseBounds(int &iMin, int &iMax)
{
	iMin = g_hBaseMin.IntValue;
	iMax = g_hBaseMax.IntValue;
	if (iMax < iMin)
		iMax = iMin;
}

float ComputeClassicDelay(int iBase, bool bLog)
{
	bool bAI = g_hCountAI.BoolValue;

	int iInfected = 0;
	int iIncapped = 0;
	int iDead = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i))
			continue;

		if (!bAI && IsFakeClient(i))
			continue;

		int iTeam = GetClientTeam(i);
		if (iTeam == TEAM_INFECTED)
		{
			iInfected++;
		}
		else if (iTeam == TEAM_SURVIVOR)
		{
			if (!IsPlayerAlive(i))
				iDead++;
			else if (GetEntProp(i, Prop_Send, "m_isIncapacitated") != 0)
				iIncapped++;
		}
	}

	int iMissing = g_hInfectedRef.IntValue - iInfected;
	if (iMissing < 0)
		iMissing = 0;

	float fValue = float(iBase)
		+ float(iMissing) * g_hPerMissing.FloatValue
		+ float(iIncapped) * g_hPerIncapped.FloatValue
		+ float(iDead) * g_hPerDead.FloatValue;

	float fMin = g_hMinValue.FloatValue;
	bool bClamped = false;
	if (fValue < fMin)
	{
		fValue = fMin;
		bClamped = true;
	}

	if (bLog)
	{
		LogDbg("模式1：本次基准 %d + 缺 %d×%.1f + 倒地 %d×%.1f + 死亡 %d×%.1f = %.2f%s",
			iBase, iMissing, g_hPerMissing.FloatValue,
			iIncapped, g_hPerIncapped.FloatValue,
			iDead, g_hPerDead.FloatValue,
			fValue, bClamped ? "（已截到下限）" : "");
	}

	return fValue;
}

int CountHumanInfectedPlayers()
{
	int iCount = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == TEAM_INFECTED)
			iCount++;
	}
	return iCount;
}

int GetInfectedPlayerLimit()
{
	if (g_hMaxPlayerZombies != null && IsValidHandle(g_hMaxPlayerZombies))
	{
		int iLimit = g_hMaxPlayerZombies.IntValue;
		if (iLimit > 0)
			return iLimit;
	}
	return 4;
}

/**
 * 模式 2：
 *   P = Σ[clamp(实血 + 当前有效虚血, 0, 100)] / (生还者上限 N × 100)
 *       仅存活且未倒地的生还者计入（真人和 AI 都算）；倒地/死亡/空位计 0。
 *   E = (1 - P) × (N × 1)            血量百分比额外时间，满值 N 秒
 *   D = min(倒地或死亡的生还者数, N) × 0.5   倒地/死亡动态分数，满值 N×0.5 秒
 *   T = 本次随机基准 B + E + D
 *   若真人感染者数 I < z_max_player_zombies(Z)：final = T × I / Z；否则 final = T。
 *   最终低于 l4d2_sirespawn_min 时取下限。
 */
float ComputeHealthDelay(int iBase, bool bLog)
{
	int iLimit = GetSurvivorLimit();
	if (iLimit < 1)
		iLimit = 1;

	float fSum = 0.0;
	int iCounted = 0;
	int iIncapDead = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR)
			continue;

		if (!IsPlayerAlive(i) || GetEntProp(i, Prop_Send, "m_isIncapacitated") != 0)
		{
			// 倒地或死亡：有效血量计 0，但计入倒地/死亡动态分数
			iIncapDead++;
			continue;
		}

		// 实际实血 + Left4DHooks 按 pain_pills_decay_rate 衰减后的当前有效虚血
		float fHp = float(GetClientHealth(i)) + L4D_GetTempHealth(i);
		if (fHp > 100.0)
			fHp = 100.0;
		if (fHp < 0.0)
			fHp = 0.0;

		fSum += fHp;
		iCounted++;
	}

	float fPercent = fSum / (float(iLimit) * 100.0);
	if (fPercent > 1.0)
		fPercent = 1.0;
	if (fPercent < 0.0)
		fPercent = 0.0;

	float fExtraMax = float(iLimit) * 1.0;
	float fExtra = (1.0 - fPercent) * fExtraMax;

	// 倒地/死亡动态分数：每名生还者 +0.5 秒，满值 N×0.5
	float fLossMax = float(iLimit) * 0.5;
	float fLoss = float(iIncapDead) * 0.5;
	if (fLoss > fLossMax)
		fLoss = fLossMax;

	float fRaw = float(iBase) + fExtra + fLoss;

	int iInfectedHuman = CountHumanInfectedPlayers();
	int iInfectedLimit = GetInfectedPlayerLimit();
	float fRatio = 1.0;
	if (iInfectedLimit > 0 && iInfectedHuman < iInfectedLimit)
		fRatio = float(iInfectedHuman) / float(iInfectedLimit);

	float fValue = fRaw * fRatio;
	float fMin = g_hMinValue.FloatValue;
	bool bClamped = fValue < fMin;
	if (bClamped)
		fValue = fMin;

	if (bLog)
	{
		LogDbg("模式2：基准 %d + 血量额外 %.2f（已计血生还者 %d人合计 %.1f / %d×100 = %.1f%%，额外满值 %d×1） + 倒地/死亡动态 %.2f（%d人×0.5，上限 %d×0.5=%.1f） = %.2f；真人感染者 %d/%d → 系数 %.4f → %.2f；下限 %.1f → 最终 %.2f 秒%s",
			iBase, fExtra, iCounted, fSum, iLimit, fPercent * 100.0, iLimit, fLoss, iIncapDead, iLimit, fLossMax, fRaw,
			iInfectedHuman, iInfectedLimit, fRatio, fRaw * fRatio, fMin, fValue,
			bClamped ? "（已截到下限）" : "");
	}

	return fValue;
}

float ComputeDelayForBase(int iBase, bool bLog)
{
	if (g_hMode != null && g_hMode.IntValue == RESPAWN_MODE_HEALTH)
		return ComputeHealthDelay(iBase, bLog);
	return ComputeClassicDelay(iBase, bLog);
}

/** 只读计算：当前场上状态、基准取下限/上限时的最低与最高动态复活时间。 */
void ComputeDelayRange(float &fMin, float &fMax)
{
	int iBaseMin, iBaseMax;
	GetBaseBounds(iBaseMin, iBaseMax);
	fMin = ComputeDelayForBase(iBaseMin, false);
	fMax = ComputeDelayForBase(iBaseMax, false);
}

/** 每次特感复活只抽一次随机基准并固定延迟；双事件路径复用，HUD 不调用这里。 */
float GetOrRollRespawnDelay(int client, const char[] source)
{
	if (g_bRolled[client])
		return g_fRolledDelay[client];

	int iMin, iMax;
	GetBaseBounds(iMin, iMax);
	int iBase = GetRandomInt(iMin, iMax);
	float fDelay = ComputeDelayForBase(iBase, true);

	g_fRolledDelay[client] = fDelay;
	g_bRolled[client] = true;

	LogDbg("%L 本次复活独立抽取基准 GetRandomInt(%d, %d) = %d → 延迟 %.2f 秒（来源 %s）",
		client, iMin, iMax, iBase, fDelay, source);
	return fDelay;
}

/**
 * 生还者人数上限：优先读本服配置的 l4d_survivor_limit（superversus 会创建/同步它），
 * 读不到时退回引擎的 survivor_limit，再退不到就用 4。
 */
int GetSurvivorLimit()
{
	ConVar cv = FindConVar("l4d_survivor_limit");
	if (cv != null && cv.IntValue > 0)
		return cv.IntValue;

	cv = FindConVar("survivor_limit");
	if (cv != null && cv.IntValue > 0)
		return cv.IntValue;

	return 4;
}

public Action L4D_OnEnterGhostStatePre(int client)
{
	if (client < 1 || client > MaxClients)
		return Plugin_Continue;

	if (!g_hEnable.BoolValue || !g_bPending[client])
		return Plugin_Continue;

	// 还没到算出来的时刻：拦住，别让引擎提前进 ghost
	if (GetGameTime() < g_fGhostAt[client])
	{
		LogDbg("拦住 %L 提前进 ghost（还差 %.1f 秒）", client, g_fGhostAt[client] - GetGameTime());
		return Plugin_Handled;
	}

	return Plugin_Continue;
}

public void L4D_OnEnterGhostState(int client)
{
	if (client < 1 || client > MaxClients)
		return;

	LogDbg("%L 进入 ghost 状态，清除待复活标记", client);
	g_bPending[client] = false;
	g_fGhostAt[client] = 0.0;
	g_iRetry[client]   = 0;
	g_fRolledDelay[client] = 0.0;
	g_bRolled[client] = false;
}

public void L4D_OnMaterializeFromGhost(int client)
{
	if (client < 1 || client > MaxClients)
		return;

	g_bPending[client] = false;
	g_fGhostAt[client] = 0.0;
	g_iRetry[client]   = 0;
	g_fRolledDelay[client] = 0.0;
	g_bRolled[client] = false;
}

Action Timer_SafetyTick(Handle timer)
{
	if (!g_hEnable.BoolValue)
		return Plugin_Continue;

	float fNow = GetGameTime();
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!g_bPending[i])
			continue;

		if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_INFECTED)
		{
			ResetClientState(i, "不再是感染者");
			continue;
		}

		// 已经复活/已经进 ghost：没什么可做的
		if (IsPlayerAlive(i) || GetEntProp(i, Prop_Send, "m_isGhost", 1) != 0)
		{
			ResetClientState(i, "已复活或已是 ghost");
			continue;
		}

		if (fNow < g_fGhostAt[i])
			continue;

		// 到点了还没进 ghost：推一把，避免被永久卡在死亡状态
		if (!g_bHasBecomeGhost)
		{
			ResetClientState(i, "到点但缺少 L4D_BecomeGhost");
			continue;
		}

		g_iRetry[i]++;
		if (g_iRetry[i] > SAFETY_MAX_RETRY)
		{
			LogDbg("%L 连续 %d 次推入 ghost 失败，放弃（可能当前不允许刷特感）", i, SAFETY_MAX_RETRY);
			ResetClientState(i, "重试超限");
			continue;
		}

		LogDbg("%L 已到点，第 %d 次推入 ghost", i, g_iRetry[i]);
		L4D_BecomeGhost(i);
	}

	return Plugin_Continue;
}
