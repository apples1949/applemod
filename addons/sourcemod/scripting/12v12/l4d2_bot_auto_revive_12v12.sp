/* ============================================================================
 * [L4D2] Bot Auto Revive (12v12)
 *
 * 只处理生还者阵营的 AI 人机（team 2 且 IsFakeClient），真人玩家不受影响：
 *   - 人机死亡后延迟 l4d2_bot_revive_delay（默认 60 秒）自动复活，无限次（没有次数上限）。
 *   - 复活后：血量 l4d2_bot_revive_health（默认 50）、直接站着（m_isIncapacitated=0、
 *     不挂边），清空主/副武器槽后发一把消音冲锋枪(weapon_smg_silenced) + 1 个药丸。
 *   - 复活判定那一刻若场上"存活的生还者人机"数量 > l4d2_bot_revive_max_bots（默认 3），
 *     跳过本次复活（人机太多时不开放这个自动复活功能）。
 *
 * 死亡到复活之间被真人玩家接管（需求 5，特殊规则）：
 *   - 计时窗口内，如果这个死掉的人机槽位被真人玩家接管（原槽位变成非 fake / 有新玩家
 *     进了该名额），计时到点仍照常复活一次，让这名玩家能玩；
 *   - 复活这一次之后，只要这名玩家还在服务器里，就不再对这个槽位自动复活；
 *   - 该玩家离开服务器后（槽位重新变成 AI），自动复活恢复。
 *   实现：按槽位记 userid + "这次机会是否已用掉"的 userid；计时器数据也用 userid，
 *   触发时用 GetClientOfUserId 取回并校验（掉线 / 换队 / 换图都安全退出）；
 *   bot_player_replace / player_bot_replace 时把待复活状态按剩余时间迁移到身体所在槽位；
 *   OnClientDisconnect 清掉该玩家用掉的机会标记。
 *
 * 复活细节（需求 7）：
 *   - 用 Left4DHooks 的 L4D_RespawnPlayer(client, false) 复活（reset=false 保留击杀统计）；
 *   - 引擎的出生流程可能晚几帧，复活后再挂一个 0.1 秒的短周期校正计时器
 *     （做法参考 12v12/l4d2_tank_defib_revive.sp 的归队校正：等存活 -> 补血量/状态/武器），
 *     把血量、倒地状态、武器补齐。
 *
 * 清理（需求 6）：换图 / 回合开始 / 插件卸载都会清掉全部计时器与复活校正状态；
 *   换图与卸载连"接管复活机会已用掉"标记一起清，回合开始则保留该标记
 *   （它绑定的是"那名玩家还在不在服务器里"，见需求 5）；
 *   计时器统一带 TIMER_FLAG_NO_MAPCHANGE，另有显式 KillTimer 兜底，不泄漏 Handle。
 *
 * ConVar：
 *   l4d2_bot_revive_enable		1		总开关 0=关闭 1=启用
 *   l4d2_bot_revive_delay		60.0	人机死亡后延迟多少秒自动复活
 *   l4d2_bot_revive_health		50		复活后的血量
 *   l4d2_bot_revive_max_bots		3		复活判定时存活人机数量 > 该值则跳过本次复活
 * ========================================================================== */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION		"1.0.0"

#define TEAM_SURVIVOR		2

// GetPlayerWeaponSlot 的槽位：0=主武器, 1=副武器, 4=药丸/肾上腺素
#define SLOT_PRIMARY		0
#define SLOT_SECONDARY		1
#define SLOT_PILLS			4

#define WEAPON_REVIVE_PRIMARY	"weapon_smg_silenced"
// 需求原文写的是 "weapon_painpills"，但 L4D2 里药丸的实体 classname 是
// "weapon_pain_pills"（见 l4_gear_transfer.sp / fix_pill_pass.sp / WeaponHandling.sp），
// 这里用真实 classname，否则 GivePlayerItem 给不出来。
#define WEAPON_REVIVE_PILLS		"weapon_pain_pills"

// 复活后的短周期校正（参考 l4d2_tank_defib_revive 的 REVIVE_TP_* 做法）
#define FIX_TICK				0.1		// 校正循环间隔(秒)
#define FIX_WAIT_TICKS			30		// 等引擎真正把人刷活的上限(约 3 秒)
#define FIX_ALIVE_TICKS			20		// 复活后校正窗口总长(约 2 秒)
#define FIX_STATUS_TICKS		3		// 复活后重写血量/倒地状态的帧数(引擎可能紧接着再写一遍)
#define FIX_LOADOUT_TICKS		10		// 复活后补武器/药丸的帧数(约 1 秒)

ConVar g_cvEnable;
ConVar g_cvDelay;
ConVar g_cvHealth;
ConVar g_cvMaxBots;

Handle	g_hReviveTimer[MAXPLAYERS + 1];		// 死亡 -> 复活的等待计时器（一次性）
int		g_iReviveUID[MAXPLAYERS + 1];		// 该计时器主人的 userid（人机死亡的 userid，接管后换成玩家的）
float	g_fReviveDeadline[MAXPLAYERS + 1];	// 预计复活时刻（身体迁移时用它算剩余时间）
bool	g_bHumanTakeover[MAXPLAYERS + 1];	// 本次待复活是不是"真人接管"的槽位
int		g_iChanceUsedUID[MAXPLAYERS + 1];	// 已用掉"接管复活一次"机会的玩家 userid（0 = 没用过）

Handle	g_hFixTimer[MAXPLAYERS + 1];		// 复活后的短周期校正计时器
int		g_iFixWait[MAXPLAYERS + 1];			// 还没等到存活状态的帧数
int		g_iFixAlive[MAXPLAYERS + 1];		// 复活后已经确认存活的帧数
bool	g_bSlotsCleared[MAXPLAYERS + 1];	// 本次复活是否已清空武器槽

public Plugin myinfo =
{
	name        = "L4D2 Bot Auto Revive (12v12)",
	author      = "apples1949",
	description = "生还者 AI 人机死亡后延迟自动复活（延迟/血量/人机数阈值可调），复活后未倒地并发放消音冲锋枪+药丸，无限次；死亡到复活之间被真人接管时照常复活一次并记住该玩家.",
	version     = PLUGIN_VERSION,
	url         = "N/A"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 2.");
		return APLRes_SilentFailure;
	}

	return APLRes_Success;
}

public void OnPluginStart()
{
	g_cvEnable = CreateConVar("l4d2_bot_revive_enable",
		"1",
		"总开关. 0=关闭, 1=启用.",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvDelay = CreateConVar("l4d2_bot_revive_delay",
		"60.0",
		"人机死亡后延迟多少秒自动复活.",
		FCVAR_NOTIFY, true, 1.0, true, 600.0);

	g_cvHealth = CreateConVar("l4d2_bot_revive_health",
		"50",
		"自动复活后的血量.",
		FCVAR_NOTIFY, true, 1.0, true, 100.0);

	g_cvMaxBots = CreateConVar("l4d2_bot_revive_max_bots",
		"3",
		"复活判定那一刻若场上\"存活的生还者人机\"数量大于该值, 跳过本次复活.",
		FCVAR_NOTIFY, true, 0.0, true, 64.0);

	HookEvent("player_death", Event_PlayerDeath);
	HookEvent("round_start", Event_RoundStart);

	// 身体控制权转移：待复活状态跟着"身体"走，避免接管后计时器还落在旧槽位
	HookEvent("bot_player_replace", Event_BotPlayerReplace);	// 玩家接管了 bot
	HookEvent("player_bot_replace", Event_PlayerBotReplace);	// bot 接管了玩家
}

public void OnPluginEnd()
{
	// 需求 6：卸载/重载插件前清掉全部计时器与状态，不泄漏 Handle
	ClearAllPending();
}

public void OnMapStart()
{
	// 换图后客户端与身体全部重建：句柄在 OnMapEnd 已清，这里兜底再清一次状态
	for (int i = 0; i <= MaxClients; i++)
	{
		g_hReviveTimer[i] = null;
		g_hFixTimer[i] = null;
	}

	ClearAllPending();
}

public void OnMapEnd()
{
	// 换图：TIMER_FLAG_NO_MAPCHANGE 的计时器会被 SourceMod 销毁，
	// 这里仍主动 KillTimer 并丢掉句柄，避免句柄残留 / 重复清理
	ClearAllPending();
}

public void OnClientDisconnect(int client)
{
	if (client < 1 || client > MaxClients)
	{
		return;
	}

	int uid = GetClientUserId(client);
	if (uid <= 0)
	{
		return;
	}

	// 这个槽位上的待复活计时器 / 校正窗口不能留给下一个占用该槽位的人
	ClearReviveState(client);
	ClearFixState(client);

	// 需求 5：这名玩家离开服务器后，"接管复活机会已用掉"的标记清掉，
	// 槽位重新变成 AI 时自动复活随之恢复。
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_iChanceUsedUID[i] == uid)
		{
			g_iChanceUsedUID[i] = 0;
		}
	}
}

// ============================================================================
// 死亡 -> 排定复活计时
// ============================================================================

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	if (victim <= 0 || victim > MaxClients)
	{
		return;
	}

	// 需求 1：只处理生还者阵营的 AI 人机，真人玩家不受影响
	if (!IsClientInGame(victim) || GetClientTeam(victim) != TEAM_SURVIVOR || !IsFakeClient(victim))
	{
		return;
	}

	if (!g_cvEnable.BoolValue)
	{
		return;
	}

	ScheduleRevive(victim, false);
}

// 给某个槽位排一次自动复活（无限次：每次死亡都重新排，没有次数上限）
void ScheduleRevive(int slot, bool bHumanTakeover)
{
	ClearReviveState(slot);

	// 上一轮复活的校正窗口（人又被击杀时可能还在跑）一并收手，避免继续写这具身体
	ClearFixState(slot);

	int uid = GetClientUserId(slot);
	if (uid <= 0)
	{
		return;
	}

	float delay = g_cvDelay.FloatValue;
	if (delay < 1.0)
	{
		delay = 1.0;
	}

	g_iReviveUID[slot] = uid;
	g_fReviveDeadline[slot] = GetGameTime() + delay;
	g_bHumanTakeover[slot] = bHumanTakeover;

	// 需求 2：延迟可调（默认 60 秒）；换图时由 NO_MAPCHANGE 直接销毁
	g_hReviveTimer[slot] = CreateTimer(delay, Timer_Revive, uid, TIMER_FLAG_NO_MAPCHANGE);
}

// ============================================================================
// 计时到点 -> 校验 -> 复活
// ============================================================================

public Action Timer_Revive(Handle timer, int userid)
{
	int slot = FindSlotByReviveTimer(timer);
	if (slot < 1)
	{
		// 状态已被清理（换图 / 回合开始 / 掉线），计时器无事可做
		return Plugin_Stop;
	}

	// 一次性计时器：先摘下句柄，下面 ClearReviveState 里就不会 KillTimer 自己
	g_hReviveTimer[slot] = null;

	// 槽位记录的 userid 与计时器数据对不上（状态已过期/已被清理）：安全收尾，别错打别人
	if (g_iReviveUID[slot] != userid)
	{
		ClearReviveState(slot);
		return Plugin_Stop;
	}

	// 需求 5：计时器数据是 userid，触发时用 GetClientOfUserId 取回并校验。
	// 原主人（人机）已经不在服务器 / userid 失效时，若这个名额上现在有新的生还者，
	// 视为"有新玩家进了该名额"，按接管规则继续；否则安全收尾。
	int client = GetClientOfUserId(userid);
	if (client <= 0)
	{
		if (!IsClientInGame(slot) || GetClientTeam(slot) != TEAM_SURVIVOR)
		{
			ClearReviveState(slot);
			return Plugin_Stop;
		}

		client = slot;
		g_bHumanTakeover[slot] = !IsFakeClient(client);
	}
	else if (client != slot)
	{
		// 计时器数据与槽位对不上（不应发生）：直接收尾，避免错打别人
		ClearReviveState(slot);
		return Plugin_Stop;
	}

	// 掉线 / 换队 / 不在游戏：安全退出
	if (!IsValidSurvivor(client))
	{
		ClearReviveState(slot);
		return Plugin_Stop;
	}

	bool bHuman = !IsFakeClient(client);
	bool bTakeoverRevive = bHuman || g_bHumanTakeover[slot];

	// 需求 5：这个槽位已经用掉过"接管复活一次"的机会 —— 只要那名玩家还在服务器里，
	// 就不再对这个槽位自动复活（他离开时 OnClientDisconnect 会清掉标记）。
	// 已经活着也走这里：没有可复活的（例如玩家接管后引擎已经把他刷活），记一次"已用掉"。
	if (IsPlayerAlive(client))
	{
		if (bHuman)
		{
			g_iChanceUsedUID[slot] = GetClientUserId(client);
		}

		ClearReviveState(slot);
		return Plugin_Stop;
	}

	if (g_iChanceUsedUID[slot] != 0)
	{
		// 需求 5：这个槽位的"接管复活一次"已经用掉，而那名玩家还在服务器里
		LogMessage("[l4d2_bot_auto_revive] 槽位 %d 的接管复活机会已用掉（该玩家仍在服务器），跳过本次复活", slot);

		ClearReviveState(slot);
		return Plugin_Stop;
	}

	if (!g_cvEnable.BoolValue)
	{
		ClearReviveState(slot);
		return Plugin_Stop;
	}

	// 需求 4：复活判定那一刻，场上存活人机数量 > 阈值就跳过本次复活。
	// 需求 5 的"真人接管"复活不受这条限制（那条规则的目的就是让这名玩家能玩）。
	if (!bTakeoverRevive)
	{
		int aliveBots = CountAliveSurvivorBots();
		if (aliveBots > g_cvMaxBots.IntValue)
		{
			LogMessage("[l4d2_bot_auto_revive] 存活人机 %d 个 > 阈值 %d，跳过 %L 的本次自动复活",
				aliveBots, g_cvMaxBots.IntValue, client);

			ClearReviveState(slot);
			return Plugin_Stop;
		}
	}

	// 需求 7：用 L4D_RespawnPlayer 复活（reset=false 保留击杀等统计）。
	// 引擎出生流程可能晚几帧，血量/倒地状态/武器交给短周期校正计时器补齐。
	L4D_RespawnPlayer(client, false);

	// 需求 5：真人接管这一次机会记成"已用掉"，玩家离开服务器后由 OnClientDisconnect 清掉
	if (bHuman)
	{
		g_iChanceUsedUID[slot] = GetClientUserId(client);
	}

	g_bHumanTakeover[slot] = bHuman;

	LogMessage("[l4d2_bot_auto_revive] 自动复活 %L（%s）", client, bHuman ? "真人接管槽位" : "AI 人机");

	StartFixTimer(slot, GetClientUserId(client));
	return Plugin_Stop;
}

// ============================================================================
// 复活后的短周期校正：等存活 -> 补血量/倒地状态 -> 补武器/药丸
// ============================================================================

void StartFixTimer(int slot, int userid)
{
	ClearFixState(slot);

	g_iFixWait[slot] = 0;
	g_iFixAlive[slot] = 0;
	g_bSlotsCleared[slot] = false;

	g_hFixTimer[slot] = CreateTimer(FIX_TICK, Timer_FixTick, userid, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_FixTick(Handle timer, int userid)
{
	int slot = FindSlotByFixTimer(timer);
	if (slot < 1)
	{
		return Plugin_Stop;
	}

	if (TickFixState(slot, userid))
	{
		return Plugin_Continue;
	}

	// 本轮校正结束（正常完成或放弃）：先摘句柄再清状态，
	// 计时器本身交给 Plugin_Stop 销毁（不要在回调里 KillTimer 自己）
	g_hFixTimer[slot] = null;
	ClearFixState(slot);
	return Plugin_Stop;
}

// 返回 false 表示这一轮校正结束（正常完成或放弃）
bool TickFixState(int slot, int userid)
{
	int client = GetClientOfUserId(userid);

	// 掉线 / 换队 / 不在游戏 / 槽位对不上：安全退出
	if (client <= 0 || client != slot
		|| !IsClientInGame(client) || GetClientTeam(client) != TEAM_SURVIVOR)
	{
		return false;
	}

	// 引擎的出生流程有时晚好几帧（人多、掉帧、正在过场）：等不到存活状态就一直等，
	// 等满上限才放弃，不在一帧上判定失败
	if (!IsPlayerAlive(client))
	{
		// 校正窗口里又死了：不是"没复活成功"，新一轮死亡会重新排复活，这里直接收手
		if (g_iFixAlive[slot] > 0)
		{
			return false;
		}

		if (++g_iFixWait[slot] >= FIX_WAIT_TICKS)
		{
			LogError("[l4d2_bot_auto_revive] 复活 %L 后 %.1f 秒内没有回到存活状态，放弃本次校正",
				client, FIX_TICK * FIX_WAIT_TICKS);
			return false;
		}

		return true;
	}

	g_iFixAlive[slot]++;

	// 血量 / 不倒地 / 不挂边：引擎的出生流程可能紧接着再写一遍，前几帧多写几次
	if (g_iFixAlive[slot] <= FIX_STATUS_TICKS)
	{
		ApplyReviveStatus(client);
	}

	// 武器 / 药丸：先清空武器槽再给，避免人机同时拿两把主武器；
	// 引擎在复活瞬间可能把物品清掉，所以留一小段补发窗口
	if (g_iFixAlive[slot] <= FIX_LOADOUT_TICKS)
	{
		ApplyReviveLoadout(client, slot);
	}

	return g_iFixAlive[slot] < FIX_ALIVE_TICKS;
}

// 复活后的血量与站立状态（需求 3）
void ApplyReviveStatus(int client)
{
	// 直接站着：不倒地、不挂边（复活出来的身体由引擎按新出生处理，不带"被救起"状态）
	SetEntProp(client, Prop_Send, "m_isIncapacitated", 0, 1);
	SetEntProp(client, Prop_Send, "m_isHangingFromLedge", 0, 1);

	// 先清虚血再写实血，保证总血量就是 cvar 值
	L4D_SetTempHealth(client, 0.0);

	int health = g_cvHealth.IntValue;
	if (health < 1)
	{
		health = 1;
	}

	SetEntityHealth(client, health);
}

// 复活后的武器与药丸（需求 3）
void ApplyReviveLoadout(int client, int slot)
{
	// 第一次：先清空主武器 / 副武器槽，避免人机同时拿两把主武器
	if (!g_bSlotsCleared[slot])
	{
		RemoveWeaponSlot(client, SLOT_PRIMARY);
		RemoveWeaponSlot(client, SLOT_SECONDARY);
		g_bSlotsCleared[slot] = true;
	}

	// 主武器槽空着才补；补发窗口内被引擎清掉会再补一次
	if (GetPlayerWeaponSlot(client, SLOT_PRIMARY) == -1)
	{
		GivePlayerItem(client, WEAPON_REVIVE_PRIMARY);
	}

	// 药丸：只在药丸槽空着时给，保证"1 个"
	if (GetPlayerWeaponSlot(client, SLOT_PILLS) == -1)
	{
		GivePlayerItem(client, WEAPON_REVIVE_PILLS);
	}
}

void RemoveWeaponSlot(int client, int slot)
{
	int weapon = GetPlayerWeaponSlot(client, slot);
	if (weapon <= MaxClients || !IsValidEntity(weapon))
	{
		return;
	}

	// 先摘出武器槽再删实体，避免人机手里留下两把武器
	RemovePlayerItem(client, weapon);
	RemoveEntity(weapon);
}

// ============================================================================
// 身体控制权转移（需求 5：接管后状态与计时跟着身体走）
// ============================================================================

public void Event_BotPlayerReplace(Event event, const char[] name, bool dontBroadcast)
{
	// 玩家接管了 bot：待复活状态从 bot 槽位迁移到玩家槽位
	int player = GetClientOfUserId(event.GetInt("player"));
	int bot = GetClientOfUserId(event.GetInt("bot"));

	// 身体已经不在旧槽位：旧的校正窗口就地收手，别继续写已经换主人的身体
	ClearFixState(bot);

	MoveReviveState(bot, player, true);
}

public void Event_PlayerBotReplace(Event event, const char[] name, bool dontBroadcast)
{
	// bot 接管了玩家（掉线 / 挂机 / 换队旁观）：身体回到 bot 槽位，AI 重新接管
	int player = GetClientOfUserId(event.GetInt("player"));
	int bot = GetClientOfUserId(event.GetInt("bot"));

	ClearFixState(player);

	// 身体变成 AI：本次待复活按"人机"继续，计时照旧
	MoveReviveState(player, bot, false);
}

// 把 from 槽位的待复活状态（含"机会已用掉"标记）迁移到 to 槽位，按剩余时间重新排计时
void MoveReviveState(int from, int to, bool bHumanTakeover)
{
	if (from < 1 || from > MaxClients || to < 1 || to > MaxClients || from == to)
	{
		return;
	}

	bool hasPending = (g_hReviveTimer[from] != null);
	int usedUID = g_iChanceUsedUID[from];

	// 旧槽位既没有待复活计时器、也没有"机会已用掉"标记：无事可迁移。
	// 这里必须直接返回，绝不能去碰目标槽位 —— 目标槽位可能挂着自己的待复活计时器
	//（例如某台人机已死亡在等复活，期间另一名玩家挂机让 bot 接管了他的身体）。
	if (!hasPending && usedUID == 0)
	{
		return;
	}

	if (!IsClientInGame(to))
	{
		// 目标槽位不可用：本次待复活作废，避免句柄/状态残留在旧槽位
		g_iChanceUsedUID[from] = 0;
		ClearReviveState(from);
		return;
	}

	// 目标槽位已经挂着自己的待复活计时器：保留它，避免一具身体挂两个计时器；
	// 旧槽位的状态就地作废
	if (g_hReviveTimer[to] != null)
	{
		g_iChanceUsedUID[from] = 0;
		ClearReviveState(from);
		return;
	}

	// "接管复活机会已用掉"的标记跟着身体走
	g_iChanceUsedUID[from] = 0;
	if (usedUID != 0)
	{
		g_iChanceUsedUID[to] = usedUID;
	}

	if (hasPending)
	{
		float remain = g_fReviveDeadline[from] - GetGameTime();
		if (remain < 0.1)
		{
			remain = 0.1;
		}

		// 先摘句柄再 KillTimer
		Handle timer = g_hReviveTimer[from];
		g_hReviveTimer[from] = null;
		KillTimer(timer);

		int uid = GetClientUserId(to);
		if (uid <= 0)
		{
			ClearReviveState(from);
			return;
		}

		g_iReviveUID[to] = uid;
		g_fReviveDeadline[to] = GetGameTime() + remain;
		g_bHumanTakeover[to] = bHumanTakeover;
		g_hReviveTimer[to] = CreateTimer(remain, Timer_Revive, uid, TIMER_FLAG_NO_MAPCHANGE);
	}

	ClearReviveState(from);
}

// ============================================================================
// 回合开始 / 换图 / 卸载：清干净
// ============================================================================

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	// 需求 6：回合开始清干净计时器与复活校正状态，上一回合的死亡复活不带到新回合。
	// "接管复活机会已用掉"的标记不清：它按需求 5 绑定的是"那名玩家还在不在服务器里"，
	// 不跟回合走（玩家离开时由 OnClientDisconnect 清掉），否则玩家还在服务器里就被恢复了自动复活。
	ClearAllTimers();
}

// 只清计时器与复活/校正状态，保留"接管复活机会已用掉"标记（回合开始用）
void ClearAllTimers()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearReviveState(i);
		ClearFixState(i);
	}
}

void ClearAllPending()
{
	ClearAllTimers();

	for (int i = 1; i <= MaxClients; i++)
	{
		g_iChanceUsedUID[i] = 0;
	}
}

// 清掉一个槽位的待复活计时器与状态（不动武器/血量，也不动"机会已用掉"标记）
void ClearReviveState(int slot)
{
	if (slot < 1 || slot > MaxClients)
	{
		return;
	}

	if (g_hReviveTimer[slot] != null)
	{
		Handle timer = g_hReviveTimer[slot];
		g_hReviveTimer[slot] = null;
		KillTimer(timer);
	}

	g_iReviveUID[slot] = 0;
	g_fReviveDeadline[slot] = 0.0;
	g_bHumanTakeover[slot] = false;
}

// 清掉一个槽位的复活后校正计时器与状态
void ClearFixState(int slot)
{
	if (slot < 1 || slot > MaxClients)
	{
		return;
	}

	if (g_hFixTimer[slot] != null)
	{
		Handle timer = g_hFixTimer[slot];
		g_hFixTimer[slot] = null;
		KillTimer(timer);
	}

	g_iFixWait[slot] = 0;
	g_iFixAlive[slot] = 0;
	g_bSlotsCleared[slot] = false;
}

// ============================================================================
// 辅助
// ============================================================================

int FindSlotByReviveTimer(Handle timer)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_hReviveTimer[i] != null && g_hReviveTimer[i] == timer)
		{
			return i;
		}
	}

	return -1;
}

int FindSlotByFixTimer(Handle timer)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_hFixTimer[i] != null && g_hFixTimer[i] == timer)
		{
			return i;
		}
	}

	return -1;
}

// 场上"存活的生还者人机"数量（team 2 且 IsFakeClient 且存活）
int CountAliveSurvivorBots()
{
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR)
		{
			continue;
		}

		if (!IsFakeClient(i) || !IsPlayerAlive(i))
		{
			continue;
		}

		count++;
	}

	return count;
}

bool IsValidSurvivor(int client)
{
	return client > 0
		&& client <= MaxClients
		&& IsClientInGame(client)
		&& GetClientTeam(client) == TEAM_SURVIVOR;
}
