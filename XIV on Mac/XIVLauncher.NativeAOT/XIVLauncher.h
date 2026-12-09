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

/* CN 启动游戏（P4）：入参为登录结果 JSON（需含 tgt/guid），TGT 实时换 ticket 后 wine 启动，返回 {"Pid":n} */
const char *trySdoStartGame(const char *loginResult);

/* CN 完整性校验（V3 修复工具地基）：V3 官方清单逐文件比对，deep=false 只比 size，deep=true 全量 MD5。
   返回 {"State":"ok|damaged","TotalListed":…,"Checked":…,"Ok":…,"Problems":[{"Path":…,"Kind":"missing|size-mismatch|md5-mismatch|extra","ExpectedSize":…,"ActualSize":…}]} */
const char *tryGameIntegrityCheck(const char *gamePath, bool deep);

/* CN 按清单修复（V3）：校验 → mismatch 文件签名下载 → MD5 校验 → 原子替换。阻塞式，进度用 tryGameRepairProgress 轮询。
   返回 {"State":"ok|partial|failed","Repaired":n,"Failed":n,"TotalBytes":n,"Details":[{"Path":…,"Status":"replaced|failed","Size":n}]} */
const char *tryGameRepairFiles(const char *gamePath);

/* CN 修复进度轮询：{"Done":n,"Total":n}（字节） */
const char *tryGameRepairProgress(void);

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
