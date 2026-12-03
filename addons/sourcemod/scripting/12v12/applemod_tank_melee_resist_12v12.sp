/**
 * ============================================================================
 *  applemod_tank_melee_resist_12v12.sp
 *  -  12v12 坦克近战压制减伤（白色闪轮廓）
 * ============================================================================
 *  applemod12v12 (12v12 versus) 定制插件
 *
 *  需求（服主，2026-12-03）：
 *    坦克在 1 秒内受到 3 次近战伤害 -> 之后该坦克受到的生还者伤害减半，
 *    并给坦克套上「白色闪烁轮廓」（参考标记插件的标记轮廓做法）；
 *    减伤期间只要 3 秒没再吃到近战伤害，就取消减伤并取消轮廓；
 *    坦克进入 / 退出这个状态时向全体玩家输出聊天消息。
 *
 *  行为细节：
 *    · 只统计「生还者用近战武器命中坦克」的伤害：
 *        - damage > 0；
 *        - damage type 带 DMG_CLUB 或 DMG_SLASH（近战武器命中，参考
 *          l4d2_playstats / l4d2_skill_detect 对 melee 的判定）；
 *        - 触发者手里拿的 / 伤害来源是 weapon_melee
 *          （拿枪的枪托推击虽然也是 DMG_CLUB，但不算近战伤害）。
 *      3 次命中必须落在 _window（默认 1.0 秒）内。
 *    · 命中 3 次时进入减伤状态；该时刻之前的伤害不回溯，从下一次伤害开始
 *      生的生还者伤害统一乘 _multiplier（默认 0.5）。伤害减半只改本次
 *      传递的 damage，不写坦克血量、不改武器数据。
 *    · 减伤期间每吃到一次近战伤害就把 3 秒计时重置；超过 _duration
 *      （默认 3.0 秒）没有近战伤害则退出状态。
 *    · 轮廓：m_iGlowType=3（常亮）+ m_bFlashing=1 + 白色 m_glowColorOverride，
 *      m_nGlowRange 由 _glow_range 控制（0=不限距离）。退出时把五个 glow
 *      属性全部清零，不残留。
 *    · 坦克死亡 / 换队 / 换图 / 回合结束 / 断线时静默清理状态（不刷退出消息）；
 *      只有「3 秒超时」这一种正常退出会播报。
 *
 *  ConVar（12v12 的 applemod12v12.cfg 里已配置）：
 *    applemod12v12_tankmelee_enable      1      总开关
 *    applemod12v12_tankmelee_hits        3      触发所需近战命中次数
 *    applemod12v12_tankmelee_window      1.0    统计窗口（秒）
 *    applemod12v12_tankmelee_duration    3.0    无近战伤害多久后退出（秒）
 *    applemod12v12_tankmelee_multiplier  0.5    减伤期间的伤害倍率
 *    applemod12v12_tankmelee_glow_range  0      轮廓可见距离（0=不限）
 *    applemod12v12_tankmelee_announce    1      是否向全体输出进入/退出消息
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdkhooks>
#include <sdktools>

#define PLUGIN_VERSION       "1.0.0"

#define TEAM_SURVIVOR        2
#define TEAM_INFECTED        3
#define ZOMBIE_CLASS_TANK    8

#define MAX_HITS             8          // 命中时间戳缓冲上限（_hits 的上限）
#define GLOW_TYPE_CONSTANT   3          // L4D2Glow_Constant
#define GLOW_COLOR_WHITE     0xFFFFFF   // RGB(255,255,255)

ConVar g_hEnabled;
ConVar g_hHitsNeeded;
ConVar g_hWindow;
ConVar g_hDuration;
ConVar g_hMultiplier;
ConVar g_hGlowRange;
ConVar g_hAnnounce;

bool  g_bEnabled = true;
int   g_iHitsNeeded = 3;
float g_fWindow = 1.0;
float g_fDuration = 3.0;
float g_fMultiplier = 0.5;
int   g_iGlowRange = 0;
bool  g_bAnnounce = true;

// 每名玩家（坦克槽位）的状态
bool   g_bResist[MAXPLAYERS + 1];
Handle g_hResistTimer[MAXPLAYERS + 1];
float  g_fHitTimes[MAXPLAYERS + 1][MAX_HITS];   // 最近 MAX_HITS 次近战命中的游戏时间
int    g_iHitCount[MAXPLAYERS + 1];

public Plugin myinfo =
{
    name        = "Applemod 12v12 Tank Melee Resist",
    author      = "apples1949",
    description = "坦克 1 秒内被近战命中 3 次后进入伤害减半 + 白色闪轮廓状态，3 秒无近战伤害后退出并全体播报。",
    version     = PLUGIN_VERSION,
    url         = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    if (GetEngineVersion() != Engine_Left4Dead2) {
        strcopy(error, err_max, "This plugin only runs in \"Left 4 Dead 2\" game.");
        return APLRes_SilentFailure;
    }

    return APLRes_Success;
}

public void OnPluginStart()
{
    g_hEnabled = CreateConVar(
        "applemod12v12_tankmelee_enable",
        "1",
        "12v12：是否启用坦克近战压制减伤。0=关闭, 1=开启。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    g_hHitsNeeded = CreateConVar(
        "applemod12v12_tankmelee_hits",
        "3",
        "触发减伤所需的近战命中次数（默认 3）。",
        FCVAR_NOTIFY, true, 2.0, true, 8.0
    );

    g_hWindow = CreateConVar(
        "applemod12v12_tankmelee_window",
        "1.0",
        "统计窗口（秒）：多少次近战命中要落在这么长的时间内才触发（默认 1.0）。",
        FCVAR_NOTIFY, true, 0.1, true, 10.0
    );

    g_hDuration = CreateConVar(
        "applemod12v12_tankmelee_duration",
        "3.0",
        "减伤状态下超过多少秒没有再次受到近战伤害就退出（默认 3.0）。",
        FCVAR_NOTIFY, true, 0.5, true, 30.0
    );

    g_hMultiplier = CreateConVar(
        "applemod12v12_tankmelee_multiplier",
        "0.5",
        "减伤期间坦克受到的生还者伤害倍率（默认 0.5 = 减半）。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    g_hGlowRange = CreateConVar(
        "applemod12v12_tankmelee_glow_range",
        "0",
        "白色闪轮廓的可见距离（0=不限距离）。",
        FCVAR_NOTIFY, true, 0.0, true, 5000.0
    );

    g_hAnnounce = CreateConVar(
        "applemod12v12_tankmelee_announce",
        "1",
        "1=坦克进入/退出减伤状态时向全体输出聊天消息。0=不输出。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    CreateConVar(
        "applemod12v12_tankmelee_version",
        PLUGIN_VERSION,
        "Applemod 12v12 Tank Melee Resist 版本号",
        FCVAR_NOTIFY|FCVAR_DONTRECORD
    );

    g_hEnabled.AddChangeHook(ConVarChanged);
    g_hHitsNeeded.AddChangeHook(ConVarChanged);
    g_hWindow.AddChangeHook(ConVarChanged);
    g_hDuration.AddChangeHook(ConVarChanged);
    g_hMultiplier.AddChangeHook(ConVarChanged);
    g_hGlowRange.AddChangeHook(ConVarChanged);
    g_hAnnounce.AddChangeHook(ConVarChanged);

    ReadCvars();

    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("round_end", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("player_death", Event_PlayerDeath, EventHookMode_PostNoCopy);
    HookEvent("player_team", Event_PlayerTeam, EventHookMode_PostNoCopy);
    HookEvent("tank_spawn", Event_TankSpawn, EventHookMode_PostNoCopy);

    // 可选插件多半是比赛配置执行时才加载（晚加载），补挂已经在场的玩家。
    for (int i = 1; i <= MaxClients; i++) {
        if (IsClientInGame(i)) {
            SDKHook(i, SDKHook_OnTakeDamage, OnTakeDamage);
        }
    }
}

void ConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    ReadCvars();
}

void ReadCvars()
{
    g_bEnabled = g_hEnabled.BoolValue;

    g_iHitsNeeded = g_hHitsNeeded.IntValue;
    if (g_iHitsNeeded < 2) {
        g_iHitsNeeded = 2;
    }
    if (g_iHitsNeeded > MAX_HITS) {
        g_iHitsNeeded = MAX_HITS;
    }

    g_fWindow = g_hWindow.FloatValue;
    if (g_fWindow < 0.1) {
        g_fWindow = 0.1;
    }

    g_fDuration = g_hDuration.FloatValue;
    if (g_fDuration < 0.5) {
        g_fDuration = 0.5;
    }

    g_fMultiplier = g_hMultiplier.FloatValue;
    if (g_fMultiplier < 0.0) {
        g_fMultiplier = 0.0;
    }
    if (g_fMultiplier > 1.0) {
        g_fMultiplier = 1.0;
    }

    g_iGlowRange = g_hGlowRange.IntValue;
    if (g_iGlowRange < 0) {
        g_iGlowRange = 0;
    }

    g_bAnnounce = g_hAnnounce.BoolValue;
}

public void OnClientPutInServer(int client)
{
    SDKHook(client, SDKHook_OnTakeDamage, OnTakeDamage);
}

public void OnClientDisconnect(int client)
{
    SDKUnhook(client, SDKHook_OnTakeDamage, OnTakeDamage);
    ClearState(client);
}

public void OnMapStart()
{
    ClearAll();
}

public void OnMapEnd()
{
    ClearAll();
}

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    ClearAll();
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    ClearAll();
}

void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));

    if (client <= 0 || client > MaxClients) {
        return;
    }

    ClearState(client);
}

void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));

    if (client <= 0 || client > MaxClients) {
        return;
    }

    ClearState(client);
}

void Event_TankSpawn(Event event, const char[] name, bool dontBroadcast)
{
    // 新坦克（含坦克传人）不继承上一个坦克的减伤 / 轮廓。
    // 只清这个槽位：万一同一回合存在多个坦克，不要误清别的坦克的状态。
    int client = GetClientOfUserId(event.GetInt("userid"));

    if (client <= 0 || client > MaxClients) {
        return;
    }

    ClearState(client);
}

public Action OnTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[3], float damagePosition[3], int damagecustom)
{
    if (!g_bEnabled || damage <= 0.0) {
        return Plugin_Continue;
    }

    if (!IsTank(victim)) {
        // 槽位残留了减伤状态（坦克已死亡/换职业）时静默清掉，避免轮廓挂着不放。
        if (victim > 0 && victim <= MaxClients && g_bResist[victim]) {
            ClearState(victim);
        }

        return Plugin_Continue;
    }

    bool changed = false;

    // 减伤：只作用于「来自生还者」的伤害。本次伤害是减半后的值，不改血量。
    if (g_bResist[victim] && IsSurvivor(attacker)) {
        damage *= g_fMultiplier;
        changed = true;
    }

    // 近战命中：每次近战伤害都算一次；减伤期间它同时负责重置 3 秒计时。
    if (IsSurvivor(attacker) && IsMeleeAttack(attacker, inflictor, damagetype)) {
        RegisterMeleeHit(victim);
    }

    return changed ? Plugin_Changed : Plugin_Continue;
}

/**
 * 这次伤害是不是「生还者的近战武器命中」。
 *
 * 近战武器命中在 L4D2 里的 damage type 带 DMG_CLUB 或 DMG_SLASH；
 * 拿枪的枪托推击也是 DMG_CLUB，所以还要确认武器实体是 weapon_melee。
 */
bool IsMeleeAttack(int attacker, int inflictor, int damagetype)
{
    if (!(damagetype & (DMG_CLUB | DMG_SLASH))) {
        return false;
    }

    char classname[64];

    if (inflictor > MaxClients && IsValidEntity(inflictor)) {
        if (GetEntityClassname(inflictor, classname, sizeof(classname))
            && StrEqual(classname, "weapon_melee", false)) {
            return true;
        }
    }

    // 伤害来源不是武器实体时，退回判断攻击者当前手持武器。
    GetClientWeapon(attacker, classname, sizeof(classname));

    return StrEqual(classname, "weapon_melee", false);
}

/**
 * 记录一次近战命中；命中数达到阈值且都落在窗口内时进入减伤状态。
 */
void RegisterMeleeHit(int tank)
{
    float now = GetGameTime();

    if (g_bResist[tank]) {
        // 减伤期间：只重置退出计时，不重复播报。
        RestartResistTimer(tank);
        return;
    }

    int needed = g_iHitsNeeded;
    int count = g_iHitCount[tank];

    if (count < needed) {
        g_fHitTimes[tank][count] = now;
        g_iHitCount[tank] = count + 1;
    } else {
        for (int i = 1; i < needed; i++) {
            g_fHitTimes[tank][i - 1] = g_fHitTimes[tank][i];
        }

        g_fHitTimes[tank][needed - 1] = now;
    }

    if (g_iHitCount[tank] < needed) {
        return;
    }

    if (now - g_fHitTimes[tank][0] <= g_fWindow) {
        EnterResist(tank);
    }
}

void EnterResist(int tank)
{
    g_bResist[tank] = true;

    // 进入状态后，窗口内的历史命中不再需要；退出时重新从 0 开始统计。
    g_iHitCount[tank] = 0;
    for (int i = 0; i < MAX_HITS; i++) {
        g_fHitTimes[tank][i] = 0.0;
    }

    SetTankGlow(tank, true);
    RestartResistTimer(tank);

    if (g_bAnnounce) {
        PrintToChatAll("\x03[坦克] \x01坦克在 %.1f 秒内被近战命中 %d 次，进入伤害减半状态（白色闪轮廓）",
            g_fWindow, g_iHitsNeeded);
    }
}

/**
 * 退出减伤状态并播报（只有「3 秒没有近战伤害」这一种正常退出会走到这里）。
 * 死亡 / 换队 / 换图等静默清理走 ClearState()，不播报。
 */
void ExitResist(int tank)
{
    if (!g_bResist[tank]) {
        return;
    }

    g_bResist[tank] = false;

    StopResistTimer(tank);

    g_iHitCount[tank] = 0;
    for (int i = 0; i < MAX_HITS; i++) {
        g_fHitTimes[tank][i] = 0.0;
    }

    if (IsClientInGame(tank)) {
        SetTankGlow(tank, false);
    }

    if (g_bAnnounce) {
        PrintToChatAll("\x03[坦克] \x01坦克 %.1f 秒内未再受到近战伤害，伤害减半状态结束", g_fDuration);
    }
}

/**
 * 静默清理某个槽位的状态（坦克死亡 / 换队 / 断线 / 不再是坦克）。
 * 不播报、不影响其它玩家。
 */
void ClearState(int client)
{
    if (client <= 0 || client > MaxClients) {
        return;
    }

    StopResistTimer(client);

    g_iHitCount[client] = 0;
    for (int i = 0; i < MAX_HITS; i++) {
        g_fHitTimes[client][i] = 0.0;
    }

    if (g_bResist[client]) {
        g_bResist[client] = false;

        if (IsClientInGame(client)) {
            SetTankGlow(client, false);
        }
    }
}

void ClearAll()
{
    for (int i = 1; i <= MaxClients; i++) {
        ClearState(i);
    }
}

void RestartResistTimer(int client)
{
    StopResistTimer(client);

    g_hResistTimer[client] = CreateTimer(
        g_fDuration,
        Timer_EndResist,
        GetClientUserId(client),
        TIMER_FLAG_NO_MAPCHANGE
    );
}

void StopResistTimer(int client)
{
    if (g_hResistTimer[client] != null) {
        delete g_hResistTimer[client];
        g_hResistTimer[client] = null;
    }
}

public Action Timer_EndResist(Handle timer, any userid)
{
    int client = GetClientOfUserId(userid);

    if (client <= 0 || client > MaxClients) {
        return Plugin_Stop;
    }

    // 只认当前这一颗计时器；被 RestartResistTimer 换掉的老计时器一律忽略。
    if (g_hResistTimer[client] != timer) {
        return Plugin_Stop;
    }

    g_hResistTimer[client] = null;

    if (!g_bResist[client]) {
        return Plugin_Stop;
    }

    ExitResist(client);

    return Plugin_Stop;
}

/**
 * 白色闪烁轮廓。
 *
 * 用 L4D2 的 glow netprop（DT_GlowProperty）：m_iGlowType=3（常亮）、
 * m_glowColorOverride=白色、m_bFlashing=1（闪）、m_nGlowRange 控制距离。
 * 退出时把全部字段清零，不在坦克身上留任何残余 glow。
 */
void SetTankGlow(int client, bool enable)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client)) {
        return;
    }

    if (!HasEntProp(client, Prop_Send, "m_iGlowType")) {
        return;
    }

    if (enable) {
        SetEntProp(client, Prop_Send, "m_iGlowType", GLOW_TYPE_CONSTANT);
        SetEntProp(client, Prop_Send, "m_glowColorOverride", GLOW_COLOR_WHITE);
        SetEntProp(client, Prop_Send, "m_nGlowRange", g_iGlowRange);

        if (HasEntProp(client, Prop_Send, "m_nGlowRangeMin")) {
            SetEntProp(client, Prop_Send, "m_nGlowRangeMin", 0);
        }

        if (HasEntProp(client, Prop_Send, "m_bFlashing")) {
            // m_bFlashing 是 1 bit 的字段，必须显式传 size=1（与 LMC_Black_and_White_Notifier
            // 的写法一致），否则会按默认 4 字节写入，踩到相邻的 glow 字段。
            SetEntProp(client, Prop_Send, "m_bFlashing", 1, 1);
        }
    } else {
        SetEntProp(client, Prop_Send, "m_iGlowType", 0);
        SetEntProp(client, Prop_Send, "m_glowColorOverride", 0);
        SetEntProp(client, Prop_Send, "m_nGlowRange", 0);

        if (HasEntProp(client, Prop_Send, "m_nGlowRangeMin")) {
            SetEntProp(client, Prop_Send, "m_nGlowRangeMin", 0);
        }

        if (HasEntProp(client, Prop_Send, "m_bFlashing")) {
            SetEntProp(client, Prop_Send, "m_bFlashing", 0, 1);
        }
    }
}

bool IsTank(int client)
{
    return (client > 0
        && client <= MaxClients
        && IsClientInGame(client)
        && GetClientTeam(client) == TEAM_INFECTED
        && IsPlayerAlive(client)
        && GetEntProp(client, Prop_Send, "m_zombieClass") == ZOMBIE_CLASS_TANK);
}

bool IsSurvivor(int client)
{
    return (client > 0
        && client <= MaxClients
        && IsClientInGame(client)
        && GetClientTeam(client) == TEAM_SURVIVOR);
}
