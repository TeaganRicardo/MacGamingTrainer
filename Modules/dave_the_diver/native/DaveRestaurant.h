// Restaurant data belongs to one service in the main restaurant. Never
// update the branch or the DLC scene through the main kitchen controls.
static void bindRestaurant(const Image *game, const Image *core, Class *object) {
    Activity *a = &gameAPI;
    a->staff = engine.class_from_name(game, "", "StaffDave");
    a->staffData = engine.class_from_name(game, "", "StaffData");
    a->place = engine.class_from_name(game, "SushiBar", "Place");
    Class *operation = engine.class_from_name(game, "", "OperationData");
    Class *context = engine.class_from_name(game, "", "SushiBarContext");
    Class *grater = engine.class_from_name(game, "", "WasabiGratersData");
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
    a->rank = engine.class_from_name(game, "", "SNSInfoManager");
    a->nowRank = method(a->rank, "get_NowCookStar", false, engine.class_from_name(game, "DR", "CookStarEntity"), NULL);
    a->portions = method(engine.class_from_name(game, "DR", "CookStar"), "get_WasabiAmount", false, a->integer, NULL);
    a->dining = a->operation && a->open && a->staff && enumValue(a->place, "Main", &a->main);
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
    if (a->customer && a->findAll && a->at && a->length && a->waitFood && a->waitDrink &&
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
    }
    if (!s->locks) readServiceValues(s, f, staff);
}

typedef struct { uint32_t id; float previous; } WaitingGuest;
enum { MAX_GUESTS = 128 };
static WaitingGuest waiting[MAX_GUESTS];
static size_t waitingCount;

// Restore each guest's individual rate as soon as the wait ends. A script
// that starts changing an existing guest's rate takes ownership again.
static bool patientGuests(bool enable) {
    const Activity *a = &gameAPI;
    Object *type = engine.type_get_object(engine.class_get_type(a->customer));
    Object *guests = type ? call(a->findAll, NULL, (void *[]){type}) : NULL;
    int32_t length;
    if (!guests || !readValue(a->length, guests, &length, sizeof(length)) || length < 0 || length > MAX_GUESTS) return false;
    WaitingGuest next[MAX_GUESTS];
    size_t count = 0;
    bool ok = true;
    for (int32_t i = 0; i < length; i++) {
        Object *guest = call(a->at, guests, (void *[]){&i});
        uint32_t id = identity(guest);
        int32_t place;
        float current;
        if (!id || !readValue(a->customerPlace, guest, &place, sizeof(place)) || place != a->main ||
            !readValue(a->waitSpeed, guest, &current, sizeof(current)) || !isfinite(current)) continue;
        size_t j = 0;
        while (j < waitingCount && waiting[j].id != id) j++;
        bool owned = j < waitingCount;
        bool freeze = enable && (flag(guest, a->waitFood, true) || flag(guest, a->waitDrink, true));
        if (owned && current != 0) {
            // Do not reclaim a script-controlled rate during the same wait.
            if (freeze) next[count++] = (WaitingGuest){id, 0};
            continue;
        }
        if (owned && freeze) { next[count++] = waiting[j]; continue; }
        if (!owned && (!freeze || current <= 0)) continue;
        float target = freeze ? 0 : waiting[j].previous;
        if (!freeze && target == 0) continue;
        float observedSpeed;
        bool changed = setValue(a->setWaitSpeed, guest, &target);
        if (freeze) next[count++] = (WaitingGuest){id, current};
        if (!changed || !readValue(a->waitSpeed, guest, &observedSpeed, sizeof(observedSpeed)) ||
            observedSpeed != target) ok = false;
    }
    memcpy(waiting, next, count * sizeof(*next));
    waitingCount = count;
    return ok;
}
