#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include "SupportedBuildIdentity.h"
#include "MailboxExports.h"
#include "MailboxRendezvousProtocol.h"
#include "MailboxLeaseEvents.h"
#include "Arm64BootstrapArgs.h"

static void mahjongUpdate(void);
static void mahjong_request_update(void);
static MGTLeaseWatch mahjong_watch = {.enqueue = mahjong_request_update};
static MGTLeaseProducer mahjong_queued_producer;
static atomic_bool mahjong_wake_queued, mahjong_unity_started;

static void mahjong_drain_async(void *context) {
    (void)context;
    atomic_store_explicit(&mahjong_wake_queued, false, memory_order_release);
    mahjongUpdate();
}
static void mahjong_request_update(void) {
    if (!atomic_load_explicit(&mahjong_unity_started, memory_order_acquire)) return;
    if (!atomic_exchange_explicit(&mahjong_wake_queued, true, memory_order_acq_rel))
        dispatch_async_f(dispatch_get_main_queue(), NULL, mahjong_drain_async);
}
static void mahjong_rendezvous_queued(uint32_t peer_pid) {
    mahjong_queued_producer = mgtLeaseProducer(peer_pid);
    mahjong_request_update();
}
#define MGT_MAILBOX_RDV_WORK_QUEUED(peer_pid) mahjong_rendezvous_queued(peer_pid)
#define MGT_MAILBOX_IMAGE_NAME "Demonic Mahjong"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_DISCARDS_OBSERVATIONS 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#define MGT_MAILBOX_RETAINS_REFUSALS 1
typedef struct { MGTMailboxSlot *slot; uint64_t hi, lo; } MailboxLease;
#include "MailboxConsumer.h"
#include "MahjongManaged.h"
#include "MahjongDeferredClaim.h"
static bool mahjongEffectLeaseCurrent(void) {
    uint64_t epoch=atomic_load_explicit(&mahjong_watch.activeEpoch,memory_order_acquire);
    if(!deferredEffectLeaseAllows(active_lease.slot,process_tainted,epoch,false))return false;
    return !mgtLeaseLost(&mahjong_watch);
}
#include "MahjongMatch.h"
#include "MahjongTiles.h"
#include "MahjongNextDraw.h"
#include "MahjongMatchMutations.h"
#include "MahjongCountGuards.h"
#include "MahjongVitals.h"
#include "MahjongCorpsePoison.h"
#include "MahjongMapOwner.h"
#include "MahjongEconomy.h"
#include "MahjongGoldGuard.h"
#include "MahjongGoldMultiplier.h"
#include "MahjongShop.h"
#include "MahjongAltar.h"
#include "MahjongShopStock.h"
#include "MahjongMutationReceipt.h"
#include "MahjongGuards.h"
#include "MahjongMapVitals.h"
#include "MahjongOneHealth.h"
#include "MahjongScoreEffects.h"
#include "MahjongInventory.h"
#include "MahjongEventChoice.h"
#include "MahjongInventoryMutations.h"
#include "MahjongSpiritProgress.h"
#include "MahjongMapRelics.h"
#include "MahjongMapOfferings.h"
#include "MahjongMapSpirits.h"
#include "MahjongMapSpiritReplace.h"
#include "MahjongOfferingGuard.h"
#include "MahjongSpeedHook.h"
#include "MahjongProgression.h"
#include "MahjongMetaGuard.h"
#include "MahjongPatternUnlock.h"
#include "MahjongRoleLevels.h"
#include "MahjongRoleUnlock.h"
#include "MahjongCollectionDiscovery.h"
#include "MahjongTalentProgression.h"
#include "MahjongDifficulty.h"
#include "MahjongRestorePreferences.h"

#include "MahjongMailboxPolicy.h"
static int mgtMailboxIsReady(void) {
    return atomic_load_explicit(&mahjong_unity_started, memory_order_acquire);
}
static int formatStatus(char *reply, size_t capacity, bool inventoryRows) {
    MahjongObservation snapshot = {0};
    MahjongLiveProfile profile = {0};
    bool ready = observeMahjong(&snapshot, &profile);
    const char *owner = ready ? observeProfileBinding(snapshot, profile) : NULL;
    char ownerText[36] = "null";
    if (owner) snprintf(ownerText, sizeof(ownerText), "\"%s\"", owner);
    char manager[24] = "null", global[24] = "null", slot[24] = "null", currencies[256] = "null";
    if (snapshot.managerObservation == OWNER_PRESENT) snprintf(manager, sizeof(manager), "%d", snapshot.managerInstance);
    if (snapshot.globalObservation == OWNER_PRESENT) snprintf(global, sizeof(global), "%d", snapshot.globalInstance);
    if (snapshot.saveObservation == OWNER_PRESENT) snprintf(slot, sizeof(slot), "%d", snapshot.saveSlot);
    if (snapshot.hasCurrencies)
        snprintf(currencies, sizeof(currencies), "{\"cashTokenCount\":%d,\"pullTokenCount\":%d,\"fragmentCount\":%d,\"lowTokenCount\":%d,\"premiumTokenCount\":%d}",
                 snapshot.currencies[0], snapshot.currencies[1], snapshot.currencies[2],
                 snapshot.currencies[3], snapshot.currencies[4]);
    MahjongMatchObservation match = {0};
    char matchText[1536] = "null";
    if (observeMatch(&match)) {
        observeVitals(&match);
        int n = formatMatch(&match, matchText, sizeof(matchText));
        if (n <= 0 || (size_t)n >= sizeof(matchText)) memcpy(matchText, "null", 5);
    }
    MahjongTileObservation tiles = {0};
    static char tilesText[65536];
    memcpy(tilesText, "null", 5);
    observeTiles(&tiles);
    int tileLength = formatTiles(&tiles, tilesText, sizeof(tilesText));
    if (tileLength <= 0 || (size_t)tileLength >= sizeof(tilesText)) memcpy(tilesText, "null", 5);
    char nextDrawText[512];
    formatNextDraw(&tiles.rows[TILE_HAND], &tiles.rows[TILE_DECK], nextDrawText);
    disposeTiles(&tiles);
    MahjongInventoryObservation inventory = {0};
    // Requests run serially on the game thread. Keep bounded inventory row
    // formatting off that thread's stack.
    static char inventoryText[32768];
    memcpy(inventoryText, "null", 5);
    if (observeInventory(&inventory, inventoryRows)) {
        int n = formatInventory(&inventory, inventoryText, sizeof(inventoryText));
        if (n <= 0 || (size_t)n >= sizeof(inventoryText)) memcpy(inventoryText, "null", 5);
    }
    // Only three distinct installed IDs have proved progress consumers.
    char spiritProgress[1024]="null";
    int progressLength=formatSpiritProgress(&inventory,spiritProgress,sizeof(spiritProgress));
    if(progressLength<=0||(size_t)progressLength>=sizeof(spiritProgress))memcpy(spiritProgress,"null",5);
    disposeInventory(&inventory);
    static char mapRelics[6144];
    int relicLength=formatMapRelics(mapRelics,sizeof(mapRelics));
    if(relicLength<=0||(size_t)relicLength>=sizeof(mapRelics))memcpy(mapRelics,"null",5);
    bool speedAvailable; char speed[24];
    formatSpeed(&speedAvailable, speed);
    char guardStatus[512];
    formatGuards(&match, guardStatus);
    char mapVitals[512] = "null", scoreStatus[1024];
    int vitalLength = formatMapVitals(mapVitals, sizeof(mapVitals));
    if (vitalLength <= 0 || (size_t)vitalLength >= sizeof(mapVitals)) memcpy(mapVitals, "null", 5);
    formatScoreEffects(&match, scoreStatus);
    char offeringGuardStatus[256];
    formatOfferingGuard(offeringGuardStatus);
    char challengeStatus[256];
    formatChallenge(challengeStatus);
    char metaStatus[256];
    formatMetaGuard(metaStatus);
    char countGuardStatus[512];
    formatCountGuards(countGuardStatus);
    char goldStatus[256];
    formatGoldGuard(goldStatus);
    char multiplierStatus[256];
    formatGoldMultiplier(multiplierStatus);
    char shopStatus[256], altarStatus[512], corpsePoison[128];
    formatShop(shopStatus);
    formatAltar(altarStatus);
    int corpseLength = formatCorpsePoison(corpsePoison, sizeof(corpsePoison));
    if (corpseLength <= 0 || (size_t)corpseLength >= sizeof(corpsePoison)) memcpy(corpsePoison, "null", 5);
    static char patterns[16384];
    memcpy(patterns, "null", 5);
    if (owner) {
        int n = formatPatternStatus(snapshot, profile, patterns, sizeof(patterns));
        if (n <= 0 || (size_t)n >= sizeof(patterns)) memcpy(patterns, "null", 5);
    }
    static char characterCatalog[4096]; // two arrays of at most ROLE_LIMIT positive Int32 IDs
    memcpy(characterCatalog, "null", 5);
    if (owner) {
        int n = formatRoleUnlock(snapshot, profile, characterCatalog, sizeof(characterCatalog));
        if (n <= 0 || (size_t)n >= sizeof(characterCatalog)) memcpy(characterCatalog, "null", 5);
    }
    static char roles[16384];
    memcpy(roles, "null", 5);
    if (owner) {
        int n = formatRoleLevels(snapshot, profile, roles, sizeof(roles));
        if (n <= 0 || (size_t)n >= sizeof(roles)) memcpy(roles, "null", 5);
    }
    MahjongEconomyObservation economy = {0};
    char economyText[1024] = "null";
    observeEconomy(&economy);
    int economyLength = formatEconomy(&economy, economyText, sizeof(economyText));
    if (economyLength <= 0 || (size_t)economyLength >= sizeof(economyText)) memcpy(economyText, "null", 5);
    // Full discovered and eligibility lists for the installed catalogs must
    // fit simultaneously, not silently lose every collection at high progress.
    static char collections[98304];
    memcpy(collections, "null", 5);
    if (owner) {
        int n = formatCollectionDiscovery(snapshot, profile, collections, sizeof(collections));
        if (n <= 0 || (size_t)n >= sizeof(collections)) memcpy(collections, "null", 5);
    }
    static char talents[8192]; // TALENT_LIMIT rows; bounded positive Int32 prices
    memcpy(talents, "null", 5);
    if (owner) {
        int n = formatTalentStatus(snapshot, profile, talents, sizeof(talents));
        if (n <= 0 || (size_t)n >= sizeof(talents)) memcpy(talents, "null", 5);
    }
    char difficulty[128]="null";
    if(owner){
        int n=formatDifficultyStatus(snapshot,profile,difficulty,sizeof(difficulty));
        if(n<=0||(size_t)n>=sizeof(difficulty))memcpy(difficulty,"null",5);
    }
    _Static_assert(sizeof(tilesText)+sizeof(inventoryText)+sizeof(patterns)+sizeof(roles)+
        sizeof(characterCatalog)+sizeof(collections)+sizeof(talents)+sizeof(mapRelics)+8192 <
        MGT_MAILBOX_RESULT_CAPACITY - 4096, "Status and receipt capacity");
    int length = snprintf(reply, capacity,
        "{\"command\":\"status\",\"runtimeReady\":%s,\"managerObservation\":\"%s\",\"globalObservation\":\"%s\",\"saveObservation\":\"%s\",\"managerInstance\":%s,\"globalInstance\":%s,\"saveSlot\":%s,\"hasSaver\":%s,\"currencies\":%s,\"profileOwner\":%s,\"currencyWritable\":%s,\"match\":%s,\"inventory\":%s,\"speedAvailable\":%s,\"speed\":%s,%s,\"patterns\":%s,\"roles\":%s,\"economy\":%s,\"mapVitals\":%s,%s,\"characterCatalog\":%s,%s,\"collections\":%s,%s,\"tiles\":%s,%s,%s,%s,%s,\"talents\":%s,%s,\"nextDraw\":%s,\"mapRelics\":%s,\"difficulty\":%s,%s,\"corpsePoison\":%s,\"spiritProgress\":%s}",
        ready ? "true" : "false", ownerObservationName(snapshot.managerObservation),
        ownerObservationName(snapshot.globalObservation), ownerObservationName(snapshot.saveObservation),
        manager, global, slot, snapshot.saveObservation == OWNER_PRESENT ? "true" : "false", currencies,
        ownerText, owner ? "true" : "false", matchText, inventoryText, speedAvailable ? "true" : "false", speed, guardStatus, patterns, roles, economyText, mapVitals, scoreStatus, characterCatalog, offeringGuardStatus, collections, challengeStatus, tilesText, metaStatus, countGuardStatus, goldStatus, multiplierStatus, talents, shopStatus, nextDrawText, mapRelics, difficulty, altarStatus, corpsePoison, spiritProgress);
    if (length <= 0 || (size_t)length >= capacity - 1) return -1;
    // Dynamic shop choices share the remaining envelope. Preserve exact
    // pending/actual state if the independent catalog cannot fit in full.
    reply[length-1] = ',';
    // Map-only inventory uses the remaining bounded status envelope.
    int prefix=snprintf(reply+length,capacity-(size_t)length,"\"mapOfferings\":");
    if(prefix<=0||capacity-(size_t)length<=2048||(size_t)prefix>=capacity-(size_t)length-2048)return -1;
    length+=prefix;
    size_t offeringCapacity=capacity-(size_t)length-2048;
    int mapOfferingLength=formatMapOfferings(reply+length,offeringCapacity);
    if(mapOfferingLength<=0||(size_t)mapOfferingLength>=offeringCapacity)return -1;
    length+=mapOfferingLength;reply[length++]=',';
    prefix = snprintf(reply+length, capacity-(size_t)length, "\"mapSpirits\":");
    if(prefix<=0||capacity-(size_t)length<=1024||(size_t)prefix>=capacity-(size_t)length-1024)return -1;
    length+=prefix;
    size_t spiritCapacity=capacity-(size_t)length-1024;
    int spiritLength=formatMapSpirits(reply+length,spiritCapacity,spiritReplaceAvailable());
    if(spiritLength<=0||(size_t)spiritLength>=spiritCapacity)return -1;
    length+=spiritLength;reply[length++]=',';
    prefix = snprintf(reply+length, capacity-(size_t)length, "\"eventChoice\":");
    if(prefix<=0||capacity-(size_t)length<=512||(size_t)prefix>=capacity-(size_t)length-512)return -1;
    length+=prefix;
    size_t remaining = capacity-(size_t)length-512;
    int eventLength=formatEventChoice(reply+length,remaining,true);
    if(eventLength<0||(size_t)eventLength>=remaining)
        eventLength=formatEventChoice(reply+length,remaining,false);
    if(eventLength<=0||(size_t)eventLength>=remaining)return -1;
    length+=eventLength;
    reply[length++]=',';
    remaining=capacity-(size_t)length-1;
    int stockLength = formatShopStock(reply+length, remaining, true);
    if (stockLength < 0 || (size_t)stockLength >= remaining)
        stockLength = formatShopStock(reply+length, remaining, false);
    if (stockLength <= 0 || (size_t)stockLength >= remaining) return -1;
    length += stockLength;
    reply[length++] = '}';
    reply[length] = 0;
    return length;
}
static void finishMutation(MailboxLease *lease, const MGTMailboxRequest *request,
                           uint64_t started, const char *command, const char *owner,
                           const char *selector, const char *selection, int64_t requested,
                           const char *actualText, bool startedMutation, bool confirmed) {
    if (!startedMutation) {
        const char error[] = "owner_unavailable";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, MUTATION_REFUSED, error, sizeof(error)-1, started);
        return;
    }
    // Every mutation carries the same bounded current physical rows as
    // status. No polling or stale cached selection is needed after an
    // unrelated action; these buffers are game-thread serialized.
    static char observed[MGT_MAILBOX_RESULT_CAPACITY - 4096], reply[MGT_MAILBOX_RESULT_CAPACITY];
    int observedLength = formatStatus(observed, sizeof(observed), true);
    if (observedLength <= 0 || (size_t)observedLength >= sizeof(observed)) {
        memcpy(observed, "null", 5);
        confirmed = false;
    }
    int length = formatMahjongMutationReceipt(reply,sizeof(reply),command,owner,selector,selection,
        requested,actualText,observed);
    if (length <= 0 || (size_t)length >= sizeof(reply)) {
        const char error[] = "mutation_readback";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, MUTATION_UNCONFIRMED, error, sizeof(error)-1, started);
    } else if (confirmed) {
        finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, (size_t)length, started);
    } else {
        finishRequest(lease, request, MGT_MAILBOX_ERROR, MUTATION_UNCONFIRMED, reply, (size_t)length, started);
    }
}
// Retain the exact claimed lease across the real native asynchronous
// operation. Every transition occurs on the game thread.
static struct {
    MahjongDeferredClaim claim;
    MapSpiritReplaceRequest request;
} deferredSpirit;
static uint64_t deferredSpiritEpoch;
static bool spiritClaimMatches(uint64_t epoch) {
    return deferredClaimMatches(&deferredSpirit.claim,active_lease.slot,active_lease.hi,active_lease.lo,epoch);
}
static bool spiritContinuationMayAdd(uint64_t epoch) {
    return !process_tainted &&
        deferredClaimMayContinue(&deferredSpirit.claim,active_lease.slot,active_lease.hi,active_lease.lo,epoch) &&
        producerAlive(active_lease.slot->producer_pid) && !mgtLeaseLost(&mahjong_watch);
}
static void spiritReplacementDeadline(void *value) {
    uint64_t epoch=(uint64_t)(uintptr_t)value;
    if(!epoch||deferredSpirit.claim.epoch!=epoch)return;
    cancelMapSpiritReplace(epoch); // Never issue a late Add.
    MahjongDeferredClaim claim=deferredSpirit.claim;
    memset(&deferredSpirit,0,sizeof(deferredSpirit));
    if(deferredClaimMatches(&claim,active_lease.slot,active_lease.hi,active_lease.lo,epoch)){
        MGTMailboxRequest request={claim.sequence,NULL,0};
        const char error[]="native_spirit_replacement_unfinished";
        // No genuine terminal event: the original may still commit. This
        // is physical UNKNOWN, not a false authenticated terminal -21.
        finishRequest(&active_lease,&request,MGT_MAILBOX_UNKNOWN,MUTATION_UNFINISHED,
            error,sizeof(error)-1,claim.started);
    }else process_tainted=1;
    mahjong_request_update();
}
static void spiritReplacementFinished(uint64_t epoch) {
    if(!epoch||deferredSpirit.claim.epoch!=epoch)return;
    if(!spiritClaimMatches(epoch)){spiritReplacementDeadline((void*)(uintptr_t)epoch);return;}
    MahjongDeferredClaim claim=deferredSpirit.claim;
    MapSpiritReplaceRequest replacement=deferredSpirit.request;
    // The native terminal callback may recheck this predicate immediately
    // before its second-stage Add, after catalog/owner preflight.
    in_pump=1;
    MatchOutcome outcome=completeMapSpiritReplace(epoch,spiritContinuationMayAdd);
    if(outcome==MATCH_NOT_STARTED){
        in_pump=0;spiritReplacementDeadline((void*)(uintptr_t)epoch);return;
    }
    memset(&deferredSpirit,0,sizeof(deferredSpirit));
    MGTMailboxRequest request={claim.sequence,NULL,0};
    bool confirmed=outcome==MATCH_CONFIRMED;
    char actual[24]="null";
    if(confirmed)snprintf(actual,sizeof(actual),"%d",replacement.newId);
    finishMutation(&active_lease,&request,claim.started,"map_spirit_replace",
        replacement.owner,"selection",replacement.selection,replacement.newId,actual,true,confirmed);
    in_pump=0;
    mahjong_request_update();
}
static void startSpiritReplacement(MailboxLease *lease,const MGTMailboxRequest *request,
                                   uint64_t started,MapSpiritReplaceRequest replacement) {
    if(deferredSpirit.claim.epoch){
        const char error[]="native_spirit_replacement_already_pending";
        finishRequest(lease,request,MGT_MAILBOX_UNKNOWN,MUTATION_UNFINISHED,error,sizeof(error)-1,started);
        return;
    }
    if(++deferredSpiritEpoch==0)++deferredSpiritEpoch;
    uint64_t epoch=deferredSpiritEpoch;
    deferredSpirit.claim=(MahjongDeferredClaim){lease->slot,lease->hi,lease->lo,request->sequence,started,epoch};
    deferredSpirit.request=replacement;
    MatchOutcome outcome=beginMapSpiritReplace(replacement,epoch,spiritReplacementFinished);
    if(outcome!=MATCH_CONFIRMED){
        cancelMapSpiritReplace(epoch);memset(&deferredSpirit,0,sizeof(deferredSpirit));
        finishMutation(lease,request,started,"map_spirit_replace",replacement.owner,"selection",
            replacement.selection,replacement.newId,"null",outcome!=MATCH_NOT_STARTED,false);
        return;
    }
    // One deadline for this explicit operation only. Worker packet window 8s.
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC),
        dispatch_get_main_queue(),(void*)(uintptr_t)epoch,spiritReplacementDeadline);
}
// All lines are parsed and checked for duplicate semantic preferences before
// applying any setting. The final report is one authenticated terminal receipt.
static void restorePreferences(MailboxLease *lease,const MGTMailboxRequest *request,uint64_t started) {
    RestoreLine lines[RESTORE_LIMIT];RestoreEntry entries[RESTORE_LIMIT];
    size_t count=0;uint32_t seen=0;
    if(!splitRestoreLines(request,lines,&count))goto invalid;
    for(size_t i=0;i<count;++i){
        if(!parseRestoreEntry(&lines[i],&entries[i]))goto invalid;
        if(!admitRestoreKey(&seen,entries[i].key))goto invalid;
    }
    static char reply[MGT_MAILBOX_RESULT_CAPACITY];
    int length=snprintf(reply,sizeof(reply),"{\"command\":\"restore_preferences\",\"entries\":[");
    bool confirmed=true;
    for(size_t i=0;i<count;++i){
        // Stop after an ambiguous sub-write; never replay following settings
        // while the actual state of this action is not known.
        RestoreResult result={0};
        if(confirmed&&mahjongEffectLeaseCurrent()&&
            restoreMayStart(lease->slot->submitted_ns,mgt_mailbox_monotonic_ns()))
            result=executeRestoreEntry(&entries[i]);
        if(result.started&&!result.confirmed)confirmed=false;
        if(i)reply[length++]=',';
        int n=formatRestoreResult(reply+length,sizeof(reply)-(size_t)length,&lines[i],result);
        if(n<0||(size_t)n>=sizeof(reply)-(size_t)length)goto unconfirmed;
        length+=n;
    }
    const char tail[]="],\"status\":";
    memcpy(reply+length,tail,sizeof(tail)-1);length+=sizeof(tail)-1;
    int n=formatStatus(reply+length,sizeof(reply)-(size_t)length-1,true);
    if(n<=0||(size_t)n>=sizeof(reply)-(size_t)length-1)goto unconfirmed;
    length+=n;reply[length++]='}';
    finishRequest(lease,request,confirmed?MGT_MAILBOX_SUCCESS:MGT_MAILBOX_ERROR,
        confirmed?0:MUTATION_UNCONFIRMED,reply,(size_t)length,started);
    return;
invalid:
    {
        const char error[]="invalid";
        finishRequest(lease,request,MGT_MAILBOX_ERROR,INVALID_PACKET,error,sizeof(error)-1,started);
        return;
    }
unconfirmed:
    {
        const char error[]="mutation_readback";
        finishRequest(lease,request,MGT_MAILBOX_ERROR,MUTATION_UNCONFIRMED,error,sizeof(error)-1,started);
    }
}
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    if(request->length>=sizeof(RESTORE_PREFIX)-1&&!memcmp(request->source,RESTORE_PREFIX,sizeof(RESTORE_PREFIX)-1)){
        restorePreferences(lease,request,started);return;
    }
    if (request->length == 6 && memcmp(request->source, "status", 6) == 0) {
        static char reply[MGT_MAILBOX_RESULT_CAPACITY - 4096];
        int length = formatStatus(reply, sizeof(reply), true);
        if (length <= 0 || (size_t)length >= sizeof(reply)) {
            const char error[] = "observation";
            finishObservation(lease, request, MGT_MAILBOX_ERROR, OBSERVATION_FAILED, error, sizeof(error)-1, started);
        } else {
            finishObservation(lease, request, MGT_MAILBOX_SUCCESS, 0, reply, (size_t)length, started);
        }
        return;
    }
    CurrencyRequest currency;
    int32_t actual = 0; bool hasActual = false;
    if (parseCurrency(request, &currency)) {
        CurrencyOutcome result = executeCurrency(currency, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "currency", currency.owner, "currency", currency.id,
                       currency.requested, actualText, result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    MatchDrawRequest draw;
    if (parseMatchDrawsLeft(request, &draw)) {
        drawGuardExplicitEdit = true;
        MatchOutcome result = executeMatchDrawsLeft(draw, &actual, &hasActual);
        drawGuardExplicitEdit = false;
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "match_draws_left", draw.owner, NULL, NULL,
                       draw.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    MatchScoreRequest score;
    if (parseMatchScore(request, &score)) {
        MatchDecimal readback = {0};
        MatchOutcome result = executeMatchScore(score, &readback);
        char actualText[42] = "null";
        if (readback.present) snprintf(actualText, sizeof(actualText), "\"%s\"", readback.value);
        finishMutation(lease, request, started, "match_score", score.owner, "side", score.side,
                       score.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    MatchForceWinRequest forceWin;
    if (parseMatchForceWin(request, &forceWin)) {
        MatchOutcome result = executeMatchForceWin(forceWin, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "match_force_win", forceWin.owner, NULL, NULL,
                       1, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    MatchWinRequest win;
    if (parseMatchWinSlots(request, &win)) {
        MatchOutcome result = executeMatchWinSlots(win, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "match_win_slots", win.owner, NULL, NULL,
                       win.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    OfferingGuardRequest offeringGuard;
    if (parseOfferingGuard(request, &offeringGuard)) {
        MatchOutcome result = executeOfferingGuard(offeringGuard, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "keep_offerings", offeringGuard.owner, NULL, NULL,
                       offeringGuard.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    ScoreEffectRequest scoreEffect;
    if (parseScoreEffect(request, &scoreEffect)) {
        int64_t scoreActual=0;
        MatchOutcome result = executeScoreEffect(scoreEffect, &scoreActual, &hasActual);
        char actualText[32] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%" PRId64, scoreActual);
        finishMutation(lease, request, started, scoreEffect.lock ? "score_lock" : "score_effect", scoreEffect.owner, "effect", scoreEffect.id,
                       scoreEffect.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    GuardRequest guardRequest;
    if (parseGuard(request, &guardRequest)) {
        MatchOutcome result = executeGuard(guardRequest, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "match_guard", guardRequest.owner, "vital", guardRequest.id,
                       guardRequest.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    ChallengeRequest challenge;
    if (parseChallenge(request, &challenge)) {
        MatchOutcome result = executeChallenge(challenge, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "one_health", challenge.owner, NULL, NULL,
                       challenge.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    TileRequest tile;
    if (parseTile(request, &tile)) {
        TileOutcome result = executeTile(tile, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, tile.command, tile.owner, "selection", tile.selection,
                       removeTileOperation(tile.operation) ? tile.face : tile.target, actualText,
                       result != TILE_NOT_STARTED, result == TILE_CONFIRMED);
        return;
    }
    MetaGuardRequest meta;
    if (parseMetaGuard(request, &meta)) {
        CurrencyOutcome result = executeMetaGuard(meta, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "free_meta", meta.owner, NULL, NULL,
                       meta.requested, actualText, result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    CountGuardRequest countGuard;
    if (parseCountGuard(request, &countGuard)) {
        MatchOutcome result = executeCountGuard(countGuard, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "match_count_guard", countGuard.owner, "counter", countGuard.id,
                       countGuard.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    NextDrawRequest nextDraw;
    if (parseNextDraw(request, &nextDraw)) {
        TileOutcome result = executeNextDraw(nextDraw, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "next_player_draw", nextDraw.owner, NULL, NULL,
                       nextDraw.target, actualText, result != TILE_NOT_STARTED, result == TILE_CONFIRMED);
        return;
    }
    GoldGuardRequest gold;
    if (parseGoldGuard(request, &gold)) {
        MatchOutcome result = executeGoldGuard(gold, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "gold_guard", gold.owner, NULL, NULL,
                       gold.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    GoldMultiplierRequest goldMultiplier;
    if (parseGoldMultiplier(request, &goldMultiplier)) {
        MatchOutcome result = executeGoldMultiplier(goldMultiplier, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "gold_multiplier", goldMultiplier.owner, NULL, NULL,
                       goldMultiplier.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    if (request->length == sizeof("clear_effects")-1 &&
        !memcmp(request->source, "clear_effects", request->length)) {
        bool challengeRestored = clearChallenge();
        clearGuards();
        clearScoreEffects();
        clearOfferingGuard();
        clearMetaGuard();
        clearCountGuards();
        clearGoldGuard();
        clearGoldMultiplier();
        clearNextDraw();
        clearEventChoice();
        clearShopStockIntent();
        clearAltarGuard();
        bool restored = clearSpeed() && challengeRestored;
        finishMutation(lease, request, started, "clear_effects", "process", NULL, NULL, 1,
                       restored ? "1" : "null", true, restored);
        return;
    }
    DiscoveryRequest discovery;
    if (parseDiscovery(request, &discovery)) {
        CurrencyOutcome result = executeDiscovery(discovery, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "discover", discovery.owner, "collection",
                       discoveryNames[discovery.domain], discovery.requested, actualText,
                       result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    EligibilityRequest eligibility;
    if (parseEligibility(request, &eligibility)) {
        CurrencyOutcome result = executeEligibility(eligibility, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "eligibility", eligibility.owner, "collection",
                       eligibilityNames[eligibility.domain], eligibility.requested, actualText,
                       result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    PatternRequest roleUnlock;
    if (parseRoleUnlock(request, &roleUnlock)) {
        CurrencyOutcome result = executeRoleUnlock(roleUnlock, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "role_unlock", roleUnlock.owner, NULL, NULL,
                       roleUnlock.requested, actualText, result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    EventChoiceRequest event;
    if (parseEventChoice(request, &event)) {
        MatchOutcome result = executeEventChoice(event, &actual, &hasActual);
        char actualText[24]="null";
        if(hasActual)snprintf(actualText,sizeof(actualText),"%d",actual);
        finishMutation(lease,request,started,"next_event",event.owner,NULL,NULL,event.target,actualText,
            result!=MATCH_NOT_STARTED,result==MATCH_CONFIRMED);
        return;
    }
    DifficultyRequest difficulty;
    if (parseDifficulty(request, &difficulty)) {
        CurrencyOutcome result = executeDifficulty(difficulty, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "difficulty", difficulty.owner, NULL, NULL,
            difficulty.requested, actualText, result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    TalentRequest talent;
    if (parseTalent(request, &talent)) {
        CurrencyOutcome result = executeTalent(talent, &actual, &hasActual);
        char actualText[24] = "null", id[16];
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        snprintf(id, sizeof(id), "%d", talent.id);
        finishMutation(lease, request, started, talent.unlock ? "talent_unlock" : "talent_level",
                       talent.owner, "talent", id, talent.target, actualText,
                       result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    CorpsePoisonRequest corpse;
    if (parseCorpsePoison(request, &corpse)) {
        MatchOutcome result = executeCorpsePoison(corpse, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "clear_corpse_poison", corpse.owner, NULL, NULL,
                       0, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    AltarRequest altar;
    if (parseAltar(request, &altar)) {
        MatchOutcome result = executeAltar(altar, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, altar.force ? "altar_reroll" : "altar_guard", altar.owner,
                       NULL, NULL, altar.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    RoleLevelRequest role;
    if (parseRoleLevels(request, &role)) {
        CurrencyOutcome result = executeRoleLevels(role, &actual, &hasActual);
        char actualText[24] = "null", id[16];
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        snprintf(id, sizeof(id), "%d", role.id);
        finishMutation(lease, request, started, roleLevelCommand(role), role.owner, "role", id,
                       role.target, actualText, result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    PatternRequest pattern;
    if (parsePatternUnlock(request, &pattern)) {
        CurrencyOutcome result = executePatternUnlock(pattern, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "pattern", pattern.owner, NULL, NULL,
                       pattern.requested, actualText, result != CURRENCY_NOT_STARTED, result == CURRENCY_CONFIRMED);
        return;
    }
    ShopStockRequest shopStock;
    if (parseShopStock(request, &shopStock)) {
        MatchOutcome result = executeShopStock(shopStock, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "choose_shop_stock", shopStock.owner, "stock", shopStock.key,
                       stockMutationRequested(shopStock), actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    ShopRefreshRequest shopRefresh;
    if (parseShopRefresh(request, &shopRefresh)) {
        MatchOutcome result = executeShopRefresh(shopRefresh, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "refresh_shop", shopRefresh.owner, NULL, NULL,
                       shopRefresh.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    EconomyRequest economyRequest;
    if (parseEconomy(request, &economyRequest)) {
        EconomyOutcome result = executeEconomy(economyRequest, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "map_economy", economyRequest.owner, "field",
                       economyKeys[economyRequest.kind].id, economyRequest.requested, actualText,
                       result != ECONOMY_NOT_STARTED, result == ECONOMY_CONFIRMED);
        return;
    }
    VitalRequest vital;
    if (parseVital(request, &vital)) {
        GuardKind kind = vital.kind == VITAL_HEALTH || vital.kind == VITAL_MAX_HEALTH ? GUARD_HEALTH : GUARD_SOUL;
        MatchOutcome result = MATCH_NOT_STARTED;
        if (vital.kind != VITAL_MAX_HEALTH || !challengeSameSave()) {
            guardBypass[kind] = true;
            result = executeVital(vital, &actual, &hasActual);
            if (result == MATCH_NOT_STARTED) result = executeMapVital(vital, &actual, &hasActual);
            guardBypass[kind] = false;
        }
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "match_vital", vital.owner, "vital", vital.id,
                       vital.requested, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    MapRelicRequest mapRelic;
    if (parseMapRelic(request, &mapRelic)) {
        MatchOutcome result = executeMapRelic(mapRelic);
        char actualText[24] = "null";
        if (result == MATCH_CONFIRMED) snprintf(actualText, sizeof(actualText), "%d", mapRelic.newId);
        finishMutation(lease, request, started, "map_relic", mapRelic.owner, "selection", mapRelic.selection,
                       mapRelic.newId, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    MapOfferingRequest mapOffering;
    if(parseMapOffering(request,&mapOffering)){
        MatchOutcome result=executeMapOffering(mapOffering);
        char actualText[24]="null";
        if(result==MATCH_CONFIRMED)snprintf(actualText,sizeof(actualText),"%d",mapOffering.newId);
        finishMutation(lease,request,started,"map_offering",mapOffering.owner,"selection",
            mapOffering.selection,mapOffering.newId,actualText,result!=MATCH_NOT_STARTED,result==MATCH_CONFIRMED);
        return;
    }
    MapSpiritReplaceRequest spiritReplace;
    if (parseMapSpiritReplace(request, &spiritReplace)) {
        startSpiritReplacement(lease, request, started, spiritReplace);
        return;
    }
    MapSpiritAcquireRequest mapSpirit;
    if (parseMapSpiritAcquire(request, &mapSpirit)) {
        MatchOutcome result = executeMapSpiritAcquire(mapSpirit);
        char actualText[24] = "null";
        if (result == MATCH_CONFIRMED) snprintf(actualText, sizeof(actualText), "%d", mapSpirit.id);
        finishMutation(lease, request, started, "map_spirit_acquire", mapSpirit.owner, "selection", mapSpirit.selection,
                       mapSpirit.id, actualText, result != MATCH_NOT_STARTED, result == MATCH_CONFIRMED);
        return;
    }
    SpiritProgressRequest spiritEdit;
    if (parseSpiritProgress(request, &spiritEdit)) {
        uint32_t progressActual=0;
        InventoryOutcome result=executeSpiritProgress(spiritEdit,&progressActual,&hasActual);
        char actualText[24]="null";
        if(hasActual)snprintf(actualText,sizeof(actualText),"%u",progressActual);
        finishMutation(lease,request,started,spiritEdit.mode==0?"spirit_growth":"spirit_charge",
            spiritEdit.physical.owner,"selection",spiritEdit.physical.selection,(int64_t)spiritEdit.target,
            actualText,result!=INVENTORY_NOT_STARTED,result==INVENTORY_CONFIRMED);
        return;
    }
    RemoveSpiritRequest remove;
    if (parseRemoveSpirit(request, &remove)) {
        InventoryOutcome result = executeRemoveSpirit(remove);
        char actualText[24] = "null";
        if (result == INVENTORY_CONFIRMED) snprintf(actualText, sizeof(actualText), "%d", remove.instance);
        finishMutation(lease, request, started, "remove_spirit", remove.owner, "selection", remove.selection,
                       remove.instance, actualText, result != INVENTORY_NOT_STARTED, result == INVENTORY_CONFIRMED);
        return;
    }
    int32_t speed;
    if (parseSpeed(request, &speed)) {
        SpeedOutcome result = executeSpeed(speed, &actual, &hasActual);
        char actualText[24] = "null";
        if (hasActual) snprintf(actualText, sizeof(actualText), "%d", actual);
        finishMutation(lease, request, started, "speed", "process", NULL, NULL,
                       speed, actualText, result != SPEED_NOT_STARTED, result == SPEED_CONFIRMED);
        return;
    }
    const char error[] = "invalid";
    finishRequest(lease, request, MGT_MAILBOX_ERROR, INVALID_PACKET, error, sizeof(error)-1, started);
}
static int mgtMailboxRendezvousInstallSlot(int fd, int wake, uint64_t hi, uint64_t lo,
                                          uint32_t owner, char *output, size_t size) {
    // An exact still-executing native continuation is not retireable yet;
    // a competing attach must not turn a transient state into process taint.
    if(deferredSpirit.claim.epoch&&spiritClaimMatches(deferredSpirit.claim.epoch)&&
        !process_tainted&&!(mgt_mailbox_flags(active_lease.slot)&MGT_MAILBOX_POISONED_FLAG)){
        close(fd);if(wake>=0)close(wake);
        return failure(output,size,INSTALL_FAILURE,"Native Figurine replacement is still completing");
    }
    int rc = mgtMailboxBeginInstall(output, size);
    if (rc) {
        close(fd);
        if (wake >= 0) close(wake);
        return rc;
    }
    MGTMailboxSlot *slot = NULL;
    rc = mgtMailboxMapSlotFd(fd, hi, lo, owner, &slot, output, size);
    if (rc) {
        if (wake >= 0) close(wake);
        return rc;
    }
    installing = 1;
    MailboxLease candidate = {slot, hi, lo};
    MGTLeaseProducer owner_identity = mahjong_queued_producer;
    MGTLeaseEvents watch = {0};
    if (owner_identity.pid != owner || !mgtLeasePrepare(&mahjong_watch, wake, owner_identity, &watch))
        return mgtMailboxFinishRendezvousInstall(&candidate, wake,
            failure(output, size, INSTALL_FAILURE, "Cannot watch the authenticated mailbox producer lifetime"), owner);
    int installed = mgtMailboxFinishRendezvousInstall(&candidate, wake, 0, owner);
    if (installed == 0) {
        // UI owner intents belong to this authenticated lease, not a
        // disconnected producer's retained draft.
        (void)clearChallenge();
        clearTileBinding();
        clearProfileBinding();
        clearDrawBinding();
        clearScoreBinding();
        clearWinBinding();
        clearVitalsBinding();
        clearInventoryBinding();
        clearMapRelicBinding();
        clearMapOfferingBinding();
        clearMapSpiritBinding();
        clearAltarLease();
        clearCorpseBinding();
        clearChallengeBinding();
        clearGuards();
        clearScoreEffects();
        clearOfferingGuard();
        clearMetaGuard();
        clearCountGuards();
        clearGoldGuard();
        clearGoldMultiplier();
        clearNextDraw();
        clearEventChoice();
        clearShopStockIntent();
        clearMapGuardBindings();
        clearOfferingGuardBinding();
        clearEconomyBinding();
        clearGoldGuardBinding();
        clearGoldMultiplierBinding();
        clearShopBinding();
        clearShopStockLease();
        (void)clearSpeed();
        if (!mgtLeaseActivate(&mahjong_watch, watch, owner_identity))
            (void)mgt_mailbox_close(slot, hi, lo);
    } else mgtLeaseDiscard(watch, true);
    return installed;
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)subop; (void)flags; (void)payload; (void)payload_len; (void)u32_out; (void)f64_out;
    return failure(output, capacity, MGT_RDV_UNSUPPORTED, "Unsupported Demonic Mahjong control");
}
#include "MailboxRendezvous.h"

static int verifyGame(char *diagnostic, size_t size) {
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; ++index) {
        const struct mach_header *header = _dyld_get_image_header(index);
        if (header && header->filetype == MH_EXECUTE)
            return mgtMailboxVerifyImage((uintptr_t)header, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, diagnostic, size);
    }
    return failure(diagnostic, size, INSTALL_FAILURE, "Cannot identify the Demonic Mahjong executable");
}
static bool resolveGameAssembly(void) {
    static const uint8_t expected[16] = {
        0xc7,0x63,0x58,0xf1,0x2d,0x73,0x3d,0x47,0xb3,0x7a,0x35,0x99,0xe8,0x93,0x30,0x62
    };
    const char suffix[] = "/Contents/Frameworks/GameAssembly.dylib";
    const char *matched = NULL;
    uintptr_t assemblyBase = 0;
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; ++index) {
        const char *path = _dyld_get_image_name(index);
        const struct mach_header *header = _dyld_get_image_header(index);
        if (!path || !header || header->filetype != MH_DYLIB || header->cputype != CPU_TYPE_ARM64) continue;
        size_t len = strlen(path);
        if (len < sizeof(suffix)-1 || strcmp(path + len - (sizeof(suffix)-1), suffix)) continue;
        uint8_t uuid[16];
        if (matched || !mgtRdvReadImageUuid((uintptr_t)header, uuid) || memcmp(uuid, expected, 16)) return false;
        matched = path;
        assemblyBase = (uintptr_t)header;
    }
    if (!matched) return false;
    void *library = dlopen(matched, RTLD_LAZY | RTLD_NOLOAD | RTLD_FIRST);
    bool resolved = library && resolveManaged(library);
    if (resolved) { bindSpeed(library, assemblyBase); bindGuardImage(assemblyBase); bindScoreEffectImage(assemblyBase); bindOfferingGuardImage(assemblyBase); bindMetaGuardImage(assemblyBase); bindCountGuardImage(assemblyBase); bindGoldGuardImage(assemblyBase); bindGoldMultiplierImage(assemblyBase); bindNextDrawImage(assemblyBase); bindEventImage(assemblyBase); bindAltarImage(assemblyBase); bindSpiritReplaceImage(assemblyBase); }
    if (library) dlclose(library);
    return resolved;
}
static int mahjongUnityStart(const char *path, char *diagnostic, size_t size) {
    if (!pthread_main_np() || mgtMailboxIsReady())
        return failure(diagnostic, size, INSTALL_FAILURE, "Invalid or duplicate Unity startup");
    if (verifyGame(diagnostic, size)) return INSTALL_FAILURE;
    if (!resolveGameAssembly() || !bindManaged())
        return failure(diagnostic, size, INSTALL_NOT_READY, "Demonic Mahjong IL2CPP runtime not ready");
    (void)bindMatch(gameImage, coreImage);
    bindCountGuards(gameImage, coreImage);
    bindTiles(gameImage, coreImage);
    bindNextDraw();
    (void)bindVitals(gameImage, coreImage);
    bindCorpsePoison(gameImage, coreImage);
    (void)bindMapOwner(gameImage, coreImage);
    (void)bindMapGuards(gameImage, coreImage);
    bindEconomy(gameImage, coreImage);
    bindChallengeRun();
    bindChallengeReset(gameImage,coreImage);
    bindShop(gameImage, coreImage);
    bindAltar(gameImage, coreImage);
    bindShopStock(gameImage, coreImage, guardImage);
    (void)bindInventory(gameImage, coreImage);
    bindSpiritProgress(gameImage,coreImage);
    bindEventChoice(gameImage,coreImage);
    bindMapRelics(gameImage, coreImage);
    bindStockItems(gameImage, coreImage);
    bindMapOfferings(gameImage,coreImage);
    bindMapSpirits(gameImage, coreImage);
    bindMapSpiritReplace(coreImage);
    (void)bindProgression(gameImage, coreImage);
    (void)bindPatternUnlock(gameImage, coreImage);
    (void)bindRoleLevels(gameImage, coreImage);
    (void)bindRoleUnlock(gameImage, coreImage);
    (void)bindCollectionDiscovery(gameImage, coreImage);
    (void)bindCollectionEligibility(gameImage, coreImage);
    (void)bindTalentProgression(gameImage, coreImage);
    (void)bindDifficulty(gameImage,coreImage);
    atomic_store_explicit(&mahjong_unity_started, true, memory_order_release);
    int rc = mgtRdvStart(path, diagnostic, size);
    if (rc) atomic_store_explicit(&mahjong_unity_started, false, memory_order_release);
    return rc;
}
static void mahjongUpdate(void) {
    if (!pthread_main_np() || !mgtMailboxIsReady() || in_pump || installing) return;
    MGTMailboxSlot *slot = active_lease.slot;
    bool lost = !slot || mgt_mailbox_flags(slot) || process_tainted ||
                !producerAlive(slot->producer_pid) || mgtLeaseLost(&mahjong_watch);
    uint64_t epoch = atomic_load_explicit(&mahjong_watch.activeEpoch, memory_order_acquire);
    if (slot && lost) {
        (void)mgt_mailbox_close(slot, active_lease.hi, active_lease.lo);
        (void)clearChallenge();
        clearTileBinding();
        clearProfileBinding();
        clearDrawBinding();
        clearScoreBinding();
        clearWinBinding();
        clearVitalsBinding();
        clearInventoryBinding();
        clearMapRelicBinding();
        clearMapOfferingBinding();
        clearMapSpiritBinding();
        clearAltarLease();
        clearCorpseBinding();
        clearChallengeBinding();
        clearGuards();
        clearScoreEffects();
        clearOfferingGuard();
        clearMetaGuard();
        clearCountGuards();
        clearGoldGuard();
        clearGoldMultiplier();
        clearNextDraw();
        clearEventChoice();
        clearShopStockIntent();
        clearMapGuardBindings();
        clearOfferingGuardBinding();
        clearEconomyBinding();
        clearGoldGuardBinding();
        clearGoldMultiplierBinding();
        clearShopBinding();
        clearShopStockLease();
        (void)clearSpeed();
        if (epoch) mgtLeaseRetire(&mahjong_watch);
    }
    mgtCommandMailboxPump();
    if (!active_lease.slot && atomic_load_explicit(&mahjong_watch.activeEpoch, memory_order_acquire))
        mgtLeaseRetire(&mahjong_watch);
}

typedef struct {
    MGTArm64BootstrapHeader header;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char output[MGT_ARM64_BOOTSTRAP_OUTPUT_CAPACITY];
} MGTDirectBootstrapArgs;

/* MahjongDirectBootstrap.swift writes this layout for Core's Arm64MachBootstrap. */
_Static_assert(offsetof(MGTDirectBootstrapArgs, socket_path) == 48, "socket_path offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, output) == 304, "output offset mismatch");
_Static_assert(sizeof(MGTDirectBootstrapArgs) == 4400, "MGTDirectBootstrapArgs size mismatch");

typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    int state; /* 0 = pending, 1 = running, 2 = done, 3 = cancelled */
    bool abandoned;
    int status;
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char diag[512];
} MahjongDirectStartRequest;

static void destroyDirectStart(MahjongDirectStartRequest *req) {
    pthread_cond_destroy(&req->cond);
    pthread_mutex_destroy(&req->lock);
    free(req);
}

static void runDirectStart(void *context) {
    MahjongDirectStartRequest *req = (MahjongDirectStartRequest *)context;
    pthread_mutex_lock(&req->lock);
    if (req->state == 3) {
        pthread_mutex_unlock(&req->lock);
        destroyDirectStart(req);
        return;
    }
    req->state = 1;
    pthread_mutex_unlock(&req->lock);

    int status;
    if (mgtMailboxIsReady()) {
        if (mgt_rdv_socket_path[0] != 0 && strcmp(mgt_rdv_socket_path, req->socket_path) == 0) {
            status = 0;
        } else {
            status = failure(req->diag, sizeof(req->diag), INSTALL_FAILURE,
                             "Mahjong runtime is already active on another socket");
        }
    } else {
        status = mahjongUnityStart(req->socket_path, req->diag, sizeof(req->diag));
    }

    pthread_mutex_lock(&req->lock);
    req->status = status;
    req->state = 2;
    bool free_here = req->abandoned;
    pthread_cond_signal(&req->cond);
    pthread_mutex_unlock(&req->lock);
    if (free_here) destroyDirectStart(req);
}

static pthread_mutex_t mahjong_bootstrap_lock = PTHREAD_MUTEX_INITIALIZER;
static void unlockMahjongBootstrap(int *locked) {
    if (*locked) pthread_mutex_unlock(&mahjong_bootstrap_lock);
}

static int directBootstrap(MGTDirectBootstrapArgs *args, char *output, size_t capacity) {
    int locked __attribute__((cleanup(unlockMahjongBootstrap))) =
        pthread_mutex_trylock(&mahjong_bootstrap_lock) == 0;
    if (!locked) return failure(output, capacity, INSTALL_NOT_READY, "Another mailbox operation is running");
    if (atomic_load_explicit(&process_tainted, memory_order_acquire))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The game's previous command outcome is unknown");
    if (args->socket_path[0] != '/' || memchr(args->socket_path, 0, sizeof(args->socket_path)) == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Direct bootstrap arguments are invalid");
    if (!mgtRdvEnsureUuids()
        || memcmp(mgt_rdv_self_uuid, args->header.expected_mailbox_uuid, sizeof(mgt_rdv_self_uuid)) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Loaded mailbox library UUID does not match the package");
    int verified = mgtMailboxVerifyImage((uintptr_t)args->header.image_base, CPU_TYPE_ARM64, 0, mgt_rdv_game_uuid,
                                         MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified != 0) return verified;

    MahjongDirectStartRequest *req = calloc(1, sizeof(*req));
    if (!req) return failure(output, capacity, INSTALL_FAILURE, "Out of memory starting Mahjong runtime");
    if (pthread_mutex_init(&req->lock, NULL) != 0) {
        free(req);
        return failure(output, capacity, INSTALL_FAILURE, "Cannot initialize direct start mutex");
    }
    if (pthread_cond_init(&req->cond, NULL) != 0) {
        pthread_mutex_destroy(&req->lock);
        free(req);
        return failure(output, capacity, INSTALL_FAILURE, "Cannot initialize direct start condition");
    }
    memcpy(req->socket_path, args->socket_path, sizeof(req->socket_path));
    req->status = INSTALL_NOT_READY;

    dispatch_async_f(dispatch_get_main_queue(), req, runDirectStart);

    pthread_mutex_lock(&req->lock);
    while (req->state != 2) {
        uint64_t now = mgt_mailbox_monotonic_ns();
        if (now >= args->header.deadline_ns) break;
        uint64_t wait_ns = args->header.deadline_ns - now;
        if (wait_ns > 25000000ULL) wait_ns = 25000000ULL;
        struct timeval tv;
        gettimeofday(&tv, NULL);
        struct timespec ts;
        uint64_t nsec = (uint64_t)tv.tv_usec * 1000ULL + wait_ns;
        ts.tv_sec = tv.tv_sec + (time_t)(nsec / 1000000000ULL);
        ts.tv_nsec = (long)(nsec % 1000000000ULL);
        (void)pthread_cond_timedwait(&req->cond, &req->lock, &ts);
    }
    if (req->state == 2) {
        int status = req->status;
        if (status != 0 && req->diag[0] != 0) failure(output, capacity, status, req->diag);
        pthread_mutex_unlock(&req->lock);
        destroyDirectStart(req);
        return status;
    }
    if (req->state == 0) {
        req->state = 3;
        pthread_mutex_unlock(&req->lock);
        return failure(output, capacity, INSTALL_NOT_READY, "Timed out waiting for Unity main queue");
    }
    req->abandoned = true;
    pthread_mutex_unlock(&req->lock);
    return failure(output, capacity, INSTALL_FAILURE, "Timed out while initializing Mahjong Unity runtime");
}

EXPORT void *MGTCommandMailboxDirectEntry(void *raw_arg) {
    MGTDirectBootstrapArgs *args = (MGTDirectBootstrapArgs *)raw_arg;
    (void)pthread_detach(pthread_self());
    if (args == NULL) return NULL;
    args->header.status = args->header.version == MGT_ARM64_BOOTSTRAP_VERSION
        ? directBootstrap(args, args->output, sizeof(args->output)) : INSTALL_FAILURE;
    atomic_store_explicit(&args->header.done, 1u, memory_order_release);
    return NULL;
}
