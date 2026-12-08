/**
 * ============================================================================
 *  l4d2_checkpoint_teleport.sp  -  安全屋 / 救援点 自动传送
 * ============================================================================
 *  applemod12v12 (12v12 versus) 定制插件
 *
 *  服主要求（2026-12-03）：
 *    1) 只保留「关底安全屋传送」和「救援点传送」；
 *    2) 其余地图中途传送（机关按钮 / 固定点表集合点 / 团队触发体积）代码全部删除；
 *    3) 被删掉的中途传送不要有任何输出。
 *
 *  1.4.2（2026-12-08，服主贴出 errors_20261208.log）：
 *    现象：每条报错都是同三行，且只在倒计时传送真的送出过人之后出现 ——
 *      [SM] Plugin "...l4d2_checkpoint_teleport.smx" encountered error 23: Native detected error
 *      [SM] Invalid timer handle d9700e9e (error 1) during timer end, ...
 *      [SM] Unable to call function "Timer_SaferoomDoorFix" due to above error(s).
 *
 *    根因：1.4.0/1.4.1 瘦身重写时把 Timer_SaferoomDoorFix 开头的那句
 *      g_hDoorFix = null;  弄丢了（2026-11-27 版是有的，12-03 版起消失）。
 *    一次性 timer 触发后 handle 已由引擎在 OnTimerEnd 回收，而 g_hDoorFix 仍留着
 *    那个失效值；之后 ResetRound() / 下一次 Schedule 里的 delete 会拿失效值去关句柄，
 *    槽号可能已被新 handle 复用 => 关错对象 => 那个 timer 到期时 serial 对不上，
 *    引擎报 error 1（HandleError_Changed，即"已释放并重新分配"）。
 *    按 SourceMod 源码核对：smn_timers.cpp 的 OnTimerEnd 里 FreeHandle 失败才会打这条
 *    "during timer end"；HandleError 枚举里 1 就是 Changed。
 *
 *    修复（只改两处，不动任何行为逻辑）：
 *      1) Timer_SaferoomDoorFix 入口恢复「仅当槽里就是本次 timer 时置空」
 *         （用 == 比较而不是无条件置空，避免把后继 timer 的 handle 抹成孤儿）；
 *      2) ScheduleSaferoomDoorFix 里把「世代号 +1」提到 delete 之前，
 *         并给 delete 加上 null 判断（原来是 delete null 直删）。
 *
 *  1.4.1（2026-12-04，服主反馈"救援点和安全屋的音效和提示没了"）：
 *    1.4.0 把聊天 / HUD / 音效一起删掉了，属于误删 —— 要静默的是**已删除的中途传送**，
 *    安全屋 / 救援点的倒计时音效与提示必须保留。本版按 1.3.2 的话题与文案恢复：
 *      · l4d2_cptele_sound        倒计时期间每秒播放 buttons/blip1.wav
 *      · l4d2_cptele_chat         倒计时开始 / 结束 / 取消的聊天框提示（HUD 不受它影响）
 *      · l4d2_cptele_enter_notice 有生还者进入安全屋 / 救援点区域时的提示
 *    服务端日志（verbose / LogError）仍然不发。
 *
 *  保留的行为
 *  ----------
 *  安全屋（AREA_SAFEROOM）
 *    · 用 FindLastChangelevel() 挑「关底」那颗 info_changelevel / trigger_changelevel
 *      （剔除 spawnflags&2 的回退闸门、map 指向本图的闸门，终局图一律不注册）。
 *    · 存活生还者到达 l4d2_cptele_percent% 后起 l4d2_cptele_time 秒倒计时，
 *      倒计时结束把还没进屋的人传送进去。
 *    · 只有这次倒计时**真的传送了人**，才启动安全屋结算状态机：
 *      让安全门经历一次开启 -> 等开到位 -> 把掉队者补传进屋（最多 3 次）->
 *      关门 + 向 info_changelevel 补发 CheckpointDoorClosed。
 *      这是「人被 TeleportEntity 塞进屋、引擎却不过关」的根因修复：引擎的过关
 *      判定由门的开/关两次状态变化驱动。全程只发标准 Open/Close 输入，
 *      绝不改 spawnflags / lock、不解锁不锁门、不硬换图；终局图不做。
 *    · 开关：l4d2_cptele_saferoom / _saferoom_opendoor / _saferoom_forcedoor。
 *
 *  救援点（AREA_RESCUE）
 *    · 终局图上 m_iEntireTeam == 2 的 trigger_multiple（牺牲结局自动跳过）。
 *    · 救援车到位（finale_vehicle_ready，或逃离阶段已开始）后才参与判定，
 *      倒计时结束把掉队者传到「区域内队友身旁 / 最近 nav 区随机点」。
 *    · l4d2_cptele_rescue_force=1 时额外调用一次 L4D2_SendInRescueVehicle。
 *
 *  公共行为
 *    · 到齐比例 l4d2_cptele_percent（默认 50），倒计时 l4d2_cptele_time（默认 60）。
 *    · l4d2_cptele_reset_on_leave=1 时人数掉回比例以下即取消倒计时。
 *    · 传送前按开关救起挂边生还者（_revive）、解除特感控制（_release_si）；
 *      _remove_infected=1 时清理落点周围 300 HU 的 infected / witch。
 *    · l4d2_cptele_maps 做按图开关（默认 all）。
 *    · 每回合每个区域最多触发一次；换图 / round_start / round_end 全部重置。
 *
 *  本次删除的内容
 *  --------------
 *    · AREA_MECHANISM（锁住的 func_button）、AREA_CHECKPOINT（固定点表）、
 *      AREA_TEAMTRIGGER（非终局 entireteam 触发体积）的侦测、倒计时、传送、
 *      开机关、解锁门等全部代码；
 *    · configs/l4d2_cptele_presets.cfg / l4d2_cptele_legacy.cfg 的读取与解析；
 *    · 全部 LogError / 服务端日志（玩家可见的聊天 / HUD 提示与倒计时音效保留）；
 *    · sm_cptele / sm_cptele_force / sm_cptele_reload 三条只用于回显的命令；
 *    · 对应 cvar：checkpoint_* / mechanism* / mech_* / preset* / legacy* /
 *      verbose / skip_seen（cfg 已同步清理）。
 *
 *  仍保留的 cvar
 *  -------------
 *    l4d2_cptele_enable, _percent, _time, _reset_on_leave, _saferoom, _rescue,
 *    _saferoom_opendoor, _saferoom_forcedoor, _revive, _release_si,
 *    _remove_infected, _rescue_force, _maps, _sound, _chat, _enter_notice, _version。
 *
 *  API 运行期依赖
 *  --------------
 *    left4dhooks 的这些 native 在 include 里是 MarkNativeAsOptional，因此
 *    OnAllPluginsLoaded 里用 GetFeatureStatus 逐个复核。关键 native
 *    （L4D_IsTouchingTrigger / L4D_IsMissionFinalMap）缺失时功能静默停用
 *    —— 本版按要求不产生任何日志。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION          "1.4.2"

#define TEAM_SURVIVOR           2
#define TEAM_INFECTED           3

#define SOUND_COUNTDOWN         "buttons/blip1.wav"

#define MAX_AREAS               32          // 一张图最多同时监控的区域数（安全屋 1 / 救援点若干）
#define MONITOR_INTERVAL        1.0         // 区域监控间隔（秒）
#define INIT_DELAY              3.0         // round_start 后延迟多久侦测实体
#define CANCEL_COOLDOWN         10.0        // 倒计时被取消后，该区域的冷静期
#define INFECTED_CLEAR_RADIUS   300.0       // 清理传送点周围特感的半径
#define ENTER_NOTICE_REPEAT     3.0         // 同一玩家重复「进入」同一区域的播报抑制窗口（秒）

// ---- 安全屋「结算」状态机 ------------------------------------------------
// 过关判定在引擎的 info_changelevel 里，由安全门的「开→关」两次状态变化驱动。
// 倒计时传送是把人 TeleportEntity 塞进屋，门从没被开过、也没人去关 => 引擎永不过关。
#define SAFEROOM_SETTLE_TICK        0.25    // 状态机轮询间隔（秒）
#define SAFEROOM_SETTLE_TIMEOUT     10.0    // 总超时（秒）
#define SAFEROOM_SETTLE_RETRY_MAX   3       // 掉队者最多补传几次（12 人挤一个体积必然有人被挤出）
#define SAFEROOM_SETTLE_RETRY_DELAY 1.0     // 第 N 次补传最早在第 N*该值 秒之后

// 安全门到 info_changelevel 体积中心的最大距离（HU）。
// 与 left4dhooks 里 L4D_GetCheckpointLast 的量级一致（DOOR_RANGE_TOLLERANCE = 2000）。
// 超了说明找到的门不是这间安全屋的 —— 宁可不开门也不能误开别处的门。
#define SAFEROOM_DOOR_MAX_DIST  2000.0

// c6m3_port：这个 m_iEntireTeam==2 的触发器只是「全员在台上就解锁发电机按钮」，
// 不是救援区。原来写在固定点表的 _ignore 段里，表已删除，行为保留。
#define RESCUE_IGNORE_NAMES "generator_elevator_trigger"

// ---------------------------------------------------------------------------
// 区域类型（只保留两类）
// ---------------------------------------------------------------------------
enum
{
	AREA_SAFEROOM = 0,       // 关底安全屋（info_changelevel / trigger_changelevel）
	AREA_RESCUE              // 救援点（终局图上 m_iEntireTeam == 2 的 trigger_multiple）
};

// ---------------------------------------------------------------------------
// ConVar
// ---------------------------------------------------------------------------
ConVar g_cvEnable;
ConVar g_cvPercent;
ConVar g_cvTime;
ConVar g_cvResetOnLeave;
ConVar g_cvSaferoom;
ConVar g_cvSaferoomDoor;
ConVar g_cvSaferoomForceDoor;
ConVar g_cvRescue;
ConVar g_cvRevive;
ConVar g_cvReleaseSi;
ConVar g_cvRemoveInfected;
ConVar g_cvRescueForce;
ConVar g_cvMaps;
ConVar g_cvSound;
ConVar g_cvChat;
ConVar g_cvEnterNotice;

// ---------------------------------------------------------------------------
// 区域数据（用 EntRef 保存，跨帧/跨回调安全）
// ---------------------------------------------------------------------------
int   g_iAreaRef[MAX_AREAS];
int   g_iAreaType[MAX_AREAS];
bool  g_bAreaFired[MAX_AREAS];
float g_fAreaCooldown[MAX_AREAS];
int   g_iAreaCount;

// ---- 生还者「进入集合区域」提示 ----
// g_bAreaPresence[i][c]   上一 tick 该生还者是否在区域 i 内（只抓「不在 -> 在」的跳变）
// g_fAreaEnterAt[i][c]    该玩家上次被播报「进入区域 i」的时刻（抑制边界抖动刷屏）
// g_bAreaNoticePrimed[i]  区域 i 是否已经做过第一次静默登记
bool  g_bAreaPresence[MAX_AREAS][MAXPLAYERS+1];
float g_fAreaEnterAt[MAX_AREAS][MAXPLAYERS+1];
bool  g_bAreaNoticePrimed[MAX_AREAS];

// ---------------------------------------------------------------------------
// 倒计时 / 监控状态
// ---------------------------------------------------------------------------
Handle g_hMonitor;              // 1s 重复监控 timer
Handle g_hCountdown;            // 1s 重复倒计时 timer
bool   g_bCountingDown;
int    g_iSecondsLeft;
int    g_iActiveArea = -1;

bool   g_bMapStarted;
bool   g_bMapEnabled = true;    // l4d2_cptele_maps 地图过滤结果（默认 all = 全开）
bool   g_bLateLoad;
bool   g_bSacrificeFinale;
bool   g_bRescueReady;          // 救援车是否已到位（finale_vehicle_ready）

// ---------------------------------------------------------------------------
// 安全屋结算状态机
// ---------------------------------------------------------------------------
Handle g_hDoorFix;              // 一次性 timer 逐 tick 续命（见 SettleContinue 注释）
int    g_iDoorFixArea = -1;     // 挂起中的区域索引（-1 = 没有挂起）
int    g_iDoorFixRef;           // 挂起中区域实体的 EntRef（防跨回合残影）
int    g_iSettleGen;            // 世代号：收尾/换图时 +1，让在途旧 tick 自己退出
float  g_fSettleDeadline;       // 绝对超时时刻（GetGameTime 口径）
int    g_iSettleRetry;          // 已经补传掉队生还者的次数
float  g_fSettleNextRetry;      // 下次允许补传的时刻
int    g_iSettleOpenTries;      // 已经发过几次 Open
float  g_fSettleNextOpenTry;    // 下次允许重发 Open 的时刻
bool   g_bSettleDoorOpened;     // 门已经历过「开启」（本来就开着也算）
bool   g_bSettleDoorClosed;     // 已经对该门发过 Close
bool   g_bSettleEventFired;     // 已经向 info_changelevel 发过 CheckpointDoorClosed

// ---------------------------------------------------------------------------
// 运行期 native 可用性
// ---------------------------------------------------------------------------
bool g_bNtvTouch;               // L4D_IsTouchingTrigger
bool g_bNtvFinalMap;            // L4D_IsMissionFinalMap
bool g_bNtvEscape;              // L4D_IsFinaleEscapeInProgress
bool g_bNtvNav;                 // L4D_GetNearestNavArea + L4D_FindRandomSpot
bool g_bNtvRevive;              // L4D_ReviveSurvivor
bool g_bNtvWarp;                // L4D_WarpToValidPositionIfStuck
bool g_bNtvDominating;          // L4D2_GetSpecialInfectedDominatingMe
bool g_bNtvRelease;             // 4 个解控 native
bool g_bNtvRescueVehicle;       // L4D2_SendInRescueVehicle
bool g_bNtvLastCp;              // L4D_IsPositionInLastCheckpoint（安全屋选点用）
bool g_bNtvDoorLast;            // L4D_GetCheckpointLast（找末尾安全门用）

bool g_bReady;                  // 关键 native 齐全

public Plugin myinfo =
{
	name        = "L4D2 Checkpoint Teleport",
	author      = "apples1949",
	description = "只保留关底安全屋 / 救援点的集合倒计时传送，全程无任何输出",
	version     = PLUGIN_VERSION,
	url         = ""
};

// ===========================================================================
//  插件生命周期
// ===========================================================================

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 2.");
		return APLRes_SilentFailure;
	}

	g_bLateLoad = late;

	return APLRes_Success;
}

public void OnPluginStart()
{
	g_cvEnable = CreateConVar("l4d2_cptele_enable", "1",
		"1=启用「安全屋 / 救援点倒计时传送」插件。0=完全关闭（不侦测区域、不传送）",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvPercent = CreateConVar("l4d2_cptele_percent", "50",
		"触发倒计时所需的到达比例（%）。所需人数 = 向上取整(该比例 × 当前存活生还者数)。默认 50",
		FCVAR_NOTIFY, true, 1.0, true, 100.0);

	g_cvTime = CreateConVar("l4d2_cptele_time", "60",
		"到达比例达标后的倒计时秒数，倒计时结束时传送未到达的生还者",
		FCVAR_NOTIFY, true, 1.0, true, 600.0);

	g_cvResetOnLeave = CreateConVar("l4d2_cptele_reset_on_leave", "0",
		"0=倒计时开始后即使到达人数掉回比例以下也继续倒计时（默认）。1=掉回比例以下时取消本次倒计时，等人数再次达标后重新开始",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvSound = CreateConVar("l4d2_cptele_sound", "1",
		"1=倒计时期间每秒给全队播放提示音 buttons/blip1.wav。0=静音",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvChat = CreateConVar("l4d2_cptele_chat", "1",
		"1=倒计时开始与结束时在聊天框输出一行提示（HUD 提示不受此开关影响）。0=只留 HUD 提示",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	/* 有生还者「进入」安全屋 / 救援点区域时向所有玩家提示。
	 * 只在「不在 -> 在」那一刻播一次，不会每 tick 刷屏；
	 * 插件自己的传送不算「进入」；倒计时进行期间静音，结束/取消后恢复。 */
	g_cvEnterNotice = CreateConVar("l4d2_cptele_enter_notice", "1",
		"1=有生还者进入安全屋/救援点区域时，向所有玩家在聊天框和屏幕下方提示可触发传送（只在进入那一刻播报；该区域已触发过传送后仍继续提示；插件自己的传送不算进入；倒计时进行期间自动静音，结束后恢复）。0=不播报",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvSaferoom = CreateConVar("l4d2_cptele_saferoom", "1",
		"1=启用关底安全屋（info_changelevel / trigger_changelevel）的集合传送。0=不处理安全屋。注意：本插件永远不会改动安全门本身",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvRescue = CreateConVar("l4d2_cptele_rescue", "1",
		"1=启用救援点（终局图 m_iEntireTeam==2 的 trigger_multiple）的集合传送。0=不处理救援点",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvRevive = CreateConVar("l4d2_cptele_revive", "1",
		"1=传送前自动把挂在边缘（ledge hang）的生还者救起，避免传送到空中摔死。0=不处理",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvReleaseSi = CreateConVar("l4d2_cptele_release_si", "1",
		"1=传送前自动解除特感对生还者的控制（Smoker 拖拽 / Hunter 扑倒 / Jockey 骑乘 / Charger 冲撞与砸击），不杀死特感。0=不处理",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvRemoveInfected = CreateConVar("l4d2_cptele_remove_infected", "0",
		"1=传送结束后清理传送点周围 300 HU 内的 infected / witch。0=不清理（默认）",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvRescueForce = CreateConVar("l4d2_cptele_rescue_force", "0",
		"1=救援点倒计时结束时额外调用一次 L4D2_SendInRescueVehicle（强制叫车）。0=交给游戏自己判定（默认，推荐）",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvSaferoomDoor = CreateConVar("l4d2_cptele_saferoom_opendoor", "1",
		"1=倒计时传送把生还者送进关底安全屋后，若安全门是关着的，对该门发一次标准 Open（等价玩家开门，不改 spawnflags/lock），让引擎的过关判定能起来。0=完全不碰安全门",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvSaferoomForceDoor = CreateConVar("l4d2_cptele_saferoom_forcedoor", "1",
		"1=全员都在安全屋体积内后，把门关回去并向 info_changelevel 补发一次 CheckpointDoorClosed（引擎本来靠门关闭触发换图，传送没人去关门）。0=只做 Open，不补发关门事件",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	// 合并自 alasfourom "L4D Elevator Teleport" 的 l4d_elevator_teleport_maps：
	// 只在列出的地图上工作。默认 all。留空或名字写错 = 本图不启用（宁可不动作，也不误传送）。
	g_cvMaps = CreateConVar("l4d2_cptele_maps", "all",
		"按地图启用：all=所有地图；否则填逗号分隔的地图名（不要空格，例如 c1m1_hotel,c3m1_plankcountry）。留空=不启用",
		FCVAR_NOTIFY);

	// 地图过滤支持中途改（改完立刻按新值生效）
	g_cvMaps.AddChangeHook(OnMapsCvarChanged);

	CreateConVar("l4d2_cptele_version", PLUGIN_VERSION,
		"l4d2_checkpoint_teleport 版本号",
		FCVAR_NOTIFY|FCVAR_DONTRECORD);

	// 本仓库 12v12 插件的惯例：参数由模式 cfg 指定，不自动生成 cfg/sourcemod/*.cfg
	//AutoExecConfig(true, "l4d2_checkpoint_teleport");

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("round_end", Event_RoundEnd, EventHookMode_PostNoCopy);
	HookEvent("finale_vehicle_ready", Event_FinaleVehicleReady, EventHookMode_PostNoCopy);

	ResetRound();
}

public void OnAllPluginsLoaded()
{
	// include 里这些都是 MarkNativeAsOptional，必须运行期复核
	g_bNtvTouch         = NtvAvailable("L4D_IsTouchingTrigger");
	g_bNtvFinalMap      = NtvAvailable("L4D_IsMissionFinalMap");
	g_bNtvEscape        = NtvAvailable("L4D_IsFinaleEscapeInProgress");
	g_bNtvRevive        = NtvAvailable("L4D_ReviveSurvivor");
	g_bNtvWarp          = NtvAvailable("L4D_WarpToValidPositionIfStuck");
	g_bNtvDominating    = NtvAvailable("L4D2_GetSpecialInfectedDominatingMe");
	g_bNtvRescueVehicle = NtvAvailable("L4D2_SendInRescueVehicle");
	g_bNtvLastCp        = NtvAvailable("L4D_IsPositionInLastCheckpoint");
	g_bNtvDoorLast      = NtvAvailable("L4D_GetCheckpointLast");

	g_bNtvNav = NtvAvailable("L4D_GetNearestNavArea") && NtvAvailable("L4D_FindRandomSpot");

	g_bNtvRelease = NtvAvailable("L4D_Smoker_ReleaseVictim")
	             && NtvAvailable("L4D_Hunter_ReleaseVictim")
	             && NtvAvailable("L4D2_Jockey_EndRide")
	             && NtvAvailable("L4D2_Charger_EndCarry")
	             && NtvAvailable("L4D2_Charger_EndPummel");

	// 关键：没有 IsTouchingTrigger 就无法判定安全屋 / 救援点
	g_bReady = g_bNtvTouch && g_bNtvFinalMap;
}

public void OnMapStart()
{
	g_bMapStarted = true;
	g_bSacrificeFinale = false;

	// 地图过滤必须在任何侦测 / 登记之前算出来（l4d2_cptele_maps）
	ApplyMapFilter();

	PrecacheSound(SOUND_COUNTDOWN, true);

	ResetRound();

	// 插件晚加载（sm plugins load / 换图后手动加载）：此时本图的
	// round_start 早就过去了，不会再有事件，必须立刻补一次侦测，
	// 否则本回合完全不起作用。
	if (g_bLateLoad)
	{
		g_bLateLoad = false;
		CreateTimer(1.0, Timer_InitAreas, 0, TIMER_FLAG_NO_MAPCHANGE);
	}
}

public void OnMapEnd()
{
	ResetRound();
	g_bMapStarted = false;
	g_bSacrificeFinale = false;
}

// ===========================================================================
//  回合事件
// ===========================================================================

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	ResetRound();

	// 延迟侦测：等实体与 nav 稳定
	CreateTimer(INIT_DELAY, Timer_InitAreas, 0, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	ResetRound();
}

/**
 * 救援车到位。在此之前「救援点」不参与判定：
 * 终局战斗期间救援车触发器就在地图上，但那时候它没有任何意义，
 * 提前触发只会把正在打坦克的生还者直接传走。
 */
public void Event_FinaleVehicleReady(Event event, const char[] name, bool dontBroadcast)
{
	g_bRescueReady = true;
}

// ===========================================================================
//  区域侦测
// ===========================================================================

public Action Timer_InitAreas(Handle timer)
{
	if (!g_bMapStarted || !g_bMapEnabled || !g_bReady || !g_cvEnable.BoolValue)
	{
		return Plugin_Stop;
	}

	DetectAreas();

	// 监控 timer 必须无条件启动：终局救援图可能一个安全屋区域都没有。
	EnsureMonitor();

	return Plugin_Stop;
}

/** 幂等地确保监控 timer 在跑。 */
void EnsureMonitor()
{
	if (g_hMonitor != null)
	{
		return;
	}

	g_hMonitor = CreateTimer(MONITOR_INTERVAL, Timer_Monitor, 0,
		TIMER_REPEAT|TIMER_FLAG_NO_MAPCHANGE);
}

void DetectAreas()
{
	// 只追加、不清空。整份列表由 ResetRound() / OnMapEnd 统一重置。
	g_bSacrificeFinale = false;

	// ---- 1) 关底安全屋 --------------------------------------------------
	// 用 FindLastChangelevel() 挑**关底**那个 changelevel，不能只取第一个 ——
	// 有多张官方图的第一个 changelevel 是「往回走」的回退触发（spawnflags&2）。
	if (g_cvSaferoom.BoolValue)
	{
		int entity = FindLastChangelevel();

		if (entity != -1)
		{
			AddArea(entity, AREA_SAFEROOM);
		}
	}

	// ---- 2) 救援点 ------------------------------------------------------
	if (g_cvRescue.BoolValue && g_bNtvFinalMap && L4D_IsMissionFinalMap())
	{
		// 牺牲结局（c8m3 之类）没有救援车，直接跳过
		int finale = FindEntityByClassname(-1, "trigger_finale");

		if (finale != -1)
		{
			// m_bIsSacrificeFinale 是 (1 Bytes) 字段，必须显式传 size=1，
			// 否则会按默认 4 字节越界读取，把相邻字段的位读进来
			g_bSacrificeFinale = view_as<bool>(
				GetEntProp(finale, Prop_Data, "m_bIsSacrificeFinale", 1));
		}

		if (!g_bSacrificeFinale)
		{
			int entity = -1;

			while ((entity = FindEntityByClassname(entity, "trigger_multiple")) != -1)
			{
				if (GetEntProp(entity, Prop_Data, "m_iEntireTeam") != TEAM_SURVIVOR)
				{
					continue;
				}

				// _ignore 名单里的体积不当救援区（c6m3 的 generator_elevator_trigger
				// 只是"全员在台上就解锁按钮"，当成救援区会在逃离刚开始时抢先起倒计时）
				if (IsNameInList(entity, RESCUE_IGNORE_NAMES))
				{
					continue;
				}

				AddArea(entity, AREA_RESCUE);
			}
		}
	}
}

/**
 * 登记一个区域。返回新区域的索引，重复或已满返回 -1。
 */
int AddArea(int entity, int type)
{
	if (!IsValidEntity(entity))
	{
		return -1;
	}

	if (g_iAreaCount >= MAX_AREAS)
	{
		return -1;
	}

	int ref = EntIndexToEntRef(entity);

	for (int i = 0; i < g_iAreaCount; i++)
	{
		if (g_iAreaRef[i] == ref)
		{
			return -1;
		}
	}

	int index = g_iAreaCount;

	g_iAreaRef[index] = ref;
	g_iAreaType[index] = type;
	g_bAreaFired[index] = false;
	g_fAreaCooldown[index] = 0.0;

	g_iAreaCount++;

	return index;
}

/**
 * 把 EntRef 解析成当前有效的实体索引，失效返回 -1。
 */
int GetAreaEntity(int index)
{
	int ref = g_iAreaRef[index];

	if (ref == 0)
	{
		return -1;
	}

	int entity = EntRefToEntIndex(ref);

	if (entity <= 0 || entity == INVALID_ENT_REFERENCE || !IsValidEntity(entity))
	{
		return -1;
	}

	return entity;
}

// ===========================================================================
//  监控 + 倒计时
// ===========================================================================

public Action Timer_Monitor(Handle timer)
{
	if (!g_bMapStarted)
	{
		g_hMonitor = null;
		return Plugin_Stop;
	}

	if (!g_bReady || !g_cvEnable.BoolValue || !g_bMapEnabled)
	{
		return Plugin_Continue;
	}

	if (g_iAreaCount == 0)
	{
		return Plugin_Continue;
	}

	// 逃离阶段的判定只算一次，提示与倒计时共用
	bool bEscape = g_bNtvEscape && L4D_IsFinaleEscapeInProgress();

	/* 进入提示必须在倒计时期间也每秒跑（那时静默不播报，但仍要更新
	 * 「谁在区域内」的状态）—— 否则倒计时一结束就会把整段期间的进入
	 * 当成一次集体跳变、一次性刷屏。 */
	UpdateEnterNotices(bEscape);

	// 倒计时期间由倒计时 timer 负责起倒计时，这里不重复判
	if (g_bCountingDown)
	{
		return Plugin_Continue;
	}

	// 已经在逃离阶段：安全屋没必要再集合。
	// 但救援点正是「逃离阶段车辆到位后」才需要把掉队的传过去，
	// 所以这一条只对非救援区域生效（在下面的循环里逐区域判断）。
	int total = CountAliveSurvivors();

	if (total <= 0)
	{
		return Plugin_Continue;
	}

	for (int i = 0; i < g_iAreaCount; i++)
	{
		if (g_bAreaFired[i])
		{
			continue;
		}

		if (GetGameTime() < g_fAreaCooldown[i])
		{
			continue;
		}

		if (GetAreaEntity(i) == -1)
		{
			continue;
		}

		if (g_iAreaType[i] == AREA_RESCUE)
		{
			// 救援车到位之前，终局战斗里那座区域的触发器没有任何意义，
			// 提前触发会把正在打坦克的人直接传走。
			// bEscape 兜底：插件晚加载 / 漏接 finale_vehicle_ready 时，
			// 「逃离阶段已开始」本身就说明救援车已经到位了。
			if (!g_bRescueReady && !bEscape)
			{
				continue;
			}
		}
		else if (bEscape)
		{
			continue;
		}

		int reached = CountArrivedSurvivors(i);
		int need = RequiredCount(total);

		if (reached >= need && StartCountdown(i, reached, total, need))
		{
			break;
		}
	}

	return Plugin_Continue;
}

bool StartCountdown(int index, int reached, int total, int need)
{
	if (g_bCountingDown)
	{
		return false;
	}

	int seconds = g_cvTime.IntValue;

	if (seconds <= 0)
	{
		return false;
	}

	g_bCountingDown = true;
	g_iActiveArea = index;
	g_iSecondsLeft = seconds;

	// ---- 首播：聊天 + HUD + 提示音 ----
	char sTypeName[32];
	GetAreaTypeName(g_iAreaType[index], sTypeName, sizeof(sTypeName));

	if (g_cvChat.BoolValue)
	{
		PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
			reached, total, sTypeName, need);
		PrintToChatAll("\x05[集合点]\x01 %d 秒后把未进入%s的生还者传送进来。", seconds, sTypeName);
	}

	char sHint[192];
	Format(sHint, sizeof(sHint), "%d 秒后把未进入%s的生还者传送进来", seconds, sTypeName);
	PrintHintTextToAll("%s", sHint);

	if (g_cvSound.BoolValue)
	{
		EmitCountdownSound();
	}

	delete g_hCountdown;
	g_hCountdown = CreateTimer(1.0, Timer_Countdown, 0,
		TIMER_REPEAT|TIMER_FLAG_NO_MAPCHANGE);

	return true;
}

public Action Timer_Countdown(Handle timer)
{
	if (!g_bCountingDown)
	{
		g_hCountdown = null;
		return Plugin_Stop;
	}

	int index = g_iActiveArea;

	if (index < 0 || index >= g_iAreaCount)
	{
		CancelCountdown(-1);
		g_hCountdown = null;
		return Plugin_Stop;
	}

	// 倒计时期间被关掉（总开关 / 地图过滤）：停掉，不要事后传送
	if (!g_bMapEnabled || !g_cvEnable.BoolValue)
	{
		CancelCountdown(index);
		g_hCountdown = null;
		return Plugin_Stop;
	}

	// 掉回比例以下的处理策略
	if (g_cvResetOnLeave.BoolValue)
	{
		int total = CountAliveSurvivors();
		int need = RequiredCount(total);
		int reached = CountArrivedSurvivors(index);

		if (total <= 0 || reached < need)
		{
			if (g_cvChat.BoolValue)
			{
				PrintToChatAll("\x05[集合点]\x01 到场人数降到 %d/%d（需要 %d 名），倒计时取消。",
					reached, total, need);
			}

			PrintHintTextToAll("到场人数不足，倒计时取消");

			CancelCountdown(index);
			g_hCountdown = null;
			return Plugin_Stop;
		}
	}

	// 先递减再判断，保证总时长精确等于 l4d2_cptele_time 秒数
	g_iSecondsLeft--;

	if (g_iSecondsLeft <= 0)
	{
		FinishCountdown(index);
		g_hCountdown = null;
		return Plugin_Stop;
	}

	// ---- 每秒 HUD 倒计时 + 提示音 ----
	char sTypeName[32];
	GetAreaTypeName(g_iAreaType[index], sTypeName, sizeof(sTypeName));

	char sHint[192];
	Format(sHint, sizeof(sHint), "%d 秒后把未进入%s的生还者传送进来", g_iSecondsLeft, sTypeName);
	PrintHintTextToAll("%s", sHint);

	if (g_cvSound.BoolValue)
	{
		EmitCountdownSound();
	}

	return Plugin_Continue;
}

void CancelCountdown(int index)
{
	g_bCountingDown = false;
	g_iSecondsLeft = 0;
	g_iActiveArea = -1;

	if (index >= 0 && index < g_iAreaCount)
	{
		g_fAreaCooldown[index] = GetGameTime() + CANCEL_COOLDOWN;

		// 倒计时期间提示是静默的，这里按此刻真实情况对齐一次，
		// 免得恢复播报后的第一条 tick 把整段期间的进入当成集体跳变补播。
		SyncEnterNoticePresence(index);
	}
}

void FinishCountdown(int index)
{
	g_bCountingDown = false;
	g_iSecondsLeft = 0;
	g_iActiveArea = -1;
	g_bAreaFired[index] = true;

	/* 倒计时期间进入提示是静默的。这里**先**按此刻真实情况对齐一次，
	 * 再开始传送 —— 传送进区域的那些人随后由 SuppressEnterNoticeForTeleport 逐个登记。
	 * 两边配合的结果：倒计时结束这一刻不会冒出"集体进入"的假提示。 */
	SyncEnterNoticePresence(index);

	int type = g_iAreaType[index];

	float vDest[3];

	bool bHasDest = GetAreaDestination(index, vDest);
	int moved = 0;

	if (bHasDest)
	{
		// 所有不在区域内的存活生还者一律正常传送
		moved = TeleportStragglersToArea(index, vDest);
	}

	// ---- 救援点 / 安全屋：依赖"这次到底传没传人" ----------------------
	if (type == AREA_RESCUE && g_cvRescueForce.BoolValue && g_bNtvRescueVehicle)
	{
		// 默认关闭：救援车人齐由游戏自己触发
		L4D2_SendInRescueVehicle();
	}
	else if (type == AREA_SAFEROOM)
	{
		// 安全屋不做"硬换图"，但要给引擎补上它需要的「门开关两次状态变化」。
		// 只在这次倒计时**真的传送了人**时才启动（moved > 0）。
		if (moved > 0)
		{
			ScheduleSaferoomDoorFix(index);
		}
	}

	if (g_cvRemoveInfected.BoolValue && bHasDest)
	{
		RemoveInfectedAround(vDest);
	}

	// ---- 收尾播报 ----
	char sTypeName[32];
	GetAreaTypeName(type, sTypeName, sizeof(sTypeName));

	char sMsg[192];

	if (moved > 0)
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 倒计时结束，已把 %d 名生还者传送到%s。", moved, sTypeName);
		}

		Format(sMsg, sizeof(sMsg), "已把 %d 名生还者传送到%s", moved, sTypeName);
	}
	else
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 倒计时结束，全员已进入%s，无需传送。", sTypeName);
		}

		Format(sMsg, sizeof(sMsg), "全员已进入%s，无需传送", sTypeName);
	}

	PrintHintTextToAll("%s", sMsg);
}

// ===========================================================================
//  计数
// ===========================================================================

stock bool IsAliveSurvivor(int client)
{
	return IsClientInGame(client)
	    && GetClientTeam(client) == TEAM_SURVIVOR
	    && IsPlayerAlive(client);
}

int CountAliveSurvivors()
{
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsAliveSurvivor(i))
		{
			count++;
		}
	}

	return count;
}

int CountArrivedSurvivors(int index)
{
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsAliveSurvivor(i) && IsClientInArea(i, index))
		{
			count++;
		}
	}

	return count;
}

int RequiredCount(int total)
{
	if (total <= 0)
	{
		return 1;
	}

	int need = RoundToCeil(float(g_cvPercent.IntValue) / 100.0 * float(total));

	if (need < 1)
	{
		need = 1;
	}

	if (need > total)
	{
		need = total;
	}

	return need;
}

bool IsClientInArea(int client, int index)
{
	int entity = GetAreaEntity(index);

	if (entity == -1 || !g_bNtvTouch)
	{
		return false;
	}

	return L4D_IsTouchingTrigger(entity, client);
}

// ===========================================================================
//  进入区域提示 / 倒计时提示音
// ===========================================================================

/** 区域类型的中文名（提示文案用）。 */
stock void GetAreaTypeName(int type, char[] sName, int iLen)
{
	switch (type)
	{
		case AREA_SAFEROOM: strcopy(sName, iLen, "安全屋");
		case AREA_RESCUE:   strcopy(sName, iLen, "救援点");
		default:            strcopy(sName, iLen, "集合点");
	}
}

/**
 * 播放倒计时提示音。
 *
 * 逐个客户端调用 EmitSoundToClient，而不是 EmitSoundToAll(…, SOUND_FROM_PLAYER …)：
 * SOUND_FROM_PLAYER(-2) 语义是「以接收者自身为发声实体」，只有单客户端调用时
 * 才能被正确解析。
 */
stock void EmitCountdownSound()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i))
		{
			continue;
		}

		EmitSoundToClient(i, SOUND_COUNTDOWN, SOUND_FROM_PLAYER, SNDCHAN_STATIC,
			SNDLEVEL_NORMAL, SND_NOFLAGS, SNDVOL_NORMAL, SNDPITCH_NORMAL);
	}
}

/** 播报「有生还者进入集合区域」：聊天框 + 屏幕下方居中提示。 */
void AnnounceAreaEnter(int index, int reached, int total)
{
	int type = g_iAreaType[index];
	int need = RequiredCount(total);

	char sName[32];
	char sMsg[192];

	GetAreaTypeName(type, sName, sizeof(sName));

	bool bFired = g_bAreaFired[index];

	if (bFired)
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（本回合已触发过传送）",
				reached, total, sName);
		}

		Format(sMsg, sizeof(sMsg), "[集合点] %d/%d 名生还者已进入%s（本回合已触发过传送）",
			reached, total, sName);
	}
	else
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
				reached, total, sName, need);
		}

		Format(sMsg, sizeof(sMsg), "[集合点] %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
			reached, total, sName, need);
	}

	PrintHintTextToAll("%s", sMsg);
}

/**
 * 每秒检查各区域的「进入」跳变并播报。规则：
 *   1) 只在「上一 tick 不在 -> 这一 tick 在」那一刻播一次；
 *   2) 倒计时期间完全静音，但仍每秒更新在场状态（否则结束后会补播一整段）；
 *   3) 区域第一次参与判定时只静默登记；
 *   4) 逃离阶段不提示安全屋；救援车没到位前不提示救援点；
 *   5) 同一玩家 ENTER_NOTICE_REPEAT 秒内重复进入同一区域不重复播报。
 */
void UpdateEnterNotices(bool bEscape)
{
	if (!g_cvEnterNotice.BoolValue || g_iAreaCount == 0)
	{
		return;
	}

	int total = CountAliveSurvivors();

	if (total <= 0)
	{
		return;
	}

	float fNow = GetGameTime();

	for (int i = 0; i < g_iAreaCount; i++)
	{
		// 只有「区域实体已经消失」才静默；已触发过传送的区域照常播报。
		bool bQuiet = g_bCountingDown || GetAreaEntity(i) == -1;

		if (!bQuiet)
		{
			if (g_iAreaType[i] == AREA_RESCUE)
			{
				bQuiet = (!g_bRescueReady && !bEscape);
			}
			else
			{
				bQuiet = bEscape;
			}
		}

		// 区域第一次参与判定：此刻已在区域内的人属于「侦测前就在场」，只静默登记
		if (!g_bAreaNoticePrimed[i])
		{
			g_bAreaNoticePrimed[i] = true;
			bQuiet = true;
		}

		int reached = 0;
		int announced = 0;

		for (int c = 1; c <= MaxClients; c++)
		{
			bool bIn = IsAliveSurvivor(c) && IsClientInArea(c, i);

			if (bIn)
			{
				reached++;
			}

			if (!bIn)
			{
				g_bAreaPresence[i][c] = false;
				continue;
			}

			if (g_bAreaPresence[i][c])
			{
				continue;
			}

			g_bAreaPresence[i][c] = true;

			if (bQuiet)
			{
				continue;
			}

			// 边界抖动抑制：同一玩家短时间内重复「进入」同一区域不重复播报
			if (fNow - g_fAreaEnterAt[i][c] < ENTER_NOTICE_REPEAT)
			{
				continue;
			}

			g_fAreaEnterAt[i][c] = fNow;
			announced++;
		}

		if (announced > 0)
		{
			AnnounceAreaEnter(i, reached, total);
		}
	}
}

/**
 * 插件自己把人传送进区域时，预先登记成「已经在里面」，
 * 这样下一秒的侦测不会把它当成「走进来」再补一条提示。
 * 万一落点其实在判定体积外，下一秒的侦测会把 presence 自动修正回 false，
 * 玩家之后自己走进来仍然照常播报 —— 这里只是「这一次不算走进来」。
 */
void SuppressEnterNoticeForTeleport(int index, int client)
{
	if (index < 0 || index >= MAX_AREAS)
	{
		return;
	}

	if (client <= 0 || client > MaxClients)
	{
		return;
	}

	g_bAreaPresence[index][client] = true;
	g_fAreaEnterAt[index][client] = GetGameTime();
}

/**
 * 把某个区域的「进入提示」在场状态按此刻真实情况同步一次。
 * 用于倒计时结束 / 取消的那一刻，避免结束后第一条 tick 补播整段期间的进入。
 */
void SyncEnterNoticePresence(int index)
{
	if (index < 0 || index >= MAX_AREAS)
	{
		return;
	}

	float fNow = GetGameTime();

	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsAliveSurvivor(c))
		{
			continue;
		}

		if (IsClientInArea(c, index))
		{
			g_bAreaPresence[index][c] = true;
			g_fAreaEnterAt[index][c] = fNow;
		}
		else
		{
			g_bAreaPresence[index][c] = false;
		}
	}
}

// ===========================================================================
//  传送
// ===========================================================================

/**
 * 取传送落点：
 *   1) 已经站在区域内的存活生还者位置（一定可以站立）；
 *   2) 否则取区域实体中心 -> 最近 nav area 的随机点；
 *   3) 都失败则退化为区域中心本身。
 */
bool GetAreaDestination(int index, float vDest[3])
{
	int candidates[MAXPLAYERS];
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsAliveSurvivor(i) && IsClientInArea(i, index))
		{
			candidates[count++] = i;
		}
	}

	// ---- 1) 已经站在区域内的生还者位置（最可靠） -------------------------
	if (count > 0)
	{
		int pick = candidates[GetRandomInt(0, count - 1)];
		GetClientAbsOrigin(pick, vDest);

		// 轻微抖动，避免整队叠在一个点上互相挤
		vDest[0] += GetRandomFloat(-24.0, 24.0);
		vDest[1] += GetRandomFloat(-24.0, 24.0);

		return true;
	}

	int entity = GetAreaEntity(index);

	if (entity == -1)
	{
		return false;
	}

	// ---- 2) 区域原点 -> 最近 nav area 的随机点 ---------------------------
	float vOrigin[3];

	GetEntityCenter(entity, vOrigin);

	if (g_bNtvNav)
	{
		int nav = view_as<int>(L4D_GetNearestNavArea(vOrigin, 1000.0, true));

		if (nav)
		{
			L4D_FindRandomSpot(nav, vDest);

			if (vDest[0] != 0.0 || vDest[1] != 0.0 || vDest[2] != 0.0)
			{
				return true;
			}
		}
	}

	// ---- 3) 兜底：直接站在区域原点 ---------------------------------------
	CopyVec(vOrigin, vDest);

	return true;
}

/**
 * 把仍在区域外的存活生还者传送到 vDest。
 * @return 实际传送人数
 */
int TeleportStragglersToArea(int index, const float vDest[3])
{
	int moved = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsAliveSurvivor(i))
		{
			continue;
		}

		if (IsClientInArea(i, index))
		{
			continue;
		}

		float vClientDest[3];

		CopyVec(vDest, vClientDest);
		vClientDest[0] += GetRandomFloat(-24.0, 24.0);
		vClientDest[1] += GetRandomFloat(-24.0, 24.0);

		TeleportSurvivor(i, vClientDest);

		// 插件自己传进来的人不算「走进来」，避免紧跟倒计时结束提示再刷一条
		SuppressEnterNoticeForTeleport(index, i);

		moved++;
	}

	return moved;
}

void TeleportSurvivor(int client, const float vDest[3])
{
	if (g_cvReleaseSi.BoolValue)
	{
		ReleaseDominated(client);
	}

	if (g_cvRevive.BoolValue && g_bNtvRevive && L4D_IsPlayerHangingFromLedge(client))
	{
		L4D_ReviveSurvivor(client);
	}

	// 解冻 + 缩小碰撞体积，避免传送进天花板 / 卡在几何体里
	SetEntityMoveType(client, MOVETYPE_WALK);
	SetEntityFlags(client, GetEntityFlags(client) & ~FL_FROZEN);
	SetEntProp(client, Prop_Send, "m_bDucked", 1);
	SetEntityFlags(client, GetEntityFlags(client) | FL_DUCKING);

	TeleportEntity(client, vDest, NULL_VECTOR, NULL_VECTOR);

	if (g_bNtvWarp)
	{
		L4D_WarpToValidPositionIfStuck(client);
	}
}

/**
 * 解除特感对生还者的控制。不杀死任何玩家。
 */
void ReleaseDominated(int client)
{
	if (!g_bNtvDominating || !g_bNtvRelease)
	{
		return;
	}

	int attacker = L4D2_GetSpecialInfectedDominatingMe(client);

	if (attacker < 1 || attacker > MaxClients)
	{
		return;
	}

	if (!IsClientInGame(attacker) || GetClientTeam(attacker) != TEAM_INFECTED)
	{
		return;
	}

	if (GetEntProp(attacker, Prop_Send, "m_tongueVictim") > 0)
	{
		L4D_Smoker_ReleaseVictim(client, attacker);
	}
	else if (GetEntProp(attacker, Prop_Send, "m_pounceVictim") > 0)
	{
		L4D_Hunter_ReleaseVictim(client, attacker);
	}
	else if (GetEntProp(attacker, Prop_Send, "m_jockeyVictim") > 0)
	{
		L4D2_Jockey_EndRide(client, attacker);
	}
	else if (GetEntProp(attacker, Prop_Send, "m_carryVictim") > 0)
	{
		L4D2_Charger_EndCarry(client, attacker);
	}
	else if (GetEntProp(attacker, Prop_Send, "m_pummelVictim") > 0)
	{
		L4D2_Charger_EndPummel(client, attacker);
	}
}

void RemoveInfectedAround(const float vPos[3])
{
	float vEnt[3];
	int maxEntities = GetMaxEntities();

	for (int i = MaxClients + 1; i < maxEntities; i++)
	{
		if (!IsValidEntity(i))
		{
			continue;
		}

		char sClass[64];

		if (!GetEntityClassname(i, sClass, sizeof(sClass)))
		{
			continue;
		}

		if (!StrEqual(sClass, "infected") && !StrEqual(sClass, "witch"))
		{
			continue;
		}

		GetEntPropVector(i, Prop_Send, "m_vecOrigin", vEnt);

		if (GetVectorDistance(vEnt, vPos) <= INFECTED_CLEAR_RADIUS)
		{
			RemoveEntity(i);
		}
	}
}

// ===========================================================================
//  安全屋：选点 / 结算状态机
// ===========================================================================

/**
 * 找出「关底」那一个 changelevel 实体（作为安全屋区域）。
 *
 * 为什么不能只取第一个（实测会错 7 张官方图）：
 *   遍历全部官方图 BSP 的实体 lump，以下图的**第一个** changelevel 是
 *   「往回走」的回退触发（spawnflags & 2，map 指上一张图 / 本图自己）：
 *     c2m4_barns / c2m5_concert / c3m2_swamp / c3m3_shantytown /
 *     c5m3_cemetery / c5m5_bridge / c6m3_port
 *   取第一个会让「安全屋区域」指到开局那间屋：开局全员本来就在里面
 *   -> 计数立刻达标 -> 倒计时被立刻结束 -> 关底安全屋传送静默失效。
 *
 * 选择顺序（每一步都有实测依据，有唯一解就早退，绝不靠猜）：
 *   1) 只保留 spawnflags & 2 == 0 的候选（剔掉"往回走"的）；
 *      一个都不剩时，只在"确实存在指向别的图"的候选时才兜底，
 *      否则判定本图没有关底安全屋（返回 -1，终局图走 trigger_finale）。
 *   2) 用 m_mapName 再筛：关底那个指向"下一张图"。
 *   3) 用 nav 的「最后一个检查点」判中心点（L4D_IsPositionInLastCheckpoint）。
 *   4) 用「离最后一个安全门最近」（L4D_GetCheckpointLast，2000 HU 内）。
 *   5) 全不成立才回落到第一个。
 */
int FindLastChangelevel()
{
	/* 根本守卫：**终局图一律没有关底安全屋**。
	 *
	 * 终局图（c1m4_atrium / c2m5_concert / c3m4_plantation / c4m5_milltown_escape /
	 * c5m5_bridge / c6m3_port / c7m3_port / c8m5_rooftop）的过关走 trigger_finale
	 * 的逃生流程，不是 info_changelevel。这些图上残留的 changelevel 全是
	 * 「往回走到上一关」的闸门（实测 c2m5_concert 唯一那条是 spawnflags=2、
	 * map=c2m4_barns；c3m4 / c4m5 唯一那条 map 指向自己）。
	 * 把它们注册成 AREA_SAFEROOM 只会产生两个坏结果：起一次无意义的倒计时、
	 * 把掉队者传回那个闸门。
	 */
	if (g_bNtvFinalMap && L4D_IsMissionFinalMap())
	{
		return -1;
	}

	int aCand[16];
	int iCand = 0;
	int entity = -1;

	while ((entity = FindEntityByClassname(entity, "info_changelevel")) != -1)
	{
		if (iCand < sizeof(aCand))
		{
			aCand[iCand++] = entity;
		}
	}

	// 没有 info_changelevel 才回落到老的 trigger_changelevel
	if (iCand == 0)
	{
		entity = -1;

		while ((entity = FindEntityByClassname(entity, "trigger_changelevel")) != -1)
		{
			if (iCand < sizeof(aCand))
			{
				aCand[iCand++] = entity;
			}
		}
	}

	if (iCand <= 0)
	{
		return -1;
	}

	// ---- 1) 剔掉"往回走"的候选（spawnflags & 2）--------------------------
	int aPool[16];
	int iPool = 0;

	for (int i = 0; i < iCand; i++)
	{
		if ((GetEntProp(aCand[i], Prop_Data, "m_spawnflags") & 2) == 0)
		{
			aPool[iPool++] = aCand[i];
		}
	}

	/* 再剔掉"目标图 == 本图"的候选。
	 * 实测 c3m4_plantation / c4m5_milltown_escape 这两张终局图各只有 1 个
	 * trigger_changelevel，spawnflags=0 但 map 指向**自己**，那是"往回走回上一段"
	 * 的闸门，不是关底安全屋。不剔掉它就会在终局图注册一个假安全屋，
	 * 起无意义的倒计时并把掉队者传回那个闸门。
	 * 只有在"确实存在指向别的图的候选"时才做这个收窄，避免 m_mapName 读不到
	 * （老引擎 / 三方图）时把候选全清空。 */
	{
		char sCurMap[64];
		GetCurrentMap(sCurMap, sizeof(sCurMap));

		int aForward[16];
		int iForward = 0;
		int iReadable = 0;   // 成功读到目标图名的候选数

		for (int i = 0; i < iPool; i++)
		{
			char sTgt[64];
			sTgt[0] = '\0';

			if (!HasEntProp(aPool[i], Prop_Data, "m_mapName"))
			{
				continue;
			}

			if (GetEntPropString(aPool[i], Prop_Data, "m_mapName", sTgt, sizeof(sTgt)) <= 0)
			{
				continue;
			}

			if (sTgt[0] != '\0')
			{
				iReadable++;
			}

			// 指向自己 / 空的都算"往回走"
			if (sTgt[0] == '\0' || StrEqual(sTgt, sCurMap, false))
			{
				continue;
			}

			aForward[iForward++] = aPool[i];
		}

		// 只有找到了"指向别的图"的候选，才用它替换候选集
		if (iForward > 0)
		{
			iPool = iForward;

			for (int i = 0; i < iForward; i++)
			{
				aPool[i] = aForward[i];
			}
		}
		else if (iReadable > 0)
		{
			/* 一个"指向别的图"的都没有，但确实读到过目标图名（iReadable > 0），
			 * 说明本图全部 changelevel 都是"往回走 / 指向自己"的闸门
			 *   c3m4_plantation        唯一 trigger_changelevel map=c3m4_plantation（自己）
			 *   c4m5_milltown_escape   唯一 trigger_changelevel map=c4m5_milltown_escape（自己）
			 * 这两张都是终局图（有 trigger_finale），本来就没有"关底安全屋"。
			 * 判成 -1，不注册 AREA_SAFEROOM —— 否则会给掉队者起倒计时、把他们
			 * 传回那个"往回走"的闸门。
			 * 若一条目标图名都读不到（iReadable == 0，老引擎 / 三方图），
			 * 则**不动**候选集，保持原来的兜底行为。 */
			return -1;
		}
	}

	if (iPool <= 0)
	{
		// 全被标成"往回走"：只有确实存在指向别的图的候选才兜底。
		char sCur[64];
		GetCurrentMap(sCur, sizeof(sCur));

		for (int i = 0; i < iCand; i++)
		{
			if (!HasEntProp(aCand[i], Prop_Data, "m_mapName"))
			{
				continue;
			}

			char sTgt[64];

			if (GetEntPropString(aCand[i], Prop_Data, "m_mapName", sTgt, sizeof(sTgt)) <= 0)
			{
				continue;
			}

			// 指向自己 / 空的都是「往回走」的回退项，不算关底
			if (sTgt[0] == '\0' || StrEqual(sTgt, sCur, false))
			{
				continue;
			}

			aPool[iPool++] = aCand[i];
		}

		if (iPool <= 0)
		{
			// 返回 -1 让上层不注册 AREA_SAFEROOM，从而不会误触发「开门->关门->换图」链
			return -1;
		}
	}

	if (iPool == 1)
	{
		return aPool[0];
	}

	// ---- 2) 用 m_mapName 再筛：关底那个指向"下一张图" --------------------
	char sCurrent[64];
	GetCurrentMap(sCurrent, sizeof(sCurrent));

	int aNext[16];
	int iNext = 0;

	for (int i = 0; i < iPool; i++)
	{
		if (!HasEntProp(aPool[i], Prop_Data, "m_mapName"))
		{
			continue;
		}

		char sTarget[64];

		if (GetEntPropString(aPool[i], Prop_Data, "m_mapName", sTarget, sizeof(sTarget)) <= 0)
		{
			continue;
		}

		if (sTarget[0] == '\0' || StrEqual(sTarget, sCurrent, false))
		{
			continue;
		}

		aNext[iNext++] = aPool[i];
	}

	if (iNext == 1)
	{
		return aNext[0];
	}

	if (iNext > 1)
	{
		iPool = iNext;

		for (int i = 0; i < iNext; i++)
		{
			aPool[i] = aNext[i];
		}
	}

	// ---- 3) 中心点是否在「最后一个检查点」体积内 --------------------------
	if (g_bNtvLastCp)
	{
		for (int i = 0; i < iPool; i++)
		{
			float vCenter[3];
			GetEntityCenter(aPool[i], vCenter);

			if (L4D_IsPositionInLastCheckpoint(vCenter))
			{
				return aPool[i];
			}
		}
	}

	// ---- 4) 离「最后一个安全门」最近 --------------------------------------
	if (g_bNtvDoorLast)
	{
		int door = L4D_GetCheckpointLast();

		if (door > 0 && IsValidEntity(door))
		{
			float vDoor[3];
			GetEntPropVector(door, Prop_Send, "m_vecOrigin", vDoor);

			int best = -1;
			float fBest = 0.0;

			for (int i = 0; i < iPool; i++)
			{
				float vCenter[3];
				GetEntityCenter(aPool[i], vCenter);

				float fDist = GetVectorDistance(vDoor, vCenter);

				if (best == -1 || fDist < fBest)
				{
					best = aPool[i];
					fBest = fDist;
				}
			}

			if (best != -1 && fBest <= SAFEROOM_DOOR_MAX_DIST)
			{
				return best;
			}
		}
	}

	// ---- 5) 回落 ---------------------------------------------------------
	return aPool[0];
}

/**
 * 找关底安全屋对应的那道安全门。
 *   1) L4D_GetCheckpointLast()：按流量距离挑「接近地图末尾」的门（容差 2000 HU）；
 *   2) 回落：离 info_changelevel 体积中心最近的 prop_door_rotating_checkpoint。
 * 找到的门离安全屋超过 SAFEROOM_DOOR_MAX_DIST 时返回 -1（不乱开别处的门）。
 */
int FindSaferoomDoor(int changelevel)
{
	float vCenter[3];

	GetEntityCenter(changelevel, vCenter);

	if (g_bNtvDoorLast)
	{
		int door = L4D_GetCheckpointLast();

		if (door > 0 && IsValidEntity(door))
		{
			float vDoor[3];

			GetEntPropVector(door, Prop_Send, "m_vecOrigin", vDoor);

			if (GetVectorDistance(vDoor, vCenter) <= SAFEROOM_DOOR_MAX_DIST)
			{
				return door;
			}
		}
	}

	int best = -1;
	float fBest = 0.0;
	int entity = -1;

	while ((entity = FindEntityByClassname(entity, "prop_door_rotating_checkpoint")) != -1)
	{
		float vOrigin[3];

		GetEntPropVector(entity, Prop_Send, "m_vecOrigin", vOrigin);

		float fDist = GetVectorDistance(vOrigin, vCenter);

		if (best == -1 || fDist < fBest)
		{
			best = entity;
			fBest = fDist;
		}
	}

	if (best != -1 && fBest > SAFEROOM_DOOR_MAX_DIST)
	{
		return -1;
	}

	return best;
}

/**
 * 倒计时传送结束后，启动「安全屋结算」状态机。
 *
 * 只有一种情况会走到这里：区域类型是关底安全屋，并且这次倒计时真的传送了人。
 *
 * 为什么需要这一整块（引擎侧根因，三条都在 server 的 datamap 上核对过）：
 *   ① 过关不是插件判定的，是引擎 info_changelevel 实体的流程。它带
 *      CheckpointDoorOpened / CheckpointDoorClosed 两个实体输入，引擎在
 *      OnCheckpointDoorClosed 里逐个 IsTouching 判「谁还在屋外」，然后才换图。
 *   ② 过关由安全门的状态变化驱动：门不动 -> 两个输入不来 -> 人虽被传送进屋，
 *      引擎根本不开始判定。
 *   ③ 正常流程里这两次状态变化由玩家提供（开门进屋、人齐关门）。倒计时传送是
 *      TeleportEntity 直接塞进屋，门从没被开过、也没人关 —— 于是卡死。
 *
 * 状态机做三件事，每步幂等、可重试、有超时兜底：
 *   1) 让门经历一次「开启」（本来就开着的记成已开、继续往下走，不提前退出）；
 *   2) 把掉队的人补传回安全屋体积内（最多 SAFEROOM_SETTLE_RETRY_MAX 次）；
 *   3) 关门 + 补发 CheckpointDoorClosed —— 补上引擎缺的 Closed。
 *
 * 安全边界：只发标准实体输入（Open/Close/传送），绝不改 spawnflags / lock，
 * 不解锁不锁门，不硬换图；区域索引 + EntRef 双重校验防跨回合残影；
 * 门必须在白名单类名里；终局图一律不做（走 trigger_finale）。
 */
void ScheduleSaferoomDoorFix(int index)
{
	if (!g_cvEnable.BoolValue || !g_cvSaferoomDoor.BoolValue)
	{
		return;
	}

	if (index < 0 || index >= g_iAreaCount || g_iAreaType[index] != AREA_SAFEROOM)
	{
		return;
	}

	// 硬护栏：终局图（走 trigger_finale）一律不做「关门+补发 CheckpointDoorClosed」。
	// 对它发 CheckpointDoorClosed 会让引擎真的换图 => 玩家在电梯/发电机附近
	// 就"直接结算分数并换边/进下一关"。
	if (g_bNtvFinalMap && L4D_IsMissionFinalMap())
	{
		return;
	}

	// 纯坐标区域没有实体，也就没有 info_changelevel 可对照，直接跳过
	if (g_iAreaRef[index] == 0)
	{
		return;
	}

	g_iDoorFixArea     = index;
	g_iDoorFixRef      = g_iAreaRef[index];
	g_fSettleDeadline  = GetGameTime() + SAFEROOM_SETTLE_TIMEOUT;
	g_iSettleRetry     = 0;
	g_fSettleNextRetry = 0.0;
	g_iSettleOpenTries    = 0;
	g_fSettleNextOpenTry  = 0.0;
	g_bSettleDoorOpened   = false;
	g_bSettleDoorClosed   = false;
	g_bSettleEventFired   = false;

	/* 顺序硬约束：**先**让世代号 +1，**再**删挂起的那一个。
	 * 写反了的话，delete 之后引擎仍可能把已经排进本帧队列的旧 tick 投递进来，
	 * 那个 tick 会看到「世代号还没变」而继续拿着一个已经关闭的 handle 往下跑。 */
	g_iSettleGen++;

	if (g_hDoorFix != null)
	{
		delete g_hDoorFix;
		g_hDoorFix = null;
	}

	g_hDoorFix = CreateTimer(SAFEROOM_SETTLE_TICK, Timer_SaferoomDoorFix, g_iSettleGen);
}

public Action Timer_SaferoomDoorFix(Handle timer, any gen)
{
	/* 硬约束：一次性 timer 一旦触发，这个 handle 就归引擎回收，插件必须**立刻**放掉引用。
	 *
	 * 不放手的后果链（对应 errors_*.log 里那条
	 *   "Invalid timer handle ... (error 1) during timer end"）：
	 *   ① 本 tick 结束后引擎在 OnTimerEnd 里自动 FreeHandle，句柄槽被回收；
	 *   ② 但 g_hDoorFix 仍存着那个已经失效的 handle 值（槽号 + 旧 serial）；
	 *   ③ 之后任何一处 delete g_hDoorFix（ResetRound / 下一次 Schedule）都会拿这个
	 *      失效值去关句柄；槽号可能已被**别的** handle（很可能是一个新 timer）复用，
	 *      于是关掉的其实是别人的句柄；
	 *   ④ 那个无辜的 timer 到期时，引擎在 OnTimerEnd 里 FreeHandle 自己的句柄，
	 *      发现 serial 已对不上 => error 1（HandleError_Changed）。
	 * error 1 正是 "期间被释放并重新分配"，与日志完全吻合。
	 *
	 * 置空之后，所有调用点 delete 到的都是 null，引擎自己的回收不会被打断。
	 *
	 * 只在「槽里存的确实就是本次执行的这个 timer」时才置空：
	 * 早退出路径（世代号不符）可能在 SettleContinue 已经挂上后继 timer 之后才被投递，
	 * 无条件置空会把后继的 handle 抹掉，让下一个 tick 变成没人管的孤儿 timer。 */
	if (g_hDoorFix == timer)
	{
		g_hDoorFix = null;
	}

	if (gen != g_iSettleGen)
	{
		return Plugin_Stop;
	}

	int index = g_iDoorFixArea;
	int ref   = g_iDoorFixRef;

	if (index < 0 || index >= g_iAreaCount)
	{
		SettleFinish();
		return Plugin_Stop;
	}

	if (g_iAreaRef[index] != ref || g_iAreaType[index] != AREA_SAFEROOM)
	{
		SettleFinish();
		return Plugin_Stop;
	}

	int changelevel = GetAreaEntity(index);

	if (changelevel == -1)
	{
		SettleFinish();
		return Plugin_Stop;
	}

	// ---- 超时兜底：不让 timer 无限跑 --------------------------------------
	if (GetGameTime() >= g_fSettleDeadline)
	{
		SettleFinish();
		return Plugin_Stop;
	}

	int arrived = CountArrivedSurvivors(index);

	// 传送明明送过人，落位后安全屋里却一个人都没有：说明落点被挤出体积，
	// 开门关门也救不回来。
	if (arrived <= 0)
	{
		SettleFinish();
		return Plugin_Stop;
	}

	int door = FindSaferoomDoor(changelevel);

	if (door == -1)
	{
		// 找不到门就没法提供引擎需要的两次状态变化。仍把事件补发出去。
		if (!g_bSettleEventFired && arrived >= CountAliveSurvivors())
		{
			FireCheckpointClosed(changelevel);
		}

		SettleFinish();
		return Plugin_Stop;
	}

	char sClass[64];

	if (!GetEntityClassname(door, sClass, sizeof(sClass)) || !IsSafeDoorClass(sClass))
	{
		SettleFinish();
		return Plugin_Stop;
	}

	// ---- 第 1 步：让门真正经历一次「开启」（补上引擎缺的 Opened）-----------
	if (!g_bSettleDoorOpened)
	{
		int stateOpen = GetEntProp(door, Prop_Data, "m_eDoorState");

		if (stateOpen == DOOR_STATE_OPENED)
		{
			// 门已是「已开启」：这正是玩家开门进屋后引擎能正常过关的状态。
			// 记下来继续去关门 —— 不能提前退出（那会"开着门永远没人关"）。
			g_bSettleDoorOpened = true;
		}
		else if (stateOpen == DOOR_STATE_OPENING_IN_PROGRESS || stateOpen == DOOR_STATE_CLOSING_IN_PROGRESS)
		{
			// 门正在动：等它到位，别在动画中途发 Close（会被引擎丢掉）
			return SettleContinue(gen);
		}
		else
		{
			// state == DOOR_STATE_CLOSED：完全关闭，补一次标准 Open（等价玩家开门进屋）
			if (GetGameTime() < g_fSettleNextOpenTry)
			{
				return SettleContinue(gen);
			}

			if (g_iSettleOpenTries >= SAFEROOM_SETTLE_RETRY_MAX)
			{
				// Open 反复无效：门被锁了。仅补发事件，绝不解锁
				if (arrived >= CountAliveSurvivors() && !g_bSettleEventFired)
				{
					FireCheckpointClosed(changelevel);
				}

				SettleFinish();
				return Plugin_Stop;
			}

			g_iSettleOpenTries++;
			g_fSettleNextOpenTry = GetGameTime() + SAFEROOM_SETTLE_RETRY_DELAY;

			AcceptEntityInput(door, "Open");

			return SettleContinue(gen);
		}
	}

	// ---- 第 1.5 步：等门真的开到位，再进入关门 ----------------------------
	// 门还在开的过程中发 Close，引擎会丢掉这次 Close，「关门->引擎收到 Closed」这条链又断了。
	if (!g_bSettleDoorClosed)
	{
		int stateWait = GetEntProp(door, Prop_Data, "m_eDoorState");

		if (stateWait != DOOR_STATE_OPENED)
		{
			return SettleContinue(gen);
		}
	}

	// ---- 第 2 步：把掉队的人补传回安全屋体积内 ------------------------------
	// 引擎 OnCheckpointDoorClosed 会逐个 IsTouching 判「谁还在屋外」，只要有一个
	// 被挤出体积，这次关门就白关。12v12 有 12 个人，挤出去很正常。
	int alive = CountAliveSurvivors();

	if (alive > 0 && arrived < alive)
	{
		if (g_iSettleRetry >= SAFEROOM_SETTLE_RETRY_MAX)
		{
			SettleFinish();
			return Plugin_Stop;
		}

		if (GetGameTime() < g_fSettleNextRetry)
		{
			return SettleContinue(gen);
		}

		g_iSettleRetry++;
		g_fSettleNextRetry = GetGameTime() + SAFEROOM_SETTLE_RETRY_DELAY * float(g_iSettleRetry);

		SettleGatherSurvivors(index);

		return SettleContinue(gen);
	}

	// ---- 第 3 步：关门 + 补发 CheckpointDoorClosed -------------------------
	if (!g_cvSaferoomForceDoor.BoolValue)
	{
		SettleFinish();
		return Plugin_Stop;
	}

	if (!g_bSettleDoorClosed)
	{
		// 物理关门是最"正统"的触发源：门自己的 OnClose 会在关门完成时把事件送给
		// info_changelevel，引擎认这个。发完仍会再补一次实体输入，双保险。
		AcceptEntityInput(door, "Close");
		g_bSettleDoorClosed = true;

		return SettleContinue(gen);
	}

	int stateClose = GetEntProp(door, Prop_Data, "m_eDoorState");

	// 门又被玩家（或引擎）开回去了：重发一次 Close，回到「等关门完成」
	if (stateClose == DOOR_STATE_OPENED || stateClose == DOOR_STATE_OPENING_IN_PROGRESS)
	{
		g_bSettleDoorClosed = false;

		return SettleContinue(gen);
	}

	if (stateClose == DOOR_STATE_CLOSING_IN_PROGRESS)
	{
		return SettleContinue(gen);
	}

	if (!g_bSettleEventFired)
	{
		FireCheckpointClosed(changelevel);
	}

	SettleFinish();
	return Plugin_Stop;
}

/**
 * 把安全屋外的存活生还者重新传送进区域，返回实际传送人数。
 */
int SettleGatherSurvivors(int index)
{
	float vDest[3];

	if (!GetAreaDestination(index, vDest))
	{
		return 0;
	}

	int moved = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsAliveSurvivor(i))
		{
			continue;
		}

		if (IsClientInArea(i, index))
		{
			continue;
		}

		float vClientDest[3];

		CopyVec(vDest, vClientDest);
		vClientDest[0] += GetRandomFloat(-24.0, 24.0);
		vClientDest[1] += GetRandomFloat(-24.0, 24.0);

		TeleportSurvivor(i, vClientDest);

		// 插件自己传进来的人不算「走进来」，避免紧跟倒计时结束提示再刷一条
		SuppressEnterNoticeForTeleport(index, i);

		moved++;
	}

	return moved;
}

/**
 * 向 info_changelevel 补发「门关闭」这个引擎自己的输入。
 *
 * datamap 里那两条 Input 的名字写成 "OnCheckpointDoorOpened / OnCheckpointDoorClosed"，
 * 所以两种拼法都发一遍：未知输入会被引擎静默忽略，不会报错，也不会重复触发过关
 * （引擎侧 ChangelevelThink 会去重）。
 */
void FireCheckpointClosed(int changelevel)
{
	AcceptEntityInput(changelevel, "OnCheckpointDoorClosed");
	AcceptEntityInput(changelevel, "CheckpointDoorClosed");

	g_bSettleEventFired = true;
}

/**
 * 状态机「继续下一 tick」：重新挂一个一次性 timer，并把当前世代传下去。
 *
 * 为什么不用 TIMER_REPEAT：重复 timer 在换图时会被引擎按 TIMER_FLAG_NO_MAPCHANGE
 * 自动关闭，而 ResetRound 又 delete 一次 => 同一个 handle 被关闭两次，运行期报
 *   "Invalid timer handle ... during timer end, unable to call function"
 * 改成一次性 timer 逐 tick 续命后，每个 handle 只会被关闭一次。
 */
Action SettleContinue(int gen)
{
	if (gen != g_iSettleGen)
	{
		return Plugin_Stop;
	}

	g_hDoorFix = CreateTimer(SAFEROOM_SETTLE_TICK, Timer_SaferoomDoorFix, gen);

	return Plugin_Stop;
}

/**
 * 收尾：把状态机挂起槽全部清干净。
 * 只从 Timer_SaferoomDoorFix 调用，调用点都紧跟 return Plugin_Stop，
 * 所以**不能**在这里 delete timer —— 正在执行的一次性 timer 由 return 自己回收。
 */
void SettleFinish()
{
	// 世代号 +1：让所有在途的旧 tick 立刻作废
	g_iSettleGen++;

	g_hDoorFix = null;

	g_iDoorFixArea        = -1;
	g_iDoorFixRef         = 0;
	g_fSettleDeadline     = 0.0;
	g_iSettleRetry        = 0;
	g_fSettleNextRetry    = 0.0;
	g_iSettleOpenTries    = 0;
	g_fSettleNextOpenTry  = 0.0;
	g_bSettleDoorOpened   = false;
	g_bSettleDoorClosed   = false;
	g_bSettleEventFired   = false;
}

/** 门类实体白名单：只有这几类接受 Open/Close 输入，不对其它实体乱发。 */
stock bool IsSafeDoorClass(const char[] sClass)
{
	return StrEqual(sClass, "prop_door_rotating_checkpoint", false)
	    || StrEqual(sClass, "prop_door_rotating", false)
	    || StrEqual(sClass, "func_door", false)
	    || StrEqual(sClass, "func_door_rotating", false);
}

// ===========================================================================
//  工具
// ===========================================================================

stock bool NtvAvailable(const char[] name)
{
	return GetFeatureStatus(FeatureType_Native, name) == FeatureStatus_Available;
}

stock void CopyVec(const float src[3], float dst[3])
{
	dst[0] = src[0];
	dst[1] = src[1];
	dst[2] = src[2];
}

/**
 * 取实体的「几何中心」。
 *
 * brush 实体（trigger_multiple / info_changelevel / trigger_finale）的
 * m_vecOrigin 往往是 (0,0,0)，真正的体积写在 m_vecMins / m_vecMaxs 里，
 * 而且这两个值已经是世界坐标。点实体（如部分 func_button）反过来是
 * m_vecOrigin 有值、mins/maxs 为 0。
 *
 * center = origin + (mins + maxs) / 2 同时覆盖两种情况：
 * 点实体因为 mins = maxs = 0，结果就是 origin。
 */
stock void GetEntityCenter(int entity, float vCenter[3])
{
	float vOrigin[3];
	float vMins[3];
	float vMaxs[3];

	// 原点走父实体感知版本（挂在电梯/渡轮上的按钮 m_vecOrigin 是局部坐标）
	GetEntityWorldOrigin(entity, vOrigin);
	GetEntPropVector(entity, Prop_Send, "m_vecMins", vMins);
	GetEntPropVector(entity, Prop_Send, "m_vecMaxs", vMaxs);

	for (int i = 0; i < 3; i++)
	{
		vCenter[i] = vOrigin[i] + (vMins[i] + vMaxs[i]) * 0.5;
	}
}

/** 取实体的父实体（没有父级返回 -1）。 */
stock int GetEntityParent(int entity)
{
	if (entity <= 0 || !IsValidEntity(entity))
	{
		return -1;
	}

	if (!HasEntProp(entity, Prop_Data, "m_pParent"))
	{
		return -1;
	}

	int parent = GetEntPropEnt(entity, Prop_Data, "m_pParent");

	if (parent <= 0 || parent == entity || parent == INVALID_ENT_REFERENCE || !IsValidEntity(parent))
	{
		return -1;
	}

	return parent;
}

/** 把「父实体局部坐标系里的偏移」旋成世界方向（局部 X=前，Y=右，Z=上）。 */
stock void RotateLocalOffset(const float vOffset[3], const float vAngles[3], float vOut[3])
{
	float vForward[3];
	float vRight[3];
	float vUp[3];

	GetAngleVectors(vAngles, vForward, vRight, vUp);

	// vOffset 可能与 vOut 同一块内存（就地旋转），逐元素写不会互相踩
	for (int i = 0; i < 3; i++)
	{
		vOut[i] = vForward[i] * vOffset[0] + vRight[i] * vOffset[1] + vUp[i] * vOffset[2];
	}
}

/**
 * 取实体的「世界坐标原点」（**父实体感知**）。
 *
 * 父实体（parentname）下的 m_vecOrigin 是相对父级的**局部**坐标 —— 引擎在
 * SetParent 时把世界坐标减掉了父实体的原点与角度。直接读 m_vecOrigin 当世界
 * 坐标用，会让这些条目的区域中心塌到接近地图原点：
 *
 *   c1m1_hotel          elevator_button        (parent elevator_1)
 *   c1m4_atrium         button_elev_3rdfloor   (parent elevator)
 *   c3m1_plankcountry   ferry_tram_button      (parent ferry_tram)
 *   c4m2 / c4m3         button_inelevator      (parent elevator)
 *
 * 处理：从实体往上逐级累加父实体的世界原点，每级局部偏移先按该父实体的
 * 角度旋转（电梯/渡轮角度通常是 0，旋转只是兜底）。上限 8 层，覆盖
 * 「按钮→车厢→门框」这类多级挂接，同时防止循环父级把服务器卡死。
 */
stock void GetEntityWorldOrigin(int entity, float vOut[3])
{
	GetEntPropVector(entity, Prop_Send, "m_vecOrigin", vOut);

	int current = entity;

	for (int depth = 0; depth < 8; depth++)
	{
		int parent = GetEntityParent(current);

		if (parent == -1)
		{
			break;
		}

		float vParentOrigin[3];
		float vParentAngles[3];

		GetEntPropVector(parent, Prop_Send, "m_vecOrigin", vParentOrigin);

		if (HasEntProp(parent, Prop_Send, "m_angRotation"))
		{
			GetEntPropVector(parent, Prop_Send, "m_angRotation", vParentAngles);
		}
		else
		{
			vParentAngles[0] = 0.0;
			vParentAngles[1] = 0.0;
			vParentAngles[2] = 0.0;
		}

		RotateLocalOffset(vOut, vParentAngles, vOut);

		for (int i = 0; i < 3; i++)
		{
			vOut[i] += vParentOrigin[i];
		}

		current = parent;
	}
}

/**
 * 实体 m_iName 是否出现在逗号/空格分隔的名单里（大小写不敏感）。
 * 用于救援区的 _ignore 名单。
 */
stock bool IsNameInList(int entity, const char[] sList)
{
	char sName[128];
	sName[0] = '\0';

	if (!GetEntPropString(entity, Prop_Data, "m_iName", sName, sizeof(sName)) || sName[0] == '\0')
	{
		return false;
	}

	char sBuf[256];
	strcopy(sBuf, sizeof(sBuf), sList);

	char sTokens[32][64];
	int n = ExplodeString(sBuf, ",", sTokens, sizeof(sTokens), sizeof(sTokens[]));

	for (int i = 0; i < n; i++)
	{
		TrimString(sTokens[i]);

		if (sTokens[i][0] != '\0' && StrEqual(sTokens[i], sName, false))
		{
			return true;
		}
	}

	// 也允许空格分隔
	n = ExplodeString(sBuf, " ", sTokens, sizeof(sTokens), sizeof(sTokens[]));

	for (int i = 0; i < n; i++)
	{
		TrimString(sTokens[i]);

		if (sTokens[i][0] != '\0' && StrEqual(sTokens[i], sName, false))
		{
			return true;
		}
	}

	return false;
}

/**
 * 读 l4d2_cptele_maps，决定本图是否工作。
 *
 * "all" = 所有地图；否则逗号分隔的地图名（不带空格）。
 * 留空 / 名字写错 = 本图完全不工作（宁可不动，也不要误传送）。
 */
void ApplyMapFilter()
{
	char sList[512];
	char sMap[128];

	g_cvMaps.GetString(sList, sizeof(sList));
	GetCurrentMap(sMap, sizeof(sMap));

	g_bMapEnabled = MapInList(sList, sMap);
}

/**
 * 地图名是否在逗号列表里（两边补逗号后整段比对，避免 c1m1 命中 c1m1_hotel_x 之类的误判）。
 */
stock bool MapInList(const char[] sList, const char[] sMap)
{
	if (strcmp(sList, "all", false) == 0)
	{
		return true;
	}

	char sNormalized[512];
	strcopy(sNormalized, sizeof(sNormalized), sList);
	TrimString(sNormalized);

	char sHaystack[520];
	char sNeedle[160];

	Format(sHaystack, sizeof(sHaystack), ",%s,", sNormalized);
	Format(sNeedle, sizeof(sNeedle), ",%s,", sMap);

	return StrContains(sHaystack, sNeedle, false) != -1;
}

/**
 * l4d2_cptele_maps 被改了：立刻按新值生效。
 * 从「不启用」改成「启用」时本图可能已经错过 round_start 的侦测时机，
 * 这里补一次区域侦测（DetectAreas 只追加、不清空，重复调用是幂等的）。
 */
public void OnMapsCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!g_bMapStarted)
	{
		return;
	}

	ApplyMapFilter();

	if (g_bMapEnabled && g_iAreaCount == 0)
	{
		CreateTimer(0.1, Timer_InitAreas, 0, TIMER_FLAG_NO_MAPCHANGE);
	}
}

void ResetRound()
{
	/* 安全屋结算状态机必须先作废再 delete。
	 * 顺序很重要：先让世代号 +1，所有在途的旧 tick 会看到 gen 不匹配而自己退出；
	 * 再 delete 挂起的那一个（此时它一定是刚挂上、还没触发的）。 */
	g_iSettleGen++;

	delete g_hDoorFix;
	g_hDoorFix = null;
	g_iDoorFixArea = -1;
	g_iDoorFixRef  = 0;
	g_fSettleDeadline    = 0.0;
	g_iSettleRetry       = 0;
	g_fSettleNextRetry   = 0.0;
	g_iSettleOpenTries   = 0;
	g_fSettleNextOpenTry = 0.0;
	g_bSettleDoorOpened  = false;
	g_bSettleDoorClosed  = false;
	g_bSettleEventFired  = false;

	delete g_hCountdown;
	g_hCountdown = null;

	delete g_hMonitor;
	g_hMonitor = null;

	g_bCountingDown = false;
	g_iSecondsLeft = 0;
	g_iActiveArea = -1;
	g_bRescueReady = false;

	for (int i = 0; i < MAX_AREAS; i++)
	{
		g_iAreaRef[i] = 0;
		g_iAreaType[i] = AREA_SAFEROOM;
		g_bAreaFired[i] = false;
		g_fAreaCooldown[i] = 0.0;

		// 进入提示的在场状态与播报时刻逐回合清空
		g_bAreaNoticePrimed[i] = false;

		for (int c = 0; c <= MAXPLAYERS; c++)
		{
			g_bAreaPresence[i][c] = false;
			g_fAreaEnterAt[i][c] = 0.0;
		}
	}

	g_iAreaCount = 0;
}
