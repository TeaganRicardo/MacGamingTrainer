// Restaurant data belongs to one service in the main restaurant. Never
// update the branch or the DLC scene through the main kitchen controls.
static void bindRestaurant(const Image *game, const Image *core, Class *object) {
    Activity *a = &gameAPI;
    a->staff = engine.class_from_name(game, "", "StaffDave");
    a->staffData = engine.class_from_name(game, "", "StaffData");
    a->place = engine.class_from_name(game, "SushiBar", "Place");
    Class *context = engine.class_from_name(game, "", "SushiBarContext");
    Class *operation = nestedClass(context, "OperationData");
    Class *grater = nestedClass(context, "WasabiGratersData");
    Class *move = engine.class_from_name(game, "Common.Contents", "DaveMoveValue");
    Class *data = engine.class_from_name(game, "Common.Contents", "DaveMoveData");
    a->operation = method(context, "get_Operation", true, operation, NULL);
    a->open = method(operation, "get_IsOpen", false, a->boolean, NULL);
    a->staffPlace = method(a->staff, "get_PlaceTag", false, a->place, NULL);
    a->move = method(a->staff, "get_MoveValue", false, move, NULL);
    a->moveData = method(move, "get_moveData", false, data, NULL);
    property(STAMINA, move, a->single, "get_stamina", "set_stamina");
    property(SERVING, a->staffData, a->single, "get_Serving", "set_Serving");
    property(CHARM, a->staffData, a->integer, "get_Charm", "set_Charm");
    a->analytics = engine.class_from_name(game, "", "SushiBarAnalyticsManager");
    a->today = engine.class_from_name(game, "", "SushiBarAnalyticsTodayData");
    a->get[TIPS] = method(a->today, "get_StaffTips", false, a->integer, NULL);
    a->get[OTHER_SALES] = method(a->today, "get_SalesEtc", false, a->integer, NULL);
    Class *saleArgs[] = {a->place, a->integer};
    a->set[TIPS] = signature(a->today, "AddStaffTips", false, a->empty, 2, saleArgs);
    a->set[OTHER_SALES] = signature(a->today, "AddSalesEtc", false, a->empty, 2, saleArgs);
    a->grater = method(operation, "WasabiGraters", false, grater, a->place);
    a->get[WASABI] = method(grater, "get_NowCount", false, a->integer, NULL);
    a->update = signature(grater, "UpdateWasabiCount", false, a->boolean, 2, (Class *[]){a->place, a->integer});
    a->tutorialManager = engine.class_from_name(game, "", "TutorialManager");
    a->tutorialDone = method(a->tutorialManager, "get_TutorialAllDone", false, a->boolean, NULL);
    a->rank = engine.class_from_name(game, "", "SNSInfoManager");
    a->nowRank = method(a->rank, "get_NowCookStar", false, engine.class_from_name(game, "DR", "CookStarEntity"), NULL);
    // The game spells the capacity "MaxWasibiCount". WasabiAmount is one grind.
    a->portions = method(engine.class_from_name(game, "DR", "CookStar"), "get_MaxWasibiCount", false, a->integer, NULL);
    a->dining = a->operation && a->open && a->staff && enumValue(a->place, "Main", &a->main);
    int32_t branch, limit;
    a->places = a->dining && a->main == 0 && enumValue(a->place, "Branch", &branch) && branch == 1 &&
                enumValue(a->place, "Max", &limit) && limit == 2;
    a->customer = engine.class_from_name(game, "SushiBar.Customer", "SushiBarCustomer");
    a->waitFood = method(a->customer, "get_IsOrderWait", false, a->boolean, NULL);
    a->waitDrink = method(a->customer, "get_IsOrderWaitDrink", false, a->boolean, NULL);
    a->customerPlace = method(a->customer, "get_PlaceTag", false, a->place, NULL);
    a->waitSpeed = method(a->customer, "get_WaitingSpeedParameter", false, a->single, NULL);
    a->setWaitSpeed = method(a->customer, "set_WaitingSpeedParameter", false, a->empty, a->single);
    Class *array = engine.class_from_name(core, "System", "Array");
    a->findAll = signature(object, "FindObjectsOfType", true, NULL, 1, &a->type);
    a->length = method(array, "get_Length", false, a->integer, NULL);
    a->at = method(array, "GetValue", false, a->object, a->integer);
}

static void readServiceValues(Scene *s, DaveFrame *f, Object *staff) {
    const Activity *a = &gameAPI;
    float serving;
    s->owner[SERVING] = member(staff, "m_Data", a->staffData);
    if (s->owner[SERVING] && a->set[SERVING] &&
        readValue(a->get[SERVING], s->owner[SERVING], &serving, sizeof(serving)) &&
        isfinite(serving) && serving >= 0) daveRecord(f, SERVING, serving);

    int32_t charm;
    if (s->owner[SERVING] && a->set[CHARM] &&
        readValue(a->get[CHARM], s->owner[SERVING], &charm, sizeof(charm)) && charm >= 0 && charm <= 9999) {
        s->owner[CHARM] = s->owner[SERVING];
        daveRecord(f, CHARM, charm);
    }

    // get_TodayData creates a report when missing. Only use an already live
    // report, and reject pending edits if the day rolls over mid-service.
    Object *today = member(existing(a->analytics), "m_TodayData", a->today);
    if (today && unpack(call(a->hash, NULL, (void *[]){today}), a->integer, &f->report, sizeof(f->report)) && f->report) {
        for (DaveMetric key = TIPS; key <= OTHER_SALES; key++) {
            int32_t amount;
            if (a->set[key] && readValue(a->get[key], today, &amount, sizeof(amount)) &&
                amount >= 0 && amount <= 16777216) {
                s->owner[key] = today;
                daveRecord(f, key, amount);
            }
        }
    }
}

static void readRestaurant(Scene *s, DaveFrame *f) {
    const Activity *a = &gameAPI;
    if (!a->dining) return;
    Object *operation = call(a->operation, NULL, NULL);
    if (!operation || !flag(operation, a->open, true)) return;
    Object *staff = findActive(a->staff);
    uint32_t staffID = identity(staff), serviceID;
    int32_t location;
    if (!staffID || !readValue(a->staffPlace, staff, &location, sizeof(location)) || location != a->main ||
        !unpack(call(a->hash, NULL, (void *[]){operation}), a->integer, &serviceID, sizeof(serviceID)) || !serviceID) return;
    f->actor = ((uint64_t)serviceID << 32) | staffID;
    if (a->places && ruleReady(DAVE_MENU)) f->supported |= DAVE_MENU;
    if (dive.instance && a->customer && a->findAll && a->at && a->length && a->waitFood && a->waitDrink &&
        a->customerPlace && a->waitSpeed && a->setWaitSpeed) f->supported |= DAVE_PATIENCE;
    if (s->locks && !(s->locks & (DAVE_WASABI | DAVE_STAMINA))) return;
    s->movement = call(a->move, staff, NULL);
    Object *data = s->movement ? call(a->moveData, s->movement, NULL) : NULL;
    float energy;
    if (data && a->set[STAMINA] &&
        unpack(member(data, "staminaMax", a->single), a->single, &s->staminaMax, sizeof(float)) &&
        isfinite(s->staminaMax) && s->staminaMax > 0 &&
        readValue(a->get[STAMINA], s->movement, &energy, sizeof(energy)) &&
        energy >= 0 && energy <= s->staminaMax) {
        daveRecord(f, STAMINA, energy / s->staminaMax);
    }
    if (s->locks && !(s->locks & DAVE_WASABI)) return;
    int32_t place = a->main, count, max;
    Object *sns = existing(a->rank);
    Object *rank = sns ? call(a->nowRank, sns, NULL) : NULL;
    s->grater = call(a->grater, operation, (void *[]){&place});
    if (s->grater && rank && a->update && readValue(a->portions, rank, &max, sizeof(max)) && max > 0 && max <= 999 &&
        readValue(a->get[WASABI], s->grater, &count, sizeof(count)) && count >= 0 && count <= max) {
        f->max_wasabi = max;
        daveRecord(f, WASABI, count);
        // During the tutorial UpdateWasabiCount can acknowledge without
        // changing the count. Do not attempt an empty refill there.
        Object *tutorial = count == 0 ? existing(a->tutorialManager) : NULL;
        if (a->places && ruleReady(DAVE_WASABI) && (count > 0 || (tutorial && flag(tutorial, a->tutorialDone, true))))
            f->supported |= DAVE_WASABI;
    }
    if (!s->locks) readServiceValues(s, f, staff);
}

typedef struct { uint32_t id; float previous; } WaitingGuest;
enum { MAX_GUESTS = 128 };
static WaitingGuest waiting[MAX_GUESTS];
static size_t waitingCount;

static bool guestRate(Object *guest, float *value) {
    return readValue(gameAPI.waitSpeed, guest, value, sizeof(*value)) && isfinite(*value);
}

static bool setGuestRate(Object *guest, float value) {
    float actual;
    return setValue(gameAPI.setWaitSpeed, guest, &value) && guestRate(guest, &actual) && actual == value;
}

static bool mainGuest(Object *guest) {
    int32_t place;
    return readValue(gameAPI.customerPlace, guest, &place, sizeof(place)) && place == gameAPI.main;
}

static bool waitingForService(Object *guest) {
    return flag(guest, gameAPI.waitFood, true) || flag(guest, gameAPI.waitDrink, true);
}

// A guest can become inactive before the next poll. Release each recorded
// wait independently of the current customer list and keep script changes.
static bool patientGuests(bool enable) {
    const Activity *a = &gameAPI;
    size_t count = 0;
    bool ok = true;
    for (size_t i = 0; i < waitingCount; ++i) {
        WaitingGuest entry = waiting[i];
        Object *guest;
        if (!recordedInstance(entry.id, a->customer, &guest)) { ok = false; continue; }
        if (!guest || !mainGuest(guest)) continue;
        float rate;
        if (!guestRate(guest, &rate)) { ok = false; continue; }
        if (enable && flag(guest, dive.enabled, true) && waitingForService(guest)) {
            if (rate != 0) entry.previous = 0; // Let the script finish this wait.
            waiting[count++] = entry;
        } else if (entry.previous > 0 && rate == 0 && !setGuestRate(guest, entry.previous)) ok = false;
    }
    waitingCount = count;
    if (!enable || !ok) return ok;
    Object *type = engine.type_get_object(engine.class_get_type(a->customer));
    Object *guests = type ? call(a->findAll, NULL, (void *[]){type}) : NULL;
    int32_t length;
    if (!guests || !readValue(a->length, guests, &length, sizeof(length)) || length < 0 || length > MAX_GUESTS) return false;
    for (int32_t i = 0; i < length && waitingCount < MAX_GUESTS; i++) {
        Object *guest = call(a->at, guests, (void *[]){&i});
        uint32_t id = identity(guest);
        float current;
        if (!id || !flag(guest, dive.enabled, true) || !mainGuest(guest) || !guestRate(guest, &current) || current <= 0 ||
            !waitingForService(guest)) continue;
        size_t j = 0;
        while (j < waitingCount && waiting[j].id != id) ++j;
        if (j < waitingCount) continue;
        waiting[waitingCount++] = (WaitingGuest){id, current};
        if (!setGuestRate(guest, 0)) return false;
    }
    return true;
}
