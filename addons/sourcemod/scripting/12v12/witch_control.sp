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
 *   CheckStuck）+ RENDER_NONE + 全程不移动本体。
 * - 旧版只写 m_hViewEntity、没有 Enable point_viewcontrol。CTriggerCamera
 *   在 USE_OFF 时 FL_EDICT_DONTSEND，客户端收不到该实体，镜头会回落到
 *   玩家眼睛。本版用 AcceptEntityInput(camera, "Enable", client) 让相机
 *   真正传输，再每 tick 写相机 origin/angles。
 * - 不再调用 CTerrorPlayer::SetClass：witch 不是可玩职业（SetClass 的
 *   switch 没有 witch 分支，SetModelFromClass 回退 hunter，且会重置外观）。
 * - 解除接管顺序按源码：玩家活着时先 Disable 相机（Disable 只在
 *   IsAlive() 时复位视角），再恢复属性，不自杀。
 *
 * @author apples1949
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <actions>

#define PLUGIN_VERSION "2026.12.06"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3
#define ZC_TANK 8

#define MAXSIZE (MAXPLAYERS + 1)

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

#define POSE_STAND 0
#define POSE_SIT   1

/* ==================================================================
 * 全局状态
 * ================================================================== */
int   g_iWitch[MAXSIZE]  = { -1, ... };   // 女巫实体引用
int   g_iCamera[MAXSIZE] = { -1, ... };   // point_viewcontrol 实体引用
int   g_iButtons[MAXSIZE];                // 上一帧原始按键（自己做边沿）
int   g_iSeqWant[MAXSIZE] = { -1, ... };  // 上帧写入的运行时序列
int   g_iStomp[MAXSIZE];                  // 序列被 AI 顶掉的次数（诊断）

bool  g_bControl[MAXSIZE];
bool  g_bPoseSit[MAXSIZE];
bool  g_bMoving[MAXSIZE];
bool  g_bOnLadder[MAXSIZE];

float g_fControlStart[MAXSIZE];
float g_fAttackUntil[MAXSIZE];
float g_fNextClaw[MAXSIZE];
float g_fWitchLostSince[MAXSIZE];
float g_fDeadSince[MAXSIZE];
float g_fLastLog[MAXSIZE];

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
ConVar g_hWitchSpeed;
ConVar g_hNbGravity;
ConVar g_hAttackRange;
ConVar g_hAlwaysKills;
ConVar g_hZombieWitchDamage;
ConVar g_hDifficulty;

ConVar g_hSpeed;
ConVar g_hJumpHeight;
ConVar g_hClawDamage;
ConVar g_hLadder;
ConVar g_hLadderSpeed;
ConVar g_hMaxTime;
ConVar g_hThirdPerson;
ConVar g_hTPDistance;
ConVar g_hTPHeight;
ConVar g_hTPSitDrop;
ConVar g_hHint;
ConVar g_hDebug;
ConVar g_hSeqBase;

bool  g_bWanderBackup;
bool  g_bLadder;
bool  g_bThirdPerson = true;
bool  g_bHintOn = true;
bool  g_bActions;

float g_fSpeedScale   = 0.60;
float g_fJumpHeight   = 180.0;
float g_fClawDamage   = 100.0;
float g_fLadderSpeed  = 200.0;
int   g_iMaxTime;
int   g_iTPDistance   = 130;
int   g_iTPHeight     = 80;
int   g_iTPSitDrop    = 20;
int   g_iSeqBase      = 1;

Handle g_hGetNextBot;
Handle g_hGetLocomotion;
Handle g_hLocomotionReset;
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

public void OnPluginStart()
{
    if (!LoadGameData())
        SetFailState("[witch_control] 加载 gamedata/witch_control.txt 失败");

    LoadTranslations("witch_control.phrases");

    g_bActions = (GetFeatureStatus(FeatureType_Native, "ActionsManager.GetAction") == FeatureStatus_Available);
    if (!g_bActions)
        LogMessage("[witch_control] 未检测到 actions 扩展，AI 抑制关闭（女巫 AI 可能顶掉控制）");

    // 用游戏自己的参数
    g_hWitchSpeed  = FindConVar("z_witch_speed");         // witch.cpp:30  默认 300
    g_hNbGravity   = FindConVar("nb_gravity");            // zombiebotlocomotion.cpp:39  默认 1000
    g_hAttackRange = FindConVar("z_witch_attack_range");  // witch.cpp:39  默认 60
    g_hAlwaysKills = FindConVar("z_witch_always_kills");  // witch.cpp:43  默认 0
    // 女巫伤害 ConVar：director.cpp:279  ConVar ZombieWitchDamage("z_witch_damage", "100", FCVAR_CHEAT)
    // 服务器可以改它，插件默认跟随；witch_control_claw_damage > 0 时才覆盖。
    g_hZombieWitchDamage = FindConVar("z_witch_damage");
    g_hDifficulty  = FindConVar("z_difficulty");

    g_hWitchWander = FindConVar("witch_force_wander");
    if (g_hWitchWander != null)
    {
        g_bWanderBackup = g_hWitchWander.BoolValue;
        g_hWitchWander.SetBool(false);
    }

    g_hSpeed = CreateConVar("witch_control_speed", "0.60",
        "受控女巫移动速度倍率（1.0 = z_witch_speed 原速 300）",
        FCVAR_NONE, true, 0.10, true, 2.0);
    g_hJumpHeight = CreateConVar("witch_control_jump_height", "180",
        "跳跃目标高度；起跳初速 = sqrt(2*nb_gravity*此值)，源码 GetMaxJumpHeight()=180",
        FCVAR_NONE, true, 0.0, true, 400.0);
    g_hClawDamage = CreateConVar("witch_control_claw_damage", "0",
        "爪击伤害：0 = 跟随服务器 z_witch_damage（默认）；>0 = 强制覆盖。对门固定 1000（源码）",
        FCVAR_NONE, true, 0.0, true, 5000.0);
    g_hLadder = CreateConVar("witch_control_ladder", "1",
        "1 = 允许按 W 对着梯子往上爬", FCVAR_NONE, true, 0.0, true, 1.0);
    g_hLadderSpeed = CreateConVar("witch_control_ladder_speed", "200",
        "爬梯上升速度（单位/秒）", FCVAR_NONE, true, 20.0, true, 600.0);
    g_hMaxTime = CreateConVar("witch_control_max_time", "0",
        "最长接管秒数（0 = 不限）", FCVAR_NONE, true, 0.0, true, 3600.0);
    g_hThirdPerson = CreateConVar("witch_control_thirdperson", "1",
        "1 = 第三人称跟随相机；0 = 第一人称",
        FCVAR_NONE, true, 0.0, true, 1.0);
    g_hTPDistance = CreateConVar("witch_control_tp_distance", "130",
        "第三人称相机在女巫身后多远", FCVAR_NONE, true, 40.0, true, 400.0);
    g_hTPHeight = CreateConVar("witch_control_tp_height", "80",
        "第三人称相机在女巫基点上方多高", FCVAR_NONE, true, 0.0, true, 200.0);
    g_hTPSitDrop = CreateConVar("witch_control_tp_sit_drop", "20",
        "坐下时第三人称相机下压多少", FCVAR_NONE, true, 0.0, true, 80.0);
    g_hHint = CreateConVar("witch_control_hint", "1",
        "1 = 女巫刷新时给感染者显示按 E 接管的提示", FCVAR_NONE, true, 0.0, true, 1.0);
    g_hDebug = CreateConVar("witch_control_debug", "0",
        "调试日志：0=关 1=关键事件 2=每帧状态（logs/witch_control_debug.log）",
        FCVAR_NONE, true, 0.0, true, 2.0);
    g_hSeqBase = CreateConVar("witch_control_seq_base", "1",
        "运行时序列 = anim_witch 表索引 + 本值（当前 L4D2 模型实测为 1）",
        FCVAR_NONE, true, 0.0, true, 8.0);

    g_hSpeed.AddChangeHook(OnCvarChanged);
    g_hJumpHeight.AddChangeHook(OnCvarChanged);
    g_hClawDamage.AddChangeHook(OnCvarChanged);
    g_hLadder.AddChangeHook(OnCvarChanged);
    g_hLadderSpeed.AddChangeHook(OnCvarChanged);
    g_hMaxTime.AddChangeHook(OnCvarChanged);
    g_hThirdPerson.AddChangeHook(OnCvarChanged);
    g_hTPDistance.AddChangeHook(OnCvarChanged);
    g_hTPHeight.AddChangeHook(OnCvarChanged);
    g_hTPSitDrop.AddChangeHook(OnCvarChanged);
    g_hHint.AddChangeHook(OnCvarChanged);
    g_hDebug.AddChangeHook(OnCvarChanged);
    g_hSeqBase.AddChangeHook(OnCvarChanged);
    OnCvarChanged(g_hSpeed, "", "");

    RegAdminCmd("sm_witchseq", Cmd_WitchSeq, ADMFLAG_CHEATS, "打印当前受控女巫的序列/姿态/AI 状态");
    RegConsoleCmd("sm_witchrelease", Cmd_WitchRelease, "解除自己当前的女巫控制");

    HookEvent("round_start", Event_RoundStart);
    HookEvent("witch_spawn", Event_WitchSpawned);
    AddNormalSoundHook(SoundHook);

    OpenDebugLog();
    LogDebug(0, 1, 0.0, "==== 加载完成 seq_base=%d 视角=%s ====",
        g_iSeqBase, g_bThirdPerson ? "第三人称" : "第一人称");
    LogDebug(0, 1, 0.0, "anim_witch 表：0=Standing_Idle 1=Idle_Standing_Crying 2=Idle_Standing 3=Idle_Sitting 16=Melee_01 26=Agitated 51=Jump_01 53=Fall_05 69=Ladder_Ascend");
}

public void OnPluginEnd()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!g_bControl[client])
            continue;

        DetachCamera(client, true);
        if (IsClientInGame(client))
            RestorePlayer(client);
        ClearState(client);
    }

    if (g_hWitchWander != null)
        g_hWitchWander.SetBool(g_bWanderBackup);

    CloseDebugLog();
}

public void OnClientDisconnect(int client)
{
    if (!g_bControl[client])
        return;

    int witch = GetClientWitch(client);
    if (IsValidEntity(witch))
        SDKUnhook(witch, SDKHook_ThinkPost, WitchThinkPost);

    int camera = GetClientCamera(client);
    if (IsValidEntity(camera))
        RemoveEntity(camera);

    ClearState(client);
}

public void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_fSpeedScale  = g_hSpeed.FloatValue;
    g_fJumpHeight  = g_hJumpHeight.FloatValue;
    g_fClawDamage  = g_hClawDamage.FloatValue;
    g_bLadder      = g_hLadder.BoolValue;
    g_fLadderSpeed = g_hLadderSpeed.FloatValue;
    g_iMaxTime     = g_hMaxTime.IntValue;
    g_bThirdPerson = g_hThirdPerson.BoolValue;
    g_iTPDistance  = g_hTPDistance.IntValue;
    g_iTPHeight    = g_hTPHeight.IntValue;
    g_iTPSitDrop   = g_hTPSitDrop.IntValue;
    g_bHintOn      = g_hHint.BoolValue;
    g_iSeqBase     = g_hSeqBase.IntValue;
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

    // void ILocomotion::Reset(void)
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gamedata, SDKConf_Virtual, "ILocomotion::Reset"))
        g_hLocomotionReset = EndPrepSDKCall();
    else LogError("gamedata 缺少 ILocomotion::Reset");
    if (g_hLocomotionReset == null) ok = false;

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

    if (!infected || tank)
    {
        if (g_bControl[client])
            ReleaseControl(client, !infected ? "离开感染者队伍" : "变成坦克");
        g_iButtons[client] = raw;
        return Plugin_Continue;
    }

    if (!IsPlayerAlive(client))
    {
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
        ReleaseControl(client, "女巫消失或死亡");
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

    // Ctrl：坐下 / 起身（女巫坐姿 = anim_witch[3] Idle_Sitting，不碰 FL_DUCKING）
    bool duckNow = (raw & IN_DUCK) != 0;
    if (duckNow && !(prev & IN_DUCK))
    {
        g_bPoseSit[client] = !g_bPoseSit[client];
        g_bMoving[client] = false;
        LogDebug(client, 1, 0.0, "切换姿势：%s", g_bPoseSit[client] ? "坐下" : "起身");
    }

    g_bMoving[client] = !g_bPoseSit[client] &&
        (raw & (IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT)) != 0;

    if ((raw & IN_ATTACK) && !(prev & IN_ATTACK))
        DoClaw(client, witch);

    if ((raw & IN_ATTACK2) && !(prev & IN_ATTACK2) && !g_bPoseSit[client])
        TryClimbLedge(client, witch, angles);

    // 跳跃：把初速算好，和水平加速度合并成一次 SetAcceleration（否则会被后面的
    // ApplyMovement 覆盖掉 z 分量）
    bool jumpNow = !g_bPoseSit[client] && (raw & IN_JUMP) && !(prev & IN_JUMP) &&
        (GetEntityFlags(witch) & FL_ONGROUND);
    float jumpVZ = 0.0;
    if (jumpNow)
    {
        float gravity = g_hNbGravity != null ? g_hNbGravity.FloatValue : 1000.0;
        jumpVZ = SquareRoot(2.0 * gravity * g_fJumpHeight);
        LogDebug(client, 2, 0.0, "跳跃：vz=%.0f", jumpVZ);
    }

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
        g_iButtons[client] = raw;
        return changed ? Plugin_Changed : Plugin_Continue;
    }

    if (g_bPoseSit[client])
    {
        g_bOnLadder[client] = false;
        StopWitch(witch);
    }
    else
    {
        ApplyMovement(client, witch, raw, angles[1], jumpVZ);
    }

    UpdateCamera(client, witch, angles);

    g_iButtons[client] = raw;
    return changed ? Plugin_Changed : Plugin_Continue;
}

void TryTakeControl(int client)
{
    int witch = GetClientAimTarget(client, false);
    if (!IsValidEntity(witch))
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

    // 被激怒 / 正在攻击都可以接管：
    // 接管后 SuppressWitchActions 会把 WitchAttack / WitchRetreat / WitchBurn 等
    // 直接结束（DONE），把 WitchIdle / WitchAngry / WitchWander 冻结，
    // 并每 tick 把 m_rage 清零，所以不会出现 AI 和玩家抢实体的情况。

    SetClientWitch(client, witch);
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

    g_bPoseSit[client] = (GetEntProp(witch, Prop_Send, "m_nSequence") == GetAnimSeq(WITCH_ANIM_SIT));

    CreateAndEnableCamera(client);
    SDKHook(witch, SDKHook_ThinkPost, WitchThinkPost);
    SuppressWitchActions(witch);
    ShowControlHints(client);

    char model[128];
    GetWitchModel(witch, model, sizeof(model));
    LogDebug(client, 1, 0.0, "接管 witch#%d 模型=%s 序列=%d 姿态=%s 血量=%d seq_base=%d",
        witch, model, GetEntProp(witch, Prop_Send, "m_nSequence"),
        g_bPoseSit[client] ? "坐" : "站",
        GetEntProp(witch, Prop_Data, "m_iHealth"), g_iSeqBase);
}

void ReleaseControl(int client, const char[] reason)
{
    if (!g_bControl[client])
        return;

    int witch = GetClientWitch(client);
    if (IsValidEntity(witch))
        SDKUnhook(witch, SDKHook_ThinkPost, WitchThinkPost);

    // 源码 trigger 相机：Disable 只在玩家 IsAlive() 时才复位视角，所以先关相机
    DetachCamera(client, true);

    if (IsClientInGame(client))
    {
        RestorePlayer(client);
        PrintToChat(client, "[女巫] 解除控制：%s", reason);
    }

    LogDebug(client, 1, 0.0, "解除接管：%s（已接管 %.1f 秒）", reason,
        g_fControlStart[client] > 0.0 ? GetGameTime() - g_fControlStart[client] : 0.0);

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
    g_bPoseSit[client]  = false;
    g_bMoving[client]   = false;
    g_bOnLadder[client] = false;
    g_fControlStart[client]    = 0.0;
    g_fAttackUntil[client]     = 0.0;
    g_fNextClaw[client]        = 0.0;
    g_fWitchLostSince[client]  = 0.0;
    g_fDeadSince[client]       = 0.0;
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
    GetEntityRenderColor(client, g_iColorBak[client][0], g_iColorBak[client][1],
        g_iColorBak[client][2], g_iColorBak[client][3]);
    GetClientAbsOrigin(client, g_fOriginBak[client]);
    GetClientAbsAngles(client, g_fAnglesBak[client]);

    int weapon = GetEntPropEnt(client, Prop_Data, "m_hActiveWeapon");
    g_iWeaponBak[client] = IsValidEntity(weapon) ? EntIndexToEntRef(weapon) : -1;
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

    float eyeZ = g_bPoseSit[client] ? 34.0 : 58.0;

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
        pos[2] = wpos[2] + float(g_iTPHeight) - (g_bPoseSit[client] ? float(g_iTPSitDrop) : 0.0);
        if (pos[2] < wpos[2] + 20.0)
            pos[2] = wpos[2] + 20.0;
    }

    TeleportEntity(camera, pos, viewAngles, NULL_VECTOR);
}

/* ==================================================================
 * 女巫动作
 * ================================================================== */
void SetWitchAcceleration(int witch, const float accel[3])
{
    Address locomotion = GetLocomotion(witch);
    if (locomotion == Address_Null)
        return;

    SDKCall(g_hSetAcceleration, locomotion, accel);
}

// 让下一 tick 的速度等于 want：a = (want - current) / dt
// jumpVZ > 0 时用起跳初速顶替 z 分量（同一 tick 只写一次 acceleration）。
void SetDesiredVelocity(int witch, const float want[3], bool allowZ, float jumpVZ = 0.0)
{
    float cur[3];
    GetEntPropVector(witch, Prop_Data, "m_vecAbsVelocity", cur);

    float dt = GetTickInterval();
    if (dt <= 0.0)
        dt = 0.015;

    float accel[3];
    accel[0] = (want[0] - cur[0]) / dt;
    accel[1] = (want[1] - cur[1]) / dt;

    if (jumpVZ > 0.0)
        accel[2] = (jumpVZ - cur[2]) / dt;
    else
        accel[2] = allowZ ? (want[2] - cur[2]) / dt : 0.0;

    SetWitchAcceleration(witch, accel);
}

void StopWitch(int witch)
{
    if (!IsValidEntity(witch))
        return;

    float zero[3] = { 0.0, 0.0, 0.0 };
    SetDesiredVelocity(witch, zero, false);
}

void ApplyMovement(int client, int witch, int raw, float viewYaw, float jumpVZ)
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
        float speed = g_hWitchSpeed != null ? g_hWitchSpeed.FloatValue * g_fSpeedScale : 300.0 * g_fSpeedScale;

        want[0] = (fwd[0] * dir[0] + right[0] * dir[1]) * speed;
        want[1] = (fwd[1] * dir[0] + right[1] * dir[1]) * speed;

        if (g_bLadder && (raw & IN_FORWARD) && TryLadder(witch, want))
        {
            g_bOnLadder[client] = true;
            SetDesiredVelocity(witch, want, true);
            return;
        }
    }

    SetDesiredVelocity(witch, want, false, jumpVZ);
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

    if (g_bPoseSit[client])
        g_bPoseSit[client] = false;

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
            SDKHooks_TakeDamage(victim, witch, witch, damage, dtype, -1, dir);
            EmitSoundToAll("WitchZombie.ShredVictim", victim);
        }
        LogDebug(client, 1, 0.0, "爪击 幸存者#%d 伤害 %.0f 类型 0x%X", victim, damage, dtype);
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

        LogDebug(client, 1, 0.0, "爪击 %s#%d", cls, prop);
        return;
    }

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

float GetClawDamage()
{
    // 插件显式覆盖优先
    if (g_fClawDamage > 0.0)
        return g_fClawDamage;

    // 默认跟随服务器 z_witch_damage（director.cpp:279，默认 100）
    if (g_hZombieWitchDamage != null)
    {
        float d = g_hZombieWitchDamage.FloatValue;
        if (d > 0.0)
            return d;
    }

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

/* ==================================================================
 * 序列 / 姿态（ThinkPost：女巫 Think 之后写，避免被 AI 顶掉）
 * ================================================================== */
public Action WitchThinkPost(int witch)
{
    int owner = GetWitchOwner(witch);
    if (owner == -1)
        return Plugin_Continue;

    // AI 升级成 WitchAttack 的条件是 rage >= 1（witchangry.cpp:153-158）；
    // Wander 的主动攻击由 wanderrage 驱动。每 tick 归零即可让 AI 保持冷静。
    SetEntPropFloat(witch, Prop_Send, "m_rage", 0.0);
    SetEntPropFloat(witch, Prop_Send, "m_wanderrage", 0.0);

    // 攀爬时引擎自己选 Climb 序列，不覆盖
    if (IsClimbingUpToLedge(witch))
        return Plugin_Continue;

    int anim;
    if (g_fAttackUntil[owner] > GetGameTime())
        anim = WITCH_ANIM_MELEE;
    else if (g_bOnLadder[owner])
        anim = WITCH_ANIM_LADDER_UP;
    else if (!(GetEntityFlags(witch) & FL_ONGROUND))
    {
        float vel[3];
        GetEntPropVector(witch, Prop_Data, "m_vecAbsVelocity", vel);
        anim = (vel[2] > 0.0) ? WITCH_ANIM_JUMP : WITCH_ANIM_FALL;
    }
    else if (g_bPoseSit[owner])
        anim = WITCH_ANIM_SIT;
    else if (g_bMoving[owner])
        anim = WITCH_ANIM_WALK;
    else
        anim = WITCH_ANIM_STAND;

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

void SuppressWitchActions(int witch)
{
    if (!g_bActions)
        return;

    static const char names[][] =
    {
        "WitchAttack", "WitchRetreat", "WitchWander", "WitchBurn",
        "WitchAngry", "WitchIdle", "WitchKillIncapVictim",
        "InfectedShoved", "InfectedStandingActivity"
    };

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
        }
        else if (IsFreezeAction(names[i]))
        {
            action.OnUpdate = OnWitchFreezeUpdate;
        }
    }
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
    }
    else if (IsFreezeAction(name))
    {
        action.OnUpdate = OnWitchFreezeUpdate;
    }
}

public Action OnWitchTerminateUpdate(BehaviorAction action, int actor, float interval, ActionResult result)
{
    if (GetWitchOwner(actor) == -1)
        return Plugin_Continue;

    // DONE：结束当前动作，回到挂着它的父动作（父动作再被 freeze 住）
    result.type = DONE;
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
}

public Action SetTransmitHint(int entity, int client)
{
    if (!IsInfected(client))
        return Plugin_Handled;

    return Plugin_Continue;
}

void ShowControlHints(int client)
{
    ClientCommand(client, "gameinstructor_enable 1");

    char msgs[4][32] = { "WitchAttack", "WitchSkill", "WitchDuck", "WitchLose" };
    char binds[4][16] = { "+attack", "+attack2", "+duck", "+use" };
    float delays[4] = { 0.1, 4.1, 8.1, 12.1 };

    for (int i = 0; i < 4; i++)
    {
        DataPack data = new DataPack();
        data.WriteCell(client);
        data.WriteString(msgs[i]);
        data.WriteString(binds[i]);
        data.WriteCell(i == 3);   // 最后一个提示结束时关掉 gameinstructor
        CreateTimer(delays[i], Timer_ShowHint, data, TIMER_FLAG_NO_MAPCHANGE);
    }
}

Action Timer_ShowHint(Handle timer, DataPack data)
{
    data.Reset(false);
    int client = data.ReadCell();
    if (!IsValidClient(client))
    {
        delete data;
        return Plugin_Stop;
    }

    char msg[64], bind[64];
    data.ReadString(msg, sizeof(msg));
    data.ReadString(bind, sizeof(bind));
    bool final = data.ReadCell();
    Format(msg, sizeof(msg), "%T", msg, client);

    int hint = ShowInstructorHint(client, msg, bind);

    data.Reset();
    data.WriteCell(hint);
    data.WriteCell(client);
    data.WriteCell(final);
    CreateTimer(3.9, Timer_StopHint, data, TIMER_FLAG_NO_MAPCHANGE);

    return Plugin_Stop;
}

Action Timer_StopHint(Handle timer, DataPack data)
{
    data.Reset(false);
    int hint = data.ReadCell();
    int client = data.ReadCell();
    bool final = data.ReadCell();
    delete data;

    if (IsValidEntity(hint))
        RemoveEntity(hint);

    if (!IsValidClient(client) || !final)
        return Plugin_Stop;

    ClientCommand(client, "gameinstructor_enable 0");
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
    int who = -1;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_bControl[i])
        {
            who = i;
            break;
        }
    }

    if (who == -1)
    {
        ReplyToCommand(client, "[女巫] 当前没有人控制女巫");
        return Plugin_Handled;
    }

    int witch = GetClientWitch(who);
    if (!IsValidEntity(witch))
    {
        ReplyToCommand(client, "[女巫] 女巫实体已失效");
        return Plugin_Handled;
    }

    char model[128];
    GetWitchModel(witch, model, sizeof(model));
    int seq = GetEntProp(witch, Prop_Send, "m_nSequence");

    ReplyToCommand(client,
        "[女巫] 控制者=%N witch#%d\n模型=%s\n序列=%d（anim_witch 表 %d） 我们写=%d 被顶=%d\n姿态=%s 移动=%d 爬梯=%d 血量=%d rage=%.2f",
        who, witch, model, seq, seq - g_iSeqBase, g_iSeqWant[who], g_iStomp[who],
        g_bPoseSit[who] ? "坐" : "站", g_bMoving[who] ? 1 : 0, g_bOnLadder[who] ? 1 : 0,
        GetEntProp(witch, Prop_Data, "m_iHealth"),
        GetEntPropFloat(witch, Prop_Send, "m_rage"));

    if (g_bActions)
    {
        BehaviorAction attack = ActionsManager.GetAction(witch, "WitchAttack");
        ReplyToCommand(client, "[女巫] AI WitchAttack=%s", attack != INVALID_ACTION ? "进行中" : "无");
    }

    return Plugin_Handled;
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
 * 调试日志
 * ================================================================== */
void LogDebug(int client, int level, float throttle, const char[] fmt, any ...)
{
    if (g_hDebug == null || g_hDebug.IntValue < level)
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

    if (g_hDebugLog != null)
    {
        char stamp[32];
        FormatTime(stamp, sizeof(stamp), "%m/%d %H:%M:%S");
        WriteFileLine(g_hDebugLog, "[%s] %s", stamp, msg);
        FlushFile(g_hDebugLog);
    }

    PrintToServer("[witch] %s", msg);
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
