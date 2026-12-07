/**
 * l4d_attract_priority.sp
 *
 * 普通感染者「吸引优先级」重排： 胆汁地面 > 土制炸弹 > 胆汁状态（IT）
 *
 * 引擎原版（源码 + 二进制双重确认）：
 *   1) pipe_bomb* 是「硬优先级」：ChaseVictim::Update 中若当前 victim 的
 *      classname 匹配 "pipe_bomb*"，就跳过 GetClosestCharacterWhoIsIT()
 *      （game/server/terror/zombiebot/infected/infectedattack.cpp:274）。
 *   2) 被胆汁的玩家/普通感染者/女巫（IT）每个 tick 都会经
 *      GetClosestCharacterWhoIsIT() 抢占 victim —— 它在 Update 里是无条件的，
 *      所以原版 IT 永远压过胆汁地面。
 *   3) 胆汁地面是 CVomitJarProjectile::ExplodeVomit() 生成的
 *      info_goal_infected_chase，每 0.5s EmitSound("InfectedChaseGoal.Attract")；
 *      该声音 GameData = Reaction "ChaseFromAnywhere"（全图通知，静音 null.wav）。
 *      它只是在音效层反复把 victim 设成该实体，ChaseVictim::Update 里没有任何
 *      “胆汁地面”分支，所以它只是「最后的兜底」。
 *   4) 土制炸弹蜂鸣 PipeBomb.TimerBeep 的 GameData = Reaction "SeekAndDestroy"
 *      （z_force_attack_from_sound_range，默认 750）。
 *   => 原版：pipebomb > IT > 胆汁地面。
 *
 * 本插件只做两件事，把顺序改成 胆汁地面 > pipebomb > IT：
 *   A. 前钩 NextBotManager::OnSound：当某个「胆汁地面」离这颗土雷足够近时，
 *      丢弃这颗土雷蜂鸣的 AI 通知（玩家照样听得到蜂鸣，雷照常计时/爆炸）。
 *      —— 胆汁地面因此不会再被土雷抢走。
 *   B. 前钩 CDirectorTacticalServices::GetClosestCharacterWhoIsIT：当普通感染者
 *      附近有生效中的胆汁地面（或土雷）时，直接返回 NULL（跳过原函数）。
 *      —— 胆汁地面压过 IT；土雷也压过 IT（原版这一条本来就成立，这里一并兜底）。
 *
 * 关于「胆汁状态下的实体」：女巫 Witch : Infected，被胆汁后同样走
 * Infected::OnHitByVomitJar() 设置 m_itTimer（vomitjar_duration_infected_bot，20s），
 * 所以女巫/普通感染者被胆汁后本来就是 IT 目标；本插件不改变这一点，只是把它们
 * 统一放到最后一档。
 *
 * 平台：本 gamedata 只提供 Linux（server_srv.so）签名，用的是 SourceMod 的
 *       @mangled 符号解析（读 ELF .symtab，与 ASLR 无关）。Windows 需要另做签名。
 *
 * 调试（v2.1.0 新增）：
 *   sm_attract_debug 0/1/2
 *     0 = 关闭
 *     1 = 关键事件（加载、胆汁地面增删、土雷增删、A 钩子每次压制、每 2s 统计）
 *     2 = 额外逐次判定（A 的每次土雷蜂鸣、B 的每次普通感染者查询）
 *   所有调试行同时输出到：服务器控制台（PrintToServer）、SourceMod 日志（LogMessage）、
 *   以及聊天框（PrintToChatAll，受速率限制）。聊天/控制台分别有预算，超限会丢弃并计数。
 *
 * 依赖：DHooks（dhooks.ext）。
 * 设计为「手动加载」：sm plugins load optional/12v12/l4d_attract_priority.smx
 * 支持中途加载：会补登记已存在的土雷与无父级的胆汁地面。
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <dhooks>

#define PLUGIN_VERSION "2.1.0"

#define MAX_GOALS 32
#define MAX_PIPES 32

#define CLASS_BILE_GOAL       "info_goal_infected_chase"
#define CLASS_VOMITJAR        "vomitjar_projectile"
#define CLASS_PIPE_PROJECTILE "pipe_bomb_projectile"
#define CLASS_COMMON_INFECTED "infected"

#define ENTPROP_PARENT "m_pParent"
#define ENTPROP_ORIGIN "m_vecOrigin"

// 调试输出预算（每 2 秒统计周期重置一次，避免刷爆聊天框/控制台）
#define DEBUG_CHAT_BUDGET    20
#define DEBUG_CONSOLE_BUDGET 400
#define DEBUG_STATS_INTERVAL 2.0

ConVar g_cvEnable;
ConVar g_cvBileRadius;
ConVar g_cvPipeRadius;
ConVar g_cvDebug;
ConVar g_cvDebugChat;

Handle g_hHook_OnSound;
Handle g_hHook_GetClosestIT;
Handle g_hStatsTimer;

int g_iGoals[MAX_GOALS];
int g_iGoalCount;

int g_iPipes[MAX_PIPES];
int g_iPipeCount;

bool g_bHooksOk;

bool g_bSkipFirstMapStart;

// 调试预算 / 丢弃计数
int g_iChatBudget = DEBUG_CHAT_BUDGET;
int g_iConsoleBudget = DEBUG_CONSOLE_BUDGET;
int g_iChatDropped;
int g_iConsoleDropped;

// 每统计周期计数（用于 2s 汇总）
int g_iStatAHook;
int g_iStatAPipe;
int g_iStatASuppress;
int g_iStatBHook;
int g_iStatBInfected;
int g_iStatBSuppress;

// 累计计数（用于 sm_attract_status）
int g_iTotalAHook;
int g_iTotalAPipe;
int g_iTotalASuppress;
int g_iTotalBHook;
int g_iTotalBInfected;
int g_iTotalBSuppress;

// 最近一次压制样本（给 2s 汇总显示）
int g_iLastASuppressEnt;
float g_flLastASuppressDist;
int g_iLastBSuppressEnt;
float g_flLastBSuppressGoalDist;
float g_flLastBSuppressPipeDist;

public Plugin myinfo = {
	name        = "[L4D2] Infected Attraction Priority (Bile > PipeBomb > IT)",
	author      = "apples1949",
	description = "重排普通感染者吸引优先级：胆汁地面 > 土制炸弹 > 胆汁状态（IT）；含完整调试输出",
	version     = PLUGIN_VERSION,
	url         = ""
};

//----------------------------------------------------------------------------------------------
// 调试输出
//----------------------------------------------------------------------------------------------
void EmitDebug(const char[] message, bool toChat)
{
	if (g_iConsoleBudget > 0)
	{
		g_iConsoleBudget--;
		PrintToServer("[吸引优先级] %s", message);
		LogMessage("[AttractPriority] %s", message);
	}
	else
	{
		g_iConsoleDropped++;
	}

	if (toChat && g_cvDebugChat != null && g_cvDebugChat.BoolValue)
	{
		if (g_iChatBudget > 0)
		{
			g_iChatBudget--;
			PrintToChatAll("[吸引优先级] %s", message);
		}
		else
		{
			g_iChatDropped++;
		}
	}
}

// level: 1=关键事件，2=逐次判定
void Dbg(int level, const char[] fmt, any ...)
{
	if (g_cvDebug == null || g_cvDebug.IntValue < level)
		return;

	char message[1024];
	VFormat(message, sizeof(message), fmt, 3);
	EmitDebug(message, true);
}

//----------------------------------------------------------------------------------------------
// 生命周期
//----------------------------------------------------------------------------------------------
public void OnPluginStart()
{
	g_cvEnable = CreateConVar("sm_attract_priority_enable", "1",
		"0=关闭插件逻辑, 1=启用（胆汁地面 > 土制炸弹 > 胆汁状态）", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvBileRadius = CreateConVar("sm_attract_bile_radius", "1500.0",
		"胆汁地面的“最高优先级”作用半径：胆汁地面与土雷/普通感染者的距离小于此值时生效", FCVAR_NOTIFY, true, 0.0);
	g_cvPipeRadius = CreateConVar("sm_attract_pipe_radius", "750.0",
		"土雷的“高于 IT”作用半径（建议与 z_force_attack_from_sound_range 保持一致）", FCVAR_NOTIFY, true, 0.0);
	g_cvDebug = CreateConVar("sm_attract_debug", "0",
		"调试等级：0=关闭, 1=关键事件+每2秒统计, 2=额外逐次判定", FCVAR_NOTIFY, true, 0.0, true, 2.0);
	g_cvDebugChat = CreateConVar("sm_attract_debug_chat", "1",
		"调试信息是否同时输出到聊天框（1=是, 0=只输出到服务器控制台/日志）", FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvDebug.AddChangeHook(OnDebugChanged);
	g_cvEnable.AddChangeHook(OnEnableChanged);

	RegAdminCmd("sm_attract_status", Cmd_Status, ADMFLAG_ROOT, "查看吸引优先级插件状态（另见 sm_attract_debug）");

	// 中途手动加载时，SourceMod 会在 OnPluginStart 之后再补一次 OnMapStart；
	// 那一次不能清空刚补登记的胆汁地面/土雷。
	g_bSkipFirstMapStart = (GetGameTime() > 0.0);

	PrintToServer("[吸引优先级] v%s 正在手动加载……", PLUGIN_VERSION);

	Handle gameconf = LoadGameConfigFile("l4d_attract_priority");
	if (gameconf == null)
	{
		SetFailState("缺少 gamedata/l4d_attract_priority.txt（请确认文件已放到 addons/sourcemod/gamedata/）");
		return;
	}

	g_hHook_OnSound = DHookCreateFromConf(gameconf, "NextBotManager::OnSound");
	g_hHook_GetClosestIT = DHookCreateFromConf(gameconf, "CDirectorTacticalServices::GetClosestCharacterWhoIsIT");
	CloseHandle(gameconf);

	if (g_hHook_OnSound == null || g_hHook_GetClosestIT == null)
	{
		SetFailState("gamedata 中的函数入口创建失败（签名不匹配当前 server 二进制？）");
		return;
	}

	if (!DHookEnableDetour(g_hHook_OnSound, false, Hook_NextBotOnSound_Pre))
	{
		SetFailState("NextBotManager::OnSound 前钩挂载失败");
		return;
	}

	if (!DHookEnableDetour(g_hHook_GetClosestIT, false, Hook_GetClosestIT_Pre))
	{
		SetFailState("CDirectorTacticalServices::GetClosestCharacterWhoIsIT 前钩挂载失败");
		return;
	}

	g_bHooksOk = true;

	// 中途加载：补登记已存在的土雷 + 无父级的胆汁地面
	ScanExistingPipes();
	if (g_iGoalCount == 0)
		ScanExistingGoals();

	if (g_hStatsTimer == null)
		g_hStatsTimer = CreateTimer(DEBUG_STATS_INTERVAL, Timer_DebugStats, _, TIMER_REPEAT);

	PrintToServer("[吸引优先级] v%s 加载完成：钩子 A=%s B=%s | 调试=%d（聊天=%s）| 胆汁半径=%.0f 土雷半径=%.0f | 胆汁地面=%d 土雷=%d",
		PLUGIN_VERSION,
		g_bHooksOk ? "ok" : "FAILED",
		g_bHooksOk ? "ok" : "FAILED",
		g_cvDebug.IntValue,
		g_cvDebugChat.BoolValue ? "on" : "off",
		g_cvBileRadius.FloatValue,
		g_cvPipeRadius.FloatValue,
		g_iGoalCount,
		g_iPipeCount);

	Dbg(1, "钩子挂载成功：A=NextBotManager::OnSound, B=CDirectorTacticalServices::GetClosestCharacterWhoIsIT");
	Dbg(1, "当前配置：enable=%d debug=%d chat=%d bile=%.0f pipe=%.0f",
		g_cvEnable.BoolValue ? 1 : 0,
		g_cvDebug.IntValue,
		g_cvDebugChat.BoolValue ? 1 : 0,
		g_cvBileRadius.FloatValue,
		g_cvPipeRadius.FloatValue);

	if (g_cvDebug.IntValue >= 1)
		PrintToChatAll("[吸引优先级] v%s 已加载（手动模式），调试等级 %d；输入 !attract_status 或用控制台 sm_attract_status 查看状态",
			PLUGIN_VERSION, g_cvDebug.IntValue);
}

public void OnPluginEnd()
{
	if (g_hStatsTimer != null)
	{
		KillTimer(g_hStatsTimer);
		g_hStatsTimer = null;
	}

	PrintToServer("[吸引优先级] v%s 已卸载", PLUGIN_VERSION);
}

public void OnMapStart()
{
	bool lateLoadSkip = false;

	if (g_bSkipFirstMapStart)
	{
		g_bSkipFirstMapStart = false;
		lateLoadSkip = true;
	}

	if (!lateLoadSkip)
	{
		g_iGoalCount = 0;
		g_iPipeCount = 0;
		Dbg(1, "地图开始：胆汁地面/土雷列表已清零");
		ScanExistingPipes();
	}
	else
	{
		Dbg(1, "晚加载：跳过首次 OnMapStart 清零，保留已补登记的胆汁地面=%d、土雷=%d", g_iGoalCount, g_iPipeCount);
		// 土雷是移动实体，重新扫一遍保证列表最新（AddPipe 会去重）
		ScanExistingPipes();
	}

	ResetIntervalStats();
	ResetDebugBudgets();
}

public void OnMapEnd()
{
	Dbg(1, "地图结束：清空胆汁地面/土雷列表（清理前 goals=%d pipes=%d）", g_iGoalCount, g_iPipeCount);
	g_iGoalCount = 0;
	g_iPipeCount = 0;
}

public void OnDebugChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	int level = convar.IntValue;

	char message[160];
	Format(message, sizeof(message), "调试等级切换：%s -> %s（0=关 1=关键事件+统计 2=逐次判定）", oldValue, newValue);
	PrintToServer("[吸引优先级] %s", message);
	LogMessage("[AttractPriority] %s", message);

	if (level > 0 && g_cvDebugChat.BoolValue)
		PrintToChatAll("[吸引优先级] %s", message);
}

public void OnEnableChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	char message[128];
	Format(message, sizeof(message), "插件逻辑开关：%s -> %s", oldValue, newValue);
	PrintToServer("[吸引优先级] %s", message);
	LogMessage("[AttractPriority] %s", message);
}

//----------------------------------------------------------------------------------------------
// 实体登记
//----------------------------------------------------------------------------------------------
public void OnEntityCreated(int entity, const char[] classname)
{
	if (StrEqual(classname, CLASS_PIPE_PROJECTILE))
	{
		AddPipe(entity);
		return;
	}

	if (!StrEqual(classname, CLASS_BILE_GOAL))
		return;

	// 只有「胆汁瓶炸出来的」吸引点才参与优先级：
	// 胆汁瓶是在 ExplodeVomit() 里先 CreateEntityByName(goal) 再 UTIL_Remove(jar)，
	// 所以 goal 创建瞬间场上一定还有 vomitjar_projectile。
	int jar = FindEntityByClassname(-1, CLASS_VOMITJAR);
	if (jar == -1)
	{
		Dbg(2, "吸引点 ent=%d 忽略：创建时场上没有呕吐罐（小丑/Jimmy 或地图实体）", entity);
		return;
	}

	Dbg(2, "候选胆汁地面 ent=%d（呕吐罐 ent=%d 在场）", entity, jar);
	AddGoal(entity, "vomitjar");

	// 小丑/Jimmy 的吸引点是 DispatchSpawn 之后才 SetParent 的，下一帧再确认
	RequestFrame(Frame_ValidateGoal, EntIndexToEntRef(entity));
}

public void Frame_ValidateGoal(int ref)
{
	int goal = EntRefToEntIndex(ref);
	if (!IsValidEntity(goal))
	{
		RemoveGoal(goal, "创建后失效");
		return;
	}

	int parent = GetEntPropEnt(goal, Prop_Data, ENTPROP_PARENT);
	if (parent > 0)
	{
		RemoveGoal(goal, "有父级（小丑/Jimmy）");
		return;
	}

	Dbg(1, "胆汁地面确认 ent=%d（无父级，位置已记录）", goal);
}

public void OnEntityDestroyed(int entity)
{
	RemoveGoal(entity, "实体销毁");
	RemovePipe(entity);
}

void AddGoal(int entity, const char[] reason)
{
	if (g_iGoalCount >= MAX_GOALS)
	{
		Dbg(1, "胆汁地面列表已满（%d），忽略 ent=%d", MAX_GOALS, entity);
		return;
	}

	if (GoalIndex(entity) != -1)
	{
		Dbg(2, "胆汁地面 ent=%d 已在列表，忽略重复登记", entity);
		return;
	}

	g_iGoals[g_iGoalCount++] = entity;
	Dbg(1, "胆汁地面 + ent=%d（来源：%s，当前 %d 个）", entity, reason, g_iGoalCount);
}

void RemoveGoal(int entity, const char[] reason)
{
	int idx = GoalIndex(entity);
	if (idx == -1)
		return;

	g_iGoals[idx] = g_iGoals[--g_iGoalCount];
	Dbg(1, "胆汁地面 - ent=%d（%s，剩余 %d 个）", entity, reason, g_iGoalCount);
}

int GoalIndex(int entity)
{
	for (int i = 0; i < g_iGoalCount; i++)
	{
		if (g_iGoals[i] == entity)
			return i;
	}
	return -1;
}

void AddPipe(int entity)
{
	if (g_iPipeCount >= MAX_PIPES || PipeIndex(entity) != -1)
		return;

	g_iPipes[g_iPipeCount++] = entity;
	Dbg(2, "土雷 + ent=%d（当前 %d 个）", entity, g_iPipeCount);
}

void RemovePipe(int entity)
{
	int idx = PipeIndex(entity);
	if (idx == -1)
		return;

	g_iPipes[idx] = g_iPipes[--g_iPipeCount];
	Dbg(2, "土雷 - ent=%d（当前 %d 个）", entity, g_iPipeCount);
}

int PipeIndex(int entity)
{
	for (int i = 0; i < g_iPipeCount; i++)
	{
		if (g_iPipes[i] == entity)
			return i;
	}
	return -1;
}

void ScanExistingPipes()
{
	g_iPipeCount = 0;
	int entity = -1;
	while ((entity = FindEntityByClassname(entity, CLASS_PIPE_PROJECTILE)) != -1)
		AddPipe(entity);

	Dbg(1, "补登记已存在土雷：%d 个", g_iPipeCount);
}

void ScanExistingGoals()
{
	int entity = -1;
	int adopted = 0;
	while ((entity = FindEntityByClassname(entity, CLASS_BILE_GOAL)) != -1)
	{
		if (GetEntPropEnt(entity, Prop_Data, ENTPROP_PARENT) > 0)
			continue;

		if (GoalIndex(entity) != -1)
			continue;

		AddGoal(entity, "晚加载补登记");
		adopted++;
	}

	if (adopted > 0)
	{
		Dbg(1, "晚加载：接管已存在的无父级胆汁地面 %d 个（若地图自带 attract 点请留意）", adopted);
	}
}

//----------------------------------------------------------------------------------------------
// 距离查询
//----------------------------------------------------------------------------------------------
bool GetEntityOrigin(int entity, float pos[3])
{
	// 胆汁地面是 CPointEntity（不进网络表），土雷是网络实体；两者的
	// m_vecOrigin 都在 CBaseEntity datamap 里，用 Prop_Data 最稳。
	if (!IsValidEntity(entity))
		return false;

	GetEntPropVector(entity, Prop_Data, ENTPROP_ORIGIN, pos);
	return true;
}

// 返回最近的生效胆汁地面实体，dist 为距离；没有则返回 -1、dist=0
int FindNearestGoal(const float pos[3], float &dist)
{
	int best = -1;
	float bestDist = 0.0;

	for (int i = 0; i < g_iGoalCount; i++)
	{
		int goal = g_iGoals[i];
		if (!IsValidEntity(goal))
			continue;

		float goalPos[3];
		if (!GetEntityOrigin(goal, goalPos))
			continue;

		float d = GetVectorDistance(pos, goalPos);
		if (best == -1 || d < bestDist)
		{
			best = goal;
			bestDist = d;
		}
	}

	dist = bestDist;
	return best;
}

// 返回最近的土雷实体，dist 为距离；没有则返回 -1、dist=0
int FindNearestPipe(const float pos[3], float &dist)
{
	int best = -1;
	float bestDist = 0.0;

	for (int i = 0; i < g_iPipeCount; i++)
	{
		int pipe = g_iPipes[i];
		if (!IsValidEntity(pipe))
			continue;

		float pipePos[3];
		if (!GetEntityOrigin(pipe, pipePos))
			continue;

		float d = GetVectorDistance(pos, pipePos);
		if (best == -1 || d < bestDist)
		{
			best = pipe;
			bestDist = d;
		}
	}

	dist = bestDist;
	return best;
}

//----------------------------------------------------------------------------------------------
// DHooks
//----------------------------------------------------------------------------------------------
// A. 土雷蜂鸣的 AI 通知：胆汁地面在附近时丢弃（只影响 AI 听觉，玩家照常听到蜂鸣）
public MRESReturn Hook_NextBotOnSound_Pre(Handle hParams)
{
	if (!g_bHooksOk || !g_cvEnable.BoolValue)
		return MRES_Ignored;

	g_iStatAHook++;
	g_iTotalAHook++;

	int source = DHookGetParam(hParams, 1);
	if (source <= MaxClients || !IsValidEntity(source))
		return MRES_Ignored;

	char classname[32];
	GetEntityClassname(source, classname, sizeof(classname));
	if (!StrEqual(classname, CLASS_PIPE_PROJECTILE))
		return MRES_Ignored;

	g_iStatAPipe++;
	g_iTotalAPipe++;

	float pipePos[3];
	if (!GetEntityOrigin(source, pipePos))
	{
		Dbg(2, "A：土雷 ent=%d 无法读取坐标 -> 保留", source);
		return MRES_Ignored;
	}

	if (g_iGoalCount == 0)
	{
		Dbg(2, "A：土雷 ent=%d 蜂鸣；当前没有生效胆汁地面 -> 保留", source);
		return MRES_Ignored;
	}

	float dist;
	int goal = FindNearestGoal(pipePos, dist);
	if (goal == -1)
	{
		Dbg(2, "A：土雷 ent=%d 蜂鸣；胆汁地面列表非空但无有效坐标 -> 保留", source);
		return MRES_Ignored;
	}

	float radius = g_cvBileRadius.FloatValue;
	if (dist <= radius)
	{
		g_iStatASuppress++;
		g_iTotalASuppress++;
		g_iLastASuppressEnt = source;
		g_flLastASuppressDist = dist;

		Dbg(1, "A：压制土雷蜂鸣 ent=%d（最近胆汁地面 ent=%d，距离 %.0f <= 半径 %.0f）",
			source, goal, dist, radius);
		return MRES_Supercede;
	}

	Dbg(2, "A：土雷 ent=%d 距胆汁地面 ent=%d %.0f > 半径 %.0f -> 保留蜂鸣",
		source, goal, dist, radius);
	return MRES_Ignored;
}

// B. IT 目标选择：胆汁地面（或土雷）在附近时返回 NULL，让胆汁地面/土雷赢
public MRESReturn Hook_GetClosestIT_Pre(Handle hReturn, Handle hParams)
{
	if (!g_bHooksOk || !g_cvEnable.BoolValue)
		return MRES_Ignored;

	g_iStatBHook++;
	g_iTotalBHook++;

	if (g_iGoalCount == 0 && g_iPipeCount == 0)
		return MRES_Ignored;

	int actor = DHookGetParam(hParams, 1);
	if (actor <= MaxClients || !IsValidEntity(actor))
		return MRES_Ignored;

	char classname[32];
	GetEntityClassname(actor, classname, sizeof(classname));

	// 只改普通感染者；女巫/特感/玩家传进来的调用保持原样
	if (!StrEqual(classname, CLASS_COMMON_INFECTED))
		return MRES_Ignored;

	g_iStatBInfected++;
	g_iTotalBInfected++;

	float actorPos[3];
	if (!GetEntityOrigin(actor, actorPos))
	{
		Dbg(2, "B：普通感染者 ent=%d 无法读取坐标 -> 保留", actor);
		return MRES_Ignored;
	}

	float goalDist;
	int goal = FindNearestGoal(actorPos, goalDist);
	float pipeDist;
	int pipe = FindNearestPipe(actorPos, pipeDist);

	bool goalNear = (goal != -1) && (goalDist <= g_cvBileRadius.FloatValue);
	bool pipeNear = (pipe != -1) && (pipeDist <= g_cvPipeRadius.FloatValue);

	if (!goalNear && !pipeNear)
	{
		Dbg(2, "B：普通感染者 ent=%d 无高优先级吸引（最近胆汁 %.0f/%.0f，最近土雷 %.0f/%.0f）-> 保留 IT",
			actor,
			goalDist, g_cvBileRadius.FloatValue,
			pipeDist, g_cvPipeRadius.FloatValue);
		return MRES_Ignored;
	}

	g_iStatBSuppress++;
	g_iTotalBSuppress++;
	g_iLastBSuppressEnt = actor;
	g_flLastBSuppressGoalDist = goalDist;
	g_flLastBSuppressPipeDist = pipeDist;

	Dbg(2, "B：压制 IT 选择，普通感染者 ent=%d（胆汁地面 %.0f/半径 %.0f，土雷 %.0f/半径 %.0f）-> 返回 NULL",
		actor,
		goalDist, g_cvBileRadius.FloatValue,
		pipeDist, g_cvPipeRadius.FloatValue);

	DHookSetReturn(hReturn, INVALID_ENT_REFERENCE);
	return MRES_Supercede;
}

//----------------------------------------------------------------------------------------------
// 2 秒统计
//----------------------------------------------------------------------------------------------
public Action Timer_DebugStats(Handle timer)
{
	if (g_cvDebug != null && g_cvDebug.IntValue >= 1)
	{
		bool toChat = (g_cvDebug.IntValue >= 2) || (g_iStatASuppress + g_iStatBSuppress > 0);
		char message[512];

		Format(message, sizeof(message),
			"2s统计 A | 调用 %d 土雷蜂鸣 %d 压制 %d | 最近A ent=%d 距离 %.0f",
			g_iStatAHook, g_iStatAPipe, g_iStatASuppress,
			g_iLastASuppressEnt, g_flLastASuppressDist);
		EmitDebug(message, toChat);

		Format(message, sizeof(message),
			"2s统计 B | 调用 %d 普通感染者 %d 压制 %d | 最近B ent=%d 胆汁 %.0f 土雷 %.0f",
			g_iStatBHook, g_iStatBInfected, g_iStatBSuppress,
			g_iLastBSuppressEnt, g_flLastBSuppressGoalDist, g_flLastBSuppressPipeDist);
		EmitDebug(message, toChat);

		Format(message, sizeof(message),
			"2s统计 状态 | 胆汁地面 %d 土雷 %d | 丢弃 聊天 %d 控制台 %d",
			g_iGoalCount, g_iPipeCount, g_iChatDropped, g_iConsoleDropped);
		EmitDebug(message, toChat);
	}

	ResetIntervalStats();
	ResetDebugBudgets();
	return Plugin_Continue;
}

void ResetIntervalStats()
{
	g_iStatAHook = 0;
	g_iStatAPipe = 0;
	g_iStatASuppress = 0;
	g_iStatBHook = 0;
	g_iStatBInfected = 0;
	g_iStatBSuppress = 0;

	g_iLastASuppressEnt = 0;
	g_flLastASuppressDist = 0.0;
	g_iLastBSuppressEnt = 0;
	g_flLastBSuppressGoalDist = 0.0;
	g_flLastBSuppressPipeDist = 0.0;
}

void ResetDebugBudgets()
{
	g_iChatBudget = DEBUG_CHAT_BUDGET;
	g_iConsoleBudget = DEBUG_CONSOLE_BUDGET;
	g_iChatDropped = 0;
	g_iConsoleDropped = 0;
}

//----------------------------------------------------------------------------------------------
// 调试命令
//----------------------------------------------------------------------------------------------
public Action Cmd_Status(int client, int args)
{
	ReplyToCommand(client, "[吸引优先级] v%s 钩子A=%s 钩子B=%s enable=%d debug=%d(聊天=%s)",
		PLUGIN_VERSION,
		g_bHooksOk ? "ok" : "FAILED",
		g_bHooksOk ? "ok" : "FAILED",
		g_cvEnable.BoolValue ? 1 : 0,
		g_cvDebug.IntValue,
		g_cvDebugChat.BoolValue ? "on" : "off");

	ReplyToCommand(client, "  半径：胆汁 %.0f，土雷 %.0f | 当前：胆汁地面 %d，土雷 %d",
		g_cvBileRadius.FloatValue,
		g_cvPipeRadius.FloatValue,
		g_iGoalCount,
		g_iPipeCount);

	ReplyToCommand(client, "  累计：A 调用 %d / 土雷蜂鸣 %d / 压制 %d；B 调用 %d / 普通感染者 %d / 压制 %d",
		g_iTotalAHook,
		g_iTotalAPipe,
		g_iTotalASuppress,
		g_iTotalBHook,
		g_iTotalBInfected,
		g_iTotalBSuppress);

	for (int i = 0; i < g_iGoalCount; i++)
	{
		int goal = g_iGoals[i];
		float pos[3];
		if (IsValidEntity(goal) && GetEntityOrigin(goal, pos))
			ReplyToCommand(client, "  goal[%d] ent=%d pos=(%.1f %.1f %.1f)", i, goal, pos[0], pos[1], pos[2]);
	}

	for (int i = 0; i < g_iPipeCount; i++)
	{
		int pipe = g_iPipes[i];
		float pos[3];
		if (IsValidEntity(pipe) && GetEntityOrigin(pipe, pos))
			ReplyToCommand(client, "  pipe[%d] ent=%d pos=(%.1f %.1f %.1f)", i, pipe, pos[0], pos[1], pos[2]);
	}

	return Plugin_Handled;
}
