"""Fields shared by the Dead Cells game loop and the Trainer's live commands."""

from struct import Struct

from .save_fields import Field, RUN_FIELDS, integer

# This order is the packet contract for the versioned gameplay asset.
FIELDS = (
    integer("resources", "money", 99_999_999),
    integer("resources", "cells", 99_999),
    integer("resources", "debt", 99_999_999),
    integer("combat", "life", 99_999_999, 1),
    integer("combat", "maxLife", 99_999_999, 1),
    *(field for field in RUN_FIELDS if field.name in {
        "healings", "tacticTier", "brutalityTier", "survivalTier", "curseCounter", "heroInfection",
        "gameTimeS", "stopGameTime",
    }),
    Field("combat", "lifeLock", "boolean"),
    Field("world", "gameSpeed", "number", 0.25, 3),
)

EDITABLE = {field.name: (index, field) for index, field in enumerate(FIELDS, 1)
            if field.name not in {"maxLife", "gameTimeS"}}
SESSION_PLACEHOLDER = "/private/tmp/mgt-dc-00000000"
REQUEST_HEADER = Struct("<iiii")
REPLY_SECONDS = 2.5
STATE_REPLY_SECONDS = 0.35
SPAWN_EQUIPMENT = 100
DISABLE_EFFECTS = 101
DECIMAL_SCALE = 100
