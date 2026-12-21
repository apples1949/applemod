#pragma semicolon 1
#pragma newdecls required

#include <colors>
/* 不要 include <readyup>: 本插件一个 readyup API 都没用, 而 spcomp 1.12 默认定义 REQUIRE_PLUGIN,
   任何 <插件.inc> 会被编成"必须存在"的库依赖。applemod/12v12/8v8 的插件清单里 readyup-applemod
   比本插件晚加载, 结果本插件加载失败(Could not find required plugin "readyup") —— 坦克控制权
   插件一缺席, 二控就退回引擎原版(交给他人/掉控变 AI)。 */
#include <sourcemod>
#include <left4dhooks>

/* =========================================================================
   本文件是 l4d_tank_control_eq.sp 的修改版(修改: apples1949)
   原版负责"谁当坦克"(队列 / 强制窗口 / 掉线坦克的控制权与 grace 继承), 本版保留这些,
   并在上面修过几处行为。

   注意: "跟踪石命中后的怒气加速"那套逻辑已经**迁回 Apex.sp**(坦克视野模块) ——
   由 Apex 独占 m_frustration 的写入, 本插件不再每帧补正怒气, 避免两个插件抢同一条属性。
   本插件仍然创建 tankcontrol_trac_base / _step / _after / _longlife_time /
   _longlife_step / _notify 这几个 cvar, 但只是为了让现有 cfg 的 confogl_addcvar 继续
   有效, 实际生效的数值在 Apex 的 l4d2_tankvision_* 里(叠加口径: 基础幅度 + 存活满门限 + 跟踪石命中)。

   命名口径提醒: 原版的"控制权/frustration"是 GetTankFrustration = 100 - m_frustration,
   而怒气这边直接操作引擎原始值 m_frustration(与引擎以及 l4d2_tankrage / godframes
   等怒气插件同一口径)。

   2026-11 修复(二控后"按时间"的控制权消耗量失效):
     * "按时间生效"的扣控规则(存活满 N 秒后的加成 / 阶梯可见范围 / 跟踪石加成)实际执行者
       与存活计时都在 Apex.sp 的坦克视野模块里, 本插件只创建上面那几个 cvar 供 cfg 使用。
       二控后失效的根因与修复也在 Apex.sp: 存活计时改成跟着"一辆坦克"走(跨控制者延续),
       控制权交接只清 per-life 闩锁。
     * 本插件自己的相关缺陷: 掉线坦克的 dcedTankFrustration / fTankGrace 以前用完不清零,
       后面任何一次 "AI 坦克 -> 玩家"(给克 / 二控)都会被上一辆坦克的怒气与 grace 覆盖。
       现在改成一次性交接(见 L4D2_OnTankPassControl 里的说明)。
     * 2026-12 给克同步: 玩家显式给克只调用 L4D_ReplaceTank, 以前本插件的
       queuedTankSteamId / tickets 仍停在原控制者; 动态视野的强制掉控兜底随后按这份
       陈旧队列把坦克交给"他人". 现在真人 -> 真人的坦克传递会同步到下一位实际控制者。
       同时每个真人控制者只允许一次“回满 -> 二控”; 二控耗尽后拦断原生再次许给他人,
       把传递计数固定到终局阈值, 由引擎下一拍 ReplaceWithBot 将坦克交给 AI。
   ========================================================================= */
#define TEAM_SPECTATOR          1
#define TEAM_INFECTED           3
#define ZOMBIECLASS_TANK        8
#define IS_SPECTATOR(%1)        (GetClientTeam(%1) == TEAM_SPECTATOR)
#define IS_INFECTED(%1)         (GetClientTeam(%1) == TEAM_INFECTED)
#define IS_VALID_INFECTED(%1)   (IsClientInGame(%1) && IS_INFECTED(%1))
#define IS_VALID_SPECTATOR(%1)  (IsClientInGame(%1) && IS_SPECTATOR(%1))

ArrayList h_whosHadTank;
ArrayList h_tankQueue;

ConVar 
    hTankPrint,
    hTankWindow;

GlobalForward
    hForwardOnTryOfferingTankBot,
    hForwardOnTankSelection;

char 
    queuedTankSteamId[64],
    tankInitiallyChosen[64];

float 
    fTankGrace,
    initialTankLeft,
    gotTankAt;

int dcedTankFrustration = -1;
float dcedTankAt = 0.0;
bool g_bHumanSecondGrant[MAXPLAYERS + 1];   /* 这条坦克命已经用掉唯一一次“回满 -> 二控”机会 */

/* "掉线/换边的坦克把怒气与 grace 交给接手的人"只对紧接着的那一次接手有效:
   超过这个窗口就作废, 否则上一辆坦克的值会一直挂到回合结束, 污染后面每一次
   "AI 坦克 -> 玩家"(给克 / 二控)的接手 */
#define DCED_TANK_INHERIT_WINDOW    90.0


public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    /* 原版忘了注册库名(include 里 SharedPlugin 声明的是 name = "l4d_tank_control_eq"),
       这里补上, 让 LibraryExists("l4d_tank_control_eq") 与依赖机制(RECOMMENDED: 消费方仍应按可选依赖写)生效 */
    RegPluginLibrary("l4d_tank_control_eq");

    CreateNative("GetTankSelection", Native_GetTankSelection);

    hForwardOnTryOfferingTankBot = new GlobalForward("TankControl_OnTryOfferingTankBot", ET_Ignore, Param_String);
    hForwardOnTankSelection = new GlobalForward("TankControl_OnTankSelection", ET_Ignore, Param_String);

    return APLRes_Success;
}

int Native_GetTankSelection(Handle plugin, int numParams) { return getInfectedPlayerBySteamId(queuedTankSteamId); }

public Plugin myinfo = 
{
    name = "L4D2 Tank Control",
    author = "apples1949 (原版: arti, Sheo, Sir, Altair-Sossai)",
    description = "Distributes the role of the tank evenly throughout the team, allows for overrides. (Includes forwards) [修改版: 跟踪石命中后怒气每格按 step% 扣; 无日志无控制台输出]",
    version = "0.0.33-applemod",
    url = "https://github.com/SirPlease/L4D2-Competitive-Rework"
}

public void OnPluginStart()
{
    LoadTranslation("l4d_tank_control_eq.phrases");
    LoadTranslations("common.phrases");
    
    // Event hooks
    HookEvent("player_left_start_area", PlayerLeftStartArea_Event, EventHookMode_PostNoCopy);
    HookEvent("round_start", RoundStart_Event, EventHookMode_PostNoCopy);
    HookEvent("round_end", RoundEnd_Event, EventHookMode_PostNoCopy);
    HookEvent("player_team", PlayerTeam_Event, EventHookMode_Post);
    HookEvent("player_death", PlayerDeath_Event, EventHookMode_Post);
    HookEvent("bot_player_replace", BotPlayerReplace_Event, EventHookMode_Post);
    HookEvent("player_bot_replace", PlayerBotReplace_Event, EventHookMode_Post);
    
    // Initialise the tank arrays/data values
    h_whosHadTank = new ArrayList(ByteCountToCells(64));
    h_tankQueue = new ArrayList(ByteCountToCells(64));

    // Admin commands
    RegAdminCmd("sm_tankshuffle", TankShuffle_Cmd, ADMFLAG_SLAY, "Re-picks at random someone to become tank.");
    RegAdminCmd("sm_givetank", GiveTank_Cmd, ADMFLAG_SLAY, "Gives the tank to a selected player");

    // Register the boss commands
    RegConsoleCmd("sm_tank", Tank_Cmd, "Shows who is becoming the tank.");
    RegConsoleCmd("sm_boss", Tank_Cmd, "Shows who is becoming the tank.");
    RegConsoleCmd("sm_witch", Tank_Cmd, "Shows who is becoming the tank.");
    
    // Cvars
    hTankPrint  = CreateConVar("tankcontrol_print_all", "0", "Who gets to see who will become the tank? (0 = Infected, 1 = Everyone)");
    hTankWindow = CreateConVar("tankcontrol_force_window", "0.0", "Give player that was initially going to be Tank (or was Tank and dced) back the Tank this long after Tank was given to somebody else (0 = Off)");

    /* 怒气加速参数(原“跟踪石命中后的控制权调整”):
       这段逻辑已经整体迁到 Apex.sp 的坦克视野模块, 由 Apex 直接读这几个 cvar 并接管
       m_frustration 的写入(本插件不再每帧补正怒气, 避免两个插件抢同一条属性)。
       保留这几个 cvar 的创建只为让现有 cfg 的 confogl_addcvar 继续有效。

       口径(max 语义, 不叠加): 看不见生还者时 Apex 每秒扣
         max(base(5%), 存活满 longlife_time 后的 longlife_step%, 跟踪石命中后的 step%)  */
    CreateConVar("tankcontrol_trac_base", "5.0", "基线: 引擎日常的怒气步进幅度(%%). 只用于换算比例(max 语义的基准), 不会写进游戏");
    /* 默认值必须是中性的(与基线相同 = 不加速): 这套"消耗加速"只在 12v12 配置里生效,
       由 cfg/cfgogl/applemod12v12/applemod12v12.cfg 的 confogl_addcvar 抬高到 7.0。
       这样别的模式/配置就算也加载了本插件, 也不会莫名其妙掉控更快。 */
    CreateConVar("tankcontrol_trac_step", "5.0", "跟踪石命中后, 每格怒气的扣除幅度(%%): 引擎每落一格怒气就补成该幅度. 命中本身不扣任何东西. 该值也是每格幅度的上限. 默认 5.0 = 与基线相同(不加速), 仅 12v12 配置里由 confogl_addcvar 设为 7.0");
    CreateConVar("tankcontrol_trac_after", "0.0", "跟踪石命中后, 持续按 step%% 扣的时长(秒). 0 = 直到坦克死亡或控制权交接");

    /* 长存活规则: 坦克从"真正拿到控制权"起存活满 longlife_time 秒仍未死亡, 之后每格怒气
       幅度提升到 longlife_step%. longlife_time <= 0 关闭这条规则(不影响跟踪石那条)。
       与跟踪石状态取 max, 不叠加。默认 0 = 关闭, 仅 12v12 配置里由 confogl_addcvar 开启(240 秒)。 */
    CreateConVar("tankcontrol_trac_longlife_time", "0.0", "坦克拿到控制权后存活满这么多秒仍未死亡, 该坦克每格怒气幅度提升到 longlife_step%%. <=0 关闭这条规则. 默认 0 = 关闭, 仅 12v12 配置里由 confogl_addcvar 设为 240.0");
    CreateConVar("tankcontrol_trac_longlife_step", "5.0", "存活满 longlife_time 秒后, 每格怒气的扣除幅度(%%). 默认 5.0 = 与基线相同(不加速), 仅 12v12 配置里由 confogl_addcvar 设为 6.0");
    CreateConVar("tankcontrol_trac_notify", "1", "每格怒气消耗幅度提升时(跟踪石命中 / 存活时间达到门限), 是否通知全体玩家. 0=不通知 1=通知", _, true, 0.0, true, 1.0);
}


/*=========================================================================
|                            Left4Dhooks                                  |
=========================================================================*/


public void L4D2_OnTankPassControl(int iOldTank, int iNewTank, int iPassCount)
{
    /*
    * As the Player switches to AI on disconnect/team switch, we have to make sure we're only checking this if the old Tank was AI.
    * Then apply the previous' Tank's Frustration and Grace Period (if it still had Grace)
    * We'll also be keeping the same Tank pass, which resolves Tanks that dc on 1st pass resulting into the Tank instantly going to 2nd pass.
    *
    * 注意: 这里必须"用一次就清". 以前 dcedTankFrustration / fTankGrace 只在回合开始和坦克死亡时清,
    * 于是掉线那位坦克的怒气值和 grace 会一直留着, 后面任何一次 "AI 坦克 -> 玩家"(给克 / 二控)
    * 都被旧坦克的值强行覆盖: 新坦克一上来就带着上一辆的怒气(掉控飞快), 或者拿到一段莫须有的
    * grace(引擎按时间的怒气累积被压住) —— 表现就是"二控后控制权消耗量不对/失效".
    * 玩家 -> AI 的那一跳不能清(那一刻 IsFakeClient(iOldTank) 为假, 代码不进这个分支),
    * 真正接手的是后面 AI -> 玩家 的那一次.
    */
    if (dcedTankFrustration != -1 && iOldTank >= 1 && iOldTank <= MaxClients && IsClientInGame(iOldTank) && IsFakeClient(iOldTank))
    {
        if ((GetGameTime() - dcedTankAt) <= DCED_TANK_INHERIT_WINDOW)
        {
            SetTankFrustration(iNewTank, dcedTankFrustration);
            CTimer_Start(GetFrustrationTimer(iNewTank), fTankGrace);
            L4D2Direct_SetTankPassedCount(L4D2Direct_GetTankPassedCount() - 1);
        }

        /* 不论有没有用上, 这一段交接信息到此为止 */
        dcedTankFrustration = -1;
        fTankGrace = 0.0;
        dcedTankAt = 0.0;
    }

    /* 真人 -> 真人的传递(玩家给克, 或引擎已完成的换控): 本插件的队列/票据必须跟着
       实际控制者走, 否则之后任何按 GetTankSelection 找"下一位"的逻辑都会指回旧坦克. */
    if (iOldTank != iNewTank
        && iOldTank >= 1 && iOldTank <= MaxClients && IsClientInGame(iOldTank) && !IsFakeClient(iOldTank)
        && iNewTank >= 1 && iNewTank <= MaxClients && IsClientInGame(iNewTank) && !IsFakeClient(iNewTank)
        && IS_INFECTED(iNewTank))
    {
        SyncTankQueueToController(iNewTank);
    }

    /* 只有控制者真的换了才清额度: 同一玩家刷新(A,A)不能重置已用掉的二控机会。
       AI 接管同一槽位(B,B)不受影响: 去 AI 的那一跳 old!=new 时已清掉; 新坦克命由回合/死亡清理。 */
    if (iNewTank != iOldTank)
    {
        if (iNewTank >= 1 && iNewTank <= MaxClients && IsClientInGame(iNewTank) && !IsFakeClient(iNewTank))
            g_bHumanSecondGrant[iNewTank] = false;
        if (iOldTank >= 1 && iOldTank <= MaxClients)
            g_bHumanSecondGrant[iOldTank] = false;
    }

    gotTankAt = GetGameTime();
}

/**
 * Make sure we give the tank to our queued player.
 */
public Action L4D_OnTryOfferingTankBot(int tank_index, bool &enterStatis)
{
    // Reset the tank's frustration if need be
    if (!IsFakeClient(tank_index)) 
    {
        /* 同一辆坦克的同一名真人只回满一次(一控耗尽 -> 二控)。二控再次耗尽时绝不再回满,
           也不让引擎原生抽签把坦克许给其他人: 把全局传递次数抬到终局阈值并拦下本次 offer,
           引擎下一拍就会走 ReplaceWithBot(坦克归 AI)。 */
        if (g_bHumanSecondGrant[tank_index])
        {
            L4D2Direct_SetTankPassedCount(2);
            LogMessage("[tankcontrol] %N 的第二段控制权已耗尽，阻止再次回满/原生转给他人 -> 归 AI", tank_index);
            return Plugin_Handled;
        }

        g_bHumanSecondGrant[tank_index] = true;

        PrintHintText(tank_index, "%t", "HintText");
        for (int i = 1; i <= MaxClients; i++) 
        {
            if (!IS_VALID_INFECTED(i) && !IS_VALID_SPECTATOR(i))
                continue;

            if (tank_index == i) 
                CPrintToChat(i, "%t %t", "TagRage", "RefilledBot");
            else 
                CPrintToChat(i, "%t %t", "TagRage", "Refilled", tank_index);
        }
        
        SetTankFrustration(tank_index, 100);
        /* 直接设为 2 (>1), 不依赖进入本分支前引擎计数是 0 还是 1: 第二次耗尽必定走 AI。 */
        L4D2Direct_SetTankPassedCount(2);

        return Plugin_Handled;
    }

    // Allow third party plugins to override tank selection
    char sOverrideTank[64];
    sOverrideTank[0] = '\0';
    Call_StartForward(hForwardOnTryOfferingTankBot);
    Call_PushStringEx(sOverrideTank, sizeof(sOverrideTank), SM_PARAM_STRING_UTF8, SM_PARAM_COPYBACK);
    Call_Finish();

    if (!StrEqual(sOverrideTank, ""))
        strcopy(queuedTankSteamId, sizeof(queuedTankSteamId), sOverrideTank);
    
    // If we don't have a queued tank, choose one
    if (StrEqual(queuedTankSteamId, ""))
        chooseTank(0);
    
    // Mark the player as having had tank
    if (!StrEqual(queuedTankSteamId, ""))
    {
        setTankTickets(queuedTankSteamId, 20000);

        if (h_whosHadTank.FindString(queuedTankSteamId) == -1)
            h_whosHadTank.PushString(queuedTankSteamId);

        int index = h_tankQueue.FindString(queuedTankSteamId);
        if (index != -1)
            h_tankQueue.Erase(index);
    }
    
    return Plugin_Continue;
}

public void L4D_OnLeaveStasis(int tank)
{
    // Tank is always AI here, delay by a frame.
    RequestFrame(L4D_OnLeaveStasis_Post, GetClientUserId(tank));
}

void L4D_OnLeaveStasis_Post(int userid)
{
    int tank = GetClientOfUserId(userid);
    // Tank passed from AI to a player, nothing to do here.
    if (!tank || !IsClientInGame(tank))
        return;
    
    // @Forgetest: 
    //   AI Tank may have committed suicide at the moment
    if (!IsPlayerAlive(tank) || GetEntProp(tank, Prop_Send, "m_isIncapacitated")) // Thanks to @sheo for noting the tank incap
        return;

    int newTank = getInfectedPlayerBySteamId(queuedTankSteamId);

    // Still no candidates, give up.
    if (newTank == -1)
        return;

    L4D_ReplaceTank(tank, newTank);
    L4D2Direct_SetTankPassedCount(1); // Otherwise the Tank gets 3 controls.
}

/*=========================================================================
|                                 Events                                  |
=========================================================================*/

public void OnClientDisconnect(int client)
{
    if (client >= 1 && client <= MaxClients)
        g_bHumanSecondGrant[client] = false;
}


/**
 * When a new game starts, reset the tank pool.
 */
void RoundStart_Event(Event hEvent, const char[] eName, bool dontBroadcast)
{
    CreateTimer(10.0, newGame);
    dcedTankFrustration = -1;
    fTankGrace = 0.0;
    dcedTankAt = 0.0;
    gotTankAt = 0.0;
    tankInitiallyChosen = "";
    for (int i = 1; i <= MaxClients; i++)
        g_bHumanSecondGrant[i] = false;
}

Action newGame(Handle timer)
{
    int teamAScore = L4D2Direct_GetVSCampaignScore(0);
    int teamBScore = L4D2Direct_GetVSCampaignScore(1);

    // If it's a new game, reset the tank pool
    if (teamAScore == 0 && teamBScore == 0)
    {
        h_whosHadTank.Clear();
        h_tankQueue.Clear();
        queuedTankSteamId = "";
        tankInitiallyChosen = "";
    }

    return Plugin_Stop;
}

/**
 * When the round ends, reset the active tank.
 */
void RoundEnd_Event(Event hEvent, const char[] eName, bool dontBroadcast)
{
    queuedTankSteamId = "";
    tankInitiallyChosen = "";
}

/**
 * When a player leaves the start area, choose a tank and output to all.
 */
void PlayerLeftStartArea_Event(Event hEvent, const char[] eName, bool dontBroadcast)
{
    tankInitiallyChosen = "";

    chooseTank(0);
    outputTankToAll(0);
}

/**
 * When the queued tank switches teams, choose a new one
 */
void PlayerTeam_Event(Event hEvent, const char[] name, bool dontBroadcast)
{
    int team = hEvent.GetInt("team");
    int oldTeam = hEvent.GetInt("oldteam");
    int client = GetClientOfUserId(hEvent.GetInt("userid"));
    char tmpSteamId[64];

    if (client < 1 || client > MaxClients)
        return;

    if (oldTeam == TEAM_INFECTED)
    {
        g_bHumanSecondGrant[client] = false;

        /*
        * Triggers for disconnects as well as forced-swaps and whatnot.
        * Allows us to always reliably detect when the current Tank player loses control due to unnatural reasons.
        */
        if (!IsFakeClient(client))
        {
            int zombieClass = GetEntProp(client, Prop_Send, "m_zombieClass");
            if (zombieClass == ZOMBIECLASS_TANK)
            {
                dcedTankFrustration = GetTankFrustration(client);
                fTankGrace = CTimer_GetRemainingTime(GetFrustrationTimer(client));
                dcedTankAt = GetGameTime();

                // Slight fix due to the timer seemingly always getting stuck between 0.5s~1.2s even after Grace period has passed.
                // CTimer_IsElapsed still returns false as well.
                if (fTankGrace < 0.0 || dcedTankFrustration < 100) 
                    fTankGrace = 0.0;
            }
        }

        GetClientAuthId(client, AuthId_Steam2, tmpSteamId, sizeof(tmpSteamId));

        if (StrEqual(tankInitiallyChosen, tmpSteamId))
            initialTankLeft = GetGameTime();

        if (StrEqual(queuedTankSteamId, tmpSteamId))
        {
            RequestFrame(chooseTank, 0);
            RequestFrame(outputTankToAll, 0);
        }
    }

    if (team == TEAM_INFECTED && !IsFakeClient(client) && !StrEqual(tankInitiallyChosen, ""))
    {
        GetClientAuthId(client, AuthId_Steam2, tmpSteamId, sizeof(tmpSteamId));
        if (StrEqual(tankInitiallyChosen, tmpSteamId))
        {
            /* Not touching multiple tanks with a ten-foot pole.
            Could technically be done though.. TODO? */
            int tank = getTankPlayer();

            float window = hTankWindow.FloatValue;
            if (window > 0.0 && L4D2_GetTankCount() == 1 && tank != -1 && (gotTankAt - initialTankLeft) < window)
            {
                // Delay by a frame as player needs to "settle in"
                RequestFrame(ReplaceTank, client);
            }
            else
            {
                strcopy(queuedTankSteamId, sizeof(queuedTankSteamId), tankInitiallyChosen);
                RequestFrame(outputTankToAll, 0);
            }
        }
    }
}

/**
 * Replaces the current tank with the initially chosen Tank.
 * And requeues the old Tank.
 * 
 * @param deservingTank
 *      The player to give the Tank to.
 */
void ReplaceTank(int deservingTank)
{
    int oldTank = getTankPlayer();

    if (oldTank != -1 && IS_INFECTED(deservingTank))
    {
        L4D_ReplaceTank(oldTank, deservingTank);

        char steamId[64];

        // Requeue the old tank        
        GetClientAuthId(oldTank, AuthId_Steam2, steamId, sizeof(steamId));
        if (h_tankQueue.FindString(steamId) == -1)
        {
            h_tankQueue.ShiftUp(0);
            h_tankQueue.SetString(0, steamId);
        }

        int index = h_whosHadTank.FindString(steamId);
        if (index != -1)
            h_whosHadTank.Erase(index);

        // Remove the deserving tank from the queue if they're in it
        GetClientAuthId(deservingTank, AuthId_Steam2, steamId, sizeof(steamId));
        index = h_tankQueue.FindString(steamId);
        if (index != -1)
            h_tankQueue.Erase(index);

        index = h_whosHadTank.FindString(steamId);
        if (index == -1)
            h_whosHadTank.PushString(steamId);                
    }
}

/**
 * When the tank dies, requeue a player to become tank (for finales)
 */
void PlayerDeath_Event(Event hEvent, const char[] eName, bool dontBroadcast)
{
    int victim = GetClientOfUserId(hEvent.GetInt("userid"));
    
    if (victim && IS_VALID_INFECTED(victim) && gotTankAt > 0.0)
    {
        g_bHumanSecondGrant[victim] = false;

        int zombieClass = GetEntProp(victim, Prop_Send, "m_zombieClass");
        if (zombieClass == ZOMBIECLASS_TANK) 
        {
            tankInitiallyChosen = "";
            chooseTank(0);
            gotTankAt = 0.0;
            dcedTankFrustration = -1;
            fTankGrace = 0.0;
            dcedTankAt = 0.0;
        }
    }
}

/* AI 坦克 -> 真人(含同一槽位顶替)是新的控制段, 清掉该槽位上一段留下的额度标记。 */
void BotPlayerReplace_Event(Event hEvent, const char[] eName, bool dontBroadcast)
{
    int player = GetClientOfUserId(hEvent.GetInt("player"));
    if (player >= 1 && player <= MaxClients)
        g_bHumanSecondGrant[player] = false;
}

/* 真人 -> AI 失去控制权: 该槽位已不代表原来的真人, 不能把已用额度带到下一次接手。 */
void PlayerBotReplace_Event(Event hEvent, const char[] eName, bool dontBroadcast)
{
    int player = GetClientOfUserId(hEvent.GetInt("player"));
    if (player >= 1 && player <= MaxClients)
        g_bHumanSecondGrant[player] = false;
}

/*=========================================================================
|                               Commands                                  |
=========================================================================*/


/**
 * When a player wants to find out whos becoming tank,
 * output to them.
 */
Action Tank_Cmd(int client, int args)
{
    // Only output if client is in-game and we have a queued tank
    if (!client || !IsClientInGame(client) || StrEqual(queuedTankSteamId, ""))
        return Plugin_Handled;
    
    int tankClientId = getInfectedPlayerBySteamId(queuedTankSteamId);

    if (tankClientId != -1 && (hTankPrint.BoolValue || IS_INFECTED(client) || IS_SPECTATOR(client)))
    {
        if (client == tankClientId) 
            CPrintToChat(client, "%t %t", "TagSelection", "YouBecomeTank");
        else 
            CPrintToChat(client, "%t %t", "TagSelection", "BecomeTank", tankClientId);
    }
    
    return Plugin_Handled;
}

/**
 * Shuffle the tank (randomly give to another player in
 * the pool.
 */
Action TankShuffle_Cmd(int client, int args)
{
    tankInitiallyChosen = "";

    chooseTank(0);
    outputTankToAll(0);
    
    return Plugin_Handled;
}

/**
 * Give the tank to a specific player.
 */
Action GiveTank_Cmd(int client, int args)
{
    if (client && !IsClientInGame(client))
        return Plugin_Handled;

    // Who are we targetting?
    char arg1[32];
    GetCmdArg(1, arg1, sizeof(arg1));
    
    // Try and find a matching player
    int target = FindTarget(client, arg1);

    if (target == -1 || !IsClientInGame(target) || IsFakeClient(target))
    {
        CReplyToCommand(client, "%t %t", "TagControl", "InvalidTarget");
        return Plugin_Handled;
    }

    // Checking if on our desired team
    if (!IS_INFECTED(target))
    {
        CReplyToCommand(client, "%t %t", "TagControl", "NoInfected", target);
        return Plugin_Handled;
    }
    
    // Set the tank
    char steamId[64];
    GetClientAuthId(target, AuthId_Steam2, steamId, sizeof(steamId));

    strcopy(queuedTankSteamId, sizeof(queuedTankSteamId), steamId);
    strcopy(tankInitiallyChosen, sizeof(tankInitiallyChosen), steamId);

    outputTankToAll(0);
    
    return Plugin_Handled;
}


/*=========================================================================
|                                 Stocks                                  |
=========================================================================*/


/**
 * Selects a player on the infected team from random who hasn't been
 * tank and gives it to them.
 */
void chooseTank(any data)
{
    // Allow other plugins to override tank selection.
    char sOverrideTank[64];
    sOverrideTank[0] = '\0';
    Call_StartForward(hForwardOnTankSelection);
    Call_PushStringEx(sOverrideTank, sizeof(sOverrideTank), SM_PARAM_STRING_UTF8, SM_PARAM_COPYBACK);
    Call_Finish();

    if (!StrEqual(sOverrideTank, ""))
    {
        strcopy(queuedTankSteamId, sizeof(queuedTankSteamId), sOverrideTank);
        return;
    }

    queuedTankSteamId = "";

    int nextTankIndex = PeekNextTankIndexInTheQueue();

    if (nextTankIndex == -1)
    {
        EnqueueNewInfectedPlayers();
        nextTankIndex = PeekNextTankIndexInTheQueue();
    }

    if (nextTankIndex == -1)
    {
        RemoveAllInfectedFrom(h_tankQueue);
        RemoveAllInfectedFrom(h_whosHadTank);
        EnqueueNewInfectedPlayers();
        nextTankIndex = PeekNextTankIndexInTheQueue();
    }

    if (nextTankIndex == -1)
        return;

    char steamId[64];

    h_tankQueue.GetString(nextTankIndex, steamId, sizeof(steamId));

    strcopy(queuedTankSteamId, sizeof(queuedTankSteamId), steamId);

    if (StrEqual(tankInitiallyChosen, ""))
        strcopy(tankInitiallyChosen, sizeof(tankInitiallyChosen), steamId);
}

/**
 * Sets the amount of tickets for a particular player, essentially giving them tank.
 */
void setTankTickets(const char[] steamId, int tickets)
{
    int tankClientId = getInfectedPlayerBySteamId(steamId);
    
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IS_VALID_INFECTED(i) && !IsFakeClient(i))
            L4D2Direct_SetTankTickets(i, (i == tankClientId) ? tickets : 0);
    }
}

/* 将排队者与票据同步到已经接过坦克的真人控制者, 使其成为当前授权对象。 */
void SyncTankQueueToController(int tankClient)
{
    char steamId[64];
    GetClientAuthId(tankClient, AuthId_Steam2, steamId, sizeof(steamId));
    if (steamId[0] == '\0')
        return;

    strcopy(queuedTankSteamId, sizeof(queuedTankSteamId), steamId);
    setTankTickets(steamId, 20000);

    int index = h_tankQueue.FindString(steamId);
    if (index != -1)
        h_tankQueue.Erase(index);

    if (h_whosHadTank.FindString(steamId) == -1)
        h_whosHadTank.PushString(steamId);
}

/**
 * Output who will become tank
 */
void outputTankToAll(any data)
{
    int tankClientId = getInfectedPlayerBySteamId(queuedTankSteamId);
    
    if (tankClientId != -1)
    {
        for (int i = 1; i <= MaxClients; i++) 
        {
            if (!IsClientInGame(i) || (!hTankPrint.BoolValue && !IS_INFECTED(i) && !IS_SPECTATOR(i)))
                continue;

            if (tankClientId == i) 
                CPrintToChat(i, "%t %t", "TagSelection", "YouBecomeTank");
            else 
                CPrintToChat(i, "%t %t", "TagSelection", "BecomeTank", tankClientId);
        }
    }
}

/**
 * Retrieves the current Tank player.
 * 
 * @return
 *     The tank's client index or -1 if not found.
 */
int getTankPlayer()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IS_INFECTED(i) || IsFakeClient(i))
            continue;
        
        int zombieClass = GetEntProp(i, Prop_Send, "m_zombieClass");
        
        if (zombieClass == ZOMBIECLASS_TANK)
            return i;
    }

    return -1;
}

/**
 * Retrieves a player's client index by their steam id.
 * 
 * @param steamId
 *     The steam id string to look for.
 * 
 * @return
 *     The player's client index or -1 if not found.
 */
int getInfectedPlayerBySteamId(const char[] steamId) 
{
    char tmpSteamId[64];
   
    for (int i = 1; i <= MaxClients; i++) 
    {
        if (!IS_VALID_INFECTED(i))
            continue;

        GetClientAuthId(i, AuthId_Steam2, tmpSteamId, sizeof(tmpSteamId));
        
        if (StrEqual(steamId, tmpSteamId))
            return i;
    }
    
    return -1;
}

void SetTankFrustration(int iTankClient, int iFrustration) 
{
    if (iFrustration >= 0 && iFrustration <= 100)
        SetEntProp(iTankClient, Prop_Send, "m_frustration", 100-iFrustration);
}

int GetTankFrustration(int iTankClient) 
{
    return 100 - GetEntProp(iTankClient, Prop_Send, "m_frustration");
}

CountdownTimer GetFrustrationTimer(int client)
{
    static int s_iOffs_m_frustrationTimer = -1;

    if (s_iOffs_m_frustrationTimer == -1)
        s_iOffs_m_frustrationTimer = FindSendPropInfo("CTerrorPlayer", "m_frustration") + 4;
    
    return view_as<CountdownTimer>(GetEntityAddress(client) + view_as<Address>(s_iOffs_m_frustrationTimer));
}

int PeekNextTankIndexInTheQueue()
{
    if (h_tankQueue.Length == 0)
        return -1;

    char steamId[64];

    for (int i = 0; i < h_tankQueue.Length; i++)
    {
        h_tankQueue.GetString(i, steamId, sizeof(steamId));

        int client = getInfectedPlayerBySteamId(steamId);
        if (client != -1)
            return i;
    }

    return -1;
}

void EnqueueNewInfectedPlayers()
{
    char steamId[64];

    int start = h_tankQueue.Length;
    int end = -1;

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || IsFakeClient(client) || GetClientTeam(client) != TEAM_INFECTED)
            continue;
        
        GetClientAuthId(client, AuthId_Steam2, steamId, sizeof(steamId));

        if (h_tankQueue.FindString(steamId) != -1 || h_whosHadTank.FindString(steamId) != -1)
            continue;

        h_tankQueue.PushString(steamId);

        end = h_tankQueue.Length - 1;
    }

    if (end != -1)
        ShuffleArray(h_tankQueue, start, end);
}

void RemoveAllInfectedFrom(ArrayList arrayList)
{
    char steamId[64];

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || IsFakeClient(client) || GetClientTeam(client) != TEAM_INFECTED)
            continue;
        
        GetClientAuthId(client, AuthId_Steam2, steamId, sizeof(steamId));

        int index = arrayList.FindString(steamId);
        if (index != -1)
            arrayList.Erase(index);
    }
}

void ShuffleArray(ArrayList arrayList, int start, int end)
{
    if (start == end)
        return;

    int swaps = (end - start + 1) * 2;

    for (int i = 0; i < swaps; i++)
    {
        int index1 = GetRandomInt(start, end);
        int index2 = GetRandomInt(start, end);

        if (index1 == index2)
            continue;

        arrayList.SwapAt(index1, index2);
    }
}

/**
 * Check if the translation file exists
 *
 * @param translation	Translation name.
 * @noreturn
 */
stock void LoadTranslation(const char[] translation)
{
	char
		sPath[PLATFORM_MAX_PATH],
		sName[64];

	FormatEx(sName, sizeof(sName), "translations/%s.txt", translation);
	BuildPath(Path_SM, sPath, sizeof(sPath), sName);
	if (!FileExists(sPath))
		SetFailState("Missing translation file %s.txt", translation);

	LoadTranslations(translation);
}
