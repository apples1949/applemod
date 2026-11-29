/**
 * ============================================================================
 *  l4d2_checkpoint_teleport.sp  -  Setpoint / saferoom / rescue auto-teleport
 * ============================================================================
 *  applemod12v12 (12v12 versus) 定制插件
 *
 *  需求：
 *    在「机关集合点 / 安全屋 / 救援关」这些区域，当剩余生还者总数的 66%
 *    到齐后开始 60 秒倒计时；倒计时结束时把还没到的生还者传送进该区域，
 *    并开启对应的机关（电梯按钮 / 开关等）。
 *    —— 绝不改动安全门（safe room door）的 spawnflags / lock 状态，
 *       救援车人齐与否由游戏自己判定。
 *
 *  区域来源（全部运行时自动侦测，不硬编码地图名 / 坐标 / targetname）：
 *    1) 安全屋（关底）  : info_changelevel，找不到时退回 trigger_changelevel
 *    2) 救援关          : 终局图上 m_iEntireTeam == 2 的 trigger_multiple
 *                         （终局图为牺牲结局时自动跳过）
 *    3) 机关集合点      : 玩家按下「锁住的」func_button 时注册该按钮
 *                         （监听 func_button 的 OnUseLocked 输出，参考
 *                          alasfourom "L4D Elevator Teleport" 的做法）
 *    4) 团队触发集合点  : 非终局图上 m_iEntireTeam == 2 的 trigger_multiple
 *                         —— 即「要求整队进入才开门」的地图装置。参考插件
 *                         alasfourom "L4D Elevator Teleport" 用硬编码地图名
 *                         + targetname（c5m2_park 的 finale_decon_trigger）才
 *                         找到它，这里改成通用侦测，不写死任何地图名。
 *
 *  1.3.2（2026-11-29，服主："禁用地图中途集合点倒计时 只保留关底安全屋和救援区域的传送倒计时"）：
 *  **中途集合点彻底不再倒计时/传送**。之前倒计时对三类区域一视同仁，现在只保留两类：
 *    · 保留：AREA_SAFEROOM（关底安全屋）、AREA_RESCUE（救援区）；
 *    · 停用：AREA_CHECKPOINT（固定点表里的中途集合点，如 c1m4 电梯 / c3m1 渡轮）、
 *      AREA_MECHANISM（锁住的 func_button 机关）、AREA_TEAMTRIGGER（全员进入才开门的
 *      触发体积）。
 *
 *  实现上是一处**单一闸门**：StartCountdown() 入口用现成的 IsSafeAreaType(type) 判断，
 *  非安全区类型直接静默 return false。因为所有倒计时（每秒检测 Timer_Monitor、
 *  管理员 sm_cptele_force）都只从这一个函数启动，所以不会有漏掉的路径。
 *  闸门位置在 g_bCountingDown / g_iActiveArea / g_iSecondsLeft / g_hCountdown 全部赋值
 *  **之前** —— 这点是硬约束，否则会留下「g_bCountingDown=true 却没有 timer」的脏状态，
 *  整张图从此再也不起倒计时。
 *
 *  连带改动（避免空转与假成功）：
 *    · StartCountdown 返回值由 void 改为 bool，Timer_Monitor 只在真的起了倒计时时才
 *      break —— 否则排在前面的中途集合点人数达标会打断扫描，把后面的安全屋饿死；
 *    · Timer_Monitor 里这一 tick 直接跳过非安全区类型，不再每秒空算 RequiredCount；
 *    · sm_cptele_force 选中中途集合点时明确回「倒计时已停用」，不再假报"已开始倒计时"。
 *
 *  刻意保留、但已不可达的代码（不删，只标注）：FinishCheckpointGathered /
 *  IsCheckpointGatherComplete / HasCoreSurvivor / checkpoint 的 teleport_all 分支 /
 *  OpenAreaMechanism 里 MEchanism 与 TEAMTRIGGER 两个分支 / UnlockTriggerPartnerDoors。
 *  它们现在没有任何调用路径能到达；留着是为了万一服主要回滚，改动只在这一个闸门上。
 *
 *  中途集合点那批 cvar **全部保留**（现有 cfg 里还有 confogl_addcvar 行，删掉会变成
 *  未知 cvar 告警），只在描述里补了「【1.3.2 起】…本项当前不生效」。
 *  进入提示（l4d2_cptele_enter_notice / UpdateEnterNotices）**没有动**，它不是倒计时的一部分。
 *
 *  完全没动：安全屋/救援区的既有行为（安全门开关、ScheduleSaferoomDoorFix、
 *  rescue_force、g_bRescueReady 门控、bEscape 判断、FindLastChangelevel 选点）。
 *
 *  1.3.1（2026-11-28，服主："改成正常传到集合点"）：**传送不再跳过任何人**。
 *  原来那条「倒计时期间到过又离开的人，倒计时结束不再被传送回来」的跳过逻辑已**删除**：
 *  现在只要是存活生还者、且此刻不在集合点区域内，就一律正常传送到集合点。
 *
 *  随之的影响（都是预期内的）：
 *    · l4d2_cptele_skip_seen 退化为「仅兼容」开关，只剩给 finish_all_seen 当总闸的作用；
 *      g_bSeen[] 记账仍然保留（finish_all_seen 与详细日志要用）。
 *    · 按钮类机关（c1m1 电梯 / c4m2 升降台）现在也一定能把人补齐再开机关，
 *      不会再出现"人还在外面机关就动了"。
 *    · 中途集合点的判定口径统一成「此刻不在区域内就传」——与安全屋/救援点一致，
 *      不再有两套语义。
 *
 *  1.3.0（2026-11-28，服主："要与原版一致，cfg 也要改"）：**补齐剩余全部原版行为**。
 *  1.2.2 之前只恢复了"进入提示"与"安全屋/救援点"，中途集合点还差 6 项原版特性，现已补齐：
 *
 *   1) l4d2_cptele_checkpoint_time（默认 30）：中途集合点单独的倒计时秒数。
 *      原版里安全屋/救援点用 _time(60)、中途集合点用 _checkpoint_time(30)，
 *      之前两类共用 60。新增 AreaCountdownSeconds(type) 按类型取。
 *   2) l4d2_cptele_skip_seen（默认 1）：**1.3.1 起仅作兼容保留** —— 传送不再跳过任何人
 *      （服主要求"正常传到集合点"）。它现在只作为 finish_all_seen 的总闸。
 *      g_bSeen[] 记账 + 每秒 MarkSeenInArea 仍然保留（供 finish_all_seen 与日志使用）。
 *   3) l4d2_cptele_checkpoint_finish_all_seen（默认 1）：本次倒计时期间全员都到过
 *      该集合点时立刻结束倒计时并开机关，不再空转到 0 再播"无需传送"。
 *      判定口径是"此刻全员都在区域内"（不是"都到过"）——否则机关会在还有人
 *      在外面时被按下，把外面的人卡死。
 *   4) l4d2_cptele_checkpoint_teleport_all（默认 1）：倒计时结束时把全体存活生还者
 *      都拉到落点（解决半径判定把远处队友误判为已到、只传少数人的问题）。
 *   5) l4d2_cptele_pause_when_empty（默认 1）：中途集合点里一个存活生还者都没有时
 *      暂停倒计时（保留剩余秒数），等人进去自动继续。否则会对着空电梯倒计时，
 *      到点没有"区域内的队友"可当落点，容易落到井外摔死。
 *   6) l4d2_cptele_checkpoint_core_radius（默认 200）：半径类中途集合点起倒计时前，
 *      至少要有一名存活生还者真的贴着机关（核心半径内）。600 半径的三维球不认墙
 *      也不认楼层，会把集合点外面的走廊/上层平台都算成"已到场"。
 *      HasCoreSurvivor()；方框/触发体积类区域不受影响。
 *
 *   另：l4d2_cptele_percent 的插件默认值从 66 改回原版的 **50**。
 *   倒计时自然走满且无需传送时，收尾播报改回原版文案（FinishCountdownAllSeen）：
 *   「全员已进入安全屋，无需传送」/「全员已到达集合点，无需传送」，
 *   不再是之前的"已传送 0 名"。
 *
 *  cfg：12v12 与 8v8 的 cptele 段已按原版（f2ec1a2a 那一代）**逐行重写**，
 *  29 行 cvar 顺序与取值与原版完全一致；其后另附服主明确要求增加的 4 个开关
 *  （enter_notice / mech_teamtrigger / mech_teamtrigger_unlock / mech_skip_maps）。
 *
 *  1.2.2（2026-11-28，服主问"生还者进入安全区提示"）：**恢复「进入集合区域」提示**。
 *  1.2.0/1.2.1 完全没有这套东西（cvar 都不存在），现在按备份版原样补回：
 *    · 新增 l4d2_cptele_enter_notice（默认 1）：有生还者**进入**安全屋/救援点/集合点
 *      区域时，聊天框 + 屏幕下方居中提示「N/M 名生还者已进入X（需要 K 名触发传送）」。
 *    · 只在「上一 tick 不在 -> 这一 tick 在」那一刻播一次，不会每 tick 刷屏；
 *      同一玩家 ENTER_NOTICE_REPEAT(3 秒) 内重复进入同一区域不重复播。
 *    · **倒计时进行期间完全静音**（聊天与 HUD 两条通道都不发），但仍每秒更新
 *      「谁在区域内」的状态 —— 否则倒计时一结束会把整段期间的进入当成一次集体
 *      跳变、反而刷屏。结束/取消那一刻 SyncEnterNoticePresence 再对齐一次。
 *    · 插件自己传送进区域的人不算「走进来」（SuppressEnterNoticeForTeleport）。
 *    · 该区域本回合已触发过传送后，提示仍继续播，但文案改成「本集合点本回合已触发过传送」，
 *      不再写「需要 N 名」，免得玩家以为还要继续集合。
 *    · 逃离阶段不提示非救援区域；救援车没到位前不提示救援区域（与倒计时可见性规则一致）。
 *
 *  1.2.1（2026-11-28，服主问"安全屋传送和救援点传送还在不在"）：**恢复这两层的完整实现**。
 *  功能本身在 1.2.0 里有（侦测 + 倒计时 + 传送），但比备份版缺三块，现在补齐：
 *
 *   1) **安全屋选点**：改用 FindLastChangelevel()。1.2.0 取的是"第一个" changelevel，
 *      实测 34 张官方图里这样会挑错 —— 有 7 张图的第一个是「往回走」的回退闸门
 *      （spawnflags&2，map 指上一关 / 本图自己）。挑错会注册一个假安全屋：
 *      起无意义倒计时、把掉队者传回闸门。
 *      现在的选择顺序：终局图直接不注册（走 trigger_finale）→ 剔 spawnflags&2 →
 *      剔"目标图==本图" → m_mapName 命中下一张图 → nav 最后检查点 → 离末尾门最近 →
 *      都没有才回落并打日志。34 张官方图实测**零回落**（27 注册 / 7 终局图不注册）。
 *
 *   2) **安全门结算状态机**（这是"人被传进屋但引擎不过关"的根因修复）：
 *      过关由引擎 info_changelevel 的 CheckpointDoorOpened / CheckpointDoorClosed
 *      两个输入驱动，而正常游戏里这两次状态变化是**玩家自己**提供的（开门进屋、人齐关门）。
 *      倒计时把人生生 TeleportEntity 塞进屋，门从没被开过也没人关 ⇒ 引擎永不判定。
 *      现在传送有人落地后启动 0.25s 轮询状态机：让门经历一次开启 → 等开到位 →
 *      把掉队者补传进屋（最多 3 次）→ 关门 → 补发 CheckpointDoorClosed。
 *      只发标准 Open/Close/传送，绝不改 spawnflags / lock、不解锁不锁门、不硬换图；
 *      有 10 秒超时兜底与日志；终局图一律不做。
 *      开关：l4d2_cptele_saferoom_opendoor / _saferoom_forcedoor（默认都 1）。
 *
 *   3) **按区域类型分到齐比例**：新增 l4d2_cptele_checkpoint_percent（默认 50），
 *      只作用于中途集合点；安全屋 / 救援点仍用 l4d2_cptele_percent。
 *
 *  救援点传送本就在（AREA_RESCUE 侦测 + 救援车到位门控 + rescue_force），
 *  本轮只把它接进新的按类型比例，其余未动。
 *
 *  1.2.0（2026-11-28，服主指出"固定点数据被删了"）：**恢复原版固定传送点数据**。
 *  这是我上一轮回退到初始提交 b445a3f1 时连带删掉的，服主明确要求恢复：
 *
 *    - 恢复两张固定点数据表（数据本来就在仓库里，只是没代码读了）：
 *        configs/l4d2_cptele_presets.cfg   预设地图表（含 dest 固定传送点）
 *        configs/l4d2_cptele_legacy.cfg    原版地点表（搬自 L4D Elevator Teleport）
 *      新增 ConVar：l4d2_cptele_preset / _preset_file / _legacy / _legacy_file。
 *    - 恢复 dest 语义：命中表里写了 dest 的槽位，倒计时结束时把掉队者传送到
 *      **写死的坐标**，不再靠"站着的人 / nav 随机点"去猜。电梯井、渡轮甲板、
 *      除污室这些地方差几十 HU 就会掉进井里或卡在门外。
 *    - 恢复 square + zmin/zmax 方框判定：比半径精确，且能区分同一口井的上下层
 *      （c4m2 顶层 z 600-760 / c4m3 井底 z 100-300，XY 完全重合）。
 *    - 恢复**父实体感知**取坐标（GetEntityWorldOrigin / GetAreaCenter）：
 *      parentname 下的 m_vecOrigin 是局部坐标，直接当世界坐标用会让
 *      c1m1/c1m4/c3m1/c4m2/c4m3 五张图的区域中心塌到地图原点附近，
 *      表现为"人齐了也不倒计时、按按钮没反应"（1.3.1 已定位为当时的主因）。
 *    - 恢复固定点表的实体判定：用**距离**（实时中心 + 半径），不用
 *      L4D_IsTouchingTrigger —— 表里绑的多是 func_button，不是触发体积。
 *    - 恢复 _ignore 保留段（c6m3_port 用它把 generator_elevator_trigger 从
 *      救援区里排除）。
 *    - 新增 sm_cptele_reload：改完表不用换图；两张表的 cvar 改动也立刻重读。
 *    - sm_cptele 输出增加 来源[预设/地点表/侦测]、dest、判定中心、半径、方框 标记。
 *
 *  与 1.1.2 的机关豁免表的关系：c1m1_hotel 同时在固定点表里，所以
 *  l4d2_cptele_mech_skip_maps 也挡固定点表 —— 否则恢复数据就等于把服主刚关掉的
 *  电梯传送又打开了。想让 c1m1 恢复传送：把它从豁免表里去掉即可（数据已就绪）。
 *
 *  1.1.2（2026-11-28，服主要求）：新增 l4d2_cptele_mech_skip_maps（默认
 *  "c1m1_hotel,c2m4_barns"）。这两张图上的**机关**不再当作集合点，即：
 *    - c1m1_hotel 的电梯按钮（func_button "elevator_button"，hammerid 576256，
 *      唯一带 OnUseLocked 的按钮）不再触发集合点倒计时 / 传送；
 *    - c2m4_barns 的小终局大门触发器（trigger_multiple hammerid 2232420，
 *      entireteam=2 的 "minifinale" 整队触发）与同处的
 *      func_button "minifinale_gates_button" 也不再接管。
 *  安全屋（trigger_changelevel）与救援关判定不受影响 —— 这两张图的关底传送照常。
 *  实测依据：从 pak01_dir.vpk 解 c1m1_hotel / c2m4_barns 的 BSP 实体表，
 *  c1m1 全图只有 2 个 func_button、其中只有 elevator_button 有 OnUseLocked；
 *  c2m4 全图只有 1 个 entireteam=2 的 trigger_multiple（+ 3 个 func_button）。
 *  中途改这个 cvar 会立刻生效：本图被新加进豁免表时会摘掉已登记的机关区域并取消倒计时。
 *
 *  1.1.1（2026-11-27，服主批准）：团队触发集合点倒计时结束时，对装置周边
 *  「当前处于 locked」的 prop_door_rotating / func_door / func_door_rotating
 *  补发一次 InputUnlock（开关 l4d2_cptele_mech_teamtrigger_unlock，默认 1）。
 *  只解锁：不发 Open/Close/Toggle、不改 spawnflags / m_bForceClosed、不碰安全门。
 *  起因：c5m2_park 除污门（finale_cleanse_exit_door，spawnflags=526336、forceclosed=1）
 *  依赖地图脚本在 OnEntireTeamStartTouch 时自己解锁；用 TeleportEntity 把最后几个人
 *  送进 trigger 不一定产生 touch 事件，门会一直锁着。
 *
 *  「是否已到达」判定：
 *    - 安全屋 / 救援关 / 团队触发集合点：L4D_IsTouchingTrigger(区域实体, client)
 *      （left4dhooks 内部就是 CBaseTrigger::IsTouching，与
 *        L4D_IsInLastCheckpoint 用的是同一条路径）
 *    - 机关集合点      ：玩家到按钮原点的三维距离 <= l4d2_cptele_mech_radius
 *
 *  传送目标点：
 *    1) 优先取「已经站在区域内的存活生还者」的位置（一定可以站立）
 *    2) 否则取区域实体 / 按钮原点，用 L4D_GetNearestNavArea +
 *       L4D_FindRandomSpot 取该 nav area 上的随机点
 *    3) 都失败则退化为区域原点本身
 *    传送后统一调用 L4D_WarpToValidPositionIfStuck 兜底。全程不触碰安全门。
 *
 *  状态机：
 *    round_start(延时 3s) -> 侦测区域 -> 1s/次 监控 timer
 *      -> 某区域到达人数 >= ceil(percent% * 存活生还者数) -> 开始倒计时
 *      -> 倒计时结束 -> 传送未到者 + 开机关 -> 该区域标记为已触发
 *    同一区域每回合只会触发一次；换图 / round_start / round_end 全部重置。
 *
 *  API 运行期依赖：left4dhooks 的若干 native 在 include 里是
 *  MarkNativeAsOptional，因此 OnAllPluginsLoaded 里用 GetFeatureStatus
 *  逐个复核，关键 native 缺失时自动关掉功能并写日志，而不是崩服。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION      "1.3.2"

#define SOUND_COUNTDOWN     "buttons/blip1.wav"

#define TEAM_SURVIVOR       2
#define TEAM_INFECTED       3

#define MAX_AREAS           32          // 一张图最多同时监控的区域数
#define MONITOR_INTERVAL    1.0         // 区域监控间隔（秒）
#define INIT_DELAY          3.0         // round_start 后延迟多久侦测实体
#define CANCEL_COOLDOWN     10.0        // 倒计时被取消后，该区域的冷静期
#define INFECTED_CLEAR_RADIUS 300.0     // 清理传送点周围特感的半径
#define ENTER_NOTICE_REPEAT 3.0         // 同一玩家重复「进入」同一区域的播报抑制窗口（秒）
// 半径类区域：只有离中心这么近的队友才算"已经在集合点里"，可当传送锚点
#define ANCHOR_MAX_DIST     160.0
#define PRESET_DEFAULT_FILE "l4d2_cptele_presets.cfg"   // 预设地图表（相对 configs/）
#define LEGACY_DEFAULT_FILE "l4d2_cptele_legacy.cfg"    // 原版地点表（相对 configs/）

// ---- 1.2.1 恢复：安全屋「结算」状态机（详见 Timer_SaferoomDoorFix 注释）----
// 过关判定在引擎的 info_changelevel 里，由安全门的「开→关」两次状态变化驱动。
// 倒计时传送是把人 TeleportEntity 塞进屋，门从没被开过、也没人去关 => 引擎永不过关。
#define SAFEROOM_SETTLE_TICK        0.25    // 状态机轮询间隔（秒）
#define SAFEROOM_SETTLE_TIMEOUT     10.0    // 总超时（秒），超时留日志收尾，不无限跑
#define SAFEROOM_SETTLE_RETRY_MAX   3       // 掉队者最多补传几次（12 人挤一个体积必然有人被挤出）
#define SAFEROOM_SETTLE_RETRY_DELAY 1.0     // 第 N 次补传最早在第 N*该值 秒之后

// 安全门到 info_changelevel 体积中心的最大距离（HU）。
// 与 left4dhooks 里 L4D_GetCheckpointLast 的量级一致（DOOR_RANGE_TOLLERANCE = 2000）。
// 超了说明找到的门不是这间安全屋的 —— 宁可不开门也不能误开别处的门。
#define SAFEROOM_DOOR_MAX_DIST  2000.0

// ---------------------------------------------------------------------------
// 区域类型
// ---------------------------------------------------------------------------
enum
{
	AREA_SAFEROOM = 0,      // 关底安全屋（info_changelevel / trigger_changelevel）
	AREA_RESCUE,            // 救援关（trigger_multiple，m_iEntireTeam == 2）
	AREA_MECHANISM,         // 机关集合点（被锁住的 func_button）
	AREA_CHECKPOINT,        // 固定点表里的通用中途集合点（预设/原版地点表 type=checkpoint）
	                        // 判定用 L4D_IsTouchingTrigger（实体）或半径（坐标型），
	                        // 收尾只传送、不去 unlock+use 实体 —— 表里的实体可能是
	                        // trigger_multiple 而不是按钮（如 c5m2 的 finale_decon_trigger）
	AREA_TEAMTRIGGER        // 团队触发集合点（非终局图上 m_iEntireTeam == 2 的 trigger_multiple，
	                        // 如 c5m2_park 的 decon 门；参考 alasfourom 的做法）
};

// ---------------------------------------------------------------------------
// 区域来源（固定点数据来自哪张表）
// ---------------------------------------------------------------------------
enum
{
	SRC_AUTO = 0,           // 运行时侦测（安全屋 / 救援 / 玩家按下的按钮）
	SRC_LEGACY,             // configs/l4d2_cptele_legacy.cfg（搬自 L4D Elevator Teleport）
	SRC_PRESET              // configs/l4d2_cptele_presets.cfg（优先级最高）
};

// ---------------------------------------------------------------------------
// ConVar
// ---------------------------------------------------------------------------
ConVar g_cvEnable;
ConVar g_cvPreset;
ConVar g_cvPresetFile;
ConVar g_cvLegacy;
ConVar g_cvLegacyFile;
ConVar g_cvMaps;
ConVar g_cvMechSkipMaps;
ConVar g_cvPercent;
ConVar g_cvTime;
ConVar g_cvResetOnLeave;
ConVar g_cvSound;
ConVar g_cvChat;
ConVar g_cvEnterNotice;         // 1.2.2：有人首次进入集合区域时向全服提示
ConVar g_cvSaferoom;
ConVar g_cvSaferoomDoor;        // 安全门关闭时，传送后发 Open（1.2.1）
ConVar g_cvSaferoomForceDoor;   // 全员在屋内后关门并补发 CheckpointDoorClosed（1.2.2）
ConVar g_cvCpPercent;           // 中途集合点：到齐比例
ConVar g_cvCpTime;              // 中途集合点：倒计时秒数
ConVar g_cvCpFinishAllSeen;     // 中途集合点：全员集合完毕即结束倒计时
ConVar g_cvCpTeleportAll;       // 中途集合点：倒计时结束把全员传送到落点
ConVar g_cvPauseWhenEmpty;      // 中途集合点：区内没人时暂停倒计时
ConVar g_cvCpCoreRadius;        // 中途集合点：半径类区域起倒计时前的核心半径门槛
ConVar g_cvSkipSeen;            // [1.3.1 起仅兼容] 传送不再跳过任何人；只剩"给 finish_all_seen 当总闸"的作用
ConVar g_cvRescue;
ConVar g_cvMechanism;
ConVar g_cvMechanismUnlocked;
ConVar g_cvMechTeamTrigger;
ConVar g_cvTeamTriggerUnlock;
ConVar g_cvMechRadius;
ConVar g_cvRevive;
ConVar g_cvReleaseSi;
ConVar g_cvRemoveInfected;
ConVar g_cvRescueForce;
ConVar g_cvVerbose;

// ---------------------------------------------------------------------------
// 区域数据（用 EntRef 保存，跨帧/跨回调安全）
// ---------------------------------------------------------------------------
int   g_iAreaRef[MAX_AREAS];
int   g_iAreaType[MAX_AREAS];
bool  g_bAreaFired[MAX_AREAS];

// ---- 1.2.0 恢复：原版固定传送点数据（回退到 b445a3f1 时被一起删掉的） ----
// 固定传送点：预设表 / 原版地点表里写了 dest 的区域，倒计时结束时把掉队者
// 传送到这个**写死**的坐标，而不是运行时去猜"站着的生还者位置/nav area 随机点"。
// 这是参考插件 alasfourom "L4D Elevator Teleport" 的核心行为：电梯/渡轮/除污室
// 这些装置的落点必须精确（差几十 HU 就会掉进井里或卡在门外），不能靠 nav 随机点。
bool  g_bAreaHasDest[MAX_AREAS];
float g_vAreaDest[MAX_AREAS][3];
int   g_iAreaSource[MAX_AREAS];     // SRC_AUTO / SRC_LEGACY / SRC_PRESET

// 方框判定（square + zmin/zmax）：比"到实体中心距离 <= radius"精确得多，
// 尤其对挂在父实体（电梯/渡轮）上的按钮 —— 那种实体的 m_vecOrigin 是局部坐标。
bool  g_bAreaBox[MAX_AREAS];
float g_vAreaBox[MAX_AREAS][4];     // xmin xmax ymin ymax
float g_fAreaZMin[MAX_AREAS];
float g_fAreaZMax[MAX_AREAS];

// 坐标型区域的判定半径（预设表里只写 origin/radius、没有实体时用）
float g_fAreaRadius[MAX_AREAS];

// 本图是否命中了固定点表（命中后不再跑"动态按钮登记"，避免同一张图两个集合点打架）
bool g_bPresetHit;
bool g_bLegacyHit;

// ---- 1.2.2 恢复：生还者「进入集合区域」提示 ----
// g_bAreaPresence[i][c]   上一 tick 该生还者是否在区域 i 内（只用来抓「不在 -> 在」的跳变）
// g_fAreaEnterAt[i][c]    该玩家上次被播报「进入区域 i」的时刻（抑制边界抖动刷屏）
// g_bAreaNoticePrimed[i]  区域 i 是否已经做过第一次静默登记
bool  g_bAreaPresence[MAX_AREAS][MAXPLAYERS+1];
float g_fAreaEnterAt[MAX_AREAS][MAXPLAYERS+1];
bool  g_bAreaNoticePrimed[MAX_AREAS];

// ---- 原版「到过记账」（中途集合点专用）----
// 倒计时期间每秒记录「到过该集合点」的生还者，用于：
//   1.3.1 起：传送不再跳过任何人（所有人都正常传到集合点）；这个记账只用于 finish_all_seen 与日志
//   · checkpoint_finish_all_seen：全员集合完毕可提前结束倒计时
bool  g_bSeen[MAXPLAYERS+1];

// 保留段 _ignore 的 "rescue" 名单：终局图上 entireteam==2 的 trigger_multiple
// 不止逃生点一个时，把不该当救援区的目标名写进来（预设表 c6m3_port 就用了）。
char g_sRescueIgnore[256];
float g_vAreaPos[MAX_AREAS][3];
float g_fAreaCooldown[MAX_AREAS];
int   g_iAreaCount;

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
bool   g_bMechEnabled = true;   // l4d2_cptele_mech_skip_maps：本图是否允许「机关集合点」
bool   g_bLateLoad;
bool   g_bSacrificeFinale;
bool   g_bRescueReady;          // 救援车是否已到位（finale_vehicle_ready）

// ---- 1.2.1 恢复：安全屋结算状态机 ----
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
bool g_bNtvLastCp;              // L4D_IsPositionInLastCheckpoint（1.2.1 安全屋选点用）
bool g_bNtvDoorLast;            // L4D_GetCheckpointLast（1.2.1 找末尾安全门用）

bool g_bReady;                  // 关键 native 齐全

public Plugin myinfo =
{
	name        = "L4D2 Checkpoint Teleport",
	author      = "apples1949",
	description = "集合点/安全屋/救援关 66% 生还者到齐后倒计时，结束时传送未到者并开启机关",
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
		"1=启用「集合点/安全屋/救援关倒计时传送」插件。0=完全关闭（不侦测区域、不传送）",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvPercent = CreateConVar("l4d2_cptele_percent", "50",
		"[安全屋/救援点] 触发倒计时所需的到达比例（%）。所需人数 = 向上取整(该比例 × 当前存活生还者数)。默认 50。中途集合点请用 l4d2_cptele_checkpoint_percent",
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

	/* 1.2.2 恢复：有生还者「进入」安全屋/救援点/集合点区域时向所有玩家提示。
	 * 只在「不在 -> 在」那一刻播一次，不会每 tick 刷屏；
	 * 插件自己的传送不算「进入」；倒计时进行期间静音，结束/取消后恢复。 */
	g_cvEnterNotice = CreateConVar("l4d2_cptele_enter_notice", "1",
		"1=有生还者进入安全屋/救援点/集合点区域时，向所有玩家在聊天框和屏幕下方提示可触发传送（只在进入那一刻播报；该区域已触发过传送后仍继续提示；插件自己的传送不算进入；倒计时进行期间自动静音，结束后恢复）。0=不播报",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvSaferoom = CreateConVar("l4d2_cptele_saferoom", "1",
		"1=启用关底安全屋（info_changelevel / trigger_changelevel）的集合传送。0=不处理安全屋。注意：本插件永远不会改动安全门本身",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvRescue = CreateConVar("l4d2_cptele_rescue", "1",
		"1=启用救援关（终局图 m_iEntireTeam==2 的 trigger_multiple）的集合传送。0=不处理救援关",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvMechanism = CreateConVar("l4d2_cptele_mechanism", "1",
		"1=启用机关集合点：玩家按下「被锁住的」func_button 时把该按钮登记为集合点，比例达标后倒计时并自动解锁+按下按钮。0=不处理机关",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvMechanismUnlocked = CreateConVar("l4d2_cptele_mechanism_unlocked", "0",
		"1=额外把「未上锁」的 func_button 正常按下（OnPressed）也当作机关集合点。默认 0：避免地图上普通按钮被误登记后把全队传送。仅在确认地图池存在未上锁的必经机关按钮时才建议打开",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvMechRadius = CreateConVar("l4d2_cptele_mech_radius", "600.0",
		"机关集合点的判定半径（三维距离，单位 HU）。生还者到按钮原点的距离小于该值即视为「已到达」",
		FCVAR_NOTIFY, true, 50.0, true, 5000.0);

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
		"1=救援关倒计时结束时额外调用一次 L4D2_SendInRescueVehicle（强制叫车）。0=交给游戏自己判定（默认，推荐）",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvVerbose = CreateConVar("l4d2_cptele_verbose", "0",
		"1=在服务端控制台输出区域侦测与状态流转日志，用于进服排错。0=安静",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	// 合并自 alasfourom "L4D Elevator Teleport" 的 l4d_elevator_teleport_maps：
	// 只在列出的地图上工作。默认 all。留空或名字写错 = 本图不启用（宁可不动作，也不误传送）。
	g_cvMaps = CreateConVar("l4d2_cptele_maps", "all",
		"按地图启用：all=所有地图；否则填逗号分隔的地图名（不要空格，例如 c1m1_hotel,c3m1_plankcountry）。留空=不启用",
		FCVAR_NOTIFY);

	// 【服主要求】这几张图上的「机关集合点」不参与传送，其它功能（安全屋 / 救援）照常。
	// 起因：c1m1_hotel 的电梯按钮、c2m4_barns 的小终局大门触发器这两处机关，
	// 被当集合点接管后倒计时会强行把散在外面的生还者传送过去，与地图本身的设计冲突
	// （电梯/大门本来就要人自己走过去，传送会让后面的人错过路径与刷怪点）。
	// 现在按地图名关掉「机关这一类区域」：
	//   · func_button 的 OnUseLocked / OnPressed 不再登记为机关集合点；
	//   · m_iEntireTeam==2 的 trigger_multiple（团队触发集合点）也不再登记。
	// 安全屋（trigger_changelevel）与救援关判定不受影响。
	/* 1.2.0 恢复：固定传送点数据表（回退到 b445a3f1 时被一起删掉的那套）。
	 * 这两张表里写的就是参考插件 L4D Elevator Teleport 的硬编码数据：
	 * 地图名 -> 机关实体 + **固定传送点坐标 dest**。
	 * 没有它们，倒计时结束时只能"猜"落点（站着的生还者位置 / nav 随机点），
	 * 电梯井、渡轮甲板、除污室这些地方会传歪 —— 这正是服主指出被删掉的东西。 */
	g_cvPreset = CreateConVar("l4d2_cptele_preset", "1",
		"1=启用预设地图表 configs/l4d2_cptele_presets.cfg（含固定传送点），优先级最高。0=不读该表",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvPresetFile = CreateConVar("l4d2_cptele_preset_file", PRESET_DEFAULT_FILE,
		"预设地图表文件名（相对 configs/）。改完 sm_cptele_reload 生效",
		FCVAR_NOTIFY);

	g_cvLegacy = CreateConVar("l4d2_cptele_legacy", "1",
		"1=启用原版地点表 configs/l4d2_cptele_legacy.cfg（搬自 L4D Elevator Teleport，含固定传送点）。仅在预设没有命中本图时生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvLegacyFile = CreateConVar("l4d2_cptele_legacy_file", LEGACY_DEFAULT_FILE,
		"原版地点表文件名（相对 configs/）。改完 sm_cptele_reload 生效",
		FCVAR_NOTIFY);

	/* 1.2.1 恢复：安全门处理。这两层解决的是「人被传送进屋了，但引擎不过关」。 */
	g_cvSaferoomDoor = CreateConVar("l4d2_cptele_saferoom_opendoor", "1",
		"1=倒计时传送把生还者送进关底安全屋后，若安全门是关着的，对该门发一次标准 Open（等价玩家开门，不改 spawnflags/lock），让引擎的过关判定能起来。0=完全不碰安全门",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvSaferoomForceDoor = CreateConVar("l4d2_cptele_saferoom_forcedoor", "1",
		"1=全员都在安全屋体积内后，把门关回去并向 info_changelevel 补发一次 CheckpointDoorClosed（引擎本来靠门关闭触发换图，传送没人去关门）。0=只做 Open，不补发关门事件",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	/* ---- 中途集合点专用的一组 cvar ----------------------------------------
	 * 【1.3.2 服主要求】中途集合点的倒计时已**整体停用**（只保留关底安全屋与救援区）。
	 * 下面这些 cvar **刻意保留不删**：现有 12v12 / 8v8 的 cfg 里仍有对应的
	 * confogl_addcvar 行，删掉会变成「未知 cvar」告警。它们现在只是惰性参数，
	 * 描述里都补了一句「当前不生效」，免得服主以为改了有用。 */
	g_cvCpPercent = CreateConVar("l4d2_cptele_checkpoint_percent", "50",
		"[中途集合点] 到齐比例（%）。安全屋/救援点仍用 l4d2_cptele_percent。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 1.0, true, 100.0);

	g_cvCpTime = CreateConVar("l4d2_cptele_checkpoint_time", "30",
		"[中途集合点] 到达比例达标后的倒计时秒数，倒计时结束时传送未到达的生还者并开启机关。默认 30。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效（安全屋/救援区用 l4d2_cptele_time）",
		FCVAR_NOTIFY, true, 1.0, true, 600.0);

	g_cvCpFinishAllSeen = CreateConVar("l4d2_cptele_checkpoint_finish_all_seen", "1",
		"[中途集合点] 1=本次倒计时期间所有当前存活的生还者都到过该集合点时，立刻结束倒计时并开机关；仅在 l4d2_cptele_skip_seen 1 时生效。0=集合完毕也把倒计时走满。安全屋/救援点不受影响。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvCpTeleportAll = CreateConVar("l4d2_cptele_checkpoint_teleport_all", "1",
		"[中途集合点] 1=倒计时结束时把全体存活生还者都传送到落点（解决半径判定把远处队友误判为已到、只传少数人的问题）；0=只传判定在区域外的人。安全屋/救援点不受影响。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvPauseWhenEmpty = CreateConVar("l4d2_cptele_pause_when_empty", "1",
		"[中途集合点] 1=倒计时期间集合点内没有任何存活生还者时暂停倒计时（保留剩余秒数），等人进去后自动继续；0=不暂停。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvCpCoreRadius = CreateConVar("l4d2_cptele_checkpoint_core_radius", "200.0",
		"[中途集合点] 半径判定的集合点在起倒计时前，至少要有一名存活生还者离判定中心这么近（HU，三维距离）才算「真的到过机关旁边」。预设里用 square 方框或触发体积判定的区域不受影响。0=关闭该门槛。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 2000.0);

	g_cvSkipSeen = CreateConVar("l4d2_cptele_skip_seen", "1",
		"[1.3.1 起仅兼容] 传送已改为所有不在集合点里的存活生还者一律正常传送到集合点，本开关不再跳过任何人；只作为 l4d2_cptele_checkpoint_finish_all_seen 的总闸。【1.3.2 起】中途集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvMechSkipMaps = CreateConVar("l4d2_cptele_mech_skip_maps", "c1m1_hotel,c2m4_barns",
		"这些地图上不把「机关」当集合点（逗号分隔地图名，不带空格）。默认 c1m1_hotel,c2m4_barns（服主要求：这两处机关不触发传送）。留空=所有地图都允许机关集合点。【1.3.2 起】机关集合点倒计时已停用，本项当前不生效（该表仍会挡住固定点表里的中途集合点）",
		FCVAR_NOTIFY);

	// 合并自 alasfourom 对 c5m2_park finale_decon_trigger 的处理：
	// 非终局图上「要求整队进入才开门」的 trigger_multiple 也当作集合点。
	g_cvMechTeamTrigger = CreateConVar("l4d2_cptele_mech_teamtrigger", "1",
		"1=把非终局图上 m_iEntireTeam==2 的 trigger_multiple（如 c5m2 除污门这类「全员进入才开门」的装置）也当作机关集合点。0=不处理。【1.3.2 起】团队触发集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	// 【服主已批准】团队触发集合点（c5m2 型「全员进入才开门」）倒计时结束时，
	// 对装置周边「被锁住」的 prop_door_rotating / func_door 发一次 unlock。
	// 为什么需要：这类装置的门是 forceclosed + locked 的（c5m2 的 finale_cleanse_exit_door
	// spawnflags=526336、forceclosed=1），原版靠地图脚本在「全员进入」后自己解锁；
	// 我们用传送把最后几个人送进去，脚本的 OnEntireTeamStartTouch 有时来不及/不触发，
	// 门就一直锁着 —— 只发 unlock（不发 Open、不改 spawnflags、不碰安全门）。
	// 默认 1（服主明确允许）；不想让插件碰任何门时置 0，行为退回未合并前。
	g_cvTeamTriggerUnlock = CreateConVar("l4d2_cptele_mech_teamtrigger_unlock", "1",
		"1=团队触发集合点（c5m2 除污门这类全员进入装置）倒计时结束时，对附近被锁住的 prop_door_rotating/func_door 发一次 unlock（只解锁，不强制开门、不碰安全门）。0=不碰任何门。【1.3.2 起】团队触发集合点倒计时已停用，本项当前不生效",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	// 地图过滤支持中途改（改完立刻按新值生效）
	g_cvMaps.AddChangeHook(OnMapsCvarChanged);
	g_cvMechSkipMaps.AddChangeHook(OnMapsCvarChanged);

	// 这两张固定点表的开关/文件名一改，立刻重读（不必换图）
	g_cvPreset.AddChangeHook(OnFixedTableCvarChanged);
	g_cvPresetFile.AddChangeHook(OnFixedTableCvarChanged);
	g_cvLegacy.AddChangeHook(OnFixedTableCvarChanged);
	g_cvLegacyFile.AddChangeHook(OnFixedTableCvarChanged);

	// 这三个 cvar 都是"用的时候直接读 .BoolValue / .IntValue"，
	// 不需要 change hook（改了立刻生效）。

	CreateConVar("l4d2_cptele_version", PLUGIN_VERSION,
		"l4d2_checkpoint_teleport 版本号",
		FCVAR_NOTIFY|FCVAR_DONTRECORD);

	// 本仓库 12v12 插件的惯例：参数由模式 cfg 指定，不自动生成 cfg/sourcemod/*.cfg
	//AutoExecConfig(true, "l4d2_checkpoint_teleport");

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("round_end", Event_RoundEnd, EventHookMode_PostNoCopy);
	HookEvent("finale_vehicle_ready", Event_FinaleVehicleReady, EventHookMode_PostNoCopy);

	// 机关集合点：OnUseLocked = 按下「被锁住的」按钮，这是参考A 的主路径，
	// 也是本插件真正想要的信号：游戏本来要求全员到齐才能按，插件给
	// 部分到场的玩家一条「倒计时后自动传送 + 开机关」的路。
	HookEntityOutput("func_button", "OnUseLocked", OnButtonUseLocked);

	// OnPressed = 按钮正常按下（未上锁的机关按钮走这条）。
	// 全局 hook OnPressed 有误报风险：地图上任何普通按钮被按一下都会被
	// 登记成集合点，随后路过的人凑够比例就会把全队传过去。
	// 因此默认关闭（l4d2_cptele_mechanism_unlocked=0），只在地图池里确实
	// 存在「未上锁的必经机关按钮」时才建议打开。
	HookEntityOutput("func_button", "OnPressed", OnButtonPressedOutput);

	RegConsoleCmd("sm_cptele", Cmd_Status, "查看集合点传送插件的区域侦测状态");
	RegAdminCmd("sm_cptele_force", Cmd_Force, ADMFLAG_GENERIC,
		"强制为最后一个侦测到的区域立刻开始倒计时（测试用）");
	RegAdminCmd("sm_cptele_reload", Cmd_Reload, ADMFLAG_GENERIC,
		"重新读取固定点表（l4d2_cptele_presets.cfg / l4d2_cptele_legacy.cfg）并重算区域");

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

	// 关键：没有 IsTouchingTrigger 就无法判定安全屋 / 救援关
	g_bReady = g_bNtvTouch && g_bNtvFinalMap;

	if (!g_bReady)
	{
		LogError("[cptele] left4dhooks 关键 native 不可用 (L4D_IsTouchingTrigger=%d, L4D_IsMissionFinalMap=%d)，插件功能已停用。",
			g_bNtvTouch, g_bNtvFinalMap);
	}
	else if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] native 检查通过: touch=%d finalmap=%d nav=%d revive=%d warp=%d dom=%d release=%d rescue=%d",
			g_bNtvTouch, g_bNtvFinalMap, g_bNtvNav, g_bNtvRevive,
			g_bNtvWarp, g_bNtvDominating, g_bNtvRelease, g_bNtvRescueVehicle);
	}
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

	if (g_cvVerbose.BoolValue)
	{
		char sMap[128];
		GetCurrentMap(sMap, sizeof(sMap));
		PrintToServer("[cptele] OnMapStart: %s", sMap);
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

	// 延迟侦测：等实体与 nav 稳定（参考 safearea_teleport 的延后初始化）
	CreateTimer(INIT_DELAY, Timer_InitAreas, 0, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	ResetRound();
}

/**
 * 救援车到位。在此之前「救援关区域」不参与判定：
 * 终局战斗期间救援车触发器就在地图上，但那时候它没有任何意义，
 * 提前触发只会把正在打坦克的生还者直接传走。
 */
public void Event_FinaleVehicleReady(Event event, const char[] name, bool dontBroadcast)
{
	g_bRescueReady = true;

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 救援车已到位，救援关区域开始参与判定");
	}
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

	// 注意：监控 timer 必须无条件启动。终局救援图可能侦测不到安全屋区域，
	// 而机关集合点是玩家按按钮时才动态登记的，不能依赖 g_iAreaCount > 0。
	EnsureMonitor();

	return Plugin_Stop;
}

/**
 * 幂等地确保监控 timer 在跑。
 * Timer_InitAreas 与 OnButtonUseLocked 都会调用，保证动态登记的区域也能被监控。
 */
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
	// 只追加、不清空：机关集合点可能在 INIT_DELAY 之前就被按下登记，
	// 清空会丢掉它们。整份列表由 ResetRound() / OnMapEnd 统一重置。
	g_bSacrificeFinale = false;
	g_bPresetHit = false;
	g_bLegacyHit = false;

	// ---- 0) 固定点表（预设 > 原版地点）----------------------------------
	// 这是 1.2.0 恢复的部分：表里给的是**写死的传送点**，命中本图就以它为准。
	// 命中后不再跑下面的"动态按钮登记"，避免同一张图冒出两个互相竞争的集合点
	// （比如 c1m1 的电梯按钮既在表里、又会被 OnUseLocked 动态登记一次）。
	/* 注意与 l4d2_cptele_mech_skip_maps 的关系：
	 * 那张豁免表（默认 c1m1_hotel,c2m4_barns）是服主上一轮明确要求的
	 * "这两处机关不触发传送"。c1m1_hotel 同时也在这两张固定点表里，
	 * 所以这里也必须把它挡住 —— 否则恢复固定数据就等于把服主刚关掉的
	 * 电梯传送又打开了。
	 * 想让 c1m1 恢复传送：把 c1m1_hotel 从 l4d2_cptele_mech_skip_maps 里去掉即可
	 * （数据本身已经在表里，不需要改代码）。 */
	if (g_bMechEnabled)
	{
		if (g_cvPreset.BoolValue)
		{
			char sFile[64];

			g_cvPresetFile.GetString(sFile, sizeof(sFile));

			int n = LoadFixedTable(sFile, "cptele_presets", SRC_PRESET);

			g_bPresetHit = (n > 0);
		}

		if (!g_bPresetHit && g_cvLegacy.BoolValue)
		{
			char sFile[64];

			g_cvLegacyFile.GetString(sFile, sizeof(sFile));

			int n = LoadFixedTable(sFile, "cptele_legacy", SRC_LEGACY);

			g_bLegacyHit = (n > 0);
		}
	}
	else if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 本图在 l4d2_cptele_mech_skip_maps 里，跳过固定点表（含 dest）");
	}

	// ---- 1) 关底安全屋 --------------------------------------------------
	// 1.2.1 恢复：用 FindLastChangelevel() 挑**关底**那个 changelevel。
	// 不能只取第一个 —— 实测 31 张官方图里有 7 张的**第一个**是「往回走」的回退触发
	// （spawnflags&2，map 指上一张图 / 本图自己），取它会成为"玩家还在电梯附近就结算换图"。
	if (g_cvSaferoom.BoolValue)
	{
		int entity = FindLastChangelevel();

		if (entity != -1)
		{
			AddArea(entity, AREA_SAFEROOM);

			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 安全屋区域: entity #%d", entity);
			}
		}
		else if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 未找到关底 info_changelevel / trigger_changelevel（终局图走 trigger_finale，属正常）");
		}
	}

	// ---- 2) 救援关 ------------------------------------------------------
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

		if (g_bSacrificeFinale)
		{
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 终局图为牺牲结局，跳过救援关区域");
			}
		}
		else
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
				if (g_sRescueIgnore[0] != '\0' && IsNameInList(entity, g_sRescueIgnore))
				{
					if (g_cvVerbose.BoolValue)
					{
						char sNm[128];
						GetEntPropString(entity, Prop_Data, "m_iName", sNm, sizeof(sNm));
						PrintToServer("[cptele] 救援区忽略（_ignore）: trigger_multiple #%d [%s]", entity, sNm);
					}

					continue;
				}

				AddArea(entity, AREA_RESCUE);

				if (g_cvVerbose.BoolValue)
				{
					PrintToServer("[cptele] 救援关区域: trigger_multiple #%d", entity);
				}
			}
		}
	}

	// ---- 3) 团队触发型机关集合点 ----------------------------------------
	// 合并自 alasfourom "L4D Elevator Teleport" 对 c5m2_park 的处理：
	// 有些图的「集合点」不是按钮，而是要求全员进入才开门的 trigger_multiple
	// （m_iEntireTeam == 生还者）。参考插件靠硬编码地图名 + targetname 才找到它，
	// 这里改成通用侦测：非终局图上凡是「要求整队进入」的 trigger_multiple
	// 都视为集合点，全员到齐后交回游戏自己触发（不开门、不改门）。
	// 终局图必须排除：那里的同类触发器是救援车区域，走 AREA_RESCUE。
	if (g_cvMechanism.BoolValue && g_cvMechTeamTrigger.BoolValue && g_bMechEnabled
		&& (!g_bNtvFinalMap || !L4D_IsMissionFinalMap()))
	{
		int teamTrigger = -1;

		while ((teamTrigger = FindEntityByClassname(teamTrigger, "trigger_multiple")) != -1)
		{
			if (GetEntProp(teamTrigger, Prop_Data, "m_iEntireTeam") != TEAM_SURVIVOR)
			{
				continue;
			}

			int index = AddArea(teamTrigger, AREA_TEAMTRIGGER);

			if (index != -1 && g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 团队触发集合点 #%d: trigger_multiple #%d", index, teamTrigger);
			}
		}
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 本轮侦测到 %d 个区域", g_iAreaCount);
	}
}

/**
 * 登记一个区域。返回新区域的索引，重复或已满返回 -1。
 */
int AddArea(int entity, int type, int source = SRC_AUTO,
	const float vPos[3] = NULL_VECTOR, const float vDest[3] = NULL_VECTOR,
	bool bHasDest = false, float fRadius = 0.0)
{
	// entity <= 0 = 坐标型区域（预设表里只写了 origin / radius，不绑定实体）
	bool bCoord = (entity <= 0);

	if (!bCoord && !IsValidEntity(entity))
	{
		return -1;
	}

	if (g_iAreaCount >= MAX_AREAS)
	{
		LogError("[cptele] 区域数量超过上限 %d，忽略 entity #%d", MAX_AREAS, entity);
		return -1;
	}

	// 实体型才查重；坐标型没有实体，按坐标重复与否不拦（表里一张图一般只有一个）
	if (!bCoord)
	{
		int ref = EntIndexToEntRef(entity);

		for (int i = 0; i < g_iAreaCount; i++)
		{
			if (g_iAreaRef[i] == ref)
			{
				return -1;
			}
		}
	}

	int index = g_iAreaCount;

	g_iAreaRef[index] = bCoord ? 0 : EntIndexToEntRef(entity);
	g_iAreaType[index] = type;
	g_bAreaFired[index] = false;
	g_fAreaCooldown[index] = 0.0;
	g_iAreaSource[index] = source;

	// 固定传送点（预设表 / 原版地点表的 dest）
	g_bAreaHasDest[index] = bHasDest;

	for (int j = 0; j < 3; j++)
	{
		g_vAreaPos[index][j] = 0.0;
		g_vAreaDest[index][j] = 0.0;
	}

	if (bHasDest)
	{
		CopyVec(vDest, g_vAreaDest[index]);
	}

	// 方框 / 半径：默认清零（半径 0 = 用全局 l4d2_cptele_mech_radius）
	g_bAreaBox[index] = false;
	g_vAreaBox[index][0] = g_vAreaBox[index][1] = 0.0;
	g_vAreaBox[index][2] = g_vAreaBox[index][3] = 0.0;
	g_fAreaZMin[index] = -100000.0;
	g_fAreaZMax[index] = 100000.0;
	g_fAreaRadius[index] = (fRadius > 0.0) ? fRadius : 0.0;

	// 区域中心：坐标型直接用给的点；机关点取实体中心（其它类型不起倒计时也读不到）
	if (bCoord)
	{
		CopyVec(vPos, g_vAreaPos[index]);
	}
	else if (type == AREA_MECHANISM || type == AREA_CHECKPOINT)
	{
		GetEntityCenter(entity, g_vAreaPos[index]);
	}

	g_iAreaCount++;

	return index;
}

/**
 * 给区域套一个方框判定（square + 可选 zmin/zmax）。
 * 方框边长 < 8 HU 视为写错，忽略并退回半径判定。
 */
bool SetAreaBox(int index, float x1, float y1, float x2, float y2, bool bHasZ, float zmin, float zmax)
{
	if (index < 0 || index >= g_iAreaCount)
	{
		return false;
	}

	g_vAreaBox[index][0] = (x1 < x2) ? x1 : x2;
	g_vAreaBox[index][1] = (x1 < x2) ? x2 : x1;
	g_vAreaBox[index][2] = (y1 < y2) ? y1 : y2;
	g_vAreaBox[index][3] = (y1 < y2) ? y2 : y1;

	if (g_vAreaBox[index][1] - g_vAreaBox[index][0] < 8.0
		|| g_vAreaBox[index][3] - g_vAreaBox[index][2] < 8.0)
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 区域 #%d 的 square 太小(<8 HU)，忽略该写法，退回半径判定", index);
		}

		g_vAreaBox[index][0] = g_vAreaBox[index][1] = 0.0;
		g_vAreaBox[index][2] = g_vAreaBox[index][3] = 0.0;
		g_bAreaBox[index] = false;

		return false;
	}

	if (bHasZ)
	{
		g_fAreaZMin[index] = (zmin < zmax) ? zmin : zmax;
		g_fAreaZMax[index] = (zmin < zmax) ? zmax : zmin;
	}
	else
	{
		g_fAreaZMin[index] = -100000.0;
		g_fAreaZMax[index] = 100000.0;
	}

	g_bAreaBox[index] = true;

	return true;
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

/**
 * 按实体反查已登记的区域下标，没登记过返回 -1。
 * 用于「按钮正常被按下」时把倒计时收尾，不引入额外状态。
 */
int FindAreaByEntity(int entity)
{
	if (entity <= 0 || !IsValidEntity(entity))
	{
		return -1;
	}

	int ref = EntIndexToEntRef(entity);

	for (int i = 0; i < g_iAreaCount; i++)
	{
		if (g_iAreaRef[i] == ref)
		{
			return i;
		}
	}

	return -1;
}

// ===========================================================================
//  机关集合点：按下被锁住的 func_button
// ===========================================================================

public void OnButtonPressedOutput(const char[] output, int caller, int activator, float delay)
{
	// 按钮被「正常按下」= 全队到齐、游戏自己开了机关。
	// 合并自 alasfourom "L4D Elevator Teleport" 的 OnElevatorUnlocked：
	// 必须停掉本插件对这个按钮的倒计时，否则 60 秒后我们会再按一次
	// （电梯 / 机关被二次触发），还会把已经不需要传送的人传走。
	OnMechanismOpenedNormally(caller);

	if (!g_cvMechanismUnlocked.BoolValue)
	{
		return;
	}

	RegisterMechanism(caller, activator);
}

public void OnButtonUseLocked(const char[] output, int caller, int activator, float delay)
{
	RegisterMechanism(caller, activator);
}

void RegisterMechanism(int caller, int activator)
{
	/* g_bMechEnabled：本图是否允许「机关」当集合点。
	 * 默认在 c1m1_hotel / c2m4_barns 上为 false —— 这两个按钮不触发传送。 */
	if (!g_bMapStarted || !g_bMapEnabled || !g_bMechEnabled || !g_bReady || !g_cvEnable.BoolValue || !g_cvMechanism.BoolValue)
	{
		return;
	}

	/* 命中固定点表（预设/原版地点）的图上，机关集合点已经由表里写好，
	 * 不再接受"玩家随便按了个锁住的按钮"这种动态登记 ——
	 * 否则同一张图会出现两个集合点，而且动态那个没有固定传送点（会传歪）。 */
	if (g_bPresetHit || g_bLegacyHit)
	{
		return;
	}

	if (caller <= 0 || caller > GetMaxEntities() || !IsValidEntity(caller))
	{
		return;
	}

	char sClass[64];

	if (!GetEntityClassname(caller, sClass, sizeof(sClass)))
	{
		return;
	}

	if (!StrEqual(sClass, "func_button"))
	{
		return;
	}

	int index = AddArea(caller, AREA_MECHANISM);

	if (index == -1)
	{
		// 已经登记过（同一按钮被反复按），交给监控 timer 处理
		EnsureMonitor();
		return;
	}

	// 首次登记：保证监控 timer 在跑（本图可能一个静态区域都没侦测到）
	EnsureMonitor();

	if (g_cvVerbose.BoolValue)
	{
		float vPos[3];
		GetEntityCenter(caller, vPos);
		PrintToServer("[cptele] 注册机关集合点 #%d (func_button #%d @ %.0f %.0f %.0f)",
			index, caller, vPos[0], vPos[1], vPos[2]);
	}

	if (g_cvChat.BoolValue && activator > 0 && activator <= MaxClients && IsClientInGame(activator))
	{
		/* 【1.3.2】机关集合点不再倒计时，这里不能再对玩家说「N 秒倒计时」。 */
		PrintToChatAll("\x05[集合点]\x01 机关按钮已被按下（机关集合点倒计时已停用，本按钮不会触发传送）。");
	}
}

/**
 * 机关被「正常开启」时收尾（func_button 的 OnPressed）。
 *
 * 合并自 alasfourom "L4D Elevator Teleport" 的 OnElevatorUnlocked：
 * 全队到齐后游戏会把按钮放开、正常按下，此时本插件对这个集合点的任务已经
 * 结束 —— 停掉倒计时（否则到时我们还会 unlock+use 一次，电梯/门被二次触发，
 * 顺便把不该动的人传走），并标记该集合点本回合不再接管。
 * 没登记过的按钮（地图上的普通按钮）直接忽略。
 */
void OnMechanismOpenedNormally(int entity)
{
	if (!g_bMapStarted || !g_bMapEnabled || !g_bMechEnabled || !g_cvEnable.BoolValue || !g_cvMechanism.BoolValue)
	{
		return;
	}

	int index = FindAreaByEntity(entity);

	if (index == -1 || g_iAreaType[index] != AREA_MECHANISM)
	{
		return;
	}

	bool bWasCounting = (g_bCountingDown && g_iActiveArea == index);

	if (bWasCounting)
	{
		CancelCountdown(index);

		// 这里在倒计时 timer 之外，必须显式删掉定时器
		delete g_hCountdown;
		g_hCountdown = null;
	}

	// 机关已由游戏正常开启，本回合不再接管这个集合点
	g_bAreaFired[index] = true;

	if (bWasCounting)
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 机关已被正常开启，取消传送倒计时。");
		}

		PrintHintTextToAll("机关已开启，倒计时取消");
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 机关 #%d 正常开启（倒计时中=%d），本回合不再处理", index, bWasCounting);
	}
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

	// 1.2.2：进入提示**必须在倒计时期间也每秒跑**（那时静默不播报，
	// 但仍要更新「谁在区域内」的状态）—— 否则倒计时一结束就会把整段期间的
	// 进入当成一次集体跳变、一次性刷屏。
	bool bEscapeNotice = g_bNtvEscape && L4D_IsFinaleEscapeInProgress();

	UpdateEnterNotices(bEscapeNotice);

	// 倒计时期间由倒计时 timer 负责起倒计时，这里不重复判
	if (g_bCountingDown)
	{
		return Plugin_Continue;
	}

	// 已经在逃离阶段：安全屋 / 机关集合点没必要再集合。
	// 但救援关正是「逃离阶段车辆到位后」才需要把掉队的传过去，
	// 所以这一条只对非救援区域生效（在下面的循环里逐区域判断）。
	bool bEscape = g_bNtvEscape && L4D_IsFinaleEscapeInProgress();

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

		/* 坐标型区域（固定点表里只写 origin/radius 的槽位，如 c6m3 的
		 * cp_generator_lift）没有实体，GetAreaEntity() 恒为 -1 ——
		 * 不能因此跳过，否则这类区域永远不起倒计时。 */
		if (g_iAreaRef[i] != 0 && GetAreaEntity(i) == -1)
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

		// 1.2.1：到齐比例按区域类型取（安全屋/救援点 vs 中途集合点）
		int need = RequiredCount(total, g_iAreaType[i]);

		// 团队触发体：全员已经在里面 = 游戏自己会开门，不需要也不该再倒计时。
		// 对应 alasfourom 的 OnEntireTeamStartTouch -> "Activated"。
		if (g_iAreaType[i] == AREA_TEAMTRIGGER && reached >= total)
		{
			g_bAreaFired[i] = true;

			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 团队触发集合点 #%d 全员已到齐，交给游戏自己开", i);
			}

			continue;
		}

		/* 【1.3.2 服主要求】只保留关底安全屋 / 救援区的倒计时。
		 * 中途集合点（AREA_CHECKPOINT / AREA_MECHANISM / AREA_TEAMTRIGGER）本 tick
		 * 直接跳过，不再参与比例判定。为什么不只靠 StartCountdown 里的闸门：
		 * 那处闸门每个 tick 都会被命中一次，verbose 一开就是每秒一行的刷屏，
		 * 而且白白算 RequiredCount / 首播文案的路径。真正的**权威闸门仍然在
		 * StartCountdown 里**（管理员 sm_cptele_force 等其它入口都靠它兜底），
		 * 这里只是「不再去找不该倒计时的区域」。
		 *
		 * 上面 AREA_TEAMTRIGGER「全员到齐交给游戏自己开」那段特意保留在跳过之前：
		 * 它不依赖倒计时，语义是「游戏自己会开门，我们别插手」，仍然成立。 */
		if (!IsSafeAreaType(g_iAreaType[i]))
		{
			continue;
		}

		if (reached >= need)
		{
			/* 原版 checkpoint_core_radius 门槛：半径判定的中途集合点，
			 * 比例达标之后还必须至少有 1 人真的贴着机关（核心半径内），
			 * 否则本 tick 不起倒计时（方框/触发体积类区域不受影响）。
			 * 存在的理由：600 半径的三维球不认墙也不认楼层，会把集合点外面的
			 * 走廊、上层平台都算成"已到场"，导致人还没到机关就起倒计时。 */
			if (!HasCoreSurvivor(i))
			{
				continue;
			}

			/* 【1.3.2】StartCountdown 现在返回「是否真的起了倒计时」。中途集合点会被
			 * 闸门静默拒绝，此时**不能** break —— 否则排在前面的中途集合点一旦
			 * 人数达标就会打断本 tick 的扫描，排在它后面的安全屋/救援区就再也轮不到
			 * 起倒计时（表现为「关底不倒计时了」这种最难查的连带 bug）。 */
			if (StartCountdown(i, reached, total, need))
			{
				break;
			}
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

	int type = g_iAreaType[index];

	/* 【1.3.2 服主要求】闸门：**只允许关底安全屋（AREA_SAFEROOM）与救援区
	 * （AREA_RESCUE）起倒计时**。地图中途的集合点 —— 固定点表里的
	 * AREA_CHECKPOINT、机关按钮 AREA_MECHANISM、团队触发体积 AREA_TEAMTRIGGER
	 * —— 一律静默返回，不再倒计时，因此也不会再传送。
	 *
	 * 为什么放在这个入口而不是逐个改调用点：StartCountdown 是**唯一**的倒计时
	 * 起点（每秒检测 Timer_Monitor、管理员 sm_cptele_force 都走它），改这一处
	 * 就没有漏掉的路径。
	 *
	 * 硬约束：必须在 g_bCountingDown / g_iActiveArea / g_iSecondsLeft / 首播文案 /
	 * g_hCountdown 之前返回。否则会留下「g_bCountingDown=true 但没有任何 timer」
	 * 的脏状态 —— 整张图从此再也不起倒计时（Timer_Monitor 会一直以为在倒计时中）。 */
	if (!IsSafeAreaType(type))
	{
		if (g_cvVerbose.BoolValue)
		{
			char sGateType[32];

			GetAreaTypeName(type, sGateType, sizeof(sGateType));

			PrintToServer("[cptele] 区域 #%d（%s）属于中途集合点类型，倒计时已停用，不起倒计时",
				index, sGateType);
		}

		return false;
	}

	int seconds = AreaCountdownSeconds(type);

	if (seconds <= 0)
	{
		return false;
	}

	g_bCountingDown = true;
	g_iActiveArea = index;
	g_iSecondsLeft = seconds;

	/* 「到过」记账重置（与原版一致）：
	 *   · 中途集合点**不清零** —— 倒计时开始前就已经走过集合点的人同样算到过，
	 *     否则他们会在倒计时结束时被传送回集合点（正是要修的 bug）；
	 *   · 安全屋 / 救援点**必须清零** —— 那两类在 round_start 时全员可能都站在
	 *     里面，不清零会让「全员已到过」立刻成立、功能等于被废掉。 */
	if (IsSafeAreaType(type))
	{
		ClearSeenFlags();
	}

	MarkSeenInArea(index);

	char sTypeName[32];
	char sHint[192];

	GetAreaTypeName(type, sTypeName, sizeof(sTypeName));

	if (IsSafeAreaType(type))
	{
		// ---- A 组文案：安全屋 / 救援点 ----
		// 拆成两条：第一条只写"已进入/需要几名"，第二条只写倒计时信息
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
				reached, total, sTypeName, need);
			PrintToChatAll("\x05[集合点]\x01 %d 秒后把未进入%s的生还者传送进来。", seconds, sTypeName);
		}

		Format(sHint, sizeof(sHint), "%d 秒后把未进入%s的生还者传送进来", seconds, sTypeName);
	}
	else
	{
		// ---- B 组文案：地图中途集合点 ----
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
				reached, total, sTypeName, need);
			PrintToChatAll("\x05[集合点]\x01 %d 秒后传送未到集合点的生还者并开启机关。", seconds);
		}

		Format(sHint, sizeof(sHint), "%d 秒后传送未到集合点的生还者", seconds);
	}

	PrintHintTextToAll("%s", sHint);

	if (g_cvSound.BoolValue)
	{
		EmitCountdownSound();
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 区域 #%d 开始倒计时 (reached=%d total=%d need=%d type=%d)",
			index, reached, total, need, g_iAreaType[index]);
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

	/* 每秒刷新「到过」记账：供 checkpoint_finish_all_seen（提前结束）与日志使用。
	 * 1.3.1 起传送不再跳过任何人，所以这份记账不参与"要不要传"的判定。
	 * 安全屋/救援点不用这套（它们只看"此刻在不在"）。 */
	MarkSeenInArea(index);

	/* 全员集合完毕 -> 立刻结束倒计时并开机关（只对中途集合点生效）。
	 * 必须在递减之前判：此时全员确实都在区域内，机关不会抢在到齐之前动作。 */
	if (IsCheckpointGatherComplete(index, g_iAreaType[index]))
	{
		FinishCheckpointGathered(index, g_iAreaType[index]);
		g_hCountdown = null;
		return Plugin_Stop;
	}

	// 掉回比例以下的处理策略
	if (g_cvResetOnLeave.BoolValue)
	{
		int total = CountAliveSurvivors();
		int need = RequiredCount(total, g_iAreaType[index]);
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

	/* 中途集合点里一个存活生还者都没有 -> 暂停倒计时（不递减），等人进去再继续。
	 * 为什么需要（玩家反馈 c4m2）：否则会对着空电梯倒计时，到点后没有"区域内的
	 * 队友"可当落点，只能传到区域中心/nav 点 → 容易落到电梯井外摔死。 */
	if (g_iAreaType[index] == AREA_CHECKPOINT && g_cvPauseWhenEmpty.BoolValue
		&& CountArrivedSurvivors(index) <= 0)
	{
		char sPauseName[32];

		GetAreaTypeName(g_iAreaType[index], sPauseName, sizeof(sPauseName));
		PrintHintTextToAll("%s暂时没有生还者到场，倒计时已暂停（剩余 %d 秒）", sPauseName, g_iSecondsLeft);

		return Plugin_Continue;
	}

	// 先递减再判断，保证总时长精确等于该类型的倒计时 cvar 秒数，
	// 且不会与 StartCountdown 里那次首播重复播报同一个秒数
	g_iSecondsLeft--;

	if (g_iSecondsLeft <= 0)
	{
		FinishCountdown(index);
		g_hCountdown = null;
		return Plugin_Stop;
	}

	char sCdName[32];
	char sCdHint[192];

	GetAreaTypeName(g_iAreaType[index], sCdName, sizeof(sCdName));

	if (IsSafeAreaType(g_iAreaType[index]))
	{
		Format(sCdHint, sizeof(sCdHint), "%d 秒后把未进入%s的生还者传送进来", g_iSecondsLeft, sCdName);
	}
	else
	{
		Format(sCdHint, sizeof(sCdHint), "%d 秒后传送未到集合点的生还者", g_iSecondsLeft);
	}

	PrintHintTextToAll("%s", sCdHint);

	if (g_cvSound.BoolValue)
	{
		EmitCountdownSound();
	}

	return Plugin_Continue;
}

/**
 * 中途集合点「全员集合完毕」的收尾（与原版一致）：结束倒计时，按设置决定要不要
 * 先把所有人拉到落点，再开机关。
 *
 * 与 FinishCountdown 的区别：这里已经确定「全员都在区域内」，不需要走那一整轮
 * 「逐人算在不在区域 / 到过没到过」的判定；文案也不同（用户能一眼看出是集合完毕
 * 主动收的，不是倒计时走满）。
 */
void FinishCheckpointGathered(int index, int type)
{
	g_bCountingDown = false;
	g_iSecondsLeft = 0;
	g_iActiveArea = -1;
	g_bAreaFired[index] = true;

	SyncEnterNoticePresence(index);

	/* 半径判定会把离机关几百单位的队友也算成"已在集合点"，于是可能在人还没真到齐时
	 * 就开机关。开启全员传送时，先把所有人都拉到落点，再开机关。 */
	if (type == AREA_CHECKPOINT && g_cvCpTeleportAll.BoolValue)
	{
		float vDest[3];

		if (GetCheckpointPoint(index, vDest))
		{
			TeleportStragglersToArea(index, vDest, true);
		}
	}

	OpenAreaMechanism(index, type);

	char sMsg[192];

	if (g_cvChat.BoolValue)
	{
		PrintToChatAll("\x05[集合点]\x01 全员已集合完毕，集合传送倒计时结束，无需传送。");
	}

	Format(sMsg, sizeof(sMsg), "全员已集合完毕，传送倒计时结束");
	PrintHintTextToAll("%s", sMsg);

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 区域 #%d 全员集合完毕，倒计时提前结束 (type=%d source=%d 到过=%d 存活=%d)",
			index, type, g_iAreaSource[index], CountSeenSurvivors(), CountAliveSurvivors());
	}
}

void CancelCountdown(int index)
{
	g_bCountingDown = false;
	g_iSecondsLeft = 0;
	g_iActiveArea = -1;

	if (index >= 0 && index < g_iAreaCount)
	{
		g_fAreaCooldown[index] = GetGameTime() + CANCEL_COOLDOWN;

		// 1.2.2：倒计时期间提示是静默的，这里按此刻真实情况对齐一次，
		// 免得恢复播报后的第一条 tick 把整段期间的进入当成集体跳变补播。
		SyncEnterNoticePresence(index);
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 倒计时取消 (区域 #%d)", index);
	}
}

void FinishCountdown(int index)
{
	g_bCountingDown = false;
	g_iSecondsLeft = 0;
	g_iActiveArea = -1;
	g_bAreaFired[index] = true;

	/* 1.2.2：倒计时期间进入提示是静默的。这里**先**按此刻真实情况对齐一次，
	 * 再开始传送 —— 传送进区域的那些人随后由 SuppressEnterNoticeForTeleport 逐个登记。
	 * 两边配合的结果：倒计时结束这一刻不会冒出"集体进入"的假提示。 */
	SyncEnterNoticePresence(index);

	int type = g_iAreaType[index];

	float vDest[3];

	/* 中途集合点开启 checkpoint_teleport_all 时，落点也改走 GetCheckpointPoint：
	 * 优先落在"确实站在集合点里的队友"身上，避免预设点/区域中心把人丢到井外。 */
	bool bForceAll = (type == AREA_CHECKPOINT && g_cvCpTeleportAll.BoolValue);
	bool bHasDest = bForceAll ? GetCheckpointPoint(index, vDest) : GetAreaDestination(index, vDest);
	int moved = 0;

	if (bHasDest)
	{
		/* 【1.3.1】所有不在集合点里的存活生还者一律正常传送到集合点，
		 * 不再因为"倒计时期间到过又离开"而跳过任何人。 */
		moved = TeleportStragglersToArea(index, vDest, bForceAll);
	}

	// ---- 开机关（与安全屋/救援点无关的那几类）--------------------------
	OpenAreaMechanism(index, type);

	// ---- 救援点 / 安全屋：依赖"这次到底传没传人" ----------------------
	if (type == AREA_RESCUE && g_cvRescueForce.BoolValue && g_bNtvRescueVehicle)
	{
		// 默认关闭：救援车人齐由游戏自己触发
		L4D2_SendInRescueVehicle();
	}
	else if (type == AREA_SAFEROOM)
	{
		/* 1.2.1：安全屋不做"硬换图"，但要给引擎补上它需要的「门开关两次状态变化」。
		 * 只在这次倒计时**真的传送了人**时才启动（moved > 0）；
		 * 只发标准 Open/Close/传送输入，不改 spawnflags / lock、不解锁不锁门。 */
		if (moved > 0)
		{
			ScheduleSaferoomDoorFix(index);
		}
		else if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋 #%d：本次倒计时没有传送任何人，跳过关门/补发事件", index);
		}
	}

	if (g_cvRemoveInfected.BoolValue && bHasDest)
	{
		RemoveInfectedAround(vDest);
	}

	/* 收尾播报（与原版一致）：
	 *   · moved > 0：报实际传送人数；
	 *   · moved == 0：走 FinishCountdownAllSeen —— 报「全员已进入/已到齐，无需传送」。
	 * 不能对 moved == 0 也硬报「已传送 0 名」，那是玩家看到会困惑的文案。 */
	if (moved > 0)
	{
		char sDoneName[32];
		char sDoneMsg[192];

		GetAreaTypeName(type, sDoneName, sizeof(sDoneName));

		if (IsSafeAreaType(type))
		{
			if (g_cvChat.BoolValue)
			{
				PrintToChatAll("\x05[集合点]\x01 倒计时结束，已把 %d 名生还者传送到%s。", moved, sDoneName);
			}

			Format(sDoneMsg, sizeof(sDoneMsg), "已把 %d 名生还者传送到%s", moved, sDoneName);
		}
		else
		{
			if (g_cvChat.BoolValue)
			{
				PrintToChatAll("\x05[集合点]\x01 倒计时结束，已把 %d 名生还者传送到集合点。", moved);
			}

			Format(sDoneMsg, sizeof(sDoneMsg), "已把 %d 名生还者传送到集合点", moved);
		}

		PrintHintTextToAll("%s", sDoneMsg);
	}
	else
	{
		FinishCountdownAllSeen(index);
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 区域 #%d 完成 (type=%d moved=%d dest=%d)", index, type, moved, bHasDest);
	}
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

/**
 * 倒计时结束时要开的机关 / 要碰的门。
 *
 * 只处理"机关类"（AREA_MECHANISM / AREA_CHECKPOINT / AREA_TEAMTRIGGER）；
 * 安全屋与救援点分别由 FinishCountdown 自己处理（它们依赖"这次到底传没传人"）。
 *
 * 只对「按钮类」实体做 unlock+use：就算管理员把门写进预设，这里也不会去动
 * 任何门（尤其是安全门）的 lock 状态。与 alasfourom "L4D Elevator Teleport" 一致：
 * 先解锁再按下。
 */
void OpenAreaMechanism(int index, int type)
{
	if (type == AREA_MECHANISM)
	{
		int entity = GetAreaEntity(index);

		if (entity != -1)
		{
			// 与 alasfourom "L4D Elevator Teleport" 一致：先解锁再按下
			AcceptEntityInput(entity, "unlock");
			AcceptEntityInput(entity, "use");
		}
	}
	else if (type == AREA_CHECKPOINT)
	{
		/* 固定点表里的通用集合点。按**实体类名**决定要不要替玩家操作：
		 *   · func_button（c4m2 的 button_callelevator 这类"呼叫电梯"按钮）
		 *     -> unlock + use，等于替玩家把车厢叫上来（与参考插件一致）；
		 *   · 其它（c5m2 的 finale_decon_trigger 是 trigger_multiple）
		 *     -> 什么都不碰，只负责把掉队者传到 dest。
		 * 不能一刀切"都不碰"，否则 c4m2 那种必须按按钮才会动的机关不会被触发；
		 * 也不能一刀切"都按"，否则会去 use 一个 trigger_multiple（无意义，
		 * 甚至可能重复触发地图脚本）。 */
		int entity = GetAreaEntity(index);

		if (entity != -1)
		{
			char sClass[64];

			GetEntityClassname(entity, sClass, sizeof(sClass));

			// 按钮类（func_button / func_rot_button / prop_button）才替玩家按
			if (HasButtonMechanism(index, type))
			{
				AcceptEntityInput(entity, "unlock");
				AcceptEntityInput(entity, "use");

				if (g_cvVerbose.BoolValue)
				{
					PrintToServer("[cptele] 固定点集合点 #%d 收尾：已 unlock+use 按钮 #%d", index, entity);
				}
			}
			else if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 固定点集合点 #%d 收尾：只传送，不碰 %s #%d", index, sClass, entity);
			}
		}
		else if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 固定点集合点 #%d 收尾：坐标型区域，只传送", index);
		}
	}
	else if (type == AREA_TEAMTRIGGER)
	{
		// 团队触发集合点（c5m2 除污门这类「全员进入才开门」的装置）：
		// 正常情况下游戏在地图脚本里对 OnEntireTeamStartTouch 自己开门，我们什么都不用做。
		// 但被传送进来的队伍有时会赶在脚本判定之前/之后，门仍是 locked+forceclosed，
		// 表现为「人都进去了门不开」。按服主批准（l4d2_cptele_mech_teamtrigger_unlock=1）
		// 只在必要时补一次 unlock：只发 unlock，不发 Open/Close、不改 spawnflags、不碰安全门。
		if (g_cvTeamTriggerUnlock.BoolValue)
		{
			UnlockTriggerPartnerDoors(index);
		}
	}
}

/**
 * 「无人需要传送」的收尾播报（倒计时自然走满时全员都在区域内 / 全员都到过）。
 *
 * 只作为 FinishCountdown 在 moved == 0 时的播报收尾 —— 不结束倒计时、
 * 不改 g_bAreaFired、不动机关与安全门（那些统一由 FinishCountdown 处理，
 * 这里再按一次机关会让按钮重复触发）。
 */
void FinishCountdownAllSeen(int index)
{
	if (index < 0 || index >= g_iAreaCount)
	{
		return;
	}

	int type = g_iAreaType[index];

	char sName[32];
	char sMsg[192];

	GetAreaTypeName(type, sName, sizeof(sName));

	if (IsSafeAreaType(type))
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 倒计时结束，全员已进入%s，无需传送。", sName);
		}

		Format(sMsg, sizeof(sMsg), "全员已进入%s，无需传送", sName);
	}
	else
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 倒计时结束，全员已到达集合点，无需传送。");
		}

		Format(sMsg, sizeof(sMsg), "全员已到达集合点，无需传送");
	}

	PrintHintTextToAll("%s", sMsg);

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 区域 #%d 全员到齐（倒计时自然结束，无需传送）(type=%d 此刻在区域内=%d 存活=%d)",
			index, type, CountArrivedSurvivors(index), CountAliveSurvivors());
	}
}

/**
 * 把仍在区域外的存活生还者传送到 vDest（与原版同名的核心传送函数）。
 *
 * 【1.3.1 行为变更】不再区分"到过没到过"：**所有不在集合点里的存活生还者
 * 一律正常传送到集合点**。原来那个"倒计时期间到过又离开的人不再拉回来"
 * （l4d2_cptele_skip_seen）的跳过分支已删除 —— 服主要求"正常传到集合点"。
 *
 * @param index     区域索引
 * @param vDest     落点（调用方已拿到）
 * @param bForceAll true = 连已经在区域里的人也一并拉到落点（按钮类机关的安全兜底）
 * @return 实际传送人数
 */
int TeleportStragglersToArea(int index, const float vDest[3], bool bForceAll = false)
{
	// 固定传送点 / 全员传送要"每人一份抖动"：12 个人同时落地挤一个坐标会互相挤出去
	bool bFixedDest = g_bAreaHasDest[index];
	int moved = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsAliveSurvivor(i))
		{
			continue;
		}

		if (!bForceAll && IsClientInArea(i, index))
		{
			continue;
		}

		float vClientDest[3];

		CopyVec(vDest, vClientDest);

		if (bFixedDest || bForceAll)
		{
			vClientDest[0] += GetRandomFloat(-24.0, 24.0);
			vClientDest[1] += GetRandomFloat(-24.0, 24.0);
		}

		TeleportSurvivor(i, vClientDest);

		// 插件自己传进来的人不算「走进来」，避免紧跟倒计时结束提示再刷一条
		SuppressEnterNoticeForTeleport(index, i);
		moved++;
	}

	return moved;
}

/** 按钮类实体（机关集合点真正"按得下去"的那些）。 */
stock bool IsButtonClass(const char[] sClass)
{
	return StrEqual(sClass, "func_button", false)
	    || StrEqual(sClass, "func_rot_button", false)
	    || StrEqual(sClass, "prop_button", false);
}

/**
 * 本区域的机关是不是「插件按下按钮」那种（电梯 / 升降台）。
 * 这种机关一动作，留在区域外的生还者就再也进不来了，所以传送口径要更严：
 * 必须把所有人拉进来再谈开机关，不用再考虑"到过就不拉回来"。
 */
bool HasButtonMechanism(int index, int type)
{
	if (type != AREA_CHECKPOINT)
	{
		return false;
	}

	int entity = GetAreaEntity(index);

	if (entity == -1)
	{
		return false;
	}

	char sClass[64];

	return GetEntityClassname(entity, sClass, sizeof(sClass)) && IsButtonClass(sClass);
}

/**
 * 取一个"确实站在集合点里"的生还者坐标当传送锚点（挂边/倒地的人不算）。
 * @param bStrict 半径类区域要求离中心 ANCHOR_MAX_DIST 以内
 */
bool GetSurvivorAnchor(int index, float vDest[3], bool bStrict = true)
{
	int candidates[MAXPLAYERS];
	int count = 0;
	float vCenter[3];
	bool bRadius = (g_fAreaRadius[index] > 0.0);

	if (bRadius)
	{
		GetAreaCenter(index, vCenter);
	}

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsAliveSurvivor(i) || !IsClientInArea(i, index))
		{
			continue;
		}

		if (bRadius && bStrict)
		{
			float vOrigin[3];

			GetClientAbsOrigin(i, vOrigin);

			if (GetVectorDistance(vOrigin, vCenter) > ANCHOR_MAX_DIST)
			{
				continue;
			}
		}

		// 挂边 / 倒地的人不能当锚点：传过去也是半空中
		if (GetEntProp(i, Prop_Send, "m_isIncapacitated", 1) != 0
			|| GetEntProp(i, Prop_Send, "m_isHangingFromLedge", 1) != 0)
		{
			continue;
		}

		candidates[count++] = i;
	}

	if (count <= 0)
	{
		return false;
	}

	int pick = candidates[GetRandomInt(0, count - 1)];

	GetClientAbsOrigin(pick, vDest);
	vDest[0] += GetRandomFloat(-24.0, 24.0);
	vDest[1] += GetRandomFloat(-24.0, 24.0);

	return true;
}

/**
 * 中途集合点的落点，优先按"人站得住的地方"取（与原版一致）：
 *   1) 贴在判定中心附近的队友位置（不会把人丢到井外/悬崖下）；
 *   2) 任意一个在区域内的队友位置；
 *   3) 预设固定传送点；
 *   4) 区域中心 -> nav 随机点；
 *   5) 兜底区域中心。
 */
bool GetCheckpointPoint(int index, float vDest[3])
{
	if (GetSurvivorAnchor(index, vDest, true))
	{
		return true;
	}

	if (GetSurvivorAnchor(index, vDest, false))
	{
		return true;
	}

	if (g_bAreaHasDest[index])
	{
		CopyVec(g_vAreaDest[index], vDest);

		return true;
	}

	float vOrigin[3];

	GetAreaCenter(index, vOrigin);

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

	CopyVec(vOrigin, vDest);

	return true;
}

/** 安全屋 / 救援点 = true；中途集合点 / 机关点 / 团队触发 = false。 */
stock bool IsSafeAreaType(int type)
{
	return type == AREA_SAFEROOM || type == AREA_RESCUE;
}

/** 按区域类型取倒计时秒数：安全屋/救援点用 l4d2_cptele_time，其余用 checkpoint_time。 */
stock int AreaCountdownSeconds(int type)
{
	return IsSafeAreaType(type) ? g_cvTime.IntValue : g_cvCpTime.IntValue;
}

/** 清空「到过」记账（新一轮安全屋/救援点倒计时开始时用）。 */
void ClearSeenFlags()
{
	for (int i = 1; i <= MaxClients; i++)
	{
		g_bSeen[i] = false;
	}
}

/** 本次倒计时期间「到过」该集合点的存活生还者数。 */
int CountSeenSurvivors()
{
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_bSeen[i] && IsAliveSurvivor(i))
		{
			count++;
		}
	}

	return count;
}

/** 记录此刻在区域内的存活生还者为「已到过」。 */
void MarkSeenInArea(int index)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_bSeen[i] || !IsAliveSurvivor(i))
		{
			continue;
		}

		if (IsClientInArea(i, index))
		{
			g_bSeen[i] = true;
		}
	}
}

/**
 * 半径类的中途集合点，是否已有生还者「真的贴着机关」。
 *
 * 为什么需要（玩家反馈 c1m1「人还没走到电梯集合点，倒计时就开始了」）：
 *   半径判定是三维球体，不认墙也不认楼层。c1m1 的原版地点表条目只写了
 *   func_button + targetname，没写 radius，于是退化成 mech_radius 600 ——
 *   一个以轿厢面板为中心、半径 600 的球，把电梯厅外的走廊、放枪的房间、
 *   井旁上层窗台全圈了进来。12 人局 50% 只要 6 人正好在那片区域
 *   （捡枪、等电梯、打架的常态）比例就达标，倒计时于是没进轿厢就开始跑。
 *
 * 本函数给最后一道门槛：比例达标之后，还必须至少有 1 名存活生还者
 * 落在核心半径（checkpoint_core_radius，默认 200 HU）内。
 *   · 方框区域（g_bAreaBox）：方框本身精确，直接放行；
 *   · 触发体积区域（无半径）：IsTouchingTrigger 本来就精确，放行；
 *   · 纯半径区域：要求有人真的贴着判定中心。
 */
bool HasCoreSurvivor(int index)
{
	// 只约束中途集合点；安全屋/救援点语义一个字不动
	if (g_iAreaType[index] != AREA_CHECKPOINT)
	{
		return true;
	}

	// 方框 / 触发体积类判定本身精确，不需要这道门槛
	if (g_bAreaBox[index] || g_fAreaRadius[index] <= 0.0)
	{
		return true;
	}

	float fCore = g_cvCpCoreRadius.FloatValue;

	if (fCore <= 0.0)
	{
		return true;
	}

	// 核心半径不允许超过判定半径本身（写错了也不至于把整片区域都算核心）
	float fArea = g_fAreaRadius[index] > 0.0 ? g_fAreaRadius[index] : g_cvMechRadius.FloatValue;

	if (fCore > fArea)
	{
		fCore = fArea;
	}

	float vCenter[3];

	GetAreaCenter(index, vCenter);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsAliveSurvivor(i))
		{
			continue;
		}

		float vClient[3];

		GetClientAbsOrigin(i, vClient);

		if (GetVectorDistance(vClient, vCenter) <= fCore)
		{
			return true;
		}
	}

	return false;
}

/**
 * 中途集合点「全员集合完毕」判定。
 *
 * 判定口径 = 此刻**所有当前存活的生还者都在该区域内**（不是"本次倒计时期间
 * 都到过"）。为什么必须是"此刻在场"：g_bSeen 记的是历史上到过的人，
 * 第 5 秒路过集合点半径、随后跑到前面去的人也算 —— 那样会让机关在还有一半人
 * 在外面的时候就被按下，把外面的人卡死。
 * 决定「不需要传送」，不能当作「机关可以开了」的判据。
 *
 * 三条硬约束：
 *   1) 只对中途集合点生效；安全屋/救援点必须保持"走满再结算"；
 *   2) finish_all_seen = 0 时完全走旧行为；
 *   3) skip_seen = 0 时不生效（本开关仍作为它的总闸）。
 */
bool IsCheckpointGatherComplete(int index, int type)
{
	if (index < 0 || index >= g_iAreaCount)
	{
		return false;
	}

	if (type != AREA_CHECKPOINT)
	{
		return false;
	}

	if (!g_cvCpFinishAllSeen.BoolValue || !g_cvSkipSeen.BoolValue)
	{
		return false;
	}

	int total = CountAliveSurvivors();

	if (total <= 0)
	{
		return false;
	}

	return CountArrivedSurvivors(index) >= total;
}

/** 区域类型的中文名（进入提示与 sm_cptele 输出共用，避免两处文案不一致）。 */
stock void GetAreaTypeName(int type, char[] sName, int iLen)
{
	switch (type)
	{
		case AREA_SAFEROOM:    strcopy(sName, iLen, "安全屋");
		case AREA_RESCUE:      strcopy(sName, iLen, "救援点");
		case AREA_MECHANISM:   strcopy(sName, iLen, "机关点");
		case AREA_CHECKPOINT:  strcopy(sName, iLen, "集合点");
		case AREA_TEAMTRIGGER: strcopy(sName, iLen, "团队触发点");
		default:               strcopy(sName, iLen, "未知");
	}
}

/** 区域实体是否还活着（坐标型区域没有实体，恒为 true）。 */
bool IsAreaAlive(int index)
{
	if (g_iAreaRef[index] == 0)
	{
		return true;
	}

	return GetAreaEntity(index) != -1;
}

/** 播报「有生还者进入集合区域」：聊天框 + 屏幕下方居中提示。 */
void AnnounceAreaEnter(int index, int reached, int total)
{
	int type = g_iAreaType[index];
	int need = RequiredCount(total, type);

	char sName[32];
	char sMsg[192];

	GetAreaTypeName(type, sName, sizeof(sName));

	/* 【1.3.2】中途集合点已不再倒计时/传送，所以「（需要 N 名触发传送）」对它们
	 * 就是一句假话。进入提示本身**照常播**（服主明确要求不要停用它，它跟倒计时
	 * 是两回事），只是文案改成如实说明。安全屋 / 救援区保持原样，一个字不动。
	 *
	 * 这一段必须放在下面 bFired 判断**之前**：AREA_MECHANISM 的 g_bAreaFired 还会被
	 * OnMechanismOpenedNormally 置 true（游戏自己把机关开了，与倒计时无关），
	 * 若先走 bFired 分支就会对玩家说「本回合已触发过传送」—— 现在根本没有传送了。 */
	if (!IsSafeAreaType(type))
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（中途集合点倒计时已停用，不会触发传送）",
				reached, total, sName);
		}

		Format(sMsg, sizeof(sMsg), "[集合点] %d/%d 名生还者已进入%s（中途集合点倒计时已停用）",
			reached, total, sName);

		PrintHintTextToAll("%s", sMsg);

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 进入提示（中途集合点，倒计时已停用）：区域 #%d (type=%d) reached=%d total=%d",
				index, type, reached, total);
		}

		return;
	}

	/* 本区域本回合已触发过传送：进入提示照常播，但文案不能再写"（需要 %d 名触发传送）"
	 * —— 这个区域本回合不会再触发倒计时，写"需要 N 名"会让玩家以为还要继续集合。 */
	bool bFired = g_bAreaFired[index];

	if (bFired)
	{
		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（本集合点本回合已触发过传送）",
				reached, total, sName);
		}

		Format(sMsg, sizeof(sMsg), "[集合点] %d/%d 名生还者已进入%s（本集合点本回合已触发过传送）",
			reached, total, sName);

		PrintHintTextToAll("%s", sMsg);

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 进入提示（已触发过传送）：区域 #%d (type=%d) reached=%d total=%d",
				index, type, reached, total);
		}

		return;
	}

	if (g_cvChat.BoolValue)
	{
		PrintToChatAll("\x05[集合点]\x01 %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
			reached, total, sName, need);
	}

	Format(sMsg, sizeof(sMsg), "[集合点] %d/%d 名生还者已进入%s（需要 %d 名触发传送）",
		reached, total, sName, need);

	PrintHintTextToAll("%s", sMsg);

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 进入提示：区域 #%d (type=%d) reached=%d total=%d need=%d",
			index, type, reached, total, need);
	}
}

/**
 * 每秒检查各区域的「进入」跳变并播报。由 Timer_Monitor 调用。
 *
 * 关键规则（都与「提示不该刷屏、也不该说谎」有关）：
 *   1) 只在「上一 tick 不在 -> 这一 tick 在」那一刻播一次；
 *   2) **倒计时期间完全静音**，但仍每秒更新 g_bAreaPresence ——
 *      「静默但不丢状态」是硬约束：跳过更新会让倒计时结束时把整段期间的进入
 *      当成一次集体跳变、反而刷屏；
 *   3) 区域第一次参与判定时只静默登记（那一刻已在场的人不是"走进来"）；
 *   4) 逃离阶段不提示非救援区域；救援车没到位前不提示救援区域；
 *   5) 同一玩家在 ENTER_NOTICE_REPEAT 秒内重复进入同一区域不重复播报。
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
		// 只有「区域实体已经消失」才静默。已触发过传送的区域照常播报
		// （否则一旦触发过，本回合剩下时间里再走进来就再也不提示了）。
		bool bQuiet = g_bCountingDown || !IsAreaAlive(i);

		if (!bQuiet)
		{
			// 与 Timer_Monitor 的可见性规则保持一致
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

			// 这一刻是「不在 -> 在」的跳变 = 一次进入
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
 * 玩家之后自己走进来仍然照常播报 —— 这里只是「这一次不算走进来」，不是永久闩锁。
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
 *
 * 用于倒计时结束 / 取消的那一刻：倒计时期间 UpdateEnterNotices 是静默的
 * （只更新 presence 不播报），若期间有人跨过边界走进来、或插件自己传了人进来，
 * 结束后的第一条 tick 很容易把整段期间的进入当成一次跳变补播出去。这里先对齐。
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

/**
 * 按区域类型取到齐比例：安全屋 / 救援点用 l4d2_cptele_percent，
 * 中途集合点（含固定点表里的 checkpoint）用 l4d2_cptele_checkpoint_percent。
 */
stock int AreaPercentValue(int type)
{
	if (type == AREA_SAFEROOM || type == AREA_RESCUE)
	{
		return g_cvPercent.IntValue;
	}

	return (g_cvCpPercent != null) ? g_cvCpPercent.IntValue : g_cvPercent.IntValue;
}

int RequiredCount(int total, int type = AREA_CHECKPOINT)
{
	if (total <= 0)
	{
		return 1;
	}

	int need = RoundToCeil(float(AreaPercentValue(type)) / 100.0 * float(total));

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
	float vClient[3];
	GetClientAbsOrigin(client, vClient);

	/* ---- 方框判定（square + zmin/zmax）---------------------------------
	 * 1.2.0 恢复。比"到实体中心距离 <= radius"精确得多，尤其对挂在父实体
	 * （电梯轿厢 / 渡轮）上的按钮：那种实体的 m_vecOrigin 是相对父级的局部
	 * 坐标，直接当世界坐标用会把区域算到地图原点附近。
	 * c1m1 的轿厢会下行到 z≈1216，所以还要靠 zmin/zmax 只认顶层站位层。 */
	if (g_bAreaBox[index])
	{
		if (vClient[0] < g_vAreaBox[index][0] || vClient[0] > g_vAreaBox[index][1]
			|| vClient[1] < g_vAreaBox[index][2] || vClient[1] > g_vAreaBox[index][3]
			|| vClient[2] < g_fAreaZMin[index] || vClient[2] > g_fAreaZMax[index])
		{
			return false;
		}

		return true;
	}

	float fRadius = (g_fAreaRadius[index] > 0.0) ? g_fAreaRadius[index] : g_cvMechRadius.FloatValue;

	// 坐标型区域（预设里只写 origin/radius，没有实体）
	if (g_iAreaRef[index] == 0)
	{
		return GetVectorDistance(vClient, g_vAreaPos[index]) <= fRadius;
	}

	if (g_iAreaType[index] == AREA_MECHANISM || g_iAreaType[index] == AREA_CHECKPOINT)
	{
		/* 固定点表 / 机关点：**用距离判定**，不能用 L4D_IsTouchingTrigger。
		 * 表里绑的实体多半是 func_button —— 那不是触发体积，
		 * IsTouchingTrigger 对它的 CBaseTrigger 判定永远是 false，
		 * 于是"人齐了也不倒计时"。中心实时算（父实体感知 + 跟着电梯移动）。 */
		float vCenter[3];

		GetAreaCenter(index, vCenter);

		return GetVectorDistance(vClient, vCenter) <= fRadius;
	}

	int entity = GetAreaEntity(index);

	if (entity == -1 || !g_bNtvTouch)
	{
		return false;
	}

	return L4D_IsTouchingTrigger(entity, client);
}

// ===========================================================================
//  传送
// ===========================================================================

bool GetAreaDestination(int index, float vDest[3])
{
	/* ---- 0) 固定传送点（预设表 / 原版地点表的 dest）---------------------
	 * 这是 1.2.0 恢复的数据。优先级最高：电梯井、渡轮甲板、除污室这些地方的
	 * 落点必须精确，nav 随机点差几十 HU 就会掉进井里或卡在门外。
	 * 与参考插件 L4D Elevator Teleport 一致（那边是写死 vPos 后整队传送）。 */
	if (g_bAreaHasDest[index])
	{
		CopyVec(g_vAreaDest[index], vDest);

		return true;
	}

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

	// ---- 2) 区域原点 -> 最近 nav area 的随机点 ---------------------------
	float vOrigin[3];

	if (g_iAreaType[index] == AREA_MECHANISM || g_iAreaType[index] == AREA_CHECKPOINT || g_iAreaRef[index] == 0)
	{
		// 实时中心（父实体感知 + 跟随移动的电梯），不要用回合开始时的快照
		GetAreaCenter(index, vOrigin);
	}
	else
	{
		int entity = GetAreaEntity(index);

		if (entity == -1)
		{
			return false;
		}

		GetEntityCenter(entity, vOrigin);
	}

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
//  指令 / 工具
// ===========================================================================

/**
 * 团队触发集合点倒计时结束后：给装置周边「被锁住」的门补一次 unlock。
 *
 * 背景（服主已批准，2026-11-27）：
 *   c5m2_park 的除污门（finale_decon_trigger，trigger_multiple + entireteam=2）由地图脚本
 *   在「全员进入」时自己解锁 finale_cleanse_exit_door；我们用传送把最后几个人送进去时，
 *   脚本的 OnEntireTeamStartTouch 有时不触发（人被 TeleportEntity 送进去，不一定产生 touch 事件），
 *   门就一直 locked + forceclosed —— 表现为「人都进去了门不开」。
 *
 * 这里做的只有一件事：对范围内的 prop_door_rotating / func_door 发 InputUnlock。
 * 明确不做：不发 Open/Close/Toggle、不改 spawnflags/m_bForceClosed、不碰安全门（安全门不属于
 * 这两类且必须由游戏自己判定）。门是否打开仍由地图脚本/玩家决定。
 *
 * 半径沿用机关集合点判定用的 l4d2_cptele_mech_radius（默认 600 HU），对门这种大体积实体够用。
 */
void UnlockTriggerPartnerDoors(int index)
{
	int trigger = GetAreaEntity(index);

	if (trigger == -1)
	{
		return;
	}

	float vTriggerPos[3];
	GetEntityCenter(trigger, vTriggerPos);

	// 团队触发体自己可能带 "unlock" 目标（c5m2 的触发器本身不发 unlock，靠 relay），
	// 这里先按"附近的门"逐个体判断，避免依赖具体地图的 relay 名字。
	int unlocked = 0;
	int maxEntities = GetMaxEntities();

	for (int i = MaxClients + 1; i < maxEntities; i++)
	{
		if (!IsValidEntity(i))
		{
			continue;
		}

		char sClass[64];
		GetEntityClassname(i, sClass, sizeof(sClass));

		if (!StrEqual(sClass, "prop_door_rotating", false)
			&& !StrEqual(sClass, "func_door", false)
			&& !StrEqual(sClass, "func_door_rotating", false))
		{
			continue;
		}

		float vDoorPos[3];
		GetEntityCenter(i, vDoorPos);

		if (GetVectorDistance(vDoorPos, vTriggerPos) > g_cvMechRadius.FloatValue)
		{
			continue;
		}

		// **硬底线：绝不解锁安全门**。L4D2 安全屋的门模型是 models/props_doors/checkpoint_door_*.mdl
		// （已核对地图实体 dump：c1m1_hotel / c1m4_atrium / c3m1 / c4m2 的关卡门都是这个模型）。
		// 安全门是否开、何时开必须由游戏自己判定（人在屋里/机关触发），插件一旦替它解锁，
		// 会把「人齐才开门」的语义彻底破坏。这里按模型名挡掉，不依赖地图名或 targetname。
		char sModel[128];
		GetEntPropString(i, Prop_Data, "m_ModelName", sModel, sizeof(sModel));

		if (StrContains(sModel, "checkpoint_door", false) != -1)
		{
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 跳过安全门 #%d(%s)：%s（安全门永不代解锁）", i, sClass, sModel);
			}

			continue;
		}

		// 只给"当前确实是 locked"的门发 unlock：没锁的门解锁会播解锁音，
		// 而且会改掉地图原本的状态，没必要。
		if (!GetEntProp(i, Prop_Data, "m_bLocked"))
		{
			continue;
		}

		AcceptEntityInput(i, "unlock");
		unlocked++;

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 团队触发集合点 #%d 附近的门 #%d(%s) 已解锁（原为 locked）", index, i, sClass);
		}
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 团队触发集合点 #%d 解锁完成：%d 扇门", index, unlocked);
	}
}

public Action Cmd_Status(int client, int args)
{
	char sType[16];
	int total = CountAliveSurvivors();
	int need = RequiredCount(total, AREA_SAFEROOM);

	char sMap[128];
	GetCurrentMap(sMap, sizeof(sMap));
	ReplyToCommand(client, "[cptele] 地图=%s 地图过滤=%s", sMap, g_bMapEnabled ? "启用" : "停用");

	ReplyToCommand(client, "[cptele] enable=%d ready=%d 区域数=%d 存活生还者=%d 需要到达=%d%%(%d名) 倒计时=%d秒",
		g_cvEnable.BoolValue, g_bReady, g_iAreaCount, total,
		g_cvPercent.IntValue, need, g_cvTime.IntValue);

	for (int i = 0; i < g_iAreaCount; i++)
	{
		GetAreaTypeName(g_iAreaType[i], sType, sizeof(sType));

		// 固定传送点/来源也让管理员看得到：确认"数据表真的读进来了"
		char sSrc[16];
		char sDest[80];

		switch (g_iAreaSource[i])
		{
			case SRC_PRESET: strcopy(sSrc, sizeof(sSrc), "预设");
			case SRC_LEGACY: strcopy(sSrc, sizeof(sSrc), "地点表");
			default:         strcopy(sSrc, sizeof(sSrc), "侦测");
		}

		if (g_bAreaHasDest[i])
		{
			FormatEx(sDest, sizeof(sDest), " dest=%.0f %.0f %.0f",
				g_vAreaDest[i][0], g_vAreaDest[i][1], g_vAreaDest[i][2]);
		}
		else
		{
			sDest[0] = '\0';
		}

		// 判定中心也打出来：同"中心塌到局部坐标"这类问题一眼可辨
		float vCenter[3];
		GetAreaCenter(i, vCenter);

		char sBox[24];
		FormatEx(sBox, sizeof(sBox), "%s", g_bAreaBox[i] ? " 方框" : "");

		ReplyToCommand(client, "  #%d %s[%s] ent=%d 中心=%.0f %.0f %.0f 半径=%.0f%s%s 已到达=%d 已触发=%d",
			i, sType, sSrc, GetAreaEntity(i),
			vCenter[0], vCenter[1], vCenter[2],
			(g_fAreaRadius[i] > 0.0) ? g_fAreaRadius[i] : g_cvMechRadius.FloatValue,
			sBox, sDest, CountArrivedSurvivors(i), g_bAreaFired[i]);
	}

	// 固定点表命中情况：确认两张 cfg 有没有读到
	ReplyToCommand(client, "  固定点表: 预设=%s 原版地点=%s (l4d2_cptele_preset=%d legacy=%d)",
		g_bPresetHit ? "命中" : "未命中", g_bLegacyHit ? "命中" : "未命中",
		g_cvPreset.BoolValue, g_cvLegacy.BoolValue);

	if (g_bCountingDown)
	{
		ReplyToCommand(client, "  倒计时进行中：区域 #%d，剩余 %d 秒", g_iActiveArea, g_iSecondsLeft);
	}

	/* 机关豁免状态：让管理员一眼看出"本图机关不参与"是配置生效，不是插件坏了。 */
	if (!g_bMechEnabled)
	{
		char sSkip[512];

		g_cvMechSkipMaps.GetString(sSkip, sizeof(sSkip));
		ReplyToCommand(client, "  机关集合点：本图已按 l4d2_cptele_mech_skip_maps 停用（%s）—— 安全屋/救援不受影响", sSkip);
	}

	/* 【1.3.2】把「哪些区域还会倒计时」直接写出来，避免管理员看着上面那一长串
	 * 已登记区域（含中途集合点）误以为它们仍在工作。 */
	ReplyToCommand(client, "  【1.3.2】倒计时只对 安全屋 / 救援点 生效；中途集合点（集合点/机关点/团队触发点）已停用，不会倒计时也不会传送");

	return Plugin_Handled;
}

/**
 * sm_cptele_reload：改完固定点表不用换图。
 * 清空区域 -> 重新按表 + 运行时侦测建一遍。
 */
public Action Cmd_Reload(int client, int args)
{
	if (!g_bMapStarted)
	{
		ReplyToCommand(client, "[cptele] 地图还没开始，稍后再试");
		return Plugin_Handled;
	}

	// 正在倒计时就先收掉，避免倒计时指向即将被清掉的区域
	if (g_bCountingDown)
	{
		CancelCountdown(g_iActiveArea);

		delete g_hCountdown;
		g_hCountdown = null;
	}

	ResetRound();
	DetectAreas();
	EnsureMonitor();

	int iPreset = 0;
	int iLegacy = 0;

	for (int i = 0; i < g_iAreaCount; i++)
	{
		if (g_iAreaSource[i] == SRC_PRESET)
			iPreset++;
		else if (g_iAreaSource[i] == SRC_LEGACY)
			iLegacy++;
	}

	ReplyToCommand(client, "[cptele] 已重新读取：区域数=%d（预设=%d 地点表=%d）预设表%s 地点表%s",
		g_iAreaCount, iPreset, iLegacy,
		g_bPresetHit ? "命中本图" : "未命中", g_bLegacyHit ? "命中本图" : "未命中");

	return Plugin_Handled;
}

public Action Cmd_Force(int client, int args)
{
	if (!g_bReady)
	{
		ReplyToCommand(client, "[cptele] 插件未就绪（left4dhooks native 缺失）");
		return Plugin_Handled;
	}

	if (!g_cvEnable.BoolValue)
	{
		ReplyToCommand(client, "[cptele] 插件总开关已关闭（l4d2_cptele_enable 0）");
		return Plugin_Handled;
	}

	if (!g_bMapEnabled)
	{
		ReplyToCommand(client, "[cptele] 当前地图不在 l4d2_cptele_maps 里，本图不工作");
		return Plugin_Handled;
	}

	if (g_iAreaCount == 0)
	{
		ReplyToCommand(client, "[cptele] 还没有侦测到任何区域");
		return Plugin_Handled;
	}

	if (g_bCountingDown)
	{
		ReplyToCommand(client, "[cptele] 已经在倒计时中（区域 #%d，剩余 %d 秒），忽略",
			g_iActiveArea, g_iSecondsLeft);
		return Plugin_Handled;
	}

	// 可用 sm_cptele_force <区域序号> 指定区域；省略时取最后一个
	int index = g_iAreaCount - 1;

	if (args >= 1)
	{
		index = GetCmdArgInt(1);

		if (index < 0 || index >= g_iAreaCount)
		{
			ReplyToCommand(client, "[cptele] 区域序号越界，有效范围 0..%d", g_iAreaCount - 1);
			return Plugin_Handled;
		}
	}
	else
	{
		/* 【1.3.2】省略参数时原来取「最后一个区域」。命中固定点表的图上，最后登记的
		 * 往往就是中途集合点，于是这条测试命令会 100% 落到一个已停用的区域上。
		 * 改成「倒着找第一个还会倒计时的类型」，让这条命令仍然测得到东西。 */
		index = -1;

		for (int i = g_iAreaCount - 1; i >= 0; i--)
		{
			if (IsSafeAreaType(g_iAreaType[i]))
			{
				index = i;
				break;
			}
		}

		if (index == -1)
		{
			ReplyToCommand(client, "[cptele] 本图没有关底安全屋 / 救援区（只有中途集合点，而它们已停用倒计时）");
			ReplyToCommand(client, "[cptele] 可用 sm_cptele 查看区域列表；中途集合点不会再倒计时或传送");
			return Plugin_Handled;
		}
	}

	int total = CountAliveSurvivors();
	int need = RequiredCount(total, g_iAreaType[index]);

	/* 【1.3.2】中途集合点已不再倒计时。这里必须先判类型再回复，
	 * 否则会对管理员报「已强制开始倒计时」，而实际上什么都没发生（假成功）。 */
	if (!IsSafeAreaType(g_iAreaType[index]))
	{
		char sForceType[32];

		GetAreaTypeName(g_iAreaType[index], sForceType, sizeof(sForceType));

		ReplyToCommand(client, "[cptele] 区域 #%d（%s）属于中途集合点，倒计时已停用，未做任何操作",
			index, sForceType);
		ReplyToCommand(client, "[cptele] 现在只有关底安全屋 / 救援区会倒计时传送");
		return Plugin_Handled;
	}

	if (!StartCountdown(index, CountArrivedSurvivors(index), total, need))
	{
		/* 正常不会走到这里：安全屋/救援区的 l4d2_cptele_time 最小值被 cvar 限成 1.0，
		 * 唯一可能的是 g_bCountingDown 在本函数前面那次判断之后被并发改掉。
		 * 兜底只回一句实话，不假报成功。 */
		ReplyToCommand(client, "[cptele] 区域 #%d 未能开始倒计时（已有其它倒计时在跑，或倒计时秒数无效）", index);
		return Plugin_Handled;
	}

	ReplyToCommand(client, "[cptele] 已强制对区域 #%d 开始倒计时", index);

	return Plugin_Handled;
}

stock bool NtvAvailable(const char[] name)
{
	return GetFeatureStatus(FeatureType_Native, name) == FeatureStatus_Available;
}

/**
 * 播放倒计时提示音。
 *
 * 逐个客户端调用 EmitSoundToClient，而不是 EmitSoundToAll(…, SOUND_FROM_PLAYER …)：
 * SOUND_FROM_PLAYER(-2) 语义是「以接收者自身为发声实体」，只有单客户端调用时
 * 才能被正确解析；一次性传给多个客户端时 -2 不是合法实体索引，表现为听不到声。
 * 参考A / 参考B 也都是逐客户端播放的。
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
/* ===========================================================================
 *  固定点表解析工具（1.2.0 从被回退掉的那版原样搬回）
 *  · NextNumberToken："x y z" / "x,y,z" 逐个数取出
 *  · ParseVec / ParseSquare / ParseFloatToken：三种字段格式
 *  · FindEntityByClassTargetName：按 classname(+targetname) 找实体
 * =========================================================================== */

stock bool NextNumberToken(const char[] sBuf, int &iPos, float &fValue)
{
	int iLen = strlen(sBuf);
	int i = iPos;

	while (i < iLen && (sBuf[i] == ' ' || sBuf[i] == '\t' || sBuf[i] == ','))
	{
		i++;
	}

	if (i >= iLen)
	{
		iPos = i;
		return false;
	}

	int iStart = i;

	while (i < iLen && sBuf[i] != ' ' && sBuf[i] != '\t' && sBuf[i] != ',')
	{
		i++;
	}

	char sNum[48];
	int n = i - iStart;

	if (n >= sizeof(sNum))
	{
		n = sizeof(sNum) - 1;
	}

	for (int k = 0; k < n; k++)
	{
		sNum[k] = sBuf[iStart + k];
	}

	sNum[n] = '\0';
	fValue = StringToFloat(sNum);
	iPos = i;

	return true;
}

/** 解析 "x y z"（也接受 "x,y,z"）。 */
stock bool ParseVec(const char[] sValue, float vOut[3])
{
	int iPos = 0;

	for (int i = 0; i < 3; i++)
	{
		if (!NextNumberToken(sValue, iPos, vOut[i]))
		{
			return false;
		}
	}

	return true;
}

/** 解析 "x1 y1 x2 y2"（spit_block_square 那四个数，顺序随意）。 */
stock bool ParseSquare(const char[] sValue, float vOut[4])
{
	int iPos = 0;

	for (int i = 0; i < 4; i++)
	{
		if (!NextNumberToken(sValue, iPos, vOut[i]))
		{
			return false;
		}
	}

	return true;
}

stock bool ParseFloatToken(const char[] sValue, float &fOut)
{
	char sTrim[64];

	strcopy(sTrim, sizeof(sTrim), sValue);
	TrimString(sTrim);

	if (sTrim[0] == '\0' || (sTrim[0] != '-' && sTrim[0] != '+' && (sTrim[0] < '0' || sTrim[0] > '9')))
	{
		return false;
	}

	fOut = StringToFloat(sTrim);

	return true;
}

/**
 * 按 classname（+ 可选 targetname）找实体；targetname 为空返回该类第一个。
 */
stock int FindEntityByClassTargetName(const char[] sClass, const char[] sTarget)
{
	if (sClass[0] == '\0')
	{
		return -1;
	}

	char sName[128];
	int entity = -1;

	while ((entity = FindEntityByClassname(entity, sClass)) != -1)
	{
		if (sTarget[0] == '\0')
		{
			return entity;
		}

		sName[0] = '\0';

		if (!GetEntPropString(entity, Prop_Data, "m_iName", sName, sizeof(sName)))
		{
			continue;
		}

		if (StrEqual(sName, sTarget, false))
		{
			return entity;
		}
	}

	return -1;
}

/* ===========================================================================
 *  固定点表读取（l4d2_cptele_presets.cfg / l4d2_cptele_legacy.cfg）
 *
 *  优先级：预设表 > 原版地点表 > 运行时侦测。
 *  两张表用同一个槽位解析器 LoadConfigSlot()，只是根节点不同、来源标记不同。
 *  文件不存在 = 正常情况（静默回落），不报错。
 *
 *  一个槽位支持的键：
 *    type        saferoom | rescue | checkpoint    （默认 checkpoint）
 *    origin      "x y z"   坐标型区域中心（给了就不找实体）
 *    radius      判定半径；不写就用 l4d2_cptele_mech_radius
 *    square      "x1 y1 x2 y2"  方框判定（比半径精确，优先）
 *    zmin/zmax   方框的高度区间（与 square 配套）
 *    classname   实体类名（默认 func_button）
 *    targetname  实体 targetname（可空）
 *    dest        "x y z"  倒计时结束时的**固定传送点**（本插件这次恢复的核心）
 * =========================================================================== */

/**
 * 把一张表里的某个槽位登记成区域。
 * 返回 PRESET_SLOT_NONE(0) / _OTHER(1) / _CHECKPOINT(2)。
 */
int LoadConfigSlot(KeyValues kv, const char[] sMap, const char[] sSlot, int source)
{
	char sType[32];
	kv.GetString("type", sType, sizeof(sType), "checkpoint");

	int type = AREA_SAFEROOM;

	if (StrEqual(sType, "rescue", false))
	{
		type = AREA_RESCUE;
	}
	else if (StrEqual(sType, "checkpoint", false))
	{
		// 注意：不是 AREA_MECHANISM。表里的实体可能是 trigger_multiple
		// （c5m2 的 finale_decon_trigger），走触碰判定才对；
		// 而且收尾不该对这个实体去 unlock+use。
		type = AREA_CHECKPOINT;
	}

	// ---- square + zmin/zmax（可选）----
	char sSquare[128];
	float vBox[4];
	bool bHasBox = false;

	kv.GetString("square", sSquare, sizeof(sSquare), "");

	if (sSquare[0] != '\0')
	{
		if (ParseSquare(sSquare, vBox))
		{
			bHasBox = true;
		}
		else if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] %s/%s 的 square \"%s\" 解析失败，退回半径判定", sMap, sSlot, sSquare);
		}
	}

	bool bHasZ = false;
	float fZMin = 0.0;
	float fZMax = 0.0;
	char sZBuf[64];

	kv.GetString("zmin", sZBuf, sizeof(sZBuf), "");

	if (sZBuf[0] != '\0' && ParseFloatToken(sZBuf, fZMin))
	{
		kv.GetString("zmax", sZBuf, sizeof(sZBuf), "");

		if (sZBuf[0] != '\0' && ParseFloatToken(sZBuf, fZMax))
		{
			bHasZ = true;
		}
	}

	float fRadius = kv.GetFloat("radius", 0.0);

	// ---- dest：固定传送点（这次恢复的核心数据）----
	char sDest[128];
	float vDest[3];
	bool bHasDest = false;

	kv.GetString("dest", sDest, sizeof(sDest), "");

	if (sDest[0] != '\0')
	{
		bHasDest = ParseVec(sDest, vDest);

		if (!bHasDest && g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] %s/%s 的 dest \"%s\" 解析失败，忽略该传送点", sMap, sSlot, sDest);
		}
	}

	// ---- 1) 坐标写法：给了 origin 就不找实体 ----
	char sOrigin[128];
	float vPos[3];

	kv.GetString("origin", sOrigin, sizeof(sOrigin), "");

	if (sOrigin[0] != '\0')
	{
		if (!ParseVec(sOrigin, vPos))
		{
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] %s/%s 的 origin \"%s\" 解析失败，跳过该区域", sMap, sSlot, sOrigin);
			}

			return 0;
		}

		int iNew = AddArea(0, type, source, vPos, vDest, bHasDest, fRadius);

		if (iNew == -1)
		{
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] %s/%s 未登记(坐标无效或区域已满)", sMap, sSlot);
			}

			return 0;
		}

		if (bHasBox)
		{
			SetAreaBox(iNew, vBox[0], vBox[1], vBox[2], vBox[3], bHasZ, fZMin, fZMax);
		}

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 坐标区域 %s/%s: %.0f %.0f %.0f 半径 %.0f%s",
				sMap, sSlot, vPos[0], vPos[1], vPos[2], fRadius,
				bHasDest ? " (含固定传送点)" : "");
		}

		return (type == AREA_CHECKPOINT || type == AREA_MECHANISM) ? 2 : 1;
	}

	// ---- 2) 实体写法：classname + targetname ----
	char sClass[64];
	char sTarget[128];

	kv.GetString("classname", sClass, sizeof(sClass), "func_button");
	kv.GetString("targetname", sTarget, sizeof(sTarget), "");

	int entity = FindEntityByClassTargetName(sClass, sTarget);

	if (entity == -1)
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] %s/%s 找不到实体 %s[%s]，跳过", sMap, sSlot, sClass, sTarget);
		}

		return 0;
	}

	int iEnt = AddArea(entity, type, source, NULL_VECTOR, vDest, bHasDest, fRadius);

	if (iEnt == -1)
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] %s/%s 未登记(重复或区域已满)", sMap, sSlot);
		}

		return 0;
	}

	if (bHasBox)
	{
		SetAreaBox(iEnt, vBox[0], vBox[1], vBox[2], vBox[3], bHasZ, fZMin, fZMax);
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 实体区域 %s/%s: %s[%s] #%d%s%s",
			sMap, sSlot, sClass, sTarget, entity,
			bHasBox ? " (方框判定)" : "",
			bHasDest ? " (含固定传送点)" : "");
	}

	return (type == AREA_CHECKPOINT || type == AREA_MECHANISM) ? 2 : 1;
}

/**
 * 读一张固定点表并把本图的槽位全部登记。
 *
 * @param sFile     文件名（相对 configs/）
 * @param sRoot     根节点名（"cptele_presets" / "cptele_legacy"）
 * @param source    SRC_PRESET / SRC_LEGACY
 * @return          本图登记成功的槽位数（0 = 本图没有 / 文件不存在）
 */
int LoadFixedTable(const char[] sFile, const char[] sRoot, int source)
{
	char sPath[PLATFORM_MAX_PATH];

	BuildPath(Path_SM, sPath, sizeof(sPath), "configs/%s", sFile);

	if (!FileExists(sPath))
	{
		// 文件不存在是正常情况：静默回落到下一层，不报错不刷屏
		return 0;
	}

	KeyValues kv = new KeyValues(sRoot);

	if (!kv.ImportFromFile(sPath))
	{
		LogError("[cptele] 读取 %s 失败（格式不对或不可读）", sPath);
		delete kv;
		return 0;
	}

	if (!kv.GotoFirstSubKey())
	{
		LogError("[cptele] %s 里没有任何地图段", sPath);
		delete kv;
		return 0;
	}

	char sMap[128];
	GetCurrentMap(sMap, sizeof(sMap));

	char sMapKey[128];
	char sSlot[64];
	int iLoaded = 0;
	bool bThisMap = false;

	do
	{
		kv.GetSectionName(sMapKey, sizeof(sMapKey));

		// 以 '_' / '#' 开头的是保留段（_ignore / _comment），不登记
		if (sMapKey[0] == '_' || sMapKey[0] == '#')
		{
			continue;
		}

		if (!StrEqual(sMapKey, sMap, false))
		{
			continue;
		}

		bThisMap = true;

		if (!kv.GotoFirstSubKey())
		{
			continue;
		}

		do
		{
			kv.GetSectionName(sSlot, sizeof(sSlot));

			// 槽位级保留段（_ignore / _comment）不能当集合点登记，
			// 否则会按默认值 classname=func_button 找一张地图上第一个按钮，
			// 误登记出一个完全没有固定点的假集合点。
			if (sSlot[0] == '_' || sSlot[0] == '#')
			{
				if (StrEqual(sSlot, "_ignore", false))
				{
					char sList[256];
					kv.GetString("rescue", sList, sizeof(sList), "");

					if (sList[0] != '\0')
					{
						strcopy(g_sRescueIgnore, sizeof(g_sRescueIgnore), sList);
					}
				}

				continue;
			}

			if (LoadConfigSlot(kv, sMap, sSlot, source) != 0)
			{
				iLoaded++;
			}
		}
		while (kv.GotoNextKey());

		kv.GoBack();
	}
	while (kv.GotoNextKey());

	delete kv;

	if (bThisMap && g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] %s: 本图(%s)登记 %d 个区域", sFile, sMap, iLoaded);
	}

	return iLoaded;
}

/**
 * 实体 m_iName 是否出现在逗号/空格分隔的名单里（大小写不敏感）。
 * 用于 _ignore 的 rescue 名单。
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
 * 找出「关底」那一个 changelevel 实体（作为安全屋区域）。
 *
 * 为什么不能只取第一个（1.2.0 及以前的做法，实测会错 7 张图）：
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
 *   5) 全不成立才回落到第一个，并打 verbose 提示。
 */
int FindLastChangelevel()
{
	/* 1.2.1 根本守卫：**终局图一律没有关底安全屋**。
	 *
	 * 终局图（c1m4_atrium / c2m5_concert / c3m4_plantation / c4m5_milltown_escape /
	 * c5m5_bridge / c6m3_port / c7m3_port / c8m5_rooftop）的过关走 trigger_finale
	 * 的逃生流程，不是 info_changelevel。这些图上残留的 changelevel 全是
	 * 「往回走到上一关」的闸门（实测 c2m5_concert 唯一那条是 spawnflags=2、
	 * map=c2m4_barns；c3m4 / c4m5 唯一那条 map 指向自己）。
	 * 把它们注册成 AREA_SAFEROOM 只会产生两个坏结果：起一次无意义的倒计时、
	 * 把掉队者传回那个闸门。
	 * 这道守卫比下面任何一条筛选都直接，也与 ScheduleSaferoomDoorFix 里
	 * 「终局图不做关门/补发事件」的护栏同向。
	 */
	if (g_bNtvFinalMap && L4D_IsMissionFinalMap())
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 终局图：不注册关底安全屋（过关走 trigger_finale）");
		}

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

	/* 1.2.1：再剔掉"目标图 == 本图"的候选。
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
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 全部 %d 个 changelevel 的目标图都是本图自己（往回走的闸门），判定本图无关底安全屋", iPool);
			}

			return -1;
		}
	}

	if (iPool <= 0)
	{
		// 全被标成"往回走"：只有确实存在指向别的图的候选才兜底。
		// 无条件退化成全集会把刚剔掉的那次过滤撤销掉（c6m3_port 只有 1 个
		// 且 spawnflags=2，兜底后它照样被当成关底安全屋）。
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
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 全部 %d 个 changelevel 都是回退项且不指向别的图，判定本图无关底安全屋（终局图走 trigger_finale）", iCand);
			}

			// 返回 -1 让上层不注册 AREA_SAFEROOM，从而不会误触发「开门->关门->换图」链
			return -1;
		}
	}

	if (iPool == 1)
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 关底 changelevel 判定: entity #%d（按 spawnflags 剔掉回退项，候选 %d 个）",
				aPool[0], iCand);
		}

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
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 关底 changelevel 判定: entity #%d（按 m_mapName 命中下一张图，候选 %d 个）",
				aNext[0], iPool);
		}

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
				if (g_cvVerbose.BoolValue)
				{
					PrintToServer("[cptele] 关底 changelevel 判定: entity #%d 落在最后一个检查点内", aPool[i]);
				}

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
				if (g_cvVerbose.BoolValue)
				{
					PrintToServer("[cptele] 关底 changelevel 判定: entity #%d 距最后一个安全门 %.0f HU", best, fBest);
				}

				return best;
			}
		}
	}

	// ---- 5) 回落 ---------------------------------------------------------
	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 无法判定关底 changelevel（候选 %d 个，剩余 %d 个），回落到 entity #%d；若本图安全屋传送无效请先查这里",
			iCand, iPool, aPool[0]);
	}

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

			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] L4D_GetCheckpointLast 返回的门 #%d 离安全屋 %.0f HU，超出 %.0f，改用最近门判定",
					door, GetVectorDistance(vDoor, vCenter), SAFEROOM_DOOR_MAX_DIST);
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
 * 其余类型（救援点 / 中途集合点）一律不碰门。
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
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋结算跳过：本图是终局图（走 trigger_finale，不发 CheckpointDoorClosed）");
		}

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

	delete g_hDoorFix;

	g_iSettleGen++;
	g_hDoorFix = CreateTimer(SAFEROOM_SETTLE_TICK, Timer_SaferoomDoorFix, g_iSettleGen);

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 启动安全屋结算状态机（区域 #%d，区域实体 #%d）", index, g_iDoorFixRef);
	}
}

public Action Timer_SaferoomDoorFix(Handle timer, any gen)
{
	if (gen != g_iSettleGen)
	{
		return Plugin_Stop;
	}

	int index = g_iDoorFixArea;
	int ref   = g_iDoorFixRef;

	if (index < 0 || index >= g_iAreaCount)
	{
		SettleFinish("区域索引越界（已换回合）");
		return Plugin_Stop;
	}

	if (g_iAreaRef[index] != ref || g_iAreaType[index] != AREA_SAFEROOM)
	{
		SettleFinish("区域索引/EntRef 对不上（已换回合或换图）");
		return Plugin_Stop;
	}

	int changelevel = GetAreaEntity(index);

	if (changelevel == -1)
	{
		SettleFinish("区域实体已删除");
		return Plugin_Stop;
	}

	// ---- 超时兜底：宁可留一条明确日志，也不让 timer 无限跑 ----------------
	if (GetGameTime() >= g_fSettleDeadline)
	{
		LogError("[cptele] 安全屋结算超时（%.1f 秒）：区域 #%d，屋内 %d/%d 人，已开门=%d 已关门=%d 已补发事件=%d。本回合可能没有结算，请用 l4d2_cptele_verbose 1 复现并检查门是否被锁",
			SAFEROOM_SETTLE_TIMEOUT, index, CountArrivedSurvivors(index), CountAliveSurvivors(),
			g_bSettleDoorOpened, g_bSettleDoorClosed, g_bSettleEventFired);

		SettleFinish("超时");
		return Plugin_Stop;
	}

	int arrived = CountArrivedSurvivors(index);

	// 传送明明送过人，落位后安全屋里却一个人都没有：说明落点被挤出体积，
	// 开门关门也救不回来，报错留证据。
	if (arrived <= 0)
	{
		LogError("[cptele] 安全屋结算：区域 #%d 传送后安全屋内没有任何存活生还者，落点可能不在安全屋触发体积内", index);

		SettleFinish("屋内无人");
		return Plugin_Stop;
	}

	int door = FindSaferoomDoor(changelevel);

	if (door == -1)
	{
		// 找不到门就没法提供引擎需要的两次状态变化。仍把事件补发出去。
		if (!g_bSettleEventFired && CountArrivedSurvivors(index) >= CountAliveSurvivors())
		{
			FireCheckpointClosed(changelevel, door, index, arrived, "找不到门，仅补发事件");
		}
		else if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋结算：找不到本图的安全门实体（区域 #%d），等待全员到齐后只补发事件", index);
		}

		SettleFinish("找不到安全门");
		return Plugin_Stop;
	}

	char sClass[64];

	if (!GetEntityClassname(door, sClass, sizeof(sClass)) || !IsSafeDoorClass(sClass))
	{
		LogError("[cptele] 安全屋结算：实体 #%d 的 classname 是 \"%s\"，不是门类实体，忽略", door, sClass);

		SettleFinish("门类不符");
		return Plugin_Stop;
	}

	// ---- 第 1 步：让门真正经历一次「开启」（补上引擎缺的 Opened）-----------
	if (!g_bSettleDoorOpened)
	{
		int state = GetEntProp(door, Prop_Data, "m_eDoorState");

		if (state == DOOR_STATE_OPENED)
		{
			// 门已是「已开启」：这正是玩家开门进屋后引擎能正常过关的状态。
			// 记下来继续去关门 —— 不能像旧实现那样提前退出（那会"开着门永远没人关"）。
			g_bSettleDoorOpened = true;

			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 安全门 #%d 本来就处于开启状态，跳过 Open，继续走关门流程（区域 #%d）", door, index);
			}
		}
		else if (state == DOOR_STATE_OPENING_IN_PROGRESS || state == DOOR_STATE_CLOSING_IN_PROGRESS)
		{
			// 门正在动：等它到位，别在动画中途发 Close（会被引擎丢掉）
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 安全门 #%d 正在开关中（state=%d），等待到位（区域 #%d）", door, state, index);
			}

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
				// Open 反复无效：门被锁了。仅诊断记录，绝不解锁
				LogError("[cptele] 安全门 #%d 发送 %d 次 Open 仍然无法开启（locked=%d），本回合可能无法过关；请确认该地图安全门是否被锁住",
					door, g_iSettleOpenTries, view_as<bool>(GetEntProp(door, Prop_Data, "m_bLocked")));

				if (CountArrivedSurvivors(index) >= CountAliveSurvivors() && !g_bSettleEventFired)
				{
					FireCheckpointClosed(changelevel, door, index, arrived, "门无法开启，仅补发事件");
				}

				SettleFinish("门无法开启");
				return Plugin_Stop;
			}

			g_iSettleOpenTries++;
			g_fSettleNextOpenTry = GetGameTime() + SAFEROOM_SETTLE_RETRY_DELAY;

			AcceptEntityInput(door, "Open");

			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 安全门 #%d 已发送 Open（第 %d 次，state=%d），等待开启完成（区域 #%d）",
					door, g_iSettleOpenTries, state, index);
			}

			return SettleContinue(gen);
		}
	}

	// ---- 第 1.5 步：等门真的开到位，再进入关门 ----------------------------
	// 门还在开的过程中发 Close，引擎会丢掉这次 Close，「关门->引擎收到 Closed」这条链又断了。
	if (!g_bSettleDoorClosed)
	{
		int state = GetEntProp(door, Prop_Data, "m_eDoorState");

		if (state != DOOR_STATE_OPENED)
		{
			if (g_cvVerbose.BoolValue)
			{
				PrintToServer("[cptele] 安全门 #%d 尚未完全开启（state=%d），暂不关门（区域 #%d）", door, state, index);
			}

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
			LogError("[cptele] 安全屋结算：补传 %d 次后屋内仍只有 %d/%d 人（区域 #%d），本回合可能无法结算；请检查落点是否在安全屋触发体积内、以及是否有生还者被特感控制",
				SAFEROOM_SETTLE_RETRY_MAX, arrived, alive, index);

			SettleFinish("补传后仍不齐");
			return Plugin_Stop;
		}

		if (GetGameTime() < g_fSettleNextRetry)
		{
			return SettleContinue(gen);
		}

		g_iSettleRetry++;
		g_fSettleNextRetry = GetGameTime() + SAFEROOM_SETTLE_RETRY_DELAY * float(g_iSettleRetry);

		int moved = SettleGatherSurvivors(index);

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋结算：第 %d 次补传，把 %d 名掉队生还者重新送进安全屋（原屋内 %d/%d 人，区域 #%d）",
				g_iSettleRetry, moved, arrived, alive, index);
		}

		return SettleContinue(gen);
	}

	// ---- 第 3 步：关门 + 补发 CheckpointDoorClosed -------------------------
	if (!g_cvSaferoomForceDoor.BoolValue)
	{
		SettleFinish("forcedoor=0，只开门不补发关门事件");
		return Plugin_Stop;
	}

	if (!g_bSettleDoorClosed)
	{
		// 物理关门是最"正统"的触发源：门自己的 OnClose 会在关门完成时把事件送给
		// info_changelevel，引擎认这个。发完仍会再补一次实体输入，双保险。
		AcceptEntityInput(door, "Close");
		g_bSettleDoorClosed = true;

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋结算：已对门 #%d 发送 Close，等待关门完成（屋内 %d/%d 人，区域 #%d）",
				door, arrived, alive, index);
		}

		return SettleContinue(gen);
	}

	int state = GetEntProp(door, Prop_Data, "m_eDoorState");

	// 门又被玩家（或引擎）开回去了：重发一次 Close，回到「等关门完成」
	if (state == DOOR_STATE_OPENED || state == DOOR_STATE_OPENING_IN_PROGRESS)
	{
		g_bSettleDoorClosed = false;

		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋结算：门 #%d 被重新打开（state=%d），重新关门（区域 #%d）", door, state, index);
		}

		return SettleContinue(gen);
	}

	if (state == DOOR_STATE_CLOSING_IN_PROGRESS)
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[cptele] 安全屋结算：等待门 #%d 关到位（state=%d，区域 #%d）", door, state, index);
		}

		return SettleContinue(gen);
	}

	if (!g_bSettleEventFired)
	{
		FireCheckpointClosed(changelevel, door, index, arrived, "关门完成");
	}

	SettleFinish("完成");
	return Plugin_Stop;
}

/**
 * 把安全屋外的存活生还者重新传送进区域，返回实际传送人数。
 *
 * 与 FinishCountdown 主传送的区别：这里**不看** g_bSeen / 跳过逻辑。
 * 那些开关语义是「到过集合点的人不要再被传回来」，针对中途集合点；
 * 而这里是终局安全屋结算，任何人不在体积内引擎都会判「还有人在屋外」不换图。
 */
int SettleGatherSurvivors(int index)
{
	float vDest[3];

	if (!GetAreaDestination(index, vDest))
	{
		return 0;
	}

	bool bFixedDest = g_bAreaHasDest[index];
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

		if (bFixedDest)
		{
			vClientDest[0] += GetRandomFloat(-24.0, 24.0);
			vClientDest[1] += GetRandomFloat(-24.0, 24.0);
		}

		TeleportSurvivor(i, vClientDest);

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
void FireCheckpointClosed(int changelevel, int door, int index, int arrived, const char[] sReason)
{
	AcceptEntityInput(changelevel, "OnCheckpointDoorClosed");
	AcceptEntityInput(changelevel, "CheckpointDoorClosed");

	g_bSettleEventFired = true;

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 已补发 CheckpointDoorClosed（%s）：门 #%d，info_changelevel #%d，屋内 %d 人（区域 #%d）",
			sReason, door, changelevel, arrived, index);
	}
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
void SettleFinish(const char[] sReason)
{
	if (g_cvVerbose.BoolValue && g_iDoorFixArea >= 0)
	{
		PrintToServer("[cptele] 安全屋结算结束（%s）：区域 #%d", sReason, g_iDoorFixArea);
	}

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

/**
 * 取实体的父实体（没有父级返回 -1）。
 */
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
 * 这是 1.2.0 一并恢复的关键修复。父实体（parentname）下的 m_vecOrigin 是
 * 相对父级的**局部**坐标 —— 引擎在 SetParent 时把世界坐标减掉了父实体的
 * 原点与角度。直接读 m_vecOrigin 当世界坐标用，会让这些条目的区域中心
 * 塌到接近地图原点：
 *
 *   c1m1_hotel          elevator_button        (parent elevator_1)
 *   c1m4_atrium         button_elev_3rdfloor   (parent elevator)
 *   c3m1_plankcountry   ferry_tram_button      (parent ferry_tram)
 *   c4m2 / c4m3         button_inelevator      (parent elevator)
 *
 * 后果正是"电梯上人齐也不倒计时、按按钮也没反应"：生还者站到电梯上，
 * 离那个幻影中心还有几千 HU，CountArrivedSurvivors() 恒为 0。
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
 * 取区域判定中心（世界坐标），**每次调用实时算**。
 *   · 方框型：取方框中心；
 *   · 实体型：按 GetEntityCenter() 实时重算（电梯一动，快照坐标立刻过期）；
 *   · 坐标型 / 实体已消失：退回登记的坐标。
 */
stock void GetAreaCenter(int index, float vCenter[3])
{
	if (g_bAreaBox[index])
	{
		vCenter[0] = (g_vAreaBox[index][0] + g_vAreaBox[index][1]) * 0.5;
		vCenter[1] = (g_vAreaBox[index][2] + g_vAreaBox[index][3]) * 0.5;
		vCenter[2] = (g_fAreaZMin[index] + g_fAreaZMax[index]) * 0.5;

		return;
	}

	if (g_iAreaRef[index] != 0)
	{
		int entity = GetAreaEntity(index);

		if (entity != -1)
		{
			GetEntityCenter(entity, vCenter);

			return;
		}
	}

	CopyVec(g_vAreaPos[index], vCenter);
}

stock void GetEntityCenter(int entity, float vCenter[3])
{
	float vOrigin[3];
	float vMins[3];
	float vMaxs[3];

	// 1.2.0：原点改走父实体感知版本（否则挂在电梯/渡轮上的按钮中心会塌到局部坐标）
	GetEntityWorldOrigin(entity, vOrigin);
	GetEntPropVector(entity, Prop_Send, "m_vecMins", vMins);
	GetEntPropVector(entity, Prop_Send, "m_vecMaxs", vMaxs);

	for (int i = 0; i < 3; i++)
	{
		vCenter[i] = vOrigin[i] + (vMins[i] + vMaxs[i]) * 0.5;
	}
}

/**
 * 读 l4d2_cptele_maps，决定本图是否工作。
 *
 * 合并自 alasfourom "L4D Elevator Teleport" 的 l4d_elevator_teleport_maps：
 * "all" = 所有地图；否则逗号分隔的地图名（不带空格）。
 * 留空 / 名字写错 = 本图完全不工作（与参考插件一致：宁可不动，也不要误传送）。
 * 地图名以 GetCurrentMap 返回值为准，可用 sm_cptele 查当前图名。
 */
void ApplyMapFilter()
{
	char sList[512];
	char sMap[128];

	g_cvMaps.GetString(sList, sizeof(sList));
	GetCurrentMap(sMap, sizeof(sMap));

	g_bMapEnabled = MapInList(sList, sMap);

	/* 【服主要求】机关类集合点的按图豁免（l4d2_cptele_mech_skip_maps）。
	 * 与 l4d2_cptele_maps 是两个独立维度：
	 *   g_bMapEnabled  = 整张图（含安全屋/救援）是否工作；
	 *   g_bMechEnabled = 本图是否把「机关」当集合点（安全屋/救援不受它影响）。
	 * 默认跳过 c1m1_hotel（电梯按钮）与 c2m4_barns（小终局大门触发器）。 */
	char sSkip[512];

	g_cvMechSkipMaps.GetString(sSkip, sizeof(sSkip));

	TrimString(sSkip);

	if (sSkip[0] == '\0')
	{
		// 留空 = 不豁免任何地图（全部允许机关集合点）
		g_bMechEnabled = true;
	}
	else
	{
		// 反过来判：在地图名「出现在豁免列表里」时停用
		g_bMechEnabled = !MapInList(sSkip, sMap);
	}

	if (g_cvVerbose.BoolValue)
	{
		PrintToServer("[cptele] 地图过滤: map=%s maps=%s -> %s；机关豁免表=%s -> 机关%s",
			sMap, sList, g_bMapEnabled ? "启用" : "停用",
			sSkip, g_bMechEnabled ? "启用" : "停用");
	}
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

	/* 中途把本图加进「机关豁免表」时，已经登记过 / 正在倒计时的机关类区域必须立刻摘掉，
	 * 否则本回合仍然会按旧配置把队伍传送过去。只摘机关类，安全屋/救援保留。 */
	if (!g_bMechEnabled)
	{
		DropMechanismAreas();
	}

	if (g_bMapEnabled && g_iAreaCount == 0)
	{
		CreateTimer(0.1, Timer_InitAreas, 0, TIMER_FLAG_NO_MAPCHANGE);
	}
}

/**
 * 摘掉全部「机关类」区域（AREA_MECHANISM / AREA_TEAMTRIGGER），其余类型原样保留。
 * 用于 l4d2_cptele_mech_skip_maps 中途把当前地图包含进去的情况。
 */
/**
 * 固定点表相关 cvar 变化：重读表（等价于 sm_cptele_reload，只是不打印给客户端）。
 */
public void OnFixedTableCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!g_bMapStarted || !g_bReady)
	{
		return;
	}

	if (g_bCountingDown)
	{
		CancelCountdown(g_iActiveArea);

		delete g_hCountdown;
		g_hCountdown = null;
	}

	ResetRound();
	DetectAreas();
	EnsureMonitor();
}

void DropMechanismAreas()
{
	// 正在倒计时的区域一旦被豁免，先把倒计时收掉，不要等它到点再传人
	if (g_bCountingDown && g_iActiveArea >= 0 && g_iActiveArea < g_iAreaCount
		&& (g_iAreaType[g_iActiveArea] == AREA_MECHANISM || g_iAreaType[g_iActiveArea] == AREA_TEAMTRIGGER))
	{
		CancelCountdown(g_iActiveArea);

		delete g_hCountdown;
		g_hCountdown = null;

		if (g_cvChat.BoolValue)
		{
			PrintToChatAll("\x05[集合点]\x01 本图机关已停用，取消传送倒计时。");
		}
	}

	// 原地压缩：保留下来的区域往前挪，g_iAreaCount 收缩
	int keep = 0;

	for (int i = 0; i < g_iAreaCount; i++)
	{
		if (g_iAreaType[i] == AREA_MECHANISM || g_iAreaType[i] == AREA_TEAMTRIGGER)
		{
			continue;
		}

		if (keep != i)
		{
			g_iAreaRef[keep] = g_iAreaRef[i];
			g_iAreaType[keep] = g_iAreaType[i];
			g_bAreaFired[keep] = g_bAreaFired[i];
			g_fAreaCooldown[keep] = g_fAreaCooldown[i];

			for (int j = 0; j < 3; j++)
			{
				g_vAreaPos[keep][j] = g_vAreaPos[i][j];
			}
		}

		keep++;
	}

	g_iAreaCount = keep;
	g_iActiveArea = -1;
}

void ResetRound()
{
	/* 1.2.1：安全屋结算状态机必须先作废再 delete。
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

		// 1.2.0：固定传送点 / 方框 / 半径 / 来源 也必须逐回合清，
		// 否则上一张图的固定传送点会残留到下一张图的同号区域上（实体号复用）
		g_bAreaHasDest[i] = false;
		g_iAreaSource[i] = SRC_AUTO;
		g_bAreaBox[i] = false;
		g_fAreaZMin[i] = -100000.0;
		g_fAreaZMax[i] = 100000.0;
		g_fAreaRadius[i] = 0.0;

		for (int j = 0; j < 3; j++)
		{
			g_vAreaPos[i][j] = 0.0;
			g_vAreaDest[i][j] = 0.0;
		}

		for (int j = 0; j < 4; j++)
		{
			g_vAreaBox[i][j] = 0.0;
		}
	}

	g_iAreaCount = 0;

	g_bPresetHit = false;
	g_bLegacyHit = false;
	g_sRescueIgnore[0] = '\0';

	// 1.2.2：进入提示的在场状态与播报时刻逐回合清空
	for (int i = 0; i < MAX_AREAS; i++)
	{
		g_bAreaNoticePrimed[i] = false;

		for (int c = 0; c <= MAXPLAYERS; c++)
		{
			g_bAreaPresence[i][c] = false;
			g_fAreaEnterAt[i][c] = 0.0;
		}
	}
}
