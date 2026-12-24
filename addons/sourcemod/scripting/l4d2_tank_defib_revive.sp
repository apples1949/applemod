/* ============================================================================
 * [L4D2] Tank Defib Revive
 *
 * 坦克死亡后：
 *   - 若有生还者死亡：给离死亡生还者最近的存活生还者一个除颤器。
 *   - 若没有生还者死亡：在坦克死亡处生成一个除颤器。
 *
 * 接管除颤器复活效果（所有除颤器）：
 *   - 复活的生还者初始血量由 cvar 控制，默认 20（虚血模式）。
 *   - 复活后为黑白状态；实际倒地次数默认钳制为 max-1（l4d2_tank_defib_bw_safe=1），
 *     致命伤先倒地，而不是"第三次"直接死亡。
 *   - 之后按间隔给血，默认每 3 秒 5 点，共 8 次；期间虚血不自然流失。
 *   - 回满后去掉黑白；中途打包/倒地默认停止后续回血。
 *   - 可在指定回血次数后把倒地次数改为目标值。
 *   - 复活后起身(到完全站立)期间豁免 Spitter 酸液伤害；
 *     若起身中被特殊感染者直接控住(扑倒/骑乘/拖拽/冲撞)，立即取消豁免。
 *
 * 1.8.4（修复：直接复活后仍可能留在安全屋/出生点）：
 *   - 根因：1.8.3 把"找不到稳定队友或安全落点"处理成不传送、交给引擎的
 *     L4D_RespawnPlayer 落点，而引擎的 RoundRespawn 会把人放在安全屋/出生点。
 *   - 现在只要场上还有其他存活生还者就一定归队：优先站立的稳定队友，其次
 *     倒地/挂边/被控的存活队友（不再要求必须"稳定"）；环形落点与地面检测
 *     全部失败时，退回锚点队友脚下的真实位置（队友正站着的位置本身有效），
 *     再由 L4D_WarpToValidPositionIfStuck 推开重叠，绝不留给引擎放到安全屋。
 *
 * 1.8.3（复核并加固直接复活归队）：
 *   - 归队落点必须真实找到稳定队友并通过地面检测；没有可用队友/安全落点时不把
 *     复活者硬传到坦克死亡点或未校验的队友原点，由引擎处理原地复活。
 *   - 锚点排除挂边、被 Charger 扛/压的队友；优先站立的稳定队友，其次其他稳定队友。
 *   - 传送后按反跑图/SuperVersus 同款方式调用 L4D_WarpToValidPositionIfStuck 兜底。
 *
 * 1.8.2（修复：黑白期间被特感控住 / 伤害到倒地线时直接死亡）：
 *   - 黑白只做视觉：l4d2_tank_defib_bw_safe=1（默认）时实际倒地次数钳制为
 *     survivor_max_incapacitated_count-1，致命伤先倒地，而不是"第三次"直接死亡；
 *   - 电击器复活的黑白期间被特感控住：取消黑白（视觉），并把倒地次数拉回安全值；
 *   - 回满去黑白时同步清零倒地次数（此前只清视觉，实际仍是第三次 ->
 *     黑白没了、下一次倒地却直接死亡）。
 *
 * 1.7/1.8（多人模式；多人判定 = survivor_limit >= l4d2_tank_defib_multi_min_survivors，默认 5）：
 *   - 坦克死亡时只要有生还者"已阵亡"：不再给存活生还者/地面发除颤器，
 *     而是直接把一名阵亡生还者救回来（1.8：多人阵亡时随机挑一位）——
 *     传送到队伍(生还者扎堆处)身边，
 *     未倒地，血量 = l4d2_tank_defib_multi_health(默认 50)，主武器槽为空时补
 *     l4d2_tank_defib_multi_weapon(默认 weapon_smg 冲锋枪)。
 *   - 无论其他生还者是死是活都按同样规则处理；场上没有阵亡者时保持上面的原逻辑。
 *
 * 1.8.1（修复：直接复活后"有时没被传送到队伍身边"）：
 *   - 归队传送从"复活后 0.15 秒传送一次"改为"按帧校正"：复活后一段时间内持续把玩家
 *     对齐到队伍旁，直到确认玩家确实站在队伍附近。原来的单次传送会被引擎自己的出生落点
 *     覆盖（出生流程晚于那一次传送），表现就是有时人还留在出生点、没归队。
 *   - 归队点从"离坦克死亡点最近的一名生还者"改为"队伍扎堆处"（身边生还者最多的那位），
 *     并在落点上做地面/站立空间检测，避免传送到墙里、半空或孤身一人的队友旁边。
 *   - 只校正"引擎把人落在别处"：复活后玩家自己跑开/被拖走不会被反复拽回；校正窗口(约 2 秒)
 *     结束时若人仍被落在远处、且一路没自己走动过，最后再补一次传送。
 * ========================================================================== */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>

#define PLUGIN_VERSION		"1.8.4"

#define TEAM_SURVIVOR		2
#define TEAM_INFECTED		3
#define ZC_TANK				8
#define ZC_SPITTER			4

#define MODEL_DEFIB			"models/w_models/weapons/w_eq_defibrillator.mdl"
#define CLASS_DEFIB_SPAWN	"weapon_defibrillator_spawn"

#define GLOW_COLOR_BLUE		16711680	// 0 0 255
#define GLOW_RANGE			800

// Spitter 酸液伤害：CInsectSwarm::GetDamageType() = 263168 (DMG_RADIATION|DMG_ENERGYBEAM)
#define DMG_TYPE_SPIT		(DMG_RADIATION | DMG_ENERGYBEAM)
#define CLASS_SPIT_GOO		"insect_swarm"
#define CLASS_SPIT_PROJ		"spitter_projectile"

// 起身豁免：电击瞬间与游戏写入起身状态之间可能差几帧，先保证这段宽限不被判结束
#define SPIT_IMMUNE_GRACE		0.3
// 起身豁免：迟迟观察不到起身状态时，最多再等这么久就按兜底收手
#define SPIT_IMMUNE_WAIT_MAX	1.5

// 1.8.1 直接复活后的归队传送修正
// 引擎会自己给复活出来的生还者落一次出生点，且出生流程可能晚几帧；
// 只传送一次时，那次落点一旦晚于传送就会覆盖它 —— 所以改成按帧持续校正。
#define REVIVE_TP_TICK			0.1		// 校正循环的间隔(秒)
#define REVIVE_TP_WAIT_TICKS	30		// 等待引擎把人真正复活的上限(约 3 秒)
#define REVIVE_TP_FIX_TICKS		20		// 复活后继续校正归队的上限(约 2 秒)
#define REVIVE_TP_STATUS_TICKS	2		// 复活后写血量/倒地状态/武器的帧数(引擎可能紧接着再写一遍)
#define REVIVE_TP_HOLD_TICKS	5		// 复活后前几帧强制对齐，覆盖引擎自己的出生落点
#define REVIVE_TP_NEAR_DIST		150.0	// 离归队点这么近就算已归队
#define REVIVE_TP_MAX_FIXES		5		// 复活后"被引擎挪走 -> 补传"的次数上限
#define REVIVE_TP_TELEPORT_SPEED	900.0	// 速度超过这个值(u/s)只可能是被外部传送：跑动/狂奔/拖拽/击退都远低于它
#define REVIVE_TP_WALK_STEP		10.0	// 单帧位移超过这个值算"这一帧在动"
#define REVIVE_TP_WALK_TICKS	2		// 连续这么多帧都在动才算"玩家自己在走"，避免落地/互推/击退误判
#define REVIVE_GROUP_RADIUS		400.0	// 判定生还者"扎堆"的水平半径
#define REVIVE_GROUP_HEIGHT		200.0	// 判定生还者"扎堆"的垂直容差

ConVar g_cvEnable;
ConVar g_cvGiveMode;
ConVar g_cvTakeover;
ConVar g_cvInitialHealth;
ConVar g_cvInitialHealthType;
ConVar g_cvInitialReviveCount;
ConVar g_cvBwSafe;
ConVar g_cvHealAmount;
ConVar g_cvHealInterval;
ConVar g_cvContinueOnInterrupt;
ConVar g_cvTempDecay;
ConVar g_cvHealCount;
ConVar g_cvReviveCountTick;
ConVar g_cvReviveCountSet;
ConVar g_cvSpitImmune;
ConVar g_cvSpitImmuneMax;

// 1.7：多人模式下坦克死亡改为"直接复活一名阵亡生还者并归队"，不再发放除颤器
ConVar g_cvMultiRevive;			// 总开关
ConVar g_cvMultiMinSurvivors;	// survivor_limit 达到该值即视为多人模式
ConVar g_cvMultiHealth;			// 复活后血量
ConVar g_cvMultiWeapon;			// 复活后补的主武器
ConVar g_cvMultiTeleport;		// 是否传送到队伍

ConVar g_hSurvivorLimit;		// survivor_limit（判断多人模式）

ConVar g_hGameMaxIncap;
ConVar g_hPillsDecayRate;

// l4d2_tank_defib_initial_revive_count 的默认值是否仍"自动跟随" survivor_max_incapacitated_count。
// 原因：OnPluginStart 里那次快照可能早于配置脚本设好 survivor_max_incapacitated_count（此时读到 0），
// 默认值被固化成 0 -> StartHealing 里 "initialReviveCount >= maxIncap" 永不成立 -> 复活后没有黑白。
// 该标记为 true 时，StartHealing 按"当前"最大倒地次数补正；管理员手动改过该 cvar 则置 false，
// 尊重 "0 = 复活后未倒地状态" 这个合法取值。
bool g_bReviveCountDefaultAuto;

// 每个客户端的回血状态
bool g_bHealing[MAXPLAYERS + 1];
int g_iHealTick[MAXPLAYERS + 1];
int g_iHealTotal[MAXPLAYERS + 1];
float g_fHealInterval[MAXPLAYERS + 1];
int g_iHealAmount[MAXPLAYERS + 1];
bool g_bHealTypeTemp[MAXPLAYERS + 1];
int g_iReviveCountTick[MAXPLAYERS + 1];
int g_iReviveCountSet[MAXPLAYERS + 1];
bool g_bReviveCountApplied[MAXPLAYERS + 1];
Handle g_hHealTimer[MAXPLAYERS + 1];
int g_iHealingCount;

// 生还者死亡位置（坦克死亡时用于计算最近生还者）
float g_vDeathPos[MAXPLAYERS + 1][3];
bool g_bHasDeathPos[MAXPLAYERS + 1];

// 换克时旧坦克死亡不应触发除颤器掉落
bool g_bSwappedTank[MAXPLAYERS + 1];

// 本插件复活后给黑白生还者加的蓝色轮廓
bool g_bBWOutline[MAXPLAYERS + 1];

// 1.8.1：直接复活后的归队传送校正（坦克死亡点 -> 复活后算一次归队点 -> 按帧校正）
float g_vReviveDest[MAXPLAYERS + 1][3];		// 归队点（找到有效队友落点后才有效）
float g_vReviveTankPos[MAXPLAYERS + 1][3];	// 坦克死亡点（扎堆评分并列时的参照）
float g_vReviveLastPos[MAXPLAYERS + 1][3];	// 上一帧坐标（用来区分"玩家自己走开"和"被引擎挪走"）
float g_fReviveLastTick[MAXPLAYERS + 1];	// 上一帧的时刻（用速度而不是位移判断外部传送，抗掉帧）
Handle g_hReviveTimer[MAXPLAYERS + 1];		// 归队校正循环
int g_iReviveWaitTick[MAXPLAYERS + 1];		// 还没复活时的等待帧数
int g_iReviveAliveTick[MAXPLAYERS + 1];		// 复活后的帧数
int g_iReviveWalkTicks[MAXPLAYERS + 1];		// 连续"自己在动"的帧数
int g_iReviveFixCount[MAXPLAYERS + 1];		// 复活后额外补传的次数
bool g_bReviveDestValid[MAXPLAYERS + 1];	// 是否已找到通过校验的队友归队点
bool g_bReviveAnnounced[MAXPLAYERS + 1];	// 是否已经播报过复活
bool g_bRevivePlayerWalked[MAXPLAYERS + 1];	// 复活后玩家自己持续走动过（就不再强行拉回队伍）
bool g_bReviveFixLocked[MAXPLAYERS + 1];	// 补传次数用尽，只观察不再传送

// 起身期间 Spitter 酸液豁免（除颤器复活 -> 完全站立）
bool g_bSpitImmune[MAXPLAYERS + 1];			// 豁免生效中（伤害钩子只看这个）
float g_fSpitImmuneStart[MAXPLAYERS + 1];	// 豁免开始时间
bool g_bSpitGetupSeen[MAXPLAYERS + 1];		// 是否已观察到游戏的“正在被电起”起身状态
bool g_bDefibAnimActive[MAXPLAYERS + 1];	// 收到 DEFIB_START 但还没收到 DEFIB_END
int g_iSpitImmuneCount;

bool g_bLateLoad;

public Plugin myinfo =
{
	name		= "[L4D2] Tank Defib Revive",
	author		= "apples1949",
	description = "Tank death drops/gives a defibrillator and takes over defib revive with custom health & revive count handling.",
	version		= PLUGIN_VERSION,
	url			= ""
}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "This plugin only runs in \"Left 4 Dead 2\" game.");
		return APLRes_SilentFailure;
	}
	MarkNativeAsOptional("L4D_WarpToValidPositionIfStuck");
	g_bLateLoad = late;
	return APLRes_Success;
}

public void OnPluginStart()
{
	g_hGameMaxIncap		= FindConVar("survivor_max_incapacitated_count");
	g_hPillsDecayRate	= FindConVar("pain_pills_decay_rate");
	g_hSurvivorLimit	= FindConVar("survivor_limit");

	int defaultReviveCount = 0;
	if (g_hGameMaxIncap != null && g_hGameMaxIncap.IntValue > 0)
	{
		defaultReviveCount = g_hGameMaxIncap.IntValue;
	}

	CreateConVar("l4d2_tank_defib_version", PLUGIN_VERSION, "Tank Defib Revive plugin version.", FCVAR_NOTIFY | FCVAR_SPONLY | FCVAR_DONTRECORD);

	g_cvEnable					= CreateConVar("l4d2_tank_defib_enable", "1", "插件总开关: 0=关闭, 1=开启.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvGiveMode				= CreateConVar("l4d2_tank_defib_give_mode", "0", "除颤器发放方式: 0=按是否有人死亡自动判定(有人死给最近存活生还者,无人死在坦克处生成), 1=始终给离坦克死亡点最近的存活生还者, 2=始终在坦克死亡处生成.", FCVAR_NOTIFY, true, 0.0, true, 2.0);
	g_cvTakeover				= CreateConVar("l4d2_tank_defib_takeover", "1", "是否接管除颤器复活效果(所有除颤器): 0=不接管, 1=接管.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvInitialHealth			= CreateConVar("l4d2_tank_defib_initial_health", "20", "复活后的初始血量.", FCVAR_NOTIFY, true, 1.0, true, 100.0);
	g_cvInitialHealthType		= CreateConVar("l4d2_tank_defib_initial_health_type", "0", "初始血量类型: 0=虚血(实血固定1,虚血=初始血量-1,总血量=初始血量), 1=实血.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvInitialReviveCount		= CreateConVar("l4d2_tank_defib_initial_revive_count", "2", "复活后的初始倒地次数: 0=未倒地状态,设置值不能超过survivor_max_incapacitated_count(运行时自动钳制),默认自动取最大倒地次数.", FCVAR_NOTIFY, true, 0.0, true, 100.0);
	g_cvBwSafe					= CreateConVar("l4d2_tank_defib_bw_safe", "1", "黑白期间是否把实际倒地次数钳制为最大倒地次数-1: 1=致命伤先倒地(推荐, 避免第三次直接死亡), 0=旧行为(黑白=第三次, 致命伤直接死亡).", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvHealAmount				= CreateConVar("l4d2_tank_defib_heal_amount", "5", "复活后每次回血的血量,血量类型跟随初始血量类型.", FCVAR_NOTIFY, true, 0.0, true, 100.0);
	g_cvHealInterval			= CreateConVar("l4d2_tank_defib_heal_interval", "3.0", "复活后每次回血的间隔(秒).", FCVAR_NOTIFY, true, 0.1, true, 60.0);
	g_cvContinueOnInterrupt		= CreateConVar("l4d2_tank_defib_continue_on_interrupt", "0", "中途打包/倒地后是否继续回血并继续执行后续倒地次数设置: 0=停止, 1=继续.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvTempDecay				= CreateConVar("l4d2_tank_defib_temp_decay", "0", "回血期间虚血是否自然流失: 0=不流失, 1=正常流失.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvHealCount				= CreateConVar("l4d2_tank_defib_heal_count", "8", "复活后的回血次数,回满后去掉黑白状态且不再回血.", FCVAR_NOTIFY, true, 0.0, true, 100.0);
	g_cvReviveCountTick			= CreateConVar("l4d2_tank_defib_revive_count_tick", "-1", "在多少次回血后设置倒地次数: -1=不设置, 0=复活后立即设置,目标值由l4d2_tank_defib_revive_count_set决定.", FCVAR_NOTIFY, true, -1.0, true, 100.0);
	g_cvReviveCountSet			= CreateConVar("l4d2_tank_defib_revive_count_set", "1", "回血达到l4d2_tank_defib_revive_count_tick次数后设置的倒地次数: 0=未倒地状态,设置值不能超过survivor_max_incapacitated_count(运行时自动钳制).", FCVAR_NOTIFY, true, 0.0, true, 100.0);
	g_cvSpitImmune				= CreateConVar("l4d2_tank_defib_spit_immune", "1", "除颤器复活后起身(到完全站立)期间是否豁免 Spitter 酸液伤害: 0=关闭, 1=开启(起身中被特感控住则立即取消豁免).", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvSpitImmuneMax			= CreateConVar("l4d2_tank_defib_spit_immune_max", "5.0", "起身豁免的兜底上限(秒): 游戏状态异常、无法判定起身已结束时, 最多豁免这么久.", FCVAR_NOTIFY, true, 0.5, true, 30.0);

	// 1.7：多人模式（survivor_limit 达标）下，坦克死亡改为直接复活一名阵亡生还者
	g_cvMultiRevive				= CreateConVar("l4d2_tank_defib_multi_revive", "1", "多人模式下坦克死亡时, 若有生还者已阵亡: 不再发放除颤器, 而是直接复活一名阵亡生还者并传送到队伍(未倒地, 血量=l4d2_tank_defib_multi_health, 补一把 l4d2_tank_defib_multi_weapon). 0=关闭, 保持原来的发放除颤器逻辑.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvMultiMinSurvivors		= CreateConVar("l4d2_tank_defib_multi_min_survivors", "5", "survivor_limit 达到该值即视为\"多人模式\"(默认 5 = 超过原版 4 人).", FCVAR_NOTIFY, true, 2.0, true, 24.0);
	g_cvMultiHealth				= CreateConVar("l4d2_tank_defib_multi_health", "50", "直接复活后的血量(实血, 会先清空虚血).", FCVAR_NOTIFY, true, 1.0, true, 100.0);
	g_cvMultiWeapon				= CreateConVar("l4d2_tank_defib_multi_weapon", "weapon_smg", "直接复活后补的武器(仅在主武器槽为空时补). 默认 weapon_smg = 冲锋枪; 留空=不补.");
	g_cvMultiTeleport			= CreateConVar("l4d2_tank_defib_multi_teleport", "1", "直接复活后是否把生还者传送到队伍(生还者扎堆处)身边. 0=原地复活.", FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvInitialReviveCount.SetInt(defaultReviveCount, false, false);
	// 此处 defaultReviveCount 可能是 0（survivor_max_incapacitated_count 还没就绪/或本图就是 0）。
	// 标记为"自动默认值"，由 StartHealing 在真正电击复活时按实时最大倒地次数补正；
	// 一旦管理员手动改过该 cvar，标记清除，不再干预（见 CvarInitialReviveCountChanged）。
	g_bReviveCountDefaultAuto = true;
	g_cvInitialReviveCount.AddChangeHook(CvarInitialReviveCountChanged);

	// 总开关/接管开关被关闭时，立即停止正在进行的回血流程
	g_cvEnable.AddChangeHook(CvarFeatureChanged);
	g_cvTakeover.AddChangeHook(CvarFeatureChanged);
	g_cvSpitImmune.AddChangeHook(CvarFeatureChanged);

	HookEvent("player_death", Event_PlayerDeath);
	HookEvent("defibrillator_used", Event_DefibrillatorUsed);
	HookEvent("heal_begin", Event_HealBegin);
	HookEvent("player_incapacitated", Event_PlayerIncapacitated);
	HookEvent("round_start", Event_RoundStart);
	HookEvent("tank_spawn", Event_TankSpawn);
	// 回合结束时别再把人从回合结束的位置传送走
	HookEvent("round_end", Event_RoundEnd);

	// 起身中被特感直接控住 -> 取消酸液豁免
	HookEvent("lunge_pounce", Event_SIControl);
	HookEvent("tongue_grab", Event_SIControl);
	HookEvent("jockey_ride", Event_SIControl);
	HookEvent("charger_carry_start", Event_SIControl);
	HookEvent("charger_pummel_start", Event_SIControl);

	// 黑白轮廓：外部把黑白移除时同步移除轮廓
	HookEvent("heal_success", Event_HealSuccess);
	HookEvent("pills_used", Event_PillsUsed);
	HookEvent("adrenaline_used", Event_AdrenalineUsed);
	HookEvent("revive_success", Event_ReviveSuccess);
	HookEvent("player_spawn", Event_PlayerSpawn);
	HookEvent("player_team", Event_PlayerTeam);

	//AutoExecConfig(true, "l4d2_tank_defib_revive");

	// 中途加载插件时，补挂已在线玩家的伤害钩子
	if (g_bLateLoad)
	{
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsClientInGame(i))
			{
				OnClientPutInServer(i);
			}
		}
	}
}

public void OnClientPutInServer(int client)
{
	// 起身酸液豁免靠拦伤害实现，必须给每个玩家挂上伤害钩子
	SDKHook(client, SDKHook_OnTakeDamage, Hook_OnTakeDamage);
}

public void OnMapStart()
{
	PrecacheModel(MODEL_DEFIB, true);
}

public void OnMapEnd()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearHealingState(i);
		ClearSpitImmunity(i);
		ClearMultiReviveState(i);
		g_bHasDeathPos[i] = false;
		g_bSwappedTank[i] = false;
		ResetBWOutline(i);
	}
}

public void OnGameFrame()
{
	// 回血期间虚血不自然流失：每帧刷新 m_healthBufferTime，
	// 只阻止自然衰减计时，不恢复玩家实际受到的伤害。
	if (g_iHealingCount > 0 && !g_cvTempDecay.BoolValue)
	{
		float now = GetGameTime();
		for (int i = 1; i <= MaxClients; i++)
		{
			if (g_bHealing[i] && g_bHealTypeTemp[i] && IsValidSurvivor(i) && IsPlayerAlive(i))
			{
				SetEntPropFloat(i, Prop_Send, "m_healthBufferTime", now);
			}
		}
	}

	// 起身酸液豁免：只有存在豁免窗口时才遍历判定起身是否结束
	if (g_iSpitImmuneCount > 0)
	{
		UpdateSpitImmunity();
	}
}

public void OnClientDisconnect(int client)
{
	ClearHealingState(client);
	ClearSpitImmunity(client);
	ClearMultiReviveState(client);
	g_bHasDeathPos[client] = false;
	g_bSwappedTank[client] = false;
	ResetBWOutline(client);
}

public void CvarFeatureChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (StringToInt(newValue) == 0)
	{
		StopAllHealing();
		StopAllSpitImmunity();
	}
}

// l4d2_tank_defib_initial_revive_count 被外部改动 -> 交出"自动默认值"的处置权。
// isCode=false/true 两个重载版本都会进到这里，但只有在真正换了值时 g_bReviveCountDefaultAuto 才需要清；
// 更稳妥的做法是：只要这次写入的值与"当前实时最大倒地次数"不同，就视为管理员显式指定。
public void CvarInitialReviveCountChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	int iNewValue = StringToInt(newValue);
	int iMaxIncap = GetGameMaxIncap();

	// 值等于实时最大倒地次数，说明这条写入正是我们想要的"自动默认值"（或管理员手填了一样的数），
	// 继续保留自动跟随；否则（含显式填 0 = 复活后未倒地）交出控制权。
	g_bReviveCountDefaultAuto = (iMaxIncap > 0 && iNewValue == iMaxIncap);
}

void StopAllHealing()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!g_bHealing[i])
		{
			continue;
		}

		if (IsValidSurvivor(i))
		{
			StopHealing(i);
		}
		else
		{
			ClearHealingState(i);
		}
	}
}

// 换克（tank pass）前置：旧坦克即将被替换，标记其死亡不应发放除颤器
public void L4D_OnReplaceTank(int tank, int newTank)
{
	if (tank > 0 && tank <= MaxClients && IsClientInGame(tank))
	{
		g_bSwappedTank[tank] = true;
	}
}

public void Event_TankSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int tank = GetClientOfUserId(event.GetInt("userid"));
	if (tank > 0 && tank <= MaxClients)
	{
		// 如果旧克之后又重新成为坦克，清除残留标记，按正常坦克死亡处理
		g_bSwappedTank[tank] = false;
	}
}

// =============================
// 黑白蓝色轮廓（参考 LMC_Black_and_White_Notifier）
// =============================
void SetBlackWhiteOutline(int client, bool enable)
{
	if (!IsValidSurvivor(client))
	{
		return;
	}

	// 只在存活时开启轮廓；死亡时允许强制关闭
	if (enable && !IsPlayerAlive(client))
	{
		return;
	}

	if (enable == g_bBWOutline[client])
	{
		return;
	}

	g_bBWOutline[client] = enable;

	if (enable)
	{
		SetEntProp(client, Prop_Send, "m_iGlowType", 3);
		SetEntProp(client, Prop_Send, "m_glowColorOverride", GLOW_COLOR_BLUE);
		SetEntProp(client, Prop_Send, "m_nGlowRange", GLOW_RANGE);
	}
	else
	{
		SetEntProp(client, Prop_Send, "m_iGlowType", 0);
		SetEntProp(client, Prop_Send, "m_glowColorOverride", 0);
		SetEntProp(client, Prop_Send, "m_nGlowRange", 0);
	}
}

void ResetBWOutline(int client)
{
	g_bBWOutline[client] = false;
	// 死亡瞬间也要清轮廓，不能依赖 IsPlayerAlive
	if (client > 0 && client <= MaxClients && IsClientInGame(client))
	{
		SetEntProp(client, Prop_Send, "m_iGlowType", 0);
		SetEntProp(client, Prop_Send, "m_glowColorOverride", 0);
		SetEntProp(client, Prop_Send, "m_nGlowRange", 0);

		// 死亡后可见模型可能是 ragdoll，一并清除轮廓
		int ragdoll = GetEntPropEnt(client, Prop_Send, "m_hRagdoll");
		if (ragdoll > MaxClients && IsValidEntity(ragdoll)
			&& HasEntProp(ragdoll, Prop_Send, "m_iGlowType"))
		{
			SetEntProp(ragdoll, Prop_Send, "m_iGlowType", 0);
			SetEntProp(ragdoll, Prop_Send, "m_glowColorOverride", 0);
			SetEntProp(ragdoll, Prop_Send, "m_nGlowRange", 0);
		}
	}
}

void RemoveBWOutlineIfNeeded(int client)
{
	if (!g_bBWOutline[client])
	{
		return;
	}

	if (!IsValidSurvivor(client) || !IsPlayerAlive(client)
		|| GetEntProp(client, Prop_Send, "m_bIsOnThirdStrike") == 0)
	{
		SetBlackWhiteOutline(client, false);
	}
}

public void Event_HealSuccess(Event event, const char[] name, bool dontBroadcast)
{
	int subject = GetClientOfUserId(event.GetInt("subject"));
	RemoveBWOutlineIfNeeded(subject);
}

public void Event_PillsUsed(Event event, const char[] name, bool dontBroadcast)
{
	int userid = GetClientOfUserId(event.GetInt("userid"));
	RemoveBWOutlineIfNeeded(userid);
}

public void Event_AdrenalineUsed(Event event, const char[] name, bool dontBroadcast)
{
	int userid = GetClientOfUserId(event.GetInt("userid"));
	RemoveBWOutlineIfNeeded(userid);
}

public void Event_ReviveSuccess(Event event, const char[] name, bool dontBroadcast)
{
	int subject = GetClientOfUserId(event.GetInt("subject"));
	RemoveBWOutlineIfNeeded(subject);
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int userid = GetClientOfUserId(event.GetInt("userid"));
	// 这里不清起身豁免：复活瞬间也可能触发 player_spawn，
	// 豁免的结束由“起身状态消失/兜底上限”判定，另有死亡/换边/回合开始等清理路径。
	ResetBWOutline(userid);
}

public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
	int userid = GetClientOfUserId(event.GetInt("userid"));
	ClearSpitImmunity(userid);
	ResetBWOutline(userid);
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearHealingState(i);
		ClearSpitImmunity(i);
		ClearMultiReviveState(i);
		g_bHasDeathPos[i] = false;
		g_bSwappedTank[i] = false;
		ResetBWOutline(i);
	}
}

// 回合结束：结束所有还在跑复活归队校正的循环
public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearMultiReviveState(i);
	}
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));
	if (victim <= 0 || victim > MaxClients || !IsClientInGame(victim))
	{
		return;
	}

	if (GetClientTeam(victim) == TEAM_SURVIVOR)
	{
		// 无论插件开关状态都记录死亡位置，避免运行中开启插件后丢失已有死亡信息
		float pos[3];
		if (!GetDeathPosFromEvent(event, pos))
		{
			GetEntPropVector(victim, Prop_Send, "m_vecOrigin", pos);
		}
		g_vDeathPos[victim] = pos;
		g_bHasDeathPos[victim] = true;

		ResetBWOutline(victim);
		ClearHealingState(victim);
		ClearSpitImmunity(victim);
		// 复活序列里若因为"先死后生"的引擎实现又冒出一次 player_death（此时人其实已经复活），
		// 不要把它正在进行中的归队校正清掉
		if (!IsPlayerAlive(victim))
		{
			ClearMultiReviveState(victim);
		}
		return;
	}

	if (!g_cvEnable.BoolValue || GetClientTeam(victim) != TEAM_INFECTED)
	{
		return;
	}

	if (GetEntProp(victim, Prop_Send, "m_zombieClass") != ZC_TANK)
	{
		return;
	}

	// 换克产生的旧坦克死亡不是真正的坦克击杀，不发放除颤器
	if (g_bSwappedTank[victim])
	{
		g_bSwappedTank[victim] = false;
		return;
	}

	float tankPos[3];
	if (!GetDeathPosFromEvent(event, tankPos))
	{
		if (!GetEntityPosition(victim, tankPos))
		{
			return;
		}
	}

	HandleTankDeath(tankPos);
}

public void Event_DefibrillatorUsed(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_cvEnable.BoolValue || !g_cvTakeover.BoolValue)
	{
		return;
	}

	int subject = GetClientOfUserId(event.GetInt("subject"));
	if (!IsValidSurvivor(subject))
	{
		return;
	}

	// 起身(到完全站立)期间豁免 Spitter 酸液伤害
	if (g_cvSpitImmune.BoolValue)
	{
		StartSpitImmunity(subject);
	}

	// 稍微延迟，确保游戏先完成默认复活流程，再覆盖血量/倒地次数/黑白状态
	CreateTimer(0.1, Timer_ApplyDefibState, GetClientUserId(subject), TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_HealBegin(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_cvEnable.BoolValue || !g_cvTakeover.BoolValue || g_cvContinueOnInterrupt.BoolValue)
	{
		return;
	}

	// 中途打包：无论回血中的玩家是被打包者还是正在给别人打包，都停止后续回血
	int subject = GetClientOfUserId(event.GetInt("subject"));
	if (IsValidSurvivor(subject) && g_bHealing[subject])
	{
		StopHealing(subject);
		return;
	}

	int userid = GetClientOfUserId(event.GetInt("userid"));
	if (IsValidSurvivor(userid) && g_bHealing[userid])
	{
		StopHealing(userid);
	}
}

public void Event_PlayerIncapacitated(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("userid"));

	// 已经倒地，起身窗口结束，取消酸液豁免
	ClearSpitImmunity(victim);

	if (!g_cvEnable.BoolValue || !g_cvTakeover.BoolValue || g_cvContinueOnInterrupt.BoolValue)
	{
		return;
	}

	if (IsValidSurvivor(victim) && g_bHealing[victim])
	{
		StopHealing(victim);
	}
}

// 起身中被特感直接控住（扑倒/骑乘/拖拽/冲撞）-> 取消豁免
public void Event_SIControl(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetClientOfUserId(event.GetInt("victim"));
	ClearSpitImmunity(victim);

	// 1.8.2：电击器复活的黑白期间被特感控住 -> 取消黑白（视觉），并把倒地次数拉回安全值。
	// 只清 m_bIsOnThirdStrike 而不动 m_currentReviveCount 会造成"黑白没了、实际还是第三次"，
	// 被特感持续伤害到倒地线时会直接死亡（L4D2 源码：reviveCount >= max 时走死亡分支）。
	if (victim > 0 && victim <= MaxClients && IsClientInGame(victim) && g_bHealing[victim]
		&& GetEntProp(victim, Prop_Send, "m_bIsOnThirdStrike") != 0)
	{
		SetEntProp(victim, Prop_Send, "m_bIsOnThirdStrike", 0);
		SetBlackWhiteOutline(victim, false);

		int maxIncap = GetGameMaxIncap();
		int reviveCount = GetEntProp(victim, Prop_Send, "m_currentReviveCount");
		if (maxIncap > 0 && reviveCount >= maxIncap)
		{
			SetEntProp(victim, Prop_Send, "m_currentReviveCount", DefibNetReviveCount(reviveCount, maxIncap, true));
		}
	}
}

// 黑白视觉与实际倒地次数解耦：需要显示黑白时，实际倒地次数不超过 maxIncap-1，
// 这样致命伤走"倒地"分支而不是"第三次直接死亡"分支。
// 仅当 l4d2_tank_defib_bw_safe=1 时生效；=0 保持旧行为（黑白即第三次，倒地直接死亡）。
int DefibNetReviveCount(int reviveCount, int maxIncap, bool bThirdStrike)
{
	if (bThirdStrike && g_cvBwSafe.BoolValue && maxIncap > 0)
	{
		int safe = maxIncap - 1;
		if (safe < 0) safe = 0;
		return (reviveCount > safe) ? safe : reviveCount;
	}
	return reviveCount;
}

public Action Timer_ApplyDefibState(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (!IsValidSurvivor(client) || !IsPlayerAlive(client))
	{
		return Plugin_Stop;
	}

	// 防止“电击事件后、0.1 秒延迟内”插件开关/接管开关被关闭时仍启动回血
	if (!g_cvEnable.BoolValue || !g_cvTakeover.BoolValue)
	{
		return Plugin_Stop;
	}

	StartHealing(client);
	return Plugin_Stop;
}

public Action Timer_HealTick(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (!IsValidSurvivor(client) || !IsPlayerAlive(client) || !g_bHealing[client])
	{
		ClearHealingState(client);
		return Plugin_Stop;
	}

	g_hHealTimer[client] = null;

	// 中途倒地的兜底判断（事件正常会提前停止，这里防竞态）
	if (!g_cvContinueOnInterrupt.BoolValue && IsIncapacitated(client))
	{
		StopHealing(client);
		return Plugin_Stop;
	}

	// 给一次血
	if (g_bHealTypeTemp[client])
	{
		ApplyTempHeal(client);
	}
	else
	{
		ApplyRealHeal(client);
	}

	g_iHealTick[client]++;

	// 到达指定回血次数后，把倒地次数设为目标值
	if (!g_bReviveCountApplied[client]
		&& g_iReviveCountTick[client] >= 0
		&& g_iHealTick[client] >= g_iReviveCountTick[client])
	{
		int maxIncap = GetGameMaxIncap();
		int reviveCountSet = g_iReviveCountSet[client];
		if (reviveCountSet > maxIncap)
		{
			reviveCountSet = maxIncap;
		}
		bool bThirdStrike = (maxIncap > 0 && reviveCountSet >= maxIncap);
		SetEntProp(client, Prop_Send, "m_currentReviveCount", DefibNetReviveCount(reviveCountSet, maxIncap, bThirdStrike));
		SetEntProp(client, Prop_Send, "m_bIsOnThirdStrike", bThirdStrike ? 1 : 0);
		SetBlackWhiteOutline(client, bThirdStrike);
		g_bReviveCountApplied[client] = true;
	}

	if (g_iHealTick[client] >= g_iHealTotal[client])
	{
		FinishHealing(client);
		return Plugin_Stop;
	}

	g_hHealTimer[client] = CreateTimer(g_fHealInterval[client], Timer_HealTick, userid, TIMER_FLAG_NO_MAPCHANGE);
	return Plugin_Stop;
}

// =============================
// 发放除颤器
// =============================
void HandleTankDeath(const float tankPos[3])
{
	// 1.7：多人模式下不再发除颤器 —— 有阵亡生还者就直接把他救回队伍
	if (TryMultiplayerRevive(tankPos))
	{
		return;
	}

	int mode = g_cvGiveMode.IntValue;
	int target = -1;

	if (mode == 0)
	{
		// 自动：有人死亡 -> 给离死亡生还者最近的存活生还者；没人死亡 -> 坦克处生成
		target = FindNearestLivingToAnyDead();
	}
	else if (mode == 1)
	{
		// 始终给离坦克死亡点最近的存活生还者
		target = FindNearestLivingTo(tankPos);
	}

	if (target != -1 && GiveDefibToPlayer(target))
	{
		return;
	}

	// 其余情况（模式2、无存活生还者、目标已有除颤器等）都在坦克死亡处生成
	SpawnDefibAt(tankPos);
}

int FindNearestLivingToAnyDead()
{
	int best = -1;
	float bestDist = 999999.0;

	for (int dead = 1; dead <= MaxClients; dead++)
	{
		if (!IsValidSurvivor(dead) || IsPlayerAlive(dead) || !g_bHasDeathPos[dead])
		{
			continue;
		}

		for (int alive = 1; alive <= MaxClients; alive++)
		{
			if (!IsValidLivingSurvivor(alive))
			{
				continue;
			}

			float alivePos[3];
			GetEntPropVector(alive, Prop_Send, "m_vecOrigin", alivePos);
			float dist = GetVectorDistance(g_vDeathPos[dead], alivePos);
			if (best == -1 || dist < bestDist)
			{
				best = alive;
				bestDist = dist;
			}
		}
	}

	return best;
}

int FindNearestLivingTo(const float refPos[3])
{
	int best = -1;
	float bestDist = 999999.0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsValidLivingSurvivor(i))
		{
			continue;
		}

		float pos[3];
		GetEntPropVector(i, Prop_Send, "m_vecOrigin", pos);
		float dist = GetVectorDistance(refPos, pos);
		if (best == -1 || dist < bestDist)
		{
			best = i;
			bestDist = dist;
		}
	}

	return best;
}

bool GiveDefibToPlayer(int client)
{
	if (!IsValidLivingSurvivor(client) || HasDefibrillator(client))
	{
		return false;
	}

	int flags = GetCommandFlags("give");
	SetCommandFlags("give", flags & ~FCVAR_CHEAT);
	FakeClientCommand(client, "give defibrillator");
	SetCommandFlags("give", flags);

	char name[64];
	GetClientName(client, name, sizeof(name));
	PrintToChatAll("\x03[除颤器] %s 获得了除颤器", name);
	return true;
}

bool HasDefibrillator(int client)
{
	int weapon = GetPlayerWeaponSlot(client, 3);
	if (weapon <= MaxClients || !IsValidEntity(weapon))
	{
		return false;
	}

	char classname[32];
	GetEntityClassname(weapon, classname, sizeof(classname));
	return StrEqual(classname, "weapon_defibrillator", false);
}

void SpawnDefibAt(const float tankPos[3])
{
	float pos[3];
	pos = tankPos;
	pos[2] += 10.0;

	int entity = CreateEntityByName(CLASS_DEFIB_SPAWN);
	if (entity == -1)
	{
		LogError("Failed to create %s at %.2f %.2f %.2f", CLASS_DEFIB_SPAWN, pos[0], pos[1], pos[2]);
		return;
	}

	DispatchKeyValue(entity, "solid", "6");
	DispatchKeyValue(entity, "spawnflags", "1");
	DispatchKeyValue(entity, "count", "1");
	DispatchKeyValue(entity, "spawn_without_director", "1");
	DispatchKeyValue(entity, "body", "0");
	DispatchKeyValueVector(entity, "origin", pos);
	DispatchSpawn(entity);
	ActivateEntity(entity);
	TeleportEntity(entity, pos, NULL_VECTOR, NULL_VECTOR);

	PrintToChatAll("\x03[除颤器] 坦克死亡处已掉落一个除颤器");
}

// =============================
// 1.7：多人模式 —— 坦克死亡直接复活一名阵亡生还者并归队
//
// 需求（多人模式 = survivor_limit >= l4d2_tank_defib_multi_min_survivors）：
//   坦克死亡时若有生还者阵亡，不再给存活生还者/地上发除颤器，
//   而是直接把一名阵亡生还者救回来：传送到队伍身边、未倒地、血量 50、补一把冲锋枪。
//   多人阵亡时随机挑一位（1.8）。只复活"已阵亡"（不是倒地/挂边）的生还者；
//   没有阵亡者时退回原来的除颤器逻辑。
// =============================
bool IsMultiplayerMode()
{
	int limit = 4;
	if (g_hSurvivorLimit != null)
	{
		limit = g_hSurvivorLimit.IntValue;
	}

	return limit >= g_cvMultiMinSurvivors.IntValue;
}

bool TryMultiplayerRevive(const float tankPos[3])
{
	if (!g_cvMultiRevive.BoolValue || !IsMultiplayerMode())
	{
		return false;
	}

	int target = FindDeadSurvivorForRevive();
	if (target == -1)
	{
		// 场上没有阵亡生还者：保持原逻辑（在坦克死亡处生成除颤器 / 给最近的存活生还者）
		return false;
	}

	// 记下坦克死亡点供找队友时的并列评分；真正的归队点只在复活后确认有稳定队友
	// 且找到安全落点时才会写入，找不到安全落点就保持原地复活，不硬传到死亡点。
	ClearMultiReviveState(target);
	g_vReviveTankPos[target] = tankPos;
	g_vReviveDest[target] = tankPos;
	g_bReviveDestValid[target] = false;

	// 原地复活（reset=false 保留击杀等统计）
	L4D_RespawnPlayer(target, false);

	// 血量/武器/归队传送统一放进取校正循环：
	// 引擎的出生流程可能晚几帧才把人刷出来（原来 0.15 秒就查存活，查不到直接放弃本次复活），
	// 而且会自己再落一次出生点，可能晚于那次单次传送 —— 这两条都会表现为"有时没被传送到队伍身边"。
	g_hReviveTimer[target] = CreateTimer(REVIVE_TP_TICK, Timer_MultiReviveTick,
		GetClientUserId(target), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
	return true;
}

// 随机挑一名"已阵亡"（在生还者队但已死亡，不是倒地/挂边）的生还者。
// 需求（1.8）：同时有多人阵亡时随机复活一位（真人 / bot 一视同仁）。
int FindDeadSurvivorForRevive()
{
	int candidates[MAXPLAYERS + 1];
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsValidSurvivor(i) || IsPlayerAlive(i))
		{
			continue;
		}

		candidates[count++] = i;
	}

	if (count <= 0)
	{
		return -1;
	}

	return candidates[GetRandomInt(0, count - 1)];
}

// 归队点：队伍"扎堆"的位置。
// 1.8.1：原来取的是"离坦克死亡点最近的那名生还者"，多人时那人可能自己单独在一处，
// 复活出来的生还者就落在了孤零零的队友旁、而不是"其他多个生还者附近"；
// 现在改为选"身边生还者最多"的那位（队伍中心），人数相同时优先离坦克死亡点近的。
// 锚点资格与反跑图一致：排除挂边、被 Charger 扛走/压制的队友（位置不稳定或悬空）；
// 有能站着的稳定队友时优先拿他们当参照，否则依次回落到倒地的稳定队友。
bool IsStableReviveTeammate(int client)
{
	if (!IsValidSurvivor(client) || !IsPlayerAlive(client))
	{
		return false;
	}

	if (GetEntProp(client, Prop_Send, "m_isHangingFromLedge") != 0)
	{
		return false;
	}

	if (GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0
		|| GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0)
	{
		return false;
	}

	return true;
}

bool GetGroupRallyPoint(int excludeClient, const float refPos[3], float dest[3])
{
	float allOrigins[MAXPLAYERS + 1][3];
	float standingOrigins[MAXPLAYERS + 1][3];
	float stableOrigins[MAXPLAYERS + 1][3];
	float anchorOrigins[MAXPLAYERS + 1][3];
	int allCount = 0;
	int standingCount = 0;
	int stableCount = 0;
	int anchorCount = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == excludeClient || !IsValidSurvivor(i) || !IsPlayerAlive(i))
		{
			continue;
		}

		float origin[3];
		GetClientAbsOrigin(i, origin);
		allOrigins[allCount++] = origin;

		if (!IsStableReviveTeammate(i))
		{
			continue;
		}

		stableOrigins[stableCount++] = origin;
		if (!IsIncapacitated(i))
		{
			standingOrigins[standingCount++] = origin;
		}
	}

	if (allCount <= 0)
	{
		return false;
	}

	// 优先拿站立的稳定队友当锚点；没有站立的稳定队友时退回倒地的稳定队友；
	// 连"稳定"队友都没有（其余存活者都挂边/被扛/被压制）也仍要归队：
	// 退回任意存活队友，绝不能因为找不到稳定锚点就留在引擎的安全屋出生点。
	if (standingCount > 0)
	{
		for (int k = 0; k < standingCount; k++)
		{
			anchorOrigins[k] = standingOrigins[k];
		}
		anchorCount = standingCount;
	}
	else if (stableCount > 0)
	{
		for (int k = 0; k < stableCount; k++)
		{
			anchorOrigins[k] = stableOrigins[k];
		}
		anchorCount = stableCount;
	}
	else
	{
		for (int k = 0; k < allCount; k++)
		{
			anchorOrigins[k] = allOrigins[k];
		}
		anchorCount = allCount;
	}

	int bestIndex = -1;
	int bestNeighbors = -1;
	float bestRefDist = 0.0;

	for (int c = 0; c < anchorCount; c++)
	{
		int neighbors = 0;
		for (int o = 0; o < allCount; o++)
		{
			if (GetHorizontalDistance(anchorOrigins[c], allOrigins[o]) <= REVIVE_GROUP_RADIUS
				&& FloatAbs(anchorOrigins[c][2] - allOrigins[o][2]) <= REVIVE_GROUP_HEIGHT)
			{
				neighbors++;
			}
		}

		float refDist = GetHorizontalDistance(refPos, anchorOrigins[c]);

		bool better = (bestIndex == -1)
			|| (neighbors > bestNeighbors)
			|| (neighbors == bestNeighbors && refDist < bestRefDist);

		if (better)
		{
			bestIndex = c;
			bestNeighbors = neighbors;
			bestRefDist = refDist;
		}
	}

	return FindReviveSpotNear(excludeClient, anchorOrigins[bestIndex], dest);
}

// 在队友身边找一个离其他人最远的可站立落点；环形候选全失败时，队友自身脚下
// 通过同一套地面检测就作为最后候选。
bool FindReviveSpotNear(int excludeClient, const float base[3], float dest[3])
{
	float angles[8] = {0.0, 0.7853982, 1.5707963, 2.3561945, 3.1415927, 3.9269908, 4.7123890, 5.4977871};
	float radii[2] = {32.0, 16.0};

	float bestSpot[3];
	float bestClearance = -1.0;

	for (int r = 0; r < 2; r++)
	{
		for (int a = 0; a < 8; a++)
		{
			float pos[3];
			pos[0] = base[0] + Cosine(angles[a]) * radii[r];
			pos[1] = base[1] + Sine(angles[a]) * radii[r];
			pos[2] = base[2];

			float spot[3];
			if (!FindGroundSpot(pos, spot))
			{
				continue;
			}

			// 12v12 人挤在一起时，优先挑离其他生还者最远的落脚点，别把人叠在队友身上
			float clearance = GetSurvivorClearance(excludeClient, spot);
			if (clearance > bestClearance)
			{
				bestClearance = clearance;
				bestSpot = spot;
			}
		}
	}

	if (bestClearance >= 0.0)
	{
		dest = bestSpot;
		return true;
	}

	float baseSpot[3];
	if (FindGroundSpot(base, baseSpot))
	{
		dest = baseSpot;
		return true;
	}

	// 最后兜底：锚点队友正存活并站/躺在 base，这里本身是地图上的真实可达位置。
	// 地面探测失败只可能是贴墙/低矮空间让探测用的站立碰撞体起点被卡住，不能因此
	// 放弃传送 —— 否则 L4D_RespawnPlayer 的 RoundRespawn 会把人留在安全屋。
	// 轻微抬高一点避免陷进地面，重叠由传送后的 Warp 兜底推开。
	dest = base;
	dest[2] += 1.0;
	return true;
}

// 某个位置到"其他存活生还者"的最近水平距离（用来给落点挑空位）
float GetSurvivorClearance(int excludeClient, const float pos[3])
{
	float nearest = 99999.0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == excludeClient || !IsValidSurvivor(i) || !IsPlayerAlive(i))
		{
			continue;
		}

		float other[3];
		GetClientAbsOrigin(i, other);
		float dist = GetHorizontalDistance(pos, other);
		if (dist < nearest)
		{
			nearest = dist;
		}
	}

	return nearest;
}

float GetHorizontalDistance(const float a[3], const float b[3])
{
	float dx = a[0] - b[0];
	float dy = a[1] - b[1];
	return SquareRoot(dx * dx + dy * dy);
}

// 从 pos 上方沿生还者碰撞体向下探，命中可站立的地面才算有效落点
bool FindGroundSpot(const float pos[3], float dest[3])
{
	float hullMins[3] = {-16.0, -16.0, 0.0};
	float hullMaxs[3] = {16.0, 16.0, 72.0};

	float start[3], end[3];
	start[0] = pos[0];
	start[1] = pos[1];
	start[2] = pos[2] + 24.0;
	end[0] = pos[0];
	end[1] = pos[1];
	end[2] = pos[2] - 64.0;

	Handle trace = TR_TraceHullFilterEx(start, end, hullMins, hullMaxs, MASK_PLAYERSOLID, TraceFilter_OnlyWorld);
	bool startSolid = TR_StartSolid(trace);
	bool didHit = TR_DidHit(trace);
	float endPos[3];
	TR_GetEndPosition(endPos, trace);
	float normal[3];
	TR_GetPlaneNormal(trace, normal);
	CloseHandle(trace);

	// 起点就在墙/天花板里、下方没有地面、或者命中面太陡：都不是能站的地方
	if (startSolid || !didHit || normal[2] < 0.7)
	{
		return false;
	}

	// 地面必须和队友脚下同一层：队友站在高处边缘时别把复活的人送到底下一层
	float heightDiff = endPos[2] - pos[2];
	if (heightDiff > 32.0 || heightDiff < -32.0)
	{
		return false;
	}

	dest[0] = endPos[0];
	dest[1] = endPos[1];
	dest[2] = endPos[2] + 1.0;
	return true;
}

// 找落点时只让地图几何挡视线：人多的时候不要因为队友的身体挡住判定
public bool TraceFilter_OnlyWorld(int entity, int contentsMask)
{
	return entity <= 0 || entity > MaxClients;
}

// 复活后的校正循环：等引擎真正把人复活 -> 写血量/状态/武器 -> 把玩家对齐到队伍旁
public Action Timer_MultiReviveTick(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client <= 0 || client > MaxClients)
	{
		// 这条定时器的主人已经不在服务器上了，句柄/状态早已被清理
		return Plugin_Stop;
	}

	if (TickMultiRevive(client))
	{
		return Plugin_Continue;
	}

	// 这一轮结束：先摘下句柄再清状态（避免 KillTimer 自己），定时器交给 Plugin_Stop 销毁
	g_hReviveTimer[client] = null;
	ClearMultiReviveState(client);
	return Plugin_Stop;
}

// 返回 false 表示这一轮归队校正结束（正常完成或放弃）
bool TickMultiRevive(int client)
{
	// 总开关/功能开关在窗口内被关掉、或玩家换了队伍：本轮作废
	if (!g_cvEnable.BoolValue || !g_cvMultiRevive.BoolValue
		|| !IsClientInGame(client) || GetClientTeam(client) != TEAM_SURVIVOR)
	{
		return false;
	}

	// 引擎的出生流程有时要晚好几帧（人多、掉帧、正在过场），等不到存活状态就一直等，不在一帧上放弃
	if (!IsPlayerAlive(client))
	{
		if (++g_iReviveWaitTick[client] >= REVIVE_TP_WAIT_TICKS)
		{
			LogError("[TankDefib] 多人模式直接复活 %L 失败（%.1f 秒内没有回到存活状态），本次坦克奖励作废",
				client, REVIVE_TP_TICK * g_iReviveWaitTick[client]);
			return false;
		}
		return true;
	}

	g_iReviveAliveTick[client]++;

	// 归队点只在第一次成功找到存活队友的落点时确定：每帧改目标会在人多时来回拽人。
	// 只要还有其他存活生还者，GetGroupRallyPoint 就一定会给出落点（探测失败也有
	// 锚点位置兜底）；只有全场只剩复活者一人时才保持无效。
	if (!g_bReviveDestValid[client])
	{
		float dest[3];
		if (GetGroupRallyPoint(client, g_vReviveTankPos[client], dest))
		{
			g_vReviveDest[client] = dest;
			g_bReviveDestValid[client] = true;
		}
	}

	// 血量/倒地状态/主武器：引擎的出生流程可能紧接着再写一遍，所以复活后头几帧重写一次；
	// 窗口只留两帧，之后不再动，免得把玩家受到的伤害/新吃的药一起刷掉
	if (g_iReviveAliveTick[client] <= REVIVE_TP_STATUS_TICKS)
	{
		ApplyMultiReviveStatus(client);
		EnsurePrimaryWeapon(client);
	}

	if (!g_bReviveAnnounced[client])
	{
		g_bReviveAnnounced[client] = true;
		char name[MAX_NAME_LENGTH];
		GetClientName(client, name, sizeof(name));
		if (g_cvMultiTeleport.BoolValue && g_bReviveDestValid[client])
		{
			PrintToChatAll("\x03[复活] \x01坦克已被击杀：%s 被直接救回队伍（%d 血）", name, GetMultiReviveHealth());
		}
		else
		{
			PrintToChatAll("\x03[复活] \x01坦克已被击杀：%s 已被直接复活（%d 血）", name, GetMultiReviveHealth());
		}
	}

	if (!g_cvMultiTeleport.BoolValue || !g_bReviveDestValid[client])
	{
		// 不传送，或全场没有其他存活生还者（无处可归）：只校正状态。
		// 注意只要还有其他存活队友，GetGroupRallyPoint 就不会失败，不会走到这里。
		return g_iReviveAliveTick[client] <= REVIVE_TP_STATUS_TICKS;
	}

	float now = GetGameTime();
	float current[3];
	GetClientAbsOrigin(client, current);
	float distToDest = GetVectorDistance(current, g_vReviveDest[client]);
	bool needFix = false;

	if (g_iReviveAliveTick[client] <= REVIVE_TP_HOLD_TICKS)
	{
		// 复活后的头几帧强制对齐：引擎自己的出生落点一般就发生在这个窗口里
		needFix = true;
	}
	else
	{
		// 保持被动观察：不再无条件重传（否则复活后想自己走的玩家会被反复拽回），
		// 只在"人确实被挪出队伍"且"这一帧快到不可能是自己移动"时才补传。
		float step = GetVectorDistance(current, g_vReviveLastPos[client]);
		float dt = now - g_fReviveLastTick[client];
		// 夹住单帧时长：既避免同帧/异常值把速度算错，也不让掉帧把速度稀释掉
		if (dt < 0.05)
		{
			dt = 0.05;
		}
		else if (dt > 0.20)
		{
			dt = 0.20;
		}
		float speed = step / dt;

		if (distToDest > REVIVE_TP_NEAR_DIST)
		{
			// "玩家自己在动"：只在"已经离队伍远"之后统计，语义是"自己走开了"；
			// 连续几帧都有位移才算，单帧的落地/互推/击退不算
			if (step > REVIVE_TP_WALK_STEP && speed <= REVIVE_TP_TELEPORT_SPEED)
			{
				if (++g_iReviveWalkTicks[client] >= REVIVE_TP_WALK_TICKS)
				{
					g_bRevivePlayerWalked[client] = true;
				}
			}
			else
			{
				g_iReviveWalkTicks[client] = 0;
			}

			// 速度超过人能被拖拽/击退的速度上限：这是被引擎（或别的插件）传送走了，把人补回来
			if (!g_bReviveFixLocked[client] && speed > REVIVE_TP_TELEPORT_SPEED)
			{
				if (g_iReviveFixCount[client] >= REVIVE_TP_MAX_FIXES)
				{
					// 补传次数用尽：只记一次日志，然后停止补传但继续观察（不要提前结束窗口）
					g_bReviveFixLocked[client] = true;
					LogError("[TankDefib] 多人模式直接复活 %L 后始终无法归队（已补传 %d 次），不再继续补传",
						client, g_iReviveFixCount[client]);
				}
				else
				{
					g_iReviveFixCount[client]++;
					needFix = true;
				}
			}
		}
	}

	// 校正窗口末尾的最后确认：人还在远处、这一路也没自己走过（说明一直被落在别处），
	// 按"现在"的队伍位置再放一次。只做一次，不会来回拉。
	bool finalConfirm = (g_iReviveAliveTick[client] >= REVIVE_TP_FIX_TICKS
		&& !needFix && !g_bReviveFixLocked[client]
		&& distToDest > REVIVE_TP_NEAR_DIST && !g_bRevivePlayerWalked[client]);

	if (finalConfirm)
	{
		float dest[3];
		if (GetGroupRallyPoint(client, g_vReviveTankPos[client], dest))
		{
			g_vReviveDest[client] = dest;
			needFix = true;
			LogMessage("[TankDefib] 多人模式直接复活 %L 后仍离队伍 %.0f 单位，已在校正窗口末尾再传送一次",
				client, distToDest);
		}
	}

	if (needFix)
	{
		TeleportReviveToDest(client);
	}
	else
	{
		g_vReviveLastPos[client] = current;
	}
	g_fReviveLastTick[client] = now;

	if (g_iReviveAliveTick[client] >= REVIVE_TP_FIX_TICKS)
	{
		return false;
	}

	return true;
}

// 统一归队传送：落点已通过地面检测；传送后再用 Left4DHooks 的卡位兜底
// （与反跑图/SuperVersus 相同），并记录实际落点供下一轮速度判断。
void TeleportReviveToDest(int client)
{
	TeleportEntity(client, g_vReviveDest[client], NULL_VECTOR, NULL_VECTOR);
	if (GetFeatureStatus(FeatureType_Native, "L4D_WarpToValidPositionIfStuck") == FeatureStatus_Available)
	{
		L4D_WarpToValidPositionIfStuck(client);
	}
	GetClientAbsOrigin(client, g_vReviveLastPos[client]);
}

int GetMultiReviveHealth()
{
	int health = g_cvMultiHealth.IntValue;
	return health > 0 ? health : 1;
}

void ApplyMultiReviveStatus(int client)
{
	// 未倒地 / 未挂边
	SetEntProp(client, Prop_Send, "m_isIncapacitated", 0, 1);
	SetEntProp(client, Prop_Send, "m_isHangingFromLedge", 0, 1);

	// 血量：先清虚血，再设实血（总血量 = 目标值）
	L4D_SetTempHealth(client, 0.0);
	SetEntityHealth(client, GetMultiReviveHealth());
}

// 清掉一次多人复活的全部校正状态与定时器
void ClearMultiReviveState(int client)
{
	if (client < 1 || client > MaxClients)
	{
		return;
	}

	if (g_hReviveTimer[client] != null)
	{
		KillTimer(g_hReviveTimer[client]);
		g_hReviveTimer[client] = null;
	}

	g_iReviveWaitTick[client]		= 0;
	g_iReviveAliveTick[client]		= 0;
	g_iReviveWalkTicks[client]		= 0;
	g_iReviveFixCount[client]		= 0;
	g_fReviveLastTick[client]		= 0.0;
	g_bReviveDestValid[client]		= false;
	g_bReviveAnnounced[client]		= false;
	g_bRevivePlayerWalked[client]	= false;
	g_bReviveFixLocked[client]		= false;
}

// 主武器槽为空时补一把配置里的武器；被武器上限/拾取链拦住时退回 cheat "give"
void EnsurePrimaryWeapon(int client)
{
	if (GetPlayerWeaponSlot(client, 0) != -1)
	{
		return;
	}

	char classname[64];
	g_cvMultiWeapon.GetString(classname, sizeof(classname));
	if (classname[0] == '\0')
	{
		return;
	}

	GivePlayerItem(client, classname);

	if (GetPlayerWeaponSlot(client, 0) != -1)
	{
		return;
	}

	int flags = GetCommandFlags("give");
	SetCommandFlags("give", flags & ~FCVAR_CHEAT);
	FakeClientCommand(client, "give %s", classname);
	SetCommandFlags("give", flags);
}

// =============================
// 回血流程
// =============================
void StartHealing(int client)
{
	// 重复电击（同一客户端再次复活）时，先清掉上一轮
	ClearHealingState(client);

	int maxIncap = GetGameMaxIncap();

	int initialReviveCount = g_cvInitialReviveCount.IntValue;

	// 兜底：该 cvar 的默认值只在 OnPluginStart 快照过一次 survivor_max_incapacitated_count。
	// 插件是由 sm plugins load 在 confogl 配置执行过程中加载的，快照瞬间那个 cvar 可能还是 0，
	// 默认值就被固化成 0 —— 于是下面 "initialReviveCount >= maxIncap" 永不成立，复活后没有黑白。
	// 只要默认值仍由本插件自动维护（管理员没手动改过），就在这里按"当前实时"最大倒地次数补正。
	if (g_bReviveCountDefaultAuto && maxIncap > 0 && initialReviveCount < maxIncap)
	{
		initialReviveCount = maxIncap;
	}

	if (initialReviveCount < 0)
	{
		initialReviveCount = 0;
	}
	if (initialReviveCount > maxIncap)
	{
		initialReviveCount = maxIncap;
	}

	int reviveCountTick = g_cvReviveCountTick.IntValue;

	int reviveCountSet = g_cvReviveCountSet.IntValue;
	if (reviveCountSet < 0)
	{
		reviveCountSet = 0;
	}
	if (reviveCountSet > maxIncap)
	{
		// cvar 要求不能超过最大倒地次数
		reviveCountSet = maxIncap;
	}

	int initialHealth = g_cvInitialHealth.IntValue;
	bool tempType = g_cvInitialHealthType.BoolValue == false;

	if (tempType)
	{
		// 虚血模式：实血固定 1，虚血 = 初始血量 - 1，总血量 = 初始血量
		SetEntityHealth(client, 1);
		float buffer = initialHealth > 1 ? float(initialHealth - 1) : 0.0;
		SetEntPropFloat(client, Prop_Send, "m_healthBuffer", buffer);
		SetEntPropFloat(client, Prop_Send, "m_healthBufferTime", GetGameTime());
	}
	else
	{
		int maxHealth = GetEntProp(client, Prop_Data, "m_iMaxHealth");
		int health = initialHealth;
		if (health > maxHealth)
		{
			health = maxHealth;
		}
		SetEntityHealth(client, health);
		SetEntPropFloat(client, Prop_Send, "m_healthBuffer", 0.0);
		SetEntPropFloat(client, Prop_Send, "m_healthBufferTime", GetGameTime());
	}

	// 倒地次数 + 黑白状态（倒地次数达到最大倒地次数时为黑白）
	// 1.8.2：黑白只做视觉；实际倒地次数在 bw_safe=1 时钳制为 maxIncap-1，避免被伤害到倒地线直接死亡
	bool bThirdStrike = (maxIncap > 0 && initialReviveCount >= maxIncap);
	SetEntProp(client, Prop_Send, "m_currentReviveCount", DefibNetReviveCount(initialReviveCount, maxIncap, bThirdStrike));
	SetEntProp(client, Prop_Send, "m_bIsOnThirdStrike", bThirdStrike ? 1 : 0);
	SetBlackWhiteOutline(client, bThirdStrike);

	if (!g_bHealing[client])
	{
		g_iHealingCount++;
	}
	g_bHealing[client]				= true;
	g_iHealTick[client]				= 0;
	g_iHealTotal[client]			= g_cvHealCount.IntValue;
	g_fHealInterval[client]			= g_cvHealInterval.FloatValue;
	g_iHealAmount[client]			= g_cvHealAmount.IntValue;
	g_bHealTypeTemp[client]			= tempType;
	g_iReviveCountTick[client]		= reviveCountTick;
	g_iReviveCountSet[client]		= reviveCountSet;
	g_bReviveCountApplied[client]	= (reviveCountTick == 0);

	if (g_bReviveCountApplied[client])
	{
		// 0 次回血后立即设置
		bool bSetThirdStrike = (maxIncap > 0 && reviveCountSet >= maxIncap);
		SetEntProp(client, Prop_Send, "m_currentReviveCount", DefibNetReviveCount(reviveCountSet, maxIncap, bSetThirdStrike));
		SetEntProp(client, Prop_Send, "m_bIsOnThirdStrike", bSetThirdStrike ? 1 : 0);
		SetBlackWhiteOutline(client, bSetThirdStrike);
	}

	if (g_iHealTotal[client] <= 0)
	{
		FinishHealing(client);
		return;
	}

	g_hHealTimer[client] = CreateTimer(g_fHealInterval[client], Timer_HealTick, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

void ApplyRealHeal(int client)
{
	int maxHealth = GetEntProp(client, Prop_Data, "m_iMaxHealth");
	int health = GetClientHealth(client) + g_iHealAmount[client];
	if (health > maxHealth)
	{
		health = maxHealth;
	}
	SetEntityHealth(client, health);
}

void ApplyTempHeal(int client)
{
	float now = GetGameTime();
	float buffer = GetEntPropFloat(client, Prop_Send, "m_healthBuffer");

	if (g_cvTempDecay.BoolValue && g_hPillsDecayRate != null)
	{
		float time = GetEntPropFloat(client, Prop_Send, "m_healthBufferTime");
		buffer -= (now - time) * g_hPillsDecayRate.FloatValue;
	}
	if (buffer < 0.0)
	{
		buffer = 0.0;
	}
	// 不流失模式（cvar10=0）：OnGameFrame 已持续冻结衰减计时，
	// 这里直接读取当前实际虚血，只加上本次回血量，不恢复玩家受到的伤害。

	buffer += g_iHealAmount[client];

	SetEntPropFloat(client, Prop_Send, "m_healthBuffer", buffer);
	SetEntPropFloat(client, Prop_Send, "m_healthBufferTime", now);
}

void FinishHealing(int client)
{
	// 回满：去掉黑白，不再回血，虚血恢复自然流失
	SetEntProp(client, Prop_Send, "m_bIsOnThirdStrike", 0);
	SetBlackWhiteOutline(client, false);

	// 1.8.2：移除黑白时必须同步处理倒地次数。
	// 只清 m_bIsOnThirdStrike 会让玩家"看起来恢复了、实际仍是第三次"——下一次倒地直接死亡。
	// 没有用 cvar 指定过倒地次数时，回满视为一次真正治疗，和游戏 TakeHealth 一样清零。
	int maxIncap = GetGameMaxIncap();
	int reviveCount = GetEntProp(client, Prop_Send, "m_currentReviveCount");
	if (!g_bReviveCountApplied[client])
	{
		SetEntProp(client, Prop_Send, "m_currentReviveCount", 0);
	}
	else if (maxIncap > 0 && reviveCount >= maxIncap)
	{
		SetEntProp(client, Prop_Send, "m_currentReviveCount", DefibNetReviveCount(reviveCount, maxIncap, true));
	}

	SetEntPropFloat(client, Prop_Send, "m_healthBufferTime", GetGameTime());
	ClearHealingState(client);
}

void StopHealing(int client)
{
	// 中途打包/倒地：不再给血，虚血恢复自然流失
	SetEntPropFloat(client, Prop_Send, "m_healthBufferTime", GetGameTime());
	ClearHealingState(client);
}

void ClearHealingState(int client)
{
	if (g_bHealing[client] && g_iHealingCount > 0)
	{
		g_iHealingCount--;
	}
	g_bHealing[client]				= false;
	g_iHealTick[client]				= 0;
	g_iHealTotal[client]			= 0;
	g_fHealInterval[client]			= 0.0;
	g_iHealAmount[client]			= 0;
	g_bHealTypeTemp[client]			= false;
	g_iReviveCountTick[client]		= -1;
	g_iReviveCountSet[client]		= 0;
	g_bReviveCountApplied[client]	= false;

	if (g_hHealTimer[client] != null)
	{
		KillTimer(g_hHealTimer[client]);
		g_hHealTimer[client] = null;
	}
}

// =============================
// 起身期间 Spitter 酸液豁免
//
// 窗口 = 除颤器复活瞬间 -> 完全站立：
//   证据1(状态)：起身期间游戏给生还者记 m_iCurrentUseAction = L4D2UseAction_GettingDefibed，
//                起身结束（能重新行动）时清除。
//   证据2(动画)：游戏播放起身动画时发 PLAYERANIMEVENT_DEFIB_START，播放完发 ..._DEFIB_END。
//   两个信号任一仍在，就认为还在起身；两个都结束才取消豁免（避免单一信号异常导致提前漏挡）。
//   兜底：SPIT_IMMUNE_WAIT_MAX 内没等到起身状态、以及 l4d2_tank_defib_spit_immune_max 上限。
// 取消：起身中被特感直接控住 / 倒地 / 死亡 / 换边 / 掉线 / 回合开始。
// =============================
public Action Hook_OnTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	// 只有处于起身豁免窗口的玩家才需要进一步判断
	if (victim < 1 || victim > MaxClients || !g_bSpitImmune[victim])
	{
		return Plugin_Continue;
	}

	if (!IsSpitterDamage(inflictor, attacker, damagetype))
	{
		return Plugin_Continue;
	}

	return Plugin_Handled;
}

bool IsSpitterDamage(int inflictor, int attacker, int damagetype)
{
	// 酸液本体(insect_swarm) 与 吐酸投射物(spitter_projectile)
	if (inflictor > MaxClients && IsValidEdict(inflictor))
	{
		char classname[64];
		GetEdictClassname(inflictor, classname, sizeof(classname));

		if (StrEqual(classname, CLASS_SPIT_GOO, false) || StrEqual(classname, CLASS_SPIT_PROJ, false))
		{
			return true;
		}
	}

	// 兜底：酸液伤害类型 + 攻击者是 Spitter
	if ((damagetype & DMG_TYPE_SPIT) == DMG_TYPE_SPIT
		&& attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker)
		&& GetClientTeam(attacker) == TEAM_INFECTED
		&& GetEntProp(attacker, Prop_Send, "m_zombieClass") == ZC_SPITTER)
	{
		return true;
	}

	return false;
}

public Action L4D_OnDoAnimationEvent(int client, int &event, int &variant_param)
{
	// 本回调每个动画事件都会触发，先做最轻的短路
	if (g_iSpitImmuneCount == 0)
	{
		return Plugin_Continue;
	}

	PlayerAnimEvent_t anim = view_as<PlayerAnimEvent_t>(event);
	if (anim != PLAYERANIMEVENT_DEFIB_START && anim != PLAYERANIMEVENT_DEFIB_END)
	{
		return Plugin_Continue;
	}

	if (client < 1 || client > MaxClients || !g_bSpitImmune[client])
	{
		return Plugin_Continue;
	}

	g_bDefibAnimActive[client] = (anim == PLAYERANIMEVENT_DEFIB_START);
	return Plugin_Continue;
}

void StartSpitImmunity(int client)
{
	if (!g_bSpitImmune[client])
	{
		g_iSpitImmuneCount++;
	}

	g_bSpitImmune[client]		= true;
	g_fSpitImmuneStart[client]	= GetGameTime();
	g_bSpitGetupSeen[client]	= false;
	g_bDefibAnimActive[client]	= false;
}

// 幂等：非豁免状态、非法 client 都直接返回
void ClearSpitImmunity(int client)
{
	if (client < 1 || client > MaxClients || !g_bSpitImmune[client])
	{
		return;
	}

	g_iSpitImmuneCount--;
	g_bSpitImmune[client]		= false;
	g_fSpitImmuneStart[client]	= 0.0;
	g_bSpitGetupSeen[client]	= false;
	g_bDefibAnimActive[client]	= false;
}

void StopAllSpitImmunity()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		ClearSpitImmunity(i);
	}
}

void UpdateSpitImmunity()
{
	float now = GetGameTime();
	float maxDuration = g_cvSpitImmuneMax.FloatValue;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!g_bSpitImmune[i])
		{
			continue;
		}

		// 掉线/换边（死亡由 player_death 清理，复活瞬间可能还判定为死亡，这里不判 IsPlayerAlive）
		if (!IsValidSurvivor(i))
		{
			ClearSpitImmunity(i);
			continue;
		}

		float elapsed = now - g_fSpitImmuneStart[i];

		// 兜底上限：状态异常时不会变成永久豁免
		if (elapsed >= maxDuration)
		{
			ClearSpitImmunity(i);
			continue;
		}

		// 电击到游戏写入起身状态之间的宽限期，不做结束判定
		if (elapsed < SPIT_IMMUNE_GRACE)
		{
			continue;
		}

		bool bGettingUp = (L4D2_GetPlayerUseAction(i) == L4D2UseAction_GettingDefibed)
			|| g_bDefibAnimActive[i];

		if (!g_bSpitGetupSeen[i])
		{
			if (bGettingUp)
			{
				g_bSpitGetupSeen[i] = true;
			}
			else if (elapsed >= SPIT_IMMUNE_WAIT_MAX)
			{
				// 一直没观察到起身状态：按兜底收手
				ClearSpitImmunity(i);
			}
			continue;
		}

		// 起身结束（已经完全站立）
		if (!bGettingUp)
		{
			ClearSpitImmunity(i);
		}
	}
}

// =============================
// 辅助函数
// =============================
int GetGameMaxIncap()
{
	if (g_hGameMaxIncap == null)
	{
		return 0;
	}

	int max = g_hGameMaxIncap.IntValue;
	return max > 0 ? max : 0;
}

bool IsValidSurvivor(int client)
{
	return client > 0
		&& client <= MaxClients
		&& IsClientInGame(client)
		&& GetClientTeam(client) == TEAM_SURVIVOR;
}

bool IsValidLivingSurvivor(int client)
{
	return IsValidSurvivor(client)
		&& IsPlayerAlive(client)
		&& !IsIncapacitated(client);
}

bool IsIncapacitated(int client)
{
	return view_as<bool>(GetEntProp(client, Prop_Send, "m_isIncapacitated", 1))
		|| view_as<bool>(GetEntProp(client, Prop_Send, "m_isHangingFromLedge", 1));
}

bool GetDeathPosFromEvent(Event event, float pos[3])
{
	pos[0] = event.GetFloat("victim_x");
	pos[1] = event.GetFloat("victim_y");
	pos[2] = event.GetFloat("victim_z");

	if (pos[0] == 0.0 && pos[1] == 0.0 && pos[2] == 0.0)
	{
		return false;
	}

	return true;
}

bool GetEntityPosition(int entity, float pos[3])
{
	if (!IsValidEntity(entity))
	{
		return false;
	}

	GetEntPropVector(entity, Prop_Send, "m_vecOrigin", pos);
	return true;
}
