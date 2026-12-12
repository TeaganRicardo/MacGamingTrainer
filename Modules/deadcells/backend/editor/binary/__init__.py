"""Dead Cells format-1 Steam save slots, without native dependencies."""

from .slot import SlotCodec, SlotDocument, supports_slot

__all__ = ['SlotCodec', 'SlotDocument', 'supports_slot']
