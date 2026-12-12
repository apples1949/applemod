#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>
#include <colors>

/* ===========================================================================
	版本变更记录(只追加, 不覆盖历史)
	---------------------------------------------------------------------------
	1.7.9-applefix (2026-12-10)  【石头轨迹预测 !pred/!yc】按泄露源码 throw.cpp 对齐引擎真实判定
	   * 用户要求"修复预测技能"。对照泄漏源码 game/shared/terror/abilities/throw.cpp 逐条核对后
	     发现 1 个真 bug + 4 处与引擎不一致, 本次全部修掉(每项都有开关可回退):
	   * **P0 真 bug: 姿势偏移学习被调试档位挡死。** 原来的 L4D_TankRock_OnRelease_Post 里有
	     `if (Apex[16].IntValue < PRED_DEBUG_KEY) return;`, 而 tank_pred_debug 默认 0、12v12 也没配,
	     所以"学姿势偏移"和"记录石头实飞"这两块**生产环境从来不执行** —— 每一发都退化成
	     slot 0 的"起手瞬间快照"(手臂还在蓄力低位), 起点系统性偏低/偏后。
	     现在两块无条件执行, 只有 PredLog 受档位控制。新增 tank_pred_off_learn(默认 1)控制学习。
	   * **P1 生还者过滤补"倒地/死亡"。** 12v12 开着 collision_tankrock_incap=1(石头穿过倒地者),
	     但预测射线仍被倒地者挡住 -> 线在倒地队友身上断掉而石头其实飞过去了。
	     现在 Pred_SurvivorFilter 跟随该 cvar(懒查, 兼容插件后加载), 并且排除死亡玩家。
	   * **P2 补近炸半径(z_tank_rock_radius, 默认 100)。** 这是引擎真正的**主力命中方式**
	     (throw.cpp:548-618 ProximityCheck): 石头最近点距离生还者中心 < 半径且视线通畅就瞬移过去
	     引爆 —— 完全不需要碰到命中盒。没算这一段, "瞄准腿边/头顶一点"的石头实战会中、线却飞过头。
	     现在逐步与批量快通道都会判, 并照抄引擎的三个例外: 简单难度半径 ×0.75、跳过 checkpoint
	     区内的生还者、跳过投掷者/同队。新增 tank_pred_near(默认 1)。
	   * **P3 碰撞盒按飞行时间 4→16 长大。** CTankRock::ProximityThink(throw.cpp:626-641):
	     MinSize=4 / FullSize=16 / GrowInterval=0.5 秒。原来固定 ±4, 中远距离会"穿过"实际
	     会蹭到的墙角/箱角。新增 tank_pred_hull_grow(默认 1)。
	   * **P5 出石点复刻引擎的防穿墙夹取。** throw.cpp:986-991 会用 ±4 hull 从坦克世界中心扫到
	     debris 附着点, 被打断就把出石点改到 tr.endpos。插件原来没有这一夹, 贴墙/门框/楼梯下
	     蓄力时起点比真实出石点更靠前 -> 落点偏。现在在 Pred_ComposeStart 之后、Pred_FixStart
	     之前夹一次(夹取用 Pred_ClampFilter, 口径与引擎 CThrowTraceFilter 一致)。
	   * **P6 修注释方向错误。** 原文写"弦在抛物线上方" —— 抛物线开口向下, 弦在**下方**。
	     后果是可能漏掉"只被弧线擦到"的高处薄几何(挑檐/门楣); 已在注释里写清,
	     并把 tank_pred_batch 的取舍(6 = 折中, 2/1 = 全程精查)写明。
	   * **P7 出手偏移改用"车身 yaw 坐标系"**(Pred_WorldToBodyLocal / Pred_BodyLocalToWorld)。
	     原来把偏移拆到瞄准角派生的 右/上/前 基上, 那个基随俯仰翻 —— 抬头 40° 时同一个姿势
	     学到的手部偏移会投到错的世界方向(表现是"抬头扔时线突然偏一截")。手部附着点本来就跟
	     身体朝向走, 与俯仰无关, 所以现在只用 yaw 建基(右=水平右向, 上=世界Z, 前=水平前向)。
	   * **顺带修两个性能/正确性问题:**
	     ① Pred_StepTrace 的重试循环原来对"没撞"也连做 4 次全量 trace(每发几十步 = 上百次浪费),
	        现在 Pred_StepTraceOnce 返回 MISS/HIT/LEARNED 三态, 只有 LEARNED 才重扫;
	     ② 近炸半径与 z_difficulty 字符串每发只读一次(g_fPredNearRadius), 不进内层循环。
	   * 版本标记 PRED_BUILD 改为 2026-12-10-nearblast-hullgrow, tank_pred_debug>=1 时能在
	     服务器日志里直接确认跑到的是哪个 build。
	1.7.8-applefix (2026-12-10)  插件可视范围重新成为判定主体(1.7.7 过度纠正的回退)
	   * 用户明确要求: **插件设置的可视范围必须参与判定**, 否则插件没有存在意义。
	     1.7.7 把默认改成"引擎口径"(los_source=1)后, l4d2_tankvision_range 与
	     t1/t2/t3 阶梯范围**完全不参与**判定, 等于把插件最核心的功能废掉了 —— 这是过度纠正。
	   * 1.7.8 默认回到 los_source=0(**插件范围口径**), 它同时满足两个需求:
	       ① 插件范围生效: 坦克眼睛 -> 生还者眼睛 <= 当前阶梯范围
	          (基准 range=2000, 存活满 t1/t2/t3_time 后收到 1000/750/500)
	       ② 转身不掉控: min_fov_dot 默认 -1.0 = **不限朝向**
	          (旧版固定 0.7=±45°, 那是"转身就掉控"的根因)
	       ③ 雾不参与: 插件射线是 MASK_VISIBLE, 只让世界几何体挡, 雾根本不在这条链上
	       ④ 有宽限: 连续看不见超过 los_delay(默认跟随 z_frustration_los_delay=1.2 秒)
	   * 两个口径的取舍(都在, 只是换了默认):
	       los_source=0(默认): 插件范围说了算 -> 想要"活得越久看得越近"就用这个
	       los_source=1(可选): 引擎计时器说了算 -> 完全照原版(10000, 基本不限朝向),
	                           此时插件范围不参与; los_ignore_fog / los_fog_range 只在这条路上有意义
	   * 结论对照(源码 + 二进制双确认):
	       引擎坦克扫描 = TargetScan(this, team, 2.0f, 10000.0f)
	       -> aimTolerance=2.0 使 m_closeDot = 1-2 = -1.0, 即 dot > -1 = 几乎不限朝向
	       所以"转身不掉控"与"用插件范围"并不冲突: 引擎本来就不看朝向, 我们只是把
	       引擎的 10000 换成插件自己的阶梯范围, 朝向仍然不限。
	1.7.7-applefix (2026-12-10)  "看得见"改回引擎口径(源码核实) + 修怒气闸门偏移错位
	   * 用户报的两个现象: ①坦克只要视角里没有生还者(转身)就掉控; ②c5m2 / c4m4 这类
	     远距离地图, 明明远处还看得见也会掉控。
	   * 源码核实(泄露源码 terrorplayerthinks.cpp / terrorplayer.h / util_shared.h):
	     引擎判断"看得见"只有一条 ——
	         GetTimeSinceThreatInLOS() > z_frustration_los_delay   才涨怒气
	     这个计时器 m_threatInLOSTimer 由 CTerrorPlayer::CheckEnemySightings() 的
	     **坦克专用兜底分支**刷新:
	         TargetScan<CTerrorPlayer> scan(this, enemyTeam, 2.0f, 10000.0f);
	     因为 aimTolerance=2.0 -> m_closeDot = 1.0-2.0 = -1.0, 也就是 "dot > -1" ——
	     朝向锥实际上**等于不存在**(只有正后方点积恰为 -1 的那一个角度除外),
	     范围 10000, 只要求 IsAbleToSee(DISREGARD_FOV) 的视线通畅(再叠雾/暗区过滤)。
	     结论: 引擎眼里的"看得见"= 坦克到任一存活生还者视线通畅(<=10000, 几乎不限方向),
	     并且有 z_frustration_los_delay 秒的宽限(本服 1.2 秒, 默认 2 秒)。
	   * 插件原来把"看得见"实现成 更严的几何锥(+/-45° dot>=0.7) + 阶梯范围(2000/1000/750/500)
	     + 瞬时判定(无宽限), 于是出现了"引擎认为看得见、不该涨"的局面被插件判成
	     "看不见、必须扣" —— 这就是用户报的两个现象的直接原因:
	       ① 转身 -> 生还者在锥外 -> 插件判看不见 -> 扣控(引擎此时仍然看得见)
	       ② c5m2/c4m4 大视野地图, 生还者在 2000+ 之外 -> 插件判看不见 -> 扣控
	     ⚠ 还有第三条(原版机制, 查图才看出来的): 引擎的 IsAbleToSee 里叠了 IsHiddenByFog,
	     fogend 在 c4m4 只有 1200、c5m2 只有 2500 —— 比插件自己的 2000 基准范围还近。
	     这就是这两张图特别容易掉控的原因(社区一直用 stripper 改 fogend 来治, 见
	     cfg/stripper/applemod12v12/maps/c8m3_sewers.cfg 的同名修复)。
	     本版用 l4d2_tankvision_los_ignore_fog(默认 1) 在引擎说看不见时补一次不含雾的
	     纯几何判定来兜底, 不再需要动地图实体。
	1.7.7 的做法(新增 l4d2_tankvision_los_source, 默认 1 = 引擎口径):
	     * 1 = **以引擎自己的判定为准**: 直接读引擎记录的「最后看见生还者时刻」,
	       即 gamedata 的 TankLastSeenOffset —— 它正是 m_threatInLOSTimer.m_timestamp。
	       看得见(距今 <= los_delay) -> 冻结怒气; 看不见 -> 才允许扣控。
	       **不再看朝向锥、不再看阶梯范围**: 任何仍然生效的收窄都会重新制造
	       "引擎看得见、插件硬扣" 这个 bug 本身。
	     * 0 = 旧口径(插件几何判定), 保留给需要"活得越久看得越近"的旧配置,
	       但会把 los_delay 宽限和 min_fov_dot 一起补上(见下面两个新 cvar)。
	   * 新增 l4d2_tankvision_los_delay(默认 -1 = 自动跟随引擎 z_frustration_los_delay):
	     插件判定"看不见"要持续这么久才算真看不见(引擎口径下默认就等于引擎的值)。
	   * 新增 l4d2_tankvision_min_fov_dot(默认 -1.0 = 不限制朝向, 与引擎的 -1.0 一致):
	     只有 los_source=0 的旧口径才会用到; 原来固定的 l4d2_tankvision_dot 保留兼容。
	   * **修一个潜在崩溃**: gamedata 的 TankGateOffset 两个平台都写错了 ——
	     win 写的 14984(+0x3A88) 实际是**一个布尔 byte 标志**(bin/linux 现场反汇编确认
	     `mov byte ptr [esi+0x3A88], 0` / `cmp byte ptr [esi+0x3A88], 0`);
	     linux 写的 14992(+0x3A90) 是**另一个 IntervalTimer 对象**(+0x28 处成对出现
	     `lea [ebx+0x3A90]` + `call IntervalTimer::Now`)。插件在 linux 上往 +0x3A90 写
	     1.0 会踩坏那个 timer 的 **vptr**, 是崩溃/未定义行为; win 上是把 4 字节 1.0 写进
	     一个本来只有 1 字节有意义的标志区。
	     真正的"怒气闸门"是 m_frustrationTimer.m_timestamp = m_frustration + 0xC:
	         win  m_frustration +0x3A8C -> gate +0x3A98 = 15000
	         linux m_frustration +0x3A78 -> gate +0x3A84 = 14980
	     本次把 gamedata 改成 15000 / 14980; 插件侧不再写死平台默认值 ——
	     实测 spcomp 1.12 没有 _WIN32 / __linux__ 这类预定义宏, 写 #if 平台分支只会
	     永远走同一支。改成"gamedata 读到才算数"(g_bTVOffsetsValid), 读不到就不碰内存。
	1.7.6-applefix (2026-11-18)  修"插件掉控明显快于游戏" + 新增坦克控制权写入日志
	   * 根因(不是把数字改小, 是有代码证据的叠加): 1.7.5 的"看不见-接管"写入分支在落后引擎时,
	     除了"不写小", 还顺手把插件累加器抬到引擎读数上 ——
	         if (iWant < iMeter) { iWant = iMeter; g_fVisionMeterF[i] = float(iMeter); }
	     (1.7.5 的行 4907~4911)。这一句让引擎自己涨上去的那几点被**继承**进插件读数, 下一个
	     tick 又在引擎的新值上再加一整笔 fRate*fDt -> 引擎 5%/秒 + 插件 5~7%/秒 = 10~12%/秒,
	     0->100 只要 8~10 秒(原生 20 秒)。本服 l4d2_tankvision_force_blind=1 时引擎自己一定在
	     累积, l4d2_tankvision_force 又是默认 1(不让位), 所以这条叠加是**常开**的。
	     旁证: 1.7.4 及以前这里是"无条件覆盖写" —— 会写小(用户报的"看得见就回满"), 但速率反而
	     正好是 5/6/7; 1.7.5 修好"回满"的同时把"两笔叠加"带了进来, 这正好解释"改过之后更快"。
	     数值复核(按同一算法逐 tick 模拟, 引擎 1 秒 1 笔 +5):
	       插件 5 点/秒那档: 原生 20.00 秒 -> 1.7.5 只用 11.25 秒(≈8.9 点/秒) -> 修正后 20.00 秒;
	       插件 6 点/秒那档: 1.7.4 是 16.75 秒 -> 1.7.5 只用 10.00 秒(10 点/秒) -> 修正后 16.00 秒;
	       插件 7 点/秒那档: 1.7.4 是 14.25 秒 -> 修正后 14.00 秒。
	     = 1.7.5 的叠加让实际掉控速度翻了一倍左右, 与玩家反馈的"明显快于游戏掉控速度"一致。
	   * 修法(保守, 可逆): 落后时只把**这一笔要写的值**抬到 iMeter, 插件累加器一律不动 ——
	     两条速率从"相加"变成"取大"(引擎 5%/秒 与插件 6%/秒 并行 = 6%/秒, 不是 11%/秒),
	     期望回到 5/6/7 点/秒。"看得见不回满""绝不把怒气写小"两条既有约束原样保留
	     (仍然只在 iWant > iMeter 时才写)。
	   * 单帧兜底(针对"二控/回控/AI 转真人一帧秒掉"): 一次写入最多写 fRate*fDt + 1 点; 单帧跨度
	     fDt 超过 2*interval+0.2 就按该值结算, 并写一条日志。任何意外都只会让这一帧少扣,
	     不会一帧扣满 100。
	   * g_fVisionSampleAt 不再被 VisionClearTracking 清成 0(= fDt 变成几百秒的来源), 改成写
	     "离开跟踪的这一刻"; AI 坦克段只在自己的起点置一次采样点、之后整段 continue 不更新,
	     "AI 坦克 -> 同一槽位的真人"这一跳会拿着几分钟前的采样点进结算 —— 单帧上限正好兜住。
	   * gate=1(怒气闸门常开)/ force_blind=1 不再与插件速率叠加: 上面的"取大"同样管这一路,
	     引擎自己那份算一份, 插件那份只有更靠前时才写上去, 不会两笔相加。
	   * 新增 cvar l4d2_tankvision_write_log(默认 1 = 开, 用户要求; 0 = 关): 插件**每一次**写
	     坦克控制权都记一条 `[tankvision-write]` 到 SourceMod 日志(addons/sourcemod/logs/),
	     内容 = 服务器本地时间(FormatTime) + GetGameTime() 秒数 + 玩家名/客户端号 + 旧值 -> 新值
	     + 这一笔的 delta + 速率与来源(基础/存活满门限/跟踪石) + 原因标签(看得见-冻结 /
	     看不见-接管 / 开闸门 / 强制掉控 / 二阶控制段续期 / 指令写入)。
	     它跟 l4d2_tankvision_debug 完全独立: debug=0 时这些日志照样写, 现场不用开 debug 就能核对
	     "插件到底在什么时候、把谁的怒气从多少改到多少"。只在真的发生写入时才拼字符串,
	     "看不见但没写"的路径没有额外开销。
	1.7.5-applefix (2026-11-17)  看得见不再"回满控制权" + 两条秒数提示不再混用同一个数字
	   * 根因一(用户报"坦克看到生还者就将控制权回满"): Timer_TankVision 的"看得见"分支在
	     l4d2_tankvision_seen_clear=1 时直接 "m_frustration"=0(1.7.4 的行 4678~4681) ——
	     那是把**已经消耗掉的控制权整份补回去**, 看得越勤坦克越不会掉控。
	     1.7.5 起这里只做"冻结"(hold): 进入看得见的那一刻记下当前怒气, 之后只挡住它继续涨;
	     怒气比 hold 还小(引擎/控制权插件真的重新给了控制权)就跟着降, 永不清 0、绝不往上补。
	     另一条会把怒气写小的路径一起收口: 接管阶段的覆盖写(原 4765~4769 行)现在只往上写,
	     引擎/别的插件已经扣得更多时直接跟上它的读数, 不再把控制权发回去。
	     引擎自己的掉控判定完全保留: 一旦看不见, 冻结立刻解除, 怒气从 hold 继续涨到 100 照常
	     tank_frustrated 掉控(force_blind=1 时插件还会把"最后看见时刻"写老配合引擎)。
	   * 根因二(用户报"1控提示 330 秒, 二控提示 240 秒"): 这两条根本不是同一个门槛 ——
	     VisionNotifyRange(原 3890 行)是"视野判定范围阶梯收紧"(t1/t2/t3_time, 默认 270/330/390),
	     报的是**当时真实存活秒数**, 所以一控走到第 330 秒时正好看到 330;
	     接管播报(原 4742 行)是"插件开始扣控制权"(start_time, 默认 240), 却把**配置门槛**
	     当成"存活秒数"打印; 二控时继承来的存活早过了几百秒, 提示仍写"存活已满 240 秒"
	     -> 看起来像同一件事报了两个数。1.7.5 起两条提示各说各的门槛: 范围提示带
	     "阶梯门槛 N 秒(只决定多远算看得见, 与接管/掉控无关)", 接管播报改成
	     "存活 X 秒(接管门槛 Y 秒)" —— X 是真实存活秒数, Y 每次实时读 cvar,
	     热改后下一次提示就是新值, 一控/二控同语义同数字。
	   * 调试: sm_tankvision 的"生效诊断"按新口径说明(看得见=冻结在 N, 不会回满)。
	1.7.4-applefix (2026-11-14)  二控 = 同一玩家的第二次完整控制权, 按这个口径修好了
	   * 口径更正(重要): 本服的"二控"是**同一个玩家 A 在控制权被消耗掉之后, 又把同一辆
	     坦克拿回来, 拿到第二次完整控制权**; 不是"交给第二名玩家"。1.7.2/1.7.3 的注释把
	     二控写成"玩家A -> AI 坦克 -> 玩家B / 引擎的坦克传递次数 +1", 那是给克、换人、
	     掉线换人的形态, 对"同一个玩家回控"不成立(同一个人回控时不一定有下一位玩家,
	     坦克传递次数也不一定变), 这条错误前提已在下面各处就地更正。
	   * 根因一(让整个模块静默的那条): 同一玩家回控时不一定再发坦克出生事件
	     (player_spawn / tank_spawn), 于是 Reset() 不跑, g_bVisionDropped(掉控闩锁)
	     一直为 true; 而 Timer_TankVision 里 `if (g_bVisionDropped[i]) { …; continue; }`
	     会整段跳过可视范围判定 / seen_clear / 扣控 / 强制换控 —— 正好是"范围和扣控
	     同时全灭"的形态。现在不再等 Reset: 只要掉控之后引擎/控制权插件把怒气复位了
	     (怒气只会往上涨, 变小就是重新拿到了控制权), 或者控制权 forward 又把坦克交给
	     这个已经在开的玩家, 就当场作废这一段的 per-life 闩锁(存活计时不动)。
	   * 根因二(存活秒数从 0 开始的那条): 1.7.3 的生命期记录是对的, 但"同一 client 回控"
	     这条通道被 VISION_LIFE_ADOPT_WINDOW(5 秒)挡住了 —— 同一玩家回控中间常隔着
	     AI 顶替 / stasis / 读条, 超过 5 秒就接不上 -> l4d2_tankvision_start_time(240 秒)
	     永远到不了 -> 阶梯范围 / 存活满门限加成 / 强制扣控又全部失效。现在"同一 client
	     名下那条记录还开着"就是同一辆坦克(记录只在坦克死亡 / 回合作废 / 被另一位接手时
	     关闭), 不再看时间窗口; 别人来接仍然要过窗口 + "原控制者已不是活坦克"两道判定。
	   * 新增: g_iVisionSegment(现在是这条坦克命的第几段控制权, 1=一控 2=二控及以上),
	     sm_tankvision 直接用三行把"第几段 / 存活秒数(本段+继承) / 这一段扣控走到哪一步"
	     打给玩家, 不再需要猜。
	   * 调试: player_spawn / tank_spawn / 闩锁就地解除 都写进 l4d2_tankvision_debug >= 1
	     的日志, 现场就能回答"同一玩家回控到底有没有 spawn 事件"。
	1.7.3-applefix (2026-11-13)  交接/回控后"控制权消耗量 / 可视范围"真的生效了
	   （口径更正见上面的 1.7.4: 本服"二控"是同一玩家第二次完整控制权, 下面说的
	     "下一位玩家"只是给克 / 掉线换人的形态, 与二控不是同一条链路）
	   * 1.7.2 的修复方向对, 但三条交接桥(两条 forward + 孤儿记录)都有一个共同前提:
	     "交接发生的那一刻, 旧控制者的 per-client 计时还在"。而 0.25 秒一轮的
	     Timer_TankVision 一发现某个 client 不再是坦克就 VisionClearTracking, 把
	     g_fTankCtrlStart / g_fVisionAliveBias 一起清成 0, 所以三条桥在真实交接链路上
	     全部拿不到秒数:
	       ① L4D2_OnTankPassControl(由 l4d2lib_edi 在"抓到 tank_claw"时发出) 被
	          1.7.2 新加的 `if (IsTankEntity(iOldTank)) return;` 挡掉 —— 这条链路报的
	          "上一辆坦克"往往正是那只 AI 坦克(bot 槽位, 职业 8 = 坦克), 于是整条交接
	          被当成"12v12 串号"丢掉; 就算它放行, VisionCarryTankAge 也会因为旧控制者的
	          计时已被轮询清空而在 fAlive <= 0 处直接 return。
	       ② L4D_OnReplaceTank 的官方说明写明 "Not invoked if tank is bot", 也就是说
	          "AI 坦克 -> 玩家"这一跳它根本不报 —— 交接链路里它必然漏。
	       ③ 孤儿记录全局只有一份, 会被"AI 坦克那一段"先接走; 等 AI 交出控制权时,
	          bot 槽位常常已经不在游戏里了(IsPlayerAlive 为假), 于是 AI 那份计时
	          连孤儿都写不下来。
	     结果: 接手 / 回控的控制者从 0 重新计时 -> l4d2_tankvision_start_time(240 秒)永远
	     到不了 -> 阶梯可视范围(t1~t3) / 存活满门限的附加扣控 / 插件强制扣控 + 强制换控
	     整条时间相关链路一起哑火; 一控之所以正常, 是因为那时计时确实是从 spawn 起算的。
	   * 修复: 存活计时改挂在"一辆坦克"上 —— 新增坦克生命期记录(记录槽, 与 client 解耦),
	     开始时刻可以是负数, 只有"坦克死了 / 回合作废 / 被下一位控制者接走"才结束;
	     每次新控制段开始(VisionBeginControlSegment / tank_spawn / AI 坦克接手 / 迟到接手)
	     先走原来的 carry -> 孤儿, 都拿不到就用记录兜底(VisionLifeAdopt), 并把它标成
	     "交接来的控制段"(上一任的掉控闩锁 / 写满标记 / 强制掉控标记一并作废)。
	   * 修复: L4D2_OnTankPassControl 的防串号判定改成只挡"另一位真人坦克还在开"
	     (旧坦克是 AI 时不挡), 让"AI -> 玩家"这一跳能正常交接; VisionCarryTankAge
	     在旧控制者计时已被清空时从生命期记录里取秒数。
	   * 修复: tank_spawn 路径没走 VisionBeginControlSegment, 于是 g_bVisionWroteFull /
	     g_fVisionFullAt / g_bVisionDropTried 这三个 per-life 标记会从上一条命带过来
	     (同一玩家再当坦克时, 插件再也不会强制掉控) —— 现在两条路径统一清。
	   * 调试: 交接链路的证据挂到 l4d2_tankvision_debug >= 1(VisionLogKey), 每次交接
	     最多几条, 默认不刷屏; sm_tankvision 增加"生命期记录"一行。
	1.7.2-applefix (2026-11-11)  二控 / 掉线换人后"坦克存活计时"不再被清零
	   * 根因: 存活秒数按"控制者(client)"存放, 二控交接只能靠 L4D_OnReplaceTank /
	     L4D2_OnTankPassControl 两条 forward, 或 0.25 秒轮询写下的"孤儿记录"接续;
	     而 player_spawn -> Reset() 会在 tank_spawn 之前把该控制者的计时清零,
	     所以 ①没有 forward 的接手路径 ②坦克玩家掉线换人 ③同一玩家回控这辆坦克
	     这三类都会从 0 重新计时。计时一错, l4d2_tankvision_start_time(默认 240 秒)
	     就永远达不到 -> 阶梯可视范围 / 存活扣控加成 / 插件强制扣控全都不触发,
	     表现就是"可视范围和控制权消耗量怎么改都不生效"。
	   * 修复: 掉控瞬间(tank_frustrated)与掉线(OnClientDisconnect)立即把存活秒数
	     交成"孤儿记录"; 孤儿记录带来源 client 与 3 秒窗口, 只在"同一个人回控"或
	     "整辆坦克确实换人(掉控->AI/下一位)"时被接走, 避免 12v12 双坦克串号。
	   * 修复: 接管这一刻同步怒气读数基线, 避免接手瞬间被误判成"引擎自己在掉控"。
	1.7.2-applefix  坦克视野参数改完立刻生效 + 现场可自查
	   * 所有 l4d2_tankvision_* 统一挂 ConVar 变更钩子: 改完重启判定定时器、复位各
	     坦克"已通知范围"标记, 下一个判定周期即按新值生效(debug>=1 时写日志)。
	   * sm_tankvision 增加"生效参数"和"生效诊断"两行, 直接说明当前为什么没有动作
	     (总开关关 / 存活未达接管门槛 / 看得见但 seen_clear=0 / 已掉控闩锁)。
	=========================================================================== */

#define PLG_NAME		   "Tank Attack Control Plus"
#define PLG_AUTH		   "游而戏之,apples1949"
#define PLG_DESC		   "-"
#define PLG_VERS		   "1.7.9-applefix"
#define PLG_URLS		   "-"

#define IsValidClient(%1)  (0 < %1 <= MaxClients && IsClientInGame(%1))
#define IsTank(%1)		   (IsValidClient(%1) && !IsFakeClient(%1) && GetClientTeam(%1) == 3 && GetEntProp(%1, Prop_Send, "m_zombieClass") == 8)
/* 含 AI 坦克的判定: 坦克视野只接管真人坦克(IsTank), 但"这辆坦克活了多久"必须连 AI 坦克
   (掉控后引擎接管的那辆)一起累计, 否则二控/给克接手后存活计时会从头开始 */
#define IsTankEntity(%1)   (IsValidClient(%1) && GetClientTeam(%1) == 3 && GetEntProp(%1, Prop_Send, "m_zombieClass") == 8)

#define BHOPMODE_BLOCK	   0  /* 禁用连跳 */
#define BHOPMODE_AUTO	   1  /* 自动连跳 */
#define L				   -1 /* 左向 */
#define R				   1  /* 右向 */

#define TAG				   "{olive}[{lightred}!{olive}]{orange}"

native int TankAttackControl_GetThrowSequence(int client);

/* 控制权插件(修改版 l4d_tank_control_eq)排队的下一位坦克; 插件不存在时用 GetFeatureStatus 先判断 */
native int GetTankSelection();


#define TRAC_ROCK_MAX	   2048 /* 跟踪石相关数组上限(tank_rock 实体索引) */
#define ROCK_FLY_SOUND	   "HulkZombie.Throw.FlyLoop" /* 坦克石头飞行动画循环音效(server.dll 里引擎按这个名字播放) */
#define ROCK_FLY_WAVE	   "player/tank/attack/thrown_missile_loop_1.wav" /* 上面那条 soundscript 实际引用的波形(游戏内松散文件, 213KB) */

/* 技能扣血通报类型: 枚举值必须与 Apex.inc 的 ApexSkillCostType 保持一致(消费方包含 Apex.inc) */
enum ApexSkillCostType
{
	ApexSkillCost_Bhop = 0,	  /* !bhop 开启费 */
	ApexSkillCost_TracEnable, /* !trac 开启费 */
	ApexSkillCost_TracThrow,  /* 跟踪石掷出预扣(命中生还者退还时为负数) */
	ApexSkillCost_BhopDetect, /* 未开启 !bhop 却连续连跳被抓的补扣 */
	ApexSkillCost_PredEnable  /* !pred 开启费(坦克石头轨迹预测) */
}

/* 石头轨迹预测(!pred)的物理参数
   全部取自 Linux 服务端二进制 server_srv.so 的实测(不是猜的):
     * 出石位置 = 坦克 "debris" 骨骼附着点(引擎在 CTankRock::OnRelease 里用
       CBaseAnimating::GetAttachment 取这个点; 这里用左4死钩子提供的
       GetAttachmentVectors(tank, "debris", ...) 取同一个点)。
       实际掷出点确实在这里(调试日志已逐位核对), **但画线起点不用它**: 这个点跟着投掷手臂
       动画走, 站着不动线也会来回抖; 只影响起点位置几十点, 对落点影响可忽略,
       所以画线改用稳定的"眼睛位置 + 前向偏移"(见 GetPredStart)。
       注意: 蓄力期间石头实体本身"并不在手上"——引擎只是把石头 SetParent 到坦克
       (CTankRock::Create 里 FollowEntity(坦克, true), EF_BONEMERGE 的骨骼合并只是
       客户端渲染), 服务端石头的坐标不是出手点, 所以起点也不能用石头坐标。
     * 出石方向 = 坦克眼睛前向 (CBasePlayer::EyeVectors @0x4064D0, 在
       CThrow::UpdateAbility @0x4CF0C1 被调用)
     * 出石初速 = 眼睛前向 * z_tank_throw_force(默认 800) + 坦克自身速度
       (引擎加的是 m_vecAbsVelocity, 偏移 +0x274, 见 0x4CF427; 对没有父实体的玩家
        它与 m_vecVelocity 相等 —— 引擎的 GetAbsVelocity 是"脏标记 + 惰性计算",
        而 SourceMod 直接读属性不会触发那次计算, 所以这里读引擎每帧维护的
        m_vecVelocity, 与引擎行为一致且一定是最新值)
     * 石头重力倍率 m_flGravity = 0.4 (CTankRock::Create 写 +0x2C0),
       即加速度 = sv_gravity * 0.4 (默认 800 * 0.4 = 320 点/秒^2)
     * 石头碰撞盒 ±4 点 (CTankRock::Spawn 写入)
     * 石头凡命中即碎(不反弹, CTankRock::Detonate), 所以只需要算到第一次碰撞 */
#define PRED_HULL_SIZE	   4.0	  /* 石头刚释放时的碰撞盒半径(引擎 CTankRock::Spawn 写 ±4 点) */
/* 石头碰撞盒会随飞行时间长大: CTankRock::ProximityThink (throw.cpp:626-641)
   MinSize=4 / FullSize=16 / GrowInterval=0.5 秒 —— 线性长到 ±16 之后固定。
   以前这里用固定 ±4, 中远距离(>0.5 秒)会"穿过"实际会蹭到的墙角/箱角。 */
#define PRED_HULL_FULL_SIZE  16.0 /* 飞行满 0.5 秒后的碰撞盒半径(引擎值 ±16 点) */
#define PRED_HULL_GROW_TIME  0.5  /* 从 ±4 长到 ±16 所用时间(秒) */
#define PRED_ROCK_RADIUS_DEF 100.0 /* z_tank_rock_radius 的引擎默认值(throw.cpp:42) */
#define PRED_FALLBACK_SPEED 800.0 /* 取不到 z_tank_throw_force 时的兜底出石初速 */
#define PRED_PHYS_STEP	   0.02	  /* 物理推进步长(秒): 越小越不容易漏掉薄墙 */
#define PRED_BEAM_LIFE	   0.055 /* 每段光束存活时间(秒): 配合 tank_pred_emit(0.033s) 只叠 1~2 份,
									   刚好连成一条线. 太长会叠出一堆残影(服务器 100tick, 每帧都发的话叠 4~8 份) */
#define PRED_BEAM_SPRITE   "materials/sprites/laserbeam.vmt"
#define PRED_WINDOW		   1.2	  /* 坦克起手扔石后, 预测线最多持续多久(秒); 掷出/取消/超时都会结束 */
#define PRED_MIN_STEP_DIST 2.0	  /* 一步推进不足这个距离就当成"起点自撞(startsolid)"处理, 不算命中 */
#define PRED_SEG_MAX	   64	  /* tank_pred_seg 上限, 也是画线采样点数组尺寸 */
/* 起点自救: 合成出来的起点若插在实心几何里(脚下地面/楼梯/墙角)或贴着地面, 这里往上抬着找空域。
   每次抬 PRED_START_LIFT_STEP 点, 最多抬 PRED_START_LIFT_TRIES 次; 仍不行就退回眼睛锚点
   (见 Pred_FixStart)。只在起点确实不可用时才生效, 正常起点一个坐标都不改。
   PRED_START_CLEAR: 起点正下方要求的最低净空(点), 比"一步推进阈值"略大, 保证第一步不会擦地。 */
#define PRED_START_LIFT_STEP  16.0
#define PRED_START_LIFT_TRIES 8
#define PRED_START_CLEAR	  6.0
/* 世界几何那一次碰撞检测用的掩码: MASK_SOLID 去掉 CONTENTS_MONSTER
   —— 石头的碰撞是 MASK_SOLID 级别, 但会从感染者/普通僵尸身上穿过去(实战验证: 预测在这儿停下而石头继续飞),
   所以感染者不算阻挡; 生还者单独用射线查(见 Pred_SurvivorFilter) */
#define PRED_WORLD_MASK	   ((MASK_SOLID & ~CONTENTS_MONSTER) & ~CONTENTS_PLAYERCLIP)
#define PRED_FORCE_INTERVAL 0.15  /* 即使瞄准/位置完全没变, 也至少这么久重算一次抛物线 */
#define PRED_VIS_UP		   0.0	  /* 画线视觉偏移: 向下让开视线(参考 miwuki 的 Offset_Up) */
#define PRED_OFF_MAX	   150.0 /* 出手偏移的安全上限(点): 实测三种姿势为 41/92/109, 超过这个值一定是取样出了问题,
								   直接夹住, 免得预测线被拉到脚下/天上 */
#define PRED_OFF_SAMPLE_TOL 60.0  /* 同姿势的出手偏移样本与均值差超过这个值(点)就丢弃, 防止被异常样本带偏 */
#define PRED_IMPACT_LIFT   2.0	  /* 落点标记抬高一点, 免得插进地面看不见(参考 miwuki 光圈) */
#define PRED_MARK_WIDTH	   2.0	  /* 落点竖线(光柱)的粗细: 细一点更像"升天光柱" */
#define PRED_MARK_R		   0
#define PRED_MARK_G		   140
#define PRED_MARK_B		   255
#define PRED_COLOR_R	   255
#define PRED_COLOR_G	   96
#define PRED_COLOR_B	   0

/* tank_pred_debug 档位 */
#define PRED_DEBUG_OFF	  0 /* 关 */
#define PRED_DEBUG_KEY	  1 /* 关键事件: !pred 命令结果、掷出时的预测/实际对比 */
#define PRED_DEBUG_FULL	  2 /* 详细: 起手/结束、贴图索引、画了几段、命中与否(写日志+发给玩家) */

/* 调试日志版本标记: 进服看服务器日志里这一行就知道跑的是哪个 build */
#define PRED_BUILD		  "2026-12-10-nearblast-hullgrow"

Handle g_hFwdSkillCost;
Handle g_hFwdTracRockHit;

bool   IsBhop[MAXPLAYERS + 1];
bool   IsTrac[MAXPLAYERS + 1];
bool   IsPred[MAXPLAYERS + 1];

int	   Dir[MAXPLAYERS + 1];
int	   Posture[MAXPLAYERS + 1];
int	   BhopLim[MAXPLAYERS + 1];
int	   TracLim[MAXPLAYERS + 1];
int	   PredLim[MAXPLAYERS + 1];

/* 坦克连跳检测(参考 lilac_bhop.sp 的连跳判定) */
int	   BhopBtn[MAXPLAYERS + 1];	   /* 上一帧按键快照(检测 IN_JUMP 按下沿) */
int	   BhopTick[MAXPLAYERS + 1];   /* 下一次连跳允许的最小 tick(lilac: next_bhop) */
int	   BhopChain[MAXPLAYERS + 1];  /* 当前连续完美连跳次数(lilac: perfect_bhops) */


/* -----------------------------------------------------------
	坦克视野(原独立插件 l4d2_tank_vision.sp, 已合并回本插件)
	-----------------------------------------------------------
	为什么必须自己算「看得见」—— 1.7.7 更正: 这句以前写反了
	  旧注释(1.7.6 及以前)说: “玩家控坦克时引擎那条 CheckEnemySightings 一次都不跑,
	  它属于 AI think, 只有 AI 控特感才走, 玩家坦克的 m_frustration 是无条件累加的”。
	  **这是错的**(泄露源码 + 现版二进制双平台都核实过):
	    CTerrorPlayer::PostThink() 会调用 CheckEnemySightings(), 对所有存活玩家都跑,
	    不限 AI; 引擎在 UpdateZombieFrustration() 里正是用它刷新的 m_threatInLOSTimer
	    来决定涨不涨怒气(GetTimeSinceThreatInLOS() > z_frustration_los_delay)。
	  也就是说: **引擎本来就有“看得见就不涨”的行为**, 玩家坦克同样享受。
	  旧的错误前提导致插件用一套更严的口径(±45° 锥 + 阶梯范围)去“补”一个本来已经存在的
	  判定, 于是出现了“引擎认为看得见、插件硬扣” —— 用户报的两个现象(转身掉控、
	  c5m2/c4m4 远距离掉控)都是这么来的。
	  1.7.7 起默认 l4d2_tankvision_los_source=1: 直接读引擎的 m_threatInLOSTimer,
	  与引擎口径完全一致。
	  插件仍然需要“干预”的部分只剩: 看得见时**冻结**怒气(只挡住继续涨, 不清 0, 见 1.7.5),
	  以及“跟踪石命中 / 存活满门限”这两个自定义扣控加成(见下面“扣控”说明)。

	判定口径(l4d2_tankvision_los_source=1, 默认, 与引擎一致):
	  看得见 = 引擎记录的「最后看见生还者时刻」距今 <= z_frustration_los_delay(本服 1.2 秒)
	  而引擎刷新那条记录的路径是(TargetScan(this, team, 2.0f, 10000.0f)):
	    * 朝向: 不限制(aimTolerance=2.0 -> m_closeDot=-1.0, 只有正后方点积恰为 -1 除外)
	    * 距离: 10000
	    * 视线: IsAbleToSee(DISREGARD_FOV), 再叠雾(IsHiddenByFog)与 nav 暗区过滤
	  因此 1.7.7 不再使用下面的朝向锥/阶梯范围做判定(阶梯只在 los_source=0 时还生效)。
	  雾那一层由 l4d2_tankvision_los_ignore_fog(默认 1)兜底: 引擎说看不见时再补一次
	  不含雾的纯几何判定, 免得 fogend 只有 1200~2500 的地图把远距离视线判成看不见。
	  ⚠ 这个兜底**比引擎略宽松**, 两处差异要心里有数:
	     * 引擎的 ComputeLOS 会被"非战斗角色但阻挡视线"的实体挡住(CTraceFilterNoCombatCharacters
	       会放过它们, 但 MASK_OPAQUE 会被它们挡), 插件的射线只让世界几何体挡;
	     * 引擎还有 nav 暗区(SPAWN_OBSCURED + nav_obscure_range 默认 400)那一层, 插件没有。
	  换句话说: 兜底只用来抵消"雾"这一层, 不是"完全复刻引擎"。想严格按引擎就把
	  l4d2_tankvision_los_ignore_fog 设 0。

	判定口径(l4d2_tankvision_los_source=0, 旧口径, 保留兼容):
	  距离  : 坦克眼睛 -> 生还者眼睛 <= 当前档位范围(范围按存活时长阶梯收紧)
	  朝向锥: l4d2_tankvision_min_fov_dot(默认 -1 = 不限朝向; 旧版固定 0.7≈±45°)
	  视线  : MASK_VISIBLE 射线, 只让世界几何体挡(忽略所有客户端实体)
	  宽限  : 连续看不见超过 l4d2_tankvision_los_delay 才开始扣控

	扣控规则(2026-11 需求, 最终版):
	  * 接管门槛: 坦克存活满 start_time(默认 240 秒 = 4 分钟)之后, 插件才开始接管控制权;
	    4 分钟之前完全不接管(那段是游戏原生的 5%/秒);
	  * 可见范围(插件判定用): 默认 range(2000); 4.5 分钟 1000 -> 5.5 分钟 750 -> 6.5 分钟 500;
	  * 插件判定"看不见生还者"时, 先分清是谁判定的:
	      a) 游戏自己也在掉怒气(引擎判定看不到) -> 用游戏原生的掉控节奏, 插件不插手;
	      b) 游戏判定"看得见"(怒气不涨)、只有插件判定看不见 -> 由插件强制扣控;
	  * 插件强制扣控的速率(四种情况, 叠加):
	      正常 5% | 存活满 4 分钟 +1% -> 6% | 跟踪石命中 +1% -> 6% | 两者都有 7%;
	  * 按游戏掉控频率(每秒一笔)写入 m_frustration; 已经掉控后本命闩锁, 再看到生还者也不回控。
	  * 看得见只“停扣”, 不“回满”(1.7.5): 怒气冻结在进入看得见那一刻的读数, 只有引擎/控制权
	    插件真的复位时才跟着往下走; 本模块任何路径都不把怒气写小、更不清 0。冻结点以上不再
	    涨, 所以看不见时怒气会从冻结点继续涨到 100 -> 引擎自己的 tank_frustrated 掉控照常生效。
	  * 两条秒数提示各说各的语义(1.7.5): “视野范围阶梯门槛”(t1/t2/t3_time) 只决定多远算看得见;
	    “接管门槛”(start_time) 只决定插件从第几秒开始扣控制权。提示里两个数字都带标签, 不混用。
	  * 1.7.7: los_source=1(默认)下阶梯范围与朝向锥都不参与判定, 所以也**不再播报"范围收紧"**
	    (播了会让人以为判定被收窄, 实际根本没用它 —— 这正是用户困惑的来源之一)。
	  * 与引擎“取大”, 不叠加(1.7.6): 玩家坦克的怒气是引擎每秒 +5 累加的, 只要
	    force_blind=1 引擎就一定在涨; 插件这一笔只在**更靠前**时才写上去(iWant > iMeter),
	    落后时只抬这一笔要写的值、不改插件自己的累加器 —— 所以面板上的速度是
	    max(引擎, 插件) 而不是 engine + plugin(后者会让实际掉控时间砍半)。
	  * 每次写怒气都会按 l4d2_tankvision_write_log(默认 1=开)记一条 `[tankvision-write]` 日志:
	    服务器本地时间 + GetGameTime 秒数 + 玩家/客户端号 + 旧值->新值 + delta + 速率来源 + 原因。
----------------------------------------------------------- */
#define APEX_TV_ENABLE		28	/* 1=接管(看得见不掉控/看不见按阶梯扣) 0=关闭(原版) */
#define APEX_TV_RANGE		29	/* 基准可见范围(单位), 0=无限 */
#define APEX_TV_DOT			30	/* 朝向锥: 视线点积下限 */
#define APEX_TV_INTERVAL	31	/* 判定间隔(秒) */
#define APEX_TV_DEBUG		32	/* 0=安静 1=每秒一条 2=再加范围/扣控日志 */
#define APEX_TV_T1_TIME		33
#define APEX_TV_T1_RANGE	34
#define APEX_TV_T2_TIME		35
#define APEX_TV_T2_RANGE	36
#define APEX_TV_T3_TIME		37
#define APEX_TV_T3_RANGE	38
#define APEX_TV_NOTIFY		39	/* 范围收紧/开始扣控时通知全体玩家 */
#define APEX_TV_STEP		40	/* 每格基础幅度(%), <=0 自动读 tankcontrol_trac_base */
#define APEX_TV_SEEN_CLEAR	41	/* 看得见时是否"冻结"怒气(1=冻结: 停止继续扣控但绝不清 0/不回满; 0=完全不写怒气) */
#define APEX_TV_START_TIME	42	/* 存活满多少秒后插件才接管控制权(默认 210 = 3.5 分钟) */
#define APEX_TV_ALIVE_TIME	43	/* 存活满多少秒后每秒多扣 1(默认 240 = 4 分钟) */
#define APEX_TV_ALIVE_EXTRA	44	/* 存活满门限后每秒多加的百分点(默认 1) */
#define APEX_TV_TRAC_EXTRA	45	/* 跟踪石命中后每秒多加的百分点(默认 1) */
#define APEX_TV_FORCE		46	/* 0=游戏在掉控时让位 1=不管游戏, 插件总是强制按速率扣 */
#define APEX_TV_GATE		47	/* 0=不碰引擎内存 1=强制打开闸门 2=只在扣满100时打开 */
#define APEX_TV_FORCE_DROP	48	/* 1=扣满100且引擎不判掉控时, 由插件走原生换控(备用) */
#define APEX_TV_FORCE_BLIND	49	/* 1=插件判定看不见时, 把引擎的"最后看见时间"写老, 让引擎自己走原生掉控 */
#define APEX_TV_WRITE_LOG	50	/* 1=记录插件每一次写坦克控制权(时间/新旧值/delta/原因) 0=关; 与 debug 无关 */
#define APEX_TV_LOS_SOURCE	51	/* "看得见"用谁的口径: 1=引擎(读 m_threatInLOSTimer, 见 1.7.7) 0=插件几何(旧口径) */
#define APEX_TV_LOS_DELAY	52	/* "看不见"要持续多久才算真看不见(-1=跟随引擎 z_frustration_los_delay) */
#define APEX_TV_MIN_FOV_DOT	53	/* 朝向锥下限(只对 los_source=0 生效; -1=不限朝向, 与引擎等价) */
#define APEX_TV_LOS_IGNORE_FOG	54	/* 1=引擎判定看不见时再补一次纯几何判定(不含雾), 治大视野地图误判 */
#define APEX_TV_LOS_FOG_RANGE	55	/* 雾兜底的判定距离(默认 10000 = 引擎坦克扫描的 MaxRange; 0=不限) */

/* 石头轨迹预测: 对齐引擎真实命中判定的三处补强(详见 Apex.sp 预测段的 PRED_* 注释) */
#define APEX_PRED_NEAR		56	/* 1=预测里计算 z_tank_rock_radius 近炸半径(引擎真正的主要命中方式) 0=只算命中盒 */
#define APEX_PRED_HULL_GROW	57	/* 1=碰撞盒按飞行时间 4->16 长大(与 CTankRock::ProximityThink 一致) 0=固定 ±4 */
#define APEX_PRED_OFF_LEARN	58	/* 1=按姿势学习出手偏移(不依赖 tank_pred_debug) 0=只用起手快照 */

/* cvar 数组尺寸由"最大编号 + 1"推出, 不再靠人工对齐: 以后加 cvar 只改上面的编号即可。
   声明必须放在编号定义之后(所以它在文件中部而不是变量区), 否则宏还没展开。 */
#define APEX_MAX_CVARS	(APEX_PRED_OFF_LEARN + 1)
ConVar Apex[APEX_MAX_CVARS];

/* 引擎原始 m_frustration: 0 -> 100 累加, 到顶即掉控(把坦克交给 AI) */
#define TV_FRUSTRATION_MAX	100
/* "看得见冻结怒气"的安全阀(1.7.5): 一个判定周期(interval 0.05~1.0 秒)里引擎自己最多涨
   ~5~7 点(原生速率), 所以"涨幅 <= 这个值"才认为是引擎的正常累积、可以挡回去继续冻结;
   一次涨幅比它更大 = 引擎/别的插件确实消耗了控制权(例如强制换控前的写入), 这种情况一律
   接受新值、只把冻结点抬高, 绝不把控制权补回去 —— 这就是用户要求的"不回满"。 */
#define VISION_SEEN_HOLD_TOL	10

ConVar g_hTankVisionControlAfter;    /* tankcontrol_trac_after: 跟踪石命中后的加速持续时间(0=到死亡/交接) */
ConVar g_hZFrLosDelay;               /* 1.7.7: z_frustration_los_delay 的句柄缓存(引擎的"看见宽限") */

Handle g_hTVGateConf;						/* gamedata: CTerrorPlayer 怒气闸门偏移 */
/* 1.7.7: 修正偏移错位(源码 + 现场反汇编双重复核, 详见文件头 1.7.7 注释)。
   真正的"怒气闸门" = m_frustrationTimer.m_timestamp = m_frustration + 0xC:
     win   m_frustration +0x3A8C -> +0x3A98 = 15000
     linux m_frustration +0x3A78 -> +0x3A84 = 14980
   旧值 14984(+0x3A88) 在 win 上是布尔 byte 标志, 14992(+0x3A90) 在 linux 上是另一个
   IntervalTimer 对象起点(往那里写 float 会踩坏它的 vptr)。

   ⚠ 这里**故意不再写死平台默认值**: SourcePawn 没有 _WIN32 / __linux__ 这类预定义宏
   (实测 spcomp 1.12 两个宏都不存在), 写 #if 平台分支只会永远走同一支 —— 那比没有更危险。
   所以改成"gamedata 读到才算数": 两个偏移的默认值都是 0, 只有 GameConfGetOffset 成功
   才置 g_bTVOffsetsValid, 所有依赖这两个偏移的路径(开闸门 / 强制致盲 / 读引擎计时器)
   都会先看这个标志。gamedata 丢了就自动退回几何口径, 绝不会往错误的地址上读写。 */
int    g_iTVGateOffset = 0;					/* 0 = 未从 gamedata 读到; 见 g_bTVOffsetsValid */
int    g_iTVLastSeenOffset = 0;				/* 「最后看见生还者时刻」= m_threatInLOSTimer.m_timestamp */
bool   g_bTVOffsetsValid;					/* 两个偏移都从 gamedata 成功读到(否则不碰引擎内存) */
bool   g_bTVGateLogged[MAXPLAYERS + 1];		/* 该坦克已经记过"闸门已打开"日志 */
float  g_fVisionEngAcc[MAXPLAYERS + 1];		/* 引擎怒气速率统计: 窗口内增量 */
float  g_fVisionEngSpan[MAXPLAYERS + 1];	/* 引擎怒气速率统计: 窗口时长 */
float  g_fVisionEngRate[MAXPLAYERS + 1];	/* 引擎怒气速率(%/秒, 每 2 秒结算一次) */

Handle g_hTankVisionTimer;
float  g_fTankCtrlStart[MAXPLAYERS + 1];   /* 该玩家拿到坦克(开始跟踪)的时刻, 0=没在跟踪 */
float  g_fVisionAliveBias[MAXPLAYERS + 1]; /* 调试指令额外加的存活秒数(不改真实起点, 避免把起点算成负数) */
float  g_fVisionRangeMark[MAXPLAYERS + 1]; /* 已通知过的范围(-1=还没观察过这辆坦克) */
bool   g_bVisionDropped[MAXPLAYERS + 1];   /* 这一段控制权已经掉控: 之后一律不再写怒气(同一玩家二控时按新段解开) */
float  g_fVisionDroppedAt[MAXPLAYERS + 1]; /* 掉控闩锁置位的时刻(用来区分"新的一段控制权"和"引擎刚把控制权还回来") */
int    g_iVisionSegment[MAXPLAYERS + 1];   /* 当前是这条坦克命的第几段控制权(0=没在跟踪, 1=一控, 2=二控及以上) */
bool   g_bVisionWroteFull[MAXPLAYERS + 1]; /* 怒气已被我们写到 100(但引擎还没真掉控, 出生保护期常见) */
bool   g_bVisionDropTried[MAXPLAYERS + 1]; /* 已经尝试过插件强制掉控 */
float  g_fVisionFullAt[MAXPLAYERS + 1];    /* 怒气第一次满 100 的时刻 */
float  g_fVisionUnseenAt[MAXPLAYERS + 1];  /* 本轮“看不见”开始时刻(0=看得见/未跟踪) */
bool   g_bVisionPenalty[MAXPLAYERS + 1];   /* 是否已经进入“扣控制权”状态 */
bool   g_bVisionAnnounced[MAXPLAYERS + 1]; /* 该坦克已经全服播报过“插件接管控制权”(每辆坦克只播一次, 与 penalty 的反复切换无关) */
bool   g_bVisionTracHit[MAXPLAYERS + 1];   /* 这辆坦克的跟踪石命中过生还者(加成状态) */
float  g_fVisionTracAt[MAXPLAYERS + 1];    /* 跟踪石命中时刻(tankcontrol_trac_after>0 时用来算到期) */
int    g_iVisionMeter[MAXPLAYERS + 1];     /* 上次观察到的怒气原始值(不含本插件自己的写入) */
float  g_fVisionEngineAt[MAXPLAYERS + 1];   /* 上次观察到"引擎自己让怒气上涨"的时刻(判游戏是否在掉控) */
float  g_fVisionMeterF[MAXPLAYERS + 1];     /* 插件接管时的怒气读数(浮点): 每秒 += 速率, 直接覆盖写 m_frustration */
float  g_fVisionSeenHold[MAXPLAYERS + 1];   /* 看得见期间的"怒气冻结值"(-1 = 这一段还没建立): 只挡住继续涨, 绝不往上补 */
float  g_fVisionLosSeenAt[MAXPLAYERS + 1];  /* 1.7.7 los_source=0 旧口径用: "连续看不见"的**起始时刻**(0=当前看得见/计时未开), 用来算 los_delay 宽限 */
float  g_fVisionPayAt[MAXPLAYERS + 1];      /* 上次"插件强制扣控"的时刻(与游戏掉控频率一致: 每秒一笔) */
float  g_fVisionSampleAt[MAXPLAYERS + 1];  /* 上次结算时刻 */
float  g_fVisionChatAt[MAXPLAYERS + 1];    /* 每秒一条调试日志的节流 */
float  g_fVisionRangeOverride;             /* 测试指令强制的可见范围(<=0 = 不强制) */
float  g_fVisionRangeOverrideUntil;        /* 强制范围的到期时刻(0 = 不过期) */

/* 存活计时的口径是"一辆坦克", 不是"一个控制者":
   同一辆坦克换控制者时(给克 / 掉线换人 / 同一玩家回控 = 二控), 存活秒数必须接着算
   (否则 start_time / alive_time / 阶梯范围这些"按时间生效"的规则每次重新拿到控制权
   都从头开始 = 时间相关的控制权消耗量失效); 只有新 spawn 的一辆坦克才从 0 开始。
   交接信息有两条通道: 交接钩子点名的 carry(控制权交接), 以及"坦克暂时没人控"时
   留下的孤儿记录(掉控瞬间到下一个控制者接手之间); 两条都不成立时由下面的"坦克生命期
   记录"兜底(同一玩家二控主要靠它)。 */
#define VISION_CARRY_WINDOW	 10.0			   /* 交接钩子(carry)与"同一个人回控"的有效窗口(秒), 过期作废 */
float  g_fVisionCarryAlive[MAXPLAYERS + 1];	   /* 交接钩子交给某个新控制者的"已存活秒数" */
float  g_fVisionCarryAt[MAXPLAYERS + 1];	   /* 上面这条记录的写入时刻(过期校验用) */
bool   g_bVisionCarryValid[MAXPLAYERS + 1];	   /* 该玩家有一条待接手的存活秒数 */
float  g_fVisionOrphanAlive;				   /* 坦克暂时没人控时留下的已存活秒数(等下一个控制者) */
float  g_fVisionOrphanAt;					   /* 上面这条记录的写入时刻(过期校验用) */
bool   g_bVisionCarriedOut[MAXPLAYERS + 1];	   /* 这个控制者的存活秒数已经通过交接钩子交出去了, 不要再存孤儿 */


/* 孤儿记录的有效窗口: 比 carry 窗口短得多。孤儿记录全局只有一份(拿不到"坦克实例"的 id),
   12v12 同时有两辆坦克时窗口越长越容易把另一辆坦克的存活秒数接过来(存活时间突然跳变);
   "掉控 -> AI -> 接手"整条链路通常发生在 1~2 帧内, 3 秒足够, 所以这里收紧。 */
#define VISION_ORPHAN_WINDOW	 3.0
int    g_iVisionOrphanSrc;					   /* 写这条孤儿记录的 client(0=来源未知, 任意控制者可接) */

/* 孤儿记录的"放宽窗口": 坦克在 AI 手里等分配 / 等 stasis 结束时可能持续几秒,
   所以"拿到放手旁证"时把有效窗口放宽到这个值; 没有旁证仍用上面的 3 秒。
   旁证 = ①引擎的坦克传递次数在留记录后又 +1 过(见 L4D2Direct_GetTankPassedCount)
          ②场上正有一辆 AI 坦克带着遗传下来的存活计时。
   ⚠ 这两条旁证对"同一玩家二控"不成立(同一个人回控不一定有下一位玩家、传递次数也不一定变),
   所以本插件**不依赖**它们来判断二控: 二控走的是下面"坦克生命期记录"里
   "同一 client 名下记录还开着 = 同一辆坦克"那条判据。 */
#define VISION_ORPHAN_TAKEOVER_WINDOW	8.0
int    g_iVisionOrphanPass = -1;			   /* 留这条孤儿记录时的"坦克传递次数"(-1=未知) */
bool   g_bVisionPassNative;					   /* L4D2Direct_GetTankPassedCount 是否可用(可选 native) */

/* =============================================================================
   坦克存活计时(续, 见下面的 "坦克生命期记录" 说明):
   1.7.2 的 carry / 孤儿 两条桥都要求"交接那一刻旧控制者的 per-client 计时还在",
   但 0.25 秒轮询一看到某个 client 不再是坦克就 VisionClearTracking 把它清成 0,
   所以每一次"重新拿到控制权"(含同一玩家二控)都拿不到秒数。这里再挂一层与控制者
   完全解耦的"一辆坦克活了多少秒"记录槽: 开始时刻可以是负数(地图刚加载 + 已存活很久),
   只有"坦克死了 / 回合作废 / 被另一位接手"才结束。
   ============================================================================= */
#define VISION_LIFE_MAX				  4		  /* 记录槽数: 12v12 同时两辆坦克够用 */
#define VISION_LIFE_ADOPT_WINDOW	  5.0	  /* "另一位控制者"来接这条记录时的有效窗口(秒).
												 只用于"换人"这一路(掉线换人 / 给克), 因为换人链路
												 都在 1~2 秒内完成; 窗口放宽反而会把已经结束的坦克命
												 接给新 spawn 的坦克.
												 **同一 client 回控(二控)不走这个窗口**, 见 VisionLifeAdopt ① */
/* 同一玩家二控: "引擎/控制权插件把怒气复位了"就是重新拿到控制权的证据。
   与掉控闩锁置位至少隔这么久才算新的一段(避免"插件写满 100 -> 引擎掉控 -> 引擎立刻
   把控制权还回来"这种抖动被当成二控, 反复互相顶)。 */
#define VISION_SEGMENT_RENEW_MIN	  1.0
float  g_fVisionLifeStart[VISION_LIFE_MAX];	  /* 这条坦克命的开始时刻(GetGameTime - 已存活秒数) */
float  g_fVisionLifeSeen[VISION_LIFE_MAX];	  /* 最近一次确认"这条命还在"的时刻 */
int	   g_iVisionLifeOwner[VISION_LIFE_MAX];	  /* 最近一次控这辆坦克的 client(可以是 AI 坦克, 0=未知) */
int	   g_iVisionLifeSeg[VISION_LIFE_MAX];	  /* 这条坦克命已经被这个 client 控到第几段(换人接手时归 0) */
int	   g_iVisionLifeLastHuman[VISION_LIFE_MAX]; /* 这条坦克命上一位"真人"控制者(用来区分"A->AI->A 还是二控"和"A->B 换人") */
bool   g_bVisionLifeOpen[VISION_LIFE_MAX];	  /* 槽位是否有效(用独立标记, 因为开始时刻允许为负) */
bool   g_bVisionLifeAI[VISION_LIFE_MAX];	  /* 最近的控者是 AI 坦克(掉控后引擎接管那一段) */
int	   g_iVisionLifeOf[MAXPLAYERS + 1];		  /* client -> 记录槽(-1 = 该 client 名下没有记录) */

/* -----------------------------------------------------------
	跟踪石平衡功能(原 l4d_tracerock.sp 新增功能迁移至此)
----------------------------------------------------------- */
bool  g_bHasTracePlugin;					  /* l4d_tracerock.smx 是否已加载(未加载时跟踪功能不存在) */
bool  g_bLateLoad;
bool  g_bTraceRock[TRAC_ROCK_MAX + 1];		  /* 该 tank_rock 是否为跟踪石 */
float g_fRockDamage[TRAC_ROCK_MAX + 1];		  /* 跟踪石累计承受的伤害 */
int	  g_iRockCharge[TRAC_ROCK_MAX + 1];		  /* 掷出该跟踪石时已扣的血量(命中生还者则退还) */
int	  g_iLastTracTarget[MAXPLAYERS + 1];	  /* 该坦克上一发跟踪石命中的生还者(禁止连续命中同一人) */

/* -----------------------------------------------------------
	石头轨迹预测(!pred)状态
----------------------------------------------------------- */
/* 坦克出生提示: 一次性推 7 条聊天会被聊天框挤掉(只看到最后一条), 所以按 0.35 秒一条逐条发 */
int	   g_iHintLine[MAXPLAYERS + 1];
bool   g_bHintActive[MAXPLAYERS + 1];
int	   g_iHeldRock[MAXPLAYERS + 1]; /* 该坦克当前握在手里(还没掷出)的 tank_rock 的 entref, 无则 INVALID_ENT_REFERENCE */
int	   g_iBeamSprite;				/* materials/sprites/laserbeam.vmt 的预缓存索引 */
float  g_fPredLogAt[MAXPLAYERS + 1];	/* 调试日志节流时间戳 */
float  g_fPredTestUntil[MAXPLAYERS + 1]; /* !predtest 测试线截止时间(任何玩家可用) */
float  g_fPredUntil[MAXPLAYERS + 1];	 /* "坦克正在扔石头"窗口截止时间(由起手动作开启, 掷出/超时结束) */
bool   g_bPredActive[MAXPLAYERS + 1];	 /* 上一帧是否处于扔石过程(用于只记一次开始/结束日志) */
/* 按投掷姿势学到的"出手偏移"(车身坐标系: 右/上/前), 下标 = 动作号-48 (49/50/51 -> 1/2/3);
   0 号槽 = 本发起手瞬间的快照。用固定值而不是实时跟随手臂, 线才不会跟挥臂动画一起摆。 */
float  g_fPredPoseOff[MAXPLAYERS + 1][4][3];
bool   g_bPredPoseOk[MAXPLAYERS + 1][4];
int	   g_iPredPoseSlot[MAXPLAYERS + 1];
float  g_fPredVelSmooth[MAXPLAYERS + 1][3]; /* 坦克自身速度平滑值(同样在车身坐标系里) */
bool   g_bPredVelInit[MAXPLAYERS + 1];
float  g_fPredDbgUntil[MAXPLAYERS + 1];	/* 逐帧抖动诊断的输出截止时间 */
float  g_fPredEmitAt[MAXPLAYERS + 1];	/* 上次发射光束的时间(用于发射节流) */
float  g_fPredLockout[MAXPLAYERS + 1];	/* 掷出后的锁定期: 收招阶段引擎还会重选投掷动作, 这段时间不许重开窗口 */
bool   g_bPredStartLogged[MAXPLAYERS + 1];
float  g_fPredPrevStart[MAXPLAYERS + 1][3];
float  g_fPredPrevAng[MAXPLAYERS + 1][3];
float  g_fPredPrevVel[MAXPLAYERS + 1];
bool   g_bPredSmoothInit[MAXPLAYERS + 1];
/* 抛物线缓存: 每帧只重发光束, 重算按 tank_pred_interval 节流(参考 miwuki 的 Calc_Interval)。
   缓存的就是"画线用的采样点", 所以一帧的重发光束开销是固定的十几段, 不含任何 trace。 */
float  g_fPredDraw[MAXPLAYERS + 1][PRED_SEG_MAX + 1][3]; /* 采样后的线段端点 */
int	   g_iPredDrawCount[MAXPLAYERS + 1];				 /* 端点数(>=2 才画) */
float  g_fPredImpact[MAXPLAYERS + 1][3];				 /* 命中点(落点标记用) */
bool   g_bPredHasImpact[MAXPLAYERS + 1];				 /* 是否真的撞到东西(没撞就不画落点标记) */
bool   g_bPredNearHit[MAXPLAYERS + 1];					 /* 本发落点是"近炸半径"判出来的(而不是命中盒/几何) */
float  g_fPredCalcAt[MAXPLAYERS + 1];					 /* 上次重算时间 */
float  g_fPredImpactTime[MAXPLAYERS + 1];			 /* 预测的飞行时间(命中时刻, 没命中=最长预测时间) */
int	   g_iPredHitEnt[MAXPLAYERS + 1];				 /* 预测停在哪: 命中的实体索引(0=世界) */
/* 隐形物理阻挡体名单(env_physics_blocker): 只挡物理道具, 石头直接穿过去, 所以预测里要忽略。
   在真实命中时按类名学习, 学到一个就记下来, 之后所有 trace 的过滤器都会跳过它 */
bool   g_bPredIgnoreEnt[2049];
int	   g_iPredIgnored;
bool   g_bPredMarkLogged[MAXPLAYERS + 1];		 /* 本发是否已经记过"落点标记"日志 */
int	   g_iPredSeq[MAXPLAYERS + 1];				 /* 本发的投掷动作号(49/50/51 = 不同姿势) */
float  g_fPredGravity[MAXPLAYERS + 1];			 /* 本次计算用的重力(调试: 确认 sv_gravity*倍率) */
/* 石头实飞记录(调试用): 掷出后逐帧采位置, 石头碎裂时打印"实际落点/实飞时间"与预测的对比 */
int	   g_iFlyRock[MAXPLAYERS + 1];					 /* 在飞的石头 entref */
bool   g_bFlyActive[MAXPLAYERS + 1];
float  g_fFlyStartTime[MAXPLAYERS + 1];
float  g_fFlyLastPos[MAXPLAYERS + 1][3];
float  g_fFlyPredPos[MAXPLAYERS + 1][3];
float  g_fFlyPredTime[MAXPLAYERS + 1];
bool   g_bFlyPredHit[MAXPLAYERS + 1];
float  g_fPredLastStart[MAXPLAYERS + 1][3];				 /* 上次重算时的起点 */
float  g_fPredLastVel[MAXPLAYERS + 1][3];				 /* 上次重算时的初速 */
float  g_fPredLastAng[MAXPLAYERS + 1][3];				 /* 上次重算时的瞄准角度 */
ConVar g_hSvGravity;				/* sv_gravity: 石头重力 = sv_gravity * 0.4 */
ConVar g_hThrowForce;				/* z_tank_throw_force: 石头出石初速 */
ConVar g_hRockRadius;				/* z_tank_rock_radius: 石头近炸半径(引擎默认 100 点) */
ConVar g_hZDifficulty;				/* z_difficulty: 简单难度下近炸半径 ×0.75(与引擎一致) */
ConVar g_hCollIncapRock;			/* collision_tankrock_incap: 1=石头穿过倒地生还者(预测线也要穿过) */

/* 近炸判定的候选生还者列表: 每次 Pred_Calc 开头建一次, 逐步只做距离计算(避免每步都扫玩家) */
int	  g_iPredCandCount;
int	  g_iPredCandTank;						   /* 建表时的投掷坦克(近炸视线过滤器要排除他) */
float g_fPredNearRadius;					   /* 本发的近炸半径(每发算一次: 读 cvar + 难度修正不该进内层循环) */
int	  g_iPredCandSurvivor[MAXPLAYERS + 1];
float g_fPredCandCenter[MAXPLAYERS + 1][3];
ConVar g_hTankSwapMenuSecs;			/* l4d2_tank_swap 的 l4d_tankswap_menudisplay(选克面板显示秒数), 取不到时按 5 秒 */

public Plugin myinfo =
{
	name		= PLG_NAME,
	author		= PLG_AUTH,
	description = PLG_DESC,
	version		= PLG_VERS,
	url			= PLG_URLS,


}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	MarkNativeAsOptional("TankAttackControl_GetThrowSequence");
	MarkNativeAsOptional("GetTankSelection");
	RegPluginLibrary("Apex");
	CreateNative("Apex_IsBhopEnabled", Native_IsBhopEnabled);
	CreateNative("Apex_IsTracEnabled", Native_IsTracEnabled);
	CreateNative("Apex_IsPredEnabled", Native_IsPredEnabled);
	CreateNative("Apex_GetTracBlockedTarget", Native_GetTracBlockedTarget);
	/* 技能扣血 forward: 把不经由伤害事件的技能扣血/退还告知伤害统计类插件(如 tank_damage) */
	g_hFwdSkillCost = CreateGlobalForward("Apex_OnSkillCostCharged", ET_Ignore, Param_Cell, Param_Cell, Param_Cell);
	/* 跟踪石命中 forward: 命中生还者时通知控制权插件(如修改版 l4d_tank_control_eq)做控制权调整 */
	g_hFwdTracRockHit = CreateGlobalForward("Apex_OnTracRockHit", ET_Ignore, Param_Cell, Param_Cell);
	g_bLateLoad = late;

	return APLRes_Success;
}

/* 通报"跟踪石命中生还者": tank = 掷石坦克, victim = 被命中的生还者 */
void FireTracRockHit(int tank, int victim)
{
	/* 坦克视野的"跟踪石命中"加成状态(与控制权插件口径一致: 命中后到坦克死亡/交接为止)。
	   这里先记状态再发通知, 保证即使没人监听 forward 加成也生效。 */
	if (tank > 0 && tank <= MaxClients)
	{
		g_bVisionTracHit[tank] = true;
		g_fVisionTracAt[tank]  = GetGameTime();
	}

	if (g_hFwdTracRockHit == null)
		return;

	Call_StartForward(g_hFwdTracRockHit);
	Call_PushCell(tank);
	Call_PushCell(victim);
	Call_Finish();
}

/* 通报技能扣血/退还: cost 为本次血量变化量(扣血为正, 退还为负), 0 不通报 */
void FireSkillCost(int client, ApexSkillCostType type, int cost)
{
	if (g_hFwdSkillCost == null || cost == 0 || !IsValidClient(client))
		return;

	Call_StartForward(g_hFwdSkillCost);
	Call_PushCell(client);
	Call_PushCell(view_as<int>(type));
	Call_PushCell(cost);
	Call_Finish();
}

/* 供 l4d_tracerock.sp 选人使用: 返回该坦克本发跟踪石应排除的生还者(0=无约束) */
public int Native_GetTracBlockedTarget(Handle plugin, int numParams)
{
	int tank = GetNativeCell(1);
	if (tank < 1 || tank > MaxClients)
		return 0;

	return g_iLastTracTarget[tank];
}

public int Native_IsBhopEnabled(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	if (client < 1 || client > MaxClients)
		return 0;

	return IsBhop[client] ? 1 : 0;
}

public int Native_IsTracEnabled(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	if (client < 1 || client > MaxClients)
		return 0;

	return IsTrac[client] ? 1 : 0;
}

public int Native_IsPredEnabled(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	if (client < 1 || client > MaxClients)
		return 0;

	return IsPred[client] ? 1 : 0;
}

public void
	OnPluginStart()
{
	Apex[0] = CreateConVar("l4d2_block_punch_rock", "1", "阻止坦克同时出拳和扔石头 0-不阻止 1-阻止");
	Apex[1] = CreateConVar("l4d2_block_jump_rock", "0", "阻止坦克同时跳跃和扔石块 0-不阻止 1-阻止");
	Apex[2] = CreateConVar("tank_hp", "0", "坦克设置为多少血量? 0=禁用");
	Apex[3] = CreateConVar("tank_bohp_hp", "1500", "开启坦克连跳时扣血量.0为禁用");
	Apex[4] = CreateConVar("tank_trac_hp", "1000", "开启石头追踪时扣血量.0为禁用");
	Apex[5] = CreateConVar("tank_trac_throw_hp", "50", "每掷出一发跟踪石头扣除的自身血量.0为禁用");
	Apex[6] = CreateConVar("l4d_tracerock_health", "40", "跟踪石血量(点). 生还者打掉这些血量即可在空中打碎跟踪石. 0=不接管(用游戏默认血量)");
	Apex[7] = CreateConVar("tank_bhop_detect", "1", "坦克连跳检测: 未开启!bhop技能的坦克成功连跳时补扣技能血量并通报全场 0=禁用 1=启用", _, true, 0.0, true, 1.0);
	Apex[8] = CreateConVar("tank_bhop_detect_count", "10", "连续完美连跳达到该次数即判定为成功连跳(参考liac的min档位).0=禁用", _, true, 0.0);
	Apex[9] = CreateConVar("tank_bhop_detect_air", "0.3", "两次连跳之间的最小滞空时间(秒), 参考liac的air设置(>1.0按1.0算)", _, true, 0.0, true, 1.0);
	Apex[10] = CreateConVar("l4d_tracerock_fly_sound", "2.0", "跟踪石飞行音效最长播放时间(秒): 超时强制停止石头飞行循环音效(防止绕圈时一直响). 0=不处理", _, true, 0.0);
	Apex[11] = CreateConVar("tank_pred_hp", "500", "开启坦克石头轨迹预测(!pred)时扣血量. 0=禁用");
	Apex[12] = CreateConVar("tank_pred_speed", "0", "石头轨迹预测用的出石初速(点/秒). 0=自动取 z_tank_throw_force", _, true, 0.0);
	Apex[13] = CreateConVar("tank_pred_gravity", "0.4", "石头轨迹预测用的重力倍率(加速度 = sv_gravity * 该值). 实测石头为 0.4", _, true, 0.0, true, 10.0);
	Apex[14] = CreateConVar("tank_pred_time", "4.5", "石头轨迹预测的最长飞行时间(秒)", _, true, 0.1, true, 5.0);
	Apex[15] = CreateConVar("tank_pred_seg", "16", "石头轨迹线最多分几段(段数越多越平滑, 也越耗带宽)", _, true, 2.0, true, 64.0);
	Apex[16] = CreateConVar("tank_pred_debug", "0", "石头轨迹预测调试输出: 0=关 1=关键(命令结果/掷出对比/掷出后实际轨迹回显) 2=详细(每次蓄力是否识别/贴图索引/画线详情)", _, true, 0.0, true, 2.0);
	Apex[17] = CreateConVar("tank_pred_width", "3.0", "石头轨迹线宽度", _, true, 1.0, true, 20.0);
	Apex[18] = CreateConVar("tank_pred_forward", "24.0", "轨迹线起点从眼睛往前推的距离(点): 让线不像从脸上冒出来, 同时避开坦克自身碰撞盒. 0=就从眼睛起", _, true, 0.0, true, 64.0);
	Apex[19] = CreateConVar("tank_pred_smooth", "0.75", "保留项(用于坦克速度平滑权重): 0=不平滑, 越大越稳. 出手偏移已改为按姿势学习, 不再跟手臂动画", _, true, 0.0, true, 0.9);
	Apex[20] = CreateConVar("tank_pred_skip_len", "120.0", "轨迹线靠坦克这一端不画的长度(点): 默认 120(约一个坦克身位), 只挡掉贴脸那一段, 不再按比例砍整条线. 0=全画", _, true, 0.0, true, 600.0);
	Apex[21] = CreateConVar("tank_pred_mark_h", "400.0", "落点标记: 命中处向上的蓝色垂直线(光柱)高度(点). 0=不画", _, true, 0.0, true, 1024.0);
	Apex[22] = CreateConVar("tank_pred_ring", "36.0", "落点标记: 命中处白色圆圈的半径(点). 0=不画", _, true, 0.0, true, 128.0);
	Apex[23] = CreateConVar("tank_pred_interval", "0.01", "抛物线重算最小间隔(秒): 每帧只重发光束, 重算受此节流(越大越省性能)", _, true, 0.0, true, 0.5);
	Apex[24] = CreateConVar("tank_pred_batch", "6.0", "抛物线批量检测步数: 空域一次扫 6 步, 疑似碰撞再逐步精查; 1=禁用批量(最费但最稳)", _, true, 1.0, true, 8.0);
	Apex[27] = CreateConVar("tank_pred_lockout", "0.6", "掷出后的锁定期(秒): 收招阶段引擎还会重选投掷动作, 这段时间内不重开预测窗口(否则石头离手后线会再出现, 而且会取到收招姿势让线画在脚边)", _, true, 0.0, true, 3.0);
	Apex[26] = CreateConVar("tank_pred_emit", "0.033", "光束发射间隔(秒): 越小越跟手但残影越多(残影=多条线叠在一起). 30Hz 配光束寿命 0.055 秒刚好一条线", _, true, 0.01, true, 0.2);
	Apex[25] = CreateConVar("tank_pred_off_r", "14.0", "画线视觉右移(点): 整条线往准星右侧让开避免挡视线, 末端收敛到真实落点. 0=不偏移", _, true, 0.0, true, 64.0);
	Apex[APEX_PRED_NEAR] = CreateConVar("tank_pred_near", "1", "预测时计算石头近炸半径(z_tank_rock_radius, 默认100点): 石头擦到生还者就会爆, 不算这条预测线会飞过头. 0=只算命中盒(旧行为)", _, true, 0.0, true, 1.0);
	Apex[APEX_PRED_HULL_GROW] = CreateConVar("tank_pred_hull_grow", "1", "预测碰撞盒按飞行时间从 ±4 长大到 ±16(0.5秒内, 与引擎 CTankRock 一致). 0=固定 ±4(旧行为)", _, true, 0.0, true, 1.0);
	Apex[APEX_PRED_OFF_LEARN] = CreateConVar("tank_pred_off_learn", "1", "按投掷姿势学习出手偏移(用引擎真实出石点校准, 越用越准). 0=只用本发起手快照. 与 tank_pred_debug 无关", _, true, 0.0, true, 1.0);

	/* 坦克视野(原 l4d2_tank_vision.sp): 判定口径 / 范围阶梯 / 额外扣控
	   扣控只有两项加成(跟踪石命中 / 存活满门限); step <=0 时自动读 tankcontrol_trac_base,
	   alive_time <0 时自动读 tankcontrol_trac_longlife_time(读不到就视为关闭)。 */
	Apex[APEX_TV_ENABLE]      = CreateConVar("l4d2_tankvision_enable", "1", "坦克视野: 1=接管(看得见就不掉控; 看不见时按跟踪石命中/存活满门限额外扣控制权) 0=关闭(原版行为)", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_RANGE]       = CreateConVar("l4d2_tankvision_range", "2000.0", "基准可见范围(单位): 未到阶梯门槛时用这个值, 0=无限. los_source=0(默认)时这是判定的主要依据; los_source=1 时不参与");
	Apex[APEX_TV_DOT]         = CreateConVar("l4d2_tankvision_dot", "0.7", "朝向锥(仅在 l4d2_tankvision_min_fov_dot 被写成非法值 < -1 时才作为兜底; 正常由 min_fov_dot 决定). 0.7≈±45°", _, true, -1.0, true, 1.0);
	Apex[APEX_TV_INTERVAL]    = CreateConVar("l4d2_tankvision_interval", "0.2", "视野判定间隔(秒)", _, true, 0.05, true, 1.0);
	Apex[APEX_TV_DEBUG]       = CreateConVar("l4d2_tankvision_debug", "2", "调试输出(聊天框+服务器日志): 0=安静 1=每秒一条(发给坦克本人, 含是否看得见) 2=再加范围收紧/开始扣控/每笔扣控日志", _, true, 0.0, true, 2.0);
	Apex[APEX_TV_T1_TIME]     = CreateConVar("l4d2_tankvision_t1_time", "270.0", "阶梯1: 坦克存活满多少秒开始收紧可见范围(0=禁用该档)");
	Apex[APEX_TV_T1_RANGE]    = CreateConVar("l4d2_tankvision_t1_range", "1000.0", "阶梯1: 收紧后的可见范围(单位)");
	Apex[APEX_TV_T2_TIME]     = CreateConVar("l4d2_tankvision_t2_time", "330.0", "阶梯2: 坦克存活满多少秒进一步收紧(0=禁用该档)");
	Apex[APEX_TV_T2_RANGE]    = CreateConVar("l4d2_tankvision_t2_range", "750.0", "阶梯2: 收紧后的可见范围(单位)");
	Apex[APEX_TV_T3_TIME]     = CreateConVar("l4d2_tankvision_t3_time", "390.0", "阶梯3: 坦克存活满多少秒收到最紧(0=禁用该档)");
	Apex[APEX_TV_T3_RANGE]    = CreateConVar("l4d2_tankvision_t3_range", "500.0", "阶梯3: 收紧后的可见范围(单位)");
	Apex[APEX_TV_NOTIFY]      = CreateConVar("l4d2_tankvision_notify", "1", "可见范围收紧 / 开始扣控制权时通知全体玩家(0=不通知 1=通知)", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_STEP]        = CreateConVar("l4d2_tankvision_step", "5.0", "基础扣控幅度(%%/秒), 默认 5. 这就是「正常 5%%」那一档, 不再自动读别的插件");
	Apex[APEX_TV_SEEN_CLEAR]  = CreateConVar("l4d2_tankvision_seen_clear", "0", "看得见生还者时是否冻结怒气: 1=冻结(停止继续扣控, 已消耗的控制权不会回满, 也不会清 0) 0=完全不写怒气(交给引擎原生判断, 看得见也照原版累积). 注意 1 只'停扣'不'补满', 1.7.5 之前 1 会把怒气清 0 导致坦克回满控制权", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_START_TIME]  = CreateConVar("l4d2_tankvision_start_time", "240.0", "坦克存活满多少秒后本插件才接管控制权(秒). 默认 240 = 4 分钟", _, true, 0.0);
	Apex[APEX_TV_ALIVE_TIME]  = CreateConVar("l4d2_tankvision_alive_time", "240.0", "坦克存活满多少秒后, 每秒扣控再加 1 个百分点(秒). 默认 240 = 4 分钟", _, true, 0.0);
	Apex[APEX_TV_ALIVE_EXTRA] = CreateConVar("l4d2_tankvision_alive_extra", "1.0", "存活满 alive_time 后每秒多加的百分点", _, true, 0.0, true, 100.0);
	Apex[APEX_TV_TRAC_EXTRA]  = CreateConVar("l4d2_tankvision_trac_extra", "1.0", "跟踪石命中过生还者后, 每秒多加的百分点", _, true, 0.0, true, 100.0);
	Apex[APEX_TV_FORCE]       = CreateConVar("l4d2_tankvision_force", "1", "0=游戏自己也在掉控时让位(用游戏原生的) 1=不管游戏, 插件总是强制按 5/6/7% 每秒扣", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_GATE]        = CreateConVar("l4d2_tankvision_gate", "0", "默认 0=完全不碰引擎内存(怒气闸门保持引擎自己的值). 1=强制打开(引擎恢复原生累积) 2=只在插件扣满100时打开", _, true, 0.0, true, 2.0);
	Apex[APEX_TV_FORCE_DROP]  = CreateConVar("l4d2_tankvision_force_drop", "0", "1=怒气扣满 100 后引擎不判掉控时, 由插件用原生 ReplaceTank 走二控(有玩家)/交给AI(没玩家); 0=只在怒气满时挂着等引擎", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_FORCE_BLIND] = CreateConVar("l4d2_tankvision_force_blind", "1", "1=插件判定看不见时, 把引擎记录的「最后看见生还者时刻」写老, 让引擎自己也判定看不见 -> 走原生掉控(有玩家=二控, 没玩家=AI); 0=不碰引擎内存", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_WRITE_LOG]   = CreateConVar("l4d2_tankvision_write_log", "1", "坦克控制权写入日志: 1=插件每一次写 m_frustration 都记一条([tankvision-write] 服务器本地时间 + GetGameTime 秒数 + 玩家 + 旧值->新值 + delta + 速率来源 + 原因), 写进 SourceMod 日志 logs/; 与 l4d2_tankvision_debug 无关. 0=不记录", _, true, 0.0, true, 1.0);

	/* 1.7.7: "看得见"用谁的口径。默认 1 = 引擎口径(源码核实, 见文件头 1.7.7 说明)。
	   引擎口径下朝向锥与阶梯范围都不再参与判定 —— 这是用户报的"转身/远距离就掉控"的根因,
	   任何仍然生效的收窄都会重新制造"引擎看得见、插件硬扣"。 */
	/* 1.7.8: 默认改回 0 = 插件范围口径。
	   用户明确要求: **插件设置的可视范围必须参与判定**, 否则这个插件没有意义。
	   0 = 插件口径(默认): 坦克到生还者 <= 阶梯范围(l4d2_tankvision_range + t1/t2/t3)
	       且视线通畅 -> 看得见。**不看朝向**(min_fov_dot 默认 -1 = 不限, 所以转身不掉控),
	       **射线不含雾**(MASK_VISIBLE 只让世界几何体挡, 雾根本不参与), 带 los_delay 宽限。
	   1 = 引擎口径: 直接读引擎的 m_threatInLOSTimer, 距离/朝向全按引擎(10000, 基本不限朝向)。
	       这条路上插件范围**完全不参与** —— 只留给"想完全照原版"的场合。 */
	Apex[APEX_TV_LOS_SOURCE]  = CreateConVar("l4d2_tankvision_los_source", "0", "「看得见」按谁的口径判: 0=插件范围口径(默认: 用 l4d2_tankvision_range + t1/t2/t3 阶梯范围, 不看朝向所以转身不掉控, 射线不含雾) 1=引擎口径(读引擎的「最后看见生还者时刻」, 距离按引擎 10000, 插件范围不参与)", _, true, 0.0, true, 1.0);
	Apex[APEX_TV_LOS_DELAY] = CreateConVar("l4d2_tankvision_los_delay", "-1.0", "插件判定「看不见」需要持续多久才算真看不见(秒). -1=自动跟随引擎的 z_frustration_los_delay(本服配置 1.2, 引擎默认 2). 这个宽限是引擎原生行为: 短暂被墙挡住/短暂转身不会立刻掉控", _, true, -1.0, true, 60.0);
	Apex[APEX_TV_MIN_FOV_DOT] = CreateConVar("l4d2_tankvision_min_fov_dot", "-1.0", "朝向锥下限(只对 los_source=0 的旧口径生效): -1.0=不限朝向(与引擎的 TargetScan aimTolerance=2.0 等价, 默认) 0.0=前半球 0.7=+/-45°(旧版行为). los_source=1 时本项完全不参与", _, true, -1.0, true, 1.0);
	/* 引擎的 IsAbleToSee 里还叠了 IsHiddenByFog(range): 雾的 end 在不少地图上只有 1200~2500,
	   于是"视线通畅但隔着大半个地图"在引擎眼里也算看不见。这是原版行为, 但大服普遍不接受
	   (社区直接用 stripper 调大 fogend)。默认 1 = 补一次纯几何判定, 让大视野地图不再误判。 */
	/* 注意: 本项**只在 los_source=1(引擎口径)下有意义**。
	   los_source=0(默认, 插件范围口径)本来就不含雾 —— 插件射线是 MASK_VISIBLE, 只让世界
	   几何体挡, 雾根本不参与, 所以不需要这个兜底。 */
	Apex[APEX_TV_LOS_IGNORE_FOG] = CreateConVar("l4d2_tankvision_los_ignore_fog", "1", "【仅 los_source=1 有效】1=引擎判定「看不见」时, 再补一次不含雾、不限朝向的纯几何视线判定, 视线通畅就不扣控. 0=严格按引擎(含雾). los_source=0(默认)时插件射线本来就不含雾, 本项无作用", _, true, 0.0, true, 1.0);
	/* 雾兜底的判定距离: 默认 10000 = 引擎坦克扫描自己的 MaxRange。
	   以前这里错用了 l4d2_tankvision_range(2000), 于是在 2000~10000 之间引擎因雾判"看不见"
	   时兜底也够不着, 大视野地图的远处掉控并没有被真正修好。 */
	Apex[APEX_TV_LOS_FOG_RANGE] = CreateConVar("l4d2_tankvision_los_fog_range", "10000.0", "【仅 los_source=1 且 los_ignore_fog=1 有效】雾兜底的判定距离(单位). 默认 10000 = 引擎坦克扫描自己的范围. 0=不限距离. los_source=0(默认)时本项无作用", _, true, 0.0);

	/* 版本/关键参数落一条日志: 现场核对"服务器跑的到底是不是这个 build" */
	LogMessage("[tankvision] build %s loaded: enable=%d base=%.1f start=%.0fs alive=%.0fs extra=%.1f/%.1f force=%d seen_clear=%d",
		PLG_VERS, Apex[APEX_TV_ENABLE].IntValue, VisionBaseStep(), VisionStartTime(), VisionAliveTime(),
		Apex[APEX_TV_ALIVE_EXTRA].FloatValue, Apex[APEX_TV_TRAC_EXTRA].FloatValue,
		Apex[APEX_TV_FORCE].IntValue, Apex[APEX_TV_SEEN_CLEAR].IntValue);

	/* -1 = 还没观察过这辆坦克(和“0 = 无限”区分开) */
	for (int i = 1; i <= MaxClients; i++)
	{
		g_fVisionRangeMark[i] = -1.0;

		/* -1 = "这辆坦克这段控制权还没进入过看得见状态"(0 是合法冻结值, 不能拿来当未初始化):
		   漏了这一步, 插件加载后第一次判定"看得见"时 hold 会是 0 -> 又把怒气写回 0 = 回满 bug */
		g_fVisionSeenHold[i]  = -1.0;
		g_fVisionLosSeenAt[i] = 0.0;
	}

	/* 坦克生命期记录: 清空所有槽位并把 client -> 槽 的映射置 -1(没有记录的 client 一律 -1) */
	VisionLifeResetAll();

	/* 怒气闸门偏移(用于 l4d2_tankvision_gate): 读不到就不碰引擎内存(见上面 1.7.7 说明) */
	g_hTVGateConf = LoadGameConfigFile("apex_tank_vision");
	if (g_hTVGateConf != null)
	{
		int iOff = GameConfGetOffset(g_hTVGateConf, "TankGateOffset");
		if (iOff > 0)
			g_iTVGateOffset = iOff;

		iOff = GameConfGetOffset(g_hTVGateConf, "TankLastSeenOffset");
		if (iOff > 0)
			g_iTVLastSeenOffset = iOff;
		CloseHandle(g_hTVGateConf);
		g_hTVGateConf = null;
	}

	/* 两个偏移必须同时拿到才允许碰引擎内存: 缺一个就说明 gamedata 没加载/键名被改,
	   这时按偏移去读写等于往随机地址上写 —— 宁可整体退回几何口径。 */
	g_bTVOffsetsValid = (g_iTVGateOffset > 0 && g_iTVLastSeenOffset > 0);

	if (!g_bTVOffsetsValid)
	{
		LogMessage("[tankvision] gamedata apex_tank_vision 没读到偏移(TankGateOffset=%d TankLastSeenOffset=%d) -> 自动退回插件几何口径, 不碰引擎内存; 请检查 addons/sourcemod/gamedata/apex_tank_vision.txt",
			g_iTVGateOffset, g_iTVLastSeenOffset);

		/* los_source=1 完全依赖引擎计时器, 没有偏移时它会把每辆坦克都判成"看不见";
		   这里强制降到 0(几何口径), 保证功能可用而不是静默失效。 */
		if (Apex[APEX_TV_LOS_SOURCE].BoolValue)
			Apex[APEX_TV_LOS_SOURCE].SetInt(0);
	}

	/* 所有坦克视野参数都挂变更钩子: 现场改 cvar 不需要重载插件 —— 钩子里重启判定定时器、
	   复位各坦克"已通知范围"标记, 下一个判定周期(<= interval)就按新值生效;
	   debug>=1 时会写一条日志, 用来核对"改的值到底有没有被插件读到"。
	   以前只给 enable / interval 挂了钩子, 改 range / step / start_time 靠每 tick 实时读,
	   值本身是实时生效的, 但现场没有任何反馈, 才会被当成"改了不生效"。 */
	for (int i = APEX_TV_ENABLE; i <= APEX_TV_LOS_FOG_RANGE; i++)
	{
		if (Apex[i] != null)
			Apex[i].AddChangeHook(OnTankVisionCvarChanged);
	}
	StartTankVisionTimer();

	/* 石头轨迹预测用到的游戏 cvar: 缓存句柄, 避免每帧 FindConVar */
	g_hSvGravity  = FindConVar("sv_gravity");		 /* 引擎 cvar, L4D2 恒存在; 取不到时按 800 兜底 */
	g_hThrowForce = FindConVar("z_tank_throw_force"); /* 服务端 cvar, 默认 800; 取不到时按 800 兜底 */
	g_hRockRadius = FindConVar("z_tank_rock_radius"); /* 引擎 cvar, 默认 100; 取不到时按 100 兜底 */
	g_hZDifficulty = FindConVar("z_difficulty");	  /* 只用来复刻"简单难度半径 ×0.75" */
	g_hCollIncapRock = FindConVar("collision_tankrock_incap"); /* 由 l4d2_collision_adjustments 提供, 可能不存在 */

	/* 版本标记 + 重力自检: 只在 tank_pred_debug >= 1 时写日志。
	   默认 0 时插件完全静默(不写日志、不发聊天), 部署核对时临时 sm_cvar tank_pred_debug 1 看一眼再设回 0。 */
	if (Apex[16].IntValue >= PRED_DEBUG_KEY)
	{
		LogMessage("[!pred] 坦克石头轨迹预测 build %s 已加载(tank_pred_debug=%d)", PRED_BUILD, Apex[16].IntValue);

		if (g_hSvGravity == null)
			LogMessage("[!pred] 警告: 没找到 sv_gravity, 重力按 800 兜底(可能与实际不符!)");
		else
			LogMessage("[!pred] sv_gravity=%.1f -> 石头重力=%.1f (倍率 tank_pred_gravity=%.2f)",
					   g_hSvGravity.FloatValue, g_hSvGravity.FloatValue * Apex[13].FloatValue, Apex[13].FloatValue);
	}

	for (int i = 1; i <= MaxClients; i++)
		g_iHeldRock[i] = INVALID_ENT_REFERENCE;

	HookEvent("player_spawn", Event_PlayerSpawn, EventHookMode_Pre);
	HookEvent("player_jump_apex", Event_PlayerJumpApex);
	HookEvent("tank_spawn", Event_TankSpawn);
	HookEvent("tank_frustrated", Event_TankFrustrated);
	HookEvent("round_end", Event_RoundEnd);

	RegConsoleCmd("sm_trac", Call_Trac);
	RegConsoleCmd("sm_bhop", Call_Bohp);
	RegConsoleCmd("sm_pred", Call_Pred);
	RegConsoleCmd("sm_gz", Call_Trac);
	RegConsoleCmd("sm_lt", Call_Bohp);
	RegConsoleCmd("sm_yc", Call_Pred);
	/* 调试用: 不看技能/不看蓄力, 直接按当前瞄准画线, 用来单独验证"线能不能画出来"(管理员) */
	RegAdminCmd("sm_predtest", Call_PredTest, ADMFLAG_ROOT, "石头轨迹预测自检: 立即画 N 秒预测线 (默认 3 秒)");

	/* 坦克视野测试指令(与原 l4d2_tank_vision.sp 同名, 便于沿用习惯) */
	RegConsoleCmd("sm_tankvision", Cmd_TankVision, "查看当前坦克的视野判定/扣控制权状态");
	RegAdminCmd("sm_tankvision_dbg", Cmd_TankVisionDebug, ADMFLAG_ROOT, "坦克视野调试档位: 0=安静 1=每秒一条(含是否看得见) 2=再加范围/扣控日志");
	RegAdminCmd("sm_tankvision_set", Cmd_TankVisionSet, ADMFLAG_ROOT, "测试: 强制当前坦克可见范围 sm_tankvision_set <范围> [秒], 0=取消");
	RegAdminCmd("sm_tankvision_time", Cmd_TankVisionTime, ADMFLAG_ROOT, "调试: 查看/改插件统计的坦克存活时间 sm_tankvision_time [秒|+N|-N]");
	RegAdminCmd("sm_tankvision_trac", Cmd_TankVisionTrac, ADMFLAG_ROOT, "调试: 查看/改坦克的跟踪石命中加成 sm_tankvision_trac [0|1]");
	RegAdminCmd("sm_tankvision_frust", Cmd_TankVisionFrust, ADMFLAG_ROOT, "查看/设置当前坦克怒气 sm_tankvision_frust [值] (0=满控制权, 100=掉控)");

	if (g_bLateLoad)
	{
		for (int i = 1; i <= MaxClients; i++)
			if (IsClientInGame(i))
				OnClientPutInServer(i);
	}
}

public void OnAllPluginsLoaded()
{
	g_bHasTracePlugin = LibraryExists("L4D_OnTraceRockCreated");

	/* 坦克视野的"参考幅度"来自控制权插件的 cvar: 这里缓存句柄(取不到就按内置默认) */
	g_hTankVisionControlAfter      = FindConVar("tankcontrol_trac_after");

	/* 引擎的"坦克控制权传递次数"(可选 native, left4dhooks 提供): 只用来给"整辆坦克确实
	   换人了"做旁证, 取不到就整条逻辑跳过。
	   ⚠ 不要拿它判断"二控": 本服的二控 = 同一玩家第二次拿到控制权, 同一个人回控时
	   传递次数不一定变, 下一位玩家也不一定存在。二控的判据是"生命期记录还挂在同一个人名下",
	   以及"这段命的怒气被复位"(见 VisionLifeAdopt ① / VisionRenewSegment)。 */
	g_bVisionPassNative = (GetFeatureStatus(FeatureType_Native, "L4D2Direct_GetTankPassedCount") == FeatureStatus_Available);
}

/* -----------------------------------------------------------
	命令回调
----------------------------------------------------------- */
Action Call_Trac(int client, int args)
{
	if (!IsTank(client))
	{
		return Plugin_Handled;
	}

	int mumhp = Apex[4].IntValue;
	int hp	  = GetEntProp(client, Prop_Data, "m_iHealth");

	/* 已开，那么关闭 */
	if (IsTrac[client])
	{
		IsTrac[client] = false;
		CPrintToChat(client, "%sTank石头追踪已关闭", TAG);

		return Plugin_Handled;
	}

	/* 与"轨迹预测"互斥: 开跟踪石头就把预测关掉(用户要求: 跟踪开着时不显示预测) */
	if (IsPred[client])
	{
		IsPred[client] = false;
		CPrintToChat(client, "%s已开启跟踪石头, 轨迹预测自动关闭", TAG);
		LogMessage("[!pred] %N: 开启跟踪石头 -> 自动关闭轨迹预测", client);
	}

	/* 已关 */
	if (TracLim[client] == 1) /* 本命已经付过开启费，随时开关，不再扣血 */
	{
		IsTrac[client] = true;
		CPrintToChat(client, "%sTank石头追踪已开启(本命已扣过开启费)", TAG);
	}
	else if (mumhp <= 0) /* 开启费为 0，直接开启 */
	{
		IsTrac[client]	 = true;
		TracLim[client]	 = 1;
		CPrintToChat(client, "%sTank石头追踪已开启", TAG);
	}
	else if (hp - mumhp > 0) /* 血足，扣开启费后开启 */
	{
		IsTrac[client]	 = true;
		TracLim[client]	 = 1;
		SetEntProp(client, Prop_Data, "m_iHealth", hp - mumhp);
		FireSkillCost(client, ApexSkillCost_TracEnable, mumhp);
		CPrintToChat(client, "%sTank石头追踪已开启(扣 %d 血)", TAG, mumhp);
	}
	else /* 血不足，保持关闭 */
	{
		IsTrac[client] = false;
		CPrintToChat(client, "%sTank石头追踪未开启(当前血量不足以扣除 %d 血)", TAG, mumhp);
	}

	return Plugin_Handled;
}
Action Call_Bohp(int client, int args)
{
	if (!IsTank(client))
		return Plugin_Handled;

	int mumhp = Apex[3].IntValue;
	int hp	  = GetEntProp(client, Prop_Data, "m_iHealth");

	/* 已开，那么关闭 */
	if (IsBhop[client])
	{
		IsBhop[client] = false;
		CPrintToChat(client, "%sTank自动连跳已关闭", TAG);
		return Plugin_Handled;
	}

	/* 已关 */
	if (BhopLim[client] == 1) /* 本命已经付过开启费，随时开关，不再扣血 */
	{
		IsBhop[client] = true;
		CPrintToChat(client, "%sTank自动连跳已开启(本命已扣过开启费)", TAG);
	}
	else if (mumhp <= 0) /* 开启费为 0，直接开启 */
	{
		IsBhop[client]	= true;
		BhopLim[client] = 1;
		CPrintToChat(client, "%sTank自动连跳已开启", TAG);
	}
	else if (hp - mumhp > 0) /* 血足，扣开启费后开启 */
	{
		IsBhop[client]	= true;
		BhopLim[client] = 1;
		SetEntProp(client, Prop_Data, "m_iHealth", hp - mumhp);
		FireSkillCost(client, ApexSkillCost_Bhop, mumhp);
		CPrintToChat(client, "%sTank自动连跳已开启(扣 %d 血)", TAG, mumhp);
	}
	else /* 血不足，保持关闭 */
	{
		IsBhop[client] = false;
		CPrintToChat(client, "%sTank自动连跳未开启(当前血量不足以扣除 %d 血)", TAG, mumhp);
	}

	return Plugin_Handled;
}

/* 石头轨迹预测: 本命首次开启扣 tank_pred_hp 血, 之后同一命内开关不再扣血 */
Action Call_Pred(int client, int args)
{
	if (!IsTank(client))
	{
		/* 非坦克时静默返回(与 !trac/!bhop 一致), 但调试档位下要说清楚, 免得以为"插件没反应" */
		if (IsValidClient(client) && Apex[16].IntValue >= PRED_DEBUG_KEY)
		{
			CPrintToChat(client, "%s{olive}[pred]{default} 只有坦克能开这个技能(你现在不是坦克)", TAG);
			LogMessage("[!pred] %N 用了 !pred 但不是坦克, 已忽略", client);
		}
		return Plugin_Handled;
	}

	int mumhp = Apex[11].IntValue;
	int hp	  = GetEntProp(client, Prop_Data, "m_iHealth");

	/* 已开，那么关闭 */
	if (IsPred[client])
	{
		IsPred[client] = false;
		PredLog(client, PRED_DEBUG_KEY, "Tank石头轨迹预测已关闭");
		CPrintToChat(client, "%sTank石头轨迹预测已关闭", TAG);

		return Plugin_Handled;
	}

	/* 与"跟踪石头"互斥: 开预测就把跟踪关掉 */
	if (IsTrac[client])
	{
		IsTrac[client] = false;
		CPrintToChat(client, "%s已开启轨迹预测, 跟踪石头自动关闭", TAG);
		LogMessage("[!pred] %N: 开启轨迹预测 -> 自动关闭跟踪石头", client);
	}

	/* 已关 */
	if (PredLim[client] == 1) /* 本命已经付过开启费，随时开关，不再扣血 */
	{
		IsPred[client] = true;
		PredLog(client, PRED_DEBUG_KEY, "Tank石头轨迹预测已开启(本命已扣过开启费)");
		CPrintToChat(client, "%sTank石头轨迹预测已开启(本命已扣过开启费)", TAG);
	}
	else if (mumhp <= 0) /* 开启费为 0，直接开启 */
	{
		IsPred[client]	= true;
		PredLim[client] = 1;
		PredLog(client, PRED_DEBUG_KEY, "Tank石头轨迹预测已开启(开启费为 0)");
		CPrintToChat(client, "%sTank石头轨迹预测已开启", TAG);
	}
	else if (hp - mumhp > 0) /* 血足，扣开启费后开启 */
	{
		IsPred[client]	= true;
		PredLim[client] = 1;
		SetEntProp(client, Prop_Data, "m_iHealth", hp - mumhp);
		FireSkillCost(client, ApexSkillCost_PredEnable, mumhp);
		PredLog(client, PRED_DEBUG_KEY, "Tank石头轨迹预测已开启(扣 %d 血, 剩 %d)", mumhp, hp - mumhp);
		CPrintToChat(client, "%sTank石头轨迹预测已开启(扣 %d 血)", TAG, mumhp);
	}
	else /* 血不足，保持关闭 */
	{
		IsPred[client] = false;
		PredLog(client, PRED_DEBUG_KEY, "Tank石头轨迹预测未开启(血 %d 不足以扣 %d)", hp, mumhp);
		CPrintToChat(client, "%sTank石头轨迹预测未开启(当前血量不足以扣除 %d 血)", TAG, mumhp);
	}

	return Plugin_Handled;
}

/* 自检指令: 不看技能、不看是否在蓄力, 直接按当前瞄准画 N 秒预测线。
   用来把"线画不出来"和"蓄力/技能判定没通过"两种情况分开。 */
Action Call_PredTest(int client, int args)
{
	if (!IsValidClient(client))
		return Plugin_Handled;

	float duration = (args >= 1) ? float(GetCmdArgInt(1)) : 3.0;
	if (duration < 1.0)
		duration = 1.0;
	if (duration > 10.0)
		duration = 10.0;

	g_fPredTestUntil[client] = GetGameTime() + duration;
	g_bPredSmoothInit[client] = false;
	g_fPredCalcAt[client]	 = 0.0; /* 强制立刻重算一次(自检要马上出线) */
	g_iPredDrawCount[client] = 0;

	float angles[3], start[3], vel[3];
	GetClientEyeAngles(client, angles);
	GetPredStart(client, angles, start);
	GetPredVelocity(client, angles, vel);

	LogMessage("[!pred] %N 自检: %.1f 秒, 起点(%.0f,%.0f,%.0f) 初速(%.0f,%.0f,%.0f) 贴图索引=%d 宽=%.1f 前推=%.0f 平滑=%.2f",
			   client, duration, start[0], start[1], start[2], vel[0], vel[1], vel[2],
			   g_iBeamSprite, Apex[17].FloatValue, Apex[18].FloatValue, Apex[19].FloatValue);
	CPrintToChat(client, "%s{olive}[pred]{default} 自检线开启 %.0f 秒: 起点(%.0f, %.0f, %.0f) 贴图=%d",
				 TAG, duration, start[0], start[1], start[2], g_iBeamSprite);
	if (g_iBeamSprite <= 0)
		CPrintToChat(client, "%s{lightred}[pred]{default} 警告: 光束贴图索引为 0, 线不会显示(需要换图或重启服务器让预缓存生效)", TAG);

	return Plugin_Handled;
}

/* -----------------------------------------------------------
	事件钩子
----------------------------------------------------------- */
void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));

	if (!IsValidClient(client))
		return;

	/* 现场排查"同一玩家二控到底有没有 spawn 事件": 只在这位玩家跟我们有关时才写
	   (他已经掉控 / 我们还在给他计存活时间 / 他已经带着坦克职业), 平时一条都不写。 */
	if (Apex[APEX_TV_DEBUG].IntValue >= 1
		&& (g_bVisionDropped[client] || g_fTankCtrlStart[client] > 0.0 || IsTankEntity(client)))
	{
		LogMessage("[tankvision] %N player_spawn(掉控闩锁=%d, 存活 %.0f 秒, 第 %d 段, 坦克职业=%d) -> Reset()",
			client, g_bVisionDropped[client] ? 1 : 0, VisionAliveSeconds(client),
			g_iVisionSegment[client], IsTankEntity(client) ? 1 : 0);
	}

	Reset(client);
}
void Event_PlayerJumpApex(Event event, const char[] name, bool dontBroadcast)
{
	// 不需要处理横向速度
}
/* 坦克出生提示的第 line 条 */
void TankHint_Send(int client, int line)
{
	switch (line)
	{
		case 0:
			CPrintToChat(client, "%sE 键 -> 低手抛石(砸屋檐下)", TAG);
		case 1:
			CPrintToChat(client, "%s右键 -> 单手抛石(万能姿势)", TAG);
		case 2:
			CPrintToChat(client, "%sR 键 -> 双手抛石(过高墙)", TAG);
		case 3:
			CPrintToChat(client, "%s指令{lightgreen}!lt{darkred}开启自动连跳(扣%d血)", TAG, Apex[3].IntValue);
		case 4:
			CPrintToChat(client, "%s指令{lightgreen}!gz{darkred}开启跟踪石头(扣%d血, 石头未命中则扣%d血)", TAG, Apex[4].IntValue, Apex[5].IntValue);
		case 5:
			CPrintToChat(client, "%s指令{lightgreen}!yc{darkred}开启石头轨迹预测(扣%d血)", TAG, Apex[11].IntValue);
		case 6:
		{
			/* “给克”=把坦克移交给队友: 服务器上的 l4d2_tank_swap 在 choicetype=2 时会给每位坦克玩家
			   自动弹出选克面板(屏幕左侧, 按数字键选人). 面板显示秒数跟着它的
			   l4d_tankswap_menudisplay(默认 5 秒, 0=不自动关)走, 这里读实时值, 免得改了 cvar 提示还说旧数字;
			   面板自己标题里也带“剩余 N 秒”, 所以这里只报时长不解释倒计时. */
			int iPanel = RoundToNearest(VisionControlCvar(g_hTankSwapMenuSecs, "l4d_tankswap_menudisplay", 5.0));

			if (iPanel > 0)
				CPrintToChat(client, "%s数字键 -> 给克(屏幕左侧面板 %d 秒内选人, 把坦克让给队友)", TAG, iPanel);
			else
				CPrintToChat(client, "%s数字键 -> 给克(屏幕左侧面板选人, 把坦克让给队友)", TAG);
		}
	}
}

#define TANK_HINT_LINES 7

Action Timer_TankHint(Handle timer, any userid)
{
	int client = GetClientOfUserId(userid);

	if (!IsValidClient(client) || !IsTank(client))
	{
		if (IsValidClient(client))
			g_bHintActive[client] = false;
		return Plugin_Stop;
	}

	TankHint_Send(client, g_iHintLine[client]);
	g_iHintLine[client]++;

	if (g_iHintLine[client] >= TANK_HINT_LINES)
	{
		g_bHintActive[client] = false;
		return Plugin_Stop;
	}

	return Plugin_Continue;
}

/* 坦克出生时逐条发提示(避免一次推 7 条被聊天框挤掉) */
void TankHints_Start(int client)
{
	if (g_bHintActive[client])
		return; /* 已经有一串在发, 不重复 */

	g_iHintLine[client]	 = 0;
	g_bHintActive[client] = true;
	CreateTimer(0.35, Timer_TankHint, GetClientUserId(client), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

void Event_TankSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));

	if (!IsTank(client)) return;

	/* 坦克视野: 交接过来的存活秒数要在 Reset() 之前读出来 —— Reset -> VisionClearTracking
	   会把整段坦克视野状态(含存活计时)清空。
	   注意 fAliveBefore 只能当"兜底"用: 二控/给克时引擎会先发 player_spawn(-> Reset 已清过),
	   到这里往往已经是 0; 真正把"一辆坦克"的计时接上的是下面的 carry / 孤儿记录 /
	   坦克生命期记录(最后这一条才是二控链路真正生效的那条, 见文件头 1.7.3 说明)。 */
	float fAliveBefore = VisionAliveSeconds(client);

	Reset(client);
	if (Apex[2].IntValue > 0) CreateTimer(0.1, SetTankHealth, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

	/* 坦克视野: 开坦克这一刻记下存活起点, 并兜底启动定时器
	   (万一 cvar 在本插件加载前就已设好, 不会触发变更钩子)。
	   存活计时按"这辆坦克"算, 所以这里先问三条来源: 交接 forward 点名的 carry ->
	   孤儿记录 -> 坦克生命期记录。同一玩家二控时, 记录就挂在他自己名下(VisionLifeAdopt ①),
	   所以哪怕中间隔着 AI 顶替 / stasis / 读条几分钟, 拿回来的还是同一辆坦克的存活秒数。
	   拿不到才按新坦克从 0 开始 —— 否则按时间生效的阶梯可见范围 / 存活扣控加成 /
	   接管门槛全都失效(就是玩家反馈的"二控后怎么改都不生效")。 */
	float fNow = GetGameTime();
	bool  bHandover = false;

	float fCarry = VisionTakeHandoverAge(client, fNow, bHandover, true, true);

	if (fCarry <= 0.0)
		fCarry = VisionLifeAdopt(client, fNow, bHandover);

	g_fTankCtrlStart[client]   = fNow;
	g_fVisionAliveBias[client] = (fCarry > fAliveBefore) ? fCarry : fAliveBefore;
	g_bVisionCarriedOut[client] = false;

	/* per-life 闩锁: tank_spawn 这条路不走 VisionBeginControlSegment, 所以这里要把这一段
	   该清的标记一起清掉: 写满标记 / 强制掉控标记 / 掉控时刻(否则同一个玩家再当坦克(二控)
	   时 g_bVisionDropTried 还是 true, 插件再也不会替他强制掉控)。 */
	g_bVisionWroteFull[client] = false;
	g_bVisionDropTried[client] = false;
	g_fVisionFullAt[client]	   = 0.0;

	/* 存活计时记到"这辆坦克"上(与 client 解耦): 同一玩家二控 / 换人 / 掉线换人都靠它接续 */
	VisionLifeBind(client, fNow, g_fVisionAliveBias[client]);

	/* 怒气读数基线同步成"接手这一刻的真实值": 否则 Reset 清成 0 之后, 下一 tick 会把
	   引擎/上一段留下的怒气当成"引擎自己在掉控", 误让位 2 秒(force=0 时尤其明显)。 */
	g_iVisionMeter[client]	 = GetEntProp(client, Prop_Send, "m_frustration");
	g_fVisionMeterF[client]	 = float(g_iVisionMeter[client]);
	g_fVisionSampleAt[client] = fNow;
	g_fVisionEngineAt[client] = 0.0;

	VisionLogKey("%N tank_spawn: 第 %d 段控制权, 存活计时 %.0f 秒(%s)", client,
		g_iVisionSegment[client], g_fVisionAliveBias[client], bHandover ? "接上了" : "没接上, 按新坦克从 0");

	StartTankVisionTimer();

	TankHints_Start(client);
}

/* 引擎掉控(原始 m_frustration 到顶)时会发这条事件, userid = 被收走坦克的玩家。
   这是"已经掉控"最可靠的信号: 掉控瞬间玩家可能马上被弹出坦克(IsTank 变 false),
   只靠 0.2 秒轮询会漏掉那个窗口。 */
public void Event_TankFrustrated(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client <= 0 || client > MaxClients)
		return;

	/* AI 坦克不写怒气, 它的掉控闩锁没有意义; 若记在某个 bot 槽位上,
	   之后玩家顶替这个槽位当坦克时会带着这个陈旧闩锁(整辆坦克再也不会被扣控) */
	if (IsFakeClient(client))
		return;

	g_bVisionDropped[client]   = true;
	g_fVisionDroppedAt[client] = GetGameTime(); /* 同一玩家二控时就靠这个时刻做"新一段"判定的下限 */

	/* 掉控瞬间就把这辆坦克的存活秒数交出去, 不能等 0.2 秒轮询:
	   这段时间里同一玩家/下一位控制者都可能已经接手(二控 / 给克), 中间还可能插一次
	   player_spawn -> Reset() 把这个控制者的计时清掉 —— 那正是"二控后存活时间从 0
	   重新开始"的主要缺口(计时一错, 按时间生效的可见范围阶梯/扣控加成全都失效)。
	   同一玩家二控还有一层保险: 生命期记录里那条记录本来就挂着, 不怕这一刻的时序。 */
	if (IsPlayerAlive(client) && g_fTankCtrlStart[client] > 0.0)
		VisionStashTankAge(client, VisionAliveSeconds(client));

	if (Apex[APEX_TV_DEBUG].IntValue >= 1)
		LogMessage("[tankvision] %N 触发 tank_frustrated(控制权已被消耗掉), 这一段不再干预控制权; 在他重新拿到控制权之前, 判定范围/seen_clear/扣控都跳过", client);
}

Action SetTankHealth(Handle timer, any client)
{
	if ((client = GetClientOfUserId(client)) && IsValidClient(client) && !IsFakeClient(client))
	{
		SetEntProp(client, Prop_Data, "m_iHealth", Apex[2].IntValue);
		SetEntProp(client, Prop_Data, "m_iMaxHealth", Apex[2].IntValue);
	}
	return Plugin_Continue;
}
void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i)) Reset(i);

	/* 回合结束: 坦克存活计时/交接记录一律作废(下一个回合的坦克从 0 开始) */
	VisionResetHandoverState();
}

public void OnMapEnd()
{
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i)) Reset(i);

	VisionResetHandoverState();
}
/* -----------------------------------------------------------
	按键设置
----------------------------------------------------------- */
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
	/* 石头轨迹预测放在最前面: 除了坦克的常规预测, 还有"掷出后回显"和"!predtest 自检"两种情况,
	   它们对非坦克也要能画(函数内部自己做判定, 未开启时立即返回, 开销可忽略) */
	Pred_Update(client, angles);

	if (!IsTank(client))
		return Plugin_Continue;

	/* 连跳检测用客户端原始按键, 必须放在下面按键改写(清 IN_JUMP)之前 */
	BhopDetect_Check(client, buttons);

	// Tank Attack Control owns R/E and the !underhand/!overhand commands.
	// Keep the original Apex bindings when it is used on its own.
	if (!HasTankAttackControl())
	{
		if (buttons & IN_RELOAD)
		{
			Posture[client] = 3;
			buttons |= IN_ATTACK2;
		}
		else if (buttons & IN_USE)
		{
			Posture[client] = 2;
			buttons |= IN_ATTACK2;
		}
		else Posture[client] = 1;
	}

	if (buttons & IN_JUMP)
	{
		if (IsBhop[client] && !(GetEntityFlags(client) & FL_ONGROUND) && !(GetEntityMoveType(client) & MOVETYPE_LADDER))
			buttons &= ~IN_JUMP;
	}

	return Plugin_Continue;
}

/* -----------------------------------------------------------
	坦克连跳检测(参考 lilac 的 lilac_bhop.sp)
	判定"完美连跳": 在地面按下跳跃, 且距上一次起跳的间隔 >= air 秒;
	连续完美连跳达到阈值即视为"成功连跳".
	坦克若本命从未为 !bhop 技能付过血(即血量数据没减), 判定后补扣技能
	血量并通报全场.
	(lilac 的连跳链首跳不计入, min=10 需 11 次起跳; 这里直接按连续完美
	 连跳次数计数, 默认阈值 10 = 第 10 次起跳即判定; 需严格对齐 lilac 可
	 把 tank_bhop_detect_count 设为 11)
----------------------------------------------------------- */

/* 连跳链清零(落地未起跳 / 起跳间隔不足 / 已付费 时调用) */
void BhopDetect_Reset(int client)
{
	BhopChain[client] = 0;
	BhopTick[client]  = GetGameTickCount();
}

/* tank_bhop_detect_air(秒) 换算成 tick(lilac: tick_rate * air) */
int BhopDetect_AirTicks()
{
	float air = Apex[9].FloatValue;
	if (air <= 0.0)
		return 0;
	if (air > 1.0)
		air = 1.0;

	float interval = GetTickInterval();
	if (interval <= 0.0)
		return 0;

	return RoundToCeil(air / interval);
}

/* 每帧判定(由 OnPlayerRunCmd 调用) */
void BhopDetect_Check(int client, int buttons)
{
	int last = BhopBtn[client];
	BhopBtn[client] = buttons;

	int need = Apex[8].IntValue;

	/* 检测关闭 / 阈值非法 / 技能本身不扣血: 不判定 */
	if (!Apex[7].BoolValue || need <= 0 || Apex[3].IntValue <= 0)
	{
		BhopDetect_Reset(client);
		return;
	}

	/* 本命已付费(技能开启中 或 已扣过开启费): 血量数据已减, 不判定 */
	if (IsBhop[client] || BhopLim[client] == 1)
	{
		BhopDetect_Reset(client);
		return;
	}

	/* 只有"在地面按下跳跃"的那一帧才算一次起跳(lilac 同) */
	if ((buttons & IN_JUMP) && !(last & IN_JUMP))
	{
		if (!(GetEntityFlags(client) & FL_ONGROUND))
			return;

		int tick = GetGameTickCount();

		/* 与上一次起跳间隔不足 air 秒: 不是连跳, 计数清零 */
		if (tick <= BhopTick[client])
		{
			BhopDetect_Reset(client);
			return;
		}

		BhopTick[client] = tick + BhopDetect_AirTicks();
		BhopChain[client]++;

		if (BhopChain[client] >= need)
			BhopDetect_Charge(client, BhopChain[client]);

		return;
	}

	/* 落地后没有新的跳跃按下: 连跳链结束 */
	if (GetEntityFlags(client) & FL_ONGROUND)
		BhopDetect_Reset(client);
}

/* 判定为"未付费的成功连跳": 补扣技能血量 + 通报全场(一命只扣一次) */
void BhopDetect_Charge(int client, int chain)
{
	int cost = Apex[3].IntValue;
	if (cost <= 0 || !IsTank(client))
	{
		/* 无法补扣: 结束本次连跳链, 避免每次起跳重复判定 */
		BhopChain[client] = 0;
		return;
	}

	/* 视作本命已付费: 本命不再重复判定, 之后 !bhop 按"已扣过开启费"处理 */
	BhopLim[client] = 1;
	BhopDetect_Reset(client);

	int hp = GetEntProp(client, Prop_Data, "m_iHealth");

	/* 血量不足: 与技能一致, 不把坦克扣死 */
	if (hp <= 1)
	{
		CPrintToChatAll("%s坦克 {lightgreen}%N{darkred} 未开启{lightgreen}!bhop{darkred}技能却连续连跳{lightgreen}%d{darkred}次(血量不足, 未扣血)", TAG, client, chain);
		return;
	}

	if (cost > hp - 1)
		cost = hp - 1;

	SetEntProp(client, Prop_Data, "m_iHealth", hp - cost);

	FireSkillCost(client, ApexSkillCost_BhopDetect, cost);
	CPrintToChatAll("%s坦克 {lightgreen}%N{darkred} 未开启{lightgreen}!bhop{darkred}技能却连续连跳{lightgreen}%d{darkred}次, 已扣除技能血量{lightgreen}%d", TAG, client, chain, cost);
}

/* -----------------------------------------------------------
	转发设置
----------------------------------------------------------- */
public Action L4D_OnCThrowActivate(int ability)
{
	if (!IsValidEntity(ability))
		return Plugin_Continue;

	int client = GetEntPropEnt(ability, Prop_Data, "m_hOwnerEntity");

	/* m_hOwnerEntity 可能是 0/-1, GetClientButtons 不做合法性检查, 必须先挡掉 */
	if (!IsValidClient(client))
		return Plugin_Continue;

	if (GetClientButtons(client) & IN_ATTACK)
		if (Apex[0].IntValue) return Plugin_Handled;

	return Plugin_Continue;
}

bool HasTankAttackControl()
{
	return GetFeatureStatus(FeatureType_Native, "TankAttackControl_GetThrowSequence") == FeatureStatus_Available;
}

public Action L4D2_OnSelectTankAttack(int client, int &sequence)
{
	bool changed = false;
	int selectedSequence = sequence;
	if (sequence > 48 && IsTank(client))
	{
		if (HasTankAttackControl())
		{
			int delegated = TankAttackControl_GetThrowSequence(client);
			if (delegated > 48) selectedSequence = delegated;
		}
		else if (Posture[client])
		{
			sequence = Posture[client] + 48;
			selectedSequence = sequence;
			changed = true;
		}
	}
	/* 坦克起手"扔石头"(投掷动作 49/50/51)的一瞬间就开预测窗口, 让线在整个蓄力瞄准期间都在。
	   这里不依赖 tank_rock 实体: 实测它可能创建与掷出几乎同帧(甚至只有一帧),
	   靠"石头还在手上"来判断会完全抓不到蓄力阶段。 */
	if (sequence > 48 && IsTank(client) && !IsTrac[client] && GetGameTime() >= g_fPredLockout[client])
	{
		/* 引擎在准备投掷的整段时间里每一帧都会重选这个动作, 所以:
		   - 窗口只要续时间(不能每帧都当"新一发", 否则缓存被清空、日志刷屏)
		   - 只在"窗口从关闭 -> 打开"这一瞬间清缓存/平滑/记日志 */
		bool fresh = (GetGameTime() > g_fPredUntil[client]);

		g_fPredUntil[client] = GetGameTime() + PRED_WINDOW;
		g_iPredSeq[client]	 = selectedSequence; // Querying the owner also supports reversed plugin load order.

		if (fresh)
		{
			g_bPredMarkLogged[client]  = false;
			g_bPredStartLogged[client] = false;
			g_bPredSmoothInit[client] = false; /* 新一发: 起点平滑从本发重新开始, 不从上发的位置滑过来 */
			g_bPredVelInit[client] = false;
			g_fPredDbgUntil[client] = GetGameTime() + 0.5;
			g_fPredEmitAt[client]  = 0.0; /* 新一发第一帧立刻出线 */
			g_bPredStartLogged[client] = false;

			/* 用当前瞄准预置一次上一帧值, 免得第一帧的"帧间差"是个假的大数 */
			float aim[3];
			GetClientEyeAngles(client, aim);

			/* 本发起手瞬间的手部偏移快照(slot 0): 这个姿势还没学到时用它兜底(同样是固定值, 不跟动画) */
			g_bPredPoseOk[client][0] = GetPredPhysOffset(client, aim, g_fPredPoseOff[client][0]);

			GetPredStart(client, aim, g_fPredPrevStart[client]);
			for (int i = 0; i < 3; i++)
				g_fPredPrevAng[client][i] = aim[i];
			g_fPredPrevVel[client] = 0.0;
			g_fPredCalcAt[client]	  = 0.0;   /* 新一发强制重算, 避免复用上一发的旧轨迹 */
			g_iPredDrawCount[client]  = 0;
			PredLog(client, PRED_DEBUG_FULL, "坦克起手扔石头(动作=%d): 预测窗口 %.1f 秒(技能=%s)",
					sequence, PRED_WINDOW, IsPred[client] ? "开启" : "未开启");
		}
	}

	return changed ? Plugin_Handled : Plugin_Continue;
}

public void L4D_OnTraceRockCreated(int client, int &trace)
{
	if (IsTank(client))
		trace = IsTrac[client];
}

/**
 * 石头掷出(引擎刚给石头赋了初速):
 *  1. 收线: 清掉"手里那颗石头"并关掉预测窗口(预测线只画瞄准/蓄力阶段, 掷出即停)
 *  2. tank_pred_debug >= 1 时, 打一条"我们算的初速/出石点 vs 引擎真正用的"对比(写日志 + 发给坦克)
 */
public void L4D_TankRock_OnRelease_Post(int tank, int rock, const float vecPos[3], const float vecAng[3], const float vecVel[3], const float vecRot[3])
{
	if (IsValidClient(tank) && EntRefToEntIndex(g_iHeldRock[tank]) == rock)
		g_iHeldRock[tank] = INVALID_ENT_REFERENCE;

	if (IsValidClient(tank))
	{
		g_fPredUntil[tank]	= 0.0; /* 掷出即收线 */
		g_fPredLockout[tank] = GetGameTime() + Apex[27].FloatValue; /* 收招期间不许重开窗口 */
	}

	if (!IsTank(tank))
		return;

	float angles[3], pred[3], handPos[3], handAng[3];
	GetClientEyeAngles(tank, angles);
	GetPredVelocity(tank, angles, pred, false); /* 核对用: 用原始速度, 和平滑无关 */
	bool handOk = GetAttachmentVectors(tank, "debris", handPos, handAng);

	/* 校验用: 引擎真正用的点是"debris"附着点(手部); 画线用的是眼睛位置(为了不抖), 两者相差几十点 */
	PredLog(tank, PRED_DEBUG_KEY, "掷出石头(动作=%d): 技能=%s 手部出石点%s(%.1f,%.1f,%.1f) 引擎出石点(%.1f,%.1f,%.1f)",
			g_iPredSeq[tank], IsPred[tank] ? "开启" : "关闭", handOk ? "" : "取不到/", handPos[0], handPos[1], handPos[2],
			vecPos[0], vecPos[1], vecPos[2]);
	PredLog(tank, PRED_DEBUG_KEY, "掷出石头: 预测初速 |%.0f|(%.1f,%.1f,%.1f) 引擎初速 |%.0f|(%.1f,%.1f,%.1f)",
			GetVectorLength(pred), pred[0], pred[1], pred[2],
			GetVectorLength(vecVel), vecVel[0], vecVel[1], vecVel[2]);

	/* ⚠ 以前这里有一句 `if (Apex[16].IntValue < PRED_DEBUG_KEY) return;`, 于是"学习出手偏移"
	   和"记录石头实飞"这两块**只在调试档位下才执行** —— 而 tank_pred_debug 默认 0,
	   生产环境等于从来没学过姿势偏移: 每一发都退化成 slot 0 的"起手瞬间快照"
	   (那时手臂还在蓄力低位), 起点系统性偏低/偏后, 正是"预测落点总差一点"的主因。
	   现在这两块无条件执行, 只有 PredLog 受档位控制(它内部自己判档位)。 */

	/* 学到这个姿势真正的出手偏移(车身 yaw 系): 引擎给的出石点 - 眼睛锚点。
	   同姿势多次投掷做加权平均(0.7/0.3), 越用越准; 之后预测就用这个固定值, 不再跟手臂动画。
	   取样优先用我们读到的 handPos(原始附着点): 引擎的 vecPos 在贴墙时会做 hull 夹取
	   (throw.cpp:986-991), 夹过的样本会把均值带偏, 那正是"偶尔一发线偏低"的来源。 */
	if (Apex[APEX_PRED_OFF_LEARN].BoolValue && g_iPredSeq[tank] >= 49 && g_iPredSeq[tank] <= 51)
	{
		int	  pose = g_iPredSeq[tank] - 48;
		float vis[3], d[3], local[3], samplePos[3];

		/* 取样源: 优先我们自己读到的原始手部附着点; 读不到才用引擎回调给的出石点
		   (那个点在贴墙时已被 hull 夹取, 会把均值带偏) */
		if (handOk)
		{
			samplePos[0] = handPos[0];
			samplePos[1] = handPos[1];
			samplePos[2] = handPos[2];
		}
		else
		{
			samplePos[0] = vecPos[0];
			samplePos[1] = vecPos[1];
			samplePos[2] = vecPos[2];
		}

		GetPredStart(tank, angles, vis);

		d[0] = samplePos[0] - vis[0];
		d[1] = samplePos[1] - vis[1];
		d[2] = samplePos[2] - vis[2];

		Pred_WorldToBodyLocal(angles, d, local);

		float l0 = local[0];
		float l1 = local[1];
		float l2 = local[2];

		float sampleLen = GetVectorLength(d);
		float avgLen	= GetVectorLength(g_fPredPoseOff[tank][pose]);

		if (g_bPredPoseOk[tank][pose] && FloatAbs(sampleLen - avgLen) > PRED_OFF_SAMPLE_TOL)
		{
			PredLog(tank, PRED_DEBUG_KEY, "姿势%d 出手偏移样本异常(本次|%.0f| vs 均值|%.0f|), 已丢弃", g_iPredSeq[tank], sampleLen, avgLen);
		}
		else if (g_bPredPoseOk[tank][pose])
		{
			g_fPredPoseOff[tank][pose][0] = g_fPredPoseOff[tank][pose][0] * 0.7 + l0 * 0.3;
			g_fPredPoseOff[tank][pose][1] = g_fPredPoseOff[tank][pose][1] * 0.7 + l1 * 0.3;
			g_fPredPoseOff[tank][pose][2] = g_fPredPoseOff[tank][pose][2] * 0.7 + l2 * 0.3;
		}
		else
		{
			g_fPredPoseOff[tank][pose][0] = l0;
			g_fPredPoseOff[tank][pose][1] = l1;
			g_fPredPoseOff[tank][pose][2] = l2;
			g_bPredPoseOk[tank][pose]	  = true;
		}

		PredLog(tank, PRED_DEBUG_KEY, "学到姿势%d 出手偏移(车身yaw系): 右%.0f 上%.0f 前%.0f |均值%.0f| 本次测得|%.0f| 取样=%s",
				g_iPredSeq[tank], g_fPredPoseOff[tank][pose][0], g_fPredPoseOff[tank][pose][1],
				g_fPredPoseOff[tank][pose][2], GetVectorLength(g_fPredPoseOff[tank][pose]), GetVectorLength(d),
				handOk ? "手部附着点" : "引擎夹取后出石点");
	}

	/* 开始记录石头实飞: 记下这一发的预测结果, 等石头碎裂时对比 */
	g_iFlyRock[tank]	   = EntIndexToEntRef(rock);
	g_bFlyActive[tank]	   = true;
	g_fFlyStartTime[tank]  = GetGameTime();
	g_bFlyPredHit[tank]	   = g_bPredHasImpact[tank];
	g_fFlyPredTime[tank]   = g_fPredImpactTime[tank];
	g_fFlyPredPos[tank][0] = g_fPredImpact[tank][0];
	g_fFlyPredPos[tank][1] = g_fPredImpact[tank][1];
	g_fFlyPredPos[tank][2] = g_fPredImpact[tank][2];
	GetEntPropVector(rock, Prop_Send, "m_vecOrigin", g_fFlyLastPos[tank]);
}

/* 掷出跟踪石头扣血: 最多扣到只剩 1 血, 技能不会把坦克扣死. 返回实际扣除的血量(0=没扣) */
int ChargeTracThrow(int client)
{
	int cost = Apex[5].IntValue;
	if (cost <= 0 || !IsTank(client))
		return 0;

	int hp = GetEntProp(client, Prop_Data, "m_iHealth");
	if (hp <= 1)
		return 0;

	if (cost > hp - 1)
		cost = hp - 1;

	SetEntProp(client, Prop_Data, "m_iHealth", hp - cost);

	FireSkillCost(client, ApexSkillCost_TracThrow, cost);

	return cost;
}

/* 跟踪石命中生还者: 退还掷出时扣的血(即"命中则不扣血", 只有未命中才真正扣) */
void RefundTracThrow(int tank, int rock)
{
	int charge = g_iRockCharge[rock];
	if (charge <= 0)
		return;

	g_iRockCharge[rock] = 0;

	if (!IsTank(tank))
		return;

	int hp	  = GetEntProp(tank, Prop_Data, "m_iHealth");
	int maxhp = GetEntProp(tank, Prop_Data, "m_iMaxHealth");

	int newhp = hp + charge;
	if (maxhp > 0 && newhp > maxhp)
		newhp = maxhp;

	if (newhp != hp)
	{
		SetEntProp(tank, Prop_Data, "m_iHealth", newhp);
		/* 通报退还(负数): 命中则不扣血, 伤害统计侧据此把预扣的血扣回去 */
		FireSkillCost(tank, ApexSkillCost_TracThrow, hp - newhp);
	}
}
/* -----------------------------------------------------------
	跟踪石平衡功能: 血量 / 禁止连续命中同一人 / 控制权扣除
	(石头是否为"跟踪石"在此判定: 出石瞬间坦克开着 !trac)
----------------------------------------------------------- */

/* l4d_tracerock.smx 是否加载(未加载则不存在跟踪石, 平衡功能不生效); 懒检查以兼容插件后加载 */
bool HasTracePlugin()
{
	if (!g_bHasTracePlugin)
		g_bHasTracePlugin = LibraryExists("L4D_OnTraceRockCreated");

	return g_bHasTracePlugin;
}

/* 跟踪功能当前是否真的生效(插件已加载 且 l4d_tracerock_enable 开着) */
bool TracFeatureActive()
{
	if (!HasTracePlugin())
		return false;

	ConVar cv = FindConVar("l4d_tracerock_enable");
	return (cv == null) ? true : cv.BoolValue;
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (strcmp(classname, "tank_rock") == 0)
		SDKHook(entity, SDKHook_SpawnPost, OnRockSpawnPost);
}

void OnRockSpawnPost(int rock)
{
	/* 实体索引会被复用, 先复位状态 */
	g_bTraceRock[rock]	= false;
	g_fRockDamage[rock] = 0.0;
	g_iRockCharge[rock] = 0;

	int owner = GetEntPropEnt(rock, Prop_Data, "m_hOwnerEntity");

	/* 记下"该坦克手上有一颗还没掷出的石头": !pred 轨迹预测就靠这个判断"正在蓄力掷石"。
	   引擎在蓄力开始时就生成 tank_rock(CTankRock::Create: MOVETYPE_NONE + SOLID_NONE +
	   FollowEntity 坦克), 直到 CThrow::UpdateAbility 走完蓄力才调 CTankRock::OnRelease 赋予初速;
	   这里在 SpawnPost 记下, 在 L4D_TankRock_OnRelease_Post 清除。
	   (注意: 蓄力期间石头的坐标并不是出手点, 出手点要另外取坦克 "debris" 附着点。
	    实测某些情况下石头几乎与掷出同帧, 所以预测线的触发以"起手动作"为主, 这里只作辅助/日志) */
	if (IsValidClient(owner))
		g_iHeldRock[owner] = EntIndexToEntRef(rock);
	if (IsTank(owner))
		PredLog(owner, PRED_DEBUG_FULL, "tank_rock #%d 已生成(owner=%N): 石头存在期间=蓄力期", rock, owner);

	/* 只有"坦克开着跟踪、且跟踪功能确实生效"时掷出的石头才算跟踪石 */
	if (!TracFeatureActive() || !IsTank(owner) || !IsTrac[owner])
		return;

	g_bTraceRock[rock] = true;

	/* 掷出即扣血, 命中生还者时再退还(见 RefundTracThrow) */
	g_iRockCharge[rock] = ChargeTracThrow(owner);

	/* 跟踪石血量: 交给引擎 40 点血, 同时自行累计伤害兜底(见 OnRockTakeDamage) */
	int health = Apex[6].IntValue;
	if (health > 0)
	{
		SetEntProp(rock, Prop_Data, "m_iHealth", health);
		SetEntProp(rock, Prop_Data, "m_takedamage", 2);	   // DAMAGE_YES: 确保子弹能打到石头(原本已开启则无影响)
		SDKHook(rock, SDKHook_OnTakeDamage, OnRockTakeDamage);
	}

	/* 飞行音效限时: 跟踪石会在生还者附近绕圈, 引擎的飞行循环音效会一直响 */
	float flyTime = Apex[10].FloatValue;
	if (flyTime > 0.0)
		CreateTimer(flyTime, Timer_StopFlySound, EntIndexToEntRef(rock), TIMER_FLAG_NO_MAPCHANGE);
}

bool g_bRockFlySoundPrecached;	  /* 本图已预缓存成功 */
bool g_bRockFlySoundFailed;		  /* 本图预缓存失败(已报过一次, 不再重试刷屏) */

/* 停止石头飞行循环音效
   server.dll 里引擎是直接用 soundscript 名 "HulkZombie.Throw.FlyLoop" 播这个循环音的
   (引擎自己播不刷警告, 因为它播之前先预缓存过), 但 StopSound 走的是"按波形名查表"的路子:
     * 传 soundscript 名 -> 引擎当成波形文件名 "sound/HulkZombie.Throw.FlyLoop" 去找, 找不到
       -> 每调用一次就刷一条 "SV_StartSound: ... not precached (0)", 音效还停不掉;
     * 传真正的波形路径 ROCK_FLY_WAVE -> 表里有(已预缓存) -> 不刷警告, 停止事件也能对上。
   所以这里按波形路径停, 并且只停 CHAN_BODY(soundscript 里写的就是它) ——
   原来 AUTO..STATIC 七个频道 × 石头/坦克两个实体 = 一次刷 14 条。 */
void StopRockFlySound(int rock)
{
	PrecacheRockFlySound();

	if (!g_bRockFlySoundPrecached)
		return;

	int owner = GetEntPropEnt(rock, Prop_Data, "m_hOwnerEntity");

	/* 引擎可能把音效挂在石头上, 也可能挂在坦克身上; 两个实体 × soundscript 频道/自动频道 */
	StopSound(rock, SNDCHAN_BODY, ROCK_FLY_WAVE);
	StopSound(rock, SNDCHAN_AUTO, ROCK_FLY_WAVE);

	if (IsValidClient(owner))
	{
		StopSound(owner, SNDCHAN_BODY, ROCK_FLY_WAVE);
		StopSound(owner, SNDCHAN_AUTO, ROCK_FLY_WAVE);
	}
}

public Action Timer_StopFlySound(Handle timer, any ref)
{
	int rock = EntRefToEntIndex(ref);
	if (ref && rock != INVALID_ENT_REFERENCE)
		StopRockFlySound(rock);

	return Plugin_Continue;
}

/* -----------------------------------------------------------
	石头飞行循环音效预缓存

	引擎的循环音效走客户端预测播放, 服务端预缓存表里没有这一条, 于是
	StopSound(石头/坦克, 频道, "HulkZombie.Throw.FlyLoop") 由服务端发出
	SND_STOP 时命中 SV_StartSound 的未预缓存检查, 控制台刷
	"SV_StartSound: HulkZombie.Throw.FlyLoop not precached (0)", 且停音效失败。
	按 soundscript 名预缓存一次即可(PrecacheScriptSound 会连带预缓存该条目
	引用的所有 wav; 该条目定义在游戏内置 game_sounds 脚本里)。

	三个时机都补一遍, 保证"要用之前一定已经预缓存":
	  1. 换图 OnMapStart;
	  2. 中途加载/热重载 OnConfigsExecuted(收不到本图的 OnMapStart);
	  3. 真正去停音效之前 StopRockFlySound 里再兜一次(前两个都没跑到也不会刷警告)。
----------------------------------------------------------- */
void PrecacheRockFlySound()
{
	if (g_bRockFlySoundPrecached || g_bRockFlySoundFailed)
		return;

	/* 两条都预缓存: soundscript 名(引擎播的时候用) + 真正的波形(我们 StopSound 时按波形名查表) */
	bool okScript = PrecacheScriptSound(ROCK_FLY_SOUND);
	bool okWave   = PrecacheSound(ROCK_FLY_WAVE, true);

	g_bRockFlySoundPrecached = (okScript && okWave);

	/* 预缓存失败: 本图不再尝试停音效(不输出任何日志) */
	if (!g_bRockFlySoundPrecached)
		g_bRockFlySoundFailed = true;
}

public void OnMapStart()
{
	g_bRockFlySoundPrecached = false;
	g_bRockFlySoundFailed	 = false;
	PrecacheRockFlySound();

	/* 提示定时器带 TIMER_FLAG_NO_MAPCHANGE, 换图时会被引擎关掉; 标记必须一并清掉,
	   否则那之后坦克出生提示再也不会发(标记一直停在"正在发") */
	for (int i = 0; i <= MaxClients; i++)
		g_bHintActive[i] = false;

	/* 轨迹预测线的贴图(临时光束 TE_SetupBeamPoints 用) */
	g_iBeamSprite = PrecacheModel(PRED_BEAM_SPRITE);

	/* 换图后实体索引全变, 隐形阻挡体名单要重新学 */
	for (int i = 0; i < sizeof(g_bPredIgnoreEnt); i++)
		g_bPredIgnoreEnt[i] = false;
	g_iPredIgnored = 0;
}

/* 插件中途加载(手动 sm plugins load、热重载)收不到本图的 OnMapStart, 这里补一次 */
public void OnConfigsExecuted()
{
	PrecacheRockFlySound();

	if (g_iBeamSprite <= 0)
		g_iBeamSprite = PrecacheModel("materials/sprites/laserbeam.vmt");

	/* collision_tankrock_incap 由 l4d2_collision_adjustments 创建: 本插件若比它先加载,
	   OnPluginStart 里的 FindConVar 会拿到 null 且永不重试, 于是"石头穿倒地者"这条
	   预测规则会静默失效。这里每次配置执行补查一次(拿到就不再找)。 */
	if (g_hCollIncapRock == null)
		g_hCollIncapRock = FindConVar("collision_tankrock_incap");
}

public void OnClientPutInServer(int client)
{
	SDKHook(client, SDKHook_OnTakeDamage, OnClientTakeDamage);
}

public void OnClientDisconnect(int client)
{
	SDKUnhook(client, SDKHook_OnTakeDamage, OnClientTakeDamage);

	/* 掉线的这位如果正开着坦克: 先把"这辆坦克已经活了多久"交成孤儿, 下一位接手的人接着算。
	   12v12 里坦克玩家掉线后由队友/下一位接手(二控或给克), 存活计时必须延续 ——
	   以前这里直接清掉, 于是接手的人从 0 开始计, 按时间生效的可见范围阶梯与扣控加成
	   全部失效(用户反馈的"二控后生存时间异常 / 可视范围和消耗量不生效")。
	   只认"还活着的坦克": 坦克已经死了就是这辆坦克结束了, 接手的必须是新坦克、从 0 开始。
	   必须先取秒数再清状态, 顺序不能反。 */
	if (client >= 1 && client <= MaxClients && g_fTankCtrlStart[client] > 0.0
		&& !g_bVisionCarriedOut[client] && IsPlayerAlive(client))
		VisionStashTankAge(client, VisionAliveSeconds(client));

	/* 坦克生命期记录: 记录本身要留着(掉线换人时下一位接手的人还得靠它接续存活计时),
	   但 client -> 槽 的映射必须断掉 —— 客户端槽位会被新进来的玩家复用, 不能让他
	   凭槽位号继承上一辆坦克的计时。断开后记录仍然可以被"记录槽"那条通道接走。 */
	if (client >= 1 && client <= MaxClients)
		g_iVisionLifeOf[client] = -1;

	/* 掉线不保留坦克视野的存活计时/扣控状态(客户端索引会被复用, 新玩家不从上一辆坦克继承) */
	VisionClearTracking(client);
	g_bVisionDropped[client] = false;
	g_bVisionWroteFull[client] = false;
	g_bVisionDropTried[client] = false;
	g_fVisionFullAt[client]    = 0.0;
	g_bVisionCarriedOut[client] = false;
	g_bVisionCarryValid[client] = false;
	g_fVisionCarryAlive[client] = 0.0;
	g_fVisionCarryAt[client]    = 0.0;


	/* 跟踪石的连续命中约束(控制权状态已移交 l4d_tank_control_eq 修改版) */
	g_iLastTracTarget[client] = 0;

	/* 掉线后不该再保留"手里那颗石头"/预测窗口/平滑状态 */
	g_iHeldRock[client]	  = INVALID_ENT_REFERENCE;
	g_bPredActive[client] = false;
	g_fPredUntil[client]  = 0.0;
	g_fPredTestUntil[client] = 0.0;
	g_bPredSmoothInit[client] = false;
	g_bFlyActive[client]  = false;
	g_iFlyRock[client]	  = INVALID_ENT_REFERENCE;
	g_bPredVelInit[client] = false;
	g_bHintActive[client]  = false;
	g_fPredDbgUntil[client] = 0.0;
	g_fPredLockout[client]	= 0.0;
	g_bPredStartLogged[client] = false;
	Pred_ResetCache(client);
}

/**
 * 跟踪石命中生还者:
 *  1. 命中则不扣血: 退还掷出时预扣的血量
 *  2. 记下命中目标: 该坦克下一发跟踪石不再选他(禁止连续命中同一人)
 *  3. 控制权: 发 forward Apex_OnTracRockHit, 由控制权插件(修改版 l4d_tank_control_eq)做调整
 */
public Action OnClientTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype,
								 int &weapon, float damageForce[3], float damagePosition[3])
{
	if (!IsSurvivor(victim))
		return Plugin_Continue;

	if (inflictor <= MaxClients || inflictor >= sizeof(g_bTraceRock))
		return Plugin_Continue;

	if (!g_bTraceRock[inflictor])
		return Plugin_Continue;

	int tank = GetEntPropEnt(inflictor, Prop_Data, "m_hOwnerEntity");
	if (!IsTank(tank))
		return Plugin_Continue;

	/* 1. 命中生还者 -> 退还掷出时扣的血 */
	RefundTracThrow(tank, inflictor);

	/* 2. 下一发跟踪石不再选中他(选人逻辑在 l4d_tracerock.sp, 通过 Apex_GetTracBlockedTarget 查询) */
	g_iLastTracTarget[tank] = victim;

	/* 3. 控制权: 只发通知, 具体调整由控制权插件(修改版 l4d_tank_control_eq)负责 */
	FireTracRockHit(tank, victim);

	return Plugin_Continue;
}

/**
 * 跟踪石血量: 自行累计伤害, 血量耗尽即打碎石头.
 * (同时已把 m_iHealth 设为 cvar 值; 若引擎自己按血量打碎, 这条路径不会触发)
 */
public Action OnRockTakeDamage(int rock, int &attacker, int &inflictor, float &damage, int &damagetype,
							   int &weapon, float damageForce[3], float damagePosition[3])
{
	int health = Apex[6].IntValue;
	if (!g_bTraceRock[rock] || health <= 0 || damage <= 0.0)
		return Plugin_Continue;

	g_fRockDamage[rock] += damage;

	if (g_fRockDamage[rock] < float(health))
		return Plugin_Continue;

	BreakTraceRock(rock);

	return Plugin_Handled;
}

void BreakTraceRock(int rock)
{
	if (!g_bTraceRock[rock])
		return;

	g_bTraceRock[rock]	= false;
	g_fRockDamage[rock] = 0.0;
	g_iRockCharge[rock] = 0;

	SDKUnhook(rock, SDKHook_OnTakeDamage, OnRockTakeDamage);

	/* 先停飞行循环音效, 再按引擎方式引爆(比直接删实体更干净: 碎裂效果 + 音效随实体正常结束) */
	StopRockFlySound(rock);

	if (GetFeatureStatus(FeatureType_Native, "L4D_DetonateProjectile") == FeatureStatus_Available)
	{
		L4D_DetonateProjectile(rock);
		CreateTimer(1.0, Timer_RemoveRock, EntIndexToEntRef(rock), TIMER_FLAG_NO_MAPCHANGE);	/* 兜底清理 */
	}
	else
	{
		SetEntityRenderFx(rock, RENDERFX_FADE_FAST);
		CreateTimer(0.5, Timer_RemoveRock, EntIndexToEntRef(rock), TIMER_FLAG_NO_MAPCHANGE);
	}
}

public Action Timer_RemoveRock(Handle timer, any ref)
{
	int rock = EntRefToEntIndex(ref);
	if (ref && rock != INVALID_ENT_REFERENCE)
	{
		StopRockFlySound(rock);
		g_bTraceRock[rock]	= false;
		g_fRockDamage[rock] = 0.0;
		g_iRockCharge[rock] = 0;
		RemoveEntity(rock);
	}

	return Plugin_Continue;
}

bool IsSurvivor(int client)
{
	return (IsValidClient(client) && GetClientTeam(client) == 2);
}

/* -----------------------------------------------------------
	石头轨迹预测(!pred / !yc)
	坦克按下右键(起手扔石头)的那一刻开一个 1.2 秒窗口, 窗口内每帧画一次预测抛物线;
	掷出石头 / 取消 / 窗口到期都会立刻收线(石头离手后不再显示)。
	  起点   = 坦克眼睛位置 + 准星前向 24 点(可用 tank_pred_forward 调, 做时间平滑防抖)
	           —— 不用引擎那个"debris"手部附着点: 它跟着投掷手臂动画摆, 站着不动线也会抖
	  初速   = 眼睛前向 * z_tank_throw_force + 坦克自身速度
	  加速度 = -sv_gravity * 0.4
	石头命中即碎(不反弹), 所以扫到第一次碰撞就收线, 不做反弹预测。
----------------------------------------------------------- */

/* 取该坦克握在手里(还没掷出)的石头, 没有则返回 -1 */
int GetHeldRock(int tank)
{
	int ref = g_iHeldRock[tank];
	if (ref <= 0) /* 0 = 从未记录, -1 = 已清空 */
		return -1;

	int rock = EntRefToEntIndex(ref);
	if (rock == INVALID_ENT_REFERENCE || !IsValidEntity(rock))
		return -1;

	/* 石头必须仍属于这辆坦克(实体索引会被复用, 这里再核一次归属) */
	if (GetEntPropEnt(rock, Prop_Data, "m_hOwnerEntity") != tank)
		return -1;

	return rock;
}

/* 出石初速: 与引擎 CTankRock::OnRelease 的算法一致(眼睛前向 * 出石速度 + 坦克自身速度) */
void GetPredVelocity(int tank, const float angles[3], float vel[3], bool smooth = true)
{
	float fwd[3], right[3], up[3];
	GetAngleVectors(angles, fwd, right, up);
	NormalizeVector(fwd, fwd);
	NormalizeVector(right, right);
	NormalizeVector(up, up);

	float speed = Apex[12].FloatValue;
	if (speed <= 0.0)
		speed = (g_hThrowForce == null) ? PRED_FALLBACK_SPEED : g_hThrowForce.FloatValue;

	ScaleVector(fwd, speed);

	float tankVel[3];
	GetEntPropVector(tank, Prop_Data, "m_vecVelocity", tankVel);

	/* 站着不动时 m_vecVelocity 也不是 0, 会有几到几十 u/s 的来回抖动;
	   它直接叠加进初速 = 方向抖 1~3 度 = 整条线在摆("站着不动都抖"就是它)。
	   所以在车身坐标系里平滑: 抖动被压掉, 真走路(几百 u/s)照样跟得上。 */
	if (smooth && Apex[19].FloatValue > 0.0)
	{
		float keep = Apex[19].FloatValue;
		float loc[3];

		loc[0] = tankVel[0] * right[0] + tankVel[1] * right[1] + tankVel[2] * right[2];
		loc[1] = tankVel[0] * up[0] + tankVel[1] * up[1] + tankVel[2] * up[2];
		loc[2] = tankVel[0] * fwd[0] + tankVel[1] * fwd[1] + tankVel[2] * fwd[2];

		if (!g_bPredVelInit[tank])
		{
			g_fPredVelSmooth[tank][0] = loc[0];
			g_fPredVelSmooth[tank][1] = loc[1];
			g_fPredVelSmooth[tank][2] = loc[2];
			g_bPredVelInit[tank]	 = true;
		}
		else
		{
			for (int i = 0; i < 3; i++)
			{
				loc[i] = loc[i] * (1.0 - keep) + g_fPredVelSmooth[tank][i] * keep;
				g_fPredVelSmooth[tank][i] = loc[i];
			}
		}

		tankVel[0] = right[0] * loc[0] + up[0] * loc[1] + fwd[0] * loc[2];
		tankVel[1] = right[1] * loc[0] + up[1] * loc[1] + fwd[1] * loc[2];
		tankVel[2] = right[2] * loc[0] + up[2] * loc[1] + fwd[2] * loc[2];
	}

	AddVectors(fwd, tankVel, vel);
}

/**
 * 画线起点: 坦克眼睛位置 + 准星前向偏移(默认 24 点)。
 *
 * 为什么不用引擎掷出时那个"debris"骨骼附着点(手部): 它跟着投掷手臂动画走,
 * 站着不动手臂一抬一放, 起点就来回摆, 整条预测线跟着甩(实测抖动很大);
 * 而这个点只影响起点位置(几十点), 对整条抛物线的形状/落点几乎没有贡献,
 * 所以画线用稳定的眼睛位置, 手部点只在调试日志里与引擎实际出石点做对比核对。
 */
void GetPredStart(int client, const float angles[3], float start[3])
{
	float fwd[3];
	GetAngleVectors(angles, fwd, NULL_VECTOR, NULL_VECTOR);
	NormalizeVector(fwd, fwd);

	GetClientEyePosition(client, start);

	float advance = Apex[18].FloatValue;
	if (advance > 0.0)
	{
		start[0] += fwd[0] * advance;
		start[1] += fwd[1] * advance;
		start[2] += fwd[2] * advance;
	}
}

/**
 * 把世界向量拆到"坦克身体 yaw 坐标系"(右/上=世界Z/前)。
 *
 * 为什么不用瞄准角(angles)派生的基向量: 那个基会随俯仰一起翻。同一个投掷姿势,
 * 平视学到 上=+40 前=+30, 抬头 40° 之后同一只手的位置在"上/前"两轴上的投影完全不同,
 * 学到的固定值会投到错的世界方向 —— 表现就是"抬头扔时线突然偏一截"。
 * 手部附着点是绑在角色骨骼上的, 它的横向/高度/前后本来就跟"身体朝向(yaw)"走,
 * 与俯仰无关, 所以这里只用 yaw 建基: 右=水平右向, 上=世界 Z, 前=水平前向。
 */
void Pred_WorldToBodyLocal(const float angles[3], const float world[3], float local[3])
{
	float fwd[3] = { 0.0, 0.0, 0.0 };
	float right[3] = { 0.0, 0.0, 0.0 };

	/* 只用 yaw: 让前向落回水平面(俯仰大的时候水平分量可能极小, 退化时退回纯右向) */
	GetAngleVectors(angles, fwd, NULL_VECTOR, NULL_VECTOR);
	fwd[2] = 0.0;
	if (NormalizeVector(fwd, fwd) < 0.001)
	{
		fwd[0] = 1.0;
		fwd[1] = 0.0;
		fwd[2] = 0.0;
	}

	/* 水平右向 = 前向 × 世界Z (右手系) */
	right[0] = fwd[1];
	right[1] = -fwd[0];
	right[2] = 0.0;

	float up[3] = { 0.0, 0.0, 1.0 };

	local[0] = world[0] * right[0] + world[1] * right[1] + world[2] * right[2];
	local[1] = world[0] * up[0] + world[1] * up[1] + world[2] * up[2];
	local[2] = world[0] * fwd[0] + world[1] * fwd[1] + world[2] * fwd[2];
}

/* Pred_WorldToBodyLocal 的逆变换: 车身 yaw 系(右/上/前) -> 世界坐标 */
void Pred_BodyLocalToWorld(const float angles[3], const float local[3], float world[3])
{
	float fwd[3] = { 0.0, 0.0, 0.0 };

	GetAngleVectors(angles, fwd, NULL_VECTOR, NULL_VECTOR);
	fwd[2] = 0.0;
	if (NormalizeVector(fwd, fwd) < 0.001)
	{
		fwd[0] = 1.0;
		fwd[1] = 0.0;
		fwd[2] = 0.0;
	}

	float right[3];
	right[0] = fwd[1];
	right[1] = -fwd[0];
	right[2] = 0.0;

	world[0] = right[0] * local[0] + fwd[0] * local[2];
	world[1] = right[1] * local[0] + fwd[1] * local[2];
	world[2] = local[1];
}

/**
 * 手部出石点相对"眼睛锚点"的偏移, 拆到坦克身体 yaw 坐标系(右/上/前)输出。
 *
 * 引擎真正用的出石点是手部 "debris" 附着点: 不同姿势(49/50/51)它离眼睛的高度/前后都不同,
 * 抬手姿势在头顶之上 —— 用眼睛点算落点会差出上百点(实测"预测 0.09 秒/误差 700+")。
 * 但手部跟着投掷动画抖, 直接当起点画线会抖到看不清。于是把偏移放在"车身坐标系"里平滑:
 * 动画抖动被压掉、各姿势的平均偏移保留, 而转视角时基向量一起转 -> 零滞后。
 * @return false = 取不到手部附着点(老 left4dhooks / 缺 lux_library.txt), 调用方退回纯眼睛起点
 */
bool GetPredPhysOffset(int client, const float angles[3], float local[3])
{
	float hand[3], vis[3], ang[3];
	float d[3];

	if (!GetAttachmentVectors(client, "debris", hand, ang))
		return false;

	GetPredStart(client, angles, vis);

	d[0] = hand[0] - vis[0];
	d[1] = hand[1] - vis[1];
	d[2] = hand[2] - vis[2];

	Pred_WorldToBodyLocal(angles, d, local);

	return true;
}

/* 拼出真正用于计算的起点: 眼睛锚点 + 平滑后的手部偏移(转回世界坐标) */
void Pred_ComposeStart(const float vis[3], const float angles[3], const float local[3], float out[3])
{
	float world[3];

	Pred_BodyLocalToWorld(angles, local, world);

	out[0] = vis[0] + world[0];
	out[1] = vis[1] + world[1];
	out[2] = vis[2] + world[2];
}

/* 起点自救专用的碰撞过滤器: 除坦克自己外, 再把所有玩家排除 ——
   别的生还者站在坦克旁边/脚下不该让起点被判定成"贴地", 也不该把起点往上抬。
   隐形物理阻挡体(env_physics_blocker)同样不算(石头从它身上穿过去)。 */
bool Pred_StartFilter(int entity, int contentsMask, any data)
{
	if (entity == data)
		return false;

	if (entity > 0 && entity <= MaxClients)
		return false;

	if (entity > 0 && entity < sizeof(g_bPredIgnoreEnt) && g_bPredIgnoreEnt[entity])
		return false;

	return true;
}

/**
 * 起点是否"没法用": 插在实心几何里, 或者离脚下地面近到石头盒已经贴上了。
 *
 * 为什么必须查这一条: 起点是"眼睛锚点 + 手部偏移"拼出来的, 手部偏移是学来的固定值
 * (起手快照那一档来自动作刚开始时的手部附着点, 那时手臂还在蓄力位置 —— 手比眼睛低得多)。
 * 一旦偏移把起点压到脚边, 就会出现"被脚下挡住"的两种真身:
 *   1) 起点插在地面/台阶里: 石头盒一出生就在实心的, 引擎每次 hull 扫描都返回 startsolid,
 *      整段抛物线在地下走, 玩家看到的线就是"刚出来就被地面切断";
 *   2) 起点离地不足 4+6 点: 石头盒已经贴着地面, 第一个物理步(0.02 秒)的扫描就会和地面
 *      擦上, 距离刚好越过 PRED_MIN_STEP_DIST 被当成真命中 -> 落点光柱插在脚边。
 *
 * 判据用三条, 任一成立就算不可用:
 *   a) 该点的世界内容含实心标志(点在固体里);
 *   b) ±4 石头盒的零长度 hull 扫描报 startsolid(盒子与实心几何重叠);
 *   c) 以 ±4 石头盒向下走 4+6 点, 扫到了东西(脚下贴地/贴着道具)。
 * 掩码跟正式轨迹检测完全一致(去掉感染者与玩家夹子), 结论才能和 Pred_StepTrace 对上;
 * 过滤器额外排除玩家(见 Pred_StartFilter)。
 */
bool Pred_StartBad(int client, const float pos[3])
{
	/* a) 点内容: 只看"实心几何"那几位, 感染者(MONSTER)与玩家夹子(PLAYERCLIP)照旧不算 */
	if ((TR_GetPointContents(pos) & PRED_WORLD_MASK) != 0)
		return true;

	float hullMin[3] = { -PRED_HULL_SIZE, -PRED_HULL_SIZE, -PRED_HULL_SIZE };
	float hullMax[3] = { PRED_HULL_SIZE, PRED_HULL_SIZE, PRED_HULL_SIZE };

	/* b) 零长度 hull: 石头盒在这里放得下吗 */
	TR_TraceHullFilter(pos, pos, hullMin, hullMax, PRED_WORLD_MASK, Pred_StartFilter, client);
	if (TR_StartSolid() || TR_AllSolid())
		return true;

	/* c) 脚下净空: 只向下扫 10 点, 能扫到就说明贴着地/贴着道具 */
	float down[3];
	down[0] = pos[0];
	down[1] = pos[1];
	down[2] = pos[2] - (PRED_HULL_SIZE + PRED_START_CLEAR);

	TR_TraceHullFilter(pos, down, hullMin, hullMax, PRED_WORLD_MASK, Pred_StartFilter, client);
	return TR_DidHit();
}

/**
 * 起点自救: 只在起点"没法用"(见 Pred_StartBad)时才动它, 正常起点一个坐标都不改,
 * 所以平时的轨迹形状和落点跟改动前完全一样。
 *
 * 修法优先小幅上抬(每次 16 点, 最多 8 次 = 128 点):
 *   元凶是水平的地面/台阶, 沿着抛物线方向往前推还在土里, 往上抬一次就出来了;
 *   而且上抬对弹道的影响是"整条线一起抬高一点", 落点只略微变远, 不会像前推那样
 *   把起点塞进坦克正前方的墙里(那会造出一个新的假命中)。
 * 上抬到上限仍然不行(站在低矮夹缝里, 连手部偏移带出来的点被几何包住), 才退回纯眼睛锚点 ——
 * 玩家眼位一定在空域里, 否则他本人早就卡在墙里了。
 *
 * @param start 输入输出: 合成出来的起点, 不可用时在这里被就地改写
 * @param vis   GetPredStart 的眼睛锚点, 最后兜底用
 * @return true = 起点被改写过(日志里能看到改了多少, 便于实测确认)
 */
bool Pred_FixStart(int client, float start[3], const float vis[3])
{
	if (!Pred_StartBad(client, start))
		return false;

	float bad[3];
	bad[0] = start[0];
	bad[1] = start[1];
	bad[2] = start[2];

	/* 1) 上抬: 每次 16 点, 最多 8 次, 找到第一个"能用"的高度就停 */
	for (int i = 1; i <= PRED_START_LIFT_TRIES; i++)
	{
		float probe[3];
		probe[0] = bad[0];
		probe[1] = bad[1];
		probe[2] = bad[2] + PRED_START_LIFT_STEP * float(i);

		if (Pred_StartBad(client, probe))
			continue;

		start[0] = probe[0];
		start[1] = probe[1];
		start[2] = probe[2];

		if (PredLogCanSpam(client))
			PredLog(client, PRED_DEBUG_KEY, "起点自救: 合成起点(%.0f,%.0f,%.0f)卡在脚下几何/贴地里, 上抬 %.0f 点 -> (%.0f,%.0f,%.0f)",
					bad[0], bad[1], bad[2], PRED_START_LIFT_STEP * float(i), start[0], start[1], start[2]);
		return true;
	}

	/* 2) 上抬也救不回来: 退回眼睛锚点(比原起点更靠上、更靠后, 一定比埋在土里强) */
	if (!Pred_StartBad(client, vis))
	{
		start[0] = vis[0];
		start[1] = vis[1];
		start[2] = vis[2];

		if (PredLogCanSpam(client))
			PredLog(client, PRED_DEBUG_KEY, "起点自救: 上抬 %d 次仍不可用, 退回眼睛锚点(%.0f,%.0f,%.0f)(原起点 %.0f,%.0f,%.0f)",
					PRED_START_LIFT_TRIES, vis[0], vis[1], vis[2], bad[0], bad[1], bad[2]);
		return true;
	}

	/* 3) 连眼位都在实心里(极端情况): 保持原起点不动, 只留一条日志说明为什么没救 */
	if (PredLogCanSpam(client))
		PredLog(client, PRED_DEBUG_KEY, "起点自救失败: 眼位(%.0f,%.0f,%.0f)也在实心几何里, 保持原起点不动", vis[0], vis[1], vis[2]);
	return false;
}
/**
 * 石头实飞记录(调试): 掷出后逐帧记住石头位置; 石头碎裂消失(或超过 6 秒)时,
 * 用最后位置当作实际落点, 打印"实际落点/实飞时间 vs 预测落点/预测时间/误差"。
 * 这是唯一能客观回答"预测线准不准、够不够长"的办法, 不靠肉眼判断。
 */
void Pred_TrackFlight(int client)
{
	if (!g_bFlyActive[client])
		return;

	float flight = GetGameTime() - g_fFlyStartTime[client];
	int	  rock	 = EntRefToEntIndex(g_iFlyRock[client]);

	if (rock != INVALID_ENT_REFERENCE && IsValidEntity(rock) && flight < 6.0)
	{
		GetEntPropVector(rock, Prop_Send, "m_vecOrigin", g_fFlyLastPos[client]);
		return;
	}

	g_bFlyActive[client] = false;

	if (flight < 0.05)
		return;

	float err = g_bFlyPredHit[client] ? GetVectorDistance(g_fFlyLastPos[client], g_fFlyPredPos[client]) : -1.0;

	PredLog(client, PRED_DEBUG_KEY, "石头实飞(动作=%d 重力=%.0f): 实际落点(%.0f,%.0f,%.0f) 实飞 %.2f 秒%s | 预测落点(%.0f,%.0f,%.0f) 预测 %.2f 秒 命中=%s | 落点误差 %.0f 点",
			g_iPredSeq[client], g_fPredGravity[client],
			g_fFlyLastPos[client][0], g_fFlyLastPos[client][1], g_fFlyLastPos[client][2], flight,
			(flight >= 6.0) ? "(石头一直没消失, 采到 6 秒)" : "",
			g_fFlyPredPos[client][0], g_fFlyPredPos[client][1], g_fFlyPredPos[client][2], g_fFlyPredTime[client],
			g_bFlyPredHit[client] ? "是" : "否", err);
}

/* 清掉这一发的抛物线缓存与节流时间戳(新一发/重生/掉线/自检开始都调) */
void Pred_ResetCache(int client)
{
	g_iPredDrawCount[client] = 0;
	g_bPredHasImpact[client] = false;
	g_fPredCalcAt[client]	 = 0.0;
	g_fPredEmitAt[client]	 = 0.0;
	g_fPredImpactTime[client] = 0.0;
	g_iPredHitEnt[client]	 = 0;
	g_bPredNearHit[client]	 = false;
	g_fPredLastAng[client][0] = 0.0;
	g_fPredLastAng[client][1] = 0.0;
	g_fPredLastAng[client][2] = 0.0;
	g_fPredLastStart[client][0] = 0.0;
	g_fPredLastStart[client][1] = 0.0;
	g_fPredLastStart[client][2] = 0.0;
	g_fPredLastVel[client][0] = 0.0;
	g_fPredLastVel[client][1] = 0.0;
	g_fPredLastVel[client][2] = 0.0;
}

/* 轨迹预测的碰撞过滤: 只忽略坦克自己(线从坦克身上出发, 不忽略的话一出手就撞自己) */
bool TraceFilter_Pred(int entity, int contentsMask, any data)
{
	if (entity == data)
		return false;

	if (entity > 0 && entity < sizeof(g_bPredIgnoreEnt) && g_bPredIgnoreEnt[entity])
		return false; /* 隐形物理阻挡体: 玩家看不见, 石头也穿得过 */

	return true;
}

/**
 * 调试日志: 同时写进服务器日志(可在 addons/sourcemod/logs/L<日期>.log 里 grep "[!pred]")
 * 和发给该玩家(颜色用 CPrintToChat, 会正确解析 TAG 里的 {olive} 标签)。
 * @param level 需要的 tank_pred_debug 档位(PRED_DEBUG_KEY / PRED_DEBUG_FULL)
 */
void PredLog(int client, int level, const char[] fmt, any ...)
{
	if (Apex[16].IntValue < level)
		return;

	char buf[256];
	VFormat(buf, sizeof(buf), fmt, 4);

	LogMessage("[!pred] %N: %s", client, buf);

	if (IsValidClient(client))
		CPrintToChat(client, "%s{olive}[pred]{default} %s", TAG, buf);
}

/* 高频路径(每帧)上的日志节流: 同一玩家每秒最多一条 */
bool PredLogCanSpam(int client)
{
	float now = GetGameTime();
	if (now < g_fPredLogAt[client])
		return false;

	g_fPredLogAt[client] = now + 1.0;
	return true;
}

/* 抛物线求值: start + vel*t - 0.5*gravity*t^2 (重力沿 Z 轴向下) */
void Pred_EvalAt(const float start[3], const float vel[3], float gravity, float t, float out[3])
{
	out[0] = start[0] + vel[0] * t;
	out[1] = start[1] + vel[1] * t;
	out[2] = start[2] + vel[2] * t - 0.5 * gravity * t * t;
}

/**
 * 当前生效的石头近炸半径(点)。
 *
 * 引擎 CTankRock::ProximityThink 用的就是 z_tank_rock_radius, 简单难度 ×0.75
 * (throw.cpp:577-581)。这是实战里最主要的命中方式: 石头擦到生还者 100 点以内就瞬移过去引爆,
 * 所以预测线不算这一段就会"飞过头"。
 */
float Pred_RockRadius()
{
	float radius = (g_hRockRadius == null) ? PRED_ROCK_RADIUS_DEF : g_hRockRadius.FloatValue;
	if (radius <= 0.0)
		return 0.0;

	if (g_hZDifficulty != null)
	{
		char diff[16];
		g_hZDifficulty.GetString(diff, sizeof(diff));
		if (StrEqual(diff, "easy", false))
			radius *= 0.75;
	}

	return radius;
}

/**
 * 某一时刻石头的碰撞盒半径。引擎 CTankRock::ProximityThink (throw.cpp:626-641):
 *   MinSize=4 -> FullSize=16, 线性长满 GrowInterval=0.5 秒, 之后固定 16。
 * 固定用 ±4 会让中远距离的预测线"穿过"实际会蹭到的墙角/箱角。
 */
void Pred_HullAt(float t, float hullMin[3], float hullMax[3])
{
	float size = PRED_HULL_SIZE;

	if (Apex[APEX_PRED_HULL_GROW].BoolValue && t > 0.0)
	{
		if (t >= PRED_HULL_GROW_TIME)
			size = PRED_HULL_FULL_SIZE;
		else
			size = PRED_HULL_SIZE + (PRED_HULL_FULL_SIZE - PRED_HULL_SIZE) * (t / PRED_HULL_GROW_TIME);
	}

	hullMin[0] = -size;
	hullMin[1] = -size;
	hullMin[2] = -size;
	hullMax[0] = size;
	hullMax[1] = size;
	hullMax[2] = size;
}

/* 点 pos 到线段 start->end 的最近点(超出两端就夹到端点, 与实体引擎的 ClosestPointOnRay 一致) */
void Pred_ClosestPointOnSeg(const float pos[3], const float start[3], const float end[3], float out[3])
{
	float dir[3];
	dir[0] = end[0] - start[0];
	dir[1] = end[1] - start[1];
	dir[2] = end[2] - start[2];

	float len = GetVectorLength(dir);
	if (len < 0.0001)
	{
		out[0] = start[0];
		out[1] = start[1];
		out[2] = start[2];
		return;
	}

	float to[3];
	to[0] = pos[0] - start[0];
	to[1] = pos[1] - start[1];
	to[2] = pos[2] - start[2];

	float rangeAlong = (dir[0] * to[0] + dir[1] * to[1] + dir[2] * to[2]) / len;

	if (rangeAlong <= 0.0)
	{
		out[0] = start[0];
		out[1] = start[1];
		out[2] = start[2];
		return;
	}
	if (rangeAlong >= len)
	{
		out[0] = end[0];
		out[1] = end[1];
		out[2] = end[2];
		return;
	}

	float k = rangeAlong / len;
	out[0] = start[0] + dir[0] * k;
	out[1] = start[1] + dir[1] * k;
	out[2] = start[2] + dir[2] * k;
}

/* 生还者世界中心: 优先用引擎口径(left4dhooks 的 L4D_GetEntityWorldSpaceCenter), 取不到退回原点+36 */
void Pred_GetPlayerCenter(int player, float center[3])
{
	static bool s_bCenterNative = true;
	static bool s_bCenterChecked;

	if (!s_bCenterChecked)
	{
		s_bCenterChecked = true;
		s_bCenterNative = (GetFeatureStatus(FeatureType_Native, "L4D_GetEntityWorldSpaceCenter") == FeatureStatus_Available);
	}

	if (s_bCenterNative)
	{
		L4D_GetEntityWorldSpaceCenter(player, center);
		return;
	}

	GetClientAbsOrigin(player, center);
	center[2] += 36.0;
}

/* 近炸视线过滤: 只忽略目标本人、投掷者自己、以及已知的隐形阻挡体 */
bool Pred_NearLOSFilter(int entity, int contentsMask, any data)
{
	int target = data & 0xFFFF;
	int tank = (data >> 16) & 0xFFFF;

	if (entity == target || entity == tank)
		return false;

	if (entity > 0 && entity < sizeof(g_bPredIgnoreEnt) && g_bPredIgnoreEnt[entity])
		return false;

	return true;
}

/* 该生还者是否"安全区(关卡的 checkpoint 里)"的人 —— 引擎不会对这类人做近炸(throw.cpp:573-575) */
bool Pred_SurvivorInCheckpoint(int survivor)
{
	static bool s_bNavNative = true;
	static bool s_bNavChecked;

	if (!s_bNavChecked)
	{
		s_bNavChecked = true;
		s_bNavNative = (GetFeatureStatus(FeatureType_Native, "L4D_GetLastKnownArea") == FeatureStatus_Available)
					&& (GetFeatureStatus(FeatureType_Native, "L4D_GetNavArea_SpawnAttributes") == FeatureStatus_Available);
	}

	if (!s_bNavNative)
		return false; /* 没这两个 native 就不做这项豁免(宁可多算一次近炸, 也别漏) */

	Address area = L4D_GetLastKnownArea(survivor);
	if (area == Address_Null)
		return false;

	return (L4D_GetNavArea_SpawnAttributes(area) & NAV_SPAWN_CHECKPOINT) != 0;
}

/**
 * 建立本发近炸判定的候选生还者(每发只建一次, 逐步只做距离比较)。
 * 照抄引擎 ProximityCheck 的排除项(throw.cpp:556-576):
 *   已死 / 已倒地 / 投掷者本人 / 与投掷者同队 / 站在 checkpoint 区里。
 * 前面 Pred_SurvivorFilter 已经按 collision_tankrock_incap 处理了"物理命中盒",
 * 但近炸是引擎另一条路径, 它对倒地者**一律豁免**, 与那个 cvar 无关。
 */
void Pred_BuildCandidates(int tank)
{
	g_iPredCandCount	   = 0;
	g_iPredCandTank	   = tank;
	g_fPredNearRadius = Apex[APEX_PRED_NEAR].BoolValue ? Pred_RockRadius() : 0.0;

	if (g_fPredNearRadius <= 0.0)
		return;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsValidClient(i) || GetClientTeam(i) != 2)
			continue;

		if (!IsPlayerAlive(i) || L4D_IsPlayerIncapacitated(i))
			continue;

		if (i == tank)
			continue;

		if (Pred_SurvivorInCheckpoint(i))
			continue;

		Pred_GetPlayerCenter(i, g_fPredCandCenter[g_iPredCandCount]);
		g_iPredCandSurvivor[g_iPredCandCount] = i;
		g_iPredCandCount++;

		if (g_iPredCandCount >= MAXPLAYERS + 1)
			break;
	}
}

/**
 * 近炸判定: from -> to 这一小段飞行, 是否有候选生还者落进 ±radius 的圆柱范围。
 * 引擎的做法(throw.cpp:583-611): 取生还者中心到这一段射线的最近点, 距离 < radius,
 * 再从最近点向生还者中心打一条 MASK_SOLID 射线确认没有遮挡, 通顺就把石头瞬移到最近点引爆。
 * @param from       这一小段的起点
 * @param to         这一小段的终点(本段内石头飞行范围)
 * @param hitDist    已经确定的更近命中距离(-1 = 之前没有任何命中); 近炸必须赢过它才算
 * @param hitPos     输出: 引爆点(最近点)
 * @param hitEnt     输出: 被炸到的生还者
 * @return true = 这一段会先在 hitPos 近炸
 */
bool Pred_NearBlastStep(const float from[3], const float to[3], float hitDist, float hitPos[3], int &hitEnt)
{
	if (!Apex[APEX_PRED_NEAR].BoolValue || g_iPredCandCount <= 0 || g_fPredNearRadius <= 0.0)
		return false;

	float radiusSq = g_fPredNearRadius * g_fPredNearRadius;

	float best	  = hitDist; /* 世界几何/命中盒已经命中的更近点, 近炸必须赢过它 */
	int	  bestEnt = 0;
	float bestPos[3];

	for (int i = 0; i < g_iPredCandCount; i++)
	{
		int survivor = g_iPredCandSurvivor[i];

		float close[3];
		Pred_ClosestPointOnSeg(g_fPredCandCenter[i], from, to, close);

		if (GetVectorDistance(g_fPredCandCenter[i], close, true) >= radiusSq)
			continue;

		any data = (g_iPredCandTank << 16) | (survivor & 0xFFFF); /* 低位=目标, 高位=坦克 */
		TR_TraceRayFilter(close, g_fPredCandCenter[i], MASK_SOLID, RayType_EndPoint, Pred_NearLOSFilter, data);
		if (TR_DidHit())
			continue;

		float d = GetVectorDistance(from, close);
		if (best < 0.0 || d < best)
		{
			best	= d;
			bestEnt = survivor;
			bestPos[0] = close[0];
			bestPos[1] = close[1];
			bestPos[2] = close[2];
		}
	}

	if (bestEnt <= 0)
		return false;

	hitPos[0] = bestPos[0];
	hitPos[1] = bestPos[1];
	hitPos[2] = bestPos[2];
	hitEnt	  = bestEnt;
	return true;
}

/* 出石点夹取专用过滤器: 只忽略坦克自己 + 隐形阻挡体。
   引擎 throw.cpp:970-984 的 CThrowTraceFilter 只额外忽略 NextBot(僵尸类),
   这里保持同样口径; 玩家本身在 MASK_SOLID 层面就不是实心(命中盒是 CONTENTS_HITBOX),
   所以不需要像 Pred_StartFilter 那样显式排除所有玩家。 */
bool Pred_ClampFilter(int entity, int contentsMask, any data)
{
	if (entity == data)
		return false;

	if (entity > 0 && entity < sizeof(g_bPredIgnoreEnt) && g_bPredIgnoreEnt[entity])
		return false;

	return true;
}

/**
 * 出石点夹取: 复刻引擎在 CTankRock::OnRelease 之前的防穿墙修正
 * (throw.cpp:986-991: UTIL_TraceHull(坦克世界中心 -> debris 附着点, 石头 mins/maxs, MASK_SOLID),
 *  被打断就把出石点改到 tr.endpos)。
 * 贴墙/门框/楼梯下蓄力时, "眼睛 + 学到的偏移"会比真实出石点更靠前, 落点因此偏。
 * 只在真的被几何打断时才改, 正常情况一个坐标都不动。
 * @return true = 起点被夹过
 */
bool Pred_ClampStart(int tank, float start[3])
{
	float center[3];
	Pred_GetPlayerCenter(tank, center); /* 同一套"世界中心"取法, 坦克也是玩家 */

	float hullMin[3] = { -PRED_HULL_SIZE, -PRED_HULL_SIZE, -PRED_HULL_SIZE };
	float hullMax[3] = { PRED_HULL_SIZE, PRED_HULL_SIZE, PRED_HULL_SIZE };

	TR_TraceHullFilter(center, start, hullMin, hullMax, PRED_WORLD_MASK, Pred_ClampFilter, tank);
	if (!TR_DidHit())
		return false;

	if (TR_StartSolid() || TR_AllSolid())
		return false; /* 起点本来就在几何里: 交给 Pred_FixStart 上抬自救, 不要夹成零距离 */

	float endpos[3];
	TR_GetEndPosition(endpos);

	if (GetVectorDistance(center, endpos) < PRED_MIN_STEP_DIST)
		return false;

	start[0] = endpos[0];
	start[1] = endpos[1];
	start[2] = endpos[2];

	if (PredLogCanSpam(tank))
		PredLog(tank, PRED_DEBUG_FULL, "出石点被世界几何夹取: 合成起点被挡, 改到引擎同款位置(%.0f,%.0f,%.0f)", start[0], start[1], start[2]);

	return true;
}

/* Pred_StepTraceOnce 的三种结果 */
#define PRED_STEP_MISS	   0	 /* 这一步没撞到任何东西 */
#define PRED_STEP_HIT	   1	 /* 撞到了: to 已被改写成命中点 */
#define PRED_STEP_LEARNED (-1) /* 只学到了一个隐形阻挡体, 需要上层重扫这一步 */

/**
 * 单步碰撞检测(碰撞盒半径随飞行时间 4->16)
 * @return true = 真撞上了, 此时 to 被改写成命中点
 *   命中点贴在起点上时视为 startsolid(起点被坦克自己的碰撞盒/命中盒包住):
 *   换只擦世界几何的 MASK_SOLID 重试一次, 仍贴住就当这一步没撞, 让后面几步去撞真墙。
 */
bool Pred_StepTrace(int client, const float from[3], float to[3], float t)
{
	/* 只有"学到了新的隐形阻挡体"才值得重扫。
	   以前 Pred_StepTraceOnce 对"没撞"和"学到了"都返回 false, 于是每一次空的精查
	   都要白做 3 次全量 trace —— 5 秒弹道 × 50 步就是上百次浪费的扫描。 */
	for (int attempt = 0; attempt < 4; attempt++)
	{
		int result = Pred_StepTraceOnce(client, from, to, t);
		if (result == PRED_STEP_HIT)
			return true;
		if (result != PRED_STEP_LEARNED)
			return false;
	}

	return false;
}

/* 单次扫描(不含学习重试); t = 这一步的飞行时刻, 决定碰撞盒大小 */
int Pred_StepTraceOnce(int client, const float from[3], float to[3], float t)
{
	float endpos[3];
	float best	 = -1.0; /* 本次命中的距离, -1 = 没命中 */
	int	  bestEnt = 0;

	/* 碰撞盒跟着飞行时间长大(±4 -> ±16), 与引擎 CTankRock::ProximityThink 一致 */
	float hullMin[3], hullMax[3];
	Pred_HullAt(t, hullMin, hullMax);

	/* 1) 世界几何: ±4 石头碰撞盒扫; 掩码已排除感染者(石头从感染者身上穿过去) */
	TR_TraceHullFilter(from, to, hullMin, hullMax, PRED_WORLD_MASK, TraceFilter_Pred, client);
	if (TR_DidHit())
	{
		/* startsolid 要单独识别: 这一步的起点本身就在实心里(脚下地面/台阶/墙角), 引擎会给出
		   "几乎零距离的命中点"。以前只靠 PRED_MIN_STEP_DIST 这个距离阈值把它挡掉, 但阈值是
		   双刃剑 —— 距离刚好越过 2 点就会被当成真命中, 于是落点光柱插在脚边(坦克自己脚下)。
		   这里显式区分: 起点在实心里的这次命中一律不算, 只跳过世界几何那一路, 第 2 步的生还者
		   射线照旧跑(别漏掉"起点卡在门槛里、前面正好站着生还者"这种组合);
		   起点在空域里、只是贴脸擦过真墙的, 仍然照距离阈值处理, 薄墙不会被放过。 */
		if (TR_StartSolid() || TR_AllSolid())
		{
			if (PredLogCanSpam(client))
				PredLog(client, PRED_DEBUG_FULL, "这一步起点在实心几何里(startsolid), 世界几何不算命中: 从(%.0f,%.0f,%.0f) 到 (%.0f,%.0f,%.0f)",
						from[0], from[1], from[2], to[0], to[1], to[2]);
		}
		else
		{
			TR_GetEndPosition(endpos);
			float d = GetVectorDistance(from, endpos);
			if (d >= PRED_MIN_STEP_DIST)
			{
				best	= d;
				bestEnt = TR_GetEntityIndex();
				to[0]	= endpos[0];
				to[1]	= endpos[1];
				to[2]	= endpos[2];
			}
		}
	}

	/* 2) 生还者: 单独用射线查命中盒。
	   不能用"hull 对命中盒"——引擎对 hull 会把每个 hitbox 摊成 AABB, 擦边也会判成命中,
	   实测就是这样让预测线提前停下的(石头其实从旁边飞过去了)。 */
	TR_TraceRayFilter(from, to, MASK_SHOT, RayType_EndPoint, Pred_SurvivorFilter, 0);
	if (TR_DidHit())
	{
		TR_GetEndPosition(endpos);
		float d = GetVectorDistance(from, endpos);
		if (d >= PRED_MIN_STEP_DIST && (best < 0.0 || d < best))
		{
			best	= d;
			bestEnt = TR_GetEntityIndex();
			to[0]	= endpos[0];
			to[1]	= endpos[1];
			to[2]	= endpos[2];
		}
	}

	/* 3) 近炸半径: 引擎真正的主力命中方式(ProximityCheck)。
	   石头不需要真的碰到命中盒 —— 擦到 ±z_tank_rock_radius(默认 100 点)以内就会瞬移过去引爆。
	   以前完全没算这一段, 于是"瞄准腿边/头顶一点"的石头实战会中, 预测线却径直飞过去。
	   注意它必须跟前面两路的命中比"谁更近": 更近的墙才是真的先被撞到。 */
	float nearPos[3];
	int	  nearEnt = 0;
	if (Pred_NearBlastStep(from, to, best, nearPos, nearEnt))
	{
		g_iPredHitEnt[client] = nearEnt;
		g_bPredNearHit[client] = true;
		to[0] = nearPos[0];
		to[1] = nearPos[1];
		to[2] = nearPos[2];
		return PRED_STEP_HIT;
	}

	if (best < 0.0)
		return PRED_STEP_MISS; /* 没撞, 或者命中点贴着起点(卡在几何里): 这一步当没撞, 交给后面几步 */

	/* 学到新的隐形阻挡体: 记进忽略名单, 让上层重扫这一步(石头其实会穿过去) */
	if (bestEnt > 0 && bestEnt < sizeof(g_bPredIgnoreEnt) && !g_bPredIgnoreEnt[bestEnt] && bestEnt > MaxClients)
	{
		char cls[64];
		GetEntityClassname(bestEnt, cls, sizeof(cls));

		if (strcmp(cls, "env_physics_blocker") == 0)
		{
			g_bPredIgnoreEnt[bestEnt] = true;
			g_iPredIgnored++;

			PredLog(client, PRED_DEBUG_FULL, "发现隐形物理阻挡体 %s #%d (只挡物理道具, 石头会穿过去), 已加入忽略名单(共 %d 个)",
					cls, bestEnt, g_iPredIgnored);
			return PRED_STEP_LEARNED; /* 让 Pred_StepTrace 重扫这一步 */
		}
	}

	g_iPredHitEnt[client] = bestEnt;
	return PRED_STEP_HIT;
}

/**
 * 生还者过滤器: 哪些玩家的命中盒挡石头。
 *
 * 引擎的石头物理是 MASK_SOLID(含 CONTENTS_MONSTER), 所以所有玩家本来都挡;
 * 服务器用 l4d2_collision_adjustments 的 collision_tankrock_incap 让石头**穿过倒地的生还者**
 * (startup/shared_settings_05.cfg:30 = 1)。预测线必须跟着这条规则走, 否则
 * "石头从倒地队友身上飞过去"会被预测线画成"停在他身上"。
 * 死亡玩家(team 仍为 2)一律不算阻挡。
 */
bool Pred_SurvivorFilter(int entity, int contentsMask, any data)
{
	if (entity <= 0 || entity > MaxClients || GetClientTeam(entity) != 2)
		return false;

	if (!IsPlayerAlive(entity))
		return false;

	if (g_hCollIncapRock != null && g_hCollIncapRock.BoolValue && L4D_IsPlayerIncapacitated(entity))
		return false;

	return true;
}

/**
 * 重算抛物线并缓存"画线采样点"——开销都在这一步, 由 tank_pred_interval 节流
 * (每帧只做 Pred_Emit 重发光束, 不含任何 trace, 参考 miwuki 的 Calc_Interval 思路)
 *
 * 推进采用"批量空域 + 疑似逐步精查": 空域一次弦扫 tank_pred_batch 步;
 * 弦上扫到东西(或这一段里会近炸)就退化成逐步精确检查。
 * ⚠ 几何方向: 抛物线开口向下, 两端连成的"弦"在**弧线下方**。所以"弦扫不到"只能说明
 *   弦没撞, 理论上弧线还可能擦到比弦更高的薄几何(挑檐/门楣/天花边), 实战极少;
 *   想更稳就把 tank_pred_batch 调到 2 或 1(等于全程逐步精查)。
 * 石头命中即碎, 只算到第一次碰撞。
 */
void Pred_Calc(int client, const float angles[3], const float start[3], const float vel[3])
{
	g_iPredDrawCount[client] = 0;
	g_bPredHasImpact[client] = false;
	g_bPredNearHit[client]	 = false;

	float gravityScale = Apex[13].FloatValue;
	if (gravityScale < 0.0)
		return;

	float gravity = ((g_hSvGravity == null) ? 800.0 : g_hSvGravity.FloatValue) * gravityScale;
	float maxTime = Apex[14].FloatValue;

	g_fPredGravity[client] = gravity; /* 调试: 用来确认 sv_gravity 到底读到多少 */

	/* 光束贴图索引: 插件"中途加载"(sm plugins load / reload)会错过 OnMapStart 与 OnConfigsExecuted,
	   这里再兜一次 PrecacheModel —— 该模型若已被其它插件预缓存, 引擎会直接返回已有索引 */
	if (g_iBeamSprite <= 0)
	{
		g_iBeamSprite = PrecacheModel(PRED_BEAM_SPRITE);
		if (PredLogCanSpam(client))
			PredLog(client, PRED_DEBUG_FULL, "光束贴图索引为 0, 已在本图重新预缓存 -> %d (0=画不出来)", g_iBeamSprite);
	}

	/* 本发近炸判定的候选生还者(每发建一次): 排除已死/已倒地/同队/checkpoint 区内的 */
	Pred_BuildCandidates(client);

	int batch = RoundToNearest(Apex[24].FloatValue);
	if (batch < 1)
		batch = 1;
	if (batch > 8)
		batch = 8;

	/* ---- 1) 求第一次碰撞发生的时间(没撞到就是 maxTime), 顺便拿到命中点 ---- */
	float tHit = maxTime;
	bool  hit  = false;
	float hitPos[3];
	float cur[3], probe[3];

	cur[0] = start[0];
	cur[1] = start[1];
	cur[2] = start[2];

	for (float t = 0.0; t < maxTime;)
	{
		float tNext = t + PRED_PHYS_STEP * float(batch);
		if (tNext > maxTime)
			tNext = maxTime;

		Pred_EvalAt(start, vel, gravity, tNext, probe);

		/* 空域快速通道: 这一段的世界几何扫不到东西, 抛物线也能过。
		   注意方向: 这是"弦"(两端连直线), 而抛物线开口向下 —— **弦在弧线下方**,
		   所以弦扫不到只说明"弦没撞", 弧线理论上还可能擦到比弦更高的薄几何
		   (挑檐/门楣/天花边)。这类几何在实战里极少, 用 tank_pred_batch=6 已经是
		   精度/开销的折中; 想更稳就把 tank_pred_batch 调到 2 或 1(全逐步精查)。
		   (起点卡在实心里时这一扫也会"假命中", 会掉进下面的逐步精查 —— 那里已经显式识别
		     startsolid 并当作没撞, 代价只是这几帧多几次短扫描, 换来的是不漏掉真墙和生还者)
		   碰撞盒取这一段末端(最大)的尺寸, 偏保守: 只会多扫到, 不会漏。 */
		float hullMin[3], hullMax[3];
		Pred_HullAt(tNext, hullMin, hullMax);

		TR_TraceHullFilter(cur, probe, hullMin, hullMax, PRED_WORLD_MASK, TraceFilter_Pred, client);
		if (!TR_DidHit())
		{
			/* 世界几何这一段是空的, 但"近炸"仍可能在这一段里发生(擦着生还者 100 点以内)。
			   近炸不查命中盒, 它查"生还者中心到这一段线段"的距离, 所以必须单独判一次,
			   否则批量跳过的这一段就会漏掉真实的擦身爆。 */
			float nearProbe[3];
			nearProbe[0] = probe[0];
			nearProbe[1] = probe[1];
			nearProbe[2] = probe[2];

			float nearPos[3];
			int	  nearEnt = 0;

			if (!Pred_NearBlastStep(cur, nearProbe, -1.0, nearPos, nearEnt))
			{
				cur[0] = probe[0];
				cur[1] = probe[1];
				cur[2] = probe[2];
				t	   = tNext;
				continue;
			}

			/* 这一段里有近炸: 掉进下面的逐步精查, 找出最早的那一步(近炸点是引爆点) */
		}

		/* 弦上疑似有东西 -> 逐步精查这一段 */
		bool  segHit = false;
		float ts	 = t;
		for (int s = 1; s <= batch && ts < maxTime; s++)
		{
			ts = t + PRED_PHYS_STEP * float(s);
			if (ts > maxTime)
				ts = maxTime;

			Pred_EvalAt(start, vel, gravity, ts, probe);

			if (Pred_StepTrace(client, cur, probe, ts))
			{
				hit		  = true;
				tHit	  = ts;
				hitPos[0] = probe[0];
				hitPos[1] = probe[1];
				hitPos[2] = probe[2];
				segHit	  = true;
				break;
			}

			cur[0] = probe[0];
			cur[1] = probe[1];
			cur[2] = probe[2];
		}

		if (segHit)
			break;

		t = ts;
	}

	/* ---- 2) 沿抛物线均匀采样成画线端点(有命中时, 末端直接落在真实命中点上) ---- */
	int seg = Apex[15].IntValue;
	if (seg < 1)
		seg = 1;

	float span = hit ? tHit : maxTime;

	/* 长弹道自动加密采样(每 0.25 秒至少一个端点), 保证 5 秒的弹道也是平滑曲线 */
	int autoSeg = RoundToNearest(span / 0.25);
	if (autoSeg > seg)
		seg = autoSeg;
	if (seg > PRED_SEG_MAX)
		seg = PRED_SEG_MAX;
	for (int k = 0; k <= seg; k++)
		Pred_EvalAt(start, vel, gravity, span * float(k) / float(seg), g_fPredDraw[client][k]);

	if (hit)
	{
		g_fPredDraw[client][seg][0] = hitPos[0];
		g_fPredDraw[client][seg][1] = hitPos[1];
		g_fPredDraw[client][seg][2] = hitPos[2];

		g_bPredHasImpact[client] = true;
		g_fPredImpact[client][0] = hitPos[0];
		g_fPredImpact[client][1] = hitPos[1];
		g_fPredImpact[client][2] = hitPos[2];
	}

	g_iPredDrawCount[client] = seg + 1;
	g_fPredImpactTime[client] = span;

	/* 记下本次输入, 供"瞄准/位置/速度没变就不重算"判断 */
	g_fPredCalcAt[client]	  = GetGameTime();
	g_fPredLastStart[client][0] = start[0];
	g_fPredLastStart[client][1] = start[1];
	g_fPredLastStart[client][2] = start[2];
	g_fPredLastVel[client][0] = vel[0];
	g_fPredLastVel[client][1] = vel[1];
	g_fPredLastVel[client][2] = vel[2];
	g_fPredLastAng[client][0] = angles[0];
	g_fPredLastAng[client][1] = angles[1];
	g_fPredLastAng[client][2] = angles[2];
}

/* 该重算了吗(参考 miwuki: 最小间隔 + 瞄准/位置/速度变化检测 + 强制重算上限) */
bool Pred_NeedCalc(int client, const float angles[3], const float start[3], const float vel[3])
{
	if (g_fPredCalcAt[client] <= 0.0)
		return true; /* 还没算过(刚开技能/刚进入扔石过程/自检) */

	float since = GetGameTime() - g_fPredCalcAt[client];
	if (since < 0.0)
		return true; /* 换图等时间回退保护 */

	if (since < Apex[23].FloatValue)
		return false; /* 还没到最小重算间隔: 用缓存重发光束就行 */

	if (since >= PRED_FORCE_INTERVAL)
		return true; /* 再拖就跟不上瞄准了 */

	return (GetVectorDistance(angles, g_fPredLastAng[client]) >= 0.1
			|| GetVectorDistance(start, g_fPredLastStart[client]) >= 1.0
			|| GetVectorDistance(vel, g_fPredLastVel[client]) >= 4.0);
}

/**
 * 用缓存把线发出去(每帧调用, 不含 trace):
 *  1. 前 tank_pred_skip_len 点(默认 120)不画, 避免线条顶在脸上挡视线
 *  2. 整条线往准星右侧让开 tank_pred_off_r 点(参考 miwuki 的视觉起点偏移), 末端收敛回真实落点
 *  3. 命中处画白色落点标记: 向上竖线(仿生还者死亡升天光柱) + 外圈 + 中心小圈
 */
void Pred_Emit(int client)
{
	int count = g_iPredDrawCount[client];
	if (count < 2)
	{
		if (PredLogCanSpam(client))
			PredLog(client, PRED_DEBUG_FULL, "没画线: 采样点只有 %d 个(计算被跳过或重力倍率<0)", count);
		return;
	}

	/* 发射节流: 服务器 100 tick 时 OnPlayerRunCmd 每秒会来 100~200 次, 每帧都发的话
	   同一条线上会同时叠着 4~8 份残影(错开一点就是"一堆光线")。
	   按 tank_pred_emit(默认 0.033 秒 ≈ 30Hz)节流, 配合光束寿命 0.055 秒刚好连成一条。 */
	float now = GetGameTime();
	if (g_fPredEmitAt[client] > 0.0 && (now - g_fPredEmitAt[client]) < Apex[26].FloatValue)
		return;

	g_fPredEmitAt[client] = now;

	/* 光束寿命跟随发射间隔(1.6 倍): 刚好连成一条线, 又只会叠 1~2 份残影.
	   调大 tank_pred_emit 时残影会同步变少、线更干净 */
	float life = Apex[26].FloatValue * 1.6;
	if (life < 0.02)
		life = 0.02;

	int	  last	  = count - 1;
	int	  first	  = 0;
	float skipLen = Apex[20].FloatValue;

	/* 前 tank_pred_skip_len 点(默认 120)不画: 只挡掉贴脸那一段, 不按比例砍掉整条线 */
	if (skipLen > 0.0)
	{
		float acc = 0.0;
		for (int k = 1; k <= last; k++)
		{
			acc += GetVectorDistance(g_fPredDraw[client][k - 1], g_fPredDraw[client][k]);
			if (acc >= skipLen)
			{
				first = k;
				break;
			}
		}
	}

	if (first < 1)
		first = 1;
	if (first > last - 1)
		first = last - 1;
	if (first < 0)
		return;

	int drawn = last - first + 1;

	/* 视觉偏移用的"右/上"基向量: 由起点朝第一段的方向推出来, 不依赖本帧的瞄准角 */
	float dir[3], right[3], up[3] = { 0.0, 0.0, 1.0 }, shift[3];
	dir[0] = g_fPredDraw[client][1][0] - g_fPredDraw[client][0][0];
	dir[1] = g_fPredDraw[client][1][1] - g_fPredDraw[client][0][1];
	dir[2] = g_fPredDraw[client][1][2] - g_fPredDraw[client][0][2];

	float offR = Apex[25].FloatValue;
	if (GetVectorLength(dir) < 0.001 || offR <= 0.0)
		offR = 0.0;
	else
	{
		NormalizeVector(dir, dir);
		GetVectorCrossProduct(dir, up, right);
		NormalizeVector(right, right);
		GetVectorCrossProduct(right, dir, up);
		NormalizeVector(up, up);
	}

	static float line[PRED_SEG_MAX + 1][3];
	int			 n = 0;

	for (int k = first; k <= last; k++)
	{
		float f = 1.0 - float(k - first) / float(drawn - 1); /* 起点处 1 -> 末端 0 */

		/* 右偏(观感, 末端收敛到准星线) + 手部->眼睛的整体位移(平滑后整条线一起平移, 线不抖) */
		shift[0] = right[0] * offR * f + up[0] * PRED_VIS_UP * f;
		shift[1] = right[1] * offR * f + up[1] * PRED_VIS_UP * f;
		shift[2] = right[2] * offR * f + up[2] * PRED_VIS_UP * f;

		line[n][0] = g_fPredDraw[client][k][0] + shift[0];
		line[n][1] = g_fPredDraw[client][k][1] + shift[1];
		line[n][2] = g_fPredDraw[client][k][2] + shift[2];
		n++;
	}

	int	  color[4]	 = { PRED_COLOR_R, PRED_COLOR_G, PRED_COLOR_B, 255 };
	int	  white[4]	 = { 255, 255, 255, 255 };
	int	  whiteDim[4] = { 255, 255, 255, 190 };
	float width		 = Apex[17].FloatValue;

	for (int i = 1; i < n; i++)
	{
		TE_SetupBeamPoints(line[i - 1], line[i], g_iBeamSprite, 0, 0, 0, life,
						   width, width, 0, 0.0, color, 0);
		TE_SendToClient(client);
	}

	if (PredLogCanSpam(client))
		PredLog(client, PRED_DEBUG_FULL, "已画线: 端点=%d 段=%d(隐藏前 %d 点) 线长=%.0f 点 起点(%.0f,%.0f,%.0f) 命中=%s 落点(%.0f,%.0f,%.0f) 预测飞行 %.2f 秒",
			   count, n - 1, first, GetVectorDistance(line[0], line[n - 1]),
			   line[0][0], line[0][1], line[0][2],
			   g_bPredHasImpact[client] ? "是" : "否(到最长预测时间)",
			   g_fPredImpact[client][0], g_fPredImpact[client][1], g_fPredImpact[client][2],
			   g_fPredImpactTime[client]);

	if (!g_bPredHasImpact[client])
		return;

	/* 光柱/圆圈贴在"画线末端"上(而不是未平移的物理落点), 保证线尾和光柱是一体的 */
	float pos[3];
	pos[0] = line[n - 1][0];
	pos[1] = line[n - 1][1];
	pos[2] = line[n - 1][2] + PRED_IMPACT_LIFT;

	float markH	 = Apex[21].FloatValue;
	float markW	 = (width > PRED_MARK_WIDTH) ? width : PRED_MARK_WIDTH;

	/* 向上的白色竖线(光柱): 仿生还者死亡升天的那道光柱, 所以给得高一点粗一点, 远距离也看得见 */
	if (markH > 0.0)
	{
		float top[3];
		top[0] = pos[0];
		top[1] = pos[1];
		top[2] = pos[2] + markH;

		int markColor[4] = { PRED_MARK_R, PRED_MARK_G, PRED_MARK_B, 255 };

		TE_SetupBeamPoints(pos, top, g_iBeamSprite, 0, 0, 0, life,
						   markW, markW, 0, 0.0, markColor, 0);
		TE_SendToClient(client);

		/* 每发只记一条: 确认光柱发出去了、发在哪个坐标、预测停在了什么东西上 */
		if (!g_bPredMarkLogged[client])
		{
			g_bPredMarkLogged[client] = true;

			char hitName[64];
			int	 hitEnt = g_iPredHitEnt[client];

			if (hitEnt > 0 && hitEnt <= MaxClients)
				FormatEx(hitName, sizeof(hitName), "玩家 %N", hitEnt);
			else if (hitEnt > MaxClients && IsValidEntity(hitEnt))
			{
				char cls[64];
				GetEntityClassname(hitEnt, cls, sizeof(cls));
				FormatEx(hitName, sizeof(hitName), "%s #%d", cls, hitEnt);
			}
			else
				strcopy(hitName, sizeof(hitName), "世界几何");

			PredLog(client, PRED_DEBUG_FULL, "落点标记: 动作=%d 光柱高=%.0f 粗=%.0f 圈半径=%.0f 位置(%.0f,%.0f,%.0f)[物理落点(%.0f,%.0f,%.0f) 位移%.0f] 距起点 %.0f 点 预测飞行 %.2f 秒 重力=%.0f 忽略阻挡=%d 停在=%s(%s)",
					g_iPredSeq[client], markH, markW, Apex[22].FloatValue, pos[0], pos[1], pos[2],
					g_fPredImpact[client][0], g_fPredImpact[client][1], g_fPredImpact[client][2],
					GetVectorDistance(pos, g_fPredImpact[client]),
					GetVectorDistance(pos, g_fPredDraw[client][0]), g_fPredImpactTime[client],
					g_fPredGravity[client], g_iPredIgnored, hitName,
					g_bPredNearHit[client] ? "近炸半径命中" : "命中盒/几何命中");
		}
	}

	/* 落点圆圈: 外圈(细) + 中心小圈(粗), 形态参考 miwuki 的落点光圈 */
	float ringR = Apex[22].FloatValue;
	if (ringR >= 10.0)
	{
		TE_SetupBeamRingPoint(pos, ringR - 1.0, ringR, g_iBeamSprite, 0, 0, 0, life,
							  1.8, 0.0, whiteDim, 0, 0);
		TE_SendToClient(client);
	}
	if (ringR > 0.0)
	{
		TE_SetupBeamRingPoint(pos, 3.0, 4.0, g_iBeamSprite, 0, 0, 0, life,
							  2.5, 0.0, white, 0, 0);
		TE_SendToClient(client);
	}
}

/* 画预测轨迹: 抛物线受间隔节流重算, 光束每帧重发(所以线不会闪) */
void Pred_DrawPath(int client, const float angles[3], const float start[3], const float vel[3])
{
	if (Pred_NeedCalc(client, angles, start, vel))
		Pred_Calc(client, angles, start, vel);

	Pred_Emit(client);
}

/* 蓄力掷石期间画预测轨迹(angles 为本帧指令的视角角度); 对任何玩家每帧调用一次 */
void Pred_Update(int client, const float angles[3])
{
	/* 0) 调试: 掷出后的石头实飞采样(与预测对比用) */
	Pred_TrackFlight(client);

	/* 1) 自检(!predtest): 不看技能、不看蓄力, 直接按当前瞄准画线 */
	if (GetGameTime() <= g_fPredTestUntil[client])
	{
		float s[3], vis[3], v[3], local[3];

		GetPredStart(client, angles, vis);
		GetPredPhysOffset(client, angles, local); /* 自检: 直接用当前手部偏移, 方便对照 */
		Pred_ComposeStart(vis, angles, local, s);
		Pred_ClampStart(client, s); /* 自检也走同一套出石点夹取, 才能和实战轨迹一致 */
		Pred_FixStart(client, s, vis); /* 自检也要自救: 蓄力时手部附着点在低处, 起点常被压到脚边 */
		GetPredVelocity(client, angles, v);

		Pred_DrawPath(client, angles, s, v);
		return;
	}

	/* 与跟踪石头互斥(双保险): 跟踪开着时不画预测, 并顺手把状态清掉 */
	if (IsTrac[client] && IsPred[client])
	{
		IsPred[client] = false;
		PredLog(client, PRED_DEBUG_KEY, "检测到跟踪石头技能已开启, 自动关闭轨迹预测");
	}

	/* 2) 是否正在"扔石头": 起手动作开的窗口(主判据) 或 手里确实捏着那颗石头(辅助) */
	int	 rock	 = GetHeldRock(client);
	bool inThrow = (GetGameTime() <= g_fPredUntil[client]) || (rock != -1);

	/* 石头还在手上就续窗(有的情况起手动作不触发/动画不同步) */
	if (rock != -1 && GetGameTime() > g_fPredUntil[client])
		g_fPredUntil[client] = GetGameTime() + PRED_WINDOW;

	/* 进入/离开"扔石头"过程各记一条: 一眼能看出识别到没有、技能开了没有 */
	if (inThrow != g_bPredActive[client])
	{
		g_bPredActive[client] = inThrow;
		if (inThrow)
			PredLog(client, PRED_DEBUG_FULL, "开始预测: 技能=%s, 石头=%s, 贴图=%d, 线宽=%.1f",
					IsPred[client] ? "开启" : "未开启(需先输入 !pred 或 !yc)",
					(rock != -1) ? "已在手上" : "还没生成", g_iBeamSprite, Apex[17].FloatValue);
		else
			PredLog(client, PRED_DEBUG_FULL, "预测结束(掷出/取消/窗口到期)");
	}

	if (!inThrow || !IsPred[client])
		return;

	/* 物理起点用引擎真正的出石点(手部), 落点才准; 画线锚点用稳定的眼睛位置,
	   两者的差值作为"整体位移"平滑后只作用于画面 —— 这样转视角不会滞后, 也不会因为
	   手感抖动把落点算歪(姿势越高手部离眼睛越远, 位移越大, 但落点始终按手部算) */
	float start[3], vis[3], local[3], vel[3];

	GetPredStart(client, angles, vis); /* 稳定的眼睛锚点 */

	/* 出手偏移用"固定值": 优先这个姿势学到过的(来自引擎真实出石点), 否则用本发起手快照。
	   绝不实时跟随手臂动画 —— 挥臂会让起点绕着眼点转约 90 度, 那正是线的抖动来源。 */
	g_iPredPoseSlot[client] = 0;

	if (g_iPredSeq[client] >= 49 && g_iPredSeq[client] <= 51)
	{
		int pose = g_iPredSeq[client] - 48;
		if (g_bPredPoseOk[client][pose])
			g_iPredPoseSlot[client] = pose;
	}

	int slot = g_iPredPoseSlot[client];

	if (g_bPredPoseOk[client][slot])
	{
		local[0] = g_fPredPoseOff[client][slot][0];
		local[1] = g_fPredPoseOff[client][slot][1];
		local[2] = g_fPredPoseOff[client][slot][2];
	}
	else
	{
		local[0] = 0.0; /* 什么都没有(极罕见): 退回纯眼睛锚点, 至少不抖 */
		local[1] = 0.0;
		local[2] = 0.0;
	}

	/* 安全上限: 实测三种姿势偏移 41/92/109 点, 超出 150 一定是取样或状态出了问题, 夹住 */
	float offLen = GetVectorLength(local);
	if (offLen > PRED_OFF_MAX)
	{
		ScaleVector(local, PRED_OFF_MAX / offLen);
		PredLog(client, PRED_DEBUG_FULL, "警告: 出手偏移 |%.0f| 超过上限 %.0f, 已夹住(用%s)", offLen, PRED_OFF_MAX,
				(g_iPredPoseSlot[client] > 0) ? "学到的姿势值" : "起手快照");
	}

	Pred_ComposeStart(vis, angles, local, start);

	/* 出石点夹取: 复刻引擎在 CTankRock::OnRelease 之前的防穿墙修正(throw.cpp:986-991)。
	   贴墙/门框/楼梯下蓄力时, "眼睛 + 学到的偏移"会比引擎真实出石点更靠前, 落点因此偏。
	   必须放在 Pred_FixStart 之前: 先把起点夹回引擎同款位置, 再让"起点自救"处理
	   "夹完还是插在几何里"这种残余情况。 */
	Pred_ClampStart(client, start);

	/* 起点自救: 合成出来的起点如果插在脚下地面/台阶里(或者贴着地面), 引擎第一步扫描就会
	   当成撞地 —— 线刚出来就被"脚下"切断、落点插在脚边。这里只在起点确实不可用时才上抬,
	   正常起点一个坐标都不改, 所以平时的轨迹形状和落点跟改动前完全一样。
	   (放在"本发起点"日志之前, 日志里打的就是真正拿去算的起点) */
	Pred_FixStart(client, start, vis);

	if (!g_bPredStartLogged[client])
	{
		g_bPredStartLogged[client] = true;
		PredLog(client, PRED_DEBUG_KEY, "本发起点: 动作=%d 偏移|%.0f|(右%.0f 上%.0f 前%.0f, 用%s) 起点(%.0f,%.0f,%.0f) 眼位(%.0f,%.0f,%.0f)",
				g_iPredSeq[client], GetVectorLength(local), local[0], local[1], local[2],
				(g_iPredPoseSlot[client] > 0) ? "学到的姿势值" : "起手快照",
				start[0], start[1], start[2], vis[0], vis[1], vis[2]);
	}

	GetPredVelocity(client, angles, vel);

	/* 逐帧抖动诊断: 扔石窗口刚开始的 0.5 秒内, 每帧把"起点/角度/速度"的帧间变化打出来,
	   这样残余抖动到底来自哪一项, 一条日志就能定案(debug=2) */
	if (Apex[16].IntValue >= PRED_DEBUG_FULL && GetGameTime() <= g_fPredDbgUntil[client])
	{
		float dStart = GetVectorDistance(start, g_fPredPrevStart[client]);
		float dAng	 = GetVectorDistance(angles, g_fPredPrevAng[client]);
		float dVel	 = FloatAbs(GetVectorLength(vel) - g_fPredPrevVel[client]);
		float rawVel[3], loc2[3];

		GetEntPropVector(client, Prop_Data, "m_vecVelocity", rawVel);
		GetAngleVectors(angles, loc2, NULL_VECTOR, NULL_VECTOR);
		NormalizeVector(loc2, loc2);
		float vAlong = rawVel[0] * loc2[0] + rawVel[1] * loc2[1] + rawVel[2] * loc2[2];

		PredLog(client, PRED_DEBUG_FULL, "帧诊断: 起点(%.1f,%.1f,%.1f) 帧间位移=%.2f 角度帧间差=%.3f 初速帧间差=%.2f 坦克速度|%.1f|(前向%.1f) 偏移|%.1f|",
				start[0], start[1], start[2], dStart, dAng, dVel, GetVectorLength(rawVel), vAlong,
				GetVectorLength(local),
				(g_iPredPoseSlot[client] > 0) ? "学到的姿势值" : "起手快照");

		g_fPredPrevStart[client][0] = start[0];
		g_fPredPrevStart[client][1] = start[1];
		g_fPredPrevStart[client][2] = start[2];
		g_fPredPrevAng[client][0]	= angles[0];
		g_fPredPrevAng[client][1]	= angles[1];
		g_fPredPrevAng[client][2]	= angles[2];
		g_fPredPrevVel[client]		= GetVectorLength(vel);
	}

	Pred_DrawPath(client, angles, start, vel);
}

/* -----------------------------------------------------------
	其他自定义
----------------------------------------------------------- */
void Reset(int client)
{
	IsBhop[client]	= false;
	IsTrac[client]	= false;
	IsPred[client]	= false;
	Dir[client]		= 0;
	Posture[client] = 0;
	TracLim[client] = 0;
	BhopLim[client] = 0;
	PredLim[client] = 0;

	/* 连跳检测: 新一条命重新开始计数, 按键快照清空 */
	BhopBtn[client] = 0;
	BhopDetect_Reset(client);

	/* 新一条命/新回合不继承跟踪石的连续命中约束 */
	g_iLastTracTarget[client] = 0;


	/* 新一条命/新回合不继承"手里那颗石头"的记录(实体本身会被引擎清掉) */
	g_iHeldRock[client]	  = INVALID_ENT_REFERENCE;
	g_bPredActive[client] = false;

	/* 轨迹预测的临时状态(扔石窗口/平滑/自检/日志节流/实飞记录)一并清掉 */
	g_fPredUntil[client]	 = 0.0;
	g_fPredTestUntil[client] = 0.0;
	g_fPredLogAt[client]	 = 0.0;
	g_bPredSmoothInit[client] = false;
	g_bFlyActive[client]	 = false;
	g_iFlyRock[client]		 = INVALID_ENT_REFERENCE;
	Pred_ResetCache(client);

	/* 坦克视野: 新一条命/新回合不继承上一辆坦克的存活计时、范围提示、
	   看不见计时、扣控状态与掉控标记(掉控标记只在 Reset 里清, 见 Timer_TankVision 的说明) */
	VisionClearTracking(client);
	g_bVisionDropped[client]   = false;
	g_fVisionDroppedAt[client] = 0.0;
}

/* ===========================================================================
	坦克视野(自 l4d2_tank_vision.sp 合并) —— 实现
   =========================================================================== */

void OnTankVisionCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	/* 1) 开关 / 判定间隔变了: 定时器按新间隔重建(句柄失效也安全, 见 StartTankVisionTimer) */
	StartTankVisionTimer();

	/* 2) 范围 / 门槛 / 速率变了: 把各坦克"已通知范围"标记复位, 下一次判定按新值重新观察。
	     不复位的话, 改完范围后第一次比较会拿旧值当基准, 要么该提示的不提示, 要么把
	     "范围变宽"误报成"收紧"全服刷一条(用户会以为插件在乱改范围)。 */
	for (int i = 1; i <= MaxClients; i++)
		g_fVisionRangeMark[i] = -1.0;

	/* 3) 现场核对: 改了参数后到底读到了什么(只在 debug>=1 时写, 默认安静) */
	if (Apex[APEX_TV_DEBUG].IntValue >= 1)
	{
		char sName[64];
		GetConVarName(convar, sName, sizeof(sName));

		LogMessage("[tankvision] cvar %s: %s -> %s | 生效值 enable=%d range=%.0f dot=%.2f interval=%.2f step=%.1f start=%.0fs alive=%.0fs(+%.1f) trac+%.1f seen_clear=%d force=%d gate=%d force_drop=%d force_blind=%d",
			sName, oldValue, newValue,
			Apex[APEX_TV_ENABLE].IntValue, Apex[APEX_TV_RANGE].FloatValue, Apex[APEX_TV_DOT].FloatValue,
			Apex[APEX_TV_INTERVAL].FloatValue, VisionBaseStep(), VisionStartTime(), VisionAliveTime(),
			Apex[APEX_TV_ALIVE_EXTRA].FloatValue, Apex[APEX_TV_TRAC_EXTRA].FloatValue,
			Apex[APEX_TV_SEEN_CLEAR].IntValue, Apex[APEX_TV_FORCE].IntValue, Apex[APEX_TV_GATE].IntValue,
			Apex[APEX_TV_FORCE_DROP].IntValue, Apex[APEX_TV_FORCE_BLIND].IntValue);
	}
}

void StartTankVisionTimer()
{
	/* 换图时引擎可能已经把 TIMER_REPEAT 干掉, 句柄这时是失效的: 先确认有效再 delete,
	   否则会刷 "Invalid Handle"(极端情况下该句柄槽位被复用还会误关别人的定时器) */
	if (g_hTankVisionTimer != null && IsValidHandle(g_hTankVisionTimer))
		delete g_hTankVisionTimer;

	g_hTankVisionTimer = null;

	/* 不论开关都常驻这个定时器(体里自己判断开关): 万一 cvar 在本插件加载前就已设好, 不会触发变更钩子 */
	float fInterval = Apex[APEX_TV_INTERVAL].FloatValue;
	if (fInterval < 0.05)
		fInterval = 0.05;
	if (fInterval > 1.0)
		fInterval = 1.0;

	g_hTankVisionTimer = CreateTimer(fInterval, Timer_TankVision, _, TIMER_REPEAT);
}

/* 清掉某个玩家的坦克视野跟踪状态(不是坦克 / 插件关闭 / Reset 时调用) */
void VisionClearTracking(int client)
{
	if (client < 1 || client > MaxClients)
		return;

	g_fTankCtrlStart[client]   = 0.0;
	g_fVisionAliveBias[client]= 0.0;
	g_fVisionRangeMark[client] = -1.0;
	g_fVisionUnseenAt[client]  = 0.0;
	g_bVisionPenalty[client]   = false;
	g_bVisionAnnounced[client] = false; /* 下一辆坦克重新播报一次“插件接管控制权” */
	g_bVisionTracHit[client]   = false;
	g_fVisionTracAt[client]    = 0.0;
	g_iVisionMeter[client]     = 0;
	g_fVisionEngineAt[client]  = 0.0;
	g_fVisionEngAcc[client]    = 0.0;
	g_fVisionEngSpan[client]   = 0.0;
	g_fVisionEngRate[client]   = 0.0;
	g_bTVGateLogged[client]    = false;
	g_fVisionMeterF[client]    = 0.0;
	g_fVisionSeenHold[client]  = -1.0;
	g_fVisionLosSeenAt[client]= 0.0; /* 1.7.7: los_delay 宽限计时一起清(否则下一辆坦克会带着上一位的"看不见起点") */
	g_fVisionPayAt[client]     = 0.0;
	/* 采样点不接受 0: 0 会让下一次结算算出 fDt = GetGameTime() - 0 = 几百秒, 一帧把怒气
	   涨满(玩家体感 = 二控/回控/换人后瞬间掉控)。这里写"离开跟踪的这一刻", 于是任何漏了
	   初始化的重启路径最多也只是少扣一帧; 真正的初始化在各控制段起点(见 Timer_TankVision)。 */
	g_fVisionSampleAt[client]  = GetGameTime();
	g_fVisionChatAt[client]    = 0.0;
}

void VisionClearAll()
{
	for (int i = 1; i <= MaxClients; i++)
		VisionClearTracking(i);
}

/* ===========================================================================
	坦克生命期记录: "这辆坦克活了多久", 与"哪个 client 在控"完全解耦
   ---------------------------------------------------------------------------
   为什么 1.7.2 的三条交接桥(两条 forward + 孤儿记录)还不够:
     * VisionClearTracking(由 0.25 秒轮询对"不再是坦克"的 client 调用)会把
       g_fTankCtrlStart / g_fVisionAliveBias 一起清 0, 所以"重新拿到控制权"那一刻再去读
       "上一位/上一段的计时"通常已经是 0 —— 同一玩家二控、给克、掉线换人都一样;
     * L4D_OnReplaceTank 的官方说明: "Not invoked if tank is bot" ——
       "AI 坦克 -> 玩家"这一跳它根本不报;
     * L4D2_OnTankPassControl(由 l4d2lib_edi 在玩家抓到 tank_claw 时发出)报的
       "上一辆坦克"就是那只 AI 坦克(bot 槽位, 职业 8)时, 1.7.2 新加的 IsTankEntity
       防串号判定会把这条真实交接整条丢掉; 就算放行, 旧坦克的 per-client 计时也早被
       轮询清空, VisionCarryTankAge 在 fAlive <= 0 处 return;
     * 孤儿记录全局只有一份, 会被"AI 坦克那一段"先接走; 等 AI 交出控制权时,
       bot 槽位常常已经不在游戏里(IsPlayerAlive 为假), AI 那份计时连孤儿都写不下来。
   所以存活计时改存在下面这组"记录槽"上: 它不属于任何 client, 只有
   "坦克死了 / 回合作废 / 被另一位玩家接手" 才结束。
   同一玩家二控的关键判据: **记录还挂在这个 client 名下 = 那辆坦克没死也没被别人接着开
   = 还是同一辆坦克**, 所以回控不需要任何时间窗口(见 VisionLifeAdopt ①)。
   开始时刻允许为负(地图刚加载就接手一段很长的计时), 所以有效性用 g_bVisionLifeOpen 判,
   不能用 start > 0 判。
   =========================================================================== */

/* 关闭一条记录(这条坦克命结束) */
void VisionLifeClose(int slot)
{
	if (slot < 0 || slot >= VISION_LIFE_MAX)
		return;

	g_bVisionLifeOpen[slot]	 = false;
	g_bVisionLifeAI[slot]	 = false;
	g_fVisionLifeStart[slot] = 0.0;
	g_fVisionLifeSeen[slot]	 = 0.0;
	g_iVisionLifeOwner[slot] = 0;
	g_iVisionLifeSeg[slot]	 = 0;
	g_iVisionLifeLastHuman[slot] = 0;
}

/* 回合结束/换图/插件启动: 所有坦克命作废(下一回合的坦克从 0 开始) */
void VisionLifeResetAll()
{
	for (int i = 0; i < VISION_LIFE_MAX; i++)
		VisionLifeClose(i);

	for (int i = 0; i <= MaxClients; i++)
		g_iVisionLifeOf[i] = -1;
}

/* 取一个可用槽位: 先用空槽, 全满就抢"最久没确认"的那条(它一定已经失效) */
int VisionLifeFreeSlot()
{
	int	  slot	  = -1;
	float fOldest = 0.0;

	for (int i = 0; i < VISION_LIFE_MAX; i++)
	{
		if (!g_bVisionLifeOpen[i])
			return i;

		if (slot < 0 || g_fVisionLifeSeen[i] < fOldest)
		{
			slot	= i;
			fOldest = g_fVisionLifeSeen[i];
		}
	}

	if (slot >= 0)
	{
		int iOwner = g_iVisionLifeOwner[slot];

		if (iOwner >= 1 && iOwner <= MaxClients && g_iVisionLifeOf[iOwner] == slot)
			g_iVisionLifeOf[iOwner] = -1;

		VisionLifeClose(slot);
	}

	return slot;
}

/* 这条记录的原控制者此刻是不是一辆活着的坦克: 是 -> 那说明这是 12v12 里"另一辆"
   坦克的记录, 接过来就是串号(存活时间突然变成别人的) */
bool VisionLifeOwnerIsLiveTank(int slot)
{
	int iOwner = g_iVisionLifeOwner[slot];

	/* 先判"在游戏"再判别的: IsPlayerAlive / IsFakeClient 对不在游戏的槽位会抛异常 */
	if (iOwner < 1 || iOwner > MaxClients || !IsClientInGame(iOwner))
		return false;

	return (IsPlayerAlive(iOwner) && IsTankEntity(iOwner));
}

/* 把"这个 client 正在控的这辆坦克"绑到一条记录上(已存活 fAlive 秒)。
   每次开新的控制权段都要调一次, 记录从此跟着这辆坦克走。
   bCountSegment: 这次绑定是不是"新的一段控制权"(sm_tankvision 的"第几段"就靠它;
   调试指令只改存活时间, 不能再把段数 +1, 所以传 false)。 */
void VisionLifeBind(int client, float fNow, float fAlive, bool bCountSegment = true)
{
	if (client < 1 || client > MaxClients)
		return;

	int slot = g_iVisionLifeOf[client];

	if (slot < 0 || slot >= VISION_LIFE_MAX
		|| !g_bVisionLifeOpen[slot] || g_iVisionLifeOwner[slot] != client)
	{
		slot = VisionLifeFreeSlot();

		if (slot < 0)
			return;
	}

	if (fAlive < 0.0)
		fAlive = 0.0;

	g_bVisionLifeOpen[slot]	 = true;
	g_iVisionLifeOwner[slot] = client;
	g_bVisionLifeAI[slot]	 = VisionClientIsFake(client); /* 调用方保证 client 在游戏里(坦克) */
	g_fVisionLifeStart[slot] = fNow - fAlive;		 /* 允许为负: 反正在地上, 不代表失效 */
	g_fVisionLifeSeen[slot]	 = fNow;
	g_iVisionLifeOf[client]	 = slot;

	/* 段数: 同一辆坦克、同一个玩家再拿到一次控制权就是 2 段(二控), 依次累加。
	   AI 坦克那一段不算"玩家的控制权段"(只延续存活时间), 否则 A -> AI -> A 会数成第 3 段。
	   g_iVisionLifeSeg 挂在记录上(跟着这辆坦克走), g_iVisionSegment 是本 client 的镜像。
	   g_iVisionLifeLastHuman 记住这条命上一位真人控制者: 中间被 AI 顶替过也还是"同一个人二控",
	   换成别人接手才会把段数从 0 重新数(见 VisionLifeAdopt ②)。 */
	if (VisionClientIsFake(client))
	{
		g_iVisionSegment[client] = g_iVisionLifeSeg[slot];
	}
	else
	{
		if (bCountSegment)
			g_iVisionLifeSeg[slot]++;

		g_iVisionLifeLastHuman[slot] = client;
		g_iVisionSegment[client]	 = g_iVisionLifeSeg[slot];
	}
}

/* 每轮刷新"这条命还在"(只对活着的坦克调用, 含 AI 坦克) */
void VisionLifeRefresh(int client, float fNow)
{
	if (client < 1 || client > MaxClients)
		return;

	int slot = g_iVisionLifeOf[client];

	if (slot < 0 || slot >= VISION_LIFE_MAX)
		return;

	if (!g_bVisionLifeOpen[slot] || g_iVisionLifeOwner[slot] != client)
		return;

	g_fVisionLifeSeen[slot] = fNow;
}

/* 坦克死了(还带坦克职业的尸体): 这条命结束, 不能被下一辆坦克接走 */
void VisionLifeCloseByClient(int client)
{
	if (client < 1 || client > MaxClients)
		return;

	int slot = g_iVisionLifeOf[client];

	if (slot < 0 || slot >= VISION_LIFE_MAX)
		return;

	if (g_iVisionLifeOwner[slot] != client)
		return;

	g_iVisionLifeOf[client] = -1;
	VisionLifeClose(slot);
}

/* 安全的 client 标签: 交接 forward 传来的索引可能是 -1 / 已经断开(例如 l4d2lib 的
   g_iTankClient 初值是 -1), 直接拿 %N 去格式化会抛 "Invalid client index",
   所以统一先过这个函数再用 %s 拼日志。 */
void VisionClientLabel(int client, char[] buf, int maxlen)
{
	if (IsValidClient(client))
	{
		FormatEx(buf, maxlen, "%N(%d)", client, client);
		return;
	}

	FormatEx(buf, maxlen, "client=%d(不在游戏)", client);
}

/* 某个 client 名下那条记录的存活秒数(即使它此刻已经不是坦克: 交接 forward 的兜底) */
float VisionLifeAgeOfClient(int client, float fNow)
{
	if (client < 1 || client > MaxClients)
		return 0.0;

	int slot = g_iVisionLifeOf[client];

	if (slot < 0 || slot >= VISION_LIFE_MAX)
		return 0.0;

	if (!g_bVisionLifeOpen[slot] || g_iVisionLifeOwner[slot] != client)
		return 0.0;

	float fAge = fNow - g_fVisionLifeStart[slot];

	return (fAge > 0.0) ? fAge : 0.0;
}

/* 接住"这辆坦克"的存活计时(二控 / 掉线换人 / 回控 / 给克都走这里):
     ① 同一个 client 名下还有一条开着的记录 -> **同一辆坦克、同一个玩家又拿到了控制权
        (二控)**, 直接接着算, 不看时间窗口;
     ② 否则找一条"刚失去控制者"的记录(上一位玩家 / AI 坦克留下的那条), 在
        VISION_LIFE_ADOPT_WINDOW 之内接走(= 给克 / 掉线换人)。
   ①为什么可以不看时间窗口: 记录只在三种情况下关闭 —— 坦克死了(轮询看到带坦克职业的尸体)、
   回合作废(VisionResetHandoverState)、被另一位玩家接手(②里转移 owner 或 carry 时关闭)。
   所以"记录还开着 + owner 还是我"本身就等价于"那辆坦克没死、也没被别人接着开",
   隔着 AI 顶替 / stasis / 读条几分钟再接回来也还是同一辆坦克, 时间窗口只会误杀二控。
   ②的挑选规则: 记录的原控制者此刻必须不是活着的坦克(否则那是另一辆坦克);
   多条候选时取"最近一次确认"最新的一条 —— 正在交接的那辆坦克一定是最新的。
   接住时把 bHandover 置真: 调用方据此把上一任的 per-life 闩锁(掉控/写满/强制掉控)
   全部作废, 否则二控的新一段会被上一段的闩锁锁死(整辆坦克再也不扣控)。 */
float VisionLifeAdopt(int client, float fNow, bool &bHandover)
{
	if (client < 1 || client > MaxClients)
		return 0.0;

	int slot = g_iVisionLifeOf[client];

	/* ① 同一玩家二控: 记录还开着、owner 还是我 -> 就是同一辆坦克 */
	if (slot >= 0 && slot < VISION_LIFE_MAX
		&& g_bVisionLifeOpen[slot] && g_iVisionLifeOwner[slot] == client)
	{
		float fSelf = fNow - g_fVisionLifeStart[slot];

		if (fSelf > 0.0)
		{
			g_fVisionLifeSeen[slot] = fNow;
			bHandover				= true;

			VisionLogKey("%N 又拿到同一辆坦克的控制权(第 %d 段): 存活计时接着算 %.0f 秒",
				client, g_iVisionLifeSeg[slot] + 1, fSelf);

			return fSelf;
		}
	}

	/* ② 接住"刚刚失去控制者"的那条记录 */
	int	  best		 = -1;
	float bestSeen	 = 0.0;
	int	  iCandidates = 0;

	for (int i = 0; i < VISION_LIFE_MAX; i++)
	{
		if (!g_bVisionLifeOpen[i] || i == slot)
			continue;

		if (g_iVisionLifeOwner[i] == client)
			continue;

		if ((fNow - g_fVisionLifeSeen[i]) > VISION_LIFE_ADOPT_WINDOW)
			continue;

		if (VisionLifeOwnerIsLiveTank(i))
			continue;

		iCandidates++;

		if (best < 0 || g_fVisionLifeSeen[i] > bestSeen)
		{
			best	 = i;
			bestSeen = g_fVisionLifeSeen[i];
		}
	}

	if (best < 0)
		return 0.0;

	float fAge = fNow - g_fVisionLifeStart[best];

	if (fAge <= 0.0)
		return 0.0;

	int iOldOwner = g_iVisionLifeOwner[best];

	/* 记录转交给新的控制者: 存活计时跟着这辆坦克走 */
	if (iOldOwner >= 1 && iOldOwner <= MaxClients && g_iVisionLifeOf[iOldOwner] == best)
		g_iVisionLifeOf[iOldOwner] = -1;

	g_bVisionLifeOpen[best]	 = true;
	g_iVisionLifeOwner[best] = client;
	g_fVisionLifeSeen[best]	 = fNow;
	g_iVisionLifeOf[client]	 = best;

	/* 换人接手: 段数从 0 重新算(这一位玩家拿到的是"他自己的第一段控制权");
	   但如果这条命上一位真人控制者就是他(A -> AI -> A 这种回控), 段数接着数 —— 那还是他的二控 */
	if (g_iVisionLifeLastHuman[best] != client)
		g_iVisionLifeSeg[best] = 0;

	bHandover = true;

	/* 候选有多条说明 12v12 里两辆坦克几乎同时没了控制者, 取的是最新的那条: 留个证据 */
	VisionLogKey("%N 接住这辆坦克的存活计时 %.0f 秒(记录槽 %d, 上一任 client=%d%s, 候选 %d 条)",
		client, fAge, best, iOldOwner, (iOldOwner >= 1 && g_bVisionLifeAI[best]) ? "(AI坦克)" : "", iCandidates);

	return fAge;
}

/* ===========================================================================
	坦克视野: 同一玩家二控(= 第二次完整控制权)当场开新的一段
   ---------------------------------------------------------------------------
   场景(用户报的): 玩家 A 一控正常 -> 控制权被消耗掉(tank_frustrated / 怒气满 / 被收走)
   -> A 又把同一辆坦克拿回来(二控) -> 阶梯可视范围与扣控全都不生效。
   为什么不动这里就一定坏: 同一玩家重新拿到坦克时**不一定再发** player_spawn / tank_spawn
   (引擎可能只改职业/直接把控制权还回来), 于是 Reset() 不跑 -> g_bVisionDropped 一直是 true
   -> Timer_TankVision 里 `if (g_bVisionDropped[i]) { …; continue; }` 把范围判定 /
   seen_clear / 扣控 / 强制换控整段跳过 = "范围和扣控同时全灭"。
   所以判据不能是"有没有 spawn 事件", 而是下面两条**控制权本身**的信号:
     ① 这段命的怒气被复位了(怒气只会往上涨, 变小只可能是引擎/控制权插件重新给了控制权);
     ② 控制权 forward 又把坦克交给这个已经在开的玩家(含 L4D_ReplaceTank(A,A) 这种刷新)。
   命中任一条: 存活计时**原样保留**(同一辆坦克), 但这一段的 per-life 状态全部按新段复位。
   =========================================================================== */
void VisionRenewSegment(int client, float fNow, const char[] reason)
{
	if (client < 1 || client > MaxClients || !IsValidClient(client))
		return;

	/* 存活计时不动: 段数 +1(记录还开着就接着算, 没记录就先按当前存活秒数补一条) */
	int slot = g_iVisionLifeOf[client];

	if (slot >= 0 && slot < VISION_LIFE_MAX && g_bVisionLifeOpen[slot] && g_iVisionLifeOwner[slot] == client)
	{
		/* 这一段的跟踪还在(start > 0) = 同一个控制段里"又拿到一次", 段数在这里 +1;
		   跟踪已经被清掉说明马上要走 VisionBeginControlSegment 开新段, 段数交给那次开段统一 +1,
		   这里只补"记录还活着"的时间戳, 免得数成第 3 段。 */
		if (g_fTankCtrlStart[client] > 0.0)
			g_iVisionLifeSeg[slot]++;

		g_fVisionLifeSeen[slot]	 = fNow;
		g_iVisionSegment[client] = g_iVisionLifeSeg[slot];
	}
	else
	{
		/* 极端情况(插件中途加载 / 记录刚被回收): 先按当前存活秒数补一条记录,
		   并把这一段直接算作第 2 段 —— 走到 VisionRenewSegment 就说明他"又拿到了一次控制权" */
		VisionLifeBind(client, fNow, VisionAliveSeconds(client), false);

		int iNewSlot = g_iVisionLifeOf[client];

		if (iNewSlot >= 0 && iNewSlot < VISION_LIFE_MAX)
		{
			g_iVisionLifeSeg[iNewSlot] = 2;
			g_iVisionSegment[client]   = 2;
		}
	}

	/* 这一段的 per-life 状态全部作废(否则第一段已经扣满 / 已经强制掉控过,
	   第二段就永远不会再扣控 —— 用户看到的"控制权消耗量不生效") */
	g_fVisionRangeMark[client] = -1.0; /* 范围收紧的播报按新段重新走一遍 */
	g_fVisionUnseenAt[client]  = 0.0;
	g_bVisionPenalty[client]   = false;
	g_bVisionAnnounced[client] = false;
	g_bVisionDropped[client]   = false; /* ← 关键: 掉控闩锁就地解开, 不等 Reset() */
	g_fVisionDroppedAt[client] = 0.0;
	g_bVisionWroteFull[client] = false;
	g_bVisionDropTried[client] = false;
	g_fVisionFullAt[client]	   = 0.0;
	g_bVisionTracHit[client]   = false; /* 跟踪石加成按"到掉控/交接为止"归零, 与新段一致 */
	g_fVisionTracAt[client]	   = 0.0;
	g_fVisionChatAt[client]	   = 0.0;

	/* 怒气读数基线对齐到"这一刻的真实值": 否则下一 tick 会把引擎/控制权插件刚写进去的
	   数值当成"引擎自己在掉控", 白白让位 2 秒(force=0 时最明显) */
	g_iVisionMeter[client]	 = GetEntProp(client, Prop_Send, "m_frustration");
	g_fVisionMeterF[client]	 = float(g_iVisionMeter[client]);
	g_fVisionSeenHold[client] = -1.0; /* 新的一段:"看得见冻结"的基线重新取(否则上一段的冻结值会把怒气压低) */
	g_fVisionLosSeenAt[client] = 0.0; /* 1.7.7: 宽限计时也按新段重来, 不让上一段的"看不见起点"续用 */
	g_fVisionEngineAt[client] = 0.0;
	g_fVisionSampleAt[client] = fNow;
	g_fVisionPayAt[client]	  = fNow;

	/* 写入日志(独立开关): 这一段是"又重新拿到一次控制权", 怒气读数被重新对齐; 记一条便于核对 */
	if (Apex[APEX_TV_WRITE_LOG] != null && Apex[APEX_TV_WRITE_LOG].IntValue >= 1)
	{
		char sRenew[160];
		FormatEx(sRenew, sizeof(sRenew), "二阶控制段续期(%s)", reason);
		VisionWriteLogNote(client, sRenew);
	}
	VisionLogKey("%N 开始第 %d 段控制权(%s): 存活计时不动 %.0f 秒, 掉控闩锁/写满/强制掉控标记全部复位",
		client, g_iVisionSegment[client], reason, VisionAliveSeconds(client));
}

/* ===========================================================================
	坦克视野: 存活计时跨控制权交接(给克 / 掉线换人 / 二控)延续
   ---------------------------------------------------------------------------
   存活秒数是"这辆坦克活了多久", 不是"这个控制者控了多久":
     同一辆坦克换控制者时(给克 / 掉线换人 / 同一玩家回控 = 二控), 存活计时必须接着算,
     否则 l4d2_tankvision_start_time(接管门槛) / l4d2_tankvision_alive_time(存活满门限
     的扣控加成) / t1~t3_time(范围阶梯) 每次重新拿到控制权都从头开始, 这些"按时间生效"的
     控制权消耗量就永远看不到效果(用户反馈的"二控后大概率失效")。
   只有新 spawn 的一辆坦克才从 0 开始。
   =========================================================================== */

/* 某个控制者身上记着的"这辆坦克已存活秒数"(没在跟踪就是 0) */
float VisionTankAgeSeconds(int client)
{
	if (client < 1 || client > MaxClients)
		return 0.0;

	if (g_fTankCtrlStart[client] > 0.0)
		return VisionAliveSeconds(client);

	return 0.0;
}

/* 引擎的"坦克控制权传递次数"; native 不可用时返回 -1(调用方必须按"没有旁证"处理) */
int VisionTankPassedCount()
{
	if (!g_bVisionPassNative)
		return -1;

	return L4D2Direct_GetTankPassedCount();
}

/* 有没有"整辆坦克确实换人了"的旁证(给克 / 掉线换人 / AI 递交给下一位)。
   ⚠ 这只服务于"换人", **不用于判定同一玩家二控**(同一个人回控时传递次数不一定变、
   也不一定有下一位玩家); 二控走生命期记录 + 怒气复位两条判据。
   换人时引擎一般会先把坦克交给 AI 再交给下一位玩家, 所以这两个信号都可能成立:
     ① 传递次数在留孤儿记录之后又 +1 过;
     ② 场上正有一辆 AI 坦克带着"遗传下来的存活秒数"(g_fVisionAliveBias > 0, 只有接手过计时才会有)。 */
bool VisionOrphanHandoffEvidence()
{
	int iPassNow = VisionTankPassedCount();
	if (iPassNow >= 0 && g_iVisionOrphanPass >= 0 && iPassNow > g_iVisionOrphanPass)
		return true;

	for (int i = 1; i <= MaxClients; i++)
	{
		/* 必须先判"在游戏"再判 IsFakeClient: IsFakeClient 对未连接槽位会抛
		   "Client %d is not connected"(SourceMod 核心: !IsConnected 就报错), 而本服
		   MaxClients 被多槽位扩展放大、空槽远多于在线人数, 0.2 秒一轮的 Timer_TankVision
		   每轮都会踩到空槽, 于是每次判定都刷一条同样的异常。
		   AI 坦克是已连接且在游戏里的, 这个顺序不会把它挡掉。 */
		if (IsClientInGame(i) && IsFakeClient(i) && IsTankEntity(i) && g_fTankCtrlStart[i] > 0.0 && g_fVisionAliveBias[i] > 0.0)
			return true;
	}

	return false;
}

/* "迟到接手"能不能用这条孤儿记录(新控制者已经开段、但那只 AI 坦克还没轮到轮询的情况):
     * 来源是 AI 坦克 : 换人里最常见的形态(玩家 -> AI -> 下一位), 直接允许;
     * 来源是真人     : 只有"AI 那一段快到没轮到轮询"才会这样, 所以要求孤儿足够新且拿到换人
                       旁证, 避免把 12v12 另一辆真人坦克的存活秒数接过来(存活时间会突然变成别人的);
     * 来源未知(0)   : 按 AI 处理。 */
bool VisionOrphanSourceOkForLateAdopt(int client, float fNow)
{
	if (g_iVisionOrphanSrc == 0)
		return true;

	if (g_iVisionOrphanSrc < 1 || g_iVisionOrphanSrc > MaxClients)
		return false;

	if (g_iVisionOrphanSrc == client)
		return true;

	/* g_iVisionOrphanSrc 只保证是"存进来时的槽位号": 留下记录的那位可能已经掉线,
	   而 IsFakeClient 对未连接槽位会抛 "Client %d is not connected"(与上面同一处证据)。
	   不在游戏里就按"来源不是 AI"处理, 落到下面更严格的"窗口 + 换人旁证"分支。 */
	if (IsClientInGame(g_iVisionOrphanSrc) && IsFakeClient(g_iVisionOrphanSrc))
		return true;

	return ((fNow - g_fVisionOrphanAt) <= VISION_ORPHAN_WINDOW && VisionOrphanHandoffEvidence());
}

/* 坦克暂时没人控(掉控 / 掉线 / 换人, 到下一个控制者接手之间): 把这辆坦克已经活了多少秒
   存成"孤儿", 下一位接手的人接着算。
   src = 留下这条记录的 client(0=来源未知)。用它区分两类接手:
     * src == 接手的人 : 同一个人又拿回这辆坦克(回控), 任何时候都允许接;
     * src != 接手的人 : 整辆坦克换人了(掉控 -> AI -> 下一位 / 掉线换人), 只在
       VISION_ORPHAN_WINDOW 这个短窗口内允许接, 免得 12v12 两辆坦克互相串号。 */
void VisionStashTankAge(int src, float fAlive)
{
	if (fAlive <= 0.0)
		return;

	float fNow = GetGameTime();

	/* 同一时刻只留一份: 同源且已经记过更大的值就不覆盖(保持单调);
	   不同来源则后写的覆盖(它才是刚刚掉控的那辆坦克) */
	if (g_fVisionOrphanAt > 0.0 && (fNow - g_fVisionOrphanAt) <= VISION_ORPHAN_WINDOW
		&& g_iVisionOrphanSrc == ((src >= 1 && src <= MaxClients) ? src : 0)
		&& g_fVisionOrphanAlive >= fAlive)
		return;

	g_fVisionOrphanAlive = fAlive;
	g_fVisionOrphanAt	 = fNow;
	g_iVisionOrphanSrc	 = (src >= 1 && src <= MaxClients) ? src : 0;
	g_iVisionOrphanPass	 = VisionTankPassedCount();
}

/* 回合结束/换图: 所有"交接中的存活计时"作废, 下一回合的坦克从 0 开始 */
void VisionResetHandoverState()
{
	g_fVisionOrphanAlive = 0.0;
	g_fVisionOrphanAt	 = 0.0;
	g_iVisionOrphanSrc	 = 0;
	g_iVisionOrphanPass	 = -1;

	for (int i = 1; i <= MaxClients; i++)
	{
		g_fVisionCarryAlive[i] = 0.0;
		g_fVisionCarryAt[i]	   = 0.0;
		g_bVisionCarryValid[i] = false;
		g_bVisionCarriedOut[i] = false;
	}

	/* 坦克生命期记录也一起作废: 上一回合那辆坦克的存活秒数不能被这一回合的坦克接走 */
	VisionLifeResetAll();
}

/* 安全的 IsFakeClient: 必须先确认在游戏里 —— IsFakeClient 对未连接/不在游戏的槽位会抛
   "Client %d is not connected"(SourceMod 核心), 而本服 MaxClients 被多槽位扩展放大,
   空槽远多于在线人数 */
bool VisionClientIsFake(int client)
{
	if (!IsValidClient(client))
		return false;

	return IsFakeClient(client);
}

/* 取出"接手过来的存活秒数"(没有/过期就是 0)。
   @param bHandover	输出: 这次是不是控制权交接/接手(交接来的控制段要清掉上一任的 per-life 闩锁)
   @param bAllowOrphan	是否允许使用"孤儿"记录
   @param bAnySource	接孤儿记录时是否允许"不是留记录的那个人"来接:
			 true  = 整辆坦克换人(掉控 -> AI -> 下一位 / 掉线换人)
			 false = 只允许同一个人回控这辆坦克(新 spawn 的坦克不该继承别人的计时) */
float VisionTakeHandoverAge(int client, float fNow, bool &bHandover, bool bAllowOrphan = true, bool bAnySource = true)
{
	bHandover = false;

	if (client < 1 || client > MaxClients)
		return 0.0;

	float fAlive = 0.0;

	/* 1) 交接钩子点名的存活秒数(给克/二控: 旧控制者 -> 新控制者)。
	      必须要求这条 carry 真的带秒数(> 0): 0 值 carry 说明旧控制者那边查不到计时,
	      它不能算"已经交接过了", 否则下面的孤儿记录(真正的计时)会被当成过期清掉。 */
	if (g_bVisionCarryValid[client])
	{
		if ((fNow - g_fVisionCarryAt[client]) <= VISION_CARRY_WINDOW && g_fVisionCarryAlive[client] > 0.0)
		{
			fAlive	 = g_fVisionCarryAlive[client] + (fNow - g_fVisionCarryAt[client]);
			bHandover = true;
		}

		g_bVisionCarryValid[client] = false;
		g_fVisionCarryAlive[client] = 0.0;
		g_fVisionCarryAt[client]	= 0.0;
	}

	/* 2) 掉控到接手之间的孤儿记录(没有交接钩子的路径, 例如 AI 坦克 -> 玩家 / 掉线换人)。
	      换人的主链路就走这条: 引擎先把坦克交给 AI, 再由控制权插件交给下一位玩家,
	     而 L4D_OnReplaceTank 只报"玩家 -> 玩家", 这一段它不报 —— 所以必须靠孤儿记录接续。
	      同源记录随时可接; 换人接手要在窗口内, 而且来源那位此刻不能又是活着的坦克
	      (那说明他还在开自己那辆坦克, 接过来就是串号)。窗口在"有换人旁证"时放宽,
	      因为 stasis/等分配可能要好几秒, 3 秒会漏掉真正在等分配的那一段。 */
	if (!bHandover && bAllowOrphan && g_fVisionOrphanAt > 0.0)
	{
		bool bSrcStillTank = (g_iVisionOrphanSrc >= 1 && g_iVisionOrphanSrc <= MaxClients
			&& g_iVisionOrphanSrc != client && IsTankEntity(g_iVisionOrphanSrc));

		if (g_iVisionOrphanSrc == client)
		{
			if ((fNow - g_fVisionOrphanAt) <= VISION_CARRY_WINDOW)
			{
				fAlive	 = g_fVisionOrphanAlive + (fNow - g_fVisionOrphanAt);
				bHandover = true;
			}
		}
		else if (bAnySource && !bSrcStillTank)
		{
			float fWindow = VisionOrphanHandoffEvidence() ? VISION_ORPHAN_TAKEOVER_WINDOW : VISION_ORPHAN_WINDOW;

			if ((fNow - g_fVisionOrphanAt) <= fWindow)
			{
				fAlive	 = g_fVisionOrphanAlive + (fNow - g_fVisionOrphanAt);
				bHandover = true;
			}
		}
	}

	if (bHandover)
	{
		/* 孤儿记录只给下一个接手的人用一次 */
		g_fVisionOrphanAlive = 0.0;
		g_fVisionOrphanAt	 = 0.0;
		g_iVisionOrphanSrc	 = 0;
		g_iVisionOrphanPass	 = -1;
	}

	return (fAlive > 0.0) ? fAlive : 0.0;
}

/* 控制权交接(ZombieManager::ReplaceTank): 把"这辆坦克已经活了多久"交给下一个控制者。
   只记交接信息, 真正的控制段初始化在 VisionBeginControlSegment 里做
   (那一刻引擎还没完成职业切换, 读不到新坦克的怒气)。 */
void VisionCarryTankAge(int iOldTank, int iNewTank)
{
	if (iNewTank < 1 || iNewTank > MaxClients || iOldTank == iNewTank)
		return;

	float fNow   = GetGameTime();
	float fAlive = VisionTankAgeSeconds(iOldTank);

	/* per-client 计时已经被 0.25 秒轮询清掉了(二控链路里几乎必然如此: 旧控制者一交出
	   坦克, 下一轮轮询就 VisionClearTracking): 从"坦克生命期记录"里取这辆坦克的存活秒数。
	   记录不随 client 的跟踪状态清空, 所以它一定还在。 */
	if (fAlive <= 0.0)
		fAlive = VisionLifeAgeOfClient(iOldTank, fNow);

	/* 旧控制者身上已经查不到存活计时(它的控制段早被清掉了 / 索引是旧的):
	   千万不要写一条 0 值 carry —— 接手方会把它当成"已经交接过了", 于是把孤儿记录
	   (真正的那份计时)当成过期清掉, 结果正是"二控后存活时间从 0 开始"。
	   l4d2lib 的 g_iTankClient 只有一份, 12v12 多坦克时很容易指到一个没有计时的旧索引。 */
	if (fAlive <= 0.0)
	{
		char sOld[64];
		char sNew[64];

		VisionClientLabel(iOldTank, sOld, sizeof(sOld));
		VisionClientLabel(iNewTank, sNew, sizeof(sNew));

		VisionLogKey("%s -> %s 控制权交接: 查不到这辆坦克的存活计时(旧控制者已不是坦克且无记录), 按新坦克从 0 开始",
			sOld, sNew);
		return;
	}

	g_fVisionCarryAlive[iNewTank] = fAlive;
	g_fVisionCarryAt[iNewTank]	  = fNow;
	g_bVisionCarryValid[iNewTank] = true;

	/* 旧控制者的存活秒数已经交出去了: 它之后不再是坦克时不要再存一份孤儿(会串到别的坦克) */
	if (iOldTank >= 1 && iOldTank <= MaxClients)
		g_bVisionCarriedOut[iOldTank] = true;

	/* 这辆坦克的存活秒数已经通过交接钩子交出去了: 万一它刚留下过孤儿记录(掉控瞬间写过),
	   一并作废 —— 否则下一位接手时会再叠一次, 存活计时直接翻倍。 */
	if (g_iVisionOrphanSrc == iOldTank)
	{
		g_fVisionOrphanAlive = 0.0;
		g_fVisionOrphanAt	 = 0.0;
		g_iVisionOrphanSrc	 = 0;
		g_iVisionOrphanPass	 = -1;
	}

	/* 旧控制者那条生命期记录也一起结束: 这份存活秒数已经明确交给新控制者了,
	   留着它只会在 VISION_LIFE_ADOPT_WINDOW 这段时间里被 12v12 另一辆坦克的下一位控制者
	   误当成"这辆坦克刚刚没人控"接走(存活时间突然跳到别人的车). 新控制者开新控制段时
	   会用上面这条 carry 把秒数原样接过来。 */
	if (iOldTank >= 1 && iOldTank <= MaxClients)
	{
		int iOldSlot = g_iVisionLifeOf[iOldTank];

		if (iOldSlot >= 0 && iOldSlot < VISION_LIFE_MAX && g_bVisionLifeOpen[iOldSlot]
			&& g_iVisionLifeOwner[iOldSlot] == iOldTank)
		{
			g_iVisionLifeOf[iOldTank] = -1;
			VisionLifeClose(iOldSlot);
		}
	}

	char sOldT[64];
	char sNewT[64];

	VisionClientLabel(iOldTank, sOldT, sizeof(sOldT));
	VisionClientLabel(iNewTank, sNewT, sizeof(sNewT));

	VisionLogKey("%s -> %s 控制权交接: 存活计时延续 %.0f 秒(二控不重置)", sOldT, sNewT, fAlive);
}

/* 开一个新的"控制权段": 第一次看到这个玩家开坦克 / 换人后接手 / 同一玩家二控(没经过 spawn)
   都走这里。
   - 存活计时: 先用交接 forward 点名的 carry, 再用孤儿记录, 都没有就用"坦克生命期记录"
     (VisionLifeAdopt) —— 交接链路里前两条经常拿不到, 靠第三条接续; 三条都没有才从 0 开始
   - per-life 闩锁: 新的一段必须清掉(否则上一段的掉控闩锁/写满标记会把这辆坦克剩下的时间
     全部锁死, 表现就是二控后按时间增加/减少的消耗量一起失效)
   调用方负责保证 g_fTankCtrlStart[client] <= 0(即"这一段还没开始")。 */
void VisionBeginControlSegment(int client, float fNow)
{
	bool  bHandover = false;
	float fAlive	= VisionTakeHandoverAge(client, fNow, bHandover);
	int   iMeter0	= GetEntProp(client, Prop_Send, "m_frustration");

	/* 交接桥(carry / 孤儿)都没给出秒数 —— 交接链路里这是常态: 旧控制者的 per-client 计时
	   在交接之前就被 0.25 秒轮询清掉了。这里从"坦克生命期记录"把这辆坦克的存活计时接过来:
	   同一玩家二控走 ①(记录还挂在他名下), 换人走 ②(窗口 + 原控者已不是活坦克)。 */
	if (fAlive <= 0.0)
		fAlive = VisionLifeAdopt(client, fNow, bHandover);

	g_fTankCtrlStart[client]   = fNow;
	g_fVisionAliveBias[client] = fAlive;
	g_bVisionCarriedOut[client] = false;
	g_fVisionRangeMark[client] = -1.0;
	g_fVisionUnseenAt[client]  = 0.0;
	g_bVisionPenalty[client]   = false;
	g_bVisionAnnounced[client] = false; /* 新的控制权段(没走 spawn 的换人): 这一辆坦克要能再播报一次 */
	g_bVisionTracHit[client]   = false;
	g_fVisionTracAt[client]	   = 0.0;
	g_fVisionChatAt[client]	   = 0.0;
	g_fVisionSampleAt[client]  = fNow;
	g_iVisionMeter[client]	   = iMeter0;
	g_fVisionEngineAt[client]  = 0.0;
	g_fVisionPayAt[client]	   = fNow;
	g_fVisionMeterF[client]	   = float(iMeter0);
	g_fVisionSeenHold[client]  = -1.0; /* 新的一段: "看得见冻结"基线重新取, 不带上一段的旧值 */
	g_fVisionFullAt[client]	   = 0.0;
	g_bVisionWroteFull[client] = false;
	g_bVisionDropTried[client] = false;

	/* 存活计时同时记到"这辆坦克"上(与 client 解耦): 下一次二控 / 掉线换人 / 回控靠它接续 */
	VisionLifeBind(client, fNow, fAlive);

	if (bHandover)
	{
		/* 控制权交接: 上一任留下的 per-life 闩锁全部作废(这辆坦克现在归新控制者),
		   但存活计时不清(见上面的 fAlive) */
		g_bVisionDropped[client] = false;

		VisionLogKey("%N 开新的控制段(交接): 存活计时延续 %.0f 秒", client, fAlive);
		return;
	}

	/* 不是交接(插件中途加载 / 同一玩家二次拿到同一辆坦克但没经过交接钩子):
	   怒气不满说明这不是"已经掉控的那一辆", 把掉控闩锁解开,
	   否则这一回合就再也不会被本模块惩罚 */
	if (g_bVisionDropped[client] && iMeter0 < 50)
		g_bVisionDropped[client] = false;

	VisionLogKey("%N 开新的控制段(非交接): 存活计时 %.0f 秒(新坦克从 0 开始)", client, fAlive);
}

/*=========================================================================
|                    坦克视野: 控制权交接 forward                         |
=========================================================================*/

/* ZombieManager::ReplaceTank(同一辆坦克换控制者): 玩家 -> 玩家(给克 / 强制换控)。
   另有"同一玩家"的形态: 控制权插件有时用 ReplaceTank(A, A) 去刷新/重置某个人的控制权,
   那不是换人 —— 按"他的新一段控制权"处理(存活计时不动, per-life 闩锁复位)。 */
public void L4D_OnReplaceTank(int tank, int newtank)
{
	if (tank == newtank)
	{
		VisionRenewSegment(newtank, GetGameTime(), "L4D_ReplaceTank(同一玩家刷新)");
		return;
	}

	/* 目标本来就是已经在开坦克的那位(中间的控制权空档我们没看到):
	   不写一条没人消费的 carry, 让他走定时器里"怒气被复位 -> VisionRenewSegment"那条路 */
	if (newtank >= 1 && newtank <= MaxClients && g_fTankCtrlStart[newtank] > 0.0)
	{
		VisionLogKey("ReplaceTank: %N 本来就在开坦克(存活 %.0f 秒, 第 %d 段), 不按换人处理",
			newtank, VisionAliveSeconds(newtank), g_iVisionSegment[newtank]);
		return;
	}

	VisionCarryTankAge(tank, newtank);
}

/* l4d2lib 的坦克传递通知: 由 l4d2lib / l4d2lib_edi 在玩家"抓到 tank_claw"即接管坦克时发出
   (本仓库 12v12 通过 cfg/generalfixes.cfg 加载 optional/another/l4d2lib_edi.smx, 所以这条是活的)。
   证据(l4d2lib_edi/tanks.sp): 它在 item_pickup("tank_claw") 时 Call_StartForward, 参数是
   (上一辆坦克的 client, 新坦克的 client, 第五个是 l4d2lib 自己的计数器); 而 L4D_OnReplaceTank
   的官方说明是 "Not invoked if tank is bot", 所以"AI 坦克 -> 玩家"这一跳只有这里能报。
   注意: 本服的"二控"= **同一玩家第二次拿到完整控制权**, 与"换人"是两条不同的链路;
   两条都可能走到这个 forward, 所以下面按参数分三种情况处理, 不依赖传递次数。 */
public void L4D2_OnTankPassControl(int iOldTank, int iNewTank, int iPassCount)
{
	char sOld[64];
	char sNew[64];

	VisionClientLabel(iOldTank, sOld, sizeof(sOld));
	VisionClientLabel(iNewTank, sNew, sizeof(sNew));

	/* ① 同一玩家二控: 报出来的新旧坦克是同一个人 -> 他开始了新的一段控制权,
	   存活计时照旧, per-life 闩锁复位(这就是用户报的"二控"那条路)。 */
	if (iOldTank == iNewTank)
	{
		VisionRenewSegment(iNewTank, GetGameTime(), "TankPassControl(同一玩家二控)");
		return;
	}

	/* ② 新坦克本来就已经在我们的跟踪里(没看到中间的控制权空档):
	   不写一条没人消费的 carry, 交给定时器的"怒气被复位 -> VisionRenewSegment"判定 */
	if (iNewTank >= 1 && iNewTank <= MaxClients && g_fTankCtrlStart[iNewTank] > 0.0)
	{
		VisionLogKey("坦克传递 #%d: %s -> %s 但新坦克本来就在开(存活 %.0f 秒, 第 %d 段), 不按换人处理",
			iPassCount, sOld, sNew, VisionAliveSeconds(iNewTank), g_iVisionSegment[iNewTank]);
		return;
	}

	/* ③ 换人(给克 / 掉线换人 / AI 递交给下一位):
	   l4d2lib 里记录的"上一辆坦克"只有一份, 12v12 同时两辆坦克时可能指到另一辆还在开的
	   真人坦克上, 那不是"这辆坦克换人", 不交接(否则另一辆坦克的存活秒数会被搬过来)。
	   只挡"另一位真人坦克还在开": 旧坦克是 AI 坦克时是正常的交接形态。 */
	if (IsTankEntity(iOldTank) && !VisionClientIsFake(iOldTank))
	{
		VisionLogKey("坦克传递 #%d: %s -> %s 忽略(上一辆还是活着的真人坦克, 是另一辆车)",
			iPassCount, sOld, sNew);
		return;
	}

	VisionCarryTankAge(iOldTank, iNewTank);

	VisionLogKey("坦克传递 #%d: %s -> %s", iPassCount, sOld, sNew);
}

/* 按"坦克存活时长"给出这一档的可见范围(后加的档覆盖前面的, 基准 = l4d2_tankvision_range)。
   阶梯档的 range <= 0 视为"这一档不生效"(保持上一档), 不把范围放开成无限:
   range = 0 在下面表示"无限", 配置写 0 的语义必须是"不收紧"而不是"全图可见"。 */
float VisionRangeByAlive(float fAlive)
{
	/* 测试指令强制范围优先(绕过阶梯) */
	if (g_fVisionRangeOverride > 0.0)
		return g_fVisionRangeOverride;

	float fRange = Apex[APEX_TV_RANGE].FloatValue;
	float fTime;
	float fTier;

	fTime = Apex[APEX_TV_T1_TIME].FloatValue;
	fTier = Apex[APEX_TV_T1_RANGE].FloatValue;
	if (fTime > 0.0 && fTier > 0.0 && fAlive >= fTime)
		fRange = fTier;

	fTime = Apex[APEX_TV_T2_TIME].FloatValue;
	fTier = Apex[APEX_TV_T2_RANGE].FloatValue;
	if (fTime > 0.0 && fTier > 0.0 && fAlive >= fTime)
		fRange = fTier;

	fTime = Apex[APEX_TV_T3_TIME].FloatValue;
	fTier = Apex[APEX_TV_T3_RANGE].FloatValue;
	if (fTime > 0.0 && fTier > 0.0 && fAlive >= fTime)
		fRange = fTier;

	if (fRange < 0.0)
		fRange = 0.0;

	return fRange;
}

/* 当前生效的"视野范围阶梯"门槛(秒); 0 = 还在用基准 range, 没有任何阶梯门槛生效。
   判定条件必须与 VisionRangeByAlive 一字不差(同一组 cvar、同一个"档位 range<=0 视为
   不生效"规则), 否则提示里报的门槛会与实际收紧的那一档对不上 —— 用户看到的就是
   "1控提示 330 秒 / 二控提示 240 秒"这种同一件事两个数字。 */
float VisionRangeTierTime(float fAlive)
{
	float fTierTime = 0.0;
	float fTime;
	float fTier;

	fTime = Apex[APEX_TV_T1_TIME].FloatValue;
	fTier = Apex[APEX_TV_T1_RANGE].FloatValue;
	if (fTime > 0.0 && fTier > 0.0 && fAlive >= fTime)
		fTierTime = fTime;

	fTime = Apex[APEX_TV_T2_TIME].FloatValue;
	fTier = Apex[APEX_TV_T2_RANGE].FloatValue;
	if (fTime > 0.0 && fTier > 0.0 && fAlive >= fTime)
		fTierTime = fTime;

	fTime = Apex[APEX_TV_T3_TIME].FloatValue;
	fTier = Apex[APEX_TV_T3_RANGE].FloatValue;
	if (fTime > 0.0 && fTier > 0.0 && fAlive >= fTime)
		fTierTime = fTime;

	return fTierTime;
}

/* 取控制权插件的 cvar 值(句柄缓存; 对方被热卸载时句柄会失效, 这时重新查一次, 仍没有就用 fallback) */
float VisionControlCvar(ConVar &cv, const char[] name, float fFallback)
{
	if (cv == null || !IsValidHandle(cv))
		cv = FindConVar(name);

	return (cv == null) ? fFallback : cv.FloatValue;
}

/* 每格怒气的基础幅度(%): <=0 时自动读控制权插件的 tankcontrol_trac_base, 缺失按 5 */
float VisionBaseStep()
{
	/* 基础扣控幅度只认本插件自己的 l4d2_tankvision_step(默认 5).
	   以前这里会自动读 tankcontrol_trac_base, 那个 cvar 在某些配置下是 0,
	   结果被夹成 1, 面板上就出现"基础 1" —— 现在不再做这种隐式回退. */
	float f = Apex[APEX_TV_STEP].FloatValue;

	if (f <= 0.0 || f > 100.0)
		f = 5.0;

	return f;
}

/* ---------------------------------------------------------------------------
	1.7.7: 引擎口径的"看不见宽限"与"引擎最后看见时刻"
	---------------------------------------------------------------------------
	引擎的判定链(泄露源码 terrorplayerthinks.cpp:2784 + 2336, 现版二进制双平台复核):
	    UpdateZombieFrustration():  GetTimeSinceThreatInLOS() > z_frustration_los_delay 才涨
	    CheckEnemySightings() 坦克分支: TargetScan(this, team, 2.0f, 10000.0f) 命中就 Start()
	GetTimeSinceThreatInLOS() 就是 m_threatInLOSTimer.GetElapsedTime(), 而它的 m_timestamp
	正是 gamedata 里记的 TankLastSeenOffset(+0x313C / +0x3128)。
	所以插件直接读这一个字段, 得到的语义和引擎**完全一致**:
	    看得见 = (GetGameTime() - m_timestamp) <= los_delay
	读不到(Timer 没启动过, 值为 <=0 或是垃圾)时按"从未看见过"= 看不见处理。 */
float VisionLosDelay()
{
	float f = Apex[APEX_TV_LOS_DELAY].FloatValue;

	/* -1(默认) = 自动跟随引擎自己的 z_frustration_los_delay。
	   找不到那个 cvar 就按引擎默认 2 秒 —— 绝不能变成 0 秒: 0 秒 = 完全没有宽限,
	   等于把 1.7.6 及以前的"瞬时判定"bug 又装回去。 */
	if (f < 0.0)
	{
		/* 句柄缓存(与 VisionControlCvar 同一套做法): 这个函数每个判定周期对每辆坦克都会被
		   调到, 每拍 FindConVar 是纯浪费; 对方 cvar 不存在时句柄保持 null, 每次都会重查,
		   不会有"缓存了一个失效句柄"的问题。 */
		if (g_hZFrLosDelay == null || !IsValidHandle(g_hZFrLosDelay))
			g_hZFrLosDelay = FindConVar("z_frustration_los_delay");

		f = (g_hZFrLosDelay == null) ? 2.0 : g_hZFrLosDelay.FloatValue;
	}

	if (f < 0.0)
		f = 0.0;
	if (f > 60.0)
		f = 60.0;

	return f;
}

/* 读引擎记录的「最后看见生还者时刻」距今多少秒。返回 -1 = 读不到/字段不像时间(调用方按看不见处理) */
float VisionEngineUnseenSeconds(int tank)
{
	/* 偏移没从 gamedata 读到就不许按偏移读内存(见 g_bTVOffsetsValid 说明) */
	if (!g_bTVOffsetsValid)
		return -1.0;

	if (GetEntityAddress(tank) == Address_Null)
		return -1.0;

	float fLast = view_as<float>(LoadFromAddress(
		GetEntityAddress(tank) + view_as<Address>(g_iTVLastSeenOffset), NumberType_Int32));

	/* IntervalTimer 没启动过时 m_timestamp 是 -1; 引擎的 GetElapsedTime() 这时返回 99999.9。
	   反过来, 明显大于当前游戏时长或者为负的值都不是有效时间戳。 */
	float fNow = GetGameTime();

	if (fLast <= 0.0 || fLast > fNow + 1.0)
		return -1.0;

	float fAgo = fNow - fLast;

	if (fAgo < 0.0)
		fAgo = 0.0;

	return fAgo;
}

/* 1.7.7 主判定: 这辆坦克"看不见生还者"是否已经成立。
   los_source=1(默认, 引擎口径): 只看引擎自己的计时器, 与朝向/阶梯范围完全无关。
   los_source=0(旧口径): 插件几何判定 + 同样补上 los_delay 宽限。
   bSeeOut 输出最终判定(给调试面板用)。 */
bool VisionJudgementUnseen(int tank, float fRange, float &fNearest, bool &bSeeOut)
{
	float fDelay = VisionLosDelay();

	/* ---- 引擎口径 ---- */
	if (Apex[APEX_TV_LOS_SOURCE].BoolValue)
	{
		float fAgo = VisionEngineUnseenSeconds(tank);

		fNearest = 0.0;

		/* 读不到(计时器没启动) -> 引擎那边 GetElapsedTime() 是 99999.9, 也就是"看不见" */
		if (fAgo >= 0.0 && fAgo <= fDelay)
		{
			bSeeOut = true;
			return false;
		}

		/* 引擎说"看不见", 但这里要分清是**哪种**看不见:
		     挡住(PVS/墙) -> 真的看不见, 该扣;
		     雾          -> 引擎的 IsAbleToSee 里有 IsHiddenByFog(range), 而雾的终点
		                    end 在不少地图上只有 1200~2500(见下面说明), 于是"隔着大半个
		                    地图却视线通畅"在引擎眼里也算看不见 —— 这是原版行为, 但大服
		                    普遍不接受(社区直接用 stripper 把 fogend 调大来治, 例如本仓库
		                    cfg/stripper/.../c8m3_sewers.cfg 的 "Fix the fog by the burger
		                    tank causing tanks to lose rage even while they have sight")。
		   l4d2_tankvision_los_ignore_fog=1 时补一次**不含雾、不限朝向**的纯几何判定:
		   l4d2_tankvision_los_fog_range 内视线通畅就算看得见 -> 不扣控。
		   这个距离默认 10000(与引擎坦克扫描的 MaxRange 一致), 写 0 = 不限距离(整张图)。
		   注意这里故意**不用** l4d2_tankvision_range(2000) 或阶梯范围(500):
		   那等于又引入一个新的"引擎看得见、插件硬扣" —— 正是要修的问题本身。 */
		if (Apex[APEX_TV_LOS_IGNORE_FOG].BoolValue)
		{
			/* 用雾兜底自己的距离(默认 10000, 与引擎坦克扫描一致), 不是 l4d2_tankvision_range:
			   后者只有 2000, 会漏掉 2000~10000 这一大段"引擎因雾判看不见、其实视线通畅"的情况。 */
			float fFogRange = Apex[APEX_TV_LOS_FOG_RANGE].FloatValue;
			if (fFogRange < 0.0)
				fFogRange = 0.0;

			if (VisionCanSeeSurvivor(tank, fFogRange, fNearest, true))
			{
				bSeeOut = true;
				return false;
			}
		}

		bSeeOut = false;
		return true;
	}

	/* ---- 旧口径: 插件几何 + 宽限。
	   朝向由 l4d2_tankvision_min_fov_dot 决定(-1 = 不限, 默认), 所以这里必须传 false:
	   传 true 会把朝向锥整个关掉, 那个 cvar 就变成永远不生效的死开关。 */
	bSeeOut = VisionCanSeeSurvivor(tank, fRange, fNearest, false);

	if (bSeeOut)
	{
		g_fVisionLosSeenAt[tank] = 0.0;	/* 引擎这一拍确认看得见 -> 宽限计时清零 */
		return false;
	}

	/* 看不见: 从这里开始累计"连续看不见"的时长, 超过 los_delay 才算真看不见 */
	float fNow = GetGameTime();

	if (g_fVisionLosSeenAt[tank] <= 0.0)
	{
		g_fVisionLosSeenAt[tank] = fNow;
		return false;
	}

	return (fNow - g_fVisionLosSeenAt[tank]) >= fDelay;
}

/* 接管门槛(秒): 坦克存活满这么久之后, 插件才开始接管控制权 */
float VisionStartTime()
{
	float f = Apex[APEX_TV_START_TIME].FloatValue;
	return (f > 0.0) ? f : 0.0;
}

/* 存活加成门限(秒): 存活满这么久后每秒多扣 1 个点 */
float VisionAliveTime()
{
	float f = Apex[APEX_TV_ALIVE_TIME].FloatValue;
	return (f > 0.0) ? f : 0.0;
}

/* 跟踪石加速持续时长(秒): tankcontrol_trac_after; 0 = 直到坦克死亡/控制权交接 */
float VisionTracAfter()
{
	float f = VisionControlCvar(g_hTankVisionControlAfter, "tankcontrol_trac_after", 0.0);
	return (f > 0.0) ? f : 0.0;
}

/* 插件强制扣控时, 每秒扣多少(四种情况, 叠加):
     正常                          = 基础 base(默认 5)
     存活满 alive_time(4 分钟)     + alive_extra(默认 1) -> 6
     跟踪石命中过生还者            + trac_extra(默认 1)  -> 6
     两者都有                      -> 7 */
float VisionRate(int tank, float fAlive)
{
	float fRate = VisionBaseStep();

	float fAliveTime = VisionAliveTime();
	if (fAliveTime > 0.0 && fAlive >= fAliveTime)
		fRate += Apex[APEX_TV_ALIVE_EXTRA].FloatValue;

	if (g_bVisionTracHit[tank])
		fRate += Apex[APEX_TV_TRAC_EXTRA].FloatValue;

	if (fRate < 1.0)
		fRate = 1.0;
	if (fRate > 100.0)
		fRate = 100.0;

	return fRate;
}

/* 是否已经进入"插件接管控制权"的阶段: 存活满 start_time(默认 3.5 分钟) */
bool VisionTakeover(float fAlive)
{
	return (fAlive >= VisionStartTime());
}

/* 插件统计的"坦克存活秒数" = 真实拿到坦克的时间 + 调试指令的偏移 */
float VisionAliveSeconds(int client)
{
	float fAlive = (g_fTankCtrlStart[client] > 0.0) ? (GetGameTime() - g_fTankCtrlStart[client]) : 0.0;
	return fAlive + g_fVisionAliveBias[client];
}

/* 存活时间把可见范围收紧时通知全体玩家一次(每收紧一档提示一次)。
   判定口径: -1 = 还没观察过这辆坦克 -> 只记录不提示; 0 = 无限; 只有变小才算收紧。 */
void VisionNotifyRange(int tank, float fRange, float fAlive)
{
	float fPrev = g_fVisionRangeMark[tank];

	if (fPrev < 0.0)
	{
		g_fVisionRangeMark[tank] = fRange;
		return;
	}

	bool bTightened = (fRange > 0.0) && (fPrev <= 0.0 || fRange < fPrev - 0.5);

	g_fVisionRangeMark[tank] = fRange;

	if (!bTightened)
		return;

	/* 1.7.5 提示口径: 这一条只讲"视野判定范围"(多远算看得见), 并把**这一档真实生效的门槛**
	   一起报出来(阶梯门槛 = t1/t2/t3_time 中当前起作用的那一档, 实时读 cvar)。
	   以前这里只报"存活 %d 秒 + 范围", 而接管播报又报 start_time, 玩家就把两条当成同一件事,
	   觉得"一会儿 330 秒一会儿 240 秒"。现在两条各带标签, 同一语义在一控/二控显示同一个门槛。 */
	float fTierTime = VisionRangeTierTime(fAlive);
	char  sTier[48];

	if (fTierTime > 0.0)
		FormatEx(sTier, sizeof(sTier), "阶梯门槛 %d 秒", RoundToNearest(fTierTime));
	else
		FormatEx(sTier, sizeof(sTier), "基准范围, 无阶梯门槛");

	CPrintToChatAll("%s坦克 {lightgreen}%N{default} 存活 {lightgreen}%d{default} 秒, {olive}视野判定范围{default}收紧到 {lightgreen}%d{default} 单位(%s; 只决定多远算“看得见”, 与接管/掉控门槛无关)",
		TAG, tank, RoundToNearest(fAlive), RoundToNearest(fRange), sTier);
}

/* 视线射线的碰撞过滤: 只让世界几何体挡视线, 忽略所有客户端实体(坦克/生还者/其它感染者) */
public bool VisionTraceFilter(int entity, int contentsMask, any data)
{
	if (entity >= 1 && entity <= MaxClients)
		return false;

	return true;
}

bool VisionLineOfSightClear(const float vStart[3], const float vEnd[3])
{
	Handle hTrace = TR_TraceRayFilterEx(vStart, vEnd, MASK_VISIBLE, RayType_EndPoint, VisionTraceFilter);
	bool bClear = !TR_DidHit(hTrace);
	delete hTrace;

	return bClear;
}

/* 判定"这辆坦克现在看得见生还者吗"。fNearest 输出最近的生还者距离(没有生还者时 0, 只用于调试)
   bIgnoreFov: true = 不限朝向(引擎口径), false = 按 min_fov_dot / l4d2_tankvision_dot 收锥。 */
bool VisionCanSeeSurvivor(int tank, float fRange, float &fNearest, bool bIgnoreFov = false)
{
	float vTankEye[3];
	GetClientEyePosition(tank, vTankEye);

	float vAngles[3];
	float vFwd[3];
	GetClientEyeAngles(tank, vAngles);
	GetAngleVectors(vAngles, vFwd, NULL_VECTOR, NULL_VECTOR);

	/* 朝向锥: 引擎口径下不参与(bIgnoreFov=true, 引擎的 TargetScan 用 aimTolerance=2.0 即
	   m_closeDot=-1.0, 等于不限朝向); 旧口径下才读 min_fov_dot, 未设(-1)时回退到旧的 dot 值。
	   注意旧版这里有个 bug: 写 -1 会被夹成 0 = 前半球, 于是"背后的生还者不算看得见",
	   与引擎的 -1.0 正好相反 —— 这正是用户报的"转身就掉控"。 */
	float fDotMin = -1.0;
	if (!bIgnoreFov)
	{
		/* min_fov_dot 是独立的开关, 不再拿它去"回退"旧的 l4d2_tankvision_dot:
		   那个回退在默认值 -1.0 上会被 `>= 0.0` 判成假, 于是 -1 反而变成 0.7 ——
		   默认值彻底失效, 与注释写的"默认不限朝向"相反。现在:
		     min_fov_dot >= -1.0 一律按它自己算(默认 -1.0 = 不限朝向 = 引擎口径);
		     想让旧口径保持旧的 ±45° 行为, 显式写 min_fov_dot 0.7 即可。
		   l4d2_tankvision_dot 仍保留(配置里还有人写它), 但只有在 min_fov_dot 被写成
		   非法值(<-1) 时才拿来兜底, 且同样允许 -1 = 不限。 */
		float fCfg = Apex[APEX_TV_MIN_FOV_DOT].FloatValue;

		if (fCfg < -1.0)
			fCfg = Apex[APEX_TV_DOT].FloatValue;

		fDotMin = fCfg;
		if (fDotMin < -1.0)
			fDotMin = -1.0;
		if (fDotMin > 1.0)
			fDotMin = 1.0;
	}

	fNearest = 0.0;

	for (int j = 1; j <= MaxClients; j++)
	{
		if (j == tank || !IsValidClient(j) || !IsPlayerAlive(j))
			continue;
		if (GetClientTeam(j) != 2)
			continue;

		float vTarget[3];
		GetClientEyePosition(j, vTarget);

		float fDist = GetVectorDistance(vTankEye, vTarget);
		if (fNearest <= 0.0 || fDist < fNearest)
			fNearest = fDist;

		if (fRange > 0.0 && fDist > fRange)
			continue;

		float vDir[3];
		MakeVectorFromPoints(vTankEye, vTarget, vDir);
		NormalizeVector(vDir, vDir);

		/* fDotMin <= -1.0 = 不限朝向(与引擎一致): 只有点积恰好为 -1.0 的"正后方一点"
		   才排除, 这正是 TargetScan 里 dot > -1.0 的语义。 */
		if (fDotMin > -1.0 && GetVectorDotProduct(vFwd, vDir) < fDotMin)
			continue;

		if (VisionLineOfSightClear(vTankEye, vTarget))
			return true;
	}

	return false;
}

/* 详细日志(只在 l4d2_tankvision_debug >= 2 时写服务器日志) */
void VisionLog(const char[] fmt, any ...)
{
	if (Apex[APEX_TV_DEBUG].IntValue < 2)
		return;

	char buf[256];
	VFormat(buf, sizeof(buf), fmt, 2);
	LogMessage("[tankvision] %s", buf);
}

/* 关键节点日志(只在 l4d2_tankvision_debug >= 1 时写): 专供"二控后存活计时/扣控/阶梯范围
   到底有没有生效"这条链路的排查 —— 每次坦克交接只写 1~2 条, 不会刷屏。
   现场核对口径: 二控接手时这里应当出现一条"接管/接住 ... 存活 N 秒", N 应该接着上一任的数,
   而不是 0; 之后 sm_tankvision 的"存活 X 秒"继续往上加就说明计时接上了。 */
void VisionLogKey(const char[] fmt, any ...)
{
	if (Apex[APEX_TV_DEBUG].IntValue < 1)
		return;

	char buf[256];
	VFormat(buf, sizeof(buf), fmt, 2);
	LogMessage("[tankvision] %s", buf);
}

/* ---------------------------------------------------------------------------
	坦克控制权写入日志(1.7.6 新增)
   ---------------------------------------------------------------------------
	独立受 l4d2_tankvision_write_log 控制(默认 1 开), 与 l4d2_tankvision_debug /
	VisionLog / VisionLogKey 完全无关 —— 用户要求"记录插件修改的控制权", 不能因为现场
	没开 debug 就什么都不留。只在**真的发生写入/控制权变更**时调用, 所以"看不见但没写"
	的路径上没有额外的字符串拼接开销。
	每条同时给两种时间, 方便和服务器日志、引擎时间对齐:
	  FormatTime 的服务器本地时间字符串(人看) + GetGameTime() 秒数(和插件里其它计时同源)。
--------------------------------------------------------------------------- */
void VisionWriteLog(int client, int iOld, int iNew, const char[] reason, float fRate)
{
	if (Apex[APEX_TV_WRITE_LOG] == null || Apex[APEX_TV_WRITE_LOG].IntValue < 1)
		return;

	/* 槽位号在范围内但已断线时 GetClientName 会刷 "Invalid client index", 所以先判在游戏 */
	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return;

	char sTime[32];
	FormatTime(sTime, sizeof(sTime), "%Y-%m-%d %H:%M:%S", -1);

	char sName[64];
	GetClientName(client, sName, sizeof(sName));

	float fAlive = VisionAliveSeconds(client);
	int   iDelta = iNew - iOld;

	char sDelta[16];
	FormatEx(sDelta, sizeof(sDelta), "%s%d", (iDelta >= 0) ? "+" : "", iDelta);

	/* 速率来源: 与 VisionRate 的三项一一对应(基础 / 存活满门限 / 跟踪石命中) */
	char sSrc[160];

	if (fRate > 0.0)
		FormatEx(sSrc, sizeof(sSrc), "速率 %.2f/秒 = 基础 %.1f%s%s",
			fRate, VisionBaseStep(),
			(VisionAliveTime() > 0.0 && fAlive >= VisionAliveTime()) ? " + 存活满门限" : "",
			g_bVisionTracHit[client] ? " + 跟踪石" : "");
	else
		FormatEx(sSrc, sizeof(sSrc), "不扣控(冻结/指令写入)");

	LogMessage("[tankvision-write] %s | t=%.3f | %s(#%d) 存活 %.0f 秒 | 怒气 %d -> %d (delta %s) | %s | 原因: %s",
		sTime, GetGameTime(), sName, client, fAlive, iOld, iNew, sDelta, sSrc, reason);
}

/* 不写 m_frustration、但改变了坦克控制权走向的事件(开闸门 / 强制掉控 / 新的控制段续期 /
   结算跨度异常): 同样受 l4d2_tankvision_write_log 控制, 只多带一条"当时读数"的快照。 */
void VisionWriteLogNote(int client, const char[] reason)
{
	if (Apex[APEX_TV_WRITE_LOG] == null || Apex[APEX_TV_WRITE_LOG].IntValue < 1)
		return;

	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return;

	char sTime[32];
	FormatTime(sTime, sizeof(sTime), "%Y-%m-%d %H:%M:%S", -1);

	char sName[64];
	GetClientName(client, sName, sizeof(sName));

	LogMessage("[tankvision-write] %s | t=%.3f | %s(#%d) 存活 %.0f 秒 | 怒气 %d(本条未写怒气) | 原因: %s",
		sTime, GetGameTime(), sName, client, VisionAliveSeconds(client),
		GetEntProp(client, Prop_Send, "m_frustration"), reason);
}

/* -----------------------------------------------------------
	坦克视野测试指令(与原 l4d2_tank_vision.sp 同名)
	  sm_tankvision                 查看当前坦克的视野/扣控状态
	  sm_tankvision_dbg <0|1|2>     调试档位(等同 l4d2_tankvision_debug)
	  sm_tankvision_set <范围> [秒]  临时强制可见范围(0=取消)
	  sm_tankvision_time [秒|+N|-N]  调试: 查看/改插件统计的坦克存活时间(各阶段效果不用真等)
	  sm_tankvision_trac [0|1]      调试: 查看/改坦克的"跟踪石命中"加成状态
	  sm_tankvision_frust [值]      管理员: 查看/设置当前坦克怒气(0=满控制权, 100=掉控)
----------------------------------------------------------- */

Action Cmd_TankVision(int client, int args)
{
	/* 先打"当前实际生效的参数": 现场改完 cvar 用这一行核对插件到底读到了什么 */
	ReplyToCommand(client, "[坦克视野] 开关=%d 判定间隔=%.2f 秒 调试=%d 强制范围=%s",
		Apex[APEX_TV_ENABLE].IntValue,
		Apex[APEX_TV_INTERVAL].FloatValue, Apex[APEX_TV_DEBUG].IntValue,
		(g_fVisionRangeOverride > 0.0) ? "有(测试)" : "无");

	ReplyToCommand(client, "[坦克视野] 生效参数: range=%.0f 阶梯 %.0f@%.0fs/%.0f@%.0fs/%.0f@%.0fs | 扣控 step=%.1f +存活%.1f(满%.0fs) +跟踪石%.1f | start_time=%.0fs | dot=%.2f seen_clear=%d force=%d gate=%d force_drop=%d force_blind=%d write_log=%d",
		Apex[APEX_TV_RANGE].FloatValue,
		Apex[APEX_TV_T1_RANGE].FloatValue, Apex[APEX_TV_T1_TIME].FloatValue,
		Apex[APEX_TV_T2_RANGE].FloatValue, Apex[APEX_TV_T2_TIME].FloatValue,
		Apex[APEX_TV_T3_RANGE].FloatValue, Apex[APEX_TV_T3_TIME].FloatValue,
		VisionBaseStep(), Apex[APEX_TV_ALIVE_EXTRA].FloatValue, VisionAliveTime(), Apex[APEX_TV_TRAC_EXTRA].FloatValue,
		VisionStartTime(), Apex[APEX_TV_DOT].FloatValue, Apex[APEX_TV_SEEN_CLEAR].IntValue,
		Apex[APEX_TV_FORCE].IntValue, Apex[APEX_TV_GATE].IntValue,
		Apex[APEX_TV_FORCE_DROP].IntValue, Apex[APEX_TV_FORCE_BLIND].IntValue,
		Apex[APEX_TV_WRITE_LOG].IntValue);

	int iShown = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsTank(i) || !IsPlayerAlive(i))
			continue;

		iShown++;

		float fAlive   = VisionAliveSeconds(i);
		float fRange   = VisionRangeByAlive(fAlive);
		float fNearest = 0.0;
		bool  bSee     = false;
		VisionJudgementUnseen(i, fRange, fNearest, bSee);
		float fUnseen  = (g_fVisionUnseenAt[i] > 0.0) ? (GetGameTime() - g_fVisionUnseenAt[i]) : 0.0;
		int   iMeter   = GetEntProp(i, Prop_Send, "m_frustration");
		float fBase     = VisionBaseStep();
		float fRateNow  = VisionRate(i, fAlive);
		float fStart    = VisionStartTime();
		float fAliveT   = VisionAliveTime();
		bool  bTakeover = VisionTakeover(fAlive);
		bool  bGameDrop = (g_fVisionEngineAt[i] > 0.0) && ((GetGameTime() - g_fVisionEngineAt[i]) <= 2.0);

		/* 1.7.7: 直接报引擎那条计时器, 这是"游戏到底怎么判"的唯一权威读数 */
		float fEngAgo  = VisionEngineUnseenSeconds(i);
		float fLosDelay = VisionLosDelay();
		char  sEngAgo[32];

		if (fEngAgo < 0.0)
			FormatEx(sEngAgo, sizeof(sEngAgo), "从未(计时器未启动)");
		else
			FormatEx(sEngAgo, sizeof(sEngAgo), "%.2f 秒前", fEngAgo);

		/* 首行讲的是"插件最终采用的口径"(los_ignore_fog 的几何兜底可能把引擎的"看不见"翻成
		   "看得见"); 第二行再单独把引擎原始读数报出来。两行说的不是同一件事, 都带口径标签,
		   免得现场把"引擎认为看不见"和"插件判定看得见"当成矛盾。 */
		bool bEngSee = (fEngAgo >= 0.0 && fEngAgo <= VisionLosDelay());

		/* 1.7.7: 引擎口径下 l4d2_tankvision_range / 阶梯范围**完全不参与判定**,
		   再显示"范围 2000"会让人以为判定被它限制(用户就是这么被绕进去的)。
		   所以这里按口径分别显示真正起作用的那个数字。 */
		if (Apex[APEX_TV_LOS_SOURCE].BoolValue)
		{
			float fFogR = Apex[APEX_TV_LOS_FOG_RANGE].FloatValue;
			char  sFogR[24];

			if (fFogR <= 0.0)
				FormatEx(sFogR, sizeof(sFogR), "不限距离");
			else
				FormatEx(sFogR, sizeof(sFogR), "%.0f", fFogR);

			ReplyToCommand(client, "[坦克视野] %N 存活 %.0f 秒 | 判定范围: 雾兜底 %s(阶梯范围 %.0f 不参与) | 插件判定看得见 %s(最近 %.0f) | 怒气 %d/100 | 看不见 %.0f 秒 | %s",
				i, fAlive, sFogR, fRange, bSee ? "是" : "否", fNearest, iMeter, fUnseen,
				g_bVisionPenalty[i] ? "插件正在强制扣控" : "未扣控");
		}
		else
		{
			ReplyToCommand(client, "[坦克视野] %N 存活 %.0f 秒 | 判定范围: 阶梯 %.0f(旧口径) | 插件判定看得见 %s(最近 %.0f) | 怒气 %d/100 | 看不见 %.0f 秒 | %s",
				i, fAlive, fRange, bSee ? "是" : "否", fNearest, iMeter, fUnseen,
				g_bVisionPenalty[i] ? "插件正在强制扣控" : "未扣控");
		}

		ReplyToCommand(client, "[坦克视野]   引擎口径: 判定来源=%s | 引擎最后看见=%s | 宽限=%.2f 秒 -> 引擎认为%s%s",
			Apex[APEX_TV_LOS_SOURCE].BoolValue ? "引擎计时器(los_source=1)" : "插件几何(los_source=0)",
			sEngAgo, fLosDelay,
			bEngSee ? "看得见(不该涨怒气)" : "看不见",
			(!bEngSee && bSee && Apex[APEX_TV_LOS_SOURCE].BoolValue)
				? " | 注: 引擎说看不见, 但纯几何(不含雾)看得见 -> 按 los_ignore_fog 判为看得见"
				: "");

		/* 生效诊断: 用户反馈"改了可视范围/扣控速率不生效"时, 这一行直接说明当前为什么没动作 */
		if (!Apex[APEX_TV_ENABLE].BoolValue)
			ReplyToCommand(client, "[坦克视野]   生效诊断: 总开关关闭(l4d2_tankvision_enable=0), 坦克视野模块整体不跑");
		else if (!bTakeover)
			ReplyToCommand(client, "[坦克视野]   生效诊断: 存活 %.0f 秒还没到接管门槛 %.0f 秒 -> 此阶段插件的可视范围与扣控速率完全不参与(存活计时有没有被二控清零, 看这一行最直观)", fAlive, fStart);
		else if (bSee && !Apex[APEX_TV_SEEN_CLEAR].BoolValue)
			ReplyToCommand(client, "[坦克视野]   生效诊断: 判定看得见 且 seen_clear=0 -> 插件完全不写怒气(既不清 0 也不回满), 看得见也照引擎原生累积 -> 该掉控照样掉; 要让“看得见就停止扣控”生效需把 l4d2_tankvision_seen_clear 设为 1");
		else if (bSee)
			ReplyToCommand(client, "[坦克视野]   生效诊断: 判定看得见 -> 怒气冻结在 %d(只挡住继续涨 = 停止扣控, 已消耗的控制权不补回, 永不写 0/不回满); 看不见时从冻结点继续往上涨",
				(g_fVisionSeenHold[i] >= 0.0) ? RoundToNearest(g_fVisionSeenHold[i]) : iMeter);
		else if (g_bVisionDropped[i])
			ReplyToCommand(client, "[坦克视野]   生效诊断: 本命已掉控闩锁, 不再写怒气");
		else
			ReplyToCommand(client, "[坦克视野]   生效诊断: 判定看不见 -> 插件按 %.1f%%/秒扣控制权(扣满 100 后由 l4d2_tankvision_force_drop 决定是否强制换控)", fRateNow);

		float fGateVal = -1.0;
		float fLastSeenAgo = -1.0;
		if (g_bTVOffsetsValid && GetEntityAddress(i) != Address_Null)
		{
			fGateVal = view_as<float>(LoadFromAddress(GetEntityAddress(i) + view_as<Address>(g_iTVGateOffset), NumberType_Int32));

			float fLastSeen = view_as<float>(LoadFromAddress(GetEntityAddress(i) + view_as<Address>(g_iTVLastSeenOffset), NumberType_Int32));
			fLastSeenAgo = GetGameTime() - fLastSeen;

			/* 明显不合理(没被写过/是别的数据) -> 打 -1 */
			if (fLastSeenAgo < 0.0 || fLastSeenAgo > 3600.0)
				fLastSeenAgo = -1.0;
		}

		ReplyToCommand(client, "[坦克视野]   版本 %s | 基础 %.1f | 引擎速率 %.1f%%/秒(近2秒) | 怒气闸门 %.3f | 引擎最后看见 %.1f 秒前 | 接管门槛 %.0f 秒(%s) | 强制速率 %.1f%%/秒 = 基础 %.1f + 存活 %s + 跟踪石 %s | 游戏自己在掉控=%s | 强制模式=%s | 掉控闩锁=%s",
			PLG_VERS, fBase, g_fVisionEngRate[i], fGateVal, fLastSeenAgo,
			fStart, bTakeover ? "已达" : "未达",
			fRateNow, fBase,
			(fAliveT > 0.0 && fAlive >= fAliveT) ? "1" : "0",
			g_bVisionTracHit[i] ? "1" : "0",
			bGameDrop ? "是" : "否",
			Apex[APEX_TV_FORCE].BoolValue ? "总是强制" : "让位",
			g_bVisionDropped[i] ? "已锁(这一段不再写怒气)" : "无");

		/* ===== 下面三行是给"二控到底有没有按新段算"用的现场信息 =====
		   二控的口径: 同一个玩家第二次拿到同一辆坦克的完整控制权。所以要一眼看出
		   ① 现在是第几段控制权(1=一控, 2=二控及以上; 换人接手会重新从 1 数)
		   ② 存活秒数(含继承部分) —— 同一辆坦克必须接着涨, 不能归零
		   ③ 这一段扣控走到哪一步(未扣控 / 正在扣控 / 已经写满 100 / 已经强制掉控过) */
		int iLifeSlot = g_iVisionLifeOf[i];
		bool bLifeMine = (iLifeSlot >= 0 && iLifeSlot < VISION_LIFE_MAX
			&& g_bVisionLifeOpen[iLifeSlot] && g_iVisionLifeOwner[iLifeSlot] == i);
		float fSegRaw	= (g_fTankCtrlStart[i] > 0.0) ? (GetGameTime() - g_fTankCtrlStart[i]) : 0.0;

		/* ① 第几段控制权 */
		ReplyToCommand(client, "[坦克视野]   控制权段: 第 %d 段(%s) | 这一段已经控了 %.0f 秒 | 掉控闩锁=%s",
			(g_iVisionSegment[i] > 0) ? g_iVisionSegment[i] : 1,
			(g_iVisionSegment[i] > 1) ? "二控及以上" : "一控",
			fSegRaw,
			g_bVisionDropped[i] ? "已锁(本段不再写怒气)" : "无");

		/* ② 存活秒数(含继承) */
		ReplyToCommand(client, "[坦克视野]   存活秒数: 合计 %.0f 秒 = 本段 %.0f + 继承 %.0f | 接管门槛 %.0f 秒(%s) | 存活加成门限 %.0f 秒(%s) | 当前判定范围 %.0f",
			fAlive, fSegRaw, g_fVisionAliveBias[i], fStart, bTakeover ? "已达" : "未达",
			fAliveT, (fAliveT > 0.0 && fAlive >= fAliveT) ? "已达" : "未达", fRange);

		/* ③ 这一段的扣控状态 */
		if (!Apex[APEX_TV_ENABLE].BoolValue)
			ReplyToCommand(client, "[坦克视野]   扣控状态: 总开关关闭(l4d2_tankvision_enable=0), 整个模块不跑");
		else if (g_bVisionDropped[i])
			ReplyToCommand(client, "[坦克视野]   扣控状态: 本段已掉控闩锁 -> 范围判定/seen_clear/扣控/强制换控全部跳过, 等他又拿到控制权(怒气复位)会自动开新的一段");
		else if (g_bVisionDropTried[i])
			ReplyToCommand(client, "[坦克视野]   扣控状态: 本段已经强制掉控过一次(force_drop=1) -> 等新的一段才会再扣");
		else if (g_bVisionWroteFull[i])
			ReplyToCommand(client, "[坦克视野]   扣控状态: 怒气已被写到 100, 等引擎/插件完成掉控");
		else if (g_bVisionPenalty[i])
			ReplyToCommand(client, "[坦克视野]   扣控状态: 正在按 %.1f%%/秒扣控制权(本段从 %.0f 秒时开始)", fRateNow, fUnseen);
		else
			ReplyToCommand(client, "[坦克视野]   扣控状态: 本段还没进入扣控(看不见已持续 %.0f 秒; 需要存活先满接管门槛 %.0f 秒)", fUnseen, fStart);

		/* 生命期记录(跨段/跨控制者延续存活时间的那条记录) */
		if (bLifeMine)
			ReplyToCommand(client, "[坦克视野]   生命期记录: 槽 %d | 这条坦克命开始于 %.0f 秒前(= 换人/回控都不归零的存活时间) | 已记录 %d 段",
				iLifeSlot, GetGameTime() - g_fVisionLifeStart[iLifeSlot], g_iVisionLifeSeg[iLifeSlot]);
		else
			ReplyToCommand(client, "[坦克视野]   生命期记录: 未绑定(下一轮判定会按新控制段建立; 二控接手时这里应该绑着同一个人的记录)");
	}

	if (iShown == 0)
		ReplyToCommand(client, "[坦克视野] 当前没有活着的真人坦克(AI 坦克不接管)");

	return Plugin_Handled;
}

Action Cmd_TankVisionDebug(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[坦克视野] 当前调试档位 %d (0=安静 1=每秒一条(含是否看得见) 2=再加范围/扣控日志)",
			Apex[APEX_TV_DEBUG].IntValue);
		return Plugin_Handled;
	}

	int iVal = GetCmdArgInt(1);
	if (iVal < 0)
		iVal = 0;
	if (iVal > 2)
		iVal = 2;

	Apex[APEX_TV_DEBUG].SetInt(iVal);
	ReplyToCommand(client, "[坦克视野] 调试档位 = %d", iVal);

	return Plugin_Handled;
}

Action Cmd_TankVisionSet(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[坦克视野] 用法: sm_tankvision_set <范围> [秒]   0 = 取消强制");
		ReplyToCommand(client, "[坦克视野] 当前强制: %s | 基准 %.0f | 阶梯 %.0f@%.0fs / %.0f@%.0fs / %.0f@%.0fs",
			(g_fVisionRangeOverride > 0.0) ? "有" : "无",
			Apex[APEX_TV_RANGE].FloatValue,
			Apex[APEX_TV_T1_RANGE].FloatValue, Apex[APEX_TV_T1_TIME].FloatValue,
			Apex[APEX_TV_T2_RANGE].FloatValue, Apex[APEX_TV_T2_TIME].FloatValue,
			Apex[APEX_TV_T3_RANGE].FloatValue, Apex[APEX_TV_T3_TIME].FloatValue);
		return Plugin_Handled;
	}

	float fRange = GetCmdArgFloat(1);
	if (fRange < 0.0)
		fRange = 0.0;

	float fSec = (args >= 2) ? GetCmdArgFloat(2) : 0.0;
	if (fSec < 0.0)
		fSec = 0.0;

	g_fVisionRangeOverride = (fRange > 0.0) ? fRange : 0.0;
	g_fVisionRangeOverrideUntil = (fRange > 0.0 && fSec > 0.0) ? (GetGameTime() + fSec) : 0.0;

	if (fRange > 0.0)
		CPrintToChatAll("%s[坦克视野] 测试: 可见范围强制为 {lightgreen}%.0f{default} 单位%s",
			TAG, fRange, (fSec > 0.0) ? " (限时, 到点自动恢复)" : " (常驻, sm_tankvision_set 0 取消)");
	else
		CPrintToChatAll("%s[坦克视野] 测试: 已取消强制范围, 回到阶梯逻辑", TAG);

	return Plugin_Handled;
}

/* 调试: 改插件统计的"坦克存活时间", 这样 3.5/4/4.5/5.5/6.5 分钟各阶段不用真等。
   用法: sm_tankvision_time 300 | sm_tankvision_time +60 | sm_tankvision_time -60 | 不带参数=查看 */
Action Cmd_TankVisionTime(int client, int args)
{
	int iShown = 0;

	if (args < 1)
	{
		for (int i = 1; i <= MaxClients; i++)
		{
			if (!IsTank(i) || !IsPlayerAlive(i))
				continue;

			iShown++;

			float fAlive = VisionAliveSeconds(i);

			ReplyToCommand(client, "[坦克视野] %N 存活 %.0f 秒 | 范围 %.0f | 接管=%s | 存活加成=%s",
				i, fAlive, VisionRangeByAlive(fAlive),
				VisionTakeover(fAlive) ? "是" : "否",
				(VisionAliveTime() > 0.0 && fAlive >= VisionAliveTime()) ? "是" : "否");
		}

		if (iShown == 0)
			ReplyToCommand(client, "[坦克视野] 当前没有活着的真人坦克");

		ReplyToCommand(client, "[坦克视野] 用法: sm_tankvision_time <秒>  (也可 +60 / -60 相对调整)");
		return Plugin_Handled;
	}

	char sArg[32];
	GetCmdArg(1, sArg, sizeof(sArg));

	bool  bRelative = (sArg[0] == '+' || sArg[0] == '-');
	float fValue    = StringToFloat(sArg);
	float fNow      = GetGameTime();

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsTank(i) || !IsPlayerAlive(i))
			continue;

		iShown++;

		/* 只改偏移, 不动真实起点: 直接写 g_fTankCtrlStart = now - 秒数 在地图刚加载
		   (GetGameTime 还很小)时会算成负数, 被下面的"首次识别"逻辑当成 0 重新起算,
		   表现出来就是"存活 X 秒从头开始"。 */
		float fRaw = (g_fTankCtrlStart[i] > 0.0) ? (fNow - g_fTankCtrlStart[i]) : 0.0;
		float fCur = fRaw + g_fVisionAliveBias[i];
		float fNew = bRelative ? (fCur + fValue) : fValue;

		if (fNew < 0.0)
			fNew = 0.0;

		g_fVisionAliveBias[i] = fNew - fRaw;
		float fAlive = fCur;

		/* 生命期记录同步改成同一个"存活秒数", 否则下一次二控/交接会按记录里的旧值接续,
		   调试改出来的时间就白改了。bCountSegment=false: 这只是改时间, 不是新的一段控制权 */
		VisionLifeBind(i, fNow, fNew, false);

		ReplyToCommand(client, "[坦克视野] %N 存活时间 %.0f -> %.0f 秒 | 范围 %.0f | 接管=%s | 存活加成=%s",
			i, fAlive, fNew, VisionRangeByAlive(fNew),
			VisionTakeover(fNew) ? "是" : "否",
			(VisionAliveTime() > 0.0 && fNew >= VisionAliveTime()) ? "是" : "否");

		VisionLog("%N 存活时间被调试指令改为 %.0f 秒", i, fNew);
	}

	if (iShown == 0)
	{
		ReplyToCommand(client, "[坦克视野] 当前没有活着的真人坦克");
		return Plugin_Handled;
	}

	/* 说明: 改存活时间会重算判定范围(存活越久范围越小)。如果改小时间让范围变宽、坦克
	   又刚好看得见生还者, 插件会把它当"重新看见" -> "看不见"计时与扣控状态都会重新开始,
	   这是正常判定, 不是插件重置。想连续看各阶段的扣控数字, 先 sm_tankvision_set 1 固定
	   "看不见", 再只往大改时间(240 -> 270 -> 330 -> 390), 计时就不会断。 */
	ReplyToCommand(client, "[坦克视野] 提示: 改时间会重算判定范围; 若变宽后能看见生还者, \"看不见\"计时会重新开始");

	return Plugin_Handled;
}

/* 调试: 手动开关"跟踪石命中过生还者"加成, 用来测 6%/7% 那两档 */
Action Cmd_TankVisionTrac(int client, int args)
{
	int iShown = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsTank(i) || !IsPlayerAlive(i))
			continue;

		iShown++;

		if (args >= 1)
		{
			bool bOn = (GetCmdArgInt(1) != 0);

			g_bVisionTracHit[i] = bOn;
			g_fVisionTracAt[i]  = GetGameTime();

			ReplyToCommand(client, "[坦克视野] %N 跟踪石加成 = %s", i, bOn ? "开(测试)" : "关");
		}
		else
		{
			ReplyToCommand(client, "[坦克视野] %N 跟踪石加成 = %s", i, g_bVisionTracHit[i] ? "开" : "关");
		}
	}

	if (iShown == 0)
		ReplyToCommand(client, "[坦克视野] 当前没有活着的真人坦克");

	return Plugin_Handled;
}

Action Cmd_TankVisionFrust(int client, int args)
{
	int iShown = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsTank(i) || !IsPlayerAlive(i))
			continue;

		iShown++;

		if (args >= 1)
		{
			int iVal = GetCmdArgInt(1);
			if (iVal < 0)
				iVal = 0;
			if (iVal > TV_FRUSTRATION_MAX)
				iVal = TV_FRUSTRATION_MAX;

			int iCmdOld = GetEntProp(i, Prop_Send, "m_frustration");
			SetEntProp(i, Prop_Send, "m_frustration", iVal);
			g_bVisionDropped[i] = false;
			VisionWriteLog(i, iCmdOld, iVal, "指令写入(sm_tankvision_frust)", 0.0);

			ReplyToCommand(client, "[坦克视野] %N 怒气设为 %d (0=满控制权, 100=掉控), 掉控闩锁已解开", i, iVal);
		}
		else
		{
			ReplyToCommand(client, "[坦克视野] %N 怒气 %d/100", i, GetEntProp(i, Prop_Send, "m_frustration"));
		}
	}

	if (iShown == 0)
		ReplyToCommand(client, "[坦克视野] 当前没有活着的真人坦克");

	return Plugin_Handled;
}

/* 打开某个坦克的"怒气闸门"(CTerrorPlayer+偏移): 只有 >0 引擎才会累加怒气并触发掉控 */
void VisionOpenGate(int client, const char[] reason)
{
	if (!g_bTVOffsetsValid)
		return;

	if (GetEntityAddress(client) == Address_Null)
		return;

	Address addrGate = GetEntityAddress(client) + view_as<Address>(g_iTVGateOffset);
	float fGate = view_as<float>(LoadFromAddress(addrGate, NumberType_Int32));

	if (fGate <= 0.0)
	{
		StoreToAddress(addrGate, view_as<int>(1.0), NumberType_Int32);
		LogMessage("[tankvision] %N 怒气闸门 %.3f -> 1.0 (%s, 偏移 +0x%X)", client, fGate, reason, g_iTVGateOffset);
		VisionWriteLogNote(client, "开闸门(引擎开始自己累积怒气)");
	}
}

/* 怒气满了但引擎不判掉控(它认为玩家坦克还看得见生还者)时, 由插件走原生换控:
   1) 有排队的感染者玩家 -> L4D_ReplaceTank(tank, 玩家) = 二控(同一辆坦克控制权交给下一位);
   2) 没有玩家、场上又感染者 AI(bot) -> 交给 bot = 变 AI;
   3) 都没有 -> 保持怒气满, 等引擎自己处理。 */
void VisionForceDrop(int tank)
{
	int target = 0;
	bool bBot = false;

	if (GetFeatureStatus(FeatureType_Native, "GetTankSelection") == FeatureStatus_Available)
	{
		int sel = GetTankSelection();

		if (sel > 0 && sel <= MaxClients && sel != tank && IsClientInGame(sel)
			&& !IsFakeClient(sel) && GetClientTeam(sel) == 3)
			target = sel;
	}

	if (target == 0)
	{
		for (int j = 1; j <= MaxClients; j++)
		{
			if (j == tank || !IsClientInGame(j) || !IsFakeClient(j))
				continue;
			if (GetClientTeam(j) != 3)
				continue;

			target = j;
			bBot = true;
			break;
		}
	}

	if (target == 0)
	{
		LogMessage("[tankvision] %N 怒气已满, 但引擎不判掉控且没有可接手的玩家/AI -> 保持怒气满", tank);
		return;
	}

	if (GetFeatureStatus(FeatureType_Native, "L4D_ReplaceTank") != FeatureStatus_Available)
	{
		LogMessage("[tankvision] %N 怒气已满, 但 L4D_ReplaceTank 不可用 -> 无法强制掉控", tank);
		return;
	}

	PrintToChatAll("%s坦克 {lightgreen}%N{default} 控制权由插件收回(%s)", TAG, tank, bBot ? "交给 AI" : "二控给下一位");
	LogMessage("[tankvision] %N 强制掉控 -> %N (bot=%d)", tank, target, bBot ? 1 : 0);

	VisionWriteLogNote(tank, bBot ? "强制掉控(怒气满 100, 交给 AI)" : "强制掉控(怒气满 100, 二控给下一位)");
	L4D_ReplaceTank(tank, target);
}

/* 让引擎也认为"这辆坦克很久没看见生还者": 把 CTerrorPlayer 里记录的
   「最后看见生还者时刻」往老里写。引擎下一次 UpdateZombieFrustration 就会按
   "看不见"处理 -> 怒气累加到 100 -> 原生掉控(有玩家=二控, 没玩家=AI)。 */
void VisionForceBlind(int tank)
{
	/* 1.7.7: 这一笔只在 los_source=0(旧几何口径)时需要, 因为那时插件可能判定"看不见"
	   而引擎判定"看得见"。los_source=1(引擎口径)下一旦写老这个字段, 插件下一步读到的
	   就是自己写下去的值(判定回环), 所以最先判掉 —— 调用方也已经跳过它, 这里再兜一道,
	   免得将来又有人从别处调到本函数把引擎口径的判据搞坏。 */
	if (Apex[APEX_TV_LOS_SOURCE].BoolValue)
		return;

	if (!g_bTVOffsetsValid)
		return;

	if (GetEntityAddress(tank) == Address_Null)
		return;

	Address addr = GetEntityAddress(tank) + view_as<Address>(g_iTVLastSeenOffset);
	float fOld = GetGameTime() - 60.0;

	StoreToAddress(addr, view_as<int>(fOld), NumberType_Int32);
}

Action Timer_TankVision(Handle timer)
{
	if (!Apex[APEX_TV_ENABLE].BoolValue)
	{
		VisionClearAll();
		return Plugin_Continue;
	}

	float fNow = GetGameTime();
	int   iDebug = Apex[APEX_TV_DEBUG].IntValue;

	/* 测试指令的强制范围到期后自动回到阶梯逻辑 */
	if (g_fVisionRangeOverrideUntil > 0.0 && fNow >= g_fVisionRangeOverrideUntil)
	{
		g_fVisionRangeOverride = 0.0;
		g_fVisionRangeOverrideUntil = 0.0;
		CPrintToChatAll("%s[坦克视野] 测试强制范围已到期, 回到阶梯逻辑", TAG);
	}

	for (int i = 1; i <= MaxClients; i++)
	{
		/* 坦克生命期记录(与 client 解耦的"这辆坦克活了多久"): 先按"这一帧这辆坦克还在不在"
		   维护记录槽 —— 活着的坦克(含 AI 坦克)只刷新"还在", 建立绑定在各控制段起点做;
		   带坦克职业的尸体则立刻把这条命结束(否则下一辆坦克会接走死坦克的计时)。
		   记录本身不因为"某个 client 不再是坦克"而清空, 二控/掉线换人/回控就靠它接续。 */
		bool bTankClass = IsTankEntity(i);
		bool bTankAlive = bTankClass && IsPlayerAlive(i);

		/* "这个 client 还活着"(不管是不是坦克): 掉控后仍然活着才需要留孤儿记录。
		   必须先判在游戏: IsPlayerAlive 对不在游戏的槽位会抛 "client not in game" */
		bool bClientAlive = IsClientInGame(i) && IsPlayerAlive(i);

		if (bTankClass)
		{
			if (bTankAlive)
				VisionLifeRefresh(i, fNow);
			else
				VisionLifeCloseByClient(i);
		}

		/* 只接管"活着的坦克"; 尸体也会保留坦克职业, 所以必须判 IsPlayerAlive。
		   这里用 IsTankEntity(含 AI 坦克): AI 坦克不写怒气, 但"这辆坦克活了多久"要继续记,
		   二控/给克交给玩家时存活计时才接得上。 */
		if (!bTankAlive)
		{
			/* 掉控(还活着但已经不是坦克): 这辆坦克的存活秒数不丢, 存成孤儿交给下一位控制者;
			   坦克死了就不存 —— 这辆坦克结束了, 新 spawn 的那辆要从 0 开始算。
			   已经通过交接钩子交出去的, 不再重复存(否则这份孤儿会串到别的坦克上)。 */
			if (g_fTankCtrlStart[i] > 0.0 && bClientAlive && !g_bVisionCarriedOut[i])
				VisionStashTankAge(i, VisionAliveSeconds(i));

			VisionClearTracking(i);
			/* 掉控标记故意不在这里清: 掉控后玩家可能短暂变成幽灵, 引擎若又把控制权还回来
			   而没触发新的 spawn, 每 tick 清标记会让"回控"重新发生。标记只在 Reset() 里清。 */
			continue;
		}

		/* AI 坦克(掉控后引擎接管的那辆): 只延续存活计时, 不写怒气、不判视野 */
		if (IsFakeClient(i))
		{
			if (g_fTankCtrlStart[i] <= 0.0)
			{
				bool bHandover = false;
				int	 iMeterBot = GetEntProp(i, Prop_Send, "m_frustration");

				g_fVisionAliveBias[i]	 = VisionTakeHandoverAge(i, fNow, bHandover);

				/* 交接桥没给出秒数(掉控瞬间旧控制者的计时已经被轮询清掉):
				   从"坦克生命期记录"接住这辆坦克的存活计时 */
				if (g_fVisionAliveBias[i] <= 0.0)
					g_fVisionAliveBias[i] = VisionLifeAdopt(i, fNow, bHandover);

				g_fTankCtrlStart[i]	   = fNow;
				g_fVisionSampleAt[i]	 = fNow;
				g_bVisionCarriedOut[i] = false;

				/* 这一段的状态按"新控制段"初始化: bot 槽位可能随时被加入的玩家顶替,
				   届时玩家接手的是干净状态(存活计时照旧延续) */
				g_iVisionMeter[i]	  = iMeterBot;
				g_fVisionMeterF[i]	  = float(iMeterBot);
				g_fVisionSeenHold[i]  = -1.0; /* 新的一段: "看得见冻结"基线重新取 */
				g_fVisionLosSeenAt[i] = 0.0;
				g_bVisionDropped[i]	  = false;
				g_bVisionWroteFull[i] = false;
				g_bVisionDropTried[i] = false;
				g_fVisionFullAt[i]	  = 0.0;
				g_fVisionUnseenAt[i]  = 0.0;
				g_bVisionPenalty[i]	  = false;
				g_bVisionAnnounced[i] = false;
				g_bVisionTracHit[i]	  = false;
				g_fVisionTracAt[i]	  = 0.0;
				g_fVisionEngineAt[i]  = 0.0;

				/* AI 坦克的那一段也算"这辆坦克的命": 记进记录槽, 玩家接手时靠它接续 */
				VisionLifeBind(i, fNow, g_fVisionAliveBias[i]);

				VisionLogKey("%N 成为 AI 坦克: 存活计时延续 %.0f 秒(%s)", i, g_fVisionAliveBias[i],
					bHandover ? "交接来的" : "新 spawn");
			}
			else if (g_fVisionAliveBias[i] <= 0.0)
			{
				/* 接手那一帧孤儿记录还没写下来(同一 tick 内的处理顺序问题): 这里补上。
				   起点必须一起重设成 fNow, 否则 fCarryAge 里已经含的那段经过时间会和
				   "从 g_fTankCtrlStart 起算"的那段叠一次, 存活计时凭空多一截。 */
				bool  bHandover = false;
				float fCarryAge = VisionTakeHandoverAge(i, fNow, bHandover);

				if (fCarryAge <= 0.0)
					fCarryAge = VisionLifeAdopt(i, fNow, bHandover);

				if (fCarryAge > 0.0)
				{
					g_fVisionAliveBias[i] = fCarryAge;
					g_fTankCtrlStart[i]	  = fNow;
					g_fVisionSampleAt[i]  = fNow; /* 1.7.6: 重新起算存活计时 = 重新起算结算跨度 */

					VisionLifeBind(i, fNow, fCarryAge);
				}
			}

			continue;
		}

		/* 第一次看到这个玩家开坦克 = 开一个新的控制权段; 换人/重开/回控都靠这个自动重算。
		   存活计时在交接时延续(见 VisionCarryTankAge / VisionStashTankAge / VisionLifeAdopt),
		   新的一段只清 per-life 闩锁, 不清存活计时。 */
		if (g_fTankCtrlStart[i] <= 0.0)
			VisionBeginControlSegment(i, fNow);
		else if (g_fVisionAliveBias[i] <= 0.0 && (fNow - g_fTankCtrlStart[i]) <= VISION_ORPHAN_TAKEOVER_WINDOW)
		{
			/* 这一段已经开过、但存活计时是 0: 说明开段那一刻交接信息还没到(同一 tick 内的顺序问题),
			   这里补一次"迟到接手"。换人(给克/掉线换人)走的是这条路; 同一玩家二控的段数/闩锁
			   由下面的 VisionRenewSegment 处理。 */
			bool  bLate	 = false;
			float fLate	 = 0.0;

			/* 交接钩子点名的 carry 一定属于这辆坦克, 优先吃它 */
			if (g_bVisionCarryValid[i])
				fLate = VisionTakeHandoverAge(i, fNow, bLate);

			/* 没有 carry 才看孤儿记录, 并且要先过"来源"判定(见 VisionOrphanSourceOkForLateAdopt) */
			if (fLate <= 0.0 && g_fVisionOrphanAt > 0.0 && VisionOrphanSourceOkForLateAdopt(i, fNow))
				fLate = VisionTakeHandoverAge(i, fNow, bLate);

			/* 两条交接桥都没给出秒数: 用"坦克生命期记录"兜底(二控链路里通常就是这条) */
			if (fLate <= 0.0)
				fLate = VisionLifeAdopt(i, fNow, bLate);

			if (fLate > 0.0)
			{
				g_fVisionAliveBias[i] = fLate;
				g_fTankCtrlStart[i]	  = fNow;
				g_fVisionSampleAt[i]  = fNow;
				g_bVisionDropped[i]	  = false;	/* 交接来的新一段: 上一段的掉控闩锁作废 */
				g_fVisionDroppedAt[i] = 0.0;
				g_bVisionPenalty[i]	  = false;
				g_bVisionWroteFull[i] = false;	/* 上一段的 per-life 标记一律作废 */
				g_bVisionDropTried[i] = false;
				g_fVisionFullAt[i]	  = 0.0;
				g_fVisionSeenHold[i]  = -1.0; /* 交接来的新一段: "看得见冻结"基线重新取 */
				g_fVisionLosSeenAt[i] = 0.0;

				VisionLifeBind(i, fNow, fLate);

				VisionLogKey("%N 迟到接手这辆坦克的存活计时: %.0f 秒(换人/回控都不重置)", i, fLate);
			}
		}

		/* 单帧跨度: 采样点是"这个 client 上一次被结算的时刻"。任何"重新开始跟踪"的路径都必须
		   把它置成 fNow(VisionClearTracking / VisionBeginControlSegment / VisionRenewSegment /
		   tank_spawn / AI 坦克段起点 / 迟到接手都已经这么做), 否则这里会算出一个几百秒的跨度
		   -> 插件读数一帧涨满 100 -> 瞬间掉控。1.7.6 再加一道上限兜底: 跨度超过
		   2*interval+0.2 就按该值结算, 这样即使将来某条新路径漏了初始化, 这一帧也只是
		   "少扣", 绝不会"一帧扣满"。 */
		float fDt = fNow - g_fVisionSampleAt[i];
		if (fDt < 0.01)
			fDt = 0.01;

		float fDtMax = 2.0 * Apex[APEX_TV_INTERVAL].FloatValue + 0.2;

		if (fDt > fDtMax)
		{
			VisionWriteLogNote(i, "结算跨度异常(>2*interval+0.2), 已按上限结算, 本帧少扣");
			fDt = fDtMax;
		}

		g_fVisionSampleAt[i] = fNow;

		float fAlive = VisionAliveSeconds(i);
		float fRange = VisionRangeByAlive(fAlive);

		/* 跟踪石加速状态到期(tankcontrol_trac_after > 0 时是限时的; 0 = 直到死亡/交接) */
		if (g_bVisionTracHit[i])
		{
			float fTracAfter = VisionTracAfter();
			if (fTracAfter > 0.0 && g_fVisionTracAt[i] > 0.0 && (fNow - g_fVisionTracAt[i]) >= fTracAfter)
			{
				g_bVisionTracHit[i] = false;
				VisionLog("%N 跟踪石加速时长已到(%.0f 秒), 恢复基础幅度", i, fTracAfter);
			}
		}

		/* 1.7.7: los_source=1 时"看得见"不再由阶梯范围决定, 所以不能再播报"范围收紧"
		   (那会让玩家以为视野被收窄而实际判定根本没用它 —— 正是用户报的困惑来源之一)。 */
		if (Apex[APEX_TV_NOTIFY].BoolValue && !Apex[APEX_TV_LOS_SOURCE].BoolValue)
			VisionNotifyRange(i, fRange, fAlive);

		int iMeter = GetEntProp(i, Prop_Send, "m_frustration");

		/* ---- 同一玩家二控: 控制权被消耗掉之后又拿到第二次完整控制权 ------------------
		   判据(不依赖任何 spawn 事件 / 传递次数):
		     掉控闩锁挂着(上一段已经被消耗掉) + 这段命的怒气又变小了(< 50)。
		   怒气只会往上涨, 变小只可能是引擎/控制权插件重新给了他控制权 —— 这就是二控。
		   命中时: 存活计时原样保留, 这一段的 per-life 状态(闩锁 / 已扣控 / 已播报 /
		   范围提示 / 写满 / 强制掉控)全部按新段复位, 判定范围与扣控立刻重新开始工作。
		   VISION_SEGMENT_RENEW_MIN 是为了避开"插件写满 100 -> 引擎掉控 -> 引擎立刻
		   把控制权还回来"的抖动: 间隔太近的不算新段(继续让位), 免得两边互相顶。 */
		if (g_bVisionDropped[i] && iMeter < (TV_FRUSTRATION_MAX / 2)
			&& (fNow - g_fVisionDroppedAt[i]) >= VISION_SEGMENT_RENEW_MIN)
		{
			VisionRenewSegment(i, fNow, "怒气被复位(同一玩家二控)");
		}

		/* 真的掉控过(tank_frustrated 事件) -> 这一段不再写怒气, 否则引擎会把控制权还回玩家 */
		if (g_bVisionDropped[i])
		{
			g_iVisionMeter[i] = iMeter;
			continue;
		}

		/* 怒气满了但引擎还没掉控: 很常见, 坦克刚出生有 z_frustration_spawn_delay(这里 30 秒)
		   的保护期, 期间引擎不处理掉控(除非这段时间对生还者造成伤害)。
		   这是我们自己写上去的 100, 不能当成"已经掉控"去闩锁, 否则这辆坦克这条命就再也不会扣了。 */
		if (iMeter >= TV_FRUSTRATION_MAX && !g_bVisionWroteFull[i])
		{
			g_bVisionWroteFull[i] = true;

			if (iDebug >= 1)
				LogMessage("[tankvision] %N 怒气已满: 等坦克玩家自己看不到生还者约 1 秒(z_frustration_los_delay)后, 引擎才判无控制权(有人接手=换人或同一玩家二控, 没人=交给 AI)", i);
		}

		/* 判断"游戏自己是不是在掉控": 在不是本插件写入的情况下怒气上涨 = 引擎判定看不到生还者。
		   (本插件写入后会同步 g_iVisionMeter, 所以自己的写不会被算成引擎的) */
		int iEngDelta = iMeter - g_iVisionMeter[i];
		if (iEngDelta > 0)
		{
			g_fVisionEngineAt[i] = fNow;
			g_fVisionEngAcc[i]  += float(iEngDelta);
		}

		g_fVisionEngSpan[i] += fDt;
		if (g_fVisionEngSpan[i] >= 2.0)
		{
			g_fVisionEngRate[i] = g_fVisionEngAcc[i] / g_fVisionEngSpan[i];
			g_fVisionEngAcc[i]  = 0.0;
			g_fVisionEngSpan[i] = 0.0;
		}

		g_iVisionMeter[i] = iMeter;

		/* 怒气闸门: 插件刷出来的坦克这个字段常是 0, 引擎会每帧把怒气清 0 ->
		   既不会累加也不会触发掉控(插件写 100 也会被抹掉).
		     gate=1 常开: 引擎恢复原生累积(会提前掉控);
		     gate=2 只在插件扣满 100 时打开: 平时引擎不累积(不提前掉控), 到点点闸门让引擎掉控. */
		if (Apex[APEX_TV_GATE].IntValue == 1)
			VisionOpenGate(i, "gate=1 常开");

		float fNearest = 0.0;
		bool  bSee = false;

		/* 1.7.7: "看得见"按 l4d2_tankvision_los_source 决定口径。
		   默认 1 = 引擎口径(读引擎的 m_threatInLOSTimer + z_frustration_los_delay 宽限),
		   与游戏行为一致: 朝向不影响、远距离(<10000)仍算看得见、短暂遮挡有宽限。
		   los_source=1 时 fRange 完全不参与判定。 */
		bool bUnseen = VisionJudgementUnseen(i, fRange, fNearest, bSee);

		/* 判定函数与"看得见"标记必须自洽: 任何一条路径算错都会让下面两个分支同时成立或都不成立 */
		bSee = !bUnseen;

		/* ---------------- 看得见: 停止扣控(冻结怒气), 但绝不把怒气写小 ----------------
		   2026-11 用户报的"坦克看到生还者就将控制权回满": 1.7.4 及以前这里在 seen_clear=1 时
		   直接 m_frustration=0, 等于把**已经消耗掉的控制权**整份补回去(看得越勤越不会掉控)。
		   现在只做"冻结"(hold), 规则四条:
		     ① 进入"看得见"的那一刻把当前怒气记成 hold; 之后 iMeter 比 hold 大就写回 hold ——
		        只挡住"继续涨"(= 不再继续扣控), 不制造任何新的怒气;
		     ② iMeter 比 hold 小(引擎/控制权插件真的把控制权还回来了)就跟着降, 不拦;
		     ③ 永远不写 0、永远不往上写一个更大的值 —— 已消耗的控制权不会因为看得见而补满。
		     ④ 安全阀: 一个周期里怒气涨幅 > VISION_SEEN_HOLD_TOL 点, 视为"引擎/别的插件真的
		        消耗了控制权", 这时接受新值、只把冻结点抬高, 同样不会把控制权补回去。
		   冻结期间引擎自己的掉控判定仍然有效: 一旦看不见(下面的分支)冻结立刻解除,
		   怒气从 hold 继续涨到 100, 引擎照常发 tank_frustrated 掉控(force_blind=1 还会把
		   "最后看见时刻"写老配合引擎), 所以不会出现"永远不掉控"的另一个极端。
		   seen_clear=0 = 完全不动引擎的怒气(看得见也照原版累积)。 */
		if (bSee)
		{
			if (g_fVisionUnseenAt[i] > 0.0)
			{
				g_fVisionUnseenAt[i] = 0.0;
				g_bVisionPenalty[i]  = false;
				g_fVisionSeenHold[i] = -1.0;	/* 这一轮"看得见"重新取冻结基线 */

				VisionLog("%N 重新看见生还者, 停止扣控制权(范围 %d)", i, RoundToNearest(fRange));
			}

			if (!Apex[APEX_TV_SEEN_CLEAR].BoolValue)
			{
				g_iVisionMeter[i] = iMeter;
			}
			else
			{
				if (g_fVisionSeenHold[i] < 0.0 || float(iMeter) < g_fVisionSeenHold[i])
					g_fVisionSeenHold[i] = float(iMeter);

				int iHold = RoundToNearest(g_fVisionSeenHold[i]);

				/* 只在"怒气比冻结值大一点(引擎正常累积)"时挡回去; iMeter < iHold 说明控制权
				   真的被复位了(这时 hold 已经跟着降了), 不需要也不允许往上写。
				   涨幅 > VISION_SEEN_HOLD_TOL = 引擎/别的插件确实消耗了控制权: 接受新值,
				   只把冻结点抬到新值(否则就等于把这段控制权还回去 = 用户报的"回满")。 */
				if (iMeter > iHold)
				{
					if ((iMeter - iHold) <= VISION_SEEN_HOLD_TOL)
					{
						int iHoldOld = iMeter;
						SetEntProp(i, Prop_Send, "m_frustration", iHold);
						VisionWriteLog(i, iHoldOld, iHold, "看得见-冻结(只停扣, 不回满)", 0.0);
						iMeter = iHold;
					}
					else
					{
						g_fVisionSeenHold[i] = float(iMeter);
						VisionLog("%N 看得见但怒气一次涨了 %d 点(>%d), 按真实消耗接受, 冻结点抬到 %d",
							i, iMeter - iHold, VISION_SEEN_HOLD_TOL, iMeter);
					}
				}

				g_iVisionMeter[i] = iMeter;
			}

			if (iDebug >= 1 && (fNow - g_fVisionChatAt[i]) >= 1.0)
			{
				g_fVisionChatAt[i] = fNow;

				if (!Apex[APEX_TV_SEEN_CLEAR].BoolValue)
				{
					CPrintToChatAll("%s[tankvision] {lightgreen}%N{default} 存活 %d 秒 | 范围 %d | 看得见{green}是{default}(最近 %d) | 怒气 %d(seen_clear=0, 插件完全不写怒气)",
						TAG, i, RoundToNearest(fAlive), RoundToNearest(fRange), RoundToNearest(fNearest), iMeter);
				}
				else
				{
					CPrintToChatAll("%s[tankvision] {lightgreen}%N{default} 存活 %d 秒 | 范围 %d | 看得见{green}是{default}(最近 %d) | 怒气 %d(冻结在 %d: 只停扣, 不回满)",
						TAG, i, RoundToNearest(fAlive), RoundToNearest(fRange), RoundToNearest(fNearest), iMeter,
						RoundToNearest(g_fVisionSeenHold[i]));
				}
			}

			continue;
		}

		/* ---------------- 看不见: 插件接管控制权 ---------------- */
		if (g_fVisionUnseenAt[i] <= 0.0)
			g_fVisionUnseenAt[i] = fNow;

		float fUnseen = fNow - g_fVisionUnseenAt[i];

		/* 接管门槛: 存活满 start_time(默认 3.5 分钟)之前完全不碰怒气 */
		if (!VisionTakeover(fAlive))
		{
			g_bVisionPenalty[i] = false;
			continue;
		}

		float fRate = VisionRate(i, fAlive);

		/* 游戏自己也在掉怒气(引擎判定看不到)时:
		   force=1(默认) -> 插件仍然按自己的速率接管, 读数会覆盖引擎那点累积, 保证每秒 5/6/7;
		   force=0        -> 让位, 用游戏原生的掉控节奏。 */
		bool bGameDeducting = (g_fVisionEngineAt[i] > 0.0) && ((fNow - g_fVisionEngineAt[i]) <= 2.0);

		if (bGameDeducting && !Apex[APEX_TV_FORCE].BoolValue)
		{
			g_bVisionPenalty[i] = false;

			if (iDebug >= 1 && (fNow - g_fVisionChatAt[i]) >= 1.0)
			{
				g_fVisionChatAt[i] = fNow;
				CPrintToChatAll("%s[tankvision] {lightgreen}%N{default} 看不见 %d 秒 | 范围 %d | 怒气 %d | 游戏自己在掉控(插件让位, 原生约 5%%/秒) | 插件速率应为 %d%%/秒",
					TAG, i, RoundToNearest(fUnseen), RoundToNearest(fRange), iMeter, RoundToNearest(fRate));
			}

			continue;
		}

		if (!g_bVisionPenalty[i])
		{
			g_bVisionPenalty[i] = true;
			g_fVisionMeterF[i]  = float(iMeter);

			/* 全服播报每辆坦克只发一次.
			   g_bVisionPenalty 会在“重新看见生还者”“接管门槛未到”“游戏自己在掉控(force=0)”几处被清回 false,
			   坦克“看得见 <-> 看不见”反复切换时就会反复进这个分支 -> 全服反复刷同一条.
			   所以播报挂在独立的一次性标记 g_bVisionAnnounced 上, 它只在
			   Reset()/坦克出生/死亡/断线/新的控制权段 里清(见 VisionClearTracking 与 Timer_TankVision 的起点块),
			   因此同一辆坦克只会播一次, 下一辆坦克仍然照常播报. */
			if (Apex[APEX_TV_NOTIFY].BoolValue && !g_bVisionAnnounced[i])
			{
				g_bVisionAnnounced[i] = true;

				CPrintToChatAll("%s坦克 {lightgreen}%N{default} 存活 {lightgreen}%d{default} 秒(接管门槛 {lightgreen}%d{default} 秒), {olive}插件开始按速率扣控制权{default}: 每秒 {lightgreen}%d%%{default}%s",
					TAG, i, RoundToNearest(fAlive), RoundToNearest(VisionStartTime()), RoundToNearest(fRate),
					bGameDeducting ? " (游戏也在掉控, 读数按插件速率覆盖)" : "");
			}

			/* 日志故意保持“每次进入接管阶段都记”: 只有 debug>=2 才写, 而它正是排查
			   “penalty 反复切换/速率变化”的唯一证据链, 只记一次反而看不出反复. */
			VisionLog("%N 存活 %.0f 秒 -> 插件接管控制权: %d%%/秒 (引擎自己在掉控=%s)",
				i, fAlive, RoundToNearest(fRate), bGameDeducting ? "是" : "否");
		}

		/* 怒气被引擎/别的插件大幅回填(变小很多) -> 把插件读数重新对齐, 免得下一秒跳回高位。
		   注意: 这里只改插件自己的浮点读数, 下面的写入分支保证**永远不会把怒气写小**。 */
		if (float(iMeter) < g_fVisionMeterF[i] - 5.0)
			g_fVisionMeterF[i] = float(iMeter);

		/* 接管: 用插件自己的读数(每秒 +fRate)覆盖 m_frustration, 保证面板上是 5/6/7% 每秒。
		   1.7.5: **只往上覆盖**。以前这里是无条件写 iWant, 而 iWant 可能是"插件读数落后于
		   引擎实际值"的结果(例如刚进接管时 iMeter=90、meterF=80 -> iWant=81), 那一笔等于把
		   9 点控制权还给坦克 —— 与"看得见就回满"是同一类错误。现在:
		     iWant > iMeter -> 写上去(插件速率生效);
		     iWant < iMeter -> 跟上引擎的读数, 一个点都不退回。
		   1.7.6(用户报"掉控明显快于游戏"的主因): 1.7.5 在下面"落后"那条分支里多写了一句
		   `g_fVisionMeterF[i] = float(iMeter);` —— 本意是"跟上引擎", 实际效果却是把引擎自己
		   涨上去的那几点**继承进插件的累加器**, 于是下一个 tick 在引擎的新读数上再加一整笔
		   fRate*fDt: 引擎 5%/秒 + 插件 5~7%/秒 = 10~12%/秒, 0->100 只要 8~10 秒(原生 20 秒)。
		   而 force_blind=1 时引擎自己一定在累积, 所以这条叠加在 12v12 配置下是常开的。
		   1.7.4 及以前这里无条件覆盖写(会写小 = 用户报的"回满"), 速率反而正好是 5/6/7 ——
		   这正好解释"改成只往上覆盖之后反而掉得更快"。
		   修法: 落后时只把**这一笔要写的值**抬到 iMeter(绝不写小), 插件累加器一律不动 ——
		   两条速率从"相加"变成"取大": 引擎 5%/秒 与 插件 6%/秒 并行, 结果是 6%/秒不是 11%/秒。 */
		g_fVisionMeterF[i] += fRate * fDt;
		if (g_fVisionMeterF[i] < 0.0)
			g_fVisionMeterF[i] = 0.0;
		if (g_fVisionMeterF[i] > float(TV_FRUSTRATION_MAX))
			g_fVisionMeterF[i] = float(TV_FRUSTRATION_MAX);

		int iWant = RoundToNearest(g_fVisionMeterF[i]);

		if (iWant < iMeter)
		{
			/* 引擎/别的插件已经扣得比我们多: 跟它的读数走(绝不写小), 但**不把它的增量继承
			   进 g_fVisionMeterF** —— 继承就是"两笔叠加"的全部来源(见上面 1.7.6 说明)。 */
			iWant = iMeter;
		}
		else if (iWant > iMeter)
		{
			/* 单帧写幅上限: 一次最多写"这一帧该扣的量" = fRate * fDt, 再留 1 点取整余量。
			   任何意外(fDt 异常 / 定时器补跑 / 引擎那边跳变)都只会让这一帧**少扣**,
			   而不是一帧扣满 100 -> 秒掉控。正常节奏下 fRate*fDt 正好等于每帧该走的量,
			   所以这条上限在日常运行里从不触发。 */
			bool bClamped = false;
			int  iStepMax = RoundToNearest(fRate * fDt) + 1;

			if (iStepMax < 1)
				iStepMax = 1;

			if (iWant - iMeter > iStepMax)
			{
				iWant = iMeter + iStepMax;
				g_fVisionMeterF[i] = float(iWant); /* 被夹住的部分不再累积, 免得下一帧又凭空多一笔 */
				bClamped = true;
			}

			int iOld = iMeter;
			SetEntProp(i, Prop_Send, "m_frustration", iWant);

			if (bClamped)
				VisionWriteLog(i, iOld, iWant, "看不见-插件接管(单帧写幅已夹到上限)", fRate);
			else
				VisionWriteLog(i, iOld, iWant, "看不见-插件接管", fRate);
		}

		g_iVisionMeter[i] = iWant;

		/* 让引擎也判定"看不见"(不依赖玩家自己跑到盲区): 写老"最后看见时间"
		   1.7.7: los_source=1(引擎口径)时这里必须**跳过** —— 插件此时正是靠读这个字段
		   来复刻引擎的判定, 再把它写老就成了自己改自己判据的回环:
		   一旦写过一次 60 秒前, 后面即使坦克真的看见生还者, 插件读到的也还是"很久没看见",
		   `sm_tankvision` 面板上的"引擎最后看见"也会变成一个假读数。
		   引擎口径下本项本来就是冗余的: 引擎自己就会因为看不见而让计时器自然变老,
		   看得见时 CheckEnemySightings 每 0.5 秒会重新 Start() 它。
		   0 号口径(旧几何判定)仍然保留这个功能, 因为那时插件与引擎的结论可能不一致。 */
		if (Apex[APEX_TV_FORCE_BLIND].BoolValue && !Apex[APEX_TV_LOS_SOURCE].BoolValue)
			VisionForceBlind(i);

		/* 扣到顶: 打开闸门, 让引擎自己走"tank_frustrated -> 掉控/二控" */
		if (iWant >= TV_FRUSTRATION_MAX && Apex[APEX_TV_GATE].IntValue >= 2)
			VisionOpenGate(i, "插件扣满 100, 让引擎掉控");

		/* 满 100 后给引擎 1 秒自己处理(玩家坦克自己看不见时会走原生掉控);
		   还没掉就由插件走原生换控: 有玩家->二控, 没玩家->AI */
		if (iWant >= TV_FRUSTRATION_MAX)
		{
			if (g_fVisionFullAt[i] <= 0.0)
				g_fVisionFullAt[i] = fNow;

			if (!g_bVisionDropTried[i] && Apex[APEX_TV_FORCE_DROP].BoolValue
				&& (fNow - g_fVisionFullAt[i]) >= 1.0)
			{
				g_bVisionDropTried[i] = true;
				VisionForceDrop(i);
			}
		}



		if (iDebug >= 1 && (fNow - g_fVisionChatAt[i]) >= 1.0)
		{
			g_fVisionChatAt[i] = fNow;
			CPrintToChatAll("%s[tankvision] {lightgreen}%N{default} 看不见 %d 秒 | 范围 %d | 怒气 {lightgreen}%d{default} -> {lightgreen}%d{default} (+%d/秒 = 基础 %d + 存活 %s + 跟踪石 %s) | 游戏自己在掉控=%s",
				TAG, i, RoundToNearest(fUnseen), RoundToNearest(fRange), iMeter, iWant,
				RoundToNearest(fRate), RoundToNearest(VisionBaseStep()),
				(VisionAliveTime() > 0.0 && fAlive >= VisionAliveTime()) ? "1" : "0",
				g_bVisionTracHit[i] ? "1" : "0",
				bGameDeducting ? "是" : "否");
		}
	}

	return Plugin_Continue;
}
