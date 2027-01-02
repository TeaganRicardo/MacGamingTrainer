/* Disposable mailbox peer: no game/native adapter is loaded here. */
#include "MailboxExports.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MGT_MAILBOX_IMAGE_NAME "LopReceiptFixture"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_RDV_WORK_EXCLUSIVE 1
#define MGT_SUPPORTED_GAME_UUID_BYTES 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x01
typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

static int mgtMailboxIsReady(void) { return 1; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -41 || status == -42 || status == -44; }

static void mark(const char *event) {
    FILE *file = fopen(getenv("MGT_LOP_QA_TRACE"), "a");
    if (!file) _exit(71);
    if (fprintf(file, "%s\n", event) < 0 || fclose(file) != 0) _exit(72);
}

/* The native peer, not the caller, witnesses the durable reservation before it
 * touches its synthetic value. Read-only packets must not create a row. */
static void reservation(const char *method, const char *request_id) {
    FILE *file = fopen(getenv("MGT_LOP_QA_JOURNAL"), "r");
    char bytes[4096] = {0};
    if (!file) _exit(73);
    size_t length = fread(bytes, 1, sizeof(bytes) - 1, file);
    fclose(file);
    if (!length || !strstr(bytes, "\"requestId\"") || !strstr(bytes, "\"unknown\"") ||
        !strstr(bytes, method) || !strstr(bytes, request_id)) _exit(74);
    mark("reserved");
}

// A terminal uncertainty row is history, not an active native reservation.
static bool hasActiveReservation(void) {
    FILE *file = fopen(getenv("MGT_LOP_QA_JOURNAL"), "r");
    if (!file) return false;
    char bytes[8192] = {0};
    size_t length = fread(bytes, 1, sizeof(bytes) - 1, file);
    fclose(file);
    if (!length) _exit(74);
    return strstr(bytes, "\"outcome\":\"unknown\"") != NULL;
}

// Independent game-side checks of the high toggle bits and the Apply-only
// percentage word. A neutral Apply and a 0% critical override must differ.
static void optionsReceipt(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started,
                           const char *mode, const uint32_t words[22]) {
    const uint32_t drop = UINT32_C(1) << 30, flight = UINT32_C(1) << 31;
    const uint32_t critical = UINT32_C(1) << 7;
    static unsigned step;
    static uint32_t active;
    static int rate = -1;
    const bool menu = !strcmp(mode, "options-menu") && !step;
    bool ready = !menu, available = true;
    if (words[2] != UINT32_C(1065353216) || words[5] || words[19] || words[20] || words[21]) _exit(76);
    for (unsigned i = 6; i < 12; ++i) if (words[i]) _exit(76);
    for (unsigned i = 12; i < 19; ++i) if (words[i] != UINT32_C(1065353216)) _exit(76);
    if (words[0] == 1) {
        if (words[1] || words[3] || words[4] || hasActiveReservation()) _exit(77);
        mark("read");
        if (step && !strcmp(mode,"options-retired")) {
            available = false;
            rate = -1;
            active = 0;
        }
    } else if (words[0] == 2) {
        const uint32_t masks[] = {drop | flight, 0, flight, drop};
        const uint32_t operands[] = {101, 1, 0, 38};
        const char *ids[] = {"options-both", "options-zero", "options-native", "options-drop"};
        if (step >= 4 || words[1] != masks[step] || words[3] != operands[step] || words[4] != (menu ? 0u : 17u)) _exit(76);
        reservation("apply", ids[step]);
        if (!strcmp(mode, "options-not-ready")) {
            mark("not-ready");
            finishRequest(lease, request, MGT_MAILBOX_ERROR, -44, "not ready", 9, started);
            return;
        }
        mark(menu ? "dormant" : ids[step]);
        ++step;
        active = words[1];
        rate = (int)words[3] - 1;
        if (!strcmp(mode, "options-lost")) usleep(900000);
        if (!strcmp(mode, "options-wrong-rate")) rate = 99;
        if (!strcmp(mode, "options-wrong-flight")) active &= ~flight;
        if (!strcmp(mode, "options-wrong-drop")) active &= ~drop;
        if (!strcmp(mode, "options-out-of-range")) rate = 101;
        if (!strcmp(mode, "options-no-capability")) available = false;
    } else if (words[0] == 6 && step == 4 && !words[1] && !words[3] && !words[4]) {
        reservation("disableAll", "options-off");
        mark("options-off");
        active = 0;
        rate = -1;
    } else _exit(78);

    const uint32_t intent = 15 | (available ? critical | drop | flight : 0);
    char extra[80] = {0};
    if (ready && available && !(step && !strcmp(mode, "options-missing")))
        snprintf(extra, sizeof extra, ",\"criticalRate\":%d", rate);
    char result[768];
    int n = snprintf(result, sizeof result,
        "{\"binding\":\"%u\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],"
        "\"valid\":%u,\"active\":%u,\"capabilities\":%u,\"intentCapabilities\":%u,"
        "\"dilation\":%u,\"speedOwned\":false,\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,"
        "\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,"
        "\"activeAttributes\":0,\"weapon\":false,\"durabilityOrdinaryVerified\":false,"
        "\"weightArmed\":false,\"weightPending\":false%s%s}",
        ready ? 17u : 0u, ready ? 15u : 0u, ready ? active : 0u, ready ? intent : 0u, intent,
        ready ? UINT32_C(1065353216) : 0u, ready ? ",\"ergo\":90" : "", extra);
    if (n < 0 || (size_t)n >= sizeof result) _exit(79);
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, result, (size_t)n, started);
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    uint32_t words[22];
    if (request->length != sizeof(words)) _exit(75);
    memcpy(words, request->source, sizeof(words));
    const char *mode = getenv("MGT_LOP_QA_MODE");
    static unsigned readCount;
    if (words[0] == 1 && ++readCount == 2) {
        if (!strcmp(mode, "read-lost")) {
            mark("read-claimed");
            usleep(900000);
            finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, "{}", 2, started);
            return;
        }
        if (!strcmp(mode, "read-malformed")) {
            mark("read-malformed");
            finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, "{bad", 4, started);
            return;
        }
    }
    if (!strncmp(mode, "options-", 8)) {
        optionsReceipt(lease, request, started, mode, words);
        return;
    }
    if(!strncmp(mode,"event-acq-",10)) {
        static uint64_t nonce=0;
        static unsigned queries=0;
        static int humanity=119,wheel=4;
        const bool human=!strncmp(mode,"event-acq-humanity",18);
        char extra[256]={0};
        if(words[1]||words[2]!=UINT32_C(1065353216)||words[5])_exit(76);
        for(unsigned i=6;i<12;i++)if(words[i])_exit(76);
        for(unsigned i=12;i<19;i++)if(words[i]!=UINT32_C(1065353216))_exit(76);
        if(words[0]==1) {
            if(words[3]||words[4]||words[19]||words[20]||words[21]||hasActiveReservation())_exit(77);
            mark("read");nonce=0;
        } else if(words[0]==(human?9u:11u)) {
            if(words[3]||words[4]!=17||words[19]||words[20]||words[21]||hasActiveReservation())_exit(77);
            mark(human?"humanity-query":"wheel-query");nonce=UINT64_C(8589934597)+queries++;
            if(!strcmp(mode,"event-acq-humanity-conflict")) {
                snprintf(extra,sizeof extra,",\"acqHumanityPoints\":119,\"acqHumanityBand\":1,\"acqHumanityNonce\":\"8589934597\",\"acqHumanitySavePending\":false,\"wheelCount\":4,\"wheelCap\":12,\"wheelStored\":2,\"wheelNonce\":\"8589934597\",\"wheelSavePending\":false");
            } else if(human) {
                snprintf(extra,sizeof extra,",\"acqHumanityPoints\":%d,\"acqHumanityBand\":%d,\"acqHumanityNonce\":\"%llu\",\"acqHumanitySavePending\":false",humanity,humanity>=120?2:1,(unsigned long long)nonce);
            } else {
                snprintf(extra,sizeof extra,",\"wheelCount\":%d,\"wheelCap\":12,\"wheelStored\":2,\"wheelNonce\":\"%llu\",\"wheelSavePending\":false",wheel,(unsigned long long)nonce);
            }
        } else if(words[0]==(human?10u:12u)) {
            if(words[3]!=(human?1u:3u)||words[4]!=17||words[19]!=1||!nonce||words[20]!=(uint32_t)nonce||words[21]!=(uint32_t)(nonce>>32))_exit(76);
            reservation(human?"increaseHumanity":"grantWheel","acq-write");nonce=0;
            if(!strcmp(mode,"event-acq-wheel-stale")) {
                mark("stale");finishRequest(lease,request,MGT_MAILBOX_ERROR,-42,"changed",7,started);return;
            }
            mark(human?"humanity-increase":"wheel-grant");
            if(human)humanity+=1;else wheel+=3;
            if(!strcmp(mode,"event-acq-humanity-unknown")) {
                finishRequest(lease,request,MGT_MAILBOX_ERROR,-43,"unconfirmed",11,started);return;
            }
            if(human) {
                int points=!strcmp(mode,"event-acq-humanity-wrong-points")?121:humanity;
                int band=!strcmp(mode,"event-acq-humanity-wrong-band")?1:2;
                snprintf(extra,sizeof extra,",\"acqHumanityPoints\":%d,\"acqHumanityBand\":%d,\"acqHumanitySavePending\":true",points,band);
            } else {
                int held=!strcmp(mode,"event-acq-wheel-wrong-count")?6:wheel;
                int stored=!strcmp(mode,"event-acq-wheel-wrong-storage")?3:2;
                snprintf(extra,sizeof extra,",\"wheelCount\":%d,\"wheelCap\":12,\"wheelStored\":%d,\"wheelSavePending\":true",held,stored);
            }
        } else _exit(78);
        char result[1200];
        int n=snprintf(result,sizeof result,
          "{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,"
          "\"capabilities\":201326607,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,"
          "\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,"
          "\"ergo\":90,\"humanity\":%d,\"humanityLevel\":%d,\"activeAttributes\":0,\"weapon\":false,\"durabilityOrdinaryVerified\":false,\"weightArmed\":false,\"weightPending\":false%s}",
          humanity,humanity>=120?2:1,extra);
        if(n<0||(size_t)n>=sizeof result)_exit(79);
        finishRequest(lease,request,MGT_MAILBOX_SUCCESS,0,result,(size_t)n,started);return;
    }
    if(!strncmp(mode,"event-selected",14)) {
        static unsigned query_count=0;
        static uint64_t nonce=0;
        static int held=4;
        char selected[224]={0};
        if(words[1]||words[2]!=UINT32_C(1065353216)||words[5]||words[19])_exit(76);
        for(unsigned i=6;i<12;i++)if(words[i])_exit(76);
        for(unsigned i=12;i<19;i++)if(words[i]!=UINT32_C(1065353216))_exit(76);
        if(words[0]==1) {
            if(words[3]||words[4]||words[20]||words[21]||hasActiveReservation())_exit(77);
            mark("read");nonce=0;
        } else if(words[0]==7) {
            if(words[3]||words[4]!=17||words[20]||words[21]||hasActiveReservation())_exit(77);
            mark("query");nonce=UINT64_C(4294967301)+query_count++;
            if(!strcmp(mode,"event-selected-query-malformed")) {
                snprintf(selected,sizeof selected,",\"selectedRule\":18,\"selectedCount\":4,\"selectedCap\":12,\"selectedStored\":2,\"selectedNonce\":\"01\",\"selectedSavePending\":false");
            } else {
                snprintf(selected,sizeof selected,",\"selectedRule\":18,\"selectedCount\":%d,\"selectedCap\":12,\"selectedStored\":2,\"selectedNonce\":\"%llu\",\"selectedSavePending\":false",held,(unsigned long long)nonce);
            }
        } else if(words[0]==8) {
            if(words[3]!=7||words[4]!=17||!nonce||words[20]!=(uint32_t)nonce||words[21]!=(uint32_t)(nonce>>32))_exit(76);
            reservation("setSelectedItemCount","selected-write");nonce=0;
            if(!strcmp(mode,"event-selected-stale")) {
                mark("stale");finishRequest(lease,request,MGT_MAILBOX_ERROR,-42,"changed",7,started);return;
            }
            mark("set");held=7;
            if(!strcmp(mode,"event-selected-unknown")) {
                finishRequest(lease,request,MGT_MAILBOX_ERROR,-43,"unconfirmed",11,started);return;
            }
            int report_count=!strcmp(mode,"event-selected-wrong-count")?6:held;
            int stored=!strcmp(mode,"event-selected-wrong-storage")?3:2;
            int rule=!strcmp(mode,"event-selected-wrong-rule")?19:18;
            int cap=!strcmp(mode,"event-selected-wrong-cap")?11:12;
            if(!strcmp(mode,"event-selected-bad-nonce")) {
                snprintf(selected,sizeof selected,",\"selectedRule\":18,\"selectedCount\":7,\"selectedCap\":12,\"selectedStored\":2,\"selectedNonce\":\"4294967302\",\"selectedSavePending\":true");
            } else {
                snprintf(selected,sizeof selected,",\"selectedRule\":%d,\"selectedCount\":%d,\"selectedCap\":%d,\"selectedStored\":%d,\"selectedSavePending\":true",rule,report_count,cap,stored);
            }
        } else _exit(78);
        char result[1024];
        int n=snprintf(result,sizeof result,
          "{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,"
          "\"capabilities\":33554447,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,"
          "\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,"
          "\"ergo\":90,\"activeAttributes\":0,\"weapon\":false,\"durabilityOrdinaryVerified\":false,\"weightArmed\":false,\"weightPending\":false%s}",selected);
        if(n<0||(size_t)n>=sizeof result)_exit(79);
        finishRequest(lease,request,MGT_MAILBOX_SUCCESS,0,result,(size_t)n,started);return;
    }
    if(!strncmp(mode,"event-durability-owner",22)) {
        const bool capped=strstr(mode,"-maximum")!=NULL;
        static int point=35,maximum=100;
        static const char *item="101";
        if(words[2]!=UINT32_C(1065353216)||words[5]||words[19]||words[21])_exit(76);
        for(unsigned i=6;i<12;i++)if(words[i])_exit(76);
        for(unsigned i=12;i<19;i++)if(words[i]!=UINT32_C(1065353216))_exit(76);
        if(words[0]==1) {
            if(words[1]||words[3]||words[4]||words[20]||hasActiveReservation())_exit(77);
            mark("read");
        } else if(words[0]==14&&words[1]==(capped?11u:4u)&&words[3]==90&&words[4]==17&&words[20]==101) {
            reservation("setMetric","metric-1");mark("weapon");
            if(capped)maximum=90;else point=90;
            if(strstr(mode,"-wrong"))item="102";
        } else _exit(78);
        char result[768];
        int n=snprintf(result,sizeof result,
          "{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,"
          "\"capabilities\":15,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,"
          "\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,"
          "\"ergo\":90,\"activeAttributes\":0,\"weapon\":true,\"weaponOwner\":\"%s\",\"sharpness\":%d,\"maxSharpness\":%d,"
          "\"durabilityOrdinaryVerified\":false,\"weightArmed\":false,\"weightPending\":false}",item,point,maximum);
        if(n<0||(size_t)n>=sizeof result)_exit(79);
        finishRequest(lease,request,MGT_MAILBOX_SUCCESS,0,result,(size_t)n,started);return;
    }
    if(!strncmp(mode,"event-metric",12)) {
        // One absolute edit of Legion (metric 3) or its maximum (metric 10), word by word.
        static int legion=35,maximum=100;
        const bool capped=!strncmp(mode,"event-metric-maximum",20);
        if(words[2]!=UINT32_C(1065353216)||words[5]||words[19]||words[20]||words[21])_exit(76);
        for(unsigned i=6;i<12;i++)if(words[i])_exit(76);
        for(unsigned i=12;i<19;i++)if(words[i]!=UINT32_C(1065353216))_exit(76);
        if(words[0]==1) {
            if(words[1]||words[3]||words[4]||hasActiveReservation())_exit(77);
            mark("read");
        } else if(words[0]==14&&words[1]==(capped?10u:3u)&&words[3]==90&&words[4]==17) {
            reservation("setMetric","metric-1");mark("metric");
            if(capped) {
                if(!strcmp(mode,"event-metric-maximum-skipped")) {
                    const char *reason="Invalid command";
                    finishRequest(lease,request,MGT_MAILBOX_ERROR,-41,reason,strlen(reason),started);return;
                }
                maximum=!strcmp(mode,"event-metric-maximum-below")?89:
                    !strcmp(mode,"event-metric-maximum-above")?91:90;
            }
            else legion=strcmp(mode,"event-metric-wrong")?90:89;
        } else _exit(78);
        char result[768];
        int n=snprintf(result,sizeof result,
          "{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[%d,%d]],\"valid\":15,\"active\":0,"
          "\"capabilities\":15,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,"
          "\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,"
          "\"ergo\":90,\"activeAttributes\":0,\"weapon\":false,\"durabilityOrdinaryVerified\":false,\"weightArmed\":false,\"weightPending\":false}",legion,maximum);
        if(n<0||(size_t)n>=sizeof result)_exit(79);
        finishRequest(lease,request,MGT_MAILBOX_SUCCESS,0,result,(size_t)n,started);return;
    }
    if(!strncmp(mode,"event-weight",12)) {
        static unsigned phase=0;
        static const char off[]="{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,\"capabilities\":2063,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,\"ergo\":90,\"activeAttributes\":0,\"durabilityOrdinaryVerified\":false,\"weapon\":false,\"weightArmed\":false,\"weightPending\":false,\"weightActive\":false}";
        static const char bad_off[]="{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,\"capabilities\":2063,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,\"ergo\":90,\"activeAttributes\":0,\"durabilityOrdinaryVerified\":false,\"weapon\":false,\"weightArmed\":false,\"weightPending\":false}";
        static const char on[]="{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,\"capabilities\":2063,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,\"ergo\":90,\"activeAttributes\":0,\"durabilityOrdinaryVerified\":false,\"weapon\":false,\"weightArmed\":true,\"weightPending\":false,\"weightActive\":true}";
        static const char pending[]="{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":0,\"capabilities\":15,\"intentCapabilities\":15,\"dilation\":1065353216,\"speedOwned\":false,\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,\"ergo\":90,\"activeAttributes\":0,\"durabilityOrdinaryVerified\":false,\"weapon\":false,\"weightArmed\":false,\"weightPending\":true}";
        const char *reply=off;
        if(words[0]==1) {
            if(words[1]||words[3]||words[4]||words[5]||hasActiveReservation()) _exit(77);
            mark("read");if(phase==1)reply=on;else if(phase==2)reply=pending;else if(phase==3)phase=0;
        } else if(words[0]==5 && words[4]==17 && !words[5] && !words[1]) {
            if(words[3]==1&&phase==0){reservation("weight","weight-on");mark("weight-on");phase=1;reply=!strcmp(mode,"event-weight-malformed")?pending:on;}
            else if(words[3]==0&&phase==1){reservation("weight","weight-off");mark("weight-off");phase=2;reply=!strcmp(mode,"event-weight-malformed-off")?bad_off:pending;}
            else _exit(78);
        } else if(words[0]==6 && phase==2 && !words[1]&&!words[3]&&!words[4]&&!words[5]) {
            reservation("disableAll","weight-release");mark("weight-release");phase=3;reply=pending;
        } else _exit(78);
        finishRequest(lease,request,MGT_MAILBOX_SUCCESS,0,reply,strlen(reply),started);return;
    }
    if(!strcmp(mode,"event-menu")) {
        // An actual owned transport peer confirms dormant policy intent,
        // then the next explicit read witnesses native readiness. No replay.
        static bool chosen=false;
        static const char menu[]="{\"binding\":\"0\",\"vitals\":[[0,0],[0,0],[0,0],[0,0]],\"valid\":0,\"active\":0,\"capabilities\":0,\"intentCapabilities\":271,\"dilation\":0,\"speedOwned\":false,\"ergoGain\":0,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,\"activeAttributes\":0,\"durabilityOrdinaryVerified\":false,\"weapon\":false,\"weightArmed\":false,\"weightPending\":false}";
        static const char ready[]="{\"binding\":\"17\",\"vitals\":[[20,100],[-2,80],[0,300],[35,100]],\"valid\":15,\"active\":3,\"capabilities\":335,\"intentCapabilities\":271,\"dilation\":1065353216,\"speedOwned\":false,\"ergoGain\":1075838976,\"damageFactor\":0,\"defenseFactor\":0,\"movementFactor\":0,\"guardFactor\":0,\"attackSpeedFactor\":0,\"enemyAnimationFactor\":0,\"ergo\":90,\"activeAttributes\":0,\"durabilityOrdinaryVerified\":false,\"weapon\":false,\"weightArmed\":false,\"weightPending\":false}";
        const char *reply=menu;
        if(words[0]==1) {
            if(words[1]||words[3]||words[4]||words[5]||hasActiveReservation()) _exit(77);
            mark("read");if(chosen)reply=ready;
        } else if(words[0]==2 && !chosen) {
            if(words[1]!=3 || words[2]!=UINT32_C(1065353216) || words[3] || words[4] || words[5] || words[12]!=UINT32_C(1075838976)) _exit(76);
            reservation("apply","menu-1");mark("dormant");chosen=true;
        } else _exit(78);
        finishRequest(lease,request,MGT_MAILBOX_SUCCESS,0,reply,strlen(reply),started);return;
    }
    bool speed_mode=!strncmp(mode,"event-speed",11),p0_mode=!strncmp(mode,"event-p0",8),damage_mode=!strncmp(mode,"event-damage",12),p1_mode=!strncmp(mode,"event-p1",8),vd_mode=!strncmp(mode,"event-sight-death",17),ordinary_mode=!strncmp(mode,"event-ordinary",14),p2_mode=!strncmp(mode,"event-p2",8),invul_mode=!strcmp(mode,"event-invul"),reinforcement_mode=!strncmp(mode,"event-reinforcement",19),grindstone_mode=!strncmp(mode,"event-grindstone",16);
    const bool preserve_speed=speed_mode&&words[0]==2&&words[19]==1&&words[2]==UINT32_C(1065353216);
    if ((words[0]!=2 && words[1]) ||
        (words[2]!=UINT32_C(1065353216) && !(speed_mode&&words[0]==2&&words[2]==UINT32_C(1069547520))) || words[5] ||
        words[6] || words[7] || words[8] || words[9] || words[10] || words[11] || (words[19]&&!preserve_speed) || words[20] || words[21] ||
        (words[13]!=UINT32_C(1065353216) && !(damage_mode&&words[0]==2&&words[13]==UINT32_C(1073741824))) ||
        (words[14]!=UINT32_C(1065353216) && !(damage_mode&&words[0]==2&&words[14]==UINT32_C(1056964608))) ||
        (words[15]!=UINT32_C(1065353216) && !(p1_mode&&words[0]==2&&words[15]==UINT32_C(1069547520))) ||
        (words[16]!=UINT32_C(1065353216) && !(p1_mode&&words[0]==2&&words[16]==UINT32_C(1073741824))) ||
        (words[17]!=UINT32_C(1065353216) && !(p1_mode&&words[0]==2&&words[17]==UINT32_C(1056964608))) ||
        (words[18]!=UINT32_C(1065353216) && !(p2_mode&&words[0]==2&&words[18]==UINT32_C(1056964608))) ||
        (words[12]!=UINT32_C(1065353216) && !(p0_mode&&words[0]==2&&words[12]==UINT32_C(1075838976)))) _exit(76);
    static uint32_t ergo = 90,active=0,dilation=UINT32_C(1065353216),gain=UINT32_C(1065353216);
    static int32_t sharpness=25;static bool p0_applied=false,ordinary_applied=false,light_observed=false;
    static bool speed_owned=false;
    static uint32_t damage=UINT32_C(1065353216),defense=UINT32_C(1065353216);
    static uint32_t movement=UINT32_C(1065353216),guard=UINT32_C(1065353216),attack_speed=UINT32_C(1065353216);
    static uint32_t enemy_animation=UINT32_C(1065353216);
    uint32_t capabilities=grindstone_mode?805306383u:reinforcement_mode?268435471u:invul_mode?47u:p2_mode?31457295u:ordinary_mode?1572895u:vd_mode?393231u:p1_mode?114767u:damage_mode?12367u:p0_mode?1887u:speed_mode?79u:!strncmp(mode,"event-policy",12)?15u:0u;
    static int32_t health = 20, stamina = -2, fable = 0, legion = 35;
    // A replacement changes the identity on later reads too. An old
    // owner must not be admitted just because the first reply was invalid.
    static uint32_t binding = 17;
    uint32_t returned = ergo, valid = 15;
    if (words[0] == 1) {
        if (words[3] || words[4] || hasActiveReservation()) _exit(77);
        mark("read");
        if(p0_mode&&p0_applied){sharpness=0;active&=~UINT32_C(16);}
        if(ordinary_mode&&ordinary_applied&&active&UINT32_C(1048576))light_observed=true;
    } else if (words[0] == 2 || ((vd_mode||ordinary_mode||p2_mode||invul_mode||reinforcement_mode||grindstone_mode)&&words[0]==6)) {
        bool nondefault=words[1]||words[2]!=UINT32_C(1065353216)||words[12]!=UINT32_C(1065353216)||words[13]!=UINT32_C(1065353216)||words[14]!=UINT32_C(1065353216)||words[15]!=UINT32_C(1065353216)||words[16]!=UINT32_C(1065353216)||words[17]!=UINT32_C(1065353216)||words[18]!=UINT32_C(1065353216);
        if(!capabilities || (words[1]&~capabilities) || words[3] ||
            (nondefault?words[4]!=binding:words[4]!=0)) _exit(76);
        reservation(words[0]==6?"disableAll":"apply",preserve_speed?"preserve-1":nondefault?(grindstone_mode?(words[1]==UINT32_C(536870912)?"grindstone-1":words[1]==UINT32_C(805306368)?"grindstone-both":"grindstone-other"):reinforcement_mode?"reinforcement-1":invul_mode?(words[1]==32?"invul-only":words[1]==33?"invul-both":"health-only"):p2_mode?"p2-1":ordinary_mode?"ordinary-1":vd_mode?"vd-1":p1_mode?"p1-1":damage_mode?"damage-1":p0_mode?"p0-1":speed_mode?"speed-1":"policy-1"):"disable-1");
        mark(preserve_speed?"speed-preserved":grindstone_mode?"grindstone":reinforcement_mode?"reinforcement":invul_mode?"invul":p2_mode?"p2":ordinary_mode?"ordinary":vd_mode?"sight-death":p1_mode?"p1":damage_mode?"damage":p0_mode?"p0":speed_mode?"speed":"policy");
        active=words[1];
        if(!strcmp(mode,"event-grindstone-malformed")&&nondefault)active&=~UINT32_C(536870912);
        if(!strcmp(mode,"event-reinforcement-malformed")&&nondefault)active&=~UINT32_C(268435456);
        if(ordinary_mode){ordinary_applied=nondefault;light_observed=false;}
        if(!strcmp(mode,"event-ordinary-malformed")&&nondefault){active&=~UINT32_C(1048576);light_observed=true;}
        if(!strcmp(mode,"event-sight-death-malformed")&&nondefault)active&=~UINT32_C(262144);
        if(!preserve_speed){dilation=words[2];speed_owned=dilation!=UINT32_C(1065353216);}
        gain=words[12];damage=words[13];defense=words[14];movement=words[15];guard=words[16];attack_speed=words[17];enemy_animation=words[18];
        if(!strcmp(mode,"event-p2-malformed")&&nondefault)enemy_animation=UINT32_C(1069547520);
        if(!strcmp(mode,"event-p1-malformed")&&nondefault)attack_speed=UINT32_C(1065353216);
        if(!strcmp(mode,"event-damage-malformed")&&nondefault)defense=UINT32_C(1065353216);
        if(p0_mode&&nondefault)p0_applied=true;
        if(!strcmp(mode,"event-p0-malformed")&&nondefault)gain=UINT32_C(1065353216);
        if(!strcmp(mode,"event-policy-malformed") && active) active=0;
        if(!strcmp(mode,"event-speed-malformed")&&speed_owned)speed_owned=false;
    } else if (words[0] == 4) {
        bool afterLoading = !strcmp(mode, "loading-write") || !strcmp(mode, "loading-read") ||
                            !strcmp(mode, "read-malformed");
        static unsigned terminalWrites;
        const bool terminalMode=!strcmp(mode,"terminal-error");
        reservation("ergo", afterLoading ? "new-after-reading" : terminalMode&&terminalWrites ?
            "new-after-terminal" : words[4] == binding ? "write-1" : "stale-1");
        if (words[4] != binding) {
            mark("refused");
            finishRequest(lease, request, MGT_MAILBOX_ERROR, -42, "changed", 7, started);
            return;
        }
        mark("write");
        ergo = words[3];
        returned = ergo;
        if(terminalMode && terminalWrites++==0) {
            finishRequest(lease,request,MGT_MAILBOX_ERROR,-43,"unconfirmed",11,started);return;
        }
        if (!strcmp(mode, "lost")) usleep(900000);
        if (!strcmp(mode, "badjson")) {
            finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, "{bad", 4, started);
            return;
        }
        if (!strcmp(mode, "binding")) binding = 99;
        if (!strcmp(mode, "value")) returned++;
    } else {
        _exit(78);
    }
    char result[768];
    int n = snprintf(result, sizeof(result),
        "{\"binding\":\"%u\",\"vitals\":[[%d,100],[%d,80],[%d,300],[%d,100]],"
        "\"valid\":%u,\"active\":%u,\"capabilities\":%u,\"intentCapabilities\":%u,\"dilation\":%u,\"speedOwned\":%s,\"ergoGain\":%u,\"damageFactor\":%u,\"defenseFactor\":%u,\"movementFactor\":%u,\"guardFactor\":%u,\"attackSpeedFactor\":%u,\"enemyAnimationFactor\":%u,\"ergo\":%u,"
        "\"activeAttributes\":0,\"weapon\":%s,\"sharpness\":%d,\"maxSharpness\":100%s,\"weightArmed\":false,\"weightPending\":false,\"durabilityOrdinaryVerified\":%s,\"lightDashObserved\":%s}", binding, health, stamina, fable, legion, valid, active, capabilities, capabilities&~UINT32_C(64), dilation, speed_owned?"true":"false", p0_mode?gain:0, damage_mode?damage:0, damage_mode?defense:0, p1_mode?movement:0, p1_mode?guard:0, p1_mode?attack_speed:0, p2_mode?enemy_animation:0, returned,(p0_mode||ordinary_mode)?"true":"false",sharpness,(p0_mode||ordinary_mode)?",\"weaponOwner\":\"101\"":"",ordinary_mode?"true":"false",ordinary_mode?(light_observed?"true":"false"):"null");
    if (n < 0 || (size_t)n >= sizeof(result)) _exit(79);
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, result, (size_t)n, started);
}

static int mgtMailboxRendezvousInstallSlot(int fd, int wake, uint64_t hi, uint64_t lo,
                                           uint32_t owner, char *output, size_t size) {
    int rc = mgtMailboxBeginInstall(output, size);
    if (rc) { close(fd); if (wake >= 0) close(wake); return rc; }
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(fd, hi, lo, owner, &slot, output, size);
    if (rc) { if (wake >= 0) close(wake); return rc; }
    installing = 1;
    MailboxLease candidate = {slot, hi, lo};
    return mgtMailboxFinishInstallWithWake(&candidate, wake, 0);
}
#include "MailboxRendezvous.h"
EXPORT int MGTTestRdvStart(const char *path, char *output, size_t size) {
    return mgtRdvStart(path, output, size);
}
EXPORT void MGTTestRdvPump(void) {
    // Owned fixture host checks its descriptors, not the game slot. A
    // command reaches the actual peer only after Swift's reverse wake.
    if (atomic_load(&mgt_rdv_pending)) { mgtCommandMailboxPump(); return; }
    if (active_wake_fd < 0) return;
    uint8_t hint = 0;
    ssize_t count = recv(active_wake_fd, &hint, sizeof hint, MSG_DONTWAIT);
    if (count == 1 && hint == 1) {
        static unsigned wakes;
        const char *mode = getenv("MGT_LOP_QA_MODE");
        if (++wakes == 2 && (!strcmp(mode, "loading-write") || !strcmp(mode, "loading-read"))) {
            mark("loading-unclaimed");
            return;
        }
        mgtCommandMailboxPump();
    }
}
