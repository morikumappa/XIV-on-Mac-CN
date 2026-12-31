#include <stdbool.h>

void initXL(const char* appName, const char *storagePath, bool verboseLogging, const char *frontierURL, const char* betaKind, const char* betaKey);

const char *generateAcceptLanguage(int seed);

void loadConfig(const char *acceptLanguage, const char *gamePath, const char *gameConfigPath, unsigned char clientLanguage, bool isEncryptArgs, bool isFt, unsigned char license, const char *patchPath, unsigned char patchAcquisitionMethod, long patchSpeedLimit, unsigned char dalamudLoadMethod, int dalamudLoadDelay, bool isAutoLogin, bool isHiDpi);

void fakeLogin(void);

const char *tryLoginToGame(const char *username, const char *password, const char *otp, bool repair);

/* CN (国服) 导出，见开发计划附录 A；返回 JSON 由调用方 free */
const char *trySdoGetEndpoint(void);
const char *trySdoLogin(const char *username, const char *password, const char *otp, bool repair);
const char *trySdoOneClickLogin(const char *sessionKey, const char *sndaId, bool repair);

/* CN 扫码/推送（有状态 Start/Poll/Cancel）：Poll 返回 State=waiting/expired/ok+登录字段 */
const char *trySdoQrLoginStart(void);
const char *trySdoQrLoginPoll(int handle);
const char *trySdoQrLoginCancel(int handle);
const char *trySdoPushLoginStart(const char *account);
const char *trySdoPushLoginPoll(int handle);
const char *trySdoPushLoginCancel(int handle);

/* CN 启动游戏（P4）：入参为登录结果 JSON（需含 tgt/guid），TGT 实时换 ticket 后 wine 启动，返回 {"Pid":n}。
   P3 卫月：设置开启卫月注入时（loadConfig 的 dalamudLoadMethod != ACLonly），改由 Dalamud.Injector.exe 在 prefix 内拉起游戏 */
const char *trySdoStartGame(const char *loginResult);

/* CN 启动进度轮询（卫月更新重试透传）：trySdoStartGame 阻塞期间轮询，
   返回 {"Phase":"idle|session|endpoint|dalamud-wait|inject|launch-plain|done","DalamudState":…,
   "Retry":n,"MaxTries":n,"SkipReason":""}——Retry=卫月更新已失败次数，SkipReason 非空 =
   等待超时("timeout")/更新失败("update-failed")/版本未适配("outdated")/注入失败("inject-failed")
   已跳过注入回退无卫月直启 */
const char *trySdoLaunchProgress(void);

/* CN 卫月状态（P3）：返回 {"State":"Unknown|Running|Done|NoIntegrity","CurrentVersion":…,"TargetVersion":…,
   "SupportedGameVer":…,"GameVer":…,"Compatible":bool|null}——当前已装版本/目标版本（aonyx）/兼容性，
   Compatible=null=信息不全无法判定（UI 显示「—」） */
const char *tryDalamudStatus(void);

/* CN 完整性校验（V3 修复工具地基）：V3 官方清单逐文件比对，deep=false 只比 size，deep=true 全量 MD5。
   返回 {"State":"ok|damaged","TotalListed":…,"Checked":…,"Ok":…,"Problems":[{"Path":…,"Kind":"missing|size-mismatch|md5-mismatch|extra","ExpectedSize":…,"ActualSize":…}]} */
const char *tryGameIntegrityCheck(const char *gamePath, bool deep);

/* CN 按清单修复（V3）：校验 → mismatch 文件签名下载 → MD5 校验 → 原子替换。阻塞式，进度用 tryGameRepairProgress 轮询。
   concurrentCount = 文件级并发数（下载器内部另有全局连接闸门封顶）。
   返回 {"State":"ok|partial|failed|cancelled","Repaired":n,"Failed":n,"TotalBytes":n,"Details":[{"Path":…,"Status":"replaced|failed","Size":n}]} */
const char *tryGameRepairFiles(const char *gamePath, int concurrentCount);

/* CN 修复进度轮询：{"Done":n,"Total":n}（字节） */
const char *tryGameRepairProgress(void);

/* CN 取消修复/全量下载（全新安装导引用）：进行中的连接尽快中断，已替换文件保留（幂等续传）。
   tryGameRepairFiles 返回 {"State":"cancelled",...}。返回 {"Ok":true} */
const char *tryGameRepairCancel(void);

/* CN 设置全局下载限速（MB/s，0=不限）：作用于 V3 修复/全量下载的全部连接。返回 {"Ok":true} */
const char *tryGameSetDownloadSpeedLimit(double mbPerSec);

/* CN V3 版本检查（AtmoOmen 架构）：ver2.dat 版本图 → 更新计划或 up-to-date。
   返回 {"State":"up-to-date|needs-update","CurrentVersion":…,"TargetVersion":…,"Packages":[{"Name":…,"From":…,"To":…,"VersionView":…}]} */
const char *tryGameV3CheckUpdate(const char *gamePath);

/* CN V3 增量更新执行：版本图计划 → 增量 zip 下载 → vcdiff 应用。shim dylib 解析顺序：
   AppSupport/XIV on Mac CN/lib/（手动覆盖）→ app 包内 Frameworks/（构建阶段 Embed Libraries 复制并签名）→ AppContext.BaseDirectory。
   阻塞式；进度用 tryGameV3UpdateProgress 轮询。返回 {"State":"ok|up-to-date|shim-missing",…} */
const char *tryGameV3Update(const char *gamePath);

/* CN V3 增量更新进度轮询：{"Phase":…,"File":…,"Progress":n,"Total":n,"Speed":n} */
const char *tryGameV3UpdateProgress(void);

/* CN V3 增量更新取消（P0-2）：tryGameV3Update 会以 {"State":"cancelled","PackagesApplied":N,…} 返回；
   取消粒度=停止派发新任务并中断下载，当前合并中的文件完成后停。返回 {"Ok":true} */
const char *tryGameV3UpdateCancel(void);

unsigned char getDalamudInstallState(void);

const char *startGame(const char *loginResult, bool dalamudOk);

const char *repairGame(const char *loginResult);

const char *queryRepairProgress(void);

int getExitCode(int pid);

const char *getUserAgent(void);

const char *getPatcherUserAgent(void);

const char *getBootPatches(void);

const char *installPatch(const char *patch, const char *repo);

bool checkPatchValidity(const char *path, long patchLength, long hashBlockSize, const char *hashType, const char *hashes);

void updateDalamud(const char* betaKind, const char* betaKey);
