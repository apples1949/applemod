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
 * 依赖：DHooks（dhooks.ext）。
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <dhooks>

#define PLUGIN_VERSION "2.0.0"

#define MAX_GOALS 32
#define MAX_PIPES 32

#define CLASS_BILE_GOAL       "info_goal_infected_chase"
#define CLASS_VOMITJAR        "vomitjar_projectile"
#define CLASS_PIPE_PROJECTILE "pipe_bomb_projectile"
#define CLASS_COMMON_INFECTED "infected"

#define ENTPROP_PARENT "m_pParent"
#define ENTPROP_ORIGIN "m_vecOrigin"

ConVar g_cvEnable;
ConVar g_cvBileRadius;
ConVar g_cvPipeRadius;
ConVar g_cvDebug;

Handle g_hHook_OnSound;
Handle g_hHook_GetClosestIT;

int g_iGoals[MAX_GOALS];
int g_iGoalCount;

int g_iPipes[MAX_PIPES];
int g_iPipeCount;

bool g_bHooksOk;

public Plugin myinfo = {
	name        = "[L4D2] Infected Attraction Priority (Bile > PipeBomb > IT)",
	author      = "apples1949",
	description = "重排普通感染者吸引优先级：胆汁地面 > 土制炸弹 > 胆汁状态（IT）",
	version     = PLUGIN_VERSION,
	url         = ""
};

public void OnPluginStart()
{
	g_cvEnable = CreateConVar("sm_attract_priority_enable", "1",
		"0=关闭插件逻辑, 1=启用（胆汁地面 > 土制炸弹 > 胆汁状态）", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvBileRadius = CreateConVar("sm_attract_bile_radius", "1500.0",
		"胆汁地面的“最高优先级”作用半径：胆汁地面与土雷/普通感染者的距离小于此值时生效", FCVAR_NOTIFY, true, 0.0);
	g_cvPipeRadius = CreateConVar("sm_attract_pipe_radius", "750.0",
		"土雷的“高于 IT”作用半径（建议与 z_force_attack_from_sound_range 保持一致）", FCVAR_NOTIFY, true, 0.0);
	g_cvDebug = CreateConVar("sm_attract_debug", "0",
		"1=输出调试日志", FCVAR_NOTIFY, true, 0.0, true, 1.0);

	RegAdminCmd("sm_attract_status", Cmd_Status, ADMFLAG_ROOT, "查看吸引优先级插件状态");

	Handle gameconf = LoadGameConfigFile("l4d_attract_priority");
	if (gameconf == null)
	{
		SetFailState("缺少 gamedata/l4d_attract_priority.txt");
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

	// 中途加载时补登记已存在的土雷（胆汁地面只有 20s 寿命，不补扫，避免把
	// 地图自带的 unparented info_goal_infected_chase 误认成胆汁地面）
	ScanExistingPipes();

	LogMessage("[AttractPriority] v%s loaded: hooks ok (bile=%.0f pipe=%.0f)",
		PLUGIN_VERSION, g_cvBileRadius.FloatValue, g_cvPipeRadius.FloatValue);
}

public void OnMapStart()
{
	g_iGoalCount = 0;
	g_iPipeCount = 0;
	ScanExistingPipes();
}

public void OnMapEnd()
{
	g_iGoalCount = 0;
	g_iPipeCount = 0;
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
	if (FindEntityByClassname(-1, CLASS_VOMITJAR) == -1)
		return;

	AddGoal(entity);

	// 小丑/Jimmy 的吸引点是 DispatchSpawn 之后才 SetParent 的，下一帧再确认
	RequestFrame(Frame_ValidateGoal, EntIndexToEntRef(entity));
}

public void Frame_ValidateGoal(int ref)
{
	int goal = EntRefToEntIndex(ref);
	if (!IsValidEntity(goal))
	{
		RemoveGoal(goal);
		return;
	}

	// 有父级的（小丑/Jimmy）不是胆汁地面，踢出去
	if (GetEntPropEnt(goal, Prop_Data, ENTPROP_PARENT) > 0)
		RemoveGoal(goal);
}

public void OnEntityDestroyed(int entity)
{
	RemoveGoal(entity);
	RemovePipe(entity);
}

void AddGoal(int entity)
{
	if (g_iGoalCount >= MAX_GOALS || GoalIndex(entity) != -1)
		return;

	g_iGoals[g_iGoalCount++] = entity;

	if (g_cvDebug.BoolValue)
		LogMessage("[AttractPriority] bile goal added: %d (total %d)", entity, g_iGoalCount);
}

void RemoveGoal(int entity)
{
	int idx = GoalIndex(entity);
	if (idx == -1)
		return;

	g_iGoals[idx] = g_iGoals[--g_iGoalCount];

	if (g_cvDebug.BoolValue)
		LogMessage("[AttractPriority] bile goal removed: %d (total %d)", entity, g_iGoalCount);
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
}

void RemovePipe(int entity)
{
	int idx = PipeIndex(entity);
	if (idx == -1)
		return;

	g_iPipes[idx] = g_iPipes[--g_iPipeCount];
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
}

//----------------------------------------------------------------------------------------------
// 距离判断
//----------------------------------------------------------------------------------------------
bool IsHigherPriorityAttractorNear(int actor)
{
	float actorPos[3];
	if (!GetEntityOrigin(actor, actorPos))
		return false;

	float bileRadius = g_cvBileRadius.FloatValue;
	float bileRadiusSq = bileRadius * bileRadius;
	for (int i = 0; i < g_iGoalCount; i++)
	{
		int goal = g_iGoals[i];
		if (!IsValidEntity(goal))
			continue;

		float goalPos[3];
		if (!GetEntityOrigin(goal, goalPos))
			continue;

		if (GetVectorDistance(actorPos, goalPos, true) <= bileRadiusSq)
			return true;
	}

	float pipeRadius = g_cvPipeRadius.FloatValue;
	float pipeRadiusSq = pipeRadius * pipeRadius;
	for (int i = 0; i < g_iPipeCount; i++)
	{
		int pipe = g_iPipes[i];
		if (!IsValidEntity(pipe))
			continue;

		float pipePos[3];
		if (!GetEntityOrigin(pipe, pipePos))
			continue;

		if (GetVectorDistance(actorPos, pipePos, true) <= pipeRadiusSq)
			return true;
	}

	return false;
}

bool IsPipeNearActiveBile(int pipe)
{
	float pipePos[3];
	if (!GetEntityOrigin(pipe, pipePos))
		return false;

	float radius = g_cvBileRadius.FloatValue;
	float radiusSq = radius * radius;
	for (int i = 0; i < g_iGoalCount; i++)
	{
		int goal = g_iGoals[i];
		if (!IsValidEntity(goal))
			continue;

		float goalPos[3];
		if (!GetEntityOrigin(goal, goalPos))
			continue;

		if (GetVectorDistance(pipePos, goalPos, true) <= radiusSq)
			return true;
	}

	return false;
}

bool GetEntityOrigin(int entity, float pos[3])
{
	// 胆汁地面是 CPointEntity（不进网络表），土雷是网络实体；两者的
	// m_vecOrigin 都在 CBaseEntity datamap 里，用 Prop_Data 最稳。
	if (!IsValidEntity(entity))
		return false;

	GetEntPropVector(entity, Prop_Data, ENTPROP_ORIGIN, pos);
	return true;
}

//----------------------------------------------------------------------------------------------
// DHooks
//----------------------------------------------------------------------------------------------
// A. 土雷蜂鸣的 AI 通知：胆汁地面在附近时丢弃（只影响 AI 听觉，玩家照常听到蜂鸣）
public MRESReturn Hook_NextBotOnSound_Pre(Handle hParams)
{
	if (!g_bHooksOk || !g_cvEnable.BoolValue)
		return MRES_Ignored;

	int source = DHookGetParam(hParams, 1);
	if (source <= MaxClients || !IsValidEntity(source))
		return MRES_Ignored;

	char classname[32];
	GetEntityClassname(source, classname, sizeof(classname));

	if (g_iGoalCount == 0 || !StrEqual(classname, CLASS_PIPE_PROJECTILE))
		return MRES_Ignored;

	if (!IsPipeNearActiveBile(source))
		return MRES_Ignored;

	if (g_cvDebug.BoolValue)
		LogMessage("[AttractPriority] suppressed pipe bomb AI beep: ent %d", source);

	// 跳过 NextBotManager::OnSound：所有 NextBot 都收不到这次蜂鸣
	return MRES_Supercede;
}

// B. IT 目标选择：胆汁地面（或土雷）在附近时返回 NULL，让胆汁地面/土雷赢
public MRESReturn Hook_GetClosestIT_Pre(Handle hReturn, Handle hParams)
{
	if (!g_bHooksOk || !g_cvEnable.BoolValue)
		return MRES_Ignored;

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

	if (!IsHigherPriorityAttractorNear(actor))
		return MRES_Ignored;

	if (g_cvDebug.BoolValue)
		LogMessage("[AttractPriority] suppressed IT target for infected %d", actor);

	DHookSetReturn(hReturn, INVALID_ENT_REFERENCE);
	return MRES_Supercede;
}

//----------------------------------------------------------------------------------------------
// 调试命令
//----------------------------------------------------------------------------------------------
public Action Cmd_Status(int client, int args)
{
	ReplyToCommand(client, "[AttractPriority] v%s hooks=%s enable=%d bileRadius=%.0f pipeRadius=%.0f goals=%d pipes=%d",
		PLUGIN_VERSION,
		g_bHooksOk ? "ok" : "FAILED",
		g_cvEnable.BoolValue ? 1 : 0,
		g_cvBileRadius.FloatValue,
		g_cvPipeRadius.FloatValue,
		g_iGoalCount,
		g_iPipeCount);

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
