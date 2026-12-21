/**
 * Witch Control
 *
 * 玩家接管地图上的 witch（女巫）实体。
 *
 * 本版是"半成品"的重写版：关键行为全部按 L4D2 泄露源码
 * （l4d2_src-libraries）与实际模型数据重新核对，不再靠试数字。
 *
 * ------------------------------------------------------------------
 * 一、女巫动画序列（旧版全错的地方）
 * ------------------------------------------------------------------
 * 模型事实（用 mstudioseqdesc_t 解析 pak01_dir.vpk 得到）：
 *   - 实体模型 models/infected/witch.mdl 与 models/infected/witch_bride.mdl
 *     自身都只有 1 条本地序列：0 = ragdoll；
 *   - 两者都 $includemodel "models/infected/anim_witch.mdl"（82 条序列）；
 *   - 引擎按 virtualmodel_t::AppendSequences 的顺序合并：本地序列在前、
 *     include 序列在后（public/studio_virtualmodel.cpp）。
 *   ⇒ 运行时 m_nSequence = anim_witch 表索引 + 1。
 * 运行时实测佐证：
 *   - 女巫未受惊时播 ACT_TERROR_WITCH_IDLE = anim_witch[3] Idle_Sitting，
 *     实测 m_nSequence = 4；
 *   - 本仓库已实测插件 witch_target_override.sp 中 anim_ducking=4、
 *     anim_walk=10，对应 anim_witch[3]、anim_witch[9]；
 *   - 它判"被推/踉跄"用的运行时序列 44..51，正好是 anim_witch[43..50]
 *     的 Shoved_*。
 * 旧版写死 +4、且引用一份 100 条序列的旧表，所以爪击/坐下/走路全错
 * （旧版以为 Melee_01=44，实际是 16）。本版常量一律是 anim_witch 表索引，
 * 写入时加上 witch_control_seq_base（默认 1）。
 *
 * ------------------------------------------------------------------
 * 二、女巫是客户端动画实体
 * ------------------------------------------------------------------
 * infected.h 定义了 INFECTED_CLIENT_SIDE_ANIMATION；Infected::Spawn 调
 * UseClientSideAnimation()，DT_Infected 还 SendPropExclude 了 m_flCycle /
 * m_flPlaybackRate / m_flPoseParameter。所以：
 *   - 服务器写 m_flCycle / m_flPlaybackRate / m_flPoseParameter 无效；
 *   - 客户端按 m_nSequence + m_sequenceStartTime 自己算相位；
 *   - 服务器只在 SetSequence() 真正换序列时经 OnSequenceSet() 更新
 *     m_sequenceStartTime（infected.cpp:312-315）。
 * 本版改 m_nSequence 时同步写 m_sequenceStartTime；否则客户端沿用旧相位
 * 基准，看起来就是"卡住/抽帧"。
 *
 * ------------------------------------------------------------------
 * 三、AI / 姿态
 * ------------------------------------------------------------------
 * - 女巫"坐着"是 IBody 的 SIT posture，不是 FL_DUCKING；witch/zombiebot
 *   代码里 FL_DUCKING 零使用。本版完全不碰 FL_DUCKING。
 * - 会移动/攻击/删除女巫的 action（WitchAttack、WitchRetreat、WitchWander、
 *   WitchBurn、WitchAngry、WitchIdle 等）在 OnUpdate 里被拦掉（返回
 *   Plugin_Handled 阻止原 Update）。解除接管后监听自动放行，AI 恢复。
 * - m_rage / m_wanderrage 每 tick 归零：Angry 升到 WitchAttack 的条件是
 *   rage >= 1（witchangry.cpp:153-158），Wander 的主动攻击由 wanderrage 驱动。
 *
 * ------------------------------------------------------------------
 * 四、玩家本体 / 相机（旧版最危险的部分）
 * ------------------------------------------------------------------
 * - 旧版每 tick 把玩家 origin 贴到女巫身上。女巫是 SOLID_BBOX +
 *   COLLISION_GROUP_PLAYER，玩家会持续被判 stuck；CGameMovement::CheckStuck
 *   会随机改写玩家位置，极端情况 15 秒后 CommitSuicide（绕过
 *   m_takedamage / FL_GODMODE）。本版：MOVETYPE_NOCLIP（PlayerMove 跳过
 *   CheckStuck）+ RENDER_NONE + 本体每 tick NOCLIP 跟随女巫位置（保证听觉
 *   位置就在女巫附近，不会因为本体留在原地而听不到声音）。
 * - 玩家操控的女巫固定站立：接管时 SetDesiredPosture(STAND)，不再提供坐姿切换。
 * - 旧版只写 m_hViewEntity、没有 Enable point_viewcontrol。CTriggerCamera
 *   在 USE_OFF 时 FL_EDICT_DONTSEND，客户端收不到该实体，镜头会回落到
 *   玩家眼睛。本版用 AcceptEntityInput(camera, "Enable", client) 让相机
 *   真正传输，再每 tick 写相机 origin/angles。
 * - 不再调用 CTerrorPlayer::SetClass：witch 不是可玩职业（SetClass 的
 *   switch 没有 witch 分支，SetModelFromClass 回退 hunter，且会重置外观）。
 * - 解除接管顺序按源码：玩家活着时先 Disable 相机（Disable 只在
 *   IsAlive() 时复位视角），再恢复属性，不自杀。
 *
 * ------------------------------------------------------------------
 * 五、二进制核对（server_srv.so，2026-12，两份 Linux 服务端构建）
 * ------------------------------------------------------------------
 * 源码是快照，出货二进制才是最终事实。以下结论已用 ELF 符号 + 反汇编核对：
 *  - 10 个 gamedata vtable 索引全部对上：Reset=41、ClimbUpToLedge=47、
 *    IsClimbingUpToLedge=51、GetLocomotionInterface=48、Jump=49、
 *    GetBodyInterface=49、SetDesiredPosture=59、GetDesiredPosture=60、
 *    SetAcceleration=98、MyNextBotPointer=82（Linux；Windows 少 1 个析构槽）。
 *  - Witch::GetClass = mov eax,7（ZOMBIE_WITCH=7）。
 *  - CBaseAnimating::SetSequence：m_nSequence 在 +0x494，只在值变化时调用
 *    虚函数 OnSequenceSet；Infected::OnSequenceSet 把 +0x1CD8 写成
 *    gpGlobals->curtime（只在变化时）。
 *  - DT_Infected 的 ServerClassInit 里确实注册了 m_sequenceStartTime
 *    （offset 0x1CD8），说明出货构建启用了 INFECTED_CLIENT_SIDE_ANIMATION。
 *  - 爪击伤害：WitchSlashEnumerator::EnumElement 硬编码 100.0f（.rodata），
 *    并读取 z_witch_always_kills；z_witch_attack_range 在 Witch::DoAttack 里读。
 *  - z_witch_damage 对象在代码里 0 处读取（只有构造/注册）——出货服务器
 *    根本不用它。因此本插件默认 100，只有 witch_control_follow_z_witch_damage=1
 *    时才改用它。
 *  - CTriggerCamera::InputEnable 在无 targetname 时用 inputdata.pActivator；
 *    Enable 设置 USE_ON、调用 CBasePlayer::SetViewEntity（写 +0x2088）、
 *    关 viewmodel；UpdateTransmitState 在 USE_ON 时 FL_EDICT_ALWAYS。
 *  - WitchKillIncapVictim 读 z_witch_damage_per_kill_hit（本插件未实现补刀）。
 *
 * @author apples1949
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <actions>

// 兼容 witch_target_override.smx：接管时让它跳过这只女巫（可选 native，未安装也能加载）
native void WitchTargetOverride_IgnoreWitch(int witch, bool ignore);

#define PLUGIN_VERSION "2026.12.10"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3
#define ZC_TANK 8
#define ZC_BOOMER 2
#define ZC_SPITTER 4

#define MAXSIZE (MAXPLAYERS + 1)
#define MAX_WITCH_ENTS 2049   // 实体索引 0..2048
#define HINT_SLOTS 3          // 教学提示槽位: Attack / Skill / Lose (Duck 提示已由工作区移除)

/* ==================================================================
 * 女巫模型序列（anim_witch.mdl 表索引，0 基）
 * 运行时 = 本值 + g_iSeqBase（默认 1）
 * ================================================================== */
#define WITCH_ANIM_STAND_IDLE     0   // Standing_Idle        (ACT_IDLE)
#define WITCH_ANIM_WANDER_IDLE    1   // Idle_Standing_Crying (ACT_TERROR_WITCH_WANDER_IDLE)
#define WITCH_ANIM_STAND          2   // Idle_Standing        (ACT_TERROR_WITCH_STAND)
#define WITCH_ANIM_SIT            3   // Idle_Sitting         (ACT_TERROR_WITCH_IDLE)
#define WITCH_ANIM_RUN            5   // Run                  (ACT_TERROR_RUN_INTENSE)
#define WITCH_ANIM_WALK           9   // Walk_01              (ACT_TERROR_WITCH_WANDER_WALK)
#define WITCH_ANIM_MELEE         16   // Melee_01             (ACT_TERROR_ATTACK_CONTINUOUSLY)
#define WITCH_ANIM_ANGRY         26   // Agitated             (ACT_TERROR_WITCH_ANGRY)
#define WITCH_ANIM_CROUCH_WALK   37   // CrouchWalk_03        (ACT_TERROR_CROUCH_RUN_INTENSE)
#define WITCH_ANIM_JUMP          51   // Jump_01              (ACT_TERROR_JUMP)
#define WITCH_ANIM_FALL          53   // Fall_05              (ACT_TERROR_FALL)
#define WITCH_ANIM_LADDER_UP     69   // Ladder_Ascend        (ACT_CLIMB_UP)

/* ==================================================================
 * 全局状态
 * ================================================================== */
int   g_iWitch[MAXSIZE]  = { -1, ... };   // 女巫实体引用
int   g_iCamera[MAXSIZE] = { -1, ... };   // point_viewcontrol 实体引用
int   g_iButtons[MAXSIZE];                // 上一帧原始按键（自己做边沿）
int   g_iSeqWant[MAXSIZE] = { -1, ... };  // 上帧写入的运行时序列
int   g_iStomp[MAXSIZE];                  // 序列被 AI 顶掉的次数（诊断）
int   g_iSeqOverride[MAXSIZE] = { -1, ... }; // 测试用：强制 anim_witch 表索引
float g_fOverrideUntil[MAXSIZE];          // 强制动画的到期时间

Handle g_hScanTimer;
int   g_iScanClient = -1;
int   g_iScanTo;
int   g_iScanStep;

// 教学提示按"接管会话"隔离：generation 让旧回调失效，句柄用于主动清理。
Handle g_hHintShowTimer[MAXSIZE][HINT_SLOTS];
Handle g_hHintStopTimer[MAXSIZE];
int    g_iHintEntRef[MAXSIZE] = { INVALID_ENT_REFERENCE, ... };
int    g_iHintGen[MAXSIZE];
bool   g_bHintSessionOn[MAXSIZE];

bool  g_bControl[MAXSIZE];
bool  g_bMoving[MAXSIZE];
bool  g_bOnLadder[MAXSIZE];

float g_fControlStart[MAXSIZE];
float g_fAttackUntil[MAXSIZE];
float g_fNextClaw[MAXSIZE];
float g_fWitchLostSince[MAXSIZE];
float g_fDeadSince[MAXSIZE];
float g_fLastLog[MAXSIZE];
float g_fEnragedUntil[MAXSIZE];    // 被生还者打中后的激怒到期时间
float g_fNextRageSound[MAXSIZE];   // 激怒音效冷却
float g_fNextHealthHud[MAXSIZE];   // 中央血量刷新节流
int   g_iSolidTypeBak[MAXSIZE];    // 隐形本体的 m_nSolidType（解除时还原）
int   g_iSolidFlagsBak[MAXSIZE];   // 隐形本体的 m_usSolidFlags

// 女巫是否已经被生还者攻击过（攻击后禁止接管），按实体索引
bool  g_bWitchAttacked[MAX_WITCH_ENTS];
bool  g_bWitchNonSurvivorDamaged[MAX_WITCH_ENTS];
bool  g_bWitchDamageHooked[MAX_WITCH_ENTS];

// 玩家接管前的状态备份
int   g_iTakedamageBak[MAXSIZE];
int   g_iFlagsBak[MAXSIZE];
int   g_iMoveTypeBak[MAXSIZE];
int   g_iRenderModeBak[MAXSIZE];
int   g_iDrawViewmodelBak[MAXSIZE];
int   g_iWeaponBak[MAXSIZE] = { -1, ... };
int   g_iColorBak[MAXSIZE][4];
float g_fOriginBak[MAXSIZE][3];
float g_fAnglesBak[MAXSIZE][3];

/* ==================================================================
 * ConVar / 句柄
 * ================================================================== */
ConVar g_hWitchWander;
ConVar g_hTargetOverrideSpeed;
ConVar g_hWitchRunSpeed;
ConVar g_hAttackRange;
ConVar g_hAlwaysKills;
ConVar g_hZombieWitchDamage;
ConVar g_hDifficulty;

ConVar g_hSpeed;
ConVar g_hClawDamage;
ConVar g_hFollowZWitchDamage;
ConVar g_hClawBypassHooks;
ConVar g_hLadder;
ConVar g_hLadderSpeed;
ConVar g_hEnrageTime;
ConVar g_hEnrageSound;
ConVar g_hShowHealth;
ConVar g_hAudioAnchor;
ConVar g_hMaxTime;
ConVar g_hThirdPerson;
ConVar g_hTPDistance;
ConVar g_hTPHeight;
ConVar g_hHint;
ConVar g_hDebug;
ConVar g_hChat;
ConVar g_hSeqBase;

bool  g_bWanderBackup;
bool  g_bLadder;
bool  g_bThirdPerson = true;
bool  g_bHintOn = true;
bool  g_bChatOn = true;
bool  g_bActions;
bool  g_bFollowZWitchDamage;
bool  g_bClawBypassHooks;

float g_fWalkSpeed   = 0.0;    // 0 = 跟随 witch_target_override_followsurvivor_speed（默认 55）
float g_fClawDamage   = 100.0;
float g_fLadderSpeed  = 200.0;
float g_fEnrageTime   = 5.0;
bool  g_bEnrageSound  = true;
bool  g_bShowHealth   = true;
bool  g_bAudioAnchor  = true;
int   g_iMaxTime;
int   g_iTPDistance   = 130;
int   g_iTPHeight     = 80;
int   g_iSeqBase      = 1;

Handle g_hGetNextBot;
Handle g_hGetLocomotion;
Handle g_hGetBodyInterface;
Handle g_hSetDesiredPosture;
Handle g_hGetDesiredPosture;
Handle g_hLocomotionReset;
Handle g_hLocomotionJump;
Handle g_hSetAcceleration;
Handle g_hClimbUpToLedge;
Handle g_hIsClimbingUpToLedge;

Handle g_hDebugLog;
char   g_sDebugLogPath[PLATFORM_MAX_PATH];

/* ==================================================================
 * 生命周期
 * ================================================================== */
public Plugin myinfo =
{
    name        = "Witch Control",
    author      = "apples1949",
    description = "玩家接管女巫（依据 L4D2 泄露源码重写）",
    version     = PLUGIN_VERSION,
    url         = "https://github.com/Paimon-Kawaii/L4D2-Plugins"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    // witch_target_override 可能不加载；native 缺失时插件仍要能启动
    MarkNativeAsOptional("WitchTargetOverride_IgnoreWitch");
    return APLRes_Success;
}

public void OnPluginStart()
{
    if (!LoadGameData())
        SetFailState("[witch_control] 加载 gamedata/witch_control.txt 失败");

    LoadTranslations("witch_control.phrases");

    g_bActions = (GetFeatureStatus(FeatureType_Native, "ActionsManager.GetAction") == FeatureStatus_Available);
    if (!g_bActions)
        LogMessage("[witch_control] 未检测到 actions 扩展，AI 抑制关闭（女巫 AI 可能顶掉控制）");

    // 用游戏自己的参数
    g_hTargetOverrideSpeed = FindConVar("witch_target_override_followsurvivor_speed"); // 默认 55
    g_hWitchRunSpeed = FindConVar("z_witch_speed");       // 激怒时的奔跑速度（默认 300）
    g_hAttackRange = FindConVar("z_witch_attack_range");  // witch.cpp:39  默认 60
    g_hAlwaysKills = FindConVar("z_witch_always_kills");  // witch.cpp:43  默认 0
    // 女巫伤害 ConVar：director.cpp:279  ConVar ZombieWitchDamage("z_witch_damage", "100", FCVAR_CHEAT)
    // 逆向核对（server_srv.so，两份 Linux 服务端构建）：
    //   - WitchSlashEnumerator::EnumElement 里爪击伤害是硬编码 100.0f（.rodata），
    //     不是读 z_witch_damage；
    //   - ZombieWitchDamage 对象的 m_pParent 在代码里 0 处引用（只有构造/注册），
    //     即出货服务器根本不读这个 ConVar。
    // 所以默认按二进制 100；witch_control_follow_z_witch_damage=1 时才改用它。
    g_hZombieWitchDamage = FindConVar("z_witch_damage");
    g_hDifficulty  = FindConVar("z_difficulty");

    g_hWitchWander = FindConVar("witch_force_wander");
    if (g_hWitchWander != null)
    {
        g_bWanderBackup = g_hWitchWander.BoolValue;
        g_hWitchWander.SetBool(false);
    }

    g_hSpeed = CreateConVar("witch_control_speed", "0",
        "移动速度：0 = 跟随 witch_target_override_followsurvivor_speed（默认 55，与 witch_target_override 的行走速度一致）；>0 = 绝对速度（单位/秒）",
        FCVAR_NONE, true, 0.0, true, 1000.0);
    g_hClawDamage = CreateConVar("witch_control_claw_damage", "0",
        "爪击伤害：0 = 按出货二进制硬编码 100；>0 = 覆盖。对门固定 1000（源码/二进制一致）",
        FCVAR_NONE, true, 0.0, true, 5000.0);
    g_hFollowZWitchDamage = CreateConVar("witch_control_follow_z_witch_damage", "0",
        "1 = 爪击伤害改用服务器 z_witch_damage。注意：逆向核对显示出货服务器爪击硬编码 100，不读该 ConVar；仅当你确实想用它当自定义伤害时开",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hClawBypassHooks = CreateConVar("witch_control_claw_bypass_hooks", "0",
        "0 = 爪击伤害走服务器 OnTakeDamage 钩子（与 l4d2_ultra_witch / l4d_witch_damage 兼容，默认）；1 = 绕过钩子直接结算（调试/独立使用）",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hLadder = CreateConVar("witch_control_ladder", "1",
        "1 = 允许按 W 对着梯子往上爬", FCVAR_NONE, true, 0.0, true, 1.0);
    g_hLadderSpeed = CreateConVar("witch_control_ladder_speed", "200",
        "爬梯上升速度（单位/秒）", FCVAR_NONE, true, 20.0, true, 600.0);
    g_hEnrageTime = CreateConVar("witch_control_enrage_time", "5.0",
        "被生还者打中后的激怒加速持续时间（秒）；期间移动速度 = z_witch_speed（默认 300）；0=不加速",
        FCVAR_NONE, true, 0.0, true, 60.0);
    g_hEnrageSound = CreateConVar("witch_control_enrage_sound", "1",
        "1 = 被生还者打中时播放原版女巫激怒音效（WitchZombie.Rage / GrowlHigh）",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hShowHealth = CreateConVar("witch_control_show_health", "1",
        "1 = 屏幕中央持续显示受控女巫的血量",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hAudioAnchor = CreateConVar("witch_control_audio_anchor", "1",
        "1 = 隐形本体跟随女巫上方（保证听觉位置）；0 = 不动本体（若生还者打不到感染者/推不动，用它隔离问题）",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hMaxTime = CreateConVar("witch_control_max_time", "0",
        "最长接管秒数（0 = 不限）", FCVAR_NONE, true, 0.0, true, 3600.0);
    g_hThirdPerson = CreateConVar("witch_control_thirdperson", "1",
        "1 = 第三人称跟随相机；0 = 第一人称",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hTPDistance = CreateConVar("witch_control_tp_distance", "130",
        "第三人称相机在女巫身后多远", FCVAR_NONE, true, 40.0, true, 400.0);
    g_hTPHeight = CreateConVar("witch_control_tp_height", "80",
        "第三人称相机在女巫基点上方多高", FCVAR_NONE, true, 0.0, true, 200.0);
    g_hHint = CreateConVar("witch_control_hint", "1",
        "1 = 女巫刷新时给感染者显示按 E 接管的提示", FCVAR_NONE, true, 0.0, true, 1.0);
    g_hDebug = CreateConVar("witch_control_debug", "0",
        "调试日志：0=完全关闭（默认）；1=关键事件；2=每帧状态",
        FCVAR_NONE, true, 0.0, true, 2.0);
    g_hChat = CreateConVar("witch_control_chat", "0",
        "1 = 测试/关键信息同时发到相关玩家聊天；0 = 只写服务器控制台（默认，正式服用）",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hSeqBase = CreateConVar("witch_control_seq_base", "1",
        "运行时序列 = anim_witch 表索引 + 本值（当前 L4D2 模型实测为 1）",
        FCVAR_NONE, true, 0.0, true, 8.0);

    g_hSpeed.AddChangeHook(OnCvarChanged);
    g_hClawDamage.AddChangeHook(OnCvarChanged);
    g_hFollowZWitchDamage.AddChangeHook(OnCvarChanged);
    g_hClawBypassHooks.AddChangeHook(OnCvarChanged);
    g_hLadder.AddChangeHook(OnCvarChanged);
    g_hLadderSpeed.AddChangeHook(OnCvarChanged);
    g_hEnrageTime.AddChangeHook(OnCvarChanged);
    g_hEnrageSound.AddChangeHook(OnCvarChanged);
    g_hShowHealth.AddChangeHook(OnCvarChanged);
    g_hAudioAnchor.AddChangeHook(OnCvarChanged);
    g_hMaxTime.AddChangeHook(OnCvarChanged);
    g_hThirdPerson.AddChangeHook(OnCvarChanged);
    g_hTPDistance.AddChangeHook(OnCvarChanged);
    g_hTPHeight.AddChangeHook(OnCvarChanged);
    g_hHint.AddChangeHook(OnCvarChanged);
    g_hDebug.AddChangeHook(OnCvarChanged);
    g_hChat.AddChangeHook(OnCvarChanged);
    g_hSeqBase.AddChangeHook(OnCvarChanged);
    OnCvarChanged(g_hSpeed, "", "");

    RegAdminCmd("sm_witchseq", Cmd_WitchSeq, ADMFLAG_CHEATS, "女巫控制：打印受控女巫的完整状态");
    RegAdminCmd("sm_witchtest", Cmd_WitchTest, ADMFLAG_CHEATS,
        "女巫控制测试：dump|anim <n>|off|scan [from] [to]|ai|spawn|claw");
    RegConsoleCmd("sm_witchrelease", Cmd_WitchRelease, "解除自己当前的女巫控制");

    HookEvent("round_start", Event_RoundStart);
    HookEvent("witch_spawn", Event_WitchSpawned);
    AddNormalSoundHook(SoundHook);

    if (g_hDebug.IntValue > 0)
        OpenDebugLog();

    ScanExistingWitches();
    ServerMessage("witch_control 已加载：seq_base=%d 视角=%s actions=%s 调试=%d 聊天=%d",
        g_iSeqBase, g_bThirdPerson ? "第三人称" : "第一人称",
        g_bActions ? "可用" : "不可用（AI 抑制关闭）",
        g_hDebug.IntValue, g_hChat.IntValue);
    LogDebug(0, 1, 0.0, "anim_witch 表：0=Standing_Idle 1=Idle_Standing_Crying 2=Idle_Standing 3=Idle_Sitting 16=Melee_01 26=Agitated 51=Jump_01 53=Fall_05 69=Ladder_Ascend");
}

public void OnPluginEnd()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        CleanupHintSession(client);
    }

    int restored = 0;
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!g_bControl[client])
            continue;

        int witch = GetClientWitch(client);
        if (IsValidEntity(witch))
        {
            SetTargetOverrideIgnore(witch, false);
            SDKUnhook(witch, SDKHook_ThinkPost, WitchThinkPost);
            SDKUnhook(witch, SDKHook_OnTakeDamageAlivePost, OnWitchDamagedPost);
        }

        DetachCamera(client, true);
        if (IsClientInGame(client))
            RestorePlayer(client);
        ClearState(client);
        restored++;
    }

    if (g_hWitchWander != null)
        g_hWitchWander.SetBool(g_bWanderBackup);

    ServerMessage("插件卸载：已还原 %d 个控制中的玩家，witch_force_wander 已恢复", restored);
    CloseDebugLog();
}

public void OnMapEnd()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        // 这些 timer 都带 TIMER_FLAG_NO_MAPCHANGE, 换图时已由 SourceMod 销毁.
        // 这里只清状态/句柄, 不 delete timer, 不删实体, 不下发 ClientCommand.
        CleanupHintSession(client, false);
    }
}

public void OnClientDisconnect(int client)
{
    CleanupHintSession(client);

    if (!g_bControl[client])
        return;

    int witch = GetClientWitch(client);
    if (IsValidEntity(witch))
    {
        SetTargetOverrideIgnore(witch, false);   // 断线也要让 target_override 重新接管这只女巫
        SDKUnhook(witch, SDKHook_ThinkPost, WitchThinkPost);
        SDKUnhook(witch, SDKHook_OnTakeDamageAlivePost, OnWitchDamagedPost);
    }

    int camera = GetClientCamera(client);
    if (IsValidEntity(camera))
        RemoveEntity(camera);

    ClearState(client);
}

public void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_fWalkSpeed   = g_hSpeed.FloatValue;
    g_fClawDamage  = g_hClawDamage.FloatValue;
    g_bFollowZWitchDamage = g_hFollowZWitchDamage.BoolValue;
    g_bClawBypassHooks = g_hClawBypassHooks.BoolValue;
    g_bLadder      = g_hLadder.BoolValue;
    g_fLadderSpeed = g_hLadderSpeed.FloatValue;
    g_fEnrageTime  = g_hEnrageTime.FloatValue;
    g_bEnrageSound = g_hEnrageSound.BoolValue;
    g_bShowHealth  = g_hShowHealth.BoolValue;
    g_bAudioAnchor = g_hAudioAnchor.BoolValue;
    g_iMaxTime     = g_hMaxTime.IntValue;
    g_bThirdPerson = g_hThirdPerson.BoolValue;
    g_iTPDistance  = g_hTPDistance.IntValue;
    g_iTPHeight    = g_hTPHeight.IntValue;
    g_bHintOn      = g_hHint.BoolValue;
    g_bChatOn      = g_hChat.BoolValue;
    g_iSeqBase     = g_hSeqBase.IntValue;

    // debug=0 时不建/不写日志文件
    if (g_hDebug.IntValue > 0)
        OpenDebugLog();
    else
        CloseDebugLog();
}

/* ==================================================================
 * gamedata / SDKCall
 * ================================================================== */
bool LoadGameData()
{
    GameData gamedata = new GameData("witch_control");
    if (gamedata == null)
    {
        LogError("找不到 gamedata/witch_control.txt");
        return false;
    }

    bool ok = true;

    StartPrepSDKCall(SDKCall_Entity);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "CBaseEntity::MyNextBotPointer"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hGetNextBot = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 CBaseEntity::MyNextBotPointer");
    if (g_hGetNextBot == null) ok = false;

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "INextBot::GetLocomotionInterface"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hGetLocomotion = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 INextBot::GetLocomotionInterface");
    if (g_hGetLocomotion == null) ok = false;

    // IBody* INextBot::GetBodyInterface(void) const
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "INextBot::GetBodyInterface"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hGetBodyInterface = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 INextBot::GetBodyInterface");
    if (g_hGetBodyInterface == null) ok = false;

    // void IBody::SetDesiredPosture(PostureType) —— 接管时强制站立
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "IBody::SetDesiredPosture"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        g_hSetDesiredPosture = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 IBody::SetDesiredPosture");
    if (g_hSetDesiredPosture == null) ok = false;

    // IBody::PostureType IBody::GetDesiredPosture(void) const
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "IBody::GetDesiredPosture"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hGetDesiredPosture = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 IBody::GetDesiredPosture");
    if (g_hGetDesiredPosture == null) ok = false;

    // void ILocomotion::Reset(void)
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "ILocomotion::Reset"))
        g_hLocomotionReset = EndPrepSDKCall();
    else LogError("gamedata 缺少 ILocomotion::Reset");
    if (g_hLocomotionReset == null) ok = false;

    // void ILocomotion::Jump(void) —— 必须走引擎自己的 Jump：
    // 它会设置 m_isJumping，UpdateGroundConstraint 才会用 DidJustJump() 跳过贴地吸附；
    // 直接塞 z 加速度会被贴地约束清零（这就是"跳不起来"的根因）。
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "ILocomotion::Jump"))
        g_hLocomotionJump = EndPrepSDKCall();
    else LogError("gamedata 缺少 ILocomotion::Jump");
    if (g_hLocomotionJump == null) ok = false;

    // void ZombieBotLocomotion::SetAcceleration(const Vector&)
    // 注意：它不是 ILocomotion 的虚函数，而是 ZombieBotLocomotion 新增的虚函数
    // （zombiebotlocomotion.h:77）；女巫的 locomotion 正好是 WitchLocomotion。
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "ZombieBotLocomotion::SetAcceleration"))
    {
        PrepSDKCall_AddParameter(SDKType_Vector, SDKPass_ByRef);
        g_hSetAcceleration = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 ZombieBotLocomotion::SetAcceleration");
    if (g_hSetAcceleration == null) ok = false;

    // bool ILocomotion::ClimbUpToLedge(const Vector&, const Vector&, const CBaseEntity*)
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "ILocomotion::ClimbUpToLedge"))
    {
        PrepSDKCall_AddParameter(SDKType_Vector, SDKPass_ByRef);
        PrepSDKCall_AddParameter(SDKType_Vector, SDKPass_ByRef);
        PrepSDKCall_AddParameter(SDKType_CBaseEntity, SDKPass_Pointer);
        PrepSDKCall_SetReturnInfo(SDKType_Bool, SDKPass_Plain);
        g_hClimbUpToLedge = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 ILocomotion::ClimbUpToLedge");
    if (g_hClimbUpToLedge == null) ok = false;

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "ILocomotion::IsClimbingUpToLedge"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_Bool, SDKPass_Plain);
        g_hIsClimbingUpToLedge = EndPrepSDKCall();
    }
    else LogError("gamedata 缺少 ILocomotion::IsClimbingUpToLedge");
    if (g_hIsClimbingUpToLedge == null) ok = false;

    delete gamedata;
    return ok;
}

/* ==================================================================
 * 按键 / 接管
 * ================================================================== */
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float velocity[3],
    float angles[3], int &weapon, int &subtype, int &cmdnum, int &tickcount, int &seed, int mouse[2])
{
    if (!IsValidClient(client) || IsFakeClient(client))
        return Plugin_Continue;

    int raw = buttons;
    int prev = g_iButtons[client];
    bool infected = (GetClientTeam(client) == TEAM_INFECTED);
    bool tank = infected && GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_TANK;
    bool ghost = infected && GetEntProp(client, Prop_Send, "m_isGhost") != 0;

    if (!infected || tank)
    {
        if (g_bControl[client])
            ReleaseControl(client, !infected ? "离开感染者队伍" : "变成坦克");
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }

    if (ghost)
    {
        if (g_bControl[client])
            ReleaseControl(client, "进入灵魂状态");
        if ((raw & IN_USE) && !(prev & IN_USE))
            ShowNeedAliveNotice(client);
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }

    if (!IsPlayerAlive(client))
    {
        if ((raw & IN_USE) && !(prev & IN_USE))
            ShowNeedAliveNotice(client);

        if (g_bControl[client])
        {
            if (g_fDeadSince[client] == 0.0)
            {
                g_fDeadSince[client] = GetGameTime();
                g_iButtons[client] = raw;
                return Plugin_Continue;
            }
            if (GetGameTime() - g_fDeadSince[client] < 0.5)
            {
                g_iButtons[client] = raw;
                return Plugin_Continue;
            }
            ReleaseControl(client, "人物死亡");
        }
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }
    g_fDeadSince[client] = 0.0;

    if (!g_bControl[client])
    {
        if ((raw & IN_USE) && !(prev & IN_USE))
            TryTakeControl(client);
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }

    // ---- 已接管 ----
    int witch = GetClientWitch(client);

    if (!IsValidEntity(witch) || GetEntProp(witch, Prop_Data, "m_iHealth") <= 0)
    {
        if (g_fWitchLostSince[client] == 0.0)
        {
            g_fWitchLostSince[client] = GetGameTime();
            g_iButtons[client] = raw;
            return Plugin_Continue;
        }
        if (GetGameTime() - g_fWitchLostSince[client] < 0.4)
        {
            g_iButtons[client] = raw;
            return Plugin_Continue;
        }
        // 女巫是被打死的（血量到 0）才处死操控者；实体被别的原因移除则不追罚
        bool bWitchDied = IsValidEntity(witch) && GetEntProp(witch, Prop_Data, "m_iHealth") <= 0;
        ReleaseControl(client, "女巫消失或死亡");
        if (bWitchDied)
            KillWitchControllerInfected(client);
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }
    g_fWitchLostSince[client] = 0.0;

    if (g_iMaxTime > 0 && (GetGameTime() - g_fControlStart[client]) >= float(g_iMaxTime))
    {
        ReleaseControl(client, "到达最长接管时间");
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }

    if ((raw & IN_USE) && !(prev & IN_USE))
    {
        ReleaseControl(client, "玩家主动解除");
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }

    bool changed = false;

    // 让隐形本体的位置跟住女巫：引擎的听觉位置取玩家本体，
    // 本体留在原地会导致女巫附近的音效全部衰减到听不见。
    SyncHiddenBody(client, witch);

    // 取消姿态切换：玩家操控的女巫固定站立
    g_bMoving[client] = (raw & (IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT)) != 0;

    if ((raw & IN_ATTACK) && !(prev & IN_ATTACK))
        DoClaw(client, witch);

    if ((raw & IN_ATTACK2) && !(prev & IN_ATTACK2))
        TryClimbLedge(client, witch, angles);

    // 跳跃：交给引擎 ILocomotion::Jump()（设置 m_isJumping + 起跳速度 + 跳动作）
    bool jumpNow = (raw & IN_JUMP) && !(prev & IN_JUMP) && IsWitchGrounded(witch);
    if (jumpNow)
        DoJump(client, witch);

    // 清掉会驱动玩家本体（隐形 noclip）的按键
    int clear = IN_ATTACK | IN_ATTACK2 | IN_JUMP | IN_DUCK |
                IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT;
    if (buttons & clear)
    {
        buttons &= ~clear;
        changed = true;
    }

    // 女巫朝向跟随鼠标 yaw
    float yaw[3];
    yaw[0] = 0.0;
    yaw[1] = angles[1];
    yaw[2] = 0.0;
    TeleportEntity(witch, NULL_VECTOR, yaw, NULL_VECTOR);

    if (IsClimbingUpToLedge(witch))
    {
        UpdateCamera(client, witch, angles);
        UpdateHealthHud(client, witch);
        g_iButtons[client] = raw;
        return changed ? Plugin_Changed : Plugin_Continue;
    }

    ApplyMovement(client, witch, raw, angles[1]);

    UpdateCamera(client, witch, angles);
    UpdateHealthHud(client, witch);

    g_iButtons[client] = raw;
    return changed ? Plugin_Changed : Plugin_Continue;
}

// 死亡/灵魂状态按 E 时，明确告诉玩家为什么不能扮演
void ShowNeedAliveNotice(int client)
{
    PrintToChat(client, "%T", "WitchNeedAlive", client);
    PrintHintText(client, "%T", "WitchNeedAlive", client);
}

void TryTakeControl(int client)
{
    if (!CanControlWitchClient(client))
    {
        // 死亡 / 灵魂状态的感染者在按 E 时给一次明确提示；其他阵营不提示
        if (IsInfected(client) && (!IsPlayerAlive(client) || GetEntProp(client, Prop_Send, "m_isGhost") != 0))
            ShowNeedAliveNotice(client);
        return;
    }

    int witch = GetClientAimTarget(client, false);
    if (!IsValidEntity(witch))
        return;
    if (witch <= 0 || witch >= MAX_WITCH_ENTS)
        return;

    char cls[16];
    GetEntityClassname(witch, cls, sizeof(cls));
    if (!StrEqual(cls, "witch"))
        return;

    float eye[3], wpos[3];
    GetClientEyePosition(client, eye);
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", wpos);
    if (GetVectorDistance(eye, wpos) > 300.0)
        return;

    int owner = GetWitchOwner(witch);
    if (owner != -1)
    {
        char name[MAX_NAME_LENGTH];
        GetClientName(owner, name, sizeof(name));
        PrintToChat(client, "%T", "WitchBeenTaken", client, name);
        return;
    }

    if (GetEntProp(witch, Prop_Data, "m_iHealth") <= 0)
        return;

    // 已经被生还者攻击过的女巫不能再接管。血量兜底只用于没有收到伤害回调的
    // 存量/异常掉血；其他 SI 或环境造成的伤害不应被误判成生还者攻击。
    int maxhp = GetEntProp(witch, Prop_Data, "m_iMaxHealth");
    int hp = GetEntProp(witch, Prop_Data, "m_iHealth");
    if (g_bWitchAttacked[witch]
        || (!g_bWitchNonSurvivorDamaged[witch] && maxhp > 0 && hp < maxhp))
    {
        PrintToChat(client, "%T", "WitchAttacked", client);
        PrintHintText(client, "%T", "WitchAttacked", client);
        return;
    }

    // 被激怒 / 正在攻击都可以接管：
    // 接管后 SuppressWitchActions 会把 WitchAttack / WitchRetreat / WitchBurn 等
    // 直接结束（DONE），把 WitchIdle / WitchAngry / WitchWander 冻结，
    // 并每 tick 把 m_rage 清零，所以不会出现 AI 和玩家抢实体的情况。

    SetClientWitch(client, witch);
    // 兼容：让 witch_target_override 跳过这只女巫（否则它会每帧 TeleportEntity 抢走移动）
    SetTargetOverrideIgnore(witch, true);
    ForceStandPosture(witch);   // 接管瞬间先让 IBody 目标姿态 = STAND
    BackupPlayer(client);
    HidePlayer(client);

    g_bControl[client]       = true;
    g_fControlStart[client]  = GetGameTime();
    g_fWitchLostSince[client] = 0.0;
    g_fDeadSince[client]     = 0.0;
    g_fAttackUntil[client]   = 0.0;
    g_fNextClaw[client]      = 0.0;
    g_iSeqWant[client]       = -1;
    g_iStomp[client]         = 0;
    g_bMoving[client]        = false;
    g_bOnLadder[client]      = false;
    g_iButtons[client]       = 0;

    // 接管即站立，不再提供坐姿切换
    CreateAndEnableCamera(client);
    SDKHook(witch, SDKHook_ThinkPost, WitchThinkPost);
    SDKHook(witch, SDKHook_OnTakeDamageAlivePost, OnWitchDamagedPost);
    SuppressWitchActions(witch, client);
    ShowControlHints(client);

    char model[128];
    GetWitchModel(witch, model, sizeof(model));
    int seq = GetEntProp(witch, Prop_Send, "m_nSequence");
    TestMessage(client, client, "接管 witch#%d：模型=%s 血量=%d 当前序列=%d(anim_witch[%d]) 姿态=站 seq_base=%d",
        witch, model, GetEntProp(witch, Prop_Data, "m_iHealth"), seq, seq - g_iSeqBase, g_iSeqBase);
}

void ReleaseControl(int client, const char[] reason)
{
    if (!g_bControl[client])
        return;

    int witch = GetClientWitch(client);
    if (IsValidEntity(witch))
    {
        SetTargetOverrideIgnore(witch, false);   // 交还移动权给 witch_target_override
        SDKUnhook(witch, SDKHook_ThinkPost, WitchThinkPost);
        SDKUnhook(witch, SDKHook_OnTakeDamageAlivePost, OnWitchDamagedPost);
    }

    // 源码 trigger 相机：Disable 只在玩家 IsAlive() 时才复位视角，所以先关相机
    DetachCamera(client, true);

    if (IsClientInGame(client))
    {
        RestorePlayer(client);
        PrintToChat(client, "[女巫] 解除控制：%s", reason);
    }

    LogDebug(client, 1, 0.0, "解除接管：%s（已接管 %.1f 秒）", reason,
        g_fControlStart[client] > 0.0 ? GetGameTime() - g_fControlStart[client] : 0.0);
    TestMessage(client, client, "解除控制：%s（接管 %.1f 秒）", reason,
        g_fControlStart[client] > 0.0 ? GetGameTime() - g_fControlStart[client] : 0.0);

    CleanupHintSession(client);
    ClearState(client);
}

void ClearState(int client)
{
    g_iWitch[client]    = -1;
    g_iCamera[client]   = -1;
    g_iButtons[client]  = 0;
    g_iSeqWant[client]  = -1;
    g_iStomp[client]    = 0;
    g_bControl[client]  = false;
    g_bMoving[client]   = false;
    g_bOnLadder[client] = false;
    g_fControlStart[client]    = 0.0;
    g_fAttackUntil[client]     = 0.0;
    g_fNextClaw[client]        = 0.0;
    g_fWitchLostSince[client]  = 0.0;
    g_fDeadSince[client]       = 0.0;
    g_fEnragedUntil[client]    = 0.0;
    g_fNextRageSound[client]   = 0.0;
    g_fNextHealthHud[client]   = 0.0;
    g_iSeqOverride[client]     = -1;
    g_fOverrideUntil[client]   = 0.0;

    if (g_iScanClient == client)
    {
        if (g_hScanTimer != null)
        {
            delete g_hScanTimer;
            g_hScanTimer = null;
        }
        g_iScanClient = -1;
    }
}

/* ==================================================================
 * 玩家本体：备份 / 隐藏 / 恢复
 * ================================================================== */
void BackupPlayer(int client)
{
    g_iTakedamageBak[client]    = GetEntProp(client, Prop_Data, "m_takedamage");
    g_iFlagsBak[client]         = GetEntityFlags(client);
    g_iMoveTypeBak[client]      = view_as<int>(GetEntityMoveType(client));
    g_iRenderModeBak[client]    = view_as<int>(GetEntityRenderMode(client));
    g_iDrawViewmodelBak[client] = GetEntProp(client, Prop_Send, "m_bDrawViewmodel");
    g_iSolidTypeBak[client]     = GetEntProp(client, Prop_Send, "m_nSolidType");
    if (g_iSolidTypeBak[client] <= 0)
        g_iSolidTypeBak[client] = 2;   // 兜底：玩家原本是 SOLID_BBOX，避免还原成非实心
    g_iSolidFlagsBak[client]    = GetEntProp(client, Prop_Data, "m_usSolidFlags");
    GetEntityRenderColor(client, g_iColorBak[client][0], g_iColorBak[client][1],
        g_iColorBak[client][2], g_iColorBak[client][3]);
    GetClientAbsOrigin(client, g_fOriginBak[client]);
    GetClientAbsAngles(client, g_fAnglesBak[client]);

    int weapon = GetEntPropEnt(client, Prop_Data, "m_hActiveWeapon");
    g_iWeaponBak[client] = IsValidEntity(weapon) ? EntIndexToEntRef(weapon) : -1;
}

// 让隐形本体跟住女巫：引擎的听觉位置取玩家本体，本体留在原地会导致
// 女巫附近的音效全部衰减到听不见。
void SyncHiddenBody(int client, int witch)
{
    if (!g_bAudioAnchor)
        return;

    if (!IsValidEntity(witch))
        return;

    float pos[3], zero[3] = { 0.0, 0.0, 0.0 };
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", pos);

    // 放在女巫头顶上方：既能让听觉位置贴近女巫，又避开生还者子弹/推搡的
    // 目标搜索（否则会选中这个无敌的隐形玩家，女巫既不掉血也推不动）。
    pos[2] += 160.0;

    TeleportEntity(client, pos, NULL_VECTOR, zero);

    // 本体只是听觉锚点，必须非实心：否则生还者的子弹/推搡会先打到这个
    // 无敌的隐形玩家，导致女巫本体既吃不到伤害也推不动。
    // SOLID_NONE(0) + FSOLID_NOT_SOLID(0x4)；玩家实体可能被引擎重置，所以每 tick 写。
    SetEntProp(client, Prop_Send, "m_nSolidType", 0);
    SetEntProp(client, Prop_Data, "m_usSolidFlags", 0x0004);
}

void HidePlayer(int client)
{
    // MOVETYPE_NOCLIP：CGameMovement::PlayerMove 对 NOCLIP 跳过 CheckStuck，
    // 人物不会被判卡住（旧版 15 秒后 CommitSuicide 的根因）
    SetEntityMoveType(client, MOVETYPE_NOCLIP);
    SetEntityRenderMode(client, RENDER_NONE);

    SetEntProp(client, Prop_Data, "m_takedamage", 0, 1);
    SetEntProp(client, Prop_Send, "m_fFlags", GetEntityFlags(client) | FL_GODMODE);
    SetEntProp(client, Prop_Send, "m_bDrawViewmodel", 0, 1);

    // 非实心：见 SyncHiddenBody 的说明
    SetEntProp(client, Prop_Send, "m_nSolidType", 0);
    SetEntProp(client, Prop_Data, "m_usSolidFlags", 0x0004);

    // 清掉残余速度，避免 noclip 本体继续飘
    float zero[3] = { 0.0, 0.0, 0.0 };
    TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, zero);

    int weapon = EntRefToEntIndex(g_iWeaponBak[client]);
    if (IsValidEntity(weapon))
        SetEntityRenderMode(weapon, RENDER_NONE);
}

void RestorePlayer(int client)
{
    bool alive = IsPlayerAlive(client);

    // 死亡状态下不要改回 MOVETYPE_WALK / 传送，避免和引擎的死亡流程打架
    if (alive)
        SetEntityMoveType(client, view_as<MoveType>(g_iMoveTypeBak[client]));

    SetEntityRenderColor(client, g_iColorBak[client][0], g_iColorBak[client][1],
        g_iColorBak[client][2], g_iColorBak[client][3]);
    // 先 color 再 mode：SetEntityRenderColor 在 alpha != 255 时可能会改 mode
    SetEntityRenderMode(client, view_as<RenderMode>(g_iRenderModeBak[client]));

    SetEntProp(client, Prop_Data, "m_takedamage", g_iTakedamageBak[client], 1);
    SetEntProp(client, Prop_Send, "m_nSolidType", g_iSolidTypeBak[client]);
    SetEntProp(client, Prop_Data, "m_usSolidFlags", g_iSolidFlagsBak[client]);
    SetEntProp(client, Prop_Send, "m_fFlags", g_iFlagsBak[client]);
    SetEntProp(client, Prop_Send, "m_bDrawViewmodel", g_iDrawViewmodelBak[client], 1);

    int weapon = EntRefToEntIndex(g_iWeaponBak[client]);
    if (IsValidEntity(weapon))
        SetEntityRenderMode(weapon, RENDER_NORMAL);
    g_iWeaponBak[client] = -1;

    if (alive)
        TeleportPlayerSafe(client);
}

// 解除接管时不能把人直接丢回"可能已经被女巫占住"的原点，
// 否则 CGameMovement::CheckStuck 会把他随机弹开，极端情况 15 秒后自杀。
void TeleportPlayerSafe(int client)
{
    static const float offsets[][] =
    {
        { 0.0, 0.0, 0.0 },
        { 0.0, 0.0, 16.0 },
        { 0.0, 0.0, 32.0 },
        { 0.0, 0.0, 64.0 },
        { 48.0, 0.0, 0.0 },
        { -48.0, 0.0, 0.0 },
        { 0.0, 48.0, 0.0 },
        { 0.0, -48.0, 0.0 }
    };

    float mins[3] = { -16.0, -16.0, 0.0 };
    float maxs[3] = { 16.0, 16.0, 72.0 };

    for (int i = 0; i < sizeof(offsets); i++)
    {
        float cand[3];
        cand[0] = g_fOriginBak[client][0] + offsets[i][0];
        cand[1] = g_fOriginBak[client][1] + offsets[i][1];
        cand[2] = g_fOriginBak[client][2] + offsets[i][2];

        float start[3];
        start[0] = cand[0];
        start[1] = cand[1];
        start[2] = cand[2] + 1.0;

        Handle trace = TR_TraceHullFilterEx(start, cand, mins, maxs, MASK_PLAYERSOLID,
            TraceFilterIgnoreClient, client);
        bool free = !TR_DidHit(trace);
        delete trace;

        if (free)
        {
            TeleportEntity(client, cand, g_fAnglesBak[client], NULL_VECTOR);
            return;
        }
    }

    // 都不行就仍然送回去，交给引擎处理
    TeleportEntity(client, g_fOriginBak[client], g_fAnglesBak[client], NULL_VECTOR);
}

public bool TraceFilterIgnoreClient(int entity, int contentsMask, int data)
{
    return entity != data;
}

/* ==================================================================
 * 相机：point_viewcontrol
 * ------------------------------------------------------------------
 * triggers.cpp CTriggerCamera：
 *  - Spawn 后 m_state=USE_OFF → UpdateTransmitState 返回 FL_EDICT_DONTSEND，
 *    客户端收不到；
 *  - InputEnable 才置 USE_ON、SetViewEntity(this)、关 viewmodel、并
 *    dispatch transmit（FL_EDICT_ALWAYS）；
 *  - InputDisable 只在玩家 IsAlive() 时恢复视角。
 * 因此必须 AcceptEntityInput(camera, "Enable", client)，不能只写 m_hViewEntity。
 * ================================================================== */
void CreateAndEnableCamera(int client)
{
    int camera = CreateEntityByName("point_viewcontrol");
    if (camera == -1)
    {
        LogError("[witch_control] 无法创建 point_viewcontrol");
        return;
    }

    DispatchSpawn(camera);
    if (!IsValidEntity(camera))
    {
        TestMessage(client, client, "相机创建失败：point_viewcontrol DispatchSpawn 后被移除");
        return;
    }
    SetClientCamera(client, camera);

    // 显式给空的字符串参数：CTriggerCamera::InputEnable 会读 inputdata.value.String()
    // 并检查首字符，variant 类型不对可能读到空指针。
    SetVariantString("");
    AcceptEntityInput(camera, "Enable", client, camera);

    SetClientViewEntity(client, camera);
    SetEntPropEnt(client, Prop_Send, "m_hViewEntity", camera);
    SetEntProp(client, Prop_Send, "m_bDrawViewmodel", 0, 1);

    float angles[3];
    GetClientEyeAngles(client, angles);
    UpdateCamera(client, GetClientWitch(client), angles);

    LogDebug(client, 1, 0.0, "相机 #%d 已 Enable（point_viewcontrol 已进入 USE_ON 并传输）", camera);
}

void DetachCamera(int client, bool restoreView)
{
    int camera = GetClientCamera(client);
    if (IsValidEntity(camera))
    {
        if (IsClientInGame(client) && IsPlayerAlive(client))
        {
            SetVariantString("");
            AcceptEntityInput(camera, "Disable", client, camera);
        }
        RemoveEntity(camera);
    }
    SetClientCamera(client, -1);

    if (restoreView && IsClientInGame(client))
    {
        SetClientViewEntity(client, client);
        SetEntPropEnt(client, Prop_Send, "m_hViewEntity", -1);
        SetEntProp(client, Prop_Send, "m_bDrawViewmodel", 1, 1);
    }
}

void UpdateCamera(int client, int witch, const float viewAngles[3])
{
    int camera = GetClientCamera(client);
    if (!IsValidEntity(camera) || !IsValidEntity(witch))
        return;

    float wpos[3], pos[3], fwd[3];
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", wpos);

    float yaw[3];
    yaw[0] = 0.0;
    yaw[1] = viewAngles[1];
    yaw[2] = 0.0;
    GetAngleVectors(yaw, fwd, NULL_VECTOR, NULL_VECTOR);

    float eyeZ = 58.0;

    if (!g_bThirdPerson)
    {
        pos[0] = wpos[0] + fwd[0] * 16.0;
        pos[1] = wpos[1] + fwd[1] * 16.0;
        pos[2] = wpos[2] + eyeZ;
    }
    else
    {
        pos[0] = wpos[0] - fwd[0] * float(g_iTPDistance);
        pos[1] = wpos[1] - fwd[1] * float(g_iTPDistance);
        pos[2] = wpos[2] + float(g_iTPHeight);
        if (pos[2] < wpos[2] + 20.0)
            pos[2] = wpos[2] + 20.0;
    }

    TeleportEntity(camera, pos, viewAngles, NULL_VECTOR);
}

/* ==================================================================
 * 女巫动作
 * ================================================================== */
bool IsEnraged(int client)
{
    return (client > 0 && client <= MaxClients && g_fEnragedUntil[client] > GetGameTime());
}

// 移动速度：激怒 = z_witch_speed（默认 300）；否则 0 = 跟随
// witch_target_override_followsurvivor_speed（默认 55），>0 = 插件绝对速度
float GetWalkSpeed(int client)
{
    if (IsEnraged(client))
    {
        float runSpeed = (g_hWitchRunSpeed != null) ? g_hWitchRunSpeed.FloatValue : 300.0;
        if (runSpeed > 0.0)
            return runSpeed;
    }

    if (g_fWalkSpeed > 0.0)
        return g_fWalkSpeed;

    // 兼容 witch_control 先于 witch_target_override 加载的情况：运行时补找一次
    if (g_hTargetOverrideSpeed == null)
        g_hTargetOverrideSpeed = FindConVar("witch_target_override_followsurvivor_speed");

    if (g_hTargetOverrideSpeed != null)
    {
        float s = g_hTargetOverrideSpeed.FloatValue;
        if (s > 0.0)
            return s;
    }

    return 55.0;
}

// 屏幕中央显示受控女巫血量（4Hz，避免刷屏）
void UpdateHealthHud(int client, int witch)
{
    if (!g_bShowHealth || !IsValidEntity(witch))
        return;

    float now = GetGameTime();
    if (now < g_fNextHealthHud[client])
        return;

    g_fNextHealthHud[client] = now + 0.25;

    int hp = GetEntProp(witch, Prop_Data, "m_iHealth");
    int maxhp = GetEntProp(witch, Prop_Data, "m_iMaxHealth");
    if (maxhp <= 0)
        maxhp = hp;

    PrintCenterText(client, "女巫血量 %d / %d%s", hp, maxhp, IsEnraged(client) ? "  [激怒]" : "");
}

// 受生还者伤害：原版激怒音效 + 激怒加速（速度 = z_witch_speed）
public void OnWitchDamagedPost(int witch, int attacker, int inflictor, float damage, int damagetype)
{
    int owner = GetWitchOwner(witch);
    if (owner == -1 || damage <= 0.0)
        return;

    // 这一下把女巫打死了：立刻解除接管，并按需求处死操控者的特感
    // （不等玩家跑命令里那 0.4 秒的丢失宽限，免得死了的女巫还能再被操作几帧）
    if (IsValidEntity(witch) && GetEntProp(witch, Prop_Data, "m_iHealth") <= 0)
    {
        ReleaseControl(owner, "女巫死亡");
        KillWitchControllerInfected(owner);
        return;
    }

    if (attacker < 1 || attacker > MaxClients || !IsClientInGame(attacker) || GetClientTeam(attacker) != TEAM_SURVIVOR)
        return;

    bool wasEnraged = IsEnraged(owner);

    if (g_fEnrageTime > 0.0)
        g_fEnragedUntil[owner] = GetGameTime() + g_fEnrageTime;

    if (g_bEnrageSound && GetGameTime() >= g_fNextRageSound[owner])
    {
        // 第一次被打：原版 Rage；持续被打：用 GrowlHigh（与 WitchAngry 的愤怒低吼一致）
        g_fNextRageSound[owner] = GetGameTime() + (wasEnraged ? 2.0 : 1.0);
        EmitSoundToAll(wasEnraged ? "WitchZombie.GrowlHigh" : "WitchZombie.Rage", witch);
    }

    // 受击立刻刷新中央血量
    g_fNextHealthHud[owner] = 0.0;
    UpdateHealthHud(owner, witch);

    LogDebug(owner, 1, 0.0, "受生还者#%d伤害 %.0f → 激怒 %.1f 秒（速度 %.0f）",
        attacker, damage, g_fEnrageTime, GetWalkSpeed(owner));
}

// ------------------------------------------------------------------
// 受控女巫死亡后处死操控者的特感（需求：
//   "操控的witch死亡后 处死玩家特感，注意处死 boomer 和 spitter 时
//    不要炸到生还者 / 口水酸液不要造成伤害"）。
// boomer 死亡会在尸体处自爆喷吐、spitter 死亡会在尸体处留下酸液，
// 所以这两类先把（已还原可见的）特感本体抬到生还者绝对够不到的高处再处死：
// 自爆半径与酸液范围都以尸体为中心，离开地面 4096 单位后不会命中任何生还者。
// 其它特感直接原地处死。
// ------------------------------------------------------------------
void KillWitchControllerInfected(int client)
{
    if (client <= 0 || client > MaxClients)
        return;
    if (!IsClientInGame(client) || IsFakeClient(client))
        return;
    if (GetClientTeam(client) != TEAM_INFECTED)
        return;
    if (!IsPlayerAlive(client))
        return;

    int iClass = GetEntProp(client, Prop_Send, "m_zombieClass");
    if (iClass == ZC_BOOMER || iClass == ZC_SPITTER)
    {
        float pos[3];
        GetClientAbsOrigin(client, pos);
        pos[2] += 4096.0;
        TeleportEntity(client, pos, NULL_VECTOR, NULL_VECTOR);
    }

    LogDebug(client, 1, 0.0, "受控女巫死亡，处死操控者特感（职业 %d）", iClass);
    ForcePlayerSuicide(client);
}

// NextBot 的落地判定用 GetGroundEntity()（m_hGroundEntity），FL_ONGROUND 只作兜底
bool IsWitchGrounded(int witch)
{
    if (!IsValidEntity(witch))
        return false;

    if (GetEntPropEnt(witch, Prop_Data, "m_hGroundEntity") != -1)
        return true;

    return (GetEntityFlags(witch) & FL_ONGROUND) != 0;
}

// 必须走引擎 ILocomotion::Jump()：它会设置 m_isJumping，
// 否则 UpdateGroundConstraint 会把我们塞的 z 速度当成"贴地"清零（跳不起来的根因）。
void DoJump(int client, int witch)
{
    if (g_hLocomotionJump == null)
        return;

    if (!IsWitchGrounded(witch))
        return;

    Address locomotion = GetLocomotion(witch);
    if (locomotion == Address_Null)
        return;

    SDKCall(g_hLocomotionJump, locomotion);
    LogDebug(client, 2, 0.0, "跳跃：ILocomotion::Jump()");
}

void SetWitchAcceleration(int witch, const float accel[3])
{
    Address locomotion = GetLocomotion(witch);
    if (locomotion == Address_Null)
        return;

    SDKCall(g_hSetAcceleration, locomotion, accel);
}

// 让下一 tick 的速度等于 want：a = (want - current) / dt
void SetDesiredVelocity(int witch, const float want[3], bool allowZ)
{
    float cur[3];
    GetEntPropVector(witch, Prop_Data, "m_vecAbsVelocity", cur);

    float dt = GetTickInterval();
    if (dt <= 0.0)
        dt = 0.015;

    float accel[3];
    accel[0] = (want[0] - cur[0]) / dt;
    accel[1] = (want[1] - cur[1]) / dt;
    accel[2] = allowZ ? (want[2] - cur[2]) / dt : 0.0;

    SetWitchAcceleration(witch, accel);
}

void ApplyMovement(int client, int witch, int raw, float viewYaw)
{
    float dir[3] = { 0.0, 0.0, 0.0 };
    if (raw & IN_FORWARD)
        dir[0] += 1.0;
    if (raw & IN_BACK)
        dir[0] -= 1.0;
    if (raw & IN_MOVERIGHT)
        dir[1] += 1.0;
    if (raw & IN_MOVELEFT)
        dir[1] -= 1.0;

    float fwd[3], right[3], want[3] = { 0.0, 0.0, 0.0 };
    float yaw[3];
    yaw[0] = 0.0;
    yaw[1] = viewYaw;
    yaw[2] = 0.0;
    GetAngleVectors(yaw, fwd, right, NULL_VECTOR);

    g_bOnLadder[client] = false;

    if (dir[0] != 0.0 || dir[1] != 0.0)
    {
        NormalizeVector(dir, dir);
        float speed = GetWalkSpeed(client);

        want[0] = (fwd[0] * dir[0] + right[0] * dir[1]) * speed;
        want[1] = (fwd[1] * dir[0] + right[1] * dir[1]) * speed;

        if (g_bLadder && (raw & IN_FORWARD) && TryLadder(witch, want))
        {
            g_bOnLadder[client] = true;
            SetDesiredVelocity(witch, want, true);
            return;
        }
    }

    SetDesiredVelocity(witch, want, false);
}

bool TryLadder(int witch, float want[3])
{
    float wpos[3], ang[3], fwd[3];
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", wpos);
    GetEntPropVector(witch, Prop_Send, "m_angRotation", ang);
    GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);

    static const char ladders[][] =
    {
        "func_useableladder", "func_simpleladder", "func_ladder"
    };

    float bestDist = 80.0;
    int best = -1;
    for (int c = 0; c < sizeof(ladders); c++)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, ladders[c])) != -1)
        {
            float epos[3];
            GetEntPropVector(ent, Prop_Send, "m_vecOrigin", epos);
            float dist = GetVectorDistance(wpos, epos);
            if (dist < bestDist)
            {
                bestDist = dist;
                best = ent;
            }
        }
    }

    if (best == -1)
        return false;

    // 必须大致朝着梯子（否则贴着梯子走路也会被吸上去）
    float epos2[3], to[3];
    GetEntPropVector(best, Prop_Send, "m_vecOrigin", epos2);
    to[0] = epos2[0] - wpos[0];
    to[1] = epos2[1] - wpos[1];
    to[2] = 0.0;
    if (GetVectorLength(to) < 0.1)
        return false;
    NormalizeVector(to, to);
    if (GetVectorDotProduct(fwd, to) < 0.5)
        return false;

    want[0] = to[0] * g_fLadderSpeed * 0.05;
    want[1] = to[1] * g_fLadderSpeed * 0.05;
    want[2] = g_fLadderSpeed;
    return true;
}

/* ==================================================================
 * 爪击：复刻 WitchSlashEnumerator（witch.cpp:488-625）
 *  - 半径 z_witch_attack_range（默认 60）；幸存者必须在正前方；
 *  - 对幸存者 100 DMG_SLASH，一次挥击只打 1 人；跳过已倒地者；
 *  - z_witch_always_kills=1 且非 Easy 时附加 DMG_FORCE_INCAPACITATE
 *    （= DMG_PARALYZE, 1<<15）；
 *  - 对 func_door_rotating / prop_door* 用 1000（源码 door->OnInfectedAttack）。
 * ================================================================== */
void DoClaw(int client, int witch)
{
    if (g_fNextClaw[client] > GetGameTime())
        return;

    g_fNextClaw[client] = GetGameTime() + 0.45;

    g_fAttackUntil[client] = GetGameTime() + 0.6;

    int victim = FindClawVictim(witch);
    if (victim != -1)
    {
        float wpos[3], vpos[3], dir[3];
        GetEntPropVector(witch, Prop_Send, "m_vecOrigin", wpos);
        GetClientAbsOrigin(victim, vpos);

        dir[0] = vpos[0] - wpos[0];
        dir[1] = vpos[1] - wpos[1];
        dir[2] = 0.0;
        NormalizeVector(dir, dir);
        ScaleVector(dir, 3000.0);

        // 伤害：优先用服务器 z_witch_damage（默认 100），插件 cvar > 0 时才覆盖
        float damage = GetClawDamage();

        int dtype = DMG_SLASH;
        if (g_hAlwaysKills != null && g_hAlwaysKills.BoolValue && !IsEasyDifficulty())
            dtype |= DMG_PARALYZE;   // 源码 DMG_FORCE_INCAPACITATE

        if (damage > 0.0)
        {
            // 默认走服务器 OnTakeDamage 钩子：l4d2_ultra_witch / l4d_witch_damage 等
            // 才能按 z_witch_damage / l4d_witch_damage_* 改写伤害、击退、直接倒地。
            SDKHooks_TakeDamage(victim, witch, witch, damage, dtype, -1, dir, NULL_VECTOR, g_bClawBypassHooks);
            EmitSoundToAll("WitchZombie.ShredVictim", victim);
        }

        char src[48];
        if (g_fClawDamage > 0.0)
            strcopy(src, sizeof(src), "插件 witch_control_claw_damage");
        else if (g_bFollowZWitchDamage)
            strcopy(src, sizeof(src), "z_witch_damage（插件开关开启）");
        else
            strcopy(src, sizeof(src), "二进制硬编码 100（原版行为）");

        ServerMessage("爪击 幸存者#%d：伤害=%.0f（来源=%s）类型=0x%X",
            victim, damage, src, dtype);
        return;
    }

    int prop = FindClawProp(witch);
    if (prop != -1)
    {
        char cls[64];
        GetEntityClassname(prop, cls, sizeof(cls));

        if (StrEqual(cls, "prop_door_rotating") || StrEqual(cls, "func_door") ||
            StrEqual(cls, "func_door_rotating"))
        {
            AcceptEntityInput(prop, "Open");
            EmitSoundToAll("WoodenDoor.Pound", prop);
        }
        else
        {
            SDKHooks_TakeDamage(prop, witch, witch, 1000.0, DMG_SLASH, -1, NULL_VECTOR);
        }

        ServerMessage("爪击 %s#%d（门/道具固定 1000 伤害）", cls, prop);
        return;
    }

    ServerMessage("爪击未命中（前方没有幸存者/门/道具）");
    EmitSoundToAll("Zombie.AttackMiss", witch);
}

int FindClawVictim(int witch)
{
    float wpos[3], ang[3], fwd[3];
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", wpos);
    GetEntPropVector(witch, Prop_Send, "m_angRotation", ang);
    GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);

    float range = g_hAttackRange != null ? g_hAttackRange.FloatValue : 60.0;
    float wc[3];
    wc[0] = wpos[0];
    wc[1] = wpos[1];
    wc[2] = wpos[2] + 34.0;

    int best = -1;
    float bestDist = range;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsValidClient(i) || !IsPlayerAlive(i) || GetClientTeam(i) != TEAM_SURVIVOR)
            continue;
        if (GetEntProp(i, Prop_Send, "m_isIncapacitated") != 0)
            continue;

        float vpos[3], center[3], to[3];
        GetClientAbsOrigin(i, vpos);
        center[0] = vpos[0];
        center[1] = vpos[1];
        center[2] = vpos[2] + 36.0;

        float dist = GetVectorDistance(wc, center);
        if (dist > bestDist)
            continue;

        to[0] = center[0] - wc[0];
        to[1] = center[1] - wc[1];
        to[2] = center[2] - wc[2];
        NormalizeVector(to, to);
        if (GetVectorDotProduct(fwd, to) < 0.0)
            continue;

        Handle trace = TR_TraceRayFilterEx(wc, center, MASK_SOLID, RayType_EndPoint, TraceFilterNoPlayers, witch);
        bool clear = !TR_DidHit(trace);
        delete trace;
        if (!clear)
            continue;

        best = i;
        bestDist = dist;
    }

    return best;
}

public bool TraceFilterNoPlayers(int entity, int contentsMask, int data)
{
    return entity != data && (entity < 1 || entity > MaxClients);
}

int FindClawProp(int witch)
{
    float wpos[3], ang[3], fwd[3];
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", wpos);
    GetEntPropVector(witch, Prop_Send, "m_angRotation", ang);
    GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);

    static const char classes[][] =
    {
        "prop_door_rotating", "func_door", "func_door_rotating",
        "prop_physics", "prop_dynamic", "physics_prop"
    };

    int best = -1;
    float bestDist = 110.0;

    for (int c = 0; c < sizeof(classes); c++)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, classes[c])) != -1)
        {
            if (ent == witch)
                continue;

            float epos[3], dir[3];
            GetEntPropVector(ent, Prop_Send, "m_vecOrigin", epos);
            float dist = GetVectorDistance(wpos, epos);
            if (dist > bestDist)
                continue;

            dir[0] = epos[0] - wpos[0];
            dir[1] = epos[1] - wpos[1];
            dir[2] = 0.0;
            if (GetVectorLength(dir) < 0.1)
                continue;
            NormalizeVector(dir, dir);
            if (GetVectorDotProduct(fwd, dir) < 0.35)
                continue;

            best = ent;
            bestDist = dist;
        }
    }

    return best;
}

// 兼容 witch_target_override：native 由它提供，未安装时静默跳过
void SetTargetOverrideIgnore(int witch, bool ignore)
{
    if (witch <= 0)
        return;

    if (GetFeatureStatus(FeatureType_Native, "WitchTargetOverride_IgnoreWitch") != FeatureStatus_Available)
        return;

    WitchTargetOverride_IgnoreWitch(witch, ignore);
}

float GetClawDamage()
{
    // 插件显式覆盖优先
    if (g_fClawDamage > 0.0)
        return g_fClawDamage;

    // 可选：服务器确实想把 z_witch_damage 当自定义伤害时
    if (g_bFollowZWitchDamage && g_hZombieWitchDamage != null)
    {
        float d = g_hZombieWitchDamage.FloatValue;
        if (d > 0.0)
            return d;
    }

    // 出货服务器二进制里的硬编码值（WitchSlashEnumerator::EnumElement = 100.0f）
    return 100.0;
}

bool IsEasyDifficulty()
{
    if (g_hDifficulty == null)
        return false;

    char diff[16];
    g_hDifficulty.GetString(diff, sizeof(diff));
    return StrEqual(diff, "easy", false);
}

/* ==================================================================
 * 攀爬边缘（右键）
 * ================================================================== */
void TryClimbLedge(int client, int witch, const float angles[3])
{
    int camera = GetClientCamera(client);
    if (!IsValidEntity(camera))
        return;

    float start[3], temp[3], target[3];
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", start);

    // 头顶 160 的空间检查
    temp[0] = start[0];
    temp[1] = start[1];
    temp[2] = start[2] + 160.0;

    Handle trace = TR_TraceRayFilterEx(start, temp, MASK_SOLID, RayType_EndPoint, TraceFilterWorldOnly, 0);
    if (TR_DidHit(trace))
    {
        int surface = TR_GetSurfaceFlags(trace);
        delete trace;
        if (!(surface & SURF_SKY) && !(surface & SURF_SKY2D))
        {
            PrintHintText(client, "%T", "NarrowSpace", client);
            return;
        }
    }
    else delete trace;

    // 沿视线找落点
    temp[0] = start[0];
    temp[1] = start[1];
    temp[2] = start[2] + 58.0;

    trace = TR_TraceRayFilterEx(temp, angles, MASK_SOLID, RayType_Infinite, TraceFilterIgnoreWitch, witch);
    if (!TR_DidHit(trace))
    {
        delete trace;
        return;
    }

    TR_GetEndPosition(target, trace);
    delete trace;

    float distance = SquareRoot(Pow(target[0] - start[0], 2.0) + Pow(target[1] - start[1], 2.0));
    if (distance > 120.0)
    {
        PrintHintText(client, "%T", "TargetTooFar", client);
        return;
    }

    float deltaZ = target[2] - start[2];
    if (deltaZ < 10.0 || deltaZ > 130.0)
    {
        PrintHintText(client, "%T", "TargetTooHigh", client);
        return;
    }

    float rotate[3], fwd[3];
    GetEntPropVector(witch, Prop_Send, "m_angRotation", rotate);
    GetAngleVectors(rotate, fwd, NULL_VECTOR, NULL_VECTOR);
    NormalizeVector(fwd, fwd);

    target[2] += 30.0;
    if (ClimbUpToLedge(witch, target, fwd))
    {
        PrintHintText(client, "%T", "ClimbSuccess", client);
        g_bOnLadder[client] = false;
    }
    else
    {
        PrintHintText(client, "%T", "TargetBlocked", client);
    }
}

public bool TraceFilterWorldOnly(int entity, int contentsMask, int data)
{
    return entity == 0;
}

public bool TraceFilterIgnoreWitch(int entity, int contentsMask, int data)
{
    return entity != data;
}

bool IsClimbingUpToLedge(int witch)
{
    Address locomotion = GetLocomotion(witch);
    if (locomotion == Address_Null)
        return false;

    return SDKCall(g_hIsClimbingUpToLedge, locomotion);
}

bool ClimbUpToLedge(int witch, const float target[3], const float fwd[3])
{
    Address locomotion = GetLocomotion(witch);
    if (locomotion == Address_Null)
        return false;

    return SDKCall(g_hClimbUpToLedge, locomotion, target, fwd, witch);
}

Address GetLocomotion(int witch)
{
    if (!IsValidEntity(witch))
        return Address_Null;

    Address nextbot = SDKCall(g_hGetNextBot, witch);
    if (nextbot == Address_Null)
        return Address_Null;

    return SDKCall(g_hGetLocomotion, nextbot);
}

Address GetBodyInterface(int witch)
{
    if (!IsValidEntity(witch))
        return Address_Null;

    Address nextbot = SDKCall(g_hGetNextBot, witch);
    if (nextbot == Address_Null)
        return Address_Null;

    return view_as<Address>(SDKCall(g_hGetBodyInterface, nextbot));
}

// 玩家操控的女巫固定站立：把 IBody 的目标姿态设为 STAND（0），
// 并让引擎自己完成 SIT→STAND 的过渡，而不是只写动画序列。
// 先读 GetDesiredPosture，已经是 STAND 就不重复 StartActivity（否则会反复
// 进入 MOTION_CONTROLLED_XY 的过渡动作，反而抢走移动）。
void ForceStandPosture(int witch)
{
    if (g_hSetDesiredPosture == null)
        return;

    Address body = GetBodyInterface(witch);
    if (body == Address_Null)
        return;

    if (g_hGetDesiredPosture != null)
    {
        int desired = SDKCall(g_hGetDesiredPosture, body);
        if (desired == 0)
            return;
    }

    SDKCall(g_hSetDesiredPosture, body, 0); // IBody::STAND
}

/* ==================================================================
 * 序列 / 姿态（ThinkPost：女巫 Think 之后写，避免被 AI 顶掉）
 * ================================================================== */
public Action WitchThinkPost(int witch)
{
    int owner = GetWitchOwner(witch);
    if (owner == -1)
        return Plugin_Continue;

    // 接管期间固定站立（引擎姿态层，不只是动画序列）
    ForceStandPosture(witch);

    // AI 升级成 WitchAttack 的条件是 rage >= 1（witchangry.cpp:153-158）；
    // Wander 的主动攻击由 wanderrage 驱动。每 tick 归零即可让 AI 保持冷静。
    SetEntPropFloat(witch, Prop_Send, "m_rage", 0.0);
    SetEntPropFloat(witch, Prop_Send, "m_wanderrage", 0.0);

    // 攀爬时引擎自己选 Climb 序列，不覆盖
    if (IsClimbingUpToLedge(witch))
        return Plugin_Continue;

    int anim = -1;

    // 测试命令 sm_witchtest anim/scan 的强制动画优先（按 anim_witch 表索引）
    if (g_iSeqOverride[owner] >= 0)
    {
        if (GetGameTime() < g_fOverrideUntil[owner])
            anim = g_iSeqOverride[owner];
        else
            g_iSeqOverride[owner] = -1;
    }

    if (anim < 0)
    {
        if (g_fAttackUntil[owner] > GetGameTime())
            anim = WITCH_ANIM_MELEE;
        else if (g_bOnLadder[owner])
            anim = WITCH_ANIM_LADDER_UP;
        else if (!IsWitchGrounded(witch))
        {
            float vel[3];
            GetEntPropVector(witch, Prop_Data, "m_vecAbsVelocity", vel);
            anim = (vel[2] > 0.0) ? WITCH_ANIM_JUMP : WITCH_ANIM_FALL;
        }
        else if (g_bMoving[owner])
            anim = IsEnraged(owner) ? WITCH_ANIM_RUN : WITCH_ANIM_WALK;
        else
            anim = IsEnraged(owner) ? WITCH_ANIM_ANGRY : WITCH_ANIM_STAND;
    }

    int seq = GetAnimSeq(anim);
    int cur = GetEntProp(witch, Prop_Send, "m_nSequence");

    if (cur != seq)
    {
        SetEntProp(witch, Prop_Send, "m_nSequence", seq);
        // 客户端动画实体：相位基准必须随序列一起刷新
        SetEntPropFloat(witch, Prop_Send, "m_sequenceStartTime", GetGameTime());

        if (g_iSeqWant[owner] != -1 && cur != g_iSeqWant[owner])
            g_iStomp[owner]++;

        g_iSeqWant[owner] = seq;
    }

    return Plugin_Continue;
}

/* ==================================================================
 * AI 抑制
 * ------------------------------------------------------------------
 * 分两类：
 *  - terminate（攻击/逃跑/着火/撕咬/被推）：会移动、伤害或删除女巫，
 *    接管期间直接 DONE 结束掉（会回到挂着它的父动作），避免服务器端
 *    动画事件 AE_ATTACK_HIT 再触发一次 AI 咬人。
 *  - freeze（Idle/Angry/Wander）：冻结它们的 Update，不结束动作，
 *    这样解除接管后 AI 能从原状态自然恢复。
 * 监听函数在解除接管后返回 Plugin_Continue，AI 自动放行。
 * ================================================================== */
stock bool IsTerminateAction(const char[] name)
{
    return StrEqual(name, "WitchAttack") || StrEqual(name, "WitchRetreat") ||
           StrEqual(name, "WitchBurn") || StrEqual(name, "WitchKillIncapVictim") ||
           StrEqual(name, "InfectedShoved") || StrEqual(name, "InfectedStandingActivity");
}

stock bool IsFreezeAction(const char[] name)
{
    return StrEqual(name, "WitchIdle") || StrEqual(name, "WitchAngry") ||
           StrEqual(name, "WitchWander");
}

void SuppressWitchActions(int witch, int owner)
{
    if (!g_bActions)
    {
        TestMessage(owner, owner, "actions 扩展不可用：AI 抑制已关闭（仅靠 rage 归零 + ThinkPost 写序列）");
        return;
    }

    static const char names[][] =
    {
        "WitchAttack", "WitchRetreat", "WitchWander", "WitchBurn",
        "WitchAngry", "WitchIdle", "WitchKillIncapVictim",
        "InfectedShoved", "InfectedStandingActivity"
    };

    int frozen = 0;
    int terminated = 0;

    for (int i = 0; i < sizeof(names); i++)
    {
        BehaviorAction action = ActionsManager.GetAction(witch, names[i]);
        if (action == INVALID_ACTION)
            continue;

        if (IsTerminateAction(names[i]))
        {
            action.OnUpdate = OnWitchTerminateUpdate;
            // 服务器端仍会推进 m_flCycle 并派发动画事件；挡住 AI 的 AE_ATTACK_HIT，
            // 避免玩家爪击时触发一次女巫 AI 的 DoAttack(victim)
            action.OnAnimationEvent = OnWitchAnimationEventBlock;
            terminated++;
            LogDebug(owner, 1, 0.0, "AI 动作 %s → 结束(DONE)", names[i]);
        }
        else if (IsFreezeAction(names[i]))
        {
            action.OnUpdate = OnWitchFreezeUpdate;
            frozen++;
            LogDebug(owner, 1, 0.0, "AI 动作 %s → 冻结", names[i]);
        }
    }

    TestMessage(owner, owner, "AI 抑制就绪：冻结 %d 个状态动作，结束 %d 个移动/攻击动作", frozen, terminated);
}

public void OnActionCreated(BehaviorAction action, int actor, const char[] name)
{
    if (!g_bActions || actor <= 0)
        return;

    if (GetWitchOwner(actor) == -1)
        return;

    if (IsTerminateAction(name))
    {
        action.OnUpdate = OnWitchTerminateUpdate;
        action.OnAnimationEvent = OnWitchAnimationEventBlock;
        LogDebug(0, 2, 0.0, "AI 动作创建 %s（witch#%d）→ 结束监听", name, actor);
    }
    else if (IsFreezeAction(name))
    {
        action.OnUpdate = OnWitchFreezeUpdate;
        LogDebug(0, 2, 0.0, "AI 动作创建 %s（witch#%d）→ 冻结监听", name, actor);
    }
}

public Action OnWitchTerminateUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
    if (GetWitchOwner(actor) == -1)
        return Plugin_Continue;

    // DONE：结束当前动作，回到挂着它的父动作（父动作再被 freeze 住）
    result.type = DONE;
    LogDebug(0, 2, 0.0, "结束 AI 动作（witch#%d）", actor);
    return Plugin_Handled;
}

public Action OnWitchAnimationEventBlock(BehaviorAction action, int actor, Address animevent, ActionDesiredResult result)
{
    // 接管期间屏蔽 AI 动作的动画事件（WitchAttack 的 AE_ATTACK_HIT 会调用 DoAttack）
    if (GetWitchOwner(actor) != -1)
        return Plugin_Handled;

    return Plugin_Continue;
}

public Action OnWitchFreezeUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
    // 冻结：不执行原 Update，动作保留在栈上，解除接管后恢复
    if (GetWitchOwner(actor) != -1)
        return Plugin_Handled;

    return Plugin_Continue;
}

/* ==================================================================
 * 事件 / 提示
 * ================================================================== */
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (g_bControl[client])
            ReleaseControl(client, "回合开始");
    }
}

public void Event_WitchSpawned(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bHintOn)
        return;

    int witch = event.GetInt("witchid");
    if (!IsValidEntity(witch))
        return;

    // 新女巫：清攻击标记并挂伤害监听
    if (witch > 0 && witch < MAX_WITCH_ENTS)
    {
        g_bWitchAttacked[witch] = false;
        g_bWitchNonSurvivorDamaged[witch] = false;
    }
    HookWitchDamage(witch);

    float pos[3], ang[3], fwd[3];
    GetEntPropVector(witch, Prop_Send, "m_vecOrigin", pos);
    GetEntPropVector(witch, Prop_Send, "m_angRotation", ang);
    GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);
    pos[0] += fwd[0] * 20.0;
    pos[1] += fwd[1] * 20.0;
    pos[2] += 40.0;

    int target = CreateEntityByName("info_target");
    if (target == -1)
        return;

    char buf[64];
    Format(buf, sizeof(buf), "witch_hint_target_%d", target);
    DispatchKeyValue(target, "targetname", buf);
    DispatchSpawn(target);
    TeleportEntity(target, pos, NULL_VECTOR, NULL_VECTOR);
    SDKHook(target, SDKHook_SetTransmit, SetTransmitHint);

    int hint = CreateEntityByName("env_instructor_hint");
    if (hint != -1)
    {
        DispatchKeyValue(hint, "hint_timeout", "10");
        DispatchKeyValue(hint, "hint_target", buf);
        DispatchKeyValue(hint, "hint_auto_start", "1");
        DispatchKeyValue(hint, "hint_color", "200 200 200");
        DispatchKeyValue(hint, "hint_icon_onscreen", "icon_tip");
        DispatchKeyValue(hint, "hint_icon_offscreen", "icon_tip");
        DispatchKeyValue(hint, "hint_forcecaption", "1");
        DispatchKeyValue(hint, "hint_static", "0");
        DispatchKeyValue(hint, "hint_nooffscreen", "0");

        char caption[128];
        Format(caption, sizeof(caption), "%T", "WitchControl", LANG_SERVER);
        DispatchKeyValue(hint, "hint_caption", caption);

        DispatchSpawn(hint);
        // env_instructor_hint 的可见性监控以 hint 实体自身坐标为圆心（env_instructor_hint.cpp:74），
        // 必须把 hint 放到女巫位置，否则它在 (0,0,0)，玩家离得远就永远不会显示。
        TeleportEntity(hint, pos, NULL_VECTOR, NULL_VECTOR);
        AcceptEntityInput(hint, "ShowHint");
        SDKHook(hint, SDKHook_SetTransmit, SetTransmitHint);

        Format(buf, sizeof(buf), "OnUser1 !self:Kill::%f:-1", 10.0);
        SetVariantString(buf);
        AcceptEntityInput(hint, "AddOutput");
        AcceptEntityInput(hint, "FireUser1");
    }

    Format(buf, sizeof(buf), "OnUser1 !self:Kill::%f:-1", 10.0);
    SetVariantString(buf);
    AcceptEntityInput(target, "AddOutput");
    AcceptEntityInput(target, "FireUser1");

    // 女巫刷新提示：所有感染者都直接看到同一句说明
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsInfected(i))
            continue;

        PrintToChat(i, "%T", "WitchNeedAlive", i);
        PrintHintText(i, "%T", "WitchNeedAlive", i);
    }
}

public Action SetTransmitHint(int entity, int client)
{
    // 只给“存活、非灵魂、非 Tank”的感染者显示提示
    if (!CanControlWitchClient(client))
        return Plugin_Handled;

    return Plugin_Continue;
}

// 给所有女巫挂伤害监听：只要被生还者打过一次，就标记为不可接管
void HookWitchDamage(int witch)
{
    if (witch <= 0 || witch >= MAX_WITCH_ENTS)
        return;
    if (g_bWitchDamageHooked[witch])
        return;

    SDKHook(witch, SDKHook_OnTakeDamageAlivePost, OnAnyWitchDamagedPost);
    g_bWitchDamageHooked[witch] = true;
}

public void OnAnyWitchDamagedPost(int witch, int attacker, int inflictor, float damage, int damagetype)
{
    if (witch <= 0 || witch >= MAX_WITCH_ENTS || damage <= 0.0)
        return;

    if (attacker >= 1 && attacker <= MaxClients && IsClientInGame(attacker) && GetClientTeam(attacker) == TEAM_SURVIVOR)
    {
        g_bWitchAttacked[witch] = true;
        return;
    }

    // 其他 SI（以及世界/环境等非生还者来源）先打掉的血量不能阻止玩家接管。
    g_bWitchNonSurvivorDamaged[witch] = true;
}

public void OnEntityCreated(int entity, const char[] classname)
{
    if (entity <= 0 || entity >= MAX_WITCH_ENTS)
        return;

    if (StrContains(classname, "witch", false) == 0)
    {
        g_bWitchAttacked[entity] = false;
        g_bWitchNonSurvivorDamaged[entity] = false;
        HookWitchDamage(entity);
    }
}

public void OnEntityDestroyed(int entity)
{
    if (entity <= 0 || entity >= MAX_WITCH_ENTS)
        return;

    g_bWitchAttacked[entity] = false;
    g_bWitchNonSurvivorDamaged[entity] = false;
    g_bWitchDamageHooked[entity] = false;
}

// 插件晚加载 / 地图已存在的女巫：补挂伤害监听
void ScanExistingWitches()
{
    char cls[32];
    int maxents = GetMaxEntities();
    if (maxents >= MAX_WITCH_ENTS)
        maxents = MAX_WITCH_ENTS - 1;

    for (int entity = MaxClients + 1; entity <= maxents; entity++)
    {
        if (!IsValidEntity(entity))
            continue;

        GetEdictClassname(entity, cls, sizeof(cls));
        if (StrContains(cls, "witch", false) == 0)
            HookWitchDamage(entity);
    }
}

void ShowControlHints(int client)
{
    // GetClientUserId 前先做完整守卫；无效客户端不创建任何会话。
    if (client <= 0 || client > MaxClients || !IsClientConnected(client) || !IsClientInGame(client))
        return;

    int userid = GetClientUserId(client);
    if (userid == 0)
        return;

    // 新接管会话：先清掉上一会话残留的 hint/timer，再递增 generation，
    // 使任何已经排队的旧回调都失效。
    CleanupHintSession(client);
    int generation = ++g_iHintGen[client];
    g_bHintSessionOn[client] = true;

    ClientCommand(client, "gameinstructor_enable 1");

    static const char msgs[HINT_SLOTS][32] = { "WitchAttack", "WitchSkill", "WitchLose" };
    static const char binds[HINT_SLOTS][16] = { "+attack", "+attack2", "+use" };
    float delays[HINT_SLOTS] = { 0.1, 4.1, 8.1 };

    for (int i = 0; i < HINT_SLOTS; i++)
    {
        DataPack data;
        g_hHintShowTimer[client][i] = CreateDataTimer(delays[i], Timer_ShowHint, data, TIMER_FLAG_NO_MAPCHANGE);
        if (g_hHintShowTimer[client][i] == null)
        {
            delete data;
            continue;
        }
        data.WriteCell(client);   // 仅用于清理 timer 句柄（身份仍以 userid 为准）
        data.WriteCell(userid);
        data.WriteCell(generation);
        data.WriteCell(i);
        data.WriteString(msgs[i]);
        data.WriteString(binds[i]);
        data.WriteCell(i == HINT_SLOTS - 1);   // 最后一个提示结束时关掉 gameinstructor
    }
}

void KillActiveHint(int client)
{
    if (client <= 0 || client > MaxClients)
        return;

    if (g_hHintStopTimer[client] != null)
    {
        delete g_hHintStopTimer[client];
        g_hHintStopTimer[client] = null;
    }

    int hint = EntRefToEntIndex(g_iHintEntRef[client]);
    if (hint != INVALID_ENT_REFERENCE && hint > 0 && IsValidEntity(hint))
        RemoveEntity(hint);

    g_iHintEntRef[client] = INVALID_ENT_REFERENCE;
}

// 清理某个客户端当前会话的所有 hint 实体和 timer。可在 ReleaseControl /
// OnClientDisconnect / OnMapEnd / OnPluginEnd 中安全重复调用。
// killTimers=false 仅供 OnMapEnd 使用: NO_MAPCHANGE timer 已由 SourceMod 销毁,
// 此时只能清空句柄/状态, 不能 delete 或删实体.
void CleanupHintSession(int client, bool killTimers = true)
{
    if (client <= 0 || client > MaxClients)
        return;

    // 先让旧回调失效，再拆句柄，避免回调在清理过程中重新挂上状态。
    g_iHintGen[client]++;

    for (int i = 0; i < HINT_SLOTS; i++)
    {
        if (killTimers && g_hHintShowTimer[client][i] != null)
            delete g_hHintShowTimer[client][i];

        g_hHintShowTimer[client][i] = null;
    }

    if (killTimers)
    {
        KillActiveHint(client);

        if (g_bHintSessionOn[client] && IsValidClient(client))
            ClientCommand(client, "gameinstructor_enable 0");
    }
    else
    {
        // 换图拆毁期间不碰已自动销毁的 handle, 也不操作正在消失的实体.
        g_hHintStopTimer[client] = null;
        g_iHintEntRef[client] = INVALID_ENT_REFERENCE;
    }

    g_bHintSessionOn[client] = false;
}

Action Timer_ShowHint(Handle timer, DataPack data)
{
    data.Reset(false);
    int ownerIndex = data.ReadCell();
    int userid = data.ReadCell();
    int generation = data.ReadCell();
    int slot = data.ReadCell();
    char msg[64], bind[64];
    data.ReadString(msg, sizeof(msg));
    data.ReadString(bind, sizeof(bind));
    bool final = data.ReadCell();

    // 无论后续检查是否通过，先把本 timer 的句柄从记录里摘掉；否则已触发的
    // timer 会被当成仍可 delete 的句柄，清理时可能报 Invalid timer handle。
    if (ownerIndex > 0 && ownerIndex <= MaxClients && slot >= 0 && slot < HINT_SLOTS
        && g_hHintShowTimer[ownerIndex][slot] == timer)
        g_hHintShowTimer[ownerIndex][slot] = null;

    int client = GetClientOfUserId(userid);
    if (client <= 0 || client > MaxClients || client != ownerIndex
        || !IsClientConnected(client) || !IsClientInGame(client))
        return Plugin_Stop;

    if (generation != g_iHintGen[client] || slot < 0 || slot >= HINT_SLOTS)
        return Plugin_Stop;

    // 前一个 hint 可能还差一拍才到期（4.2 秒寿命 vs 4.1 秒间隔），先拆掉。
    KillActiveHint(client);

    Format(msg, sizeof(msg), "%T", msg, client);
    int hint = ShowInstructorHint(client, msg, bind);
    g_iHintEntRef[client] = (hint > 0) ? EntIndexToEntRef(hint) : INVALID_ENT_REFERENCE;

    DataPack stopData;
    g_hHintStopTimer[client] = CreateDataTimer(3.9, Timer_StopHint, stopData, TIMER_FLAG_NO_MAPCHANGE);
    if (g_hHintStopTimer[client] == null)
    {
        delete stopData;
        return Plugin_Stop;
    }
    stopData.WriteCell(client);
    stopData.WriteCell(userid);
    stopData.WriteCell(generation);
    stopData.WriteCell(g_iHintEntRef[client]);
    stopData.WriteCell(final);

    return Plugin_Stop;
}

Action Timer_StopHint(Handle timer, DataPack data)
{
    data.Reset(false);
    int ownerIndex = data.ReadCell();
    int userid = data.ReadCell();
    int generation = data.ReadCell();
    int hintRef = data.ReadCell();
    bool final = data.ReadCell();

    // 同 Timer_ShowHint：句柄一触发就摘掉，避免后续清理 delete 已关闭的 timer。
    if (ownerIndex > 0 && ownerIndex <= MaxClients && g_hHintStopTimer[ownerIndex] == timer)
        g_hHintStopTimer[ownerIndex] = null;

    int client = GetClientOfUserId(userid);
    bool current = client > 0 && client <= MaxClients && client == ownerIndex
        && IsClientConnected(client) && IsClientInGame(client)
        && generation == g_iHintGen[client];

    // EntRef 带实体序列号：即使客户端 index/实体 index 被复用，也不会误删新 hint。
    int hint = EntRefToEntIndex(hintRef);
    if (hint != INVALID_ENT_REFERENCE && hint > 0 && IsValidEntity(hint))
        RemoveEntity(hint);

    if (!current)
        return Plugin_Stop;

    if (g_iHintEntRef[client] == hintRef)
        g_iHintEntRef[client] = INVALID_ENT_REFERENCE;

    if (final)
    {
        ClientCommand(client, "gameinstructor_enable 0");
        g_bHintSessionOn[client] = false;
    }

    return Plugin_Stop;
}

int ShowInstructorHint(int client, const char[] message, const char[] bind)
{
    int hint = CreateEntityByName("env_instructor_hint");
    if (hint == -1)
        return -1;

    DispatchKeyValue(hint, "hint_timeout", "3.9");
    // 可见性监控以 hint 自身坐标为圆心；放到玩家眼睛处，range 2000 覆盖正常活动范围
    DispatchKeyValue(hint, "hint_range", "2000");
    DispatchKeyValue(hint, "hint_color", "255 255 255");
    DispatchKeyValue(hint, "hint_icon_onscreen", "use_binding");
    DispatchKeyValue(hint, "hint_caption", message);
    DispatchKeyValue(hint, "hint_binding", bind);

    DispatchSpawn(hint);

    float pos[3];
    GetClientEyePosition(client, pos);
    TeleportEntity(hint, pos, NULL_VECTOR, NULL_VECTOR);

    AcceptEntityInput(hint, "ShowHint");

    return hint;
}

/* ==================================================================
 * 声音：受控玩家的本体在女巫位置，静音他
 * ================================================================== */
public Action SoundHook(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH],
    int &entity, int &channel, float &volume, int &level, int &pitch, int &flags,
    char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
    if (entity >= 1 && entity <= MaxClients && g_bControl[entity])
        return Plugin_Handled;

    return Plugin_Continue;
}

/* ==================================================================
 * 命令
 * ================================================================== */
public Action Cmd_WitchSeq(int client, int args)
{
    int owner, witch;
    witch = FindControlledWitch(owner);
    if (witch == -1)
    {
        TestMessage(client, client, "当前没有人控制女巫（先对着 witch 按 E 接管）");
        return Plugin_Handled;
    }

    DumpWitchState(client, owner, witch);
    return Plugin_Handled;
}

stock int FindControlledWitch(int &owner)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!g_bControl[i])
            continue;

        int witch = GetClientWitch(i);
        if (IsValidEntity(witch))
        {
            owner = i;
            return witch;
        }
    }

    owner = -1;
    return -1;
}

public Action Cmd_WitchTest(int client, int args)
{
    if (args < 1)
    {
        PrintTestHelp(client);
        return Plugin_Handled;
    }

    char sub[16];
    GetCmdArg(1, sub, sizeof(sub));

    if (StrEqual(sub, "help", false))
    {
        PrintTestHelp(client);
        return Plugin_Handled;
    }
    if (StrEqual(sub, "spawn", false))
    {
        SpawnTestWitch(client);
        return Plugin_Handled;
    }
    if (StrEqual(sub, "self", false))
    {
        if (!IsValidClient(client))
        {
            TestMessage(0, 0, "self 子命令需要在玩家客户端控制台执行");
            return Plugin_Handled;
        }
        DumpPlayerState(client);
        return Plugin_Handled;
    }

    int owner, witch;
    witch = FindControlledWitch(owner);
    if (witch == -1)
    {
        TestMessage(client, client, "当前没有人控制女巫（先对着 witch 按 E 接管）");
        return Plugin_Handled;
    }

    if (StrEqual(sub, "dump", false))
    {
        DumpWitchState(client, owner, witch);
    }
    else if (StrEqual(sub, "ai", false))
    {
        DumpWitchActions(client, owner, witch);
    }
    else if (StrEqual(sub, "claw", false))
    {
        DoClaw(owner, witch);
        TestMessage(client, owner, "已强制触发一次爪击（目标/伤害见日志）");
    }
    else if (StrEqual(sub, "anim", false))
    {
        char arg[16];
        if (args < 2)
        {
            TestMessage(client, client, "用法: sm_witchtest anim <0-81> | sm_witchtest anim off");
            return Plugin_Handled;
        }

        GetCmdArg(2, arg, sizeof(arg));
        if (StrEqual(arg, "off", false))
        {
            g_iSeqOverride[owner] = -1;
            g_fOverrideUntil[owner] = 0.0;
            TestMessage(client, owner, "已取消强制动画，恢复自动姿态/移动动画");
        }
        else
        {
            int anim = StringToInt(arg);
            if (anim < 0 || anim > 81)
            {
                TestMessage(client, client, "anim 索引必须在 0..81（当前 anim_witch 表共 82 条）");
                return Plugin_Handled;
            }

            char name[32];
            GetAnimShortName(anim, name, sizeof(name));
            g_iSeqOverride[owner] = anim;
            g_fOverrideUntil[owner] = GetGameTime() + 8.0;
            TestMessage(client, owner, "强制播放 anim_witch[%d] = %s（运行时序列 %d，8 秒）",
                anim, name, GetAnimSeq(anim));
        }
    }
    else if (StrEqual(sub, "scan", false))
    {
        if (g_hScanTimer != null)
        {
            delete g_hScanTimer;
            g_hScanTimer = null;
        }

        int from = 0;
        int to = 81;
        char arg[16];
        if (args >= 2)
        {
            GetCmdArg(2, arg, sizeof(arg));
            from = StringToInt(arg);
        }
        if (args >= 3)
        {
            GetCmdArg(3, arg, sizeof(arg));
            to = StringToInt(arg);
        }

        if (from < 0)
            from = 0;
        if (to > 81)
            to = 81;
        if (to < from)
        {
            TestMessage(client, client, "scan 区间无效：%d..%d", from, to);
            return Plugin_Handled;
        }

        g_iScanClient = owner;
        g_iScanTo = to;
        g_iScanStep = from;
        g_hScanTimer = CreateTimer(2.0, Timer_ScanAnim, _, TIMER_REPEAT);
        TestMessage(client, owner,
            "开始扫描 anim_witch[%d..%d]，每 2 秒一个；看到想要的姿势用 sm_witchtest anim <n> 固定",
            from, to);
    }
    else
    {
        TestMessage(client, client, "未知子命令 %s（sm_witchtest help 查看）", sub);
    }

    return Plugin_Handled;
}

Action Timer_ScanAnim(Handle timer)
{
    if (g_iScanClient == -1 || !g_bControl[g_iScanClient])
    {
        g_hScanTimer = null;
        g_iScanClient = -1;
        return Plugin_Stop;
    }

    if (g_iScanStep > g_iScanTo)
    {
        g_iSeqOverride[g_iScanClient] = -1;
        g_fOverrideUntil[g_iScanClient] = 0.0;
        TestMessage(g_iScanClient, g_iScanClient, "扫描结束");
        g_iScanClient = -1;
        g_hScanTimer = null;
        return Plugin_Stop;
    }

    int anim = g_iScanStep;
    char name[32];
    GetAnimShortName(anim, name, sizeof(name));
    g_iSeqOverride[g_iScanClient] = anim;
    g_fOverrideUntil[g_iScanClient] = GetGameTime() + 2.6;

    TestMessage(g_iScanClient, g_iScanClient, "扫描 anim_witch[%d] = %s（运行时序列 %d）",
        anim, name, GetAnimSeq(anim));

    g_iScanStep++;
    return Plugin_Continue;
}

stock void DumpPlayerState(int client)
{
    int colors[4];
    GetEntityRenderColor(client, colors[0], colors[1], colors[2], colors[3]);

    TestMessage(client, client, "===== 玩家本体状态 =====");
    TestMessage(client, client, "#%d %N  movetype=%d  render=%d  color=(%d,%d,%d,%d)",
        client, client,
        view_as<int>(GetEntityMoveType(client)),
        view_as<int>(GetEntityRenderMode(client)),
        colors[0], colors[1], colors[2], colors[3]);
    TestMessage(client, client,
        "takedamage=%d  flags=0x%X  solidType=%d  solidFlags=0x%X  drawViewmodel=%d  health=%d/%d  viewEntity=#%d  相机=#%d(%s)",
        GetEntProp(client, Prop_Data, "m_takedamage"),
        GetEntityFlags(client),
        GetEntProp(client, Prop_Send, "m_nSolidType"),
        GetEntProp(client, Prop_Data, "m_usSolidFlags"),
        GetEntProp(client, Prop_Send, "m_bDrawViewmodel"),
        GetEntProp(client, Prop_Data, "m_iHealth"),
        GetEntProp(client, Prop_Data, "m_iMaxHealth"),
        GetEntPropEnt(client, Prop_Send, "m_hViewEntity"),
        GetClientCamera(client),
        IsValidEntity(GetClientCamera(client)) ? "有效" : "无效");
}

stock void DumpWitchState(int admin, int owner, int witch)
{
    char model[128];
    char animName[32];
    GetWitchModel(witch, model, sizeof(model));

    int seq = GetEntProp(witch, Prop_Send, "m_nSequence");
    int anim = seq - g_iSeqBase;
    GetAnimShortName(anim, animName, sizeof(animName));

    float startTime = GetEntPropFloat(witch, Prop_Send, "m_sequenceStartTime");
    float vel[3];
    GetEntPropVector(witch, Prop_Data, "m_vecAbsVelocity", vel);
    int flags = GetEntityFlags(witch);

    int camera = GetClientCamera(owner);
    int viewEntity = GetEntPropEnt(owner, Prop_Send, "m_hViewEntity");
    int moveType = view_as<int>(GetEntityMoveType(owner));
    int renderMode = view_as<int>(GetEntityRenderMode(owner));
    int takeDamage = GetEntProp(owner, Prop_Data, "m_takedamage");

    TestMessage(admin, owner, "===== 女巫控制测试状态 =====");
    TestMessage(admin, owner, "控制者=%N(#%d)  女巫=#%d  模型=%s  血量=%d",
        owner, owner, witch, model, GetEntProp(witch, Prop_Data, "m_iHealth"));
    TestMessage(admin, owner, "序列：运行时=%d  anim_witch[%d]=%s  本插件写入=%d  被 AI 顶掉=%d 次",
        seq, anim, animName, g_iSeqWant[owner], g_iStomp[owner]);
    TestMessage(admin, owner, "相位：m_sequenceStartTime=%.2f  当前=%.2f  已播 %.2f 秒  m_bClientSideAnimation=%d",
        startTime, GetGameTime(), GetGameTime() - startTime,
        GetEntProp(witch, Prop_Send, "m_bClientSideAnimation"));
    TestMessage(admin, owner, "姿态=站  移动=%d  爬梯=%d  强制动画=%d（到期 %.1f）",
        g_bMoving[owner] ? 1 : 0, g_bOnLadder[owner] ? 1 : 0,
        g_iSeqOverride[owner], g_fOverrideUntil[owner]);
    TestMessage(admin, owner, "速度=(%.0f, %.0f, %.0f)  flags=0x%X  ONGROUND=%d  地面实体=#%d  目标速度=%.0f  激怒剩余=%.1f",
        vel[0], vel[1], vel[2], flags, IsWitchGrounded(witch) ? 1 : 0,
        GetEntPropEnt(witch, Prop_Data, "m_hGroundEntity"), GetWalkSpeed(owner),
        (g_fEnragedUntil[owner] > GetGameTime()) ? (g_fEnragedUntil[owner] - GetGameTime()) : 0.0);
    TestMessage(admin, owner, "rage=%.2f  wanderrage=%.2f",
        GetEntPropFloat(witch, Prop_Send, "m_rage"),
        GetEntPropFloat(witch, Prop_Send, "m_wanderrage"));
    char camClass[64] = "无";
    if (IsValidEntity(camera))
        GetEntityNetClass(camera, camClass, sizeof(camClass));

    TestMessage(admin, owner,
        "玩家：#%d movetype=%d render=%d takedamage=%d viewEntity=#%d 相机=#%d(%s, netclass=%s)",
        owner, moveType, renderMode, takeDamage, viewEntity, camera,
        IsValidEntity(camera) ? "有效" : "无效", camClass);
    TestMessage(admin, owner, "视角=%s  接管时长=%.1f 秒  seq_base=%d",
        g_bThirdPerson ? "第三人称" : "第一人称",
        g_fControlStart[owner] > 0.0 ? GetGameTime() - g_fControlStart[owner] : 0.0,
        g_iSeqBase);

    if (g_bActions)
        DumpWitchActions(admin, owner, witch);
    else
        TestMessage(admin, owner, "actions 扩展不可用：无法查询/抑制 AI 动作");
}

stock void DumpWitchActions(int admin, int owner, int witch)
{
    if (!g_bActions)
    {
        TestMessage(admin, owner, "actions 扩展不可用");
        return;
    }

    static const char names[][] =
    {
        "WitchAttack", "WitchRetreat", "WitchWander", "WitchBurn",
        "WitchAngry", "WitchIdle", "WitchKillIncapVictim",
        "InfectedShoved", "InfectedStandingActivity"
    };

    TestMessage(admin, owner, "witch#%d AI 动作：", witch);
    for (int i = 0; i < sizeof(names); i++)
    {
        BehaviorAction action = ActionsManager.GetAction(witch, names[i]);
        TestMessage(admin, owner, "  %s = %s", names[i],
            action != INVALID_ACTION ? "存在" : "无");
    }
}

stock void PrintTestHelp(int client)
{
    TestMessage(client, client, "===== 女巫控制测试指令（需要 ADMFLAG_CHEATS）=====");
    TestMessage(client, client, "sm_witchtest dump             完整状态（序列/相位/速度/flag/相机/玩家属性/AI 动作）");
    TestMessage(client, client, "sm_witchtest ai               只列 AI 动作是否存在");
    TestMessage(client, client, "sm_witchtest anim <n|off>     强制 anim_witch 表索引（0-81），持续 8 秒");
    TestMessage(client, client, "sm_witchtest scan [from] [to] 每 2 秒换一个 anim 索引，用来核对姿势");
    TestMessage(client, client, "sm_witchtest claw             强制爪击一次（验证目标与伤害）");
    TestMessage(client, client, "sm_witchtest spawn            在自己面前 150 单位生成一只测试女巫");
    TestMessage(client, client, "sm_witchtest self             打印自己本体的 movetype/render/takedamage/viewEntity（验证还原）");
    TestMessage(client, client, "sm_witchseq = dump；sm_witchrelease = 解除自己的控制");
    TestMessage(client, client, "调试日志：sm_cvar witch_control_debug 1（关键）/ 2（每帧）");
}

stock void SpawnTestWitch(int client)
{
    // 允许从服务器控制台执行：退回第一个活着的真人玩家所在位置
    if (!IsValidClient(client))
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsValidClient(i) && IsPlayerAlive(i))
            {
                client = i;
                break;
            }
        }
    }

    if (!IsValidClient(client))
    {
        TestMessage(0, 0, "spawn 需要一个活着的玩家作为参照点");
        return;
    }

    float eye[3], viewAngles[3], fwd[3], pos[3];
    GetClientEyePosition(client, eye);
    GetClientEyeAngles(client, viewAngles);
    GetAngleVectors(viewAngles, fwd, NULL_VECTOR, NULL_VECTOR);

    pos[0] = eye[0] + fwd[0] * 150.0;
    pos[1] = eye[1] + fwd[1] * 150.0;
    pos[2] = eye[2] - 20.0;

    int witch = CreateEntityByName("witch");
    if (witch < 1)
    {
        TestMessage(client, client, "spawn 失败：CreateEntityByName(\"witch\") 返回 %d", witch);
        return;
    }

    DispatchSpawn(witch);
    TeleportEntity(witch, pos, NULL_VECTOR, NULL_VECTOR);

    char model[128];
    GetWitchModel(witch, model, sizeof(model));
    TestMessage(client, client, "已生成测试女巫 #%d：模型=%s 血量=%d（对着它按 E 接管）",
        witch, model, GetEntProp(witch, Prop_Data, "m_iHealth"));
}

stock void GetAnimShortName(int anim, char[] buffer, int maxlength)
{
    switch (anim)
    {
        case 0:  strcopy(buffer, maxlength, "Standing_Idle");
        case 1:  strcopy(buffer, maxlength, "Idle_Standing_Crying");
        case 2:  strcopy(buffer, maxlength, "Idle_Standing");
        case 3:  strcopy(buffer, maxlength, "Idle_Sitting");
        case 4:  strcopy(buffer, maxlength, "Idle_Pre_Retreat");
        case 5:  strcopy(buffer, maxlength, "Run");
        case 9:  strcopy(buffer, maxlength, "Walk_01");
        case 10: strcopy(buffer, maxlength, "Walk_02");
        case 16: strcopy(buffer, maxlength, "Melee_01");
        case 18: strcopy(buffer, maxlength, "Melee_02");
        case 26: strcopy(buffer, maxlength, "Agitated");
        case 28: strcopy(buffer, maxlength, "Agitated_02");
        case 30: strcopy(buffer, maxlength, "killing_blow_display");
        case 37: strcopy(buffer, maxlength, "CrouchWalk_03");
        case 51: strcopy(buffer, maxlength, "Jump_01");
        case 53: strcopy(buffer, maxlength, "Fall_05");
        case 54: strcopy(buffer, maxlength, "Landing03");
        case 69: strcopy(buffer, maxlength, "Ladder_Ascend");
        case 70: strcopy(buffer, maxlength, "Ladder_Descend");
        default: Format(buffer, maxlength, "anim_%d", anim);
    }
}

public Action Cmd_WitchRelease(int client, int args)
{
    if (!g_bControl[client])
    {
        ReplyToCommand(client, "[女巫] 你没有在控制女巫");
        return Plugin_Handled;
    }

    ReleaseControl(client, "玩家命令解除");
    return Plugin_Handled;
}

/* ==================================================================
 * 日志 / 测试输出
 * ------------------------------------------------------------------
 * 两个输出通道：
 *  - LogDebug：按 witch_control_debug 等级输出（0 也输出关键事件，1 详细，2 每帧）
 *    目的地：服务器控制台 + 调试文件 + （debug>=2 时）相关玩家聊天
 *  - TestMessage：测试命令/关键事件专用，无条件输出到
 *    服务器控制台 + 指定玩家聊天 + 调试文件
 * ================================================================== */
void WriteLogLine(const char[] msg)
{
    if (g_hDebugLog == null)
        return;

    char stamp[32];
    FormatTime(stamp, sizeof(stamp), "%m/%d %H:%M:%S");
    WriteFileLine(g_hDebugLog, "[%s] %s", stamp, msg);
    FlushFile(g_hDebugLog);
}

// 只写服务器控制台 + 日志，不发聊天（用于爪击等高频事件）
void ServerMessage(const char[] fmt, any ...)
{
    if (g_hDebug == null || g_hDebug.IntValue <= 0)
        return;

    char msg[256];
    VFormat(msg, sizeof(msg), fmt, 2);

    WriteLogLine(msg);
    PrintToServer("[witch] %s", msg);
}

void LogDebug(int client, int level, float throttle, const char[] fmt, any ...)
{
    if (g_hDebug == null || g_hDebug.IntValue <= 0 || g_hDebug.IntValue < level)
        return;

    if (throttle > 0.0 && client >= 0 && client < MAXSIZE)
    {
        float now = GetGameTime();
        if (now - g_fLastLog[client] < throttle)
            return;
        g_fLastLog[client] = now;
    }

    char msg[256];
    VFormat(msg, sizeof(msg), fmt, 5);

    WriteLogLine(msg);
    PrintToServer("[witch] %s", msg);

    if (g_bChatOn && g_hDebug.IntValue >= 1 && client > 0 && client <= MaxClients && IsClientInGame(client))
        PrintToChat(client, "[女巫] %s", msg);
}

void TestMessage(int client1, int client2, const char[] fmt, any ...)
{
    char msg[256];
    VFormat(msg, sizeof(msg), fmt, 4);

    WriteLogLine(msg);
    PrintToServer("[witch] %s", msg);

    if (!g_bChatOn)
        return;

    if (client1 > 0 && client1 <= MaxClients && IsClientInGame(client1))
        PrintToChat(client1, "[女巫] %s", msg);

    if (client2 > 0 && client2 <= MaxClients && client2 != client1 && IsClientInGame(client2))
        PrintToChat(client2, "[女巫] %s", msg);
}

void OpenDebugLog()
{
    if (g_hDebugLog != null)
        return;

    BuildPath(Path_SM, g_sDebugLogPath, sizeof(g_sDebugLogPath), "logs/witch_control_debug.log");
    g_hDebugLog = OpenFile(g_sDebugLogPath, "a");
    if (g_hDebugLog == null)
        LogError("[witch_control] 无法打开调试日志 %s", g_sDebugLogPath);
    else
    {
        WriteFileLine(g_hDebugLog, "---- 新会话 ----");
        FlushFile(g_hDebugLog);
    }
}

void CloseDebugLog()
{
    if (g_hDebugLog != null)
    {
        delete g_hDebugLog;
        g_hDebugLog = null;
    }
}

/* ==================================================================
 * 工具
 * ================================================================== */
int GetAnimSeq(int anim)
{
    return anim + g_iSeqBase;
}

int GetClientWitch(int client)
{
    if (client < 1 || client > MaxClients)
        return -1;

    return EntRefToEntIndex(g_iWitch[client]);
}

bool SetClientWitch(int client, int entity)
{
    if (client < 1 || client > MaxClients)
        return false;

    g_iWitch[client] = IsValidEntity(entity) ? EntIndexToEntRef(entity) : -1;
    return true;
}

int GetClientCamera(int client)
{
    if (client < 1 || client > MaxClients)
        return -1;

    return EntRefToEntIndex(g_iCamera[client]);
}

bool SetClientCamera(int client, int entity)
{
    if (client < 1 || client > MaxClients)
        return false;

    g_iCamera[client] = IsValidEntity(entity) ? EntIndexToEntRef(entity) : -1;
    return true;
}

int GetWitchOwner(int witch)
{
    if (witch <= 0)
        return -1;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_bControl[i] && GetClientWitch(i) == witch)
            return i;
    }

    return -1;
}

void GetWitchModel(int witch, char[] buffer, int maxlength)
{
    GetEntPropString(witch, Prop_Data, "m_ModelName", buffer, maxlength);
}

stock bool IsValidClient(int client)
{
    return (client > 0 && client <= MaxClients && IsClientConnected(client) && IsClientInGame(client));
}

stock bool IsInfected(int client)
{
    return (IsValidClient(client) && GetClientTeam(client) == TEAM_INFECTED);
}

// 只有存活、非灵魂、非 Tank 的感染者才能扮演女巫
stock bool CanControlWitchClient(int client)
{
    if (!IsValidClient(client) || IsFakeClient(client))
        return false;

    if (GetClientTeam(client) != TEAM_INFECTED)
        return false;

    if (!IsPlayerAlive(client))
        return false;

    if (GetEntProp(client, Prop_Send, "m_isGhost") != 0)
        return false;

    if (GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_TANK)
        return false;

    return true;
}
