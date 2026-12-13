#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION "1.0.0"

// ============================================================================
//  Applemod 12v12 —— 地图新增实体：靠近高亮 + 按 E 互动 + 梯子通用化
// ----------------------------------------------------------------------------
//  作者：apples1949
//
//  【这个插件解决什么问题】
//  12v12 服在 6 张地图上用「造物插件」(l4d2_spawn_props) 手工加了若干道具：
//  用于爬高的梯子、用于跨越的地形道具，以及一个 models/extras/info_speech_
//  australium.mdl 的「标记物」。这些道具目前只存在于桌面上的编辑器导出记录
//  （c1m2_streets.cfg / c2m2_fairgrounds.cfg / c2m3_coaster.cfg /
//    c3m4_plantation.cfg / c5m3_cemetery.cfg / c5m4_quarter.cfg）。
//  本插件把这些坐标/模型/角度/solid **内置成数据表**，服务器装上插件即生效，
//  不再依赖 stripper 配置。
//
//  【三件事】
//   1. 靠近高亮（**常亮，不闪烁**）：有存活生还者进入站点任一实体的
//      glowRange（默认 1000 HU）内、且该站点本回合还没被互动过 →
//      让「按钮」道具常亮描边（L4D2Glow_Constant + flashing=false），
//      提示玩家这里能按 E。用常亮而不是闪烁，一是需求只要"一直标记高亮"，
//      二是闪烁会让客户端每帧重算描边 alpha，开销更大。
//   2. 按 E 互动：不用 SDKHook_Use（L4D2 对普通 prop 不派发 Use，必然没反应），
//      也不用 func_button（需要 brush 模型，插件造不出来）。改为在
//      OnPlayerRunCmd 里检测 IN_USE 的**按下边沿**（上一 tick 没按、这一 tick
//      按了），再判定「离按钮足够近 + 视线朝向它」。命中就把站点标记为已激活：
//      关闭按钮高亮，然后给梯子开常亮高亮。
//   3. 梯子通用化：函数 func_simpleladder 的 m_iTeamNum 语义是
//      0 = 所有队伍、2 = 生还者、3 = 特感。目标是一律改成 0（两队都能爬）。
//      实现方式是「以地图原梯子为模板新建一把 team=0 的，再删掉原梯子」，
//      原因见 CreateBrushLadder 的注释（改已有梯子的 team 对生还者无效，
//      NavLadder 在实体 spawn 时就固化了）。
//
//  【c5m4_quarter 专属流程】
//  站点 l4d2_spawn_props_object_2026-12-12_23-28 的那个标记物就是触发按钮。
//  玩家按 E 触发之后：
//    - 对 door_survival（编辑器日志里的 888）开高亮；
//    - 把 door_survival(888) 与 window_survival(892) 都改成「透明 + 可穿透」。
//  注意：日志里的 888 / 892 是**编辑期实体索引**，重载地图一定会变，所以运行时
//  必须按 targetname 查找（888 = door_survival，892 = window_survival）；
//  targetname 找不到时再退化为按日志坐标就近匹配。
//
//  【为什么梯子的高亮要单独处理】
//  L4D2_SetEntityGlow 返回 bool，实体不支持 glow（netclass 里没有 m_iGlowType，
//  或者引擎不认）时返回 false。func_simpleladder 是否能发光不能假定。所以：
//    - 先用 FindSendPropInfo(netclass, "m_iGlowType") 预检；
//    - 即便预检通过，仍以 L4D2_SetEntityGlow 的返回值为准；返回 false 就
//      **降级**为「在梯子位置生成一个不可见的 prop_dynamic_override 克隆体
//      来发光」。降级体是 prop_dynamic_override（netclass 走 CBaseAnimating，
//      确定支持 m_Glow），只用来画描边：RENDER_NONE + 全透明 + 无碰撞，
//      不参与任何碰撞与攀爬，纯粹是视觉替身。
//      这个手法与仓库里 l4d2_tank_props_glow.sp 的 CreateGlow() 完全一致。
//
//  【事件 / 定时器 / 状态 流转图】
//
//    OnPluginStart
//      ├─ 建 ConVar（全部 applemod12v12_propsinteract_ 前缀，不 AutoExecConfig）
//      ├─ HookEvent("round_start", PostNoCopy)
//      └─ HookEvent("round_end",   PostNoCopy)
//
//    OnMapStart
//      ├─ precache 本插件会用到的 3 个模型（只有这 3 个）
//      ├─ CleanupAll()：先把上一张图残留全清掉（保险）
//      └─ MarkSitesForCurrentMap()：按 GetCurrentMap() 决定哪些站点生效
//
//    round_start(PostNoCopy)
//      ├─ CleanupAll()            （先清，防止重复 round_start 造成双倍实体）
//      ├─ ResetRoundState()       （清 used / glow / 代理体 等本回合状态）
//      ├─ SpawnAllSites()         （生成站点道具 + 需要新建的 func_simpleladder）
//      └─ StartTickTimer()        （0.2s TIMER_REPEAT，重复创建前先 Kill）
//
//    tickTimer（每 0.2s）
//      ├─ 每个站点：是否有存活生还者在其任一实体 glowRange 内 → g_bSiteNear[]
//      ├─ 按「按钮归属站点」聚合，决定按钮开/关高亮
//      └─ glow_others 开启时，其余道具与梯子同样跟随时开/关
//
//    OnPlayerRunCmd（每 tick，每个玩家）
//      └─ IN_USE 按下边沿 → TryInteract()
//           └─ 找最近且在朝向锥内的未激活站点按钮
//                ├─ MarkSiteGroupUsed()   （含共用同一按钮的站点组）
//                ├─ 关掉该组所有高亮
//                └─ 若是 c5m4 触发站点 → ApplyC5m4Flow()
//
//    round_end(PostNoCopy) / OnMapEnd
//      └─ CleanupAll()            （删掉插件造的所有实体 + 代理体 + 停 tick）
//
//    OnClientDisconnect
//      └─ g_iPrevButtons[client] = 0（防止槽位复用后把上一次的按键状态带过来）
//
//  【保守原则】
//  任何找不到的实体 / 梯子只写日志，绝不 SetFailState —— 一张图的数据对不上
//  不应该影响服务器运行。
// ============================================================================

// ----------------------------------------------------------------------------
//  常量
// ----------------------------------------------------------------------------

#define TEAM_SURVIVOR       2

#define DATA_SITES          10   // 内置站点数据表的条目数（必须与下面各 const 表逐行对齐）
#define MAX_SITES           DATA_SITES  // 运行时数组上限
#define MAX_SITE_PROPS      8    // 单个站点最多几个道具（实际最多 4 个）
#define MAX_SLOTS           (MAX_SITE_PROPS + 1)  // 最后一个 slot 固定留给梯子

#define NO_SITE             (-1)
#define NO_SLOT             (-1)

// 梯子来源
#define LADDER_NONE         0    // 该站点没有梯子相关操作
#define LADDER_CREATE       1    // 插件新建 func_simpleladder（数据里有 brush/origin/normal）
#define LADDER_RETARGET     2    // 改地图原有梯子的 team（靠 Selected ladder 日志定位）

// 高亮颜色，与造物插件 LockGlow 的 LOCK_COLORS 一致（橙）
#define GLOW_R              255
#define GLOW_G              140
#define GLOW_B              0

#define TICK_INTERVAL       0.2

// glow 能力缓存（slot 级）
// GLOW_GIVEUP 是终态：连降级代理体都建不出来/不发光时置上，
// 之后这个 slot 永久不再尝试 —— 否则每 0.2s 会重复建一次代理体再删，
// 既刷日志也浪费实体。
#define GLOW_UNKNOWN        0
#define GLOW_SUPPORTED      1
#define GLOW_UNSUPPORTED    (-1)
#define GLOW_GIVEUP         (-2)

// c5m4 专属目标（编辑器日志 888 / 892）
#define C5M4_DOOR_NAME      "door_survival"
#define C5M4_WINDOW_NAME    "window_survival"

// 梯子坐标就近匹配的容差（HU）
#define LADDER_MATCH_RADIUS 128.0

// 「以原梯子为模板」时允许的最大距离（HU）。
// 超出这个距离说明本图没有对应的那把梯子，此时不采用模板、也不删原梯子，
// 而是纯按数据表坐标新建。避免误删/误搬无关梯子。
#define LADDER_TPL_RADIUS   64.0

// ----------------------------------------------------------------------------
//  模型
// ----------------------------------------------------------------------------

#define MDL_BUTTON          "models/extras/info_speech_australium.mdl"
#define MDL_METALLADDER     "models/props_c17/metalladder001.mdl"
#define MDL_TRAINLADDER     "models/props_vehicles/train_ladder.mdl"

// 梯子自身没有 .mdl（brush 模型 "*N" 不能给 prop_dynamic 用），
// 降级发光体统一借这个模型当"描边替身"。
#define MDL_GLOW_PROXY_FALLBACK MDL_METALLADDER

static const char g_sPrecacheModels[][] =
{
    MDL_BUTTON,
    MDL_METALLADDER,
    MDL_TRAINLADDER,
    MDL_GLOW_PROXY_FALLBACK
};

// ----------------------------------------------------------------------------
//  站点数据表
// ----------------------------------------------------------------------------
//
//  每个「站点」= 造物插件一次编辑产生的一批实体（cfg 里一个 add: 块，
//  以 targetname = l4d2_spawn_props_object_<时间戳> 分组）。
//
//  站点索引与下表严格对齐（0..9 共 10 个站点）：
//    0  c5m4_quarter     ..._2026-12-12_23-28   1 个按钮（c5m4 触发站点）
//    1  c5m4_quarter     ..._2026-12-12_23-42   3 梯子道具 + 1 按钮；改地图梯子 *91
//    2  c1m2_streets     ..._2026-12-12_17-37   2 个 train_ladder（无按钮，共用站点 4）
//    3  c1m2_streets     ..._2026-12-12_17-54   1 个 train_ladder（无按钮，共用站点 4）
//    4  c1m2_streets     ..._2026-12-12_18-00   1 个按钮 + 新建梯子 *7
//    5  c2m2_fairgrounds ..._2026-12-12_19-37   2 梯子道具 + 1 按钮
//    6  c2m2_fairgrounds ..._2026-12-13_00-34   1 梯子道具 + 1 按钮
//    7  c2m3_coaster     ..._2026-12-12_19-52   2 梯子道具 + 1 按钮；改地图梯子 *159
//    8  c3m4_plantation  ..._2026-12-12_20-53   1 梯子道具 + 1 按钮；改地图梯子 *29
//    9  c5m3_cemetery    ..._2026-12-12_23-18   1 梯子道具 + 1 按钮；改地图梯子 *147
//
//  c1m2 的 17-37 / 17-54 两个站点**没有任何按钮**：它们是纯视觉/碰撞的
//  train_ladder，三段叠在同一根梯子上。设计上让它们共用 18-00 站点的那个按钮
//  （buttonOwner = 4）：玩家站在任一段旁边按 E 都能激活整组。见 g_iSiteButtonOwner。

#define C5M4_TRIGGER_SITE   0

static const char g_sSiteMap[MAX_SITES][] =
{
    "c5m4_quarter",      // 0
    "c5m4_quarter",      // 1
    "c1m2_streets",      // 2
    "c1m2_streets",      // 3
    "c1m2_streets",      // 4
    "c2m2_fairgrounds",  // 5
    "c2m2_fairgrounds",  // 6
    "c2m3_coaster",      // 7
    "c3m4_plantation",   // 8
    "c5m3_cemetery"      // 9
};

// 站点 tag（= 造物插件写进 targetname 的值；运行时用来在服务器上定位实体）
static const char g_sSiteTag[MAX_SITES][] =
{
    "l4d2_spawn_props_object_2026-12-12_23-28",
    "l4d2_spawn_props_object_2026-12-12_23-42",
    "l4d2_spawn_props_object_2026-12-12_17-37",
    "l4d2_spawn_props_object_2026-12-12_17-54",
    "l4d2_spawn_props_object_2026-12-12_18-00",
    "l4d2_spawn_props_object_2026-12-12_19-37",
    "l4d2_spawn_props_object_2026-12-13_00-34",
    "l4d2_spawn_props_object_2026-12-12_19-52",
    "l4d2_spawn_props_object_2026-12-12_20-53",
    "l4d2_spawn_props_object_2026-12-12_23-18"
};

// 道具数据表：扁平存放，用 g_iSitePropStart / g_iSitePropCount 切片。
// 索引 站点0..9 顺序 → 共 21 个道具（与 6 个 cfg 的 21 个 add: 实体一一对应）。
static const char g_sPropModel[][64] =
{
    // ---- 站点 0：c5m4_quarter ..._23-28（1 个，就是 c5m4 的触发按钮）----
    MDL_BUTTON,                  //  0

    // ---- 站点 1：c5m4_quarter ..._23-42（3 个 metalladder + 1 个按钮）----
    MDL_METALLADDER,             //  1
    MDL_METALLADDER,             //  2
    MDL_METALLADDER,             //  3
    MDL_BUTTON,                  //  4

    // ---- 站点 2：c1m2_streets ..._17-37（2 个 train_ladder，无按钮）----
    MDL_TRAINLADDER,             //  5
    MDL_TRAINLADDER,             //  6

    // ---- 站点 3：c1m2_streets ..._17-54（1 个 train_ladder，无按钮）----
    MDL_TRAINLADDER,             //  7

    // ---- 站点 4：c1m2_streets ..._18-00（1 个按钮；梯子 *7 走 LADDER_CREATE）----
    MDL_BUTTON,                  //  8

    // ---- 站点 5：c2m2_fairgrounds ..._19-37（2 个 metalladder + 1 个按钮）----
    MDL_METALLADDER,             //  9
    MDL_METALLADDER,             // 10
    MDL_BUTTON,                  // 11

    // ---- 站点 6：c2m2_fairgrounds ..._2026-12-13_00-34（1 个 metalladder + 1 个按钮）----
    MDL_METALLADDER,             // 12
    MDL_BUTTON,                  // 13

    // ---- 站点 7：c2m3_coaster ..._19-52（2 个 metalladder + 1 个按钮）----
    MDL_METALLADDER,             // 14
    MDL_METALLADDER,             // 15
    MDL_BUTTON,                  // 16

    // ---- 站点 8：c3m4_plantation ..._20-53（1 个 metalladder + 1 个按钮）----
    MDL_METALLADDER,             // 17
    MDL_BUTTON,                  // 18

    // ---- 站点 9：c5m3_cemetery ..._23-18（1 个 metalladder + 1 个按钮）----
    MDL_METALLADDER,             // 19
    MDL_BUTTON                   // 20
};

static const float g_fPropOrigin[][3] =
{
    { -1875.33,   584.03,  160.98 },   //  0  c5m4 按钮
    {  -676.03,   606.95,  328.95 },   //  1
    {  -676.03,   606.95,  216.85 },   //  2
    {  -676.03,   606.95,  104.85 },   //  3
    { -1374.55,   959.96,  353.23 },   //  4  c5m4 按钮
    { -3943.23,  2172.96,  228.23 },   //  5
    { -3943.23,  2172.96,  153.23 },   //  6
    { -3942.78,  2173.43,   63.03 },   //  7
    { -3908.38,  2158.97,  154.03 },   //  8  c1m2 按钮（17-37/17-54 共用）
    { -3066.96,  -911.46,   64.48 },   //  9
    { -3066.96,  -911.46,  -63.51 },   // 10
    { -3174.46,  -640.03,  205.47 },   // 11
    { -3200.03, -4285.88,  -55.92 },   // 12
    { -3173.31, -4360.03,  -34.60 },   // 13
    {  -114.96,  3553.51,    0.95 },   // 14
    {  -114.96,  3553.61,  128.55 },   // 15
    {    -0.03,  3629.35,   75.88 },   // 16
    {  2132.31,  -410.88,  268.50 },   // 17
    {  1734.73,   303.96,  312.94 },   // 18
    {  4213.53,   351.96, -142.85 },   // 19
    {  5171.29,   351.96, -161.57 }    // 20
};

static const float g_fPropAngles[][3] =
{
    {   0.00,  -90.00,  0.00 },   //  0
    {   0.00,   90.00,  0.00 },   //  1
    {   0.00,    0.00,  0.00 },   //  2
    {   0.00,    0.00,  0.00 },   //  3
    {   0.00,   90.00,  0.00 },   //  4
    {   0.00,  180.00,  0.00 },   //  5
    {   0.00,  180.00,  0.00 },   //  6
    { 360.00,  180.00,  0.00 },   //  7  （cfg 原值就是 360，照抄不改）
    {   0.00,    0.00,  0.00 },   //  8
    {   0.00,    0.00,  0.00 },   //  9
    {   0.00,    0.00,  0.00 },   // 10
    {   0.00,   90.00,  0.00 },   // 11
    {   0.00,   -0.29,  0.00 },   // 12
    {   0.00,   94.52,  0.00 },   // 13
    {   0.00,    0.00,  0.00 },   // 14
    {   0.00,    0.00,  0.00 },   // 15
    {   0.00,    0.00,  0.00 },   // 16
    {   0.00,    0.00,  0.00 },   // 17
    {   0.00,   90.00,  0.00 },   // 18
    {   0.00,   90.00,  0.00 },   // 19
    {   0.00,   90.00,  0.00 }    // 20
};

// solid：cfg 里的 "solid" 值，1 = SOLID_BBOX，6 = SOLID_VPHYSICS。
// 造物插件自身也是把 cfg 的 solid 落到 m_nSolidType（见 l4d2_spawn_props.sp
// 的 SetEntProp(prop, Prop_Send, "m_nSolidType", 1|6)），这里保持一致。
static const int g_iPropSolid[] =
{
    1,                 //  0
    1,  1,  1,  1,     //  1..4
    6,  6,             //  5..6
    6,                 //  7
    6,                 //  8
    6,  6,  6,         //  9..11
    1,  1,             // 12..13
    1,  1,  6,         // 14..16
    1,  1,             // 17..18
    1,  1              // 19..20
};

// 是否是「按钮」= 就是那个 info_speech_australium 标记物
static const bool g_bPropIsButton[] =
{
    true,                          //  0
    false, false, false, true,     //  1..4
    false, false,                  //  5..6
    false,                         //  7
    true,                          //  8
    false, false, true,            //  9..11
    false, true,                   // 12..13
    false, false, true,            // 14..16
    false, true,                   // 17..18
    false, true                    // 19..20
};

// 是否是「梯子外观道具」= 那些 models/props_c17/metalladder001.mdl /
// models/props_vehicles/train_ladder.mdl 的 prop_dynamic_override。
//
// 为什么要单独标记：这些模型本身**爬不上去**（它们只是外观），真正能爬的
// 是交互后创建的 func_simpleladder。而按需求流程，开图时只该出现按钮，
// 梯子外观 + 可爬梯子都必须在玩家按 E 之后才出现。
// 之前没区分，导致开图就把梯子模型刷出来、并且和按钮一起高亮。
static const bool g_bPropIsLadderVisual[] =
{
    false,                         //  0  c5m4 按钮
    true,  true,  true,  false,    //  1..4  c5m4 三段铁梯 + 按钮
    true,  true,                   //  5..6  c1m2 两段火车梯
    true,                          //  7  c1m2 一段火车梯
    false,                         //  8  c1m2 按钮
    true,  true,  false,           //  9..11 c2m2 两段铁梯 + 按钮
    true,  false,                  // 12..13 c2m2 一段铁梯 + 按钮
    true,  true,  false,           // 14..16 c2m3 两段铁梯 + 按钮
    true,  false,                  // 17..18 c3m4 一段铁梯 + 按钮
    true,  false                   // 19..20 c5m3 一段铁梯 + 按钮
};

static const int g_iSitePropStart[MAX_SITES] =
{
    0,    // 0  c5m4 ...23-28
    1,    // 1  c5m4 ...23-42
    5,    // 2  c1m2 ...17-37
    7,    // 3  c1m2 ...17-54
    8,    // 4  c1m2 ...18-00
    9,    // 5  c2m2 ...19-37
    12,   // 6  c2m2 ...13_00-34
    14,   // 7  c2m3 ...19-52
    17,   // 8  c3m4 ...20-53
    19    // 9  c5m3 ...23-18
};

static const int g_iSitePropCount[MAX_SITES] =
{
    1,    // 0
    4,    // 1
    2,    // 2
    1,    // 3
    1,    // 4
    3,    // 5
    2,    // 6
    3,    // 7
    2,    // 8
    2     // 9
};

// 按钮在站点内的 slot 下标；NO_SLOT = 该站点自己没有按钮
static const int g_iSiteButton[MAX_SITES] =
{
    0,            // 0  c5m4 ...23-28 的标记物就是触发按钮
    3,            // 1  c5m4 ...23-42 第 4 个道具
    NO_SLOT,      // 2  c1m2 ...17-37 无按钮
    NO_SLOT,      // 3  c1m2 ...17-54 无按钮
    0,            // 4  c1m2 ...18-00
    2,            // 5  c2m2 ...19-37
    1,            // 6  c2m2 ...13_00-34
    2,            // 7  c2m3 ...19-52
    1,            // 8  c3m4 ...20-53
    1             // 9  c5m3 ...23-18
};

// 按钮归属站点：NO_SITE = 用自己站点上的按钮；
// 否则用那个站点的按钮（c1m2 17-37 / 17-54 共用 18-00 的按钮）
static const int g_iSiteButtonOwner[MAX_SITES] =
{
    NO_SITE,      // 0
    NO_SITE,      // 1
    4,            // 2  → 共用 c1m2 18-00 的按钮
    4,            // 3  → 共用 c1m2 18-00 的按钮
    NO_SITE,      // 4
    NO_SITE,      // 5
    NO_SITE,      // 6
    NO_SITE,      // 7
    NO_SITE,      // 8
    NO_SITE       // 9
};

// c5m4 专属流程的触发站点
static const bool g_bSiteC5m4Trigger[MAX_SITES] =
{
    true, false, false, false, false, false, false, false, false, false
};

// ---- 梯子数据表 ----
//
// LADDER_CREATE：数据来源是该 add: 块内自带的 func_simpleladder 实体
//                （只有 c1m2 的 *7 是这种）。
// LADDER_RETARGET：数据来源是编辑器日志的
//                "Selected ladder entity <idx>, <*N> at (x y z). origin (...) normal (...)"
//                + 可选 "HammerId: N"。这是「把地图原有梯子的 team 改掉」。
//
// 定位顺序（找不到就退到下一级，全都失败只写日志）：
//   1) m_iHammerID 精确匹配（只有 c2m3 1563043、c5m3 1043833 有 HammerId）
//   2) 世界坐标就近匹配（tolerance = LADDER_MATCH_RADIUS）。
//      注意日志里的 "at (x y z)" 是编辑器算出来的**世界中心**
//      = m_vecOrigin + Rotate((m_vecMins + m_vecMaxs) / 2, m_angRotation)，
//      不是 m_vecOrigin（brush 梯子的 m_vecOrigin 常常是 0 0 0）。这里按同样
//      的算法还原，才能和日志对上。
//   3) brush 模型号匹配（m_ModelName == "*N"）——brush 索引在同张图内稳定
//   4) 写日志放弃

static const int g_iLadderMode[MAX_SITES] =
{
    LADDER_NONE,      // 0  c5m4 ...23-28
    LADDER_CREATE,    // 1  c5m4 ...23-42  原改 team 方案对生还者无效，改为新建 team=0
    LADDER_NONE,      // 2  c1m2 ...17-37
    LADDER_NONE,      // 3  c1m2 ...17-54
    LADDER_CREATE,    // 4  c1m2 ...18-00  cfg 自带 func_simpleladder *7
    LADDER_CREATE,    // 5  c2m2 ...19-37（原 cfg 只有 prop_dynamic 外观，需新建）
    LADDER_CREATE,    // 6  c2m2 ...13_00-34（在已有 *62 旁新建一把 team=0 的，见下方说明）
    LADDER_CREATE,    // 7  c2m3 ...19-52
    LADDER_CREATE,    // 8  c3m4 ...20-53（stripper 建的是特感梯子，删掉后按 origin 重建 team=0）
    LADDER_CREATE     // 9  c5m3 ...23-18
};

// ---- 关于梯子 brush 的说明（重要，别再改数据）----
//
// cfg 里 func_simpleladder 的 add 块就是从 l4d2_ladder_editor.smx 的
// sm_info 输出抄来的，所以 model 里的 "*7" 就是编辑器当时用的那把 brush，
// 数据本身没错，**不要**改成别的 brush。
//
// func_simpleladder 是 brush 实体：几何体来自 BSP 里的 *N brush，但实体
// 自身的 origin 是相对那套几何的偏移，所以**可以**用 TeleportEntity 移动，
// 这也正是 ladder_editor 的 sm_clone / sm_move 能把它搬到任意位置的原因。
// 之前误以为 brush 不可移动而去改 brush 编号，是错的，已改回 *7。

static const char g_sLadderBrush[MAX_SITES][] =
{
    "",     // 0
    "*91",  // 1
    "",     // 2
    "",     // 3
    "*7",   // 4  c1m2 ...18-00（来自 ladder_editor 的 sm_info 输出）
    "*59",  // 5  c2m2 ...19-37（来自 ladder_editor 的 sm_info 输出）
    "*62",  // 6  c2m2 ...13_00-34（地图已有梯子的 brush，新建时借用同一把几何）
    "*159", // 7
    "*29",  // 8
    "*147"  // 9
};

// LADDER_CREATE 用：梯子的 m_vecOrigin（**偏移量**，不是世界中心！）
//
// 语义很关键，别搞混：
//   - TeleportEntity 需要的是 m_vecOrigin，它是相对 brush 几何的偏移；
//   - sm_info 打印的 "at (x y z)" 是「世界中心」= origin + 旋转后的包围盒中心；
//   - 数据表这里要填 **origin**，直接照抄 sm_info 里的 "origin: (...)" 那一段。
// 曾经这里填的是 at(世界中心)，导致 teleport 时又叠加了一次 brush 偏移，
// 梯子被搬到错误位置 —— 表现就是"爬不上去"（c3m4 / c2m2 都踩过）。
static const float g_fLadderOrigin[MAX_SITES][3] =
{
    { 0.0, 0.0, 0.0 },
    { -187.00, 1536.00,    0.00 },     // 1  c5m4 *91（sm_info 的 origin；at 是 -795 862 262.72）
    { 0.0, 0.0, 0.0 },
    { 0.0, 0.0, 0.0 },
    { -6080.35, -2754.03, -407.87 },   // 4  c1m2（cfg 指定的 origin）
    { -3966.23, -1550.09,   57.89 },   // 5  c2m2 ...19-37（cfg 指定的 origin）
    { 0.0, 0.0, 0.0 },                 // 6  c2m2 *62（sm_info 的 origin 就是 0 0 0）
    { 0.0, 0.0, 0.0 },                 // 7  c2m3 *159（sm_info 的 origin 就是 0 0 0；at 是 -110 3556 164）
    { -1306.00,  626.00,  248.00 },    // 8  c3m4 *29（sm_info 的 origin）
    { 0.0, 0.0, 0.0 }                  // 9  c5m3 *147（sm_info 的 origin 就是 0 0 0）
};

// LADDER_CREATE 用：cfg 里的 angles（teleport 用）
static const float g_fLadderAngles[MAX_SITES][3] =
{
    { 0.0, 0.0, 0.0 },
    { 0.00, 90.00, 0.00 },             // 1  c5m4 *91（normal 0 -1 0 → 朝向 0 90 0）
    { 0.0, 0.0, 0.0 },
    { 0.0, 0.0, 0.0 },
    { 0.00, 0.00, 0.00 },              // 4  c1m2
    { 0.00, 3780.00, 0.00 },           // 5  c2m2 ...19-37（sm_info 原值：3780 度，即 0 度 + 10.5 圈）
    { 0.0, 0.0, 0.0 },                 // 6  c2m2 ...13_00-34（保持 0，与 sm_info 的 angles 一致）
    { 0.0, 0.0, 0.0 },                 // 7  c2m3 *159
    { 0.00, 90.00, 0.00 },             // 8  c3m4（stripper L912: angles 0 90 0）
    { 0.00, 90.00, 0.00 }              // 9  c5m3（参照同图 *122 的朝向 0 90 0）
};

// LADDER_CREATE 用：攀爬法线（决定从哪一面能爬上）。
// func_simpleladder 用 m_climbableNormal 判定攀爬面，这个值必须和梯子
// 在 world 里的朝向匹配，否则玩家站在正确的一面也爬不上去。
// 这些值全部来自各站点编辑器日志里的 "normal: (x y z)"。
static const float g_fLadderNormal[MAX_SITES][3] =
{
    { 0.0, 0.0, 0.0 },
    { 0.0, -1.0, 0.0 },                // 1  c5m4 *91（日志 normal 0 -1 0）
    { 0.0, 0.0, 0.0 },
    { 0.0, 0.0, 0.0 },
    { 0.0, -1.0, 0.0 },                // 4  c1m2 *7（cfg normal 0 -1 0）
    { 1.0,  0.0, 0.0 },                // 5  c2m2 *59（sm_info：normal.x 1.00 → 从 +X 面爬）
    { -1.0, 0.0, 0.0 },                // 6  c2m2 *62（sm_info：normal -1.00 → 从 -X 面爬）
    { 1.0,  0.0, 0.0 },                // 7  c2m3 *159（日志 normal 1 0 0）
    { -1.0, 0.0, 0.0 },                // 8  c3m4 *29（日志 normal -1 0 0）
    { 0.0, -1.0, 0.0 }                 // 9  c5m3 *147（日志 normal 0 -1 0）
};

// 编辑器日志的 HammerId（0 = 日志没给，只能靠坐标/brush 匹配）
static const int g_iLadderHammerId[MAX_SITES] =
{
    0,          // 0
    0,          // 1  c5m4 非原生，无 HammerId
    0,          // 2
    0,          // 3
    0,          // 4
    0,          // 5
    367382,     // 6  c2m2 ...13_00-34（地图已有梯子）
    1563043,    // 7  c2m3
    0,          // 8  c3m4 非原生，无 HammerId
    1043833     // 9  c5m3
};

// 编辑器日志的 "at (x y z)" 世界坐标，用于就近匹配
static const float g_fLadderMatchPos[MAX_SITES][3] =
{
    { 0.0, 0.0, 0.0 },
    { -795.00, 862.00, 262.72 },      // 1  c5m4 *91
    { 0.0, 0.0, 0.0 },
    { 0.0, 0.0, 0.0 },
    { 0.0, 0.0, 0.0 },
    { 0.0, 0.0, 0.0 },
    { -3205.00, -4288.00, -27.00 },   // 6  c2m2 *62（地图已有梯子的世界中心）
    { -110.00, 3556.00, 164.00 },     // 7  c2m3 *159
    { 2132.00, -409.99, 332.00 },     // 8  c3m4 *29
    { 4216.00, 346.00, -112.00 }      // 9  c5m3 *147
};

// 编辑器日志给出的实体索引 —— 只用于日志打印，**不参与匹配**
// （重载地图一定变，写死会误伤别的实体）
static const int g_iLadderEditorIndex[MAX_SITES] =
{
    0, 1579, 0, 0, 0, 0, 320, 484, 610, 367
};

// c5m4 的两个目标实体（编辑器日志 888 / 892）
static const float C5M4_DOOR_POS[3]   = { -1792.00, 632.00, 80.00 };
static const float C5M4_WINDOW_POS[3] = { -1807.98, 698.23, 86.00 };
static const char  C5M4_WINDOW_MODEL[] = "models/props_downtown/window_interior03.mdl";

// ----------------------------------------------------------------------------
//  ConVar
// ----------------------------------------------------------------------------

ConVar g_hEnable          = null;
ConVar g_hGlowRange       = null;
ConVar g_hGlowOthers      = null;
ConVar g_hGlowEnable      = null;
ConVar g_hGlowApplyRange  = null;
ConVar g_hInteractRange   = null;
ConVar g_hInteractDot     = null;
ConVar g_hLadderEnable    = null;
ConVar g_hDebug           = null;

bool  g_bEnable        = true;
bool  g_bGlowOthers    = true;
bool  g_bGlowEnable    = true;    // 与 ConVar 默认值保持一致（默认启用高亮）
bool  g_bLadderEnable  = true;
bool  g_bDebug         = false;
bool  g_bLateLoad      = false;
int   g_iSelfHealTick  = 0;    // 自愈计数：每 10 个 tick（约 2 秒）检查一次实体是否丢失
int   g_iGlowRange     = 1000;

// 实际下发给引擎的 glow 可见距离（m_nGlowRange）。
//   0  = 不限距离（默认）——造物插件 l4d2_spawn_props 的 LockGlow 就是这个值，
//        长期稳定运行。引擎在 range=0 时会跳过「按距离筛选可见实体」那段
//        逻辑，正是换图崩溃（client.dll+0x109591）所在的位置。
//   >0 = 限定距离，会走那段距离筛选 —— 实测会导致换图崩溃。
//
// 注意：这个值和 g_iGlowRange 是两件事。
//   g_iGlowRange      只用于服务端「玩家是否靠近到 1000 HU」的判定；
//   g_iGlowApplyRange 是真正写给客户端的描边可见距离。
int   g_iGlowApplyRange = 0;
float g_fInteractRange = 150.0;
float g_fInteractDot   = 0.60;

// ----------------------------------------------------------------------------
//  运行时状态
// ----------------------------------------------------------------------------

int  g_iTotalSites = 0;
bool g_bSiteOnMap[MAX_SITES];

// 每个 slot 的实体 EntRef（slot = 0..propCount-1 是道具，propCount 是梯子）
int  g_iSlotRef[MAX_SITES][MAX_SLOTS];
// glow 能力缓存
int  g_iSlotGlowSupport[MAX_SITES][MAX_SLOTS];
// 当前是否已经开着高亮（避免每 tick 重复下发）
bool g_bSlotGlowing[MAX_SITES][MAX_SLOTS];
// 降级发光体（不可见 prop_dynamic_override 克隆体）的 EntRef
int  g_iSlotProxyRef[MAX_SITES][MAX_SLOTS];

// 梯子是否是插件自己造的（只有自己造的才在清理时删除）
bool g_bLadderOwned[MAX_SITES];

// ---- 梯子模板缓存 ----
//
// 建梯子时以「同 brush 的地图原梯子」为模板照抄 origin/angles/normal。
// 但模板用完就要删掉（team=0 的新梯子已经两队可爬，原梯子留着只会
// 和它重叠、干扰 NavLadder）。一旦删了，下一回合就没有模板可抄了，
// 所以这里把模板数据缓存下来，后续回合直接复用。
bool  g_bTplCached[MAX_SITES];
float g_fTplOrigin[MAX_SITES][3];
float g_fTplAngles[MAX_SITES][3];
float g_fTplNormal[MAX_SITES][3];

// 本回合站点是否已被互动激活
bool g_bSiteUsed[MAX_SITES];
// 本 tick 缓存：站点附近有没有存活生还者
bool g_bSiteNear[MAX_SITES];

// tick 定时器
Handle g_hTickTimer = null;

// round_start 后「延迟生成」计时器（见 Event_RoundStart / Timer_DeferredSpawn）
Handle g_hDeferredSpawn = null;

// 按 E 后的「延迟激活」计时器（见 OnPlayerRunCmd 结尾处的注释）
Handle g_hActivateTimer  = null;
int    g_iPendingActivateSite = -1;

// 「本回合结束后地图会切走」的标记。由 finale_win / mission_lost /
// map_transition 置位，OnMapStart 复位。用来让 Event_RoundEnd 知道
// 这次 round_end 之后要换图，从而**不要**主动删实体（见该函数注释）。
bool g_bMapChanging = false;

// 玩家上一 tick 的按键位（用于 IN_USE 按下边沿检测）
int g_iPrevButtons[MAXPLAYERS + 1];

// c5m4 目标实体缓存（EntRef）
int g_iC5m4DoorRef   = INVALID_ENT_REFERENCE;
int g_iC5m4WindowRef = INVALID_ENT_REFERENCE;
bool g_bC5m4Applied  = false;

// ----------------------------------------------------------------------------
//  Plugin info / 引擎校验
// ----------------------------------------------------------------------------

public Plugin myinfo =
{
    name = "Applemod 12v12 Map Props Interact",
    author = "apples1949",
    description = "12v12 专属：6 张地图新增道具的靠近高亮 + 按 E 互动 + 梯子通用化（两队都能爬）。",
    version = PLUGIN_VERSION,
    url = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    if (GetEngineVersion() != Engine_Left4Dead2)
    {
        strcopy(error, err_max, "This plugin only runs in \"Left 4 Dead 2\" game.");
        return APLRes_SilentFailure;
    }

    // 晚加载（比赛配置里 load 可选插件时很常见）：OnPluginStart 里要补一次
    // 「本回合已经在跑」的初始化，否则要等到下一个 round_start 才生效。
    g_bLateLoad = late;

    return APLRes_Success;
}

// ----------------------------------------------------------------------------
//  生命周期
// ----------------------------------------------------------------------------

public void OnPluginStart()
{
    g_hEnable = CreateConVar(
        "applemod12v12_propsinteract_enable",
        "1",
        "12v12：是否启用地图新增道具的靠近高亮 / 按 E 互动 / 梯子通用化。0=整个插件停用（已生成的实体在下一回合被清理）。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    g_hGlowRange = CreateConVar(
        "applemod12v12_propsinteract_glow_range",
        "1000",
        "12v12：生还者进入站点任一实体多少 HU 内开始让按钮高亮（默认 1000）。同时也是下发高亮时用的 glow range。",
        FCVAR_NOTIFY, true, 64.0, true, 8192.0
    );

    g_hGlowOthers = CreateConVar(
        "applemod12v12_propsinteract_glow_others",
        "1",
        "12v12：除了按钮，是否也让站点其余道具与梯子一起高亮。1=一起高亮（默认，玩家能看清整组结构）, 0=只高亮按钮。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    // 高亮总开关。默认 1（开）。
    // 与 glow_range_cvar 的区别见 g_iGlowApplyRange 的注释。
    g_hGlowEnable = CreateConVar(
        "applemod12v12_propsinteract_glow_enable",
        "1",
        "12v12：高亮功能总开关。1=启用靠近高亮（默认）, 0=完全不下发任何 glow（只保留按 E 互动/建梯子）。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    // 真正写给客户端的描边可见距离。默认 0 = 不限距离。
    //
    // 为什么默认 0：这台服换图崩溃（client.dll+0x109591）的崩溃函数做的正是
    // 「遍历对象、sqrt 算距离、和 m_nGlowRange / Min 比较」，也就是 glow 的
    // 距离筛选。把 range 设成 0（不限距离）后引擎不走那段筛选，实测换图不再崩。
    // 参考：造物插件 l4d2_spawn_props 的 LockGlow 一直用 range=0，长期稳定。
    g_hGlowApplyRange = CreateConVar(
        "applemod12v12_propsinteract_glow_apply_range",
        "0",
        "12v12：写给客户端的描边可见距离。0=不限距离（默认，稳定）, >0=限定 HU（会走距离筛选，可能导致换图崩溃）。",
        FCVAR_NOTIFY, true, 0.0, true, 65536.0
    );

    g_hInteractRange = CreateConVar(
        "applemod12v12_propsinteract_interact_range",
        "150.0",
        "12v12：按 E 互动时玩家眼睛到按钮道具的最大距离（HU，默认 150）。",
        FCVAR_NOTIFY, true, 32.0, true, 1024.0
    );

    g_hInteractDot = CreateConVar(
        "applemod12v12_propsinteract_interact_dot",
        "0.6",
        "12v12：按 E 互动要求的朝向阈值（视线向量与指向按钮向量的点积，默认 0.6 约 53 度）。越小越宽松。",
        FCVAR_NOTIFY, true, -1.0, true, 1.0
    );

    g_hLadderEnable = CreateConVar(
        "applemod12v12_propsinteract_ladder_enable",
        "1",
        "12v12：是否把梯子统一改成「所有队伍可用」（m_iTeamNum=0），并生成 c1m2 那把新梯子。0=不动梯子。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    g_hDebug = CreateConVar(
        "applemod12v12_propsinteract_debug",
        "1",
        "12v12：调试模式。1=把站点生成 / 梯子匹配 / 互动命中的细节写进服务器日志（默认开，便于确认插件是否真的在工作）。0=只记错误。",
        FCVAR_NOTIFY, true, 0.0, true, 1.0
    );

    g_hEnable.AddChangeHook(ConVarChanged);
    g_hGlowRange.AddChangeHook(ConVarChanged);
    g_hGlowOthers.AddChangeHook(ConVarChanged);
    g_hGlowEnable.AddChangeHook(ConVarChanged);
    g_hGlowApplyRange.AddChangeHook(ConVarChanged);
    g_hInteractRange.AddChangeHook(ConVarChanged);
    g_hInteractDot.AddChangeHook(ConVarChanged);
    g_hLadderEnable.AddChangeHook(ConVarChanged);
    g_hDebug.AddChangeHook(ConVarChanged);

    ReadCvars();

    // 数据表自检：按钮下标、slot 容量。只在加载时跑一次。
    ValidateSiteData();

    // 现场诊断命令：进服后 `sm_propsinteract` 直接看插件有没有生效、
    // 当前地图命中几个站点、每个站点的实体是不是真的存在、位置对不对。
    // 这是排查"插件没效果"最省时间的手段，不用去翻日志。
    RegAdminCmd("sm_propsinteract", Cmd_Diag, ADMFLAG_GENERIC,
        "诊断：显示本站点数据表、当前地图命中的站点、实体存在情况与坐标。");

    // 本插件不使用 AutoExecConfig（项目惯例：参数写在模式 cfg 里）
    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("round_end",   Event_RoundEnd,   EventHookMode_PostNoCopy);

    // 换图/换章节前的兜底清理。
    //
    // 为什么光靠 round_end 不够：管理员插件用 ServerCommand("changelevel")
    // 硬切图时，round_end 可能来不及触发，或者触发了但紧接着就是地图切换，
    // 我们创建的梯子会「带着 glow 标记活着进入换图流程」——客户端在重建
    // 实体表时可能拿到已释放对象（实测 client.dll+0x109591，use-after-free）。
    // 所以额外挂这两个事件，尽量提前把插件造的东西清干净。
    HookEvent("finale_win",        Event_PreMapCleanup, EventHookMode_PostNoCopy);
    HookEvent("mission_lost",      Event_PreMapCleanup, EventHookMode_PostNoCopy);
    HookEvent("map_transition",    Event_PreMapCleanup, EventHookMode_PostNoCopy);

    ClearAllState();

    // 晚加载补偿：晚加载时最坏情况是 round_start 已经过去了（这一回合不会再
    // 触发 round_start）。这时手动把「本回合该做的事」补做一遍，否则插件要等到
    // 下一个回合才生效 —— 比赛中途 load 可选插件正是这种场景。
    if (g_bLateLoad)
    {
        char lateMap[64];
        GetCurrentMap(lateMap, sizeof(lateMap));

        // 地图名非空才说明已经有地图在跑（否则宁可等下一个 round_start）
        if (lateMap[0] != '\0')
        {
            MarkSitesForCurrentMap();

            if (g_bEnable)
            {
                ResetRoundState();
                SpawnAllSites();
                StartTickTimer();
            }
        }
    }
}

public void OnMapStart()
{
    for (int i = 0; i < sizeof(g_sPrecacheModels); i++)
    {
        PrecacheModel(g_sPrecacheModels[i], true);
    }

    // 换图后**只复位内存状态，不主动删任何实体**。
    // 上一张图的实体已被引擎在新图加载时全部销毁，这里的 EntRef 早已失效，
    // 再调 RemoveEntity 只是徒增风险（正是换图崩溃的来源，见 Event_PreMapCleanup）。
    if (g_hTickTimer != null)
    {
        KillTimer(g_hTickTimer);
        g_hTickTimer = null;
    }

    if (g_hDeferredSpawn != null)
    {
        KillTimer(g_hDeferredSpawn);
        g_hDeferredSpawn = null;
    }

    ClearAllState();

    // 模板缓存是「本图」的梯子坐标，换图必须作废，否则会拿上一张图的
    // 坐标去建这一张图的梯子（位置完全错乱）。
    // 注意只在 OnMapStart 清，不能在 CleanupAll 里清 —— 那个函数每个回合
    // 都会跑，而同一张图跨回合的模板是有效的、且原梯子已被我们删掉，
    // 清掉就再也找不到模板了。
    for (int s = 0; s < MAX_SITES; s++)
    {
        g_bTplCached[s] = false;
    }

    MarkSitesForCurrentMap();

    // 新地图已开始加载，清掉「正在换图」标记
    g_bMapChanging = false;

    // 主动补一次站点生成 + 启动 tick。
    // 不能只等 round_start：地图刚加载 / 比赛暂停 / 中途 load 插件这些情况下
    // round_start 可能已经过去或迟迟不来，定时器不跑就等于整个插件不工作
    // ——诊断里出现的「tick timer 没跑」就是这个原因。
    //
    // 但**不能在这里直接 CreateEntityByName**：OnMapStart 触发时引擎的
    // 实体系统可能还没就绪，会抛 "Cannot create new entity when no map is
    // running"（实测换图必现）。所以统一走延迟生成，和 round_start 共用
    // 同一条安全路径。
    if (g_bEnable && g_iTotalSites > 0)
    {
        if (g_hDeferredSpawn != null)
        {
            KillTimer(g_hDeferredSpawn);
            g_hDeferredSpawn = null;
        }

        g_hDeferredSpawn = CreateTimer(0.1, Timer_DeferredSpawn, INVALID_HANDLE, TIMER_FLAG_NO_MAPCHANGE);
    }
}

public void OnMapEnd()
{
    // 换图结束时**同样不主动删实体**（理由见 Event_PreMapCleanup 的注释）。
    // 这里只停 tick、清 glow、作废内存引用，实体交给引擎在切图时统一销毁。
    LogDebug("OnMapEnd：停止 tick 并清除 glow（实体由引擎统一销毁）。");

    if (g_hTickTimer != null)
    {
        KillTimer(g_hTickTimer);
        g_hTickTimer = null;
    }

    if (g_hDeferredSpawn != null)
    {
        KillTimer(g_hDeferredSpawn);
        g_hDeferredSpawn = null;
    }

    ClearAllGlow();
    ClearAllState();
}

public void OnClientDisconnect(int client)
{
    // 槽位会被复用：不清掉的话，新玩家接手这个 client 索引时
    // 上一任的按键状态可能让「按下边沿」判定错一次。
    if (client >= 0 && client <= MaxClients)
    {
        g_iPrevButtons[client] = 0;
    }
}

void ConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    ReadCvars();
}

void ReadCvars()
{
    g_bEnable        = g_hEnable.BoolValue;
    g_bGlowOthers    = g_hGlowOthers.BoolValue;
    g_bGlowEnable    = g_hGlowEnable.BoolValue;
    g_bLadderEnable  = g_hLadderEnable.BoolValue;
    g_bDebug         = g_hDebug.BoolValue;
    g_iGlowRange     = g_hGlowRange.IntValue;
    g_iGlowApplyRange = g_hGlowApplyRange.IntValue;
    g_fInteractRange = g_hInteractRange.FloatValue;
    g_fInteractDot   = g_hInteractDot.FloatValue;

    if (g_iGlowRange < 1)
    {
        g_iGlowRange = 1;
    }

    if (g_fInteractRange < 1.0)
    {
        g_fInteractRange = 1.0;
    }
}

// ----------------------------------------------------------------------------
//  地图 / 站点匹配
// ----------------------------------------------------------------------------

void MarkSitesForCurrentMap()
{
    char map[64];
    GetCurrentMap(map, sizeof(map));

    g_iTotalSites = 0;

    for (int s = 0; s < MAX_SITES; s++)
    {
        g_bSiteOnMap[s] = false;
    }

    for (int s = 0; s < MAX_SITES; s++)
    {
        // 站点总数 = 数据表里非空的地图名数量
        if (g_sSiteMap[s][0] == '\0')
        {
            continue;
        }

        g_iTotalSites = s + 1;

        if (StrEqual(map, g_sSiteMap[s], false))
        {
            g_bSiteOnMap[s] = true;
        }
    }

    int active = 0;
    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (g_bSiteOnMap[s])
        {
            active++;
        }
    }

    if (active == 0)
    {
        LogDebug("当前地图 <%s> 没有内置站点数据，插件保持空闲。", map);
    }
    else
    {
        LogDebug("当前地图 <%s>：启用 %d 个站点。", map, active);
    }
}

// ----------------------------------------------------------------------------
//  回合开始 / 结束
// ----------------------------------------------------------------------------

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    // 先彻底清一遍：round_start 有可能连着来两次（或者上一回合的 round_end
    // 因为 mapchange 没送到），不清就会生成双倍实体。
    CleanupAll();

    if (!g_bEnable)
    {
        LogDebug("插件已关闭（applemod12v12_propsinteract_enable=0），本回合不生成任何实体。");
        return;
    }

    // ---- 地图就绪检查（必须！）----
    // 换图瞬间 round_start 可能在地图尚未初始化完成时触发，此时调用
    // CreateEntityByName 会抛 "Cannot create new entity when no map is running"。
    // 实测 c5m3 → c1m2 换图时必现。所以这里必须先确认：
    //   ① 当前地图名非空（引擎已切到新图）
    //   ② 站点匹配表已按这张图更新过
    // 任何一项不满足就跳过本回合生成，等 OnMapStart 里再做。
    char mapNow[64];
    GetCurrentMap(mapNow, sizeof(mapNow));

    if (mapNow[0] == '\0')
    {
        LogDebug("round_start 时地图名为空（换图进行中），跳过本回合生成。");
        return;
    }

    if (g_iTotalSites <= 0)
    {
        LogDebug("round_start 时站点表尚未就绪（换图进行中），跳过本回合生成。");
        return;
    }

    // ---- 引擎就绪检查（真正可靠的判据）----
    // GetCurrentMap() 在换图过程中就可能已经返回新图名，光看它不够。
    // "Cannot create new entity when no map is running" 是引擎抛的，
    // 说明那一刻 **worldspawn 还没建出来**。所以直接查 worldspawn：
    // 它不存在就表示地图实体尚未就绪，此刻绝不能 CreateEntityByName。
    //
    // 即便如此仍不够保险（换图时 worldspawn 可能先于实体表彻底重建成），
    // 因此把生成动作**推迟到下一帧**：那时引擎一定已经稳定。
    // round_start 只负责「安排生成」，真正的 CreateEntityByName 在
    // Timer_DeferredSpawn 里执行，并且那里会再做一次同样的就绪检查。
    if (FindEntityByClassname(-1, "worldspawn") == -1)
    {
        LogDebug("round_start 时 worldspawn 尚未就绪（换图进行中），跳过本回合生成。");
        return;
    }

    // 已经排过就不再重复排（round_start 可能连发两次）
    if (g_hDeferredSpawn != null)
    {
        KillTimer(g_hDeferredSpawn);
        g_hDeferredSpawn = null;
    }

    g_hDeferredSpawn = CreateTimer(0.1, Timer_DeferredSpawn, INVALID_HANDLE, TIMER_FLAG_NO_MAPCHANGE);
}

// round_start 之后延迟一帧再真正生成实体。
// 目的：彻底避开「换图过程中引擎尚未就绪」的窗口期。
Action Timer_DeferredSpawn(Handle timer)
{
    g_hDeferredSpawn = null;

    if (!g_bEnable)
    {
        return Plugin_Stop;
    }

    // 再校验一次：延迟期间地图仍可能再次切换
    char mapNow[64];
    GetCurrentMap(mapNow, sizeof(mapNow));

    if (mapNow[0] == '\0' || FindEntityByClassname(-1, "worldspawn") == -1)
    {
        LogDebug("延迟生成时地图仍未就绪，放弃本次生成。");
        return Plugin_Stop;
    }

    ResetRoundState();
    SpawnAllSites();
    StartTickTimer();

    LogDebug("延迟生成完成：地图 <%s>，站点 %d 个。", mapNow, g_iTotalSites);

    return Plugin_Stop;
}

void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    // round_end 在「同一张图切换回合」时是安全的清理点；
    // 但**换图时它也会先触发**，那时如果去 RemoveEntity 就会打乱引擎
    // 切图时统一销毁实体的时序（实测导致客户端 use-after-free 崩溃）。
    //
    // 判据：finale_win / mission_lost / map_transition 这些"要换图了"的信号
    // 一旦出现过，就说明本回合结束后地图会切走 —— 此时只清 glow、不删实体。
    if (g_bMapChanging)
    {
        LogDebug("round_end 时已判定要换图，跳过实体删除（只清 glow）。");
        StopTickTimer();
        ClearAllGlow();
        return;
    }

    CleanupAll();
}

// 换图/换章节前的兜底清理。
//
// 换图/换章节前的兜底处理。
//
// **只清 glow，绝不主动删实体。**
//
// 为什么改成这样（这是实测得出的结论）：
//   之前这里会「清 glow → 隔 0.15s → RemoveEntity 删除梯子/道具」。
//   结果换图时客户端频繁崩溃（client.dll+0x109591，use-after-free）：
//   崩溃寄存器里的"对象指针"分别是 3f800000(浮点 1.0)、01d201d3、
//   6c656863(ASCII "chel"，来自语音缓存路径
//   player\survivor\voice\cache\HuntR...)，说明那块内存已被别的系统复用。
//   而把插件整个禁用后，换图 3 次都不崩 —— 证明是这个主动删除动作
//   打乱了引擎「换图时统一销毁实体」的时序。
//
// 引擎在 changelevel 时本来就会销毁全部实体，我们自己再删一遍是多余的，
// 而且删得太早/太晚都会让客户端的实体快照和内存回收错位。
// 所以现在只做一件安全的事：**把 glow 关掉**（那只是 netprop 写入，
// 不涉及对象生命周期），然后让引擎自己处理实体销毁。
void Event_PreMapCleanup(Event event, const char[] name, bool dontBroadcast)
{
    LogDebug("收到 %s：停止 tick 并清除 glow（实体交给引擎在换图时统一销毁）。", name);

    g_bMapChanging = true;

    StopTickTimer();
    ClearAllGlow();

    // 只在内存里作废引用，不碰实体本身
    for (int s = 0; s < MAX_SITES; s++)
    {
        for (int slot = 0; slot < MAX_SLOTS; slot++)
        {
            g_iSlotRef[s][slot] = INVALID_ENT_REFERENCE;
            g_iSlotProxyRef[s][slot] = INVALID_ENT_REFERENCE;
            g_bSlotGlowing[s][slot] = false;
        }

        g_bLadderOwned[s] = false;
    }
}

// 只清 glow，不动实体。用于换图前第一步。
void ClearAllGlow()
{
    for (int s = 0; s < MAX_SITES; s++)
    {
        for (int slot = 0; slot < MAX_SLOTS; slot++)
        {
            int ent = EntRefToEntIndex(g_iSlotRef[s][slot]);

            if (ent != INVALID_ENT_REFERENCE && IsValidEntity(ent))
            {
                L4D2_RemoveEntityGlow(ent);
            }

            int proxy = EntRefToEntIndex(g_iSlotProxyRef[s][slot]);

            if (proxy != INVALID_ENT_REFERENCE && IsValidEntity(proxy))
            {
                L4D2_RemoveEntityGlow(proxy);
            }

            g_bSlotGlowing[s][slot] = false;
        }
    }
}

// 只清「本回合」的状态，不删实体（实体由 CleanupAll 负责）
void ResetRoundState()
{
    for (int s = 0; s < MAX_SITES; s++)
    {
        g_bSiteUsed[s] = false;
        g_bSiteNear[s] = false;
        g_bLadderOwned[s] = false;

        for (int slot = 0; slot < MAX_SLOTS; slot++)
        {
            g_iSlotRef[s][slot] = INVALID_ENT_REFERENCE;
            g_iSlotGlowSupport[s][slot] = GLOW_UNKNOWN;
            g_bSlotGlowing[s][slot] = false;
            g_iSlotProxyRef[s][slot] = INVALID_ENT_REFERENCE;
        }
    }

    g_iC5m4DoorRef   = INVALID_ENT_REFERENCE;
    g_iC5m4WindowRef = INVALID_ENT_REFERENCE;
    g_bC5m4Applied   = false;
}

// 清掉插件造的所有实体 + 停 tick + 复位全部状态
void CleanupAll()
{
    StopTickTimer();

    // 取消挂起的「延迟生成」，避免旧图的排程在新图上跑
    if (g_hDeferredSpawn != null)
    {
        KillTimer(g_hDeferredSpawn);
        g_hDeferredSpawn = null;
    }

    // 取消挂起的「延迟激活」，同理
    if (g_hActivateTimer != null)
    {
        KillTimer(g_hActivateTimer);
        g_hActivateTimer = null;
    }
    g_iPendingActivateSite = NO_SITE;

    for (int s = 0; s < MAX_SITES; s++)
    {
        for (int slot = 0; slot < MAX_SLOTS; slot++)
        {
            // ---- 删除任何实体之前，先把 glow 清掉 ----
            // 这是崩溃防护的关键：实体带着 m_iGlowType != 0 被删掉时，客户端
            // 渲染空可能仍在遍历它的描边，拿到已释放对象 → use-after-free
            // （实测崩溃点 client.dll+0x109591，正是虚调用取虚表时访问违例）。
            // 所以顺序必须是：先 RemoveEntityGlow，再 RemoveEntity。
            int ent = EntRefToEntIndex(g_iSlotRef[s][slot]);
            int proxy = EntRefToEntIndex(g_iSlotProxyRef[s][slot]);

            if (proxy != INVALID_ENT_REFERENCE && IsValidEntity(proxy))
            {
                L4D2_RemoveEntityGlow(proxy);
            }

            if (ent != INVALID_ENT_REFERENCE && IsValidEntity(ent))
            {
                L4D2_RemoveEntityGlow(ent);
            }

            // 先删降级发光体
            if (proxy != INVALID_ENT_REFERENCE && IsValidEntity(proxy))
            {
                RemoveEntity(proxy);
            }
            g_iSlotProxyRef[s][slot] = INVALID_ENT_REFERENCE;

            // 再删实体本体（梯子只有自己造的才删，地图原梯子绝对不能删）
            if (ent != INVALID_ENT_REFERENCE && IsValidEntity(ent))
            {
                bool isLadderSlot = (slot == g_iSitePropCount[s]);
                if (!isLadderSlot || g_bLadderOwned[s])
                {
                    RemoveEntity(ent);
                }
            }
            g_iSlotRef[s][slot] = INVALID_ENT_REFERENCE;
        }

        g_bLadderOwned[s] = false;
    }

    ClearAllState();
}

void ClearAllState()
{
    g_iC5m4DoorRef   = INVALID_ENT_REFERENCE;
    g_iC5m4WindowRef = INVALID_ENT_REFERENCE;
    g_bC5m4Applied   = false;

    for (int s = 0; s < MAX_SITES; s++)
    {
        g_bSiteUsed[s] = false;
        g_bSiteNear[s] = false;
        g_bLadderOwned[s] = false;

        for (int slot = 0; slot < MAX_SLOTS; slot++)
        {
            g_iSlotRef[s][slot] = INVALID_ENT_REFERENCE;
            g_iSlotGlowSupport[s][slot] = GLOW_UNKNOWN;
            g_bSlotGlowing[s][slot] = false;
            g_iSlotProxyRef[s][slot] = INVALID_ENT_REFERENCE;
        }
    }

    for (int i = 0; i <= MaxClients; i++)
    {
        g_iPrevButtons[i] = 0;
    }
}

// ----------------------------------------------------------------------------
//  实体生成
// ----------------------------------------------------------------------------

void SpawnAllSites()
{
    // 只生成「道具」（含按钮）。梯子不在这里造 ——
    // 按需求流程：玩家先看到按钮高亮，按 E 交互之后才创建梯子并让它高亮。
    // 梯子的生成在 ActivateSite() → SpawnSiteLadder() 里做。
    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s])
        {
            continue;
        }

        SpawnSiteProps(s);
    }
}

void SpawnSiteProps(int site)
{
    int start = g_iSitePropStart[site];
    int count = g_iSitePropCount[site];

    for (int i = 0; i < count; i++)
    {
        int idx = start + i;

        // 梯子外观道具（metalladder001 / train_ladder）不在这里生成：
        // 需求流程要求开图只出现按钮，按下 E 之后才出现梯子（外观 + 可爬实体）。
        // 它们由 SpawnSiteLadderVisual() 在 ActivateSite() 里补。
        if (g_bPropIsLadderVisual[idx])
        {
            continue;
        }

        // ---- 先尝试「接管」世界里已经存在的同目标实体，再考虑新建 ----
        // 为什么要这样：服务器上可能已经有别处（stripper / 旧的造物插件存档 /
        // 上一次本插件没清干净）生成的同名道具。以前无条件 CreateEntityByName
        // 会在那种情况下生成第二份、并且把真正在用的那份挡在里面；更糟的是
        // 一旦 EntRef 丢失（换回合、实体被外部重置），插件就以为"实体不存在"，
        // 而世界里那批实体还立在那儿 —— 正是诊断里看到的
        // 「实体不存在」但游戏里明明有梯子和按钮。
        int ent = FindExistingSiteProp(site, idx);

        if (ent != 0)
        {
            // 接管：只补关键属性，位置以数据表为准重新落一次
            TeleportEntity(ent, g_fPropOrigin[idx], g_fPropAngles[idx], NULL_VECTOR);
            SetEntProp(ent, Prop_Send, "m_nSolidType", g_iPropSolid[idx]);

            g_iSlotRef[site][i] = EntIndexToEntRef(ent);
            g_iSlotGlowSupport[site][i] = GLOW_UNKNOWN;
            g_bSlotGlowing[site][i] = false;
            g_iSlotProxyRef[site][i] = INVALID_ENT_REFERENCE;

            LogDebug("站点 %d（%s）道具 %d 接管已存在实体 #%d。",
                site, g_sSiteTag[site], i, ent);
            continue;
        }

        ent = CreateEntityByName("prop_dynamic_override");
        if (ent == -1)
        {
            LogError("站点 %d（%s）第 %d 个道具生成失败：CreateEntityByName 返回 -1。",
                site, g_sSiteTag[site], i);
            continue;
        }

        DispatchKeyValue(ent, "model", g_sPropModel[idx]);
        DispatchKeyValue(ent, "targetname", g_sSiteTag[site]);
        DispatchKeyValue(ent, "solid", "0");   // 先关，DispatchSpawn 之后再按数据表设 m_nSolidType

        // ---- 坐标：必须走 keyvalue，且必须在 DispatchSpawn 之前 ----
        // 这里原来写的是「TeleportEntity 再 DispatchSpawn」，那是错的：
        // 实体还没 spawn 时 TeleportEntity 改的是未初始化状态，DispatchSpawn
        // 会把 origin/angles 重置掉，结果所有道具都落在世界原点(0,0,0)附近，
        // 而且因为 TARGETNAME 一样、位置又全挤在一起，肉眼看就是"插件没效果"。
        // 正确做法（与造物插件 / stripper add: 一致）：spawn 前用 DispatchKeyValue
        // 把 origin/angles 写进实体，再 DispatchSpawn，引擎会按这两个值落点。
        char vecBuf[64];

        Format(vecBuf, sizeof(vecBuf), "%.2f %.2f %.2f",
            g_fPropOrigin[idx][0], g_fPropOrigin[idx][1], g_fPropOrigin[idx][2]);
        DispatchKeyValue(ent, "origin", vecBuf);

        Format(vecBuf, sizeof(vecBuf), "%.2f %.2f %.2f",
            g_fPropAngles[idx][0], g_fPropAngles[idx][1], g_fPropAngles[idx][2]);
        DispatchKeyValue(ent, "angles", vecBuf);

        DispatchSpawn(ent);

        // spawn 之后再用 TeleportEntity 兜一次：个别实体类型会忽略 keyvalue 里的
        // origin，这一步把落点强制纠正过来（此时实体已 spawn，teleport 才有效）。
        TeleportEntity(ent, g_fPropOrigin[idx], g_fPropAngles[idx], NULL_VECTOR);

        // 与造物插件一致的收尾：spawn 之后把 solid 落到 m_nSolidType
        SetEntProp(ent, Prop_Send, "m_nSolidType", g_iPropSolid[idx]);

        g_iSlotRef[site][i] = EntIndexToEntRef(ent);
        g_iSlotGlowSupport[site][i] = GLOW_UNKNOWN;
        g_bSlotGlowing[site][i] = false;
        g_iSlotProxyRef[site][i] = INVALID_ENT_REFERENCE;

        LogDebug("站点 %d（%s）生成道具 %d：model=%s origin=%.2f %.2f %.2f solid=%d",
            site, g_sSiteTag[site], i, g_sPropModel[idx],
            g_fPropOrigin[idx][0], g_fPropOrigin[idx][1], g_fPropOrigin[idx][2],
            g_iPropSolid[idx]);
    }
}

void SpawnSiteLadder(int site)
{
    int mode = g_iLadderMode[site];

    if (mode == LADDER_NONE)
    {
        return;
    }

    int ladderSlot = g_iSitePropCount[site];

    if (mode == LADDER_CREATE)
    {
        // 直接创建。**不要**在这里「接管世界里已存在的同 brush 梯子」：
        // c1m2 上本来就有地图自带的 *7 梯子（entity #84, hammerid 100452，
        // 位于 2136 4926 600）。之前那段 FindBrushLadder 接管逻辑一旦命中它，
        // 就会把它登记成站点 4 的梯子槽位，导致：
        //   ① 开图时梯子 slot 就非空 → tick 立刻给它高亮，
        //      表现成「一开始梯子和按钮一起亮」（需求要求交互后才亮）；
        //   ② 还会去改地图原梯子的 m_iTeamNum，污染地图本身。
        // 所以这里只认「我们自己造的」，已存在的梯子一律不管。
        int ent = CreateBrushLadder(site);

        if (ent == 0)
        {
            return;
        }

        g_iSlotRef[site][ladderSlot] = EntIndexToEntRef(ent);
        g_iSlotGlowSupport[site][ladderSlot] = GLOW_UNKNOWN;
        g_bSlotGlowing[site][ladderSlot] = false;
        g_iSlotProxyRef[site][ladderSlot] = INVALID_ENT_REFERENCE;
        g_bLadderOwned[site] = true;

        LogDebug("站点 %d（%s）新建梯子：brush=%s origin=%.2f %.2f %.2f normal=%.2f/%.2f/%.2f team=0",
            site, g_sSiteTag[site], g_sLadderBrush[site],
            g_fLadderOrigin[site][0], g_fLadderOrigin[site][1], g_fLadderOrigin[site][2],
            g_fLadderNormal[site][0], g_fLadderNormal[site][1], g_fLadderNormal[site][2]);
    }
    else if (mode == LADDER_RETARGET)
    {
        int ent = FindMapLadder(site);

        if (ent == 0)
        {
            // 保守：找不到只写日志，不 SetFailState
            LogError("站点 %d（%s）找不到要改 team 的地图梯子（日志 brush=%s, HammerId=%d, at=%.2f %.2f %.2f）。本回合该梯子保持原样。",
                site, g_sSiteTag[site], g_sLadderBrush[site], g_iLadderHammerId[site],
                g_fLadderMatchPos[site][0], g_fLadderMatchPos[site][1], g_fLadderMatchPos[site][2]);
            return;
        }

        int oldTeam = GetEntProp(ent, Prop_Send, "m_iTeamNum");
        SetEntProp(ent, Prop_Send, "m_iTeamNum", 0);   // 0 = 所有队伍可用

        g_iSlotRef[site][ladderSlot] = EntIndexToEntRef(ent);
        g_iSlotGlowSupport[site][ladderSlot] = GLOW_UNKNOWN;
        g_bSlotGlowing[site][ladderSlot] = false;
        g_iSlotProxyRef[site][ladderSlot] = INVALID_ENT_REFERENCE;
        g_bLadderOwned[site] = false;   // 地图原梯子，清理时绝不能删

        LogDebug("站点 %d（%s）地图梯子 entity=%d（日志索引 %d）team %d → 0。",
            site, g_sSiteTag[site], ent, g_iLadderEditorIndex[site], oldTeam);
    }
}

// 把本站点的「梯子外观道具」（metalladder001 / train_ladder 的
// prop_dynamic_override）补出来。
//
// 为什么单独做成一个函数、并且在交互时才调用：
//   这些模型只是视觉效果，本身爬不上去；真正能爬的是 func_simpleladder。
//   按需求顺序，开图只该出现按钮——梯子（外观 + 可爬实体）都要等玩家
//   按 E 之后才出现。所以 SpawnSiteProps 里会跳过它们，改由这里补。
//
// 复用 g_iSlotRef[site][i] 同样的下标，这样 tick 的距离/高亮逻辑不用改，
// 也不会和梯子的「可爬实体」槽位（= count）冲突。
void SpawnSiteLadderVisual(int site)
{
    int start = g_iSitePropStart[site];
    int count = g_iSitePropCount[site];

    for (int i = 0; i < count; i++)
    {
        int idx = start + i;

        if (!g_bPropIsLadderVisual[idx])
        {
            continue;
        }

        // 已经有实体就只刷新位置，不重复造
        int ent = ResolveSlot(site, i);

        if (ent != 0)
        {
            TeleportEntity(ent, g_fPropOrigin[idx], g_fPropAngles[idx], NULL_VECTOR);
            continue;
        }

        ent = CreateEntityByName("prop_dynamic_override");

        if (ent == -1)
        {
            LogError("站点 %d（%s）梯子外观 %d 创建失败。", site, g_sSiteTag[site], i);
            continue;
        }

        DispatchKeyValue(ent, "model", g_sPropModel[idx]);
        DispatchKeyValue(ent, "targetname", g_sSiteTag[site]);

        char vecBuf[64];

        Format(vecBuf, sizeof(vecBuf), "%.2f %.2f %.2f",
            g_fPropOrigin[idx][0], g_fPropOrigin[idx][1], g_fPropOrigin[idx][2]);
        DispatchKeyValue(ent, "origin", vecBuf);

        Format(vecBuf, sizeof(vecBuf), "%.2f %.2f %.2f",
            g_fPropAngles[idx][0], g_fPropAngles[idx][1], g_fPropAngles[idx][2]);
        DispatchKeyValue(ent, "angles", vecBuf);

        DispatchSpawn(ent);

        TeleportEntity(ent, g_fPropOrigin[idx], g_fPropAngles[idx], NULL_VECTOR);
        SetEntProp(ent, Prop_Send, "m_nSolidType", g_iPropSolid[idx]);

        g_iSlotRef[site][i] = EntIndexToEntRef(ent);
        g_iSlotGlowSupport[site][i] = GLOW_UNKNOWN;
        g_bSlotGlowing[site][i] = false;
        g_iSlotProxyRef[site][i] = INVALID_ENT_REFERENCE;

        // 外观梯子也让它闪，玩家才能看清整组结构（含可爬的那把）
        GlowOn(site, i);

        LogDebug("站点 %d（%s）补齐梯子外观 %d：model=%s", site, g_sSiteTag[site], i, g_sPropModel[idx]);
    }
}

// 找「我们自己创建过、且还在原位的」梯子。
//
// 历史教训：这里曾经只按 brush 名字匹配，把地图自带的、位于别处的同模型
// 梯子认成了我们的（c1m2 上 brush *7 是地图原梯子，位于 2136 4926 600，
// 而目标点是 -6080 -2754 -407），结果去改地图原梯子的 team，而真正该出现
// 的那把反而不生成，还让「开图时就闪」的 bug 出现。
//
// 排障用命令 `sm_propsinteract ladder` 已改用 BrushExistsInMap()，
// 本函数不再有调用者，删除以免误导。

// 这个 brush 在当前地图里到底存不存在（不看位置）。// 用于诊断：brush 存在才谈得上「造出来能爬」，不存在就别白费力气。
bool BrushExistsInMap(int site)
{
    if (g_sLadderBrush[site][0] == '\0')
    {
        return false;
    }

    int e = -1;

    while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
    {
        if (!IsValidEntity(e))
        {
            continue;
        }

        char model[64];
        GetEntPropString(e, Prop_Data, "m_ModelName", model, sizeof(model));

        if (StrEqual(model, g_sLadderBrush[site], false))
        {
            return true;
        }
    }

    return false;
}

// 挑一把离目标点最近的真实 ladder brush，把模型名写进 brushOut。
// 用于数据表没指定 brush、或指定的 brush 在本图不存在的情况（c2m2）。
// 只在交互时调用一次，遍历量很小，不需要缓存。
bool FindNearestBrush(int site, char[] brushOut, int maxlen)
{
    float target[3];
    target[0] = g_fLadderOrigin[site][0];
    target[1] = g_fLadderOrigin[site][1];
    target[2] = g_fLadderOrigin[site][2];

    float bestDist = 1.0e9;
    char  bestModel[64];
    bestModel[0] = '\0';

    int e = -1;

    while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
    {
        if (!IsValidEntity(e))
        {
            continue;
        }

        char model[64];
        GetEntPropString(e, Prop_Data, "m_ModelName", model, sizeof(model));

        if (model[0] != '*')
        {
            continue;   // 不是 brush 模型，跳过
        }

        // 用梯子的世界中心来量距离（brush 梯子的 m_vecOrigin 常是 0）
        float pos[3];
        GetLadderWorldCenter(e, pos);

        float dist = GetVectorDistance(pos, target);

        if (dist < bestDist)
        {
            bestDist = dist;
            strcopy(bestModel, sizeof(bestModel), model);
        }
    }

    if (bestModel[0] == '\0')
    {
        return false;
    }

    strcopy(brushOut, maxlen, bestModel);

    LogDebug("站点 %d（%s）自动选用最近的 ladder brush %s（距离 %.1f HU）。",
        site, g_sSiteTag[site], bestModel, bestDist);

    return true;
}

// 创建一把可攀爬的 func_simpleladder。
//
// 关键点（踩过的坑，别再改回去）：
//   1) model 必须是当前地图 BSP 里真实存在的 ladder brush（"*N"）。
//   2) brush 梯子的「位置」语义很坑：它的几何在 brush 里，实体的 m_vecOrigin
//      只是**偏移量**。地图自带梯子的 m_vecOrigin 通常是 0 0 0，而
//      sm_info 报的 "at (x y z)" 是 origin + 旋转后的包围盒中心，
//      即"世界中心"。把世界中心当成 origin 传给 TeleportEntity，
//      等于在 brush 原位上又平移了一次 → 梯子飞到错误位置。
//      **正确做法：找到地图上那把同 brush 的原梯子，原样复制它的
//      origin / angles / normal / team**，让新梯子和它完全重合。
//   3) 但 team 要改成 0（两队都能爬），这是唯一需要改的字段。
int CreateBrushLadder(int site)
{
    // 用哪个 brush：数据表里写了就用它，没写（c2m2 这类）就自动挑一个
    // 离目标点最近的真实 ladder brush —— 这样不需要硬编码编号，
    // 也不会因为地图版本不同而失效。
    //
    // 注意：模板已缓存时跳过 BrushExistsInMap 检查 —— 因为原梯子已经被
    // 我们在上一回合删掉了，此刻世界里查不到同 brush 实体，但 brush
    // 本身仍然存在于 BSP 里，照样能建。不看缓存会导致误判"不存在"
    // 而退回到 FindNearestBrush 挑一把完全不相干的梯子。
    //
    // ---- 决定用哪个 brush ----
    //
    // 顺序：
    //   1) 数据表指定了 brush 且本图存在 → 用它
    //   2) 否则（如 c5m3 的 *147 在这张图的 stripper 里根本没有）
    //      → 先按 HammerId / 坐标找到「目标位置的那把原梯子」，
    //        直接借用它的 brush 编号。这是最准的，因为那把梯子就在
    //        我们要的位置上。
    //   3) 再不行才自动挑最近的 brush。
    char brush[64];
    strcopy(brush, sizeof(brush), g_sLadderBrush[site]);

    int targetLadder = FindMapLadder(site);   // HammerId → 坐标就近 → brush

    bool brushOk = (brush[0] != '\0') && (g_bTplCached[site] || BrushExistsInMap(site));

    if (!brushOk)
    {
        if (targetLadder != 0)
        {
            // 借目标梯子自己的 brush：它就在正确位置上，几何一定匹配
            char m[64];
            GetEntPropString(targetLadder, Prop_Data, "m_ModelName", m, sizeof(m));

            if (m[0] == '*')
            {
                strcopy(brush, sizeof(brush), m);
                brushOk = true;

                LogDebug("站点 %d（%s）数据表的 brush %s 在本图不存在，改用目标梯子 #%d 的 brush %s。",
                    site, g_sSiteTag[site], g_sLadderBrush[site], targetLadder, m);
            }
        }
    }

    if (!brushOk)
    {
        if (brush[0] != '\0')
        {
            LogDebug("站点 %d（%s）指定的 brush %s 在本图找不到，改为自动挑选最近的。",
                site, g_sSiteTag[site], brush);
        }

        if (!FindNearestBrush(site, brush, sizeof(brush)))
        {
            LogError("站点 %d（%s）：本图找不到任何可用的 ladder brush，无法创建梯子。",
                site, g_sSiteTag[site]);
            return 0;
        }
    }

    // ---- 取得模板数据：优先用本图缓存，没有才去世界里找 ----
    //
    // 为什么需要缓存：模板就是地图原来那把同 brush 的梯子，我们建好新梯子后
    // 会把它删掉（新梯子 team=0 已经两队可爬，原梯子留着只会重叠、干扰
    // NavLadder）。删掉之后下回合就找不到模板了，所以第一次找到就存起来。
    float tplOrigin[3] = {0.0, 0.0, 0.0};
    float tplAngles[3] = {0.0, 0.0, 0.0};
    float tplNormal[3] = {0.0, 0.0, 0.0};
    bool  haveTpl = false;
    int   tplToKill = -1;    // 找到模板后要删掉的那把原梯子

    if (g_bTplCached[site])
    {
        tplOrigin[0] = g_fTplOrigin[site][0];
        tplOrigin[1] = g_fTplOrigin[site][1];
        tplOrigin[2] = g_fTplOrigin[site][2];
        tplAngles[0] = g_fTplAngles[site][0];
        tplAngles[1] = g_fTplAngles[site][1];
        tplAngles[2] = g_fTplAngles[site][2];
        tplNormal[0] = g_fTplNormal[site][0];
        tplNormal[1] = g_fTplNormal[site][1];
        tplNormal[2] = g_fTplNormal[site][2];
        haveTpl = true;

        LogDebug("站点 %d（%s）使用缓存的梯子模板 origin=(%.2f %.2f %.2f)。",
            site, g_sSiteTag[site], tplOrigin[0], tplOrigin[1], tplOrigin[2]);
    }
    else
    {
        // 在「同 brush 的所有梯子」里挑最接近 sm_info 目标点的那个。
        //
        // 为什么不能直接取第一个：同一个 brush 可能被多把梯子复用！
        // 实测 c3m4 的 brush *29 在 stripper 里被 5 个实体共用：
        //   origin 1717 -1712 8 / -5592 -464 -5 / -3164 -5333 18 /
        //          -5545 -1270 -6.5 / -4469 -1577 -9
        // 而我们要的是 sm_info 给的 -1306 626 248。取第一个就会把梯子
        // 建到完全错误的位置（表现就是"爬不上去"）。
        // 所以必须按「离 g_fLadderOrigin[site] 最近」来选。
        int    tpl      = -1;
        float  bestDist = 1.0e9;
        int    bestTpl  = -1;
        float  bestOrigin[3], bestAngles[3], bestNormal[3];

        while ((tpl = FindEntityByClassname(tpl, "func_simpleladder")) != -1)
        {
            if (!IsValidEntity(tpl))
            {
                continue;
            }

            char model[64];
            GetEntPropString(tpl, Prop_Data, "m_ModelName", model, sizeof(model));

            if (!StrEqual(model, brush, false))
            {
                continue;
            }

            float o[3], a[3], n[3];
            GetEntPropVector(tpl, Prop_Send, "m_vecOrigin", o);
            GetEntPropVector(tpl, Prop_Send, "m_angRotation", a);
            GetEntPropVector(tpl, Prop_Send, "m_climbableNormal", n);

            // 用「origin 之间」的距离比，而不是世界中心 ——
            // 因为 g_fLadderOrigin[site] 现在存的就是 sm_info 的 origin（偏移量），
            // 同一 brush 的多把梯子它们的 origin 是不同的偏移，正好能区分开。
            float d = GetVectorDistance(o, g_fLadderOrigin[site]);

            if (d < bestDist)
            {
                bestDist = d;
                bestTpl = tpl;

                for (int k = 0; k < 3; k++)
                {
                    bestOrigin[k] = o[k];
                    bestAngles[k] = a[k];
                    bestNormal[k] = n[k];
                }
            }
        }

        // 只有距离足够近（<= LADDER_TPL_RADIUS）才算找到了「对应的那把」。
        // 超过这个距离说明本图根本没有我们要的那把梯子（或 brush 编号对不上），
        // 这时候**不能**拿远处那把当模板 —— 否则会把它删掉、再把新梯子建到
        // 它的位置，等于把无关的梯子搬走/换掉，严重破坏地图。
        // 这种情况改为完全按数据表里的 origin/angles/normal 新建。
        if (bestTpl != -1 && bestDist <= LADDER_TPL_RADIUS)
        {
            for (int k = 0; k < 3; k++)
            {
                tplOrigin[k] = bestOrigin[k];
                tplAngles[k] = bestAngles[k];
                tplNormal[k] = bestNormal[k];
            }

            haveTpl = true;
            tplToKill = bestTpl;

            // 存进缓存，供后续回合复用
            g_bTplCached[site] = true;

            for (int k = 0; k < 3; k++)
            {
                g_fTplOrigin[site][k] = tplOrigin[k];
                g_fTplAngles[site][k] = tplAngles[k];
                g_fTplNormal[site][k] = tplNormal[k];
            }

            LogDebug("站点 %d（%s）以 entity #%d 为模板（距目标 %.1f HU，已缓存）：origin=(%.2f %.2f %.2f) angles=(%.2f %.2f %.2f) normal=(%.2f %.2f %.2f)",
                site, g_sSiteTag[site], bestTpl, bestDist,
                tplOrigin[0], tplOrigin[1], tplOrigin[2],
                tplAngles[0], tplAngles[1], tplAngles[2],
                tplNormal[0], tplNormal[1], tplNormal[2]);
        }
        else
        {
            LogError("站点 %d（%s）：找不到任何 brush=%s 的梯子做模板。",
                site, g_sSiteTag[site], brush);
        }
    }

    int ent = CreateEntityByName("func_simpleladder");

    if (ent == -1)
    {
        LogError("站点 %d（%s）CreateEntityByName(\"func_simpleladder\") 失败。",
            site, g_sSiteTag[site]);
        return 0;
    }

    DispatchKeyValue(ent, "model", brush);

    if (!DispatchSpawn(ent))
    {
        LogError("站点 %d（%s）func_simpleladder DispatchSpawn 失败，已放弃这把梯子。",
            site, g_sSiteTag[site]);
        RemoveEntity(ent);
        return 0;
    }

    // ---- 位置：照抄模板（而不是用世界中心）----
    if (haveTpl)
    {
        TeleportEntity(ent, tplOrigin, tplAngles, NULL_VECTOR);
    }
    else
    {
        // 没有模板可用（理论上不会发生，因为 brush 存在性检查已保证有同 brush 实体）
        // 退到数据表里的坐标，至少位置可预期。
        float angles[3];
        angles[0] = g_fLadderAngles[site][0];
        angles[1] = g_fLadderAngles[site][1];
        angles[2] = g_fLadderAngles[site][2];

        TeleportEntity(ent, g_fLadderOrigin[site], angles, NULL_VECTOR);

        LogError("站点 %d（%s）：找不到同 brush 的模板梯子，位置回退到数据表坐标（可能不准确）。",
            site, g_sSiteTag[site]);
    }

    // normal 也必须 spawn 后写 netprop，且要先归一化。
    // 优先用模板（原梯子）的 normal：brush 的攀爬面天然与它的几何朝向绑定，
    // 照抄模板最稳。没有模板时才用数据表里的值。
    float normal[3];

    if (haveTpl)
    {
        normal[0] = tplNormal[0];
        normal[1] = tplNormal[1];
        normal[2] = tplNormal[2];
    }
    else
    {
        normal[0] = g_fLadderNormal[site][0];
        normal[1] = g_fLadderNormal[site][1];
        normal[2] = g_fLadderNormal[site][2];
    }

    if (NormalizeVector(normal, normal) > 0.0)
    {
        SetEntPropVector(ent, Prop_Send, "m_climbableNormal", normal);
    }

    // ---- team 用 SetEntProp 设，不用 keyvalue ----
    // 这是 l4d2_ladder_editor.smx 的做法（它 SetEntProp(entity, Prop_Send,
    // "m_iTeamNum", team)）。keyvalue 里的 "team" 在 spawn 时会被引擎按
    // 默认值覆盖，只有 spawn 之后直接写 netprop 才稳。
    // 0 = 所有队伍都能爬（这正是需求要的「全体队伍可使用」）。
    SetEntProp(ent, Prop_Send, "m_iTeamNum", 0);

    // ---- 删掉作为模板的原梯子 ----
    //
    // 新梯子已经 team=0（两队都能爬），原梯子（通常是 team=3 特感专用）
    // 留着只会和它完全重叠：两把实体引用同一个 brush 索引，引擎的
    // NavLadder 按 brush 关联，重叠会让攀爬判定变得不可预期。
    // 所以建好新梯子后立刻把原梯子删掉，让场上只剩一把 team=0 的。
    //
    // 注意顺序：必须在**新梯子属性全部设完**之后再删，否则中间那一瞬
    // 场上没有可用的梯子。另外删之前先清 glow，避免客户端渲染
    // 拿到已释放对象（这是之前 client.dll 崩溃的同类问题）。
    if (tplToKill != -1 && tplToKill != ent && IsValidEntity(tplToKill))
    {
        L4D2_RemoveEntityGlow(tplToKill);
        RemoveEntity(tplToKill);

        LogDebug("站点 %d（%s）已删除作为模板的原梯子 entity=%d，场上只保留 team=0 的新梯子。",
            site, g_sSiteTag[site], tplToKill);
    }

    // 校验只打日志，**不删实体**。
    // 之前这里发现 mins==maxs 就 RemoveEntity，会误删刚搬过去、还没被引擎
    // 补齐 mins/maxs 的梯子（teleport 之后体积要下一帧才更新）。
    float mins[3], maxs[3];
    GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);

    LogDebug("站点 %d（%s）梯子已创建：entity=%d brush=%s size=(%.0f %.0f %.0f) team=0",
        site, g_sSiteTag[site], ent, brush,
        maxs[0] - mins[0], maxs[1] - mins[1], maxs[2] - mins[2]);

    return ent;
}

// 按「HammerId → 坐标就近 → brush 模型号」三级策略找地图原梯子。
// 日志里的 entity index 不参与匹配（重载地图会变），只用来打日志。
int FindMapLadder(int site)
{
    int hammerId = g_iLadderHammerId[site];

    // ---- 1) m_iHammerID 精确匹配 ----
    if (hammerId > 0)
    {
        int e = -1;

        while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
        {
            if (!IsValidEntity(e))
            {
                continue;
            }

            if (GetEntProp(e, Prop_Data, "m_iHammerID") == hammerId)
            {
                LogDebug("站点 %d 梯子按 HammerId=%d 命中 entity=%d。", site, hammerId, e);
                return e;
            }
        }

        LogDebug("站点 %d 梯子按 HammerId=%d 未命中，退到坐标就近匹配。", site, hammerId);
    }

    // ---- 2) 世界坐标就近匹配 ----
    // 日志的 "at (x y z)" = m_vecOrigin + Rotate((mins+maxs)/2, angles)，
    // 必须用同样的算法还原，否则 brush 梯子（m_vecOrigin 往往是 0 0 0）会对不上。
    //
    // 加固：如果数据表里也给了 brush，则「坐标 + brush 都对上」优先。
    // 只按坐标取最近，在梯子密集的图（如 c1m2 有上百把）会认错对象。
    float bestDist = LADDER_MATCH_RADIUS;
    int    best     = 0;
    int    e        = -1;

    while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
    {
        if (!IsValidEntity(e))
        {
            continue;
        }

        float pos[3];
        GetLadderWorldCenter(e, pos);

        float dist = GetVectorDistance(pos, g_fLadderMatchPos[site]);

        if (dist >= bestDist)
        {
            continue;
        }

        // brush 交叉校验：若数据表指定了 brush，优先选模型也对上的那把
        if (g_sLadderBrush[site][0] != '\0')
        {
            char model[64];
            GetEntPropString(e, Prop_Data, "m_ModelName", model, sizeof(model));

            if (!StrEqual(model, g_sLadderBrush[site], false))
            {
                // 模型不符：只有在还没有候选时才作为兜底记录
                if (best == 0)
                {
                    bestDist = dist;
                    best = e;
                }
                continue;
            }
        }

        bestDist = dist;
        best = e;
    }

    if (best != 0)
    {
        LogDebug("站点 %d 梯子按坐标就近命中 entity=%d（距离 %.2f HU，日志 at=%.2f %.2f %.2f）。",
            site, best, bestDist,
            g_fLadderMatchPos[site][0], g_fLadderMatchPos[site][1], g_fLadderMatchPos[site][2]);
        return best;
    }

    // ---- 3) brush 模型号匹配（"*29" / "*91" 这类编号在同张图里稳定）----
    if (g_sLadderBrush[site][0] != '\0')
    {
        e = -1;

        while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
        {
            if (!IsValidEntity(e))
            {
                continue;
            }

            char model[64];
            GetEntPropString(e, Prop_Data, "m_ModelName", model, sizeof(model));

            if (StrEqual(model, g_sLadderBrush[site], false))
            {
                LogDebug("站点 %d 梯子按 brush 模型 %s 命中 entity=%d。",
                    site, g_sLadderBrush[site], e);
                return e;
            }
        }
    }

    char map[64];
    GetCurrentMap(map, sizeof(map));
    LogError("站点 %d（%s，地图 %s）三级匹配全部失败：HammerId=%d / at=%.2f %.2f %.2f / brush=%s。",
        site, g_sSiteTag[site], map, hammerId,
        g_fLadderMatchPos[site][0], g_fLadderMatchPos[site][1], g_fLadderMatchPos[site][2],
        g_sLadderBrush[site]);

    return 0;
}

// 与 l4d2_ladder_editor.sp 的 GetLadderEntityInfo 同一套算法：
// position = origin + RotateVector((mins + maxs) / 2, angles)
void GetLadderWorldCenter(int ent, float pos[3])
{
    float origin[3], mins[3], maxs[3], angles[3];

    GetEntPropVector(ent, Prop_Send, "m_vecOrigin", origin);
    GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
    GetEntPropVector(ent, Prop_Send, "m_angRotation", angles);

    float centre[3];
    centre[0] = (mins[0] + maxs[0]) * 0.5;
    centre[1] = (mins[1] + maxs[1]) * 0.5;
    centre[2] = (mins[2] + maxs[2]) * 0.5;

    float rotated[3];
    RotateVectorByAngles(centre, angles, rotated);

    pos[0] = origin[0] + rotated[0];
    pos[1] = origin[1] + rotated[1];
    pos[2] = origin[2] + rotated[2];
}

// 三维旋转矩阵（与 smlib 的 Math_RotateVector / l4d2_ladder_editor.sp 的实现一致，
// 就地内联一份，避免为了这一个函数去 include 整个 smlib）。
void RotateVectorByAngles(const float vec[3], const float angles[3], float result[3])
{
    // 角度取用的顺序和常规不一样：2 = x 轴，0 = y 轴，1 = z 轴
    float radX = DegToRad(angles[2]);
    float radY = DegToRad(angles[0]);
    float radZ = DegToRad(angles[1]);

    float cosX = Cosine(radX), sinX = Sine(radX);
    float cosY = Cosine(radY), sinY = Sine(radY);
    float cosZ = Cosine(radZ), sinZ = Sine(radZ);

    float x = vec[0], y = vec[1], z = vec[2];
    float newX, newY, newZ;

    newY = cosX * y - sinX * z;
    newZ = cosX * z + sinX * y;
    y = newY;
    z = newZ;

    newX = cosY * x + sinY * z;
    newZ = cosY * z - sinY * x;
    x = newX;
    z = newZ;

    newX = cosZ * x - sinZ * y;
    newY = cosZ * y + sinZ * x;

    result[0] = newX;
    result[1] = newY;
    result[2] = z;
}

// ----------------------------------------------------------------------------
//  slot / 实体解析
// ----------------------------------------------------------------------------

// 解析某个 slot 的实体；返回 0 表示当前没有有效实体
int ResolveSlot(int site, int slot)
{
    if (site < 0 || site >= MAX_SITES || slot < 0 || slot >= MAX_SLOTS)
    {
        return 0;
    }

    int ent = EntRefToEntIndex(g_iSlotRef[site][slot]);

    if (ent == INVALID_ENT_REFERENCE || !IsValidEntity(ent))
    {
        // EntRef 失效（实体被外部删掉 / 换图）——把缓存清干净，避免用到野指针
        g_iSlotRef[site][slot] = INVALID_ENT_REFERENCE;
        g_bSlotGlowing[site][slot] = false;
        g_iSlotGlowSupport[site][slot] = GLOW_UNKNOWN;

        int proxy = EntRefToEntIndex(g_iSlotProxyRef[site][slot]);

        if (proxy != INVALID_ENT_REFERENCE && IsValidEntity(proxy))
        {
            L4D2_RemoveEntityGlow(proxy);
            RemoveEntity(proxy);
        }

        g_iSlotProxyRef[site][slot] = INVALID_ENT_REFERENCE;

        return 0;
    }

    return ent;
}

int GetButtonOwnerSite(int site)
{
    if (site < 0 || site >= MAX_SITES)
    {
        return NO_SITE;
    }

    if (g_iSiteButtonOwner[site] >= 0)
    {
        return g_iSiteButtonOwner[site];
    }

    return site;
}

int GetSiteButtonSlot(int site)
{
    int owner = GetButtonOwnerSite(site);

    if (owner < 0 || owner >= MAX_SITES)
    {
        return NO_SLOT;
    }

    return g_iSiteButton[owner];
}

// 启动自检：把「由 g_iSiteButton / g_iSitePropCount 推出的按钮位置」和
// 独立的 g_bPropIsButton 表（直接来自 cfg 的 model 字段）对一遍。
// 两处不一致说明数据表抄错了，立刻在服务器日志里报出来。
// 这是必须做的：按钮写错位置就永远不会闪，玩家会以为功能没生效。
void ValidateSiteData()
{
    for (int s = 0; s < DATA_SITES; s++)
    {
        int start = g_iSitePropStart[s];
        int count = g_iSitePropCount[s];
        int declaredBtn = g_iSiteButton[s];
        int foundBtn = NO_SLOT;

        for (int i = 0; i < count; i++)
        {
            if (g_bPropIsButton[start + i])
            {
                if (foundBtn != NO_SLOT)
                {
                    LogError("站点 %d（%s）数据表有多个按钮（slot %d 与 %d），应为 1 个或 0 个。",
                        s, g_sSiteTag[s], foundBtn, i);
                }

                foundBtn = i;
            }
        }

        if (declaredBtn != foundBtn)
        {
            LogError("站点 %d（%s）按钮下标不一致：g_iSiteButton=%d 但按模型推导出 %d。",
                s, g_sSiteTag[s], declaredBtn, foundBtn);
        }

        // 梯子 slot = count，必须落在 MAX_SLOTS 内
        if (count + 1 > MAX_SLOTS)
        {
            LogError("站点 %d（%s）道具数 %d 超出 MAX_SLOTS-%d 的容量。",
                s, g_sSiteTag[s], count, MAX_SLOTS - 1);
        }
    }
}

// ----------------------------------------------------------------------------
//  自愈：站点实体整批丢失时自动补建
// ----------------------------------------------------------------------------
//
// 判据只看「道具」，不看梯子：梯子本来就可能是地图自带的、或本来就找不到
// （brush 编号不存在），那不算异常，不该因此反复重建。
void SelfHealSites()
{
    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s])
        {
            continue;
        }

        int count = g_iSitePropCount[s];
        int need = 0;   // 当前「应该存在」的道具数
        int alive = 0;  // 实际存活的

        for (int slot = 0; slot < count; slot++)
        {
            int idx = g_iSitePropStart[s] + slot;

            // 梯子外观只有在交互之后才该存在。
            // 把「尚未交互的外观」计入需求数会让 alive 永远追不上 need，
            // 导致每 2 秒反复重建、刷日志。所以未交互时直接不计。
            if (g_bPropIsLadderVisual[idx] && !g_bSiteUsed[s])
            {
                continue;
            }

            need++;

            if (ResolveSlot(s, slot) != 0)
            {
                alive++;
            }
        }

        if (alive == need)
        {
            continue;   // 该有的都有，什么都不用做
        }

        LogDebug("站点 %d（%s）自愈：道具存活 %d/%d，重新接管或补建。",
            s, g_sSiteTag[s], alive, need);

        SpawnSiteProps(s);

        // 已交互过的站点，外观梯子丢了也要补回来
        if (g_bSiteUsed[s] && g_bLadderEnable)
        {
            SpawnSiteLadderVisual(s);
        }
    }
}

// ----------------------------------------------------------------------------
//  tick 定时器
// ----------------------------------------------------------------------------

void StartTickTimer()
{
    // 重复创建防护：先 Kill 再建，避免 round_start 重复触发时叠加多个 timer
    StopTickTimer();
    g_hTickTimer = CreateTimer(TICK_INTERVAL, Timer_Tick, INVALID_HANDLE, TIMER_REPEAT);
}

void StopTickTimer()
{
    if (g_hTickTimer != null)
    {
        KillTimer(g_hTickTimer);
        g_hTickTimer = null;
    }
}

public Action Timer_Tick(Handle timer)
{
    if (timer != g_hTickTimer)
    {
        // 已被替换 / 已被 Kill 的旧 timer 残留回调，直接自杀
        return Plugin_Stop;
    }

    if (!g_bEnable)
    {
        return Plugin_Continue;
    }

    // ---- 自愈：实体引用丢失时自动重新接管/补建 ----
    // 每 2 秒（TICK_INTERVAL 的 10 倍）检查一次本图站点是否还有活着的实体。
    // 若整批都丢了（换回合、外部删实体、EntRef 失效等），就地重建，
    // 而不是干等到下一次 round_start —— 否则就是"插件看着没效果"。
    g_iSelfHealTick++;

    if (g_iSelfHealTick >= 10)
    {
        g_iSelfHealTick = 0;
        SelfHealSites();
    }

    // c5m4 的两个目标实体用的是 EntRef 内存的，每 tick 校验一次：
    // 实体被外部（别的插件 / 引擎）删掉时立刻把缓存作废，避免后面用到失效索引。
    ValidateC5m4Targets();

    // ---- 第一遍：算每个站点附近有没有存活生还者 ----
    //
    // 迟滞（hysteresis）：进入用 glow_range，离开用 glow_range * 1.25。
    // 为什么需要：玩家正好在 1000 HU 边界来回走动时，原来的写法会让
    // g_bSiteNear 每 0.2s 翻一次，进而反复下发 SetGlow / RemoveGlow。
    // glow 是纯客户端效果（崩溃点就在 client.dll 的渲染路径），高频翻转
    // 会让客户端在实体描边遍历时拿到失效对象 → use-after-free 崩溃
    // （实测 client.dll+0x109591）。加 25% 迟滞后状态抖动基本消失。
    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s])
        {
            continue;
        }

        if (g_bSiteNear[s])
        {
            // 已经亮的：要退到 1.25 倍距离外才熄灭
            g_bSiteNear[s] = SiteHasSurvivorNearEx(s, float(g_iGlowRange) * 1.25);
        }
        else
        {
            g_bSiteNear[s] = SiteHasSurvivorNearEx(s, float(g_iGlowRange));
        }
    }

    // ---- 第二遍：按钮高亮（按「按钮归属站点」聚合，这样共用按钮的几个站点
    //      不会互相把高亮关掉）----
    for (int owner = 0; owner < g_iTotalSites; owner++)
    {
        if (!g_bSiteOnMap[owner])
        {
            continue;
        }

        int btnSlot = g_iSiteButton[owner];

        if (btnSlot < 0)
        {
            continue;
        }

        bool wantGlow = false;

        for (int s = 0; s < g_iTotalSites; s++)
        {
            if (!g_bSiteOnMap[s] || GetButtonOwnerSite(s) != owner)
            {
                continue;
            }

            if (g_bSiteUsed[s])
            {
                continue;
            }

            if (g_bSiteNear[s])
            {
                wantGlow = true;
                break;
            }
        }

        if (wantGlow)
        {
            GlowOn(owner, btnSlot);
        }
        else
        {
            GlowOff(owner, btnSlot);
        }
    }

    // ---- 第三遍：其余道具与梯子的高亮（受 glow_others 控制）----
    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s])
        {
            continue;
        }

        bool want = g_bGlowOthers && g_bSiteNear[s] && !g_bSiteUsed[s];
        int count = g_iSitePropCount[s];

        for (int slot = 0; slot < count; slot++)
        {
            if (slot == g_iSiteButton[s])
            {
                continue;   // 按钮的高亮由第二遍负责
            }

            // 梯子外观 slot：交互之后才存在。它也要遵守「靠近才亮」，
            // 否则外观模型会一直发光（同一处实测反馈）。
            // 但要注意外观只在 g_bSiteUsed 之后才存在，所以条件仍要带 used。
            bool wantThis = g_bPropIsLadderVisual[g_iSitePropStart[s] + slot]
                          ? (g_bSiteUsed[s] && g_bGlowOthers && g_bSiteNear[s])
                          : want;

            if (wantThis)
            {
                GlowOn(s, slot);
            }
            else
            {
                GlowOff(s, slot);
            }
        }

        // 梯子 slot：**交互之后才创建的**，所以它的高亮条件跟道具不同。
        // 道具是「未交互 + 附近有人」才亮；梯子恰恰是「已交互」之后才亮一次，
        // 让玩家注意到这里新出现了一把能爬的梯子。
        // 之前这里沿用了道具的 want（含 !g_bSiteUsed），结果刚在 ActivateSite
        // 里 GlowOn 的梯子，立刻被下一帧的 tick 用 want=false 关掉 ——
        // 表现就是「按下 E 后梯子完全不亮」。
        if (ResolveSlot(s, count) != 0)
        {
            // 梯子也要遵守「靠近才亮」的距离规则。
            // 之前写成 g_bSiteUsed[s] || ...，导致交互过的站点梯子永远亮，
            // 玩家走远了还在发光（实测反馈：发亮后不会根据距离熄灭）。
            // 现在统一跟 g_bSiteNear 走：进了 1000 HU 才亮，离开就灭。
            bool wantLadder = g_bGlowOthers && g_bSiteNear[s];

            if (wantLadder)
            {
                GlowOn(s, count);
            }
            else
            {
                GlowOff(s, count);
            }
        }
    }

    return Plugin_Continue;
}

// c5m4 的两个目标用 EntRef 记忆着；每 tick 校验一次。
// EntRef 失效（实体被删 / 结构变化）时把缓存清成 INVALID，
// 并把 g_bC5m4Applied 复位 —— 这样下一个新回合可以重新走一遍流程。
void ValidateC5m4Targets()
{
    if (g_iC5m4DoorRef != INVALID_ENT_REFERENCE)
    {
        int door = EntRefToEntIndex(g_iC5m4DoorRef);

        if (door == INVALID_ENT_REFERENCE || !IsValidEntity(door))
        {
            LogDebug("c5m4：door_survival 的 EntRef 已失效，清掉缓存。");
            g_iC5m4DoorRef = INVALID_ENT_REFERENCE;
            g_bC5m4Applied = false;
        }
    }

    if (g_iC5m4WindowRef != INVALID_ENT_REFERENCE)
    {
        int window = EntRefToEntIndex(g_iC5m4WindowRef);

        if (window == INVALID_ENT_REFERENCE || !IsValidEntity(window))
        {
            LogDebug("c5m4：window_survival 的 EntRef 已失效，清掉缓存。");
            g_iC5m4WindowRef = INVALID_ENT_REFERENCE;
            g_bC5m4Applied = false;
        }
    }
}

// 站点任一实体（道具或梯子）到某个存活生还者的距离是否 <= 给定范围
//
// 说明：这里按规格字面意思判定「存活生还者」，**不排除bot**——
// 12v12 常有 bot 补位，bot 站在道具旁同样说明这里有东西。
// 而且 glow 本身受 m_nGlowRange 限制（我们下发的就是 glowRange），
// 超出范围的玩家根本看不见，所以多闪一点没有副作用。
//
// range 由调用方给：tick 用它实现「进入/离开」不同阈值（迟滞），
// 避免玩家站在边界上时 glow 状态每 0.2s 翻转一次。
bool SiteHasSurvivorNearEx(int site, float range)
{
    int count = g_iSitePropCount[site];

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsPlayerAlive(client))
        {
            continue;
        }

        if (GetClientTeam(client) != TEAM_SURVIVOR)
        {
            continue;
        }

        float eye[3];
        GetClientEyePosition(client, eye);

        for (int slot = 0; slot <= count; slot++)
        {
            if (slot >= count && g_iLadderMode[site] == LADDER_NONE)
            {
                continue;
            }

            int ent = ResolveSlot(site, slot);

            if (ent == 0)
            {
                continue;
            }

            float pos[3];

            if (slot < count)
            {
                GetEntPropVector(ent, Prop_Send, "m_vecOrigin", pos);
            }
            else
            {
                GetLadderWorldCenter(ent, pos);
            }

            if (GetVectorDistance(eye, pos) <= range)
            {
                return true;
            }
        }
    }

    return false;
}

// ----------------------------------------------------------------------------
//  高亮（带降级）
// ----------------------------------------------------------------------------

void GlowOn(int site, int slot)
{
    // 高亮总开关关闭时，完全不碰 m_iGlowType。
    // 用于排查换图崩溃：把 applemod12v12_propsinteract_glow_enable 设 0，
    // 插件就只保留「按 E 建梯子」，不再有任何 glow 相关下发。
    if (!g_bGlowEnable)
    {
        return;
    }

    if (g_bSlotGlowing[site][slot])
    {
        return;   // 已经亮着，不重复下发
    }

    // 终态放弃：既不能自己发光、降级代理体也失败过，之后再也不用试
    if (g_iSlotGlowSupport[site][slot] == GLOW_GIVEUP)
    {
        return;
    }

    int ent = ResolveSlot(site, slot);

    if (ent == 0)
    {
        return;
    }

    // 预检：netclass 里有没有 m_iGlowType。
    // 结果缓存，避免每次重新 FindSendPropInfo。
    if (g_iSlotGlowSupport[site][slot] == GLOW_UNKNOWN)
    {
        char netclass[64];

        if (GetEntityNetClass(ent, netclass, sizeof(netclass)))
        {
            g_iSlotGlowSupport[site][slot] =
                (FindSendPropInfo(netclass, "m_iGlowType") >= 1) ? GLOW_SUPPORTED : GLOW_UNSUPPORTED;
        }
        else
        {
            g_iSlotGlowSupport[site][slot] = GLOW_UNSUPPORTED;
        }
    }

    if (g_iSlotGlowSupport[site][slot] == GLOW_SUPPORTED)
    {
        int color[3];
        color[0] = GLOW_R;
        color[1] = GLOW_G;
        color[2] = GLOW_B;

        // L4D2_SetEntityGlow 返回 false = 实体不支持 glow。
        // 即使预检通过也要认返回值：func_simpleladder 这类 brush 实体
        // 有时 netclass 里有属性但引擎不画。
        //
        // range 用 g_iGlowApplyRange：
        //   0   = 不限距离（造物插件 l4d2_spawn_props 的 LockGlow 就是这么用的）
        //         → 客户端跳过「按距离筛选」那段逻辑，可绕开换图崩溃
        //   >0  = 限定可见距离
        // flashing = false：常亮高亮，不闪烁（需求只要"一直标记高亮"）。
        if (L4D2_SetEntityGlow(ent, L4D2Glow_Constant, g_iGlowApplyRange, 0, color, false))
        {
            g_bSlotGlowing[site][slot] = true;
            return;
        }

        // 运行期被拒 → 永久降级到代理发光体
        g_iSlotGlowSupport[site][slot] = GLOW_UNSUPPORTED;
        LogDebug("站点 %d slot %d（entity=%d）不支持直接发光，改用不可见克隆体。", site, slot, ent);
    }

    // ---- 降级方案：在实体原位生成一个不可见、无碰撞的 prop_dynamic_override ----
    // 为什么用 prop_dynamic_override：它的 netclass 走 CBaseAnimating，
    // 确定带 DT_GlowProperty，L4D2_SetEntityGlow 一定成功。
    // 为什么渲染成 RENDER_NONE + 全透明：我们只要它的描边（m_iGlowType 是
    // 独立于 m_nRenderMode 的渲染 pass），不要第二个实体被玩家看见或撞到。
    // 手法与仓库里 l4d2_tank_props_glow.sp 的 CreateGlow() 完全一致。
    int proxy = CreateGlowProxy(ent);

    if (proxy == 0)
    {
        // 降级也失败 → 置终态，避免每 0.2s 反复建/删代理体 + 刷日志
        g_iSlotGlowSupport[site][slot] = GLOW_GIVEUP;
        LogError("站点 %d（%s）slot %d（entity=%d）无法发光，已放弃该 slot 的高亮提示。",
            site, g_sSiteTag[site], slot, ent);
        return;
    }

    g_iSlotProxyRef[site][slot] = EntIndexToEntRef(proxy);
    g_bSlotGlowing[site][slot] = true;
}

void GlowOff(int site, int slot)
{
    if (!g_bSlotGlowing[site][slot])
    {
        // 没亮就不必下发（0.2s 一次，能省掉大量无意义的引擎调用）
        return;
    }

    int ent = ResolveSlot(site, slot);

    if (ent != 0)
    {
        L4D2_RemoveEntityGlow(ent);
    }

    int proxy = EntRefToEntIndex(g_iSlotProxyRef[site][slot]);

    if (proxy != INVALID_ENT_REFERENCE && IsValidEntity(proxy))
    {
        // 先清 glow 再删实体：带 glow 标记的实体被删时，客户端渲染空可能
        // 仍在遍历它的描边 → use-after-free（见 CleanupAll 的同类说明）。
        L4D2_RemoveEntityGlow(proxy);
        RemoveEntity(proxy);
    }

    g_iSlotProxyRef[site][slot] = INVALID_ENT_REFERENCE;
    g_bSlotGlowing[site][slot] = false;
}

int CreateGlowProxy(int ent)
{
    char model[PLATFORM_MAX_PATH];
    GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));

    // brush 模型（"*N"）不能给 prop_dynamic 用，退回一个通用模型
    if (StrContains(model, ".mdl", false) == -1)
    {
        strcopy(model, sizeof(model), MDL_GLOW_PROXY_FALLBACK);
    }

    int proxy = CreateEntityByName("prop_dynamic_override");

    if (proxy == -1)
    {
        return 0;
    }

    float origin[3], angles[3];
    GetEntPropVector(ent, Prop_Send, "m_vecOrigin", origin);
    GetEntPropVector(ent, Prop_Data, "m_angRotation", angles);

    DispatchKeyValue(proxy, "model", model);
    DispatchKeyValue(proxy, "targetname", "applemod12v12_propsinteract_glowproxy");

    // 同 SpawnSiteProps：origin/angles 必须在 DispatchSpawn 之前用 keyvalue 写入，
    // 否则 spawn 会把它们重置，发光体跑到世界原点，描边不会跟着道具走。
    char vecBuf[64];

    Format(vecBuf, sizeof(vecBuf), "%.2f %.2f %.2f",
        origin[0], origin[1], origin[2]);
    DispatchKeyValue(proxy, "origin", vecBuf);

    Format(vecBuf, sizeof(vecBuf), "%.2f %.2f %.2f",
        angles[0], angles[1], angles[2]);
    DispatchKeyValue(proxy, "angles", vecBuf);

    DispatchSpawn(proxy);

    // spawn 之后再纠正一次落点（此时 teleport 才生效）
    TeleportEntity(proxy, origin, angles, NULL_VECTOR);

    // 只发光，不参与任何碰撞
    SetEntProp(proxy, Prop_Send, "m_CollisionGroup", 0);
    SetEntProp(proxy, Prop_Send, "m_nSolidType", 0);
    SetEntityRenderMode(proxy, RENDER_NONE);
    SetEntityRenderColor(proxy, 0, 0, 0, 0);

    int color[3];
    color[0] = GLOW_R;
    color[1] = GLOW_G;
    color[2] = GLOW_B;

    if (!L4D2_SetEntityGlow(proxy, L4D2Glow_Constant, g_iGlowApplyRange, 0, color, false))
    {
        // 连 prop_dynamic_override 都拒绝发光的话，就没有更软的手段了
        LogError("站点实体 entity=%d 的降级发光体（entity=%d）也不支持 glow，放弃高亮。", ent, proxy);
        RemoveEntity(proxy);
        return 0;
    }

    return proxy;
}

// ----------------------------------------------------------------------------
//  按 E 互动
// ----------------------------------------------------------------------------

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3],
                             float angles[3], int &weapon, int &subtype, int &cmdnum,
                             int &tickcount, int &seed, int mouse[2])
{
    if (client < 1 || client > MaxClients)
    {
        return Plugin_Continue;
    }

    // 无论是谁都要更新按键快照，否则边沿检测会错位
    int prev = g_iPrevButtons[client];
    g_iPrevButtons[client] = buttons;

    if (!g_bEnable)
    {
        return Plugin_Continue;
    }

    bool pressedNow  = (buttons & IN_USE) != 0;
    bool pressedPrev = (prev & IN_USE) != 0;

    // 只要「按下边沿」：一直按住 E 不会连续触发
    if (!pressedNow || pressedPrev)
    {
        return Plugin_Continue;
    }

    if (!IsClientInGame(client) || !IsPlayerAlive(client) || IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    // 按钮是给生还者用的（梯子通用化是另一回事，靠 m_iTeamNum=0 实现）
    if (GetClientTeam(client) != TEAM_SURVIVOR)
    {
        return Plugin_Continue;
    }

    TryInteract(client);

    return Plugin_Continue;
}

void TryInteract(int client)
{
    float eye[3], viewAngles[3], fwdDir[3];

    GetClientEyePosition(client, eye);
    GetClientEyeAngles(client, viewAngles);
    GetAngleVectors(viewAngles, fwdDir, NULL_VECTOR, NULL_VECTOR);
    NormalizeVector(fwdDir, fwdDir);

    int   bestSite = NO_SITE;
    float bestDist = 0.0;

    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s] || g_bSiteUsed[s])
        {
            continue;
        }

        int owner = GetButtonOwnerSite(s);

        if (owner < 0 || owner >= MAX_SITES || g_bSiteUsed[owner])
        {
            continue;
        }

        // GetSiteButtonSlot 已处理「站点自己没有按钮 → 用归属站点的按钮」这层
        int btnSlot = GetSiteButtonSlot(s);

        if (btnSlot < 0)
        {
            continue;   // 这个站点没有按钮（也没共用别人的），跳过
        }

        int btn = ResolveSlot(owner, btnSlot);

        if (btn == 0)
        {
            continue;
        }

        float btnPos[3];
        GetEntPropVector(btn, Prop_Send, "m_vecOrigin", btnPos);

        float dist = GetVectorDistance(eye, btnPos);

        if (dist > g_fInteractRange)
        {
            continue;
        }

        // 朝向：视线向量 与 eye→按钮 向量的点积
        float dir[3];
        dir[0] = btnPos[0] - eye[0];
        dir[1] = btnPos[1] - eye[1];
        dir[2] = btnPos[2] - eye[2];
        NormalizeVector(dir, dir);

        if (GetVectorDotProduct(fwdDir, dir) < g_fInteractDot)
        {
            continue;
        }

        if (bestSite == NO_SITE || dist < bestDist)
        {
            bestSite = s;
            bestDist = dist;
        }
    }

    if (bestSite == NO_SITE)
    {
        return;
    }

    // 关键：**不要在 OnPlayerRunCmd（每帧回调）里直接创建/删除实体**。
    //
    // OnPlayerRunCmd 跑在每帧的输入处理阶段，此刻引擎正在处理玩家指令。
    // 在这里 CreateEntityByName / RemoveEntity / 写 glow netprop，会让
    // 服务端的实体表在"客户端正准备收快照"的窗口里变动，客户端渲染遍历
    // 时可能拿到正在被回收的对象 → use-after-free 崩溃
    // （实测 client.dll+0x109591，崩溃寄存器里是浮点/字符串残值，
    //   说明内存已被别的系统复用）。
    //
    // 改成延迟到下一次定时器触发时执行，避开这个窗口。
    // 用 TIMER_FLAG_NO_MAPCHANGE：换图后不会跑到新图上。
    if (g_hActivateTimer != null)
    {
        KillTimer(g_hActivateTimer);
        g_hActivateTimer = null;
    }

    // 记录待激活的站点，由定时器消费
    g_iPendingActivateSite = bestSite;
    g_hActivateTimer = CreateTimer(0.1, Timer_DoActivate, INVALID_HANDLE, TIMER_FLAG_NO_MAPCHANGE);
}

// 延迟执行交互激活（见上面 ActivateSite 调用的注释）。
Action Timer_DoActivate(Handle timer)
{
    g_hActivateTimer = null;

    int site = g_iPendingActivateSite;
    g_iPendingActivateSite = NO_SITE;

    if (site == NO_SITE || !g_bEnable)
    {
        return Plugin_Stop;
    }

    if (site < 0 || site >= g_iTotalSites || !g_bSiteOnMap[site])
    {
        return Plugin_Stop;
    }

    // 期间可能已经换图或状态被重置，再校验一次
    if (g_bSiteUsed[site])
    {
        return Plugin_Stop;
    }

    ActivateSiteNow(site);
    return Plugin_Stop;
}

// 真正执行激活：创建梯子外观 + 可爬实体 + 高亮。
// 只能从 Timer_DoActivate 调用（不能在 OnPlayerRunCmd 里直接调，理由见该处注释）。
void ActivateSiteNow(int site)
{
    int owner = GetButtonOwnerSite(site);

    if (owner < 0)
    {
        return;
    }

    // 把共用同一按钮的站点整组标记为已激活（c1m2 17-37 / 17-54 / 18-00 三站同组）
    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s])
        {
            continue;
        }

        if (GetButtonOwnerSite(s) != owner)
        {
            continue;
        }

        g_bSiteUsed[s] = true;

        // 关掉这一站所有 slot 的高亮（此时梯子还没生成，下一行会去生成）
        int count = g_iSitePropCount[s];

        for (int slot = 0; slot <= count; slot++)
        {
            GlowOff(s, slot);
        }

        // ---- 交互完成 → 现在才生成梯子，并让它高亮 ----
        // 这是需求里明确的顺序：按钮先高亮提示 → 玩家按 E → 关掉按钮高亮
        // → 创建梯子（外观 + 可爬实体）→ 梯子高亮，让玩家一眼看到
        //   "这里多了一把能爬的梯子"。
        //
        // 注意顺序：先补外观，再建可爬实体。外观只是一张模型，
        // 可爬实体才是玩家真正能攀的东西。
        if (g_bLadderEnable)
        {
            SpawnSiteLadderVisual(s);

            if (g_iLadderMode[s] != LADDER_NONE)
            {
                SpawnSiteLadder(s);

                int ladderSlot = g_iSitePropCount[s];

                if (ResolveSlot(s, ladderSlot) != 0)
                {
                    GlowOn(s, ladderSlot);
                }
            }
        }
    }

    LogDebug("按 E 激活了站点 %d（%s），按钮归属站点 %d。",
        site, g_sSiteTag[site], owner);

    if (g_bSiteC5m4Trigger[site])
    {
        ApplyC5m4Flow();
    }
}

// ----------------------------------------------------------------------------
//  c5m4_quarter 专属：给 door_survival 发光，并把 door / window 改成透明可穿透
// ----------------------------------------------------------------------------

void ApplyC5m4Flow()
{
    // 重复触发防护：本回合已经执行过就不再执行（避免透明叠加、重复 SetGlow）
    if (g_bC5m4Applied)
    {
        LogDebug("c5m4 流程本回合已执行过，跳过。");
        return;
    }

    int door   = FindC5m4Target(C5M4_DOOR_NAME,   C5M4_DOOR_POS,   "",                true);
    int window = FindC5m4Target(C5M4_WINDOW_NAME, C5M4_WINDOW_POS, C5M4_WINDOW_MODEL, false);

    if (door == 0)
    {
        LogError("c5m4：找不到 door_survival（targetname 与坐标 %.2f %.2f %.2f 都没命中），c5m4 流程部分执行。",
            C5M4_DOOR_POS[0], C5M4_DOOR_POS[1], C5M4_DOOR_POS[2]);
    }

    if (window == 0)
    {
        LogError("c5m4：找不到 window_survival（targetname 与坐标 %.2f %.2f %.2f 都没命中），c5m4 流程部分执行。",
            C5M4_WINDOW_POS[0], C5M4_WINDOW_POS[1], C5M4_WINDOW_POS[2]);
    }

    g_iC5m4DoorRef   = (door   != 0) ? EntIndexToEntRef(door)   : INVALID_ENT_REFERENCE;
    g_iC5m4WindowRef = (window != 0) ? EntIndexToEntRef(window) : INVALID_ENT_REFERENCE;

    // ① door_survival 开高亮（用的还是同一套常量与颜色）
    if (door != 0)
    {
        int color[3];
        color[0] = GLOW_R;
        color[1] = GLOW_G;
        color[2] = GLOW_B;

        if (!L4D2_SetEntityGlow(door, L4D2Glow_Constant, g_iGlowApplyRange, 0, color, false))
        {
            LogError("c5m4：door_survival（entity=%d）不支持 glow，高亮失败（透明可穿透照常执行）。", door);
        }
    }

    // ② 两个实体都改成「透明 + 可穿透」
    MakeTransparentAndPassable(door);
    MakeTransparentAndPassable(window);

    g_bC5m4Applied = true;

    LogDebug("c5m4 流程完成：door=%d window=%d。", door, window);
}

// 透明 + 可穿透。最小改动：
//   - SetEntityRenderMode(RENDER_TRANSCOLOR) + SetEntityRenderColor(...,0)
//   - m_nSolidType = 0（SOLID_NONE）+ m_CollisionGroup = 0（不参与碰撞过滤）
// 说明：netprop 的准确名字是 m_CollisionGroup（见 datamap/netprop dump，
// Offset 544），任务描述里写的小写 m_collisionGroup 引擎侧同样能解析，
// 这里用 dump 里的标准写法。
// door 不额外 AcceptEntityInput("Unlock")：按设计只做最小改动，
// 而且 door_survival 被改成 SOLID_NONE 之后已经不再挡住玩家。
void MakeTransparentAndPassable(int ent)
{
    if (ent == 0 || !IsValidEntity(ent))
    {
        return;
    }

    SetEntityRenderMode(ent, RENDER_TRANSCOLOR);
    SetEntityRenderColor(ent, 255, 255, 255, 0);

    SetEntProp(ent, Prop_Send, "m_nSolidType", 0);
    SetEntProp(ent, Prop_Send, "m_CollisionGroup", 0);
}

// 目标定位：先 targetname，再退化为「按坐标就近 + 可选 classname/model 约束」。
// wantDoor = true 时限定 classname 里带 "door"（door_survival 是门类实体）。
int FindC5m4Target(const char[] targetname, const float pos[3],
                   const char[] wantModel, bool wantDoor)
{
    // ---- 1) targetname 精确查找 ----
    int ent = FindEntityByTargetname(-1, targetname);

    if (ent != 0)
    {
        LogDebug("c5m4：按 targetname \"%s\" 命中 entity=%d。", targetname, ent);
        return ent;
    }

    // ---- 2) 坐标就近匹配 ----
    float bestDist = 96.0;
    int   best     = 0;

    for (int i = MaxClients + 1; i < GetMaxEntities(); i++)
    {
        if (!IsValidEntity(i))
        {
            continue;
        }

        float entPos[3];
        GetEntPropVector(i, Prop_Send, "m_vecOrigin", entPos);

        if (GetVectorDistance(entPos, pos) > bestDist)
        {
            continue;
        }

        char classname[64];
        GetEntityClassname(i, classname, sizeof(classname));

        if (wantDoor)
        {
            if (StrContains(classname, "door", false) == -1)
            {
                continue;
            }
        }
        else if (wantModel[0] != '\0')
        {
            char model[PLATFORM_MAX_PATH];
            GetEntPropString(i, Prop_Data, "m_ModelName", model, sizeof(model));

            if (!StrEqual(model, wantModel, false))
            {
                continue;
            }
        }

        bestDist = GetVectorDistance(entPos, pos);
        best = i;
    }

    if (best != 0)
    {
        LogDebug("c5m4：targetname \"%s\" 未命中，按坐标 %.2f %.2f %.2f 就近匹配到 entity=%d（距离 %.2f）。",
            targetname, pos[0], pos[1], pos[2], best, bestDist);
    }

    return best;
}

// 自己的 targetname 查找（只用在 c5m4 的两个目标上，频率极低）。
// m_iName 就是 datamap 里的 targetname（见 datamap-dump，Offset 320）。
int FindEntityByTargetname(int start, const char[] name)
{
    for (int entity = start + 1; entity < GetMaxEntities(); entity++)
    {
        if (!IsValidEntity(entity))
        {
            continue;
        }

        char entName[128];
        GetEntPropString(entity, Prop_Data, "m_iName", entName, sizeof(entName));

        if (StrEqual(entName, name, false))
        {
            return entity;
        }
    }

    return 0;
}

// 按 targetname + 模型 + 坐标，找世界里「已经存在的、属于本站点本槽位」的道具。
// 用途：SpawnSiteProps 在新建之前先认领已有实体，避免同一处堆两份、
// 也避免 EntRef 丢失时插件以为实体不存在而世界里的实体还在。
// 判据同时要求 targetname 与 model 相同，位置在 ACTOLERANCE 内，
// 这样不会误认领别的站点 / 别的槽位的道具。
#define PROP_ADOPT_RADIUS 32.0

int FindExistingSiteProp(int site, int idx)
{
    char wantModel[64];
    strcopy(wantModel, sizeof(wantModel), g_sPropModel[idx]);

    for (int e = MaxClients + 1; e < GetMaxEntities(); e++)
    {
        if (!IsValidEntity(e))
        {
            continue;
        }

        char entName[128];

        if (!GetEntPropString(e, Prop_Data, "m_iName", entName, sizeof(entName)))
        {
            continue;
        }

        if (!StrEqual(entName, g_sSiteTag[site], false))
        {
            continue;
        }

        char entModel[PLATFORM_MAX_PATH];
        GetEntPropString(e, Prop_Data, "m_ModelName", entModel, sizeof(entModel));

        if (!StrEqual(entModel, wantModel, false))
        {
            continue;
        }

        float pos[3];
        GetEntPropVector(e, Prop_Send, "m_vecOrigin", pos);

        if (GetVectorDistance(pos, g_fPropOrigin[idx]) > PROP_ADOPT_RADIUS)
        {
            continue;
        }

        return e;
    }

    return 0;
}

// ----------------------------------------------------------------------------
//  现场诊断命令  sm_propsinteract
// ----------------------------------------------------------------------------
//
// 排查「插件没效果」时先跑这个，能一次看清四件事：
//   1) 插件本身在不在、enable 是不是 1、当前地图名是什么；
//   2) 数据表里有没有匹配当前地图的站点（g_iTotalSites / g_bSiteOnMap）；
//   3) 每个站点实际生成出来几个实体、EntRef 是否还有效；
//   4) 实体的真实 m_vecOrigin 与数据表期望值差多少 —— 这一项直接能证明
//      「位置有没有落对」，是最关键的一栏。
Action Cmd_Diag(int client, int args)
{
    char map[64];
    GetCurrentMap(map, sizeof(map));

    // sm_propsinteract rebuild  —— 立即清掉本插件生成的实体并重新接管/补建，
    // 同时把 tick 定时器拉起来。改完代码不用等换图就能验证效果。
    if (args >= 1)
    {
        char arg1[16];
        GetCmdArg(1, arg1, sizeof(arg1));

        if (StrEqual(arg1, "rebuild", false))
        {
            CleanupAll();
            MarkSitesForCurrentMap();

            if (!g_bEnable)
            {
                ReplyToCommand(client, "[PropsInteract] enable=0，未执行重建。");
                return Plugin_Handled;
            }

            ResetRoundState();
            SpawnAllSites();
            StartTickTimer();

            ReplyToCommand(client, "[PropsInteract] 已重建并启动 tick 定时器。再跑一次 sm_propsinteract 看结果。");
            return Plugin_Handled;
        }

        // sm_propsinteract ladder  —— 纯诊断：列出本图所有 func_simpleladder
        // 的 brush 编号、体积、team。用来确认数据表里的 "*7"/"*29"/"*91"
        // 到底在不在当前地图里（不在就爬不了，这是「梯子无法攀爬」的根因）。
        if (StrEqual(arg1, "ladder", false))
        {
            int e = -1;
            int found = 0;

            ReplyToCommand(client, "[PropsInteract] 本图 func_simpleladder 清单：");

            while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
            {
                if (!IsValidEntity(e))
                {
                    continue;
                }

                char model[64];
                GetEntPropString(e, Prop_Data, "m_ModelName", model, sizeof(model));

                float mins[3], maxs[3], pos[3];
                GetEntPropVector(e, Prop_Send, "m_vecMins", mins);
                GetEntPropVector(e, Prop_Send, "m_vecMaxs", maxs);
                GetLadderWorldCenter(e, pos);

                ReplyToCommand(client, "  #%d brush=%s center=(%.0f %.0f %.0f) size=(%.0f %.0f %.0f) team=%d hammerid=%d",
                    e, model, pos[0], pos[1], pos[2],
                    maxs[0] - mins[0], maxs[1] - mins[1], maxs[2] - mins[2],
                    GetEntProp(e, Prop_Send, "m_iTeamNum"),
                    GetEntProp(e, Prop_Data, "m_iHammerID"));

                found++;
            }

            ReplyToCommand(client, "[PropsInteract] 共 %d 个。数据表需要的 brush：", found);

            for (int s = 0; s < g_iTotalSites; s++)
            {
                if (!g_bSiteOnMap[s] || g_iLadderMode[s] == LADDER_NONE)
                {
                    continue;
                }

                bool exists = BrushExistsInMap(s);
                ReplyToCommand(client, "  站点 %d brush=%s → %s",
                    s, g_sLadderBrush[s],
                    exists ? "brush 存在（可创建可攀爬）" : "brush 不存在（造出来也爬不了）");
            }

            return Plugin_Handled;
        }

        // sm_propsinteract cleanupzombies
        //
        // 清理「僵尸梯子」：m_iHammerID == 0 的 func_simpleladder。
        //
        // 这些是运行时被克隆出来、之后忘了删的梯子（典型来源是
        // l4d2_ladder_editor.smx 的 sm_clone）。实测 c2m2 上有 71 个，
        // 同一个 brush 最多被 9 个实体重复引用 —— 客户端渲染这些重叠
        // brush 时会拿到失效的虚表指针，导致 use-after-free 崩溃
        // （client.dll+0x109591，READ_ADDRESS 0x2C）。
        //
        // 安全策略：只删 hammerid == 0 的，**绝不碰**带 hammerid 的
        // （那些是地图 BSP 原生或 stripper 定义，删了地图就没梯子了）。
        if (StrEqual(arg1, "cleanupzombies", false))
        {
            int total = 0;
            int killed = 0;
            int kept = 0;

            int e = -1;

            while ((e = FindEntityByClassname(e, "func_simpleladder")) != -1)
            {
                if (!IsValidEntity(e))
                {
                    continue;
                }

                total++;

                if (GetEntProp(e, Prop_Data, "m_iHammerID") != 0)
                {
                    kept++;
                    continue;
                }

                // 先清 glow 再删，避免客户端渲染拿到已释放对象
                L4D2_RemoveEntityGlow(e);
                RemoveEntity(e);

                killed++;
            }

            ReplyToCommand(client, "[PropsInteract] 僵尸梯子清理完成：扫描 %d 个，删除 %d 个（hammerid=0），保留 %d 个（地图/stripper 原生）。",
                total, killed, kept);

            if (killed > 0)
            {
                ReplyToCommand(client, "[PropsInteract] 建议随后重启地图或换图，让客户端重新构建渲染数据。");
            }

            return Plugin_Handled;
        }
    }

    int activeSites = 0;

    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (g_bSiteOnMap[s])
        {
            activeSites++;
        }
    }

    ReplyToCommand(client, "[PropsInteract] enable=%d glow=%d glow_range=%d glow_apply_range=%d interact_range=%.0f ladder=%d",
        g_bEnable ? 1 : 0, g_bGlowEnable ? 1 : 0, g_iGlowRange, g_iGlowApplyRange,
        g_fInteractRange, g_bLadderEnable ? 1 : 0);
    ReplyToCommand(client, "[PropsInteract] 当前地图 <%s>：数据表 %d 个站点，本图命中 %d 个，tick timer %s",
        map, g_iTotalSites, activeSites, (g_hTickTimer != null) ? "在跑" : "没跑");

    if (activeSites == 0)
    {
        ReplyToCommand(client, "[PropsInteract] 本站没有内置站点数据（属于正常，插件只对 6 张图生效）。");
        return Plugin_Handled;
    }

    for (int s = 0; s < g_iTotalSites; s++)
    {
        if (!g_bSiteOnMap[s])
        {
            continue;
        }

        int count = g_iSitePropCount[s];
        int alive = 0;

        for (int slot = 0; slot <= count; slot++)
        {
            if (ResolveSlot(s, slot) != 0)
            {
                alive++;
            }
        }

        ReplyToCommand(client, "[PropsInteract] 站点 %d（%s）：期望 %d 道具 + 1 梯子，实际存活 %d，used=%d near=%d",
            s, g_sSiteTag[s], count, alive, g_bSiteUsed[s] ? 1 : 0, g_bSiteNear[s] ? 1 : 0);

        // 逐个打印实际坐标 vs 期望坐标，位置没落对一眼就能看出来
        int start = g_iSitePropStart[s];

        for (int slot = 0; slot < count; slot++)
        {
            int ent = ResolveSlot(s, slot);

            if (ent == 0)
            {
                // 梯子外观在未交互前本来就该是空的，标清楚免得误判成故障
                if (g_bPropIsLadderVisual[start + slot] && !g_bSiteUsed[s])
                {
                    ReplyToCommand(client, "    slot %d（%s）：未交互，梯子外观尚未生成（正常）",
                        slot, g_sPropModel[start + slot]);
                }
                else
                {
                    ReplyToCommand(client, "    slot %d（%s）：实体不存在", slot, g_sPropModel[start + slot]);
                }

                continue;
            }

            float pos[3];
            GetEntPropVector(ent, Prop_Send, "m_vecOrigin", pos);

            float dx = pos[0] - g_fPropOrigin[start + slot][0];
            float dy = pos[1] - g_fPropOrigin[start + slot][1];
            float dz = pos[2] - g_fPropOrigin[start + slot][2];

            ReplyToCommand(client, "    slot %d 实体 #%d 实际(%.1f %.1f %.1f) 期望(%.1f %.1f %.1f) 偏差(%.1f %.1f %.1f)%s",
                slot, ent, pos[0], pos[1], pos[2],
                g_fPropOrigin[start + slot][0], g_fPropOrigin[start + slot][1], g_fPropOrigin[start + slot][2],
                dx, dy, dz,
                (FloatAbs(dx) > 4.0 || FloatAbs(dy) > 4.0 || FloatAbs(dz) > 4.0) ? "  <== 位置不对！" : "");
        }

        // 梯子那一格
        if (g_iLadderMode[s] != LADDER_NONE)
        {
            int lad = ResolveSlot(s, count);

            if (lad == 0)
            {
                ReplyToCommand(client, "    ladder（mode=%d brush=%s）：没找到",
                    g_iLadderMode[s], g_sLadderBrush[s]);
            }
            else
            {
                // 同时打印 origin 与世界中心：brush 梯子的 origin 常是 0 0 0，
                // 真正的位置要看世界中心，两者一起给才判断得准。
                float lorg[3], lcenter[3];
                GetEntPropVector(lad, Prop_Send, "m_vecOrigin", lorg);
                GetLadderWorldCenter(lad, lcenter);

                ReplyToCommand(client, "    ladder 实体 #%d brush=%s team=%d（0=两队可用）origin=(%.1f %.1f %.1f) 世界中心=(%.1f %.1f %.1f)",
                    lad, g_sLadderBrush[s], GetEntProp(lad, Prop_Send, "m_iTeamNum"),
                    lorg[0], lorg[1], lorg[2], lcenter[0], lcenter[1], lcenter[2]);
            }
        }
    }

    return Plugin_Handled;
}

// ----------------------------------------------------------------------------
//  工具
// ----------------------------------------------------------------------------

void LogDebug(const char[] format, any ...)
{
    if (!g_bDebug)
    {
        return;
    }

    char buffer[512];
    VFormat(buffer, sizeof(buffer), format, 2);
    LogMessage("[12v12 PropsInteract] %s", buffer);
}
